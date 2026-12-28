// LogicBridge: JavaScriptCore.framework's C interface on QuickJS.
//
// Logic's Scripter (the MIDI effect) runs the user's JavaScript through it, and Sound Library tagging uses its Objective-C half (lb_jsc_objc.m).
//
// JavaScriptCore's values are pointers to things its collector looks after: one is good while it is on the stack of a thread, protected or reachable from
// other values. Here a value is a small record ("handle") that holds a value of QuickJS, whose memory is counted. Records are looked through now and then:
// one that is not protected, not on the stack of the thread that got it and, for an object, that nothing in JavaScript refers to any more is let go.
// The same object always has the same record, as programs compare the pointers.
//
// One lock for each group, as JavaScriptCore has; a thread may enter while a callback of it runs.
#include <math.h>
#include <pthread.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"
#include "lb_jsc.h"
#ifndef __APPLE__
extern int pthread_getattr_np(pthread_t, pthread_attr_t *);
#endif

int LBQuickJSReferences(JSValueConst v);

typedef struct OpaqueJSContextGroup Group;
typedef struct OpaqueJSContext Context;
typedef struct OpaqueJSClass Class;
typedef struct OpaqueJSValue Record;
struct OpaqueJSValue {
    JSValue v;
    Group *group;
    Context *context;        // the one it was got in (only to call functions without one)
    Record *next, *chain;    // all of the group; the same slot of the table of objects
    pthread_t thread;
    unsigned protects;
    unsigned char fixed, seen;   // fixed: undefined, null, true, false and the global object
};
struct OpaqueJSContextGroup {
    JSRuntime *rt;
    int refs, depth;
    pthread_mutex_t lock;
    Record *all;
    size_t count, limit;
    Record **slots; size_t slotCount, objects;
    JSClassID ids[4];        // plain, callable, with hooks for properties, both
    Record fixed[4];
    Context *contexts;
};
typedef struct Prototype { Class *cls; JSValue v; struct Prototype *next; } Prototype;
struct OpaqueJSContext {
    JSContext *js;
    Group *group;
    int refs;
    Record *global;
    Class *cls;
    void *priv, *owner;      // the private data of the global object; the Objective-C context
    Prototype *prototypes;
    JSStringRef name;
    Context *next;
    JSAtom toStringTag, hasInstance, toPrimitive;
};
struct OpaqueJSString { int refs; size_t length; JSChar *chars; };
struct OpaqueJSClass { int refs; JSClassDefinition def; int firstValue, values, firstFunction, functions, hooks; };
struct OpaqueJSPropertyNameArray { int refs; size_t count, room; JSStringRef *names; };
typedef struct { Class *cls; void *priv; } Object;

const JSClassDefinition kJSClassDefinitionEmpty = {0};

static void *zalloc(size_t n) { void *p = calloc(1, n ? n : 1); if (!p) { fprintf(stderr, "LB_JSC out of memory\n"); abort(); } return p; }

// ---------------------------------------------------------------------------------------------------------------------------------- records
static uintptr_t stackBase(void) {
#ifdef __APPLE__
    return (uintptr_t) pthread_get_stackaddr_np(pthread_self());
#else
    pthread_attr_t a; void *low = NULL; size_t size = 0;
    if (pthread_getattr_np(pthread_self(), &a)) return 0;
    pthread_attr_getstack(&a, &low, &size); pthread_attr_destroy(&a);
    return (uintptr_t) low + size;
#endif
}
static size_t slotOf(Group *g, const void *p) { return ((uintptr_t) p >> 4) * 0x9E3779B97F4A7C15ull >> 20 & (g->slotCount - 1); }
static int isObject(JSValueConst v) { return JS_VALUE_GET_TAG(v) == JS_TAG_OBJECT; }

static int byPointer(const void *a, const void *b) { uintptr_t x = *(const uintptr_t *) a, y = *(const uintptr_t *) b; return x < y ? -1 : x > y; }
static void forget(Group *g, Record *h) {
    if (isObject(h->v)) {
        Record **at = &g->slots[slotOf(g, JS_VALUE_GET_PTR(h->v))];
        while (*at && *at != h) at = &(*at)->chain;
        if (*at) { *at = h->chain; g->objects--; }
    }
    g->count--;
    JS_FreeValueRT(g->rt, h->v); // (may run a finalizer, which may come here again: the record is out of the lists already)
    free(h);
}
static void __attribute__((noinline)) sweep(Group *g) {
    jmp_buf registers; setjmp(registers); // what is in registers alone counts as well
    volatile uintptr_t here = (uintptr_t) &registers;
    const uintptr_t base = stackBase();
    if (base <= here || base - here > (64u << 20)) return;
    pthread_t me = pthread_self();
    Record **mine = malloc((g->count + 1) * sizeof *mine);
    if (!mine) return;
    size_t n = 0;
    for (Record *h = g->all; h; h = h->next) if (!h->protects && !h->fixed && pthread_equal(h->thread, me) && !(isObject(h->v) && LBQuickJSReferences(h->v) > 1)) { h->seen = 0; mine[n++] = h; }
    qsort(mine, n, sizeof *mine, byPointer);
    if (n) for (const uintptr_t *p = (const uintptr_t *) (here & ~(uintptr_t) 7); (uintptr_t) p < base; p++) {
        if (*p < (uintptr_t) mine[0] || *p >= (uintptr_t) mine[n - 1] + sizeof(Record)) continue;
        size_t low = 0, high = n;
        while (high - low > 1) { size_t mid = (low + high) / 2; if ((uintptr_t) mine[mid] <= *p) low = mid; else high = mid; }
        if (*p >= (uintptr_t) mine[low] && *p < (uintptr_t) mine[low] + sizeof(Record)) mine[low]->seen = 1;
    }
    size_t gone = 0;
    for (size_t i = 0; i < n; i++) if (!mine[i]->seen) mine[gone++] = mine[i]; else mine[i]->seen = 0;
    for (size_t i = 0; i < gone; i++) mine[i]->seen = 2;
    Record **at = &g->all;
    while (*at) { Record *h = *at; if (h->seen == 2) *at = h->next; else at = &h->next; }
    for (size_t i = 0; i < gone; i++) forget(g, mine[i]);
    free(mine);
}
// Takes v over.
static Record *handleOf(Context *c, JSValue v) {
    Group *g = c->group;
    switch (JS_VALUE_GET_TAG(v)) {
        case JS_TAG_UNDEFINED: case JS_TAG_UNINITIALIZED: return &g->fixed[0];
        case JS_TAG_NULL: return &g->fixed[1];
        case JS_TAG_BOOL: return &g->fixed[JS_VALUE_GET_BOOL(v) ? 2 : 3];
        case JS_TAG_EXCEPTION: return NULL;
        default: break;
    }
    if (isObject(v)) for (Record *h = g->slots[slotOf(g, JS_VALUE_GET_PTR(v))]; h; h = h->chain) if (JS_VALUE_GET_PTR(h->v) == JS_VALUE_GET_PTR(v)) {
        h->thread = pthread_self();
        JS_FreeValueRT(g->rt, v);
        return h;
    }
    if (g->count >= g->limit) { sweep(g); g->limit = g->count * 2 < 512 ? 512 : g->count * 2; }
    Record *h = zalloc(sizeof *h);
    h->v = v; h->group = g; h->context = c; h->thread = pthread_self();
    h->next = g->all; g->all = h; g->count++;
    if (isObject(v)) {
        if (g->objects >= g->slotCount) {
            size_t count = g->slotCount * 2; Record **old = g->slots; const size_t had = g->slotCount;
            g->slots = zalloc(count * sizeof *g->slots); g->slotCount = count;
            for (size_t i = 0; i < had; i++) for (Record *o = old[i], *n; o; o = n) { n = o->chain; size_t s = slotOf(g, JS_VALUE_GET_PTR(o->v)); o->chain = g->slots[s]; g->slots[s] = o; }
            free(old);
        }
        size_t s = slotOf(g, JS_VALUE_GET_PTR(v)); h->chain = g->slots[s]; g->slots[s] = h; g->objects++;
    }
    return h;
}
static Record *handleOfConst(Context *c, JSValueConst v) { return handleOf(c, JS_DupValue(c->js, v)); }
static JSValue valueOf(JSValueRef h) { return h ? h->v : JS_NULL; } // (JavaScriptCore takes a null pointer for null)

static Context *enter(JSContextRef ctx) {
    Context *c = (Context *) ctx;
    pthread_mutex_lock(&c->group->lock);
    if (c->group->depth++ == 0) JS_UpdateStackTop(c->group->rt); // (another thread may have been here last)
    return c;
}
static void leave(Context *c) { c->group->depth--; pthread_mutex_unlock(&c->group->lock); }

// ---------------------------------------------------------------------------------------------------------------------------------- strings
static JSStringRef newString(size_t length) { JSStringRef s = zalloc(sizeof *s); s->refs = 1; s->length = length; s->chars = zalloc((length + 1) * sizeof(JSChar)); return s; }
JSStringRef JSStringCreateWithCharacters(const JSChar *p, size_t n) { JSStringRef s = newString(n); if (n) memcpy(s->chars, p, n * sizeof(JSChar)); return s; }
JSStringRef JSStringCreateWithUTF8CString(const char *text) {
    if (text == NULL) return newString(0);
    const unsigned char *p = (const unsigned char *) text; size_t n = strlen(text), k = 0;
    JSStringRef s = newString(n);
    for (size_t i = 0; i < n;) {
        unsigned char b = p[i]; unsigned c = b, more = b < 0x80 ? 0 : b >= 0xC2 && b < 0xE0 ? 1 : b >= 0xE0 && b < 0xF0 ? 2 : b >= 0xF0 && b < 0xF5 ? 3 : 9;
        if (more == 9 || i + more >= n + (more == 0)) { s->chars[k++] = 0xFFFD; i++; continue; }
        if (more) c = b & (0x3F >> more);
        unsigned j = 1;
        for (; j <= more && (p[i + j] & 0xC0) == 0x80; j++) c = c << 6 | (p[i + j] & 0x3F);
        if (j <= more) { s->chars[k++] = 0xFFFD; i++; continue; }
        i += more + 1;
        if (c >= 0x10000) { c -= 0x10000; s->chars[k++] = (JSChar) (0xD800 | c >> 10); s->chars[k++] = (JSChar) (0xDC00 | (c & 0x3FF)); } else s->chars[k++] = (JSChar) c;
    }
    s->length = k;
    return s;
}
JSStringRef JSStringRetain(JSStringRef s) { if (s) __atomic_add_fetch(&s->refs, 1, __ATOMIC_RELAXED); return s; }
void JSStringRelease(JSStringRef s) { if (s && __atomic_sub_fetch(&s->refs, 1, __ATOMIC_ACQ_REL) == 0) { free(s->chars); free(s); } }
size_t JSStringGetLength(JSStringRef s) { return s ? s->length : 0; }
const JSChar *JSStringGetCharactersPtr(JSStringRef s) { return s ? s->chars : NULL; }
size_t JSStringGetMaximumUTF8CStringSize(JSStringRef s) { return s ? s->length * 3 + 1 : 1; }
// All of it into a buffer of its own, or as many whole characters as fit.
size_t JSStringGetUTF8CString(JSStringRef s, char *to, size_t room) {
    if (to == NULL || room == 0) return 0;
    size_t k = 0;
    for (size_t i = 0; s && i < s->length; i++) {
        unsigned c = s->chars[i]; unsigned char b[4]; size_t n;
        if (c >= 0xD800 && c < 0xDC00 && i + 1 < s->length && s->chars[i + 1] >= 0xDC00 && s->chars[i + 1] < 0xE000) c = 0x10000 + ((c - 0xD800) << 10) + (s->chars[++i] - 0xDC00);
        else if (c >= 0xD800 && c < 0xE000) c = 0xFFFD;
        if (c < 0x80) { b[0] = (unsigned char) c; n = 1; }
        else if (c < 0x800) { b[0] = (unsigned char) (0xC0 | c >> 6); b[1] = 0x80 | (c & 63); n = 2; }
        else if (c < 0x10000) { b[0] = (unsigned char) (0xE0 | c >> 12); b[1] = 0x80 | (c >> 6 & 63); b[2] = 0x80 | (c & 63); n = 3; }
        else { b[0] = (unsigned char) (0xF0 | c >> 18); b[1] = 0x80 | (c >> 12 & 63); b[2] = 0x80 | (c >> 6 & 63); b[3] = 0x80 | (c & 63); n = 4; }
        if (k + n + 1 > room) break;
        memcpy(to + k, b, n); k += n;
    }
    to[k] = 0;
    return k + 1;
}
bool JSStringIsEqual(JSStringRef a, JSStringRef b) { return a == b || (a && b && a->length == b->length && memcmp(a->chars, b->chars, a->length * sizeof(JSChar)) == 0); }
bool JSStringIsEqualToUTF8CString(JSStringRef a, const char *b) { JSStringRef s = JSStringCreateWithUTF8CString(b); bool r = JSStringIsEqual(a, s); JSStringRelease(s); return r; }
#ifdef __APPLE__
JSStringRef JSStringCreateWithCFString(CFStringRef t) {
    CFIndex n = t ? CFStringGetLength(t) : 0;
    JSStringRef s = newString((size_t) n);
    if (n) CFStringGetCharacters(t, CFRangeMake(0, n), s->chars);
    return s;
}
CFStringRef JSStringCopyCFString(CFAllocatorRef a, JSStringRef s) { return CFStringCreateWithCharacters(a, s ? s->chars : NULL, s ? (CFIndex) s->length : 0); }
#endif
static char *copyUTF8(JSStringRef s, size_t *length) { size_t room = JSStringGetMaximumUTF8CStringSize(s); char *t = zalloc(room); size_t n = JSStringGetUTF8CString(s, t, room); if (length) *length = n - 1; return t; }
static JSValue stringValue(JSContext *js, JSStringRef s) { return JS_NewStringUTF16(js, s ? s->chars : NULL, s ? s->length : 0); }
// NULL with an exception waiting in js.
static JSStringRef copyString(JSContext *js, JSValueConst v) {
    size_t n = 0; const uint16_t *p = JS_ToCStringLenUTF16(js, &n, v);
    if (p == NULL) return NULL;
    JSStringRef s = JSStringCreateWithCharacters(p, n);
    JS_FreeCStringUTF16(js, p);
    return s;
}
static JSAtom atomOf(JSContext *js, JSStringRef s) { JSValue v = stringValue(js, s); JSAtom a = JS_ValueToAtom(js, v); JS_FreeValue(js, v); return a; }
static JSStringRef stringOfAtom(JSContext *js, JSAtom a) { JSValue v = JS_AtomToString(js, a); JSStringRef s = copyString(js, v); JS_FreeValue(js, v); if (!s) { JS_FreeValue(js, JS_GetException(js)); s = newString(0); } return s; }

// ---------------------------------------------------------------------------------------------------------------------------------- exceptions
// Errors of JavaScriptCore know where they come from (line, column, sourceURL): the Scripter shows the line. QuickJS has it as text in the stack.
static void placeError(JSContext *js, JSValueConst e) {
    if (!JS_IsError(e)) return;
    JSAtom line = JS_NewAtom(js, "line"); int has = JS_HasProperty(js, e, line);
    if (has == 0) {
        JSValue stack = JS_GetPropertyStr(js, e, "stack"); const char *t = JS_IsString(stack) ? JS_ToCString(js, stack) : NULL;
        const char *end = t ? strchr(t, '\n') : NULL; if (t && !end) end = t + strlen(t);
        const char *p = end; int numbers[2] = {0, 0}, n = 0;
        while (t && p > t && n < 2) { // "    at name (file:line:column)" or "    at file:line:column", from the end
            const char *q = p; while (q > t && (q[-1] == ')' || q[-1] == ' ')) q--;
            const char *d = q; while (d > t && d[-1] >= '0' && d[-1] <= '9') d--;
            if (d == q || d == t || d[-1] != ':') break;
            numbers[n++] = atoi(d); p = d - 1;
        }
        const int l = n == 2 ? numbers[1] : n == 1 ? numbers[0] : 0, col = n == 2 ? numbers[0] : 0;
        if (l > 0) {
            JS_DefinePropertyValueStr(js, e, "line", JS_NewInt32(js, l), JS_PROP_CONFIGURABLE | JS_PROP_WRITABLE);
            JS_DefinePropertyValueStr(js, e, "column", JS_NewInt32(js, col), JS_PROP_CONFIGURABLE | JS_PROP_WRITABLE);
            const char *s = p; while (s > t && s[-1] != '(' && s[-1] != ' ') s--;
            if (p > s) JS_DefinePropertyValueStr(js, e, "sourceURL", JS_NewStringLen(js, s, (size_t) (p - s)), JS_PROP_CONFIGURABLE | JS_PROP_WRITABLE);
        }
        if (t) JS_FreeCString(js, t);
        JS_FreeValue(js, stack);
    }
    JS_FreeAtom(js, line);
    if (JS_HasException(js)) JS_FreeValue(js, JS_GetException(js));
}
static void tell(Context *c, JSValueRef *exception) { // the exception that waits goes to the caller
    JSValue e = JS_GetException(c->js);
    placeError(c->js, e);
    Record *h = handleOf(c, e);
    if (exception) *exception = h;
}
static JSValueRef result(Context *c, JSValue v, JSValueRef *exception) {
    if (JS_IsException(v)) { tell(c, exception); return NULL; }
    return handleOf(c, v);
}

// ---------------------------------------------------------------------------------------------------------------------------------- classes
typedef struct { const JSStaticValue *value; const JSStaticFunction *function; } Entry;
static Entry *sEntries[4096]; static int sEntryCount; static pthread_mutex_t sEntryLock = PTHREAD_MUTEX_INITIALIZER; // (blocks of 256, never moved)
static Entry *entryAt(int i) { return &sEntries[i >> 8][i & 255]; }
static int newEntry(const JSStaticValue *v, const JSStaticFunction *f) {
    pthread_mutex_lock(&sEntryLock);
    int i = sEntryCount++;
    if (i >> 8 >= 4096) abort();
    if (!sEntries[i >> 8]) sEntries[i >> 8] = zalloc(256 * sizeof(Entry));
    *entryAt(i) = (Entry) {v, f};
    pthread_mutex_unlock(&sEntryLock);
    return i;
}
JSClassRef JSClassCreate(const JSClassDefinition *def) {
    Class *k = zalloc(sizeof *k); k->refs = 1; k->def = *def; // (as in JavaScriptCore the texts of the caller are not needed any longer)
    k->def.className = strdup(def->className ? def->className : "");
    if (def->parentClass) JSClassRetain(def->parentClass);
    const JSStaticValue *v = def->staticValues; const JSStaticFunction *f = def->staticFunctions;
    for (; v && v->name; v++) { JSStaticValue *own = zalloc(sizeof *own); *own = *v; own->name = strdup(v->name); int e = newEntry(own, NULL); if (k->values++ == 0) k->firstValue = e; else if (e != k->firstValue + k->values - 1) abort(); }
    for (; f && f->name; f++) { JSStaticFunction *own = zalloc(sizeof *own); *own = *f; own->name = strdup(f->name); int e = newEntry(NULL, own); if (k->functions++ == 0) k->firstFunction = e; else if (e != k->firstFunction + k->functions - 1) abort(); }
    k->hooks = def->hasProperty || def->getProperty || def->setProperty || def->deleteProperty || def->getPropertyNames || (def->parentClass && ((Class *) def->parentClass)->hooks);
    return k;
}
JSClassRef JSClassRetain(JSClassRef k) { if (k) __atomic_add_fetch(&k->refs, 1, __ATOMIC_RELAXED); return k; }
void JSClassRelease(JSClassRef k) {
    if (!k || __atomic_sub_fetch(&k->refs, 1, __ATOMIC_ACQ_REL)) return;
    JSClassRelease(k->def.parentClass); free((char *) k->def.className); free(k); // (its entries stay: functions made of them may)
}
static int hasInGroup(Class *k, size_t offset) { for (; k; k = k->def.parentClass) if (*(void **) ((char *) &k->def + offset)) return 1; return 0; }
#define HAS(k, what) hasInGroup(k, offsetof(JSClassDefinition, what))

static Object *objectOf(Group *g, JSValueConst v) {
    if (!isObject(v)) return NULL;
    JSClassID id = JS_GetClassID(v);
    for (int i = 0; i < 4; i++) if (id == g->ids[i]) return JS_GetOpaque(v, id);
    return NULL;
}
static Context *contextOf(JSContext *js) { return JS_GetContextOpaque(js); }

// What a callback returned: its value, or its exception thrown.
static JSValue fromCallback(Context *c, JSValueRef r, JSValueRef exception) {
    if (exception) return JS_Throw(c->js, JS_DupValue(c->js, exception->v));
    return r ? JS_DupValue(c->js, r->v) : JS_UNDEFINED;
}
// Callbacks run without the group's lock given up (JavaScriptCore does give it up): another thread waits meanwhile.
static JSObjectRef selfOf(Context *c, JSValueConst self) { return JS_IsUndefined(self) || JS_IsNull(self) ? c->global : handleOfConst(c, self); }
#define ARGUMENTS(c, argc, argv) JSValueRef small[8], *args = argc > 8 ? zalloc((size_t) argc * sizeof *args) : small; for (int i = 0; i < argc; i++) args[i] = handleOfConst(c, argv[i])

static JSValue callStatic(JSContext *js, JSValueConst self, int argc, JSValueConst *argv, int magic, JSValueConst *data) {
    Context *c = contextOf(js); JSValueRef exception = NULL;
    JSObjectRef object = selfOf(c, self);
    ARGUMENTS(c, argc, argv);
    JSValueRef r = entryAt(magic)->function->callAsFunction(c, handleOfConst(c, data[0]), object, (size_t) argc, args, &exception);
    if (args != small) free(args);
    return fromCallback(c, r, exception);
}
static JSValue getStatic(JSContext *js, JSValueConst self, int argc, JSValueConst *argv, int magic, JSValueConst *data) {
    Context *c = contextOf(js); JSValueRef exception = NULL; const JSStaticValue *v = entryAt(magic)->value;
    JSStringRef name = JSStringCreateWithUTF8CString(v->name);
    JSValueRef r = v->getProperty ? v->getProperty(c, selfOf(c, self), name, &exception) : NULL;
    JSStringRelease(name);
    return fromCallback(c, r, exception);
}
static JSValue setStatic(JSContext *js, JSValueConst self, int argc, JSValueConst *argv, int magic, JSValueConst *data) {
    Context *c = contextOf(js); JSValueRef exception = NULL; const JSStaticValue *v = entryAt(magic)->value;
    JSStringRef name = JSStringCreateWithUTF8CString(v->name);
    if (v->setProperty && argc) v->setProperty(c, selfOf(c, self), name, handleOfConst(c, argv[0]), &exception);
    JSStringRelease(name);
    return fromCallback(c, NULL, exception);
}
static int flagsOf(JSPropertyAttributes a) { return (a & kJSPropertyAttributeReadOnly ? 0 : JS_PROP_WRITABLE) | (a & kJSPropertyAttributeDontEnum ? 0 : JS_PROP_ENUMERABLE) | (a & kJSPropertyAttributeDontDelete ? 0 : JS_PROP_CONFIGURABLE); }
static void addFunctions(Context *c, JSValueConst to, Class *k) {
    for (int i = 0; i < k->functions; i++) {
        const JSStaticFunction *f = entryAt(k->firstFunction + i)->function;
        if (!f->callAsFunction) continue;
        JSValueConst none = JS_UNDEFINED;
        JS_DefinePropertyValueStr(c->js, to, f->name, JS_NewCFunctionData2(c->js, callStatic, f->name, 0, k->firstFunction + i, 1, &none), flagsOf(f->attributes));
    }
}
static void addValues(Context *c, JSValueConst to, Class *k) {
    if (k->def.parentClass) addValues(c, to, k->def.parentClass);
    for (int i = 0; i < k->values; i++) {
        const JSStaticValue *v = entryAt(k->firstValue + i)->value;
        JSAtom a = JS_NewAtom(c->js, v->name);
        JSValue get = JS_NewCFunctionData2(c->js, getStatic, v->name, 0, k->firstValue + i, 0, NULL);
        JSValue set = v->setProperty && !(v->attributes & kJSPropertyAttributeReadOnly) ? JS_NewCFunctionData2(c->js, setStatic, v->name, 1, k->firstValue + i, 0, NULL) : JS_UNDEFINED;
        JS_DefinePropertyGetSet(c->js, to, a, get, set, flagsOf(v->attributes) & ~JS_PROP_WRITABLE);
        JS_FreeAtom(c->js, a);
    }
}
static JSValue callHasInstance(JSContext *js, JSValueConst self, int argc, JSValueConst *argv, int magic, JSValueConst *data) {
    Context *c = contextOf(js); JSValueRef exception = NULL; Object *o = objectOf(c->group, self); bool yes = false;
    for (Class *k = o ? o->cls : NULL; k; k = k->def.parentClass) if (k->def.hasInstance) { yes = k->def.hasInstance(c, handleOfConst(c, self), argc ? handleOfConst(c, argv[0]) : &c->group->fixed[0], &exception); break; }
    return exception ? fromCallback(c, NULL, exception) : JS_NewBool(js, yes);
}
static JSValue callConvert(JSContext *js, JSValueConst self, int argc, JSValueConst *argv, int magic, JSValueConst *data) {
    Context *c = contextOf(js); JSValueRef exception = NULL, r = NULL; Object *o = objectOf(c->group, self);
    const char *hint = argc ? JS_ToCString(js, argv[0]) : NULL; const int text = hint && strcmp(hint, "string") == 0;
    if (hint) JS_FreeCString(js, hint);
    for (Class *k = o ? o->cls : NULL; k && !r && !exception; k = k->def.parentClass) if (k->def.convertToType) r = k->def.convertToType(c, handleOfConst(c, self), text ? kJSTypeString : kJSTypeNumber, &exception);
    if (r || exception) return fromCallback(c, r, exception);
    static const char *const names[2][2] = {{"valueOf", "toString"}, {"toString", "valueOf"}}; // as without
    for (int i = 0; i < 2; i++) {
        JSValue f = JS_GetPropertyStr(js, self, names[text][i]);
        if (JS_IsFunction(js, f)) { JSValue v = JS_Call(js, f, self, 0, NULL); JS_FreeValue(js, f); if (JS_IsException(v) || !isObject(v)) return v; JS_FreeValue(js, v); } else JS_FreeValue(js, f);
    }
    return JS_ThrowTypeError(js, "No default value");
}
// The prototype of a class in a context (borrowed): its functions, and behind it the one of its parent.
static JSValue prototypeOf(Context *c, Class *k) {
    if (!k) return JS_UNDEFINED;
    for (Prototype *p = c->prototypes; p; p = p->next) if (p->cls == k) return p->v;
    JSValue parent = k->def.parentClass ? prototypeOf(c, k->def.parentClass) : JS_UNDEFINED;
    JSValue v = JS_IsUndefined(parent) ? JS_NewObject(c->js) : JS_NewObjectProto(c->js, parent);
    addFunctions(c, v, k);
    if (k->def.className[0]) JS_DefinePropertyValue(c->js, v, c->toStringTag, JS_NewString(c->js, k->def.className), JS_PROP_CONFIGURABLE); // "[object Name]"
    if (k->def.hasInstance) JS_DefinePropertyValue(c->js, v, c->hasInstance, JS_NewCFunctionData2(c->js, callHasInstance, "[Symbol.hasInstance]", 1, 0, 0, NULL), JS_PROP_CONFIGURABLE);
    if (k->def.convertToType) JS_DefinePropertyValue(c->js, v, c->toPrimitive, JS_NewCFunctionData2(c->js, callConvert, "[Symbol.toPrimitive]", 1, 0, 0, NULL), JS_PROP_CONFIGURABLE);
    Prototype *p = zalloc(sizeof *p); p->cls = JSClassRetain(k); p->v = v; p->next = c->prototypes; c->prototypes = p;
    return v;
}

// objects of a class
static void finalizeObject(JSRuntime *rt, JSValueConst v) {
    Group *g = JS_GetRuntimeOpaque(rt); Object *o = objectOf(g, v);
    if (!o) return;
    // Callbacks get a record that stands for the object only here: they may ask it for its private data, no more.
    Record h; memset(&h, 0, sizeof h); h.v = v; h.group = g; h.fixed = 1;
    for (Class *k = o->cls; k; k = k->def.parentClass) if (k->def.finalize) k->def.finalize(&h);
    JSClassRelease(o->cls);
    free(o);
}
static JSValue callObject(JSContext *js, JSValueConst f, JSValueConst self, int argc, JSValueConst *argv, int flags) {
    Context *c = contextOf(js); JSValueRef exception = NULL; Object *o = objectOf(c->group, f);
    ARGUMENTS(c, argc, argv);
    JSValue r = JS_UNDEFINED; Class *k = o ? o->cls : NULL;
    if (flags & JS_CALL_FLAG_CONSTRUCTOR) {
        while (k && !k->def.callAsConstructor) k = k->def.parentClass;
        JSObjectRef made = k ? k->def.callAsConstructor(c, handleOfConst(c, f), (size_t) argc, args, &exception) : NULL;
        r = !k ? JS_ThrowTypeError(js, "not a constructor") : exception || made ? fromCallback(c, made, exception) : JS_ThrowTypeError(js, "the constructor returned no object");
    } else {
        while (k && !k->def.callAsFunction) k = k->def.parentClass;
        r = k ? fromCallback(c, k->def.callAsFunction(c, handleOfConst(c, f), selfOf(c, self), (size_t) argc, args, &exception), NULL) : JS_ThrowTypeError(js, "not a function");
        if (exception) { JS_FreeValue(js, r); r = fromCallback(c, NULL, exception); }
    }
    if (args != small) free(args);
    return r;
}
// Hooks for properties: asked before the object's own ones, as in JavaScriptCore.
static int hookGet(JSContext *js, JSPropertyDescriptor *desc, JSValueConst obj, JSAtom prop) {
    Context *c = contextOf(js); Object *o = objectOf(c->group, obj);
    JSValue key = JS_AtomToValue(js, prop); const int symbol = JS_IsSymbol(key); JS_FreeValue(js, key);
    if (!o || symbol) return 0;
    JSStringRef name = stringOfAtom(js, prop); int found = 0;
    for (Class *k = o->cls; k && !found; k = k->def.parentClass) {
        JSValueRef exception = NULL, v = NULL;
        if (k->def.hasProperty && !k->def.hasProperty(c, handleOfConst(c, obj), name)) continue;
        if (k->def.getProperty) v = k->def.getProperty(c, handleOfConst(c, obj), name, &exception);
        if (exception) { fromCallback(c, NULL, exception); found = -1; break; }
        if (!v && !k->def.hasProperty) continue;
        found = 1;
        if (desc) { desc->flags = JS_PROP_C_W_E; desc->value = v ? JS_DupValue(js, v->v) : JS_UNDEFINED; desc->getter = desc->setter = JS_UNDEFINED; }
    }
    JSStringRelease(name);
    return found;
}
static int hookDefine(JSContext *js, JSValueConst obj, JSAtom prop, JSValueConst val, JSValueConst getter, JSValueConst setter, int flags) {
    Context *c = contextOf(js); Object *o = objectOf(c->group, obj);
    JSValue key = JS_AtomToValue(js, prop); const int symbol = JS_IsSymbol(key); JS_FreeValue(js, key);
    if (o && !symbol && flags & JS_PROP_HAS_VALUE) {
        JSStringRef name = stringOfAtom(js, prop); JSValueRef exception = NULL; bool done = false;
        for (Class *k = o->cls; k && !done && !exception; k = k->def.parentClass) if (k->def.setProperty) done = k->def.setProperty(c, handleOfConst(c, obj), name, handleOfConst(c, val), &exception);
        JSStringRelease(name);
        if (exception) { fromCallback(c, NULL, exception); return -1; }
        if (done) return 1;
    }
    return JS_DefineProperty(js, obj, prop, val, getter, setter, flags | JS_PROP_NO_EXOTIC);
}
static int hookSet(JSContext *js, JSValueConst obj, JSAtom prop, JSValueConst val, JSValueConst receiver, int flags) {
    Context *c = contextOf(js); Object *o = objectOf(c->group, obj);
    JSValue key = JS_AtomToValue(js, prop); const int symbol = JS_IsSymbol(key); JS_FreeValue(js, key);
    if (o && !symbol) {
        JSStringRef name = stringOfAtom(js, prop); JSValueRef exception = NULL; bool done = false;
        for (Class *k = o->cls; k && !done && !exception; k = k->def.parentClass) if (k->def.setProperty) done = k->def.setProperty(c, handleOfConst(c, obj), name, handleOfConst(c, val), &exception);
        JSStringRelease(name);
        if (exception) { fromCallback(c, NULL, exception); return -1; }
        if (done) return 1;
    }
    JSPropertyDescriptor d; // an accessor of the prototype, or a property of its own
    JSValue at = JS_DupValue(js, obj);
    while (isObject(at)) {
        JSValue up = JS_GetPrototype(js, at); JS_FreeValue(js, at); at = up;
        if (!isObject(at) || objectOf(c->group, at)) continue;
        int has = JS_GetOwnProperty(js, &d, at, prop);
        if (has <= 0) continue;
        JS_FreeValue(js, at);
        int r = -2;
        if (d.flags & JS_PROP_GETSET) { if (JS_IsFunction(js, d.setter)) { JSValue v = JS_Call(js, d.setter, receiver, 1, &val); r = JS_IsException(v) ? -1 : 1; JS_FreeValue(js, v); } else r = 0; }
        JS_FreeValue(js, d.value); JS_FreeValue(js, d.getter); JS_FreeValue(js, d.setter);
        if (r != -2) return r;
        at = JS_UNDEFINED;
    }
    JS_FreeValue(js, at);
    return JS_DefineProperty(js, obj, prop, val, JS_UNDEFINED, JS_UNDEFINED, JS_PROP_C_W_E | JS_PROP_HAS_CONFIGURABLE | JS_PROP_HAS_WRITABLE | JS_PROP_HAS_ENUMERABLE | JS_PROP_HAS_VALUE | JS_PROP_NO_EXOTIC);
}
static int hookDelete(JSContext *js, JSValueConst obj, JSAtom prop) {
    Context *c = contextOf(js); Object *o = objectOf(c->group, obj); JSStringRef name = stringOfAtom(js, prop); JSValueRef exception = NULL; bool done = false;
    for (Class *k = o ? o->cls : NULL; k && !done && !exception; k = k->def.parentClass) if (k->def.deleteProperty) done = k->def.deleteProperty(c, handleOfConst(c, obj), name, &exception);
    JSStringRelease(name);
    if (exception) { fromCallback(c, NULL, exception); return -1; }
    return 1; // (nothing of its own to delete is no failure)
}
struct OpaqueJSPropertyNameAccumulator { struct OpaqueJSPropertyNameArray list; };
static void addName(struct OpaqueJSPropertyNameArray *l, JSStringRef s) { if (l->count == l->room) l->names = realloc(l->names, (l->room = l->room * 2 + 8) * sizeof *l->names); l->names[l->count++] = s; }
void JSPropertyNameAccumulatorAddName(JSPropertyNameAccumulatorRef a, JSStringRef s) { addName(&a->list, JSStringRetain(s)); }
static int hookNames(JSContext *js, JSPropertyEnum **ptab, uint32_t *plen, JSValueConst obj) {
    Context *c = contextOf(js); Object *o = objectOf(c->group, obj); struct OpaqueJSPropertyNameAccumulator a; memset(&a, 0, sizeof a);
    for (Class *k = o ? o->cls : NULL; k; k = k->def.parentClass) if (k->def.getPropertyNames) k->def.getPropertyNames(c, handleOfConst(c, obj), &a);
    *ptab = js_malloc(js, (a.list.count + 1) * sizeof **ptab); *plen = 0;
    for (size_t i = 0; i < a.list.count; i++) { if (*ptab) { (*ptab)[*plen].atom = atomOf(js, a.list.names[i]); (*ptab)[(*plen)++].is_enumerable = true; } JSStringRelease(a.list.names[i]); }
    free(a.list.names);
    return *ptab ? 0 : -1;
}
static JSClassExoticMethods sHooks = {.get_own_property = hookGet, .get_own_property_names = hookNames, .delete_property = hookDelete, .define_own_property = hookDefine, .set_property = hookSet};

// ---------------------------------------------------------------------------------------------------------------------------------- groups and contexts
JSContextGroupRef JSContextGroupCreate(void) {
    Group *g = zalloc(sizeof *g); g->refs = 1; g->limit = 512; g->slotCount = 256; g->slots = zalloc(g->slotCount * sizeof *g->slots);
    pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE); pthread_mutex_init(&g->lock, &a); pthread_mutexattr_destroy(&a);
    g->rt = JS_NewRuntime();
    if (!g->rt) abort();
    JS_SetRuntimeOpaque(g->rt, g);
    JS_SetMaxStackSize(g->rt, 256 * 1024); // (audio threads have small stacks; deeper recursion throws a RangeError)
    JSClassDef d[4] = {{"Object", .finalizer = finalizeObject}, {"Object", .finalizer = finalizeObject, .call = callObject}, {"Object", .finalizer = finalizeObject, .exotic = &sHooks},
                       {"Object", .finalizer = finalizeObject, .call = callObject, .exotic = &sHooks}};
    for (int i = 0; i < 4; i++) { JS_NewClassID(g->rt, &g->ids[i]); JS_NewClass(g->rt, g->ids[i], &d[i]); }
    const JSValue fixed[4] = {JS_UNDEFINED, JS_NULL, JS_TRUE, JS_FALSE};
    for (int i = 0; i < 4; i++) { g->fixed[i].v = fixed[i]; g->fixed[i].group = g; g->fixed[i].fixed = 1; }
    return g;
}
JSContextGroupRef JSContextGroupRetain(JSContextGroupRef g) { __atomic_add_fetch(&((Group *) g)->refs, 1, __ATOMIC_RELAXED); return g; }
void JSContextGroupRelease(JSContextGroupRef group) {
    Group *g = (Group *) group;
    if (!g || __atomic_sub_fetch(&g->refs, 1, __ATOMIC_ACQ_REL)) return;
    JS_UpdateStackTop(g->rt);
    JS_RunGC(g->rt);
    JS_FreeRuntime(g->rt);
    for (Context *c = g->contexts, *n; c; c = n) { n = c->next; free(c); }
    pthread_mutex_destroy(&g->lock); free(g->slots); free(g);
}
static JSAtom symbolAtom(JSContext *js, const char *name) {
    JSValue global = JS_GetGlobalObject(js), all = JS_GetPropertyStr(js, global, "Symbol"), v = JS_GetPropertyStr(js, all, name); JSAtom a = JS_ValueToAtom(js, v);
    JS_FreeValue(js, v); JS_FreeValue(js, all); JS_FreeValue(js, global);
    return a;
}
JSGlobalContextRef JSGlobalContextCreateInGroup(JSContextGroupRef group, JSClassRef cls) {
    Group *g = group ? (Group *) JSContextGroupRetain(group) : (Group *) JSContextGroupCreate();
    pthread_mutex_lock(&g->lock);
    if (g->depth++ == 0) JS_UpdateStackTop(g->rt);
    Context *c = zalloc(sizeof *c); c->group = g; c->refs = 1; c->cls = JSClassRetain(cls); c->js = JS_NewContext(g->rt);
    if (!c->js) abort();
    JS_SetContextOpaque(c->js, c);
    c->next = g->contexts; g->contexts = c;
    c->toStringTag = symbolAtom(c->js, "toStringTag"); c->hasInstance = symbolAtom(c->js, "hasInstance"); c->toPrimitive = symbolAtom(c->js, "toPrimitive");
    JSValue global = JS_GetGlobalObject(c->js);
    c->global = handleOf(c, global); c->global->fixed = 1;
    // A class for the global object: its functions and values are there for every script. Hooks for properties answer what the global object itself does not know.
    if (cls) {
        for (Class *k = cls; k; k = k->def.parentClass) addFunctions(c, c->global->v, k);
        addValues(c, c->global->v, cls);
        if (cls->hooks) { JSObjectRef behind = JSObjectMake(c, cls, NULL); JSValue p = JS_GetPrototype(c->js, c->global->v); JS_SetPrototype(c->js, behind->v, p); JS_FreeValue(c->js, p); JS_SetPrototype(c->js, c->global->v, behind->v); }
        else {
            Class *chain[64]; int n = 0;
            for (Class *k = cls; k && n < 64; k = k->def.parentClass) chain[n++] = k;
            while (n--) if (chain[n]->def.initialize) chain[n]->def.initialize(c, c->global);
        }
    }
    leave(c);
    return c;
}
JSGlobalContextRef JSGlobalContextCreate(JSClassRef cls) { return JSGlobalContextCreateInGroup(NULL, cls); }
JSGlobalContextRef JSGlobalContextRetain(JSGlobalContextRef c) { __atomic_add_fetch(&c->refs, 1, __ATOMIC_RELAXED); return c; }
void JSGlobalContextRelease(JSGlobalContextRef c) {
    if (!c || __atomic_sub_fetch(&c->refs, 1, __ATOMIC_ACQ_REL)) return;
    Group *g = c->group;
    enter(c);
    if (c->cls && !c->cls->hooks) for (Class *k = c->cls; k; k = k->def.parentClass) if (k->def.finalize) k->def.finalize(c->global);
    // Its records go with it, protected or not.
    for (Record **at = &g->all; *at;) { Record *h = *at; if (h->context == c) { *at = h->next; forget(g, h); at = &g->all; } else at = &h->next; }
    for (Prototype *p = c->prototypes, *n; p; p = n) { n = p->next; JS_FreeValue(c->js, p->v); JSClassRelease(p->cls); free(p); }
    JS_FreeAtom(c->js, c->toStringTag); JS_FreeAtom(c->js, c->hasInstance); JS_FreeAtom(c->js, c->toPrimitive);
    JS_FreeContext(c->js);
    JS_RunGC(g->rt);
    c->global = &g->fixed[0]; // (functions of it that another context of the group still has may be called: the record goes with the group)
    JSClassRelease(c->cls); c->cls = NULL; JSStringRelease(c->name); c->name = NULL;
    leave(c);
    JSContextGroupRelease(g);
}
JSObjectRef JSContextGetGlobalObject(JSContextRef c) { return ((Context *) c)->global; }
JSContextGroupRef JSContextGetGroup(JSContextRef c) { return c->group; }
JSGlobalContextRef JSContextGetGlobalContext(JSContextRef c) { return (Context *) c; }
JSStringRef JSGlobalContextCopyName(JSGlobalContextRef c) { return JSStringRetain(c->name); }
void JSGlobalContextSetName(JSGlobalContextRef c, JSStringRef s) { JSStringRetain(s); JSStringRelease(c->name); c->name = s; }
void *LBJSContextGetOwner(JSContextRef c) { return c->owner; }
void LBJSContextSetOwner(JSContextRef c, void *owner) { ((Context *) c)->owner = owner; }

// ---------------------------------------------------------------------------------------------------------------------------------- scripts
static void runJobs(Context *c) { // promises go on when the outermost call is done
    JSContext *js;
    if (c->group->depth == 1) while (JS_IsJobPending(c->group->rt)) if (JS_ExecutePendingJob(c->group->rt, &js) < 0) JS_FreeValue(js, JS_GetException(js));
}
static JSValue evaluate(Context *c, JSStringRef script, JSObjectRef self, JSStringRef url, int line, int flags) {
    size_t n; char *text = copyUTF8(script, &n), *file = url ? copyUTF8(url, NULL) : NULL;
    JSEvalOptions o = {JS_EVAL_OPTIONS_VERSION, JS_EVAL_TYPE_GLOBAL | flags, file && file[0] ? file : "script", line > 0 ? line : 1};
    JSValue v = self ? JS_EvalThis2(c->js, self->v, text, n, &o) : JS_Eval2(c->js, text, n, &o);
    free(text); free(file);
    return v;
}
JSValueRef JSEvaluateScript(JSContextRef ctx, JSStringRef script, JSObjectRef self, JSStringRef url, int line, JSValueRef *exception) {
    Context *c = enter(ctx);
    JSValueRef r = result(c, evaluate(c, script, self, url, line, 0), exception);
    runJobs(c); leave(c);
    return r;
}
bool JSCheckScriptSyntax(JSContextRef ctx, JSStringRef script, JSStringRef url, int line, JSValueRef *exception) {
    Context *c = enter(ctx);
    JSValue v = evaluate(c, script, NULL, url, line, JS_EVAL_FLAG_COMPILE_ONLY); const bool ok = !JS_IsException(v);
    if (ok) JS_FreeValue(c->js, v); else tell(c, exception);
    leave(c);
    return ok;
}
void JSGarbageCollect(JSContextRef ctx) { if (!ctx) return; Context *c = enter(ctx); sweep(c->group); JS_RunGC(c->group->rt); leave(c); }

// ---------------------------------------------------------------------------------------------------------------------------------- values
JSType JSValueGetType(JSContextRef ctx, JSValueRef r) {
    JSValue v = valueOf(r); const int t = JS_VALUE_GET_TAG(v);
    if (JS_IsNumber(v)) return kJSTypeNumber;
    if (JS_IsString(v)) return kJSTypeString;
    if (JS_IsBigInt(v)) return kJSTypeBigInt;
    return t == JS_TAG_UNDEFINED ? kJSTypeUndefined : t == JS_TAG_NULL ? kJSTypeNull : t == JS_TAG_BOOL ? kJSTypeBoolean : t == JS_TAG_SYMBOL ? kJSTypeSymbol : kJSTypeObject;
}
#define IS(name, type) bool JSValueIs##name(JSContextRef c, JSValueRef v) { return JSValueGetType(c, v) == kJSType##type; }
IS(Undefined, Undefined) IS(Null, Null) IS(Boolean, Boolean) IS(Number, Number) IS(String, String) IS(Symbol, Symbol) IS(Object, Object)
bool JSValueIsArray(JSContextRef c, JSValueRef v) { return JS_IsArray(valueOf(v)); }
bool JSValueIsDate(JSContextRef c, JSValueRef v) { return JS_IsDate(valueOf(v)); }
bool JSValueIsObjectOfClass(JSContextRef ctx, JSValueRef v, JSClassRef cls) {
    Class *k = NULL;
    if (v && v == ((Context *) ctx)->global) k = ctx->cls; else { Object *o = objectOf(ctx->group, valueOf(v)); if (o) k = o->cls; }
    for (; k; k = k->def.parentClass) if (k == cls) return true;
    return false;
}
bool JSValueIsStrictEqual(JSContextRef ctx, JSValueRef a, JSValueRef b) { Context *c = enter(ctx); bool r = JS_IsStrictEqual(c->js, valueOf(a), valueOf(b)); leave(c); return r; }
bool JSValueIsEqual(JSContextRef ctx, JSValueRef a, JSValueRef b, JSValueRef *exception) { Context *c = enter(ctx); int r = JS_IsEqual(c->js, valueOf(a), valueOf(b)); if (r < 0) tell(c, exception); leave(c); return r > 0; }
bool JSValueIsInstanceOfConstructor(JSContextRef ctx, JSValueRef v, JSObjectRef f, JSValueRef *exception) { Context *c = enter(ctx); int r = JS_IsInstanceOf(c->js, valueOf(v), valueOf(f)); if (r < 0) tell(c, exception); leave(c); return r > 0; }
JSValueRef JSValueMakeUndefined(JSContextRef c) { return &c->group->fixed[0]; }
JSValueRef JSValueMakeNull(JSContextRef c) { return &c->group->fixed[1]; }
JSValueRef JSValueMakeBoolean(JSContextRef c, bool v) { return &c->group->fixed[v ? 2 : 3]; }
JSValueRef JSValueMakeNumber(JSContextRef ctx, double d) { Context *c = enter(ctx); JSValueRef r = handleOf(c, JS_NewNumber(c->js, d)); leave(c); return r; }
JSValueRef JSValueMakeString(JSContextRef ctx, JSStringRef s) { Context *c = enter(ctx); JSValueRef r = handleOf(c, stringValue(c->js, s)); leave(c); return r; }
JSValueRef JSValueMakeSymbol(JSContextRef ctx, JSStringRef s) { Context *c = enter(ctx); char *t = copyUTF8(s, NULL); JSValueRef r = handleOf(c, JS_NewSymbol(c->js, t, false)); free(t); leave(c); return r; }
JSValueRef JSValueMakeFromJSONString(JSContextRef ctx, JSStringRef s) {
    Context *c = enter(ctx); size_t n; char *t = copyUTF8(s, &n); JSValue v = JS_ParseJSON(c->js, t, n, "JSON"); free(t);
    JSValueRef r = NULL;
    if (JS_IsException(v)) JS_FreeValue(c->js, JS_GetException(c->js)); else r = handleOf(c, v);
    leave(c);
    return r;
}
JSStringRef JSValueCreateJSONString(JSContextRef ctx, JSValueRef v, unsigned indent, JSValueRef *exception) {
    Context *c = enter(ctx); JSValue space = JS_NewInt32(c->js, (int) indent), t = JS_JSONStringify(c->js, valueOf(v), JS_UNDEFINED, space); JSStringRef s = NULL;
    if (JS_IsException(t)) tell(c, exception); else if (!JS_IsUndefined(t)) s = copyString(c->js, t);
    JS_FreeValue(c->js, t); leave(c);
    return s;
}
bool JSValueToBoolean(JSContextRef ctx, JSValueRef v) { Context *c = enter(ctx); int r = JS_ToBool(c->js, valueOf(v)); leave(c); return r > 0; }
double JSValueToNumber(JSContextRef ctx, JSValueRef v, JSValueRef *exception) { Context *c = enter(ctx); double d = NAN; if (JS_ToFloat64(c->js, &d, valueOf(v)) < 0) { tell(c, exception); d = NAN; } leave(c); return d; }
JSStringRef JSValueToStringCopy(JSContextRef ctx, JSValueRef v, JSValueRef *exception) { Context *c = enter(ctx); JSStringRef s = copyString(c->js, valueOf(v)); if (!s) tell(c, exception); leave(c); return s; }
JSObjectRef JSValueToObject(JSContextRef ctx, JSValueRef v, JSValueRef *exception) {
    if (v && isObject(v->v)) return (JSObjectRef) v;
    Context *c = enter(ctx); JSObjectRef r = NULL;
    if (JSValueIsUndefined(ctx, v) || JSValueIsNull(ctx, v)) { JS_ThrowTypeError(c->js, "%s is not an object", JSValueIsNull(ctx, v) ? "null" : "undefined"); tell(c, exception); }
    else { JSValue all = JS_GetPropertyStr(c->js, c->global->v, "Object"), o = JS_Call(c->js, all, JS_UNDEFINED, 1, (JSValueConst *) &v->v); JS_FreeValue(c->js, all); r = (JSObjectRef) result(c, o, exception); }
    leave(c);
    return r;
}
void JSValueProtect(JSContextRef ctx, JSValueRef v) { if (!v || v->fixed) return; Context *c = enter(ctx); ((Record *) v)->protects++; leave(c); }
void JSValueUnprotect(JSContextRef ctx, JSValueRef v) { if (!v || v->fixed) return; Context *c = enter(ctx); if (v->protects) { ((Record *) v)->protects--; ((Record *) v)->thread = pthread_self(); } leave(c); }

// ---------------------------------------------------------------------------------------------------------------------------------- objects
JSObjectRef JSObjectMake(JSContextRef ctx, JSClassRef cls, void *priv) {
    Context *c = enter(ctx); JSObjectRef r;
    if (!cls) r = handleOf(c, JS_NewObject(c->js));
    else {
        const int construct = HAS(cls, callAsConstructor), kind = (HAS(cls, callAsFunction) || construct ? 1 : 0) | (cls->hooks ? 2 : 0);
        JSValue proto = cls->def.attributes & kJSClassAttributeNoAutomaticPrototype ? JS_UNDEFINED : prototypeOf(c, cls);
        JSValue v = JS_IsUndefined(proto) ? JS_NewObjectClass(c->js, c->group->ids[kind]) : JS_NewObjectProtoClass(c->js, proto, c->group->ids[kind]);
        Object *o = zalloc(sizeof *o); o->cls = JSClassRetain(cls); o->priv = priv;
        JS_SetOpaque(v, o);
        if (construct) JS_SetConstructorBit(c->js, v, true);
        if (JS_IsUndefined(proto)) { JSValue all = JS_GetPropertyStr(c->js, c->global->v, "Object"), p = JS_GetPropertyStr(c->js, all, "prototype"); JS_SetPrototype(c->js, v, p); JS_FreeValue(c->js, p); JS_FreeValue(c->js, all); for (Class *k = cls; k; k = k->def.parentClass) addFunctions(c, v, k); }
        r = handleOf(c, v);
        addValues(c, v, cls);
        Class *chain[64]; int n = 0;
        for (Class *k = cls; k && n < 64; k = k->def.parentClass) chain[n++] = k;
        while (n--) if (chain[n]->def.initialize) chain[n]->def.initialize(c, r);
    }
    leave(c);
    return r;
}
// Functions and constructors without a class of the caller: classes made here.
JSObjectRef JSObjectMakeFunctionWithCallback(JSContextRef ctx, JSStringRef name, JSObjectCallAsFunctionCallback f) {
    Context *c = enter(ctx); char *t = copyUTF8(name, NULL);
    JSStaticFunction *own = zalloc(sizeof *own); own->name = strdup(t); own->callAsFunction = f;
    JSValueConst none = JS_UNDEFINED;
    JSObjectRef r = handleOf(c, JS_NewCFunctionData2(c->js, callStatic, t, 0, newEntry(NULL, own), 1, &none));
    free(t); leave(c);
    return r;
}
JSObjectRef JSObjectMakeConstructor(JSContextRef ctx, JSClassRef cls, JSObjectCallAsConstructorCallback f) {
    typedef struct { JSObjectCallAsConstructorCallback f; JSClassRef cls; } Made;
    Context *c = enter(ctx);
    JSClassDefinition d = kJSClassDefinitionEmpty; d.className = "CallbackConstructor"; d.attributes = kJSClassAttributeNoAutomaticPrototype; d.callAsConstructor = f; (void) sizeof(Made);
    // Without a callback `new` makes an object of the class.
    extern JSObjectRef LBJSPlainConstructor(JSContextRef, JSObjectRef, size_t, const JSValueRef[], JSValueRef *);
    if (!f) d.callAsConstructor = LBJSPlainConstructor;
    JSClassRef k = JSClassCreate(&d);
    JSObjectRef r = JSObjectMake(ctx, k, cls ? JSClassRetain(cls) : NULL);
    JSClassRelease(k);
    JSValue proto = cls ? JS_DupValue(c->js, prototypeOf(c, cls)) : JS_UNDEFINED;
    if (JS_IsUndefined(proto)) { JSValue all = JS_GetPropertyStr(c->js, c->global->v, "Object"); proto = JS_GetPropertyStr(c->js, all, "prototype"); JS_FreeValue(c->js, all); }
    JS_DefinePropertyValueStr(c->js, r->v, "prototype", proto, 0);
    leave(c);
    return r;
}
JSObjectRef LBJSPlainConstructor(JSContextRef c, JSObjectRef f, size_t n, const JSValueRef args[], JSValueRef *exception) { return JSObjectMake(c, JSObjectGetPrivate(f), NULL); }

static JSObjectRef construct(JSContextRef ctx, const char *name, size_t n, const JSValueRef args[], JSValueRef *exception) {
    Context *c = enter(ctx); JSValue f = JS_GetPropertyStr(c->js, c->global->v, name), *v = zalloc(n * sizeof *v);
    for (size_t i = 0; i < n; i++) v[i] = valueOf(args[i]);
    JSObjectRef r = (JSObjectRef) result(c, JS_CallConstructor(c->js, f, (int) n, v), exception);
    JS_FreeValue(c->js, f); free(v); leave(c);
    return r;
}
JSObjectRef JSObjectMakeArray(JSContextRef ctx, size_t n, const JSValueRef args[], JSValueRef *exception) {
    Context *c = enter(ctx); JSValue a = JS_NewArray(c->js);
    for (size_t i = 0; i < n; i++) JS_SetPropertyUint32(c->js, a, (uint32_t) i, JS_DupValue(c->js, valueOf(args[i])));
    JSObjectRef r = handleOf(c, a); leave(c);
    return r;
}
JSObjectRef JSObjectMakeDate(JSContextRef c, size_t n, const JSValueRef a[], JSValueRef *e) { return construct(c, "Date", n, a, e); }
JSObjectRef JSObjectMakeError(JSContextRef c, size_t n, const JSValueRef a[], JSValueRef *e) { return construct(c, "Error", n, a, e); }
JSObjectRef JSObjectMakeRegExp(JSContextRef c, size_t n, const JSValueRef a[], JSValueRef *e) { return construct(c, "RegExp", n, a, e); }
JSObjectRef JSObjectMakeDeferredPromise(JSContextRef ctx, JSObjectRef *resolve, JSObjectRef *reject, JSValueRef *exception) {
    Context *c = enter(ctx); JSValue both[2]; JSValue p = JS_NewPromiseCapability(c->js, both);
    JSObjectRef r = (JSObjectRef) result(c, p, exception);
    if (r) { JSObjectRef a = handleOf(c, both[0]), b = handleOf(c, both[1]); if (resolve) *resolve = a; if (reject) *reject = b; }
    leave(c);
    return r;
}
JSObjectRef JSObjectMakeFunction(JSContextRef ctx, JSStringRef name, unsigned n, const JSStringRef names[], JSStringRef body, JSStringRef url, int line, JSValueRef *exception) {
    size_t room = 64 + JSStringGetMaximumUTF8CStringSize(name) + JSStringGetMaximumUTF8CStringSize(body);
    for (unsigned i = 0; i < n; i++) room += JSStringGetMaximumUTF8CStringSize(names[i]) + 1;
    char *t = zalloc(room), *p = t; p += sprintf(p, "(function "); if (name) p += JSStringGetUTF8CString(name, p, room) - 1; else p += sprintf(p, "anonymous"); *p++ = '(';
    for (unsigned i = 0; i < n; i++) { if (i) *p++ = ','; p += JSStringGetUTF8CString(names[i], p, room - (size_t) (p - t)) - 1; }
    p += sprintf(p, ") {\n"); p += JSStringGetUTF8CString(body, p, room - (size_t) (p - t)) - 1; sprintf(p, "\n})");
    JSStringRef s = JSStringCreateWithUTF8CString(t); free(t);
    JSValueRef r = JSEvaluateScript(ctx, s, NULL, url, line, exception); JSStringRelease(s);
    return (JSObjectRef) r;
}
JSValueRef JSObjectGetPrototype(JSContextRef ctx, JSObjectRef o) { Context *c = enter(ctx); JSValue p = JS_GetPrototype(c->js, valueOf(o)); JSValueRef r = JS_IsException(p) ? NULL : handleOf(c, p); leave(c); return r; }
void JSObjectSetPrototype(JSContextRef ctx, JSObjectRef o, JSValueRef p) { Context *c = enter(ctx); if (JS_SetPrototype(c->js, valueOf(o), isObject(valueOf(p)) ? valueOf(p) : JS_NULL) < 0) JS_FreeValue(c->js, JS_GetException(c->js)); leave(c); }
bool JSObjectHasProperty(JSContextRef ctx, JSObjectRef o, JSStringRef name) {
    Context *c = enter(ctx); JSAtom a = atomOf(c->js, name); int r = JS_HasProperty(c->js, valueOf(o), a); JS_FreeAtom(c->js, a);
    if (r < 0) JS_FreeValue(c->js, JS_GetException(c->js));
    leave(c);
    return r > 0;
}
// `let` and `const` of a script's top level are no properties of the global object, but a program asking the global object for them meant them in many cases;
// JavaScriptCore does not find them either.
JSValueRef JSObjectGetProperty(JSContextRef ctx, JSObjectRef o, JSStringRef name, JSValueRef *exception) {
    Context *c = enter(ctx); JSAtom a = atomOf(c->js, name); JSValueRef r = result(c, JS_GetProperty(c->js, valueOf(o), a), exception); JS_FreeAtom(c->js, a); leave(c);
    return r;
}
void JSObjectSetProperty(JSContextRef ctx, JSObjectRef o, JSStringRef name, JSValueRef v, JSPropertyAttributes attributes, JSValueRef *exception) {
    Context *c = enter(ctx); JSAtom a = atomOf(c->js, name); JSValue value = JS_DupValue(c->js, valueOf(v));
    int r = attributes && JS_GetOwnProperty(c->js, NULL, valueOf(o), a) == 0 ? JS_DefinePropertyValue(c->js, valueOf(o), a, value, flagsOf(attributes) | JS_PROP_THROW) : JS_SetProperty(c->js, valueOf(o), a, value);
    if (r < 0) tell(c, exception);
    JS_FreeAtom(c->js, a); leave(c);
}
bool JSObjectDeleteProperty(JSContextRef ctx, JSObjectRef o, JSStringRef name, JSValueRef *exception) {
    Context *c = enter(ctx); JSAtom a = atomOf(c->js, name); int r = JS_DeleteProperty(c->js, valueOf(o), a, 0); if (r < 0) tell(c, exception); JS_FreeAtom(c->js, a); leave(c);
    return r > 0;
}
JSValueRef JSObjectGetPropertyAtIndex(JSContextRef ctx, JSObjectRef o, unsigned i, JSValueRef *exception) { Context *c = enter(ctx); JSValueRef r = result(c, JS_GetPropertyUint32(c->js, valueOf(o), i), exception); leave(c); return r; }
void JSObjectSetPropertyAtIndex(JSContextRef ctx, JSObjectRef o, unsigned i, JSValueRef v, JSValueRef *exception) { Context *c = enter(ctx); if (JS_SetPropertyUint32(c->js, valueOf(o), i, JS_DupValue(c->js, valueOf(v))) < 0) tell(c, exception); leave(c); }
void *JSObjectGetPrivate(JSObjectRef o) {
    if (!o) return NULL;
    if (o->context && o == o->context->global) return o->context->priv;
    Object *p = objectOf(o->group, o->v); return p ? p->priv : NULL;
}
bool JSObjectSetPrivate(JSObjectRef o, void *priv) {
    if (!o) return false;
    if (o->context && o == o->context->global) { o->context->priv = priv; return true; }
    Object *p = objectOf(o->group, o->v); if (p) p->priv = priv; return p != NULL;
}
bool JSObjectIsFunction(JSContextRef ctx, JSObjectRef o) { return JS_IsFunction(((Context *) ctx)->js, valueOf(o)); }
bool JSObjectIsConstructor(JSContextRef ctx, JSObjectRef o) { return JS_IsConstructor(((Context *) ctx)->js, valueOf(o)); }
JSValueRef JSObjectCallAsFunction(JSContextRef ctx, JSObjectRef f, JSObjectRef self, size_t n, const JSValueRef args[], JSValueRef *exception) {
    Context *c = enter(ctx); JSValueRef r = NULL;
    if (JS_IsFunction(c->js, valueOf(f))) { // (else no value and no exception, as JavaScriptCore)
        JSValue small[8], *v = n > 8 ? zalloc(n * sizeof *v) : small;
        for (size_t i = 0; i < n; i++) v[i] = valueOf(args[i]);
        r = result(c, JS_Call(c->js, f->v, self ? self->v : c->global->v, (int) n, v), exception);
        if (v != small) free(v);
        runJobs(c);
    }
    leave(c);
    return r;
}
JSObjectRef JSObjectCallAsConstructor(JSContextRef ctx, JSObjectRef f, size_t n, const JSValueRef args[], JSValueRef *exception) {
    Context *c = enter(ctx); JSObjectRef r = NULL;
    if (JS_IsConstructor(c->js, valueOf(f))) {
        JSValue *v = zalloc(n * sizeof *v);
        for (size_t i = 0; i < n; i++) v[i] = valueOf(args[i]);
        r = (JSObjectRef) result(c, JS_CallConstructor(c->js, f->v, (int) n, v), exception);
        free(v); runJobs(c);
    }
    leave(c);
    return r;
}
// Names as `for (name in object)` gives them.
JSPropertyNameArrayRef JSObjectCopyPropertyNames(JSContextRef ctx, JSObjectRef o) {
    Context *c = enter(ctx); JSPropertyNameArrayRef l = zalloc(sizeof *l); l->refs = 1;
    JSValue at = JS_DupValue(c->js, valueOf(o));
    while (isObject(at)) {
        JSPropertyEnum *t = NULL; uint32_t n = 0;
        if (JS_GetOwnPropertyNames(c->js, &t, &n, at, JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) < 0) { JS_FreeValue(c->js, JS_GetException(c->js)); break; }
        const size_t had = l->count;
        for (uint32_t i = 0; i < n; i++) {
            JSStringRef s = stringOfAtom(c->js, t[i].atom); size_t k = 0;
            while (k < had && !JSStringIsEqual(l->names[k], s)) k++;
            if (k < had) JSStringRelease(s); else addName(l, s);
        }
        JS_FreePropertyEnum(c->js, t, n);
        JSValue up = JS_GetPrototype(c->js, at); JS_FreeValue(c->js, at); at = up;
    }
    JS_FreeValue(c->js, at); leave(c);
    return l;
}
JSPropertyNameArrayRef JSPropertyNameArrayRetain(JSPropertyNameArrayRef l) { __atomic_add_fetch(&l->refs, 1, __ATOMIC_RELAXED); return l; }
void JSPropertyNameArrayRelease(JSPropertyNameArrayRef l) { if (!l || __atomic_sub_fetch(&l->refs, 1, __ATOMIC_ACQ_REL)) return; for (size_t i = 0; i < l->count; i++) JSStringRelease(l->names[i]); free(l->names); free(l); }
size_t JSPropertyNameArrayGetCount(JSPropertyNameArrayRef l) { return l->count; }
JSStringRef JSPropertyNameArrayGetNameAtIndex(JSPropertyNameArrayRef l, size_t i) { return l->names[i]; }

// ---------------------------------------------------------------------------------------------------------------------------------- typed arrays
static const struct { JSTypedArrayType to; int size; } kArrays[] = {[JS_TYPED_ARRAY_UINT8C] = {kJSTypedArrayTypeUint8ClampedArray, 1}, [JS_TYPED_ARRAY_INT8] = {kJSTypedArrayTypeInt8Array, 1}, [JS_TYPED_ARRAY_UINT8] = {kJSTypedArrayTypeUint8Array, 1},
    [JS_TYPED_ARRAY_INT16] = {kJSTypedArrayTypeInt16Array, 2}, [JS_TYPED_ARRAY_UINT16] = {kJSTypedArrayTypeUint16Array, 2}, [JS_TYPED_ARRAY_INT32] = {kJSTypedArrayTypeInt32Array, 4}, [JS_TYPED_ARRAY_UINT32] = {kJSTypedArrayTypeUint32Array, 4},
    [JS_TYPED_ARRAY_BIG_INT64] = {kJSTypedArrayTypeBigInt64Array, 8}, [JS_TYPED_ARRAY_BIG_UINT64] = {kJSTypedArrayTypeBigUint64Array, 8}, [JS_TYPED_ARRAY_FLOAT16] = {kJSTypedArrayTypeNone, 2},
    [JS_TYPED_ARRAY_FLOAT32] = {kJSTypedArrayTypeFloat32Array, 4}, [JS_TYPED_ARRAY_FLOAT64] = {kJSTypedArrayTypeFloat64Array, 8}};
static int arrayKind(JSTypedArrayType t) { for (int i = 0; i < (int) (sizeof kArrays / sizeof *kArrays); i++) if (kArrays[i].to == t && t != kJSTypedArrayTypeNone) return i; return -1; }
JSTypedArrayType JSValueGetTypedArrayType(JSContextRef ctx, JSValueRef v, JSValueRef *exception) {
    if (JS_IsArrayBuffer(valueOf(v))) return kJSTypedArrayTypeArrayBuffer;
    int t = JS_GetTypedArrayType(valueOf(v)); return t < 0 ? kJSTypedArrayTypeNone : kArrays[t].to;
}
static JSObjectRef newTyped(Context *c, JSTypedArrayType type, int n, JSValueConst *args, JSValueRef *exception) {
    const int kind = arrayKind(type);
    return kind < 0 ? NULL : (JSObjectRef) result(c, JS_NewTypedArray(c->js, n, args, (JSTypedArrayEnum) kind), exception);
}
JSObjectRef JSObjectMakeTypedArray(JSContextRef ctx, JSTypedArrayType type, size_t length, JSValueRef *exception) {
    if (type == kJSTypedArrayTypeArrayBuffer) { void *p = zalloc(length); extern void LBJSFreeBytes(void *, void *); return JSObjectMakeArrayBufferWithBytesNoCopy(ctx, p, length, LBJSFreeBytes, NULL, exception); }
    Context *c = enter(ctx); JSValue n = JS_NewNumber(c->js, (double) length); JSObjectRef r = newTyped(c, type, 1, &n, exception); leave(c); return r;
}
void LBJSFreeBytes(void *bytes, void *context) { free(bytes); }
typedef struct { JSTypedArrayBytesDeallocator free; void *context; } Bytes;
static void *bytesChange(JSRuntime *rt, void *opaque, void *p, size_t size) { // (size 0: no longer needed)
    if (size) return NULL;
    Bytes *b = opaque; if (b->free) b->free(p, b->context); free(b); return NULL;
}
JSObjectRef JSObjectMakeArrayBufferWithBytesNoCopy(JSContextRef ctx, void *bytes, size_t length, JSTypedArrayBytesDeallocator f, void *context, JSValueRef *exception) {
    Context *c = enter(ctx); Bytes *b = zalloc(sizeof *b); b->free = f; b->context = context;
    JSObjectRef r = (JSObjectRef) result(c, JS_NewArrayBuffer(c->js, bytes, length, 0, bytesChange, b, false), exception); leave(c);
    return r;
}
JSObjectRef JSObjectMakeTypedArrayWithArrayBufferAndOffset(JSContextRef ctx, JSTypedArrayType type, JSObjectRef buffer, size_t offset, size_t length, JSValueRef *exception) {
    Context *c = enter(ctx); JSValue a[3] = {valueOf(buffer), JS_NewNumber(c->js, (double) offset), JS_NewNumber(c->js, (double) length)}; JSObjectRef r = newTyped(c, type, 3, a, exception); leave(c); return r;
}
JSObjectRef JSObjectMakeTypedArrayWithArrayBuffer(JSContextRef ctx, JSTypedArrayType type, JSObjectRef buffer, JSValueRef *exception) { Context *c = enter(ctx); JSValue a = valueOf(buffer); JSObjectRef r = newTyped(c, type, 1, &a, exception); leave(c); return r; }
JSObjectRef JSObjectMakeTypedArrayWithBytesNoCopy(JSContextRef ctx, JSTypedArrayType type, void *bytes, size_t length, JSTypedArrayBytesDeallocator f, void *context, JSValueRef *exception) {
    JSObjectRef b = JSObjectMakeArrayBufferWithBytesNoCopy(ctx, bytes, length, f, context, exception); return b ? type == kJSTypedArrayTypeArrayBuffer ? b : JSObjectMakeTypedArrayWithArrayBuffer(ctx, type, b, exception) : NULL;
}
static JSValue typedParts(Context *c, JSObjectRef o, size_t *offset, size_t *length, size_t *each) { JSValue b = JS_GetTypedArrayBuffer(c->js, valueOf(o), offset, length, each); if (JS_IsException(b)) { JS_FreeValue(c->js, JS_GetException(c->js)); *offset = *length = 0; *each = 1; } return b; }
void *JSObjectGetArrayBufferBytesPtr(JSContextRef ctx, JSObjectRef o, JSValueRef *exception) { Context *c = enter(ctx); size_t n = 0; void *p = JS_IsArrayBuffer(valueOf(o)) ? JS_GetArrayBuffer(c->js, &n, valueOf(o)) : NULL; leave(c); return p; }
size_t JSObjectGetArrayBufferByteLength(JSContextRef ctx, JSObjectRef o, JSValueRef *exception) { Context *c = enter(ctx); size_t n = 0; if (JS_IsArrayBuffer(valueOf(o))) JS_GetArrayBuffer(c->js, &n, valueOf(o)); leave(c); return n; }
JSObjectRef JSObjectGetTypedArrayBuffer(JSContextRef ctx, JSObjectRef o, JSValueRef *exception) { Context *c = enter(ctx); size_t a, b, d; JSValue v = typedParts(c, o, &a, &b, &d); JSObjectRef r = JS_IsException(v) ? NULL : handleOf(c, v); leave(c); return r; }
#define PART(name, what) size_t JSObjectGetTypedArray##name(JSContextRef ctx, JSObjectRef o, JSValueRef *exception) { Context *c = enter(ctx); size_t offset = 0, length = 0, each = 1; JS_FreeValue(c->js, typedParts(c, o, &offset, &length, &each)); leave(c); return what; }
PART(Length, length / each) PART(ByteLength, length) PART(ByteOffset, offset)
void *JSObjectGetTypedArrayBytesPtr(JSContextRef ctx, JSObjectRef o, JSValueRef *exception) {
    Context *c = enter(ctx); size_t offset, length, each, n; JSValue b = typedParts(c, o, &offset, &length, &each); uint8_t *p = JS_IsException(b) ? NULL : JS_GetArrayBuffer(c->js, &n, b); JS_FreeValue(c->js, b); leave(c);
    return p ? p + offset : NULL;
}
