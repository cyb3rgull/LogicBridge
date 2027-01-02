// LogicBridge: CALayer.mask for masks that are not a rounded rectangle.
//
// "An optional layer whose alpha channel is used to mask the layer's content" (CALayer mask). The compositor here knows
// rectangular and rounded clips only; lb_appkit_compat turns a rounded rectangle path into one, and every other mask was
// ignored: the value arcs of the knobs in Logic's plug-ins (a filled layer with a CAShapeLayer arc as its mask) were full
// rings whatever the value, and the highlight along a knob's top edge was a pale rectangle.
//
// A layer with such a mask is composited from one picture: the layer and its sublayers, drawn by the renderer's own
// software path, times the alpha of the mask, drawn the same way. The picture is made in the pixels of the place it goes
// to and kept until something in either tree changes. Only while the renderer measures damage or collects its quads does
// the layer present the picture as its contents instead of its own background, border and sublayers; at any other time,
// and for everyone else, it answers with its own values.
//
// Not done (the mask is ignored, as before): trees with GPU textures (Metal drawables), more than kMaxLayers layers, or
// more than kMaxPixels pixels, and the software compositor's fallback path.
#import <objc/runtime.h>
#import <objc/message.h>
#import <objc/NSObject.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
typedef struct { int type; CGPoint *points; } LBPathElement; // CGPathElement
#include "lb_round_mask.h"   // darling/appkit-compat

enum { kMaxLayers = 200, kMaxPixels = 2000 * 1000 };

typedef struct { CGFloat m11, m12, m13, m14, m21, m22, m23, m24, m31, m32, m33, m34, m41, m42, m43, m44; } LBTransform3D;

// What is kept for a masked layer.
typedef struct LBMasked {
    id layer;                 // not retained; the entry goes with the layer
    unsigned long serial;     // the pass it was last brought up to date in
    uint64_t signature;
    uintptr_t version;
    CGImageRef image;
    CGRect rect;              // where the picture goes, in the layer's coordinates (bounds origin removed)
    CGFloat scale;            // pixels per point of the picture
    int busy;
    BOOL placed;              // the picture reaches outside the layer's bounds: it is presented with a place of its own,
    CGPoint position;         // `position`, anchored at the picture's corner
    id *kept;                 // the contents the signature names, retained so that no other object gets their address
    int keptCount;
    struct LBMasked *next;
} LBMasked;

static LBMasked *sMasked;
static unsigned long sMaskedCount;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static unsigned long sSerial;
static __thread id sRenderer;       // set while the renderer reads the tree
static __thread CGFloat sScale;
static __thread CGSize sTarget;    // pixels
static __thread id sStill;         // the layer being drawn into its picture: opaque and not animated
static __thread id sOwn;            // the layer whose own values are being drawn into its picture
static int sTrace = -1;
static char kEntryKey;

#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define STRET(ret) ((ret (*)(id, SEL)) objc_msgSend_stret)
// (a selector is looked up once per place)
#define SELN(name) ({ static SEL selector; if (selector == NULL) selector = sel_registerName(name); selector; })
#define LBRectOf(o, s) STRET(CGRect)(o, SELN(s))
#define LBPointOf(o, s) MSG(CGPoint)(o, SELN(s))
#define LBObj(o, s) MSG(id)(o, SELN(s))
#define LBFlag(o, s) (MSG(signed char)(o, SELN(s)) != 0)
#define LBNum(o, s) MSG(CGFloat)(o, SELN(s))
#define LBTransformOf(o, s) STRET(LBTransform3D)(o, SELN(s))
static BOOL LBHas(id o, const char *s) { return class_respondsToSelector(object_getClass(o), sel_registerName(s)); } // (cached by the runtime)
static unsigned long LBCount(id a) { return a ? MSG(unsigned long)(a, SELN("count")) : 0; }
static id LBAt(id a, unsigned long i) { return MSG(id, unsigned long)(a, SELN("objectAtIndex:"), i); }
static BOOL LBAnimates(id layer) { return LBCount(LBObj(layer, "animationKeys")) > 0; }
static BOOL LBKind(id o, const char *name) {
    Class c = objc_getClass(name);
    for (Class k = object_getClass(o); c != Nil && k != Nil; k = class_getSuperclass(k))
        if (k == c) return YES;
    return NO;
}

static CGAffineTransform LBAffine(LBTransform3D t) { return CGAffineTransformMake(t.m11, t.m12, t.m21, t.m22, t.m41, t.m42); }

// Holds a layer's entry and goes with the layer, whatever its class is by then (key-value observing may have replaced it).
@interface LBMaskHolder : NSObject {
@public
    LBMasked *entry;
}
@end
static void LBForget(LBMasked *entry);
@implementation LBMaskHolder
- (void) dealloc {
    if (entry != NULL) LBForget(entry);
    [super dealloc];
}
@end
static LBMasked *LBEntry(id layer) {
    LBMaskHolder *holder = objc_getAssociatedObject(layer, &kEntryKey);
    return holder != nil ? holder->entry : NULL;
}

// The layer's coordinates (bounds origin removed) in those its position is given in: the renderer's geometry.
static CGAffineTransform LBPlacement(id layer) {
    CGPoint position = LBPointOf(layer, "position"), anchor = LBPointOf(layer, "anchorPoint");
    CGSize size = LBRectOf(layer, "bounds").size;
    CGAffineTransform m = CGAffineTransformMakeTranslation(position.x, position.y);
    m = CGAffineTransformConcat(LBAffine(LBTransformOf(layer, "transform")), m);
    m = CGAffineTransformTranslate(m, -size.width * anchor.x, -size.height * anchor.y);
    if (LBFlag(layer, "isGeometryFlipped")) {
        m = CGAffineTransformTranslate(m, 0, size.height);
        m = CGAffineTransformScale(m, 1, -1);
    }
    return m;
}

// From the coordinates a layer's sublayers are placed in to the layer's own (bounds origin removed).
static CGAffineTransform LBSublayerPlacement(id layer) {
    CGRect bounds = LBRectOf(layer, "bounds");
    CGPoint anchor = LBPointOf(layer, "anchorPoint");
    CGFloat ax = bounds.size.width * anchor.x, ay = bounds.size.height * anchor.y;
    CGAffineTransform m = CGAffineTransformMakeTranslation(ax, ay);
    m = CGAffineTransformConcat(LBAffine(LBTransformOf(layer, "sublayerTransform")), m);
    m = CGAffineTransformTranslate(m, -ax, -ay);
    return CGAffineTransformTranslate(m, -bounds.origin.x, -bounds.origin.y);
}

// The position that puts a layer of the rectangle's size, anchored at its corner, where `rect` (in the layer's
// coordinates, bounds origin removed) is.
static CGPoint LBCorner(id layer, CGRect rect) {
    CGPoint target = CGPointApplyAffineTransform(rect.origin, LBPlacement(layer));
    CGPoint corner = CGPointApplyAffineTransform(CGPointMake(0, LBFlag(layer, "isGeometryFlipped") ? rect.size.height : 0),
                                                 LBAffine(LBTransformOf(layer, "transform")));
    return CGPointMake(target.x - corner.x, target.y - corner.y);
}

static CGAffineTransform LBToPixels(id layer, CGFloat scale) {
    CGAffineTransform m = LBPlacement(layer);
    int depth = 0;
    for (id up = LBObj(layer, "superlayer"); up != nil && depth++ < 256; up = LBObj(up, "superlayer"))
        m = CGAffineTransformConcat(CGAffineTransformConcat(m, LBSublayerPlacement(up)), LBPlacement(up));
    return CGAffineTransformConcat(m, CGAffineTransformMakeScale(scale, scale));
}

static uint64_t LBMix(uint64_t h, uint64_t v) {
    h ^= v + 0x9E3779B97F4A7C15ull + (h << 6) + (h >> 2);
    return h * 0xff51afd7ed558ccdull;
}
static uint64_t LBMixF(uint64_t h, CGFloat f) { uint64_t v; double d = f; memcpy(&v, &d, 8); return LBMix(h, v); }
static uint64_t LBMixR(uint64_t h, CGRect r) {
    return LBMixF(LBMixF(LBMixF(LBMixF(h, r.origin.x), r.origin.y), r.size.width), r.size.height);
}
static uint64_t LBMixColor(uint64_t h, CGColorRef color) {
    if (color == NULL) return LBMix(h, 1);
    size_t n = CGColorGetNumberOfComponents(color);
    const CGFloat *c = CGColorGetComponents(color);
    for (size_t i = 0; c != NULL && i < n; i++) h = LBMixF(h, c[i]);
    return h;
}

static uint64_t LBHashOf(id o) { return o ? MSG(unsigned long)(o, SELN("hash")) : 0; }
static void LBMixPath(void *info, const LBPathElement *e) {
    static const int counts[] = {1, 1, 2, 3, 0};
    uint64_t h = LBMix(*(uint64_t *) info, (uint64_t) e->type);
    for (int i = 0; e->type >= 0 && e->type < 5 && i < counts[e->type]; i++) h = LBMixF(LBMixF(h, e->points[i].x), e->points[i].y);
    *(uint64_t *) info = h;
}

typedef struct { uint64_t hash; int layers; BOOL unsupported, animating; id kept[2 * kMaxLayers]; int keptCount; } LBScan;

// Everything that decides how the tree is drawn, except where its top layer is and how opaque that is.
static void LBScanTree(id layer, LBScan *scan, BOOL top, int depth) {
    if (++scan->layers > kMaxLayers || depth > 64) { scan->unsupported = YES; return; }
    uint64_t h = LBMix(scan->hash, (uint64_t) (uintptr_t) layer);
    BOOL hidden = LBFlag(layer, "isHidden");
    h = LBMix(h, hidden);
    if (hidden && !top) { scan->hash = h; return; }
    if (!top) {
        CGPoint p = LBPointOf(layer, "position"), a = LBPointOf(layer, "anchorPoint");
        CGAffineTransform t = LBAffine(LBTransformOf(layer, "transform"));
        h = LBMixR(h, CGRectMake(p.x, p.y, a.x, a.y));
        h = LBMixR(h, CGRectMake(t.a, t.b, t.c, t.d));
        h = LBMixR(h, CGRectMake(t.tx, t.ty, MSG(float)(layer, SELN("opacity")), LBNum(layer, "zPosition")));
        if (LBAnimates(layer)) scan->animating = YES;
    }
    h = LBMixR(h, LBRectOf(layer, "bounds"));
    h = LBMixR(h, LBRectOf(layer, "contentsRect"));
    h = LBMixColor(h, (CGColorRef) LBObj(layer, "backgroundColor"));
    h = LBMixColor(h, (CGColorRef) LBObj(layer, "borderColor"));
    h = LBMixR(h, CGRectMake(LBNum(layer, "borderWidth"), LBNum(layer, "cornerRadius"), LBNum(layer, "contentsScale"),
                             LBFlag(layer, "masksToBounds") + 2 * LBFlag(layer, "isGeometryFlipped")));
    h = LBMix(h, MSG(unsigned long)(layer, SELN("maskedCorners")));
    CGAffineTransform s = LBAffine(LBTransformOf(layer, "sublayerTransform"));
    h = LBMixR(LBMixR(h, CGRectMake(s.a, s.b, s.c, s.d)), CGRectMake(s.tx, s.ty, 0, 0));
    id contents = LBObj(layer, "contents");
    h = LBMix(h, (uint64_t) (uintptr_t) contents);
    if (contents != nil) {
        if (LBHas(contents, "_lbGpuTextureId")) scan->unsupported = YES;
        if (scan->keptCount < 2 * kMaxLayers) scan->kept[scan->keptCount++] = contents;
        id gravity = LBObj(layer, "contentsGravity"), larger = LBObj(layer, "magnificationFilter"), smaller = LBObj(layer, "minificationFilter");
        h = LBMix(LBMix(LBMix(h, LBHashOf(gravity)), LBHashOf(larger)), LBHashOf(smaller));
    }
    if (LBKind(layer, "CAShapeLayer")) { // one without a size has no contents, but its path still draws (as a mask)
        CGPathRef path = (CGPathRef) LBObj(layer, "path");
        if (path != NULL) CGPathApply(path, &h, (CGPathApplierFunction) LBMixPath);
        h = LBMixColor(LBMixColor(h, (CGColorRef) LBObj(layer, "fillColor")), (CGColorRef) LBObj(layer, "strokeColor"));
        h = LBMixR(h, CGRectMake(LBNum(layer, "lineWidth"), LBNum(layer, "strokeStart"), LBNum(layer, "strokeEnd"), LBNum(layer, "miterLimit")));
        h = LBMix(LBMix(LBMix(h, LBHashOf(LBObj(layer, "fillRule"))), LBHashOf(LBObj(layer, "lineCap"))), LBHashOf(LBObj(layer, "lineJoin")));
        id dash = LBObj(layer, "lineDashPattern");
        for (unsigned long i = 0, n = LBCount(dash); i < n && i < 16; i++) h = LBMixF(h, MSG(double)(LBAt(dash, i), SELN("doubleValue")));
        h = LBMixF(h, LBNum(layer, "lineDashPhase"));
    }
    if (LBHas(layer, "_lbContentsVersion")) h = LBMix(h, MSG(uintptr_t)(layer, SELN("_lbContentsVersion")));
    scan->hash = h;
    if (!top) {
        id mask = LBObj(layer, "mask");
        if (mask != nil && mask != layer) LBScanTree(mask, scan, NO, depth + 1);
    }
    id sublayers = LBObj(layer, "sublayers");
    for (unsigned long i = 0, n = LBCount(sublayers); i < n && !scan->unsupported; i++)
        LBScanTree(LBAt(sublayers, i), scan, NO, depth + 1);
}

// A shape layer used as a mask is drawn from its path, which may reach outside its bounds (they are often empty).
static BOOL LBDelegateDraws(id layer) { // (a delegate that only answers for the layer's actions draws nothing)
    id delegate = LBObj(layer, "delegate");
    return delegate != nil && (LBHas(delegate, "drawLayer:inContext:") || LBHas(delegate, "displayLayer:"));
}
static BOOL LBDrawsShape(id layer) {
    return LBKind(layer, "CAShapeLayer") && LBObj(layer, "path") != nil && !LBDelegateDraws(layer) &&
           LBCount(LBObj(layer, "sublayers")) == 0 && !LBFlag(layer, "masksToBounds") && LBObj(layer, "backgroundColor") == nil &&
           !(LBNum(layer, "borderWidth") > 0) && LBObj(layer, "mask") == nil;
}
static CGRect LBShapeExtent(id layer) {
    CGRect box = CGPathGetBoundingBox((CGPathRef) LBObj(layer, "path")), bounds = LBRectOf(layer, "bounds");
    if (CGRectIsNull(box)) return CGRectZero;
    CGFloat grow = LBObj(layer, "strokeColor") != nil ? fmax(1, LBNum(layer, "lineWidth") * fmax(1, LBNum(layer, "miterLimit")) / 2) : 0;
    return CGRectOffset(CGRectInset(box, -grow, -grow), -bounds.origin.x, -bounds.origin.y);
}

// The area the tree draws in, in the coordinates of `layer` (bounds origin removed).
static CGRect LBExtent(id layer, int depth) {
    CGRect bounds = LBRectOf(layer, "bounds");
    CGRect area = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    if (depth == 0 && LBDrawsShape(layer)) return LBShapeExtent(layer);
    if (LBFlag(layer, "masksToBounds") || depth > 64) return area;
    id sublayers = LBObj(layer, "sublayers");
    unsigned long n = LBCount(sublayers);
    if (n == 0) return area;
    CGAffineTransform sub = LBSublayerPlacement(layer);
    for (unsigned long i = 0; i < n; i++) {
        id child = LBAt(sublayers, i);
        if (LBFlag(child, "isHidden")) continue;
        area = CGRectUnion(area, CGRectApplyAffineTransform(LBExtent(child, depth + 1), CGAffineTransformConcat(LBPlacement(child), sub)));
    }
    return area;
}

// A mask that lets everything through: an opaque background over all the layer and its sublayers draw.
static BOOL LBMaskIsPlain(id layer, id mask) {
    if (LBFlag(mask, "isHidden")) return YES; // left as it was: not known what a hidden mask does
    CGColorRef color = (CGColorRef) LBObj(mask, "backgroundColor");
    if (color == NULL || CGColorGetAlpha(color) < 1 || MSG(float)(mask, SELN("opacity")) < 1 || LBNum(mask, "cornerRadius") > 0 ||
        LBAnimates(mask) || !CGAffineTransformIsIdentity(LBAffine(LBTransformOf(mask, "transform"))))
        return NO;
    CGRect bounds = LBRectOf(layer, "bounds");
    return CGRectContainsRect(LBRectOf(mask, "frame"), CGRectOffset(LBExtent(layer, 0), bounds.origin.x, bounds.origin.y));
}

// The mask lb_appkit_compat has turned into the layer's own rounded clip.
static BOOL LBMaskIsRoundClip(id layer, id mask) {
    if (!LBFlag(layer, "masksToBounds") || !(LBNum(layer, "cornerRadius") > 0) || !LBKind(mask, "CAShapeLayer")) return NO;
    CGPathRef path = (CGPathRef) LBObj(mask, "path");
    CGRect box = LBRectOf(mask, "bounds");
    if (path == NULL || !CGSizeEqualToSize(box.size, LBRectOf(layer, "bounds").size)) return NO;
    LBRoundMask shape = {.w = box.size.width, .h = box.size.height};
    CGPathApply(path, &shape, (CGPathApplierFunction) LBMaskSegment);
    return fabs(LBMaskRadius(&shape) - LBNum(layer, "cornerRadius")) < 0.05;
}

static void LBDisplayTree(id layer, int depth) {
    if (depth > 64 || LBFlag(layer, "isHidden")) return;
    MSG(void)(layer, SELN("displayIfNeeded"));
    id mask = LBObj(layer, "mask");
    if (mask != nil && mask != layer) LBDisplayTree(mask, depth + 1);
    id sublayers = MSG(id)(LBObj(layer, "sublayers"), SELN("copy"));
    for (unsigned long i = 0, n = LBCount(sublayers); i < n; i++) LBDisplayTree(LBAt(sublayers, i), depth + 1);
    MSG(void)(sublayers, SELN("release"));
}

static CGContextRef LBBitmap(size_t width, size_t height) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, rgb,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    if (context != NULL) CGContextClearRect(context, CGRectMake(0, 0, width, height));
    return context;
}

static void LBDrawLayer(CGContextRef context, id layer, CGAffineTransform matrix, CGFloat parentOpacity, BOOL parentFlipped) {
    CGContextSaveGState(context);
    CGContextConcatCTM(context, matrix);
    static double (*now)(void);
    if (now == NULL) now = (double (*)(void)) dlsym(RTLD_DEFAULT, "CACurrentMediaTime");
    ((void (*)(id, SEL, id, double, CGFloat, signed char, CGContextRef, int)) objc_msgSend)(
        sRenderer, SELN("_softRenderLayer:currentTime:parentOpacity:parentFlipped:context:depth:"), layer, now ? now() : 0,
        parentOpacity, parentFlipped, context, 0);
    CGContextRestoreGState(context);
}

static void LBKeep(LBMasked *entry, const LBScan *scan) {
    id *old = entry->kept;
    int count = entry->keptCount;
    entry->kept = scan != NULL && scan->keptCount > 0 ? malloc(scan->keptCount * sizeof(id)) : NULL;
    entry->keptCount = entry->kept != NULL ? scan->keptCount : 0;
    for (int i = 0; i < entry->keptCount; i++) entry->kept[i] = MSG(id)(scan->kept[i], SELN("retain"));
    for (int i = 0; i < count; i++) MSG(void)(old[i], SELN("release"));
    free(old);
}

static void LBSetImage(LBMasked *entry, CGImageRef image) {
    if (entry->image != NULL) CGImageRelease(entry->image);
    entry->image = image;
    entry->version++;
}

static void LBMake(LBMasked *entry, id layer, id mask) {
    CGAffineTransform m = LBToPixels(layer, sScale);
    CGFloat det = m.a * m.d - m.b * m.c;
    LBScan scan; // (on the stack: a masked layer inside this one makes its picture during the scan)
    memset(&scan, 0, sizeof(scan));
    scan.hash = 7;
    if (fabs(det) > 1e-9 && isfinite(det)) {
        LBScanTree(layer, &scan, YES, 0);
        if (!scan.unsupported) LBScanTree(mask, &scan, NO, 0);
    } else
        scan.unsupported = YES;
    if (scan.unsupported) {
        if (sTrace && entry->signature != 1)
            fprintf(stderr, "LB_MASK %s (mask %s): not supported, %d layers\n", object_getClassName(layer), object_getClassName(mask), scan.layers);
        if (entry->image != NULL) LBSetImage(entry, NULL);
        LBKeep(entry, NULL);
        entry->signature = 1;
        return;
    }
    // A layer that is turned or mirrored gets an upright picture, which the renderer turns; any other one is drawn in the
    // very pixels it goes to.
    BOOL flipped = LBFlag(layer, "contentsAreFlipped");
    CGRect bounds = LBRectOf(layer, "bounds");
    CGAffineTransform inside = CGAffineTransformMakeTranslation(-bounds.origin.x, -bounds.origin.y);
    CGAffineTransform maskPlace = CGAffineTransformConcat(LBPlacement(mask), inside);
    CGRect area = LBExtent(layer, 0);
    if (!LBAnimates(mask)) area = CGRectIntersection(area, CGRectApplyAffineTransform(LBExtent(mask, 0), maskPlace));
    BOOL visible = !CGRectIsNull(area) && CGRectIntersectsRect(CGRectInset(CGRectApplyAffineTransform(area, m), -1, -1),
                                                               CGRectMake(0, 0, sTarget.width, sTarget.height));
    if (m.b != 0 || m.c != 0 || m.a < 0 || (m.d < 0) != flipped) {
        CGFloat unit = sqrt(fabs(det));
        m = CGAffineTransformMake(unit, 0, 0, flipped ? -unit : unit, 0, 0);
    }
    // Only where in a pixel the layer lies matters, so a layer moved by whole pixels keeps its picture.
    uint64_t signature = LBMixR(scan.hash, CGRectMake(m.a, m.b, m.c, m.d));
    signature = LBMixR(signature, CGRectMake(round((m.tx - floor(m.tx)) * 64), round((m.ty - floor(m.ty)) * 64), flipped, 0));
    BOOL placing = !entry->placed || !LBAnimates(layer);
    if (signature == entry->signature && !scan.animating && entry->image != NULL && placing) {
        // (the rectangle is in the layer's coordinates and moves with it)
        if (entry->placed) entry->position = LBCorner(layer, entry->rect);
        return;
    }
    if (!visible && !CGRectIsNull(area) && !CGRectIsEmpty(area)) { // outside the window: nothing to make until it comes in
        if (entry->image != NULL) LBSetImage(entry, NULL);
        entry->signature = 0;
        return;
    }
    struct timespec t0, t1;
    if (sTrace) clock_gettime(CLOCK_MONOTONIC, &t0);

    CGRect pixels = CGRectIsNull(area) ? CGRectZero : CGRectIntegral(CGRectApplyAffineTransform(area, m));
    LBKeep(entry, &scan);
    entry->placed = NO;
    if (CGRectIsEmpty(pixels) || pixels.size.width * pixels.size.height > kMaxPixels) {
        BOOL nothing = CGRectIsEmpty(pixels);
        // Nothing of the layer lies under the mask: one clear pixel.
        CGContextRef clear = nothing ? LBBitmap(1, 1) : NULL;
        LBSetImage(entry, clear != NULL ? CGBitmapContextCreateImage(clear) : NULL);
        if (clear != NULL) CGContextRelease(clear);
        entry->rect = CGRectMake(0, 0, 1, 1);
        entry->scale = 1;
        entry->signature = scan.animating ? 0 : signature;
        if (sTrace) fprintf(stderr, "LB_MASK %s (mask %s): %s %.0fx%.0f\n", object_getClassName(layer), object_getClassName(mask),
                            nothing ? "empty" : "too large", pixels.size.width, pixels.size.height);
        return;
    }
    size_t width = (size_t) pixels.size.width, height = (size_t) pixels.size.height;
    CGContextRef content = LBBitmap(width, height), alpha = LBBitmap(width, height);
    CGImageRef image = NULL;
    @try {
        if (content != NULL && alpha != NULL) {
            CGAffineTransform local = CGAffineTransformConcat(m, CGAffineTransformMakeTranslation(-pixels.origin.x, -pixels.origin.y));
            BOOL own = LBFlag(layer, "isGeometryFlipped");
            // The layer itself is drawn opaque and at rest: its opacity, its place and their animations apply to the
            // picture when the renderer places it.
            id still = sStill;
            sStill = layer;
            @try {
                LBDrawLayer(content, layer, CGAffineTransformConcat(CGAffineTransformInvert(LBPlacement(layer)), local), 1, flipped != own);
            } @finally { sStill = still; }
            // A mask has no superlayer, so what it draws itself is drawn for coordinates that run up, wherever its layer
            // is; a picture it is given stays upright on screen.
            BOOL picture = LBObj(mask, "contents") != nil && !LBKind(mask, "CAShapeLayer") && !LBKind(mask, "CAGradientLayer") &&
                           !LBKind(mask, "CATextLayer") && !LBDelegateDraws(mask);
            if (LBDrawsShape(mask)) {
                CGRect shape = LBRectOf(mask, "bounds");
                CGContextSaveGState(alpha);
                CGContextConcatCTM(alpha, CGAffineTransformConcat(CGAffineTransformConcat(CGAffineTransformMakeTranslation(-shape.origin.x, -shape.origin.y),
                                                                                          maskPlace), local));
                CGContextSetAlpha(alpha, MSG(float)(mask, SELN("opacity")));
                MSG(void, CGContextRef)(mask, SELN("drawInContext:"), alpha);
                CGContextRestoreGState(alpha);
            } else
                LBDrawLayer(alpha, mask, CGAffineTransformConcat(inside, local), 1, picture && flipped);
            unsigned char *c = CGBitmapContextGetData(content);
            const unsigned char *a = CGBitmapContextGetData(alpha);
            size_t cs = CGBitmapContextGetBytesPerRow(content), as = CGBitmapContextGetBytesPerRow(alpha);
            if (c != NULL && a != NULL) {
                for (size_t y = 0; y < height; y++) {
                    unsigned char *cp = c + y * cs;
                    const unsigned char *ap = a + y * as;
                    for (size_t x = 0; x < width; x++, cp += 4, ap += 4) {
                        unsigned k = ap[3];
                        if (k == 255) continue;
                        if (k == 0) { memset(cp, 0, 4); continue; }
                        for (int i = 0; i < 4; i++) { unsigned v = cp[i] * k + 128; cp[i] = (unsigned char) ((v + (v >> 8)) >> 8); }
                    }
                }
                image = CGBitmapContextCreateImage(content);
            }
        }
    } @finally {
        if (content != NULL) CGContextRelease(content);
        if (alpha != NULL) CGContextRelease(alpha);
    }
    LBSetImage(entry, image);
    entry->signature = scan.animating ? 0 : signature; // (after an animation the final state is drawn once more)
    entry->rect = CGRectApplyAffineTransform(pixels, CGAffineTransformInvert(m));
    entry->scale = entry->rect.size.width > 0 ? width / entry->rect.size.width : 1;
    // The renderer draws a layer's contents only where its bounds are on screen and takes them for all it changes.
    CGRect box = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    if (!CGRectContainsRect(CGRectInset(box, -1.5, -1.5), entry->rect) && !LBAnimates(layer)) {
        entry->placed = YES;
        entry->position = LBCorner(layer, entry->rect);
    }
    if (sTrace) {
        clock_gettime(CLOCK_MONOTONIC, &t1);
        fprintf(stderr, "LB_MASK %s (mask %s) %zux%zu %d layers%s%s %.2f ms\n", object_getClassName(layer), object_getClassName(mask), width,
                height, scan.layers, scan.animating ? " animating" : "", entry->placed ? " placed" : "",
                (t1.tv_sec - t0.tv_sec) * 1e3 + (t1.tv_nsec - t0.tv_nsec) / 1e6);
    }
}

// The entry whose picture stands for the layer now, or NULL when the layer answers with its own values.
static LBMasked *LBPicture(id layer) {
    if (sRenderer == nil || sOwn == layer) return NULL;
    LBMasked *entry = LBEntry(layer);
    if (entry == NULL || entry->busy) return NULL;
    if (entry->serial != sSerial) {
        id renderer = sRenderer, previous = sOwn;
        entry->serial = sSerial;
        entry->busy = 1;
        sOwn = layer;
        @try {
            id mask = LBObj(layer, "mask");
            if (mask == nil || LBMaskIsPlain(layer, mask) || LBMaskIsRoundClip(layer, mask)) {
                if (entry->image != NULL) LBSetImage(entry, NULL);
                entry->signature = 0;
            } else
                LBMake(entry, layer, mask);
        } @finally {
            entry->busy = 0;
            sOwn = previous;
            sRenderer = renderer;
        }
    }
    return entry->image != NULL ? entry : NULL;
}

static const char kPrefix[] = "LBMasked_";
static Class LBMaskedClass(Class cls) {
    while (cls != Nil && strncmp(class_getName(cls), kPrefix, sizeof(kPrefix) - 1) != 0) cls = class_getSuperclass(cls);
    return cls;
}
static IMP LBOwnImp(id self, SEL cmd) { return class_getMethodImplementation(class_getSuperclass(LBMaskedClass(object_getClass(self))), cmd); }

static id LBGetContents(id self, SEL cmd) {
    LBMasked *e = LBPicture(self);
    return e ? (id) e->image : ((id (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static id LBGetRendered(id self, SEL cmd, CGRect *rect) {
    LBMasked *e = LBPicture(self);
    if (e == NULL) return ((id (*)(id, SEL, CGRect *)) LBOwnImp(self, cmd))(self, cmd, rect);
    if (rect != NULL) *rect = e->placed ? CGRectMake(0, 0, e->rect.size.width, e->rect.size.height) : e->rect;
    return (id) e->image;
}
static uintptr_t LBGetVersion(id self, SEL cmd) {
    LBMasked *e = LBPicture(self);
    return e ? e->version : ((uintptr_t (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static id LBGetNone(id self, SEL cmd) { // backgroundColor, borderColor, sublayers
    return LBPicture(self) ? nil : ((id (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static signed char LBGetNo(id self, SEL cmd) { // masksToBounds
    return LBPicture(self) ? 0 : ((signed char (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static CGFloat LBGetScale(id self, SEL cmd) {
    LBMasked *e = LBPicture(self);
    return e ? e->scale : ((CGFloat (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static CGRect LBGetPart(id self, SEL cmd) {
    return LBPicture(self) ? CGRectMake(0, 0, 1, 1) : ((CGRect (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static id LBGetGravity(id self, SEL cmd) {
    static id *resize;
    if (resize == NULL) resize = (id *) dlsym(RTLD_DEFAULT, "kCAGravityResize");
    return LBPicture(self) && resize ? *resize : ((id (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static CGRect LBGetBounds(id self, SEL cmd) {
    LBMasked *e = LBPicture(self);
    return e && e->placed ? CGRectMake(0, 0, e->rect.size.width, e->rect.size.height) : ((CGRect (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static CGPoint LBGetPosition(id self, SEL cmd) {
    LBMasked *e = LBPicture(self);
    return e && e->placed ? e->position : ((CGPoint (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static CGPoint LBGetAnchor(id self, SEL cmd) {
    LBMasked *e = LBPicture(self);
    return e && e->placed ? CGPointZero : ((CGPoint (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
}
static CGRect LBTakeDirty(id self, SEL cmd) { // a new picture is new everywhere
    CGRect own = ((CGRect (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
    return LBPicture(self) ? CGRectInfinite : own;
}
static float LBGetOpacity(id self, SEL cmd) { return sStill == self ? 1 : ((float (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd); }
static signed char LBGetAnimating(id self, SEL cmd) { return sStill == self ? 0 : ((signed char (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd); }
static id LBGetAnimation(id self, SEL cmd, id key) { return sStill == self ? nil : ((id (*)(id, SEL, id)) LBOwnImp(self, cmd))(self, cmd, key); }
static Class LBGetClass(id self, SEL cmd) {
    Class made = LBMaskedClass(object_getClass(self)), answer = ((Class (*)(id, SEL)) LBOwnImp(self, cmd))(self, cmd);
    return answer == made || answer == object_getClass(self) ? class_getSuperclass(made) : answer;
}
static void LBForget(LBMasked *entry) { // from the layer's deallocation
    pthread_mutex_lock(&sLock);
    for (LBMasked **p = &sMasked; *p != NULL; p = &(*p)->next)
        if (*p == entry) { *p = entry->next; sMaskedCount--; break; }
    pthread_mutex_unlock(&sLock);
    if (entry->image != NULL) CGImageRelease(entry->image);
    LBKeep(entry, NULL);
    free(entry);
}

static Class LBSubclass(Class cls) {
    char name[256];
    snprintf(name, sizeof(name), "%s%s", kPrefix, class_getName(cls));
    Class made = objc_getClass(name);
    if (made != Nil) return class_getSuperclass(made) == cls ? made : Nil;
    made = objc_allocateClassPair(cls, name, 0);
    if (made == Nil) return Nil;
    static const struct { const char *name; IMP imp; } methods[] = {
        {"contents", (IMP) LBGetContents}, {"_contentsForRendering:", (IMP) LBGetRendered}, {"_lbContentsVersion", (IMP) LBGetVersion},
        {"backgroundColor", (IMP) LBGetNone}, {"borderColor", (IMP) LBGetNone}, {"sublayers", (IMP) LBGetNone},
        {"masksToBounds", (IMP) LBGetNo}, {"contentsScale", (IMP) LBGetScale}, {"contentsRect", (IMP) LBGetPart},
        {"contentsGravity", (IMP) LBGetGravity}, {"class", (IMP) LBGetClass}, {"bounds", (IMP) LBGetBounds}, {"position", (IMP) LBGetPosition},
        {"anchorPoint", (IMP) LBGetAnchor}, {"_lbTakeContentsDirtyRect", (IMP) LBTakeDirty}, {"opacity", (IMP) LBGetOpacity},
        {"_lbHasAnimations", (IMP) LBGetAnimating}, {"animationForKey:", (IMP) LBGetAnimation}};
    for (size_t i = 0; i < sizeof(methods) / sizeof(methods[0]); i++) {
        Method own = class_getInstanceMethod(cls, sel_registerName(methods[i].name));
        if (own != NULL) class_addMethod(made, sel_registerName(methods[i].name), methods[i].imp, method_getTypeEncoding(own));
    }
    objc_registerClassPair(made);
    return made;
}

static IMP sSetMask;
static void LBSetMask(id self, SEL cmd, id mask) {
    ((void (*)(id, SEL, id)) sSetMask)(self, cmd, mask);
    // (an entry without a mask answers with the layer's own values; a transform layer draws nothing of its own)
    if (LBObj(self, "mask") == nil || LBKind(self, "CATransformLayer")) return;
    LBMaskHolder *holder = nil;
    pthread_mutex_lock(&sLock);
    if (LBMaskedClass(object_getClass(self)) == Nil) {
        Class made = LBSubclass(object_getClass(self));
        LBMasked *entry = made != Nil && LBEntry(self) == NULL ? calloc(1, sizeof(*entry)) : NULL;
        if (entry != NULL) {
            holder = [[LBMaskHolder alloc] init];
            holder->entry = entry;
            entry->layer = self;
            entry->version = (uintptr_t) 1 << 62; // never a version of the layer's own contents
            entry->next = sMasked;
            sMasked = entry;
            sMaskedCount++;
            objc_setAssociatedObject(self, &kEntryKey, holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC); // (an atomic one is handed out retained and autoreleased: the entry stayed in the list until the pool was emptied, after its layer was gone)
        }
        if (made != Nil && LBEntry(self) != NULL) object_setClass(self, made);
    }
    pthread_mutex_unlock(&sLock);
    [holder release];
}

// The masked trees are laid out and displayed first: their sublayers are out of the renderer's sight while it reads.
static void LBPrepare(id renderer) {
    id root = LBObj(renderer, "layer");
    if (root == nil) return;
    MSG(void)(root, SELN("layoutIfNeeded"));
    // Any thread may own a masked layer (copies made for a presentation tree); one that is going away is left out.
    pthread_mutex_lock(&sLock);
    unsigned long n = 0;
    id *layers = sMaskedCount ? malloc(sMaskedCount * sizeof(id)) : NULL;
    if (layers != NULL)
        for (LBMasked *e = sMasked; e != NULL; e = e->next)
            if (LBFlag(e->layer, "_tryRetain")) layers[n++] = e->layer;
    pthread_mutex_unlock(&sLock);
    for (unsigned long i = 0; i < n; i++) {
        id top = layers[i];
        for (id up = top; up != nil && !LBFlag(up, "isHidden"); up = LBObj(up, "superlayer")) top = up;
        if (top == root) {
            id mask = LBObj(layers[i], "mask");
            if (mask != nil) MSG(void)(mask, SELN("layoutIfNeeded"));
            LBDisplayTree(layers[i], 0);
        }
        MSG(void)(layers[i], SELN("release"));
    }
    free(layers);
}

// While the renderer reads, everything is laid out already, and what still displays itself (a program's drawing) sees
// the layers as they are.
static IMP sLayout, sDisplay;
static void LBLayoutIfNeeded(id self, SEL cmd) {
    if (sRenderer == nil) ((void (*)(id, SEL)) sLayout)(self, cmd);
}
static void LBDisplayIfNeeded(id self, SEL cmd) {
    if (sRenderer == nil || !LBFlag(self, "needsDisplay")) { ((void (*)(id, SEL)) sDisplay)(self, cmd); return; }
    id renderer = sRenderer;
    sRenderer = nil;
    @try { ((void (*)(id, SEL)) sDisplay)(self, cmd); }
    @finally { sRenderer = renderer; }
}

typedef signed char (*LBDamageImp)(id, SEL, void *, CGFloat, CGSize, signed char);
typedef void (*LBQuadsImp)(id, SEL, id, CGFloat, CGSize);
static LBDamageImp sDamage;
static LBQuadsImp sQuads;

extern void LBDumpTreeIfDue(void); // dump_tree.m
static signed char LBMeasureDamage(id self, SEL cmd, void *result, CGFloat scale, CGSize size, signed char full) {
    LBDumpTreeIfDue();
    if (sMasked == NULL || !pthread_main_np()) return sDamage(self, cmd, result, scale, size, full);
    LBPrepare(self);
    id previous = sRenderer;
    CGFloat previousScale = sScale;
    sRenderer = self; sScale = scale; sTarget = size; sSerial++;
    @try { return sDamage(self, cmd, result, scale, size, full); }
    @finally { sRenderer = previous; sScale = previousScale; }
}
static void LBCollectQuads(id self, SEL cmd, id quads, CGFloat scale, CGSize size) {
    if (sMasked == NULL || !pthread_main_np()) { sQuads(self, cmd, quads, scale, size); return; }
    id previous = sRenderer;
    CGFloat previousScale = sScale;
    sRenderer = self; sScale = scale; sTarget = size;
    @try { sQuads(self, cmd, quads, scale, size); }
    @finally { sRenderer = previous; sScale = previousScale; }
}

// ---- the shadow of a layer: what it covers with all in it (shadows.inc), and the shadow in a picture drawn by the software path
static __thread id sShadeOf;       // the layer whose shape is being drawn: without its own shadow
__attribute__((visibility("hidden"))) uint64_t LBTreeState(id layer) {
    static uint64_t moving;
    LBScan scan;
    memset(&scan, 0, sizeof scan);
    scan.hash = 11;
    LBScanTree(layer, &scan, YES, 0);
    if (scan.unsupported) return 0;
    if (scan.animating) scan.hash = LBMix(scan.hash, ++moving);
    scan.hash = LBMix(scan.hash, LBFlag(layer, "contentsAreFlipped"));
    return scan.hash ? scan.hash : 1;
}
__attribute__((visibility("hidden"))) CGRect LBTreeExtent(id layer) { return LBExtent(layer, 0); }
// `local` (in the layer's coordinates) in a bitmap of this size, its first row the top on screen, with an empty margin.
__attribute__((visibility("hidden"))) CGContextRef LBTreePicture(id layer, double unit, CGRect local, long wide, long high, long margin) {
    static id own;
    BOOL flipped = LBFlag(layer, "contentsAreFlipped");
    CGContextRef c = LBBitmap(wide, high);
    if (c == NULL) return NULL;
    id renderer = sRenderer;
    if (renderer == nil) { // (only set while there are masks)
        if (own == nil) own = MSG(id)(MSG(id)((id) objc_getClass("CARenderer"), SELN("alloc")), SELN("init"));
        sRenderer = own; sScale = unit; sTarget = CGSizeMake(1e6, 1e6);
    }
    // the first row is at y = high: there lies the top, which is the least y of a layer whose coordinates run down
    CGAffineTransform m = CGAffineTransformMake(unit, 0, 0, flipped ? -unit : unit, margin - local.origin.x * unit,
                                                flipped ? high - margin + local.origin.y * unit : high - margin - CGRectGetMaxY(local) * unit);
    id still = sStill, shade = sShadeOf;
    sStill = sShadeOf = layer;
    @try { LBDrawLayer(c, layer, CGAffineTransformConcat(CGAffineTransformInvert(LBPlacement(layer)), m), 1, flipped != LBFlag(layer, "isGeometryFlipped")); }
    @finally { sStill = still; sShadeOf = shade; sRenderer = renderer; }
    return c;
}
typedef void (*LBSoftImp)(id, SEL, id, double, CGFloat, signed char, CGContextRef, int);
static LBSoftImp sSoft;
static void LBSoftRender(id self, SEL cmd, id layer, double time, CGFloat opacity, signed char flipped, CGContextRef context, int depth) {
    float shadow = layer != sShadeOf ? MSG(float)(layer, SELN("shadowOpacity")) : 0;
    CGColorRef color = shadow > 0 ? (CGColorRef) LBObj(layer, "shadowColor") : NULL;
    if (color == NULL || !(CGColorGetAlpha(color) > 0) || LBFlag(layer, "masksToBounds") || LBFlag(layer, "isHidden") || LBObj(layer, "mask") != nil || getenv("LB_NO_LAYER_SHADOWS")) {
        sSoft(self, cmd, layer, time, opacity, flipped, context, depth);
        return;
    }
    CGAffineTransform at = CGAffineTransformConcat(LBPlacement(layer), CGContextGetCTM(context));
    CGSize offset = MSG(CGSize)(layer, SELN("shadowOffset"));
    double unit = sqrt(fabs(at.a * at.d - at.b * at.c)), blur = 2 * LBNum(layer, "shadowRadius") * unit;
    CGSize away = CGSizeMake(at.a * offset.width + at.c * offset.height, at.b * offset.width + at.d * offset.height);
    CGColorRef shown = CGColorCreateCopyWithAlpha(color, CGColorGetAlpha(color) * fmin(1, shadow));
    CGPathRef path = (CGPathRef) LBObj(layer, "shadowPath");
    CGContextSaveGState(context);
    if (path != NULL) { // (the shape is drawn far outside, only its shadow lies in the picture)
        const CGFloat far = 30000;
        CGRect bounds = LBRectOf(layer, "bounds");
        CGContextConcatCTM(context, LBPlacement(layer));
        CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
        CGAffineTransform back = CGAffineTransformInvert(CGContextGetCTM(context));
        CGContextTranslateCTM(context, back.a * -far, back.b * -far);
        CGContextSetShadowWithColor(context, CGSizeMake(away.width + far, away.height), blur, shown);
        CGContextSetAlpha(context, opacity * MSG(float)(layer, SELN("opacity")));
        CGContextSetRGBFillColor(context, 0, 0, 0, 1);
        CGContextAddPath(context, path);
        CGContextFillPath(context);
        CGContextRestoreGState(context);
        sSoft(self, cmd, layer, time, opacity, flipped, context, depth);
    } else {
        CGContextSetShadowWithColor(context, away, blur, shown);
        CGContextBeginTransparencyLayer(context, NULL);
        sSoft(self, cmd, layer, time, opacity, flipped, context, depth);
        CGContextEndTransparencyLayer(context);
        CGContextRestoreGState(context);
    }
    CGColorRelease(shown);
}

// -[CALayer renderInContext:], which QuartzCore here did not have: the layer and its sublayers as they are shown now, in the
// layer's own coordinates. Logic's kits make their drag pictures and textures with it.
static void LBPrepareTree(id layer, int depth) {
    MSG(void)(layer, SELN("displayIfNeeded"));
    id sublayers = depth < 128 ? MSG(id)(MSG(id)(layer, SELN("sublayers")), SELN("copy")) : nil;
    for (unsigned long i = 0, n = LBCount(sublayers); i < n; i++) LBPrepareTree(MSG(id, unsigned long)(sublayers, SELN("objectAtIndex:"), i), depth + 1);
    MSG(void)(sublayers, SELN("release"));
}
static void LBRenderInContext(id layer, SEL cmd, CGContextRef context) {
    id keys = MSG(id)(layer, SELN("animationKeys")), shown = LBCount(keys) ? MSG(id)(layer, SELN("presentationLayer")) : nil;
    CGAffineTransform place = LBPlacement(shown ? shown : layer), device = context ? CGContextGetCTM(context) : CGAffineTransformIdentity;
    if (context == NULL || !(fabs(place.a * place.d - place.b * place.c) > 1e-9)) return;
    MSG(void)(layer, SELN("layoutIfNeeded"));
    LBPrepareTree(layer, 0);
    CGRect bounds = LBRectOf(shown ? shown : layer, "bounds");
    id previous = sRenderer, still = sStill, own = nil;
    CGFloat previousScale = sScale, factor = sqrt(fabs(device.a * device.d - device.b * device.c));
    CGSize previousTarget = sTarget;
    sScale = factor > 0 ? factor : 1; sTarget = CGSizeMake(1e6, 1e6); sSerial++; // (its masks are made for this drawing)
    if (previous == nil) sRenderer = own = MSG(id)(MSG(id)((id) objc_getClass("CARenderer"), SELN("alloc")), SELN("init"));
    sStill = layer;
    @try {
        LBDrawLayer(context, layer, CGAffineTransformConcat(CGAffineTransformInvert(place), CGAffineTransformMakeTranslation(bounds.origin.x, bounds.origin.y)), 1,
                    LBFlag(layer, "contentsAreFlipped") != LBFlag(layer, "isGeometryFlipped"));
    } @finally { sStill = still; sRenderer = previous; sScale = previousScale; sTarget = previousTarget; sSerial++; MSG(void)(own, SELN("release")); }
}

__attribute__((constructor)) static void LBInstallLayerMasks(void) {
    if (getenv("LB_NO_LAYER_MASKS") != NULL) return;
    sTrace = getenv("LB_TRACE_LAYER_MASKS") != NULL;
    Class layer = objc_getClass("CALayer"), renderer = objc_getClass("CARenderer");
    Method setMask = layer ? class_getInstanceMethod(layer, SELN("setMask:")) : NULL;
    Method damage = renderer ? class_getInstanceMethod(renderer, SELN("_softDamage:scale:size:full:")) : NULL;
    Method quads = renderer ? class_getInstanceMethod(renderer, SELN("_lbGpuQuads:scale:size:")) : NULL;
    Method draw = renderer ? class_getInstanceMethod(renderer, SELN("_softRenderLayer:currentTime:parentOpacity:parentFlipped:context:depth:")) : NULL;
    if (setMask == NULL || damage == NULL || quads == NULL || draw == NULL || !class_getInstanceMethod(layer, SELN("_contentsForRendering:")) ||
        !class_getInstanceMethod(renderer, SELN("layer"))) {
        fprintf(stderr, "LB_MASK unsupported QuartzCore, layer masks stay limited to rounded rectangles\n");
        return;
    }
    if (!class_getInstanceMethod(layer, SELN("renderInContext:"))) class_addMethod(layer, SELN("renderInContext:"), (IMP) LBRenderInContext, "v24@0:8^{CGContext=}16");
    if (sTrace) fprintf(stderr, "LB_MASK types damage %s quads %s draw %s\n", method_getTypeEncoding(damage), method_getTypeEncoding(quads),
                        method_getTypeEncoding(draw));
    sDamage = (LBDamageImp) method_setImplementation(damage, (IMP) LBMeasureDamage);
    sQuads = (LBQuadsImp) method_setImplementation(quads, (IMP) LBCollectQuads);
    sSetMask = method_setImplementation(setMask, (IMP) LBSetMask);
    sSoft = (LBSoftImp) method_setImplementation(draw, (IMP) LBSoftRender);
    Method layout = class_getInstanceMethod(layer, SELN("layoutIfNeeded")), display = class_getInstanceMethod(layer, SELN("displayIfNeeded"));
    if (layout != NULL) sLayout = method_setImplementation(layout, (IMP) LBLayoutIfNeeded);
    if (display != NULL) sDisplay = method_setImplementation(display, (IMP) LBDisplayIfNeeded);
}
