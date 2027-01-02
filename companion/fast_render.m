// LogicBridge: the two walks over the layer tree that every frame needs - finding what changed (-[CARenderer _softDamage:...])
// and listing the quads for the GPU (-_lbGpuQuads:...) - with the results of QuartzCore's own code, but without what made them
// cost about 4 microseconds a layer: key-value coding of zPosition and contentsRect (boxed numbers), a lock and an array for the
// animation keys, an NSValue for every layer and frame. The model values of a layer without animations are read where the layer
// keeps them; a class that overrides one of the getters is asked, and a layer with animations goes through QuartzCore's
// interpolation (fast_render_quartz.inc, unchanged). A subtree of which nothing is in sight is not listed.
// A subtree that nothing touched since the frame before, at the same place, is not looked at again: its records, its rectangle and
// its quads are taken over (every change of a layer asks its context for a frame through -[CALayer _startContextTimer], which notes
// the layer and those above it). LB_NO_SUBTREE_REUSE=1: every layer is looked at in every frame.
// LB_NO_FAST_RENDER=1: the old way. LB_VERIFY_RENDER=1: compares the quads with those of the old code.
#import <Foundation/Foundation.h>
#import <QuartzCore/CALayer.h>
#import <QuartzCore/CABase.h>
#import <QuartzCore/CAAnimation.h>
#import <QuartzCore/CAMediaTimingFunction.h>
#import <QuartzCore/CASpringAnimation.h>
#import <QuartzCore/CATransformLayer.h>
#import <QuartzCore/CALayerContext.h>
#import <QuartzCore/CARenderer.h>
#import "CALayerInternal.h"
#import "CAAnimationInternal.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

@interface CASpringAnimation (LBFastRender) - (CGFloat) _springProgressAtTime: (CFTimeInterval) time; @end
@interface CAMediaTimingFunction (LBFastRender) - (float) _solveForInput: (float) input; @end
@interface CALayer (LBFastRender)
- (BOOL) _lbHasAnimations;
- (uintptr_t) _lbContentsVersion;
- (CGRect) _lbTakeContentsDirtyRect;
- (BOOL) contentsAreFlipped;
@end
#include "fast_render_quartz.inc"

// ---- the values of a layer ----------------------------------------------------------------------------------------------
#define LB_FIELDS(X) \
    X(anchorPoint, CGPoint, "{CGPoint=", "anchorPoint") X(position, CGPoint, "{CGPoint=", "position") X(bounds, CGRect, "{CGRect=", "bounds") \
    X(opacity, float, "f", "opacity") X(contents, id, "@", "contents") X(contentsScale, CGFloat, "d", "contentsScale") \
    X(contentsGravity, id, "@", "contentsGravity") X(maskedCorners, NSUInteger, "", "maskedCorners") X(transform, CATransform3D, "{CATransform3D=", "transform") \
    X(sublayerTransform, CATransform3D, "{CATransform3D=", "sublayerTransform") X(backgroundColor, CGColorRef, "^", "backgroundColor") \
    X(borderColor, CGColorRef, "^", "borderColor") X(borderWidth, CGFloat, "d", "borderWidth") X(cornerRadius, CGFloat, "d", "cornerRadius") \
    X(masksToBounds, BOOL, "", "masksToBounds") X(hidden, BOOL, "", "isHidden") X(geometryFlipped, BOOL, "", "isGeometryFlipped") \
    X(zPosition, CGFloat, "d", "zPosition") X(contentsRect, CGRect, "{CGRect=", "contentsRect") X(sublayers, id, "@", "sublayers") \
    X(animations, id, "@", "_lbHasAnimations") X(needsDisplay, BOOL, "", "displayIfNeeded") X(minificationFilter, id, "@", "minificationFilter") \
    X(magnificationFilter, id, "@", "magnificationFilter") X(filters, id, "@", "filters")
#define X(name, type, encoding, getter) f_##name,
enum { LB_FIELDS(X) f_count };
#undef X
static ptrdiff_t sOffset[f_count];
static Class sLayer, sTransformLayer, sSurface;
static SEL sContentsSelector;
typedef struct { Class cls; uint32_t asked; BOOL transform, ownContents, displays, live, emits; } LBClass; // asked: the values the class is asked for, a bit each
static LBClass sClasses[512];

#define X(name, type, encoding, getter) static inline type I_##name(CALayer *l) { return *(type *) ((char *) (void *) l + sOffset[f_##name]); }
LB_FIELDS(X)
#undef X

// Whether a class of the system (QuartzCore, or a mask layer of layer_mask.m) answers a getter itself. A program's own getter does
// not count: Core Animation draws the values a layer was given. (Logic's _MATextLayer reports bounds a point smaller, for
// laying out its text; scaled down to them the names in the mixer were soft.)
static BOOL overridden(Class cls, SEL getter) {
    IMP own = class_getMethodImplementation(cls, getter);
    if (own == class_getMethodImplementation(sLayer, getter)) return NO;
    Dl_info info, ours, quartz;
    if (!dladdr((const void *) own, &info)) return YES;
    if ((dladdr((const void *) &overridden, &ours) && info.dli_fbase == ours.dli_fbase) ||
        (dladdr((const void *) class_getMethodImplementation(sLayer, getter), &quartz) && info.dli_fbase == quartz.dli_fbase)) return YES;
    return info.dli_fname == NULL || strncmp(info.dli_fname, "/System/", 8) == 0 || strncmp(info.dli_fname, "/usr/lib/", 9) == 0;
}
static BOOL emits(Class cls);
static LBClass *classOf(CALayer *layer) {
    Class cls = object_getClass(layer);
    size_t at = ((uintptr_t) cls >> 4) * 0x9E3779B97F4A7C15ull >> 55;
    for (int n = 0; n < 512; n++, at = (at + 1) & 511) {
        LBClass *c = &sClasses[at];
        if (c->cls == cls) return c;
        if (c->cls != Nil && n < 256) continue;
        // (A full table forgets; classes are never freed here, a KVO subclass at the same address has the same getters.)
        LBClass made = {cls, 0, [layer isKindOfClass: sTransformLayer], NO, NO};
#define X(name, type, encoding, getter) if (f_##name != f_needsDisplay && overridden(cls, sel_registerName(getter))) made.asked |= 1u << f_##name;
        LB_FIELDS(X)
#undef X
        made.ownContents = class_getMethodImplementation(cls, sContentsSelector) != class_getMethodImplementation(sLayer, sContentsSelector);
        made.displays = class_getMethodImplementation(cls, @selector(displayIfNeeded)) != class_getMethodImplementation(sLayer, @selector(displayIfNeeded));
        made.live = made.asked != 0 || made.ownContents || made.displays; // answers for itself: looked at in every frame
        made.emits = emits(cls);
        *c = made;
        return c;
    }
    return &sClasses[0];
}
#define GET(name, slow) (c->asked & 1u << f_##name ? (slow) : I_##name(layer))
// A value that is animated right now is interpolated, any other one is the layer's

typedef struct { // the geometry both walks need
    CGRect bounds;
    CGPoint anchorPoint;
    CGFloat opacity;
    CGAffineTransform m;
    BOOL still, flip;
} LBPlace;
extern void LBFilterEffect(id filters, CGAffineTransform *place, float *gain); // named_filters.m
// NO: nothing of the layer or its sublayers is drawn.
static BOOL placeOf(CALayer *layer, LBClass *c, CFTimeInterval time, CGFloat parentOpacity, CGAffineTransform m, LBPlace *p) {
    if (GET(hidden, layer.hidden)) return NO;
    CGPoint position;
    id animations = I_animations(layer);
    p->still = !(c->asked & 1u << f_animations) && (animations == nil || [animations count] == 0);
    p->anchorPoint = GET(anchorPoint, layer.anchorPoint);
    position = GET(position, layer.position);
    p->bounds = GET(bounds, layer.bounds);
    CATransform3D transform = GET(transform, layer.transform);
    double opacity = GET(opacity, layer.opacity);
    if (!p->still) { // R583: every animation that acts on them, whatever name it was added under (animation_values.m)
        double hidden = 0;
        if (LBAnimatedNumbers(layer, "hidden", LBNumber, time, &hidden) && hidden >= 0.5) return NO;
        LBAnimatedNumbers(layer, "anchorPoint", LBPair, time, &p->anchorPoint.x);
        LBAnimatedNumbers(layer, "position", LBPair, time, &position.x);
        LBAnimatedNumbers(layer, "bounds", LBRectangle, time, &p->bounds.origin.x);
        LBAnimatedNumbers(layer, "transform", LBTransform, time, &transform.m11);
        LBAnimatedNumbers(layer, "opacity", LBNumber, time, &opacity);
    }
    p->opacity = opacity * parentOpacity;
    if (p->opacity <= 0) return NO;
    m = CGAffineTransformTranslate(m, position.x, position.y);
    if (!CATransform3DIsIdentity(transform)) m = CGAffineTransformConcat(softAffine(transform), m);
    m = CGAffineTransformTranslate(m, -p->bounds.size.width * p->anchorPoint.x, -p->bounds.size.height * p->anchorPoint.y);
    if (I_filters(layer) != nil) { // R556: they work on the picture of the layer, whose lower left corner is their origin
        CGAffineTransform moved; float gain;
        LBFilterEffect(I_filters(layer), &moved, &gain);
        m = CGAffineTransformConcat(moved, m);
    }
    p->flip = GET(geometryFlipped, layer.geometryFlipped);
    if (p->flip) {
        m = CGAffineTransformTranslate(m, 0, p->bounds.size.height);
        m = CGAffineTransformScale(m, 1, -1);
    }
    p->m = m;
    return YES;
}
static CGAffineTransform sublayerPlace(CALayer *layer, LBClass *c, const LBPlace *p) {
    CGAffineTransform sub = p->m;
    CATransform3D t = GET(sublayerTransform, layer.sublayerTransform);
    if (!CATransform3DIsIdentity(t)) {
        CGFloat ax = p->bounds.size.width * p->anchorPoint.x, ay = p->bounds.size.height * p->anchorPoint.y;
        sub = CGAffineTransformTranslate(sub, ax, ay);
        sub = CGAffineTransformConcat(softAffine(t), sub);
        sub = CGAffineTransformTranslate(sub, -ax, -ay);
    }
    return CGAffineTransformTranslate(sub, -p->bounds.origin.x, -p->bounds.origin.y);
}
// The sublayers in a buffer (the caller's, or one to free).
static CALayer **sublayersOf(NSArray *array, NSUInteger count, CALayer **small, NSUInteger room) {
    CALayer **list = count <= room ? small : malloc(count * sizeof(*list));
    if (count) [array getObjects: list range: NSMakeRange(0, count)];
    return list;
}

// ---- what was there in the frame before ---------------------------------------------------------------------------------
typedef struct {
    CALayer *layer; // not retained, compared only; NULL: free
    CGRect rect, subtree, contentsDirty;
    NSUInteger signature, order;
    uintptr_t contentsVersion, previousContentsVersion;
    unsigned frame;
    // For taking a subtree over: what it was measured with and when last, where its layers are in the list of the frame, whether
    // one of them has to be looked at in every frame, and its quads (LBFastRenderState.lastQuads of the listing `listed`).
    unsigned evaluated, first, count, listed;
    CGAffineTransform parent;
    CGRect clip, rclip;
    CGFloat parentOpacity, listOpacity, rclipRadius;
    size_t quad0, quad1;
    BOOL live, flipped;
    // R556: taken over although it moved or what cuts it off from above changed (see moveOver): `whole`: nothing outside of the
    // subtree cuts it off; where the layer itself was, if that counts (`placed`); how far it moved since it was listed, and what cut it off then.
    BOOL whole, placed;
    CGFloat tx, ty, px, py;
    CGRect listClip;
    float gain, listGain; // what the filters of the layer and those above it multiply the colours with, when it was measured and listed
} LBRecord;
typedef struct {
    void (*upload)(uint64_t id, const void *bytes, uint32_t width, uint32_t height, uint32_t rowBytes, int32_t x, int32_t y, int32_t w, int32_t h);
    void (*release)(uint64_t id);
} LBGpuHooks;
static LBGpuHooks *sHooks;
@interface LBGpuTextureEntryFast : NSObject { @public id image; uintptr_t version; unsigned lastFrame; uint64_t id_; size_t width, height;
    // Of a bitmap that is mostly one colour: the parts beside the colour, each a texture of its own (LBBeside).
    uint64_t besideId[4]; int beside[4][4]; uintptr_t besideVersion; } @end
@implementation LBGpuTextureEntryFast
- (void) dealloc { [image release]; [super dealloc]; }
- (void) forget { // the host keeps a texture until it is told
    if (sHooks->release == NULL) return;
    sHooks->release(id_);
    for (int i = 0; i < 4; i++) if (besideId[i]) sHooks->release(besideId[i]);
}
@end
@interface LBFastRenderState : NSObject { @public LBRecord *records; size_t room, used; unsigned frame, gpuFrame; NSMapTable *textures;
    uint64_t seen, newlySeen; // the state of the marks before the measuring of the frame before, and of this one
    CALayer **now, **before; size_t nowCount, nowRoom, beforeCount, beforeRoom; // the layers measured, in their order
    NSMutableData *lastPlaces; NSMutableData *lastQuads; unsigned listing, listedFrame; CFTimeInterval time; float gain; } @end
@implementation LBFastRenderState
- (void) dealloc {
    free(records);
    for (id key in textures) [(LBGpuTextureEntryFast *) [textures objectForKey: key] forget];
    [textures release];
    [lastQuads release]; [lastPlaces release];
    free(now); free(before);
    [super dealloc];
}
@end

// ---- which layers were touched ------------------------------------------------------------------------------------------
// layer -> the count of frames begun (of all contexts) when it, or a layer below it, was last touched. A layer that is not in the
// table was last touched before sForgotten.
typedef struct { CALayer *layer; uint64_t at; } LBTouch;
static LBTouch *sTouches;
static size_t sTouchRoom, sTouchCount;
static uint64_t sEpoch = 1, sForgotten = 1;
static pthread_mutex_t sTouchLock = PTHREAD_MUTEX_INITIALIZER;
static ptrdiff_t sSuperlayer, sMask;
static BOOL sReuse;
static LBTouch *touchAt(CALayer *layer) {
    size_t at = (((uintptr_t) layer >> 4) * 0x9E3779B97F4A7C15ull >> 32) & (sTouchRoom - 1);
    while (sTouches[at].layer != NULL && sTouches[at].layer != layer) at = (at + 1) & (sTouchRoom - 1);
    return &sTouches[at];
}
static void (*sStartTimer)(id, SEL), (*sSetContext)(id, SEL, id);
static ptrdiff_t sContext;
static void noteTouched(CALayer *self) {
    pthread_mutex_lock(&sTouchLock);
    if (!pthread_main_np()) sForgotten = ++sEpoch; // (its superlayers may be changing under another thread: everything counts as touched)
    else for (CALayer *layer = self; layer != nil; layer = *(CALayer **) ((char *) (void *) layer + sSuperlayer)) {
        if ((sTouchCount + 1) * 2 > sTouchRoom) { // starts again, with everything touched now
            if (sTouchRoom < 65536) { free(sTouches); sTouchRoom = sTouchRoom ? sTouchRoom * 2 : 8192; sTouches = calloc(sTouchRoom, sizeof *sTouches); }
            else memset(sTouches, 0, sTouchRoom * sizeof *sTouches);
            sTouchCount = 0; sForgotten = sEpoch;
        }
        LBTouch *t = touchAt(layer);
        if (t->layer == layer && t->at == sEpoch) break; // and so are those above it
        if (t->layer == NULL) { t->layer = layer; sTouchCount++; }
        t->at = sEpoch;
    }
    pthread_mutex_unlock(&sTouchLock);
}
static void LBTouched(CALayer *self, SEL cmd) {
    // (A layer another thread is still putting together is in no picture.)
    if (pthread_main_np() || *(id *) ((char *) (void *) self + sSuperlayer) != nil || *(id *) ((char *) (void *) self + sContext) != nil) noteTouched(self);
    sStartTimer(self, cmd);
}
// A layer that comes into a window is new, whatever was known of another one at its address.
static void LBEntersContext(CALayer *self, SEL cmd, id context) {
    BOOL enters = context != nil && *(id *) ((char *) (void *) self + sContext) != context;
    sSetContext(self, cmd, context);
    if (enters) noteTouched(self);
}
// The setters of CALayer that change its place or look without asking for a frame (without an implicit animation nothing was drawn
// until something else changed; on macOS any change reaches the screen with its transaction).
static void (*sSetPosition)(CALayer *, SEL, CGPoint), (*sSetAnchorPoint)(CALayer *, SEL, CGPoint), (*sSetBounds)(CALayer *, SEL, CGRect), (*sSetOpacity)(CALayer *, SEL, float),
    (*sSetMinification)(CALayer *, SEL, id), (*sSetMagnification)(CALayer *, SEL, id);
@interface CALayer (LBFastRenderTimer) - (void) _startContextTimer; @end
// R557: a layer without animations that is moved or resized with actions off gets the values at once: the step sequencer does that 700 times per
// picture while its width changes, and each time asked for the animation (twice, locked), the transaction (twice) and three times for a frame.
// The order and the effects are those of -[CALayer setPosition:] and -setBounds: (LB_NO_FAST_PLACES=1: those).
static void (*sSetFrame)(CALayer *, SEL, CGRect);
static Class sTransaction;
static BOOL (*sActionsOff)(id, SEL);
static void (*sOpenTransaction)(id, SEL);
static IMP sPlainSetters[5];
static ptrdiff_t sLayoutOnGeometry, sDisplayOnBounds, sAutoresizing;
static BOOL sPlaces;
extern void LBBoundsMarkLayout(id layer); // layer_layout.m
#define LB_PLAIN_SETTERS(X) X(0, setPosition:) X(1, setBounds:) X(2, setNeedsLayout) X(3, resizeSublayersWithOldSize:) X(4, _startContextTimer)
static BOOL setsPlainly(Class cls) { // (main thread) whether the class has no setters of its own
    static struct { Class cls; BOOL plain; } known[64];
    if (sPlainSetters[0] == NULL) { // (every unit has hooked its own by now)
#define X(i, sel) sPlainSetters[i] = class_getMethodImplementation(sLayer, @selector(sel));
        LB_PLAIN_SETTERS(X)
#undef X
    }
    size_t at = ((uintptr_t) cls >> 4) * 0x9E3779B97F4A7C15ull >> 58;
    if (known[at].cls != cls) {
        BOOL plain = YES;
#define X(i, sel) plain = plain && class_getMethodImplementation(cls, @selector(sel)) == sPlainSetters[i];
        LB_PLAIN_SETTERS(X)
#undef X
        known[at].cls = cls; known[at].plain = plain;
    }
    return known[at].plain;
}
static inline BOOL mayPlace(CALayer *self) {
    return sPlaces && pthread_main_np() && (I_animations(self) == nil || [(NSDictionary *) I_animations(self) count] == 0) && setsPlainly(object_getClass(self));
}
// Both at once; what is equal to what the layer has changes nothing.
static void putAt(CALayer *self, CGRect bounds, CGPoint position) {
    CGRect old = I_bounds(self);
    BOOL sized = !CGRectEqualToRect(old, bounds);
    if (!sized && CGPointEqualToPoint(I_position(self), position)) return;
    *(CGPoint *) ((char *) (void *) self + sOffset[f_position]) = position;
    if (sized) {
        *(CGRect *) ((char *) (void *) self + sOffset[f_bounds]) = bounds;
        if (*(BOOL *) ((char *) (void *) self + sLayoutOnGeometry)) LBBoundsMarkLayout(self);
        if (*(BOOL *) ((char *) (void *) self + sDisplayOnBounds) && !CGSizeEqualToSize(old.size, bounds.size)) [self setNeedsDisplay];
        NSArray *below = I_sublayers(self);
        NSUInteger count = below != nil ? [below count] : 0;
        if (count != 0) {
            CALayer *few[32], **list = count <= 32 ? few : malloc(count * sizeof(*list));
            [below getObjects: list range: NSMakeRange(0, count)];
            BOOL any = NO;
            for (NSUInteger i = 0; i < count && !any; i++) any = *(unsigned *) ((char *) (void *) list[i] + sAutoresizing) != 0 || !setsPlainly(object_getClass(list[i]));
            if (list != few) free(list);
            if (any) [self resizeSublayersWithOldSize: old.size];
        }
    }
    LBTouched(self, @selector(_startContextTimer));
}
static BOOL actionsOff(void) {
    sOpenTransaction(sTransaction, @selector(_openImplicitTransactionIfNeeded));
    return sActionsOff(sTransaction, @selector(disableActions));
}
static void SetFrame(CALayer *self, SEL cmd, CGRect value) {
    if (mayPlace(self) && CATransform3DIsIdentity(I_transform(self))) {
        CGPoint anchor = I_anchorPoint(self), position = CGPointMake(value.origin.x + value.size.width * anchor.x, value.origin.y + value.size.height * anchor.y);
        CGRect bounds = I_bounds(self);
        BOOL same = CGSizeEqualToSize(bounds.size, value.size);
        if (same && CGPointEqualToPoint(I_position(self), position)) return;
        if (actionsOff()) {
            bounds.size = value.size;
            putAt(self, bounds, position);
            return;
        }
    }
    sSetFrame(self, cmd, value);
}
// For AppKit, which places the layers of its views without actions: NO, if the setters have to do it.
__attribute__((visibility("default"))) BOOL LBPlaceLayer(CALayer *layer, CGRect bounds, CGPoint position) {
    if (!mayPlace(layer)) return NO;
    sOpenTransaction(sTransaction, @selector(_openImplicitTransactionIfNeeded));
    putAt(layer, bounds, position);
    return YES;
}
#define LB_SETTER(name, type, field, same) static void name(CALayer *self, SEL cmd, type value) { \
    type old = I_##field(self); s##name(self, cmd, value); if (!(same)) [self _startContextTimer]; }
static void SetPosition(CALayer *self, SEL cmd, CGPoint value) {
    if (CGPointEqualToPoint(I_position(self), value)) return;
    if (mayPlace(self) && actionsOff()) { putAt(self, I_bounds(self), value); return; }
    sSetPosition(self, cmd, value);
    [self _startContextTimer];
}
LB_SETTER(SetAnchorPoint, CGPoint, anchorPoint, CGPointEqualToPoint(old, I_anchorPoint(self)))
static void SetBounds(CALayer *self, SEL cmd, CGRect value) {
    if (CGRectEqualToRect(I_bounds(self), value)) return;
    if (mayPlace(self) && actionsOff()) { putAt(self, value, I_position(self)); return; }
    sSetBounds(self, cmd, value);
    [self _startContextTimer];
}
LB_SETTER(SetOpacity, float, opacity, old == I_opacity(self))
LB_SETTER(SetMinification, id, minificationFilter, old == I_minificationFilter(self))
LB_SETTER(SetMagnification, id, magnificationFilter, old == I_magnificationFilter(self))
static uint64_t beginEpoch(void) {
    pthread_mutex_lock(&sTouchLock);
    uint64_t now = ++sEpoch;
    pthread_mutex_unlock(&sTouchLock);
    return now;
}
// Whether the layer or one below it was touched since the marks were at `seen` (main thread).
static inline BOOL touchedSince(CALayer *layer, uint64_t seen) {
    if (sForgotten >= seen || sTouchRoom == 0) return YES;
    const LBTouch *t = touchAt(layer);
    return t->layer != NULL && t->at >= seen;
}

static LBRecord *recordAt(LBRecord *records, size_t room, CALayer *layer) {
    size_t at = (((uintptr_t) layer >> 4) * 0x9E3779B97F4A7C15ull >> 32) & (room - 1);
    while (records[at].layer != NULL && records[at].layer != layer) at = (at + 1) & (room - 1);
    return &records[at];
}
static void makeRoom(LBFastRenderState *s, size_t wanted) {
    size_t room = s->room ? s->room : 1024;
    while (room < wanted * 2) room *= 2;
    LBRecord *made = calloc(room, sizeof(*made));
    for (size_t i = 0; i < s->room; i++) if (s->records[i].layer) *recordAt(made, room, s->records[i].layer) = s->records[i];
    free(s->records);
    s->records = made; s->room = room;
}

static inline NSUInteger mix(NSUInteger h, NSUInteger v) { return h ^ (v + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2)); }
static inline NSUInteger mixFloat(NSUInteger h, CGFloat f) { union { double d; NSUInteger u; } bits = {.d = f}; return mix(h, bits.u); }
static NSUInteger colorSignature(CGColorRef color) {
    if (color == NULL) return 0;
    NSUInteger h = 0x51ed27;
    size_t count = CGColorGetNumberOfComponents(color);
    const CGFloat *components = CGColorGetComponents(color);
    for (size_t i = 0; components != NULL && i < count; i++) h = mixFloat(h, components[i]);
    if (CGColorGetPattern(color) != NULL) h = mix(h, (NSUInteger) CGColorGetPattern(color)); // (all patterns have the same components)
    return h;
}

static unsigned long sTaken;
static void noteMeasured(LBFastRenderState *s, CALayer *layer) {
    if (s->nowCount == s->nowRoom) { s->nowRoom = s->nowRoom ? s->nowRoom * 2 : 1024; s->now = realloc(s->now, s->nowRoom * sizeof *s->now); }
    s->now[s->nowCount++] = layer;
}
// Contents that change without the layer being told: a texture that is presented to (a Metal drawable).
static BOOL isLiveContents(id contents) {
    if (contents == nil) return NO;
    Class cls = object_getClass(contents);
    static Class plain[4];
    static int next;
    if (cls == sSurface || cls == plain[0] || cls == plain[1] || cls == plain[2] || cls == plain[3]) return NO;
    if ([contents respondsToSelector: @selector(_lbGpuTextureId)]) return YES;
    plain[next++ & 3] = cls;
    return NO;
}

// ---- shape layers that are a rectangle ---------------------------------------------------------------------------------------
// The focus ring of Logic's areas is a shape layer of the size of the area, with a rectangle as its path. It became a picture of that
// size, drawn, sent to the GPU and blended for a line around it - twice for every step of a divider. Such a layer has no picture any
// more (fast_fill.m asks LBShapeNeedsNoPicture before it draws one), and its fill and its line are listed as plain quads.
typedef struct { CGPoint points[5]; int count; BOOL closed, other; } LBRectPath;
static void rectElement(void *info, const CGPathElement *e) {
    LBRectPath *r = info;
    if (r->closed) { if (e->type != kCGPathElementMoveToPoint || e->points[0].x != r->points[0].x || e->points[0].y != r->points[0].y) r->other = YES; }
    else if (e->type == kCGPathElementMoveToPoint ? r->count == 0 : e->type == kCGPathElementAddLineToPoint && r->count > 0 && r->count < 5) r->points[r->count++] = e->points[0];
    else if (e->type == kCGPathElementCloseSubpath && r->count >= 4) r->closed = YES;
    else r->other = YES;
}
static Class sShapeLayer;
@interface CALayer (LBShape)
- (CGPathRef) path; - (CGColorRef) fillColor; - (CGColorRef) strokeColor; - (CGFloat) lineWidth; - (CGFloat) strokeStart; - (CGFloat) strokeEnd; - (NSString *) lineJoin; - (NSArray *) lineDashPattern;
@end
// (still: an animated shape gets a picture; one that has none yet is drawn where the layer says it is)
static BOOL shapeRect(CALayer *layer, CGRect *rect, BOOL still) {
    if (sShapeLayer == Nil || object_getClass(layer) != sShapeLayer) return NO;
    CGPathRef path = [layer path];
    if (path == NULL || (still && [[layer animationKeys] count] != 0)) return NO;
    LBRectPath r = {.count = 0};
    CGPathApply(path, &r, rectElement);
    if (r.other || !r.closed || (r.count == 5 && (r.points[4].x != r.points[0].x || r.points[4].y != r.points[0].y))) return NO;
    const CGPoint *q = r.points;
    if (!(q[0].x == q[1].x && q[1].y == q[2].y && q[2].x == q[3].x && q[3].y == q[0].y) && !(q[0].y == q[1].y && q[1].x == q[2].x && q[2].y == q[3].y && q[3].x == q[0].x)) return NO;
    if ([layer strokeColor] != NULL && [layer lineWidth] > 0 && ([layer strokeStart] != 0 || [layer strokeEnd] != 1 || [[layer lineDashPattern] count] != 0 || ![[layer lineJoin] isEqualToString: @"miter"])) return NO;
    *rect = CGRectMake(MIN(q[0].x, q[2].x), MIN(q[0].y, q[2].y), fabs(q[2].x - q[0].x), fabs(q[2].y - q[0].y));
    return rect->size.width > 0 && rect->size.height > 0;
}
static BOOL sInstalled;
__attribute__((visibility("hidden"))) BOOL LBShapeNeedsNoPicture(id layer) {
    CGRect rect, bounds;
    if (!sInstalled || !shapeRect(layer, &rect, YES)) return NO;
    bounds = I_bounds((CALayer *) layer);
    return bounds.size.width * bounds.size.height > 4096;
}

// ---- very large layers -------------------------------------------------------------------------------------------------------------
// A layer larger than any texture that draws itself has a picture of the part that can be seen, with half as much again on every side (fast_fill.m
// draws it). Before every frame it is seen whether that is still enough; if not, the layer is drawn again. LB_NO_PARTIAL_LAYERS=1: off.
@interface LBPartOfLayer : NSObject { @public CALayer *layer; id contents; CGRect part; } @end
static LBPartOfLayer *sParts[64];
static int sPartCount;
static char sPartKey;
@implementation LBPartOfLayer
- (void) dealloc { // (with its layer)
    for (int i = 0; i < sPartCount; i++) if (sParts[i] == self) { sParts[i] = sParts[--sPartCount]; break; }
    [super dealloc];
}
@end
// What of a layer lies in all layers above it that cut off what they contain, and in the root.
static CGRect seenOf(CALayer *layer) {
    CGRect seen = layer.bounds;
    CALayer *below = layer;
    for (CALayer *above = layer.superlayer; above != nil && !CGRectIsNull(seen); below = above, above = above.superlayer) {
        if (above.hidden) return CGRectNull;
        if (above.masksToBounds || above.superlayer == nil) seen = CGRectIntersection(seen, [layer convertRect: above.bounds fromLayer: above]);
    }
    return CGRectIsNull(seen) || seen.size.width < 0.01 || seen.size.height < 0.01 || layer.hidden || below == layer ? CGRectNull : seen;
}
__attribute__((visibility("hidden"))) BOOL LBPartToDraw(id object, CGRect *bounds, CGFloat scale) {
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_PARTIAL_LAYERS") != NULL;
    CGRect all = *bounds;
    if (off || !sInstalled || (all.size.width * scale <= 16384 && all.size.height * scale <= 16384) || !isfinite(all.size.width) || !isfinite(all.size.height)) return NO;
    CALayer *layer = object;
    CGRect seen = seenOf(layer);
    if (CGRectIsNull(seen)) seen = CGRectMake(all.origin.x, all.origin.y, MIN(all.size.width, 1), MIN(all.size.height, 1)); // (when it comes into sight it is drawn again)
    CGRect part = CGRectIntersection(CGRectInset(seen, -seen.size.width / 2, -seen.size.height / 2), all);
    // on whole pixels, counted from the layer's corner
    CGFloat x0 = floor((CGRectGetMinX(part) - all.origin.x) * scale), y0 = floor((CGRectGetMinY(part) - all.origin.y) * scale);
    CGFloat x1 = MIN(ceil((CGRectGetMaxX(part) - all.origin.x) * scale), ceil(all.size.width * scale - 0.001)), y1 = MIN(ceil((CGRectGetMaxY(part) - all.origin.y) * scale), ceil(all.size.height * scale - 0.001));
    x1 = MIN(x1, x0 + 16384); y1 = MIN(y1, y0 + 16384);
    if (x1 <= x0 || y1 <= y0) return NO;
    *bounds = CGRectMake(all.origin.x + x0 / scale, all.origin.y + y0 / scale, (x1 - x0) / scale, (y1 - y0) / scale);
    return YES;
}
__attribute__((visibility("hidden"))) void LBPartDrawn(id layer, id contents, CGRect part) {
    LBPartOfLayer *p = objc_getAssociatedObject(layer, &sPartKey);
    if (p == nil) {
        if (sPartCount == 64) return; // (the picture is stretched then; more than 64 such layers have not been seen)
        p = [[LBPartOfLayer alloc] init];
        p->layer = layer;
        sParts[sPartCount++] = p;
        objc_setAssociatedObject(layer, &sPartKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [p release];
    }
    p->contents = contents; p->part = part; // (contents: only compared)
}
// ---- pictures without their middle (fast_fill.m, R559) ----
@interface LBSliceOfLayer : NSObject { @public id contents; long whole[2], from[2], to[2]; } @end
@implementation LBSliceOfLayer
- (void) dealloc { [contents release]; [super dealloc]; }
@end
static char sSliceKey;
static BOOL sSlices;
__attribute__((visibility("hidden"))) void LBSliceDrawn(id layer, id contents, const long whole[2], const long from[2], const long to[2]) {
    LBSliceOfLayer *s = [[LBSliceOfLayer alloc] init];
    s->contents = [contents retain];
    memcpy(s->whole, whole, sizeof s->whole); memcpy(s->from, from, sizeof s->from); memcpy(s->to, to, sizeof s->to);
    objc_setAssociatedObject(layer, &sSliceKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [s release];
    sSlices = YES;
}
static LBSliceOfLayer *sliceOfLayer(CALayer *layer, id contents) {
    if (!sSlices || object_getClass(layer) != objc_getClass("CAShapeLayer")) return nil;
    LBSliceOfLayer *s = objc_getAssociatedObject(layer, &sSliceKey);
    return s != nil && s->contents == contents ? s : nil;
}
// Where the picture of such a layer belongs, in the layer (from its corner).
static void partPlace(CALayer *layer, CGRect *rect) {
    for (int i = 0; i < sPartCount; i++) if (sParts[i]->layer == layer) {
        if (sParts[i]->contents == I_contents(layer)) { CGRect b = I_bounds(layer); *rect = CGRectOffset(sParts[i]->part, -b.origin.x, -b.origin.y); }
        return;
    }
}
static void lookAtParts(CALayer *root) {
    for (int i = 0; i < sPartCount; i++) {
        CALayer *layer = sParts[i]->layer, *top = layer;
        if (sParts[i]->contents == nil || sParts[i]->contents != I_contents(layer) || I_needsDisplay(layer)) continue;
        while (top.superlayer != nil) top = top.superlayer;
        if (top != root) continue;
        CGRect seen = seenOf(layer);
        if (!CGRectIsNull(seen) && !CGRectContainsRect(CGRectInset(sParts[i]->part, -0.01, -0.01), seen)) [layer setNeedsDisplay];
    }
}

// ---- finding what changed (lbSoftMeasure) ---------------------------------------------------------------------------------
// R556: a subtree that has only moved or whose surroundings now cut off more or less without reaching it, keeps its records and
// quads, moved. (The height of a window counts from its lower edge: 2200 of the 3300 layers of Logic's window moved with every step of its lower
// edge, and all of them were measured and listed anew, 7 ms.) LB_NO_MOVED_LAYERS=1: off.
static BOOL sCut; // a layer of the subtree that is being measured is cut off by something above it
static BOOL nearRect(CGRect a, CGRect b) {
    if (CGRectIsNull(a) || CGRectIsNull(b)) return CGRectIsNull(a) && CGRectIsNull(b);
    return fabs(a.origin.x - b.origin.x) < 0.001 && fabs(a.origin.y - b.origin.y) < 0.001 && fabs(a.size.width - b.size.width) < 0.001 && fabs(a.size.height - b.size.height) < 0.001;
}
static CGRect moved(CGRect r, CGFloat x, CGFloat y) { return CGRectIsNull(r) || CGRectIsInfinite(r) ? r : CGRectOffset(r, x, y); }
static unsigned sWhy[12];
static BOOL moveOver(const LBRecord *known, CGAffineTransform parent, CGRect clip, CGFloat *x, CGFloat *y) {
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_MOVED_LAYERS") != NULL;
    const CGAffineTransform *was = &known->parent;
    if (off || was->a != parent.a || was->b != parent.b || was->c != parent.c || was->d != parent.d) return NO;
    CGFloat dx = parent.tx - was->tx, dy = parent.ty - was->ty;
    if (!isfinite(dx) || !isfinite(dy)) return NO;
    *x = fabs(dx - round(dx * 4) / 4) < 0.00001 ? round(dx * 4) / 4 : dx; *y = fabs(dy - round(dy * 4) / 4) < 0.00001 ? round(dy * 4) / 4 : dy;
    if (*x == 0 && *y == 0 && nearRect(known->clip, clip)) return YES;
    if (nearRect(moved(known->clip, *x, *y), clip)) return YES; // (moved together with what cuts it off)
    if (!known->whole) return NO;
    return CGRectIsNull(known->subtree) || CGRectIsEmpty(known->subtree) ? !CGRectIsNull(known->subtree) || known->count == 1 : CGRectContainsRect(CGRectInset(clip, -0.001, -0.001), moved(known->subtree, *x, *y));
}
#include "particles.inc"
#include "shadows.inc"
static BOOL emits(Class cls) { for (Class c = sEmitterLayer; c != Nil && cls != Nil; cls = class_getSuperclass(cls)) if (cls == c) return YES; return NO; }

static unsigned sWhy[12]; // LB_DRAG_STATS: layers measured anew, and for what: marked by the one above, not known, live, moved, clip, touched
__attribute__((visibility("hidden"))) void LBMeasureStats(char *to, int room) {
    snprintf(to, room, "layers %u forced %u unknown %u live %u moved %u clip %u touched %u scaled %u fraction %u cut %u", sWhy[0], sWhy[1], sWhy[2], sWhy[3], sWhy[4], sWhy[5], sWhy[6], sWhy[7], sWhy[8], sWhy[9]);
    if (getenv("LB_DRAG_WHO")) fprintf(stderr, "%s", "");
    memset(sWhy, 0, sizeof sWhy);
}
static CGRect measureOne(LBFastRenderState *s, CALayer *layer, CFTimeInterval time, CGFloat parentOpacity, CGAffineTransform parent, CGRect clip,
                         LBDamage *damage, BOOL forced, int depth, BOOL *live);
static CGRect measure(LBFastRenderState *s, CALayer *layer, CFTimeInterval time, CGFloat parentOpacity, CGAffineTransform parent, CGRect clip,
                      LBDamage *damage, BOOL forced, int depth, BOOL *live) {
    if (I_filters(layer) == nil) return measureOne(s, layer, time, parentOpacity, parent, clip, damage, forced, depth, live);
    float outer = s->gain, gain; CGAffineTransform place;
    LBFilterEffect(I_filters(layer), &place, &gain);
    s->gain *= gain;
    CGRect covered = measureOne(s, layer, time, parentOpacity, parent, clip, damage, forced, depth, live);
    s->gain = outer;
    return covered;
}
static void noteUndrawn(CALayer *layer) {
    static NSMutableSet *said;
    if (said == nil) said = [[NSMutableSet alloc] init];
    NSMutableString *what = [NSMutableString string];
    if ([layer cornerRadius] > 0 && ([layer maskedCorners] & 15) != 15) [what appendFormat: @" corners(%lu)", (unsigned long) [layer maskedCorners]];
    if (((float (*)(id, SEL)) objc_msgSend)(layer, @selector(shadowOpacity)) > 0 && [layer shadowColor] != NULL && CGColorGetAlpha([layer shadowColor]) > 0 && *(id *) ((char *) (void *) layer + sMask) != nil)
        [what appendFormat: @" shadow(%.2f radius %g offset %g,%g%s%s)", ((float (*)(id, SEL)) objc_msgSend)(layer, @selector(shadowOpacity)), [layer shadowRadius], [layer shadowOffset].width, [layer shadowOffset].height, [layer shadowPath] ? " path" : "", [layer masksToBounds] ? " masked" : ""];
    if ([(id) layer compositingFilter] != nil) [what appendFormat: @" compositing(%@)", [(id) layer compositingFilter]];
    if ([[(id) layer backgroundFilters] count]) [what appendFormat: @" behind(%@)", [(id) layer backgroundFilters]];
    if ([[(id) layer filters] count]) [what appendFormat: @" filters(%@)", [(id) layer filters]];
    if ([NSStringFromClass([layer class]) isEqualToString: @"CAReplicatorLayer"]) [what appendString: @" replicator"];
    if ([layer respondsToSelector: @selector(type)] && [layer respondsToSelector: @selector(startPoint)] && ![[(id) layer valueForKey: @"type"] isEqual: @"axial"]) [what appendFormat: @" gradient(%@)", [(id) layer valueForKey: @"type"]];
    CATransform3D t = [layer transform];
    if (t.m13 != 0 || t.m23 != 0 || t.m14 != 0 || t.m24 != 0 || t.m34 != 0) [what appendString: @" perspective"];
    for (id key in [layer animationKeys]) { id each = [layer animationForKey: key]; if ([NSStringFromClass([each class]) hasPrefix: @"CATransition"]) [what appendFormat: @" transition(%@)", key]; }
    if ([what length] == 0) return;
    NSString *line = [NSString stringWithFormat: @"%s of %s in %s:%@", object_getClassName(layer), [layer delegate] ? object_getClassName([layer delegate]) : "-", [layer superlayer] && [[layer superlayer] delegate] ? object_getClassName([[layer superlayer] delegate]) : "-", what];
    if ([said containsObject: line] || [said count] > 3000) return;
    [said addObject: line];
    CGSize size = [layer bounds].size;
    fprintf(stderr, "LB_UNDRAWN %s %gx%g\n", [line UTF8String], size.width, size.height);
}
static CGRect measureOne(LBFastRenderState *s, CALayer *layer, CFTimeInterval time, CGFloat parentOpacity, CGAffineTransform parent, CGRect clip,
                         LBDamage *damage, BOOL forced, int depth, BOOL *live) {
    if (sReuse && !forced && depth <= 512) {
        LBRecord *known = recordAt(s->records, s->room, layer);
        CGFloat x = 0, y = 0;
        BOOL same = known->layer != NULL && CGAffineTransformEqualToTransform(known->parent, parent) && CGRectEqualToRect(known->clip, clip);
        if (known->layer != NULL && !known->live && known->frame == s->frame - 1 && known->parentOpacity == parentOpacity && known->gain == s->gain && (same || moveOver(known, parent, clip, &x, &y)) &&
            !touchedSince(layer, s->seen) && known->first + known->count <= s->beforeCount && s->before[known->first] == layer) {
            unsigned first = known->first, count = known->count;
            CGRect subtree = known->subtree, outer = known->clip;
            if (!known->whole) sCut = YES;
            if (!same) {
                if (x != 0 || y != 0) {
                    if (!CGRectIsNull(subtree) && !CGRectIsEmpty(subtree)) { lbDamageAdd(damage, subtree); subtree = moved(subtree, x, y); lbDamageAdd(damage, subtree); }
                    else subtree = moved(subtree, x, y);
                }
                for (unsigned i = 0; i < count; i++) {
                    LBRecord *each = recordAt(s->records, s->room, s->before[first + i]);
                    each->clip = CGRectEqualToRect(each->clip, outer) ? clip : moved(each->clip, x, y);
                    if (x == 0 && y == 0) continue;
                    each->rect = moved(each->rect, x, y); each->subtree = moved(each->subtree, x, y); each->rclip = moved(each->rclip, x, y);
                    each->parent.tx += x; each->parent.ty += y; each->tx += x; each->ty += y; each->px += x; each->py += y;
                }
                known->parent = parent; // (exactly)
            }
            for (unsigned i = 0; i < count; i++) {
                LBRecord *each = recordAt(s->records, s->room, s->before[first + i]);
                each->frame = s->frame; each->first = (unsigned) s->nowCount;
                noteMeasured(s, s->before[first + i]);
            }
            sTaken += count;
            return subtree;
        }
        static int who = -1; if (who < 0) who = getenv("LB_DRAG_WHO") != NULL;
        if (who && known->layer != NULL && known->frame == s->frame - 1 && !CGAffineTransformEqualToTransform(known->parent, parent) && !touchedSince(layer, s->seen))
            fprintf(stderr, "LB_WHO %.4f %.4f %s in %s (%u)\n", parent.tx - known->parent.tx, parent.ty - known->parent.ty, [layer delegate] ? object_getClassName([layer delegate]) : object_getClassName(layer), [[layer superlayer] delegate] ? object_getClassName([[layer superlayer] delegate]) : "-", known->count);
        sWhy[known->layer == NULL || known->frame != s->frame - 1 ? 2 : known->live ? 3 : moveOver(known, parent, clip, &x, &y) ? 6 : !CGAffineTransformEqualToTransform(known->parent, parent) ? (known->parent.a != parent.a || known->parent.d != parent.d ? 7 : fabs(parent.tx - known->parent.tx - x) >= 0.0005 || fabs(parent.ty - known->parent.ty - y) >= 0.0005 ? 8 : !known->whole ? 9 : 4) : !CGRectEqualToRect(known->clip, clip) ? 5 : 6]++;
    } else sWhy[1]++;
    sWhy[0]++;
    LBClass own = *classOf(layer), *c = &own; // (a copy: the table may change while the sublayers are walked)
    LBPlace p;
    if (depth > 512) { *live = YES; sCut = YES; return CGRectNull; }
    if (!placeOf(layer, c, time, parentOpacity, parent, &p)) {
        if (c->live || (I_animations(layer) != nil && [I_animations(layer) count] != 0)) *live = YES;
        return CGRectNull;
    }
    static int undrawn = -1; // LB_TRACE_UNDRAWN=1: what a layer asks for that is not drawn here, once for each kind of layer
    if (undrawn < 0) undrawn = getenv("LB_TRACE_UNDRAWN") != NULL;
    if (undrawn) noteUndrawn(layer);
    BOOL lively = c->live || !p.still || *(id *) ((char *) (void *) layer + sMask) != nil || isLiveContents(I_contents(layer));
    CGAffineTransform m = p.m;
    CGRect entire = CGRectApplyAffineTransform(CGRectMake(0, 0, p.bounds.size.width, p.bounds.size.height), m), device = CGRectIntersection(entire, clip);
    BOOL uncut = CGRectIsEmpty(entire) || CGRectContainsRect(clip, entire);
    BOOL masks = GET(masksToBounds, layer.masksToBounds) && !c->transform;
    NSArray *sublayers = GET(sublayers, layer.sublayers);
    NSUInteger count = [sublayers count];
    BOOL particles = NO;
    if (c->emits) {
        CGRect reach;
        particles = stepParticles(layer, time, !p.still, &reach);
        if (particles) { lively = YES; sStartTimer(layer, @selector(_startContextTimer)); } // and the next picture
        reach = CGRectIsNull(reach) ? reach : CGRectApplyAffineTransform(CGRectOffset(reach, -p.bounds.origin.x, -p.bounds.origin.y), m);
        reach = CGRectIntersection(reach, masks ? device : clip);
        BOOL bare = count == 0 && I_contents(layer) == nil && GET(backgroundColor, layer.backgroundColor) == NULL && GET(borderWidth, layer.borderWidth) <= 0;
        device = bare ? reach : CGRectIsNull(reach) || CGRectIsEmpty(reach) ? device : CGRectUnion(device, reach);
    }
    LBShade shade;
    BOOL shaded = !c->transform && shadeOf(layer, &p, time, masks, &shade);
    if (shaded) {
        CGRect reach = shadeReach(&shade, m), seen = CGRectIntersection(reach, clip);
        if (!CGRectContainsRect(clip, reach)) uncut = NO;
        device = CGRectIsNull(seen) || CGRectIsEmpty(seen) ? device : CGRectIsNull(device) || CGRectIsEmpty(device) ? seen : CGRectUnion(device, seen);
    }
    CALayer *small[32], **children = sublayersOf(sublayers, count, small, 32);

    NSUInteger h = 0x7a1d;
    if (shaded) h = shadeSignature(h, &shade);
    h = mix(h, (NSUInteger) GET(contents, layer.contents));
    h = mixFloat(h, p.opacity);
    h = mix(h, colorSignature(GET(backgroundColor, layer.backgroundColor)));
    h = mix(h, colorSignature(GET(borderColor, layer.borderColor)));
    h = mixFloat(h, GET(borderWidth, layer.borderWidth));
    h = mixFloat(h, GET(cornerRadius, layer.cornerRadius));
    h = mix(h, GET(maskedCorners, layer.maskedCorners));
    h = mix(h, masks);
    h = mix(h, (NSUInteger) GET(contentsGravity, layer.contentsGravity));
    h = mixFloat(h, GET(contentsScale, layer.contentsScale));
    CGRect part = GET(contentsRect, layer.contentsRect);
    h = mixFloat(mixFloat(mixFloat(mixFloat(h, part.origin.x), part.origin.y), part.size.width), part.size.height);
    if (I_contents(layer) != nil) { part = [layer contentsCenter]; h = mixFloat(mixFloat(mixFloat(mixFloat(h, part.origin.x), part.origin.y), part.size.width), part.size.height); }
    h = mixFloat(mixFloat(mixFloat(mixFloat(h, m.a), m.b), m.c), m.d);
    h = mix(mix(h, (NSUInteger) GET(minificationFilter, layer.minificationFilter)), (NSUInteger) GET(magnificationFilter, layer.magnificationFilter));
    // A layer that covers its whole clip before and after a move keeps its rectangle: the place counts as well, where one can see it.
    BOOL placed = I_contents(layer) != nil || c->asked || c->ownContents || I_borderWidth(layer) > 0 || I_cornerRadius(layer) > 0; // (compared below)
    CGRect shape;
    if (I_contents(layer) == nil && shapeRect(layer, &shape, NO)) {
        h = mixFloat(mixFloat(mixFloat(mixFloat(h, shape.origin.x), shape.origin.y), shape.size.width), shape.size.height);
        h = mixFloat(mix(mix(h, colorSignature([layer fillColor])), colorSignature([layer strokeColor])), [layer lineWidth]);
        placed = YES;
    }
    NSUInteger order = count;
    for (NSUInteger i = 0; i < count; i++) {
        order = mix(order, (NSUInteger) children[i]);
        if (I_zPosition(children[i]) != 0) order = mixFloat(order, I_zPosition(children[i]));
    }
    h = mix(h, placed);
    if (s->gain != 1) h = mixFloat(h, s->gain);
    if (!p.still && [[layer animationKeys] count] > 0) h = mixFloat(h, time); // changes every frame
    if (particles) h = mixFloat(h, time);

    LBRecord *old = recordAt(s->records, s->room, layer);
    BOOL known = old->layer != NULL;
    uintptr_t version = [layer _lbContentsVersion];
    // Every dirty rectangle comes with a new version, so there is one to take only then.
    CGRect dirty = !known || old->contentsVersion != version ? [layer _lbTakeContentsDirtyRect] : CGRectNull;
    LBRecord record = {.layer = layer, .rect = device, .signature = h, .order = order, .contentsVersion = version, .frame = s->frame,
                       .previousContentsVersion = known ? old->contentsVersion : version,
                       .contentsDirty = !known ? CGRectInfinite : dirty, .evaluated = s->frame, .first = (unsigned) s->nowCount, .count = 1, .parent = parent, .clip = clip, .parentOpacity = parentOpacity, .gain = s->gain, .placed = placed, .tx = m.tx, .ty = m.ty, .rclip = CGRectNull, .listClip = CGRectNull};
    if (known) { record.listed = old->listed; record.listGain = old->listGain; record.quad0 = old->quad0; record.quad1 = old->quad1; record.rclip = old->rclip; record.rclipRadius = old->rclipRadius; record.listOpacity = old->listOpacity; record.flipped = old->flipped; record.px = old->px; record.py = old->py; record.listClip = old->listClip; }
    noteMeasured(s, layer);
    BOOL changed = forced, reordered = NO;
    if (!known) changed = YES;
    else {
        reordered = old->order != order;
        BOOL same = old->signature == h && nearRect(old->rect, device) && (!placed || (fabs(old->tx - m.tx) < 0.001 && fabs(old->ty - m.ty) < 0.001));
        if (same && old->contentsVersion != version && !CGRectIsInfinite(dirty) && !CGRectIsNull(dirty)) {
            // Only part of the contents was drawn again. Taken both ways up: a view's coordinates may run the other way.
            CGRect b = p.bounds, mirrored = CGRectMake(dirty.origin.x, 2 * b.origin.y + b.size.height - CGRectGetMaxY(dirty), dirty.size.width, dirty.size.height);
            CGRect both = CGRectOffset(CGRectUnion(dirty, mirrored), -b.origin.x, -b.origin.y);
            lbDamageAdd(damage, CGRectIntersection(CGRectApplyAffineTransform(both, m), device));
        } else if (!same || old->contentsVersion != version) {
            changed = YES;
            lbDamageAdd(damage, old->rect);
        }
    }
    if (changed) lbDamageAdd(damage, device);
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_DAMAGE") != NULL;
    if (trace && changed && !forced && !CGRectIsNull(device))
        fprintf(stderr, "LB_DAMAGE %s (%s) %.0fx%.0f at %.0f,%.0f: %s%s%s\n", object_getClassName(layer), [layer delegate] ? object_getClassName([layer delegate]) : "-",
                device.size.width, device.size.height, device.origin.x, device.origin.y, !known ? "new " : "", known && old->signature != h ? "signature " : "",
                known && !CGRectEqualToRect(old->rect, device) ? "moved " : "");
    if (!known && (s->used + 1) * 2 > s->room) { makeRoom(s, s->used + 1); old = recordAt(s->records, s->room, layer); }
    if (!known) s->used++;
    record.subtree = device;
    *old = record; // (children may move the table: looked up again below)

    CGRect subtree = device;
    BOOL outerCut = sCut;
    sCut = NO;
    if (count && !(masks && (CGRectIsNull(device) || CGRectIsEmpty(device)))) {
        CGAffineTransform sub = sublayerPlace(layer, c, &p);
        CGRect childClip = masks ? device : clip;
        for (NSUInteger i = 0; i < count; i++) {
            CGRect covered = measure(s, children[i], time, p.opacity, sub, childClip, damage, forced || reordered, depth + 1, &lively);
            if (!CGRectIsNull(covered)) subtree = CGRectIsNull(subtree) ? covered : CGRectUnion(subtree, covered);
        }
    }
    LBRecord *mine = recordAt(s->records, s->room, layer);
    mine->subtree = subtree;
    mine->whole = uncut && (masks || !sCut);
    sCut = outerCut || !mine->whole;
    mine->count = (unsigned) s->nowCount - mine->first;
    mine->live = lively;
    if (lively) *live = YES;
    if (children != small) free(children);
    return subtree;
}

// While a divider or a window edge is dragged, a layer that costs something to draw and has a picture draws a new one in turns, not at every
// step, as the views do (LBHoldsBack in NSView.m): the channel strips in Logic's inspector and mixer, 4 ms at every step. It stays marked,
// and is drawn when the drag rests at the latest. LB_NO_LAYER_TURNS=1: off.
static BOOL sResizesLive;
static void displayInTurn(CALayer *layer) {
    static struct { CALayer *layer; float cost; double at; } known[512];
    if (!sResizesLive || !pthread_main_np() || !I_needsDisplay(layer)) { [layer displayIfNeeded]; return; }
    size_t slot = ((uintptr_t) layer >> 4) * 0x9E3779B97F4A7C15ull >> 55;
    double now = CACurrentMediaTime();
    BOOL same = known[slot].layer == layer;
    if (same && known[slot].cost >= 0.0002 && layer.contents != nil && now - known[slot].at < fmax(0.06, fmin(0.3, known[slot].cost * 60))) {
        noteTouched(layer); // looked at again in the next frame
        return;
    }
    [layer displayIfNeeded];
    double done = CACurrentMediaTime();
    if (same || done - now >= 0.0002) { known[slot].layer = layer; known[slot].cost = (float) (done - now); known[slot].at = done; }
}
// ---- marked layers that nobody sees (R560) ----
// Logic makes the 128 keys of the piano roll anew at every step of a divider, and 80 of them are above or below the part that shows: their text was
// drawn all the same, 2 ms of every picture. A layer that is cut off entirely stays marked and is drawn when it comes into sight.
// LB_DRAW_UNSEEN=1: all of them at once.
@interface LBUnseenLayer : NSObject { @public CALayer *layer; size_t at; } @end // (belongs to its layer, and takes it out of the list when that goes)
static LBUnseenLayer **sUnseen;
static size_t sUnseenCount, sUnseenRoom;
static pthread_mutex_t sUnseenLock = PTHREAD_MUTEX_INITIALIZER;
static char sUnseenKey;
static void dropUnseen(LBUnseenLayer *u) {
    pthread_mutex_lock(&sUnseenLock);
    if (u->at < sUnseenCount && sUnseen[u->at] == u) {
        sUnseen[u->at] = sUnseen[--sUnseenCount];
        sUnseen[u->at]->at = u->at;
    }
    u->at = SIZE_MAX;
    pthread_mutex_unlock(&sUnseenLock);
}
@implementation LBUnseenLayer
- (void) dealloc { dropUnseen(self); [super dealloc]; }
@end
// Where the sublayers of a layer are and what cuts them off, found once for all of them in a picture.
typedef struct { CALayer *layer; unsigned turn; BOOL unsure, cut; CGAffineTransform sub; CGRect clip; } LBAbove;
static unsigned sAboveTurn = 1;
static LBAbove aboveOf(CALayer *layer, int depth) {
    static LBAbove known[256];
    if (layer == nil || depth > 200) return (LBAbove) {.unsure = layer != nil, .sub = CGAffineTransformIdentity};
    LBAbove *slot = &known[((uintptr_t) layer >> 4) * 0x9E3779B97F4A7C15ull >> 56];
    if (slot->layer == layer && slot->turn == sAboveTurn) return *slot;
    LBAbove a = aboveOf(*(CALayer **) ((char *) (void *) layer + sSuperlayer), depth + 1);
    if (!a.unsure) {
        LBClass own = *classOf(layer), *c = &own;
        LBPlace p;
        if (!placeOf(layer, c, CACurrentMediaTime(), 1, a.sub, &p) || !p.still) a.unsure = YES; // (it moves, or is not shown at all just now)
        else {
            if (GET(masksToBounds, layer.masksToBounds) && !c->transform) {
                CGRect mine = CGRectApplyAffineTransform(CGRectMake(0, 0, p.bounds.size.width, p.bounds.size.height), p.m);
                a.clip = a.cut ? CGRectIntersection(a.clip, mine) : mine;
                a.cut = YES;
            }
            a.sub = sublayerPlace(layer, c, &p);
        }
    }
    a.layer = layer; a.turn = sAboveTurn;
    return *slot = a;
}
static BOOL outOfSight(CALayer *layer) {
    LBAbove a = aboveOf(*(CALayer **) ((char *) (void *) layer + sSuperlayer), 0);
    if (a.unsure || !a.cut) return NO;
    LBClass own = *classOf(layer), *c = &own;
    LBPlace p;
    if (!placeOf(layer, c, CACurrentMediaTime(), 1, a.sub, &p) || !p.still || !isfinite(p.bounds.size.width) || !isfinite(p.bounds.size.height)) return NO;
    // (a picture may reach beyond its layer)
    CGRect r = CGRectApplyAffineTransform(CGRectMake(-32, -32, p.bounds.size.width + 64, p.bounds.size.height + 64), p.m);
    return CGRectIsNull(a.clip) || !CGRectIntersectsRect(r, a.clip);
}
static BOOL waitsUnseen(CALayer *layer) {
    static int off = -1;
    if (off < 0) off = getenv("LB_DRAW_UNSEEN") != NULL;
    if (off || !pthread_main_np() || !outOfSight(layer)) return NO;
    LBUnseenLayer *u = objc_getAssociatedObject(layer, &sUnseenKey);
    if (u == nil) {
        u = [[LBUnseenLayer alloc] init];
        u->layer = layer; u->at = SIZE_MAX;
        objc_setAssociatedObject(layer, &sUnseenKey, u, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [u release];
    }
    if (u->at == SIZE_MAX) {
        pthread_mutex_lock(&sUnseenLock);
        if (sUnseenCount == sUnseenRoom) sUnseen = realloc(sUnseen, (sUnseenRoom = sUnseenRoom ? sUnseenRoom * 2 : 256) * sizeof *sUnseen);
        u->at = sUnseenCount; sUnseen[sUnseenCount++] = u;
        pthread_mutex_unlock(&sUnseenLock);
    }
    return YES;
}
static void lookAtUnseen(void) { // before a picture: those that came into sight are gone through again
    if (++sAboveTurn == 0) sAboveTurn = 1;
    for (size_t i = sUnseenCount; i-- > 0;) {
        if (i >= sUnseenCount) continue;
        LBUnseenLayer *u = sUnseen[i];
        BOOL marked = I_needsDisplay(u->layer);
        if (marked && outOfSight(u->layer)) continue;
        if (marked) noteTouched(u->layer);
        dropUnseen(u);
    }
}
static void displayTree(LBFastRenderState *s, CALayer *layer) {
    if (sReuse) { // (drawing below may touch layers: a mark made now is a later one)
        const LBRecord *known = recordAt(s->records, s->room, layer);
        if (known->layer != NULL && !known->live && known->frame == s->frame && !touchedSince(layer, s->seen)) return;
    }
    LBClass *c = classOf(layer);
    if (GET(hidden, layer.hidden)) return;
    static int traceDisplays = -1;
    if (traceDisplays < 0) traceDisplays = getenv("LB_TRACE_DISPLAYS") != NULL;
    if (traceDisplays && I_needsDisplay(layer)) {
        CGRect seen = seenOf(layer), b = layer.bounds;
        double t = CACurrentMediaTime();
        displayInTurn(layer);
        fprintf(stderr, "LB_DISPLAYS %s of %s in %s %.0fx%.0f seen %.0fx%.0f contents %d took %.0f us\n", object_getClassName(layer), layer.delegate ? object_getClassName(layer.delegate) : "-", layer.superlayer ? object_getClassName(layer.superlayer) : "-", b.size.width, b.size.height,
                CGRectIsNull(seen) ? -1 : seen.size.width, CGRectIsNull(seen) ? -1 : seen.size.height, layer.contents != nil, (CACurrentMediaTime() - t) * 1e6);
    } else
    if (c->displays || (I_needsDisplay(layer) && !waitsUnseen(layer))) displayInTurn(layer);
    // Kept while its sublayers draw: drawing code may give the layer other ones.
    NSArray *sublayers = [GET(sublayers, layer.sublayers) retain];
    for (NSUInteger i = 0, n = [sublayers count]; i < n; i++) displayTree(s, [sublayers objectAtIndex: i]);
    [sublayers release];
}

static ptrdiff_t sRootLayer;
static char sStateKey;
static LBFastRenderState *stateOf(id renderer) {
    LBFastRenderState *s = objc_getAssociatedObject(renderer, &sStateKey);
    if (s == nil) {
        s = [[LBFastRenderState alloc] init];
        makeRoom(s, 512);
        s->textures = [[NSMapTable mapTableWithKeyOptions: NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality valueOptions: NSPointerFunctionsStrongMemory] retain];
        objc_setAssociatedObject(renderer, &sStateKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [s release];
    }
    return s;
}

static BOOL softDamage(id self, SEL cmd, LBDamage *result, CGFloat scale, CGSize size, BOOL full) {
    static int always = -1, perf;
    if (always < 0) { always = getenv("LB_FULL_DAMAGE") != NULL; perf = getenv("LB_PERF") != NULL; }
    CALayer *root = *(CALayer **) ((char *) (void *) self + sRootLayer);
    CFAbsoluteTime t0 = perf ? CFAbsoluteTimeGetCurrent() : 0;
    LBFastRenderState *s = stateOf(self);
    uint64_t seen = beginEpoch(); // what is touched from here on is looked at again in the next frame
    [root layoutIfNeeded];
    CFAbsoluteTime t1 = perf ? CFAbsoluteTimeGetCurrent() : 0;
    static int turns = -1;
    static signed char (*resizesLive)(id, SEL);
    if (turns < 0) {
        Method m = class_getClassMethod(objc_getClass("NSView"), sel_registerName("_lbResizesLive"));
        resizesLive = m ? (signed char (*)(id, SEL)) method_getImplementation(m) : NULL;
        turns = m != NULL && getenv("LB_NO_LAYER_TURNS") == NULL;
    }
    sResizesLive = turns && pthread_main_np() && resizesLive(nil, NULL);
    if (sPartCount && root != nil && pthread_main_np()) lookAtParts(root);
    if (pthread_main_np()) lookAtUnseen();
    if (root != nil) displayTree(s, root);
    CFAbsoluteTime t2 = perf ? CFAbsoluteTimeGetCurrent() : 0;
    s->frame++;
    CALayer **list = s->before; size_t listRoom = s->beforeRoom;
    s->before = s->now; s->beforeCount = s->nowCount; s->beforeRoom = s->nowRoom;
    s->now = list; s->nowRoom = listRoom; s->nowCount = 0;
    unsigned long taken = sTaken;
    BOOL live = NO;
    CFTimeInterval time = s->time = CACurrentMediaTime();
    CGRect target = CGRectMake(0, 0, size.width, size.height);
    LBDamage damage = {.count = 0};
    s->gain = 1;
    if (root != nil) measure(s, root, time, 1.0, CGAffineTransformMakeScale(scale, scale), target, &damage, NO, 0, &live);
    s->seen = seen;
    static int check = -1;
    if (check < 0) check = getenv("LB_VERIFY_RENDER") != NULL;
    if (check && root != nil && sReuse) { // the records taken over, against those of every layer measured anew
        static unsigned wrong, passes;
        LBFastRenderState *anew = [[LBFastRenderState alloc] init];
        makeRoom(anew, s->used); anew->frame = 1; anew->gain = 1;
        LBDamage unused = {.count = 0};
        BOOL any = NO;
        sReuse = NO; measure(anew, root, time, 1.0, CGAffineTransformMakeScale(scale, scale), target, &unused, NO, 0, &any); sReuse = YES;
        size_t bad = 0;
        for (size_t i = 0; i < anew->room; i++) {
            const LBRecord *a = &anew->records[i];
            if (a->layer == NULL) continue;
            const LBRecord *b = recordAt(s->records, s->room, a->layer);
            if (b->layer != NULL && b->frame == s->frame && (b->live || (b->signature == a->signature && b->order == a->order && b->contentsVersion == a->contentsVersion && nearRect(a->rect, b->rect)))) continue;
            if (bad++ < 3 && wrong < 20) fprintf(stderr, "LB_VERIFY measure: %s %p in %s in %s, %.17g,%.17g %.17gx%.17g / %.17g,%.17g %.17gx%.17g (%s) %s\n", object_getClassName(a->layer), a->layer,
                a->layer.superlayer ? object_getClassName(a->layer.superlayer) : "-", a->layer.superlayer.superlayer ? object_getClassName(a->layer.superlayer.superlayer) : "-",
                a->rect.origin.x, a->rect.origin.y, a->rect.size.width, a->rect.size.height, b->rect.origin.x, b->rect.origin.y, b->rect.size.width, b->rect.size.height, [a->layer delegate] ? object_getClassName([a->layer delegate]) : "-",
                b->layer == NULL ? "missing" : b->frame != s->frame ? "old" : b->signature != a->signature ? "signature" : b->order != a->order ? "order" : b->contentsVersion != a->contentsVersion ? "contents" : "place");
        }
        if (bad) wrong++;
        if (bad || ++passes % 200 == 0) fprintf(stderr, "LB_VERIFY measure: %zu of %zu layers differ (%u frames with differences)\n", bad, anew->used, wrong);
        [anew release];
    }
    // Layers that were drawn last time and are gone (removed, hidden, transparent).
    size_t gone = 0;
    if (s->nowCount != s->used) for (size_t i = 0; i < s->room; i++) // (all of them there: nothing to look for)
        if (s->records[i].layer != NULL && s->records[i].frame != s->frame) { lbDamageAdd(&damage, s->records[i].rect); s->records[i].layer = (CALayer *) 1; gone++; }
    if (gone) { // made again without them
        LBRecord *old = s->records;
        size_t room = s->room;
        s->records = calloc(room, sizeof(*old));
        for (size_t i = 0; i < room; i++) if ((uintptr_t) old[i].layer > 1) *recordAt(s->records, room, old[i].layer) = old[i];
        free(old);
        s->used -= gone;
    }
    if (perf) fprintf(stderr, "LB_PERF damage: layout %.1fms display %.1fms measure %.1fms (%zu layers, %lu taken over)\n", (t1 - t0) * 1000, (t2 - t1) * 1000, (CFAbsoluteTimeGetCurrent() - t2) * 1000, s->used, sTaken - taken);
    result->count = 0;
    if (full || always) { result->rects[result->count++] = target; return YES; }
    for (int i = 0; i < damage.count; i++) { // whole pixels, with one pixel more for antialiased edges
        CGRect r = CGRectIntersection(CGRectInset(CGRectIntegral(damage.rects[i]), -1, -1), target);
        if (!CGRectIsNull(r) && !CGRectIsEmpty(r)) result->rects[result->count++] = r;
    }
    return result->count > 0;
}

// ---- the quads (lbGpuLayer) ---------------------------------------------------------------------------------------------
typedef struct {
    uint64_t tex;
    float m[6], uv[4], color[4], clip[4], shape[4], rclip[4];
    float shapeRadius, border, rclipRadius;
    uint32_t flags;
} LBGpuQuad;
static size_t (*sBytesPerRow)(id), (*sWidthOf)(id), (*sHeightOf)(id);
static const void *(*sPixels)(id);
static uint32_t (*sBitmapInfo)(id);
typedef struct { NSMutableData *quads; LBFastRenderState *state; CFTimeInterval time; BOOL all, reuse, check; NSMutableData *places; float gain; } LBPass;
// Where a quad lies before it is put on whole pixels, for moving it: 0: nothing is, 1: its corner (e[0], e[1]), 2: more than that (it is made
// anew), 3: its four edges.
typedef struct { double e[4]; int kind; } LBQuadPlace;
static void addQuad(LBPass *pass, const LBGpuQuad *q, int kind, double a, double b, double c, double d) {
    [pass->quads appendBytes: q length: sizeof *q];
    if (pass->gain != 1) { LBGpuQuad *last = (LBGpuQuad *) ((char *) [pass->quads mutableBytes] + [pass->quads length]) - 1; for (int i = 0; i < 3; i++) last->color[i] *= pass->gain; }
    if (pass->places == nil) return;
    LBQuadPlace p = {{a, b, c, d}, kind};
    [pass->places appendBytes: &p length: sizeof p];
}
// (Half a pixel, to the last bits of the sums, always goes the same way: a quad that was moved to a place lies where one made there does.)
static double onPixel(double v) { return floor(v + 0.5 + 1.0 / 4096); }
static void moveQuad(LBGpuQuad *q, LBQuadPlace *p, CGFloat x, CGFloat y) {
    if (p->kind == 1) {
        q->m[4] += onPixel(p->e[0] + x) - onPixel(p->e[0]); q->m[5] += onPixel(p->e[1] + y) - onPixel(p->e[1]);
        p->e[0] += x; p->e[1] += y;
    } else if (p->kind == 3) {
        p->e[0] += x; p->e[2] += x; p->e[1] += y; p->e[3] += y;
        q->m[4] = onPixel(p->e[0]); q->m[5] = onPixel(p->e[1]); q->m[0] = onPixel(p->e[2]) - onPixel(p->e[0]); q->m[3] = onPixel(p->e[3]) - onPixel(p->e[1]);
    } else { q->m[4] += x; q->m[5] += y; }
}
static BOOL movable(const LBQuadPlace *p, size_t n) { for (size_t i = 0; i < n; i++) if (p[i].kind == 2) return NO; else if (p[i].kind == 3 && (onPixel(p[i].e[2]) <= onPixel(p[i].e[0]) || onPixel(p[i].e[3]) <= onPixel(p[i].e[1]))) return NO; return YES; }

static void colorOut(CGColorRef color, CGFloat opacity, float out[4]) {
    out[0] = out[1] = out[2] = out[3] = 0;
    size_t n = color ? CGColorGetNumberOfComponents(color) : 0;
    const CGFloat *c = color ? CGColorGetComponents(color) : NULL;
    if (c == NULL || n < 2) return;
    CGFloat r, g, b, a = c[n - 1] * opacity;
    if (n >= 4) { r = c[0]; g = c[1]; b = c[2]; } else { r = g = b = c[0]; }
    out[0] = r * a; out[1] = g * a; out[2] = b * a; out[3] = a;
}
static void rectOut(CGRect r, float out[4]) { out[0] = CGRectGetMinX(r); out[1] = CGRectGetMinY(r); out[2] = CGRectGetMaxX(r); out[3] = CGRectGetMaxY(r); }
static void place(LBGpuQuad *q, CGPoint origin, CGPoint ex, CGPoint ey) { q->m[0] = ex.x; q->m[1] = ex.y; q->m[2] = ey.x; q->m[3] = ey.y; q->m[4] = origin.x; q->m[5] = origin.y; }
static void placeRect(LBGpuQuad *q, CGAffineTransform m, CGRect r) {
    place(q, CGPointApplyAffineTransform(r.origin, m), CGPointMake(m.a * r.size.width, m.b * r.size.width), CGPointMake(m.c * r.size.height, m.d * r.size.height));
}

// A picture that already has the pixels the GPU takes (the bitmap of a layer that was drawn: device RGB, premultiplied BGRA, no
// mask, its bytes in memory) goes there as it is; drawing it into another bitmap first gave the same bytes.
@interface NSObject (LBFastRenderProvider) - (BOOL) isDirectAccess; - (const void *) bytes; - (NSUInteger) length; @end
static BOOL sendAsIs(uint64_t tex, id image, size_t width, size_t height) {
    static int off = -1;
    static ptrdiff_t mask, provider, decoder;
    static Class plainImage;
    static CGColorSpaceRef device;
    if (off < 0) {
        plainImage = objc_getClass("O2Image");
        Ivar m = plainImage ? class_getInstanceVariable(plainImage, "_mask") : NULL, p = plainImage ? class_getInstanceVariable(plainImage, "_provider") : NULL, d = plainImage ? class_getInstanceVariable(plainImage, "_decoder") : NULL;
        mask = m ? ivar_getOffset(m) : 0; provider = p ? ivar_getOffset(p) : 0; decoder = d ? ivar_getOffset(d) : 0;
        device = CGColorSpaceCreateDeviceRGB();
        off = getenv("LB_NO_DIRECT_IMAGES") != NULL || !m || !p || !d || !device;
    }
    CGImageRef picture = (CGImageRef) image;
    if (off || object_getClass(image) != plainImage || *(id *) ((char *) (void *) image + mask) != nil || *(id *) ((char *) (void *) image + decoder) != nil || CGImageGetBitsPerComponent(picture) != 8 || CGImageGetBitsPerPixel(picture) != 32 ||
        (CGImageGetBitmapInfo(picture) & (kCGBitmapAlphaInfoMask | kCGBitmapByteOrderMask)) != (kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little) ||
        (CGImageGetBitmapInfo(picture) & kCGBitmapFloatComponents) || CGImageGetDecode(picture) != NULL || CGImageIsMask(picture)) return NO;
    CGColorSpaceRef space = CGImageGetColorSpace(picture);
    if (space == NULL || !(space == device || CFEqual(space, device))) return NO;
    id data = *(id *) ((char *) (void *) image + provider);
    size_t row = CGImageGetBytesPerRow(picture);
    if (![data respondsToSelector: @selector(isDirectAccess)] || ![data isDirectAccess] || row < width * 4 || [data length] < row * height || [data bytes] == NULL) return NO;
    static int check = -1;
    if (check < 0) check = getenv("LB_VERIFY_RENDER") != NULL;
    if (check) { // against the picture drawn into a bitmap
        static unsigned pictures, different;
        CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, device, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGContextClearRect(context, CGRectMake(0, 0, width, height));
        CGContextDrawImage(context, CGRectMake(0, 0, width, height), picture);
        const uint8_t *drawn = CGBitmapContextGetData(context), *own = [data bytes];
        size_t bad = 0;
        for (size_t y = 0; drawn && y < height; y++) for (size_t i = 0; i < width * 4; i++) bad += abs(drawn[y * width * 4 + i] - own[y * row + i]) > 1;
        CGContextRelease(context);
        pictures++;
        if (bad) different++;
        if (bad || pictures % 200 == 0) fprintf(stderr, "LB_VERIFY picture %u %zux%zu: %zu bytes differ (%u pictures)\n", pictures, width, height, bad, different);
    }
    sHooks->upload(tex, [data bytes], (uint32_t) width, (uint32_t) height, (uint32_t) row, 0, 0, 0, 0);
    return YES;
}

static uint64_t newTexture(void) {
    static uint64_t made; // never used twice, and never an id of QuartzCore's own list (its tags are 1 to 127) or of Metal (0x7E..)
    return 0x0080000000000000ull | ++made;
}
static LBGpuTextureEntryFast *entryFor(LBFastRenderState *s, id key) {
    LBGpuTextureEntryFast *entry = [s->textures objectForKey: key];
    if (entry == nil) {
        entry = [[LBGpuTextureEntryFast alloc] init];
        entry->id_ = newTexture();
        [s->textures setObject: entry forKey: key];
        [entry release];
    }
    entry->lastFrame = s->gpuFrame;
    return entry;
}

// A view's bitmap of which the pixels `shown` (left, top, right, bottom) are to be seen, mostly of one colour (fast_fill.m): that
// colour and its place, and the parts beside it (up to four), sent to the GPU as small textures. NO: as any other bitmap.
// (A container that fills itself had megabytes sent at every step of a drag, for one colour and the half covered pixels at its edges.)
extern BOOL LBPlainPart(id surface, long *l, long *t, long *r, long *b, uint32_t *pixel);
typedef struct { long plain[4]; uint32_t pixel; int beside[4][4]; uint64_t ids[4]; } LBBeside;
static BOOL besideOf(LBPass *pass, CALayer *layer, id surface, const long shown[4], LBBeside *o) {
    if (sHooks->upload == NULL || (sBitmapInfo(surface) & 0x701F) != (2 | 0x2000)) return NO;
    long all = (shown[2] - shown[0]) * (shown[3] - shown[1]);
    if (shown[2] <= shown[0] || shown[3] <= shown[1] || all < 16384) return NO;
    memcpy(o->plain, shown, sizeof o->plain);
    if (!LBPlainPart(surface, &o->plain[0], &o->plain[1], &o->plain[2], &o->plain[3], &o->pixel)) return NO;
    long *p = o->plain;
    if ((p[2] - p[0]) * (p[3] - p[1]) < all / 2) return NO;
    LBFastRenderState *s = pass->state;
    uintptr_t version = [layer _lbContentsVersion];
    LBGpuTextureEntryFast *entry = entryFor(s, surface);
    int parts[4][4] = {{shown[0], shown[1], shown[2], p[1]}, {shown[0], p[3], shown[2], shown[3]}, {shown[0], p[1], p[0], p[3]}, {p[2], p[1], shown[2], p[3]}};
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_GPU_UPLOADS") != NULL;
    const uint8_t *pixels = sPixels(surface);
    size_t row = sBytesPerRow(surface);
    if (pixels == NULL) return NO;
    for (int i = 0; i < 4; i++) {
        const int *q = parts[i];
        o->ids[i] = 0;
        memcpy(o->beside[i], q, sizeof o->beside[i]);
        if (q[2] <= q[0] || q[3] <= q[1]) { memset(entry->beside[i], 0, sizeof entry->beside[i]); continue; }
        if (entry->besideId[i] == 0) entry->besideId[i] = newTexture();
        o->ids[i] = entry->besideId[i];
        if (entry->besideVersion == version && memcmp(entry->beside[i], q, sizeof entry->beside[i]) == 0) continue;
        sHooks->upload(o->ids[i], pixels + (size_t) q[1] * row + (size_t) q[0] * 4, (uint32_t) (q[2] - q[0]), (uint32_t) (q[3] - q[1]), (uint32_t) row, 0, 0, 0, 0);
        memcpy(entry->beside[i], q, sizeof entry->beside[i]);
        if (trace) fprintf(stderr, "LB_GPU_UPLOAD beside %s (%s) %d,%d %dx%d\n", object_getClassName(layer), [layer delegate] ? object_getClassName([layer delegate]) : "-", q[0], q[1], q[2] - q[0], q[3] - q[1]);
    }
    entry->besideVersion = version;
    return YES;
}

// Makes sure the GPU has the pixels of `image`; the id of its texture (0: none).
// R559: what is copied for the GPU while the layers are listed is copied beside this thread; nothing draws into the bitmaps of views meanwhile (host: lb_gpu.hpp).
static void copyLater(BOOL later) { if (sHooks != NULL && sHooks->upload != NULL) sHooks->upload(later, NULL, 0, 0, 0, 0, 0, 0, 0); }
static uint64_t textureFor(LBPass *pass, CALayer *layer, id image, id key);
static uint64_t textureOf(LBPass *pass, CALayer *layer, id image) { return textureFor(pass, layer, image, [image isKindOfClass: sSurface] ? image : (id) layer); }
static uint64_t textureFor(LBPass *pass, CALayer *layer, id image, id key) {
    if (sHooks->upload == NULL) return 0;
    size_t width = CGImageGetWidth((CGImageRef) image), height = CGImageGetHeight((CGImageRef) image);
    if (width == 0 || height == 0 || width > 16384 || height > 16384) return 0;
    LBFastRenderState *s = pass->state;
    BOOL surface = [image isKindOfClass: sSurface];
    uintptr_t version = surface ? [layer _lbContentsVersion] : 0;
    // (key: a view's backing surface has its own texture, as the picture of a particle; any other picture uses one texture per layer.)
    LBGpuTextureEntryFast *entry = entryFor(s, key);
    BOOL fresh = entry->width != width || entry->height != height;
    if (!surface && !fresh && entry->image == image) return entry->id_;
    if (surface && !fresh && entry->version == version) return entry->id_;
    if (!surface && entry->image != image) { [entry->image release]; entry->image = [image retain]; }
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_GPU_UPLOADS") != NULL;
    const char *owner = trace && [layer delegate] ? object_getClassName([layer delegate]) : "-";
    // premultiplied first, 32 bit little endian: kO2ImageAlphaPremultipliedFirst | kO2BitmapByteOrder32Little
    if (surface && (sBitmapInfo(image) & 0x701F) == (2 | 0x2000) && sPixels(image) != NULL) {
        int32_t x = 0, y = 0, w = 0, h = 0;
        const LBRecord *record = recordAt(s->records, s->room, layer);
        if (record->layer == NULL) record = NULL;
        // Only the part drawn again since the version the GPU has, when that is known.
        if (!fresh && record && record->previousContentsVersion == entry->version && record->contentsVersion == version && !CGRectIsNull(record->contentsDirty) && !CGRectIsInfinite(record->contentsDirty)) {
            LBClass own = *classOf(layer), *c = &own;
            CGRect bounds = GET(bounds, layer.bounds), frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
            [layer _contentsForRendering: &frame];
            if (sPartCount) partPlace(layer, &frame);
            if (frame.size.width > 0 && frame.size.height > 0) {
                CGFloat sx = width / frame.size.width, sy = height / frame.size.height;
                CGRect d = record->contentsDirty, mirrored = CGRectMake(d.origin.x, 2 * bounds.origin.y + bounds.size.height - CGRectGetMaxY(d), d.size.width, d.size.height);
                CGRect both = CGRectOffset(CGRectUnion(d, mirrored), -bounds.origin.x, -bounds.origin.y);
                CGFloat left = floor((CGRectGetMinX(both) - frame.origin.x) * sx) - 1, right = ceil((CGRectGetMaxX(both) - frame.origin.x) * sx) + 1;
                CGFloat top = floor((CGRectGetMaxY(frame) - CGRectGetMaxY(both)) * sy) - 1, bottom = ceil((CGRectGetMaxY(frame) - CGRectGetMinY(both)) * sy) + 1;
                CGFloat top2 = floor((CGRectGetMinY(both) - frame.origin.y) * sy) - 1, bottom2 = ceil((CGRectGetMaxY(both) - frame.origin.y) * sy) + 1;
                // (Which way up is not known here. A strip near one end and its mirror image at the other: two strips, not all between them.)
                if (MIN(bottom, bottom2) < MAX(top, top2)) {
                    CGFloat l = MAX(0, left), r = MIN(width, right), u0 = MAX(0, MIN(top, top2)), u1 = MIN(height, MIN(bottom, bottom2)), v0 = MAX(0, MAX(top, top2)), v1 = MIN(height, MAX(bottom, bottom2));
                    if (r > l && u1 > u0) sHooks->upload(entry->id_, sPixels(image), (uint32_t) width, (uint32_t) height, (uint32_t) sBytesPerRow(image), (int32_t) l, (int32_t) u0, (int32_t) (r - l), (int32_t) (u1 - u0));
                    if (r > l && v1 > v0) sHooks->upload(entry->id_, sPixels(image), (uint32_t) width, (uint32_t) height, (uint32_t) sBytesPerRow(image), (int32_t) l, (int32_t) v0, (int32_t) (r - l), (int32_t) (v1 - v0));
                    entry->version = version;
                    return entry->id_;
                }
                left = MAX(0, left); top = MAX(0, MIN(top, top2)); right = MIN(width, right); bottom = MIN(height, MAX(bottom, bottom2));
                if (!(right > left && bottom > top)) { entry->version = version; return entry->id_; }
                x = (int32_t) left; y = (int32_t) top; w = (int32_t) (right - left); h = (int32_t) (bottom - top);
            }
        }
        sHooks->upload(entry->id_, sPixels(image), (uint32_t) width, (uint32_t) height, (uint32_t) sBytesPerRow(image), x, y, w, h);
        if (trace) fprintf(stderr, "LB_GPU_UPLOAD surface %s (%s) %zux%zu part %d,%d %dx%d%s\n", object_getClassName(layer), owner, width, height, x, y, w, h, fresh ? " new" : "");
    } else if (copyLater(NO), sendAsIs(entry->id_, image, width, height)) { // (these pixels go at once)
        copyLater(YES);
        if (trace) fprintf(stderr, "LB_GPU_UPLOAD image %s (%s) %zux%zu %s%s as it is\n", object_getClassName(layer), owner, width, height, object_getClassName(image), fresh ? " new" : "");
    } else {
        if (trace) fprintf(stderr, "LB_GPU_UPLOAD image %s (%s) %zux%zu %s%s\n", object_getClassName(layer), owner, width, height, object_getClassName(image), fresh ? " new" : "");
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB(); // any other picture: once, as premultiplied BGRA
        CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGColorSpaceRelease(rgb);
        if (context == NULL) { copyLater(YES); return 0; }
        CGContextClearRect(context, CGRectMake(0, 0, width, height));
        CGContextDrawImage(context, CGRectMake(0, 0, width, height), (CGImageRef) image);
        const void *bytes = CGBitmapContextGetData(context);
        if (bytes != NULL) sHooks->upload(entry->id_, bytes, (uint32_t) width, (uint32_t) height, (uint32_t) width * 4, 0, 0, 0, 0);
        CGContextRelease(context);
        copyLater(YES);
    }
    entry->version = version; entry->width = width; entry->height = height;
    return entry->id_;
}

// R585: a background colour made of a pattern (+colorWithPatternImage:). It was filled with its components, which are white (Logic's step sequencer shows
// how likely a step plays with such a layer). One texture holds several of the pattern's cells; it is laid out from the layer's origin.
@interface NSObject (LBPattern) - (CGRect) bounds; - (CGAffineTransform) matrix; - (CGFloat) xstep; - (CGFloat) ystep; - (void) drawInContext: (CGContextRef) context; @end
@interface LBPatternPicture : NSObject { @public CGFloat unit; CGSize cell; size_t width, height; NSMutableData *pixels; } @end
@implementation LBPatternPicture
- (void) dealloc { [pixels release]; [super dealloc]; }
@end
static LBPatternPicture *pictureOfPattern(id pattern, CGFloat unit) {
    static char madeKey;
    LBPatternPicture *made = objc_getAssociatedObject(pattern, &madeKey);
    if (made != nil && made->unit == unit) return made->width > 0 ? made : nil;
    made = [[[LBPatternPicture alloc] init] autorelease];
    made->unit = unit;
    objc_setAssociatedObject(pattern, &madeKey, made, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGAffineTransform m = [pattern matrix];
    CGRect bounds = [pattern bounds];
    CGFloat x = fabs([pattern xstep] * m.a), y = fabs([pattern ystep] * m.d); // (a turned pattern: as if it were not turned)
    if (!(x * unit >= 1 && y * unit >= 1 && x * unit <= 4096 && y * unit <= 4096)) return nil;
    size_t w = (size_t) round(x * unit), h = (size_t) round(y * unit), across = MAX(1, 256 / w), down = MAX(1, 256 / h), row = w * across * 4;
    NSMutableData *pixels = [NSMutableData dataWithLength: row * h * down];
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate([pixels mutableBytes], w, h, 8, row, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    if (context == NULL) return nil;
    CGContextScaleCTM(context, w / x * fabs(m.a), h / y * fabs(m.d));
    CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
    [pattern drawInContext: context];
    CGContextRelease(context);
    char *to = [pixels mutableBytes];
    for (size_t j = 0; j < h; j++) for (size_t i = 1; i < across; i++) memcpy(to + j * row + i * w * 4, to + j * row, w * 4);
    for (size_t j = 1; j < down; j++) memcpy(to + j * h * row, to, h * row);
    made->pixels = [pixels retain]; made->width = w * across; made->height = h * down;
    made->cell = CGSizeMake(made->width / unit, made->height / unit);
    return made;
}
static void fillPattern(LBPass *pass, const LBGpuQuad *base, id pattern, CGAffineTransform m, CGRect local, CGRect device, CGRect clip, CGFloat unit, CGFloat radius, CGFloat opacity, BOOL flipped) {
    LBPatternPicture *picture = sHooks->upload != NULL && unit > 0 ? pictureOfPattern(pattern, unit) : nil;
    if (picture == nil) return;
    LBGpuTextureEntryFast *entry = entryFor(pass->state, picture);
    if (entry->image != picture) {
        [entry->image release]; entry->image = [picture retain];
        sHooks->upload(entry->id_, [picture->pixels bytes], (uint32_t) picture->width, (uint32_t) picture->height, (uint32_t) picture->width * 4, 0, 0, 0, 0);
        entry->width = picture->width; entry->height = picture->height;
    }
    CGSize size = picture->cell;
    CGPoint moved = CGPointZero;
    if (m.b == 0 && m.c == 0) { CGPoint o = CGPointApplyAffineTransform(CGPointZero, m); moved = CGPointMake(onPixel(o.x) - o.x, onPixel(o.y) - o.y); } // its pixels on those of the screen
    for (CGFloat y = 0; y < local.size.height; y += size.height) for (CGFloat x = 0; x < local.size.width; x += size.width) {
        CGRect r = CGRectMake(x, y, size.width, size.height);
        if (!CGRectIntersectsRect(CGRectInset(CGRectApplyAffineTransform(r, m), -1, -1), clip)) continue;
        LBGpuQuad q = *base;
        q.tex = entry->id_; q.uv[2] = q.uv[3] = 1;
        CGPoint o = CGPointApplyAffineTransform(CGPointMake(x, flipped ? y : y + size.height), m);
        CGFloat vy = flipped ? size.height : -size.height;
        place(&q, CGPointMake(o.x + moved.x, o.y + moved.y), CGPointMake(m.a * size.width, m.b * size.width), CGPointMake(m.c * vy, m.d * vy));
        q.color[0] = q.color[1] = q.color[2] = q.color[3] = opacity;
        rectOut(CGRectIntersection(clip, device), q.clip);
        if (radius > 0) { q.flags |= 2; rectOut(device, q.shape); q.shapeRadius = radius; }
        addQuad(pass, &q, 2, 0, 0, 0, 0);
    }
}

static BOOL isPicture(id object) { static CFTypeID type; if (type == 0) type = CGImageGetTypeID(); return CFGetTypeID((CFTypeRef) object) == type; }

// An NSImage that companion/layer_image.m left as it is: the bitmap AppKit makes of it for this size, as QuartzCore's code did.
static id pictureOf(CALayer *layer, id contents, CGSize size) {
    static char madeKey;
    if (![contents respondsToSelector: @selector(CGImageForProposedRect:context:hints:)]) return nil;
    NSArray *kept = objc_getAssociatedObject(contents, &madeKey);
    NSValue *wanted = [NSValue valueWithBytes: &size objCType: @encode(CGSize)];
    if (kept != nil && [[kept objectAtIndex: 0] isEqual: wanted]) return [kept objectAtIndex: 1];
    __block CGRect proposed = CGRectMake(0, 0, size.width, size.height);
    __block id made = nil;
    void (^make)(void) = ^{ made = ((id (*)(id, SEL, CGRect *, id, id)) objc_msgSend)(contents, @selector(CGImageForProposedRect:context:hints:), (CGRect *) &proposed, nil, nil); };
    id owner = [layer delegate], appearance = [owner respondsToSelector: @selector(effectiveAppearance)] ? [owner performSelector: @selector(effectiveAppearance)] : nil;
    if ([appearance respondsToSelector: @selector(performAsCurrentDrawingAppearance:)]) ((void (*)(id, SEL, id)) objc_msgSend)(appearance, @selector(performAsCurrentDrawingAppearance:), (id) make);
    else make();
    if (made != nil) objc_setAssociatedObject(contents, &madeKey, [NSArray arrayWithObjects: wanted, made, nil], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return made;
}

// Whether a picture's pixels are those of its place on screen: bitmaps are made a begun pixel larger; one that is smaller by more than half a pixel is stretched.
static BOOL pixelForPixel(double pixels, double place) { place = fabs(place); return pixels - place < 1 && place - pixels <= 0.5; }
extern Class LBTintLayer; extern id LBTintedPicture(id layer, id tint, id picture); // tint_layer.m
static void listOne(LBPass *pass, CALayer *layer, CGFloat parentOpacity, BOOL flipped, CGAffineTransform parent, CGRect clip, CGRect rclip, CGFloat rclipRadius, int depth);
static void listLayer(LBPass *pass, CALayer *layer, CGFloat parentOpacity, BOOL flipped, CGAffineTransform parent, CGRect clip, CGRect rclip, CGFloat rclipRadius, int depth) {
    if (I_filters(layer) == nil) { listOne(pass, layer, parentOpacity, flipped, parent, clip, rclip, rclipRadius, depth); return; }
    float outer = pass->gain, gain; CGAffineTransform place;
    LBFilterEffect(I_filters(layer), &place, &gain);
    pass->gain *= gain;
    listOne(pass, layer, parentOpacity, flipped, parent, clip, rclip, rclipRadius, depth);
    pass->gain = outer;
}
// The particles of a layer, as they were measured for this picture.
static void listParticles(LBPass *pass, CALayer *layer, const LBGpuQuad *base, CGAffineTransform m, CGPoint origin, CGFloat opacity, BOOL flipped) {
    LBParticles *p = objc_getAssociatedObject(layer, &sParticlesKey);
    if (p == nil || p->count == 0) return;
    NSString *mode = [(id) layer renderMode];
    BOOL adds = [mode isEqualToString: @"additive"], youngest = [mode isEqualToString: @"oldestLast"];
    double larger = off(layer, "scale");
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_PARTICLES") != NULL;
    for (size_t n = 0; n < p->count; n++) {
        const LBParticle *q = &p->at[youngest ? p->count - 1 - n : n];
        const LBCell *c = &p->cells[q->cell];
        double scale = MAX(0, q->scale) * larger, w = c->wide * scale, h = c->high * scale, a = MIN(1, MAX(0, q->color[3])) * opacity, cs = cos(q->angle), sn = sin(q->angle);
        if (w < 0.01 || h < 0.01 || a <= 0) continue;
        LBGpuQuad one = *base;
        one.tex = textureFor(pass, layer, c->contents, c->contents);
        if (one.tex == 0) continue;
        one.uv[0] = CGRectGetMinX(c->part); one.uv[2] = CGRectGetMaxX(c->part);
        one.uv[1] = flipped ? CGRectGetMinY(c->part) : 1 - CGRectGetMaxY(c->part); one.uv[3] = one.uv[1] + c->part.size.height;
        double v = flipped ? h : -h, x = q->x - origin.x, y = q->y - origin.y; // (its first row is its top on screen)
        CGPoint ex = CGPointMake(cs * w, sn * w), ey = CGPointMake(-sn * v, cs * v), o = CGPointApplyAffineTransform(CGPointMake(x - (ex.x + ey.x) / 2, y - (ex.y + ey.y) / 2), m);
        place(&one, o, CGPointMake(m.a * ex.x + m.c * ex.y, m.b * ex.x + m.d * ex.y), CGPointMake(m.a * ey.x + m.c * ey.y, m.b * ey.x + m.d * ey.y));
        for (int i = 0; i < 3; i++) one.color[i] = MIN(1, MAX(0, q->color[i])) * a;
        one.color[3] = adds ? 0 : a;
        if (trace && n == 0) fprintf(stderr, "LB_PARTICLES listed: %g,%g %gx%g colour %g,%g,%g,%g clip %g,%g,%g,%g texture %llx flags %x\n", one.m[4], one.m[5], one.m[0], one.m[3], one.color[0], one.color[1], one.color[2], one.color[3], one.clip[0], one.clip[1], one.clip[2], one.clip[3], (unsigned long long) one.tex, one.flags);
        addQuad(pass, &one, 2, 0, 0, 0, 0);
    }
}
#include "shadows.inc"
// Which corners are round (maskedCorners) when it is not all of them: the rectangle reaches further where none is, so that the round ones there are out of
// sight. (One round corner, or two beside each other. QUIRK: three, or two across, are drawn with all four round.)
static CGRect roundedAt(CGRect r, NSUInteger corners, CGAffineTransform m, CGFloat radius) {
    corners &= 15;
    if (corners == 15 || corners == 0 || radius <= 0 || m.b != 0 || m.c != 0) return r;
    BOOL right = m.a < 0, up = m.d < 0; // (1: least x and y, 2: most x least y, 4: least x most y, 8: most both)
    BOOL lx = corners & 5, mx = corners & 10, ly = corners & 3, my = corners & 12;
    CGFloat l = (right ? mx : lx) ? 0 : radius, h = (right ? lx : mx) ? 0 : radius, b = (up ? my : ly) ? 0 : radius, t = (up ? ly : my) ? 0 : radius;
    return CGRectMake(r.origin.x - l, r.origin.y - b, r.size.width + l + h, r.size.height + b + t);
}
static void listOne(LBPass *pass, CALayer *layer, CGFloat parentOpacity, BOOL flipped, CGAffineTransform parent, CGRect clip, CGRect rclip, CGFloat rclipRadius, int depth) {
    LBClass own = *classOf(layer), *c = &own; // (a copy: the table may change while the sublayers are walked)
    LBPlace p;
    if (depth > 512) return;
    BOOL noted = NO;
    if (!pass->all) { // measured a moment ago: nothing of it in sight
        LBFastRenderState *s = pass->state;
        LBRecord *record = recordAt(s->records, s->room, layer);
        if (record->layer != NULL && (CGRectIsNull(record->subtree) || CGRectIsEmpty(record->subtree))) return;
        // Nothing of it was measured anew since it was listed: the quads it had.
        size_t now = [pass->quads length] / sizeof(LBGpuQuad);
        if (record->layer != NULL && record->frame == s->frame) {
            if (pass->reuse && !record->live && record->listed == s->listing - 1 && record->evaluated <= s->listedFrame && record->listOpacity == parentOpacity && record->listGain == pass->gain && record->flipped == flipped &&
                record->rclipRadius == rclipRadius && (rclipRadius <= 0 || nearRect(record->rclip, rclip)) && record->quad1 * sizeof(LBGpuQuad) <= [s->lastQuads length] &&
                record->first + record->count <= s->nowCount && [s->lastPlaces length] / sizeof(LBQuadPlace) == [s->lastQuads length] / sizeof(LBGpuQuad) &&
                ((record->px == 0 && record->py == 0) || movable((const LBQuadPlace *) [s->lastPlaces bytes] + record->quad0, record->quad1 - record->quad0))) {
                size_t q0 = record->quad0, q1 = record->quad1;
                CGFloat x = record->px, y = record->py;
                CGRect was = record->listClip;
                if (q1 > q0) [pass->quads appendBytes: (const LBGpuQuad *) [s->lastQuads bytes] + q0 length: (q1 - q0) * sizeof(LBGpuQuad)];
                if (q1 > q0 && pass->places != nil) [pass->places appendBytes: (const LBQuadPlace *) [s->lastPlaces bytes] + q0 length: (q1 - q0) * sizeof(LBQuadPlace)];
                BOOL anew = x != 0 || y != 0 || !CGRectEqualToRect(was, clip);
                if (anew && q1 > q0) {
                    float before[4], after[4];
                    rectOut(was, before); rectOut(clip, after);
                    LBGpuQuad *q = (LBGpuQuad *) [pass->quads mutableBytes] + now;
                    LBQuadPlace *at = (LBQuadPlace *) [pass->places mutableBytes] + now;
                    for (size_t i = 0; i < q1 - q0; i++, q++, at++) {
                        if (x != 0 || y != 0) moveQuad(q, at, x, y);
                        if (memcmp(q->clip, before, sizeof before) == 0) memcpy(q->clip, after, sizeof after);
                        else { q->clip[0] += x; q->clip[2] += x; q->clip[1] += y; q->clip[3] += y; }
                        if (q->flags & 2) { q->shape[0] += x; q->shape[2] += x; q->shape[1] += y; q->shape[3] += y; }
                        if (q->flags & 4) { q->rclip[0] += x; q->rclip[2] += x; q->rclip[1] += y; q->rclip[3] += y; }
                    }
                }
                for (unsigned i = record->first, end = record->first + record->count; i < end; i++) {
                    LBRecord *each = recordAt(s->records, s->room, s->now[i]);
                    if (each->listed != s->listing - 1) continue;
                    each->listed = s->listing; each->quad0 = each->quad0 - q0 + now; each->quad1 = each->quad1 - q0 + now;
                    if (anew) { each->listClip = CGRectEqualToRect(each->listClip, was) ? clip : moved(each->listClip, x, y); each->px = each->py = 0; }
                }
                return;
            }
            noted = !pass->check;
            if (noted) record->quad0 = now, record->listGain = pass->gain, record->listOpacity = parentOpacity, record->flipped = flipped, record->rclip = rclip, record->rclipRadius = rclipRadius, record->px = record->py = 0, record->listClip = clip;
        }
    }
    if (LBTintLayer != Nil && own.cls == LBTintLayer) return; // in the picture of its parent
    if (!placeOf(layer, c, pass->time, parentOpacity, parent, &p)) return;
    CGFloat opacity = p.opacity > 1 ? 1 : p.opacity;
    CGAffineTransform m = p.m;
    if (p.flip) flipped = !flipped;
    BOOL masks = GET(masksToBounds, layer.masksToBounds) && !c->transform;
    CGRect local = CGRectMake(0, 0, p.bounds.size.width, p.bounds.size.height), device = CGRectApplyAffineTransform(local, m);
    CGFloat unit = sqrt(fabs(m.a * m.d - m.b * m.c));
    double cornerRadius = GET(cornerRadius, layer.cornerRadius);
    if (!p.still) LBAnimatedNumbers(layer, "cornerRadius", LBNumber, pass->time, &cornerRadius);
    CGFloat radius = (GET(maskedCorners, layer.maskedCorners) != 0 ? cornerRadius : 0) * unit;
    CGRect visible = CGRectIntersection(device, clip);
    BOOL inside = !(CGRectIsNull(visible) || CGRectIsEmpty(visible));
    // (a picture's begun pixels may lie up to one outside, see below)
    BOOL near = inside || (!CGRectIsEmpty(device) && CGRectIntersectsRect(CGRectInset(device, -1, -1), clip));
    static const char *followed = (const char *) -1; // LB_TRACE_LISTED=<class of a view>: what becomes of its layer
    if (followed == (const char *) -1) followed = getenv("LB_TRACE_LISTED");
    BOOL follow = followed != NULL && strcmp(object_getClassName([layer delegate]), followed) == 0;
    if (follow) fprintf(stderr, "LB_LISTED %s device %.1f,%.1f %.1fx%.1f clip %.1f,%.1f %.1fx%.1f near %d opacity %.2f all %d\n", followed, device.origin.x, device.origin.y, device.size.width, device.size.height, clip.origin.x, clip.origin.y, clip.size.width, clip.size.height, near, opacity, pass->all);
    if (masks && !near) return;
    #define LB_LISTED() if (noted) { LBRecord *r = recordAt(pass->state->records, pass->state->room, layer); r->listed = pass->state->listing; r->quad1 = [pass->quads length] / sizeof(LBGpuQuad); }
    LBGpuQuad base;
    memset(&base, 0, sizeof base);
    rectOut(clip, base.clip);
    if (rclipRadius > 0) { base.flags |= 4; rectOut(rclip, base.rclip); base.rclipRadius = rclipRadius; }

    NSUInteger corners = GET(maskedCorners, layer.maskedCorners);
    LBShade shade;
    if (!c->transform && shadeOf(layer, &p, pass->time, masks, &shade)) {
        CGRect reach = CGRectIntersection(shadeReach(&shade, m), clip);
        if (!CGRectIsNull(reach) && !CGRectIsEmpty(reach)) listShade(pass, layer, &base, &shade, m, unit, radius / unit, opacity, flipped);
    }
    if (!c->transform && near) {
        CGColorRef background = GET(backgroundColor, layer.backgroundColor);
        if (!p.still) background = LBAnimatedColor(layer, "backgroundColor", pass->time, background);
        if (background != NULL && CGColorGetPattern(background) != NULL) {
            if (inside) fillPattern(pass, &base, (id) CGColorGetPattern(background), m, local, device, clip, unit, radius, opacity, flipped);
        } else if (background != NULL && CGColorGetAlpha(background) > 0) {
            LBGpuQuad q = base;
            placeRect(&q, m, local);
            colorOut(background, opacity, q.color);
            q.uv[2] = q.uv[3] = 1;
            if (radius > 0) { q.flags |= 2; rectOut(roundedAt(device, corners, m, radius), q.shape); q.shapeRadius = radius; }
            else if (m.b != 0 || m.c != 0) q.flags |= 8; // turned: smooth edges (lb_gpu.hpp)
            addQuad(pass, &q, 0, 0, 0, 0, 0);
        }
        CGRect rect = local;
        id contents = !(c->asked & 1u << f_contents) && !c->ownContents && I_contents(layer) == nil ? nil : [layer _contentsForRendering: &rect];
        if (!p.still) { id own = I_contents(layer), shown = LBAnimatedObject(layer, "contents", pass->time, own); if (shown != own) contents = shown; }
        if (sPartCount && contents != nil) partPlace(layer, &rect);
        BOOL larger = contents != nil && !CGRectContainsRect(local, rect);
        CGFloat scale = GET(contentsScale, layer.contentsScale);
        if (!(scale > 0)) scale = 1;
        if (contents != nil && [contents respondsToSelector: @selector(_lbGpuTextureId)]) { // already a texture (a presented Metal drawable)
            uint64_t tex = ((uint64_t (*)(id, SEL)) objc_msgSend)(contents, @selector(_lbGpuTextureId));
            size_t pw = ((size_t (*)(id, SEL)) objc_msgSend)(contents, @selector(_lbGpuWidth)), ph = ((size_t (*)(id, SEL)) objc_msgSend)(contents, @selector(_lbGpuHeight));
            rect = contentsRectForGravity(GET(contentsGravity, layer.contentsGravity), rect, CGSizeMake(pw / scale, ph / scale));
            if (tex != 0 && rect.size.width > 0 && rect.size.height > 0) {
                LBGpuQuad q = base;
                q.tex = tex; q.uv[2] = q.uv[3] = 1;
                CGPoint origin = flipped ? rect.origin : CGPointMake(rect.origin.x, CGRectGetMaxY(rect)); // its first row is its top on screen
                CGFloat vy = flipped ? rect.size.height : -rect.size.height;
                place(&q, CGPointApplyAffineTransform(origin, m), CGPointMake(m.a * rect.size.width, m.b * rect.size.width), CGPointMake(m.c * vy, m.d * vy));
                q.color[0] = q.color[1] = q.color[2] = q.color[3] = opacity;
                addQuad(pass, &q, 0, 0, 0, 0, 0);
            }
        } else if (contents != nil && (isPicture(contents) || (contents = pictureOf(layer, contents, rect.size)) != nil)) {
            NSArray *inside = LBTintLayer != Nil ? GET(sublayers, layer.sublayers) : nil;
            if ([inside count] == 1 && object_getClass([inside objectAtIndex: 0]) == LBTintLayer) contents = LBTintedPicture(layer, [inside objectAtIndex: 0], contents);
            size_t pixelsWide = CGImageGetWidth((CGImageRef) contents), pixelsHigh = CGImageGetHeight((CGImageRef) contents);
            LBSliceOfLayer *slice = sliceOfLayer(layer, contents);
            if (slice != nil) { pixelsWide = (size_t) slice->whole[0]; pixelsHigh = (size_t) slice->whole[1]; }
            CGRect part = GET(contentsRect, layer.contentsRect);
            if (!p.still) LBAnimatedNumbers(layer, "contentsRect", LBRectangle, pass->time, &part.origin.x);
            CGSize partSize = CGSizeMake(fabs(part.size.width) * pixelsWide / scale, fabs(part.size.height) * pixelsHigh / scale);
            rect = contentsRectForGravity(GET(contentsGravity, layer.contentsGravity), rect, partSize);
            part = CGRectIntersection(CGRectStandardize(part), CGRectMake(0, 0, 1, 1));
            BOOL some = !CGRectIsNull(part) && part.size.width > 0 && rect.size.width > 0 && rect.size.height > 0;
            LBBeside beside;
            BOOL mostlyPlain = NO;
            uint64_t tex = 0;
            if (some && [contents isKindOfClass: sSurface] && m.b == 0 && m.c == 0 && CGRectEqualToRect(part, CGRectMake(0, 0, 1, 1)) &&
                pixelForPixel(pixelsWide, m.a * rect.size.width) && pixelForPixel(pixelsHigh, m.d * rect.size.height)) {
                // One pixel of it is one on screen. What of it is to be seen: all, or of a larger one the part in the layer (and a pixel around).
                long shown[4] = {0, 0, (long) pixelsWide, (long) pixelsHigh};
                if (larger) {
                    CGRect seen = CGRectIntersection(rect, local);
                    CGFloat sx = pixelsWide / rect.size.width, sy = pixelsHigh / rect.size.height;
                    CGFloat first = flipped ? CGRectGetMinY(seen) - CGRectGetMinY(rect) : CGRectGetMaxY(rect) - CGRectGetMaxY(seen);
                    if (CGRectIsNull(seen)) shown[2] = shown[3] = 0;
                    else {
                        shown[0] = MAX(0, (long) floor((CGRectGetMinX(seen) - CGRectGetMinX(rect)) * sx) - 1); shown[2] = MIN((long) pixelsWide, (long) ceil((CGRectGetMaxX(seen) - CGRectGetMinX(rect)) * sx) + 1);
                        shown[1] = MAX(0, (long) floor(first * sy) - 1); shown[3] = MIN((long) pixelsHigh, (long) ceil((first + seen.size.height) * sy) + 1);
                    }
                }
                mostlyPlain = besideOf(pass, layer, contents, shown, &beside);
            }
            if (some && !mostlyPlain) tex = textureOf(pass, layer, contents);
            if (follow) fprintf(stderr, "LB_LISTED %s contents %zux%zu rect %.1f,%.1f %.1fx%.1f some %d plain %d tex %llu\n", followed, pixelsWide, pixelsHigh, rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, some, mostlyPlain, (unsigned long long) tex);
            if (tex != 0 || mostlyPlain) {
                LBGpuQuad q = base;
                q.tex = tex;
                CGFloat top = flipped ? part.origin.y : 1 - part.origin.y - part.size.height; // v = 0 is the first row, on top on screen
                q.uv[0] = part.origin.x; q.uv[1] = top; q.uv[2] = part.origin.x + part.size.width; q.uv[3] = top + part.size.height;
                CGPoint origin = flipped ? rect.origin : CGPointMake(rect.origin.x, CGRectGetMaxY(rect));
                CGFloat vy = flipped ? rect.size.height : -rect.size.height;
                CGPoint o = CGPointApplyAffineTransform(origin, m), ex = CGPointMake(m.a * rect.size.width, m.b * rect.size.width), ey = CGPointMake(m.c * vy, m.d * vy);
                int kind = 0; double rawX = 0, rawY = 0;
                if (m.b == 0 && m.c == 0 && pixelForPixel(part.size.width * pixelsWide, ex.x) && pixelForPixel(part.size.height * pixelsHigh, ey.y)) {
                    // A picture with the pixels of its place lands on whole pixels, and shows each of its own once: a view of 81 points has one of
                    // 102 pixels at 125 % for its 101.25. Pressed into 101 of them one column was left out - the right side of an "o" in a label, the
                    // bar of a "+". The part that begun pixels add lies where the bitmap has it, away from the origin of the view's coordinates.
                    double wide = round(part.size.width * pixelsWide), high = round(part.size.height * pixelsHigh);
                    kind = 1; rawX = o.x; rawY = flipped ? o.y : o.y + ey.y;
                    o.x = onPixel(o.x); o.y = flipped ? onPixel(o.y) : onPixel(o.y + ey.y) - copysign(high, ey.y);
                    ex.x = copysign(wide, ex.x); ey.y = copysign(high, ey.y);
                    q.flags |= 1;
                } else if ([(rect.size.width * unit > partSize.width * scale ? GET(magnificationFilter, layer.magnificationFilter) : GET(minificationFilter, layer.minificationFilter))
                               isEqualToString: kCAFilterNearest]) q.flags |= 1;
                place(&q, o, ex, ey);
                q.color[0] = q.color[1] = q.color[2] = q.color[3] = opacity;
                if (radius > 0 && masks) { q.flags |= 2; rectOut(roundedAt(device, corners, m, radius), q.shape); q.shapeRadius = radius; }
                // The bitmap of a view being resized reaches beyond it (NSView's LBKeepResized): cut off at the layer's bounds, in whole pixels.
                static int traceLarger = -1;
                if (traceLarger < 0) traceLarger = getenv("LB_TRACE_RESIZE") != NULL;
                if (larger && traceLarger && local.size.height > 1000) fprintf(stderr, "LB_LARGER %s %p local %gx%g frame %g,%g %gx%g pixels %zux%zu flipped %d m %g %g %g %g quad %g,%g %gx%g device %g,%g %gx%g\n", [layer delegate] ? object_getClassName([layer delegate]) + 0 : "-", layer, local.size.width, local.size.height, rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                    pixelsWide, pixelsHigh, flipped, m.a, m.d, m.tx, m.ty, o.x, o.y, ex.x, ey.y, device.origin.x, device.origin.y, device.size.width, device.size.height);
                if (larger) kind = 2;
                if (larger) rectOut(CGRectIntersection(clip, CGRectIntegral(CGRectInset(device, 0.01, 0.01))), q.clip);
                if (slice != nil) { // nine parts at the most: the ends as they are, one column and one row over all that is like them
                    const double wide = pixelsWide, high = pixelsHigh, had[2] = {wide - (slice->to[0] - slice->from[0]), high - (slice->to[1] - slice->from[1])};
                    double at[2][4], of[2][3][2];
                    for (int axis = 0; axis < 2; axis++) {
                        const double a = slice->from[axis], b = slice->to[axis], gap = b - a;
                        at[axis][0] = 0; at[axis][1] = a; at[axis][2] = b; at[axis][3] = axis ? high : wide;
                        of[axis][0][0] = 0; of[axis][0][1] = a; of[axis][1][0] = of[axis][1][1] = a - 0.5; of[axis][2][0] = a; of[axis][2][1] = at[axis][3] - gap;
                    }
                    for (int j = 0; j < 3; j++) for (int i = 0; i < 3; i++) {
                        const double l = at[0][i], r = at[0][i + 1], t = at[1][j], b = at[1][j + 1];
                        if (r <= l || b <= t) continue;
                        LBGpuQuad each = q;
                        place(&each, CGPointMake(o.x + ex.x * l / wide + ey.x * t / high, o.y + ex.y * l / wide + ey.y * t / high), CGPointMake(ex.x * (r - l) / wide, ex.y * (r - l) / wide),
                              CGPointMake(ey.x * (b - t) / high, ey.y * (b - t) / high));
                        each.uv[0] = of[0][i][0] / had[0]; each.uv[2] = of[0][i][1] / had[0]; each.uv[1] = of[1][j][0] / had[1]; each.uv[3] = of[1][j][1] / had[1];
                        addQuad(pass, &each, kind, rawX, rawY, 0, 0);
                    }
                } else if (!mostlyPlain && kind != 1 && !CGRectEqualToRect([layer contentsCenter], CGRectMake(0, 0, 1, 1))) {
                    // contentsCenter: only the middle is stretched, the corners and what is beside them keep their size (they shrink if there is no room).
                    CGRect center = CGRectIntersection([layer contentsCenter], CGRectMake(0, 0, 1, 1));
                    if (CGRectIsNull(center)) center = CGRectMake(0, 0, 1, 1);
                    double low = flipped ? center.origin.y : 1 - CGRectGetMaxY(center), of[2][4] = {{0, center.origin.x, CGRectGetMaxX(center), 1}, {0, low, low + center.size.height, 1}}, at[2][4];
                    for (int axis = 0; axis < 2; axis++) {
                        double had = axis ? partSize.height : partSize.width, has = axis ? rect.size.height : rect.size.width;
                        double first = of[axis][1] * had / has, last = (1 - of[axis][2]) * had / has, both = first + last;
                        if (both > 1) { first /= both; last /= both; }
                        at[axis][0] = 0; at[axis][1] = first; at[axis][2] = 1 - last; at[axis][3] = 1;
                    }
                    for (int j = 0; j < 3; j++) for (int i = 0; i < 3; i++) {
                        const double l = at[0][i], r = at[0][i + 1], t = at[1][j], b = at[1][j + 1];
                        if (r - l < 1e-6 || b - t < 1e-6) continue;
                        LBGpuQuad each = q;
                        place(&each, CGPointMake(o.x + ex.x * l + ey.x * t, o.y + ex.y * l + ey.y * t), CGPointMake(ex.x * (r - l), ex.y * (r - l)), CGPointMake(ey.x * (b - t), ey.y * (b - t)));
                        each.uv[0] = q.uv[0] + (q.uv[2] - q.uv[0]) * of[0][i]; each.uv[2] = q.uv[0] + (q.uv[2] - q.uv[0]) * of[0][i + 1];
                        each.uv[1] = q.uv[1] + (q.uv[3] - q.uv[1]) * of[1][j]; each.uv[3] = q.uv[1] + (q.uv[3] - q.uv[1]) * of[1][j + 1];
                        addQuad(pass, &each, kind, rawX, rawY, 0, 0);
                    }
                } else if (!mostlyPlain) addQuad(pass, &q, kind, rawX, rawY, 0, 0);
                else {
                    CGFloat sx = copysign(1, ex.x), sy = copysign(1, ey.y); // (o, ex and ey are whole pixels)
                    q.uv[0] = q.uv[1] = 0; q.uv[2] = q.uv[3] = 1;
                    for (int i = 0; i < 5; i++) {
                        LBGpuQuad each = q;
                        const long *p = beside.plain;
                        long l = i < 4 ? beside.beside[i][0] : p[0], t = i < 4 ? beside.beside[i][1] : p[1], r = i < 4 ? beside.beside[i][2] : p[2], b = i < 4 ? beside.beside[i][3] : p[3];
                        if (i < 4 ? beside.ids[i] == 0 : beside.pixel == 0) continue; // (nothing there, or a clear part)
                        place(&each, CGPointMake(o.x + sx * l, o.y + sy * t), CGPointMake(sx * (r - l), 0), CGPointMake(0, sy * (b - t)));
                        if (i < 4) each.tex = beside.ids[i];
                        else {
                            each.flags &= ~1u;
                            each.color[0] = (beside.pixel >> 16 & 255) / 255.0f * opacity; each.color[1] = (beside.pixel >> 8 & 255) / 255.0f * opacity;
                            each.color[2] = (beside.pixel & 255) / 255.0f * opacity; each.color[3] = (beside.pixel >> 24) / 255.0f * opacity;
                        }
                        addQuad(pass, &each, kind, rawX, rawY, 0, 0);
                    }
                }
            }
        }
    }

    CGRect shape;
    if (inside && m.b == 0 && m.c == 0 && I_contents(layer) == nil && shapeRect(layer, &shape, NO)) {
        LBGpuQuad q = base;
        q.uv[2] = q.uv[3] = 1;
        rectOut(visible, q.clip);
        CGFloat half = [layer strokeColor] != NULL ? MAX(0, [layer lineWidth]) / 2 : 0;
        shape = CGRectOffset(shape, -p.bounds.origin.x, -p.bounds.origin.y);
        CGAffineTransform one = CGAffineTransformIdentity;
        if ([layer fillColor] != NULL && CGColorGetAlpha([layer fillColor]) > 0) {
            placeRect(&q, m, shape);
            colorOut([layer fillColor], opacity, q.color);
            addQuad(pass, &q, 0, 0, 0, 0, 0);
        }
        if (half > 0 && CGColorGetAlpha([layer strokeColor]) > 0) { // a frame of four, on whole pixels, which do not overlap
            CGRect outer = CGRectApplyAffineTransform(CGRectInset(shape, -half, -half), m), inner = CGRectInset(shape, half, half);
            inner = CGRectIsNull(inner) || shape.size.width <= 2 * half || shape.size.height <= 2 * half ? CGRectNull : CGRectApplyAffineTransform(inner, m);
            CGFloat x0 = onPixel(CGRectGetMinX(outer)), y0 = onPixel(CGRectGetMinY(outer)), x1 = onPixel(CGRectGetMaxX(outer)), y1 = onPixel(CGRectGetMaxY(outer));
            CGRect parts[4] = {CGRectMake(x0, y0, x1 - x0, y1 - y0)};
            double X0 = CGRectGetMinX(outer), Y0 = CGRectGetMinY(outer), X1 = CGRectGetMaxX(outer), Y1 = CGRectGetMaxY(outer), raw[4][4] = {{X0, Y0, X1, Y1}};
            int n = 1;
            if (!CGRectIsNull(inner)) {
                CGFloat a = onPixel(CGRectGetMinX(inner)), b = onPixel(CGRectGetMinY(inner)), d = onPixel(CGRectGetMaxX(inner)), e = onPixel(CGRectGetMaxY(inner));
                parts[0] = CGRectMake(x0, y0, x1 - x0, b - y0); parts[1] = CGRectMake(x0, e, x1 - x0, y1 - e);
                parts[2] = CGRectMake(x0, b, a - x0, e - b); parts[3] = CGRectMake(d, b, x1 - d, e - b);
                double A = CGRectGetMinX(inner), B = CGRectGetMinY(inner), D = CGRectGetMaxX(inner), E = CGRectGetMaxY(inner), all[4][4] = {{X0, Y0, X1, B}, {X0, E, X1, Y1}, {X0, B, A, E}, {D, B, X1, E}};
                memcpy(raw, all, sizeof raw);
                n = 4;
            }
            colorOut([layer strokeColor], opacity, q.color);
            for (int i = 0; i < n; i++) if (parts[i].size.width > 0 && parts[i].size.height > 0) { placeRect(&q, one, parts[i]); addQuad(pass, &q, 3, raw[i][0], raw[i][1], raw[i][2], raw[i][3]); }
        }
    }

    if (c->emits) {
        LBGpuQuad each = base;
        if (masks) { rectOut(visible, each.clip); if (radius > 0) { each.flags |= 4; rectOut(device, each.rclip); each.rclipRadius = radius; } }
        listParticles(pass, layer, &each, m, p.bounds.origin, opacity, flipped);
    }
    NSArray *sublayers = GET(sublayers, layer.sublayers);
    NSUInteger count = [sublayers count];
    if (count && (inside || !masks)) {
        [sublayers retain]; // an image drawn by code below may give the layer other ones
        CGAffineTransform sub = sublayerPlace(layer, c, &p);
        CGRect childClip = masks ? visible : clip, childRclip = masks && radius > 0 ? roundedAt(device, corners, m, radius) : rclip;
        CGFloat childRadius = masks && radius > 0 ? radius : rclipRadius;
        CALayer *small[32], **children = sublayersOf(sublayers, count, small, 32);
        // Back to front by zPosition, in their own order where that is equal (moved in place: almost always they are in order).
        CGFloat few[32], *depths = count <= 32 ? few : malloc(count * sizeof(*depths));
        for (NSUInteger i = 0; i < count; i++) {
            CALayer *child = children[i];
            id animations = I_animations(child);
            CGFloat z = (animations != nil && [animations count] != 0) || classOf(child)->asked & (1u << f_zPosition | 1u << f_animations) ? siblingDepth(child, pass->time) : I_zPosition(child);
            if (isnan(z)) z = 0;
            NSUInteger at = i;
            for (; at > 0 && depths[at - 1] > z; at--) { depths[at] = depths[at - 1]; children[at] = children[at - 1]; }
            depths[at] = z; children[at] = child;
        }
        if (depths != few) free(depths);
        for (NSUInteger i = 0; i < count; i++) listLayer(pass, children[i], opacity, flipped, sub, childClip, childRclip, childRadius, depth + 1);
        if (children != small) free(children);
        [sublayers release];
    }

    double borderWidth = GET(borderWidth, layer.borderWidth);
    CGColorRef borderColor = GET(borderColor, layer.borderColor);
    if (!p.still) {
        LBAnimatedNumbers(layer, "borderWidth", LBNumber, pass->time, &borderWidth);
        borderColor = LBAnimatedColor(layer, "borderColor", pass->time, borderColor);
    }
    if (!c->transform && inside && borderWidth > 0 && borderColor != NULL && CGColorGetAlpha(borderColor) > 0) {
        LBGpuQuad q = base;
        placeRect(&q, m, local);
        colorOut(borderColor, opacity, q.color);
        q.uv[2] = q.uv[3] = 1;
        q.flags |= 2;
        rectOut(device, q.shape);
        q.shapeRadius = radius;
        q.border = borderWidth * unit;
        if (radius > 0 && corners != 15 && m.b == 0 && m.c == 0) { // a quarter for each corner, round or not
            CGFloat mx = onPixel(CGRectGetMidX(device)), my = onPixel(CGRectGetMidY(device));
            for (int i = 0; i < 4; i++) {
                LBGpuQuad each = q;
                BOOL high = i & 1, top = i & 2;
                CGRect part = CGRectMake(high ? mx : mx - 32768, top ? my : my - 32768, 32768, 32768);
                part = CGRectIntersection(part, clip);
                if (CGRectIsNull(part) || CGRectIsEmpty(part)) continue;
                rectOut(part, each.clip);
                if (!(corners & 1u << ((high != (m.a < 0)) + 2 * (top != (m.d < 0))))) each.shapeRadius = 0;
                addQuad(pass, &each, 2, 0, 0, 0, 0);
            }
        } else addQuad(pass, &q, 0, 0, 0, 0, 0);
    }
    LB_LISTED();
}

static void (*sOldQuads)(id, SEL, NSMutableData *, CGFloat, CGSize);
static BOOL sameQuad(const LBGpuQuad *a, const LBGpuQuad *b) { // (moved ones: up to the last bits)
    const float *x = a->m, *y = b->m;
    for (size_t i = 0; i < (offsetof(LBGpuQuad, flags) - offsetof(LBGpuQuad, m)) / sizeof(float); i++) if (!(fabsf(x[i] - y[i]) < 0.002f)) return NO;
    return a->tex == b->tex && a->flags == b->flags;
}
static BOOL sameQuads(NSData *a, NSData *b) {
    size_t n = [a length] / sizeof(LBGpuQuad);
    if ([a length] != [b length]) return NO;
    for (size_t i = 0; i < n; i++) if (!sameQuad((const LBGpuQuad *) [a bytes] + i, (const LBGpuQuad *) [b bytes] + i)) return NO;
    return YES;
}
static void verify(id self, SEL cmd, LBPass *pass, CALayer *root, CGFloat scale, CGSize size) {
    static unsigned frames, different;
    NSMutableData *all = [NSMutableData data], *old = [NSMutableData data];
    // What was taken over, against the same walk over every layer.
    static unsigned stale;
    NSMutableData *fresh = [NSMutableData data];
    LBPass anew = {fresh, pass->state, pass->time, NO, NO, YES}; anew.gain = 1;
    listLayer(&anew, root, 1.0, [root.superlayer contentsAreFlipped], CGAffineTransformMakeScale(scale, scale), CGRectMake(0, 0, size.width, size.height), CGRectNull, 0, 0);
    if (!sameQuads(fresh, pass->quads) && ++stale <= 200) {
        const LBGpuQuad *f = [fresh bytes], *g = [pass->quads bytes];
        size_t nf = [fresh length] / sizeof *f, ng = [pass->quads length] / sizeof *g, i = 0;
        while (i < nf && i < ng && sameQuad(f + i, g + i)) i++;
        if (i < nf && i < ng) for (size_t k = 0; k < (offsetof(LBGpuQuad, flags) - offsetof(LBGpuQuad, m)) / sizeof(float); k++) if (!(fabsf(f[i].m[k] - g[i].m[k]) < 0.002f)) fprintf(stderr, "LB_VERIFY value %zu: %g / %g\n", k, g[i].m[k], f[i].m[k]);
        fprintf(stderr, "LB_VERIFY reuse: %zu quads, anew %zu, first different %zu at %g,%g / %g,%g tex %llx/%llx (%u)\n", ng, nf, i, i < ng ? g[i].m[4] : 0, i < ng ? g[i].m[5] : 0, i < nf ? f[i].m[4] : 0, i < nf ? f[i].m[5] : 0, i < ng ? (unsigned long long) g[i].tex : 0, i < nf ? (unsigned long long) f[i].tex : 0, stale);
    }
    LBPass whole = {all, pass->state, pass->time, YES, NO}; whole.gain = 1;
    listLayer(&whole, root, 1.0, [root.superlayer contentsAreFlipped], CGAffineTransformMakeScale(scale, scale), CGRectMake(0, 0, size.width, size.height), CGRectNull, 0, 0);
    sOldQuads(self, cmd, old, scale, size);
    const LBGpuQuad *a = [all bytes], *b = [old bytes];
    size_t na = [all length] / sizeof(*a), nb = [old length] / sizeof(*b), bad = 0;
    for (size_t i = 0; i < na && i < nb; i++) {
        LBGpuQuad x = a[i], y = b[i];
        if ((x.tex != 0) == (y.tex != 0)) x.tex = y.tex = 0; // (their ids are made differently)
        if (memcmp(&x, &y, sizeof x) != 0 && bad++ < 3)
            fprintf(stderr, "LB_VERIFY quad %zu tex %llx/%llx m %g,%g,%g,%g,%g,%g / %g,%g,%g,%g,%g,%g flags %x/%x\n", i, (unsigned long long) a[i].tex, (unsigned long long) b[i].tex, x.m[0], x.m[1], x.m[2],
                    x.m[3], x.m[4], x.m[5], y.m[0], y.m[1], y.m[2], y.m[3], y.m[4], y.m[5], x.flags, y.flags);
    }
    frames++;
    if (na != nb || bad) different++;
    if (na != nb || bad || frames % 50 == 0) fprintf(stderr, "LB_VERIFY frame %u: %zu quads, old %zu, %zu differ (%u frames with differences), listed %zu\n", frames, na, nb, bad, different, [pass->quads length] / sizeof(LBGpuQuad));
}

static void gpuQuads(id self, SEL cmd, NSMutableData *quads, CGFloat scale, CGSize size) {
    static int checks = -1;
    if (checks < 0) checks = getenv("LB_VERIFY_RENDER") != NULL;
    CALayer *root = *(CALayer **) ((char *) (void *) self + sRootLayer);
    LBFastRenderState *s = stateOf(self);
    s->gpuFrame++;
    s->listing++;
    // (Every thirtieth listing looks at every layer: the textures in use are noted by it.)
    // (The time of the measuring: what an animated layer moves by is added to the quads of those within it, from the same moments they were made for -
    // with a later one they stayed up to three pixels off when the animation was over.)
    LBPass pass = {quads, s, sReuse && s->time > 0 ? s->time : CACurrentMediaTime(), NO, sReuse && s->gpuFrame % 30 != 0 && [quads length] == 0, NO, nil, 1};
    if (sReuse && [quads length] == 0) pass.places = [NSMutableData dataWithCapacity: [s->lastPlaces length]];
    copyLater(YES);
    @try { if (root != nil)
        listLayer(&pass, root, 1.0, [root.superlayer contentsAreFlipped], CGAffineTransformMakeScale(scale, scale), CGRectMake(0, 0, size.width, size.height), CGRectNull, 0, 0);
    } @finally { copyLater(NO); }
    if (sReuse) {
        if (s->lastQuads == nil) s->lastQuads = [[NSMutableData alloc] init];
        [s->lastQuads setData: quads];
        [s->lastPlaces release]; s->lastPlaces = [pass.places retain];
        s->listedFrame = s->frame;
    }
    if (checks && root != nil) verify(self, cmd, &pass, root, scale, size);
    // Textures no layer used for a while go (the frame just made does not use them, so the host does not need them).
    if (s->gpuFrame % 30 == 0) {
        NSMutableArray *gone = [NSMutableArray array];
        for (id key in s->textures) {
            LBGpuTextureEntryFast *entry = [s->textures objectForKey: key];
            if (s->gpuFrame - entry->lastFrame > 120) {
                [entry forget];
                [gone addObject: key];
            }
        }
        for (id key in gone) [s->textures removeObjectForKey: key];
    }
}

// Whether contents that reach beyond their layer are cut off at its bounds (asked by NSView, which resizes views in steps then).
__attribute__((visibility("default"))) int LBClipsLargerContents(void) { return sInstalled; }

__attribute__((constructor)) static void LBInstallFastRender(void) {
    if (getenv("LB_NO_FAST_RENDER")) return;
    const char *why = NULL;
    Class renderer = objc_getClass("CARenderer");
    sLayer = objc_getClass("CALayer"); sTransformLayer = objc_getClass("CATransformLayer"); sSurface = objc_getClass("O2Surface");
    sContentsSelector = sel_registerName("_contentsForRendering:");
    sHooks = dlsym(RTLD_DEFAULT, "LBGpuTextureHooks");
    sBytesPerRow = (size_t (*)(id)) dlsym(RTLD_DEFAULT, "O2SurfaceGetBytesPerRow");
    sPixels = (const void *(*)(id)) dlsym(RTLD_DEFAULT, "O2SurfaceGetPixelBytes");
    sBitmapInfo = (uint32_t (*)(id)) dlsym(RTLD_DEFAULT, "O2ImageGetBitmapInfo");
    if (!renderer || !sLayer || !sTransformLayer || !sSurface || !sHooks || !sBytesPerRow || !sPixels || !sBitmapInfo) why = "missing class or function";
#define X(name, type, encoding, getter) if (why == NULL) { Ivar v = class_getInstanceVariable(sLayer, "_" #name); const char *e = v ? ivar_getTypeEncoding(v) : NULL; \
        if (e == NULL || strncmp(e, encoding, strlen(encoding)) != 0) why = "layout of CALayer: " #name; else sOffset[f_##name] = ivar_getOffset(v); \
        if (why == NULL && class_getInstanceMethod(sLayer, sel_registerName(getter)) == NULL) why = "getter " getter; }
    LB_FIELDS(X)
#undef X
    Ivar rootLayer = renderer ? class_getInstanceVariable(renderer, "_rootLayer") : NULL;
    Method damage = renderer ? class_getInstanceMethod(renderer, sel_registerName("_softDamage:scale:size:full:")) : NULL;
    Method list = renderer ? class_getInstanceMethod(renderer, sel_registerName("_lbGpuQuads:scale:size:")) : NULL;
    if (why == NULL && (!rootLayer || !damage || !list)) why = "CARenderer";
    if (why) { fprintf(stderr, "LB_FAST_RENDER not installed: %s\n", why); return; }
    sRootLayer = ivar_getOffset(rootLayer);
    Ivar super = class_getInstanceVariable(sLayer, "_superlayer"), mask = class_getInstanceVariable(sLayer, "_mask");
    Method start = class_getInstanceMethod(sLayer, sel_registerName("_startContextTimer"));
    Ivar context = class_getInstanceVariable(sLayer, "_context");
    Method enters = class_getInstanceMethod(sLayer, sel_registerName("_setContext:"));
    if (super && mask && context && start && enters && !getenv("LB_NO_SUBTREE_REUSE")) {
        sSuperlayer = ivar_getOffset(super); sMask = ivar_getOffset(mask); sContext = ivar_getOffset(context);
        sSetContext = (void (*)(id, SEL, id)) method_setImplementation(enters, (IMP) LBEntersContext);
        sStartTimer = (void (*)(id, SEL)) method_setImplementation(start, (IMP) LBTouched);
        #define LB_HOOK(name, sel) do { Method m = class_getInstanceMethod(sLayer, @selector(sel)); if (m) s##name = (__typeof__(s##name)) method_setImplementation(m, (IMP) name); } while (0)
        LB_HOOK(SetPosition, setPosition:); LB_HOOK(SetAnchorPoint, setAnchorPoint:); LB_HOOK(SetBounds, setBounds:); LB_HOOK(SetOpacity, setOpacity:);
        LB_HOOK(SetMinification, setMinificationFilter:); LB_HOOK(SetMagnification, setMagnificationFilter:);
        sReuse = YES;
        Ivar geometry = class_getInstanceVariable(sLayer, "_needsLayoutOnGeometryChange"), shows = class_getInstanceVariable(sLayer, "_needsDisplayOnBoundsChange"), sizing = class_getInstanceVariable(sLayer, "_autoresizingMask");
        sTransaction = objc_getClass("CATransaction");
        Method off = class_getClassMethod(sTransaction, @selector(disableActions)), open = class_getClassMethod(sTransaction, @selector(_openImplicitTransactionIfNeeded));
        if (geometry && shows && sizing && off && open && getenv("LB_NO_FAST_PLACES") == NULL) {
            sLayoutOnGeometry = ivar_getOffset(geometry); sDisplayOnBounds = ivar_getOffset(shows); sAutoresizing = ivar_getOffset(sizing);
            sActionsOff = (BOOL (*)(id, SEL)) method_getImplementation(off); sOpenTransaction = (void (*)(id, SEL)) method_getImplementation(open);
            LB_HOOK(SetFrame, setFrame:);
            sPlaces = YES;
        }
    } else sReuse = NO;
    sOldQuads = (__typeof__(sOldQuads)) method_setImplementation(list, (IMP) gpuQuads);
    method_setImplementation(damage, (IMP) softDamage);
    sInstalled = YES;
    installParticles();
    if (getenv("LB_NO_SHAPE_QUADS") == NULL) sShapeLayer = objc_getClass("CAShapeLayer");
}
