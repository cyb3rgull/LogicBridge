// LogicBridge: what an animated layer shows right now.
//
// QuartzCore here asked a layer for "the animation under the key 'opacity'", ran it once from its first to its last value and knew five
// properties. Core Animation finds an animation by its key path (the key is only a name: Logic adds the pulse of a Live Loops cell as
// "pulseopacity", a growing check mark as "sizeInCheck", a turning wheel as "Rotation"), and it repeats, runs backwards, starts within
// its cycle and holds as CAMediaTiming says. So most of Logic's small movements were never seen: waiting cells and scenes did not pulse,
// nothing grew, turned or changed its colour.
// Here all animations of a layer are applied in their order to a value given by the caller (the layer's own): groups, basic, spring and
// keyframe animations, whole properties and parts of them (transform.scale, position.x). Used for the picture (fast_render.m) and for
// presentation layers (presentation.m).
#import <Foundation/Foundation.h>
#import <QuartzCore/CALayer.h>
#import <QuartzCore/CAAnimation.h>
#import <QuartzCore/CAAnimationGroup.h>
#import <QuartzCore/CAMediaTimingFunction.h>
#import <QuartzCore/CASpringAnimation.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "animation_values.h"

@interface CASpringAnimation (LBValues)
- (CGFloat)_springProgressAtTime:(CFTimeInterval)time;
@end
@interface CAMediaTimingFunction (LBValues)
- (float)_solveForInput:(float)input;
@end

typedef struct {
    const char *key;       // the property asked for
    int kind;              // LBNumber … LBTransform, 0: an object
    double *v;             // its numbers
    id object;             // … or the object (a colour, a picture, a path)
    BOOL color, touched;
} LBWanted;

// Where an animation is: seconds within one run of its duration. NO: it does not act now.
static BOOL placeInTime(CAAnimation *a, double parent, BOOL inGroup, double *at, double *length) {
    const double begin = a.beginTime, duration = a.duration;
    *length = duration;
    double elapsed = (!inGroup && begin <= 0) ? 0 : (parent - begin) * a.speed; // (the first frame sets beginTime; it has not begun before)
    NSString *fill = a.fillMode;
    if (elapsed < 0) {
        if (elapsed > -0.05 && !inGroup) elapsed = 0; // (drawn by a view a moment before the frame that started it)
        else if ([fill isEqualToString:@"backwards"] || [fill isEqualToString:@"both"]) elapsed = 0;
        else return NO;
    }
    if (!(duration > 0)) { *at = 0; *length = 0; return YES; }
    const double cycle = a.autoreverses ? 2 * duration : duration, times = a.repeatCount;
    const double total = a.repeatDuration > 0 ? a.repeatDuration : cycle * (times > 0 ? times : 1);
    BOOL last = NO;
    if (elapsed >= total) {
        if (elapsed > total + 0.05 && ![fill isEqualToString:@"forwards"] && ![fill isEqualToString:@"both"]) return NO;
        elapsed = total; last = YES;
    }
    double in = fmod(elapsed + a.timeOffset, cycle);
    if (in < 0) in += cycle;
    if (last && in < 1e-9) in = cycle; // (the end of a run, not the beginning of the next)
    *at = in > duration ? 2 * duration - in : in;
    return YES;
}

// ---- values as numbers -------------------------------------------------------------------------------------------------------
static int numbersOf(id value, double *out) {
    if (value == nil) return 0;
    if ([value isKindOfClass:[NSNumber class]]) { out[0] = [value doubleValue]; return 1; }
    if (![value isKindOfClass:[NSValue class]]) return 0;
    const char *type = [value objCType];
    if (type == NULL || *type != '{') return 0;
    NSUInteger size = 0, align = 0;
    NSGetSizeAndAlignment(type, &size, &align);
    if (align != sizeof(double) || size % sizeof(double) || size > 16 * sizeof(double) || strpbrk(type, "^*@:") != NULL) return 0;
    [value getValue:out];
    return (int) (size / sizeof(double));
}
static double length3(const double *r) { return sqrt(r[0] * r[0] + r[1] * r[1] + r[2] * r[2]); }
static void stretch(double *row, double to, int axis) {
    const double now = length3(row);
    if (now > 1e-12) for (int i = 0; i < 3; i++) row[i] *= to / now;
    else { row[0] = row[1] = row[2] = 0; row[axis] = to; }
}
// A part of a property ("scale.x" of a transform) taken out, or put back.
static int part(const char *name, int kind, double *v, double *io, BOOL put) {
#define ONE(place) do { if (put) (place) = io[0]; else io[0] = (place); return 1; } while (0)
#define TWO(a, b) do { if (put) { (a) = io[0]; (b) = io[1]; } else { io[0] = (a); io[1] = (b); } return 2; } while (0)
    if (*name == 0) { memcpy(put ? v : io, put ? io : v, (size_t) kind * sizeof *v); return kind; }
    if (kind == LBPair) {
        if (!strcmp(name, "x") || !strcmp(name, "width")) ONE(v[0]);
        if (!strcmp(name, "y") || !strcmp(name, "height")) ONE(v[1]);
    } else if (kind == LBRectangle) {
        if (!strcmp(name, "origin")) TWO(v[0], v[1]);
        if (!strcmp(name, "size")) TWO(v[2], v[3]);
        if (!strcmp(name, "origin.x")) ONE(v[0]);
        if (!strcmp(name, "origin.y")) ONE(v[1]);
        if (!strcmp(name, "size.width")) ONE(v[2]);
        if (!strcmp(name, "size.height")) ONE(v[3]);
    } else if (kind == LBTransform) {
        if (!strcmp(name, "translation")) TWO(v[12], v[13]);
        if (!strcmp(name, "translation.x")) ONE(v[12]);
        if (!strcmp(name, "translation.y")) ONE(v[13]);
        if (!strcmp(name, "translation.z")) ONE(v[14]);
        for (int axis = 0; axis < 3; axis++) {
            char own[8] = "scale.x"; own[6] = (char) ('x' + axis);
            if (strcmp(name, own)) continue;
            if (put) stretch(v + 4 * axis, io[0], axis); else io[0] = length3(v + 4 * axis);
            return 1;
        }
        if (!strcmp(name, "scale")) {
            if (put) for (int axis = 0; axis < 3; axis++) stretch(v + 4 * axis, io[0], axis);
            else io[0] = (length3(v) + length3(v + 4) + length3(v + 8)) / 3;
            return 1;
        }
        if (!strcmp(name, "rotation") || !strcmp(name, "rotation.z")) {
            if (!put) { io[0] = atan2(v[1], v[0]); return 1; }
            const double x = length3(v), y = length3(v + 4), c = cos(io[0]), s = sin(io[0]);
            v[0] = x * c; v[1] = x * s; v[2] = 0; v[4] = -y * s; v[5] = y * c; v[6] = 0;
            return 1;
        }
        if (!strcmp(name, "rotation.y")) {
            if (!put) { io[0] = atan2(-v[2], v[0]); return 1; }
            const double x = length3(v); v[0] = x * cos(io[0]); v[1] = 0; v[2] = -x * sin(io[0]);
            return 1;
        }
        if (!strcmp(name, "rotation.x")) {
            if (!put) { io[0] = atan2(v[6], v[5]); return 1; }
            const double y = length3(v + 4); v[4] = 0; v[5] = y * cos(io[0]); v[6] = y * sin(io[0]);
            return 1;
        }
    }
    return 0;
#undef ONE
#undef TWO
}

// ---- colours -----------------------------------------------------------------------------------------------------------------
static BOOL isColor(id value) { return value != nil && CFGetTypeID((CFTypeRef) value) == CGColorGetTypeID(); }
static id mixedColor(id from, id to, double p) {
    CGColorRef a = (CGColorRef) from, b = (CGColorRef) to;
    if (!isColor(from) || !isColor(to)) return p < 1 ? from : to;
    const size_t n = CGColorGetNumberOfComponents(a);
    double x[4], y[4];
    CGColorRef pair[2] = {a, b};
    if (n == CGColorGetNumberOfComponents(b) && n <= 8 && CFEqual(CGColorGetColorSpace(a), CGColorGetColorSpace(b))) {
        CGFloat made[8];
        const CGFloat *p0 = CGColorGetComponents(a), *p1 = CGColorGetComponents(b);
        for (size_t i = 0; i < n; i++) made[i] = p0[i] + (p1[i] - p0[i]) * p;
        return [(id) CGColorCreate(CGColorGetColorSpace(a), made) autorelease];
    }
    for (int k = 0; k < 2; k++) { // grey and coloured ones
        const CGFloat *c = CGColorGetComponents(pair[k]);
        double *o = k ? y : x;
        switch (CGColorGetNumberOfComponents(pair[k])) {
            case 2: o[0] = o[1] = o[2] = c[0]; o[3] = c[1]; break;
            case 4: for (int i = 0; i < 4; i++) o[i] = c[i]; break;
            default: return p < 1 ? from : to;
        }
    }
    return [(id) CGColorCreateGenericRGB(x[0] + (y[0] - x[0]) * p, x[1] + (y[1] - x[1]) * p, x[2] + (y[2] - x[2]) * p, x[3] + (y[3] - x[3]) * p) autorelease];
}

// ---- progress ----------------------------------------------------------------------------------------------------------------
static double shaped(CAAnimation *a, NSString *key, double p) {
    CAMediaTimingFunction *function = a.timingFunction;
    if (function == nil && [a isKindOfClass:[CABasicAnimation class]] && ((CABasicAnimation *) a).toValue == nil && key != nil &&
        [((CABasicAnimation *) a).keyPath isEqualToString:key]) // (a change of the property animated by itself eases, an animation of the program's runs evenly)
        function = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionDefault];
    return function ? [function _solveForInput:(float) p] : p;
}
// Which two values of a keyframe animation it is between, and how far. (Key times and modes as in CARenderer.m's keyframeSpan.)
static BOOL keyframes(CAKeyframeAnimation *a, double p, id *from, id *to, double *between) {
    NSArray *values = a.values;
    const NSUInteger count = [values count];
    if (count == 0) return NO;
    const BOOL discrete = [a.calculationMode isEqualToString:kCAAnimationDiscrete];
    const NSUInteger knots = discrete ? count + 1 : count;
    if (count == 1) { *from = *to = [values objectAtIndex:0]; *between = 0; return YES; }
    double few[33], *times = knots <= 33 ? few : malloc(knots * sizeof *times);
    if (times == NULL) return NO;
    NSArray *given = a.keyTimes;
    NSUInteger used = MIN([given count], knots);
    BOOL good = used >= 2 && ![a.calculationMode isEqualToString:kCAAnimationPaced];
    double before = 0;
    for (NSUInteger i = 0; good && i < used; i++) {
        const double t = [[given objectAtIndex:i] doubleValue];
        if (!(t >= before && t <= 1)) good = NO;
        times[i] = before = t;
    }
    if (!good) { used = knots; for (NSUInteger i = 0; i < knots; i++) times[i] = (double) i / (knots - 1); }
    NSUInteger at = 0;
    while (at + 2 < used && times[at + 1] <= p) at++;
    if (discrete) { *from = *to = [values objectAtIndex:MIN(at, count - 1)]; *between = 0; }
    else if (p <= times[0]) { *from = *to = [values objectAtIndex:0]; *between = 0; }
    else if (p >= times[used - 1]) { *from = *to = [values objectAtIndex:used - 1]; *between = 0; }
    else {
        const double span = times[at + 1] - times[at];
        *between = span > 0 ? (p - times[at]) / span : 1;
        NSArray *functions = a.timingFunctions;
        if (at < [functions count]) *between = [[functions objectAtIndex:at] _solveForInput:(float) *between];
        *from = [values objectAtIndex:at]; *to = [values objectAtIndex:at + 1];
    }
    if (times != few) free(times);
    return YES;
}
// A point on the path of a keyframe animation, the curves in short straight pieces.
typedef struct { double at, want; CGPoint start, now, found; BOOL done; } LBWalk;
static void stepTo(LBWalk *w, CGPoint to) {
    const double d = hypot(to.x - w->now.x, to.y - w->now.y);
    if (!w->done && w->want >= 0 && w->at + d >= w->want) {
        const double p = d > 0 ? (w->want - w->at) / d : 0;
        w->found = CGPointMake(w->now.x + (to.x - w->now.x) * p, w->now.y + (to.y - w->now.y) * p); w->done = YES;
    }
    w->at += d; w->now = to;
}
static void walk(void *info, const CGPathElement *e) {
    LBWalk *w = info;
    const CGPoint *q = e->points, s = w->now;
    switch (e->type) {
        case kCGPathElementMoveToPoint: w->start = w->now = q[0]; if (!w->done) w->found = q[0]; break;
        case kCGPathElementAddLineToPoint: stepTo(w, q[0]); break;
        case kCGPathElementAddQuadCurveToPoint:
            for (int i = 1; i <= 24; i++) { const double t = i / 24., u = 1 - t; stepTo(w, CGPointMake(u * u * s.x + 2 * u * t * q[0].x + t * t * q[1].x, u * u * s.y + 2 * u * t * q[0].y + t * t * q[1].y)); }
            break;
        case kCGPathElementAddCurveToPoint:
            for (int i = 1; i <= 24; i++) {
                const double t = i / 24., u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t;
                stepTo(w, CGPointMake(a * s.x + b * q[0].x + c * q[1].x + d * q[2].x, a * s.y + b * q[0].y + c * q[1].y + d * q[2].y));
            }
            break;
        case kCGPathElementCloseSubpath: stepTo(w, w->start); break;
    }
}
static BOOL alongPath(CGPathRef path, double p, double *out) {
    if (path == NULL || CGPathIsEmpty(path)) return NO;
    LBWalk all = {.want = -1};
    CGPathApply(path, &all, walk);
    LBWalk w = {.want = all.at * MIN(MAX(p, 0), 1)};
    CGPathApply(path, &w, walk);
    if (!w.done) w.found = w.now;
    out[0] = w.found.x; out[1] = w.found.y;
    return YES;
}

static void apply(CAAnimation *a, NSString *key, double parent, BOOL inGroup, LBWanted *want) {
    double at, length;
    if ([a isKindOfClass:[CAAnimationGroup class]]) {
        if (!placeInTime(a, parent, inGroup, &at, &length)) return;
        if (length > 0 && a.timingFunction) at = [a.timingFunction _solveForInput:(float) (at / length)] * length;
        for (CAAnimation *each in ((CAAnimationGroup *) a).animations) apply(each, nil, at, YES, want);
        return;
    }
    if (![a isKindOfClass:[CAPropertyAnimation class]]) return;
    CAPropertyAnimation *animation = (CAPropertyAnimation *) a;
    const char *path = [animation.keyPath UTF8String];
    const size_t own = strlen(want->key);
    if (path == NULL || strncmp(path, want->key, own) || (path[own] != 0 && path[own] != '.')) return;
    const char *name = path[own] ? path + own + 1 : "";
    if (*name && want->kind == 0) return;
    if (!placeInTime(a, parent, inGroup, &at, &length)) return;
    double p = length > 0 ? at / length : 1;
    id from = nil, to = nil, by = nil;
    if ([a isKindOfClass:[CAKeyframeAnimation class]]) {
        CAKeyframeAnimation *frames = (CAKeyframeAnimation *) a;
        p = shaped(a, key, p);
        if (frames.path != NULL) {
            double place[2];
            if (want->kind == LBPair && *name == 0 && alongPath(frames.path, p, place)) { want->v[0] = place[0]; want->v[1] = place[1]; want->touched = YES; }
            return;
        }
        if (!keyframes(frames, p, &from, &to, &p)) return;
    } else if ([a isKindOfClass:[CABasicAnimation class]]) {
        CABasicAnimation *basic = (CABasicAnimation *) a;
        p = [a isKindOfClass:[CASpringAnimation class]] ? (length > 0 ? [(CASpringAnimation *) a _springProgressAtTime:at] : 1) : shaped(a, key, p);
        from = basic.fromValue; to = basic.toValue; by = basic.byValue;
    } else return;
    if (from == (id) kCFNull) from = nil;
    if (to == (id) kCFNull) to = nil;
    if (want->kind == 0) {
        id first = from ?: want->object, last = to ?: want->object;
        if (first == nil && last == nil) return;
        if (!want->color && from != nil && to == nil && [a isKindOfClass:[CABasicAnimation class]]) return; // (a new picture shows at once; it is not faded over)
        want->object = want->color ? (first && last ? mixedColor(first, last, p) : p < 1 ? first : last) : p < 0.5 ? first : last;
        want->touched = YES;
        return;
    }
    double now[16], f[16], t[16], b[16];
    const int n = part(name, want->kind, want->v, now, NO);
    if (n == 0) return;
    const int hasFrom = numbersOf(from, f), hasTo = numbersOf(to, t), hasBy = numbersOf(by, b);
    if ((hasFrom && hasFrom < n) || (hasTo && hasTo < n) || (hasBy && hasBy < n)) return; // (not a value of this property)
    const BOOL adds = animation.additive;
    for (int i = 0; i < n; i++) {
        double first, last;
        const double rest = adds ? 0 : now[i];
        if (hasFrom && hasTo) { first = f[i]; last = t[i]; }
        else if (hasFrom) { first = f[i]; last = hasBy ? f[i] + b[i] : rest; }
        else if (hasTo) { last = t[i]; first = hasBy ? t[i] - b[i] : rest; }
        else if (hasBy) { first = rest; last = rest + b[i]; }
        else { first = last = rest; }
        const double value = first + (last - first) * p;
        now[i] = adds && n < 16 ? now[i] + value : value;
    }
    for (int i = 0; i < n; i++) if (!isfinite(now[i])) return;
    if (adds && n == 16) { // (a matrix is added by applying it as well)
        CATransform3D all = CATransform3DConcat(*(CATransform3D *) (void *) now, *(CATransform3D *) (void *) want->v);
        memcpy(now, &all, sizeof now);
    }
    part(name, want->kind, want->v, now, YES);
    want->touched = YES;
}
static void applyAll(CALayer *layer, double now, LBWanted *want) {
    for (NSString *key in [layer animationKeys]) {
        CAAnimation *a = [[[layer animationForKey:key] retain] autorelease];
        if (a != nil) apply(a, key, now, NO, want);
    }
}
BOOL LBAnimatedNumbers(CALayer *layer, const char *key, int kind, double now, double *v) {
    LBWanted want = {.key = key, .kind = kind, .v = v};
    applyAll(layer, now, &want);
    return want.touched;
}
CGColorRef LBAnimatedColor(CALayer *layer, const char *key, double now, CGColorRef own) {
    LBWanted want = {.key = key, .object = (id) own, .color = YES};
    applyAll(layer, now, &want);
    return isColor(want.object) ? (CGColorRef) want.object : own;
}
id LBAnimatedObject(CALayer *layer, const char *key, double now, id own) {
    LBWanted want = {.key = key, .object = own};
    applyAll(layer, now, &want);
    return want.object;
}
