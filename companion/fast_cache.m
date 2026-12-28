// LogicBridge: NSCache with a table of its own.
//
// NSCache here (Darling's CoreFoundation) kept its entries in a CFDictionary and, once full, took entries out one by one to
// make room. A full cache is the normal state of AppKit's caches of text sizes and layouts; the dictionary's linear search then
// ran over more and more places of removed entries: a quarter of the time of scrolling Logic's browser. What it took out was also
// whatever came first in the dictionary, not what had not been used for long.
// Here: a chained hash table and a list in the order of use. Limits, costs, the delegate, and objects with discardable content
// work as documented for NSCache; keys are retained, not copied. LB_NO_FAST_CACHE=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>

typedef struct Node { struct Node *next, *older, *newer; id key, object; unsigned long hash, cost; } Node;
typedef struct {
    pthread_mutex_t lock;
    Node **table; unsigned long size, count, total; // size: a power of two
    Node *newest, *oldest;
} Store;

static char kStoreKey;
static IMP sDealloc;
static Class sDiscardableChecked;
#define SEND(type, o, s) ((type (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s))

static Store *store(id cache) {
    Store *s = (Store *) (void *) objc_getAssociatedObject(cache, &kStoreKey); // (not an object, never retained)
    if (s != NULL) return s;
    static pthread_mutex_t making = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&making);
    s = (Store *) (void *) objc_getAssociatedObject(cache, &kStoreKey);
    if (s == NULL && (s = calloc(1, sizeof *s)) != NULL) {
        pthread_mutex_init(&s->lock, NULL);
        s->size = 64;
        s->table = calloc(s->size, sizeof *s->table);
        objc_setAssociatedObject(cache, &kStoreKey, (id) (void *) s, OBJC_ASSOCIATION_ASSIGN);
    }
    pthread_mutex_unlock(&making);
    return s;
}
static unsigned long hashOf(id key) { unsigned long h = SEND(unsigned long, key, "hash"); h *= 0x9E3779B97F4A7C15ul; return h ^ h >> 32; }

static void unlinkUse(Store *s, Node *n) {
    if (n->older) n->older->newer = n->newer; else s->oldest = n->newer;
    if (n->newer) n->newer->older = n->older; else s->newest = n->older;
}
static void linkNewest(Store *s, Node *n) {
    n->newer = NULL; n->older = s->newest;
    if (s->newest) s->newest->newer = n; else s->oldest = n;
    s->newest = n;
}
static Node *find(Store *s, id key, unsigned long hash) {
    static SEL equal; if (equal == NULL) equal = sel_registerName("isEqual:");
    for (Node *n = s->table[hash & (s->size - 1)]; n; n = n->next)
        if (n->hash == hash && (n->key == key || ((signed char (*)(id, SEL, id)) objc_msgSend)(n->key, equal, key))) return n;
    return NULL;
}
static void takeOut(Store *s, Node *n) {
    Node **at = &s->table[n->hash & (s->size - 1)];
    while (*at != n) at = &(*at)->next;
    *at = n->next;
    unlinkUse(s, n);
    s->count--; s->total -= n->cost;
}
static void grow(Store *s) {
    unsigned long size = s->size * 2;
    Node **table = calloc(size, sizeof *table);
    if (table == NULL) return;
    for (unsigned long i = 0; i < s->size; i++)
        for (Node *n = s->table[i], *next; n; n = next) { next = n->next; n->next = table[n->hash & (size - 1)]; table[n->hash & (size - 1)] = n; }
    free(s->table);
    s->table = table; s->size = size;
}
// What was taken out goes without the lock: a dealloc may use the cache.
static void letGo(id cache, Node *n, BOOL tell) {
    id delegate = n && tell ? SEND(id, cache, "delegate") : nil;
    SEL will = sel_registerName("cache:willEvictObject:");
    if (delegate && !((signed char (*)(id, SEL, SEL)) objc_msgSend)(delegate, sel_registerName("respondsToSelector:"), will)) delegate = nil;
    for (Node *next; n; n = next) {
        next = n->next;
        if (delegate) ((void (*)(id, SEL, id, id)) objc_msgSend)(delegate, will, cache, n->object);
        SEND(void, n->key, "release"); SEND(void, n->object, "release");
        free(n);
    }
}
static BOOL discarded(id cache, id object) {
    Class c = object_getClass(object);
    if (c == sDiscardableChecked) return NO; // (the class of the last object that has no such content)
    if (!class_respondsToSelector(c, sel_registerName("isContentDiscarded"))) { sDiscardableChecked = c; return NO; }
    return SEND(signed char, cache, "evictsObjectsWithDiscardedContent") && SEND(signed char, object, "isContentDiscarded");
}

static id LBObjectForKey(id self, SEL cmd, id key) {
    Store *s = key ? store(self) : NULL;
    if (s == NULL) return nil;
    unsigned long hash = hashOf(key);
    id object = nil; Node *gone = NULL;
    pthread_mutex_lock(&s->lock);
    Node *n = find(s, key, hash);
    if (n) {
        object = SEND(id, n->object, "retain");
        if (n != s->newest) { unlinkUse(s, n); linkNewest(s, n); }
    }
    pthread_mutex_unlock(&s->lock);
    if (object == nil) return nil;
    if (discarded(self, object)) {
        pthread_mutex_lock(&s->lock);
        if ((n = find(s, key, hash)) != NULL && n->object == object) { takeOut(s, n); n->next = NULL; gone = n; }
        pthread_mutex_unlock(&s->lock);
        letGo(self, gone, YES);
        SEND(void, object, "release");
        return nil;
    }
    return SEND(id, object, "autorelease");
}
static void LBSetObject(id self, SEL cmd, id object, id key, unsigned long cost) {
    if (object == nil || key == nil) {
        ((void (*)(id, SEL, id, id, ...)) objc_msgSend)((id) objc_getClass("NSException"), sel_registerName("raise:format:"),
            ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "NSInvalidArgumentException"),
            ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "-[NSCache setObject:forKey:cost:]: nil key or object"));
        return;
    }
    Store *s = store(self);
    Node *made = s ? calloc(1, sizeof *made) : NULL;
    if (made == NULL) return;
    made->hash = hashOf(key); made->cost = cost;
    made->key = SEND(id, key, "retain"); made->object = SEND(id, object, "retain");
    unsigned long most = SEND(unsigned long, self, "countLimit"), mostCost = SEND(unsigned long, self, "totalCostLimit");
    Node *replaced = NULL, *gone = NULL;
    pthread_mutex_lock(&s->lock);
    Node *n = find(s, key, made->hash);
    if (n) { takeOut(s, n); n->next = NULL; replaced = n; }
    while (s->oldest && ((most && s->count + 1 > most) || (mostCost && s->total + cost > mostCost))) {
        n = s->oldest; takeOut(s, n); n->next = gone; gone = n;
    }
    if (s->count >= s->size) grow(s);
    Node **at = &s->table[made->hash & (s->size - 1)];
    made->next = *at; *at = made;
    linkNewest(s, made);
    s->count++; s->total += cost;
    pthread_mutex_unlock(&s->lock);
    letGo(self, replaced, NO);
    letGo(self, gone, YES);
}
static void LBSetObjectPlain(id self, SEL cmd, id object, id key) { LBSetObject(self, cmd, object, key, 0); }
static void LBRemoveObject(id self, SEL cmd, id key) {
    Store *s = key ? store(self) : NULL;
    if (s == NULL) return;
    unsigned long hash = hashOf(key);
    pthread_mutex_lock(&s->lock);
    Node *n = find(s, key, hash);
    if (n) { takeOut(s, n); n->next = NULL; }
    pthread_mutex_unlock(&s->lock);
    letGo(self, n, YES);
}
static void empty(id self, BOOL tell) {
    Store *s = (Store *) (void *) objc_getAssociatedObject(self, &kStoreKey);
    if (s == NULL) return;
    Node *gone = NULL;
    pthread_mutex_lock(&s->lock);
    for (Node *n; (n = s->oldest) != NULL;) { takeOut(s, n); n->next = gone; gone = n; }
    pthread_mutex_unlock(&s->lock);
    letGo(self, gone, tell);
}
static void LBRemoveAll(id self, SEL cmd) { empty(self, YES); }
static void LBDealloc(id self, SEL cmd) {
    empty(self, NO);
    Store *s = (Store *) (void *) objc_getAssociatedObject(self, &kStoreKey);
    if (s) {
        objc_setAssociatedObject(self, &kStoreKey, nil, OBJC_ASSOCIATION_ASSIGN);
        pthread_mutex_destroy(&s->lock); free(s->table); free(s);
    }
    ((void (*)(id, SEL)) sDealloc)(self, cmd);
}

__attribute__((constructor)) static void LBInstallFastCache(void) {
    if (getenv("LB_NO_FAST_CACHE")) return;
    Class c = objc_getClass("NSCache");
    struct { const char *name; IMP with; } hooks[] = {{"objectForKey:", (IMP) LBObjectForKey}, {"setObject:forKey:cost:", (IMP) LBSetObject}, {"setObject:forKey:", (IMP) LBSetObjectPlain},
        {"removeObjectForKey:", (IMP) LBRemoveObject}, {"removeAllObjects", (IMP) LBRemoveAll}, {"dealloc", (IMP) LBDealloc}};
    for (int turn = 0; turn < 2; turn++) // all of them or none
        for (unsigned i = 0; i < sizeof hooks / sizeof *hooks; i++) {
            Method m = c ? class_getInstanceMethod(c, sel_registerName(hooks[i].name)) : NULL;
            if (m == NULL) return;
            if (turn == 1) { IMP old = method_setImplementation(m, hooks[i].with); if (i == 5) sDealloc = old; }
        }
}
