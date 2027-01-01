// LogicBridge (R584, find 14): -[CALayer hitTest:] looks below a layer whose own bounds do not hold the point. Core Animation does that as long as the layer does not
// clip (masksToBounds): Logic keeps the notes of the piano roll in a layer of no size at all, and no click on a note ever found one. In front is the sublayer with the
// greater zPosition, and of equal ones the later. LB_HIT_IN_BOUNDS=1: as before, nothing below a layer that does not hold the point.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
typedef struct { CGFloat m[16]; } LBMatrix; // (CATransform3D)
@interface CALayer : NSObject
- (BOOL)isHidden; - (BOOL)isGeometryFlipped; - (BOOL)masksToBounds; - (BOOL)containsPoint:(CGPoint)p;
- (CALayer *)superlayer; - (NSArray *)sublayers; - (CALayer *)hitTest:(CGPoint)p; - (CGPoint)convertPoint:(CGPoint)p fromLayer:(CALayer *)layer;
- (CGRect)bounds; - (CGPoint)position; - (CGPoint)anchorPoint; - (CGFloat)zPosition; - (LBMatrix)transform; - (LBMatrix)sublayerTransform;
@end
static BOOL plain(LBMatrix t) { for (int i = 0; i < 16; i++) if (t.m[i] != (i % 5 == 0)) return NO; return YES; }
typedef struct { CGFloat z; long index; CALayer *layer; } Below;
static int frontFirst(const void *a, const void *b) {
    const Below *p = a, *q = b;
    return p->z != q->z ? (p->z < q->z ? 1 : -1) : p->index < q->index ? 1 : -1;
}
// The point in the layer's own coordinates: by hand when nothing is turned or flipped (-convertPoint:fromLayer: goes up to the root twice).
static CGPoint within(CALayer *self, CALayer *above, CGPoint p) {
    if (!above) return p;
    if ([self isGeometryFlipped] || !plain([self transform]) || !plain([above sublayerTransform])) return [self convertPoint:p fromLayer:above];
    const CGRect bounds = [self bounds]; const CGPoint at = [self position], anchor = [self anchorPoint];
    return CGPointMake(p.x - at.x + bounds.size.width * anchor.x + bounds.origin.x, p.y - at.y + bounds.size.height * anchor.y + bounds.origin.y);
}
static id LBHitTest(CALayer *self, SEL cmd, CGPoint point) {
    if ([self isHidden]) return nil;
    const CGPoint p = within(self, [self superlayer], point);
    const BOOL inside = [self containsPoint:p];
    if (!inside && [self masksToBounds]) return nil;
    NSArray *below = [[self sublayers] retain];
    const long count = (long)[below count];
    CALayer *hit = nil;
    if (count) {
        Below few[64], *all = count <= 64 ? few : malloc((size_t)count * sizeof *all);
        BOOL flat = YES; long i = 0;
        for (CALayer *layer in below) { all[i] = (Below){[layer zPosition], i, layer}; flat &= all[i].z == all[0].z; i++; }
        if (!flat) qsort(all, (size_t)count, sizeof *all, frontFirst);
        for (i = 0; i < count && !hit; i++) hit = [all[flat ? count - 1 - i : i].layer hitTest:p];
        if (all != few) free(all);
    }
    [below release];
    return hit ?: inside ? self : nil;
}
__attribute__((constructor)) static void LBInstallLayerHit(void) {
    Method m = getenv("LB_HIT_IN_BOUNDS") ? NULL : class_getInstanceMethod(objc_getClass("CALayer"), @selector(hitTest:));
    if (m) method_setImplementation(m, (IMP)LBHitTest);
}
