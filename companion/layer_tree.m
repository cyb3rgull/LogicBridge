// LogicBridge (R559): one sublayer put in or taken out, without going through all of its neighbours. QuartzCore's -insertSublayer:atIndex: and -_removeSublayer: made a
// changed copy of the array and gave it to -setSublayers:, which looked up every old layer in the new array (their number squared), told every one of them who its
// superlayer is and gave it, and everything below it, the context it had. The piano roll takes its layers out and puts them back one by one at every step of a drag.
// What the layers get told, in which order, and what is marked is as before. LB_NO_LAYER_TREE=1: off. LB_VERIFY_LAYER_TREE=1: the outcome is checked.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <malloc/malloc.h>
#include <string.h>
#define SELN(name) ({ static SEL lbSel; if (!lbSel) lbSel = sel_registerName(name); lbSel; })
#define ASK(ret, object, name, types, ...) ((ret (*) types) objc_msgSend)((id) (object), SELN(name), ##__VA_ARGS__)
extern id objc_retain(id); extern void objc_release(id);
static ptrdiff_t oSublayers, oSuperlayer, oContext;
#define AT(object, offset) (*(id *) ((char *) (void *) (object) + (offset)))
static Class sArray;
static int sVerify;
static void (*sInsert)(id, SEL, id, unsigned), (*sRemove)(id, SEL, id), (*sSet)(id, SEL, id);
enum { kFew = 512 };
// The sublayers of `self` in room of the caller's or new room; released with drop().
typedef struct { id few[kFew + 1], *all; unsigned long count; } Layers;
static void take(id self, Layers *l) {
    id array = AT(self, oSublayers);
    l->count = array ? (unsigned long) CFArrayGetCount((CFArrayRef) array) : 0;
    l->all = l->count <= kFew ? l->few : malloc((l->count + 1) * sizeof(id));
    if (l->count) CFArrayGetValues((CFArrayRef) array, CFRangeMake(0, (CFIndex) l->count), (const void **) l->all);
}
static void drop(Layers *l) { if (l->all != l->few) free(l->all); }
static unsigned long indexIn(const Layers *l, id layer) {
    unsigned long i = 0;
    while (i < l->count && l->all[i] != layer) i++;
    return i;
}
static void give(id self, Layers *l) {
    id old = AT(self, oSublayers);
    AT(self, oSublayers) = ASK(id, ASK(id, sArray, "alloc", (id, SEL)), "initWithObjects:count:", (id, SEL, const id *, unsigned long), l->all, l->count);
    objc_release(old);
}
// An array nobody but the layer holds is changed where it is, in room kept beyond its end: a copy retained and released every neighbour (the 128 keys of
// the piano roll go one by one and come back one by one: 32,000 retains at every step of a drag). Where the immutable array keeps its count and its objects is looked
// up in one made for it; when that does not look as expected, copies are made as before.
static ptrdiff_t oCount = -1, oList;
static Class sArrayClass;
static void learnArray(void) {
    id five[5];
    for (int i = 0; i < 5; i++) five[i] = ASK(id, objc_getClass("NSObject"), "new", (id, SEL));
    id array = ASK(id, ASK(id, sArray, "alloc", (id, SEL)), "initWithObjects:count:", (id, SEL, const id *, unsigned long), five, 5);
    const size_t size = malloc_size((void *) array) / sizeof(id);
    id *words = (id *) (void *) array;
    for (size_t i = 1; i + 6 <= size && i < 6; i++)
        if ((unsigned long) words[i] == 5 && memcmp(words + i + 1, five, sizeof(five)) == 0) { oCount = (ptrdiff_t) (i * sizeof(id)); oList = oCount + (ptrdiff_t) sizeof(id); sArrayClass = object_getClass(array); break; }
    objc_release(array);
    for (int i = 0; i < 5; i++) objc_release(five[i]);
}
static BOOL alone(id array) { return oCount >= 0 && object_getClass(array) == sArrayClass && CFGetRetainCount((CFTypeRef) array) == 1; }
#define COUNT(array) (*(unsigned long *) ((char *) (void *) (array) + oCount))
#define LIST(array) ((id *) (void *) ((char *) (void *) (array) + oList))
static BOOL putIn(id self, id layer, unsigned long index) {
    id array = AT(self, oSublayers);
    if (!alone(array)) return NO;
    const unsigned long count = COUNT(array);
    if (index > count) index = count;
    if ((size_t) oList + (count + 1) * sizeof(id) > malloc_size((void *) array)) {
        if (count < 16) return NO;
        const unsigned long room = count / 2 + 16; // (filled with the layer itself first, which is let go again)
        id *all = malloc((count + room) * sizeof(id));
        memcpy(all, LIST(array), count * sizeof(id));
        for (unsigned long i = count; i < count + room; i++) all[i] = layer;
        id larger = ASK(id, ASK(id, sArray, "alloc", (id, SEL)), "initWithObjects:count:", (id, SEL, const id *, unsigned long), all, count + room);
        free(all);
        COUNT(larger) = count;
        for (unsigned long i = 0; i < room; i++) objc_release(layer);
        AT(self, oSublayers) = larger;
        objc_release(array);
        array = larger;
    }
    id *list = LIST(array);
    memmove(list + index + 1, list + index, (count - index) * sizeof(id));
    list[index] = objc_retain(layer);
    COUNT(array) = count + 1;
    return YES;
}
static BOOL takeOut(id self, id layer) { // (the caller keeps the layer)
    id array = AT(self, oSublayers);
    if (!alone(array)) return NO;
    const unsigned long count = COUNT(array);
    id *list = LIST(array);
    unsigned long at = count; // (from the end and from the start: they mostly go in order)
    for (unsigned long i = 0; i < count && at == count; i++) { if (list[i] == layer) at = i; else if (list[count - 1 - i] == layer) at = count - 1 - i; }
    if (at == count) return YES;
    AT(layer, oSuperlayer) = nil;
    ASK(void, layer, "_setContext:", (id, SEL, id), nil);
    if (AT(self, oSublayers) != array || COUNT(array) != count || list[at] != layer) return NO;
    memmove(list + at, list + at + 1, (count - at - 1) * sizeof(id));
    COUNT(array) = count - 1;
    objc_release(layer);
    ASK(void, self, "setNeedsLayout", (id, SEL));
    return YES;
}
static void check(id self, const char *what) {
    id array = AT(self, oSublayers);
    for (CFIndex i = 0, n = CFArrayGetCount((CFArrayRef) array); i < n; i++) {
        id layer = (id) CFArrayGetValueAtIndex((CFArrayRef) array, i);
        if (AT(layer, oSuperlayer) != self || AT(layer, oContext) != AT(self, oContext))
            fprintf(stderr, "LB_LAYER_TREE %s: layer %ld of %ld (%s) in %s: superlayer %p of %p, context %p of %p\n", what, (long) i, (long) n, object_getClassName(layer), object_getClassName(self),
                    AT(layer, oSuperlayer), self, AT(layer, oContext), AT(self, oContext));
    }
}
static void insertLayer(id self, SEL cmd, id layer, unsigned index) {
    id array = AT(self, oSublayers);
    // (What raises, and a move within the same superlayer, goes the old way.)
    if (layer == nil || array == nil || index > (unsigned long) CFArrayGetCount((CFArrayRef) array) || AT(layer, oSuperlayer) == self) { sInsert(self, cmd, layer, index); return; }
    for (id above = self; above != nil; above = AT(above, oSuperlayer)) if (above == layer) { sInsert(self, cmd, layer, index); return; }
    objc_retain(layer);
    if (AT(layer, oSuperlayer) != nil) ASK(void, layer, "removeFromSuperlayer", (id, SEL));
    Layers l;
    if (putIn(self, layer, index)) goto told;
    take(self, &l);
    if (index > l.count) index = (unsigned) l.count;
    memmove(l.all + index + 1, l.all + index, (l.count - index) * sizeof(id));
    l.all[index] = layer;
    l.count++;
    give(self, &l);
    drop(&l);
told:
    ASK(void, layer, "_setSuperLayer:", (id, SEL, id), self);
    ASK(void, layer, "_setContext:", (id, SEL, id), AT(self, oContext));
    if (sVerify) check(self, "insert");
    ASK(void, self, "setNeedsLayout", (id, SEL));
    objc_release(layer);
    ASK(void, self, "_startContextTimer", (id, SEL));
}
static void removeLayer(id self, SEL cmd, id child) {
    id array = AT(self, oSublayers);
    if (array == nil || child == nil) { sRemove(self, cmd, child); return; }
    objc_retain(child);
    const BOOL out = takeOut(self, child);
    objc_release(child);
    if (out) { if (sVerify) check(self, "remove"); return; }
    Layers l;
    take(self, &l);
    const unsigned long at = indexIn(&l, child);
    if (at == l.count) { drop(&l); return; } // (the same layers in the same order: nothing changes)
    // (Before the array that may own it goes away. -removeFromSuperlayer, the caller, goes on using it: as before its caller has to keep it.)
    AT(child, oSuperlayer) = nil;
    ASK(void, child, "_setContext:", (id, SEL, id), nil);
    memmove(l.all + at, l.all + at + 1, (l.count - at - 1) * sizeof(id));
    l.count--;
    give(self, &l);
    drop(&l);
    if (sVerify) check(self, "remove");
    ASK(void, self, "setNeedsLayout", (id, SEL));
}
static void removeFrom(id self, SEL cmd) { // (kept while it is taken out: the array may have been its only owner)
    objc_retain(self);
    id above = AT(self, oSuperlayer);
    if (above != nil) ASK(void, above, "_removeSublayer:", (id, SEL, id), self);
    AT(self, oSuperlayer) = nil;
    if (AT(self, oContext) != nil) ASK(void, self, "_setContext:", (id, SEL, id), nil);
    objc_release(self);
}
// All of them at once: only those that come or go are told anything (all of them were, with everything below them).
static int byAddress(const void *a, const void *b) { const uintptr_t x = (uintptr_t) *(const id *) a, y = (uintptr_t) *(const id *) b; return x < y ? -1 : x > y; }
static void setLayers(id self, SEL cmd, id layers) {
    id old = AT(self, oSublayers);
    const CFIndex count = layers ? CFArrayGetCount((CFArrayRef) layers) : 0, before = old ? CFArrayGetCount((CFArrayRef) old) : 0;
    if (old == nil || before < 16 || count < 16) { sSet(self, cmd, layers); return; } // (few: it does not matter)
    layers = ASK(id, layers, "copy", (id, SEL));
    id *now = malloc((size_t) (count + before) * sizeof(id)), *was = now + count;
    CFArrayGetValues((CFArrayRef) layers, CFRangeMake(0, count), (const void **) now);
    CFArrayGetValues((CFArrayRef) old, CFRangeMake(0, before), (const void **) was);
    if (count == before && memcmp(now, was, (size_t) count * sizeof(id)) == 0) { free(now); objc_release(layers); return; }
    for (CFIndex i = 0; i < count; i++) if (AT(now[i], oSuperlayer) != nil && AT(now[i], oSuperlayer) != self) ASK(void, now[i], "removeFromSuperlayer", (id, SEL));
    qsort(now, (size_t) count, sizeof(id), byAddress);
    // (one of them may have been a sublayer of another that left: the array as it is by now)
    objc_retain(old = AT(self, oSublayers));
    const CFIndex left = CFArrayGetCount((CFArrayRef) old);
    for (CFIndex i = 0; i < left; i++) {
        id layer = (id) CFArrayGetValueAtIndex((CFArrayRef) old, i);
        if (bsearch(&layer, now, (size_t) count, sizeof(id), byAddress) != NULL) continue;
        AT(layer, oSuperlayer) = nil;
        ASK(void, layer, "_setContext:", (id, SEL, id), nil);
    }
    free(now);
    objc_release(AT(self, oSublayers));
    AT(self, oSublayers) = layers;
    objc_release(old);
    id context = AT(self, oContext);
    for (CFIndex i = 0; i < count; i++) {
        id layer = (id) CFArrayGetValueAtIndex((CFArrayRef) layers, i);
        if (AT(layer, oSuperlayer) != self) ASK(void, layer, "_setSuperLayer:", (id, SEL, id), self);
        if (AT(layer, oContext) != context) ASK(void, layer, "_setContext:", (id, SEL, id), context);
    }
    if (sVerify) check(self, "set");
    ASK(void, self, "setNeedsLayout", (id, SEL));
}
__attribute__((constructor)) static void LBInstallLayerTree(void) {
    if (getenv("LB_NO_LAYER_TREE")) return;
    Class layer = objc_getClass("CALayer");
    sArray = objc_getClass("NSArray");
    Ivar sublayers = layer ? class_getInstanceVariable(layer, "_sublayers") : NULL, super = layer ? class_getInstanceVariable(layer, "_superlayer") : NULL, context = layer ? class_getInstanceVariable(layer, "_context") : NULL;
    Method insert = layer ? class_getInstanceMethod(layer, sel_registerName("insertSublayer:atIndex:")) : NULL, take = layer ? class_getInstanceMethod(layer, sel_registerName("_removeSublayer:")) : NULL,
           from = layer ? class_getInstanceMethod(layer, sel_registerName("removeFromSuperlayer")) : NULL, set = layer ? class_getInstanceMethod(layer, sel_registerName("setSublayers:")) : NULL;
    if (!sArray || !sublayers || !super || !context || !insert || !take || !from || !set || !class_getInstanceMethod(layer, sel_registerName("_setSuperLayer:"))) { fprintf(stderr, "LB_LAYER_TREE not installed\n"); return; }
    oSublayers = ivar_getOffset(sublayers); oSuperlayer = ivar_getOffset(super); oContext = ivar_getOffset(context);
    if (getenv("LB_LAYER_COPIES") == NULL) learnArray();
    sVerify = getenv("LB_VERIFY_LAYER_TREE") != NULL;
    sInsert = (__typeof__(sInsert)) method_setImplementation(insert, (IMP) insertLayer);
    sRemove = (__typeof__(sRemove)) method_setImplementation(take, (IMP) removeLayer);
    sSet = (__typeof__(sSet)) method_setImplementation(set, (IMP) setLayers);
    method_setImplementation(from, (IMP) removeFrom);
    fprintf(stderr, "LB_LAYER_TREE arrays of %s: count at %ld\n", sArrayClass ? class_getName(sArrayClass) : "?", (long) oCount);
}
