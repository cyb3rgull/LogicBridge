// LogicBridge: what CAGradientLayer and CAShapeLayer drew incompletely.
//
// CAGradientLayer: the gradient fills the layer's background area, rounded by cornerRadius (CAGradientLayer reference: "a
// color gradient over its background color, filling the shape of the layer (including rounded corners)"); QuartzCore here
// filled the whole rectangle (a pale square behind the round knobs of Logic's plug-ins). The radial type
// (kCAGradientLayerRadial: centred on startPoint, endPoint the corner of the ellipse's extent) drew nothing.
// CAShapeLayer: strokeStart and strokeEnd trim the stroked path; here a partial range stroked all of it.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define SELN(name) sel_registerName(name)
static id LBObj(id o, const char *s) { return MSG(id)(o, SELN(s)); }
static CGFloat LBNum(id o, const char *s) { return MSG(CGFloat)(o, SELN(s)); }
static CGRect LBBounds(id o) { return ((CGRect (*)(id, SEL)) objc_msgSend_stret)(o, SELN("bounds")); }
static unsigned long LBCount(id a) { return a ? MSG(unsigned long)(a, SELN("count")) : 0; }
static id LBAt(id a, unsigned long i) { return MSG(id, unsigned long)(a, SELN("objectAtIndex:"), i); }
static BOOL LBIs(id s, const char *text) {
    if (s == nil) return NO;
    const char *c = MSG(const char *)(s, SELN("UTF8String"));
    return c != NULL && strcmp(c, text) == 0;
}

static IMP sGradientDraw, sShapeDraw, sSetRadius, sLayerDraw;

static void LBClipRound(CGContextRef context, CGRect r, CGFloat radius) {
    radius = fmin(radius, fmin(r.size.width, r.size.height) / 2);
    if (!(radius > 0)) return;
    CGFloat x0 = CGRectGetMinX(r), x1 = CGRectGetMaxX(r), y0 = CGRectGetMinY(r), y1 = CGRectGetMaxY(r);
    CGContextBeginPath(context);
    CGContextMoveToPoint(context, x0 + radius, y0);
    CGContextAddArcToPoint(context, x1, y0, x1, y1, radius);
    CGContextAddArcToPoint(context, x1, y1, x0, y1, radius);
    CGContextAddArcToPoint(context, x0, y1, x0, y0, radius);
    CGContextAddArcToPoint(context, x0, y0, x1, y0, radius);
    CGContextClosePath(context);
    CGContextClip(context);
}

static void LBDrawRadial(id self, CGContextRef context, CGRect bounds) {
    id colors = LBObj(self, "colors"), stops = LBObj(self, "locations");
    unsigned long n = LBCount(colors);
    if (n == 0 || n > 64) return;
    CGFloat locations[64];
    for (unsigned long i = 0; i < n; i++)
        locations[i] = LBCount(stops) == n ? MSG(double)(LBAt(stops, i), SELN("doubleValue")) : n == 1 ? 0 : (CGFloat) i / (n - 1);
    CGPoint start = MSG(CGPoint)(self, SELN("startPoint")), end = MSG(CGPoint)(self, SELN("endPoint"));
    CGFloat rx = fabs(end.x - start.x) * bounds.size.width, ry = fabs(end.y - start.y) * bounds.size.height;
    if (!(rx > 0) || !(ry > 0)) return;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGGradientRef gradient = CGGradientCreateWithColors(space, (CFArrayRef) colors, locations);
    CGColorSpaceRelease(space);
    if (gradient == NULL) return;
    CGContextSaveGState(context);
    CGContextClipToRect(context, bounds);
    CGContextTranslateCTM(context, bounds.origin.x + start.x * bounds.size.width, bounds.origin.y + start.y * bounds.size.height);
    CGContextScaleCTM(context, rx, ry);
    CGContextDrawRadialGradient(context, gradient, CGPointZero, 0, CGPointZero, 1, kCGGradientDrawsAfterEndLocation);
    CGContextRestoreGState(context);
    CGGradientRelease(gradient);
}

static void LBGradientDraw(id self, SEL cmd, CGContextRef context) {
    CGRect bounds = LBBounds(self);
    CGFloat radius = MSG(unsigned long)(self, SELN("maskedCorners")) != 0 ? LBNum(self, "cornerRadius") : 0;
    CGContextSaveGState(context);
    LBClipRound(context, bounds, radius);
    if (LBIs(LBObj(self, "type"), "radial")) LBDrawRadial(self, context, bounds);
    else ((void (*)(id, SEL, CGContextRef)) sGradientDraw)(self, cmd, context);
    CGContextRestoreGState(context);
}
static void LBGradientSetRadius(id self, SEL cmd, CGFloat radius) {
    BOOL changed = LBNum(self, "cornerRadius") != radius;
    ((void (*)(id, SEL, CGFloat)) sSetRadius)(self, cmd, radius);
    if (changed) MSG(void)(self, SELN("setNeedsDisplay"));
}

// ---- stroke range ----
typedef struct { CGPoint *points; unsigned char *starts; size_t count, room; CGPoint first, last; double length; } LBFlat;
static void LBFlatAdd(LBFlat *f, CGPoint p, int start) {
    if (f->count == f->room) {
        f->room = f->room ? f->room * 2 : 128;
        f->points = realloc(f->points, f->room * sizeof(CGPoint));
        f->starts = realloc(f->starts, f->room);
    }
    if (!start) f->length += hypot(p.x - f->last.x, p.y - f->last.y);
    else f->first = p;
    f->points[f->count] = p; f->starts[f->count++] = (unsigned char) start; f->last = p;
}
static void LBFlatten(void *info, const CGPathElement *e) {
    LBFlat *f = info;
    const CGPoint *p = e->points;
    CGPoint a = f->last;
    switch (e->type) {
    case kCGPathElementMoveToPoint: LBFlatAdd(f, p[0], 1); break;
    case kCGPathElementAddLineToPoint: LBFlatAdd(f, p[0], 0); break;
    case kCGPathElementAddQuadCurveToPoint:
        for (int i = 1; i <= 24; i++) {
            double t = i / 24.0, u = 1 - t;
            LBFlatAdd(f, CGPointMake(u * u * a.x + 2 * u * t * p[0].x + t * t * p[1].x, u * u * a.y + 2 * u * t * p[0].y + t * t * p[1].y), 0);
        }
        break;
    case kCGPathElementAddCurveToPoint:
        for (int i = 1; i <= 32; i++) {
            double t = i / 32.0, u = 1 - t, b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t;
            LBFlatAdd(f, CGPointMake(b0 * a.x + b1 * p[0].x + b2 * p[1].x + b3 * p[2].x, b0 * a.y + b1 * p[0].y + b2 * p[1].y + b3 * p[2].y), 0);
        }
        break;
    case kCGPathElementCloseSubpath: LBFlatAdd(f, f->first, 0); break;
    }
}
static void LBShapeDraw(id self, SEL cmd, CGContextRef context) {
    CGFloat from = LBNum(self, "strokeStart"), to = LBNum(self, "strokeEnd"), width = LBNum(self, "lineWidth");
    CGPathRef path = (CGPathRef) LBObj(self, "path");
    CGColorRef stroke = (CGColorRef) LBObj(self, "strokeColor"), fill = (CGColorRef) LBObj(self, "fillColor");
    if (!(from > 0 || to < 1) || !(to > from) || path == NULL || stroke == NULL || !(width > 0)) {
        ((void (*)(id, SEL, CGContextRef)) sShapeDraw)(self, cmd, context);
        return;
    }
    ((void (*)(id, SEL, CGContextRef)) sLayerDraw)(self, cmd, context);
    CGContextSaveGState(context);
    if (fill != NULL) {
        CGContextAddPath(context, path);
        CGContextSetFillColorWithColor(context, fill);
        if (LBIs(LBObj(self, "fillRule"), "even-odd")) CGContextEOFillPath(context); else CGContextFillPath(context);
    }
    LBFlat f = {0};
    CGPathApply(path, &f, LBFlatten);
    double begin = fmax(from, 0) * f.length, end = fmin(to, 1) * f.length, at = 0;
    CGContextBeginPath(context);
    BOOL open = NO;
    for (size_t i = 0; i < f.count; i++) {
        if (f.starts[i]) { open = NO; continue; }
        CGPoint a = f.points[i - 1], b = f.points[i];
        double d = hypot(b.x - a.x, b.y - a.y);
        if (d > 0 && at + d > begin && at < end) {
            double u = fmax(0, (begin - at) / d), v = fmin(1, (end - at) / d);
            if (!open) CGContextMoveToPoint(context, a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u);
            CGContextAddLineToPoint(context, a.x + (b.x - a.x) * v, a.y + (b.y - a.y) * v);
            open = YES;
        }
        at += d;
    }
    free(f.points); free(f.starts);
    id cap = LBObj(self, "lineCap"), join = LBObj(self, "lineJoin"), dash = LBObj(self, "lineDashPattern");
    CGContextSetStrokeColorWithColor(context, stroke);
    CGContextSetLineWidth(context, width);
    CGContextSetMiterLimit(context, LBNum(self, "miterLimit"));
    CGContextSetLineCap(context, LBIs(cap, "round") ? kCGLineCapRound : LBIs(cap, "square") ? kCGLineCapSquare : kCGLineCapButt);
    CGContextSetLineJoin(context, LBIs(join, "miter") ? kCGLineJoinMiter : LBIs(join, "bevel") ? kCGLineJoinBevel : kCGLineJoinRound);
    unsigned long n = LBCount(dash);
    if (n > 0 && n <= 16) {
        CGFloat lengths[16];
        for (unsigned long i = 0; i < n; i++) lengths[i] = MSG(double)(LBAt(dash, i), SELN("doubleValue"));
        CGContextSetLineDash(context, LBNum(self, "lineDashPhase"), lengths, n);
    }
    CGContextStrokePath(context);
    CGContextRestoreGState(context);
}

__attribute__((constructor)) static void LBInstallShapes(void) {
    Class layer = objc_getClass("CALayer"), gradient = objc_getClass("CAGradientLayer"), shape = objc_getClass("CAShapeLayer");
    SEL draw = SELN("drawInContext:"), radius = SELN("setCornerRadius:");
    Method base = layer ? class_getInstanceMethod(layer, draw) : NULL, setRadius = layer ? class_getInstanceMethod(layer, radius) : NULL;
    if (base == NULL || setRadius == NULL) return;
    sLayerDraw = method_getImplementation(base);
    Method own = gradient ? class_getInstanceMethod(gradient, draw) : NULL;
    if (own != NULL && own != base) {
        sGradientDraw = method_setImplementation(own, (IMP) LBGradientDraw);
        sSetRadius = method_getImplementation(class_getInstanceMethod(gradient, radius));
        class_replaceMethod(gradient, radius, (IMP) LBGradientSetRadius, method_getTypeEncoding(setRadius));
    }
    own = shape ? class_getInstanceMethod(shape, draw) : NULL;
    if (own != NULL && own != base) sShapeDraw = method_setImplementation(own, (IMP) LBShapeDraw);
}
