// NSNotificationCenter with its observers sorted by name. Foundation's own keeps one list of all of them and goes through all of it for every
// notification: Logic has some thousands, and a step of a divider posts some hundreds (every view that changes its frame), 11 ms for each step.
// The rules are Foundation's: an observer hears a notification when its name is none or the same and its object is none or the same (a
// notification without an object goes to all of that name), in the order of registration, and also when it is removed while the others hear it.
// LB_PLAIN_NOTIFICATIONS=1: as before.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern id objc_retain(id), objc_autorelease(id); extern void objc_release(id);
typedef struct { id told, object; const void *who; CFStringRef name; unsigned long number; } LBTold; // told: a _NSNotificationObserver, retained
typedef struct { LBTold **at; unsigned long count, room; } LBTolds;
typedef struct { CFMutableDictionaryRef byName, byWho; LBTolds unnamed; unsigned long numbers; } LBRegistry;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableDictionaryRef sRegistries;
static Class sCenter, sObserver;
static id sFirst; static LBRegistry *sFirstRegistry;   // the default center, nearly always
static ptrdiff_t sList;
static SEL sPost;
static void put(LBTolds *l, LBTold *t) {
    if (l->count == l->room) l->at = realloc(l->at, (l->room = l->room ? l->room * 2 : 4) * sizeof(LBTold *));
    l->at[l->count++] = t;
}
static void drop(LBTolds *l, LBTold *t) {
    for (unsigned long i = l->count; i-- > 0;) if (l->at[i] == t) { memmove(l->at + i, l->at + i + 1, (l->count - i - 1) * sizeof(LBTold *)); l->count--; return; }
}
static LBTolds *listFor(CFMutableDictionaryRef d, const void *key, BOOL make) {
    LBTolds *l = (LBTolds *) CFDictionaryGetValue(d, key);
    if (l == NULL && make) { l = calloc(1, sizeof *l); CFDictionarySetValue(d, key, l); }
    return l;
}
static void enter(LBRegistry *r, id told, id object, const void *who) { // (takes over a reference of `told`)
    LBTold *t = malloc(sizeof *t);
    *t = (LBTold){ told, object, who, ((CFStringRef (*)(id, SEL)) objc_msgSend)(told, sel_registerName("name")), r->numbers++ };
    put(t->name ? listFor(r->byName, t->name, YES) : &r->unnamed, t);
    put(listFor(r->byWho, who, YES), t);
}
static const void *whoIs(id told) {
    static ptrdiff_t at;
    if (at == 0) at = ivar_getOffset(class_getInstanceVariable(sObserver, "_observerIdentity"));
    const void *who = *(const void **) ((char *) told + at);
    return who ? who : (const void *) told; // (one with a block is its own observer)
}
// With sLock held.
static LBRegistry *registryOf(id center) {
    if (center == sFirst) return sFirstRegistry;
    LBRegistry *r = (LBRegistry *) CFDictionaryGetValue(sRegistries, center);
    if (r == NULL) {
        r = calloc(1, sizeof *r);
        r->byName = CFDictionaryCreateMutable(NULL, 0, &kCFCopyStringDictionaryKeyCallBacks, NULL);
        r->byWho = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
        CFDictionarySetValue(sRegistries, center, r);
        CFArrayRef before = *(CFArrayRef *) ((char *) center + sList); // those that came before this was installed
        for (CFIndex i = 0, n = before ? CFArrayGetCount(before) : 0; i < n; i++) {
            id told = (id) CFArrayGetValueAtIndex(before, i);
            enter(r, objc_retain(told), ((id (*)(id, SEL)) objc_msgSend)(told, sel_registerName("object")), whoIs(told));
        }
        if (sFirst == nil && object_getClass(center) == sCenter) { sFirst = center; sFirstRegistry = r; }
    }
    return r;
}
static id newTold(id observer, SEL selector, id name, id object, id queue, id block) {
    return ((id (*)(id, SEL, id, SEL, id, id, id, id)) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)((id) sObserver, sel_registerName("alloc")),
        sel_registerName("initWithObserver:selector:name:object:queue:block:"), observer, selector, name, object, queue, block);
}
static void add(id self, SEL cmd, id observer, SEL selector, id name, id object) {
    if (observer == nil) return;
    id told = newTold(observer, selector, name, object, nil, nil);
    if (told == nil) return;
    pthread_mutex_lock(&sLock); enter(registryOf(self), told, object, (const void *) observer); pthread_mutex_unlock(&sLock);
}
static id addBlock(id self, SEL cmd, id name, id object, id queue, id block) {
    id told = newTold(nil, NULL, name, object, queue, block);
    if (told == nil) return nil;
    objc_retain(told); // (the caller's reference, given back to the pool below)
    pthread_mutex_lock(&sLock); enter(registryOf(self), told, object, (const void *) told); pthread_mutex_unlock(&sLock);
    return objc_autorelease(told);
}
static void take(id self, const void *who, CFStringRef name, id object) {
    LBTolds gone = {0};
    pthread_mutex_lock(&sLock);
    LBRegistry *r = registryOf(self); LBTolds *l = listFor(r->byWho, who, NO);
    for (unsigned long i = l ? l->count : 0; i-- > 0;) {
        LBTold *t = l->at[i];
        if ((name != NULL && (t->name == NULL || !CFEqual(t->name, name))) || (object != nil && t->object != object)) continue;
        drop(t->name ? listFor(r->byName, t->name, NO) : &r->unnamed, t);
        memmove(l->at + i, l->at + i + 1, (l->count - i - 1) * sizeof(LBTold *)); l->count--;
        put(&gone, t);
    }
    if (l != NULL && l->count == 0) { CFDictionaryRemoveValue(r->byWho, who); free(l->at); free(l); }
    pthread_mutex_unlock(&sLock);
    SEL mark = sel_registerName("markRemoved");
    for (unsigned long i = 0; i < gone.count; i++) { ((void (*)(id, SEL)) objc_msgSend)(gone.at[i]->told, mark); objc_release(gone.at[i]->told); free(gone.at[i]); }
    free(gone.at);
}
static void removeAll(id self, SEL cmd, id observer) { if (observer != nil) take(self, (const void *) observer, NULL, nil); }
static void removeSome(id self, SEL cmd, id observer, id name, id object) { if (observer != nil) take(self, (const void *) observer, (CFStringRef) name, object); }
static int byNumber(const void *a, const void *b) { const LBTold *x = *(LBTold *const *) a, *y = *(LBTold *const *) b; return x->number < y->number ? -1 : x->number > y->number; }
typedef struct { id few[24]; id *at; unsigned long count, room; } LBHeard;
static void hear(LBHeard *h, LBTold *t, id object) {
    if (object != nil && t->object != nil && t->object != object) return;
    if (h->count == h->room) { id *more = malloc(h->room * 2 * sizeof(id)); memcpy(more, h->at, h->count * sizeof(id)); if (h->at != h->few) free(h->at); h->at = more; h->room *= 2; }
    h->at[h->count++] = objc_retain(t->told);
}
static void gather(const void *key, const void *value, void *to) { const LBTolds *l = value; for (unsigned long i = 0; i < l->count; i++) put((LBTolds *) to, l->at[i]); }
static void collect(id self, CFStringRef name, id object, LBHeard *h) {
    h->at = h->few; h->count = 0; h->room = 24;
    pthread_mutex_lock(&sLock);
    LBRegistry *r = registryOf(self);
    if (name == NULL) {
        LBTolds all = {0};
        CFDictionaryApplyFunction(r->byName, gather, &all); gather(NULL, &r->unnamed, &all);
        qsort(all.at, all.count, sizeof(LBTold *), byNumber);
        for (unsigned long i = 0; i < all.count; i++) hear(h, all.at[i], object);
        free(all.at);
    } else {
        LBTolds none = {0}, *named = listFor(r->byName, name, NO), *any = &r->unnamed; if (named == NULL) named = &none;
        for (unsigned long i = 0, k = 0; i < named->count || k < any->count;)
            hear(h, k == any->count || (i < named->count && named->at[i]->number < any->at[k]->number) ? named->at[i++] : any->at[k++], object);
    }
    pthread_mutex_unlock(&sLock);
}
static void tell(LBHeard *h, id note) {
    @try { for (unsigned long i = 0; i < h->count; i++) ((void (*)(id, SEL, id)) objc_msgSend)(h->at[i], sPost, note); }
    @finally { for (unsigned long i = 0; i < h->count; i++) objc_release(h->at[i]); if (h->at != h->few) free(h->at); }
}
extern double CACurrentMediaTime(void);
static double sTracePosts = -1;
__attribute__((visibility("hidden"))) extern void LBShowClicked(void); // pan_begin.m
static void post(id self, SEL cmd, id note) {
    LBHeard h;
    collect(self, ((CFStringRef (*)(id, SEL)) objc_msgSend)(note, sel_registerName("name")), ((id (*)(id, SEL)) objc_msgSend)(note, sel_registerName("object")), &h);
    if (h.count && pthread_main_np() && CFStringHasPrefix(((CFStringRef (*)(id, SEL)) objc_msgSend)(note, sel_registerName("name")), CFSTR("UM_"))) LBShowClicked();
    if (sTracePosts < 0) sTracePosts = getenv("LB_TRACE_POSTS") ? atof(getenv("LB_TRACE_POSTS")) : 0;
    if (sTracePosts > 0 && pthread_main_np()) { // LB_TRACE_POSTS=<ms>: which notifications took that long, with those inside them
        static int depth; char name[160] = "?"; unsigned long n = h.count; double t = CACurrentMediaTime();
        CFStringGetCString(((CFStringRef (*)(id, SEL)) objc_msgSend)(note, sel_registerName("name")), name, sizeof name, kCFStringEncodingUTF8);
        depth++; @try { tell(&h, note); } @finally { depth--; }
        if ((CACurrentMediaTime() - t) * 1000 >= sTracePosts) fprintf(stderr, "LB_POST %.1f +%.1f ms depth %d heard by %lu %s\n", t * 1000, (CACurrentMediaTime() - t) * 1000, depth, n, name);
        return;
    }
    tell(&h, note);
}
static id newNote(id name, id object, id info) {
    return ((id (*)(id, SEL, id, id, id)) objc_msgSend)((id) objc_getClass("NSNotification"), sel_registerName("notificationWithName:object:userInfo:"), name, object, info);
}
static void postName(id self, SEL cmd, id name, id object, id info) {
    if (object_getClass(self) != sCenter || name == nil || sTracePosts > 0) { ((void (*)(id, SEL, id)) objc_msgSend)(self, sPost, newNote(name, object, info)); return; }
    LBHeard h; collect(self, (CFStringRef) name, object, &h);
    if (!h.count) return;
    if (pthread_main_np() && CFStringHasPrefix((CFStringRef) name, CFSTR("UM_"))) LBShowClicked();
    tell(&h, newNote(name, object, info));
}
static void (*sDealloc)(id, SEL);
static void freeAll(const void *key, const void *value, void *all) { LBTolds *l = (LBTolds *) value; if (all) for (unsigned long i = 0; i < l->count; i++) { objc_release(l->at[i]->told); free(l->at[i]); } free(l->at); free(l); }
static void gone(id self, SEL cmd) {
    pthread_mutex_lock(&sLock);
    LBRegistry *r = (LBRegistry *) CFDictionaryGetValue(sRegistries, self); CFDictionaryRemoveValue(sRegistries, self);
    if (self == sFirst) { sFirst = nil; sFirstRegistry = NULL; }
    pthread_mutex_unlock(&sLock);
    if (r) {
        CFDictionaryApplyFunction(r->byName, freeAll, NULL); CFDictionaryApplyFunction(r->byWho, freeAll, r); free(r->unnamed.at);
        CFRelease(r->byName); CFRelease(r->byWho); free(r);
    }
    sDealloc(self, cmd);
}
__attribute__((constructor)) static void LBInstallNotifications(void) {
    if (getenv("LB_PLAIN_NOTIFICATIONS") != NULL) return;
    sCenter = objc_getClass("NSNotificationCenter"); sObserver = objc_getClass("_NSNotificationObserver"); sPost = sel_registerName("postNotification:");
    Ivar list = sCenter ? class_getInstanceVariable(sCenter, "_observers") : NULL;
    static const struct { const char *name; IMP with; } to[] = {{"addObserver:selector:name:object:", (IMP) add}, {"addObserverForName:object:queue:usingBlock:", (IMP) addBlock},
        {"removeObserver:", (IMP) removeAll}, {"removeObserver:name:object:", (IMP) removeSome}, {"postNotification:", (IMP) post}, {"postNotificationName:object:userInfo:", (IMP) postName}};
    BOOL all = list != NULL && sObserver != Nil && class_getInstanceVariable(sObserver, "_observerIdentity") != NULL && class_getInstanceMethod(sCenter, sel_registerName("dealloc")) != NULL;
    for (unsigned i = 0; all && i < sizeof to / sizeof *to; i++) all = class_getInstanceMethod(sCenter, sel_registerName(to[i].name)) != NULL;
    if (!all) { fprintf(stderr, "LB_NOTIFICATIONS another Foundation: left as it is\n"); return; }
    sList = ivar_getOffset(list); sRegistries = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    pthread_mutex_lock(&sLock);   // (nobody registers or posts between the methods below)
    sDealloc = (void (*)(id, SEL)) method_setImplementation(class_getInstanceMethod(sCenter, sel_registerName("dealloc")), (IMP) gone);
    for (unsigned i = 0; i < sizeof to / sizeof *to; i++) method_setImplementation(class_getInstanceMethod(sCenter, sel_registerName(to[i].name)), to[i].with);
    pthread_mutex_unlock(&sLock);
}
