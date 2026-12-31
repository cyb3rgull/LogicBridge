// LogicBridge: text is clipped by any clip, not only by rectangles.
//
// Onyx2D's glyph drawing looks at the viewport of the clip only, never at its mask: text was drawn outside of a rounded clip, and a view
// drawn again in two places at once (a clip of two rectangles) had the text between them drawn again over itself. The labels in Pitch
// Correction got a little bolder with every value that was changed. Here the pixels around the text are kept, and of what the glyphs
// changed as much stays as the mask lets through. LB_NO_GLYPH_CLIP=1: off.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define AT(type, object, offset) (*(type *) ((char *) (void *) (object) + (offset)))
static void (*sShow)(id, SEL, const void *, const CGSize *, unsigned long);
static ptrdiff_t oMask, oViewport, oSurface, oLayers;
static void *(*sBytes)(id), *(*sState)(id);
static size_t (*sRow)(id);
static CGAffineTransform (*sTextMatrix)(id);
static CGFloat (*sPointSize)(void *);
static id (*sLayerSurface)(id);

static void LBShowOnSurface(id self, SEL cmd, const void *glyphs, const CGSize *advances, unsigned long count) {
    id mask = AT(id, self, oMask), surface = AT(id, self, oSurface);
    if (mask == nil || surface == nil || count == 0 || CGImageGetBitsPerPixel((CGImageRef) surface) != 32) { sShow(self, cmd, glyphs, advances, count); return; }
    const int *v = &AT(int, self, oViewport);
    long width = (long) CGImageGetWidth((CGImageRef) surface), height = (long) CGImageGetHeight((CGImageRef) surface);
    long x0 = v[0] > 0 ? v[0] : 0, y0 = v[1] > 0 ? v[1] : 0, x1 = (long) v[0] + v[2], y1 = (long) v[1] + v[3];
    if (x1 > width) x1 = width;
    if (y1 > height) y1 = height;
    if (advances != NULL) { // where the glyphs can be: along their advances, with room for what reaches out of them
        CGAffineTransform t = sTextMatrix(self);
        double a = hypot(t.a, t.b), b = hypot(t.c, t.d), room = 3 * fabs(sPointSize(sState(self))) * (a > b ? a : b) + 4, x = t.tx, y = t.ty, l = x, r = x, u = y, d = y;
        for (unsigned long i = 0; i < count; i++) {
            x += advances[i].width * t.a + advances[i].height * t.c;
            y += advances[i].width * t.b + advances[i].height * t.d;
            l = fmin(l, x); r = fmax(r, x); u = fmin(u, y); d = fmax(d, y);
        }
        if (isfinite(l) && isfinite(r) && isfinite(u) && isfinite(d) && fabs(l) < 1e8 && fabs(r) < 1e8 && fabs(u) < 1e8 && fabs(d) < 1e8) {
            if (l - room > x0) x0 = (long) floor(l - room);
            if (u - room > y0) y0 = (long) floor(u - room);
            if (r + room < x1) x1 = (long) ceil(r + room);
            if (d + room < y1) y1 = (long) ceil(d + room);
        }
    }
    uint8_t *pixels = sBytes(surface), *through = sBytes(mask);
    size_t row = sRow(surface), maskRow = sRow(mask), wide = x1 > x0 ? (size_t) (x1 - x0) * 4 : 0;
    BOOL all = YES;
    if (pixels == NULL || through == NULL || wide == 0 || y1 <= y0 || (long) CGImageGetWidth((CGImageRef) mask) < width || (long) CGImageGetHeight((CGImageRef) mask) < height) { sShow(self, cmd, glyphs, advances, count); return; }
    for (long y = y0; all && y < y1; y++) for (long x = x0; x < x1; x++) if (through[(size_t) y * maskRow + (size_t) x] != 0xFF) { all = NO; break; }
    uint8_t *before = all ? NULL : malloc(wide * (size_t) (y1 - y0));
    if (before == NULL) { sShow(self, cmd, glyphs, advances, count); return; }
    for (long y = y0; y < y1; y++) memcpy(before + (size_t) (y - y0) * wide, pixels + (size_t) y * row + (size_t) x0 * 4, wide);
    sShow(self, cmd, glyphs, advances, count);
    for (long y = y0; y < y1; y++) {
        uint8_t *now = pixels + (size_t) y * row + (size_t) x0 * 4, *old = before + (size_t) (y - y0) * wide;
        const uint8_t *m = through + (size_t) y * maskRow + (size_t) x0;
        for (size_t x = 0; x < wide / 4; x++) {
            if (m[x] == 0xFF) continue;
            for (int i = 0; i < 4; i++) now[4 * x + (size_t) i] = (uint8_t) (old[4 * x + (size_t) i] + (((int) now[4 * x + (size_t) i] - (int) old[4 * x + (size_t) i]) * m[x]) / 255);
        }
    }
    free(before);
}
// Text inside a transparency layer goes into the layer. Onyx2D wrote it into the surface under the layer, where the layer's own fill then
// covered it: the chord names on the pads of Logic's play surface were missing.
static void LBShowClipped(id self, SEL cmd, const void *glyphs, const CGSize *advances, unsigned long count) {
    id layers = AT(id, self, oLayers), layer = layers ? ((id (*)(id, SEL)) objc_msgSend)(layers, sel_registerName("lastObject")) : nil, surface = layer ? sLayerSurface(layer) : nil;
    if (surface == nil) { LBShowOnSurface(self, cmd, glyphs, advances, count); return; }
    id under = AT(id, self, oSurface);
    AT(id, self, oSurface) = surface;
    @try { LBShowOnSurface(self, cmd, glyphs, advances, count); } @finally { AT(id, self, oSurface) = under; }
}
__attribute__((constructor)) static void LBInstallGlyphClip(void) {
    if (getenv("LB_NO_GLYPH_CLIP")) return;
    Class context = objc_getClass("O2Context_builtin_FT"), bitmap = objc_getClass("O2BitmapContext"), plain = objc_getClass("O2Context_builtin");
    Ivar m = plain ? class_getInstanceVariable(plain, "_clipMask") : NULL, s = bitmap ? class_getInstanceVariable(bitmap, "_surface") : NULL, x = plain ? class_getInstanceVariable(plain, "_vpx") : NULL, h = plain ? class_getInstanceVariable(plain, "_vpheight") : NULL;
    Method show = context ? class_getInstanceMethod(context, sel_registerName("showGlyphs:advances:count:")) : NULL;
    sBytes = (void *(*)(id)) dlsym(RTLD_DEFAULT, "O2SurfaceGetPixelBytes"); sRow = (size_t (*)(id)) dlsym(RTLD_DEFAULT, "O2SurfaceGetBytesPerRow");
    sTextMatrix = (CGAffineTransform (*)(id)) dlsym(RTLD_DEFAULT, "O2ContextGetTextRenderingMatrix"); sPointSize = (CGFloat (*)(void *)) dlsym(RTLD_DEFAULT, "O2GStatePointSize");
    sState = (void *(*)(id)) dlsym(RTLD_DEFAULT, "O2ContextCurrentGState");
    Ivar l = plain ? class_getInstanceVariable(plain, "_layerStack") : NULL; sLayerSurface = (id (*)(id)) dlsym(RTLD_DEFAULT, "O2LayerGetSurface");
    if (!l || !sLayerSurface || !m || !s || !x || !h || ivar_getOffset(h) - ivar_getOffset(x) != 12 || !show || !sBytes || !sRow || !sTextMatrix || !sPointSize || !sState) { fprintf(stderr, "LB_GLYPH_CLIP not installed\n"); return; }
    oMask = ivar_getOffset(m); oSurface = ivar_getOffset(s); oLayers = ivar_getOffset(l); oViewport = ivar_getOffset(x);
    sShow = (__typeof__(sShow)) method_setImplementation(show, (IMP) LBShowClipped);
}
