// LogicBridge R540: clipping to the shape of an image (CGContextClipToMask) costs what the image covers.
//
// Onyx2D made a mask as large as the whole bitmap for every such clip and went over all of its pixels. Logic clips to an image for the name of
// each region: with an arrange area of one and a half million pixels that was a quarter of the time the area took to draw. Only the pixels of
// the clip's viewport are ever read from a mask. So the viewport is narrowed to the image first (nothing is painted outside of it), only the
// pixels inside are set, and the mask of an earlier clip is used again, as Onyx2D itself does it for clips to a path.
// LB_NO_CLIP_MASK=1: the old way. LB_VERIFY_CLIP=1: both ways, compared.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define AT(type, object, offset) (*(type *) ((char *) (void *) (object) + (offset)))
#define SEND(type, o, s) ((type (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s))
typedef struct { uint8_t b, g, r, a; } Pixel;
static IMP sOld;
static ptrdiff_t oMask, oSpare, oViewport, oSurface;
static struct {
    void *(*state)(id); id (*clip)(void *); void (*reset)(id), (*nonZero)(id, id), (*evenOdd)(id, id);
    int (*type)(id); id (*object)(id); CGRect (*rect)(id); CGAffineTransform (*transform)(id);
    size_t (*width)(id), (*height)(id), (*row)(id); void *(*bytes)(id); signed char (*isMask)(id); unsigned (*alpha)(id);
    Pixel *(*read)(id, int, int, Pixel *, int); id (*gray)(void); void (*release)(id);
} f;
static uint8_t covers(BOOL isMask, unsigned alpha, Pixel p) {
    if (isMask) return 255 - p.r;
    return (alpha >= 1 && alpha <= 4) || alpha == 7 ? p.a : (uint8_t) ((p.r + p.g + p.b) / 3);
}
static void LBClipToImage(id self, id phase) {
    id image = f.object(phase), surface = AT(id, self, oSurface);
    long wide = (long) f.width(image), high = (long) f.height(image), width = (long) f.width(surface), height = (long) f.height(surface);
    CGRect rect = f.rect(phase);
    if (width <= 0 || height <= 0) return;
    int *v = &AT(int, self, oViewport);
    BOOL fresh = AT(id, self, oMask) == nil;
    if (fresh) {
        id spare = AT(id, self, oSpare);
        if (spare != nil && (long) f.width(spare) == width && (long) f.height(spare) == height) AT(id, self, oMask) = spare;
        else {
            if (spare) SEND(void, spare, "release");
            id gray = f.gray();
            AT(id, self, oMask) = ((id (*)(id, SEL, void *, size_t, size_t, size_t, size_t, id, unsigned)) objc_msgSend)(SEND(id, (id) objc_getClass("O2Surface"), "alloc"),
                sel_registerName("initWithBytes:width:height:bitsPerComponent:bytesPerRow:colorSpace:bitmapInfo:"), NULL, (size_t) width, (size_t) height, 8, 0, gray, 0);
            f.release(gray);
        }
        AT(id, self, oSpare) = nil;
        if (AT(id, self, oMask) == nil) return;
    }
    uint8_t *bytes = f.bytes(AT(id, self, oMask));
    size_t row = f.row(AT(id, self, oMask));
    // (createImageToSurfaceTransform of O2Context_builtin.m)
    CGAffineTransform place = CGAffineTransformMakeTranslation(rect.origin.x, rect.origin.y);
    place = CGAffineTransformConcat(CGAffineTransformScale(place, rect.size.width / (double) wide, rect.size.height / (double) high), f.transform(phase));
    place = CGAffineTransformConcat(CGAffineTransformScale(CGAffineTransformMakeTranslation(0, high), 1, -1), place);
    BOOL nothing = wide == 0 || high == 0 || rect.size.width == 0 || rect.size.height == 0;
    double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
    for (int i = 0; !nothing && i < 4; i++) {
        CGPoint p = CGPointApplyAffineTransform(CGPointMake(i == 1 || i == 2 ? wide : 0, i >= 2 ? high : 0), place);
        x0 = fmin(x0, p.x); x1 = fmax(x1, p.x); y0 = fmin(y0, p.y); y1 = fmax(y1, p.y);
    }
    long l = v[0] > 0 ? v[0] : 0, t = v[1] > 0 ? v[1] : 0, r = v[0] + (long) v[2] < width ? v[0] + (long) v[2] : width, b = v[1] + (long) v[3] < height ? v[1] + (long) v[3] : height;
    if (nothing || !(x1 > x0)) r = l;
    else {
        if (floor(x0) > l) l = (long) fmin(floor(x0), r);
        if (floor(y0) > t) t = (long) fmin(floor(y0), b);
        if (ceil(x1) < r) r = (long) fmax(ceil(x1), l);
        if (ceil(y1) < b) b = (long) fmax(ceil(y1), t);
    }
    if (r <= l || b <= t) { v[0] = (int) l; v[1] = (int) t; v[2] = v[3] = 0; return; }
    v[0] = (int) l; v[1] = (int) t; v[2] = (int) (r - l); v[3] = (int) (b - t);
    CGAffineTransform back = CGAffineTransformInvert(place);
    BOOL isMask = f.isMask(image);
    unsigned alpha = f.alpha(image);
    Pixel *line = malloc((size_t) wide * sizeof(Pixel));
    long had = -1;
    for (long y = t; line != NULL && y < b; y++) {
        uint8_t *to = bytes + (size_t) y * row;
        for (long x = l; x < r; x++) {
            CGPoint p = CGPointApplyAffineTransform(CGPointMake(x + 0.5, y + 0.5), back);
            long u = (long) floor(p.x), w = (long) floor(p.y);
            if (u < 0 || w < 0 || u >= wide || w >= high) { to[x] = 0; continue; }
            if (w != had) {
                Pixel *direct = f.read(image, 0, (int) w, line, (int) wide);
                if (direct != NULL) memcpy(line, direct, (size_t) wide * sizeof(Pixel));
                had = w;
            }
            unsigned c = covers(isMask, alpha, line[u]);
            to[x] = fresh ? (uint8_t) c : (uint8_t) ((to[x] * c + 127) / 255);
        }
    }
    free(line);
}
static void LBClipToState(id self, SEL cmd, id clipState) {
    id phases = SEND(id, f.clip(f.state(self)), "clipPhases");
    unsigned long count = SEND(unsigned long, phases, "count");
    BOOL images = NO;
    for (unsigned long i = 0; i < count && !images; i++) images = f.type(((id (*)(id, SEL, unsigned long)) objc_msgSend)(phases, sel_registerName("objectAtIndex:"), i)) == 2;
    if (!images) { ((void (*)(id, SEL, id)) sOld)(self, cmd, clipState); return; }
    static int verify = -1;
    if (verify < 0) verify = getenv("LB_VERIFY_CLIP") != NULL;
    uint8_t *was = NULL;
    int old[4] = {0, 0, 0, 0}, *v = &AT(int, self, oViewport);
    size_t row = 0, high = 0;
    if (verify) {
        ((void (*)(id, SEL, id)) sOld)(self, cmd, clipState);
        id mask = AT(id, self, oMask);
        memcpy(old, v, sizeof old);
        if (mask) { row = f.row(mask); high = f.height(mask); was = malloc(row * high); if (was) memcpy(was, f.bytes(mask), row * high); }
    }
    f.reset(self);
    if (AT(id, self, oMask) != nil) {
        if (AT(id, self, oSpare)) SEND(void, AT(id, self, oSpare), "release");
        AT(id, self, oSpare) = AT(id, self, oMask);
        AT(id, self, oMask) = nil;
    }
    for (unsigned long i = 0; i < count; i++) {
        id phase = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(phases, sel_registerName("objectAtIndex:"), i);
        switch (f.type(phase)) {
        case 0: f.nonZero(self, f.object(phase)); break;
        case 1: f.evenOdd(self, f.object(phase)); break;
        case 2: LBClipToImage(self, phase); break;
        }
    }
    if (verify) {
        static unsigned clips, different;
        size_t bad = 0;
        const uint8_t *now = AT(id, self, oMask) ? f.bytes(AT(id, self, oMask)) : NULL;
        for (int y = old[1]; was && y < old[1] + old[3] && y < (int) high; y++) for (int x = old[0]; x < old[0] + old[2] && x < (int) row; x++) {
            BOOL in = x >= v[0] && x < v[0] + v[2] && y >= v[1] && y < v[1] + v[3];
            bad += was[(size_t) y * row + (size_t) x] != (in ? now ? now[(size_t) y * row + (size_t) x] : 255 : 0);
        }
        clips++;
        if (bad) different++;
        if (bad || clips % 50 == 0) fprintf(stderr, "LB_VERIFY_CLIP %u clips, %u different; %zu pixels of %dx%d (now %dx%d)\n", clips, different, bad, old[2], old[3], v[2], v[3]);
        free(was);
    }
}
__attribute__((constructor)) static void LBInstallClipMask(void) {
    if (getenv("LB_NO_CLIP_MASK")) return;
    Class c = objc_getClass("O2Context_builtin"), bitmap = objc_getClass("O2BitmapContext");
    Ivar mask = c ? class_getInstanceVariable(c, "_clipMask") : NULL, spare = c ? class_getInstanceVariable(c, "_clipMaskSpare") : NULL, x = c ? class_getInstanceVariable(c, "_vpx") : NULL,
         h = c ? class_getInstanceVariable(c, "_vpheight") : NULL, s = bitmap ? class_getInstanceVariable(bitmap, "_surface") : NULL;
    Method m = c ? class_getInstanceMethod(c, sel_registerName("clipToState:")) : NULL;
    struct { void *to; const char *name; } all[] = {{&f.state, "O2ContextCurrentGState"}, {&f.clip, "O2GStateClipState"}, {&f.reset, "O2ContextDeviceClipReset_builtin"},
        {&f.nonZero, "O2ContextDeviceClipToNonZeroPath_builtin"}, {&f.evenOdd, "O2ContextDeviceClipToEvenOddPath_builtin"}, {&f.type, "O2ClipPhasePhaseType"}, {&f.object, "O2ClipPhaseObject"},
        {&f.rect, "O2ClipPhaseRect"}, {&f.transform, "O2ClipPhaseTransform"}, {&f.width, "O2ImageGetWidth"}, {&f.height, "O2ImageGetHeight"}, {&f.row, "O2SurfaceGetBytesPerRow"},
        {&f.bytes, "O2SurfaceGetPixelBytes"}, {&f.isMask, "O2ImageIsMask"}, {&f.alpha, "O2ImageGetAlphaInfo"}, {&f.read, "O2Image_read_argb8u"}, {&f.gray, "O2ColorSpaceCreateDeviceGray"}, {&f.release, "O2ColorSpaceRelease"}};
    BOOL complete = mask && spare && x && h && s && m && ivar_getOffset(h) - ivar_getOffset(x) == 12;
    for (unsigned i = 0; complete && i < sizeof all / sizeof *all; i++) if ((*(void **) all[i].to = dlsym(RTLD_DEFAULT, all[i].name)) == NULL) { fprintf(stderr, "LB_CLIP_MASK no %s\n", all[i].name); complete = NO; }
    if (!complete) { fprintf(stderr, "LB_CLIP_MASK not installed\n"); return; }
    oMask = ivar_getOffset(mask); oSpare = ivar_getOffset(spare); oViewport = ivar_getOffset(x); oSurface = ivar_getOffset(s);
    sOld = method_setImplementation(m, (IMP) LBClipToState);
}
