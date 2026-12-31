// Isolated QuartzCore presentation contract for the Windows software/GPU backend.
// Render submission publishes a reusable property record tree. CALayer objects
// for that generation are constructed once, lazily, when a client asks for them.
#import <Foundation/Foundation.h>
#import <QuartzCore/CALayer.h>
#import <QuartzCore/CABase.h>
#import <QuartzCore/CATransaction.h>
#import <QuartzCore/CAAnimation.h>
#import <QuartzCore/CAMediaTimingFunction.h>
#import <QuartzCore/CASpringAnimation.h>
#import <QuartzCore/CAShapeLayer.h>
#import <QuartzCore/CATextLayer.h>
#import <QuartzCore/CAGradientLayer.h>
#import <QuartzCore/CATiledLayer.h>
#import <QuartzCore/CAEmitterLayer.h>
#import <QuartzCore/CAOpenGLLayer.h>
#import <QuartzCore/CAEAGLLayer.h>
#import <QuartzCore/CALayerContext.h>
#import "CALayerInternal.h"
#import "CAAnimationInternal.h"
#import <objc/runtime.h>
#include <pthread.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

@interface CASpringAnimation (LBPresentationTiming)
- (CGFloat)_springProgressAtTime:(CFTimeInterval)time;
@end
@interface CAMediaTimingFunction (LBPresentationTiming)
- (float)_solveForInput:(float)input;
@end
@interface CALayer (LBPresentationAnimation)
- (BOOL)_lbHasAnimations;
@end
#include "presentation_values.inc"

static char stateKey, modelKey;
static NSArray *commonKeys, *shapeKeys, *textKeys, *gradientKeys, *tiledKeys;
static NSArray *emitterKeys, *openGLKeys, *eaglKeys;

static NSValue *layerKey(CALayer *layer) {
    return [NSValue valueWithPointer:layer];
}

static void replaceRef(CFTypeRef *slot, CFTypeRef value) {
    if (value) CFRetain(value);
    if (*slot) CFRelease(*slot);
    *slot = value;
}
static void replaceColor(CGColorRef *slot, CGColorRef value) {
    if (value) CGColorRetain(value);
    if (*slot) CGColorRelease(*slot);
    *slot = value;
}
static void replacePath(CGPathRef *slot, CGPathRef value) {
    CGPathRef copy = value ? CGPathCreateCopy(value) : NULL;
    if (*slot) CGPathRelease(*slot);
    *slot = copy;
}

@interface LBPresentationRecord : NSObject {
@public
    CALayer *model;
    NSArray *childKeys;
    NSValue *maskKey, *parentKey;
    BOOL whole;        // the layers below it are recorded as well (R578); if not, only the way down to a layer that is read
    NSMutableDictionary *values;
    CGPoint position, anchorPoint, emitterPosition, gradientStart, gradientEnd;
    CGRect bounds, contentsRect, contentsCenter;
    CATransform3D transform, sublayerTransform;
    CGSize shadowOffset, tiledSize, emitterSize;
    CGFloat zPosition;
    float opacity;
    CGColorRef background, border, shadow, fill, stroke, foreground;
    CGPathRef shadowPath, shapePath;
    CFTypeRef font;
}
- (void)capture:(CALayer *)layer atTime:(CFTimeInterval)time;
- (CALayer *)materialize;
@end

static void captureValues(NSMutableDictionary *dest, CALayer *layer, NSArray *keys) {
    for (NSString *key in keys) {
        id value = [layer valueForKey:key];
        // The public copy-valued properties are immutable inside a record.
        // Contents is an object identity, as in the model's contents accessor.
        if ([value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSDictionary class]] ||
            [value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSAttributedString class]]) {
            value = [[value copy] autorelease];
        }
        [dest setObject:value ?: [NSNull null] forKey:key];
    }
}

@implementation LBPresentationRecord
- (id)init {
    if ((self = [super init])) values = [[NSMutableDictionary alloc] init];
    return self;
}
- (void)dealloc {
    [model release]; [childKeys release]; [maskKey release]; [parentKey release]; [values release];
    replaceColor(&background, NULL); replaceColor(&border, NULL); replaceColor(&shadow, NULL);
    replacePath(&shadowPath, NULL); replacePath(&shapePath, NULL); replaceColor(&fill, NULL);
    replaceColor(&stroke, NULL); replaceColor(&foreground, NULL); replaceRef(&font, NULL);
    [super dealloc];
}
- (void)capture:(CALayer *)layer atTime:(CFTimeInterval)time {
    if (model != layer) { [model release]; model = [layer retain]; }
    [values removeAllObjects];
    captureValues(values, layer, commonKeys);
    // The existing renderer's exact interpolation functions are shared as
    // source. The time is the sample at entry to the actual submission draw.
    position = interpolatePointInLayerKey(layer, @"position", time);
    anchorPoint = interpolatePointInLayerKey(layer, @"anchorPoint", time);
    bounds = interpolateRectInLayerKey(layer, @"bounds", time);
    opacity = interpolateFloatInLayerKey(layer, @"opacity", time);
    zPosition = interpolateFloatInLayerKey(layer, @"zPosition", time);
    contentsRect = interpolateRectInLayerKey(layer, @"contentsRect", time);
    contentsCenter = layer.contentsCenter;
    transform = layer.transform; sublayerTransform = layer.sublayerTransform;
    shadowOffset = layer.shadowOffset;
    replaceColor(&background, layer.backgroundColor); replaceColor(&border, layer.borderColor);
    replaceColor(&shadow, layer.shadowColor); replacePath(&shadowPath, layer.shadowPath);
    // Built-in CALayer subclasses whose own state is implemented in this framework.
    if ([layer isKindOfClass:[CAShapeLayer class]]) {
        CAShapeLayer *shape = (CAShapeLayer *)layer;
        captureValues(values, layer, shapeKeys);
        replacePath(&shapePath, shape.path); replaceColor(&fill, shape.fillColor); replaceColor(&stroke, shape.strokeColor);
    }
    if ([layer isKindOfClass:[CATextLayer class]]) {
        CATextLayer *text = (CATextLayer *)layer;
        captureValues(values, layer, textKeys);
        replaceRef(&font, text.font); replaceColor(&foreground, text.foregroundColor);
    }
    if ([layer isKindOfClass:[CAGradientLayer class]]) {
        CAGradientLayer *gradient = (CAGradientLayer *)layer;
        captureValues(values, layer, gradientKeys);
        gradientStart = gradient.startPoint; gradientEnd = gradient.endPoint;
    }
    if ([layer isKindOfClass:[CATiledLayer class]]) {
        captureValues(values, layer, tiledKeys); tiledSize = [(CATiledLayer *)layer tileSize];
    }
    if ([layer isKindOfClass:[CAEmitterLayer class]]) {
        CAEmitterLayer *emitter = (CAEmitterLayer *)layer;
        captureValues(values, layer, emitterKeys);
        emitterPosition = emitter.emitterPosition; emitterSize = emitter.emitterSize;
    }
    if (![layer _lbHasAnimations]) { /* as it is */ }
    else { // R583: everything else that an animation acts on, a property of the program's own layer (its needsDisplayForKey:) as well
        LBAnimatedNumbers(layer, "transform", LBTransform, time, &transform.m11);
        LBAnimatedNumbers(layer, "sublayerTransform", LBTransform, time, &sublayerTransform.m11);
        LBAnimatedNumbers(layer, "shadowOffset", LBPair, time, &shadowOffset.width);
        replaceColor(&background, LBAnimatedColor(layer, "backgroundColor", time, background));
        replaceColor(&border, LBAnimatedColor(layer, "borderColor", time, border));
        replaceColor(&shadow, LBAnimatedColor(layer, "shadowColor", time, shadow));
        for (NSString *name in [layer animationKeys]) {
            CAAnimation *each = [layer animationForKey:name];
            NSArray *all = [each isKindOfClass:[CAAnimationGroup class]] ? ((CAAnimationGroup *) each).animations : each ? @[each] : @[];
            for (CAAnimation *one in all) {
                NSString *key = [one isKindOfClass:[CAPropertyAnimation class]] ? ((CAPropertyAnimation *) one).keyPath : nil;
                if ([key length] == 0 || [key rangeOfString:@"."].location != NSNotFound) continue;
                id own = [values objectForKey:key];
                if (own == nil) { @try { own = [layer valueForKey:key]; } @catch (NSException *unknown) { continue; } }
                if ([own isKindOfClass:[NSNumber class]] && ![key isEqualToString:@"opacity"] && ![key isEqualToString:@"zPosition"]) {
                    double number = [own doubleValue];
                    if (LBAnimatedNumbers(layer, [key UTF8String], LBNumber, time, &number)) [values setObject:@(number) forKey:key];
                }
            }
        }
    }
    if ([layer isKindOfClass:[CAOpenGLLayer class]]) captureValues(values, layer, openGLKeys);
    if ([layer isKindOfClass:[CAEAGLLayer class]]) captureValues(values, layer, eaglKeys);
}
- (CALayer *)materialize {
    CALayer *layer = [[[[model class] alloc] initWithLayer:model] autorelease];
    if (!layer) return nil;
    for (NSString *key in values) {
        id value = [values objectForKey:key];
        [layer setValue:value == [NSNull null] ? nil : value forKey:key];
    }
    // Apply geometry last, after all constructor and regular setters.
    layer.anchorPoint = anchorPoint; layer.bounds = bounds; layer.position = position;
    layer.opacity = opacity; layer.zPosition = zPosition;
    layer.contentsRect = contentsRect; layer.contentsCenter = contentsCenter;
    layer.transform = transform; layer.sublayerTransform = sublayerTransform;
    layer.shadowOffset = shadowOffset;
    layer.backgroundColor = background; layer.borderColor = border;
    layer.shadowColor = shadow; layer.shadowPath = shadowPath;
    if ([layer isKindOfClass:[CAShapeLayer class]]) {
        CAShapeLayer *shape = (CAShapeLayer *)layer;
        shape.path = shapePath; shape.fillColor = fill; shape.strokeColor = stroke;
    }
    if ([layer isKindOfClass:[CATextLayer class]]) {
        CATextLayer *text = (CATextLayer *)layer;
        text.font = font; text.foregroundColor = foreground;
    }
    if ([layer isKindOfClass:[CAGradientLayer class]]) {
        [(CAGradientLayer *)layer setStartPoint:gradientStart]; [(CAGradientLayer *)layer setEndPoint:gradientEnd];
    }
    if ([layer isKindOfClass:[CATiledLayer class]]) [(CATiledLayer *)layer setTileSize:tiledSize];
    if ([layer isKindOfClass:[CAEmitterLayer class]]) {
        [(CAEmitterLayer *)layer setEmitterPosition:emitterPosition]; [(CAEmitterLayer *)layer setEmitterSize:emitterSize];
    }
    objc_setAssociatedObject(layer, &modelKey, model, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return layer;
}
@end

@interface LBPresentationFrame : NSObject {
@public
    NSMutableDictionary *records, *snapshots;
    BOOL building;
}
- (BOOL)capture:(CALayer *)root atTime:(CFTimeInterval)time;
- (CALayer *)snapshotFor:(CALayer *)model;
- (BOOL)captureLayer:(CALayer *)layer atTime:(CFTimeInterval)time seen:(NSMutableSet *)seen;
- (void)keepOnly:(NSSet *)seen;
@end

static void setParent(LBPresentationRecord *record, NSValue *key) { if (record->parentKey != key) { [record->parentKey release]; record->parentKey = [key retain]; } }
static BOOL collect(LBPresentationFrame *frame, CALayer *layer, CFTimeInterval time, NSMutableSet *seen) {
    NSValue *key = layerKey(layer);
    if ([seen containsObject:key]) return NO; // invalid cyclic or aliased topology
    [seen addObject:key];
    LBPresentationRecord *record = [frame->records objectForKey:key];
    if (!record) {
        record = [[[LBPresentationRecord alloc] init] autorelease];
        [frame->records setObject:record forKey:key];
    }
    [record capture:layer atTime:time];
    NSMutableArray *children = [NSMutableArray arrayWithCapacity:[layer.sublayers count]];
    for (CALayer *child in layer.sublayers) {
        if (!collect(frame, child, time, seen)) return NO;
        NSValue *childKey = layerKey(child);
        setParent([frame->records objectForKey:childKey], key);
        [children addObject:childKey];
    }
    record->whole = YES;
    [record->childKeys release]; record->childKeys = [children copy];
    [record->maskKey release]; record->maskKey = nil;
    CALayer *mask = layer.mask;
    if (mask) {
        if (!collect(frame, mask, time, seen)) return NO;
        record->maskKey = [layerKey(mask) retain];
    }
    return YES;
}

@implementation LBPresentationFrame
- (id)init {
    if ((self = [super init])) records = [[NSMutableDictionary alloc] init];
    return self;
}
- (void)dealloc { [records release]; [snapshots release]; [super dealloc]; }
- (BOOL)capture:(CALayer *)root atTime:(CFTimeInterval)time {
    NSMutableSet *seen = [NSMutableSet set];
    if (!root || !collect(self, root, time, seen)) return NO;
    [self keepOnly:seen];
    return YES;
}
- (void)keepOnly:(NSSet *)seen {
    NSArray *oldKeys = [[records allKeys] copy];
    for (NSValue *key in oldKeys) if (![seen containsObject:key]) [records removeObjectForKey:key];
    [oldKeys release];
    [snapshots release]; snapshots = nil;
}
// R578: one layer of a large tree, with what is below it, and the layers above it without their other children: enough for its own properties,
// its sublayers and conversions between coordinate systems. (Before, every frame recorded all layers of the window while any one was read.)
- (BOOL)captureLayer:(CALayer *)layer atTime:(CFTimeInterval)time seen:(NSMutableSet *)seen {
    NSValue *key = layerKey(layer);
    LBPresentationRecord *record = [records objectForKey:key];
    if ([seen containsObject:key]) {
        if (record && record->whole) return YES;
        // on the way to another layer until now: its children are recorded too
        [seen removeObject:key]; [snapshots release]; snapshots = nil;
        NSMutableSet *below = [NSMutableSet set];
        if (!collect(self, layer, time, below)) return NO;
        [seen unionSet:below];
        return YES;
    }
    NSMutableSet *below = [NSMutableSet set];
    if (!collect(self, layer, time, below)) return NO;
    [seen unionSet:below];
    for (CALayer *parent = layer.superlayer, *child = layer; parent; child = parent, parent = parent.superlayer) {
        NSValue *parentKey = layerKey(parent), *childKey = layerKey(child);
        setParent([records objectForKey:childKey], parentKey);
        if ([seen containsObject:parentKey]) break;
        [seen addObject:parentKey];
        LBPresentationRecord *above = [records objectForKey:parentKey];
        if (!above) { above = [[[LBPresentationRecord alloc] init] autorelease]; [records setObject:above forKey:parentKey]; }
        [above capture:parent atTime:time];
        above->whole = NO;
        [above->childKeys release]; above->childKeys = nil; [above->maskKey release]; above->maskKey = nil; [above->parentKey release]; above->parentKey = nil;
    }
    return YES;
}
// The copy of a recorded layer and of everything below it.
- (CALayer *)copyBelow:(NSValue *)key {
    LBPresentationRecord *record = [records objectForKey:key];
    CALayer *copy = [record materialize];
    if (!copy) [NSException raise:NSInternalInconsistencyException format:@"CALayer presentation copy initialization failed"];
    if (record->whole) {
        NSMutableArray *children = [NSMutableArray arrayWithCapacity:[record->childKeys count]];
        for (NSValue *childKey in record->childKeys) [children addObject:[self copyBelow:childKey]];
        if ([children count]) copy.sublayers = children;
        if (record->maskKey) copy.mask = [self copyBelow:record->maskKey];
    }
    [snapshots setObject:copy forKey:key];
    return copy;
}
- (CALayer *)snapshotFor:(CALayer *)model {
    NSValue *key = layerKey(model);
    LBPresentationRecord *record = [records objectForKey:key];
    if (!record) return nil;
    CALayer *known = [snapshots objectForKey:key];
    if (known) return known;
    if (building) { fprintf(stderr,"LB_PRESENTATION reentrant snapshot lookup\n"); return nil; }
    building = YES;
    if (!snapshots) snapshots = [[NSMutableDictionary alloc] initWithCapacity:[records count]];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        // from the topmost layer that is recorded with everything below it, then the layers above
        NSValue *top = key;
        for (NSValue *up = record->parentKey; up; ) {
            LBPresentationRecord *above = [records objectForKey:up];
            if (!above || !above->whole) break;
            top = up; up = above->parentKey;
        }
        CALayer *child = [self copyBelow:top];
        for (NSValue *up = ((LBPresentationRecord *)[records objectForKey:top])->parentKey; up; ) {
            LBPresentationRecord *above = [records objectForKey:up];
            if (!above) break;
            CALayer *parent = [snapshots objectForKey:up];
            const BOOL there = parent != nil;
            if (!there) parent = [self copyBelow:up];
            [parent addSublayer:child];
            if (there) break;
            child = parent; up = above->parentKey;
        }
        known = [snapshots objectForKey:key];
    } @catch (NSException *exception) {
        NSLog(@"LB_PRESENTATION snapshot materialization failed: %@",exception);
        [snapshots release]; snapshots = nil; known = nil;
    } @finally {
        [CATransaction commit];
        building = NO;
    }
    return known;
}
@end

@interface LBPresentationState : NSObject {
@public LBPresentationFrame *published, *scratch;
// R525: a frame's snapshot copies every layer's state (about 8 ms per frame for Logic's main window at 4K, which
// alone held its interaction to 30 Hz). Trees of up to kEagerLayerLimit layers keep a snapshot of every submitted
// frame, as before. A larger tree is snapshotted per frame only while someone reads its presentation layers (from
// a read until two seconds without one); otherwise frames mark the snapshot stale, and a read of a stale context
// snapshots the current tree at once and resumes per-frame snapshots. R578: of a larger tree only the layers that are read are recorded. Known deviation from R516 for such a first read
// of a large tree: it shows the model as it is at the read (it may hold changes not yet rendered, and animations are
// sampled at the last frame's time), not the last submitted frame. Reads from other threads never walk the live tree.
@public CFTimeInterval lastRead, pendingTime;
@public BOOL stale, large;
@public NSMutableDictionary *readers;   // of a large tree: layers read lately, with the time of the last read
@public NSMutableSet *recorded;         // … and what the published frame holds
}
@end
@implementation LBPresentationState
- (id)init { if ((self = [super init])) scratch = [[LBPresentationFrame alloc] init]; return self; }
- (void)dealloc { [published release]; [scratch release]; [readers release]; [recorded release]; [super dealloc]; }
@end

static void initializeKeys(void);
extern unsigned LBPresentationReads, LBPresentationReadCaptures;
#include <execinfo.h>
#include <dlfcn.h>
static id presentationLayer(CALayer *model, SEL selector) {
    (void)selector;
    static int traced = -1; if (traced < 0) traced = getenv("LB_TRACE_PRESENTATION") != NULL;
    if (traced) {
        void *f[6]; int n = backtrace(f, 6); fprintf(stderr, "LB_PRESREAD %s of %s sub=%lu", object_getClassName(model), object_getClassName([model delegate]), (unsigned long)[[model sublayers] count]);
        for (int i = 1; i < n; ++i) { Dl_info d; if (dladdr(f[i], &d) && d.dli_fname) { const char *b = strrchr(d.dli_fname, '/'); fprintf(stderr, " %s+0x%lX", b ? b + 1 : d.dli_fname, (unsigned long)((char *)f[i] - (char *)d.dli_fbase)); } }
        fprintf(stderr, "\n");
    }
    if (objc_getAssociatedObject(model, &modelKey)) return model;
    CALayerContext *context = [model _context];
    LBPresentationState *state = context ? [[objc_getAssociatedObject(context, &stateKey) retain] autorelease] : nil;
    if (!state) return nil; // No submitted frame exists for this detached/new context.
    @synchronized(state) {
        ++LBPresentationReads;
        state->lastRead = CACurrentMediaTime();
        if (state->large) {
            NSValue *key = layerKey(model);
            if (!state->readers) state->readers = [[NSMutableDictionary alloc] init];
            if (pthread_main_np()) [state->readers setObject:@[model, @(state->lastRead)] forKey:key];
            // A layer that no frame has recorded yet is taken as it is now.
            LBPresentationRecord *record = state->published ? [state->published->records objectForKey:key] : nil;
            if ((!record || !record->whole) && pthread_main_np() && !(state->published && state->published->building)) {
                ++LBPresentationReadCaptures;
                initializeKeys();
                if (!state->published) { state->published = [[LBPresentationFrame alloc] init]; [state->recorded release]; state->recorded = nil; }
                if (!state->recorded) state->recorded = [[NSMutableSet alloc] init];
                @try { [state->published captureLayer:model atTime:state->pendingTime seen:state->recorded]; }
                @catch (NSException *exception) { NSLog(@"LB_PRESENTATION frame capture failed: %@",exception); }
            }
            return [[[state->published snapshotFor:model] retain] autorelease];
        }
        // The live tree is walked on the main thread only, where it is changed; a read from another thread of a
        // stale context gets what is published (possibly nothing) and the next frame is recorded again.
        if ((state->stale || !state->published) && !(state->published && state->published->building) &&
            pthread_main_np()) {
            ++LBPresentationReadCaptures;
            initializeKeys();
            if (!state->scratch) state->scratch = [[LBPresentationFrame alloc] init];
            @try {
                if ([state->scratch capture:[context layer] atTime:state->pendingTime]) {
                    LBPresentationFrame *old = state->published;
                    state->published = state->scratch;
                    state->scratch = old;
                    state->stale = NO;
                }
            } @catch (NSException *exception) {
                NSLog(@"LB_PRESENTATION frame capture failed: %@",exception);
            }
        }
        return [[[state->published snapshotFor:model] retain] autorelease];
    }
}

static id modelLayer(CALayer *layer, SEL selector) {
    (void)selector;
    return objc_getAssociatedObject(layer, &modelKey) ?: layer;
}

typedef struct { CALayerContext *context; CFTimeInterval time; BOOL submitted; } RenderPass;
static __thread RenderPass *pass;
static void (*oldScope)(CALayerContext *,SEL);
static void (*oldGPU)(CARenderer *,SEL,NSMutableData *,CGFloat,CGSize);
static void (*oldDraw)(CARenderer *,SEL,CGContextRef,const void *);
static void (*oldQuads)(id,SEL,id,CGSize);
static void (*oldContents)(id,SEL,id);
static void (*oldDamageContents)(id,SEL,id,const CGRect *,int);
static void (*oldSetLayer)(CALayerContext *,SEL,CALayer *);
static void initializeKeys(void);

enum { kEagerLayerLimit = 256, kEagerDepthLimit = 64 };
// YES when the tree (mask layers included) has more than *budget layers or is deeper than kEagerDepthLimit; visits at
// most *budget + 1 layers, so a mask cycle or a pathological chain ends the walk as "large".
static BOOL treeExceeds(CALayer *layer, NSUInteger *budget, unsigned depth) {
    if (layer == nil) return NO;
    if (*budget == 0 || depth > kEagerDepthLimit) return YES;
    --*budget;
    CALayer *mask = [layer mask];
    if (mask != nil && mask != layer && treeExceeds(mask, budget, depth + 1)) return YES;
    for (CALayer *child in [layer sublayers])
        if (treeExceeds(child, budget, depth + 1)) return YES;
    return NO;
}
static BOOL eagerEverywhere(void) {
    static int eager = -1;
    if (eager < 0) { const char *v = getenv("LB_PRESENTATION_EAGER"); eager = v != NULL && strcmp(v, "0") != 0; }
    return eager;
}
unsigned LBPresentationReads, LBPresentationReadCaptures; // read by frame_stats.m (diagnostics)

static void captureSubmitted(id subwindow) {
    if (!pass || pass->submitted || [pass->context subwindow] != subwindow) return;
    pass->submitted = YES;
    initializeKeys();
    CALayerContext *ctx = pass->context;
    LBPresentationState *state = objc_getAssociatedObject(ctx, &stateKey);
    if (!state) {
        state = [[[LBPresentationState alloc] init] autorelease];
        objc_setAssociatedObject(ctx, &stateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    @synchronized(state) {
        state->pendingTime = pass->time;
        NSUInteger budget = kEagerLayerLimit;
        const BOOL large = !eagerEverywhere() && treeExceeds([ctx layer], &budget, 0);
        if (large != state->large) {
            if (state->published && state->published->building) return;
            [state->published release]; state->published = nil; [state->recorded release]; state->recorded = nil;
            [state->readers release]; state->readers = nil; state->large = large; state->stale = YES;
        }
        if (large) {
            // Only the layers that were read in the last two seconds, as they are in this frame.
            if (state->published && state->published->building) return;
            for (NSValue *key in [state->readers allKeys]) {
                NSArray *reader = [state->readers objectForKey:key];
                if (pass->time - [[reader objectAtIndex:1] doubleValue] > 2.0 || [(CALayer *)[reader objectAtIndex:0] _context] != ctx) [state->readers removeObjectForKey:key];
            }
            if ([state->readers count] == 0) { // (what the records keep alive goes at once)
                [state->published release]; state->published = nil; [state->scratch release]; state->scratch = nil; [state->recorded release]; state->recorded = nil;
                return;
            }
            if (!state->scratch) state->scratch = [[LBPresentationFrame alloc] init];
            NSMutableSet *seen = [[NSMutableSet alloc] init];
            @try {
                for (NSArray *reader in [state->readers allValues]) [state->scratch captureLayer:[reader objectAtIndex:0] atTime:pass->time seen:seen];
                [state->scratch keepOnly:seen];
                LBPresentationFrame *old = state->published;
                state->published = state->scratch;
                state->scratch = old;
                [state->recorded release]; state->recorded = [seen retain];
            } @catch (NSException *exception) {
                NSLog(@"LB_PRESENTATION frame capture failed: %@",exception);
            }
            [seen release];
            return;
        }
        if (state->published && state->published->building) return;
        if (!state->scratch) state->scratch = [[LBPresentationFrame alloc] init];
        @try {
            if ([state->scratch capture:[ctx layer] atTime:pass->time]) {
                LBPresentationFrame *old = state->published;
                state->published = state->scratch;
                state->scratch = old;
                state->stale = NO;
            }
        } @catch (NSException *exception) {
            NSLog(@"LB_PRESENTATION frame capture failed: %@",exception);
        }
    }
}

static void scope(CALayerContext *ctx,SEL cmd) {
    RenderPass local = {.context=ctx,.time=CACurrentMediaTime()};
    RenderPass *previous = pass; pass = &local;
    @try { oldScope(ctx,cmd); } @finally { pass = previous; }
}
static void gpu(CARenderer *renderer,SEL cmd,NSMutableData *quads,CGFloat scale,CGSize size) {
    if (pass) pass->time = CACurrentMediaTime();
    oldGPU(renderer,cmd,quads,scale,size);
}
static void draw(CARenderer *renderer,SEL cmd,CGContextRef context,const void *damage) {
    if (pass) pass->time = CACurrentMediaTime();
    oldDraw(renderer,cmd,context,damage);
}
static void quads(id self,SEL cmd,id data,CGSize size) {
    oldQuads(self,cmd,data,size); captureSubmitted(self);
}
static void contents(id self,SEL cmd,id image) {
    oldContents(self,cmd,image); captureSubmitted(self);
}
static void damageContents(id self,SEL cmd,id image,const CGRect *rects,int count) {
    oldDamageContents(self,cmd,image,rects,count); captureSubmitted(self);
}
static void setLayer(CALayerContext *ctx,SEL cmd,CALayer *layer) {
    BOOL changed = [ctx layer] != layer;
    oldSetLayer(ctx,cmd,layer);
    if (changed) objc_setAssociatedObject(ctx, &stateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void initializeKeys(void) {
    // Called after the real backend begins submitting frames, so Foundation is initialized.
    @synchronized([LBPresentationRecord class]) {
        if (commonKeys) return;
        commonKeys=[@[@"name",@"opaque",@"contents",@"contentsScale",@"contentsFormat",@"contentsGravity",
            @"cornerRadius",@"cornerCurve",@"maskedCorners",@"masksToBounds",@"borderWidth",@"hidden",
            @"shadowOpacity",@"shadowRadius",@"geometryFlipped",@"doubleSided",@"anchorPointZ",
            @"minificationFilter",@"magnificationFilter",@"minificationFilterBias",@"allowsGroupOpacity",
            @"allowsEdgeAntialiasing",@"edgeAntialiasingMask",@"shouldRasterize",@"rasterizationScale",
            @"preferredDynamicRange",@"toneMapMode",@"contentsHeadroom"] retain];
        shapeKeys=[@[@"fillRule",@"strokeStart",@"strokeEnd",@"lineWidth",@"miterLimit",@"lineCap",@"lineJoin",@"lineDashPhase",@"lineDashPattern"] retain];
        textKeys=[@[@"string",@"fontSize",@"wrapped",@"alignmentMode",@"truncationMode",@"allowsFontSubpixelQuantization"] retain];
        gradientKeys=[@[@"colors",@"locations",@"type"] retain];
        tiledKeys=[@[@"levelsOfDetail",@"levelsOfDetailBias"] retain];
        emitterKeys=[@[@"emitterCells",@"birthRate",@"lifetime",@"emitterZPosition",@"emitterDepth",@"emitterShape",@"emitterMode",@"renderMode",@"preservesDepth",@"velocity",@"scale",@"spin",@"seed"] retain];
        openGLKeys=[@[@"asynchronous",@"wantsExtendedDynamicRangeContent"] retain];
        eaglKeys=[@[@"drawableProperties",@"presentsWithTransaction"] retain];
    }
}

static Method checked(Class cls,const char *sel,const char *types) {
    Method m = class_getInstanceMethod(cls,sel_registerName(sel));
    return m && !strcmp(method_getTypeEncoding(m),types) ? m : NULL;
}

__attribute__((constructor)) static void install(void) {
    Class l=objc_getClass("CALayer"), c=objc_getClass("CALayerContext");
    Class r=objc_getClass("CARenderer"), s=objc_getClass("LBSoftSubWindow");
    Method scopeMethod=checked(c,"_softwareRender","v16@0:8");
    Method gpuMethod=checked(r,"_lbGpuQuads:scale:size:","v48@0:8@16d24{CGSize=dd}32");
    Method drawMethod=checked(r,"_renderInSoftwareContext:damage:","v32@0:8^{O2Context=}16r^{?=[8{CGRect={CGPoint=dd}{CGSize=dd}}]i}24");
    Method quadsMethod=checked(s,"setGpuQuads:pixelSize:","v40@0:8@16{CGSize=dd}24");
    Method contentsMethod=checked(s,"setSoftwareContents:","v24@0:8@16");
    Method damageMethod=checked(s,"setSoftwareContents:damageRects:count:","v36@0:8@16r^{CGRect={CGPoint=dd}{CGSize=dd}}24i32");
    Method setLayerMethod=checked(c,"setLayer:","v24@0:8@16");
    if (!l || !c || !r || !s || !scopeMethod || !gpuMethod || !drawMethod || !quadsMethod ||
        !contentsMethod || !damageMethod || !setLayerMethod ||
        class_getInstanceMethod(l,sel_registerName("presentationLayer")) || class_getInstanceMethod(l,sel_registerName("modelLayer"))) {
        fprintf(stderr,"LB_PRESENTATION unsupported/incompatible hooks\n"); return;
    }
    if (!class_addMethod(l,sel_registerName("presentationLayer"),(IMP)presentationLayer,"@16@0:8") ||
        !class_addMethod(l,sel_registerName("modelLayer"),(IMP)modelLayer,"@16@0:8")) {
        fprintf(stderr,"LB_PRESENTATION cannot install selectors\n"); return;
    }
    oldScope=(__typeof__(oldScope))method_getImplementation(scopeMethod);
    oldGPU=(__typeof__(oldGPU))method_getImplementation(gpuMethod);
    oldDraw=(__typeof__(oldDraw))method_getImplementation(drawMethod);
    oldQuads=(__typeof__(oldQuads))method_getImplementation(quadsMethod);
    oldContents=(__typeof__(oldContents))method_getImplementation(contentsMethod);
    oldDamageContents=(__typeof__(oldDamageContents))method_getImplementation(damageMethod);
    oldSetLayer=(__typeof__(oldSetLayer))method_getImplementation(setLayerMethod);
    method_setImplementation(gpuMethod,(IMP)gpu);
    method_setImplementation(drawMethod,(IMP)draw);
    method_setImplementation(quadsMethod,(IMP)quads);
    method_setImplementation(contentsMethod,(IMP)contents);
    method_setImplementation(damageMethod,(IMP)damageContents);
    method_setImplementation(setLayerMethod,(IMP)setLayer);
    method_setImplementation(scopeMethod,(IMP)scope);
    fprintf(stderr,"LB_PRESENTATION installed submitted-frame snapshot support\n");
}
