// LogicBridge (R559): the working memory of Onyx2D's rasterizer, kept for the next context. -[O2Context_builtin reallocateForSurface] made and cleared 1 KiB for every
// pixel of the width (256 samples of 4 bytes): 3 MB for a bitmap 3,000 pixels wide, for every bitmap context, also for one that draws a word or nothing. After a fill the
// memory is as it was before (the rasterizer clears what it used), so the next context can have it as it is. LB_NO_RASTER_POOL=1: off. LB_VERIFY_RASTER_POOL=1: looks.
#import <objc/message.h>
#import <objc/runtime.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { kSamples = 256, kKept = 96, kMostPixels = 32768 }; // (32 MB)
typedef struct { int *winding, *increase; size_t width; } Room;
static Room sKept[kKept];
static unsigned sCount;
static size_t sPixels;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static ptrdiff_t oWinding, oIncrease;
static int sVerify;
static size_t (*sWidth)(id);
static id (*sSurface)(id, SEL);
static void (*sDealloc)(id, SEL);
#define AT(object, offset) (*(int **) ((char *) (void *) (object) + (offset)))
// The width stands before the samples: what is given back is known to be of here.
typedef struct { size_t width; uint64_t mark; } Head;
static const uint64_t kMark = 0x4C42526173746572ull;
static Head *headOf(int *winding) { return (Head *) (void *) winding - 1; }
static void giveBack(id self) {
    Room r = {AT(self, oWinding), AT(self, oIncrease), 0};
    AT(self, oWinding) = AT(self, oIncrease) = NULL;
    if (r.winding == NULL) { free(r.increase); return; }
    r.width = headOf(r.winding)->width;
    if (sVerify) {
        size_t bad = 0;
        for (size_t i = 0; i < r.width * kSamples + 1; i++) bad += r.winding[i] != 0;
        for (size_t i = 0; i < r.width; i++) bad += r.increase[i] != INT_MAX;
        if (bad) fprintf(stderr, "LB_RASTER_POOL %zu of %zu not as before\n", bad, r.width);
    }
    pthread_mutex_lock(&sLock);
    if (sCount < kKept && sPixels + r.width <= kMostPixels) { sKept[sCount++] = r; sPixels += r.width; r.winding = NULL; }
    pthread_mutex_unlock(&sLock);
    if (r.winding) { free(headOf(r.winding)); free(r.increase); }
}
static void reallocate(id self, SEL cmd) {
    const size_t width = sWidth(sSurface(self, sel_registerName("surface")));
    int *has = AT(self, oWinding);
    if (has != NULL && headOf(has)->width >= width) return;
    giveBack(self);
    Room r = {NULL, NULL, 0};
    pthread_mutex_lock(&sLock);
    unsigned best = sCount;
    for (unsigned i = 0; i < sCount; i++) if (sKept[i].width >= width && sKept[i].width <= width * 4 + 256 && (best == sCount || sKept[i].width < sKept[best].width)) best = i;
    if (best < sCount) { r = sKept[best]; sPixels -= r.width; sKept[best] = sKept[--sCount]; }
    pthread_mutex_unlock(&sLock);
    if (r.winding == NULL) {
        r.width = (width + 63) & ~(size_t) 63; // (many are of the same few widths)
        if (r.width == 0) r.width = 64;
        Head *head = calloc(1, sizeof *head + (r.width * kSamples + 1) * sizeof(int));
        r.increase = malloc(r.width * sizeof(int));
        if (head == NULL || r.increase == NULL) { free(head); free(r.increase); return; }
        head->width = r.width; head->mark = kMark;
        r.winding = (int *) (void *) (head + 1);
        for (size_t i = 0; i < r.width; i++) r.increase[i] = INT_MAX;
    }
    AT(self, oWinding) = r.winding; AT(self, oIncrease) = r.increase;
}
static void gone(id self, SEL cmd) { giveBack(self); sDealloc(self, cmd); }
#include <dlfcn.h>
__attribute__((constructor)) static void LBInstallRasterPool(void) {
    if (getenv("LB_NO_RASTER_POOL")) return;
    Class c = objc_getClass("O2Context_builtin");
    Ivar winding = c ? class_getInstanceVariable(c, "_winding") : NULL, increase = c ? class_getInstanceVariable(c, "_increase") : NULL;
    Method make = c ? class_getInstanceMethod(c, sel_registerName("reallocateForSurface")) : NULL, end = c ? class_getInstanceMethod(c, sel_registerName("dealloc")) : NULL, surface = c ? class_getInstanceMethod(c, sel_registerName("surface")) : NULL;
    sWidth = (size_t (*)(id)) dlsym(RTLD_DEFAULT, "O2ImageGetWidth");
    if (!winding || !increase || !make || !end || !surface || !sWidth || strcmp(ivar_getTypeEncoding(winding), "^i") != 0) { fprintf(stderr, "LB_RASTER_POOL not installed\n"); return; }
    oWinding = ivar_getOffset(winding); oIncrease = ivar_getOffset(increase);
    sVerify = getenv("LB_VERIFY_RASTER_POOL") != NULL;
    sSurface = (__typeof__(sSurface)) method_getImplementation(surface);
    // (-dealloc of this class, not of one above it)
    if (class_getMethodImplementation(class_getSuperclass(c), sel_registerName("dealloc")) == method_getImplementation(end)) { fprintf(stderr, "LB_RASTER_POOL no -dealloc\n"); return; }
    method_setImplementation(make, (IMP) reallocate);
    sDealloc = (void (*)(id, SEL)) method_setImplementation(end, (IMP) gone);
}
