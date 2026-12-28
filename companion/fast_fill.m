// LogicBridge: large areas of one colour, and layers that draw their own bitmap, without the work that gives the same pixels.
//
// 1. -[O2Context_builtin drawPath:] sends every rectangle through the edge rasterizer. A large rectangle on whole pixels that
//    is not clipped by a shape gets one pixel from Onyx2D itself (two, over different pixels: equal results mean that the
//    colour covers what was there), and the rest are copies of it. Only for the blend modes normal and copy. Everything else goes the old way.
// 2. -[CALayer display] clears a bitmap that is made empty, and copies the finished bitmap into an image although nobody
//    draws into it any more. The image takes the bytes over.
// LB_NO_FAST_FILL=1, LB_NO_LAYER_DISPLAY=1: the old way. LB_VERIFY_FILL=1: every fill is compared with the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define SELN(name) ({ static SEL lbSel; if (!lbSel) lbSel = sel_registerName(name); lbSel; })

static ptrdiff_t oPath, oLayers, oClipMask, oSurface, oState, oViewport, oDevice, oUser, oFill, oBlend, oElements, oPoints, oElementCount, oPointCount, oLineWidth;
#define AT(type, object, offset) (*(type *) ((char *) (void *) (object) + (offset)))
static void (*sDrawPath)(id, SEL, int);
static void *(*sPixelBytes)(id), *(*sPattern)(void *);
static size_t (*sRowBytes)(id);

// ---- the part of a view's bitmap that is one colour ----
// Containers fill themselves with a colour, and their bitmaps of up to 11 MB went to the GPU again at every step of a drag. A bitmap
// remembers the largest rectangle known to be of one colour; where nothing else of it is shown, the compositor takes the colour
// (fast_render.m). Whatever else is drawn makes it forget: AppKit's NSViewScaledLayerContext calls LBPlainLost before it draws.
// LB_NO_PLAIN_PARTS=1: off.
typedef struct { long l, t, r, b; uint32_t pixel; } LBPlain;
static char sPlainKey;
static Class sViewContext, sWindowContext; // (the bitmap of a window: most of it is the colour of its frame, under the views)
static inline BOOL tracked(id context) { Class c = object_getClass(context); return c == sViewContext || (c == sWindowContext && c != Nil); }
// What a fast fill is told and what it tells. (Paths are drawn on other threads too: this is on the stack of LBDrawPath.)
typedef struct { LBPlain known, done; BOOL fast, whole; } LBFill;
static LBPlain *plainOf(id surface) { return (LBPlain *) MSG(void *)(objc_getAssociatedObject(surface, &sPlainKey), SELN("mutableBytes")); }
static double areaOf(const LBPlain *p) { return p->r > p->l && p->b > p->t ? (double) (p->r - p->l) * (double) (p->b - p->t) : 0; }
static void setPlain(id surface, const LBPlain *p) {
    LBPlain *old = plainOf(surface);
    if (old) { *old = *p; return; }
    if (areaOf(p) == 0) return;
    id data = MSG(id, const void *, unsigned long)((id) objc_getClass("NSMutableData"), SELN("dataWithBytes:length:"), p, sizeof *p);
    objc_setAssociatedObject(surface, &sPlainKey, data, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// What is left of p when something was drawn in s: the largest of the four parts beside it.
static LBPlain without(LBPlain p, LBPlain s) {
    if (areaOf(&p) == 0 || areaOf(&s) == 0 || s.r <= p.l || s.l >= p.r || s.b <= p.t || s.t >= p.b) return p;
    LBPlain parts[4] = {p, p, p, p};
    parts[0].b = s.t; parts[1].t = s.b; parts[2].r = s.l; parts[3].l = s.r;
    int best = 0;
    for (int i = 1; i < 4; i++) if (areaOf(&parts[i]) > areaOf(&parts[best])) best = i;
    return parts[best];
}
// p and a rectangle s next to it or over it, of the same colour: one rectangle that is all of that colour.
static LBPlain joined(LBPlain p, LBPlain s) {
    if (areaOf(&p) > 0 && p.pixel == s.pixel && s.l == p.l && s.r == p.r && s.t <= p.b && s.b >= p.t) {
        if (p.t < s.t) s.t = p.t;
        if (p.b > s.b) s.b = p.b;
        return s;
    }
    if (areaOf(&p) > 0 && p.pixel == s.pixel && s.t == p.t && s.b == p.b && s.l <= p.r && s.r >= p.l) {
        if (p.l < s.l) s.l = p.l;
        if (p.r > s.r) s.r = p.r;
        return s;
    }
    LBPlain best = areaOf(&s) >= areaOf(&p) ? s : p;
    if (areaOf(&p) > 0 && areaOf(&s) > 0 && p.pixel == s.pixel) { // (R556) side by side, one of them higher: what both reach
        LBPlain beside = {p.l < s.l ? p.l : s.l, p.t > s.t ? p.t : s.t, p.r > s.r ? p.r : s.r, p.b < s.b ? p.b : s.b, s.pixel};
        if (s.l <= p.r && s.r >= p.l && areaOf(&beside) > areaOf(&best)) best = beside;
        LBPlain below = {p.l > s.l ? p.l : s.l, p.t < s.t ? p.t : s.t, p.r < s.r ? p.r : s.r, p.b > s.b ? p.b : s.b, s.pixel};
        if (s.t <= p.b && s.b >= p.t && areaOf(&below) > areaOf(&best)) best = below;
    }
    return best;
}
static LBPlain viewportOf(id self) {
    const int *v = &AT(int, self, oViewport);
    return (LBPlain) {v[0], v[1], (long) v[0] + v[2], (long) v[1] + v[3], 0};
}
static int sTraceLost = -1;
// Something other than an even fill is drawn, at most in `reach` (device pixels), or anywhere where that is null.
static void LBPlainLost(id context, BOOL all, CGRect reach) {
    if (sTraceLost < 0) sTraceLost = getenv("LB_TRACE_PLAIN") != NULL;
    if (sViewContext == Nil || !tracked(context)) return;
    id surface = AT(id, context, oSurface);
    LBPlain *p = surface ? plainOf(surface) : NULL;
    if (p == NULL || areaOf(p) == 0) return;
    LBPlain v = viewportOf(context);
    double x0 = floor(reach.origin.x) - 2, y0 = floor(reach.origin.y) - 2, x1 = ceil(reach.origin.x + reach.size.width) + 2, y1 = ceil(reach.origin.y + reach.size.height) + 2;
    if (!CGRectIsNull(reach) && x0 > -1e9 && y0 > -1e9 && x1 < 1e9 && y1 < 1e9 && x1 >= x0 && y1 >= y0) {
        if (x0 > v.l) v.l = (long) x0;
        if (y0 > v.t) v.t = (long) y0;
        if (x1 < v.r) v.r = (long) x1;
        if (y1 < v.b) v.b = (long) y1;
    }
    if (sTraceLost && areaOf(p) > 10000) fprintf(stderr, "LB_PLAIN_LOST %p %d reach %ld,%ld-%ld,%ld\n", (void *) surface, all, v.l, v.t, v.r, v.b);
    if (all) p->r = p->l; else *p = without(*p, v);
}
// The pixels of one bitmap were copied to another, new one (dx, dy further; only those that land from x0,y0 to x1,y1).
// From nothing: the bitmap is new, and clear there.
static void LBPlainCopied(id from, id to, long dx, long dy, long x0, long y0, long x1, long y1) {
    if (sViewContext == Nil || object_getClass(to) != sViewContext) return;
    if (from == nil) { LBPlain clear = {x0, y0, x1, y1, 0}; setPlain(AT(id, to, oSurface), &clear); return; }
    id target = AT(id, to, oSurface);
    // (Of another kind of context nothing is known: what it covers is lost.)
    LBPlain *had = object_getClass(from) == sViewContext ? plainOf(AT(id, from, oSurface)) : NULL, *now = plainOf(target), over = {x0, y0, x1, y1, 0};
    LBPlain left = now ? without(*now, over) : (LBPlain) {0, 0, 0, 0, 0};
    if (had != NULL && areaOf(had) > 0) {
        LBPlain p = {had->l + dx, had->t + dy, had->r + dx, had->b + dy, had->pixel};
        if (p.l < x0) p.l = x0;
        if (p.t < y0) p.t = y0;
        if (p.r > x1) p.r = x1;
        if (p.b > y1) p.b = y1;
        if (areaOf(&p) > 0) left = joined(left, p);
    }
    setPlain(target, &left);
}
// The part of l,t to r,b (changed to it) that is known to be of one colour, and which (as it is in the bitmap).
__attribute__((visibility("hidden"))) BOOL LBPlainPart(id surface, long *l, long *t, long *r, long *b, uint32_t *pixel) {
    LBPlain *p = sViewContext ? plainOf(surface) : NULL;
    static int trace = -1, all = -1;
    if (trace < 0) trace = getenv("LB_TRACE_PLAIN") != NULL;
    if (all < 0) all = getenv("LB_VERIFY_PLAIN") != NULL;
    if (trace && (*r - *l) * (*b - *t) > 10000)
        fprintf(stderr, "LB_PLAIN %p %ld,%ld-%ld,%ld shown, known %ld,%ld-%ld,%ld %08x\n", (void *) surface, *l, *t, *r, *b, p ? p->l : 0, p ? p->t : 0, p ? p->r : 0, p ? p->b : 0, p ? p->pixel : 0);
    if (p == NULL) return NO;
    long x0 = *l > p->l ? *l : p->l, y0 = *t > p->t ? *t : p->t, x1 = *r < p->r ? *r : p->r, y1 = *b < p->b ? *b : p->b;
    if (x1 <= x0 || y1 <= y0) return NO;
    // (Who writes into the bytes without a drawing call is found by looking at some rows.)
    const uint8_t *bytes = sPixelBytes(surface);
    size_t row = sRowBytes(surface);
    long rows = all ? y1 - y0 : 8;
    for (long i = 0; bytes != NULL && i < rows; i++) {
        const uint32_t *line = (const uint32_t *) (const void *) (bytes + (size_t) (all ? y0 + i : y0 + (y1 - y0) * (2 * i + 1) / 16) * row);
        for (long x = x0; x < x1; x++) if (line[x] != p->pixel) {
            if (all) fprintf(stderr, "LB_VERIFY plain part wrong: %p %ld,%ld in %ld,%ld-%ld,%ld is %08x, not %08x\n", (void *) surface, x, y0 + i, x0, y0, x1, y1, line[x], p->pixel);
            p->r = p->l;
            return NO;
        }
    }
    *l = x0; *t = y0; *r = x1; *b = y1; *pixel = p->pixel;
    return bytes != NULL;
}

// For AppKit: a window's bitmap was made that shows the bytes of one before it, whose part this was (R556).
__attribute__((visibility("default"))) void LBWindowPlainGiven(id surface, long l, long t, long r, long b, uint32_t pixel) {
    LBPlain p = {l, t, r, b, pixel};
    if (sWindowContext != Nil && areaOf(&p) > 0) setPlain(surface, &p);
}
// For AppKit: the same for a window's bitmap.
__attribute__((visibility("default"))) BOOL LBWindowPlainPart(id surface, long *l, long *t, long *r, long *b, uint32_t *pixel) { return LBPlainPart(surface, l, t, r, b, pixel); }

static void LBDrawPathOf(id self, SEL cmd, int mode, LBFill *fill);
static void LBDrawPath(id self, SEL cmd, int mode) {
    if (sViewContext == Nil || !tracked(self) || AT(id, self, oSurface) == nil) { LBDrawPathOf(self, cmd, mode, NULL); return; }
    // What the path may reach counts as unknown; a fast fill then says what it left there.
    id surface = AT(id, self, oSurface), path = AT(id, self, oPath), state = AT(id, self, oState);
    LBPlain reach = viewportOf(self), *had = plainOf(surface), p = had ? *had : (LBPlain) {0, 0, 0, 0, 0}, before = p;
    size_t count = path ? AT(size_t, path, oPointCount) : 0;
    if (mode <= 1 && state != nil && count > 0 && count <= 64) {
        const CGPoint *points = AT(CGPoint *, path, oPoints);
        CGAffineTransform device = AT(CGAffineTransform, state, oDevice), user = AT(CGAffineTransform, state, oUser);
        if (fabs(user.a * user.d - user.b * user.c) > 1e-9) {
            CGAffineTransform toDevice = CGAffineTransformConcat(CGAffineTransformInvert(user), device);
            double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
            for (size_t i = 0; i < count; i++) { CGPoint d = CGPointApplyAffineTransform(points[i], toDevice); x0 = fmin(x0, d.x); x1 = fmax(x1, d.x); y0 = fmin(y0, d.y); y1 = fmax(y1, d.y); }
            if (x0 > -1e9 && y0 > -1e9 && x1 < 1e9 && y1 < 1e9) {
                if (floor(x0) - 1 > reach.l) reach.l = (long) floor(x0) - 1;
                if (floor(y0) - 1 > reach.t) reach.t = (long) floor(y0) - 1;
                if (ceil(x1) + 1 < reach.r) reach.r = (long) ceil(x1) + 1;
                if (ceil(y1) + 1 < reach.b) reach.b = (long) ceil(y1) + 1;
            }
        }
    }
    p = without(p, reach);
    if (sTraceLost > 0 && areaOf(&before) > 10000 && areaOf(&p) < areaOf(&before)) fprintf(stderr, "LB_PLAIN_PATH %p mode %d points %zu reach %ld,%ld-%ld,%ld of %ld,%ld-%ld,%ld\n", (void *) surface, mode, count, reach.l, reach.t, reach.r, reach.b, before.l, before.t, before.r, before.b);
    if (had) *had = p;
    LBFill fill = {before, {0, 0, 0, 0, 0}, NO, NO};
    LBDrawPathOf(self, cmd, mode, &fill);
    if (fill.fast) {
        // Nothing beside the whole pixels was touched and the colour is that of before: nothing was lost.
        BOOL inside = fill.done.l >= before.l && fill.done.r <= before.r && fill.done.t >= before.t && fill.done.b <= before.b, same = fill.whole && before.pixel == fill.done.pixel;
        p = same && inside && areaOf(&before) > 0 ? before : joined(same ? before : p, fill.done);
        setPlain(surface, &p);
    }
}
// Whether a part said to be of one colour is (some of its rows are looked at: who writes into the bytes without a drawing call is found so).
static BOOL stillPlain(const uint8_t *bytes, size_t row, const LBPlain *p) {
    for (long i = 0; i < 8; i++) {
        const uint32_t *line = (const uint32_t *) (const void *) (bytes + (size_t) (p->t + (p->b - p->t) * (2 * i + 1) / 16) * row);
        const uint32_t pixel = p->pixel;
        long x = p->l;
        for (; x + 32 <= p->r; x += 32) { // (R559: 32 at a time)
            uint32_t other = 0;
            for (int k = 0; k < 32; k++) other |= line[x + k] ^ pixel;
            if (other) return NO;
        }
        for (; x < p->r; x++) if (line[x] != pixel) return NO;
    }
    return YES;
}
typedef struct { uint8_t *bytes; size_t row; long left, top, right, bottom; LBPlain same; uint32_t pixel; long parts; } LBRows;
static void fillRows(void *info, size_t part) {
    const LBRows *r = info;
    const long height = r->bottom - r->top, from = r->top + height * (long) part / r->parts, to = r->top + height * ((long) part + 1) / r->parts;
    const uint32_t pixel = r->pixel;
    for (long y = from; y < to; y++) {
        uint32_t *line = (uint32_t *) (void *) (r->bytes + (size_t) y * r->row);
        BOOL known = y >= r->same.t && y < r->same.b && r->same.l < r->same.r;
        for (long x = r->left, end = known ? r->same.l : r->right; x < end; x++) line[x] = pixel;
        for (long x = known ? r->same.r : r->right; x < r->right; x++) line[x] = pixel;
    }
}
// A translucent colour over what is there: the colour and what its alpha leaves of the pixel, rounded as O2argb8u_sover_by_coverage does.
static void blendRows(void *info, size_t part) {
    const LBRows *r = info;
    const long height = r->bottom - r->top, from = r->top + height * (long) part / r->parts, to = r->top + height * ((long) part + 1) / r->parts, count = r->right - r->left;
    const uint32_t pixel = r->pixel, keep = 255 - (pixel >> 24);
    if (pixel == 0) return;
    for (long y = from; y < to; y++) {
        uint32_t *line = (uint32_t *) (void *) (r->bytes + (size_t) y * r->row) + r->left;
        for (long x = 0; x < count; x++) {
            uint32_t under = line[x], rb = (under & 0x00FF00FF) * keep + 0x00800080, ag = ((under >> 8) & 0x00FF00FF) * keep + 0x00800080;
            rb = ((rb + ((rb >> 8) & 0x00FF00FF)) >> 8) & 0x00FF00FF;
            ag = (ag + ((ag >> 8) & 0x00FF00FF)) & 0xFF00FF00;
            line[x] = pixel + rb + ag;
        }
    }
}
static BOOL sTranslucent = YES;
// LB_TRACE_SLOW_PATHS=<microseconds>: what still takes the general way, and how long.
static void (*sRealDrawPath)(id, SEL, int);
static double sSlowPath;
static void LBTimedPath(id self, SEL cmd, int mode) {
    id path = AT(id, self, oPath), state = AT(id, self, oState);
    size_t elements = path ? AT(size_t, path, oElementCount) : 0, count = path ? AT(size_t, path, oPointCount) : 0;
    char text[400] = "";
    if (path && state) {
        const CGPoint *p = AT(CGPoint *, path, oPoints);
        CGAffineTransform t = CGAffineTransformConcat(CGAffineTransformInvert(AT(CGAffineTransform, state, oUser)), AT(CGAffineTransform, state, oDevice));
        for (size_t i = 0, n = 0; i < count && i < 6; i++) { CGPoint d = CGPointApplyAffineTransform(p[i], t); n += (size_t) snprintf(text + n, sizeof text - n, " %.2f,%.2f", d.x, d.y); }
    }
    double start = CFAbsoluteTimeGetCurrent();
    sRealDrawPath(self, cmd, mode);
    double us = (CFAbsoluteTimeGetCurrent() - start) * 1e6;
    if (us >= sSlowPath) {
        int *v = &AT(int, self, oViewport);
        fprintf(stderr, "LB_SLOW_PATH %.0f us mode %d elements %zu points %zu mask %d in %d,%d %dx%d:%s caller %p\n", us, mode, elements, count, AT(id, self, oClipMask) != nil, v[0], v[1], v[2], v[3], text, __builtin_return_address(0));
    }
}
// ---- many rectangles in one path (R555) ----
// The lines of the grid and the columns of a waveform: a path of up to some hundred upright rectangles, for which Onyx2D goes through every edge
// in every row. Here each rectangle is a few runs of pixels of the same coverage. The rules are Onyx2D's: a sample belongs to a rectangle from
// its left and top edge up to its right and bottom edge, the samples of all rectangles count once, and the colour is laid over with their share.
typedef struct { long x, width; uint64_t samples; double top, bottom; } LBStrip;
enum { kMostStrips = 3 * 2048, kMostShared = 24 };
static BOOL sManyRects = YES;
static ptrdiff_t oSamples, oSamplesX, oSamplesY, oWeight, oAlias;
static uint64_t samplesFrom(const double *at, int n, double pixel, double edge) { // those at or beyond the edge
    uint64_t all = 0;
    for (int i = 0; i < n; i++) if (pixel + at[i] >= edge) all |= 1ull << i;
    return all;
}
static void blendRun(uint8_t *bytes, size_t row, long x, long width, long top, long bottom, uint32_t pixel, uint32_t coverage) {
    const uint32_t keep = 255 - (pixel >> 24), rest = 256 - coverage, prb = pixel & 0x00FF00FF, pag = (pixel >> 8) & 0x00FF00FF;
    for (long y = top; y < bottom; y++) {
        uint32_t *line = (uint32_t *) (void *) (bytes + (size_t) y * row) + x;
        for (long i = 0; i < width; i++) {
            const uint32_t under = line[i], urb = under & 0x00FF00FF, uag = (under >> 8) & 0x00FF00FF;
            uint32_t rb = urb * keep + 0x00800080, ag = uag * keep + 0x00800080;
            rb = prb + (((rb + ((rb >> 8) & 0x00FF00FF)) >> 8) & 0x00FF00FF);
            ag = pag + (((ag + ((ag >> 8) & 0x00FF00FF)) >> 8) & 0x00FF00FF);
            if (coverage != 256) {
                rb = (((rb * coverage) >> 8) & 0x00FF00FF) + (((urb * rest) >> 8) & 0x00FF00FF);
                ag = (((ag * coverage) >> 8) & 0x00FF00FF) + (((uag * rest) >> 8) & 0x00FF00FF);
            }
            line[i] = rb | ag << 8;
        }
    }
}
static BOOL LBDrawManyRects(id self, SEL cmd, id path, id surface, id state) {
    const size_t elements = AT(size_t, path, oElementCount), count = elements / 5;
    const unsigned char *e = AT(unsigned char *, path, oElements);
    const CGPoint *p = AT(CGPoint *, path, oPoints);
    if (!sManyRects || count < 2 || count > kMostStrips / 3 || elements != count * 5 || AT(size_t, path, oPointCount) != count * 4 || !MSG(signed char)((id) objc_getClass("NSThread"), SELN("isMainThread"))) return NO;
    const CGAffineTransform device = AT(CGAffineTransform, state, oDevice), user = AT(CGAffineTransform, state, oUser);
    void *color = AT(void *, state, oFill);
    id layers = AT(id, self, oLayers);
    if (color == NULL || sPattern(color) != NULL || !(fabs(device.a * device.d - device.b * device.c) > 1e-9) || !(fabs(user.a * user.d - user.b * user.c) > 1e-9) || (layers != nil && MSG(unsigned long)(layers, SELN("count")) > 0) ||
        CGImageGetBitsPerPixel((CGImageRef) surface) != 32 || CGImageGetBitsPerComponent((CGImageRef) surface) != 8) return NO;
    const CGAffineTransform toDevice = CGAffineTransformConcat(CGAffineTransformInvert(user), device);
    if (toDevice.b != 0 || toDevice.c != 0) return NO;
    uint8_t *bytes = sPixelBytes(surface);
    const size_t row = sRowBytes(surface);
    int *v = &AT(int, self, oViewport);
    const long width = (long) CGImageGetWidth((CGImageRef) surface), height = (long) CGImageGetHeight((CGImageRef) surface);
    const long left = v[0] > 0 ? v[0] : 0, top = v[1] > 0 ? v[1] : 0, right = (long) fmin((double) v[0] + v[2], width), bottom = (long) fmin((double) v[1] + v[3], height);
    if (bytes == NULL || right - left < 2 || bottom <= top) return NO;
    static CGRect rects[kMostStrips / 3];
    BOOL turned = NO;
    for (size_t i = 0; i < count; i++, e += 5, p += 4) {
        if (e[0] != 0 || e[1] != 1 || e[2] != 1 || e[3] != 1 || e[4] != 4) return NO;
        const BOOL wideFirst = p[0].y == p[1].y && p[1].x == p[2].x && p[2].y == p[3].y && p[3].x == p[0].x, highFirst = p[0].x == p[1].x && p[1].y == p[2].y && p[2].x == p[3].x && p[3].y == p[0].y;
        if (!wideFirst && !highFirst) return NO;
        const CGPoint a = CGPointApplyAffineTransform(p[0], toDevice), b = CGPointApplyAffineTransform(p[2], toDevice);
        if (!(fabs(a.x) < 1e6) || !(fabs(a.y) < 1e6) || !(fabs(b.x) < 1e6) || !(fabs(b.y) < 1e6)) return NO;
        const BOOL turn = ((p[2].x - p[0].x) * (p[2].y - p[0].y) > 0) == wideFirst;
        if (i > 0 && turn != turned) return NO; // (where such two overlap they cancel each other)
        turned = turn;
        rects[i] = CGRectMake(fmin(a.x, b.x), fmin(a.y, b.y), fabs(b.x - a.x), fabs(b.y - a.y));
        // (the far edges as they are, not as a sum)
        rects[i].size.width = fmax(a.x, b.x); rects[i].size.height = fmax(a.y, b.y);
        if (i > 0 && floor(rects[i].origin.x) < floor(rects[i - 1].origin.x)) return NO; // from left to right
    }
    // One pixel of the colour, drawn by Onyx2D over nothing and over white
    uint32_t *probe = (uint32_t *) (void *) (bytes + (size_t) top * row) + left, kept[2] = {probe[0], probe[1]}, seen[2];
    static CGPoint copy[4 * (kMostStrips / 3)];
    memcpy(copy, AT(CGPoint *, path, oPoints), count * 4 * sizeof(CGPoint));
    const CGContextRef c = (CGContextRef) self;
    const CGAffineTransform back = CGAffineTransformInvert(device), base = CGAffineTransformInvert(user);
    const int view[4] = {v[0], v[1], v[2], v[3]};
    const CGPoint corners[4] = {{left - 1, top - 1}, {left + 3, top - 1}, {left + 3, top + 2}, {left - 1, top + 2}};
    CGContextBeginPath(c);
    for (int i = 0; i < 4; i++) { const CGPoint u = CGPointApplyAffineTransform(corners[i], back); if (i) CGContextAddLineToPoint(c, u.x, u.y); else CGContextMoveToPoint(c, u.x, u.y); }
    CGContextClosePath(c);
    probe[0] = 0; probe[1] = 0xFFFFFFFF;
    v[0] = (int) left; v[1] = (int) top; v[2] = 2; v[3] = 1;
    sDrawPath(self, cmd, 0);
    memcpy(v, view, sizeof view);
    seen[0] = probe[0]; seen[1] = probe[1];
    probe[0] = kept[0]; probe[1] = kept[1];
    const uint32_t pixel = seen[0], keep = 255 - (pixel >> 24);
    const int n = AT(int, self, oSamples);
    const double *sx = AT(double *, self, oSamplesX), *sy = AT(double *, self, oSamplesY);
    const uint32_t weight = (uint32_t) AT(int, self, oWeight);
    const BOOL alias = AT(int, self, oAlias) != 0;
    static LBStrip strips[kMostStrips];
    size_t used = 0;
    BOOL good = seen[1] == pixel + keep * 0x01010101u && n >= 1 && n <= 64 && sx && sy && (uint32_t) n * weight == 256;
    const uint64_t every = n == 64 ? ~0ull : (1ull << n) - 1;
    for (size_t i = 0; good && i < count; i++) {
        const double x0 = rects[i].origin.x, y0 = rects[i].origin.y, x1 = rects[i].size.width, y1 = rects[i].size.height;
        const long l = (long) floor(x0), r = (long) floor(x1);
        if (l == r) strips[used++] = (LBStrip) {l, 1, samplesFrom(sx, n, l, x0) & ~samplesFrom(sx, n, l, x1), y0, y1};
        else {
            strips[used++] = (LBStrip) {l, 1, samplesFrom(sx, n, l, x0), y0, y1};
            if (r - l > 1) strips[used++] = (LBStrip) {l + 1, r - l - 1, every, y0, y1};
            strips[used++] = (LBStrip) {r, 1, every & ~samplesFrom(sx, n, r, x1), y0, y1};
        }
    }
    // In the order of their columns (nearly sorted already); wide ones must not share columns with others.
    for (size_t i = 1; good && i < used; i++) {
        LBStrip s = strips[i];
        size_t k = i;
        while (k > 0 && (strips[k - 1].x > s.x || (strips[k - 1].x == s.x && strips[k - 1].width > s.width))) { strips[k] = strips[k - 1]; k--; }
        strips[k] = s;
    }
    for (size_t i = 1; good && i < used; i++) if (strips[i].x < strips[i - 1].x + strips[i - 1].width && !(strips[i].x == strips[i - 1].x && strips[i].width == strips[i - 1].width)) good = NO;
    if (!good) { // the path again, all of it by Onyx2D
        CGContextBeginPath(c);
        for (size_t i = 0; i < count * 4; i++) {
            const CGPoint u = CGPointApplyAffineTransform(copy[i], base);
            if (i % 4) CGContextAddLineToPoint(c, u.x, u.y); else CGContextMoveToPoint(c, u.x, u.y);
            if (i % 4 == 3) CGContextClosePath(c);
        }
        sDrawPath(self, cmd, 0);
        return YES;
    }
    static int verify = -1;
    if (verify < 0) verify = getenv("LB_VERIFY_FILL") != NULL;
    const size_t all = row * (size_t) height;
    uint8_t *right_way = verify ? malloc(all) : NULL, *before = verify ? malloc(all) : NULL;
    if (right_way && before) {
        memcpy(before, bytes, all);
        CGContextBeginPath(c);
        for (size_t i = 0; i < count * 4; i++) {
            const CGPoint u = CGPointApplyAffineTransform(copy[i], base);
            if (i % 4) CGContextAddLineToPoint(c, u.x, u.y); else CGContextMoveToPoint(c, u.x, u.y);
            if (i % 4 == 3) CGContextClosePath(c);
        }
        sDrawPath(self, cmd, 0);
        memcpy(right_way, bytes, all);
        memcpy(bytes, before, all);
    }
    for (size_t i = 0, next; i < used; i = next) {
        for (next = i + 1; next < used && strips[next].x == strips[i].x; ) next++;
        const long x = strips[i].x > left ? strips[i].x : left, end = strips[i].x + strips[i].width < right ? strips[i].x + strips[i].width : right;
        if (x >= end) continue;
        // The rows in which one of them begins or ends, one by one; those between two such have the same samples.
        for (long y = top; y < bottom;) {
            long to = bottom;
            uint64_t samples = 0;
            for (size_t k = i; k < next; k++) {
                const long a = (long) floor(strips[k].top), b = (long) floor(strips[k].bottom);
                if (y == a || y == b) to = y + 1;
                if (y < a && a < to) to = a;
                if (y < b && b < to) to = b;
            }
            for (size_t k = i; k < next; k++) samples |= strips[k].samples & samplesFrom(sy, n, y, strips[k].top) & ~samplesFrom(sy, n, y, strips[k].bottom);
            if (samples) blendRun(bytes, row, x, end - x, y, to, pixel, alias ? 256 : (uint32_t) __builtin_popcountll(samples) * weight);
            y = to;
        }
    }
    if (right_way && before) {
        static unsigned paths, different;
        size_t bad = 0;
        int most = 0;
        for (size_t i = 0; i < all; i++) { int d = abs(bytes[i] - right_way[i]); if (d) { bad++; if (d > most) most = d; } }
        paths++;
        if (bad) different++;
        if (bad || paths % 200 == 0) fprintf(stderr, "LB_VERIFY rects %u (%u with differences): %zu rectangles, %.3f,%.3f - %.3f,%.3f: %zu bytes, most %d\n", paths, different, count, rects[0].origin.x, rects[0].origin.y, rects[0].size.width, rects[0].size.height, bad, most);
    }
    free(right_way); free(before);
    return YES;
}
// R556: the outline of something large (the ring round the part of Logic's window that has the focus, a point wide and as high as the window) was
// worked out for every pixel inside of it as well, 0.6 to 1.1 ms. A path that keeps to the four sides of its box is stroked in four parts, each with
// its own part of the pixels; what is between them is not touched. LB_NO_FAST_RINGS=1: off. LB_VERIFY_RINGS=1: compared with the whole.
static BOOL LBStrokeRing(id self, SEL cmd, id path, id surface, id state) {
    static int off = -1, verify;
    if (off < 0) off = getenv("LB_NO_FAST_RINGS") != NULL, verify = getenv("LB_VERIFY_RINGS") != NULL;
    const size_t elements = AT(size_t, path, oElementCount), count = AT(size_t, path, oPointCount);
    if (off || elements < 5 || elements > 16 || count < 4 || count > 40) return NO;
    unsigned char e[16];
    CGPoint p[40], d[40];
    memcpy(e, AT(unsigned char *, path, oElements), elements);
    memcpy(p, AT(CGPoint *, path, oPoints), count * sizeof *p);
    const CGAffineTransform device = AT(CGAffineTransform, state, oDevice), user = AT(CGAffineTransform, state, oUser);
    if (!(fabs(user.a * user.d - user.b * user.c) > 1e-9)) return NO;
    const CGAffineTransform toDevice = CGAffineTransformConcat(CGAffineTransformInvert(user), device), back = CGAffineTransformInvert(user);
    double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
    for (size_t i = 0; i < count; i++) { d[i] = CGPointApplyAffineTransform(p[i], toDevice); x0 = fmin(x0, d[i].x); x1 = fmax(x1, d[i].x); y0 = fmin(y0, d[i].y); y1 = fmax(y1, d[i].y); }
    if (!(x1 - x0 > 160) || !(y1 - y0 > 160) || (x1 - x0) * (y1 - y0) < 60000 || x1 - x0 > 1e5 || y1 - y0 > 1e5) return NO;
    // Each part of the path stays within `near` of one side.
    const double near = 32;
    size_t at = 0, used = 0;
    unsigned sides[40];
    for (size_t i = 0; i < count; i++) sides[i] = (d[i].x - x0 <= near) | (x1 - d[i].x <= near) << 1 | (d[i].y - y0 <= near) << 2 | (y1 - d[i].y <= near) << 3;
    unsigned first = 0, last = 0;
    for (size_t i = 0; i < elements; i++) {
        const size_t takes = e[i] == 0 || e[i] == 1 ? 1 : e[i] == 2 ? 2 : e[i] == 3 ? 3 : 0;
        if (e[i] > 4 || at + takes > count) return NO;
        unsigned all = e[i] == 0 ? 15 : last;
        for (size_t k = 0; k < takes; k++) all &= sides[at + k];
        if (e[i] == 4) all = last & first;
        if (all == 0) return NO;
        if (e[i] == 0) first = sides[at];
        if (takes) last = sides[at + takes - 1];
        if (e[i] == 4) last = first;
        at += takes; used++;
    }
    if (at != count || used != elements) return NO;
    const double wide = AT(double, state, oLineWidth) * fmax(hypot(device.a, device.b), hypot(device.c, device.d));
    if (!(wide >= 0) || wide > 24) return NO;
    int *v = &AT(int, self, oViewport), kept[4] = {v[0], v[1], v[2], v[3]};
    // (miter joins of these paths stay within a few line widths)
    const long margin = (long) ceil(near + wide * 4 + 2);
    const long l = (long) floor(x0) + margin, t = (long) floor(y0) + margin, r = (long) ceil(x1) - margin, b = (long) ceil(y1) - margin;
    const long vl = v[0], vt = v[1], vr = vl + v[2], vb = vt + v[3];
    if (r - l < 32 || b - t < 32) return NO;
    const long parts[4][4] = {{vl, vt, vr, t}, {vl, b, vr, vb}, {vl, t, l, b}, {r, t, vr, b}};
    CGContextRef c = (CGContextRef) self;
#define LB_PATH_AGAIN() do { CGPoint u[3]; size_t n = 0; CGContextBeginPath(c); \
        for (size_t i = 0; i < elements; i++) { \
            const size_t takes = e[i] == 0 || e[i] == 1 ? 1 : e[i] == 2 ? 2 : e[i] == 3 ? 3 : 0; \
            for (size_t k = 0; k < takes; k++) u[k] = CGPointApplyAffineTransform(p[n + k], back); \
            n += takes; \
            switch (e[i]) { case 0: CGContextMoveToPoint(c, u[0].x, u[0].y); break; case 1: CGContextAddLineToPoint(c, u[0].x, u[0].y); break; \
                case 2: CGContextAddQuadCurveToPoint(c, u[0].x, u[0].y, u[1].x, u[1].y); break; \
                case 3: CGContextAddCurveToPoint(c, u[0].x, u[0].y, u[1].x, u[1].y, u[2].x, u[2].y); break; default: CGContextClosePath(c); } } } while (0)
    uint8_t *bytes = verify ? sPixelBytes(surface) : NULL, *before = NULL, *right_way = NULL;
    const size_t all = verify ? sRowBytes(surface) * (size_t) CGImageGetHeight((CGImageRef) surface) : 0;
    if (bytes && (before = malloc(all)) && (right_way = malloc(all))) {
        memcpy(before, bytes, all);
        LB_PATH_AGAIN();
        sDrawPath(self, cmd, 2);
        memcpy(right_way, bytes, all);
        memcpy(bytes, before, all);
    }
    for (int i = 0; i < 4; i++) {
        const long pl = parts[i][0] > vl ? parts[i][0] : vl, pt = parts[i][1] > vt ? parts[i][1] : vt, pr = parts[i][2] < vr ? parts[i][2] : vr, pb = parts[i][3] < vb ? parts[i][3] : vb;
        if (pl >= pr || pt >= pb) continue;
        v[0] = (int) pl; v[1] = (int) pt; v[2] = (int) (pr - pl); v[3] = (int) (pb - pt);
        LB_PATH_AGAIN();
        sDrawPath(self, cmd, 2);
    }
    for (int i = 0; i < 4; i++) v[i] = kept[i];
    CGContextBeginPath(c);
    if (right_way) {
        static unsigned rings; size_t bad = 0; int most = 0;
        for (size_t i = 0; i < all; i++) { int n = abs(bytes[i] - right_way[i]); if (n) { bad++; if (n > most) most = n; } }
        fprintf(stderr, "LB_VERIFY ring %u: %.1f,%.1f %.1fx%.1f line %.2f: %zu bytes differ, most %d\n", ++rings, x0, y0, x1 - x0, y1 - y0, wide, bad, most);
    }
    free(before); free(right_way);
    return YES;
}
// R565: a line that is only as long as the error of the additions that made it (between the two corners at one side of a circle drawn as a rounded
// rectangle: 1e-14 of a point, now and then backwards) has a direction of its own for Onyx2D's stroker, and the two joins there stood out as a spike
// at the edge of the ring. It gets the length it was meant to have, none, which the stroker leaves out. (The path is the context's own.)
static void LBStraightenPath(id path) {
    const size_t elements = AT(size_t, path, oElementCount), count = AT(size_t, path, oPointCount);
    const unsigned char *e = AT(unsigned char *, path, oElements);
    CGPoint *p = AT(CGPoint *, path, oPoints);
    if (e == NULL || p == NULL) return;
#define LB_SAME(a, b) (fabs((a).x - (b).x) <= 1e-9 * (1 + fabs((a).x)) && fabs((a).y - (b).y) <= 1e-9 * (1 + fabs((a).y)))
    size_t at = 0, start = 0;
    for (size_t i = 0; i < elements; i++) {
        const size_t takes = e[i] == 0 || e[i] == 1 ? 1 : e[i] == 2 ? 2 : e[i] == 3 ? 3 : 0;
        if (e[i] > 4 || at + takes > count) return;
        if (e[i] == 0) start = at;
        else if (e[i] == 1 && at > 0 && e[i - 1] != 4 && LB_SAME(p[at], p[at - 1])) p[at] = p[at - 1];
        else if (e[i] == 4 && at > start + 1 && LB_SAME(p[at - 1], p[start])) p[at - 1] = p[start];
        at += takes;
    }
#undef LB_SAME
}
static void LBDrawPathOf(id self, SEL cmd, int mode, LBFill *fill) {
    id path = AT(id, self, oPath), surface = AT(id, self, oSurface), state = AT(id, self, oState);
    if (mode >= 2 && path != nil) LBStraightenPath(path);
    id layers = AT(id, self, oLayers);
    if (mode == 0 && path != nil && surface != nil && state != nil && AT(size_t, path, oElementCount) >= 10 && AT(int, state, oBlend) == 0 && AT(id, self, oClipMask) == nil && LBDrawManyRects(self, cmd, path, surface, state)) return;
    // R556: a colour that is all clear leaves everything as it is (the frame round Logic's library is filled so: every pixel of it was gone through).
    if (mode <= 1 && path != nil && surface != nil && state != nil && AT(int, state, oBlend) == 0) {
        void *clear = AT(void *, state, oFill);
        if (clear != NULL && sPattern(clear) == NULL && CGColorGetAlpha((CGColorRef) clear) == 0) {
            CGContextBeginPath((CGContextRef) self);
            if (fill) { fill->fast = YES; fill->whole = YES; fill->done = fill->known; }
            return;
        }
    }
    if (mode == 2 && path != nil && surface != nil && state != nil && (layers == nil || MSG(unsigned long)(layers, SELN("count")) == 0) && LBStrokeRing(self, cmd, path, surface, state)) return;
    if (mode > 1 || (state != nil && AT(int, state, oBlend) != 0 && AT(int, state, oBlend) != kCGBlendModeCopy) || path == nil || surface == nil || state == nil || AT(size_t, path, oElementCount) != 5 || AT(size_t, path, oPointCount) != 4 || AT(id, self, oClipMask) != nil) {
        sDrawPath(self, cmd, mode); return;
    }
    const unsigned char *e = AT(unsigned char *, path, oElements);
    const CGPoint *p = AT(CGPoint *, path, oPoints);
    CGAffineTransform device = AT(CGAffineTransform, state, oDevice), user = AT(CGAffineTransform, state, oUser);
    void *color = AT(void *, state, oFill);
    double det = device.a * device.d - device.b * device.c, detUser = user.a * user.d - user.b * user.c;
    if (e[0] != 0 || e[1] != 1 || e[2] != 1 || e[3] != 1 || e[4] != 4 || !(fabs(det) > 1e-9) || !(fabs(detUser) > 1e-9) || color == NULL || sPattern(color) != NULL ||
        (layers != nil && MSG(unsigned long)(layers, SELN("count")) > 0)) { sDrawPath(self, cmd, mode); return; }
    CGAffineTransform toDevice = CGAffineTransformConcat(CGAffineTransformInvert(user), device); // the path is in the coordinates of its base
    CGPoint points[4], d[4];
    for (int i = 0; i < 4; i++) { points[i] = p[i]; d[i] = CGPointApplyAffineTransform(p[i], toDevice); }
    double x0 = fmin(d[0].x, d[2].x), x1 = fmax(d[0].x, d[2].x), y0 = fmin(d[0].y, d[2].y), y1 = fmax(d[0].y, d[2].y);
    const double close = 1.0 / 1024;
    BOOL square = (fabs(d[0].y - d[1].y) < close && fabs(d[1].x - d[2].x) < close && fabs(d[2].y - d[3].y) < close && fabs(d[3].x - d[0].x) < close) ||
                  (fabs(d[0].x - d[1].x) < close && fabs(d[1].y - d[2].y) < close && fabs(d[2].x - d[3].x) < close && fabs(d[3].y - d[0].y) < close);
    if (!square || !(x1 - x0 >= 16) || !(y1 - y0 >= 16) || x1 - x0 > 1e6 || y1 - y0 > 1e6 || fabs(x0) > 1e6 || fabs(y0) > 1e6) { sDrawPath(self, cmd, mode); return; }
    // The whole pixels of the viewport inside it.
    int *v = &AT(int, self, oViewport);
    long width = (long) CGImageGetWidth((CGImageRef) surface), height = (long) CGImageGetHeight((CGImageRef) surface);
    long left = (long) fmax(fmax(v[0], 0), ceil(x0 - close)), right = (long) fmin(fmin(v[0] + (long) v[2], width), floor(x1 + close));
    long top = (long) fmax(fmax(v[1], 0), ceil(y0 - close)), bottom = (long) fmin(fmin(v[1] + (long) v[3], height), floor(y1 + close));
    uint8_t *bytes = sPixelBytes(surface);
    if (right - left < 16 || bottom - top < 4 || (right - left) * (bottom - top) < 4096 || bytes == NULL || CGImageGetBitsPerPixel((CGImageRef) surface) != 32 ||
        CGImageGetBitsPerComponent((CGImageRef) surface) != 8) { sDrawPath(self, cmd, mode); return; }
    size_t row = sRowBytes(surface);
    static int verify = -1;
    if (verify < 0) verify = getenv("LB_VERIFY_FILL") != NULL;
    uint8_t *before = NULL, *right_way = NULL;
    size_t all = row * (size_t) height;
    CGContextRef c = (CGContextRef) self;
#define OLD_WAY() do { CGPoint u; CGAffineTransform back = CGAffineTransformInvert(user); CGContextBeginPath(c); \
        u = CGPointApplyAffineTransform(points[0], back); CGContextMoveToPoint(c, u.x, u.y); \
        for (int i = 1; i < 4; i++) { u = CGPointApplyAffineTransform(points[i], back); CGContextAddLineToPoint(c, u.x, u.y); } \
        CGContextClosePath(c); sDrawPath(self, cmd, mode); } while (0)
    // The same path, only a part of the pixels
#define OLD_WAY_IN(x, y, w, h) do { int kept_view[4] = {v[0], v[1], v[2], v[3]}; v[0] = (int) (x); v[1] = (int) (y); v[2] = (int) (w); v[3] = (int) (h); \
        OLD_WAY(); v[0] = kept_view[0]; v[1] = kept_view[1]; v[2] = kept_view[2]; v[3] = kept_view[3]; } while (0)
    const long view_right = (long) fmin(v[0] + (double) v[2], width), view_bottom = (long) fmin(v[1] + (double) v[3], height), view_left = v[0] > 0 ? v[0] : 0, view_top = v[1] > 0 ? v[1] : 0;
    if (verify && (before = malloc(all)) && (right_way = malloc(all))) {
        memcpy(before, bytes, all);
        OLD_WAY();
        memcpy(right_way, bytes, all);
        memcpy(bytes, before, all);
    }
    // One pixel of the colour, drawn by Onyx2D over nothing and over white
    uint32_t *probe = (uint32_t *) (void *) (bytes + (size_t) top * row) + left, kept[2] = {probe[0], probe[1]};
    probe[0] = 0; probe[1] = 0xFFFFFFFF;
    OLD_WAY_IN(left, top, 2, 1);
    uint32_t pixel = probe[0];
    BOOL covers = probe[1] == pixel;
    // (A translucent colour, R555: over white it is the colour and what it leaves of the white, so the same rule holds for every pixel.)
    const uint32_t keep = 255 - (pixel >> 24);
    BOOL through = !covers && sTranslucent && probe[1] == pixel + keep * 0x01010101u;
    if (!covers) { probe[0] = kept[0]; probe[1] = kept[1]; }
    if (through) {
        LBRows rows = {bytes, row, left, top, right, bottom, {0, 0, 0, 0, 0}, pixel, 1};
        if ((right - left) * (bottom - top) > 1 << 18) {
            rows.parts = 16;
            dispatch_apply_f(16, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), &rows, blendRows);
        } else blendRows(&rows, 0);
        if (x0 < left - close && left > view_left) OLD_WAY_IN(left - 1, view_top, 1, view_bottom - view_top);
        if (x1 > right + close && right < view_right) OLD_WAY_IN(right, view_top, 1, view_bottom - view_top);
        if (y0 < top - close && top > view_top) OLD_WAY_IN(left, top - 1, right - left, 1);
        if (y1 > bottom + close && bottom < view_bottom) OLD_WAY_IN(left, bottom, right - left, 1);
    }
    else if (!covers) OLD_WAY();
    else {
        // What is known to have this colour already stays (the frame of a window fills all of it with every step of its edge: 32 MB).
        probe[0] = probe[1] = pixel;
        LBPlain same = fill && fill->known.pixel == pixel ? fill->known : (LBPlain) {0, 0, 0, 0, 0};
        if (same.l < left) same.l = left;
        if (same.r > right) same.r = right;
        if (same.t < top) same.t = top;
        if (same.b > bottom) same.b = bottom;
        if (areaOf(&same) < 4096 || !stillPlain(bytes, row, &same)) same = (LBPlain) {0, 0, 0, 0, 0};
        LBRows rows = {bytes, row, left, top, right, bottom, same, pixel, 1};
        // (The background of a large window, 30 MB of new memory with every step of its edge: several threads.)
        if ((double) (right - left) * (double) (bottom - top) - areaOf(&same) > 1 << 20) {
            rows.parts = 16;
            dispatch_apply_f(16, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), &rows, fillRows);
        } else fillRows(&rows, 0);
        // The pixels in which a side ends, by Onyx2D (the parts do not overlap: a pixel is drawn once)
        long l = x0 < left - close && left > view_left ? left - 1 : left, r = x1 > right + close && right < view_right ? right + 1 : right;
        if (fill) fill->done = (LBPlain) {left, top, right, bottom, pixel};
        if (fill) fill->whole = !(l < left) && !(r > right) && !(y0 < top - close && top > view_top) && !(y1 > bottom + close && bottom < view_bottom);
        if (fill) fill->fast = YES;
        if (l < left) OLD_WAY_IN(l, view_top, 1, view_bottom - view_top);
        if (r > right) OLD_WAY_IN(right, view_top, 1, view_bottom - view_top);
        if (y0 < top - close && top > view_top) OLD_WAY_IN(left, top - 1, right - left, 1);
        if (y1 > bottom + close && bottom < view_bottom) OLD_WAY_IN(left, bottom, right - left, 1);
    }
    if (right_way) {
        static unsigned fills, filled, different;
        size_t bad = 0;
        int most = 0;
        for (long y = 0; y < height; y++) for (long i = 0; i < width * 4; i++) { int n = abs(bytes[(size_t) y * row + i] - right_way[(size_t) y * row + i]); if (n) { bad++; if (n > most) most = n; } }
        fills++; filled += covers || through;
        if (bad) different++;
        if (bad || fills % 500 == 0) fprintf(stderr, "LB_VERIFY fill %u (%u fast, %u with differences): %.4f,%.4f - %.4f,%.4f: %zu bytes, most %d\n", fills, filled, different, x0, y0, x1, y1, bad, most);
    }
    free(before); free(right_way);
}

// ---- -[CALayer display] ----
static void (*sDisplay)(id, SEL);
static id (*sImageCreate)(size_t, size_t, size_t, size_t, size_t, void *, uint32_t, id, const CGFloat *, signed char, int);
static ptrdiff_t oProvider, oBounds, oScale;
static Class sPlainSurface;
static void LBTraceElement(void *info, const CGPathElement *e) {
    int points = e->type == kCGPathElementAddCurveToPoint ? 3 : e->type == kCGPathElementAddQuadCurveToPoint ? 2 : e->type == kCGPathElementCloseSubpath ? 0 : 1;
    fprintf(stderr, " %c", "MLQCZ"[e->type]);
    for (int i = 0; i < points; i++) fprintf(stderr, " %g,%g", e->points[i].x, e->points[i].y);
}
static void LBTraceShape(id self) {
    CGRect b = AT(CGRect, self, oBounds);
    CGPathRef path = MSG(CGPathRef)(self, SELN("path"));
    CGColorRef fill = MSG(CGColorRef)(self, SELN("fillColor")), stroke = MSG(CGColorRef)(self, SELN("strokeColor"));
    fprintf(stderr, "LB_SHAPE %p %gx%g at %g,%g fill %d rule %s stroke %d width %g join %s:", (void *) self, b.size.width, b.size.height, b.origin.x, b.origin.y, fill != NULL, MSG(const char *)(MSG(id)(self, SELN("fillRule")), SELN("UTF8String")),
            stroke != NULL, MSG(CGFloat)(self, SELN("lineWidth")), MSG(const char *)(MSG(id)(self, SELN("lineJoin")), SELN("UTF8String")));
    if (path) CGPathApply(path, NULL, LBTraceElement);
    fprintf(stderr, "\n");
}
extern BOOL LBShapeNeedsNoPicture(id layer);
extern BOOL LBPartToDraw(id layer, CGRect *bounds, CGFloat scale);
extern void LBPartDrawn(id layer, id contents, CGRect part);
extern void LBSliceDrawn(id layer, id contents, const long whole[2], const long from[2], const long to[2]);
// ---- a large shape around a middle in which nothing changes ----
// (R559) The ring round Logic's area with the focus is a shape layer of the size of the area, with one or two round corners: 8 MB drawn, sent and blended for a line,
// twice at every step of a drag. Between the features of a path (its points, curves and slanted lines, with the line around them) every column of its picture is the
// same, and every row: the picture leaves these out, and the compositor stretches one column and one row over them (fast_render.m). LB_NO_SLICES=1: off.
typedef struct { double at[2][64][2]; int count[2]; CGPoint now, start; double pad; BOOL no; } LBFeatures;
static void feature(LBFeatures *f, int axis, double a, double b) {
    if (f->count[axis] == 64) { f->no = YES; return; }
    f->at[axis][f->count[axis]][0] = fmin(a, b) - f->pad; f->at[axis][f->count[axis]++][1] = fmax(a, b) + f->pad;
}
static void featureLine(LBFeatures *f, CGPoint to) {
    if (f->now.x != to.x && f->now.y != to.y) { feature(f, 0, f->now.x, to.x); feature(f, 1, f->now.y, to.y); }
    else { feature(f, 0, f->now.x, f->now.x); feature(f, 0, to.x, to.x); feature(f, 1, f->now.y, f->now.y); feature(f, 1, to.y, to.y); }
    f->now = to;
}
static void featureOf(void *info, const CGPathElement *e) {
    LBFeatures *f = info;
    if (e->type == kCGPathElementMoveToPoint) f->now = f->start = e->points[0];
    else if (e->type == kCGPathElementAddLineToPoint) featureLine(f, e->points[0]);
    else if (e->type == kCGPathElementCloseSubpath) featureLine(f, f->start);
    else {
        const int n = e->type == kCGPathElementAddCurveToPoint ? 3 : 2;
        CGPoint low = f->now, high = f->now;
        for (int i = 0; i < n; i++) { low.x = fmin(low.x, e->points[i].x); low.y = fmin(low.y, e->points[i].y); high.x = fmax(high.x, e->points[i].x); high.y = fmax(high.y, e->points[i].y); }
        feature(f, 0, low.x, high.x); feature(f, 1, low.y, high.y);
        f->now = e->points[n - 1];
    }
}
static int byStart(const void *a, const void *b) { const double x = *(const double *) a, y = *(const double *) b; return x < y ? -1 : x > y; }
// The pixels from[axis] to to[axis] of a picture of whole[] pixels which need not be drawn (rows from the top); NO: not worth it, or not known to be the same.
static BOOL sliceOf(id layer, CGRect bounds, CGFloat scale, BOOL flipped, const long whole[2], long from[2], long to[2]) {
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_SLICES") != NULL;
    static Class shape;
    if (shape == Nil) shape = (Class) objc_getClass("CAShapeLayer");
    if (off || object_getClass(layer) != shape || whole[0] * whole[1] < 65536) return NO;
    CGPathRef path = MSG(CGPathRef)(layer, SELN("path"));
    if (path == NULL || (MSG(id)(layer, SELN("lineDashPattern")) != nil && MSG(CGColorRef)(layer, SELN("strokeColor")) != NULL) || MSG(CGFloat)(layer, SELN("strokeStart")) != 0 || MSG(CGFloat)(layer, SELN("strokeEnd")) != 1) return NO;
    LBFeatures f = {.pad = MSG(CGColorRef)(layer, SELN("strokeColor")) != NULL ? MSG(CGFloat)(layer, SELN("lineWidth")) * 1.5 + 1 : 1};
    CGPathApply(path, &f, featureOf);
    if (f.no || f.count[0] == 0) return NO;
    for (int axis = 0; axis < 2; axis++) {
        const double origin = axis ? bounds.origin.y : bounds.origin.x, length = axis ? bounds.size.height : bounds.size.width;
        qsort(f.at[axis], (size_t) f.count[axis], sizeof f.at[axis][0], byStart);
        double end = f.at[axis][0][1], best = 0, a = 0, b = 0;
        for (int i = 1; i < f.count[axis]; i++) {
            const double l = fmax(end, origin), r = fmin(f.at[axis][i][0], origin + length);
            if (r - l > best) { best = r - l; a = l; b = r; }
            end = fmax(end, f.at[axis][i][1]);
        }
        from[axis] = to[axis] = 0;
        if (best * scale < 32) continue;
        double first = (a - origin) * scale, last = (b - origin) * scale;
        if (axis && !flipped) { const double t = whole[1] - last; last = whole[1] - first; first = t; }
        from[axis] = (long) ceil(first) + 2; to[axis] = (long) floor(last) - 2;
        if (from[axis] < 1 || to[axis] >= whole[axis] || to[axis] - from[axis] < 16) from[axis] = to[axis] = 0;
    }
    return (whole[0] - (to[0] - from[0])) * (whole[1] - (to[1] - from[1])) < whole[0] * whole[1] / 2;
}
// ---- layers that draw nothing ----
// Logic has layers over the whole arrange area that draw something only now and then. An empty bitmap of 6 MB was made for them at every
// step of a drag, and searched for a pixel on its way to the GPU. The context of a layer being displayed notices whether anything is
// drawn; if not, the layer has no contents, which shows the same.
static id sNoticing; // the context of the layer being displayed (main thread), until something is drawn in it
static Class sPlainContext, sNoticingContext;
#define LB_NOTICE() do { if (self == sNoticing) sNoticing = nil; } while (0)
static void LBNoticePath(id self, SEL cmd, int mode) { LB_NOTICE(); ((void (*)(id, SEL, int)) class_getMethodImplementation(sPlainContext, cmd))(self, cmd, mode); }
static void LBNoticeGlyphs(id self, SEL cmd, const void *glyphs, const void *advances, unsigned long count) { LB_NOTICE(); ((void (*)(id, SEL, const void *, const void *, unsigned long)) class_getMethodImplementation(sPlainContext, cmd))(self, cmd, glyphs, advances, count); }
static void LBNoticeCopy(id self, SEL cmd, CGRect rect, CGPoint point, long number) { LB_NOTICE(); ((void (*)(id, SEL, CGRect, CGPoint, long)) class_getMethodImplementation(sPlainContext, cmd))(self, cmd, rect, point, number); }
static void LBNoticeObject(id self, SEL cmd, id object) { LB_NOTICE(); ((void (*)(id, SEL, id)) class_getMethodImplementation(sPlainContext, cmd))(self, cmd, object); }
static void LBNoticeIn(id self, SEL cmd, id object, CGRect rect) { LB_NOTICE(); ((void (*)(id, SEL, id, CGRect)) class_getMethodImplementation(sPlainContext, cmd))(self, cmd, object, rect); }
static void LBNoticeEnd(id self, SEL cmd) { LB_NOTICE(); ((void (*)(id, SEL)) class_getMethodImplementation(sPlainContext, cmd))(self, cmd); }
static BOOL LBNotices(id context) { // whether it will be known if something is drawn in this context
    static BOOL looked;
    if (!looked) {
        looked = YES;
        struct { const char *name; IMP imp; } all[] = {{"drawPath:", (IMP) LBNoticePath}, {"showGlyphs:advances:count:", (IMP) LBNoticeGlyphs}, {"copyBitsInRect:toPoint:gState:", (IMP) LBNoticeCopy},
            {"drawShading:", (IMP) LBNoticeObject}, {"drawImage:inRect:", (IMP) LBNoticeIn}, {"drawLayer:inRect:", (IMP) LBNoticeIn}, {"beginTransparencyLayerWithInfo:", (IMP) LBNoticeObject}, {"endTransparencyLayer", (IMP) LBNoticeEnd}};
        Class plain = objc_getClass("O2Context_builtin_FT"), view = objc_getClass("NSViewScaledLayerContext"), made = plain && view && class_getSuperclass(view) == plain && !getenv("LB_NO_EMPTY_LAYERS") ?
                objc_allocateClassPair(plain, "LBNoticingContext", 0) : Nil;
        for (unsigned i = 0; made && i < sizeof all / sizeof *all; i++) {
            Method m = class_getInstanceMethod(plain, sel_registerName(all[i].name));
            if (m == NULL || !class_addMethod(made, sel_registerName(all[i].name), all[i].imp, method_getTypeEncoding(m))) { objc_disposeClassPair(made); made = Nil; }
        }
        if (made) { objc_registerClassPair(made); sPlainContext = plain; sNoticingContext = made; }
    }
    return sNoticingContext != Nil && object_getClass(context) == sPlainContext;
}
static void LBDisplayLayer(id self, SEL cmd) {
    if (!MSG(signed char)(self, SELN("_drawsOwnContent"))) {
        id delegate = MSG(id)(self, SELN("delegate"));
        if (delegate && MSG(signed char, SEL)(delegate, SELN("respondsToSelector:"), SELN("displayLayer:"))) { sDisplay(self, cmd); return; }
    }
    static int traceShapes = -1;
    if (traceShapes < 0) traceShapes = getenv("LB_TRACE_SHAPES") != NULL;
    if (traceShapes && object_getClass(self) == objc_getClass("CAShapeLayer")) LBTraceShape(self);
    if (LBShapeNeedsNoPicture(self)) { MSG(void, id)(self, SELN("setContents:"), nil); return; }
    CGFloat scale = AT(CGFloat, self, oScale);
    if (!(scale > 0)) scale = 1;
    CGRect bounds = AT(CGRect, self, oBounds); // the layer's own, also where a subclass answers something else
    // Of a very large layer only the part to be seen and what is around it gets a picture (fast_render.m, R548). The lines of the piano roll are a layer
    // over the whole song: 45,635 x 2,048 points, 374 MB, emptied and copied whenever another track was chosen.
    BOOL partly = MSG(signed char)((id) objc_getClass("NSThread"), SELN("isMainThread")) && LBPartToDraw(self, &bounds, scale);
    double wide = ceil(fmax(bounds.size.width, 0) * scale - 0.001), high = ceil(fmax(bounds.size.height, 0) * scale - 0.001);
    if (!(wide >= 1) || !(high >= 1) || wide > 16384 || high > 16384) { sDisplay(self, cmd); return; }
    size_t width = (size_t) wide, height = (size_t) high;
    const BOOL topDown = MSG(signed char)(self, SELN("contentsAreFlipped"));
    const long whole[2] = {(long) width, (long) height};
    long from[2] = {0, 0}, to[2] = {0, 0};
    const BOOL sliced = !partly && sliceOf(self, bounds, scale, topDown, whole, from, to);
    if (sliced) { width -= (size_t) (to[0] - from[0]); height -= (size_t) (to[1] - from[1]); }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host); // empty
    CGColorSpaceRelease(space);
    if (context == NULL) return;
    if (sliced) {
        for (int part = 0; part < 4; part++) { // the left or right end, of the upper or the lower one
            const BOOL right = part & 1, low = part & 2;
            if ((right && to[0] == from[0]) || (low && to[1] == from[1])) continue;
            const long l = right ? from[0] : 0, r = right || to[0] == from[0] ? (long) width : from[0], t = low ? from[1] : 0, b = low || to[1] == from[1] ? (long) height : from[1];
            CGContextSaveGState(context);
            CGContextClipToRect(context, CGRectMake(l, (long) height - b, r - l, b - t));
            // As without a gap, moved by it: in rows from the top.
            CGContextTranslateCTM(context, right ? -(to[0] - from[0]) : 0, low ? 0 : -(to[1] - from[1]));
            if (topDown) { CGContextTranslateCTM(context, 0, whole[1]); CGContextScaleCTM(context, 1, -1); }
            if (scale != 1) CGContextScaleCTM(context, scale, scale);
            CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
            MSG(void, CGContextRef)(self, SELN("drawInContext:"), context);
            CGContextRestoreGState(context);
        }
        id small = (id) CGBitmapContextCreateImage(context);
        MSG(void, id)(self, SELN("setContents:"), small);
        LBSliceDrawn(self, small, whole, from, to);
        if (small) CFRelease((CFTypeRef) small);
        CGContextRelease(context);
        return;
    }
    if (topDown) { CGContextTranslateCTM(context, 0, height); CGContextScaleCTM(context, 1, -1); }
    if (scale != 1) CGContextScaleCTM(context, scale, scale);
    CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
    id before = sNoticing;
    BOOL notices = LBNotices((id) context) && MSG(signed char)((id) objc_getClass("NSThread"), SELN("isMainThread")), nothing = NO;
    if (notices) { object_setClass((id) context, sNoticingContext); sNoticing = (id) context; }
    MSG(void, CGContextRef)(self, SELN("drawInContext:"), context);
    id surface = MSG(id)((id) context, SELN("surface")), image = nil;
    if (notices) {
        nothing = sNoticing == (id) context;
        sNoticing = before;
        object_setClass((id) context, sPlainContext);
        // (Who writes into the bytes without a drawing call is found by looking at some rows.)
        const uint8_t *bytes = nothing && surface ? sPixelBytes(surface) : NULL;
        for (int i = 0; bytes && nothing && i < 8; i++) {
            const uint32_t *line = (const uint32_t *) (const void *) (bytes + height * (2 * (size_t) i + 1) / 16 * sRowBytes(surface));
            for (size_t x = 0; x < width; x++) if (line[x]) { nothing = NO; break; }
        }
        if (nothing && bytes && !partly && CFGetRetainCount(context) == 1) { MSG(void, id)(self, SELN("setContents:"), nil); CGContextRelease(context); return; }
        // (R559: of a part of a large layer it has to be known which part it was: one clear pixel stands for it. Behind the notes of the piano roll 21 MB were
        // looked through and one pixel was sent at every step.)
        if (nothing && bytes && partly && CFGetRetainCount(context) == 1) {
            static id clear;
            if (clear == nil) {
                CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
                CGContextRef one = CGBitmapContextCreate(NULL, 1, 1, 8, 4, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
                CGColorSpaceRelease(rgb);
                if (one) { clear = (id) CGBitmapContextCreateImage(one); CGContextRelease(one); }
            }
            if (clear != nil) { MSG(void, id)(self, SELN("setContents:"), clear); LBPartDrawn(self, clear, bounds); CGContextRelease(context); return; }
        }
        static int traceNothing = -1;
        if (traceNothing < 0) traceNothing = getenv("LB_TRACE_GPU_UPLOADS") != NULL;
        if (traceNothing && partly) fprintf(stderr, "LB_PART %s %zux%zu drawn, nothing noticed %d\n", object_getClassName(self), width, height, nothing);
    }
    // Taken over only when nobody else has the context or its bitmap (who kept them could go on drawing).
    if (surface && object_getClass(surface) == sPlainSurface && CFGetRetainCount(context) == 1 && CFGetRetainCount((CFTypeRef) surface) == 1) {
        id provider = AT(id, surface, oProvider);
        if (provider) image = sImageCreate(width, height, 8, 32, sRowBytes(surface), CGImageGetColorSpace((CGImageRef) surface), CGImageGetBitmapInfo((CGImageRef) surface), provider, NULL,
                                           CGImageGetShouldInterpolate((CGImageRef) surface), CGImageGetRenderingIntent((CGImageRef) surface));
    }
    if (image == nil) image = (id) CGBitmapContextCreateImage(context);
    MSG(void, id)(self, SELN("setContents:"), image);
    if (partly) LBPartDrawn(self, image, bounds);
    if (image) CFRelease((CFTypeRef) image);
    CGContextRelease(context);
}

__attribute__((constructor)) static void LBInstallFastFill(void) {
    const char *why = NULL;
    Class context = objc_getClass("O2Context_builtin"), bitmap = objc_getClass("O2BitmapContext"), base = objc_getClass("O2Context"), state = objc_getClass("O2GState"), path = objc_getClass("O2Path");
    sPlainSurface = objc_getClass("O2Surface");
    sPixelBytes = (void *(*)(id)) dlsym(RTLD_DEFAULT, "O2SurfaceGetPixelBytes");
    sRowBytes = (size_t (*)(id)) dlsym(RTLD_DEFAULT, "O2SurfaceGetBytesPerRow");
    sPattern = (void *(*)(void *)) dlsym(RTLD_DEFAULT, "O2ColorGetPattern");
    sImageCreate = (__typeof__(sImageCreate)) dlsym(RTLD_DEFAULT, "O2ImageCreate");
    struct { Class cls; const char *name, *type; ptrdiff_t *to; } ivars[] = {
        {base, "_path", "@", &oPath}, {base, "_layerStack", "@", &oLayers}, {base, "_currentState", "@", &oState}, {bitmap, "_surface", "@", &oSurface}, {context, "_clipMask", "@", &oClipMask},
        {context, "_vpx", "i", &oViewport}, {state, "_deviceSpaceTransform", "{", &oDevice}, {state, "_userSpaceTransform", "{", &oUser}, {state, "_fillColor", "", &oFill}, {state, "_lineWidth", "d", &oLineWidth},
        {path, "_elements", "*", &oElements}, {path, "_points", "^{", &oPoints}, {path, "_numberOfElements", "Q", &oElementCount}, {path, "_numberOfPoints", "Q", &oPointCount}, {sPlainSurface, "_provider", "@", &oProvider}, {objc_getClass("CALayer"), "_bounds", "{", &oBounds}, {objc_getClass("CALayer"), "_contentsScale", "d", &oScale}, {state, "_blendMode", "", &oBlend}};
    for (unsigned i = 0; i < sizeof ivars / sizeof *ivars && !why; i++) {
        Ivar v = ivars[i].cls ? class_getInstanceVariable(ivars[i].cls, ivars[i].name) : NULL;
        const char *type = v ? ivar_getTypeEncoding(v) : NULL;
        if (type == NULL || strncmp(type, ivars[i].type, strlen(ivars[i].type)) != 0) why = ivars[i].name; else *ivars[i].to = ivar_getOffset(v);
    }
    Ivar x = context ? class_getInstanceVariable(context, "_vpx") : NULL, h = context ? class_getInstanceVariable(context, "_vpheight") : NULL;
    if (!why && (!x || !h || ivar_getOffset(h) - ivar_getOffset(x) != 12)) why = "viewport";
    if (!why && (!sPixelBytes || !sRowBytes || !sPattern || !sImageCreate)) why = "function";
    if (why) { fprintf(stderr, "LB_FAST_FILL not installed: %s\n", why); return; }
    Method m = class_getInstanceMethod(context, sel_registerName("drawPath:"));
    if (getenv("LB_NO_FAST_FILL") == NULL && m) sDrawPath = (void (*)(id, SEL, int)) method_setImplementation(m, (IMP) LBDrawPath);
    struct { const char *name, *type; ptrdiff_t *to; } samples[] = {{"numSamples", "i", &oSamples}, {"samplesWeight", "i", &oWeight}, {"samplesX", "^d", &oSamplesX}, {"samplesY", "^d", &oSamplesY}, {"alias", "i", &oAlias}};
    for (unsigned i = 0; i < sizeof samples / sizeof *samples; i++) {
        Ivar v = class_getInstanceVariable(context, samples[i].name);
        const char *type = v ? ivar_getTypeEncoding(v) : NULL;
        if (type == NULL || strncmp(type, samples[i].type, strlen(samples[i].type)) != 0) { fprintf(stderr, "LB_FAST_FILL: %s is %s\n", samples[i].name, type ? type : "missing"); sManyRects = NO; } else *samples[i].to = ivar_getOffset(v);
    }
    if (getenv("LB_NO_MANY_RECTS")) sManyRects = NO;
    if (getenv("LB_NO_TRANSLUCENT_FILL")) sTranslucent = NO;
    if (sDrawPath && getenv("LB_TRACE_SLOW_PATHS")) { sSlowPath = atof(getenv("LB_TRACE_SLOW_PATHS")); sRealDrawPath = sDrawPath; sDrawPath = LBTimedPath; }
    if (sDrawPath && getenv("LB_NO_PLAIN_PARTS") == NULL) sViewContext = objc_getClass("NSViewScaledLayerContext");
    // (AppKit is told where the function is. Looking the name up there waited for the loader while the splash screen was drawn.)
    if (sViewContext && MSG(signed char, SEL)((id) sViewContext, SELN("respondsToSelector:"), SELN("_lbTellWhatIsLost:copied:"))) MSG(void, void *, void *)((id) sViewContext, SELN("_lbTellWhatIsLost:copied:"), (void *) LBPlainLost, (void *) LBPlainCopied);
    else sViewContext = Nil;
    Class window = sViewContext && getenv("LB_NO_BACKING_PARTS") == NULL ? objc_getClass("Win32DrawingContext") : Nil;
    if (window && class_getInstanceMethod(window, sel_registerName("_lbTellsWhatIsLost"))) sWindowContext = window;
    Class layer = objc_getClass("CALayer");
    m = layer ? class_getInstanceMethod(layer, sel_registerName("display")) : NULL;
    if (getenv("LB_NO_LAYER_DISPLAY") == NULL && m) sDisplay = (void (*)(id, SEL)) method_setImplementation(m, (IMP) LBDisplayLayer);
}
