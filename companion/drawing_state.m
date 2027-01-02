// LogicBridge R587: what the state of a context asks for and Onyx2D left out.
//
//  - Shadows (CGContextSetShadow, NSShadow): kept in the state, but only a transparency layer had one. Every path, picture and text has one now: its coverage,
//    unclipped, blurred (a deviation of half the blur, as Quartz does it), in the colour of the shadow, drawn under it. The offset is in the space the context
//    started with, so a scaled window has a scaled shadow. A transparency layer takes the same way.
//  - CGContextSetFillPattern: -[O2GState setFillPattern:components:] was empty, so such an area became black.
//  - Text drawing modes: outlined, clipped to.
//  - The blend modes 8 and 9 (soft light, hard light) have each other's numbers in Onyx2D. Text in another blend mode than normal was drawn in normal.
//  - CGImageCreateWithMaskingColors gave no picture.
//  - Attributed text: NSShadow and NSStrokeWidth were read by nobody.
// LB_NO_SHADOWS=1, LB_NO_PATTERNS=1, LB_NO_TEXT_MODES=1: that part as before. LB_NO_DRAWING_STATE=1: all of it. LB_TRACE_SHADOWS=1: each shadow.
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
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define SELN(name) ({ static SEL lbSel; if (!lbSel) lbSel = sel_registerName(name); lbSel; })

static ptrdiff_t oState, oStack, oPath, oText, oAllows, oSurface, oView, oShowGlyphs, // O2Context, O2Context_builtin
    oDevice, oUser, oOffset, oBlur, oShadow, oKernel, oAlpha, oBlend, oWidth, oJoin, oMiter, oTextMode, oFill, oStroke, oPhase, oClipState; // O2GState
static size_t sAllows;
static Class sContext;
static BOOL sTrace, sShadows, sPatterns, sTextModes;
static IMP sDrawPath, sDrawImage, sShowGlyphs, sEndLayer;
static struct {
    void *(*copyState)(void *, void *); void (*resetClip)(void *); void (*setFill)(void *, void *); double (*pointSize)(void *); CGFontRef (*font)(void *);
    CGAffineTransform (*textMatrix)(id); void *(*bytes)(id); size_t (*row)(id); id (*rgb)(void); void (*dropSpace)(id);
    id (*patternColor)(id, id, const CGFloat *); id (*patternOf)(void *); CGRect (*box)(id); void (*advances)(id, const CGGlyph *, CGSize *, size_t); void (*addAdvances)(id, const CGSize *, size_t);
    void (*save)(id), (*restore)(id); void (*drawDirect)(id, int, id); id (*copyPath)(id);
    void *(*fontWith)(CGFontRef, CGFloat, const CGAffineTransform *, void *); CGPathRef (*glyph)(void *, CGGlyph, const CGAffineTransform *);
} f;

// ---- a bitmap of its own, of w by h pixels, whose pixel 0,0 is x0,y0 of the context ----
static id scratch(id self, void *state, long x0, long y0, long w, long h) {
    id space = (id) CGImageGetColorSpace((CGImageRef) AT(id, self, oSurface)); // (the same colours as there)
    if (space == nil || CGColorSpaceGetModel((CGColorSpaceRef) space) != kCGColorSpaceModelRGB) space = f.rgb(); else MSG(id)(space, SELN("retain"));
    id surface = ((id (*)(id, SEL, void *, size_t, size_t, size_t, size_t, id, unsigned)) objc_msgSend)(MSG(id)((id) objc_getClass("O2Surface"), SELN("alloc")),
        SELN("initWithBytes:width:height:bitsPerComponent:bytesPerRow:colorSpace:bitmapInfo:"), NULL, (size_t) w, (size_t) h, 8, (size_t) w * 4, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    f.dropSpace(space);
    if (surface == nil) return nil;
    id c = ((id (*)(id, SEL, id, signed char)) objc_msgSend)(MSG(id)((id) sContext, SELN("alloc")), SELN("initWithSurface:flipped:"), surface, 0);
    uint8_t *bytes = f.bytes(surface);
    MSG(void)(surface, SELN("release"));
    if (c == nil || bytes == NULL) { MSG(void)(c, SELN("release")); return nil; }
    memset(bytes, 0, f.row(surface) * (size_t) h);
    void *own = f.copyState(state, NULL);
    f.resetClip(own);
    AT(CGAffineTransform, own, oDevice) = CGAffineTransformConcat(AT(CGAffineTransform, own, oDevice), CGAffineTransformMakeTranslation(-x0, -y0));
    ((void (*)(id, SEL, CGSize, CGFloat, id)) objc_msgSend)((id) own, SELN("setShadowOffset:blur:color:"), CGSizeZero, 0, nil);
    AT(int, own, oBlend) = 0;
    MSG(void, id)(AT(id, c, oStack), SELN("addObject:"), (id) own);
    AT(void *, c, oState) = own;
    MSG(void)((id) own, SELN("release"));
    AT(CGAffineTransform, c, oText) = AT(CGAffineTransform, self, oText);
    memcpy((char *) (void *) c + oAllows, (char *) (void *) self + oAllows, sAllows);
    return c;
}
// Puts the bitmap onto the context, pixel for pixel, its corner at x,y (from the top).
static void put(id self, void *state, id surface, double x, double y, long w, long h, double alpha) {
    CGAffineTransform device = AT(CGAffineTransform, state, oDevice), user = AT(CGAffineTransform, state, oUser);
    double was = AT(double, state, oAlpha);
    void *shadow = AT(void *, state, oShadow);
    AT(CGAffineTransform, state, oDevice) = CGAffineTransformMake(1, 0, 0, -1, 0, 0);
    AT(CGAffineTransform, state, oUser) = CGAffineTransformIdentity;
    AT(double, state, oAlpha) = alpha;
    AT(void *, state, oShadow) = NULL;
    ((void (*)(id, SEL, id, CGRect)) objc_msgSend)(self, SELN("drawImage:inRect:"), surface, CGRectMake(x, -(y + h), w, h));
    AT(CGAffineTransform, state, oDevice) = device;
    AT(CGAffineTransform, state, oUser) = user;
    AT(double, state, oAlpha) = was;
    AT(void *, state, oShadow) = shadow;
}
#include "blur.inc"
// ---- shadows ----
typedef void (^Draw)(id into);
static BOOL colorOf(void *color, double c[4]) {
    size_t n = CGColorGetNumberOfComponents((CGColorRef) color);
    const CGFloat *v = CGColorGetComponents((CGColorRef) color);
    if (v == NULL || f.patternOf(color) != nil) return NO;
    if (n == 2) { c[0] = c[1] = c[2] = v[0]; c[3] = v[1]; }
    else if (n == 4) for (int i = 0; i < 4; i++) c[i] = v[i];
    else return NO;
    for (int i = 0; i < 4; i++) c[i] = fmin(fmax(c[i], 0), 1);
    return c[3] > 0;
}
static CGAffineTransform baseOf(void *state) { // from the space the context started with to pixels
    CGAffineTransform user = AT(CGAffineTransform, state, oUser);
    if (!(fabs(user.a * user.d - user.b * user.c) > 1e-12)) return AT(CGAffineTransform, state, oDevice);
    return CGAffineTransformConcat(CGAffineTransformInvert(user), AT(CGAffineTransform, state, oDevice));
}
static void castShadow(id self, void *state, CGRect reach, Draw draw) { // reach: pixels the drawing can touch
    double color[4];
    const int mode = AT(int, state, oBlend);
    if (mode == kCGBlendModeCopy || mode == kCGBlendModeClear || !colorOf(AT(void *, state, oShadow), color)) return;
    if (CGRectIsNull(reach) || !isfinite(reach.origin.x + reach.origin.y + reach.size.width + reach.size.height) || CGRectIsEmpty(reach)) return;
    CGAffineTransform base = baseOf(state);
    CGSize given = AT(CGSize, state, oOffset);
    double scale = sqrt(fabs(base.a * base.d - base.b * base.c)), deviation = fabs(AT(double, state, oBlur)) * scale / 2;
    double dx = base.a * given.width + base.c * given.height, dy = base.b * given.width + base.d * given.height;
    if (!isfinite(dx + dy + deviation) || fabs(dx) > 1e5 || fabs(dy) > 1e5) return;
    if (deviation > 250) deviation = 250;
    const long room = reachOf(deviation);
    // The shadow lies on whole pixels plus a part: the part goes into where the drawing is put.
    const int *v = &AT(int, self, oView);
    double left = fmax(floor(reach.origin.x + dx) - room - 1, v[0]), top = fmax(floor(reach.origin.y + dy) - room - 1, v[1]);
    double right = fmin(ceil(CGRectGetMaxX(reach) + dx) + room + 1, (double) v[0] + v[2]), bottom = fmin(ceil(CGRectGetMaxY(reach) + dy) + room + 1, (double) v[1] + v[3]);
    if (!(right > left) || !(bottom > top)) return; // (the part of the shadow that is seen)
    // What of the drawing throws it
    double l = fmax(left - room, floor(reach.origin.x + dx) - 1), t = fmax(top - room, floor(reach.origin.y + dy) - 1), r = fmin(right + room, ceil(CGRectGetMaxX(reach) + dx) + 1), b = fmin(bottom + room, ceil(CGRectGetMaxY(reach) + dy) + 1);
    if (!(r > l) || !(b > t) || (r - l + 2 * room) * (b - t + 2 * room) > 64e6) return;
    const long sw = (long) (r - l), sh = (long) (b - t), w = (long) (right - left), h = (long) (bottom - top);
    id c = scratch(self, state, 0, 0, sw, sh);
    if (c == nil) return;
    void *own = AT(void *, c, oState);
    AT(CGAffineTransform, own, oDevice) = CGAffineTransformConcat(AT(CGAffineTransform, own, oDevice), CGAffineTransformMakeTranslation(dx - l, dy - t));
    draw(c);
    id drawn = AT(id, c, oSurface);
    const uint8_t *from = f.bytes(drawn);
    size_t row = f.row(drawn);
    uint32_t any = 0;
    for (long y = 0; y < sh && !any; y++) for (long x = 0; x < sw; x++) any |= ((const uint32_t *) (const void *) (from + (size_t) y * row))[x] & 0xFF000000;
    if (any == 0) { MSG(void)(c, SELN("release")); return; }
    // In the middle of a field with room round it
    const long fw = sw + 2 * room, fh = sh + 2 * room;
    float *a = calloc((size_t) fw * (size_t) fh * 2, sizeof *a), *second = a + (size_t) fw * (size_t) fh;
    id field = a ? scratch(self, state, 0, 0, w, h) : nil;
    if (field != nil) {
        for (long y = 0; y < sh; y++) for (long x = 0; x < sw; x++) a[(y + room) * fw + x + room] = from[(size_t) y * row + (size_t) x * 4 + 3];
        blur(a, second, fw, fh, deviation);
        id surface = AT(id, field, oSurface);
        uint8_t *to = f.bytes(surface);
        size_t toRow = f.row(surface);
        const float ca = (float) color[3], cr = (float) color[0] * ca, cg = (float) color[1] * ca, cb = (float) color[2] * ca;
        for (long y = 0; y < h; y++) {
            long fy = (long) (top + y - t) + room;
            if (fy < 0 || fy >= fh) continue;
            for (long x = 0; x < w; x++) {
                long fx = (long) (left + x - l) + room;
                float s = fx >= 0 && fx < fw ? a[fy * fw + fx] : 0;
                if (s <= 0) continue;
                uint8_t *p = to + (size_t) y * toRow + (size_t) x * 4;
                p[3] = (uint8_t) (s * ca + .5f); p[2] = (uint8_t) (s * cr + .5f); p[1] = (uint8_t) (s * cg + .5f); p[0] = (uint8_t) (s * cb + .5f);
                if (p[2] > p[3]) p[2] = p[3];
                if (p[1] > p[3]) p[1] = p[3];
                if (p[0] > p[3]) p[0] = p[3];
            }
        }
        put(self, state, surface, left, top, w, h, 1);
        if (sTrace) fprintf(stderr, "LB_SHADOW offset %.1f,%.1f deviation %.2f colour %.2f %.2f %.2f %.2f at %.0f,%.0f %ldx%ld\n", dx, dy, deviation, color[0], color[1], color[2], color[3], left, top, w, h);
        MSG(void)(field, SELN("release"));
    }
    free(a);
    MSG(void)(c, SELN("release"));
}
static inline int drawnMode(int mode) { return mode == kCGBlendModeSoftLight ? kCGBlendModeHardLight : mode == kCGBlendModeHardLight ? kCGBlendModeSoftLight : mode; }
// Everything the state asks for is done by now: only the drawing itself is left.
#define PLAINLY(state, call) do { void *lbShadow = AT(void *, state, oShadow); int lbMode = AT(int, state, oBlend); \
    AT(void *, state, oShadow) = NULL; AT(int, state, oBlend) = drawnMode(lbMode); call; AT(void *, state, oShadow) = lbShadow; AT(int, state, oBlend) = lbMode; } while (0)
static inline BOOL isPlain(void *state) { return state == NULL || (AT(void *, state, oShadow) == NULL && AT(int, state, oBlend) != kCGBlendModeSoftLight && AT(int, state, oBlend) != kCGBlendModeHardLight); }

// ---- patterns ----
typedef struct { void *info; CGRect bounds; CGAffineTransform matrix; CGFloat xstep, ystep; int tiling; signed char coloured; CGPatternCallbacks calls; } Pattern; // (the ivars of O2Pattern behind isa)
static char sPatternKey;
static void LBSetFillPattern(id state, SEL cmd, id pattern, const CGFloat *components) {
    void *now = AT(void *, state, oFill);
    CGColorSpaceRef space = now ? CGColorGetColorSpace((CGColorRef) now) : NULL;
    if (pattern == nil || components == NULL) return;
    CGColorSpaceRef own = space != NULL && CGColorSpaceGetModel(space) == kCGColorSpaceModelPattern ? NULL : CGColorSpaceCreatePattern(NULL);
    id color = f.patternColor((id) (own ? own : space), pattern, components);
    if (own) CGColorSpaceRelease(own);
    if (color == nil) return;
    objc_setAssociatedObject(color, &sPatternKey, (id) kCFBooleanTrue, OBJC_ASSOCIATION_ASSIGN);
    f.setFill(state, color);
    MSG(void)(color, SELN("release"));
}
static void drawCell(CGContextRef c, const Pattern *p, CGColorRef tint, double x, double y) { // one cell, moved by x,y in the space of the pattern
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, x, y);
    CGContextClipToRect(c, p->bounds);
    if (tint) { CGContextSetFillColorWithColor(c, tint); CGContextSetStrokeColorWithColor(c, tint); }
    p->calls.drawPattern(p->info, c);
    CGContextRestoreGState(c);
}
static void fillPattern(id self, void *state, void *color) { // all that the clip lets through
    const Pattern *p = (const Pattern *) ((char *) f.patternOf(color) + sizeof(void *));
    double sx = p->xstep != 0 ? fabs(p->xstep) : p->bounds.size.width, sy = p->ystep != 0 ? fabs(p->ystep) : p->bounds.size.height;
    CGRect bounds = CGRectStandardize(p->bounds);
    if (p->calls.drawPattern == NULL || !(sx > 0) || !(sy > 0) || CGRectIsEmpty(bounds)) return;
    const size_t n = CGColorGetNumberOfComponents((CGColorRef) color);
    const CGFloat *v = CGColorGetComponents((CGColorRef) color);
    double alpha = AT(double, state, oAlpha) * (v && n ? v[p->coloured ? 0 : n - 1] : 1);
    CGColorRef tint = NULL;
    if (!p->coloured) {
        CGColorSpaceRef under = CGColorSpaceGetBaseColorSpace(CGColorGetColorSpace((CGColorRef) color));
        CGFloat parts[8] = {0};
        if (under == NULL || n < 2 || n > 8) return;
        memcpy(parts, v, (n - 1) * sizeof *v);
        parts[n - 1] = 1;
        tint = CGColorCreate(under, parts);
    }
    CGAffineTransform base = baseOf(state);
    CGSize phase = AT(CGSize, state, oPhase);
    CGAffineTransform m = CGAffineTransformConcat(CGAffineTransformTranslate(p->matrix, 0, 0), CGAffineTransformConcat(CGAffineTransformMakeTranslation(phase.width, phase.height), base));
    const int *view = &AT(int, self, oView);
    if (view[2] <= 0 || view[3] <= 0 || !(fabs(m.a * m.d - m.b * m.c) > 1e-9)) { CGColorRelease(tint); return; }
    double tw = fabs(m.a) * sx, th = fabs(m.d) * sy;
    id tiles = nil;
    if (m.b == 0 && m.c == 0 && fabs(tw - round(tw)) < .02 && fabs(th - round(th)) < .02 && round(tw) >= 1 && round(th) >= 1 && round(tw) <= 4096 && round(th) <= 4096) {
        // One cell on whole pixels, as often as it fits into some hundred pixels, and those side by side
        const long w = (long) round(tw), h = (long) round(th), across = w >= 256 ? 1 : 256 / w, down = h >= 256 ? 1 : 256 / h, W = w * across, H = h * down;
        if ((tiles = scratch(self, state, 0, 0, W, H)) != nil) {
            void *own = AT(void *, tiles, oState);
            AT(double, own, oAlpha) = 1;
            AT(CGAffineTransform, own, oUser) = CGAffineTransformIdentity;
            // (the cell 0,0 from the corner it starts at: its pixels go right and, mostly, up)
            CGAffineTransform place = CGAffineTransformMake((m.a < 0 ? -1 : 1) * w / sx, 0, 0, (m.d < 0 ? -1 : 1) * h / sy, m.a < 0 ? W : 0, m.d < 0 ? H : 0);
            AT(CGAffineTransform, own, oDevice) = place;
            const long i0 = (long) floor(-CGRectGetMaxX(bounds) / sx), i1 = (long) ceil((across * sx - bounds.origin.x) / sx), j0 = (long) floor(-CGRectGetMaxY(bounds) / sy), j1 = (long) ceil((down * sy - bounds.origin.y) / sy);
            if ((i1 - i0) * (j1 - j0) < 1 << 18) for (long j = j0; j <= j1; j++) for (long i = i0; i <= i1; i++) drawCell((CGContextRef) tiles, p, tint, i * sx, j * sy);
            double x0 = m.tx, y0 = m.ty - (m.d < 0 ? H : 0);
            if (m.a < 0) x0 -= W;
            x0 = round(x0); y0 = round(y0);
            const double x1 = view[0] - fmod(fmod(view[0] - x0, W) + W, W), y1 = view[1] - fmod(fmod(view[1] - y0, H) + H, H);
            for (double y = y1; y < view[1] + view[3]; y += H) for (double x = x1; x < view[0] + view[2]; x += W) put(self, state, AT(id, tiles, oSurface), x, y, W, H, alpha);
        }
    } else {
        // Every cell by itself, where it comes to lie
        CGAffineTransform back = CGAffineTransformInvert(m);
        CGRect seen = CGRectApplyAffineTransform(CGRectMake(view[0], view[1], view[2], view[3]), back);
        const double i0 = floor((seen.origin.x - CGRectGetMaxX(bounds)) / sx), i1 = ceil((CGRectGetMaxX(seen) - bounds.origin.x) / sx), j0 = floor((seen.origin.y - CGRectGetMaxY(bounds)) / sy), j1 = ceil((CGRectGetMaxY(seen) - bounds.origin.y) / sy);
        if ((i1 - i0) * (j1 - j0) < 40000 && (tiles = scratch(self, state, view[0], view[1], view[2], view[3])) != nil) {
            void *own = AT(void *, tiles, oState);
            AT(double, own, oAlpha) = 1;
            AT(CGAffineTransform, own, oUser) = CGAffineTransformIdentity;
            AT(CGAffineTransform, own, oDevice) = CGAffineTransformConcat(m, CGAffineTransformMakeTranslation(-view[0], -view[1]));
            for (double j = j0; j <= j1; j++) for (double i = i0; i <= i1; i++) drawCell((CGContextRef) tiles, p, tint, i * sx, j * sy);
            put(self, state, AT(id, tiles, oSurface), view[0], view[1], view[2], view[3], alpha);
        }
    }
    MSG(void)(tiles, SELN("release"));
    CGColorRelease(tint);
}
// ---- paths ----
static CGRect pathReach(id self, void *state, int mode) {
    CGRect box = f.box(AT(id, self, oPath));
    CGAffineTransform user = AT(CGAffineTransform, state, oUser), device = AT(CGAffineTransform, state, oDevice);
    if (mode >= 2) { // the pen: in user space
        double pen = AT(double, state, oWidth) / 2 * (AT(int, state, oJoin) == kCGLineJoinMiter ? fmax(AT(double, state, oMiter), 1.5) : 1.5);
        double wide = pen * (fabs(user.a) + fabs(user.c)), high = pen * (fabs(user.b) + fabs(user.d));
        box = CGRectInset(CGRectStandardize(box), -wide, -high);
    }
    (void) device;
    return CGRectInset(CGRectApplyAffineTransform(box, baseOf(state)), -1, -1);
}
static void drawPathAsAsked(id self, SEL cmd, int mode) { // the blend mode and the shadow are dealt with
    void *state = AT(void *, self, oState);
    id path = AT(id, self, oPath);
    void *fill = AT(void *, state, oFill);
    if (sPatterns && mode != 2 && path != nil && fill != NULL && f.patternOf(fill) != nil && objc_getAssociatedObject((id) fill, &sPatternKey) != nil) {
        id shape = mode > 2 ? f.copyPath(path) : nil;
        f.save(self);
        ((void (*)(CGContextRef)) (mode == 1 || mode == 4 ? CGContextEOClip : CGContextClip))((CGContextRef) self);
        void *now = AT(void *, self, oState);
        AT(int, now, oBlend) = drawnMode(AT(int, now, oBlend)); // (exchanged already, and the pictures of the cells do it again)
        fillPattern(self, now, fill);
        f.restore(self);
        CGContextBeginPath((CGContextRef) self);
        if (shape == nil) return;
        id empty = AT(id, self, oPath);
        AT(id, self, oPath) = shape;
        ((void (*)(id, SEL, int)) sDrawPath)(self, cmd, 2);
        AT(id, self, oPath) = empty;
        MSG(void)(shape, SELN("release"));
        return;
    }
    ((void (*)(id, SEL, int)) sDrawPath)(self, cmd, mode);
}
static void LBDrawPath(id self, SEL cmd, int mode) {
    void *state = AT(void *, self, oState);
    if (state == NULL || AT(id, self, oSurface) == nil) { ((void (*)(id, SEL, int)) sDrawPath)(self, cmd, mode); return; }
    if (sShadows && AT(void *, state, oShadow) != NULL && AT(id, self, oPath) != nil)
        castShadow(self, state, pathReach(self, state, mode), ^(id into) {
            id shape = f.copyPath(AT(id, self, oPath)), own = AT(id, into, oPath);
            AT(id, into, oPath) = shape;
            drawPathAsAsked(into, cmd, mode);
            AT(id, into, oPath) = own;
            MSG(void)(shape, SELN("release"));
        });
    if (isPlain(state)) drawPathAsAsked(self, cmd, mode);
    else PLAINLY(state, drawPathAsAsked(self, cmd, mode));
}
// ---- pictures ----
static void LBDrawImage(id self, SEL cmd, id image, CGRect rect) {
    void *state = AT(void *, self, oState);
    if (sShadows && state != NULL && image != nil && AT(void *, state, oShadow) != NULL && AT(id, self, oSurface) != nil)
        castShadow(self, state, CGRectInset(CGRectApplyAffineTransform(CGRectStandardize(rect), AT(CGAffineTransform, state, oDevice)), -1, -1), ^(id into) { ((void (*)(id, SEL, id, CGRect)) sDrawImage)(into, cmd, image, rect); });
    if (isPlain(state)) ((void (*)(id, SEL, id, CGRect)) sDrawImage)(self, cmd, image, rect);
    else PLAINLY(state, ((void (*)(id, SEL, id, CGRect)) sDrawImage)(self, cmd, image, rect));
}
// (Onyx2D drew the shadow of a transparency layer by itself, twice as soft as it should be and going over the whole bitmap for every pixel of the blur.)
static void LBEndLayer(id self, SEL cmd) {
    id stack = AT(id, self, oStack);
    unsigned long count = MSG(unsigned long)(stack, SELN("count"));
    id below = count >= 2 ? MSG(id, unsigned long)(stack, SELN("objectAtIndex:"), count - 2) : nil;
    void *kernel = sShadows && below != nil ? AT(void *, below, oKernel) : NULL;
    if (kernel != NULL) AT(void *, below, oKernel) = NULL; // (the picture of the layer is drawn with the shadow, above)
    ((void (*)(id, SEL)) sEndLayer)(self, cmd);
    if (kernel != NULL) AT(void *, below, oKernel) = kernel;
}
// ---- text ----
static CGRect glyphReach(id self, void *state, const CGSize *advances, size_t count) {
    CGAffineTransform m = f.textMatrix(self);
    double room = fabs(f.pointSize(state)) * 2 * fmax(hypot(m.a, m.b), hypot(m.c, m.d)) + 2, x = 0, y = 0, l = 0, r = 0, b = 0, t = 0;
    for (size_t i = 0; i < count; i++) { x += advances[i].width; y += advances[i].height; l = fmin(l, x); r = fmax(r, x); b = fmin(b, y); t = fmax(t, y); }
    return CGRectInset(CGRectApplyAffineTransform(CGRectMake(l, b, r - l, t - b), m), -room, -room);
}
static CGPathRef glyphPaths(id self, void *state, const CGGlyph *glyphs, const CGSize *advances, size_t count) { // in user space
    CGFontRef face = f.font(state);
    void *font = face ? f.fontWith(face, f.pointSize(state), NULL, NULL) : NULL;
    if (font == NULL) return NULL;
    CGMutablePathRef all = CGPathCreateMutable();
    CGAffineTransform m = AT(CGAffineTransform, self, oText);
    double x = 0, y = 0;
    for (size_t i = 0; i < count; i++) {
        CGPathRef one = f.glyph(font, glyphs[i], NULL);
        CGAffineTransform at = CGAffineTransformTranslate(m, x, y);
        if (one != NULL) { CGPathAddPath(all, &at, one); CGPathRelease(one); }
        x += advances[i].width; y += advances[i].height;
    }
    CFRelease(font);
    return all;
}
// Several pieces of text one after the other are one clip: the later piece would leave nothing of the earlier one otherwise.
typedef struct { void *state; unsigned long phases; } TextClip;
static char sTextClipKey, sTextPathKey;
static void clipToText(id self, void *state, CGPathRef path) {
    id data = objc_getAssociatedObject(self, &sTextClipKey);
    TextClip *last = data ? (TextClip *) MSG(void *)(data, SELN("mutableBytes")) : NULL;
    CGMutablePathRef all = (CGMutablePathRef) objc_getAssociatedObject(self, &sTextPathKey);
    id clip = AT(id, state, oClipState), phases = MSG(id)(clip, SELN("clipPhases"));
    CGAffineTransform user = AT(CGAffineTransform, state, oDevice);
    CGPathRef placed = CGPathCreateCopyByTransformingPath(path, &user); // (pixels: the transform may change in between)
    BOOL goesOn = last != NULL && last->state == state && all != NULL && phases != nil && MSG(unsigned long)(phases, SELN("count")) == last->phases && last->phases > 0;
    if (data == nil) {
        data = MSG(id, unsigned long)((id) objc_getClass("NSMutableData"), SELN("dataWithLength:"), sizeof(TextClip));
        objc_setAssociatedObject(self, &sTextClipKey, data, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        last = (TextClip *) MSG(void *)(data, SELN("mutableBytes"));
    }
    if (goesOn) MSG(void)(phases, SELN("removeLastObject"));
    else { all = CGPathCreateMutable(); objc_setAssociatedObject(self, &sTextPathKey, (id) all, OBJC_ASSOCIATION_RETAIN_NONATOMIC); CGPathRelease(all); }
    CGPathAddPath(all, NULL, placed);
    CGPathRelease(placed);
    CGAffineTransform back = CGAffineTransformInvert(AT(CGAffineTransform, state, oDevice));
    CGPathRef now = CGPathCreateCopyByTransformingPath(all, &back);
    CGContextBeginPath((CGContextRef) self);
    if (CGPathIsEmpty(now)) CGContextAddRect((CGContextRef) self, CGRectMake(0, 0, 0, 0)); else CGContextAddPath((CGContextRef) self, now);
    CGContextClip((CGContextRef) self);
    CGPathRelease(now);
    last->state = state;
    last->phases = MSG(unsigned long)(MSG(id)(AT(id, state, oClipState), SELN("clipPhases")), SELN("count"));
}
static void plainGlyphs(id self, SEL cmd, void *state, const CGGlyph *glyphs, const CGSize *advances, size_t count, int as) {
    int mode = AT(int, state, oTextMode);
    AT(int, state, oTextMode) = as;
    ((void (*)(id, SEL, const CGGlyph *, const CGSize *, size_t)) sShowGlyphs)(self, cmd, glyphs, advances, count);
    AT(int, state, oTextMode) = mode;
}
static void glyphsAsAsked(id self, SEL cmd, const CGGlyph *glyphs, const CGSize *advances, size_t count) {
    void *state = AT(void *, self, oState);
    const int mode = AT(int, state, oTextMode);
    CGPathRef path = glyphPaths(self, state, glyphs, advances, count);
    if (path == NULL) { plainGlyphs(self, cmd, state, glyphs, advances, count, mode == kCGTextClip || mode == kCGTextStroke ? kCGTextFill : mode); return; }
    const BOOL fills = mode == kCGTextFill || mode == kCGTextFillStroke || mode == kCGTextFillClip || mode == kCGTextFillStrokeClip, strokes = mode == kCGTextStroke || mode == kCGTextFillStroke || mode == kCGTextStrokeClip || mode == kCGTextFillStrokeClip;
    plainGlyphs(self, cmd, state, glyphs, advances, count, fills ? kCGTextFill : kCGTextInvisible); // (moves the text's place on, too)
    if (strokes) f.drawDirect(self, 2, (id) path);
    if (mode >= kCGTextFillClip) clipToText(self, state, path);
    CGPathRelease(path);
}
static void LBShowGlyphs(id self, SEL cmd, const CGGlyph *glyphs, const CGSize *advances, size_t count) {
    void *state = AT(void *, self, oState);
    if (state == NULL || count == 0 || glyphs == NULL || AT(id, self, oSurface) == nil || (AT(void *, state, oShadow) == NULL && AT(int, state, oBlend) == 0 && (AT(int, state, oTextMode) == kCGTextFill || AT(int, state, oTextMode) == kCGTextInvisible))) {
        ((void (*)(id, SEL, const CGGlyph *, const CGSize *, size_t)) sShowGlyphs)(self, cmd, glyphs, advances, count);
        return;
    }
    CGSize *own = NULL;
    if (advances == NULL) { if ((own = malloc(count * sizeof *own)) == NULL) return; f.advances(self, glyphs, own, count); advances = own; }
    int mode = AT(int, state, oTextMode);
    const int blend = AT(int, state, oBlend);
    void (^glyphsInto)(id) = ^(id into) { if (sTextModes && mode != kCGTextFill) glyphsAsAsked(into, cmd, glyphs, advances, count); else plainGlyphs(into, cmd, AT(void *, into, oState), glyphs, advances, count, kCGTextFill); };
    if (mode != kCGTextInvisible && sShadows && AT(void *, state, oShadow) != NULL) castShadow(self, state, glyphReach(self, state, advances, count), glyphsInto);
    if (mode != kCGTextInvisible && blend != 0 && blend != kCGBlendModeCopy) { // as a picture, which knows the modes
        CGRect r = CGRectIntersection(glyphReach(self, state, advances, count), CGRectMake(AT(int, self, oView), (&AT(int, self, oView))[1], (&AT(int, self, oView))[2], (&AT(int, self, oView))[3]));
        if (!CGRectIsNull(r) && r.size.width > 0 && r.size.height > 0) {
            r = CGRectIntegral(r);
            id c = scratch(self, state, (long) r.origin.x, (long) r.origin.y, (long) r.size.width, (long) r.size.height);
            if (c != nil) { glyphsInto(c); put(self, state, AT(id, c, oSurface), r.origin.x, r.origin.y, (long) r.size.width, (long) r.size.height, 1); }
            MSG(void)(c, SELN("release"));
        }
        PLAINLY(state, plainGlyphs(self, cmd, state, glyphs, advances, count, kCGTextInvisible));
    } else PLAINLY(state, glyphsInto(self));
    free(own);
}
// ---- CGImageCreateWithMaskingColors: pixels whose every part is in its range are left out ----
static id LBMaskingColors(id self, SEL cmd, const CGFloat *range) {
    CGImageRef image = (CGImageRef) self;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image), bits = CGImageGetBitsPerComponent(image), pixel = CGImageGetBitsPerPixel(image), row = CGImageGetBytesPerRow(image);
    CGColorSpaceRef space = CGImageGetColorSpace(image);
    size_t parts = space ? CGColorSpaceGetNumberOfComponents(space) : 0;
    unsigned info = CGImageGetBitmapInfo(image), alpha = info & kCGBitmapAlphaInfoMask, order = info & kCGBitmapByteOrderMask;
    if (range == NULL || w == 0 || h == 0 || w > 16384 || h > 16384 || bits != 8 || (parts != 1 && parts != 3) || CGImageIsMask(image) || (alpha != kCGImageAlphaNone && alpha != kCGImageAlphaNoneSkipFirst && alpha != kCGImageAlphaNoneSkipLast)) return nil;
    size_t bytes = pixel / 8;
    if (bytes < parts || bytes > 4) return nil;
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
    if (data == NULL) return nil;
    if ((size_t) CFDataGetLength(data) < row * (h - 1) + w * bytes) { CFRelease(data); return nil; }
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, parts == 3 ? space : rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    uint8_t *to = c ? CGBitmapContextGetData(c) : NULL;
    CGColorSpaceRelease(rgb);
    for (size_t y = 0; to != NULL && y < h; y++) {
        const uint8_t *s = CFDataGetBytePtr(data) + y * row;
        uint8_t *d = to + y * CGBitmapContextGetBytesPerRow(c);
        for (size_t x = 0; x < w; x++, s += bytes, d += 4) {
            uint8_t v[3];
            for (size_t i = 0; i < 3; i++) {
                size_t at = parts == 1 ? 0 : i + (alpha == kCGImageAlphaNoneSkipFirst ? 1 : 0);
                v[i] = s[order == kCGBitmapByteOrder32Little && bytes == 4 ? 3 - at : at];
            }
            BOOL out = YES;
            for (size_t i = 0; i < parts; i++) out = out && v[i] >= range[2 * i] && v[i] <= range[2 * i + 1];
            if (out) d[0] = d[1] = d[2] = d[3] = 0;
            else { d[0] = v[2]; d[1] = v[1]; d[2] = v[0]; d[3] = 255; }
        }
    }
    CGImageRef made = to ? CGBitmapContextCreateImage(c) : NULL;
    CGContextRelease(c);
    CFRelease(data);
    return (id) made;
}
// ---- attributed text ----
static IMP sDrawGlyphs;
static const char kDrawGlyphs[] = "{_NSRange=QQ}32{CGPoint=dd}48@64@72{CGPoint=dd}80";
static void LBDrawGlyphs(id self, SEL cmd, const void *glyphs, unsigned long length, CFRange range, CGPoint at, id container, id attributes, CGPoint origin) {
    id shadow = attributes ? MSG(id, id)(attributes, SELN("objectForKey:"), (id) CFSTR("NSShadow")) : nil, wide = attributes ? MSG(id, id)(attributes, SELN("objectForKey:"), (id) CFSTR("NSStrokeWidth")) : nil;
    double stroke = wide ? MSG(double)(wide, SELN("doubleValue")) : 0;
    id port = shadow || stroke != 0 ? MSG(id)(MSG(id)((id) objc_getClass("NSGraphicsContext"), SELN("currentContext")), SELN("graphicsPort")) : nil;
    if (port == nil) { ((void (*)(id, SEL, const void *, unsigned long, CFRange, CGPoint, id, id, CGPoint)) sDrawGlyphs)(self, cmd, glyphs, length, range, at, container, attributes, origin); return; }
    CGContextRef c = (CGContextRef) port;
    CGContextSaveGState(c);
    if (shadow) MSG(void)(shadow, SELN("set"));
    if (stroke != 0) { // in percent of the size; below nothing: filled, too
        id font = MSG(id, id)(attributes, SELN("objectForKey:"), (id) CFSTR("NSFont")), color = MSG(id, id)(attributes, SELN("objectForKey:"), (id) CFSTR("NSStrokeColor"));
        if (color == nil) color = MSG(id, id)(attributes, SELN("objectForKey:"), (id) CFSTR("NSColor"));
        if (color == nil) color = MSG(id)((id) objc_getClass("NSColor"), SELN("blackColor"));
        MSG(void)(color, SELN("setStroke"));
        CGContextSetLineWidth(c, fabs(stroke) / 100 * (font ? MSG(double)(font, SELN("pointSize")) : 12));
        CGContextSetTextDrawingMode(c, stroke < 0 ? kCGTextFillStroke : kCGTextStroke);
    }
    ((void (*)(id, SEL, const void *, unsigned long, CFRange, CGPoint, id, id, CGPoint)) sDrawGlyphs)(self, cmd, glyphs, length, range, at, container, attributes, origin);
    CGContextRestoreGState(c);
}
static void LBInstallText(void) { // (AppKit's text is loaded after this library)
    Class manager = objc_getClass("NSLayoutManager");
    Method m = manager ? class_getInstanceMethod(manager, sel_registerName("_drawGlyphs:length:range:atPoint:inContainer:withAttributes:origin:")) : NULL;
    if (m == NULL || method_getImplementation(m) == (IMP) LBDrawGlyphs) return;
    if (strstr(method_getTypeEncoding(m), kDrawGlyphs) == NULL) { fprintf(stderr, "LB_DRAWING_STATE glyphs are drawn with %s\n", method_getTypeEncoding(m)); return; }
    sDrawGlyphs = method_getImplementation(m);
    method_setImplementation(m, (IMP) LBDrawGlyphs);
}

__attribute__((constructor)) static void LBInstallDrawingState(void) {
    if (getenv("LB_NO_DRAWING_STATE") != NULL) return;
    sTrace = getenv("LB_TRACE_SHADOWS") != NULL;
    sShadows = getenv("LB_NO_SHADOWS") == NULL;
    sPatterns = getenv("LB_NO_PATTERNS") == NULL;
    sTextModes = getenv("LB_NO_TEXT_MODES") == NULL;
    Class plain = objc_getClass("O2Context_builtin"), state = objc_getClass("O2GState"), pattern = objc_getClass("O2Pattern"), image = objc_getClass("O2Image");
    sContext = objc_getClass("O2Context_builtin_FT");
    if (sContext == Nil || plain == Nil || state == Nil || pattern == Nil || image == Nil) { fprintf(stderr, "LB_DRAWING_STATE no Onyx2D\n"); return; }
    struct { ptrdiff_t *to; Class of; const char *name; } ivars[] = {
        {&oState, plain, "_currentState"}, {&oStack, plain, "_stateStack"}, {&oPath, plain, "_path"}, {&oText, plain, "_textMatrix"}, {&oAllows, plain, "_allowsAntialiasing"}, {&oSurface, plain, "_surface"}, {&oView, plain, "_vpx"}, {&oShowGlyphs, plain, "_showGlyphsFunction"},
        {&oDevice, state, "_deviceSpaceTransform"}, {&oUser, state, "_userSpaceTransform"}, {&oOffset, state, "_shadowOffset"}, {&oBlur, state, "_shadowBlur"}, {&oShadow, state, "_shadowColor"}, {&oKernel, state, "_shadowKernel"}, {&oAlpha, state, "_alpha"}, {&oBlend, state, "_blendMode"},
        {&oWidth, state, "_lineWidth"}, {&oJoin, state, "_lineJoin"}, {&oMiter, state, "_miterLimit"}, {&oTextMode, state, "_textDrawingMode"}, {&oFill, state, "_fillColor"}, {&oStroke, state, "_strokeColor"}, {&oPhase, state, "_patternPhase"}, {&oClipState, state, "_clipState"}};
    for (size_t i = 0; i < sizeof ivars / sizeof *ivars; i++) {
        Ivar v = class_getInstanceVariable(ivars[i].of, ivars[i].name);
        if (v == NULL) { fprintf(stderr, "LB_DRAWING_STATE no ivar %s\n", ivars[i].name); return; }
        *ivars[i].to = ivar_getOffset(v);
    }
    sAllows = (size_t) (oText - oAllows) < 8 ? (size_t) (oText - oAllows) : 6;
    Ivar info = class_getInstanceVariable(pattern, "_info"), calls = class_getInstanceVariable(pattern, "_callbacks");
    if (info == NULL || calls == NULL || ivar_getOffset(info) != sizeof(void *) || ivar_getOffset(calls) != (ptrdiff_t) (sizeof(void *) + offsetof(Pattern, calls))) { fprintf(stderr, "LB_DRAWING_STATE other patterns\n"); sPatterns = NO; }
    struct { void *to; const char *name; } all[] = {{&f.copyState, "O2GStateCopyWithZone"}, {&f.resetClip, "O2GStateResetClip"}, {&f.setFill, "O2GStateSetFillColor"}, {&f.pointSize, "O2GStatePointSize"}, {&f.font, "O2GStateFont"}, {&f.textMatrix, "O2ContextGetTextRenderingMatrix"},
        {&f.bytes, "O2SurfaceGetPixelBytes"}, {&f.row, "O2SurfaceGetBytesPerRow"}, {&f.rgb, "O2ColorSpaceCreateDeviceRGB"}, {&f.dropSpace, "O2ColorSpaceRelease"}, {&f.patternColor, "O2ColorCreateWithPattern"}, {&f.patternOf, "O2ColorGetPattern"},
        {&f.box, "O2PathGetBoundingBox"}, {&f.advances, "O2ContextGetDefaultAdvances"}, {&f.addAdvances, "O2ContextConcatAdvancesToTextMatrix"}, {&f.save, "O2ContextSaveGState"}, {&f.restore, "O2ContextRestoreGState"}, {&f.drawDirect, "O2ContextDrawPathDirect"}, {&f.copyPath, "O2PathCreateMutableCopy"},
        {&f.fontWith, "CTFontCreateWithGraphicsFont"}, {&f.glyph, "CTFontCreatePathForGlyph"}};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) {
        void *at = dlsym(RTLD_DEFAULT, all[i].name);
        if (at == NULL) {
            fprintf(stderr, "LB_DRAWING_STATE no %s\n", all[i].name);
            if (strncmp(all[i].name, "CTFont", 6) == 0) { sTextModes = NO; continue; }
            return;
        }
        *(void **) all[i].to = at;
    }
    struct { Class of; const char *name; IMP with; IMP *old; } hooks[] = {{plain, "drawPath:", (IMP) LBDrawPath, &sDrawPath}, {plain, "drawImage:inRect:", (IMP) LBDrawImage, &sDrawImage}, {sContext, "showGlyphs:advances:count:", (IMP) LBShowGlyphs, &sShowGlyphs},
        {plain, "endTransparencyLayer", (IMP) LBEndLayer, &sEndLayer}, {image, "copyWithMaskingColors:", (IMP) LBMaskingColors, NULL}, {state, "setFillPattern:components:", sPatterns ? (IMP) LBSetFillPattern : NULL, NULL}};
    for (size_t i = 0; i < sizeof hooks / sizeof *hooks; i++) {
        Method m = class_getInstanceMethod(hooks[i].of, sel_registerName(hooks[i].name));
        if (m == NULL) { fprintf(stderr, "LB_DRAWING_STATE no %s\n", hooks[i].name); continue; }
        if (hooks[i].with == NULL) continue;
        if (hooks[i].old) *hooks[i].old = method_getImplementation(m); // (before it can be called)
        class_replaceMethod(hooks[i].of, sel_registerName(hooks[i].name), hooks[i].with, method_getTypeEncoding(m));
    }
    LBInstallText();
}
