// LogicBridge (R559, R581): the working memory of Onyx2D's rasterizer belongs to nobody while nothing is drawn. Every bitmap context had its own: 1 KiB for every pixel
// of the width (256 samples of 4 bytes, 3 MB for a view 3,000 pixels wide), the edges of the last path (up to 1,024 of 640 bytes) and what sorts them. A view keeps its
// context as long as it lives and an image that of its last drawing: after 15 songs 11,000 contexts held more than 1 GB of it. Here a context gets such a room when a
// path, a shading or an image goes through the rasterizer and gives it back right after. A fill leaves the room as it found it (all zero, all INT_MAX), so the next one can
// have it as it is. LB_NO_RASTER_POOL=1: off. LB_VERIFY_RASTER_POOL=1: looks.
#include <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { kSamples = 256, kKept = 12, kMostPixels = 32768 }; // (rooms in use at the same time: one for every thread that draws, and for drawing inside of drawing)
typedef struct { size_t width; int *winding, *increase; void **edges, **sorted; int capacity, allocated; int *rows; int rowCount; int *carry; size_t carryCount; } Room;
static Room sKept[kKept];
static unsigned sCount;
static size_t sPixels;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
enum { WINDING, INCREASE, EDGES, SORTED, CAPACITY, ALLOCATED, COUNT, ROWS, ROWCOUNT, CARRY, CARRYCOUNT, IVARS };
static const char *const kNames[IVARS][2] = {{"_winding", "^i"}, {"_increase", "^i"}, {"_edges", "^"}, {"_sortCache", "^"}, {"_edgeCapacity", "i"}, {"_edgesAllocated", "i"}, {"_edgeCount", "i"}, {"_rowEdgeEnd", "^i"}, {"_rowEdgeEndCount", "i"}, {"_windingCarry", "^i"}, {"_windingCarryCount", "Q"}};
static ptrdiff_t sAt[IVARS];
static size_t sSamples; // where an edge has the address of its samples
static int sVerify;
static size_t (*sWidth)(id);
static id (*sSurface)(id, SEL);
#define AT(type, object, which) (*(type *) ((char *) (void *) (object) + sAt[which]))

static void drop(Room *r) { // for good
    for (int i = 0; i < r->allocated; i++) { free(*(void **) ((char *) r->edges[i] + sSamples)); free(r->edges[i]); }
    free(r->edges); free(r->sorted); free(r->winding); free(r->increase); free(r->rows); free(r->carry);
}
static void verify(const Room *r) {
    size_t bad = 0;
    for (size_t i = 0; r->winding && i < r->width * kSamples + 1; i++) bad += r->winding[i] != 0;
    for (size_t i = 0; r->increase && i < r->width; i++) bad += r->increase[i] != INT_MAX;
    for (size_t i = 0; i < r->carryCount; i++) bad += r->carry[i] != 0;
    static unsigned looked;
    if (bad) fprintf(stderr, "LB_RASTER_POOL %zu of %zu not as before\n", bad, r->width);
    if (__sync_add_and_fetch(&looked, 1) % 20000 == 0) fprintf(stderr, "LB_RASTER_POOL looked at %u\n", looked);
}
static void giveBack(id self) {
    Room r = {0};
    r.winding = AT(int *, self, WINDING);
    if (r.winding == NULL) return;
    r.increase = AT(int *, self, INCREASE); r.edges = AT(void **, self, EDGES); r.sorted = AT(void **, self, SORTED);
    r.capacity = AT(int, self, CAPACITY); r.allocated = AT(int, self, ALLOCATED);
    r.rows = AT(int *, self, ROWS); r.rowCount = AT(int, self, ROWCOUNT); r.carry = AT(int *, self, CARRY); r.carryCount = AT(size_t, self, CARRYCOUNT);
    AT(int *, self, WINDING) = AT(int *, self, INCREASE) = AT(int *, self, ROWS) = AT(int *, self, CARRY) = NULL;
    AT(void **, self, EDGES) = AT(void **, self, SORTED) = NULL;
    AT(int, self, CAPACITY) = AT(int, self, ALLOCATED) = AT(int, self, COUNT) = AT(int, self, ROWCOUNT) = 0; AT(size_t, self, CARRYCOUNT) = 0;
    r.width = ((size_t *) (void *) r.winding)[-1]; // (it stands before the samples)
    if (sVerify) verify(&r);
    pthread_mutex_lock(&sLock);
    const int keep = sCount < kKept && sPixels + r.width <= kMostPixels;
    if (keep) { sKept[sCount++] = r; sPixels += r.width; }
    pthread_mutex_unlock(&sLock);
    if (!keep) { r.winding = (int *) (void *) ((size_t *) (void *) r.winding - 2); drop(&r); }
}
static int borrow(id self) { // whether there is something to give back afterwards
    if (AT(int *, self, WINDING) != NULL) return 0; // (drawing inside of drawing)
    size_t width = sWidth(sSurface(self, sel_registerName("surface")));
    Room r = {0};
    pthread_mutex_lock(&sLock);
    unsigned take = sCount; // the last one that is wide enough, it is still in the cache; else the last one
    for (unsigned i = sCount; i-- > 0;) if (sKept[i].width >= width) { take = i; break; }
    if (take == sCount && sCount) take = sCount - 1;
    if (take < sCount) { r = sKept[take]; sPixels -= r.width; sKept[take] = sKept[--sCount]; }
    pthread_mutex_unlock(&sLock);
    if (r.winding == NULL || r.width < width) {
        if (r.winding) free((size_t *) (void *) r.winding - 2);
        free(r.increase);
        r.width = (width + 255) & ~(size_t) 255;
        if (r.width == 0) r.width = 256;
        size_t *head = calloc(1, 2 * sizeof(size_t) + (r.width * kSamples + 1) * sizeof(int));
        r.increase = malloc(r.width * sizeof(int));
        if (head == NULL || r.increase == NULL) abort();
        head[1] = r.width;
        r.winding = (int *) (void *) (head + 2);
        for (size_t i = 0; i < r.width; i++) r.increase[i] = INT_MAX;
    }
    if (r.edges == NULL) { r.capacity = 256; r.edges = malloc(256 * sizeof(void *)); r.sorted = malloc(256 * sizeof(void *)); if (!r.edges || !r.sorted) abort(); }
    AT(int *, self, WINDING) = r.winding; AT(int *, self, INCREASE) = r.increase; AT(void **, self, EDGES) = r.edges; AT(void **, self, SORTED) = r.sorted;
    AT(int, self, CAPACITY) = r.capacity; AT(int, self, ALLOCATED) = r.allocated; AT(int, self, COUNT) = 0;
    AT(int *, self, ROWS) = r.rows; AT(int, self, ROWCOUNT) = r.rowCount; AT(int *, self, CARRY) = r.carry; AT(size_t, self, CARRYCOUNT) = r.carryCount;
    return 1;
}
// A new surface, or a new context: what -initWithSurface:flipped: made goes, and nothing comes in its place.
static void reallocate(id self, SEL cmd) {
    if (AT(int *, self, WINDING) != NULL) { giveBack(self); return; } // (in the middle of drawing nobody asks for this)
    if (AT(int, self, ALLOCATED) == 0 && AT(void **, self, EDGES) != NULL) {
        free(AT(void **, self, EDGES)); free(AT(void **, self, SORTED));
        AT(void **, self, EDGES) = AT(void **, self, SORTED) = NULL; AT(int, self, CAPACITY) = 0;
    }
}
static void (*sPath)(id, SEL, int), (*sShading)(id, SEL, id), (*sImage)(id, SEL, id, CGRect), (*sDealloc)(id, SEL);
static void drawPath(id self, SEL cmd, int mode) { const int mine = borrow(self); sPath(self, cmd, mode); if (mine) giveBack(self); }
static void drawShading(id self, SEL cmd, id shading) { const int mine = borrow(self); sShading(self, cmd, shading); if (mine) giveBack(self); }
static void drawImage(id self, SEL cmd, id image, CGRect rect) { const int mine = borrow(self); sImage(self, cmd, image, rect); if (mine) giveBack(self); }
static void gone(id self, SEL cmd) { giveBack(self); sDealloc(self, cmd); }

__attribute__((constructor)) static void LBInstallRasterPool(void) {
    if (getenv("LB_NO_RASTER_POOL")) return;
    Class c = objc_getClass("O2Context_builtin");
    static const char *const names[] = {"reallocateForSurface", "dealloc", "surface", "drawPath:", "drawShading:", "drawImageAsIs:inRect:"};
    Method m[6] = {0};
    int good = c != Nil;
    for (int i = 0; good && i < IVARS; i++) {
        Ivar v = class_getInstanceVariable(c, kNames[i][0]);
        good = v != NULL && strncmp(ivar_getTypeEncoding(v), kNames[i][1], strlen(kNames[i][1])) == 0;
        if (good) sAt[i] = ivar_getOffset(v); else fprintf(stderr, "LB_RASTER_POOL %s %s\n", kNames[i][0], v ? ivar_getTypeEncoding(v) : "-");
    }
    for (int i = 0; good && i < 6; i++) { // (methods of this class, not of one above it)
        m[i] = class_getInstanceMethod(c, sel_registerName(names[i]));
        good = m[i] != NULL && m[i] != class_getInstanceMethod(class_getSuperclass(c), sel_registerName(names[i]));
        if (!good) fprintf(stderr, "LB_RASTER_POOL no -%s\n", names[i]);
    }
    sWidth = (size_t (*)(id)) dlsym(RTLD_DEFAULT, "O2ImageGetWidth");
    if (!good || !sWidth) { fprintf(stderr, "LB_RASTER_POOL not installed\n"); return; }
    sSamples = 0x68; // (Edge in O2Context_builtin.h)
    sVerify = getenv("LB_VERIFY_RASTER_POOL") != NULL;
    sSurface = (__typeof__(sSurface)) method_getImplementation(m[2]);
    method_setImplementation(m[0], (IMP) reallocate);
    sDealloc = (void (*)(id, SEL)) method_setImplementation(m[1], (IMP) gone);
    sPath = (void (*)(id, SEL, int)) method_setImplementation(m[3], (IMP) drawPath);
    sShading = (void (*)(id, SEL, id)) method_setImplementation(m[4], (IMP) drawShading);
    sImage = (void (*)(id, SEL, id, CGRect)) method_setImplementation(m[5], (IMP) drawImage);
}
