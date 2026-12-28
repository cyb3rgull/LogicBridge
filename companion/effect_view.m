// LogicBridge R566: what lies behind an NSVisualEffectView, blurred.
//
// AppKit's class filled itself with the window's background, whatever it was asked for. With blendingMode withinWindow it is put over a window's content while
// something is in front of it: Logic's Sound Library behind the page of a pack was a grey, empty window. Such a view draws what has been drawn below it in the
// same window, blurred and with the material's colour over it. It only looks at the bitmap it draws into; where it has one of its own (a view with a layer) or the
// content below is not complete, it is filled as before.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static IMP sDraw;
static CGRect boundsOf(id view) { return ((CGRect (*)(id, SEL)) objc_msgSend_stret)(view, S("bounds")); }
static int within(id view) { return MSG(long)(view, S("blendingMode")) == 1 && MSG(id)(view, S("layer")) == nil; }
static signed char isOpaque(id self, SEL cmd) { return !within(self); }
// One pass of a box over the rows or the columns of n x m pixels with three values each.
static void box(const float *from, float *to, int count, int lines, int step, int line, int radius) {
    float share = 1.f / (2 * radius + 1);
    for (int l = 0; l < lines; l++) {
        const float *a = from + (size_t) l * line; float *b = to + (size_t) l * line; float sum[3] = {0};
        for (int i = -radius; i <= radius; i++) for (int k = 0; k < 3; k++) sum[k] += a[(size_t) (i < 0 ? 0 : i >= count ? count - 1 : i) * step + k];
        for (int i = 0; i < count; i++) {
            const float *in = a + (size_t) (i + radius + 1 >= count ? count - 1 : i + radius + 1) * step, *out = a + (size_t) (i - radius < 0 ? 0 : i - radius) * step;
            for (int k = 0; k < 3; k++) { b[(size_t) i * step + k] = sum[k] * share; sum[k] += in[k] - out[k]; }
        }
    }
}
enum { kPart = 4 }; // the picture is blurred at a quarter of its size
static int blurred(id view, CGRect dest) {
    static int trace = -1; if (trace < 0) trace = getenv("LB_TRACE_EFFECT") != NULL;
    CGContextRef context = MSG(CGContextRef)(MSG(id)((id) objc_getClass("NSGraphicsContext"), S("currentContext")), S("graphicsPort"));
    if (context == NULL || !MSG(signed char, Class)((id) context, S("isKindOfClass:"), objc_getClass("O2BitmapContext"))) return 0;
    CGAffineTransform t = CGContextGetCTM(context); CGRect r = CGContextConvertRectToDeviceSpace(context, dest);
    size_t stride = CGBitmapContextGetBytesPerRow(context), wide = CGBitmapContextGetWidth(context), high = CGBitmapContextGetHeight(context);
    const unsigned char *source = CGBitmapContextGetData(context); unsigned info = CGBitmapContextGetBitmapInfo(context);
    int left = (int) ceil(r.origin.x - 0.01), top = (int) ceil(r.origin.y - 0.01), width = (int) floor(r.origin.x + r.size.width + 0.01) - left, height = (int) floor(r.origin.y + r.size.height + 0.01) - top;
    if (trace) fprintf(stderr, "LB_EFFECT material %ld ctm %g %g %g %g to %d,%d %dx%d of %zux%zu info %x\n", MSG(long)(view, S("material")), t.a, t.b, t.c, t.d, left, top, width, height, wide, high, info);
    if (t.b != 0 || t.c != 0 || t.a <= 0 || t.d == 0 || source == NULL || CGBitmapContextGetBitsPerPixel(context) != 32 || (info != 0x2002 && info != 0x4001) || left < 0 || top < 0 || width < 8 || height < 8 ||
        (size_t) (left + width) > wide || (size_t) (top + height) > high) return 0;
    int nx = width / kPart, ny = height / kPart, bgra = info == 0x2002, radius = (int) fmax(1, round(30 * t.a / kPart / 2));
    float *a = malloc((size_t) nx * ny * 12), *b = malloc((size_t) nx * ny * 12); int whole = a != NULL && b != NULL;
    for (int j = 0; whole && j < ny; j++) for (int i = 0; i < nx; i++) {
        unsigned sum[3] = {0};
        for (int y = 0; y < kPart; y++) {
            const unsigned char *p = source + stride * (top + j * kPart + y) + 4 * (size_t) (left + i * kPart);
            for (int x = 0; x < kPart; x++, p += 4) { if (p[3] < 250) whole = 0; for (int k = 0; k < 3; k++) sum[k] += p[bgra ? 2 - k : k]; }
        }
        for (int k = 0; k < 3; k++) a[((size_t) j * nx + i) * 3 + k] = sum[k] / (float) (kPart * kPart);
    }
    CGImageRef picture = NULL;
    if (whole) {
        for (int pass = 0; pass < 3; pass++) { box(a, b, nx, ny, 3, nx * 3, radius); box(b, a, ny, nx, nx * 3, 3, radius); }
        id name = MSG(id)(MSG(id)(view, S("effectiveAppearance")), S("name")); const char *text = name != nil ? MSG(const char *)(name, S("UTF8String")) : "";
        int dark = strstr(text, "Dark") != NULL; float tint = dark ? 38 : 246, share = dark ? 0.62f : 0.66f;
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB(); CGContextRef small = CGBitmapContextCreate(NULL, nx, ny, 8, 0, rgb, 0x4001); CGColorSpaceRelease(rgb);
        unsigned char *out = small != NULL ? CGBitmapContextGetData(small) : NULL; size_t row = small != NULL ? CGBitmapContextGetBytesPerRow(small) : 0;
        for (int j = 0; out != NULL && j < ny; j++) for (int i = 0; i < nx; i++) {
            const float *p = a + ((size_t) j * nx + i) * 3; unsigned char *q = out + row * (size_t) (t.d > 0 ? j : ny - 1 - j) + 4 * (size_t) i; float grey = 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
            for (int k = 0; k < 3; k++) { float v = (grey + (p[k] - grey) * 1.4f) * (1 - share) + tint * share; q[k] = (unsigned char) (v < 0 ? 0 : v > 255 ? 255 : v + 0.5f); }
            q[3] = 255;
        }
        if (out != NULL) picture = CGBitmapContextCreateImage(small);
        if (small != NULL) CGContextRelease(small);
    }
    free(a); free(b); if (trace) fprintf(stderr, "LB_EFFECT %s\n", picture != NULL ? "blurred" : "not complete below");
    if (picture == NULL) return 0;
    CGContextSaveGState(context); CGContextSetInterpolationQuality(context, kCGInterpolationHigh); CGContextDrawImage(context, dest, picture); CGContextRestoreGState(context); CGImageRelease(picture); return 1;
}
static void draw(id self, SEL cmd, CGRect rect) {
    if (within(self) && blurred(self, boundsOf(self))) return;
    ((void (*)(id, SEL, CGRect)) sDraw)(self, cmd, rect);
}
// Something below is another: all of it is drawn anew, as every pixel here is made of many below.
static void willDraw(id self, SEL cmd) {
    struct objc_super up = {self, class_getSuperclass(objc_getClass("NSVisualEffectView"))};
    if (within(self)) MSG(void, signed char)(self, S("setNeedsDisplay:"), 1);
    ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&up, cmd);
}
static void setBlending(id self, SEL cmd, long mode) {
    Ivar v = class_getInstanceVariable(objc_getClass("NSVisualEffectView"), "_blendingMode"); long *kept = (long *) ((char *) self + ivar_getOffset(v));
    if (*kept == mode) return; *kept = mode; MSG(void, signed char)(self, S("setNeedsDisplay:"), 1);
}
__attribute__((constructor)) static void LBInstallEffectView(void) {
    Class c = objc_getClass("NSVisualEffectView"); if (c == Nil || getenv("LB_NO_EFFECT_VIEW") != NULL) return;
    Method m = class_getInstanceMethod(c, S("drawRect:")); sDraw = method_setImplementation(m, (IMP) draw);
    class_replaceMethod(c, S("isOpaque"), (IMP) isOpaque, "c@:"); class_replaceMethod(c, S("viewWillDraw"), (IMP) willDraw, "v@:"); class_replaceMethod(c, S("setBlendingMode:"), (IMP) setBlending, "v@:q");
}
