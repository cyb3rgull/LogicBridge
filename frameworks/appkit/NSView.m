/* Copyright (c) 2006-2007 Christopher J. W. Lloyd
                 2009-2010 Markus Hitter <mah@jump-ing.de>
                 2020 Lubos Dolezel

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. */

#include <stdarg.h>
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSViewController-Private.h>
#import <AppKit/NSClipView.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSCursor.h>
#import <AppKit/NSCursorRect.h>
#import <AppKit/NSDragging.h>
#import <AppKit/NSDraggingManager.h>

#import <AppKit/NSEvent.h>
#import <AppKit/NSGraphics.h>
#import <AppKit/NSGraphicsContextFunctions.h>
#import <AppKit/NSMenu.h>
#import <AppKit/NSObject+BindingSupport.h>
#import <AppKit/NSPasteboard.h>
#import <AppKit/NSPrintInfo.h>
#import <AppKit/NSPrintOperation.h>
#import <AppKit/NSRaise.h>
#import <AppKit/NSScrollView.h>
#import <AppKit/NSText.h>
#import <AppKit/NSTrackingArea.h>
#import <AppKit/NSAnimatorProxy.h>
#import <AppKit/NSView.h>
#import <AppKit/NSScreen.h>
#import <AppKit/NSBitmapImageRep.h>
#import <AppKit/NSViewBackingLayer.h>
#import <AppKit/NSLinkedOnOrAfter.h>
#import <AppKit/NSWindow-Private.h>
#import <AppKit/NSDocument.h>
#import <AppKit/NSWindowController.h>
#import <CoreGraphics/CGWindowPrivate.h>
#import <Foundation/NSKeyedArchiver.h>
#import <Onyx2D/O2Context.h>
#import <Onyx2D/O2Context_builtin_FT.h>
#import <Onyx2D/O2Surface.h>
#import <QuartzCore/CALayerContext.h>
#import <QuartzCore/CATransaction.h>
#import <AppKit/NSShadow.h>
#import <AppKit/NSLayoutAnchor.h>
#import <QuartzCore/CADisplayLink.h>
#import <Foundation/NSHashTable.h>
#import <objc/message.h>
#import <AppKit/NSLayoutConstraint.h>
#import <AppKit/NSLayoutGuide.h>
#import "NSLayoutConstraintInternal.h"

// Private to the print operation: whether a page of its PrintCore session is open
@interface NSPrintOperation (NSViewPrinting)
- (BOOL) _printCorePageIsOpen;
- (BOOL) _usesPrintCore;
@end

@interface NSPrintInfo (NSViewPrinting)
- (NSRect) _printableArea;
@end
#import "NSViewLayoutInternal.h"
#import "NSDisplayLinkInternal.h"
#import <AppKit/NSTextInput.h>
#import <AppKit/NSTextInputClient.h>
#import <objc/runtime.h>
#import <AppKit/NSTouch.h>
#include <math.h>
#include <mach-o/dyld_priv.h>
#import "NSGestureRecognizer-Private.h"
#import "DarlingLayout.h"
#import "NSGraphics-Private.h"

@class IBMetricsTable;

NSString *const NSViewFrameDidChangeNotification =
        @"NSViewFrameDidChangeNotification";
NSString *const NSViewBoundsDidChangeNotification =
        @"NSViewBoundsDidChangeNotification";
NSString *const NSViewFocusDidChangeNotification =
        @"NSViewFocusDidChangeNotification";
const NSNotificationName NSViewGlobalFrameDidChangeNotification =
        @"NSViewGlobalFrameDidChangeNotification";

const NSViewFullScreenModeOptionKey NSFullScreenModeApplicationPresentationOptions =
        @"NSFullScreenModeApplicationPresentationOptions";
const NSViewFullScreenModeOptionKey NSFullScreenModeAllScreens =
        @"NSFullScreenModeAllScreens";

@interface NSView (NSView_forward)
- (CGAffineTransform) transformFromWindow;
- (CGAffineTransform) transformToWindow;
- (CGAffineTransform) transformToLayer;
- (void) _trackingAreasChanged;
- (void) _removeAreaWithTag: (NSInteger) tag;
- (void) _addLayerToSuperlayer;
- (void) _synchronizeSublayerOrder;
- (void) _updateLayerVisibility;
- (void) _removeLayerFromSuperlayer;
- (void) _createLayersInTreeIfNeeded;
- (void) _removeLayerBackedViewsFromTree;
- (void) _layerBackSubviewsOverLayerBackedSiblings;
@end

@implementation _NSDisplayLinkTarget
- (instancetype)initWithOwner:(id)owner target:(id)target selector:(SEL)selector {
    if (!(self = [super init])) return nil;
    // A link made without a target, or with a selector the target does not implement, is a link that never calls back:
    // macOS returns such a link instead of raising (observed on 26.7.3 for the view, window and screen factories;
    // test: appkit-window-display-link).
    _owner = [[NSHashTable weakObjectsHashTable] retain];
    [_owner addObject:owner];
    _target = [target retain];
    _selector = selector;
    return self;
}
- (void)frame:(CADisplayLink *)link {
    id owner = [_owner anyObject];
    if ([owner respondsToSelector:@selector(minimumRefreshInterval)]) { // a screen: always (R562)
        if (_target != nil && _selector != NULL && [_target respondsToSelector:_selector])
            ((void (*)(id, SEL, id))objc_msgSend)(_target, _selector, link);
        return;
    }
    BOOL isView = [owner isKindOfClass:[NSView class]];
    NSWindow *window = isView ? [owner window] : owner;
    if (owner && _target != nil && _selector != NULL && [_target respondsToSelector:_selector] &&
        !(isView && [owner isHiddenOrHasHiddenAncestor]) && [window isVisible] &&
        ![window isMiniaturized] && [window screen])
        ((void (*)(id, SEL, id))objc_msgSend)(_target, _selector, link);
}
// The refresh rate of the screen the owner's window is on (the main screen
// while it has none), in Hz.
- (double)refreshRate {
    // The provider runs while the link is scheduled, possibly right before the
    // caller drops its last reference to the owner. Keep the autoreleased owner
    // from outliving that release.
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    id owner = [_owner anyObject];
    NSWindow *window = [owner isKindOfClass:[NSView class]] ? [owner window] : owner;
    BOOL isScreen = [owner respondsToSelector:@selector(minimumRefreshInterval)];
    NSScreen *screen = isScreen ? owner : [window screen];
    if (screen == nil)
        screen = [NSScreen mainScreen];
    NSTimeInterval interval = [screen minimumRefreshInterval];
    [pool drain];
    return interval > 0 ? 1.0 / interval : 0;
}
- (CADisplayLink *)displayLink {
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    // The link follows the refresh rate of the screen the window is on; the
    // proxy only holds its owner weakly and is owned by the link.
#if __BLOCKS__
    [link _setRefreshRateProvider:^double {
        return [self refreshRate];
    }];
#endif /* __BLOCKS__ */
    return link;
}
- (void)dealloc {
    [_owner release];
    [_target release];
    [super dealloc];
}
@end

// What -[NSView _observerForChangesInGeometryInWindow:] returns: while it is alive, the block runs (with the view) once at the start
// and then after the frame or bounds of the view or of one of its ancestors changed, after the view or one of its ancestors was
// added to or removed from a superview, and after the window was resized. Moving the window alone does not run it.
// The observer does not keep the view alive.
// QUIRK: the block also runs once, at once, inside the call that makes the observer, and a move of the window that does not resize it
// does not run it. Not documented (a private method). Evidence: black-box observation on macOS 26.7.3 (tier 2): the call count of
// the block after creating the observer, after a frame, bounds, ancestor frame, sibling frame, window move and window resize
// change, after removing the view from its superview and after moving it to another one. macOS 10.14.4 has no such method.
// Test: appkit-view-geometry-observer.
static NSString *const NSViewMovedInWindowNotification = @"_NSViewMovedInWindowNotification";
static int gGeometryObserverCount;

// Told to every observer, by the view that was added to or removed from a superview; cheap while there are none.
static void postViewMovedInWindow(NSView *view) {
    if (__atomic_load_n(&gGeometryObserverCount, __ATOMIC_RELAXED) > 0)
        [[NSNotificationCenter defaultCenter] postNotificationName: NSViewMovedInWindowNotification object: view];
}

#if __BLOCKS__
@interface _NSViewGeometryObserver : NSObject {
    NSHashTable *_view;
    void (^_block)(NSView *);
}
- (instancetype) initWithView: (NSView *) view block: (void (^)(NSView *)) block;
@end

@implementation _NSViewGeometryObserver
- (instancetype) initWithView: (NSView *) view block: (void (^)(NSView *)) block {
    if ((self = [super init]) == nil)
        return nil;
    _view = [[NSHashTable weakObjectsHashTable] retain];
    [_view addObject: view];
    _block = [block copy];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *name in [NSArray arrayWithObjects: NSViewFrameDidChangeNotification, NSViewBoundsDidChangeNotification, NSViewMovedInWindowNotification,
                             NSWindowDidResizeNotification, nil])
        [center addObserver: self selector: @selector(_changed:) name: name object: nil];
    __atomic_fetch_add(&gGeometryObserverCount, 1, __ATOMIC_RELAXED);
    // The call at the start (QUIRK above).
    _block(view);
    return self;
}
- (void) _changed: (NSNotification *) note {
    NSView *view = [_view anyObject];
    id source = [note object];

    if (view == nil)
        return;
    if ([source isKindOfClass: [NSView class]] ? ![view isDescendantOf: source] : [view window] != source)
        return;
    _block(view);
}
- (void) dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver: self];
    __atomic_fetch_sub(&gGeometryObserverCount, 1, __ATOMIC_RELAXED);
    [_view release];
    [_block release];
    [super dealloc];
}
@end
#endif /* __BLOCKS__ */

NSAppearance *NSAppearanceBeginCurrentDrawing(NSAppearance *appearance);
void NSAppearanceEndCurrentDrawing(NSAppearance *previous);
static void layoutInputsChanged(NSView *self);
// LogicBridge: every display cycle asked every view of the window whether its constraints need an update. The walk is left out when
// none was marked and no view changed its superview since the last walk over the same tree (views are marked from other threads too).
static uint64_t constraintFlagChanges = 1;
static void LBConstraintFlagsSet(void) { __atomic_add_fetch(&constraintFlagChanges, 1, __ATOMIC_RELAXED); }
static struct { NSView *root; uint64_t at; } constraintWalks[8]; // main thread
static __thread int constraintWalkDepth;

@interface NSView ()
- (BOOL) _isDetachedLayoutItem: (id) item;
- (void) _setDefaultLayoutPriorities;
- (void) _removeFromSuperviewSendingMoveHooks: (BOOL) moveHooks;
- (CGFloat) _printScaleOfOperation: (NSPrintOperation *) operation;
- (void) _dragImage: (NSImage *) image atWindowLocation: (NSPoint) location offset: (NSSize) offset event: (NSEvent *) event pasteboard: (NSPasteboard *) pasteboard source: (id) source slideBack: (BOOL) slideBack;
@end

// The view is the delegate of the backing layer it makes. The conformance is declared here and not by the public
// header, which would have to import QuartzCore: its -frame (a CGRect) would then be what a message to an id
// resolves to in code for the 32-bit slice, where NSRect and CGRect differ.
@interface NSView (NSViewLayerDelegate) <CALayerDelegate>
@end

static char LBBackingPartialKey;
// (R559: only a handful of views have one, and every view that moved, with all in it, was asked: a mark by address says at once that there is none.)
static uint8_t LBMayBePartial[4096];
static inline size_t LBPartialSlot(id view) { return (size_t) (((uintptr_t) view >> 4) * 0x9E3779B97F4A7C15ull >> 52); }
static inline NSValue *LBPartialOf(id view) { return LBMayBePartial[LBPartialSlot(view)] ? objc_getAssociatedObject(view, &LBBackingPartialKey) : nil; }
static void LBSetPartial(id view, NSValue *part) {
    if (part != nil) LBMayBePartial[LBPartialSlot(view)] = 1;
    else if (!LBMayBePartial[LBPartialSlot(view)]) return;
    objc_setAssociatedObject(view, &LBBackingPartialKey, part, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@implementation NSView (NSViewLayerDelegate)
// LogicBridge: the backing layer of a layer-backed view is told to display (-[CALayer setNeedsDisplay], which programs
// also call on a view's layer): the view provides its contents, as on macOS - -updateLayer when it wants to update the
// layer itself, otherwise its drawing of what it shows, into the bitmap it keeps. Without this the layer drew an
// empty bitmap of its own (the size of the whole view, 124 MB for Logic's arrange area at 4K) over the view's
// drawing: tracks vanished while scrolling, and every such display took over 60 ms.
// LogicBridge: a view is also the delegate of layers it adds itself (a graph view's curve and point layers, for
// example), which it draws in -drawLayer:inContext:. Since a delegate answering -displayLayer: takes over the layer's
// display, those layers are displayed here as -[CALayer display] does without such a delegate: the layer's
// -drawInContext: (the delegate's -drawLayer:inContext:) into a bitmap of its bounds at its contentsScale, which then
// becomes its contents. Without this they stayed empty (Retro Synth's filter, envelope and LFO graphs).

// LogicBridge diagnostic (LB_TRACE_DELEGATED_LAYERS=1): who marks such a layer as needing display.
static IMP LBOriginalSetNeedsDisplay;
static void LBPrintCallers(const char *tag) {
    void **fp = (void **) __builtin_frame_address(1);
    for (int i = 0; i < 6 && fp != NULL; i++) {
        void *ret = fp[1];
        Dl_info info;
        if (ret != NULL && dladdr(ret, &info) && info.dli_fname != NULL) {
            const char *name = strrchr(info.dli_fname, '/');
            fprintf(stderr, "%s %d %s+0x%lx %s\n", tag, i, name ? name + 1 : info.dli_fname,
                    (unsigned long) ((char *) ret - (char *) info.dli_fbase), info.dli_sname ? info.dli_sname : "?");
        }
        void **next = (void **) fp[0];
        if (next <= fp)
            break;
        fp = next;
    }
}
static void LBTracingSetNeedsDisplay(CALayer *layer, SEL cmd) {
    id delegate = [layer delegate];
    if (delegate != nil && [delegate isKindOfClass: [NSView class]] && [(NSView *) delegate layer] != layer &&
        [delegate respondsToSelector: @selector(drawLayer:inContext:)]) {
        fprintf(stderr, "LB_DELEGATED_LAYER_DIRTY %p delegate=%s\n", layer, object_getClassName(delegate));
        LBPrintCallers("LB_DELEGATED_LAYER_DIRTY_CALLER");
    }
    ((void (*)(id, SEL)) LBOriginalSetNeedsDisplay)(layer, cmd);
}
static void LBDisplayDelegatedLayer(CALayer *layer) {
    CGRect bounds = [layer bounds];
    CGFloat scale = [layer contentsScale];
    if (!(scale > 0))
        scale = 1;
    size_t width = (size_t) ceil(MAX(bounds.size.width, 0) * scale);
    size_t height = (size_t) ceil(MAX(bounds.size.height, 0) * scale);
    if (width == 0 || height == 0) {
        [layer setContents: nil];
        return;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, colorSpace,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);
    if (context == NULL)
        return;
    CGContextClearRect(context, CGRectMake(0, 0, width, height));
    // Layer coordinates: the bounds origin is the bitmap's bottom-left corner, or its top-left corner when the
    // layer's content is flipped.
    if ([layer contentsAreFlipped]) {
        CGContextTranslateCTM(context, 0, height);
        CGContextScaleCTM(context, 1, -1);
    }
    CGContextScaleCTM(context, scale, scale);
    CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
    [layer drawInContext: context];
    CGImageRef image = CGBitmapContextCreateImage(context);
    // LogicBridge diagnostic (LB_TRACE_DELEGATED_LAYERS=1): each such display, with the layer's place in the tree.
    static int trace = -1;
    if (trace < 0) {
        trace = getenv("LB_TRACE_DELEGATED_LAYERS") != NULL;
        if (trace) {
            Method method = class_getInstanceMethod(objc_getClass("CALayer"), @selector(setNeedsDisplay));
            LBOriginalSetNeedsDisplay = method_setImplementation(method, (IMP) LBTracingSetNeedsDisplay);
        }
    }
    if (trace) {
        CALayer *superlayer = [layer superlayer];
        CALayer *top = layer;
        int depth = 0;
        while ([top superlayer] != nil && depth < 64) {
            top = [top superlayer];
            depth++;
        }
        {
            void **fp = (void **) __builtin_frame_address(0);
            for (int i = 0; i < 12 && fp != NULL; i++) {
                void *ret = fp[1];
                Dl_info info;
                if (ret != NULL && dladdr(ret, &info) && info.dli_fname != NULL) {
                    const char *name = strrchr(info.dli_fname, '/');
                    fprintf(stderr, "LB_DELEGATED_LAYER_CALLER %d %s+0x%lx %s\n", i, name ? name + 1 : info.dli_fname,
                            (unsigned long) ((char *) ret - (char *) info.dli_fbase), info.dli_sname ? info.dli_sname : "?");
                }
                void **next = (void **) fp[0];
                if (next <= fp)
                    break;
                fp = next;
            }
        }
        fprintf(stderr, "LB_DELEGATED_LAYER_TREE depth=%d top=%s(%s) topContents=%d\n", depth, object_getClassName(top),
                [top delegate] != nil ? object_getClassName([top delegate]) : "-", [top contents] != nil);
        for (NSString *key in [layer animationKeys]) {
            id animation = [layer animationForKey: key];
            NSString *path = [animation respondsToSelector: @selector(keyPath)] ? [animation performSelector: @selector(keyPath)] : @"-";
            fprintf(stderr, "LB_DELEGATED_LAYER_ANIMATION key=%s class=%s keyPath=%s begin=%.3f duration=%.3f speed=%.2f repeat=%.1f "
                    "removedOnCompletion=%d now=%.3f layerNow=%.3f\n", [key UTF8String], object_getClassName(animation),
                    [path UTF8String], [(CAAnimation *) animation beginTime], [(CAAnimation *) animation duration],
                    [(CAAnimation *) animation speed], [(CAAnimation *) animation repeatCount],
                    [(CAAnimation *) animation isRemovedOnCompletion], CACurrentMediaTime(), [layer convertTime: CACurrentMediaTime() fromLayer: nil]);
        }
        CATransform3D t = [layer transform], st = [superlayer sublayerTransform];
        CGPoint anchor = [layer anchorPoint];
        CGRect superBounds = [superlayer bounds];
        fprintf(stderr, "LB_DELEGATED_LAYER_GEOMETRY transform=%.3f,%.3f,%.3f,%.3f,%.1f,%.1f superSublayerTransform=%.3f,%.3f anchor=%.2f,%.2f "
                "frame=%.0f,%.0f %.0fx%.0f superBounds=%.0f,%.0f %.0fx%.0f\n", t.m11, t.m12, t.m21, t.m22, t.m41, t.m42,
                st.m11, st.m22, anchor.x, anchor.y, [layer frame].origin.x, [layer frame].origin.y, [layer frame].size.width,
                [layer frame].size.height, superBounds.origin.x, superBounds.origin.y, superBounds.size.width, superBounds.size.height);
        fprintf(stderr, "LB_DELEGATED_LAYER %s %p delegate=%s bounds=%.0fx%.0f at %.0f,%.0f scale=%.2f %zux%zu hidden=%d "
                "opacity=%.2f super=%s(%s) superHidden=%d\n", object_getClassName(layer), layer,
                object_getClassName([layer delegate]), bounds.size.width, bounds.size.height, [layer position].x,
                [layer position].y, scale, width, height, [layer isHidden], [layer opacity], object_getClassName(superlayer),
                superlayer != nil ? object_getClassName([superlayer delegate]) : "-", [superlayer isHidden]);
        fflush(stderr);
    }
    [layer setContents: (id) image];
    if (image != NULL)
        CGImageRelease(image);
    CGContextRelease(context);
}

- (void) displayLayer: (CALayer *) layer {
    if (layer != _layer) {
        // Only a view that draws such layers (it implements -drawLayer:inContext:; NSView does not) gets them drawn;
        // the contents of any other layer it is the delegate of stay as the client set them.
        if (layer != nil && [self respondsToSelector: @selector(drawLayer:inContext:)])
            LBDisplayDelegatedLayer(layer);
        return;
    }
    if ([self wantsUpdateLayer]) {
        [self updateLayer];
        return;
    }
    // LogicBridge: the view is marked with NSView's own invalidation, not through the public methods a subclass may
    // override. Logic's MAPlgGraphControl overrides -setNeedsDisplay: to mark its layer and its graph sublayers as
    // needing display (without calling super): through the override every display of its layer asked for the next
    // one, and the layer and its graphs were redrawn on every frame (about 1300 times per graph in 20 s).
    static void (*markAll)(id, SEL, BOOL);
    static void (*markRect)(id, SEL, NSRect);
    if (markAll == NULL) {
        markRect = (void (*)(id, SEL, NSRect)) class_getMethodImplementation([NSView class], @selector(setNeedsDisplayInRect:));
        markAll = (void (*)(id, SEL, BOOL)) class_getMethodImplementation([NSView class], @selector(setNeedsDisplay:));
    }
    NSValue *partial = LBPartialOf(self);
    if (partial != nil)
        markRect(self, @selector(setNeedsDisplayInRect:), [partial rectValue]);
    else
        markAll(self, @selector(setNeedsDisplay:), YES);
    [self displayIfNeeded];
}
@end


// LogicBridge diagnostic (LB_PERF=1): where the time of a display pass goes. -drawRect: time per view class (the
// time of a view excludes its subviews, which are drawn after it) and the time of rendering layer trees.
// LBPerfReport prints the entries of the pass, largest first, and clears them.
#include <objc/runtime.h>
#define LB_PERF_SLOTS 256
static struct { const char *name; double seconds; double area; unsigned calls; } LBPerfSlots[LB_PERF_SLOTS];
static int LBPerfCount;
BOOL LBPerfEnabled(void) {
    static int enabled = -1;
    if (enabled < 0)
        enabled = getenv("LB_PERF") != NULL;
    return enabled;
}
void LBPerfAdd(const char *name, double seconds, double area) {
    int i;
    for (i = 0; i < LBPerfCount; i++)
        if (LBPerfSlots[i].name == name || strcmp(LBPerfSlots[i].name, name) == 0)
            break;
    if (i == LBPerfCount) {
        if (LBPerfCount == LB_PERF_SLOTS)
            return;
        LBPerfSlots[LBPerfCount++].name = name;
        LBPerfSlots[i].seconds = 0; LBPerfSlots[i].area = 0; LBPerfSlots[i].calls = 0;
    }
    LBPerfSlots[i].seconds += seconds; LBPerfSlots[i].area += area; LBPerfSlots[i].calls++;
}
void LBPerfReport(int top) {
    double all = 0;
    unsigned calls = 0;
    for (int i = 0; i < LBPerfCount; i++) { all += LBPerfSlots[i].seconds; calls += LBPerfSlots[i].calls; }
    fprintf(stderr, "LB_PERF   accounted %.1fms in %d entries, %u calls\n", all * 1000.0, LBPerfCount, calls);
    for (int n = 0; n < top; n++) {
        int best = -1;
        for (int i = 0; i < LBPerfCount; i++)
            if (LBPerfSlots[i].seconds > 0 && (best < 0 || LBPerfSlots[i].seconds > LBPerfSlots[best].seconds))
                best = i;
        if (best < 0)
            break;
        fprintf(stderr, "LB_PERF   %-40s %7.1fms calls=%u area=%.0f\n", LBPerfSlots[best].name, LBPerfSlots[best].seconds * 1000.0,
                LBPerfSlots[best].calls, LBPerfSlots[best].area);
        LBPerfSlots[best].seconds = 0;
    }
    LBPerfCount = 0;
}

// LogicBridge: the bitmap a layer-backed view draws into is kept with the view between display passes (it used to be
// allocated, zeroed and filled with a copy of the layer's contents for every pass of every view), and a view that
// has nothing to draw gets none: a view whose class does not override -drawRect: draws nothing, and a view that
// updates its layer itself (-wantsUpdateLayer) needs no bitmap either. Measured on the Logic main window
// (3072x1628): clearing, allocating and copying these bitmaps was about 70 % of a display pass.
static char LBBackingContextKey;
// LogicBridge: the part of a very large layer-backed view that has a bitmap (see -_lockFocusInContext:).
// LogicBridge: what a layer-backed view has drawn (see LBStillDrawn): the area known to be drawn, and the area marked since
// then, as it was marked - a pass draws and clears only the visible part of a mark, so a hidden or scrolled-away part would
// otherwise pass as drawn. The rest identifies the picture: another bitmap, layer, scale or other bounds is another picture.
static char LBDrawnStateKey;
typedef struct {
    NSRect drawn, marked, bounds;
    const void *layer;
    size_t width, height;
    CGFloat scale;
    const void *appearance; // compared only, never used
    int key, usesKey, colors; // whether the window was the key window, whether the drawing depends on that, and the generation of the system colors
} LBDrawnState;
static LBDrawnState *LBDrawnStateOf(NSView *view) {
    return [(NSMutableData *) objc_getAssociatedObject(view, &LBDrawnStateKey) mutableBytes];
}
static void LBMarkDrawnStale(NSView *view, NSRect rect) {
    LBDrawnState *state = LBDrawnStateOf(view);
    if (state != NULL)
        state->marked = NSIsEmptyRect(state->marked) ? rect : NSUnionRect(state->marked, rect);
}
static BOOL LBStillDrawn(NSView *view, NSRect rect, BOOL updatesLayer);
static __thread NSView *LBClearBacking; // the view whose bitmap was made just now and has nothing in it yet
static BOOL LBViewOverridesDrawRect(NSView *view);
static NSRect LBNotYetDrawn(NSView *view, NSRect rect);
static BOOL LBIsLive(NSView *view);
static BOOL LBHoldsBack(NSView *view);
static BOOL LBPassesBy(NSView *view);
static double LBDrawTime(void);
static const void *LBResizedWindow;
static void LBServed(NSView *view, CFAbsoluteTime took);
static NSMutableArray *LBLiveViews; // the views being resized, while there are any
static BOOL LBTakesTurns(NSView *view);
static BOOL LBTellsMuch(NSView *view);
static BOOL LBMakeRoom(NSView *view, NSRect from, NSRect to);
static BOOL LBSameShown(NSView *view);
static CGRect LBContentsPlace(NSView *view, NSRect part);
static void LBForgetDrawn(NSView *view) {
    objc_setAssociatedObject(view, &LBDrawnStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static const CGFloat LBMaxBackingSide = 8192, LBMaxBackingPixels = 24.0 * 1024 * 1024, LBBackingMargin = 384;
// The part of a very large view that gets a bitmap: what is visible and a margin around it, always of the same size
// (moved inside the bounds at their edges instead of cut off), so that scrolling only moves the bitmap and never
// needs a new one of another size.
static NSRect LBPartialAround(NSRect visible, NSRect bounds) {
    if (getenv("LB_PARTIAL_OLD") != NULL)
        return NSIntegralRect(NSIntersectionRect(NSInsetRect(visible, -LBBackingMargin, -LBBackingMargin), bounds));
    // In steps of 64 points, so that the fractions by which the visible size varies while scrolling do not change it.
    // (R555: at the bounds in steps of 4 points, somewhat beyond them: whole pixels at every scale. It was cut to whole points, 805 of a
    // view 805.2 high; so it never held all that was visible, and Logic's tracks got a new bitmap, drawn in full, at every step of a divider.)
    // (R557: while one drags, in large steps. The tracks above the divider of the editor got a new bitmap of 15 MB at every second step.)
    CGFloat step = LBLiveViews != nil ? 128 : 4;
    CGFloat w = MIN(ceil((visible.size.width + 2 * LBBackingMargin) / 64) * 64, ceil(bounds.size.width / step) * step);
    CGFloat h = MIN(ceil((visible.size.height + 2 * LBBackingMargin) / 64) * 64, ceil(bounds.size.height / step) * step);
    CGFloat x = MAX(NSMinX(bounds), MIN(NSMinX(visible) - LBBackingMargin, NSMaxX(bounds) - w));
    CGFloat y = MAX(NSMinY(bounds), MIN(NSMinY(visible) - LBBackingMargin, NSMaxY(bounds) - h));
    // Whole points, with the size not depending on where the part is (NSIntegralRect could add a point).
    return NSMakeRect(floor(x), floor(y), ceil(w), ceil(h));
}
// The view whose focus is taken to draw one part of it, and that part.
static __thread NSView *LBDisplayedView;
static __thread NSRect LBDisplayedRect;
// The view whose -unlockFocus ends a display of `LBDrawnRect` (its coordinates), and that rect.
static NSView *LBDrawnRectView;
static NSRect LBDrawnRect;
// Unlock a failed drawing without publishing it as a completed layer update.
static __thread NSView *LBUnsuccessfulDrawView;

// A bitmap context for a layer-backed view in a window with a backing scale factor other than 1: `scale` pixels
// per point. The scale is part of the device transform, not of the CTM, like the window's own context
// (Win32DrawingContext, X11DrawingContext).
// It knows whether anything was drawn since its bitmap was empty. Many views that override -drawRect: draw nothing (split views, clip
// views, containers, the rows of a table): their layers get no picture at all then, instead of an empty one that is cleared, sent to
// the GPU and blended over the whole window whenever something changes.
@interface NSViewScaledLayerContext : O2Context_builtin_FT
@end
static char LBTouchedKey;
static void *volatile LBLastTouched; // the context marked last, which need not be marked again
// The companion's account of which part of the bitmap is of one colour (companion/fast_fill.m).
extern CGFloat O2GStatePointSize(id state);
static void (*LBTellWhatIsLost)(id context, BOOL all, CGRect reach);
static void (*LBTellWhatIsCopied)(id from, id to, long dx, long dy, long x0, long y0, long x1, long y1);
static void LBPlainLost(id context, BOOL all) {
    if (LBTellWhatIsLost != NULL)
        LBTellWhatIsLost(context, all, CGRectNull);
}
static void LBTouch(id context) {
    if (LBLastTouched == (void *) context)
        return;
    objc_setAssociatedObject(context, &LBTouchedKey, context, OBJC_ASSOCIATION_ASSIGN);
    LBLastTouched = (void *) context;
}
static void LBUntouch(id context) {
    LBLastTouched = NULL;
    objc_setAssociatedObject(context, &LBTouchedKey, nil, OBJC_ASSOCIATION_ASSIGN);
}
@implementation NSViewScaledLayerContext
+ (void) _lbTellWhatIsLost: (void (*)(id, BOOL, CGRect)) lost copied: (void (*)(id, id, long, long, long, long, long, long)) copied {
    LBTellWhatIsLost = lost;
    LBTellWhatIsCopied = copied;
}
// Where these glyphs can be, in pixels: along their advances, with room for what reaches out of them.
static CGRect LBGlyphReach(O2Context *context, const O2Size *advances, size_t count) {
    if (advances == NULL)
        return CGRectNull;
    O2AffineTransform text = O2ContextGetTextRenderingMatrix(context);
    CGAffineTransform user = CGContextGetUserSpaceToDeviceSpaceTransform((CGContextRef) context);
    CGFloat size = O2GStatePointSize(O2ContextCurrentGState(context)), room = fabs(size) * 3 * MAX(hypot(text.a, text.b), hypot(text.c, text.d));
    CGFloat x = 0, y = 0, low[2] = {0, 0}, high[2] = {0, 0};
    for (size_t i = 0; i < count; i++) {
        x += advances[i].width;
        y += advances[i].height;
        low[0] = MIN(low[0], x); high[0] = MAX(high[0], x);
        low[1] = MIN(low[1], y); high[1] = MAX(high[1], y);
    }
    CGRect box = CGRectMake(low[0], low[1], high[0] - low[0], high[1] - low[1]);
    CGAffineTransform t = CGAffineTransformMake(text.a, text.b, text.c, text.d, text.tx, text.ty), u = user;
    u.tx = text.tx;
    u.ty = text.ty;
    CGRect along = CGRectUnion(CGRectApplyAffineTransform(box, t), CGRectApplyAffineTransform(box, u));
    return CGRectInset(along, -room - 2, -room - 2);
}
// The same for the bitmap of a window (Win32DrawingContext).
__attribute__((visibility("hidden"))) void LBWindowBitmapLost(O2Context *context, CGRect reach) {
    if (LBTellWhatIsLost != NULL)
        LBTellWhatIsLost(context, NO, reach);
}
__attribute__((visibility("hidden"))) void LBWindowGlyphsLost(O2Context *context, const O2Size *advances, size_t count) {
    if (LBTellWhatIsLost != NULL && count > 0)
        LBTellWhatIsLost(context, NO, LBGlyphReach(context, advances, count));
}
- (void) drawPath: (O2PathDrawingMode) mode { LBTouch(self); [super drawPath: mode]; }
- (void) showGlyphs: (const O2Glyph *) glyphs advances: (const O2Size *) advances count: (size_t) count {
    LBTouch(self);
    if (LBTellWhatIsLost != NULL && count > 0)
        LBTellWhatIsLost(self, NO, LBGlyphReach(self, advances, count));
    [super showGlyphs: glyphs advances: advances count: count]; }
- (void) copyBitsInRect: (O2Rect) rect toPoint: (O2Point) point gState: (NSInteger) number { LBTouch(self); LBPlainLost(self, NO); [super copyBitsInRect: rect toPoint: point gState: number]; }
- (void) drawShading: (O2Shading *) shading { LBTouch(self); LBPlainLost(self, NO); [super drawShading: shading]; }
- (void) drawImage: (O2Image *) image inRect: (O2Rect) rect {
    LBTouch(self);
    if (LBTellWhatIsLost != NULL)
        LBTellWhatIsLost(self, NO, CGRectApplyAffineTransform(CGRectStandardize(CGRectMake(rect.origin.x, rect.origin.y, rect.size.width, rect.size.height)), CGContextGetUserSpaceToDeviceSpaceTransform((CGContextRef) self)));
    [super drawImage: image inRect: rect]; }
- (void) drawLayer: (O2LayerRef) layer inRect: (O2Rect) rect { LBTouch(self); LBPlainLost(self, NO); [super drawLayer: layer inRect: rect]; }
- (void) beginTransparencyLayerWithInfo: (NSDictionary *) info { LBTouch(self); LBPlainLost(self, NO); [super beginTransparencyLayerWithInfo: info]; }
// (somebody wrote into the bitmap's bytes)
- (void) _lbPixelsChanged {
    LBTouch(self);
    LBPlainLost(self, YES);
}
// Whether the clip (a mask, if it is no rectangle) lets all of this part of the bitmap through.
- (BOOL) _lbClipLetsThrough: (CGRect) part {
    if (_clipMask == nil)
        return YES;
    const uint8_t *through = O2SurfaceGetPixelBytes(_clipMask);
    size_t row = O2SurfaceGetBytesPerRow(_clipMask);
    long x0 = (long) part.origin.x, y0 = (long) part.origin.y, x1 = x0 + (long) part.size.width, y1 = y0 + (long) part.size.height;
    if (through == NULL || x0 < 0 || y0 < 0 || x1 > (long) O2SurfaceGetWidth(_clipMask) || y1 > (long) O2SurfaceGetHeight(_clipMask))
        return NO;
    for (long y = y0; y < y1; y++)
        for (long x = x0; x < x1; x++)
            if (through[(size_t) y * row + (size_t) x] != 0xFF)
                return NO;
    return YES;
}
- (void) endTransparencyLayer { LBTouch(self); LBPlainLost(self, NO); [super endTransparencyLayer]; }
- (id) initWithSurface: (O2Surface *) surface scale: (CGFloat) scale {
    if ((self = [super initWithSurface: surface flipped: NO]) != nil) {
        _userToDeviceTransform = O2AffineTransformMake(scale, 0, 0, -scale, 0, O2SurfaceGetHeight(surface));
        O2ContextSetCTM(self, O2AffineTransformIdentity);
    }
    return self;
}
@end

static CGContextRef NSViewCreateScaledLayerContext(size_t width, size_t height, CGFloat scale) {
    if (width == 0 || height == 0 || width > 16384 || height > 16384)
        return NULL;
    O2ColorSpaceRef colorSpace = O2ColorSpaceCreateDeviceRGB();
    O2Surface *surface = [[O2Surface alloc] initWithBytes: NULL
                                                    width: width
                                                   height: height
                                         bitsPerComponent: 8
                                              bytesPerRow: 0
                                               colorSpace: colorSpace
                                               bitmapInfo: kO2ImageAlphaPremultipliedFirst | kO2BitmapByteOrder32Little];
    O2ColorSpaceRelease(colorSpace);
    if (surface == nil)
        return NULL;
    NSViewScaledLayerContext *context = [[NSViewScaledLayerContext alloc] initWithSurface: surface scale: scale];
    LBLastTouched = NULL; // (it may be at the address of an earlier one)
    if (context != nil && LBTellWhatIsCopied != NULL)
        LBTellWhatIsCopied(nil, context, 0, 0, 0, 0, (long) width, (long) height);
    [surface release];
    return (CGContextRef) context;
}
// The bitmap as if it was new. (R553: 22 MB of new memory took 48 ms, at every step while one zoomed a large project.)
static BOOL LBBlankAgain(CGContextRef context) {
    uint8_t *bytes = CGBitmapContextGetData(context);
    if (bytes == NULL)
        return NO;
    memset(bytes, 0, CGBitmapContextGetBytesPerRow(context) * CGBitmapContextGetHeight(context));
    objc_setAssociatedObject((id) context, &LBTouchedKey, nil, OBJC_ASSOCIATION_ASSIGN);
    LBLastTouched = NULL;
    if (LBTellWhatIsCopied != NULL)
        LBTellWhatIsCopied(nil, (id) context, 0, 0, 0, 0, (long) CGBitmapContextGetWidth(context), (long) CGBitmapContextGetHeight(context));
    return YES;
}
static unsigned LBPictureNumber(void); // of the drag that goes on; 0: none, or not the main thread
// Whether the bitmap is known to be empty. Who writes into its bytes without a drawing call is found by looking at some rows.
static BOOL LBIsEmptyBitmap(CGContextRef context) {
    static int off = -1;
    if (off < 0)
        off = getenv("LB_NO_EMPTY_BITMAPS") != NULL;
    if (off || context == NULL || object_getClass((id) context) != [NSViewScaledLayerContext class] || objc_getAssociatedObject((id) context, &LBTouchedKey) != nil)
        return NO;
    // (R556: several times for each bitmap in every picture while a window's edge is dragged, 0.7 ms: once is enough for a few pictures.)
    static struct { CGContextRef context; unsigned picture; } looked[256];
    unsigned slot = (unsigned) (((uintptr_t) context >> 4) * 0x9E3779B97F4A7C15ull >> 56), picture = LBPictureNumber();
    if (picture != 0 && looked[slot].context == context && picture - looked[slot].picture < 8)
        return YES;
    const uint8_t *bytes = CGBitmapContextGetData(context);
    size_t row = CGBitmapContextGetBytesPerRow(context), width = CGBitmapContextGetWidth(context), height = CGBitmapContextGetHeight(context);
    for (size_t i = 0; bytes != NULL && i < 8; i++) {
        const uint64_t *line = (const uint64_t *) (bytes + (height * (2 * i + 1) / 16) * row);
        for (size_t x = 0; x < width / 2; x++)
            if (line[x] != 0) {
                LBTouch((id) context);
                return NO;
            }
    }
    looked[slot].context = context;
    looked[slot].picture = picture;
    return YES;
}
// Whether the layer shows this bitmap (nothing while it is empty).
static BOOL LBShowsBitmap(NSView *view, CGContextRef context) {
    id contents = [[view layer] contents];
    return contents == [(id) context surface] || (contents == nil && LBIsEmptyBitmap(context));
}
// updateLayer uses a dummy focus context for its own view. A synchronous
// display of a different view in that callback still needs normal backing.
typedef struct LBNoBackingFocusScope {
    NSView *view;
    struct LBNoBackingFocusScope *previous;
} LBNoBackingFocusScope;

static __thread LBNoBackingFocusScope *LBNoBackingFocusScopes;

static BOOL LBFocusWithoutBackingForView(NSView *view) {
    for (LBNoBackingFocusScope *scope = LBNoBackingFocusScopes; scope != NULL; scope = scope->previous)
        if (scope->view == view)
            return YES;
    return NO;
}
static BOOL LBViewOverridesDrawRect(NSView *view) {
    static IMP base;
    if (base == NULL)
        base = [NSView instanceMethodForSelector: @selector(drawRect:)];
    return [view methodForSelector: @selector(drawRect:)] != base;
}
// LogicBridge diagnostic (LB_TRACE_DRAW=<class name>): while a view of that class draws, the colours it sets are
// logged (see NSColor_CGColor.m).
int LBTraceDrawDepth;
const char *LBTraceDrawClass(void) {
    static const char *name;
    static BOOL read;
    if (!read) {
        name = getenv("LB_TRACE_DRAW");
        read = YES;
        if (name != NULL)
            fprintf(stderr, "LB_DRAW tracing views whose class name contains \"%s\"\n", name);
    }
    return name;
}
static BOOL LBTraceDrawMatches(id view) {
    const char *wanted = LBTraceDrawClass();
    if (wanted == NULL)
        return NO;
    NSString *name = NSStringFromClass(object_getClass(view));
    return [name rangeOfString: [NSString stringWithUTF8String: wanted]].location != NSNotFound;
}

// LB_TRACE_MARK=<class>: who marks such a view for display (or draws it), with the callers' addresses (tools/marks.py names them).
static CFAbsoluteTime LBNoticed(NSView *view);
static void LBTraceMark(NSView *view, const char *what, NSRect rect) {
    static const char *wanted = (const char *) -1;
    if (wanted == (const char *) -1)
        wanted = getenv("LB_TRACE_MARK") != NULL ? strdup(getenv("LB_TRACE_MARK")) : NULL;
    if (wanted == NULL || strcmp(object_getClassName(view), wanted) != 0)
        return;
    char line[2048]; int at = snprintf(line, sizeof line, "LB_MARK %s %.0f %.1f,%.1f %.1fx%.1f", what, CFAbsoluteTimeGetCurrent() * 1000 - 8.2e14, rect.origin.x, rect.origin.y, rect.size.width, rect.size.height);
    void **frame = __builtin_frame_address(0);
    for (int i = 0; i < 24 && frame != NULL && at < 1900; i++) {
        void *from = frame[1]; void **next = frame[0]; Dl_info info;
        if (from == NULL || dladdr(from, &info) == 0 || info.dli_fname == NULL)
            break;
        const char *slash = strrchr(info.dli_fname, '/');
        at += snprintf(line + at, sizeof line - at, " %.24s+0x%lx", slash != NULL ? slash + 1 : info.dli_fname, (unsigned long) ((uintptr_t) from - (uintptr_t) info.dli_fbase));
        if (next <= frame || (uintptr_t) next - (uintptr_t) frame > 1 << 20)
            break;
        frame = next;
    }
    fprintf(stderr, "%s\n", line);
}

@implementation NSView

// QUIRK: a new view needs its constraints updated and needs layout, so the first layout pass over it calls
// -updateConstraints once and -layout once, with no invalidation by the caller. Apps add their constraints
// in -updateConstraints and rely on that first call. Not documented. Evidence: black-box observation on
// macOS 26.1 and 26.7.3 and Mac OS X 10.14.4 (tier 2): a view made with -initWithFrame: or decoded from a keyed
// archive reports needsUpdateConstraints and needsLayout YES right after creation, in a parent that is not in a
// window and in a window, and the first layout pass calls each override once and clears both flags; later
// passes call neither.
// Test: tests/appkit-view-first-layout-pass.m (first pass counts; passes unchanged on those macOS versions)
static void LBSubtreeNeedsLayout(NSView *self) {
    for (NSView *p = self->_superview; p != nil && !NS_EXTRA(NSView, p)->_hasDescendantNeedsLayout; p = p->_superview)
        NS_EXTRA(NSView, p)->_hasDescendantNeedsLayout = YES;
}
static void markNewViewNeedsLayout(NSView *self) {
    NS_EXTRA(NSView, self)->_needsUpdateConstraints = YES;
    LBConstraintFlagsSet();
    NS_EXTRA(NSView, self)->_needsLayout = YES;
    LBSubtreeNeedsLayout(self);
}

// A view that has an identifier and invalidated its restorable state is asked to encode it
// when the window's state is saved.
- (void) invalidateRestorableState {
    NS_EXTRA(NSView, self)->_restorableStateInvalidated = YES;
    [super invalidateRestorableState];
}

// The solver gave a subview of this view a new frame: this view's -layout runs after the solve, for the
// -layout of a host that sets that subview's frame itself to answer after it.
- (void) _solverMovedSubview {
    NS_EXTRA(NSView, self)->_needsLayout = YES;
    LBSubtreeNeedsLayout(self);
}

- (BOOL) _hasInvalidatedRestorableState {
    return NS_EXTRA(NSView, self)->_restorableStateInvalidated;
}

NS_EXTRA_SYNTHESIZE_COPY(NSView, identifier, _identifier, NSUserInterfaceItemIdentifier, identifier, setIdentifier:)
- (BOOL) translatesAutoresizingMaskIntoConstraints {
    return NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints;
}

- (void) setTranslatesAutoresizingMaskIntoConstraints: (BOOL) flag {
    if (NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints == flag)
        return;
    NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints = flag;
    layoutInputsChanged(self);
}
NS_EXTRA_SYNTHESIZE_RETAIN(NSView, appearance, _appearance, NSAppearance *, appearance, setAppearance:)
// Until the application sets it, the property is YES for programs linked
// against SDK 10.15 or later and NO for older ones (the NSView.h documentation
// of the NSOpenGLSurfaceResolution category). A program's SDK version is what
// dyld reports for its executable.
- (BOOL) wantsBestResolutionOpenGLSurface {
    if (NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurfaceSet)
        return NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurface;
    return dyld_get_program_sdk_version() >= DYLD_MACOSX_VERSION_10_15;
}

- (void) setWantsBestResolutionOpenGLSurface: (BOOL) value {
    NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurface = value;
    NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurfaceSet = YES;
}

static void configureLayerMask(NSView *self);
extern __attribute__((visibility("hidden"))) void LBForgetMovedView(const void *view); // NSWindow.m
static inline void configureLayerGeometry(NSView *self);

static BOOL NSViewLayersEnabled = YES;
static BOOL NSShowAllViews = NO;

+ (void) initialize {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    //NSViewLayersEnabled = [defaults boolForKey: @"NSViewLayersEnabled"];
    NSShowAllViews = [defaults boolForKey: @"NSShowAllViews"];
}

+ (BOOL) requiresConstraintBasedLayout {
    return NO;
}

- (NSColor *) _borderColorForNSShowAllViews {
    return [NSColor orangeColor];
}

+ (NSView *) focusView {
    return [NSCurrentFocusStack() lastObject];
}

+ (NSMenu *) defaultMenu {
    return nil;
}

// QUIRK: a class method +clipsToBounds exists besides the instance property and answers NO.
// Not documented. Evidence: black-box observation (tier 2) on macOS 26.7.3: class_getClassMethod()
// finds it (type encoding c16@0:8, the encoding of the instance method) and it answers NO. The class
// method does not exist on macOS 10.14.4. Test: appkit-view-menuitem-private-class-methods.m
+ (BOOL) clipsToBounds {
    return NO;
}

+ (NSFocusRingType) defaultFocusRingType {
    return NSFocusRingTypeExterior;
}

typedef struct __VFlags {
#ifdef __BIG_ENDIAN__
    unsigned int rotatedFromBase : 1;
    unsigned int rotatedOrScaledFromBase : 1;
    unsigned int autosizing : 6;
    unsigned int autoresizeSubviews : 1;
    unsigned int wantsGState : 1;
    unsigned int needsDisplay : 1;
    unsigned int validGState : 1;
    unsigned int newGState : 1;
    unsigned int noVerticalAutosizing : 1;
    unsigned int frameChangeNotesSuspended : 1;
    unsigned int needsFrameChangeNote : 1;
    unsigned int focusChangeNotesSuspended : 1;
    unsigned int boundsChangeNotesSuspended : 1;
    unsigned int needsBoundsChangeNote : 1;
    unsigned int removingWithoutInvalidation : 1;
    unsigned int interfaceStyle0 : 1;
    unsigned int needsDisplayForBounds : 1;
    unsigned int specialArchiving : 1;
    unsigned int interfaceStyle1 : 1;
    unsigned int retainCount : 6;
    unsigned int retainCountOverMax : 1;
    unsigned int aboutToResize : 1;
#else
    unsigned int aboutToResize : 1;
    unsigned int retainCountOverMax : 1;
    unsigned int retainCount : 6;
    unsigned int interfaceStyle1 : 1;
    unsigned int specialArchiving : 1;
    unsigned int needsDisplayForBounds : 1;
    unsigned int interfaceStyle0 : 1;
    unsigned int removingWithoutInvalidation : 1;
    unsigned int needsBoundsChangeNote : 1;
    unsigned int boundsChangeNotesSuspended : 1;
    unsigned int focusChangeNotesSuspended : 1;
    unsigned int needsFrameChangeNote : 1;
    unsigned int frameChangeNotesSuspended : 1;
    unsigned int noVerticalAutosizing : 1;
    unsigned int newGState : 1;
    unsigned int validGState : 1;
    unsigned int needsDisplay : 1;
    unsigned int wantsGState : 1;
    unsigned int autoresizeSubviews : 1;
    unsigned int autosizing : 6;
    unsigned int rotatedOrScaledFromBase : 1;
    unsigned int rotatedFromBase : 1;
#endif
} _VFlags;

- (void) encodeWithCoder: (NSCoder *) coder {
    [super encodeWithCoder: coder];

    if (coder.allowsKeyedCoding) {
        unsigned vFlags = 0;
        vFlags |= NS_EXTRA(NSView, self)->_autoresizingMask & 0x3f;
        vFlags |= NS_EXTRA(NSView, self)->_autoresizesSubviews ? 0x100 : 0;
        vFlags |= NS_EXTRA(NSView, self)->_NSViewHiddenFlag ? 0x80000000 : 0;
        // TODO: there are almost certainly more vFlags

        [coder encodeInt: vFlags forKey: @"NSvFlags"];
        [coder encodeRect: _frame forKey: @"NSFrame"];
        [coder encodeRect: _bounds forKey: @"NSBounds"];
        [coder encodeInt: NS_EXTRA(NSView, self)->_tag forKey: @"NSTag"];
        // TODO: do we need to order the subviews here in back-to-front order ourselves?
        [coder encodeObject: _subviews forKey: @"NSSubviews"];
        [coder encodeObject: _window forKey: @"NSWindow"];
        [coder encodeObject: _superview forKey: @"NSSuperview"];
        [coder encodeObject: [self nextKeyView] forKey: @"NSNextKeyView"];
        [coder encodeObject: NS_EXTRA(NSView, self)->_shadow forKey: @"NSViewShadow"];
        [coder encodeObject: NS_EXTRA(NSView, self)->_compositingFilter
                     forKey: @"NSViewCompositeFilter"];
        //[coder encodeObject: _backgroundFilters
        //             forKey: @"NSViewBackgroundFilters"];
        [coder encodeObject: NS_EXTRA(NSView, self)->_animations forKey: @"NSViewAnimations"];
        [coder encodeBool: NS_EXTRA(NSView, self)->_canDrawConcurrently
                   forKey: @"NSViewCanDrawConcurrently"];
        [coder encodeBool: NS_EXTRA(NSView, self)->_wantsLayer forKey: @"NSViewIsLayerTreeHost"];
        [coder encodeInteger: NS_EXTRA(NSView, self)->_layerContentsRedrawPolicy
                      forKey: @"NSViewLayerContentsRedrawPolicy"];
        [coder encodeObject: NS_EXTRA(NSView, self)->_contentFilters forKey: @"NSViewContentFilters"];
        [coder encodeBool: NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurface
                   forKey: @"NSViewWantsBestResolutionOpenGLSurface"];

        // Auto Layout state, under the keys nibs use: a flag for views laid out by constraints,
        // the constraints that were set up in Interface Builder (the others are rebuilt by code),
        // and the content hugging and compression resistance priorities when they are not the
        // defaults, as {horizontal, vertical} sizes.
        if (![self translatesAutoresizingMaskIntoConstraints])
            [coder encodeBool: YES forKey: @"NSDoNotTranslateAutoresizingMask"];
        NSMutableArray *archivedConstraints = nil;
        for (NSLayoutConstraint *constraint in [self constraints]) {
            if ([constraint shouldBeArchived]) {
                if (archivedConstraints == nil)
                    archivedConstraints = [NSMutableArray array];
                [archivedConstraints addObject: constraint];
            }
        }
        if (archivedConstraints != nil)
            [coder encodeObject: archivedConstraints forKey: @"NSViewConstraints"];
        NSSize hugging = NSMakeSize([self contentHuggingPriorityForOrientation: NSLayoutConstraintOrientationHorizontal],
                                    [self contentHuggingPriorityForOrientation: NSLayoutConstraintOrientationVertical]);
        if (hugging.width != [self _defaultContentHuggingPriorityForOrientation: NSLayoutConstraintOrientationHorizontal] ||
            hugging.height != [self _defaultContentHuggingPriorityForOrientation: NSLayoutConstraintOrientationVertical])
            [coder encodeObject: NSStringFromSize(hugging) forKey: @"NSHuggingPriority"];
        NSSize compression = NSMakeSize([self contentCompressionResistancePriorityForOrientation: NSLayoutConstraintOrientationHorizontal],
                                        [self contentCompressionResistancePriorityForOrientation: NSLayoutConstraintOrientationVertical]);
        if (compression.width != NSLayoutPriorityDefaultHigh || compression.height != NSLayoutPriorityDefaultHigh)
            [coder encodeObject: NSStringFromSize(compression) forKey: @"NSAntiCompressionPriority"];
    } else {
        [NSException raise: NSInvalidArchiveOperationException
                    format: @"TODO: support unkeyed encoding in NSView"];
    }
}

// The Auto Layout state of a view archive: the translation of the autoresizing mask, the content
// priorities and the constraints. It is shared with NSCustomView, which makes a view of a custom
// class from the archive of a stand-in.
- (void) _decodeAutoLayoutStateFromKeyedCoder: (NSKeyedUnarchiver *) coder {
    // (The flash of a pad of Logic's Drum Machine Designer is a white view over the whole pad, with alpha 0 in its nib.)
    if ([coder containsValueForKey: @"NSViewAlphaValue"])
        [self setAlphaValue: [coder decodeDoubleForKey: @"NSViewAlphaValue"]];
    // The subviews are complete here, also those a custom view (NSCustomView) got in the reverse order of the archive. Ones
    // decoded earlier, through a reference to them, already had their layers in this view's.
    [self _synchronizeSublayerOrder];

    // Auto Layout state. The nib key is the inverse of the property, and is only there for views
    // that are laid out by constraints.
    if ([coder containsValueForKey: @"NSDoNotTranslateAutoresizingMask"])
        NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints =
                ![coder decodeBoolForKey: @"NSDoNotTranslateAutoresizingMask"];
    if ([coder containsValueForKey: @"NSHuggingPriority"]) {
        NSSize priorities = NSSizeFromString([coder decodeObjectForKey: @"NSHuggingPriority"]);

        [self setContentHuggingPriority: priorities.width forOrientation: NSLayoutConstraintOrientationHorizontal];
        [self setContentHuggingPriority: priorities.height forOrientation: NSLayoutConstraintOrientationVertical];
    }
    if ([coder containsValueForKey: @"NSAntiCompressionPriority"]) {
        NSSize priorities = NSSizeFromString([coder decodeObjectForKey: @"NSAntiCompressionPriority"]);

        [self setContentCompressionResistancePriority: priorities.width
                                       forOrientation: NSLayoutConstraintOrientationHorizontal];
        [self setContentCompressionResistancePriority: priorities.height
                                       forOrientation: NSLayoutConstraintOrientationVertical];
    }
    // The items of the constraints are this view and its subviews, which are decoded by now, and the
    // views a stack view detached while it was decoded. A detached view is not in the view hierarchy,
    // and removing a view from its superview removes the constraints that refer to it
    // (NSView -removeFromSuperview, developer.apple.com), so those constraints are not installed. Any
    // item in a hierarchy of its own is treated so, not only a view a stack view detached.
    // Test: appkit-view-decode-constraint-detached-item.m
    // A view's constraints are decoded before the subviews that a subclass decodes after this (the content view
    // of a box, which the box adds when it has decoded it), so they can refer to items that are not in the
    // hierarchy yet. Those are installed once the nib has connected its objects (-_installPendingDecodedConstraints,
    // called by NSNib), if the items have joined the hierarchy by then.
    for (NSLayoutConstraint *constraint in [coder decodeObjectForKey: @"NSViewConstraints"]) {
        if ([self _isDetachedLayoutItem: [constraint firstItem]] ||
            [self _isDetachedLayoutItem: [constraint secondItem]]) {
            NSLog(@"Decoded constraint not installed (yet), an item is outside the view hierarchy: %@ (items %@ and %@)",
                  constraint, [[constraint firstItem] class], [[constraint secondItem] class]);
            if (NS_EXTRA(NSView, self)->_pendingDecodedConstraints == nil)
                NS_EXTRA(NSView, self)->_pendingDecodedConstraints = [NSMutableArray new];
            [NS_EXTRA(NSView, self)->_pendingDecodedConstraints addObject: constraint];
        } else
            [self addConstraint: constraint];
    }
}

// Installs the decoded constraints that waited for their items to join the view's hierarchy: the nib is
// decoded completely by now. A constraint whose items are still in a hierarchy of their own stays out, as any
// constraint that refers to a detached view.
- (void) _installPendingDecodedConstraints {
    NSMutableArray *pending = NS_EXTRA(NSView, self)->_pendingDecodedConstraints;

    if (pending == nil)
        return;
    for (NSLayoutConstraint *constraint in [[pending copy] autorelease]) {
        if (![self _isDetachedLayoutItem: [constraint firstItem]] &&
            ![self _isDetachedLayoutItem: [constraint secondItem]]) {
            [pending removeObject: constraint];
            [self addConstraint: constraint];
        }
    }
    if ([pending count] == 0) {
        [pending release];
        NS_EXTRA(NSView, self)->_pendingDecodedConstraints = nil;
    }
}

- (BOOL) _isDetachedLayoutItem: (id) item {
    NSView *view = [item isKindOfClass: [NSLayoutGuide class]] ? [(NSLayoutGuide *) item owningView] : item;

    if (![view isKindOfClass: [NSView class]])
        return NO;
    NSView *top = view, *myTop = self;
    while ([top superview] != nil)
        top = [top superview];
    while ([myTop superview] != nil)
        myTop = [myTop superview];
    return top != myTop;
}

- initWithCoder: (NSCoder *) coder {
    // Decoding the next responder (the superview) can decode the whole
    // hierarchy around this view, and the superview then creates the layer of
    // this still unfinished view from its alpha value. A nib that refers to a
    // control before its superview (as the connectors of user defined runtime
    // attributes do) reaches that state, so the alpha value must be set before
    // the superclass decodes anything.
    NS_EXTRA(NSView, self)->_alphaValue = 1.0;
    [super initWithCoder: coder];

    // The defaults; the Auto Layout state of the archive is decoded below.
    NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints = YES;
    NS_EXTRA(NSView, self)->_allowedTouchTypes = NSTouchTypeMaskDirect;
    [self _setDefaultLayoutPriorities];
    markNewViewNeedsLayout(self);

    if ([coder allowsKeyedCoding]) {
        NSKeyedUnarchiver *keyed = (NSKeyedUnarchiver *) coder;
        unsigned vFlags = [keyed decodeIntForKey: @"NSvFlags"];

        _frame = NSZeroRect;
        if ([keyed containsValueForKey: @"NSFrame"])
            _frame = [keyed decodeRectForKey: @"NSFrame"];
        else if ([keyed containsValueForKey: @"NSFrameSize"])
            _frame.size = [keyed decodeSizeForKey: @"NSFrameSize"];

        if ([keyed containsValueForKey: @"NSBounds"]) {
            _bounds = [keyed decodeRectForKey: @"NSBounds"];
        } else {
            _bounds.origin = NSMakePoint(0, 0);
            _bounds.size = _frame.size;
        }
        _window = nil;
        _superview = nil;
        _subviews = [NSMutableArray new];
        NS_EXTRA(NSView, self)->_postsNotificationOnFrameChange = YES;
        NS_EXTRA(NSView, self)->_postsNotificationOnBoundsChange = YES;
        NS_EXTRA(NSView, self)->_autoresizingMask = vFlags & 0x3F;
        if ([keyed containsValueForKey: @"NSvFlags"])
            NS_EXTRA(NSView, self)->_autoresizesSubviews = (vFlags & 0x100) ? YES : NO;
        // Despite the fact it appears _autoresizesSubviews is encoded in the
        // flags, it should always be ON
        // *** Do not turn off or base on the flags unless you have an
        // alternative for enabling it when it should be.
        NS_EXTRA(NSView, self)->_autoresizesSubviews = YES;
        NS_EXTRA(NSView, self)->_NSViewHiddenFlag = (vFlags & 0x80000000) ? YES : NO;
        // An archive without the key leaves the SDK-dependent default.
        if ([keyed containsValueForKey: @"NSViewWantsBestResolutionOpenGLSurface"]) {
            NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurface = [keyed
                    decodeBoolForKey: @"NSViewWantsBestResolutionOpenGLSurface"];
            NS_EXTRA(NSView, self)->_wantsBestResolutionOpenGLSurfaceSet = YES;
        }
        NS_EXTRA(NSView, self)->_tag = 0; // IB assigns a default tag id of 0 - which is different from
                  // the default in the docs.
        if ([keyed containsValueForKey: @"NSTag"])
            NS_EXTRA(NSView, self)->_tag = [keyed decodeIntForKey: @"NSTag"];

        // Subviews come in from the nib in back to front order
        [_subviews
                addObjectsFromArray: [keyed decodeObjectForKey: @"NSSubviews"]];
        [_subviews
                makeObjectsPerformSelector: @selector(viewWillMoveToSuperview:)
                                withObject: self];
        [_subviews makeObjectsPerformSelector: @selector(_setSuperview:)
                                   withObject: self];
        [_subviews
                makeObjectsPerformSelector: @selector(viewDidMoveToSuperview)];

        _window = [keyed decodeObjectForKey: @"NSWindow"];
        _superview = [keyed decodeObjectForKey: @"NSSuperview"];
        [self setNextKeyView: [keyed decodeObjectForKey: @"NSNextKeyView"]];

        if ([keyed containsValueForKey: @"NSViewShadow"])
            [self setShadow: [keyed decodeObjectForKey: @"NSViewShadow"]];

        if ([keyed containsValueForKey: @"NSViewCompositeFilter"])
            [self setCompositingFilter:
                            [keyed decodeObjectForKey:
                                            @"NSViewCompositeFilter"]];

        if ([keyed containsValueForKey: @"NSViewBackgroundFilters"])
            [self setBackgroundFilters:
                            [keyed decodeObjectForKey:
                                            @"NSViewBackgroundFilters"]];

        if ([keyed containsValueForKey: @"NSViewAnimations"])
            [self setAnimations:
                            [keyed decodeObjectForKey: @"NSViewAnimations"]];

        if ([keyed containsValueForKey: @"NSUserInterfaceItemIdentifier"]) {
            NS_EXTRA(NSView, self)->_identifier = [[keyed decodeObjectForKey: @"NSUserInterfaceItemIdentifier"] copy];
        } else if ([keyed containsValueForKey: @"NSReuseIdentifierKey"]) {
            NS_EXTRA(NSView, self)->_identifier = [[keyed decodeObjectForKey: @"NSReuseIdentifierKey"] copy];
        } else if ([keyed containsValueForKey: @"NSIdentifier"]) {
            NS_EXTRA(NSView, self)->_identifier = [[keyed decodeObjectForKey: @"NSIdentifier"] copy];
        }

        [self setCanDrawConcurrently:
                        [keyed decodeBoolForKey: @"NSViewCanDrawConcurrently"]];

        [self _decodeAutoLayoutStateFromKeyedCoder: keyed];

        // TODO: NSViewLayoutGuides, ...

        NS_EXTRA(NSView, self)->_needsDisplay = YES;
        NS_EXTRA(NSView, self)->_invalidRectCount = 0;
        NS_EXTRA(NSView, self)->_invalidRects = NULL;
        NS_EXTRA(NSView, self)->_trackingAreas = [[NSMutableArray alloc] init];
        BOOL hadLayer = (_layer != nil);
        [self setWantsLayer:
                        [keyed decodeBoolForKey: @"NSViewIsLayerTreeHost"]];
        if (_layer == nil && [_superview layer] != nil) {
            [self _createLayersInTreeIfNeeded];
            [_superview _synchronizeSublayerOrder];
        } else if (hadLayer && _layer != nil) {
            configureLayerGeometry(self);
            configureLayerMask(self);
            [self _updateLayerVisibility];
            [_subviews makeObjectsPerformSelector: @selector(_createLayersInTreeIfNeeded)];
            [self _synchronizeSublayerOrder];
        } else if (_layer != nil) {
            [self _synchronizeSublayerOrder];
        }

        NS_EXTRA(NSView, self)->_layerContentsRedrawPolicy =
                [keyed decodeIntegerForKey: @"NSViewLayerContentsRedrawPolicy"];

        NS_EXTRA(NSView, self)->_contentFilters =
                [[keyed decodeObjectForKey: @"NSViewContentFilters"] retain];
    } else {
        NSInteger version = [coder versionForClassName: @"NSView"];

        union {
            _VFlags vf;
            uint32_t value;
        } vflags;

        vflags.value = 0;

        if (version <= 16) {
            float dummy;
            [coder decodeValuesOfObjCTypes: "f", &dummy];

            _frame = [coder decodeRect];
            _bounds = [coder decodeRect];
            _superview = [coder decodeObject];
            _window = [coder decodeObject];

            unsigned short flags1, flags2;
            id obj;

            [coder decodeValuesOfObjCTypes: "@ss@", &_subviews, &flags1,
                                            &flags2, &obj];
            [obj release];

            vflags.vf.rotatedFromBase = (flags1 & 0x400) != 0;
            vflags.vf.rotatedOrScaledFromBase = vflags.vf.validGState =
                    (flags1 & 0x200) != 0;
            vflags.vf.autosizing = (flags2 & 0xFC00) >> 10;
            vflags.vf.autoresizeSubviews = (flags2 & 0x200) != 0;
            vflags.vf.wantsGState = (flags2 & 0x10) != 0;

            if (version < 1) {
                // macOS reads the version 1 layout before refusing it.
                [NSException raise: @"NSObjectInaccessibleException"
                            format: @"-[NSView initWithCoder:]: found NSView object version %ld; cannot unarchive NSView versions less than 1.",
                                    (long) version];
            }
        } else if (version <= 40) {
            _frame = [coder decodeRect];
            _bounds = [coder decodeRect];

            _superview = [coder decodeObject];
            _window = [coder decodeObject];

            id dummy, frameMatrix;
            [coder decodeValuesOfObjCTypes: "@@@@", &_subviews, &dummy,
                                            &frameMatrix, &NS_EXTRA(NSView, self)->_draggedTypes];
            [dummy release];
            [frameMatrix release];

            // Four flag bytes (five from version 25): rotated, rotated or
            // scaled, the autoresizing mask, whether subviews autoresize.
            // The fifth byte is read and kept out of the way: no property
            // that is observable on macOS changes with it.
            uint8_t flags1 = 0, flags2 = 0, flags3 = 0, flags4 = 0, flags5 = 0;
            [coder decodeValuesOfObjCTypes: "c", &flags1];
            [coder decodeValuesOfObjCTypes: "c", &flags2];
            [coder decodeValuesOfObjCTypes: "c", &flags3];
            [coder decodeValuesOfObjCTypes: "c", &flags4];

            vflags.vf.rotatedFromBase = flags1 & 1;
            vflags.vf.rotatedOrScaledFromBase = flags2 & 1;
            vflags.vf.autosizing = flags3 & 0x3F;
            vflags.vf.autoresizeSubviews = flags4 & 1;

            if (version >= 25) {
                [coder decodeValuesOfObjCTypes: "c", &flags5];
                [self setNextKeyView: [coder decodeObject]];
                // A second object follows the next key view; macOS keeps it
                // in a place that is not visible through the public API.
                [coder decodeObject];
            }
        } else {
            int flags;
            [coder decodeValuesOfObjCTypes: "i", &flags];

            vflags.value = flags & 0xFFC00000;

            id drawMatrix, frameMatrix;

            float fx, fy, fw, fh;
            float bx, by, bw, bh;
            [coder decodeValuesOfObjCTypes: "@@@@ffffffff", &_subviews,
                                            &drawMatrix, &frameMatrix, &NS_EXTRA(NSView, self)->_draggedTypes,
                                            &fx, &fy, &fw, &fh, &bx, &by, &bw,
                                            &bh];

            // Discard for now
            [drawMatrix release];
            [frameMatrix release];

            _frame = NSMakeRect(fx, fy, fw, fh);
            _bounds = NSMakeRect(bx, by, bw, bh);

            _superview = [coder decodeObject];
            _window = [coder decodeObject];
            [self setNextKeyView: [coder decodeObject]];
            [coder decodeObject];
        }

        // Archives hold the subviews in an immutable or mutable array; the
        // view mutates its own.
        {
            NSMutableArray *subviews = [[NSMutableArray alloc] initWithArray: _subviews];

            [_subviews release];
            _subviews = subviews;
        }

        NS_EXTRA(NSView, self)->_autoresizingMask = vflags.vf.autosizing;
        NS_EXTRA(NSView, self)->_autoresizesSubviews = vflags.vf.autoresizeSubviews;
    }

    // (Subviews that came with the archive have not been laid out; the superview hears of it in -_setSuperview: or marks itself here.)
    if ([_subviews count] != 0)
        NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout = YES;
    return self;
}

- init {
    return [self initWithFrame: NSZeroRect];
}

- initWithFrame: (NSRect) frame {
    _frame = frame;
    _bounds.origin = NSMakePoint(0, 0);
    _bounds.size = frame.size;
    _window = nil;
    NS_EXTRA(NSView, self)->_menu = nil;
    _superview = nil;
    _subviews = [NSMutableArray new];
    NS_EXTRA(NSView, self)->_postsNotificationOnFrameChange = YES;
    NS_EXTRA(NSView, self)->_postsNotificationOnBoundsChange = YES;
    NS_EXTRA(NSView, self)->_autoresizesSubviews = YES;
    NS_EXTRA(NSView, self)->_autoresizingMask = NSViewNotSizable;
    NS_EXTRA(NSView, self)->_tag = -1; // according to the docs - loading from a nib gets a default of
               // 0.
    NS_EXTRA(NSView, self)->_needsDisplay = YES;
    NS_EXTRA(NSView, self)->_invalidRectCount = 0;
    NS_EXTRA(NSView, self)->_invalidRects = NULL;
    NS_EXTRA(NSView, self)->_trackingAreas = [[NSMutableArray alloc] init];

    NS_EXTRA(NSView, self)->_validTransforms = NO;
    NS_EXTRA(NSView, self)->_transformFromWindow = CGAffineTransformIdentity;
    NS_EXTRA(NSView, self)->_transformToWindow = CGAffineTransformIdentity;
    NS_EXTRA(NSView, self)->_transformToLayer = CGAffineTransformIdentity;

    // according to some Apple sample code ("Creating a Custom Metal View"),
    // it's valid for a subclass of NSView to set `wantsLayer` before invoking the superclass `initWithFrame:`.
    // thus, we might have a layer context already but with an incorrect frame.
    [NS_EXTRA(NSView, self)->_layerContext setFrame: _frame];

    NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints = YES;
    NS_EXTRA(NSView, self)->_alphaValue = 1.0;
    NS_EXTRA(NSView, self)->_allowedTouchTypes = NSTouchTypeMaskDirect;
    [self _setDefaultLayoutPriorities];
    markNewViewNeedsLayout(self);

    return self;
}

- (void) dealloc {
    [NSLayoutConstraint deactivateConstraints:[self constraints]];

    // Do this first?
    [self _unbindAllBindings];

    // Registers of the weak links must not outlive the storage
    objc_storeWeak((id *) &NS_EXTRA(NSView, self)->_nextKeyView, nil);
    objc_storeWeak((id *) &NS_EXTRA(NSView, self)->_previousKeyView, nil);

    _window = nil;
    LBForgetMovedView(self); // (nothing marks it any more: it has no window)
    [NS_EXTRA(NSView, self)->_menu release];

    _superview = nil;
    [_subviews makeObjectsPerformSelector: @selector(_setSuperview:)
                               withObject: nil];

    [_subviews release];
    [NS_EXTRA(NSView, self)->_draggedTypes release];
    [NS_EXTRA(NSView, self)->_trackingAreas release];
    [NS_EXTRA(NSView, self)->_contentFilters release];
    [NS_EXTRA(NSView, self)->_maskView release];
    [NS_EXTRA(NSView, self)->_constraints makeObjectsPerformSelector: @selector(_detachFromOwner:) withObject: self];
    [NS_EXTRA(NSView, self)->_constraints release];
    [NS_EXTRA(NSView, self)->_pendingDecodedConstraints release];
    [NS_EXTRA(NSView, self)->_shadow release];
    [NS_EXTRA(NSView, self)->_animations release];
    [NS_EXTRA(NSView, self)->_appearance release];

    if (NS_EXTRA(NSView, self)->_invalidRects != NULL)
        NSZoneFree(NULL, NS_EXTRA(NSView, self)->_invalidRects);

    if (NS_EXTRA(NSView, self)->_rectsBeingRedrawn != NULL) {
        NSZoneFree(NULL, NS_EXTRA(NSView, self)->_rectsBeingRedrawn);
    }
    if ([_layer delegate] == self)
        [_layer setDelegate: nil];
    [_layer release];

    [NS_EXTRA(NSView, self)->_layerContext invalidate];
    [NS_EXTRA(NSView, self)->_layerContext release];

    [NS_EXTRA(NSView, self)->_identifier release];
    for (NSGestureRecognizer *recognizer in NS_EXTRA(NSView, self)->_gestureRecognizers)
        [recognizer _setView: nil];
    [NS_EXTRA(NSView, self)->_gestureRecognizers release];

    NS_EXTRA_FREE(NSView, self);
    [super dealloc];
}

static void invalidateTransform(NSView *self) {
    // (R556: a view gets its transforms, and its tracking areas, after its superview: where neither is valid, nothing below is. While a window's
    // edge is dragged every view was gone through once for each view above it, and twice for itself.)
    if (!NS_EXTRA(NSView, self)->_validTransforms && !NS_EXTRA(NSView, self)->_validTrackingAreas)
        return;
    NS_EXTRA(NSView, self)->_validTransforms = NO;
    NS_EXTRA(NSView, self)->_validTrackingAreas = NO;

    for (NSView *check in self->_subviews)
        invalidateTransform(check);
}

static CGAffineTransform concatViewTransform(CGAffineTransform result,
                                             NSView *view, NSView *superview,
                                             BOOL doFrame, BOOL flip)
{
    NSRect bounds = [view bounds];
    NSRect frame = [view frame];

    if (doFrame)
        result = CGAffineTransformTranslate(result, frame.origin.x,
                                            frame.origin.y);

    // Apply bounds scaling to fit in the frame
    // Empty bounds have no defined scale on that axis. Preserve translation
    // and the other axis rather than introducing 0/0 into the view hierarchy.
    CGFloat scaleX = NSWidth(bounds) == 0 ? 1 : NSWidth(frame) / NSWidth(bounds);
    CGFloat scaleY = NSHeight(bounds) == 0 ? 1 : NSHeight(frame) / NSHeight(bounds);
    CGAffineTransform scale =
            CGAffineTransformMakeScale(scaleX, scaleY);
    result = CGAffineTransformConcat(scale, result);

    if (flip) {
        CGAffineTransform flip =
                CGAffineTransformMake(1, 0, 0, -1, 0, bounds.size.height);

        result = CGAffineTransformConcat(flip, result);
    }
    result = CGAffineTransformTranslate(result, -bounds.origin.x,
                                        -bounds.origin.y);

    return result;
}

- (CGAffineTransform) createTransformToWindow {
    CGAffineTransform result;
    NSView *superview = [self superview];
    BOOL doFrame = YES;
    BOOL flip;

    if (superview == nil) {
        result = CGAffineTransformIdentity;
        flip = [self isFlipped];
    } else {
        result = [superview transformToWindow];
        flip = ([self isFlipped] != [superview isFlipped]);
    }

    result = concatViewTransform(result, self, superview, doFrame, flip);

    return result;
}

- (CGAffineTransform) createTransformToLayer {
    CGAffineTransform result = CGAffineTransformIdentity;
    NSRect bounds = [self bounds];

    if ([self isFlipped]) {
        CGAffineTransform flip =
                CGAffineTransformMake(1, 0, 0, -1, 0, bounds.size.height);

        result = CGAffineTransformConcat(flip, result);
    }
    result = CGAffineTransformTranslate(result, -bounds.origin.x,
                                        -bounds.origin.y);

    return result;
}

- (NSRect) calculateVisibleRect {
    if ([self isHiddenOrHasHiddenAncestor])
        return NSZeroRect;

    if ([self superview] == nil)
        return [self bounds];
    else {
        NSRect result = [[self superview] visibleRect];

        result = [self convertRect: result fromView: [self superview]];

        result = NSIntersectionRect(result, [self bounds]);

        return result;
    }
}

// Which layer geometry the layers of the views have: the layout of the old AppKit, where it never sets geometryFlipped and
// mirrors the position of a layer by hand in a flipped superview, or the layout of today's one, where every layer has the frame
// of its view and geometryFlipped marks a view whose flipping differs from its superview's. The program's linked SDK decides.
// QUIRK: macOS chooses the layout by the SDK the program was linked against, which the public API does not document. Evidence:
// black-box observation of the layer of a flipped and of a plain view in layer-backed trees of several shapes (tier 2): on
// macOS 10.14.4 (x86_64 and i386) a program linked against SDK 10.7 or earlier gets the old layout, one linked against SDK 10.8
// to 26.0 the new layout; on macOS 26.7.3 programs linked against SDK 10.6 to 26.0 all get the new one. The old layout is
// followed for the SDKs where Mojave has it, as the older system is the wider one. A program that records no SDK version counts
// as old.
// Tests: appkit-layer-flipped-geometry-sdk (both layouts, selected by the SDK it is linked against),
// appkit-layer-flipped-superview and appkit-layer-flipped-view-own-layer (the old layout).
static BOOL layersUseGeometryFlipped(void) {
    static BOOL decided, value;

    if (!decided) {
        value = NSProgramLinkedOnOrAfterSDK(NS_SDK_VERSION_MACOSX_10_8);
        decided = YES;
    }
    return value;
}

// LogicBridge: where the layer of a view shows a bitmap that covers `part` of it: in the coordinates of the layer from the corner of its
// bounds. They run as the view's own do, from the top in a flipped view (its layer is flipped then); in the old layout from the bottom.
// (The place was always given from the bottom: a very large flipped view, like the table of the Library, had its own drawing shown far below.)
static CGRect LBContentsPlace(NSView *view, NSRect part) {
    if (!layersUseGeometryFlipped())
        return CGRectApplyAffineTransform(NSRectToCGRect(part), [view transformToLayer]);
    return CGRectOffset(NSRectToCGRect(part), -view->_bounds.origin.x, -view->_bounds.origin.y);
}

// Places the layer in its superlayer. In the old layout the layer has its y axis pointing up, so in the layer of a
// flipped superview the layer is mirrored within the superview's bounds: it hangs from its top-left corner (anchor point 0, 1),
// which goes to where the view's frame origin is on screen.
// QUIRK: the old layout places sublayers in a flipped superview like this, and
// the sublayers keep their positions when their own view is flipped. The new one
// instead keeps every layer frame equal to the view frame and sets
// geometryFlipped on the layer of a view whose flipping differs from its
// superview's (see layersUseGeometryFlipped, which picks one of the two and
// has the evidence). Both put the subviews in the same places on screen. Where the flipped superview's bounds
// origin is not zero, the mirroring here also takes that origin in, as the
// superview's layer has the same bounds as the view.
// Test: tests/appkit-layer-flipped-superview.m
static void configureLayerPosition(NSView *self) {
    CALayer *layer = self->_layer;
    NSView *superview = self->_superview;

    if (layer == nil)
        return;

    if (layersUseGeometryFlipped()) {
        // The layer is where the view's frame is, in the coordinates of the superview's layer, which have the flipping of
        // the superview, and the layer is flipped back when the view's own coordinates differ from those. The root of a layer
        // tree that has a native window of its own is placed by that window, which is at the view's place.
        BOOL root = NS_EXTRA(NSView, self)->_layerContext != nil;
        BOOL superFlipped = !root && [layer superlayer] != nil && superview != nil && [superview isFlipped];

        [layer setAnchorPoint: CGPointMake(0, 0)];
        [layer setPosition: root ? CGPointMake(0, 0) : self->_frame.origin];
        [layer setGeometryFlipped: [self isFlipped] != superFlipped];
    } else if ([layer superlayer] == nil) {
        [layer setAnchorPoint: CGPointMake(0, 0)];
        [layer setPosition: CGPointMake(0, 0)];
    } else if (superview != nil && [superview isFlipped]) {
        NSRect superBounds = superview->_bounds;

        [layer setAnchorPoint: CGPointMake(0, 1)];
        [layer setPosition: CGPointMake(NSMinX(self->_frame),
                                        2 * NSMinY(superBounds) + NSHeight(superBounds) - NSMinY(self->_frame))];
    } else {
        [layer setAnchorPoint: CGPointMake(0, 0)];
        [layer setPosition: self->_frame.origin];
    }
}

// -setFrameTransform: turns the view about its frame origin, in the coordinates of its superview. The layer turns about its
// anchor point, which is the layer's position (see configureLayerPosition), so the transform is the layer's own. In the new
// layout the layer is placed in the coordinates of the superview's layer, which have the superview's flipping, so the
// transform is the view's. In the old layout layer coordinates have their y axis pointing up, so for the layer of a
// view in a flipped superview the transform is mirrored (F * M * F, F = scale(1, -1)): a quarter turn then still goes the same
// way on the screen, and a translation along y still goes down.
// QUIRK: the origin of the view stays where it is and the rest turns about it, not the center of the view. Not documented (a
// private method). Evidence: black-box observation on macOS 26.7.3 and 10.14.4 (tier 2): a 40 x 20 view with its frame origin at (100, 100)
// in an unflipped and in a flipped superview, turned by a quarter turn, covers x 80..100 and 40 points of y starting at the
// origin (up in the unflipped superview, down in the flipped one), which is the box a turn about the frame origin gives; a
// translation of 10 in y moves it 10 up, or 10 down in the flipped superview. The layer there has anchor point (0, 0),
// position (100, 100) and, in the new layout (26.7.3, and 10.14.4 for a program linked against SDK 10.8 or later), the view's
// transform as its affine transform in the flipped superview too (the layer's own coordinates are flipped there, see
// layersUseGeometryFlipped), and the mirrored one in the old layout (10.14.4, SDK 10.7 or earlier; 10.14.4 draws the same
// boxes with a view that has no layer; there is no maskView there).
// Test: appkit-view-frame-transform, appkit-layer-flipped-geometry-sdk.
// Defined below alongside the native layer-context geometry helpers.
static NSRect layerContextFrame(NSView *self);

static CGFloat layerBoundsScale(CGFloat frameSize, CGFloat boundsSize) {
    // Match concatViewTransform's empty-bounds convention.
    return boundsSize == 0 ? 1 : frameSize / boundsSize;
}

static void configureLayerFrameTransform(NSView *self) {
    CALayer *layer = self->_layer;

    if (layer == nil)
        return;

    // Only the standard AppKit-owned backing layer has its ordinary geometry
    // managed here. A layer installed by the client, or a custom makeBackingLayer,
    // keeps its previous transform policy (explicit frameTransform still applies).
    BOOL managed = NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer &&
        [layer isKindOfClass: [NSViewBackingLayer class]];
    BOOL explicit = NS_EXTRA(NSView, self)->_hasFrameTransform;
    if (!managed && !explicit)
        return;

    CGAffineTransform m = explicit ? NS_EXTRA(NSView, self)->_frameTransform : CGAffineTransformIdentity;
    if (!layersUseGeometryFlipped() && [layer superlayer] != nil && [self->_superview isFlipped]) {
        CGAffineTransform flip = CGAffineTransformMakeScale(1, -1);
        m = CGAffineTransformConcat(CGAffineTransformConcat(flip, m), flip);
    }
    if (managed) {
        // View-space bounds must occupy the view's frame in parent coordinates.
        // Keep the layer bounds/anchor and apply that ordinary scale before the
        // explicit frame transform, which is in the coordinates of the parent.
        NSSize frame = self->_frame.size;
        NSSize bounds = self->_bounds.size;
        CGAffineTransform scale = CGAffineTransformMakeScale(
            layerBoundsScale(frame.width, bounds.width),
            layerBoundsScale(frame.height, bounds.height));
        m = CGAffineTransformConcat(scale, m);

        // A separate native context has no ancestor layer to supply its scale.
        if (NS_EXTRA(NSView, self)->_layerContext != nil) {
            NSSize nativeFrame = layerContextFrame(self).size;
            CGAffineTransform inherited = CGAffineTransformMakeScale(
                layerBoundsScale(nativeFrame.width, frame.width),
                layerBoundsScale(nativeFrame.height, frame.height));
            m = CGAffineTransformConcat(m, inherited);
        }
    }
    [layer setAffineTransform: m];
}

// The mask view of a view with a layer is the mask of that layer. The mask view needs a layer for that.
static void configureLayerMask(NSView *self) {
    NSView *mask = NS_EXTRA(NSView, self)->_maskView;

    if (self->_layer == nil || mask == nil)
        return;
    if ([mask layer] == nil)
        [mask setWantsLayer: YES];
    [self->_layer setMask: [mask layer]];
}

// An ancestor moved: most views below it are where they were in their superview, and their layers have that geometry already. (Only the
// ordinary case; everything else is set as before.)
static BOOL layerGeometryIsCurrent(NSView *self) {
    CALayer *layer = self->_layer;

    if (!layersUseGeometryFlipped() || NS_EXTRA(NSView, self)->_layerContext != nil || NS_EXTRA(NSView, self)->_hasFrameTransform ||
        !CGRectEqualToRect([layer bounds], self->_bounds) || !CGPointEqualToPoint([layer position], self->_frame.origin) ||
        !CGPointEqualToPoint([layer anchorPoint], CGPointZero))
        return NO;
    BOOL superFlipped = [layer superlayer] != nil && self->_superview != nil && [self->_superview isFlipped];
    if ([layer isGeometryFlipped] != ([self isFlipped] != superFlipped))
        return NO;
    if (!NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer || ![layer isKindOfClass: [NSViewBackingLayer class]])
        return YES;
    return CGAffineTransformEqualToTransform([layer affineTransform],
            CGAffineTransformMakeScale(layerBoundsScale(self->_frame.size.width, self->_bounds.size.width),
                                       layerBoundsScale(self->_frame.size.height, self->_bounds.size.height)));
}

// LogicBridge: a view can get a size below nothing for a moment, while a window is laid out in steps. Its layer gets none then: the layers in it follow its
// size, and one that was turned inside out stayed beside its place afterwards (the frame around the area that has the keyboard).
static inline CGRect layerBoundsOf(NSView *self) {
    CGRect bounds = self->_bounds;
    if (bounds.size.width < 0)
        bounds.size.width = 0;
    if (bounds.size.height < 0)
        bounds.size.height = 0;
    return bounds;
}

static inline void configureLayerGeometry(NSView *self) {
    if (self->_layer != nil && layerGeometryIsCurrent(self))
        return;
    CALayer *layer = self->_layer;

    if (layer == nil)
        return;

    // R557: a view that is moved or resized, and nothing else: without a transaction of its own (companion/fast_render.m). LB_NO_FAST_PLACES=1: with it.
    static BOOL (*place)(CALayer *, CGRect, CGPoint);
    static BOOL looked;
    if (!looked) {
        looked = YES;
        place = (BOOL (*)(CALayer *, CGRect, CGPoint)) dlsym(RTLD_DEFAULT, "LBPlaceLayer");
    }
    if (place != NULL && layersUseGeometryFlipped() && NS_EXTRA(NSView, self)->_layerContext == nil && !NS_EXTRA(NSView, self)->_hasFrameTransform &&
        NSEqualSizes(self->_frame.size, self->_bounds.size) && CGPointEqualToPoint([layer anchorPoint], CGPointZero) &&
        [layer isGeometryFlipped] == ([self isFlipped] != ([layer superlayer] != nil && self->_superview != nil && [self->_superview isFlipped])) &&
        CATransform3DIsIdentity([layer transform]) && place(layer, layerBoundsOf(self), self->_frame.origin))
        return;

    [CATransaction begin];
    [CATransaction setDisableActions: YES];

    configureLayerPosition(self);
    [layer setBounds: layerBoundsOf(self)];
    configureLayerFrameTransform(self);

    // In the old layout the sublayers of a flipped view are placed from its bounds, so they
    // move when the bounds change even if the subviews' frames stay.
    if (!layersUseGeometryFlipped() && [self isFlipped])
        for (NSView *child in self->_subviews)
            configureLayerPosition(child);

    [CATransaction commit];
}

static inline void buildTransformsIfNeeded(NSView *self) {
    if (!NS_EXTRA(NSView, self)->_validTransforms) {
        NS_EXTRA(NSView, self)->_transformToWindow = [self createTransformToWindow];
        NS_EXTRA(NSView, self)->_transformFromWindow =
                CGAffineTransformInvert(NS_EXTRA(NSView, self)->_transformToWindow);
        NS_EXTRA(NSView, self)->_transformToLayer = [self createTransformToLayer];
        NS_EXTRA(NSView, self)->_validTransforms = YES;

        NS_EXTRA(NSView, self)->_visibleRect = [self calculateVisibleRect];
        configureLayerGeometry(self);
    }
}

- (CGAffineTransform) transformFromWindow {
    buildTransformsIfNeeded(self);

    return NS_EXTRA(NSView, self)->_transformFromWindow;
}

- (CGAffineTransform) transformToWindow {
    buildTransformsIfNeeded(self);

    return NS_EXTRA(NSView, self)->_transformToWindow;
}

- (CGAffineTransform) transformToLayer {
    buildTransformsIfNeeded(self);

    return NS_EXTRA(NSView, self)->_transformToLayer;
}

- (NSRect) frame {
    return _frame;
}

- (CGFloat) frameRotation {
    return NS_EXTRA(NSView, self)->_frameRotation;
}

- (CGFloat) frameCenterRotation {
    NSUnimplementedMethod();
    return 0.;
}

- (NSRect) bounds {
    return _bounds;
}

- (CGFloat) boundsRotation {
    return NS_EXTRA(NSView, self)->_boundsRotation;
}

// These are conservative coordinate-optimization predicates. In particular,
// returning to an angle of zero must not erase a view's rotation history.
// Keep that history on the view, not its descendants, so reparenting can use
// the view's current ancestry. Associated storage preserves the existing
// private NSView extra-ivar layout and requires no new allocation for ordinary
// unrotated views.
static char NSViewRotationHistoryKey;

static void recordRotationRequest(NSView *view, CGFloat angle) {
    if (angle != 0 && isfinite(angle))
        // The view is only a non-owning presence marker in its own association.
        objc_setAssociatedObject(view, &NSViewRotationHistoryKey,
                                 view, OBJC_ASSOCIATION_ASSIGN);
}

static BOOL viewHasRotationHistory(NSView *view) {
    return NS_EXTRA(NSView, view)->_frameRotation != 0 ||
           NS_EXTRA(NSView, view)->_boundsRotation != 0 ||
           objc_getAssociatedObject(view, &NSViewRotationHistoryKey) != nil;
}

static BOOL viewHasScaledUnits(NSView *view) {
    NSSize frame = [view frame].size;
    NSSize bounds = [view bounds].size;
    // Match concatViewTransform's unit convention for an empty bounds axis.
    // Translation, normal flipping and backing pixel scale are independent of
    // these coordinate units.
    return (bounds.width != 0 && frame.width != bounds.width) ||
           (bounds.height != 0 && frame.height != bounds.height);
}

- (BOOL) isRotatedFromBase {
    for (NSView *view = self; view != nil; view = [view superview])
        if (viewHasRotationHistory(view))
            return YES;
    return NO;
}

- (BOOL) isRotatedOrScaledFromBase {
    // Check each current ancestor before their units are composed: opposing
    // nonunit scales can cancel in the final matrix, but the optimization
    // predicate conservatively reports the transformed ancestry.
    for (NSView *view = self; view != nil; view = [view superview])
        if (viewHasScaledUnits(view) || viewHasRotationHistory(view))
            return YES;
    return NO;
}

- (void) translateOriginToPoint: (NSPoint) point {
    NSUnimplementedMethod();
}

- (void) rotateByAngle: (CGFloat) angle {
    [self setBoundsRotation: [self boundsRotation] + angle];
}

- (BOOL) postsFrameChangedNotifications {
    return NS_EXTRA(NSView, self)->_postsNotificationOnFrameChange;
}

- (BOOL) postsBoundsChangedNotifications {
    return NS_EXTRA(NSView, self)->_postsNotificationOnBoundsChange;
}

- (void) scaleUnitSquareToSize: (NSSize) size {
    // Negative and infinite factors are accepted, as on macOS. A zero or NaN
    // factor cannot produce usable bounds; macOS aborts the process there, so
    // raising an exception is the conservative replacement for a crash.
    if (isnan(size.width) || isnan(size.height) ||
            size.width == 0 || size.height == 0)
        [NSException raise: NSInvalidArgumentException
                    format: @"scaleUnitSquareToSize: requires non-zero, non-NaN dimensions"];

    if (size.width == 1.0 && size.height == 1.0)
        return;

    NSRect bounds = [self bounds];
    bounds.origin.x /= size.width;
    bounds.origin.y /= size.height;
    bounds.size.width /= size.width;
    bounds.size.height /= size.height;
    if (!isfinite(bounds.origin.x) || !isfinite(bounds.origin.y) ||
            !isfinite(bounds.size.width) || !isfinite(bounds.size.height))
        [NSException raise: NSInvalidArgumentException
                    format: @"scaleUnitSquareToSize: produces non-finite bounds"];
    // A negative factor mirrors the axis; the bounds keep a positive size and
    // the origin moves to the other edge.
    if (bounds.size.width < 0) {
        bounds.origin.x += bounds.size.width;
        bounds.size.width = -bounds.size.width;
    }
    if (bounds.size.height < 0) {
        bounds.origin.y += bounds.size.height;
        bounds.size.height = -bounds.size.height;
    }
    [self setBounds: bounds];
}

- (NSWindow *) window {
    return _window;
}

- (NSView *) superview {
    return _superview;
}

- (BOOL) isDescendantOf: (NSView *) other {
    NSView *check = self;

    do {
        if (check == other)
            return YES;

        check = [check superview];
    } while (check != nil);

    return NO;
}

- (NSView *) ancestorSharedWithView: (NSView *) view {
    // The closest view that is the receiver, or an ancestor of it, and that
    // is also the other view or one of its ancestors.
    for (NSView *candidate = self; candidate != nil;
            candidate = [candidate superview]) {
        if ([view isDescendantOf: candidate])
            return candidate;
    }
    return nil;
}

- (NSScrollView *) enclosingScrollView {
    id result = [self superview];

    for (; result != nil; result = [result superview])
        if ([result isKindOfClass: [NSScrollView class]])
            return result;

    return nil;
}

- (NSRect) adjustScroll: (NSRect) toRect {
    NSUnimplementedMethod();
    return NSZeroRect;
}

- (NSArray *) subviews {
    // The storage can be taken away with -_setSubviewsIvar:.
    return _subviews ? _subviews : [NSArray array];
}

// SPI. The array that holds the subviews, not a copy. The setter only assigns:
// the caller owns the array it passes in and the one it replaces, and sets
// the original back, which lets a view hide its subviews for a while (WebKit
// does this while it draws or archives a view).
- (NSMutableArray *) _subviewsIvar {
    return _subviews;
}

- (void) _setSubviewsIvar: (NSMutableArray *) subviews {
    _subviews = subviews;
}

// SPI. A view that draws its descendants itself; they report that they are
// drawn by an ancestor. Darling's display still draws such descendants.
- (void) _setDrawsOwnDescendants: (BOOL) flag {
    NS_EXTRA(NSView, self)->_drawsOwnDescendants = flag;
}

- (BOOL) _drawsOwnDescendants {
    return NS_EXTRA(NSView, self)->_drawsOwnDescendants;
}

// SPI. What kind of interface the view is part of (WebKit's
// NSViewSemanticContext; 8 is a form). It is the view's own value, 0 unless
// set: subviews don't inherit it and it isn't archived.
- (NSInteger) _semanticContext {
    return NS_EXTRA(NSView, self)->_semanticContext;
}

- (void) _setSemanticContext: (NSInteger) context {
    NS_EXTRA(NSView, self)->_semanticContext = context;
}

// QUIRK: private selector sent by SwiftUI's NSHostingView; no header or documentation. -_semanticContext does not
// inherit; the effective value is the view's own when set (not 0), else the nearest ancestor's, else 1. Observed on macOS
// 26.7.3 (black-box, evidence tier 2): a tree of plain views answers 1 everywhere; setting 3 on the root gives 3/3/3
// down the tree and then 5 on the middle view 3/5/5. Test: tests/appkit-view-effective-semantic-context.m
- (NSInteger) _effectiveSemanticContext {
    for (NSView *view = self; view != nil; view = view->_superview) {
        NSInteger context = [view _semanticContext];
        if (context != 0)
            return context;
    }
    return 1;
}

// QUIRK: the four selectors below are sent by SwiftUI's NSHostingView while inferring its environment. They
// came from runtime exceptions and the meanings are inferred from the names only. Darling draws no glass or
// Solarium (Liquid Glass) appearance and has no vibrancy styles, so each answers the neutral value, 0 or NO.
// -_vibrantBlendingStyleForSubtree: the public SDK AppKit.tbd (lines 5181-5182) exports a Swift property of
// that name on NSGlassEffectView whose type is NSViewVibrantBlendingStyle. Nothing documents the enum values,
// so the integer 0 is returned as the none/default value.
- (NSInteger) _effectiveGlassMaterialContext {
    return 0;
}

- (NSInteger) effectiveContentStyle {
    return 0;
}

- (NSInteger) _vibrantBlendingStyleForSubtree {
    return 0;
}

- (BOOL) _hasSolariumAppearance {
    return NO;
}

- (BOOL) _drawnByAncestor {
    for (NSView *view = _superview; view != nil; view = view->_superview)
        if (NS_EXTRA(NSView, view)->_drawsOwnDescendants)
            return YES;
    return NO;
}

// SPI. The last view of the part of the key view loop that starts at this view
// and stays inside it: the next key views are followed while they are
// descendants of this view, and the view itself is the answer when its next
// key view is outside it.
- (NSView *) _findLastViewInKeyViewLoop {
    NSView *last = self;
    NSMutableSet *visited = [NSMutableSet set];
    for (NSView *next = [self nextKeyView];
         next != nil && next != self && [next isDescendantOf: self] && ![visited containsObject: next];
         next = [next nextKeyView]) {
        [visited addObject: next];
        last = next;
    }
    return last;
}

- (BOOL) autoresizesSubviews {
    return NS_EXTRA(NSView, self)->_autoresizesSubviews;
}

- (NSAutoresizingMaskOptions) autoresizingMask {
    return NS_EXTRA(NSView, self)->_autoresizingMask;
}

- (NSFocusRingType) focusRingType {
    return NS_EXTRA(NSView, self)->_focusRingType;
}

- (NSInteger) tag {
    return NS_EXTRA(NSView, self)->_tag;
}

- (BOOL) isFlipped {
    if (NS_EXTRA(NSView, self)->_hasFlippedOverride)
        return NS_EXTRA(NSView, self)->_flippedOverride;
    return NO;
}

- (BOOL) isOpaque {
    return NO;
}

- (BOOL) isDrawingFindIndicator {
    // A find indicator is active only while AppKit paints its transient
    // search highlight. Cocotron has no such painting pass yet.
    return NO;
}

- (CGFloat) alphaValue {
    return NS_EXTRA(NSView, self)->_alphaValue;
}

// Applied through the backing layer; views drawn without one ignore it.
- (void) setAlphaValue: (CGFloat) alpha {
    NS_EXTRA(NSView, self)->_alphaValue = alpha;
    [_layer setOpacity: alpha];
}

- (int) gState {
    return 0;
}

- (NSRect) visibleRect {
    buildTransformsIfNeeded(self);

    return NS_EXTRA(NSView, self)->_visibleRect;
}

- (BOOL) wantsDefaultClipping {
    // Documented default: the view is clipped to its bounds before drawing.
    return YES;
}

- (NSBitmapImageRep *) bitmapImageRepForCachingDisplayInRect: (NSRect) rect {
    CGFloat scale = [_window backingScaleFactor];

    if (scale < 1)
        scale = 1;
    rect = NSIntersectionRect(rect, [self bounds]);
    NSInteger width = (NSInteger) ceil(NSWidth(rect) * scale);
    NSInteger height = (NSInteger) ceil(NSHeight(rect) * scale);

    if (width <= 0 || height <= 0)
        return nil;
    return [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL
                                                    pixelsWide: width
                                                    pixelsHigh: height
                                                 bitsPerSample: 8
                                               samplesPerPixel: 4
                                                      hasAlpha: YES
                                                      isPlanar: NO
                                                colorSpaceName: NSDeviceRGBColorSpace
                                                   bytesPerRow: 0
                                                  bitsPerPixel: 0] autorelease];
}

// The view that a first responder stands for in focus ring drawing: the view itself, or the control that a field
// editor is editing.
static NSView *focusRingViewForResponder(NSResponder *responder) {
    if ([responder isKindOfClass: [NSView class]]) {
        if ([responder isKindOfClass: [NSText class]] && [(NSText *) responder isFieldEditor]) {
            id delegate = [(NSText *) responder delegate];

            if ([delegate isKindOfClass: [NSView class]])
                return delegate;
        }
        return (NSView *) responder;
    }
    return nil;
}

// A view shows a focus ring while it has the keyboard focus (or its field editor does) in the key window, unless
// its focus ring type is NSFocusRingTypeNone, and only if it reports a mask for the ring.
static BOOL viewShowsFocusRing(NSView *view) {
    NSWindow *window = [view window];

    if (window == nil || [view isHidden])
        return NO;
    if (focusRingViewForResponder([window firstResponder]) != view || ![window isKeyWindow])
        return NO;

    NSFocusRingType type = [view focusRingType];

    if (type == NSFocusRingTypeDefault)
        type = [[view class] defaultFocusRingType];
    if (type == NSFocusRingTypeNone)
        return NO;
    return [view _focusRingShape] != nil || !NSIsEmptyRect([view focusRingMaskBounds]);
}

static BOOL anySubviewShowsFocusRing(NSView *view) {
    for (NSView *child in [view subviews]) {
        if (viewShowsFocusRing(child))
            return YES;
    }
    return NO;
}

// Draws the focus rings of the subviews that have one, outside the shape of their mask. A ring reaches outside the
// view that owns it, so it is drawn by the superview, over the subviews, in its coordinates and clip; the port's
// clip is the rectangle being drawn, so a ring is painted again only together with the pixels under it.
static void drawSubviewFocusRings(NSView *view, CGContextRef port) {
    for (NSView *child in [view subviews]) {
        if (!viewShowsFocusRing(child))
            continue;

        NSRect frame = [child frame];
        NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithGraphicsPort: port flipped: [child isFlipped]];

        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext: context];
        CGContextSaveGState(port);
        CGContextTranslateCTM(port, frame.origin.x, frame.origin.y);
        if ([child isFlipped] != [view isFlipped]) {
            CGContextTranslateCTM(port, 0, frame.size.height);
            CGContextScaleCTM(port, 1, -1);
        }
        CGContextTranslateCTM(port, -[child bounds].origin.x, -[child bounds].origin.y);
        [context _setFocusRingPlacement: (NSInteger) NSFocusRingOnly + 1 outerOnly: YES];
        NSBezierPath *shape = [child _focusRingShape];

        if (shape != nil)
            [shape fill];
        else
            [child drawFocusRingMask];
        CGContextRestoreGState(port);
        [NSGraphicsContext restoreGraphicsState];
    }
}

// Draws the view and its visible subviews, in their own coordinates, into the
// current CGContext. The context's origin is the view's bounds origin.
static void drawViewTreeInContext(NSView *view, CGContextRef port, NSRect rect) {
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithGraphicsPort: port flipped: [view isFlipped]];

    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext: context];
    CGContextSaveGState(port);
    CGContextClipToRect(port, rect);
    NSAppearance *previousAppearance = NSAppearanceBeginCurrentDrawing([view effectiveAppearance]);
    @try {
        [view drawRect: rect];
    } @finally {
        NSAppearanceEndCurrentDrawing(previousAppearance);
    }
    CGContextRestoreGState(port);
    [NSGraphicsContext restoreGraphicsState];

    for (NSView *child in [view subviews]) {
        if ([child isHidden])
            continue;
        NSRect childRect = NSIntersectionRect([view convertRect: rect toView: child], [child bounds]);

        if (NSIsEmptyRect(childRect))
            continue;

        NSRect frame = [child frame];

        CGContextSaveGState(port);
        CGContextTranslateCTM(port, frame.origin.x, frame.origin.y);
        if ([child isFlipped] != [view isFlipped]) {
            CGContextTranslateCTM(port, 0, frame.size.height);
            CGContextScaleCTM(port, 1, -1);
        }
        CGContextTranslateCTM(port, -[child bounds].origin.x, -[child bounds].origin.y);
        drawViewTreeInContext(child, port, childRect);
        CGContextRestoreGState(port);
    }

    if (anySubviewShowsFocusRing(view)) {
        CGContextSaveGState(port);
        CGContextClipToRect(port, rect);
        drawSubviewFocusRings(view, port);
        CGContextRestoreGState(port);
    }
}

// Renders the view hierarchy with the view's own drawing methods. Layer
// content, and anything that draws through the window's graphics context
// instead of the current one, is not captured.
- (void) cacheDisplayInRect: (NSRect) rect
           toBitmapImageRep: (NSBitmapImageRep *) imageRep
{
    rect = NSIntersectionRect(rect, [self bounds]);
    if (imageRep == nil || NSIsEmptyRect(rect))
        return;

    NSGraphicsContext *bitmapContext = [NSGraphicsContext graphicsContextWithBitmapImageRep: imageRep];
    CGContextRef port = [bitmapContext graphicsPort];

    if (port == NULL)
        return;

    CGFloat scaleX = (CGFloat) [imageRep pixelsWide] / NSWidth(rect);
    CGFloat scaleY = (CGFloat) [imageRep pixelsHigh] / NSHeight(rect);

    CGContextSaveGState(port);
    // (The context counts in the points of the rep: back to its pixels.)
    CGContextConcatCTM(port, CGAffineTransformInvert(CGContextGetCTM(port)));
    CGContextClearRect(port, CGRectMake(0, 0, [imageRep pixelsWide], [imageRep pixelsHigh]));
    CGContextScaleCTM(port, scaleX, scaleY);
    if ([self isFlipped]) {
        CGContextTranslateCTM(port, 0, NSHeight(rect));
        CGContextScaleCTM(port, 1, -1);
    }
    CGContextTranslateCTM(port, -rect.origin.x, -rect.origin.y);
    drawViewTreeInContext(self, port, rect);
    CGContextRestoreGState(port);
}

- (BOOL) isHidden {
    return NS_EXTRA(NSView, self)->_NSViewHiddenFlag;
}

// Sends -viewDidHide or -viewDidUnhide to a view whose hidden state, its own
// or inherited, changed, and to the subviews that inherit it, superviews
// before their subviews. A subview that is hidden itself does not change.
static void sendHiddenStateChange(NSView *view, BOOL hidden) {
    if (hidden)
        [view viewDidHide];
    else
        [view viewDidUnhide];

    for (NSView *subview in [[view->_subviews copy] autorelease])
        if (!NS_EXTRA(NSView, subview)->_NSViewHiddenFlag)
            sendHiddenStateChange(subview, hidden);
}

- (BOOL) isHiddenOrHasHiddenAncestor {
    return NS_EXTRA(NSView, self)->_NSViewHiddenFlag || [_superview isHiddenOrHasHiddenAncestor];
}

- (void) setHidden: (BOOL) flag {
    flag = flag ? YES : NO;

    if (NS_EXTRA(NSView, self)->_NSViewHiddenFlag != flag) {
        BOOL wasHidden = [self isHiddenOrHasHiddenAncestor];
        NSArray *appearance = [NSViewController
                _appearanceTransitionsUnder: self
                                     window: _window
                              windowVisible: [_window _isShownForViewAppearance]
                              rootSuperview: _superview
                              useRootHidden: YES
                                 rootHidden: flag];
        [NSViewController _willPerformAppearanceTransitions: appearance];
        invalidateTransform(self);
        if ((NS_EXTRA(NSView, self)->_NSViewHiddenFlag = flag)) {
            id view = [_window firstResponder];

            if ([view isKindOfClass: [NSView class]])
                for (; view; view = [view superview]) {
                    if (self == view) {
                        [_window makeFirstResponder: [self nextValidKeyView]];
                        break;
                    }
                }
        }

        [self _updateLayerVisibility];
        // Only where the view is shows or hides something.
        [[self superview] setNeedsDisplayInRect: [self frame]];

        // The view and the subviews that inherit its state are told when
        // it changes: not when a hidden ancestor keeps them hidden anyway
        // (black-box observation on macOS 26.7.3).
        BOOL hidden = [self isHiddenOrHasHiddenAncestor];
        if (hidden != wasHidden)
            sendHiddenStateChange(self, hidden);
        [NSViewController _didPerformAppearanceTransitions: appearance];
    }
}

- (void) viewDidHide {
    // do nothing?
}

- (void) viewDidUnhide {
    // do nothing?
}

- (BOOL) canBecomeKeyView {
    return [self acceptsFirstResponder] && ![self isHiddenOrHasHiddenAncestor];
}

// Cocoa does that for views, despite the "The default implementation returns
// NO" from the documentation
- (BOOL) needsPanelToBecomeKey {
    return [self acceptsFirstResponder];
}

- (NSView *) nextKeyView {
    [_window _flushKeyViewLoop];
    return objc_loadWeak((id *) &NS_EXTRA(NSView, self)->_nextKeyView);
}

- (NSView *) nextValidKeyView {
    NSView *result = [self nextKeyView];

    while (result != nil && ![result canBecomeKeyView]) {
        // prevent an infinite loop
        if (result == self)
            return nil;

        result = [result nextKeyView];
    }

    return result;
}

- (NSView *) previousKeyView {
    [_window _flushKeyViewLoop];
    return objc_loadWeak((id *) &NS_EXTRA(NSView, self)->_previousKeyView);
}

- (NSView *) previousValidKeyView {
    NSView *result = [self previousKeyView];

    while (result != nil && ![result canBecomeKeyView]) {
        // prevent an infinite loop
        if (result == self)
            return nil;
        result = [result previousKeyView];
    }

    return result;
}

- (NSMenu *) menu {
    return NS_EXTRA(NSView, self)->_menu;
}

- (NSMenu *) menuForEvent: (NSEvent *) event {
    NSMenu *result = [self menu];

    if (result == nil) {
        result = [[self class] defaultMenu];

        if (result) {
            NSArray *itemArray = [result itemArray];
            int i, count = [itemArray count];
            for (i = 0; i < count; i++) {
                NSMenuItem *item = [itemArray objectAtIndex: i];
                [item setTarget: self];
            }
        }
    }

    return result;
}

- (NSMenuItem *) enclosingMenuItem {
    NSUnimplementedMethod();
    return nil;
}

- (NSString *) toolTip {
    NSUInteger i, count = [NS_EXTRA(NSView, self)->_trackingAreas count];
    NSString *toolTip = nil;

    // In case there's more than one ToolTip the behavior
    // is undocumented. Return the first one.
    for (i = 0; i < count; i++) {
        NSTrackingArea *area = [NS_EXTRA(NSView, self)->_trackingAreas objectAtIndex: i];

        if ([area _isToolTip] == YES) {
            toolTip = [area owner];
            break;
        }
    }

    return toolTip;
}

- viewWithTag: (NSInteger) tag {
    int i, count = [_subviews count];

    if (NS_EXTRA(NSView, self)->_tag == tag)
        return self;

    for (i = 0; i < count; i++) {
        NSView *view = [[_subviews objectAtIndex: i] viewWithTag: tag];

        if (view != nil)
            return view;
    }

    return nil;
}

- (NSView *) hitTest: (NSPoint) point {
    if (NS_EXTRA(NSView, self)->_NSViewHiddenFlag) {
        return nil;
    }

    point = [self convertPoint: point fromView: [self superview]];

    // Only the view's own area counts, not what its ancestors leave visible, so a
    // superview that passes points on reaches subviews beyond its bounds.
    // Evidence: black-box observation of -hitTest: on macOS 10.14.4 and 26.7.3 (tier 2).
    // Test: tests/appkit-view-hittest-own-bounds.m
    if (NSMouseInRect(point, [self bounds], [self isFlipped]) == NO) {
        return nil;
    } else {
        // Subviews are ordered back to front so we need to go
        // front to back in order to hit test correctly.
        NSArray *subviews = [self subviews];
        int count = [subviews count];

        while (--count >= 0) {
            NSView *check = [subviews objectAtIndex: count];
            NSView *hit = [check hitTest: point];

            if (hit != nil) {
                return hit;
            }
        }
    }
    if (NS_EXTRA(NSView, self)->_ignoresHitTest) {
        return nil;
    }
    return self;
}

- (NSPoint) convertPoint: (NSPoint) point fromView: (NSView *) viewOrNil {
    NSView *fromView =
            (viewOrNil != nil) ? viewOrNil : [[self window] _backgroundView];
    CGAffineTransform toWindow = [fromView transformToWindow];
    CGAffineTransform fromWindow = [self transformFromWindow];

    return CGPointApplyAffineTransform(
            CGPointApplyAffineTransform(point, toWindow), fromWindow);
}

- (NSPoint) convertPoint: (NSPoint) point toView: (NSView *) viewOrNil {
    NSView *toView =
            (viewOrNil != nil) ? viewOrNil : [[self window] _backgroundView];
    CGAffineTransform toWindow = [self transformToWindow];
    CGAffineTransform fromWindow = [toView transformFromWindow];

    return CGPointApplyAffineTransform(
            CGPointApplyAffineTransform(point, toWindow), fromWindow);
}

static NSSize convertSizeAcrossViews(NSView *source, NSView *target, NSSize size) {
    // AppKit treats NSSize as a magnitude across flipped/unflipped coordinate systems;
    // cancel source's isFlipped before rotating/scaling to window and target's after.
    if (source != nil && [source isFlipped])
        size.height = -size.height;
    CGAffineTransform toWindow =
            (source != nil) ? [source transformToWindow] : CGAffineTransformIdentity;
    CGAffineTransform fromWindow =
            (target != nil) ? [target transformFromWindow] : CGAffineTransformIdentity;
    NSSize result = CGSizeApplyAffineTransform(
            CGSizeApplyAffineTransform(size, toWindow), fromWindow);

    if (target != nil && [target isFlipped])
        result.height = -result.height;
    return result;
}

- (NSSize) convertSize: (NSSize) size fromView: (NSView *) viewOrNil {
    NSView *fromView =
            (viewOrNil != nil) ? viewOrNil : [[self window] _backgroundView];
    return convertSizeAcrossViews(fromView, self, size);
}

- (NSSize) convertSize: (NSSize) size toView: (NSView *) viewOrNil {
    NSView *toView =
            (viewOrNil != nil) ? viewOrNil : [[self window] _backgroundView];
    return convertSizeAcrossViews(self, toView, size);
}

- (NSRect) convertRect: (NSRect) rect fromView: (NSView *) viewOrNil {
    NSView *fromView =
            (viewOrNil != nil) ? viewOrNil : [[self window] _backgroundView];
    CGAffineTransform toWindow = [fromView transformToWindow];
    CGAffineTransform fromWindow = [self transformFromWindow];
    NSPoint point1 = rect.origin;
    NSPoint point2 = NSMakePoint(NSMaxX(rect), NSMaxY(rect));

    point1 = CGPointApplyAffineTransform(
            CGPointApplyAffineTransform(point1, toWindow), fromWindow);
    point2 = CGPointApplyAffineTransform(
            CGPointApplyAffineTransform(point2, toWindow), fromWindow);
    if (point2.y < point1.y) {
        CGFloat temp = point2.y;
        point2.y = point1.y;
        point1.y = temp;
    }

    return NSMakeRect(point1.x, point1.y, point2.x - point1.x,
                      point2.y - point1.y);
}

- (NSRect) convertRect: (NSRect) rect toView: (NSView *) viewOrNil {
    NSView *toView =
            (viewOrNil != nil) ? viewOrNil : [[self window] _backgroundView];
    CGAffineTransform toWindow = [self transformToWindow];
    CGAffineTransform fromWindow = [toView transformFromWindow];
    NSPoint point1 = rect.origin;
    NSPoint point2 = NSMakePoint(NSMaxX(rect), NSMaxY(rect));

    point1 = CGPointApplyAffineTransform(
            CGPointApplyAffineTransform(point1, toWindow), fromWindow);
    point2 = CGPointApplyAffineTransform(
            CGPointApplyAffineTransform(point2, toWindow), fromWindow);
    if (point2.y < point1.y) {
        CGFloat temp = point2.y;
        point2.y = point1.y;
        point1.y = temp;
    }

    return NSMakeRect(point1.x, point1.y, point2.x - point1.x,
                      point2.y - point1.y);
}

- (NSRect) centerScanRect: (NSRect) rect {
    CGFloat minx = floor(NSMinX(rect) + 0.5);
    CGFloat miny = floor(NSMinY(rect) + 0.5);
    CGFloat maxx = floor(NSMaxX(rect) + 0.5);
    CGFloat maxy = floor(NSMaxY(rect) + 0.5);

    return NSMakeRect(minx, miny, maxx - minx, maxy - miny);
}

// inwardBit is the axis option's NSAlign...Inward bit; Outward and Nearest are 8 and 16 bits higher.
static CGFloat alignValue(CGFloat value, NSAlignmentOptions options,
                          NSAlignmentOptions inwardBit, BOOL isMinEdge)
{
    if (options & (inwardBit << 16))
        return round(value);
    if (options & inwardBit)
        return isMinEdge ? ceil(value) : floor(value);
    if (options & (inwardBit << 8))
        return isMinEdge ? floor(value) : ceil(value);
    return value;
}

static void alignAxis(CGFloat *origin, CGFloat *length, NSAlignmentOptions options,
                      NSAlignmentOptions minBit, NSAlignmentOptions maxBit,
                      NSAlignmentOptions sizeBit)
{
    const NSAlignmentOptions anyForm = 1 | (1 << 8) | (1 << 16);
    CGFloat min = alignValue(*origin, options, minBit, YES);
    CGFloat max = alignValue(*origin + *length, options, maxBit, NO);
    if (options & (sizeBit * anyForm)) {
        CGFloat size = alignValue(*length, options, sizeBit, NO);
        if ((options & (maxBit * anyForm)) && !(options & (minBit * anyForm)))
            min = max - size;
        else
            max = min + size;
    }
    *origin = min;
    *length = max - min;
}

// Aligns each edge of a rect, given in a space whose unit is one backing
// pixel, as the alignment options ask. Shared with NSWindow.
NSRect _NSAlignRectToPixelGrid(NSRect rect, NSAlignmentOptions options) {
    alignAxis(&rect.origin.x, &rect.size.width, options, NSAlignMinXInward,
              NSAlignMaxXInward, NSAlignWidthInward);
    alignAxis(&rect.origin.y, &rect.size.height, options, NSAlignMinYInward,
              NSAlignMaxYInward, NSAlignHeightInward);
    return rect;
}

// Cocotron's backing store has one pixel per point in window coordinates. Without a window
// there is no backing store, so align in view coordinates.
- (NSRect) backingAlignedRect: (NSRect) rect options: (NSAlignmentOptions) options {
    BOOL inWindow = ([self window] != nil);
    NSRect base = inWindow ? [self convertRect: rect toView: nil] : rect;
    // A flipped view's min-Y edge is the max-Y edge in window coordinates.
    BOOL swapY = inWindow && [self isFlipped];
    alignAxis(&base.origin.x, &base.size.width, options, NSAlignMinXInward,
              NSAlignMaxXInward, NSAlignWidthInward);
    alignAxis(&base.origin.y, &base.size.height, options,
              swapY ? NSAlignMaxYInward : NSAlignMinYInward,
              swapY ? NSAlignMinYInward : NSAlignMaxYInward, NSAlignHeightInward);
    return inWindow ? [self convertRect: base fromView: nil] : base;
}

// The frame of the native window that hosts a root layer, in window coordinates. A view's own frame is in
// its superview's coordinates, which are the same only for the window's content view.
static NSRect layerContextFrame(NSView *self) {
    NSRect frame = self->_frame;

    if (self->_superview != nil)
        frame = [self->_superview convertRect: frame toView: nil];

    return frame;
}

// The part of that native window that shows, in window coordinates: what the clip views above the view leave
// of it. The window is cropped to the platform window by the backend, but knows nothing of the views.
// Test: tests/appkit-layer-window-clipped-to-clip-view.m
static NSRect layerContextClipRect(NSView *self) {
    NSRect clip = NSRectFromCGRect(CGRectInfinite);

    for (NSView *view = self->_superview; view != nil; view = view->_superview) {
        if (![view isKindOfClass: [NSClipView class]])
            continue;
        NSRect shown = [view convertRect: [view bounds] toView: nil];
        clip = CGRectIsInfinite(NSRectToCGRect(clip)) ? shown : NSIntersectionRect(clip, shown);
    }
    return clip;
}

// How many passes are in their -layout calls, after the solve, and how many views the solver sizes are being
// given a frame by those calls (their subviews' resulting frames are no layout input either). Per thread: a view
// that is laid out off the main thread has its own phase.
static __thread int layoutPhaseDepth, layoutPhaseSizedDepth;
// View currently calling -setNeedsLayout:YES from applyFrame so -setNeedsLayout: does not re-trigger
// layoutInputsChanged for that view (applyFrame itself decides whether the resize is a layout input).
static __thread NSView *applyFrameNeedsLayoutView;

// Something a layout pass reads changed (a frame, a constraint, an intrinsic size, the view tree): the
// next display cycle lays the window out again.
extern __attribute__((visibility("hidden"))) void DarlingLayoutViewChanged(NSView *view, BOOL structural); // DarlingLayout.mm: which layout problem
static void layoutInputsChanged(NSView *self) {
    DarlingLayoutInputsChangedInWindow(self->_window);
    DarlingLayoutViewChanged(self, YES);
    [self->_window setViewsNeedDisplay: YES];
}

// A frame given in the -layout calls of a pass to a view the solver sizes (translatesAutoresizingMaskIntoConstraints = NO),
// and the frames of the subviews that follow it, are not what the next pass solves from: it solves that view from its
// constraints again, so the pass that wrote the solver's frame over the one a host's -layout then set would repeat
// at every display cycle.
// QUIRK: a frame that the host's -layout gives such a view is not undone by a later pass (macOS 26.1,
// MAC-EVIDENCE P22 mode 1: the document view is at the host's size after every pass, idle ones included; the
// test passes on macOS 26.7.3 and Mac OS X 10.14.4, x86_64).
// Not documented; tier 2. Test: tests/appkit-layout-superview-layout-after-solve.m
static BOOL frameIsGivenBySolverSizedLayout(NSView *self) {
    return layoutPhaseDepth > 0 && !NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints;
}

// The geometry of a view that is in no view tree (no window, superview or subviews) takes part in
// no other view's layout; a scroll view resizes its removed scrollers, for one. Its own -layout
// still runs when it is laid out, as its needsLayout is set.
static BOOL geometryIsLayoutInput(NSView *self) {
    if (DarlingLayoutIsPlacing(self))
        return NO;
    if (layoutPhaseSizedDepth > 0)
        return NO;
    return self->_window != nil || self->_superview != nil || [self->_subviews count] != 0;
}

// Moves the native windows of the root layers in a view's subtree after the view moved or resized, since their
// frames are in window coordinates.
static void updateLayerContextFrames(NSView *self) {
    // The frame is worked out only for a view with a context: a scroll walks the whole subtree.
    CALayerContext *context = NS_EXTRA(NSView, self)->_layerContext;
    if (context != nil) {
        [context setFrame: layerContextFrame(self)];
        [context setClipRect: layerContextClipRect(self)];
        // Ancestor frame/bounds changes can alter the scale supplied by this
        // native context even when its own view did not change.
        [CATransaction begin];
        [CATransaction setDisableActions: YES];
        configureLayerFrameTransform(self);
        [CATransaction commit];
    }

    // (R556: a view below one with a layer has no context of its own, see -_addLayerToSuperlayer.)
    if (context == nil && self->_layer != nil && LBLiveViews != nil)
        return;
    for (NSView *child in self->_subviews)
        updateLayerContextFrames(child);
}

// A frame that is a layout input changed. The window fit reads the frame of a view in a window that the solver sizes, and
// whose subviews it sizes too, only through the answers of the view's intrinsic size (a label that wraps at the width layout
// gave it answers a height for it): it does not read the frame itself, nor the bounds of a parent for the frame of an
// autoresizing subview. The content view is excluded, as the target of the fit is the size of the window. A layout pass
// reads the frame only for the origin that no constraint mentions (it keeps it, and no other view depends on it) and for a
// size that no constraint decides (see keepUndeterminedOrigins: a height is decided by a constraint on the edge opposite the
// frame origin or on the centre, not by one on the origin edge), so it is made again for such a frame unless the frame only
// moved an origin it kept (DarlingLayoutPassNeeded).
// A view that answers a size that depends on the frame of another view the solver sizes, and does not invalidate its
// size when that frame changes, is not read again by the fit: the contract of -invalidateIntrinsicContentSize.
static void frameInputChanged(NSView *self) {
    BOOL readAsIntrinsicSize = self->_window != nil && self != [self->_window contentView] &&
        !NS_EXTRA(NSView, self)->_translatesAutoresizingMaskIntoConstraints;
    for (NSView *subview in self->_subviews) {
        if (!readAsIntrinsicSize)
            break;
        readAsIntrinsicSize = !NS_EXTRA(NSView, subview)->_translatesAutoresizingMaskIntoConstraints;
    }
    if (readAsIntrinsicSize) {
        NS_EXTRA(NSView, self)->_intrinsicInvalidatedAt = DarlingLayoutFrameChanged();
        DarlingLayoutViewChanged(self, NO);
        [self->_window setViewsNeedDisplay: YES];
    } else
        layoutInputsChanged(self);
}

// Stores a new frame and lays out the subviews, without posting
// NSViewFrameDidChangeNotification. Returns whether the frame changed.

// LogicBridge: what LB_TRACE_AUTORESIZE=<part of a class name> says (LB_TRACE_AUTORESIZE_FILE: to that file).
static void LBTraceAutoresize(const char *format, ...) {
    va_list args;
    static FILE *out;
    if (out == NULL) {
        const char *path = getenv("LB_TRACE_AUTORESIZE_FILE");
        out = path != NULL ? fopen(path, "a") : NULL;
        if (out == NULL)
            out = stderr;
    }
    va_start(args, format);
    vfprintf(out, format, args);
    va_end(args);
    fflush(out);
}
static BOOL LBKeepResized(NSView *view);
static BOOL applyFrame(NSView *self, NSRect frame) {
    if (NSEqualRects(self->_frame, frame))
        return NO;

    NSSize oldSize = self->_bounds.size;
    NSSize oldFrameSize = self->_frame.size;

    BOOL givenBySizedLayout = frameIsGivenBySolverSizedLayout(self);
    if (geometryIsLayoutInput(self) && !givenBySizedLayout)
        frameInputChanged(self);

    if (self->_bounds.size.width == 0 || self->_bounds.size.height == 0) {
        // No valid current bounds value - just update it to use the frame size
        self->_bounds.size = frame.size;
    } else {
        // Get the bounds->frame transform
        CGAffineTransform transform = concatViewTransform(
                CGAffineTransformIdentity, self, nil, YES, NO);
        // ... and invert it so we can get the new bounds size from the new
        // frame size
        transform = CGAffineTransformInvert(transform);

        self->_bounds.size =
                CGSizeApplyAffineTransform(frame.size, transform);
    }
    self->_frame = frame;

    // Subviews resized below may convert their frames to window coordinates,
    // so they must see this view's new transform, and its layer the new
    // geometry.
    invalidateTransform(self);
    configureLayerGeometry(self);

    // QUIRK: a change of the frame size marks the view as needing layout, whether the new size came
    // from the constraint solver, autoresizing or a direct call, and also outside of a window.
    // Not documented. Evidence: black-box observation on macOS 10.14.4 (tier 2): needsLayout is
    // YES after -setFrameSize: of a settled view with and without a window, and -layout of a view
    // is called after constraints change its size.
    // Test: tests/appkit-layout-repeat-passes.m (frame size change sets needsLayout)
    if (!NSEqualSizes(oldFrameSize, frame.size)) {
        NSView *prev = applyFrameNeedsLayoutView;
        applyFrameNeedsLayoutView = self;
        @try {
            [self setNeedsLayout: YES];
        } @finally {
            applyFrameNeedsLayoutView = prev;
        }
    }

    [self->_window _lbCursorRectsMovedInView: self]; // this also
                                                        // invalidates
                                                        // tracking areas

    {
        // LogicBridge diagnostic: LB_TRACE_AUTORESIZE=<class name part> logs frame changes of matching views
        // and whether their subviews are autoresized.
        static const char *traceClass = (const char *) -1;
        if (traceClass == (const char *) -1) { const char *v = getenv("LB_TRACE_AUTORESIZE"); traceClass = v ? strdup(v) : NULL; }
        if (traceClass && strstr(object_getClassName(self), traceClass))
            LBTraceAutoresize("LB_AUTORESIZE %s %p old=%gx%g new=%gx%g bounds=%gx%g autoresizes=%d subviews=%lu\n",
                    object_getClassName(self), self, oldSize.width, oldSize.height, frame.size.width, frame.size.height,
                    self->_bounds.size.width, self->_bounds.size.height, (int) NS_EXTRA(NSView, self)->_autoresizesSubviews,
                    (unsigned long) [self->_subviews count]);
    }
    // (R556: -setFrame: sets the origin and then the size. While a window's edge is dragged a view that only moved so far leaves its subviews alone, as on
    // macOS: Logic made the tab bar above its editors twice at every step.)
    if (NS_EXTRA(NSView, self)->_autoresizesSubviews && !(LBLiveViews != nil && NSEqualSizes(oldFrameSize, frame.size) && NSEqualSizes(oldSize, self->_bounds.size))) {
        if (givenBySizedLayout)
            ++layoutPhaseSizedDepth;
        @try {
            [self resizeSubviewsWithOldSize: oldSize];
        } @finally {
            if (givenBySizedLayout)
                --layoutPhaseSizedDepth;
        }
    }

    updateLayerContextFrames(self);

    invalidateTransform(self);

    // QUIRK: a frame change marks both the view and its superview as needing display; a call that
    // leaves the frame as it is marks neither. Not documented. Evidence: black-box observation on
    // Mac OS X 10.14.4 (tier 2, MAC-EVIDENCE "setFrame: marks views for display"). macOS 26.7.3
    // keeps both flags clear because every view is layer-backed there, but the window shows the
    // view redrawn at its new size on both. The software window backing needs the repaint,
    // otherwise a view that layout resizes keeps the pixels of its old size.
    // Test: tests/appkit-view-set-frame-needs-display.m
    // LogicBridge: a view with a layer of its own is composited from that layer, as on macOS (where every view is
    // layer-backed and the flags stay clear): moving it changes nothing that was drawn, so neither it nor its
    // superview is drawn again; a new size redraws the view itself (layerContentsRedrawPolicy
    // NSViewLayerContentsRedrawDuringViewResize, the default). Views without a layer keep the repaint above.
    static int frameRepaint = -1;
    if (frameRepaint < 0) frameRepaint = getenv("LB_FRAME_CHANGE_REPAINT") != NULL;
    if (!frameRepaint && self->_layer != nil && self->_superview != nil && [self->_superview layer] != nil) {
        if (!NSEqualSizes(oldFrameSize, frame.size)) {
            if (!LBKeepResized(self))
                [self setNeedsDisplay: YES];
            // (R557: more of a view that reached beyond this one comes into sight with it, without another size or place of its own: the rows
            // of a list, which are ahead of the edge that is dragged (NSTableView.m), ended where they had been drawn last.)
            if (LBLiveViews != nil && (self->_bounds.size.width > oldSize.width || self->_bounds.size.height > oldSize.height)) {
                CGFloat right = NSMinX(self->_bounds) + oldSize.width + 0.01, top = NSMinY(self->_bounds) + oldSize.height + 0.01;
                for (NSView *subview in self->_subviews)
                    if ((NSMaxX(subview->_frame) > right || NSMaxY(subview->_frame) > top) && subview->_layer != nil && ![subview isHidden])
                        ((void (*)(id, SEL)) objc_msgSend)(subview, @selector(_lbVisibleRectChanged));
            }
        } else
            ((void (*)(id, SEL)) objc_msgSend)(self, @selector(_lbVisibleRectChanged));   // a large view's bitmap follows what is now visible (only new parts drawn)
        return YES;
    }
    // (R556: the same for the buttons of a toolbar, whose bar draws into the window's bitmap, and so without a layer to be placed in.)
    if (!frameRepaint && LBLiveViews != nil && self->_layer != nil && self->_superview != nil && NSEqualSizes(oldFrameSize, frame.size)) {
        ((void (*)(id, SEL)) objc_msgSend)(self, @selector(_lbVisibleRectChanged));
        return YES;
    }
    // R556: the window's bitmap keeps what is in it while one drags an edge (Win32Display.m): the upper left corner stays, and the frame draws what
    // is new at the right and at the bottom. (Its toolbar marks itself. In this order, and up to the content's upper edge, what is of one colour
    // stays one rectangle.)
    extern BOOL LBBackingKept(id, NSSize *);
    NSSize was;
    if (!frameRepaint && self->_layer == nil && self->_superview == nil && self->_window != nil && [self->_window _backgroundView] == self &&
        LBBackingKept([self->_window platformWindow], &was)) {
        NSSize now = self->_bounds.size;
        CGFloat top = MIN(now.height, NSMaxY([[self->_window contentView] frame])), bottom = MAX(0, now.height - was.height);
        if (now.width > was.width && top > bottom)
            [self setNeedsDisplayInRect: NSMakeRect(was.width - 1, bottom, now.width - was.width + 1, top - bottom)];
        if (now.height > was.height)
            [self setNeedsDisplayInRect: NSMakeRect(0, 0, now.width, bottom + 1)];
        return YES;
    }
    // (R556: the window's frame too, while its edge is dragged)
    if (!frameRepaint && self->_layer != nil && self->_superview == nil && !NSEqualSizes(oldFrameSize, frame.size) && LBKeepResized(self))
        return YES;
    [self setNeedsDisplay: YES];
    [self->_superview setNeedsDisplay: YES];
    return YES;
}

static void postFrameChange(NSView *self) {
    if (NS_EXTRA(NSView, self)->_postsNotificationOnFrameChange && NS_EXTRA(NSView, self)->_frameChangeDepth == 0)
        [[NSNotificationCenter defaultCenter]
                postNotificationName: NSViewFrameDidChangeNotification
                              object: self];
}

- (void) setFrame: (NSRect) frame {
    // QUIRK: -setFrame: sends -setFrameOrigin: and then -setFrameSize: with
    // the new values, also when the frame does not change, so a subclass
    // overriding either sees every frame change. One
    // NSViewFrameDidChangeNotification is posted, and only when the frame
    // changed. Not documented. Evidence: black-box observation on macOS
    // 27.0.1 arm64 (tier 2) of an NSView subclass overriding both setters,
    // with the origin, the size, both or neither changed.
    // Test: appkit_view_window_macos_defaults.m (setFrame: QUIRK).
    NSRect oldFrame = _frame;

    NS_EXTRA(NSView, self)->_frameChangeDepth++;
    [self setFrameOrigin: frame.origin];
    [self setFrameSize: frame.size];
    NS_EXTRA(NSView, self)->_frameChangeDepth--;

    if (!NSEqualRects(oldFrame, _frame))
        postFrameChange(self);
}

- (void) setFrameSize: (NSSize) size {
    NSRect frame = _frame;
    {
        static const char *traceClass = (const char *) -1;
        if (traceClass == (const char *) -1) { const char *v = getenv("LB_TRACE_AUTORESIZE"); traceClass = v ? strdup(v) : NULL; }
        if (traceClass && strstr(object_getClassName(self), traceClass))
            LBTraceAutoresize("LB_SETFRAMESIZE %s %p %gx%g -> %gx%g\n", object_getClassName(self), self, frame.size.width,
                    frame.size.height, size.width, size.height);
    }

    frame.size = size;
    if (applyFrame(self, frame))
        postFrameChange(self);
}

- (void) setFrameOrigin: (NSPoint) origin {
    NSRect frame = _frame;

    frame.origin = origin;
    if (applyFrame(self, frame))
        postFrameChange(self);
}

- (void) setFrameRotation: (CGFloat) angle {
    // The rotation geometry itself is still unimplemented. Record the valid
    // public request for the conservative history predicate.
    recordRotationRequest(self, angle);
    NSUnimplementedMethod();
}

- (void) setFrameCenterRotation: (CGFloat) angle {
    NSUnimplementedMethod();
}

- (void) setBounds: (NSRect) bounds {
    if (!NSEqualRects(bounds, _bounds)) {
        static int trace = -1; if (trace < 0) trace = getenv("LB_TRACE_BOUNDS") != NULL;
        if (trace && !NSEqualPoints(bounds.origin, _bounds.origin))
            fprintf(stderr, "LB_BOUNDS %s %p %.4f,%.4f %.4fx%.4f -> %.4f,%.4f %.4fx%.4f\n", object_getClassName(self), self, _bounds.origin.x, _bounds.origin.y, _bounds.size.width, _bounds.size.height, bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height);
        // The subviews' autoresizing follows the bounds size; scrolling (a new origin) changes
        // no layout result.
        if (!NSEqualSizes(bounds.size, _bounds.size) && geometryIsLayoutInput(self))
            layoutInputsChanged(self);
        const BOOL moved = !NSEqualPoints(bounds.origin, _bounds.origin);
        _bounds = bounds;
        invalidateTransform(self);
        configureLayerGeometry(self);
        // The native windows of the root layers below this view are placed in window coordinates, so
        // they move with its contents when it scrolls.
        // Test: tests/appkit-clipview-scroll-moves-layer-backed-document.m
        for (NSView *child in _subviews)
            updateLayerContextFrames(child);

        // LogicBridge (R584): what was out of sight was never drawn, and has to be when it is moved into sight. A clip view tells its document
        // itself (-scrollToPoint:); the names beside Logic's mixer float above it, in a view whose bounds only follow: those that were
        // above the upper edge at first stayed empty.
        if (moved && _layer != nil && ![self isKindOfClass: [NSClipView class]])
            for (NSView *child in _subviews)
                if (![child isHidden])
                    ((void (*)(id, SEL)) objc_msgSend)(child, @selector(_lbVisibleRectChanged));

        [_window _lbCursorRectsMovedInView: self]; // this also invalidates
                                                      // tracking areas

        if (NS_EXTRA(NSView, self)->_postsNotificationOnBoundsChange)
            [[NSNotificationCenter defaultCenter]
                    postNotificationName: NSViewBoundsDidChangeNotification
                                  object: self];
    }
}

- (void) setBoundsSize: (NSSize) size {
    NSRect bounds = [self bounds];

    bounds.size = size;

    [self setBounds: bounds];
}

- (void) setBoundsOrigin: (NSPoint) origin {
    NSRect bounds = [self bounds];

    bounds.origin = origin;

    [self setBounds: bounds];
}

- (void) setBoundsRotation: (CGFloat) angle {
    // The rotation geometry itself is still unimplemented. Record the valid
    // public request for the conservative history predicate.
    recordRotationRequest(self, angle);
    NSUnimplementedMethod();
}

- (void) setPostsFrameChangedNotifications: (BOOL) flag {
    NS_EXTRA(NSView, self)->_postsNotificationOnFrameChange = flag;
}

- (void) setPostsBoundsChangedNotifications: (BOOL) flag {
    NS_EXTRA(NSView, self)->_postsNotificationOnBoundsChange = flag;
}

// -[NSView _setWindow:] runs for a view and then, recursively, for each subview.
// The view controller appearance transitions of the whole subtree are worked
// out once, by the outermost call, and reported around it.
static int setWindowDepth;

// A view that leaves a window whose edge is dragged (a table's row that is kept for later, a bar rebuilt for a narrow window) hears of the
// end of the live resize there, one that comes into it of its start: nobody else would tell it.
static void LBMatchLiveResize(NSView *view, BOOL live) {
    if (NS_EXTRA(NSView, view)->_inLiveResize != live) {
        if (live)
            [view viewWillStartLiveResize];
        else
            [view viewDidEndLiveResize];
        return;
    }
    for (NSView *child in [[view->_subviews copy] autorelease])
        LBMatchLiveResize(child, live);
}
static BOOL LBLiveResizeSeen; // (none yet: nothing to match)

- (void) _setWindow: (NSWindow *) window {
    if (_window != window) {
        // LogicBridge: what it drew in another window, or before it was taken out, says nothing about what it would draw now.
        objc_setAssociatedObject(self, &LBDrawnStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSArray *appearance = nil;
        if (setWindowDepth == 0) {
            appearance = [NSViewController
                    _appearanceTransitionsUnder: self
                                         window: window
                                  windowVisible: [window _isShownForViewAppearance]
                                  rootSuperview: _superview
                                  useRootHidden: NO
                                     rootHidden: NO];
        }
        setWindowDepth++;

        BOOL windowRecalulatesKeyViewLoop =
                [window autorecalculatesKeyViewLoop];
        if (windowRecalulatesKeyViewLoop)
            [self setNextKeyView: nil];

        [NSViewController _willPerformAppearanceTransitions: appearance];
        [self viewWillMoveToWindow: window];

        // A view that moves into a window whose backing scale differs from the one it had (none, at first) is told
        // so, as AppKit does, after -viewDidMoveToWindow.
        CGFloat previousScale = _window != nil ? [_window backingScaleFactor] : 0;
        _window = window;

        if (NS_EXTRA(NSView, self)->_layerContext && _window == nil) {
            [self _removeLayerFromSuperlayer];
        } else if (NS_EXTRA(NSView, self)->_layerContext) {
            [NS_EXTRA(NSView, self)->_layerContext setClipRect: layerContextClipRect(self)];
            [NS_EXTRA(NSView, self)->_layerContext setSubwindow: [_window _createSubWindowWithFrame: layerContextFrame(self)]];
            [self _updateLayerVisibility];
            [_window _restackSubWindows];
        } else if (_layer != nil && _window != nil) {
            [self _addLayerToSuperlayer];
        }

        [_subviews makeObjectsPerformSelector: _cmd withObject: window];
        NS_EXTRA(NSView, self)->_validTrackingAreas = NO;
        [_window _lbCursorRectsMovedInView: self]; // this also invalidates
                                                      // tracking areas

        if (windowRecalulatesKeyViewLoop)
            [_window _scheduleKeyViewLoopRecalculation];

        [self viewDidMoveToWindow];
        if (_window != nil && [_window backingScaleFactor] != previousScale)
            [self viewDidChangeBackingProperties];

        setWindowDepth--;
        // Changes the views of the subtree made while it moved were credited to the window the view still had then.
        LBLiveResizeSeen |= [window inLiveResize];
        if (setWindowDepth == 0 && (LBLiveResizeSeen || NS_EXTRA(NSView, self)->_inLiveResize))
            LBMatchLiveResize(self, [window inLiveResize]);
        if (setWindowDepth == 0) {
            DarlingLayoutInputsChangedInWindow(window);
            DarlingLayoutViewChanged(self, YES);
        }
        [NSViewController _didPerformAppearanceTransitions: appearance];
        // A view that was added meanwhile, by -viewDidMoveToWindow of one of these, was not among them, and its own move said nothing (it
        // was made inside this one): its controller hears of it now. (Logic's inspector makes its channel strips there. When a window had
        // begun without the inspector, they stayed away until something else laid them out.)
        if (setWindowDepth == 0 && _window != nil) {
            NSArray *late = [NSViewController _appearanceTransitionsUnder: self window: _window windowVisible: [_window _isShownForViewAppearance]
                                                           rootSuperview: _superview useRootHidden: NO rootHidden: NO];
            [NSViewController _willPerformAppearanceTransitions: late];
            [NSViewController _didPerformAppearanceTransitions: late];
        }
    }
}

- (void) _setSuperview: superview {
    if (_superview == superview) {
        // (An archive names the superview: it was set without a word to it.)
        if (superview != nil && (NS_EXTRA(NSView, self)->_needsLayout || NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout))
            LBSubtreeNeedsLayout(self);
        return;
    }
    // The window the view leaves and the one it joins both change.
    layoutInputsChanged(self);
    if ([superview window] != nil && [superview window] != _window)
        DarlingLayoutInputsChangedInWindow([superview window]);
    [[superview window] setViewsNeedDisplay: YES];
    if (_layer != nil)
        [self _removeLayerFromSuperlayer];
    _superview = superview;
    LBConstraintFlagsSet(); // (a marked view may come with it)
    DarlingLayoutViewChanged(self, YES); // (the problem it joins; layoutInputsChanged named the one it leaves)
    if (superview != nil && (NS_EXTRA(NSView, self)->_needsLayout || NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout))
        LBSubtreeNeedsLayout(self);
    // The cached transforms to the window follow the superview chain. -_setWindow: places the native windows
    // of root layers from them (layerContextFrame).
    // Test: tests/appkit-layer-backed-subtree-origin.m
    invalidateTransform(self);
    [self _updateLayerVisibility];
    if (_layer != nil && _superview != nil)
        [self _addLayerToSuperlayer];

    [_window _lbCursorRectsMovedInView: self]; // this also invalidates
                                                  // tracking areas

    // A view's controller sits between the view and its superview in the responder chain (-[NSViewController setView:]
    // puts it there), so it is the controller that follows the superview.
    NSViewController *controller = NS_EXTRA(NSView, self)->_viewController;
    if (controller != nil && [self nextResponder] == controller)
        [controller setNextResponder: superview];
    else
        [self setNextResponder: superview];
}

- (void) _insertSubview: (NSView *) view atIndex: (NSInteger) index {
    if (view == nil)
        return;

    [view retain];

    // Adding a view announces the move to the new superview first. A view
    // that already has a superview, this one included, is taken out of it
    // with -willRemoveSubview: and then added again, so the hooks run in the
    // same order for a move between superviews and for a re-add.
    // QUIRK: adding a view that is already a subview of this view
    // (-addSubview:, -addSubview:positioned:relativeTo:, -replaceSubview:with:
    // with such a view) runs all four hooks even when the order does not
    // change. Not documented. Evidence: black-box observation (tier 2) on
    // macOS 10.14.4 (x86_64 and i386); macOS 26.7.3 runs them only for
    // -addSubview: that changes the order and not for the positioned
    // variant, and the older behaviour is followed. Reorders done by
    // -sortSubviewsUsingFunction:context: and -setSubviews: run none.
    // Test: tests/appkit-view-subview-hooks.m
    [view viewWillMoveToSuperview: self];

    NSView *oldSuperview = [view superview];
    BOOL wasHidden = [view isHiddenOrHasHiddenAncestor];
    if (oldSuperview == self) {
        [self willRemoveSubview: view];
        // the index refers to the subviews before the view was taken out
        NSUInteger oldIndex = [_subviews indexOfObjectIdenticalTo: view];
        [_subviews removeObjectIdenticalTo: view];
        if (index != NSNotFound && oldIndex < (NSUInteger) index)
            index--;
    } else {
        if (oldSuperview != nil) {
            [oldSuperview setNeedsDisplayInRect: [view frame]];
            [view _removeFromSuperviewSendingMoveHooks: NO];
        }

        // QUIRK: the new superview (and with it the responder chain) is in
        // place before -viewWillMoveToWindow: and -viewDidMoveToWindow: run.
        // Not documented. Evidence: black-box observation (tier 2) on macOS
        // 26.7.3 and 10.14.4. Removal clears the superview before the window
        // callbacks in the same way.
        // Test: tests/appkit-view-window-callbacks-superview.m
        [view _setSuperview: self];
        // A view moved into or out of a hidden superview is told that it was
        // hidden or shown, before the window callbacks (black-box
        // observation on macOS 26.7.3).
        BOOL hidden = [view isHiddenOrHasHiddenAncestor];
        if (hidden != wasHidden)
            sendHiddenStateChange(view, hidden);
        [view _setWindow: _window];
    }

    if (index == NSNotFound)
        [_subviews addObject: view];
    else
        [_subviews insertObject: view atIndex: index];
    [view release];

    invalidateTransform(view);

    [self setNeedsDisplayInRect: [view frame]];

    [self didAddSubview: view];

    [view viewDidMoveToSuperview];
    postViewMovedInWindow(view);

    // A view added to a layer-backed view is layer-backed as well: it gets a
    // backing layer, as do its subviews, but does not itself want one, so it
    // loses it again when the view above stops being layer-backed, or when it
    // is moved into a view that is not layer-backed. This holds
    // whether the view above wants its layer or got it from its own superview
    // (black-box observation on macOS 10.14.4 and 26.7.3).
    // Test: tests/appkit-layer-backed-subviews.m
    // (R562: also one that updates its layer itself, in a view with a layer of any kind. It shows nothing without.)
    if (_layer != nil && [view layer] == nil &&
        (NS_EXTRA(NSView, self)->_wantsLayer || [_superview layer] != nil || [view wantsUpdateLayer]))
        [view _createLayersInTreeIfNeeded];
    else if (_layer == nil && ![view wantsLayer] && NS_EXTRA(NSView, view)->_NSViewOwnsBackingLayer)
        [view _removeLayerBackedViewsFromTree];

    // A layer added to the superlayer goes to the end, and the layer of a view
    // that was only moved within its superview does not move at all.
    [self _synchronizeSublayerOrder];
}

- (void) addSubview: (NSView *) view {
    if (view == nil) // yes, this is silently ignored
        return;

    [self _insertSubview: view atIndex: NSNotFound];
}

- (void) addSubview: (NSView *) view
         positioned: (NSWindowOrderingMode) ordering
         relativeTo: (NSView *) relativeTo
{
    if (view == nil)
        return;

    NSUInteger index = [_subviews indexOfObjectIdenticalTo: relativeTo];

    if (index == NSNotFound)
        index = (ordering == NSWindowBelow) ? 0 : NSNotFound;
    else
        index = (ordering == NSWindowBelow)
                        ? index
                        : ((index + 1 == [_subviews count]) ? NSNotFound
                                                            : index + 1);

    [self _insertSubview: view atIndex: index];
}

- (void) replaceSubview: (NSView *) oldView with: (NSView *) newView {
    if (oldView == newView)
        return;

    NSUInteger index = [_subviews indexOfObjectIdenticalTo: oldView];

    // The new view is added at the position of the old one before the old
    // one is removed (this is the order of the hooks on macOS).
    [oldView retain];
    [self _insertSubview: newView atIndex: index];
    [oldView removeFromSuperview];
    [oldView release];
}

- (void) setSubviews: (NSArray *) array {
    // This method marks as needing display per doc.s

    NSArray *wanted = [[array copy] autorelease];

    // Views that are not in the new list are removed, the new ones are added
    // with the usual hooks.
    for (NSView *view in [[_subviews copy] autorelease]) {
        if ([wanted indexOfObjectIdenticalTo: view] == NSNotFound)
            [view removeFromSuperview];
    }

    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity: [wanted count]];
    for (NSView *view in wanted) {
        if ([view superview] != self)
            [self addSubview: view];
        if ([ordered indexOfObjectIdenticalTo: view] == NSNotFound)
            [ordered addObject: view];
        [view setNeedsDisplay: YES];
    }

    // Subviews that stay are only put in the order of the list, without
    // hooks (macOS runs none for a reorder done through this method).
    if (![_subviews isEqualToArray: ordered]) {
        [_subviews setArray: ordered];
        [self _synchronizeSublayerOrder];
    }
}

- (void) sortSubviewsUsingFunction:
                 (NSComparisonResult (*)(id, id, void *)) compareFunction
                           context: (void *) context
{
    if (compareFunction == NULL || [_subviews count] < 2)
        return;

    [_subviews sortUsingFunction: compareFunction context: context];
    [self _synchronizeSublayerOrder];
    [self setNeedsDisplay: YES];
}

- (void) didAddSubview: (NSView *) subview {
    // Override hook; the default implementation does nothing.
}

- (void) willRemoveSubview: (NSView *) subview {
    // Override hook; the default implementation does nothing.
}

- (void) setAutoresizesSubviews: (BOOL) flag {
    NS_EXTRA(NSView, self)->_autoresizesSubviews = flag;
}

- (void) setAutoresizingMask: (NSAutoresizingMaskOptions) mask {
    if (NS_EXTRA(NSView, self)->_autoresizingMask == mask)
        return;
    NS_EXTRA(NSView, self)->_autoresizingMask = mask;
    layoutInputsChanged(self);
}

- (void) setFocusRingType: (NSFocusRingType) value {
    NS_EXTRA(NSView, self)->_focusRingType = value;
    [self setNeedsDisplay: YES];
}

- (void) setTag: (NSInteger) tag {
    NS_EXTRA(NSView, self)->_tag = tag;
}

// The key view links are not retained, and a view can be released while other
// views still link to it: they are zeroing weak references, so the link reads
// nil once the view is gone.
- (void) _setPreviousKeyView: (NSView *) previous {
    objc_storeWeak((id *) &NS_EXTRA(NSView, self)->_previousKeyView, previous);
}

- (void) setNextKeyView: (NSView *) next {
    if (next)
        [next _setPreviousKeyView: self];
    else
        [[self nextKeyView] _setPreviousKeyView: nil];

    objc_storeWeak((id *) &NS_EXTRA(NSView, self)->_nextKeyView, next);
}

- (BOOL) acceptsFirstMouse: (NSEvent *) event {
    // Documented default: a click that activates the window isn't passed on.
    return NO;
}

// There are no touch devices on this platform, so no touches are ever
// delivered; the flags are stored as the documented (deprecated) properties.
- (BOOL) acceptsTouchEvents {
    return NS_EXTRA(NSView, self)->_acceptsTouchEvents;
}

- (void) setAcceptsTouchEvents: (BOOL) accepts {
    NS_EXTRA(NSView, self)->_acceptsTouchEvents = accepts;
}

- (BOOL) wantsRestingTouches {
    return NS_EXTRA(NSView, self)->_wantsRestingTouches;
}

- (void) setWantsRestingTouches: (BOOL) wants {
    NS_EXTRA(NSView, self)->_wantsRestingTouches = wants;
}

- (void) setToolTip: (NSString *) string {
    [self removeAllToolTips];
    if (string != nil && ![string isEqualToString: @""])
        [self addToolTipRect: [self bounds] owner: string userData: NULL];
}

- (NSToolTipTag) addToolTipRect: (NSRect) rect
                          owner: object
                       userData: (void *) userData
{
    NSTrackingArea *area = nil;

    area = [[NSTrackingArea alloc] _initWithRect: rect
                                         options: 0
                                           owner: object
                                        userData: userData
                                  retainUserData: NO
                                       isToolTip: YES
                                        isLegacy: NO];
    [area _setFromTagAPI: YES];
    NSToolTipTag tag = [area _tag];
    [NS_EXTRA(NSView, self)->_trackingAreas addObject: area];
    [area release];

    [self _trackingAreasChanged];

    return tag;
}

// A tag that does not name an area of this view (it was removed, or was never
// issued) is ignored.
- (void) _removeAreaWithTag: (NSInteger) tag {
    NSMutableArray *areas = NS_EXTRA(NSView, self)->_trackingAreas;
    NSInteger count = [areas count];

    while (--count >= 0) {
        NSTrackingArea *area = [areas objectAtIndex: count];

        if ([area _isFromTagAPI] && [area _tag] == tag) {
            [areas removeObjectAtIndex: count];
            [self _trackingAreasChanged];
            break;
        }
    }
}

- (void) removeToolTip: (NSToolTipTag) tag {
    [self _removeAreaWithTag: tag];
}

- (void) removeAllToolTips {
    NSInteger count = [NS_EXTRA(NSView, self)->_trackingAreas count];

    while (--count >= 0) {
        if ([[NS_EXTRA(NSView, self)->_trackingAreas objectAtIndex: count] _isToolTip] == YES)
            [NS_EXTRA(NSView, self)->_trackingAreas removeObjectAtIndex: count];
    }

    [self _trackingAreasChanged];
}

- (void) addCursorRect: (NSRect) rect cursor: (NSCursor *) cursor {
    NSCursorRect *cursorRect = [[NSCursorRect alloc] initWithCursor: cursor];
    NSTrackingArea *area = nil;

    area = [[NSTrackingArea alloc]
             _initWithRect: rect
                   options: NSTrackingCursorUpdate | NSTrackingActiveInKeyWindow
                     owner: cursorRect
                  userData: NULL
            retainUserData: NO
                 isToolTip: NO
                  isLegacy: YES];
    [NS_EXTRA(NSView, self)->_trackingAreas addObject: area];
    [area release];
    [cursorRect release];

    [self _trackingAreasChanged];
}

- (void) removeCursorRect: (NSRect) rect cursor: (NSCursor *) cursor {
    NSInteger count = [NS_EXTRA(NSView, self)->_trackingAreas count];

    while (--count >= 0) {
        NSTrackingArea *area = [NS_EXTRA(NSView, self)->_trackingAreas objectAtIndex: count];
        NSObject *candidate = [area owner];

        if ([area _isLegacy] == YES &&
            [candidate isKindOfClass: [NSCursorRect class]] == YES &&
            [(NSCursorRect *) candidate cursor] == cursor) {
            [NS_EXTRA(NSView, self)->_trackingAreas removeObjectAtIndex: count];
            break;
        }
    }

    [self _trackingAreasChanged];
}

- (void) discardCursorRects {
    NSInteger count = [NS_EXTRA(NSView, self)->_trackingAreas count];

    while (--count >= 0) {
        NSTrackingArea *area = [NS_EXTRA(NSView, self)->_trackingAreas objectAtIndex: count];

        if ([area _isLegacy] == YES &&
            ([area options] & NSTrackingCursorUpdate)) {
            [NS_EXTRA(NSView, self)->_trackingAreas removeObjectAtIndex: count];
        }
    }

    [[self subviews] makeObjectsPerformSelector: _cmd];

    [self _trackingAreasChanged];
}

- (void) resetCursorRects {
    // do nothing
}

- (void) _collectTrackingAreasForWindowInto: (NSMutableArray *) collector {
    if (NS_EXTRA(NSView, self)->_NSViewHiddenFlag == NO) {
        NSUInteger i, count;

        if (!NS_EXTRA(NSView, self)->_validTrackingAreas) {
            /* We don't clear the tracking areas, they are managed by the view
             * with add/remove
             */
            [self updateTrackingAreas];
            NS_EXTRA(NSView, self)->_validTrackingAreas = YES;
        }

        count = [NS_EXTRA(NSView, self)->_trackingAreas count];
        for (i = 0; i < count; i++) {
            NSTrackingArea *area = [NS_EXTRA(NSView, self)->_trackingAreas objectAtIndex: i];
            NSRect rectOfInterest;

            // With this option the area covers whatever part of the view is
            // visible now, and the rect it was created with plays no part.
            if ([area options] & NSTrackingInVisibleRect)
                rectOfInterest = [self visibleRect];
            else
                rectOfInterest = NSIntersectionRect([area rect], [self bounds]);

            if (rectOfInterest.size.width > 0. &&
                rectOfInterest.size.height > 0.) {
                [area _setView: self];

                [area _setRectInWindow: [self convertRect: rectOfInterest
                                                   toView: nil]];

                [collector addObject: [NS_EXTRA(NSView, self)->_trackingAreas objectAtIndex: i]];
            }
        }

        NSArray *subviews = [self subviews];
        // Collect subviews' areas _after_ collecting our own.
        count = [subviews count];
        for (i = 0; i < count; i++)
            [(NSView *) [subviews objectAtIndex: i]
                    _collectTrackingAreasForWindowInto: collector];
    }
}

// A snapshot: -updateTrackingAreas overrides commonly walk the array while
// removing each area from the view.
// Tool tips and tracking rectangles are kept in the same list, but what they
// carry is the plain pointer given to -addToolTipRect: or -addTrackingRect:, and
// code that asks the areas for their -userInfo (NSButton does) would take it
// for a dictionary. Removing "all" areas would lose the tool tips as well; both
// are removed by their tag.
- (NSArray *) trackingAreas {
    NSMutableArray *areas = [[NS_EXTRA(NSView, self)->_trackingAreas mutableCopy] autorelease];
    NSUInteger i = [areas count];

    while (i-- > 0) {
        NSTrackingArea *area = [areas objectAtIndex: i];

        if ([area _isToolTip] || ([area _isFromTagAPI] && [area userInfo] != nil))
            [areas removeObjectAtIndex: i];
    }
    return areas;
}

- (void) _trackingAreasChanged {
    [[self window] _invalidateTrackingAreas];
}

- (void) addTrackingArea: (NSTrackingArea *) trackingArea {
    [NS_EXTRA(NSView, self)->_trackingAreas addObject: trackingArea];
    [self _trackingAreasChanged];
}

- (void) removeTrackingArea: (NSTrackingArea *) trackingArea {
    [NS_EXTRA(NSView, self)->_trackingAreas removeObjectIdenticalTo: trackingArea];
    [self _trackingAreasChanged];
}

- (void) updateTrackingAreas {
    [self _trackingAreasChanged];
}

- (NSTrackingRectTag) addTrackingRect: (NSRect) rect
                                owner: owner
                             userData: (void *) userData
                         assumeInside: (BOOL) assumeInside
{
    NSTrackingAreaOptions options =
            NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways;
    NSTrackingArea *area = nil;

    if (assumeInside == YES)
        options |= NSTrackingAssumeInside;

    area = [[NSTrackingArea alloc] _initWithRect: rect
                                         options: options
                                           owner: owner
                                        userData: userData
                                  retainUserData: NO
                                       isToolTip: NO
                                        isLegacy: NO];
    [area _setFromTagAPI: YES];
    NSTrackingRectTag tag = [area _tag];
    [NS_EXTRA(NSView, self)->_trackingAreas addObject: area];
    [area release];

    [self _trackingAreasChanged];

    return tag;
}

- (void) removeTrackingRect: (NSTrackingRectTag) tag {
    [self _removeAreaWithTag: tag];
}

static char inputContextKey;

// Created on first use for a view that is a text input client.
- (NSTextInputContext *) inputContext {
    if (![self conformsToProtocol: @protocol(NSTextInputClient)])
        return nil;

    NSTextInputContext *context =
            objc_getAssociatedObject(self, &inputContextKey);
    if (context == nil) {
        context = [[NSTextInputContext alloc]
                initWithClient: (id<NSTextInputClient>) self];
        objc_setAssociatedObject(self, &inputContextKey, context,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [context release];
    }
    return context;
}

- (void) registerForDraggedTypes: (NSArray *) types {
    types = [types copy];
    [NS_EXTRA(NSView, self)->_draggedTypes release];
    NS_EXTRA(NSView, self)->_draggedTypes = types;
}

- (void) unregisterDraggedTypes {
    [NS_EXTRA(NSView, self)->_draggedTypes release];
    NS_EXTRA(NSView, self)->_draggedTypes = nil;
}

- (NSArray *) registeredDraggedTypes {
    return NS_EXTRA(NSView, self)->_draggedTypes;
}

- (void) _deepResignFirstResponder {
    if ([_window firstResponder] == self)
        [_window makeFirstResponder: nil];

    [[self subviews] makeObjectsPerformSelector: _cmd];
}

- (void) removeFromSuperview {
    [[self retain] autorelease];
    [_superview setNeedsDisplayInRect: [self frame]];
    [self removeFromSuperviewWithoutNeedingDisplay];
}

- (void) _removeViewWithoutDisplay: (NSView *) view {
    [_subviews removeObjectIdenticalTo: view];
}

- (void) removeFromSuperviewWithoutNeedingDisplay {
    [self _removeFromSuperviewSendingMoveHooks: YES];
}

// With hooks the superview change is announced to the view itself, as
// -viewWillMoveToSuperview: nil and -viewDidMoveToSuperview. Adding the view
// to another superview announces its own move and passes NO.
- (void) _removeFromSuperviewSendingMoveHooks: (BOOL) moveHooks {
    [[self retain] autorelease];
    NSView *removeFrom = [_superview retain];
    moveHooks = moveHooks && removeFrom != nil;
    NSWindow *window = [[self window] retain];

    if (moveHooks)
        [self viewWillMoveToSuperview: nil];
    [removeFrom willRemoveSubview: self];

    for (NSView *ancestor = _superview; ancestor != nil; ancestor = [ancestor superview]) {
        for (NSLayoutConstraint *constraint in [ancestor constraints]) {
            NSView *first = [constraint firstItem], *second = [constraint secondItem];
            if (([first isKindOfClass:[NSView class]] && [first isDescendantOf:self]) ||
                ([second isKindOfClass:[NSView class]] && [second isDescendantOf:self]))
                [constraint setActive:NO];
        }
    }

    [self _deepResignFirstResponder];
    BOOL wasHidden = [self isHiddenOrHasHiddenAncestor];
    [self _setSuperview: nil];
    // When the view only moves to another superview, the move itself tells
    // it whether its hidden state changed.
    if (moveHooks && wasHidden && !NS_EXTRA(NSView, self)->_NSViewHiddenFlag)
        sendHiddenStateChange(self, NO);
    [self _setWindow: nil];

    [removeFrom _removeViewWithoutDisplay: self];
    // QUIRK: removing a subview re-sorts the remaining subview layers to subview order after manual sublayer moves.
    // Not documented. Evidence (tier 2, black-box observation of the public API on macOS 10.14.4 and 26.7.3): after
    // the fourth sublayer of four layer-backed subviews is moved to index 0, removing the second subview leaves the
    // sublayers of the others in subview order.
    // Test: tests/appkit-subview-remove-resorts-sublayers.m
    [removeFrom _synchronizeSublayerOrder];
    if (moveHooks) {
        [self viewDidMoveToSuperview];
        postViewMovedInWindow(self);
    }
    [window _invalidateTrackingAreas];
    [window release];
    [removeFrom release];
}

- (void) viewWillMoveToSuperview: (NSView *) view {
    // Intentionally empty.
}

- (void) viewDidMoveToSuperview {
    // Intentionally empty.
}

- (void) viewDidChangeBackingProperties {
}

// Tells this view and, depth first, its subviews that the window's backing
// properties changed.
- (void) _backingPropertiesDidChange {
    [self viewDidChangeBackingProperties];
    for (NSView *subview in [[[self subviews] copy] autorelease])
        [subview _backingPropertiesDidChange];
}

- (void) viewDidChangeEffectiveAppearance {
}

- (NSViewController *) _viewController {
    return NS_EXTRA(NSView, self)->_viewController;
}

- (void) _setViewController: (NSViewController *) controller {
    NS_EXTRA(NSView, self)->_viewController = controller;
}

- (void) viewWillMoveToWindow: (NSWindow *) window {
    // Intentionally empty.
}

- (void) viewDidMoveToWindow {
    // Default implementation does nothing
}

- (BOOL) shouldDelayWindowOrderingForEvent: (NSEvent *) event {
    // Subclasses return YES to keep a click from bringing the window forward.
    return NO;
}

- (void) resizeSubviewsWithOldSize: (NSSize) oldSize {
    // LogicBridge: of the views as they are now. One may leave while it or another one takes its size (Logic's control bar does, when it gets too narrow for
    // its parts): counting them once and asking for each by its number raised an exception ("index (3) beyond array bounds (3)"), which left the window
    // half laid out: empty bars, no volume slider, until the project was opened again.
    NSArray *views = [_subviews count] > 0 ? [[NSArray alloc] initWithArray: _subviews] : nil;
    for (NSView *view in views)
        if ([view superview] == self)
            [view resizeWithOldSuperviewSize: oldSize];
    [views release];
}

// Where the origin of a view goes whose margins on both sides give way, and whose size does not: the margins keep their share of the room that the
// view leaves, so one that is in the middle stays there and one at an edge stays at it. The same holds for a view larger than its superview.
// (Logic's plug-in window sets up a list at the left edge of an area that still has the size for the plug-in before, and gives the area its size
// afterwards.) Where there is no room at all the share is remembered.
static char sShareKey[2];
static CGFloat originBetweenMargins(NSView *view, int axis, CGFloat origin, CGFloat size, CGFloat oldRoom, CGFloat newRoom) {
    const CGFloat old = oldRoom - size, left = newRoom - size, change = newRoom - oldRoom;
    CGFloat share = old != 0 ? origin / old : 0.5, to;
    NSValue *kept = objc_getAssociatedObject(view, &sShareKey[axis]); // (the share, and the origin it was left with: the application may have moved the view)
    if (fabs(old) < 2)
        share = kept != nil && fabs([kept pointValue].y - origin) < 0.5 ? [kept pointValue].x : 0.5;
    else if (fabs(origin - old / 2) <= 1) // in the middle but for the rounding
        share = 0.5;
    if (old > 0 && share < 0) // over the edge on one side: it keeps its distance to that edge
        to = origin;
    else if (old > 0 && share > 1)
        to = origin + change;
    else if (share < -0.5 || share > 1.5)
        to = origin + change / 2;
    else
        to = share == 0.5 ? origin + change / 2 : share * left;
    static int trace = -1; if (trace < 0) trace = getenv("LB_TRACE_SPRINGS") != NULL;
    if (trace)
        fprintf(stderr, "LB_SPRINGS %s in %s axis %d: %.1f + %.1f, room %.1f -> %.1f: share %.3f, to %.1f (half: %.1f)\n", object_getClassName(view), object_getClassName([view superview]), axis, origin, size, oldRoom, newRoom, share, to, origin + change / 2);
    objc_setAssociatedObject(view, &sShareKey[axis], fabs(left) < 2 ? [NSValue valueWithPoint: NSMakePoint(share, to)] : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return to;
}

// LogicBridge (R562): a view and one of its margins give way in the proportion of their sizes. Without a margin the view takes the whole change; it took half
// of it, and the names in the list of the Plug-in Manager reached over the edge.
static CGFloat widthShare(CGFloat margin) {
    return margin < 1 ? 1 : 0.5;
}

- (void) resizeWithOldSuperviewSize: (NSSize) oldSize {
    NSRect superFrame = [_superview frame];
    NSRect frame = [self frame];
    BOOL originChanged = NO, sizeChanged = NO;

    if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMinXMargin) {
        if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewWidthSizable) {
            if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxXMargin) {
                frame.origin.x += ((superFrame.size.width - oldSize.width) / 3);
                frame.size.width +=
                        ((superFrame.size.width - oldSize.width) / 3);
            } else {
                CGFloat share = widthShare(frame.origin.x);
                frame.origin.x += (superFrame.size.width - oldSize.width) * (1 - share);
                frame.size.width += (superFrame.size.width - oldSize.width) * share;
            }
            originChanged = YES;
            sizeChanged = YES;
        } else if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxXMargin) {
            frame.origin.x = originBetweenMargins(self, 0, frame.origin.x, frame.size.width, oldSize.width, superFrame.size.width);
            originChanged = YES;
        } else {
            frame.origin.x += superFrame.size.width - oldSize.width;
            originChanged = YES;
        }
    } else if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewWidthSizable) {
        if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxXMargin)
            frame.size.width += (superFrame.size.width - oldSize.width) * widthShare(oldSize.width - NSMaxX(frame));
        else
            frame.size.width += superFrame.size.width - oldSize.width;
        sizeChanged = YES;
    } else if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxXMargin) {
        // don't move or resize
    }

    if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMinYMargin) {
        if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewHeightSizable) {
            if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxYMargin) {
                frame.origin.y +=
                        ((superFrame.size.height - oldSize.height) / 3);
                frame.size.height +=
                        ((superFrame.size.height - oldSize.height) / 3);
            } else {
                CGFloat share = widthShare(frame.origin.y);
                frame.origin.y += (superFrame.size.height - oldSize.height) * (1 - share);
                frame.size.height += (superFrame.size.height - oldSize.height) * share;
            }
            originChanged = YES;
            sizeChanged = YES;
        } else if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxYMargin) {
            frame.origin.y = originBetweenMargins(self, 1, frame.origin.y, frame.size.height, oldSize.height, superFrame.size.height);
            originChanged = YES;
        } else {
            frame.origin.y += superFrame.size.height - oldSize.height;
            originChanged = YES;
        }
    } else if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewHeightSizable) {
        if (NS_EXTRA(NSView, self)->_autoresizingMask & NSViewMaxYMargin)
            frame.size.height += (superFrame.size.height - oldSize.height) * widthShare(oldSize.height - NSMaxY(frame));
        else
            frame.size.height += superFrame.size.height - oldSize.height;
        sizeChanged = YES;
    }

    if (originChanged || sizeChanged)
        [self setFrame: frame];
}

- (BOOL) inLiveResize {
    return NS_EXTRA(NSView, self)->_inLiveResize;
}

- (BOOL) preservesContentDuringLiveResize {
    return NO;
}

- (NSRect) rectPreservedDuringLiveResize {
    // Nothing is preserved unless a subclass opts in.
    return NSZeroRect;
}

- (void) viewWillStartLiveResize {
    NS_EXTRA(NSView, self)->_inLiveResize = YES;
    [[[_subviews copy] autorelease] makeObjectsPerformSelector: _cmd]; // (views may come and go in it)
}

- (void) viewDidEndLiveResize {
    NS_EXTRA(NSView, self)->_inLiveResize = NO;
    [[[_subviews copy] autorelease] makeObjectsPerformSelector: _cmd];
}

- (BOOL) enterFullScreenMode: (NSScreen *) screen
                 withOptions: (NSDictionary *) options
{
    NSUnimplementedMethod();
    return NO;
}

- (BOOL) isInFullScreenMode {
    // dont issue warning
    return NO;
}

- (void) exitFullScreenModeWithOptions: (NSDictionary *) options {
    NSUnimplementedMethod();
}

- (NSClipView *) _enclosingClipView {
    id result = [self superview];

    for (; result != nil; result = [result superview])
        if ([result isKindOfClass: [NSClipView class]])
            return result;

    return nil;
}

- (void) scrollPoint: (NSPoint) point {
    // A clip view scrolls itself: its subclasses (a draggable timeline, for one) send this to self.
    NSClipView *clipView = [self isKindOfClass: [NSClipView class]] ? (NSClipView *) self : [self _enclosingClipView];

    if (clipView != nil) {
        NSPoint origin = clipView == self ? point : [self convertPoint: point toView: clipView];

        [clipView scrollToPoint: origin];
    }
}

- (BOOL) scrollRectToVisible: (NSRect) rect {
    NSClipView *clipView = [self _enclosingClipView];
    NSView *documentView = [clipView documentView];
    // Current the document view visible rect in document view space
    NSRect vRect = [clipView documentVisibleRect];
    // Convert what we want in the document view space
    rect = [documentView convertRect: rect fromView: self];

    // Do the minimal amount of scrolling to show the rect

    // Missing amount on the four directions
    CGFloat missingLeft = NSMinX(vRect) - NSMinX(rect);
    CGFloat missingRight = NSMaxX(rect) - NSMaxX(vRect);

    CGFloat missingTop = NSMinY(vRect) - NSMinY(rect);
    CGFloat missingBottom = NSMaxY(rect) - NSMaxY(vRect);

    CGFloat dx = 0.;
    CGFloat dy = 0.;

    if (missingLeft * missingRight < 0) {
        // We need to scroll in one direction - no need to scroll if we're
        // missing bits both ways or if everything is visible

        // Let's do the minimal amount of scrolling
        if (fabs(missingLeft) < fabs(missingRight)) {
            dx = -missingLeft;
        } else {
            dx = missingRight;
        }
    }

    if (missingTop * missingBottom < 0) {
        // We need to scroll in one direction - no need to scroll if we're
        // missing bits both ways or if everything is visible

        // Let's do the minimal amount of scrolling
        if (fabs(missingTop) < fabs(missingBottom)) {
            dy = -missingTop;
        } else {
            dy = missingBottom;
        }
    }
    if (dx != 0 || dy != 0) {
        NSPoint pt = vRect.origin;
        pt.x += dx;
        pt.y += dy;
        pt = [documentView convertPoint: pt toView: clipView];
        [clipView scrollToPoint: pt];
        return YES;
    }
    return NO;
}

- (void) scrollClipView: (NSClipView *) clipView toPoint: (NSPoint) newOrigin {
    NSUnimplementedMethod();
}

- (BOOL) mouse: (NSPoint) point inRect: (NSRect) rect {
    return NSMouseInRect(point, rect, [self isFlipped]);
}

- (void) reflectScrolledClipView: (NSClipView *) view {
    NSUnimplementedMethod();
}

- (void) allocateGState {
    // unimplemented
}

- (void) releaseGState {
    // unimplemented
}

- (void) setUpGState {
    // do nothing
}

- (void) renewGState {
    // do nothing
}

- (BOOL) wantsLayer {
    return NS_EXTRA(NSView, self)->_wantsLayer;
}

- (CALayer *) layer {
    return _layer;
}

// A class that has an -updateLayer and no -drawRect: is asked for its layer's contents without saying more: Logic's image view of the Studio
// instruments, its node views and range slider rely on it, and showed nothing (R562).
- (BOOL) wantsUpdateLayer {
    static IMP base;
    if (base == NULL)
        base = [NSView instanceMethodForSelector: @selector(updateLayer)];
    return [self methodForSelector: @selector(updateLayer)] != base && !LBViewOverridesDrawRect(self);
}

- (void) updateLayer {
}

- (void) prepareForReuse {
    [self setAlphaValue: 1.0];
    [self setHidden: NO];
}

- (NSEdgeInsets) alignmentRectInsets {
    return NSEdgeInsetsMake(0, 0, 0, 0);
}

// The insets are measured in the view's own coordinates, so which of top and
// bottom touches the frame's origin depends on whether the view is flipped.
- (CGFloat) firstBaselineOffsetFromTop {
    return 0;
}

- (CGFloat) lastBaselineOffsetFromBottom {
    return 0;
}

- (CGFloat) baselineOffsetFromBottom {
    return [self lastBaselineOffsetFromBottom];
}

- (NSSize) fittingSize {
    return DarlingLayoutFittingSize(self);
}

- (NSRect) frameForAlignmentRect: (NSRect) alignmentRect {
    NSEdgeInsets insets = [self alignmentRectInsets];
    CGFloat originInset = [self isFlipped] ? insets.top : insets.bottom;
    return NSMakeRect(alignmentRect.origin.x - insets.left, alignmentRect.origin.y - originInset,
                      alignmentRect.size.width + insets.left + insets.right,
                      alignmentRect.size.height + insets.top + insets.bottom);
}

- (NSRect) alignmentRectForFrame: (NSRect) frame {
    NSEdgeInsets insets = [self alignmentRectInsets];
    CGFloat originInset = [self isFlipped] ? insets.top : insets.bottom;
    return NSMakeRect(frame.origin.x + insets.left, frame.origin.y + originInset,
                      frame.size.width - insets.left - insets.right,
                      frame.size.height - insets.top - insets.bottom);
}

- (BOOL) canDrawSubviewsIntoLayer {
    return NS_EXTRA(NSView, self)->_canDrawSubviewsIntoLayer;
}

- (void) setCanDrawSubviewsIntoLayer: (BOOL) value {
    NS_EXTRA(NSView, self)->_canDrawSubviewsIntoLayer = value;
}

- (NSTouchTypeMask) allowedTouchTypes {
    return NS_EXTRA(NSView, self)->_allowedTouchTypes;
}

- (void) setAllowedTouchTypes: (NSTouchTypeMask) value {
    NS_EXTRA(NSView, self)->_allowedTouchTypes = value;
}

// AppKit is the delegate of the layers of its layer-backed views (and of any layer an app gives a view as
// delegate) and disables their implicit animations: the action for a property change is NSNull unless the
// current NSAnimationContext allows implicit animation. Documented in the NSAnimationContext reference
// (allowsImplicitAnimation: "Layer-backed views ... do not implicitly animate by default") and long relied on
// by apps that make a view the delegate of a sublayer to keep it from animating. Logic's MAPlgGraphControl
// relies on this: its graph sublayers would otherwise get a 0.25 s bounds animation from their empty
// initial bounds on every change.
- (id<CAAction>) actionForLayer: (CALayer *) layer forKey: (NSString *) event {
    id context = [objc_getClass("NSAnimationContext") currentContext];
    if ([context allowsImplicitAnimation])
        return nil;
    return [objc_getClass("NSNull") null];
}

- (CALayer *) makeBackingLayer {
    return [NSViewBackingLayer layer];
}

- (void) _removeLayerFromSuperlayer {
    [_layer removeFromSuperlayer];
    [NS_EXTRA(NSView, self)->_layerContext invalidate];
    [NS_EXTRA(NSView, self)->_layerContext release];
    NS_EXTRA(NSView, self)->_layerContext = nil;
}

// Native root-layer windows must follow the view tree as well as CALayer.
// The native windows of root layers are placed from the top of the platform window, so they must follow a
// window resize even when no view frame changed.
- (void) _updateLayerContextFrames {
    updateLayerContextFrames(self);
}

- (void) _updateLayerVisibility {
    BOOL hidden = [self isHiddenOrHasHiddenAncestor];
    [_layer setHidden: hidden];
    [NS_EXTRA(NSView, self)->_layerContext setHidden: hidden];
    for (NSView *child in _subviews)
        [child _updateLayerVisibility];
}

- (CGSubWindow *) _layerContextSubWindow {
    return [NS_EXTRA(NSView, self)->_layerContext subwindow];
}

- (void) _createLayerContextIfNeeded {
    if (NS_EXTRA(NSView, self)->_layerContext == nil && [_superview layer] == nil && _window != nil) {
        NS_EXTRA(NSView, self)->_layerContext = [[CALayerContext alloc] initWithFrame: layerContextFrame(self)];
        [NS_EXTRA(NSView, self)->_layerContext setLayer: _layer];
        if (_window) {
            [NS_EXTRA(NSView, self)->_layerContext setClipRect: layerContextClipRect(self)];
            [NS_EXTRA(NSView, self)->_layerContext setSubwindow: [_window _createSubWindowWithFrame: layerContextFrame(self)]];
            [self _updateLayerVisibility];
            [_window _restackSubWindows];
        }
    }
}

- (void) _addLayerToSuperlayer {
    if (_layer == nil) {
        return;
    }
    CALayer *superlayer = [_superview layer];
    if (superlayer != nil) {
        if ([_layer superlayer] != superlayer || NS_EXTRA(NSView, self)->_layerContext != nil) {
            [self _removeLayerFromSuperlayer];
            // Over the layer of the nearest sibling below that is in the superlayer (or under the nearest one above): a view
            // gets its layer at any time, also after the siblings above it, and its place is that of the view. (Step FX: the
            // step displays had a layer before the plate behind them had one, and ended under it.)
            NSArray *siblings = [_superview subviews];
            NSUInteger count = [siblings count], place = count;
            while (place > 0 && [siblings objectAtIndex: place - 1] != self)
                place--;
            CALayer *below = nil, *above = nil;
            for (NSUInteger i = place; i > 1 && below == nil; i--) {
                CALayer *l = ((NSView *) [siblings objectAtIndex: i - 2])->_layer;
                if (l != nil && [l superlayer] == superlayer)
                    below = l;
            }
            if (below == nil && place > 0)
                for (NSUInteger i = place; i < count && above == nil; i++) {
                    CALayer *l = ((NSView *) [siblings objectAtIndex: i])->_layer;
                    if (l != nil && [l superlayer] == superlayer)
                        above = l;
                }
            if (below != nil)
                [superlayer insertSublayer: _layer above: below];
            else if (above != nil)
                [superlayer insertSublayer: _layer below: above];
            else
                [superlayer addSublayer: _layer];
            // where the layer goes depends on the superview it now has
            configureLayerGeometry(self);
        }
    } else {
        [self _createLayerContextIfNeeded];
        configureLayerGeometry(self);
    }
}

// The sublayers that belong to the subviews are kept in the order of the
// subviews, so that the view that is last in -subviews is drawn on top. Other
// sublayers of the view's layer (added by the application) stay below them, in
// the order they have.
// QUIRK: the other sublayers come first, whatever place the application gave them and whether a subview was added,
// moved or removed. Not documented. Evidence (tier 2, black-box observation of the public API on macOS 10.14.4
// and 26.7.3): an application layer inserted at any index below four layer-backed subviews ends at index 0 after a
// subview is removed or another one added.
// Test: tests/appkit-subview-remove-resorts-sublayers.m
- (void) _synchronizeSublayerOrder {
    if (_layer == nil)
        return;

    NSMutableArray *wanted = [NSMutableArray arrayWithCapacity: [_subviews count]];
    for (NSView *subview in _subviews) {
        CALayer *sublayer = [subview layer];
        if (sublayer != nil && [sublayer superlayer] == _layer)
            [wanted addObject: sublayer];
    }

    NSArray *current = [_layer sublayers];
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity: [current count]];
    for (CALayer *sublayer in current) {
        if ([wanted indexOfObjectIdenticalTo: sublayer] == NSNotFound)
            [ordered addObject: sublayer];
    }
    [ordered addObjectsFromArray: wanted];

    if (![ordered isEqualToArray: current])
        [_layer setSublayers: ordered];
}

/*
  When turning off layering, we only turn off layers below us which did not want
  a layer Layers which did want a layer are not touched, nor are their children.
 */
static inline void clearOwnedBackingLayerDelegate(NSView *self) {
    if (NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer) {
        NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer = NO;
        if ([self->_layer delegate] == self)
            [self->_layer setDelegate: nil];
    }
}

- (void) _removeLayerBackedViewsFromTree {
    if (NS_EXTRA(NSView, self)->_wantsLayer) {
        // (A layer at the top of its own tree stays there: taken out, it lost the context that composites it, and the view stayed as it was.)
        if ([_layer superlayer] != nil)
            [_layer removeFromSuperlayer];
        [self _createLayerContextIfNeeded];
    } else if (_layer != nil && [_superview layer] != nil && [self wantsUpdateLayer]) {
        // R562: the view above no longer wants the layer it was given, but keeps it, and this one has no other way to show anything.
    } else {
        [self _removeLayerFromSuperlayer];

        if (NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer) {
            clearOwnedBackingLayerDelegate(self);
            [_layer release];
            _layer = nil;
            LBForgetDrawn(self); // another layer may get the same address
        }

        [_subviews makeObjectsPerformSelector: _cmd];
    }
}

// LogicBridge: the shadow of a view is the shadow of its layer (it was only kept: no view that Logic gives one
// showed it). The values go over as they are; a view without a shadow leaves alone what its layer was given.
static void LBShadowToLayer(NSView *self) {
    CALayer *layer = self->_layer;
    NSShadow *shadow = NS_EXTRA(NSView, self)->_shadow;
    if (layer == nil)
        return;
    NSColor *color = [shadow shadowColor];
    [CATransaction begin];
    [CATransaction setDisableActions: YES];
    if (shadow == nil || color == nil) {
        [layer setShadowOpacity: 0];
    } else {
        NSSize offset = [shadow shadowOffset];
        [layer setShadowColor: [color CGColor]];
        [layer setShadowOffset: CGSizeMake(offset.width, offset.height)];
        [layer setShadowRadius: [shadow shadowBlurRadius]];
        [layer setShadowOpacity: 1];
    }
    [CATransaction commit];
}

- (void) _createLayersInTreeIfNeeded {
    if (!NSViewLayersEnabled)
        return;

    BOOL createdBackingLayer = NO;
    if (_layer == nil) {
        _layer = [[self makeBackingLayer] retain];
        createdBackingLayer = (_layer != nil);
        LBForgetDrawn(self);
        NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer = createdBackingLayer;
        [_layer setOpacity: NS_EXTRA(NSView, self)->_alphaValue];
        if (NS_EXTRA(NSView, self)->_clipsToBounds)
            [_layer setMasksToBounds: YES];
        configureLayerGeometry(self);
        configureLayerMask(self);
        if (NS_EXTRA(NSView, self)->_shadow != nil)
            LBShadowToLayer(self);
    }

    [self _addLayerToSuperlayer];
    [self _updateLayerVisibility];

    if (createdBackingLayer) {
        // Per https://developer.apple.com/documentation/appkit/nsview/makebackinglayer() , the view is the delegate of its backing layer.
        [_layer setDelegate: self];
    }

    [_subviews makeObjectsPerformSelector: _cmd];
}

// The root layer of a view has a native window of its own, which covers what the views without a layer
// draw in the window's backing store. A view that overlaps a layer-backed sibling ordered below it is
// therefore layer-backed too, so that it shows above that sibling, as it does on macOS, where the views of
// a window are composited in one layer tree: a label over a view that only sets its layer's background
// color, for one. The view stays layer-backed without wanting a layer. Its subviews have to follow, as
// the ones left without a layer would draw into the backing store again, under the sibling's window.
// A view is changed once; later displays only look at the views still without a layer, and at nothing
// when no subview has one.
// Test: tests/appkit-layer-backed-sibling-overlap.m
- (void) _layerBackSubviewsOverLayerBackedSiblings {
    if (_layer != nil || _window == nil || !NSViewLayersEnabled)
        return;

    NSRect *layerFrames = NULL;
    NSUInteger layerCount = 0;
    for (NSView *view in _subviews) {
        if ([view isHidden])
            continue;
        if (view->_layer == nil) {
            for (NSUInteger below = 0; below < layerCount; ++below) {
                if (NSIntersectsRect(layerFrames[below], view->_frame)) {
                    [view _createLayersInTreeIfNeeded];
                    [view setNeedsDisplay: YES];
                    break;
                }
            }
        }
        if (view->_layer != nil) {
            if (layerFrames == NULL)
                layerFrames = malloc(sizeof(NSRect) * [_subviews count]);
            layerFrames[layerCount++] = view->_frame;
        }
    }
    free(layerFrames);
}

- (void) setWantsLayer: (BOOL) value {
    if (!value) {
        if (NS_EXTRA(NSView, self)->_wantsLayer) {
            NS_EXTRA(NSView, self)->_wantsLayer = NO;
            if ([_superview layer] == nil)
                [self _removeLayerBackedViewsFromTree];
        }
    } else {
        if (!NS_EXTRA(NSView, self)->_wantsLayer) {
            NS_EXTRA(NSView, self)->_wantsLayer = YES;
            [self _createLayersInTreeIfNeeded];
        }
    }
}

- (void) setLayer: (CALayer *) value {
    if (!NSViewLayersEnabled)
        return;

    if (value != _layer) {
        LBForgetDrawn(self);
        [_subviews makeObjectsPerformSelector: @selector
                   (_removeLayerFromSuperlayer)];

        value = [value retain];

        if (_layer == nil) {
            if (value != nil) {
                _layer = value;
                if (NS_EXTRA(NSView, self)->_clipsToBounds)
                    [_layer setMasksToBounds: YES];
                [self _addLayerToSuperlayer];
            }
        } else if (value == nil) {
            [self _removeLayerFromSuperlayer];
            clearOwnedBackingLayerDelegate(self);
            [_layer release];
            _layer = nil;
        } else {
            [[_superview layer] replaceSublayer: _layer with: value];
            clearOwnedBackingLayerDelegate(self);
            [_layer release];
            _layer = value;
            if (NS_EXTRA(NSView, self)->_clipsToBounds)
                [_layer setMasksToBounds: YES];

            // The new layout puts a layer set in place of another one where the view is at once; the old one leaves it
            // unplaced until the view is next placed (observed on 10.14.4 with SDK 10.7 and SDK 10.14).
            if (layersUseGeometryFlipped())
                configureLayerGeometry(self);

            // The CALayerContext is created on the wantsLayer path
            // (-_addLayerToSuperlayer), so replacing the layer here left the new
            // layer without one. A CAMetalLayer with no context cannot vend
            // drawables: -[CAMetalLayer recreateDrawables] returns early without
            // _context, so -nextDrawable times out to nil and the layer never
            // renders anything. Re-point an existing context at the new layer, or
            // create one if this is the first.
            if (NS_EXTRA(NSView, self)->_layerContext != nil)
                [NS_EXTRA(NSView, self)->_layerContext setLayer: _layer];
            else
                [self _createLayerContextIfNeeded];
        }
        configureLayerFrameTransform(self);
        configureLayerMask(self);

        [_subviews
                makeObjectsPerformSelector: @selector(_addLayerToSuperlayer)];
        [self _updateLayerVisibility];
    }
}

- (NSViewLayerContentsPlacement) layerContentsPlacement {
    return NS_EXTRA(NSView, self)->_layerContentsPlacement;
}

- (void) setLayerContentsPlacement: (NSViewLayerContentsPlacement) value {
    NS_EXTRA(NSView, self)->_layerContentsPlacement = value;
}

- (NSViewLayerContentsRedrawPolicy) layerContentsRedrawPolicy {
    return NS_EXTRA(NSView, self)->_layerContentsRedrawPolicy;
}

- (void) setLayerContentsRedrawPolicy: (NSViewLayerContentsRedrawPolicy) value {
    NS_EXTRA(NSView, self)->_layerContentsRedrawPolicy = value;
}

- (NSArray *) backgroundFilters {
    NSUnimplementedMethod();
    return nil;
}

- (void) setBackgroundFilters: (NSArray *) filters {
    // FIXME: implement but dont warn
    //   NSUnimplementedMethod();
}

// The view's Force Touch configuration. Kept as an associated object (no ivar, so the class layout of NSView is
// unchanged); AppKit sets it as the system configuration while a press in the view is tracked, which needs pressure
// input this platform does not have.
static char NSViewPressureConfigurationKey;
- (NSPressureConfiguration *) pressureConfiguration {
    return objc_getAssociatedObject(self, &NSViewPressureConfigurationKey);
}

- (void) setPressureConfiguration: (NSPressureConfiguration *) configuration {
    objc_setAssociatedObject(self, &NSViewPressureConfigurationKey, configuration, OBJC_ASSOCIATION_RETAIN);
}

- (NSArray *) contentFilters {
    return NS_EXTRA(NSView, self)->_contentFilters;
}

- (void) setContentFilters: (NSArray *) filters {
    filters = [filters copy];
    [NS_EXTRA(NSView, self)->_contentFilters release];
    NS_EXTRA(NSView, self)->_contentFilters = filters;
}

- (CIFilter *) compositingFilter {
    return NS_EXTRA(NSView, self)->_compositingFilter;
}

- (void) setCompositingFilter: (CIFilter *) filter {
    filter = [filter copy];
    [NS_EXTRA(NSView, self)->_compositingFilter release];
    NS_EXTRA(NSView, self)->_compositingFilter = filter;
}

- (NSShadow *) shadow {
    return NS_EXTRA(NSView, self)->_shadow;
}

- (void) setShadow: (NSShadow *) shadow {
    shadow = [shadow copy];
    [NS_EXTRA(NSView, self)->_shadow release];
    BOOL had = NS_EXTRA(NSView, self)->_shadow != nil;
    NS_EXTRA(NSView, self)->_shadow = shadow;
    if (had || shadow != nil)
        LBShadowToLayer(self);
}

- (BOOL) needsDisplay {
    return NS_EXTRA(NSView, self)->_needsDisplay;
}

/*
   If _needsDisplay is YES and there are no _invalidRects, invalid rect is
   bounds If _needsDisplay is YES and there are _invalidRects, invalid rect is
   union You can't just keep a running invalid rect because setting YES then
   changing the bounds should redraw the new bounds, but changing the bounds
   should not alter the invalidated rects.
 */

static NSRect unionOfInvalidRects(NSView *self) {
    NSRect result;

    if (NS_EXTRA(NSView, self)->_invalidRectCount == 0)
        result = [self visibleRect];
    else {
        int i;

        result = NS_EXTRA(NSView, self)->_invalidRects[0];

        for (i = 1; i < NS_EXTRA(NSView, self)->_invalidRectCount; i++)
            result = NSUnionRect(result, NS_EXTRA(NSView, self)->_invalidRects[i]);
    }

    return result;
}

static void removeRectFromInvalidInVisibleRect(NSView *self, NSRect rect,
                                               NSRect visibleRect)
{
    int count = NS_EXTRA(NSView, self)->_invalidRectCount;

    while (--count >= 0) {
        NS_EXTRA(NSView, self)->_invalidRects[count] =
                NSIntersectionRect(NS_EXTRA(NSView, self)->_invalidRects[count], visibleRect);

        if (NSContainsRect(rect, NS_EXTRA(NSView, self)->_invalidRects[count])) {
            int i;

            NS_EXTRA(NSView, self)->_invalidRectCount--;
            for (i = count; i < NS_EXTRA(NSView, self)->_invalidRectCount; i++)
                NS_EXTRA(NSView, self)->_invalidRects[i] = NS_EXTRA(NSView, self)->_invalidRects[i + 1];
        }
    }
    if (NS_EXTRA(NSView, self)->_invalidRectCount == 0) {
        if (NS_EXTRA(NSView, self)->_invalidRects != NULL) {
            NSZoneFree(NULL, NS_EXTRA(NSView, self)->_invalidRects);
            NS_EXTRA(NSView, self)->_invalidRects = NULL;
            // We killed the last invalidRect - we're clean now
            NS_EXTRA(NSView, self)->_needsDisplay = NO;
        } else if (NSContainsRect(rect, visibleRect)) {
            // We had no invalidRect, which means the full visibleRect was dirty
            // We're now clean
            NS_EXTRA(NSView, self)->_needsDisplay = NO;
        }
    }
}

- (BOOL) _hasOnlyPartialInvalidRects {
    return NS_EXTRA(NSView, self)->_needsDisplay &&
           NS_EXTRA(NSView, self)->_invalidRectCount > 0;
}

- (void) _clipInvalidRectsToRect: (NSRect) clipRect {
    int count = NS_EXTRA(NSView, self)->_invalidRectCount;
    NSRect *rects = NS_EXTRA(NSView, self)->_invalidRects;
    int out = 0;

    for (int i = 0; i < count; i++) {
        NSRect r = NSIntersectionRect(rects[i], clipRect);
        if (!NSIsEmptyRect(r))
            rects[out++] = r;
    }
    NS_EXTRA(NSView, self)->_invalidRectCount = out;
    if (out == 0) {
        if (rects != NULL) {
            NSZoneFree(NULL, rects);
            NS_EXTRA(NSView, self)->_invalidRects = NULL;
        }
        NS_EXTRA(NSView, self)->_needsDisplay = NO;
    }
}

static void clearRectsBeingRedrawn(NSView *self) {
    if (NS_EXTRA(NSView, self)->_rectsBeingRedrawn) {
        NSZoneFree(NULL, NS_EXTRA(NSView, self)->_rectsBeingRedrawn);
        NS_EXTRA(NSView, self)->_rectsBeingRedrawn = NULL;
        NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount = 0;
    }
}

static void clearInvalidRects(NSView *self) {
    if (NS_EXTRA(NSView, self)->_invalidRects != NULL)
        NSZoneFree(NULL, NS_EXTRA(NSView, self)->_invalidRects);
    NS_EXTRA(NSView, self)->_invalidRects = NULL;
    NS_EXTRA(NSView, self)->_invalidRectCount = 0;
    clearRectsBeingRedrawn(self);
}

static void clearNeedsDisplay(NSView *self) {
    if ([NSGraphicsContext inQuartzDebugMode]) {
        return;
    }
    clearInvalidRects(self);
    NS_EXTRA(NSView, self)->_needsDisplay = NO;
}

- (CADisplayLink *)displayLinkWithTarget:(id)target selector:(SEL)selector {
    _NSDisplayLinkTarget *proxy = [[_NSDisplayLinkTarget alloc]
        initWithOwner:self target:target selector:selector];
    CADisplayLink *link = [proxy displayLink];
    [proxy release];
    return link;
}

// The view whose drawing covers what is behind `view`: the nearest opaque view at or above it - or the nearest one
// with a layer of its own, whose contents the compositor blends over what is behind it (a layer-backed view does not
// make its ancestors draw again, as in AppKit).
static NSView *displayRootView(NSView *view) {
    NSView *root = view;
    for (NSView *v = view; v != nil; v = [v superview]) {
        root = v;
        static int opaqueOnly = -1;
        if (opaqueOnly < 0) opaqueOnly = getenv("LB_DISPLAY_ROOT_OPAQUE_ONLY") != NULL;
        if (!opaqueOnly && [v layer] != nil)
            return v;
        // A view that draws nothing itself covers nothing, whatever it says. (Logic's frame around a plug-in's view says it is opaque: the
        // labels and values in it were drawn over what they showed before.)
        if ([v isOpaque] && class_getMethodImplementation(object_getClass(v), @selector(drawRect:)) != class_getMethodImplementation([NSView class], @selector(drawRect:)))
            return v;
    }
    return root;
}

- (void) setNeedsDisplay: (BOOL) flag {
    if (flag)
        LBTraceMark(self, "all", _bounds);
    if (flag && LBHoldsBack(self))
        return;
    NS_EXTRA(NSView, self)->_needsDisplay = flag;
    if (flag)
        LBMarkDrawnStale(self, _bounds);

    // We removed them for YES to indicate entire view, and NO for obvious
    // reasons
    clearInvalidRects(self);

    if (NS_EXTRA(NSView, self)->_needsDisplay) {
        // What is behind a view that does not fill its bounds is part of what has to be redrawn, as for
        // -setNeedsDisplayInRect:. Without it an opaque ancestor that already has a smaller area
        // invalid clips the redraw to that area, and the new content is drawn over the old.
        NSView *target = displayRootView(self);
        if (target != self)
            [target setNeedsDisplayInRect: [self convertRect: [self visibleRect] toView: target]];
        [[self window] setViewsNeedDisplay: YES];
    }
}

- (void) setNeedsDisplayInRect: (NSRect) rect {
    LBTraceMark(self, "mark", rect);
    if (LBLiveViews != nil && (LBTellsMuch(self) || NSContainsRect(rect, [self visibleRect])) && LBHoldsBack(self))
        return;
    LBMarkDrawnStale(self, rect);
    // We only add rects if its not the entire view
    if (!NS_EXTRA(NSView, self)->_needsDisplay || NS_EXTRA(NSView, self)->_invalidRects != NULL) {
        NSRect visibleRect = [self visibleRect];
        rect = NSIntersectionRect(visibleRect, rect);
        if (NSContainsRect(rect, visibleRect)) {
            clearInvalidRects(self); // Everything is dirty
        } else {
            // All of our clipping done by the context is rounded - so we need
            // to do the same here else we might get some artifact on clipping
            // borders
            rect = [self convertRect: rect toView: nil];
            rect = NSIntegralRect(rect);
            rect = [self convertRect: rect fromView: nil];
            NS_EXTRA(NSView, self)->_invalidRectCount++;
            NS_EXTRA(NSView, self)->_invalidRects = NSZoneRealloc(NULL, NS_EXTRA(NSView, self)->_invalidRects,
                                          sizeof(NSRect) * NS_EXTRA(NSView, self)->_invalidRectCount);
            NS_EXTRA(NSView, self)->_invalidRects[NS_EXTRA(NSView, self)->_invalidRectCount - 1] = rect;
        }
        clearRectsBeingRedrawn(self);

        // We also needs to be sure all of our superviews will properly redraw
        // this area, even if they are smart about what to redraw (using
        // needsDisplayInRect:)
        NSView *target = displayRootView(self);
        if (target != self) {
            NSRect dirtyRect = [self convertRect: rect toView: target];
            [target setNeedsDisplayInRect: dirtyRect];
        }
    }

    NS_EXTRA(NSView, self)->_needsDisplay = YES;
    [[self window] setViewsNeedDisplay: YES];
}

// The ring is drawn by the superview, around the mask, so the area to redraw is the rectangle in the superview
// widened by the reach of the ring.
- (void) setKeyboardFocusRingNeedsDisplayInRect: (NSRect) rect {
    NSView *superview = [self superview];

    if (superview == nil)
        return;
    [superview setNeedsDisplayInRect: NSInsetRect([self convertRect: rect toView: superview], -4, -4)];
}

- (NSBezierPath *) _focusRingShape {
    return nil;
}

// A change of the keyboard focus to or from this view (or its field editor): redraw its ring, which is gone from
// the mask bounds once the view has lost the focus.
- (void) _focusRingStateChanged {
    NSRect mask = [self focusRingMaskBounds];

    [self setKeyboardFocusRingNeedsDisplayInRect: NSIsEmptyRect(mask) ? [self bounds] : mask];
}

+ (NSView *) _focusRingViewForResponder: (NSResponder *) responder {
    return focusRingViewForResponder(responder);
}

// No mask by default; subclasses that draw one also report its bounds.
- (NSRect) focusRingMaskBounds {
    return NSZeroRect;
}

- (void) drawFocusRingMask {
}

- (void) translateRectsNeedingDisplayInRect: (NSRect) rect by: (NSSize) delta {
    NSUnimplementedMethod();
}

static NSView *viewBeingPrinted = nil;

- (BOOL) canDraw {
    return (viewBeingPrinted != nil &&
            [self isDescendantOf: viewBeingPrinted]) ||
           (_window != nil && ![self isHiddenOrHasHiddenAncestor]);
}

// Cocotron always draws views serially on the main thread, so this is only a
// hint that is stored (and archived) for callers that read it back.
- (BOOL) canDrawConcurrently {
    return NS_EXTRA(NSView, self)->_canDrawConcurrently;
}

// The display methods walk a snapshot of the subviews, since drawing may add or remove views. The
// snapshot is kept on the stack for the usual small counts instead of copying the array for every
// view displayed; the views in it are retained until the walk ends.
enum { kSubviewSnapshotInline = 16 };
typedef struct {
    NSView **views;
    NSUInteger count;
    NSView *inlineViews[kSubviewSnapshotInline];
} SubviewSnapshot;

static void takeSubviewSnapshot(NSView *self, SubviewSnapshot *snapshot) {
    NSUInteger count = [self->_subviews count];
    snapshot->count = count;
    snapshot->views = count <= kSubviewSnapshotInline ? snapshot->inlineViews : malloc(count * sizeof(NSView *));
    if (count != 0)
        [self->_subviews getObjects: snapshot->views range: NSMakeRange(0, count)];
    for (NSUInteger i = 0; i < count; ++i)
        [snapshot->views[i] retain];
}

static void releaseSubviewSnapshot(SubviewSnapshot *snapshot) {
    for (NSUInteger i = 0; i < snapshot->count; ++i)
        [snapshot->views[i] release];
    if (snapshot->views != snapshot->inlineViews)
        free(snapshot->views);
}


// Sends -viewWillDraw to the views of the subtree that need display themselves, and passes through the ones that
// do not on the way to a descendant that does.
// QUIRK: a view that needs no display is not sent -viewWillDraw because a descendant does. Not documented.
// Evidence: black-box observation on macOS 26.1 (tier 2): a top view whose -viewWillDraw changes the frame of its
// subview is sent it once at the first display and the call counts stop growing, while the subview is laid out
// and drawn once more. The same program shows the top view sent it once also when the window grows, which this
// does not reproduce (the grown view needs display here, whatever macOS keys that on is not known).
// Test: tests/appkit-display-cycle-settles.m
- (void) _viewWillDrawDirty {
    if ([self needsDisplay]) {
        [self viewWillDraw];
        return;
    }
    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    for (NSUInteger index = 0; index < snapshot.count; ++index)
        if (snapshot.views[index]->_superview == self)
            [snapshot.views[index] _viewWillDrawDirty];
    releaseSubviewSnapshot(&snapshot);
}

- (void) viewWillDraw {
    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    for (NSUInteger index = 0; index < snapshot.count; ++index)
        if (snapshot.views[index]->_superview == self)
            [snapshot.views[index] _viewWillDrawDirty];
    releaseSubviewSnapshot(&snapshot);
}

- (void) setCanDrawConcurrently: (BOOL) canDraw {
    NS_EXTRA(NSView, self)->_canDrawConcurrently = canDraw;
}

- (void) _lockFocusInContext: (NSGraphicsContext *) context {
    NSGraphicsContext *windowContext = [_window graphicsContext];

    if (context == nil) {
        if (viewBeingPrinted != nil) {
            context = [[NSPrintOperation currentOperation] context];
        } else if (_layer != nil) {
            CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
            // LogicBridge: the bitmap has the window's backing scale factor in pixels per point; the scale sits in
            // the context's device transform, because the CTM is set outright below (see NSViewScaledLayerContext).
            CGFloat backingScale = _window != nil ? [_window backingScaleFactor] : 1;
            if (!(backingScale > 0))
                backingScale = 1;
            CGFloat width = _frame.size.width;
            CGFloat height = _frame.size.height;
            BOOL withoutBacking = LBFocusWithoutBackingForView(self);
            if (withoutBacking) {
                width = height = 1;
                backingScale = 1;
            }
            if (backingScale != 1) {
                width = ceil(width * backingScale - 0.001);
                height = ceil(height * backingScale - 0.001);
            }
            // A very large view (an arrange area tens of thousands of points wide) gets a bitmap only around what is
            // visible; macOS tiles such layers. A bitmap of the whole view could not be allocated (no context, nothing
            // drawn). The layer shows the bitmap in that part of its bounds (-[CALayer _lbSetContentsFrame:]).
            NSRect partial = NSZeroRect;
            if (!withoutBacking && (width > LBMaxBackingSide || height > LBMaxBackingSide || width * height > LBMaxBackingPixels)) {
                NSRect visible = [self visibleRect];
                if (NSIsEmptyRect(visible))
                    visible = NSMakeRect(_bounds.origin.x, _bounds.origin.y, MIN(_bounds.size.width, 1024), MIN(_bounds.size.height, 1024));
                partial = LBPartialAround(visible, _bounds);
                // The part the bitmap already covers stays while it still holds what is visible (and the view kept its
                // size): drawing does not move it, only scrolling past its margin does (-_lbVisibleRectChanged).
                NSValue *current = LBPartialOf(self);
                // (Also when it is somewhat larger or smaller than a new one would be: the visible part grows and shrinks with every
                // step of a divider.) One that does not cover it any more is replaced by one with the same picture in it.
                if (current != nil && (LBLiveViews != nil || fabs([current rectValue].origin.y - floor([current rectValue].origin.y)) < 0.001) &&
                    NSContainsRect([current rectValue], NSIntersectionRect(visible, _bounds)) &&
                    NSContainsRect(NSInsetRect(_bounds, LBLiveViews != nil ? -512 : -4, LBLiveViews != nil ? -512 : -4), [current rectValue]) &&
                    [current rectValue].size.width * [current rectValue].size.height <= 3 * partial.size.width * partial.size.height)
                    partial = [current rectValue];
                else if (current != nil && !NSEqualRects([current rectValue], partial) && LBSameShown(self))
                    LBMakeRoom(self, [current rectValue], partial);
                width = ceil(partial.size.width * backingScale - 0.001);
                height = ceil(partial.size.height * backingScale - 0.001);
            }
            NSValue *keptPartial = LBPartialOf(self);
            if (!withoutBacking && LBIsLive(self)) { // resized right now: the bitmap has room beyond the bounds (LBKeepResized)
                CGFloat scale = _window != nil ? [_window backingScaleFactor] : 1;
                partial = [keptPartial rectValue];
                width = ceil(partial.size.width * scale - 0.001);
                height = ceil(partial.size.height * scale - 0.001);
            }
            CGContextRef kept = withoutBacking ? NULL : (CGContextRef) objc_getAssociatedObject(self, &LBBackingContextKey);
            if (kept != NULL && (CGBitmapContextGetWidth(kept) != (size_t) width || CGBitmapContextGetHeight(kept) != (size_t) height))
                kept = NULL;
            CGContextRef again = NULL; // R553: the memory of the bitmap so far, for one of the same size
            if (kept != NULL && !NSEqualRects(keptPartial != nil ? [keptPartial rectValue] : NSZeroRect, partial)) {
                const LBDrawnState *state = LBDrawnStateOf(self);
                if (keptPartial != nil && !NSIsEmptyRect(partial) && state != NULL && state->scale == backingScale && object_getClass((id) kept) == [NSViewScaledLayerContext class] &&
                    [_layer isMemberOfClass: [NSViewBackingLayer class]] && [_layer respondsToSelector: @selector(_lbContentsDidChange)] && [[self window] isVisible])
                    again = kept;
                kept = NULL;
            }
            if (!withoutBacking) {
                if (LBPerfEnabled() && !NSIsEmptyRect(partial) && kept == NULL)
                    fprintf(stderr, "LB_PERF partial backing NEW %s %.0fx%.0f px (had %s)\n", class_getName([self class]), width, height,
                            keptPartial != nil ? [NSStringFromRect([keptPartial rectValue]) UTF8String] : "none");
                LBSetPartial(self, NSIsEmptyRect(partial) ? nil : [NSValue valueWithRect: partial]);
                CGRect layerPart = NSIsEmptyRect(partial) ? CGRectNull : LBContentsPlace(self, partial);
                // (The view draws right now: the layer must not ask for another display because of the new part.)
                if ([_layer isMemberOfClass: [NSViewBackingLayer class]])
                    [(id) _layer _lbMoveRetainedFrame: layerPart];
                else if ([_layer respondsToSelector: @selector(_lbSetContentsFrame:)])
                    [(id) _layer _lbSetContentsFrame: layerPart];
                // A new part of a large view was not drawn before: all of it is drawn once.
                if (kept == NULL && !NSIsEmptyRect(partial))
                    [self performSelector: @selector(_lbRedisplayPartial) withObject: nil afterDelay: 0];
            }
            if (again != NULL && !LBBlankAgain(again))
                again = NULL;
            if (again != NULL)
                [_layer performSelector: @selector(_lbContentsDidChange)];
            CGContextRef graphicsPort = kept != NULL ? CGContextRetain(kept) : again != NULL ? CGContextRetain(again) : backingScale != 1 ?
                    NSViewCreateScaledLayerContext((size_t) width, (size_t) height, backingScale) : CGBitmapContextCreate(
                    NULL, width, height, 8, 0, colorSpace,
                    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
            if (!withoutBacking && [_layer contentsScale] != backingScale)
                [_layer setContentsScale: backingScale];
            if (kept == NULL && !withoutBacking && graphicsPort != NULL) {
                objc_setAssociatedObject(self, &LBBackingContextKey, (id) graphicsPort, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(self, &LBDrawnStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                LBClearBacking = self;
            }
            // The layer keeps what the view drew before: drawing (a redisplay
            // of a dirty rect, or a lockFocus of the view) only changes the
            // part it draws, as in a window's backing store. The kept bitmap holds it already.
            id previous = (kept != NULL || again != NULL || withoutBacking) ? nil : [_layer contents];
            if (graphicsPort != NULL && previous != nil &&
                CFGetTypeID((CFTypeRef) previous) == CGImageGetTypeID()) {
                CGImageRef image = (CGImageRef) previous;
                size_t pixelsWide = CGBitmapContextGetWidth(graphicsPort);
                size_t pixelsHigh = CGBitmapContextGetHeight(graphicsPort);
                if (CGImageGetWidth(image) == pixelsWide &&
                    CGImageGetHeight(image) == pixelsHigh && ((LBClearBacking = nil), YES))
                    CGContextDrawImage(graphicsPort,
                                       CGRectMake(0, 0, pixelsWide, pixelsHigh),
                                       image);
            }
            context = [NSGraphicsContext
                    graphicsContextWithGraphicsPort: graphicsPort
                                            flipped: NO];
            CGColorSpaceRelease(colorSpace);
            CGContextRelease(graphicsPort); // we'll re-fetch it below
        } else {
            context = windowContext;
        }
    }
    CGContextRef graphicsPort = [context graphicsPort];

    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext: context];

    [[context focusStack] addObject: self];

    CGContextSaveGState(graphicsPort);
    CGContextResetClip(graphicsPort);

    if (context == windowContext) {
        CGContextSetCTM(graphicsPort, [self transformToWindow]);
        CGContextClipToRect(graphicsPort, [self visibleRect]);
        // LogicBridge: the window's backing changes here; the platform window presents only what changed.
        // (A display draws one part of the view: only that. A focus of the application's may draw all it sees.)
        if ([_window respondsToSelector: @selector(dirtyRect:)])
            [(id) _window dirtyRect: [self convertRect: LBDisplayedView == self ? LBDisplayedRect : [self visibleRect] toView: nil]];
    } else {
        CGAffineTransform transform = CGAffineTransformIdentity;
        if (viewBeingPrinted != nil) {
            transform = CGAffineTransformConcat(
                    [self transformToWindow],
                    [viewBeingPrinted transformFromWindow]);
        }
        NSView *targetView = viewBeingPrinted == nil ? self : viewBeingPrinted;
        transform = CGAffineTransformConcat(transform,
                                            [targetView transformToLayer]);
        NSValue *partial = viewBeingPrinted == nil ? LBPartialOf(self) : nil;
        if (partial != nil) {
            CGRect layerPart = CGRectApplyAffineTransform(NSRectToCGRect([partial rectValue]), [self transformToLayer]);
            transform = CGAffineTransformConcat(transform, CGAffineTransformMakeTranslation(-layerPart.origin.x, -layerPart.origin.y));
        }
        // LogicBridge, R576: a bitmap of a fraction of a pixel more than its view has that fraction at the end of the view's coordinates. In a flipped
        // view that is the last row. (It was the first one in any view: the layer shows the bitmap from the upper edge of a flipped view, so all that
        // was drawn there lay up to a pixel too low, and lines at whole points between two rows. The knob of the master volume.)
        static int fromBelow = -1;
        if (fromBelow < 0)
            fromBelow = getenv("LB_NO_TOP_ROW") != NULL;
        if (!fromBelow && viewBeingPrinted == nil && [self isFlipped] && object_getClass((id) graphicsPort) == [NSViewScaledLayerContext class]) {
            CGFloat points = partial != nil ? [partial rectValue].size.height : _bounds.size.height, scale = CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort).a;
            CGFloat more = CGBitmapContextGetHeight(graphicsPort) / fabs(scale) - points;
            if (scale != 0 && more > 0 && more * fabs(scale) < 1)
                transform = CGAffineTransformConcat(transform, CGAffineTransformMakeTranslation(0, more));
        }
        CGContextSetCTM(graphicsPort, transform);
    }

    [self setUpGState];
}

- (void) lockFocus {
    [self _lockFocusInContext: nil];
}

- (void) _lbRedisplayPartial {
    NSValue *partial = LBPartialOf(self);
    if (partial != nil)
        [self setNeedsDisplayInRect: [partial rectValue]];
}

// After scrolling: a large view whose bitmap does not cover what is now visible gets the bitmap moved along. The
// pixels that stay in it are moved within it (no new bitmap, nothing drawn twice, no blank frame while the view draws
// again), and only the part that comes into it is drawn - in this display pass, before the frame is composited.
- (void) _lbVisibleRectChanged {
    // The large views inside a scrolled document view (Logic's arrange area is a subview of the section view the
    // clip view scrolls) have their bitmaps moved too.
    static int noRecurse = -1;
    if (noRecurse < 0) noRecurse = getenv("LB_VISIBLE_NO_RECURSE") != NULL;
    if (!noRecurse)
        for (NSView *subview in _subviews)
            if (!subview.hidden)
                [subview _lbVisibleRectChanged];
    NSValue *partialValue = LBPartialOf(self);
    if (partialValue == nil) {
        // Only the visible part of a view is ever drawn: a view that was partly or wholly out of sight and is moved into it
        // still has to draw what comes into view.
        if (_layer != nil && _window != nil && LBViewOverridesDrawRect(self) && ![self wantsUpdateLayer]) {
            const LBDrawnState *state = LBDrawnStateOf(self);
            if (state == NULL || !NSIsEmptyRect(state->marked) || !NSContainsRect(state->drawn, _bounds)) {
                NSRect shown = NSIntersectionRect([self visibleRect], _bounds);
                if (!NSIsEmptyRect(shown) && !LBStillDrawn(self, shown, NO))
                    [self setNeedsDisplayInRect: shown];
            }
        }
        return;
    }
    NSRect old = [partialValue rectValue];
    NSRect visible = NSIntersectionRect([self visibleRect], _bounds);
    if (NSIsEmptyRect(visible) || NSContainsRect(old, visible)) {
        if (!NSIsEmptyRect(visible) && LBIsLive(self) && !LBStillDrawn(self, visible, NO))
            [self setNeedsDisplayInRect: LBNotYetDrawn(self, visible)];
        return;
    }
    NSRect moved = LBPartialAround(visible, _bounds);
    // (R560: a part that went along with the upper edge of its view begins between two pixels; the next one, too, then)
    if (fabs(old.origin.y - floor(old.origin.y)) > 0.001)
        moved.origin.y = old.origin.y + floor((moved.origin.y - old.origin.y) / 4) * 4;
    CGContextRef kept = (CGContextRef) objc_getAssociatedObject(self, &LBBackingContextKey);
    CGFloat scale = _window != nil ? [_window backingScaleFactor] : 1;
    if (!(scale > 0))
        scale = 1;
    uint8_t *bytes = kept != NULL ? CGBitmapContextGetData(kept) : NULL;
    if (bytes != NULL && !NSEqualSizes(moved.size, old.size) && LBSameShown(self) && LBMakeRoom(self, old, moved)) {
        if (!LBStillDrawn(self, visible, NO))
            [self setNeedsDisplayInRect: LBNotYetDrawn(self, visible)];
        return;
    }
    if (bytes == NULL || !NSEqualSizes(moved.size, old.size)) {
        if (LBPerfEnabled())
            fprintf(stderr, "LB_PERF partial backing cannot move %s (%s -> %s)\n", class_getName([self class]),
                    [NSStringFromSize(old.size) UTF8String], [NSStringFromSize(moved.size) UTF8String]);
        [self setNeedsDisplayInRect: visible];
        return;
    }
    CFAbsoluteTime perfMove = LBPerfEnabled() ? CFAbsoluteTimeGetCurrent() : 0;
    size_t width = CGBitmapContextGetWidth(kept), height = CGBitmapContextGetHeight(kept), rowBytes = CGBitmapContextGetBytesPerRow(kept);
    CGRect oldLayer = CGRectApplyAffineTransform(NSRectToCGRect(old), [self transformToLayer]);
    CGRect newLayer = CGRectApplyAffineTransform(NSRectToCGRect(moved), [self transformToLayer]);
    // Row 0 of the bitmap is the top of its part of the layer (y up): a point keeps its pixel when it moves by
    // (old.x - new.x, new.maxY - old.maxY) pixels.
    long dx = lround((CGRectGetMinX(oldLayer) - CGRectGetMinX(newLayer)) * scale);
    long dy = lround((CGRectGetMaxY(newLayer) - CGRectGetMaxY(oldLayer)) * scale);
    LBPlainLost((id) kept, YES);
    if (labs(dx) >= (long) width || labs(dy) >= (long) height) {
        memset(bytes, 0, rowBytes * height);
    } else {
        long rows = (long) height - labs(dy), cols = (long) width - labs(dx);
        // Rows are copied in the order that does not overwrite rows still to be read.
        for (long i = 0; i < rows; i++) {
            long r = dy > 0 ? rows - 1 - i : i;
            long from = dy > 0 ? r : r - dy, to = dy > 0 ? r + dy : r;
            uint8_t *src = bytes + (size_t) from * rowBytes, *dst = bytes + (size_t) to * rowBytes;
            if (dx >= 0) {
                memmove(dst + dx * 4, src, (size_t) cols * 4);
                memset(dst, 0, (size_t) dx * 4);
            } else {
                memmove(dst, src - dx * 4, (size_t) cols * 4);
                memset(dst + cols * 4, 0, (size_t) (-dx) * 4);
            }
        }
        if (dy > 0)
            memset(bytes, 0, (size_t) dy * rowBytes);
        else if (dy < 0)
            memset(bytes + (size_t) (height + dy) * rowBytes, 0, (size_t) (-dy) * rowBytes);
    }
    if (perfMove != 0)
        fprintf(stderr, "LB_PERF partial backing moved %s by %ld,%ld px in %.1fms\n", class_getName([self class]), dx, dy,
                (CFAbsoluteTimeGetCurrent() - perfMove) * 1000.0);
    LBSetPartial(self, [NSValue valueWithRect: moved]);
    // What came into the bitmap is blank, also where it is not visible yet.
    LBDrawnState *drawnState = LBDrawnStateOf(self);
    if (drawnState != NULL)
        drawnState->drawn = NSIntersectionRect(drawnState->drawn, NSIntersectionRect(old, moved));
    if ([_layer isMemberOfClass: [NSViewBackingLayer class]] &&
        [_layer respondsToSelector: @selector(_lbSetContentsFrame:)] &&
        [_layer respondsToSelector: @selector(_lbContentsDidChange)])
        [(id) _layer _lbMoveRetainedFrame: LBContentsPlace(self, moved)];
    else if ([_layer respondsToSelector: @selector(_lbSetContentsFrame:)])
        [(id) _layer _lbSetContentsFrame: LBContentsPlace(self, moved)];
    if ([_layer respondsToSelector: @selector(_lbContentsDidChange)])
        [_layer performSelector: @selector(_lbContentsDidChange)];
    // What comes into the bitmap: the parts of the new part that the old one did not have.
    NSRect inter = NSIntersectionRect(moved, old);
    if (NSIsEmptyRect(inter)) {
        [self setNeedsDisplayInRect: moved];
        return;
    }
    if (NSMinX(moved) < NSMinX(inter))
        [self setNeedsDisplayInRect: NSMakeRect(NSMinX(moved), NSMinY(moved), NSMinX(inter) - NSMinX(moved), NSHeight(moved))];
    if (NSMaxX(moved) > NSMaxX(inter))
        [self setNeedsDisplayInRect: NSMakeRect(NSMaxX(inter), NSMinY(moved), NSMaxX(moved) - NSMaxX(inter), NSHeight(moved))];
    if (NSMinY(moved) < NSMinY(inter))
        [self setNeedsDisplayInRect: NSMakeRect(NSMinX(moved), NSMinY(moved), NSWidth(moved), NSMinY(inter) - NSMinY(moved))];
    if (NSMaxY(moved) > NSMaxY(inter))
        [self setNeedsDisplayInRect: NSMakeRect(NSMinX(moved), NSMaxY(inter), NSWidth(moved), NSMaxY(moved) - NSMaxY(inter))];
}

- (BOOL) lockFocusIfCanDraw {
    if ([self canDraw]) {
        [self lockFocus];
        return YES;
    }
    return NO;
}

- (BOOL) lockFocusIfCanDrawInContext: (NSGraphicsContext *) context {
    if (context != nil) {
        [self _lockFocusInContext: context];
        return YES;
    }
    return NO;
}

// Whether the bitmap the view drew becomes the contents of its layer. It does for the backing layer AppKit made itself
// (the layer-backed view of the documentation). The contents of any other layer are the client's: the layer of a
// layer-hosting view (-setLayer:), a layer made by an overridden -makeBackingLayer, and the layer of a view whose
// -wantsUpdateLayer is YES, which sets them in -updateLayer. A view displayed again leaves them as they are, so a layer
// that draws itself (-drawInContext:, -display) or that the client filled keeps what it has.
// QUIRK: AppKit does not make the bitmap the contents of a layer from an overridden -makeBackingLayer either, which is
// not documented. Evidence: black-box probe on macOS 10.14.4 and 26.7.3 (tier 2), the same on both.
// Test: tests/appkit-layer-contents-ownership.m (the custom backing layer case)
- (BOOL) _viewDrawingBecomesLayerContents {
    return _layer != nil && [_layer isKindOfClass: [NSViewBackingLayer class]] && ![self wantsUpdateLayer];
}

- (void) unlockFocus {
    NSGraphicsContext *graphicsContext = [NSGraphicsContext currentContext];
    CGContextRef context = [graphicsContext graphicsPort];

    @try {
        if (viewBeingPrinted == nil && !LBFocusWithoutBackingForView(self) &&
            LBUnsuccessfulDrawView != self && [self _viewDrawingBecomesLayerContents]) {
            // LogicBridge: the bitmap kept with the view is the layer's contents itself (its surface is an image); a
            // copy of the whole bitmap per display pass is not made any more. LB_COPY_LAYER_CONTENTS=1 brings the
            // copies back (for comparing).
            static int copies = -1;
            if (copies < 0)
                copies = getenv("LB_COPY_LAYER_CONTENTS") != NULL;
            id surface = nil;
            if (!copies && (id) context == objc_getAssociatedObject(self, &LBBackingContextKey) &&
                [(id) context respondsToSelector: @selector(surface)])
                surface = [(id) context surface];
            if (surface != nil && LBIsEmptyBitmap(context)) {
                if ([_layer contents] != nil)
                    [_layer setContents: nil];
            } else if (surface != nil) {
                if ([_layer contents] != surface)
                    [_layer setContents: surface];
                else if (LBDrawnRectView == self && [_layer respondsToSelector: @selector(_lbContentsDidChangeInRect:)])
                    ((void (*)(id, SEL, CGRect)) objc_msgSend)(_layer, @selector(_lbContentsDidChangeInRect:), NSRectToCGRect(LBDrawnRect));
                else if ([_layer respondsToSelector: @selector(_lbContentsDidChange)])
                    [_layer performSelector: @selector(_lbContentsDidChange)];
                else if ([_layer respondsToSelector: @selector(_startContextTimer)])
                    [_layer performSelector: @selector(_startContextTimer)];
            } else if (context != NULL) {
                // CGBitmapContextCreateImage(NULL) is NULL on macOS (an invalid-context message, no crash); Onyx2D
                // dereferences it, so a missing context is not passed on.
                CGImageRef image = CGBitmapContextCreateImage(context);
                @try {
                    [_layer setContents:(id)image];
                } @finally {
                    CGImageRelease(image);
                }
            }
        }

    } @finally {
        if (context == NULL) {
            static int reported;
            if (!reported++)
                fprintf(stderr, "LB_VIEW unlockFocus of %s without a current graphics context (drawing changed it)\n", class_getName([self class]));
        } else
            CGContextRestoreGState(context);

        [[graphicsContext focusStack] removeLastObject];
        [NSGraphicsContext restoreGraphicsState];
    }
}

- (BOOL) needsToDrawRect: (NSRect) rect {
    BOOL needsToDrawRect = NO;

    if (NSIntersectsRect(rect, NS_EXTRA(NSView, self)->_visibleRect)) {
        const NSRect *rects;
        NSInteger count;
        [self getRectsBeingDrawn: &rects count: &count];
        if (count) {
            for (int i = 0; i < count && needsToDrawRect == NO; i++) {
                needsToDrawRect = NSIntersectsRect(rect, rects[i]);
            }
        }
    }
    return needsToDrawRect;
}

- (void) getRectsBeingDrawn: (const NSRect **) rects
                      count: (NSInteger *) count
{
    // This method returns all the rects being drawn concerning the view
    // That's all of the dirty rects from the view, but also all the ones
    // from the superview that might have caused the redraw.
    // Since invalidating a rect also invalidates the display root view,
    // check it rather than only opaque ancestors.
    *rects = NS_EXTRA(NSView, self)->_rectsBeingRedrawn;
    *count = NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount;

    if (NS_EXTRA(NSView, self)->_rectsBeingRedrawn == NULL) {
        NSView *opaqueAncestor = displayRootView(self);
        if (opaqueAncestor != self) {
            // Ask our display root what to draw.
            const NSRect *ancestorRects = NULL;
            NSInteger ancestorRectsCount = 0;
            [opaqueAncestor getRectsBeingDrawn: &ancestorRects
                                         count: &ancestorRectsCount];
            NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount = ancestorRects ? ancestorRectsCount : 0;
            if (NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount) {
                NS_EXTRA(NSView, self)->_rectsBeingRedrawn = NSZoneCalloc(NULL, NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount,
                                                  sizeof(NSRect));
                int rectsCount = 0;
                for (int i = 0; i < NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount; ++i) {
                    NSRect r = [opaqueAncestor convertRect: ancestorRects[i]
                                                    toView: self];
                    // No need for the rects that are outside of the visibleRect
                    if (NSIntersectsRect(r, NS_EXTRA(NSView, self)->_visibleRect)) {
                        NS_EXTRA(NSView, self)->_rectsBeingRedrawn[rectsCount++] = r;
                    }
                }
                *rects = NS_EXTRA(NSView, self)->_rectsBeingRedrawn;
                NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount = rectsCount;
                *count = rectsCount;
            }
        } else {
            // We're opaque or the root - concatenate our invalid rect with the one from the
            // ancestor display root view.
            NSView *view = [self superview];
            if (view) {
                NSView *opaqueAncestor = displayRootView(view);
                const NSRect *ancestorRects = NULL;
                NSInteger ancestorRectsCount = 0;
                [opaqueAncestor getRectsBeingDrawn: &ancestorRects
                                             count: &ancestorRectsCount];
                if (ancestorRects == NULL)
                    ancestorRectsCount = 0;
                if (ancestorRectsCount || NS_EXTRA(NSView, self)->_invalidRectCount) {
                    NS_EXTRA(NSView, self)->_rectsBeingRedrawn = NSZoneCalloc(
                            NULL, NS_EXTRA(NSView, self)->_invalidRectCount + ancestorRectsCount,
                            sizeof(NSRect));
                    NSInteger rectsCount = 0;
                    for (int i = 0; i < ancestorRectsCount; ++i) {
                        NSRect r = [opaqueAncestor convertRect: ancestorRects[i]
                                                        toView: self];
                        // No need for the rects that are outside of the
                        // visibleRect
                        if (NSIntersectsRect(r, NS_EXTRA(NSView, self)->_visibleRect)) {
                            NS_EXTRA(NSView, self)->_rectsBeingRedrawn[rectsCount++] = r;
                        }
                    }
                    for (int i = 0; i < NS_EXTRA(NSView, self)->_invalidRectCount; ++i) {
                        NS_EXTRA(NSView, self)->_rectsBeingRedrawn[rectsCount++] = NS_EXTRA(NSView, self)->_invalidRects[i];
                    }
                    NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount = rectsCount;
                    *rects = NS_EXTRA(NSView, self)->_rectsBeingRedrawn;
                    *count = NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount;
                }
            }
        }
    }
    // We had no info and no opaque ancestor gave us any useful rect - just use
    // our invalid rects
    if (*rects == NULL) {
        if (NS_EXTRA(NSView, self)->_invalidRects == NULL) {
            if (NS_EXTRA(NSView, self)->_needsDisplay) {
                *rects = &NS_EXTRA(NSView, self)->_visibleRect;
                *count = 1;
            }
        } else {
            *rects = NS_EXTRA(NSView, self)->_invalidRects;
            *count = NS_EXTRA(NSView, self)->_invalidRectCount;
        }
    }
}

- (void) getRectsExposedDuringLiveResize: (NSRect) rects
                                   count: (NSInteger *) count
{
    NSUnimplementedMethod();
}

- (BOOL) shouldDrawColor {
    // Documented default: views draw in colour, printing to a black and white
    // device is the only case that turns it off.
    return YES;
}

- (NSView *) opaqueAncestor {
    if ([self isOpaque])
        return self;

    return [[self superview] opaqueAncestor];
}

- (void) display {
    [self displayRect: [self visibleRect]];
}

// The view a window's display pass is drawing because it is marked, or a subview that it found to be stale.
static __thread NSView *LBIfNeededView;

- (void) _displayIfNeededWithoutViewWillDraw {
    if ([self needsDisplay] && !(LBLiveViews != nil && LBPassesBy(self))) {
        CFAbsoluteTime began = LBLiveViews != nil ? CFAbsoluteTimeGetCurrent() : 0;
        int count = NS_EXTRA(NSView, self)->_invalidRectCount;
        // Many small separate areas (the level meters of all tracks) are drawn one by one, not as their union.
        NSRect stackRects[64], *rects = stackRects;
        if (count > 64 && count <= 4096)
            rects = malloc(sizeof(NSRect) * count);
        if (count > 1 && count <= 4096 && rects != NULL) {
            memcpy(rects, NS_EXTRA(NSView, self)->_invalidRects, sizeof(NSRect) * count);
            BOOL merged;
            do {
                merged = NO;
                for (int i = 0; i < count; i++) {
                    for (int j = i + 1; j < count; j++) {
                        if (NSIntersectsRect(rects[i], rects[j])) {
                            // (R556: while a window's edge is dragged, not a strip on top and one at the side into all that is between them.)
                            if (LBLiveViews != nil) {
                                NSRect both = NSUnionRect(rects[i], rects[j]);
                                if (NSWidth(both) * NSHeight(both) > 2 * (NSWidth(rects[i]) * NSHeight(rects[i]) + NSWidth(rects[j]) * NSHeight(rects[j])))
                                    continue;
                            }
                            rects[i] = NSUnionRect(rects[i], rects[j]);
                            rects[j] = rects[--count];
                            j = i;
                            merged = YES;
                        }
                    }
                }
            } while (merged);
            if (count > 1) {
                NSRect uni = rects[0];
                CGFloat sumArea = rects[0].size.width * rects[0].size.height;
                for (int i = 1; i < count; i++) {
                    uni = NSUnionRect(uni, rects[i]);
                    sumArea += rects[i].size.width * rects[i].size.height;
                }
                CGFloat uniArea = uni.size.width * uni.size.height;
                if (uniArea > sumArea * 1.5) {
                    @try {
                        for (int i = 0; i < count; i++) {
                            LBIfNeededView = self;
                            [self displayRect: rects[i]];
                        }
                    } @finally {
                        LBIfNeededView = nil;
                        if (rects != stackRects) free(rects);
                    }
                    clearNeedsDisplay(self);
                    if (began != 0)
                        LBServed(self, CFAbsoluteTimeGetCurrent() - began);
                    goto display_subviews;
                }
                // Not much between them: drawn as one part, which is then known to be drawn (see LBNoteDrawn).
                rects[0] = uni;
            }
        }
        if (NS_EXTRA(NSView, self)->_invalidRectCount > 1 && count >= 1 && count <= 4096 && rects != NULL && NS_EXTRA(NSView, self)->_invalidRects != NULL) {
            NS_EXTRA(NSView, self)->_invalidRects[0] = rects[0];
            NS_EXTRA(NSView, self)->_invalidRectCount = 1;
            clearRectsBeingRedrawn(self);
        }
        if (rects != stackRects) free(rects);
        LBIfNeededView = self;
        @try {
            [self displayRect: unionOfInvalidRects(self)];
        } @finally {
            LBIfNeededView = nil;
        }
        clearNeedsDisplay(self);
        if (began != 0)
            LBServed(self, CFAbsoluteTimeGetCurrent() - began);
    }

display_subviews:
    ;

    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index) {
            NSView *subView = snapshot.views[index];
            [subView _displayIfNeededWithoutViewWillDraw];
        }
    } @finally {
        releaseSubviewSnapshot(&snapshot);
    }
}

- (void) displayIfNeeded {
    [self _viewWillDrawDirty];
    [self _displayIfNeededWithoutViewWillDraw];
}

- (void) displayIfNeededInRect: (NSRect) rect {

    rect = NSIntersectionRect(unionOfInvalidRects(self), rect);

    if ([self needsDisplay])
        [self displayRect: rect];

    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index) {
            NSView *child = snapshot.views[index];
            NSRect converted = NSIntersectionRect(
                    [self convertRect: rect toView: child], [child bounds]);
            if (!NSIsEmptyRect(converted)) {
                [child displayIfNeededInRect: converted];
            }
        }
    } @finally {
        releaseSubviewSnapshot(&snapshot);
    }
}

- (void) displayIfNeededInRectIgnoringOpacity: (NSRect) rect {

    rect = NSIntersectionRect(unionOfInvalidRects(self), rect);

    if ([self needsDisplay])
        [self displayRectIgnoringOpacity: rect];

    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index) {
            NSView *child = snapshot.views[index];
            NSRect converted = NSIntersectionRect(
                    [self convertRect: rect toView: child], [child bounds]);

            if (!NSIsEmptyRect(converted)) {
                [child displayIfNeededInRectIgnoringOpacity: converted];
            }
        }
    } @finally {
        releaseSubviewSnapshot(&snapshot);
    }
}

- (void) displayIfNeededIgnoringOpacity {

    if ([self needsDisplay])
        [self displayRectIgnoringOpacity: unionOfInvalidRects(self)];

    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index) {
            NSView *child = snapshot.views[index];
            [child displayIfNeededIgnoringOpacity];
        }
    } @finally {
        releaseSubviewSnapshot(&snapshot);
    }
}

- (void) displayRect: (NSRect) rect {
    NSView *target = displayRootView(self);

    if (target != self)
        rect = [self convertRect: rect toView: target];
    [target displayRectIgnoringOpacity: rect];
}

// Round damage in the target bitmap. Never extend the logical drawing
// area beyond its supplied limit.
static NSRect LBLayerDamage(NSRect rect, NSRect bounds, CGAffineTransform device) {
    CGRect pixels = CGRectApplyAffineTransform(NSRectToCGRect(rect), device);
    CGRect whole = CGRectIntegral(pixels);
    if (CGRectEqualToRect(pixels, whole))
        return rect;
    CGRect aligned = CGRectApplyAffineTransform(whole, CGAffineTransformInvert(device));
    return NSIntersectionRect(NSRectFromCGRect(aligned), bounds);
}

// A round trip through the inverse CTM can turn 41 into 41.000000000000007.
// The bitmap clear rounds, but the rasterizer takes the enclosing integer
// viewport. Keep the clip inside the same pixels without changing drawRect:.
static NSRect LBLayerClip(NSRect rect, CGAffineTransform device) {
    CGRect p = CGRectApplyAffineTransform(NSRectToCGRect(rect), device);
    const CGFloat tolerance = 1e-8;
    CGFloat x0 = CGRectGetMinX(p), x1 = CGRectGetMaxX(p);
    CGFloat y0 = CGRectGetMinY(p), y1 = CGRectGetMaxY(p);
    if (x1 - x0 > 2 * tolerance &&
        (ceil(x0) - x0 > 0 && ceil(x0) - x0 < tolerance ||
         x1 - floor(x1) > 0 && x1 - floor(x1) < tolerance))
        rect = NSInsetRect(rect, tolerance / fabs(device.a), 0);
    if (y1 - y0 > 2 * tolerance &&
        (ceil(y0) - y0 > 0 && ceil(y0) - y0 < tolerance ||
         y1 - floor(y1) > 0 && y1 - floor(y1) < tolerance))
        rect = NSInsetRect(rect, 0, tolerance / fabs(device.d));
    return rect;
}

// A full logical redraw of our retained scaled bitmap may cover only a
// fraction of an outer physical pixel. The ordinary clipped clear or opaque
// fill need not replace that pixel. Start that fringe in the same transparent
// state as a newly allocated bitmap, without changing its drawing viewport.
static void resetFullBackingFringe(NSView *view, NSGraphicsContext *context,
                                   CGContextRef backing, NSRect full, NSRect clip) {
    if (![NSThread isMainThread] || viewBeingPrinted != nil || backing == NULL ||
        [NSGraphicsContext currentContext] != context || [context graphicsPort] != backing ||
        [[context focusStack] lastObject] != view ||
        (id) backing != objc_getAssociatedObject(view, &LBBackingContextKey) ||
        object_getClass((id) backing) != [NSViewScaledLayerContext class] ||
        LBPartialOf(view) != nil ||
        [view->_subviews count] != 0 || !NSEqualRects(full, view->_bounds)) return;

    CALayer *layer = view->_layer;
    if ((object_getClass(layer) != [NSViewBackingLayer class] && object_getClass(layer) != [CALayer class]) ||
        [layer delegate] != view || [[layer sublayers] count] != 0 ||
        !CGRectEqualToRect([layer bounds], NSRectToCGRect(full)) ||
        !CGAffineTransformIsIdentity([layer affineTransform]) ||
        ![layer respondsToSelector:@selector(_lbContentsDidChangeInRect:)]) return;

    // Unknown focus setup or dirty-mask implementations may add constraints
    // to drawing. The normal redraw remains available in those cases.
    Class base = [NSView class], actual = object_getClass(view);
    SEL ordinary[] = {@selector(lockFocus), @selector(_lockFocusInContext:), @selector(unlockFocus),
                      @selector(setUpGState), @selector(visibleRect), @selector(getRectsBeingDrawn:count:),
                      @selector(displayRectIgnoringOpacity:), @selector(_viewDrawingBecomesLayerContents)};
    for (size_t i = 0; i < sizeof ordinary / sizeof ordinary[0]; ++i)
        if (class_getMethodImplementation(actual, ordinary[i]) != class_getMethodImplementation(base, ordinary[i])) return;

    O2Surface *surface = [(O2Context *)backing surface];
    if (surface == nil || object_getClass(surface) != [O2Surface class] || [layer contents] != surface) return;
    CGAffineTransform device = CGContextGetUserSpaceToDeviceSpaceTransform(backing);
    CGFloat scale = [layer contentsScale];
    if (!isfinite(device.a) || !isfinite(device.d) || !isfinite(device.tx) || !isfinite(device.ty) ||
        device.b != 0 || device.c != 0 || !(scale > 0) || !isfinite(scale) ||
        fabs(device.a) != scale || fabs(device.d) != scale) return;
    CGRect raw = CGRectApplyAffineTransform(NSRectToCGRect(full), device);
    CGRect actualClip = CGRectApplyAffineTransform(NSRectToCGRect(clip), device);
    if (!CGRectEqualToRect(raw, actualClip)) return;
    CGFloat x0 = CGRectGetMinX(raw), x1 = CGRectGetMaxX(raw);
    CGFloat y0 = CGRectGetMinY(raw), y1 = CGRectGetMaxY(raw);
    if (!isfinite(x0) || !isfinite(x1) || !isfinite(y0) || !isfinite(y1) || !(x0 < x1 && y0 < y1)) return;
    BOOL left = x0 != floor(x0), right = x1 != ceil(x1);
    BOOL top = y0 != floor(y0), bottom = y1 != ceil(y1);
    if (!(left || right || top || bottom)) return;

    // The ordinary focus lock retains this exact surface. The surface mutex
    // also protects access to its pixel storage while the fringe is reset.
    O2SurfaceLock(surface);
    size_t width = CGBitmapContextGetWidth(backing), height = CGBitmapContextGetHeight(backing);
    size_t stride = CGBitmapContextGetBytesPerRow(backing);
    uint8_t *bytes = CGBitmapContextGetData(backing);
    CGBitmapInfo info = CGBitmapContextGetBitmapInfo(backing);
    BOOL valid = width > 0 && height > 0 && width <= SIZE_MAX / 4 && stride >= width * 4 &&
                 height <= SIZE_MAX / stride && bytes != NULL &&
                 CGBitmapContextGetBitsPerComponent(backing) == 8 && CGBitmapContextGetBitsPerPixel(backing) == 32 &&
                 (info & (kCGBitmapAlphaInfoMask | kCGBitmapByteOrderMask)) ==
                     (kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little) &&
                 bytes == O2SurfaceGetPixelBytes(surface) && stride == O2SurfaceGetBytesPerRow(surface) &&
                 width == O2SurfaceGetWidth(surface) && height == O2SurfaceGetHeight(surface) &&
                 x0 >= 0 && y0 >= 0 && x1 <= width && y1 <= height &&
                 CGRectEqualToRect(CGRectIntegral(raw), CGRectMake(0, 0, width, height));
    O2SurfaceUnlock(surface);
    if (!valid) return;

    // The ordinary CALayer compatibility ownership query can record the
    // current focus surface for unlockFocus publication. It is not a pure
    // predicate on a newly allocated or replaced surface. Query only after
    // the already-published retained surface and fractional reset have been
    // proved, outside the surface mutex.
    if (![view _viewDrawingBecomesLayerContents]) return;
    if ([NSGraphicsContext currentContext] != context || [context graphicsPort] != backing ||
        [[context focusStack] lastObject] != view ||
        (id) backing != objc_getAssociatedObject(view, &LBBackingContextKey) ||
        [(O2Context *)backing surface] != surface || view->_layer != layer ||
        [layer contents] != surface || [layer delegate] != view ||
        !CGRectEqualToRect([layer bounds], NSRectToCGRect(full)) ||
        !CGAffineTransformIsIdentity([layer affineTransform]) || [layer contentsScale] != scale) return;
    CGAffineTransform current = CGContextGetUserSpaceToDeviceSpaceTransform(backing);
    if (device.a != current.a || device.b != current.b || device.c != current.c || device.d != current.d ||
        device.tx != current.tx || device.ty != current.ty) return;

    // Reacquire the mutex and verify the same storage before writing after
    // the ownership callback. Never rely on the earlier unlocked pointer.
    O2SurfaceLock(surface);
    BOOL unchanged = bytes == CGBitmapContextGetData(backing) && bytes == O2SurfaceGetPixelBytes(surface) &&
                     width == CGBitmapContextGetWidth(backing) && width == O2SurfaceGetWidth(surface) &&
                     height == CGBitmapContextGetHeight(backing) && height == O2SurfaceGetHeight(surface) &&
                     stride == CGBitmapContextGetBytesPerRow(backing) && stride == O2SurfaceGetBytesPerRow(surface) &&
                     info == CGBitmapContextGetBitmapInfo(backing) &&
                     CGBitmapContextGetBitsPerComponent(backing) == 8 && CGBitmapContextGetBitsPerPixel(backing) == 32;
    if (unchanged) {
        LBPlainLost((id) backing, YES);
        if (top) memset(bytes, 0, width * 4);
        if (bottom) memset(bytes + (height - 1) * stride, 0, width * 4);
        if (left || right) {
            for (size_t y = 0; y < height; ++y) {
                uint8_t *row = bytes + y * stride;
                if (left) memset(row, 0, 4);
                if (right) memset(row + (width - 1) * 4, 0, 4);
            }
        }
    }
    O2SurfaceUnlock(surface);
    // The existing successful full unlockFocus publication covers every
    // physical pixel, including these fringe rows and columns.
}

// LogicBridge: what a layer-backed view has drawn. A view with a layer keeps its picture when its superview draws again;
// on macOS only views that were marked themselves draw then. Drawing every view below the marked one instead was most of
// the time of a click in Logic's main window: marking a container redrew the arrange area, the track headers, the
// inspector and every button in them. So a window's display pass (-displayIfNeeded) leaves a subview alone while the
// area in question is known to be drawn at the present bounds; the pass visits marked subviews by itself afterwards.
// An explicit -display still draws everything. LB_DISPLAY_ALL_SUBVIEWS=1 brings the old way back for comparison.

// Views of AppKit that draw themselves differently in the key window. NSWindow marks only its content view when it becomes or
// stops being the key window, to have these drawn again.
// (R548: it is known now, from what a view asked for while it drew: -[NSWindow isKeyWindow] counts. Every change of the focus drew all text
// fields and buttons of Logic's window again. LB_ALL_CONTROLS_SHOW_KEY=1: as before.)
static BOOL LBShowsKeyWindow(NSView *view) {
    static int all = -1;
    if (all < 0)
        all = getenv("LB_ALL_CONTROLS_SHOW_KEY") != NULL;
    if (!all)
        return NO;
    static Class classes[3];
    static BOOL looked;
    if (!looked) {
        looked = YES;
        classes[0] = objc_getClass("NSControl"); classes[1] = objc_getClass("NSTabView"); classes[2] = objc_getClass("NSTextView");
    }
    for (int i = 0; i < 3; i++)
        if (classes[i] != Nil && [view isKindOfClass: classes[i]])
            return YES;
    return NO;
}
// Counts changes of the system's colors, contrast and layout direction, after which only the content views are marked
// (companion/display_pass.m).
static int LBColorGeneration(void) {
    static int (*generation)(void);
    static BOOL looked;
    if (!looked) {
        looked = YES;
        generation = (int (*)(void)) dlsym(RTLD_DEFAULT, "LBPictureGeneration");
    }
    return generation != NULL ? generation() : 0;
}
// The picture the view has now, with nothing known about what is drawn in it.
static LBDrawnState LBPictureOf(NSView *view) {
    LBDrawnState state = { NSZeroRect, NSZeroRect, view->_bounds, view->_layer, 0, 0, 1, [view effectiveAppearance], 0, 0, LBColorGeneration() };
    CGContextRef kept = (CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey);
    if (kept != NULL) {
        state.width = CGBitmapContextGetWidth(kept);
        state.height = CGBitmapContextGetHeight(kept);
    }
    if (view->_window != nil)
        state.scale = [view->_window backingScaleFactor];
    if (view->_window != nil)
        state.key = [view->_window isKeyWindow] != NO;
    state.usesKey = LBShowsKeyWindow(view);
    return state;
}
// (counted by the cells that ask whether their window is the key window while they draw, NSButtonCell.m)
__attribute__((visibility("hidden"))) unsigned LBKeyWindowAsked;
static BOOL LBSamePicture(const LBDrawnState *a, const LBDrawnState *b) {
    return NSEqualRects(a->bounds, b->bounds) && a->layer == b->layer && a->width == b->width && a->height == b->height && a->scale == b->scale &&
           a->appearance == b->appearance && (a->key == b->key || !(a->usesKey || b->usesKey)) && a->colors == b->colors;
}
static BOOL LBSameShown(NSView *view) {
    const LBDrawnState *state = LBDrawnStateOf(view);
    if (state == NULL)
        return NO;
    LBDrawnState now = LBPictureOf(view);
    return LBSamePicture(state, &now);
}

// After a completed draw of `rect`. The known area grows when both parts make up a rectangle, else the larger one counts; where
// marks reach beyond what was drawn now, only what was drawn now is known.
static void LBNoteDrawn(NSView *view, NSRect rect, BOOL updatesLayer, BOOL askedForKey) {
    LBDrawnState state = LBPictureOf(view);
    if (askedForKey)
        state.usesKey = 1;
    state.drawn = updatesLayer ? view->_bounds : rect;
    LBDrawnState *old = LBDrawnStateOf(view);
    if (old == NULL) {
        objc_setAssociatedObject(view, &LBDrawnStateKey, [NSMutableData dataWithBytes: &state length: sizeof(state)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    // (A mark beside what was known does not matter: that was not known to be drawn before either.)
    NSRect stale = NSIntersectionRect(old->marked, old->drawn);
    if (!updatesLayer && LBSamePicture(old, &state) && (stale.size.width < 0.01 || stale.size.height < 0.01 || NSContainsRect(NSInsetRect(rect, -0.01, -0.01), stale))) {
        NSRect a = old->drawn, best = rect;
        state.usesKey |= old->usesKey; // part of the picture stays
        if (!NSIsEmptyRect(a)) {
            // Both hold; so does what they make up together over their common width, or their common height.
            NSRect all = NSUnionRect(a, rect), rows = NSZeroRect, columns = NSZeroRect;
            CGFloat x0 = MAX(NSMinX(a), NSMinX(rect)), x1 = MIN(NSMaxX(a), NSMaxX(rect)), y0 = MAX(NSMinY(a), NSMinY(rect)), y1 = MIN(NSMaxY(a), NSMaxY(rect));
            if (y0 <= y1 + 0.01 && x0 < x1) rows = NSMakeRect(x0, NSMinY(all), x1 - x0, NSHeight(all));
            if (x0 <= x1 + 0.01 && y0 < y1) columns = NSMakeRect(NSMinX(all), y0, NSWidth(all), y1 - y0);
            NSRect candidates[] = {a, rows, columns};
            for (int i = 0; i < 3; i++)
                if (NSWidth(candidates[i]) * NSHeight(candidates[i]) > NSWidth(best) * NSHeight(best))
                    best = candidates[i];
        }
        state.drawn = best;
    }
    *old = state;
}

static BOOL LBStillDrawn(NSView *view, NSRect rect, BOOL updatesLayer) {
    const LBDrawnState *state = LBDrawnStateOf(view);
    if (state == NULL)
        return NO;
    LBDrawnState now = LBPictureOf(view);
    if (!LBSamePicture(state, &now))
        return NO;
    if (updatesLayer)
        return NSIsEmptyRect(state->marked);
    rect = NSIntersectionRect(rect, [view visibleRect]);
    NSValue *partial = LBPartialOf(view);
    // (Neighbours that touch do not overlap, whatever the last digits of their edges say.)
    NSRect stale = NSIntersectionRect(state->marked, rect);
    return now.width != 0 && NSContainsRect(NSInsetRect(state->drawn, -0.01, -0.01), rect) && (stale.size.width < 0.01 || stale.size.height < 0.01) &&
           (partial == nil || NSContainsRect([partial rectValue], rect));
}
// NSClipView: what comes into sight of a view that keeps its picture needs no drawing when it was drawn before.
__attribute__((visibility("hidden"))) BOOL LBViewStillShows(NSView *view, NSRect rect) {
    return view->_layer != nil && LBDrawnStateOf(view) != NULL && ![view wantsUpdateLayer] && LBStillDrawn(view, rect, NO);
}
// The part of a rect (inside the visible rect) that is not known to be drawn when the rest is: a strip along one edge, else all of it.
static NSRect LBNotYetDrawn(NSView *view, NSRect rect) {
    const LBDrawnState *state = LBDrawnStateOf(view);
    if (state == NULL)
        return rect;
    NSRect a = state->drawn, both = NSIntersectionRect(a, rect), rest = rect;
    if (NSIsEmptyRect(both) || !LBStillDrawn(view, both, NO))
        return rect;
    // (The edges come from different sums: 974.6 + 673.4 is not always 1648. Compared exactly, a strip of 30 points passed for all of a view.)
#define SAME(a, b) (fabs((a) - (b)) < 0.01)
    BOOL left = SAME(NSMinX(both), NSMinX(rect)), right = SAME(NSMaxX(both), NSMaxX(rect)), low = SAME(NSMinY(both), NSMinY(rect)), high = SAME(NSMaxY(both), NSMaxY(rect));
    if (left && right) {
        if (low) rest = NSMakeRect(NSMinX(rect), NSMaxY(both), NSWidth(rect), NSMaxY(rect) - NSMaxY(both));
        else if (high) rest = NSMakeRect(NSMinX(rect), NSMinY(rect), NSWidth(rect), NSMinY(both) - NSMinY(rect));
    } else if (low && high) {
        if (left) rest = NSMakeRect(NSMaxX(both), NSMinY(rect), NSMaxX(rect) - NSMaxX(both), NSHeight(rect));
        else if (right) rest = NSMakeRect(NSMinX(rect), NSMinY(rect), NSMinX(both) - NSMinX(rect), NSHeight(rect));
    }
#undef SAME
    return NSIsEmptyRect(rest) ? rect : rest;
}

// LogicBridge: a view that is being resized step by step (a divider or a window edge is dragged) keeps its picture, and only
// what comes into it is drawn. Every step drew every view between the edges again, and sent every picture to the GPU as a new
// texture: 80 to 150 ms for one step of a divider in Logic's main window. Meanwhile the bitmap is somewhat larger than the view,
// so that it stays the same one for many steps; the layer shows it cut off at its bounds (companion/fast_render.m, which says so
// with LBClipsLargerContents). What depends on the size (centered, right-aligned) is not left behind: one of these views is drawn
// again in full at every step in turn, and all of them once the size has stayed the same for a moment, into a bitmap of their size.
// LB_NO_KEEP_RESIZED=1 draws all at every step.

// Another bitmap for the view, which covers `to`, with what the present one (covering `from`) shows of it. NO: not possible, nothing
// was changed. Only what lies in both parts counts as drawn afterwards.
static BOOL LBMakeRoom(NSView *view, NSRect from, NSRect to) {
    CGContextRef kept = (CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey);
    LBDrawnState *state = LBDrawnStateOf(view);
    CGFloat scale = view->_window != nil ? [view->_window backingScaleFactor] : 0;
    if (kept == NULL || state == NULL || !(scale > 0) || state->scale != scale || state->layer != view->_layer || object_getClass(view->_layer) != [NSViewBackingLayer class] ||
        !NSEqualSizes(view->_bounds.size, view->_frame.size) || ![(id) kept respondsToSelector: @selector(surface)] || !LBShowsBitmap(view, kept))
        return NO;
    size_t width = CGBitmapContextGetWidth(kept), height = CGBitmapContextGetHeight(kept);
    CGFloat wide = to.size.width * scale, high = to.size.height * scale;
    if (state->width != width || state->height != height || wide != floor(wide) || high != floor(high) || wide < 1 || high < 1 ||
        wide > LBMaxBackingSide || high > LBMaxBackingSide || wide * high > LBMaxBackingPixels)
        return NO;
    // Row 0 is the top: the first point of a flipped view, the last one of any other. A bitmap of a fraction of a pixel more than its
    // part has that fraction at the end of the view's coordinates (R576), in its last or first row.
    CGFloat right = (from.origin.x - to.origin.x) * scale, down = [view isFlipped] ?
            (from.origin.y - to.origin.y) * scale - (getenv("LB_NO_TOP_ROW") != NULL ? (CGFloat) height - from.size.height * scale : 0) :
            (NSMaxY(to) - from.origin.y) * scale - (CGFloat) height;
    CGContextRef made = NSViewCreateScaledLayerContext((size_t) wide, (size_t) high, scale);
    uint8_t *target = made != NULL ? CGBitmapContextGetData(made) : NULL, *source = CGBitmapContextGetData(kept);
    if (target == NULL || source == NULL || CGBitmapContextGetWidth(made) != (size_t) wide || CGBitmapContextGetHeight(made) != (size_t) high) {
        if (made != NULL)
            CGContextRelease(made);
        return NO;
    }
    if (fabs(right - round(right)) < 0.01 && fabs(down - round(down)) < 0.01) {
        long dx = lround(right), dy = lround(down);
        long x0 = MAX(0, dx), x1 = MIN((long) wide, dx + (long) width), y0 = MAX(0, dy), y1 = MIN((long) high, dy + (long) height);
        size_t targetRow = CGBitmapContextGetBytesPerRow(made), sourceRow = CGBitmapContextGetBytesPerRow(kept);
        BOOL empty = LBIsEmptyBitmap(kept);
        if (!empty)
            LBTouch((id) made);
        // (A large one, 14 MB for the tracks, in four parts at once: 2 ms of the picture in which the room ran out.)
        const size_t parts = (size_t) MAX(0, x1 - x0) * (size_t) MAX(0, y1 - y0) >= 512 * 1024 ? 4 : 1;
        void (^copyRows)(size_t) = ^(size_t part) {
            for (long y = y0 + (y1 - y0) * (long) part / (long) parts, end = y0 + (y1 - y0) * (long) (part + 1) / (long) parts; y < end; y++)
                memcpy(target + (size_t) y * targetRow + (size_t) x0 * 4, source + (size_t) (y - dy) * sourceRow + (size_t) (x0 - dx) * 4, (size_t) (x1 - x0) * 4);
        };
        if (!empty && x1 > x0 && y1 > y0) {
            if (parts > 1)
                dispatch_apply(parts, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), copyRows);
            else
                copyRows(0);
        }
        if (!empty && x1 > x0 && y1 > y0 && LBTellWhatIsCopied != NULL)
            LBTellWhatIsCopied((id) kept, (id) made, dx, dy, x0, y0, x1, y1);
        state->drawn = NSIntersectionRect(state->drawn, NSIntersectionRect(from, to));
    } else
        state->drawn = NSZeroRect;
    state->width = (size_t) wide;
    state->height = (size_t) high;
    LBSetPartial(view, [NSValue valueWithRect: to]);
    objc_setAssociatedObject(view, &LBBackingContextKey, (id) made, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [(id) view->_layer setContents: LBIsEmptyBitmap(made) ? nil : [(id) made surface]];
    CGContextRelease(made);
    [(id) view->_layer _lbMoveRetainedFrame: LBContentsPlace(view, to)];
    if (LBPerfEnabled())
        fprintf(stderr, "LB_PERF partial backing %s grown to %.0fx%.0f px\n", class_getName([view class]), wide, high);
    return YES;
}
// One extent of the bitmap of a view being resized: all of the view and some room, or what is around the visible part of a very large one.
static void LBRoomAlong(CGFloat start, CGFloat length, CGFloat visible, CGFloat visibleLength, CGFloat *at, CGFloat *extent) {
    CGFloat part = ceil((visibleLength + 2 * LBBackingMargin) / 64) * 64;
    if (part >= length || length <= 4096) {
        *at = start;
        *extent = ceil((length + MAX(12, MIN(160, length / 4))) / 32) * 32;
    } else {
        *at = floor(MAX(start, MIN(visible - LBBackingMargin, start + length - part)));
        *extent = part;
    }
}
static CFAbsoluteTime LBLastFull;
static char LBResizingKey;
typedef struct { CFAbsoluteTime changed, full, cost; BOOL live; NSSize around; CFAbsoluteTime moved; NSSize from, filled; unsigned granted, round, passed; CFAbsoluteTime served; const void *painted; unsigned same; NSSize pictured; BOOL top; unsigned char trials, way; } LBResizing;
// How often a view is drawn in full while it is being resized: a cheap one at every step, any other so that this takes about a
// twentieth of the time.
// R556: the cheap ones share what a picture may cost, too (LB_NO_DRAW_BUDGET=1: off): with the window's edge most of its views have another size,
// and forty of them for a third of a millisecond each took 12 ms of every picture. One that has waited for three pictures is drawn all the same.
// R557: the user saw it flicker as soon as he dragged fast: Logic's track headers and tracks (3 ms each) showed pictures of up to a third of a second ago,
// continued at their upper edge, and the rows of the step sequencer came 100 points later than its tool bar. Everything of a picture belongs together
// now: what gets another size, or is marked, is drawn and laid out in the same picture. Only a control whose size stays (the pop-ups and buttons of
// the tool bars, which Logic marks at every step) waits for its turn: its last picture is right. LB_EXACT=0: as in R556.
__attribute__((visibility("hidden"))) int LBExact(void) {
    static int level = -1;
    if (level < 0)
        level = getenv("LB_EXACT") != NULL ? atoi(getenv("LB_EXACT")) : 1;
    return level;
}
static BOOL LBIsControl(NSView *view) {
    static Class control;
    if (control == Nil)
        control = objc_getClass("NSControl");
    return [view isKindOfClass: control];
}
static BOOL LBMayPass(NSView *view) {
    if (!LBExact())
        return YES;
    // (Not a table, which is a control, too: the rows of Logic's library came after the edge. `pictured`: how large it was when it was drawn last.)
    static Class table;
    if (table == Nil)
        table = objc_getClass("NSTableView");
    if (!LBIsControl(view) || [view isKindOfClass: table])
        return NO;
    const LBResizing *r = [(NSMutableData *) objc_getAssociatedObject(view, &LBResizingKey) bytes];
    const LBDrawnState *state = LBDrawnStateOf(view);
    return r != NULL && r->pictured.width > 0 ? NSEqualSizes(r->pictured, view->_bounds.size) : state == NULL || (!(r != NULL && r->live) && NSEqualSizes(state->bounds.size, view->_bounds.size));
}
// And a view whose last two pictures were the ones it had already, as far as those reached (LBLook): Logic's track headers and tracks while the window
// gets wider or higher. What comes into it is drawn at once, all of it a few times per second, to see whether that still holds. (LB_NO_SAME=1: never.)
static BOOL LBMayWait(NSView *view) {
    if (LBMayPass(view))
        return YES;
    static int off = -1;
    if (off < 0)
        off = getenv("LB_NO_SAME") != NULL;
    LBResizing *r = off ? NULL : (LBResizing *) [(NSMutableData *) objc_getAssociatedObject(view, &LBResizingKey) mutableBytes];
    return r != NULL && r->same >= 2;
}
// What a part of a bitmap looks like: every eleventh row of it.
static uint64_t LBLook(CGContextRef context, CGRect pixels) {
    const uint8_t *bytes = CGBitmapContextGetData(context);
    size_t row = CGBitmapContextGetBytesPerRow(context);
    long x0 = MAX(0, lround(CGRectGetMinX(pixels)) + 2), x1 = MIN((long) CGBitmapContextGetWidth(context), lround(CGRectGetMaxX(pixels)) - 2);
    long y0 = MAX(0, lround(CGRectGetMinY(pixels)) + 2), y1 = MIN((long) CGBitmapContextGetHeight(context), lround(CGRectGetMaxY(pixels)) - 2);
    if (bytes == NULL || x1 - x0 < 16 || y1 - y0 < 16)
        return 0;
    uint64_t a = 0x9E3779B97F4A7C15ull, b = 0xC2B2AE3D27D4EB4Full;
    for (long y = y0; y < y1; y += 11) {
        const uint64_t *at = (const uint64_t *) (bytes + (size_t) y * row + (size_t) x0 * 4);
        for (long i = 0, n = (x1 - x0) / 4; i < n; i++) {
            a = (a ^ at[2 * i]) * 0x100000001B3ull, b = (b ^ at[2 * i + 1]) * 0x100000001B3ull;
            a ^= a >> 32, b ^= b >> 32;
        }
    }
    return (a ^ (b << 1)) | 1;
}
// (LB_TRACE_SAME=2: where the two pictures differ)
static uint32_t *LBLookCopy(CGContextRef context) {
    size_t n = CGBitmapContextGetBytesPerRow(context) * CGBitmapContextGetHeight(context);
    const void *bytes = CGBitmapContextGetData(context);
    return bytes != NULL ? memcpy(malloc(n), bytes, n) : NULL;
}
static void LBLookCompare(CGContextRef context, CGRect pixels, uint32_t *before, NSView *view) {
    size_t row = CGBitmapContextGetBytesPerRow(context) / 4;
    const uint32_t *now = CGBitmapContextGetData(context);
    long x0 = MAX(0, lround(CGRectGetMinX(pixels)) + 2), x1 = MIN((long) CGBitmapContextGetWidth(context), lround(CGRectGetMaxX(pixels)) - 2);
    long y0 = MAX(0, lround(CGRectGetMinY(pixels)) + 2), y1 = MIN((long) CGBitmapContextGetHeight(context), lround(CGRectGetMaxY(pixels)) - 2);
    long l = 1 << 20, r = -1, t = 1 << 20, b = -1, count = 0, first = -1; uint32_t was = 0, is = 0;
    for (long y = y0; y < y1; y++)
        for (long x = x0; x < x1; x++)
            if (now[y * row + x] != before[y * row + x]) {
                if (count++ == 0) first = x, was = before[y * row + x], is = now[y * row + x];
                l = MIN(l, x), r = MAX(r, x), t = MIN(t, y), b = MAX(b, y);
            }
    long best = 0, fewest = 1 << 30, looked = 0;
    for (long d = 0; d < 1200; d = d > 0 ? -d : 1 - d) {
        long bad = 0, n = 0;
        for (long y = MAX(y0, y0 - d); y < MIN(y1, y1 - d); y += 3)
            for (long x = x0 + 5; x < x1; x += 97)
                bad += now[(y + d) * row + x] != before[y * row + x], n++;
        if (n > 500 && bad * 1000 / n < fewest)
            fewest = bad * 1000 / n, best = d, looked = n;
    }
    fprintf(stderr, "LB_SAME shift %ld leaves %ld per mille of %ld flipped %d way %d top %d trials %d part %s | ", best, fewest, looked, [view isFlipped], LBResizingOf(view)->way, LBResizingOf(view)->top, LBResizingOf(view)->trials, [[LBPartialOf(view) description] UTF8String]);
    fprintf(stderr, "LB_SAME differs %.40s bounds %.1f %.1f %.1fx%.1f bitmap %zux%zu looked %ld %ld to %ld %ld: %ld px in %ld %ld to %ld %ld, first at %ld %ld %08x now %08x\n", object_getClassName(view), view->_bounds.origin.x, view->_bounds.origin.y,
            view->_bounds.size.width, view->_bounds.size.height, CGBitmapContextGetWidth(context), CGBitmapContextGetHeight(context), x0, y0, x1, y1, count, l, t, r, b, first, t, was, is);
    free(before);
}
static CFAbsoluteTime LBBudgetSpent;
static unsigned LBBudgetPicture = 1;
static unsigned LBPictureNumber(void) { return LBLiveViews != nil && [NSThread isMainThread] ? LBBudgetPicture : 0; }
static BOOL LBGranted(LBResizing *r, CFAbsoluteTime since) {
    static int off = -1;
    if (off < 0)
        off = getenv("LB_NO_DRAW_BUDGET") != NULL;
    if (r == NULL) // whether there is no budget
        return off;
    if (off || r->granted == LBBudgetPicture || r->cost < 0.00003)
        return YES;
    if (since < 0.05 && (LBBudgetSpent + r->cost > 0.002 || since < r->cost * 60))
        return NO;
    LBBudgetSpent += r->cost;
    r->granted = LBBudgetPicture;
    return YES;
}
static BOOL LBDue(LBResizing *r, CFAbsoluteTime now) {
    if (LBExact()) {
        CFAbsoluteTime since = now - r->full;
        if (r->same >= 2 && since < 0.1 + MIN(0.06, (r->same - 2) * 0.01))
            return NO;
        r->full = now;
        return YES;
    }
    if (r->cost < 0.0015) {
        BOOL granted = LBGranted(r, now - r->full);
        if (granted)
            r->full = now;
        return granted;
    }
    CFAbsoluteTime wait = MAX(0.1, MIN(0.3, r->cost * 20)), since = now - r->full;
    // (One of them at a time; but one that has waited long goes first: the rows of a table stayed short until the end of the drag, as
    // its containers took every turn.)
    return since > wait && (now - LBLastFull > 0.03 || since > wait * 1.5);
}
static const void *LBResizedWindow; // compared only
static unsigned LBResizeSteps; // size changes of views while one drags
static int LBQuietTicks; // of the timer since the last step (not time: a step that takes long is no pause)
static LBResizing *LBResizingOf(NSView *view) { return [(NSMutableData *) objc_getAssociatedObject(view, &LBResizingKey) mutableBytes]; }
static BOOL LBIsLive(NSView *view) {
    if (LBLiveViews == nil || [LBLiveViews count] == 0)
        return NO;
    LBResizing *r = LBResizingOf(view);
    if (r == NULL || !r->live)
        return NO;
    NSValue *part = LBPartialOf(view);
    NSRect visible = NSIntersectionRect([view visibleRect], view->_bounds);
    if (part == nil || !(NSIsEmptyRect(visible) || NSContainsRect([part rectValue], visible)))
        r->live = NO;
    return r->live;
}
// A view that is drawn again because its size changed (many mark themselves in -setFrameSize:, or are marked by the layout) waits for
// its turn while it is resized step by step (LBFinishResizing marks it at the latest); what comes into sight is marked by LBKeepResized.
// So does an expensive one of the same window that keeps its size and is marked with every step all the same (Logic's track headers).
// A view that marks after each layout exactly what its new size moved (SwiftUI) neither waits nor is drawn in full, unless that is
// expensive all the same (R548: the parameters in Logic's inspector, all of them right-aligned, 8 ms at every step).
static BOOL LBTellsDamage(NSView *view) { return [view respondsToSelector: @selector(_lbTellsDamage)] && !LBTellsMuch(view); }
static BOOL LBTellsMuch(NSView *view) {
    static int off = -1;
    if (off < 0)
        off = getenv("LB_NO_TURNS_FOR_ALL") != NULL;
    LBResizing *r = off ? NULL : LBResizingOf(view);
    return r != NULL && r->cost >= 0.0025 && [view respondsToSelector: @selector(_lbTellsDamage)];
}
// (Logic fills the menus of the buttons in its headers anew at every step, which marks them: 0.4 ms each, for the same picture.)
static CFAbsoluteTime LBNoticed(NSView *view) { return LBIsControl(view) ? 0.00004 : 0.0015; }
static NSView *LBDueView;
static BOOL LBHoldsBack(NSView *view) {
    if (view == LBDueView)
        return NO;
    if (LBLiveViews == nil || ![NSThread isMainThread] || LBTellsDamage(view) || !LBMayWait(view))
        return NO;
    LBResizing *r = LBResizingOf(view);
    if (r == NULL)
        return NO;
    if (!LBIsLive(view)) {
        const LBDrawnState *state = LBDrawnStateOf(view);
        if (r->cost < LBNoticed(view) || view->_window == nil || (const void *) view->_window != LBResizedWindow || state == NULL || !NSIsEmptyRect(state->marked) || !LBStillDrawn(view, view->_bounds, NO))
            return NO;
        if ([LBLiveViews indexOfObjectIdenticalTo: view] == NSNotFound)
            [LBLiveViews addObject: view];
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (r->live || r->cost >= 0.0015 ? !LBDue(r, now) : now - r->full < 0.1)
        return YES;
    r->full = now;
    if (r->cost >= 0.0015)
        LBLastFull = now;
    return NO;
}
// An expensive view draws all of itself when it is its turn, and nothing in between: a strip along its edge costs most of what all of it
// does (every row of a table, every element of a SwiftUI view), and its superviews show their background there for a moment.
static BOOL LBTakesTurns(NSView *view) {
    if (LBLiveViews == nil || LBExact() || LBTellsDamage(view))
        return NO;
    LBResizing *r = LBResizingOf(view);
    return r != NULL && (r->cost >= 0.0015 || (r->granted != LBBudgetPicture && r->cost >= 0.00003 && !LBGranted(NULL, 0))) && LBIsLive(view);
}
// R556: what the views of a window may take of one picture while one drags its edge or a divider. What is left stays marked and is drawn in
// the next pictures; no view is drawn again before all others have had their turn. (Each view shows its last picture meanwhile, continued at
// the edge that moved, see LBContinueEdge.) Not for one that has none yet, nor for the window's frame, whose toolbar hangs at the edge that
// moves. LB_DRAW_TIME=<ms> (3; 0: all of them in every picture).
static unsigned LBDrawRound = 1;
static BOOL LBSomeWait, LBSomeServed;
static CFAbsoluteTime LBPassTook;
// (What the last step, the layout and the layers have taken already since the picture before counts: a picture that is late gets less, so that all
// of them stay near a 60th of a second. LB_DRAW_EVEN=0: always the same.)
static CFAbsoluteTime LBAwake, LBPassEnded;
static double LBDrawAllowed = -1;
static void LBWokeUp(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info) { LBAwake = CFAbsoluteTimeGetCurrent(); }
static double LBDrawTime(void) {
    static double most = -1;
    static int even = 1;
    if (most < 0) {
        most = getenv("LB_DRAW_TIME") != NULL ? atof(getenv("LB_DRAW_TIME")) / 1000 : 0.003;
        even = getenv("LB_DRAW_EVEN") == NULL || atoi(getenv("LB_DRAW_EVEN")) != 0;
        if (even) {
            CFRunLoopObserverRef woken = CFRunLoopObserverCreate(NULL, kCFRunLoopAfterWaiting, YES, 0, LBWokeUp, NULL);
            CFRunLoopAddObserver(CFRunLoopGetMain(), woken, kCFRunLoopCommonModes);
            CFRelease(woken);
        }
    }
    if (!even || most <= 0.0007)
        return most;
    if (LBDrawAllowed < 0) {
        CFAbsoluteTime used = CFAbsoluteTimeGetCurrent() - MAX(LBAwake, LBPassEnded);
        LBDrawAllowed = MAX(0.0007, MIN(most, 0.0145 - used));
    }
    return LBDrawAllowed;
}
static BOOL LBWaitsForTurn(NSView *view);
__attribute__((visibility("hidden"))) BOOL LBKeepsPicture(NSView *view) { return LBLiveViews != nil && [NSThread isMainThread] && LBIsLive(view); } // (NSWindow.m)
static BOOL LBPassesBy(NSView *view) {
    if (LBDrawTime() <= 0 || ![NSThread isMainThread] || (const void *) view->_window != LBResizedWindow || view->_superview == nil || !LBMayPass(view))
        return NO;
    if (view->_layer == nil) { // drawn into the bitmap of a view above it: together with that
        NSView *root = displayRootView(view);
        LBResizing *r = root != view ? LBResizingOf(root) : NULL;
        if (r != NULL && r->passed == LBBudgetPicture)
            return YES;
        // (By itself, as a control that its program sizes and marks at every step, no more often than any other.)
        return root != view && root->_superview != nil && LBDrawnStateOf(root) != NULL && LBWaitsForTurn(view);
    }
    CGContextRef kept = (CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey);
    LBResizing *own = LBResizingOf(view);
    static const char *trace = (const char *) -1;
    if (trace == (const char *) -1) trace = getenv("LB_TRACE_PASS") ? strdup(getenv("LB_TRACE_PASS")) : NULL;
    BOOL traced = trace && strcmp(object_getClassName(view), trace) == 0;
    // (Looked through once: a bitmap that is mostly clear took a while at every step.)
    BOOL empty = kept == NULL || (!(own != NULL && own->painted == (const void *) kept) && LBIsEmptyBitmap(kept));
    if (own != NULL && !empty)
        own->painted = kept;
    if (traced) fprintf(stderr, "LB_PASS %s kept %p empty %d state %p served %.1f ago cost %.2f round %d %d took %.2f\n", trace, kept, empty, LBDrawnStateOf(view), own ? (CFAbsoluteTimeGetCurrent() - own->served) * 1000 : -1, own ? own->cost * 1000 : -1, own ? own->round : 0, LBDrawRound, LBPassTook * 1000);
    if (empty || LBDrawnStateOf(view) == NULL)
        return NO;
    return LBWaitsForTurn(view);
}
static BOOL LBWaitsForTurn(NSView *view) {
    LBResizing *r = LBResizingOf(view);
    if (r == NULL) {
        objc_setAssociatedObject(view, &LBResizingKey, [NSMutableData dataWithLength: sizeof(LBResizing)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        r = LBResizingOf(view);
    }
    if (r->round == LBDrawRound || ((r->cost > 0.0002 || view->_layer == nil) && CFAbsoluteTimeGetCurrent() - r->served < 0.045 && ![view isKindOfClass: [NSClipView class]])) {
        LBSomeServed = YES;
    } else if (LBPassTook >= LBDrawTime()) {
        LBSomeWait = YES;
    } else
        return NO;
    r->passed = LBBudgetPicture;
    return YES;
}
static void LBServed(NSView *view, CFAbsoluteTime took) {
    LBResizing *r = LBResizingOf(view);
    if (r != NULL)
        r->round = LBDrawRound, r->served = CFAbsoluteTimeGetCurrent();
    if (view->_superview != nil)
        LBPassTook += took;
}
// (NSWindow.m: a display pass of the window is over; whether something still waits)
__attribute__((visibility("hidden"))) BOOL LBNextDrawBudget(void) {
    BOOL waits = LBSomeWait || LBSomeServed;
    if (!LBSomeWait)
        LBDrawRound++;
    LBSomeWait = LBSomeServed = NO;
    LBPassTook = 0;
    LBBudgetSpent = 0;
    LBDrawAllowed = -1;
    LBPassEnded = CFAbsoluteTimeGetCurrent();
    if (++LBBudgetPicture == 0)
        LBBudgetPicture = 1;
    return waits;
}
static void LBFinishResizing(CFRunLoopTimerRef timer, void *info) {
    static int stay = -1;
    if (stay < 0)
        stay = getenv("LB_TRACE_RESIZE") != NULL && strcmp(getenv("LB_TRACE_RESIZE"), "stay") == 0;
    if (++LBQuietTicks < (stay ? 200 : 4))
        return;
    if (stay)
        for (NSView *view in LBLiveViews)
            fprintf(stderr, "LB_RESIZE live %s %p live %d cost %.2f frame %s bounds %s flipped %d part %s layer bounds %s contents frame %s contents %d touched %d state %s in %s hidden %d\n", object_getClassName(view), view, LBResizingOf(view)->live, LBResizingOf(view)->cost * 1000,
                    [NSStringFromRect(view->_frame) UTF8String], [NSStringFromRect(view->_bounds) UTF8String], [view isFlipped], [[LBPartialOf(view) description] UTF8String], [NSStringFromRect(NSRectFromCGRect([view->_layer bounds])) UTF8String],
                    [NSStringFromRect(NSRectFromCGRect(((CGRect (*)(id, SEL)) objc_msgSend_stret)(view->_layer, @selector(_lbContentsFrame)))) UTF8String], [view->_layer contents] != nil, !LBIsEmptyBitmap((CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey)),
                    LBDrawnStateOf(view) ? [NSStringFromRect(LBDrawnStateOf(view)->drawn) UTF8String] : "-", object_getClassName([view superview]), [view isHiddenOrHasHiddenAncestor]);
    NSArray *views = [LBLiveViews autorelease];
    LBLiveViews = nil;
    CFRunLoopTimerInvalidate(timer);
    for (NSView *view in views) {
        LBResizing *r = LBResizingOf(view);
        if (r == NULL)
            continue;
        r->live = NO;
        r->changed = 0;
        [view setNeedsDisplay: YES];
    }
    [[[[views lastObject] window] _backgroundView] setNeedsDisplay: YES];
}
// R553: a view that changes its size inside a scroll view that keeps its own is not at an edge that is dragged: a program zooms, and all of
// the picture is another one. (Logic's ruler, its tracks and their headers were drawn a few times per second only while one zoomed, next to
// a playhead and a scroll position that were right.) `moved`: when what is around the view last had another size.
static BOOL LBIsZoomed(NSView *view, LBResizing *r, NSRect visible, CFAbsoluteTime now) {
    NSView *clip = view->_superview;
    while (clip != nil && ![clip isKindOfClass: [NSClipView class]])
        clip = clip->_superview;
    if (clip == nil && NSContainsRect(visible, view->_bounds)) {
        r->around = NSZeroSize;
        return NO;
    }
    NSSize around = clip != nil ? clip->_bounds.size : visible.size;
    if (fabs(around.width - r->around.width) > 0.01 || fabs(around.height - r->around.height) > 0.01) {
        BOOL known = r->around.width > 0;
        r->around = around;
        r->moved = known ? now : 0;
    }
    return now - r->moved > 0.15;
}
// R555: what comes into sight of a view that waits for its turn continues what is at its edge, until it is drawn: its rows, bars and
// backgrounds reach the edge that is dragged at every step. (There was nothing there; the lists of Logic's library ended short of the
// divider until their next turn.)
static void LBContinueEdge(NSView *view, LBResizing *r, NSRect covered, NSRect visible) {
    CGContextRef kept = (CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey);
    const LBDrawnState *state = LBDrawnStateOf(view);
    if (kept == NULL || state == NULL || LBIsEmptyBitmap(kept) || ![view->_layer respondsToSelector: @selector(_lbContentsDidChangeInRect:)])
        return;
    NSRect drawn = NSIntersectionRect(state->drawn, covered);
    if (NSIsEmptyRect(drawn))
        return;
    NSSize edge = NSMakeSize(NSMaxX(drawn), NSMaxY(drawn));
    if (!NSEqualSizes(r->from, edge)) {
        r->from = edge;
        r->filled = edge;
    }
    BOOL wider = NSMaxX(visible) > r->filled.width + 0.01, higher = NSMaxY(visible) > r->filled.height + 0.01;
    if (!wider && !higher)
        return;
    r->filled.width = MIN(NSMaxX(covered), MAX(r->filled.width, wider ? NSMaxX(visible) + 48 : 0));
    r->filled.height = MIN(NSMaxY(covered), MAX(r->filled.height, higher ? NSMaxY(visible) + 48 : 0));
    CGFloat scale = state->scale;
    long width = (long) CGBitmapContextGetWidth(kept), height = (long) CGBitmapContextGetHeight(kept), row = (long) CGBitmapContextGetBytesPerRow(kept) / 4;
    uint32_t *pixels = CGBitmapContextGetData(kept);
    BOOL flipped = [view isFlipped];
    long left = lround((NSMinX(drawn) - NSMinX(covered)) * scale), right = MIN(width, (long) floor((edge.width - NSMinX(covered)) * scale + 0.01));
    long until = MIN(width, (long) ceil((r->filled.width - NSMinX(covered)) * scale));
    // The rows counted from the edge that stays (the least y), whichever end of the bitmap that is.
    long low = lround((NSMinY(drawn) - NSMinY(covered)) * scale), high = MIN(height, (long) floor((edge.height - NSMinY(covered)) * scale + 0.01));
    long top = MIN(height, (long) ceil((r->filled.height - NSMinY(covered)) * scale));
    if (pixels == NULL || left < 0 || low < 0 || right - left < 2 || high - low < 2)
        return;
#define LB_ROW(i) (pixels + (flipped ? (i) : height - 1 - (i)) * row)
    for (long y = low; y < high; y++) {
        uint32_t *line = LB_ROW(y), pixel = line[right - 1];
        for (long x = right; x < until; x++)
            line[x] = pixel;
    }
    const uint32_t *last = LB_ROW(high - 1);
    for (long y = high; y < top; y++)
        memcpy(LB_ROW(y) + left, last + left, (size_t) (MAX(until, right) - left) * 4);
#undef LB_ROW
    LBPlainLost((id) kept, YES);
    NSRect changed = NSMakeRect(NSMinX(drawn), NSMinY(drawn), MAX(r->filled.width, edge.width) - NSMinX(drawn), MAX(r->filled.height, edge.height) - NSMinY(drawn));
    if (top <= high) { // only beside it
        changed.origin.x = edge.width - 1;
        changed.size.width = r->filled.width - edge.width + 1;
    } else if (until <= right) {
        changed.origin.y = edge.height - 1;
        changed.size.height = r->filled.height - edge.height + 1;
    }
    ((void (*)(id, SEL, CGRect)) objc_msgSend)(view->_layer, @selector(_lbContentsDidChangeInRect:), NSRectToCGRect(changed));
}
#define LB_NOT_KEPT(why) do { if (trace) fprintf(stderr, "LB_RESIZE %s %p %.0fx%.0f not kept: %s\n", object_getClassName(view), view, view->_bounds.size.width, view->_bounds.size.height, why); return NO; } while (0)
static BOOL LBKeepResized(NSView *view) {
    static int trace = -1;
    if (trace < 0)
        trace = getenv("LB_TRACE_RESIZE") != NULL;
    static int off = -1;
    if (off < 0) {
        int (*clips)(void) = (int (*)(void)) dlsym(RTLD_DEFAULT, "LBClipsLargerContents");
        off = getenv("LB_NO_KEEP_RESIZED") != NULL || clips == NULL || !clips();
    }
    if (off || ![NSThread isMainThread] || view->_window == nil || view->_layer == nil)
        return NO;
    NSRect bounds = view->_bounds;
    LBResizing *r = LBResizingOf(view);
    if (r == NULL && bounds.size.width * bounds.size.height < 2000)
        return NO;
    if (r == NULL) {
        objc_setAssociatedObject(view, &LBResizingKey, [NSMutableData dataWithLength: sizeof(LBResizing)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        r = LBResizingOf(view);
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent(), before = r->changed;
    BOOL live = r->live;
    r->changed = now;
    LBQuietTicks = 0;
    LBResizeSteps++;
    r->live = NO;
    CGContextRef kept = (CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey);
    LBDrawnState *state = LBDrawnStateOf(view);
    CGFloat scale = [view->_window backingScaleFactor];
    if (LBIsZoomed(view, r, NSIntersectionRect([view visibleRect], bounds), now)) {
        if (trace)
            for (NSView *v = view; v != nil; v = v->_superview)
                fprintf(stderr, "LB_CHAIN %s frame %s bounds %s visible %s\n", object_getClassName(v), [NSStringFromRect(v->_frame) UTF8String], [NSStringFromRect(v->_bounds) UTF8String], [NSStringFromRect([v visibleRect]) UTF8String]);
        LB_NOT_KEPT("zoomed");
    }
    // (A button is down and the pointer moves: this is the first of many. Any other single change of the size is drawn at once.)
    if (now - before > 0.4 && !(([NSEvent pressedMouseButtons] & 1) != 0 && [[NSApp currentEvent] type] == NSLeftMouseDragged))
        LB_NOT_KEPT("first step");
    if (bounds.size.width < 1 || bounds.size.height < 1 || !NSEqualSizes(bounds.size, view->_frame.size) || !(scale > 0) || [view isHidden])
        LB_NOT_KEPT("size");
    if (object_getClass(view->_layer) != [NSViewBackingLayer class] || [view wantsUpdateLayer] || !LBViewOverridesDrawRect(view))
        LB_NOT_KEPT("does not draw into a bitmap of ours");
    if (kept == NULL || ![(id) kept respondsToSelector: @selector(surface)] || !LBShowsBitmap(view, kept))
        LB_NOT_KEPT("bitmap");
    size_t width = CGBitmapContextGetWidth(kept), height = CGBitmapContextGetHeight(kept);
    if (state == NULL || state->layer != view->_layer || state->scale != scale || state->width != width || state->height != height ||
        !NSEqualPoints(state->bounds.origin, bounds.origin) || NSIsEmptyRect(state->drawn))
        LB_NOT_KEPT(state == NULL ? "nothing drawn" : NSIsEmptyRect(state->drawn) ? "drawn part unknown" : "another picture");
    NSRect old = state->bounds; // when it was drawn; it may have had several sizes since
    NSValue *part = LBPartialOf(view);
    NSRect covered = part != nil ? [part rectValue] : old, visible = NSIntersectionRect([view visibleRect], bounds);
    BOOL large = part != nil && !NSContainsRect(covered, old); // a very large view, whose bitmap covers what is around the visible part
    // R560: what is drawn in a view that is not flipped mostly hangs at its upper edge (Logic's tracks and their headers): with another height all of
    // it has other coordinates, and it stayed where it was on the screen. Its picture goes along with that edge, by the exact difference, so that the
    // pixels of the next one lie where they were, whatever the scale. LBLook tells whether that is so; if not, the lower edge is tried again.
    // (All of the tracks were drawn at every step of the divider below them. LB_NO_TOP=1: always the lower edge.)
    CGFloat taller = bounds.size.height - old.size.height;
    unsigned char way = (fabs(taller) > 0.001 ? 1 : 0) | (fabs(bounds.size.width - old.size.width) > 0.001 ? 2 : 0);
    if (way != 0 && way != r->way) { // (that it stayed the same with another width says nothing about another height)
        if (way & ~r->way)
            r->same = 0;
        r->way = way;
    }
    static int never = -1;
    if (never < 0)
        never = getenv("LB_NO_TOP") != NULL;
    if (r->trials == 0)
        r->trials = 1, r->top = YES;
    BOOL follows = !never && r->top && fabs(taller) > 0.001 && ![view isFlipped];
    if (follows) {
        covered.origin.y += taller;
        state->drawn.origin.y += taller;
        if (!NSIsEmptyRect(state->marked))
            state->marked.origin.y += taller;
    }
    if (part == nil || !NSContainsRect(covered, large ? visible : bounds)) {
        NSRect room;
        LBRoomAlong(bounds.origin.x, bounds.size.width, visible.origin.x, visible.size.width, &room.origin.x, &room.size.width);
        LBRoomAlong(bounds.origin.y, bounds.size.height, visible.origin.y, visible.size.height, &room.origin.y, &room.size.height);
        if (!never && r->top && ![view isFlipped]) {
            // the room is below then; whole pixels from what there is, at every scale (4 points)
            CGFloat low = room.origin.y, high = low + room.size.height;
            if (low <= bounds.origin.y && high >= NSMaxY(bounds))
                low -= high - NSMaxY(bounds), high = NSMaxY(bounds);
            low = covered.origin.y - ceil((covered.origin.y - low) / 4 - 0.001) * 4;
            room.origin.y = low;
            room.size.height = ceil((high - low) / 32 - 0.001) * 32;
        }
        if (!LBMakeRoom(view, covered, room))
            LB_NOT_KEPT("room");
        covered = room;
    } else if (follows)
        LBSetPartial(view, [NSValue valueWithRect: covered]);
    [(id) view->_layer _lbMoveRetainedFrame: LBContentsPlace(view, covered)];
    state->bounds = bounds;
    state->drawn = NSIntersectionRect(state->drawn, bounds);
    state->marked = NSIntersectionRect(state->marked, bounds);
    r->live = YES;
    LBResizedWindow = view->_window;
    if (LBLiveViews == nil) {
        LBLiveViews = [NSMutableArray new];
        CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, now + 0.04, 0.04, 0, 0, LBFinishResizing, NULL);
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
        CFRelease(timer);
    }
    if ([LBLiveViews indexOfObjectIdenticalTo: view] == NSNotFound) {
        [LBLiveViews addObject: view];
        r->full = now;
    }
    // (R556: the window's frame is of one colour; its toolbar marks where it was and is.)
    if (view->_superview == nil && !NSIsEmptyRect(visible)) {
        if (!LBStillDrawn(view, visible, NO))
            [view setNeedsDisplayInRect: LBNotYetDrawn(view, visible)];
    } else if (!LBIsEmptyBitmap((CGContextRef) objc_getAssociatedObject(view, &LBBackingContextKey)) && !LBTellsDamage(view) && LBDue(r, now)) {
        LBDueView = view; // (R560: asked again there, it was not due any more, and what was thought to stay the same was never looked at again)
        [view setNeedsDisplay: YES];
        LBDueView = nil;
    }
    else if (!NSIsEmptyRect(visible) && !LBStillDrawn(view, visible, NO)) {
        if (!LBTakesTurns(view))
            [view setNeedsDisplayInRect: LBNotYetDrawn(view, visible)];
        else
            LBContinueEdge(view, r, covered, visible);
    }
    return YES;
}

// Whether this display belongs to the event loop's pass, which composites the layer trees right after it
// (companion/display_pass.m). A program that calls -displayIfNeeded in the middle of its work gets its picture at once.
static BOOL LBEventLoopRenders(void) {
    static signed char (*inPass)(void);
    static BOOL looked;
    if (!looked) {
        looked = YES;
        inPass = (signed char (*)(void)) dlsym(RTLD_DEFAULT, "LBInEventLoopDisplay");
    }
    return inPass != NULL && inPass();
}

// A view inside a layer tree that a program displays in the middle of its work (the bar of a long export): the tree belongs to a view above it,
// which has nothing to draw, and nobody composited it before the program was done. -[NSWindow displayIfNeeded] does it for those asked here.
__attribute__((visibility("hidden"))) BOOL LBTreesAsked;
static void LBAskForTree(NSView *view) {
    if (LBEventLoopRenders())
        return;
    while (view != nil && view->_layer == nil) // (without a layer it has drawn into the one of a view above it)
        view = view->_superview;
    if (view == nil || ![view->_layer respondsToSelector: @selector(_context)])
        return;
    id context = [view->_layer performSelector: @selector(_context)];
    if (context == nil || ![context respondsToSelector: @selector(startTimerIfNeeded)])
        return;
    [context performSelector: @selector(startTimerIfNeeded)];
    LBTreesAsked = YES;
}

// Whether a stale subview is marked for all that is wanted of it: the window's pass comes to it after its superviews, and draws it once
// then instead of once for each of them too.
static BOOL LBDrawsItselfLater(NSView *child, NSRect rect) {
    if (!NS_EXTRA(NSView, child)->_needsDisplay)
        return NO;
    if (LBLiveViews != nil && LBDrawTime() > 0 && child->_layer != nil && (const void *) child->_window == LBResizedWindow && LBDrawnStateOf(child) != NULL) // (see LBPassesBy)
        return YES;
    int count = NS_EXTRA(NSView, child)->_invalidRectCount;
    if (NS_EXTRA(NSView, child)->_invalidRects == NULL)
        return YES;
    rect = NSIntersectionRect(rect, [child visibleRect]);
    for (int i = 0; i < count; i++)
        if (NSContainsRect(NS_EXTRA(NSView, child)->_invalidRects[i], rect))
            return YES;
    return NO;
}
// What a marked view's pass does with a subview: nothing where the subview's picture is still good.
static BOOL LBFromWindowFrame;
static void LBDisplayStaleSubview(NSView *child, NSRect rect) {
    // R556: the frame of a window whose edge is dragged draws at every step; the views in it that have a layer are marked for what they need, and
    // the pass comes to them. (Looking whether each of them still has its picture took a tenth of it.)
    // (And so for any other view that draws meanwhile: every one of them had all below it looked through, 2 ms of a picture. When the drag rests the
    // frame is drawn without this, and all pictures are looked at.)
    if (child->_layer != nil && LBLiveViews != nil && (const void *) child->_window == LBResizedWindow)
        return;
    if (NSIsEmptyRect(rect) || [child isHidden])
        return;
    if (child->_layer == nil) { // drawn into what its superview has just drawn over; the layers in it keep their pictures
        LBIfNeededView = child;
        @try {
            [child displayRectIgnoringOpacity: rect];
        } @finally {
            LBIfNeededView = nil;
        }
        return;
    }
    BOOL updatesLayer = [child wantsUpdateLayer];
    static const char *trace = (const char *) -1;
    if (trace == (const char *) -1) trace = getenv("LB_TRACE_STALE") ? strdup(getenv("LB_TRACE_STALE")) : NULL;
    if (trace && strcmp(object_getClassName(child), trace) == 0 && !LBStillDrawn(child, rect, updatesLayer)) {
        const LBDrawnState *a = LBDrawnStateOf(child);
        LBDrawnState n = LBPictureOf(child), z = {0};
        if (a == NULL) a = &z;
        fprintf(stderr, "LB_STALE %s %p rect %s drawn %s marked %s bounds %s/%s layer %d size %zux%zu/%zux%zu scale %g/%g appearance %d key %d/%d uses %d/%d colors %d/%d marks %d %d\n", trace, child, [NSStringFromRect(rect) UTF8String], [NSStringFromRect(a->drawn) UTF8String],
                [NSStringFromRect(a->marked) UTF8String], [NSStringFromRect(a->bounds) UTF8String], [NSStringFromRect(n.bounds) UTF8String], a->layer == n.layer, a->width, a->height, n.width, n.height, a->scale, n.scale, a->appearance == n.appearance, a->key, n.key, a->usesKey, n.usesKey,
                a->colors, n.colors, NS_EXTRA(NSView, child)->_needsDisplay, NS_EXTRA(NSView, child)->_invalidRectCount);
    }
    if ((updatesLayer || LBViewOverridesDrawRect(child)) && !LBStillDrawn(child, rect, updatesLayer) && !(!updatesLayer && (LBDrawsItselfLater(child, rect) || LBTakesTurns(child)))) {
        // Where only a strip is missing (scrolled into view), that is drawn, and the subviews over the rest are looked at below.
        NSRect missing = updatesLayer ? rect : LBNotYetDrawn(child, NSIntersectionRect(rect, [child visibleRect]));
        BOOL strip = !updatesLayer && !NSContainsRect(missing, NSIntersectionRect(rect, [child visibleRect]));
        LBIfNeededView = child;
        @try {
            [child displayRectIgnoringOpacity: strip ? missing : rect];
        } @finally {
            LBIfNeededView = nil;
        }
        if (!strip)
            return;
    }
    SubviewSnapshot snapshot;
    takeSubviewSnapshot(child, &snapshot);
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index) {
            NSView *view = snapshot.views[index];
            LBDisplayStaleSubview(view, NSIntersectionRect([child convertRect: rect toView: view], [view bounds]));
        }
    } @finally {
        releaseSubviewSnapshot(&snapshot);
    }
}

// Whether views are being resized step by step (asked by companion/fast_render.m: layers draw in turns then, too).
// (R555: another number after every step, asked by companion/display_pass.m.)
+ (BOOL) _lbResizesLive {
    return LBLiveViews != nil ? 1 + LBResizeSteps % 100 : 0;
}

// R556: what a control or the toolbar draws again and again while a window's edge is dragged, and that looks the same.
// Logic makes a new tab bar above its editors at every step: its picture is that of the one before, if it says the same (0.6 ms).
static NSString *LBTabsKey(NSView *view, CGContextRef port) {
    if (LBLiveViews == nil || view->_layer == nil || ![view isKindOfClass: objc_getClass("NSSegmentedControl")] || object_getClass((id) port) != [NSViewScaledLayerContext class] ||
        ![NSThread isMainThread] || getenv("LB_NO_KEPT_TABS") != NULL)
        return nil;
    id tabs = (id) view;
    NSInteger count = ((NSInteger (*)(id, SEL)) objc_msgSend)(tabs, @selector(segmentCount));
    NSMutableString *key = [objc_getClass("NSMutableString") stringWithFormat: @"%p %ldx%ld %@ %ld %ld %d %d %d", object_getClass(view), (long) CGBitmapContextGetWidth(port), (long) CGBitmapContextGetHeight(port), NSStringFromRect(view->_bounds), (long) count,
                            (long) ((NSUInteger (*)(id, SEL)) objc_msgSend)(tabs, @selector(controlSize)), ((BOOL (*)(id, SEL)) objc_msgSend)(tabs, @selector(isEnabled)), [view->_window isKeyWindow], [NSApp isActive]];
    for (NSInteger i = 0; i < count; i++)
        [key appendFormat: @"|%@ %p %g %d %d", ((id (*)(id, SEL, NSInteger)) objc_msgSend)(tabs, @selector(labelForSegment:), i), ((id (*)(id, SEL, NSInteger)) objc_msgSend)(tabs, @selector(imageForSegment:), i),
             ((CGFloat (*)(id, SEL, NSInteger)) objc_msgSend)(tabs, @selector(widthForSegment:), i), ((BOOL (*)(id, SEL, NSInteger)) objc_msgSend)(tabs, @selector(isEnabledForSegment:), i), ((BOOL (*)(id, SEL, NSInteger)) objc_msgSend)(tabs, @selector(isSelectedForSegment:), i)];
    return key;
}
// The glass under the buttons of the toolbar is made from the window's background, which is the same all along the bar. While a window's edge is
// dragged what was drawn for a group of buttons is laid down again where the group is now (0.8 ms). A group is what the companion library takes
// for one (LBToolbarDraw): buttons side by side. One picture for each part of a pixel a group begins at. LB_NO_KEPT_GLASS=1: drawn every time.
typedef struct { const void *owner; long wide, high; int part; CGImageRef picture; } LBGlass;
static LBGlass LBGlasses[64];
static unsigned LBGlassCount;
static void LBForgetGlass(void) {
    for (unsigned i = 0; i < LBGlassCount; i++)
        CGImageRelease(LBGlasses[i].picture);
    LBGlassCount = 0;
}
static BOOL LBDrawToolbar(NSView *view, NSRect rect, CGContextRef port) {
    static Class bar, item, button;
    static ptrdiff_t overflow;
    if (bar == Nil) {
        bar = objc_getClass("NSToolbarView"), item = objc_getClass("NSToolbarItemView"), button = objc_getClass("NSButton");
        Ivar more = class_getInstanceVariable(bar, "_overflow");
        overflow = more != NULL && getenv("LB_NO_KEPT_GLASS") == NULL ? ivar_getOffset(more) : 0;
    }
    if (object_getClass(view) != bar)
        return NO;
    if (LBLiveViews == nil || overflow == 0 || *(BOOL *) ((char *) view + overflow) || !NSContainsRect(rect, view->_bounds) || ![(id) port isKindOfClass: objc_getClass("O2BitmapContext")] ||
        CGBitmapContextGetBitsPerPixel(port) != 32 || CGBitmapContextGetData(port) == NULL) {
        LBForgetGlass();
        return NO;
    }
    NSRect groups[32];
    const void *owners[32];
    unsigned count = 0;
    for (NSView *each in view->_subviews) {
        if (object_getClass(each) != item || [each isHidden])
            continue;
        NSView *inside = [each->_subviews count] == 1 ? [each->_subviews objectAtIndex: 0] : nil;
        if (inside != nil && ![inside isKindOfClass: button])
            inside = [inside->_subviews count] == 1 ? [inside->_subviews objectAtIndex: 0] : nil;
        if (inside == nil || ![inside isKindOfClass: button])
            continue;
        NSRect f = each->_frame, *last = count > 0 ? &groups[count - 1] : NULL;
        if (last != NULL && last->size.width != 0 && NSMaxX(*last) == f.origin.x && last->origin.y == f.origin.y && last->size.height == f.size.height)
            last->size.width += f.size.width;
        else if (count == 32)
            return NO;
        else
            owners[count] = (const void *) each, groups[count++] = f;
    }
    CGAffineTransform device = CGContextGetUserSpaceToDeviceSpaceTransform(port);
    const long width = (long) CGBitmapContextGetWidth(port), height = (long) CGBitmapContextGetHeight(port);
    LBGlass want[32];
    CGRect at[32];
    BOOL all = YES;
    for (unsigned i = 0; i < count; i++) {
        CGRect px = CGRectApplyAffineTransform(NSRectToCGRect(groups[i]), device);
        at[i] = CGRectIntegral(px);
        want[i] = (LBGlass) {owners[i], (long) at[i].size.width, (long) at[i].size.height, (int) lround((px.origin.x - at[i].origin.x) * 1024) * 2048 + (int) lround((px.origin.y - at[i].origin.y) * 1024), NULL};
        if (at[i].origin.x < 0 || at[i].origin.y < 0 || CGRectGetMaxX(at[i]) > width || CGRectGetMaxY(at[i]) > height) {
            LBForgetGlass();
            return NO;
        }
        for (unsigned k = 0; k < LBGlassCount && want[i].picture == NULL; k++)
            if (LBGlasses[k].owner == want[i].owner && LBGlasses[k].wide == want[i].wide && LBGlasses[k].high == want[i].high && LBGlasses[k].part == want[i].part)
                want[i].picture = LBGlasses[k].picture;
        if (want[i].picture == NULL)
            all = NO;
    }
    if (!all) {
        [view drawRect: rect];
        const uint8_t *bytes = CGBitmapContextGetData(port);
        const size_t row = CGBitmapContextGetBytesPerRow(port);
        for (unsigned i = 0; i < count; i++) {
            if (want[i].picture != NULL)
                continue;
            if (LBGlassCount == sizeof LBGlasses / sizeof *LBGlasses)
                LBForgetGlass();
            CGContextRef part = CGBitmapContextCreate(NULL, (size_t) want[i].wide, (size_t) want[i].high, 8, (size_t) want[i].wide * 4, CGBitmapContextGetColorSpace(port), CGBitmapContextGetBitmapInfo(port));
            if (part == NULL)
                continue;
            for (long y = 0; y < want[i].high; y++)
                memcpy((uint8_t *) CGBitmapContextGetData(part) + (size_t) y * CGBitmapContextGetBytesPerRow(part), bytes + (size_t) ((long) at[i].origin.y + y) * row + (size_t) at[i].origin.x * 4, (size_t) want[i].wide * 4);
            want[i].picture = CGBitmapContextCreateImage(part);
            CGContextRelease(part);
            if (want[i].picture != NULL)
                LBGlasses[LBGlassCount++] = want[i];
        }
        return YES;
    }
    CGAffineTransform pixels = {1, 0, 0, -1, 0, height};
    CGContextSaveGState(port);
    CGContextConcatCTM(port, CGAffineTransformConcat(pixels, CGAffineTransformInvert(device)));
    for (unsigned i = 0; i < count; i++)
        CGContextDrawImage(port, CGRectMake(at[i].origin.x, height - CGRectGetMaxY(at[i]), at[i].size.width, at[i].size.height), want[i].picture);
    CGContextRestoreGState(port);
    return YES;
}
static NSString *LBLastTabs;
static CGImageRef LBLastTabsPicture;
static void LBDrawView(NSView *view, NSRect rect) {
    CGContextRef port = (CGContextRef) [[NSGraphicsContext currentContext] graphicsPort];
    NSString *key = NSContainsRect(rect, view->_bounds) ? LBTabsKey(view, port) : nil;
    if (key == nil) {
        if (!LBDrawToolbar(view, rect, port))
            [view drawRect: rect];
        return;
    }
    if (LBLastTabsPicture != NULL && [key isEqualToString: LBLastTabs]) {
        CGAffineTransform pixels = {1, 0, 0, -1, 0, CGBitmapContextGetHeight(port)};
        CGContextSaveGState(port);
        CGContextConcatCTM(port, CGAffineTransformConcat(pixels, CGAffineTransformInvert(CGContextGetUserSpaceToDeviceSpaceTransform(port))));
        CGContextDrawImage(port, CGRectMake(0, 0, CGBitmapContextGetWidth(port), CGBitmapContextGetHeight(port)), LBLastTabsPicture);
        CGContextRestoreGState(port);
        return;
    }
    [view drawRect: rect];
    CGImageRef made = CGBitmapContextCreateImage(port);
    if (LBLastTabsPicture != NULL)
        CGImageRelease(LBLastTabsPicture);
    LBLastTabsPicture = made;
    [LBLastTabs release];
    LBLastTabs = [key copy];
}
// Whether the rectangles cover the area. A view marked as a whole needs one that contains all of it; for parts it is enough that the parts reach
// around the area, because the area was made from them.
static BOOL drawnRectsCover(NSView *self, const NSRect *rects, NSInteger count, NSRect area) {
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_DRAWN_COVER") != NULL;
    if (off)
        return YES;
    NSRect all = NSZeroRect, within = NSInsetRect(area, 0.01, 0.01);
    for (NSInteger i = 0; i < count; i++) {
        if (NSContainsRect(rects[i], within))
            return YES;
        all = NSUnionRect(all, rects[i]);
    }
    if (NS_EXTRA(NSView, self)->_needsDisplay && NS_EXTRA(NSView, self)->_invalidRects == NULL)
        return NO;
    return NSContainsRect(all, within);
}
- (void) displayRectIgnoringOpacity: (NSRect) rect {
    LBTraceMark(self, "draw", rect);
    static int displayAll = -1;
    if (displayAll < 0)
        displayAll = getenv("LB_DISPLAY_ALL_SUBVIEWS") != NULL;
    BOOL onlyStale = !displayAll && LBIfNeededView == self && viewBeingPrinted == nil;
    LBIfNeededView = nil; // for this call only: what a -drawRect: displays by itself is drawn as asked
    BOOL drawnInParts = NO;
    NSRect visibleRect = [self visibleRect];

    rect = NSIntersectionRect(rect, visibleRect);

    if (NSIsEmptyRect(rect))
        return;

    [self _layerBackSubviewsOverLayerBackedSiblings];

    BOOL shouldFlush = NO, entire = NO;

    // The host collects the log in a buffer. It is written out ten times a second at most (R548; it used to be for every single view).
    static CFAbsoluteTime written;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - written > 0.1 || now < written) {
        written = now;
        fflush(stderr);
    }
    if (LBTraceDrawMatches(self))
        fprintf(stderr, "LB_DRAW displayRectIgnoringOpacity %s canDraw %d\n", class_getName(object_getClass(self)), [self canDraw]);
    if ([self canDraw]) {
        // LogicBridge: see LBBackingContextKey above.
        BOOL layered = _layer != nil && viewBeingPrinted == nil;
        BOOL updatesLayer = layered && [self wantsUpdateLayer];
        BOOL nothingToDraw = layered && !updatesLayer && !LBViewOverridesDrawRect(self) && !NSShowAllViews &&
                             ![NSGraphicsContext inQuartzDebugMode];
        if (LBTraceDrawMatches(self))
            fprintf(stderr, "LB_DRAW display %s layered %d updatesLayer %d nothingToDraw %d rect %s\n",
                    class_getName(object_getClass(self)), layered, updatesLayer, nothingToDraw, [NSStringFromRect(rect) UTF8String]);
        if (nothingToDraw)
            goto subviews;
        NSRect logicalDamage = rect;
        // A view of moderate size with a layer of its own draws all of itself the first time any of it is in sight, as on macOS
        // (its layer has all of it). Drawn as far as it was in sight, a row of a list scrolled into view was drawn again at every step.
        if (layered && !updatesLayer && [_layer isKindOfClass: [NSViewBackingLayer class]] && !NSContainsRect(visibleRect, _bounds) &&
            NSWidth(_bounds) * NSHeight(_bounds) <= 512 * 512 && LBViewOverridesDrawRect(self) && !NSShowAllViews && ![NSGraphicsContext inQuartzDebugMode]) {
            const LBDrawnState *state = LBDrawnStateOf(self);
            LBDrawnState picture = LBPictureOf(self);
            entire = state == NULL || !NSContainsRect(state->drawn, _bounds) || !LBSamePicture(state, &picture);
            if (entire) {
                rect = visibleRect = _bounds;
                clearRectsBeingRedrawn(self);
                NS_EXTRA(NSView, self)->_rectsBeingRedrawn = NSZoneCalloc(NULL, 1, sizeof(NSRect));
                NS_EXTRA(NSView, self)->_rectsBeingRedrawn[0] = rect;
                NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount = 1;
            }
        }
        unsigned keyWindowAsked = LBKeyWindowAsked;
        BOOL focusLocked = NO;
        BOOL drawCompleted = NO;
        BOOL unlockCompleted = NO;
        LBNoBackingFocusScope withoutBackingScope = {self, LBNoBackingFocusScopes};
        if (updatesLayer)
            LBNoBackingFocusScopes = &withoutBackingScope;
        @try {
            // This view must be locked/unlocked prior to drawing subviews otherwise
            // gState changes may affect subviews.
            CFAbsoluteTime perfLock = LBPerfEnabled() ? CFAbsoluteTimeGetCurrent() : 0;
            LBClearBacking = nil;
            LBDisplayedView = self;
            LBDisplayedRect = rect;
            CFAbsoluteTime drawingStarted = LBLiveViews != nil && layered && (NSContainsRect(rect, visibleRect) || [self respondsToSelector: @selector(_lbTellsDamage)]) ? CFAbsoluteTimeGetCurrent() : 0;
            @try {
                [self lockFocus];
            } @finally {
                LBDisplayedView = nil;
            }
            focusLocked = YES;
            BOOL clearBacking = LBClearBacking == self;
            LBClearBacking = nil;
            if (perfLock != 0)
                LBPerfAdd(getenv("LB_PERF_LOCKS") ? class_getName([self class]) : "(lockFocus)", CFAbsoluteTimeGetCurrent() - perfLock, 0);

            NSGraphicsContext *context = [NSGraphicsContext currentContext];
            CGContextRef graphicsPort = [context graphicsPort];

            shouldFlush = [context isDrawingToScreen];

            // Clearing and repainting fractional pixels accumulates old alpha.
            BOOL alignDamage = layered && !updatesLayer && [_layer isKindOfClass: [NSViewBackingLayer class]];
            CGAffineTransform device;
            BOOL alignShared = NO;
            if (alignDamage) {
                device = CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort);
                alignDamage = device.b == 0 && device.c == 0 && device.a != 0 && device.d != 0;
                if (alignDamage && !NSEqualRects(rect, visibleRect))
                    rect = LBLayerDamage(rect, visibleRect, device);
            } else if (!layered && !NSEqualRects(rect, visibleRect)) {
                // In an ancestor's bitmap as well: a clip edge within a pixel leaves a line where translucent things are drawn again.
                device = CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort);
                alignShared = device.b == 0 && device.c == 0 && device.a != 0 && device.d != 0;
                if (alignShared)
                    rect = LBLayerDamage(rect, visibleRect, device);
            }
            NSRect clipRect = alignDamage || alignShared ? LBLayerClip(rect, device) : rect;
            CGContextClipToRect(graphicsPort, clipRect);
            BOOL additionalClip = NO;

            const NSRect *rects;
            NSInteger rectsCount;
            [self getRectsBeingDrawn: &rects count: &rectsCount];
            // R577: what is reported here has to cover what is drawn: the view reads it (Logic's track headers and its arrange area draw only the
            // tracks in it). A view that was marked as a whole while an ancestor had marked parts got only the ancestor's parts, but all of its
            // picture was cleared: after opening the Smart Controls the headers of the tracks above were missing until the next click.
            if (layered && !updatesLayer && !drawnRectsCover(self, rects, rectsCount, logicalDamage)) {
                clearRectsBeingRedrawn(self);
                NS_EXTRA(NSView, self)->_rectsBeingRedrawn = NSZoneCalloc(NULL, 1, sizeof(NSRect));
                NS_EXTRA(NSView, self)->_rectsBeingRedrawn[0] = logicalDamage;
                NS_EXTRA(NSView, self)->_rectsBeingRedrawnCount = 1;
                rects = NS_EXTRA(NSView, self)->_rectsBeingRedrawn;
                rectsCount = 1;
            }
            // If there is only one rect, it's the visible rect - it's already
            // clipped
            if (rectsCount > 1 && !getenv("TOD_NOCLIP")) {
                // The context already clips to this view's visible damage.
                // Intersecting each inherited rectangle with the viewport again
                // creates a fractional mask along its edge. Round the original
                // rectangles in device space, then let the outer clip limit them.
                BOOL covered = NO;
                NSRect local[16], *aligned = NULL;
                BOOL alignRects = alignDamage;
                if (!alignRects) {
                    // A view that draws into an ancestor's bitmap: the ancestor cleared whole pixels of these
                    // rectangles, so this view fills whole ones, or their edges stay half transparent.
                    device = CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort);
                    alignRects = device.b == 0 && device.c == 0 && device.a != 0 && device.d != 0;
                }
                if (alignRects) {
                    for (NSInteger i = 0; i < rectsCount; ++i)
                        if (NSContainsRect(rects[i], logicalDamage)) {
                            covered = YES;
                            break;
                        }
                    if (!covered) {
                        aligned = rectsCount <= 16 ? local : calloc(rectsCount, sizeof(NSRect));
                        if (aligned)
                            for (NSInteger i = 0; i < rectsCount; ++i) {
                                CGRect px = CGRectApplyAffineTransform(NSRectToCGRect(rects[i]), device);
                                CGRect area = CGRectApplyAffineTransform(CGRectIntegral(px), CGAffineTransformInvert(device));
                                aligned[i] = LBLayerClip(NSRectFromCGRect(area), device);
                            }
                    }
                }
                if (!covered) {
                    CGContextClipToRects(graphicsPort, aligned ? aligned : rects, rectsCount);
                    additionalClip = drawnInParts = YES;
                }
                if (aligned && aligned != local)
                    free(aligned);
            }

            // A layer keeps its earlier contents (see -_lockFocusInContext:), so
            // the part being redrawn starts out clear, as a new layer does.
            // An opaque view paints every pixel of what it redraws; clearing first is wasted work for it.
            uint64_t looked = 0;
            uint32_t *before = NULL;
            CGRect lookedAt = CGRectZero;
            if (drawingStarted != 0 && LBExact() && !clearBacking && !updatesLayer && alignDamage && object_getClass((id) graphicsPort) == [NSViewScaledLayerContext class]) {
                LBResizing *resizing = LBResizingOf(self);
                const LBDrawnState *state = LBDrawnStateOf(self);
                if (resizing != NULL && resizing->cost >= 0.0008 && state != NULL) {
                    NSRect known = NSIntersectionRect(state->drawn, NSIntersectionRect(rect, visibleRect));
                    if (NSWidth(known) * NSHeight(known) > 0.4 * NSWidth(rect) * NSHeight(rect)) {
                        lookedAt = CGRectStandardize(CGRectApplyAffineTransform(NSRectToCGRect(known), device));
                        looked = LBLook(graphicsPort, lookedAt);
                        if (looked != 0 && getenv("LB_TRACE_SAME") != NULL && atoi(getenv("LB_TRACE_SAME")) > 1)
                            before = LBLookCopy(graphicsPort);
                    }
                    if (looked == 0)
                        resizing->same = 0;
                }
            }
            // (R560: an opaque one, too, while it is compared: edges between two pixels got denser with every drawing, so that no picture was like the last.)
            // (R584: and an opaque one at a scale such as 1.35: where two of its areas meet between two pixels both cover the pixel only in part, and
            // some of the old picture stayed: thin lines of other tracks' names between the track headers after splitting a region or sorting.)
            static int keepBetween = -1;
            if (keepBetween < 0) keepBetween = getenv("LB_KEEP_BETWEEN_PIXELS") != NULL;
            CGAffineTransform toPixels = CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort);
            BOOL betweenPixels = !keepBetween && (fabs(toPixels.a - floor(toPixels.a + 0.5)) > 0.001 || fabs(toPixels.d - floor(toPixels.d + 0.5)) > 0.001);
            if (_layer != nil && viewBeingPrinted == nil && !updatesLayer && (looked != 0 || betweenPixels || ![self isOpaque]) && !clearBacking && !LBIsEmptyBitmap(graphicsPort)) {
                CFAbsoluteTime perfClear = LBPerfEnabled() ? CFAbsoluteTimeGetCurrent() : 0;
                // Onyx2D uses the enclosing pixel viewport for a rectangular clip.
                // Clear complete pixels inside it, even at a fractional ancestor
                // boundary. Drawing and publishing still use the visible area.
                NSRect clear = alignDamage && !NSEqualRects(visibleRect, _bounds)
                             ? LBLayerDamage(rect, _bounds, device) : rect;
                // (R562: and at the edges of the view: a height of 18.75 pixels left a quarter of the old picture in its last row, a dash where the knob of a
                // slider had been)
                if (alignDamage && NSEqualRects(clear, _bounds)) {
                    CGAffineTransform there = CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort);
                    clear = NSRectFromCGRect(CGRectApplyAffineTransform(CGRectIntegral(CGRectInset(CGRectApplyAffineTransform(NSRectToCGRect(clear), there), 0.01, 0.01)), CGAffineTransformInvert(there)));
                }
                CGContextClearRect(graphicsPort, clear);
                if (object_getClass((id) graphicsPort) == [NSViewScaledLayerContext class] && NSEqualRects(rect, _bounds) && !additionalClip && LBPartialOf(self) == nil) {
                    CGRect cleared = CGRectApplyAffineTransform(NSRectToCGRect(clear), CGContextGetUserSpaceToDeviceSpaceTransform(graphicsPort));
                    if (CGRectContainsRect(CGRectInset(CGRectIntegral(cleared), -0.01, -0.01), CGRectMake(0, 0, CGBitmapContextGetWidth(graphicsPort), CGBitmapContextGetHeight(graphicsPort))))
                        LBUntouch((id) graphicsPort); // all of it (what is drawn next sets it again)
                }
                if (perfClear != 0 && getenv("LB_PERF_CLEARS") != NULL)
                    fprintf(stderr, "LB_CLEARED %s %.2f ms %.0fx%.0f (looked %d)\n", class_getName(object_getClass(self)), (CFAbsoluteTimeGetCurrent() - perfClear) * 1000, NSWidth(rect), NSHeight(rect), looked != 0);
                if (perfClear != 0)
                    LBPerfAdd("(clear layer rect)", CFAbsoluteTimeGetCurrent() - perfClear, rect.size.width * rect.size.height);
            }

            if (layered && !updatesLayer && !additionalClip && !NSShowAllViews &&
                ![NSGraphicsContext inQuartzDebugMode] && NSEqualRects(logicalDamage, visibleRect) &&
                NSEqualRects(rect, visibleRect))
                resetFullBackingFringe(self, context, graphicsPort, rect, clipRect);

            // [_window dirtyRect:[self convertRect:rect toView:nil]];
            if ([NSGraphicsContext inQuartzDebugMode]) {
                [[NSColor yellowColor] set];
                NSRectFill(rect);
            } else {
                NSAppearance *previousAppearance = NSAppearanceBeginCurrentDrawing([self effectiveAppearance]);
                @try {
                    if (_layer != nil && [self wantsUpdateLayer]) {
                        CFAbsoluteTime perfUpdate = LBPerfEnabled() ? CFAbsoluteTimeGetCurrent() : 0;
                        [self updateLayer];
                        if (LBTraceDrawMatches(self)) {
                            CGColorRef bg = [_layer backgroundColor];
                            const CGFloat *v = bg != NULL ? CGColorGetComponents(bg) : NULL;
                            size_t n = bg != NULL ? CGColorGetNumberOfComponents(bg) : 0;
                            fprintf(stderr, "LB_DRAW -[%s updateLayer] layer background %zu: %.3f %.3f %.3f %.3f contents %p\n",
                                    class_getName([self class]), n, n > 0 ? v[0] : -1, n > 1 ? v[1] : -1, n > 2 ? v[2] : -1,
                                    n > 3 ? v[3] : -1, [_layer contents]); fflush(stderr);
                        }
                        if (perfUpdate != 0)
                            LBPerfAdd("(updateLayer)", CFAbsoluteTimeGetCurrent() - perfUpdate, 0);
                        // A custom backing layer may implement -display (e.g. a Metal
                        // blit layer). View invalidation must also invalidate that layer.
                        // The backing layer AppKit made has no drawing of its own, and
                        // displaying it would replace what -updateLayer set as contents.
                        if (![_layer isKindOfClass: [NSViewBackingLayer class]])
                            [_layer setNeedsDisplay];
                    }
                    else if (LBTraceDrawMatches(self)) {
                        fprintf(stderr, "LB_DRAW -[%s drawRect: %s] appearance %s\n", class_getName([self class]),
                                [NSStringFromRect(rect) UTF8String], [[[NSAppearance currentDrawingAppearance] name] UTF8String]);
                        LBTraceDrawDepth++;
                        @try {
                            [self drawRect: rect];
                        } @finally {
                            LBTraceDrawDepth--;
                        }
                    } else if (LBPerfEnabled()) {
                        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
                        LBDrawView(self, rect);
                        LBPerfAdd(class_getName([self class]), CFAbsoluteTimeGetCurrent() - started, rect.size.width * rect.size.height);
                    } else
                        LBDrawView(self, rect);
                } @catch (NSException *problem) {
                    // Reported, and the view counts as drawn, as on macOS: marked as not drawn it was drawn again at once, without end, and nothing
                    // else of the program got a turn any more.
                    [NSApp reportException: problem];
                } @finally {
                    NSAppearanceEndCurrentDrawing(previousAppearance);
                }
                if (NSShowAllViews) {
                    [[self _borderColorForNSShowAllViews] set];
                    NSFrameRect(rect);
                }
            }

            drawCompleted = YES;
            if (drawingStarted != 0) { // with what its picture costs on its way to the GPU
                LBResizing *resizing = LBResizingOf(self);
                CFAbsoluteTime cost = CFAbsoluteTimeGetCurrent() - drawingStarted + (LBIsEmptyBitmap(graphicsPort) ? 0 : rect.size.width * rect.size.height * 2.5e-9);
                if (resizing == NULL && cost >= LBNoticed(self)) {
                    objc_setAssociatedObject(self, &LBResizingKey, [NSMutableData dataWithLength: sizeof(LBResizing)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    resizing = LBResizingOf(self);
                }
                if (looked != 0 && resizing != NULL) {
                    BOOL same = LBLook(graphicsPort, lookedAt) == looked;
                    static int trace = -1;
                    if (trace < 0)
                        trace = getenv("LB_TRACE_SAME") != NULL;
                    if (trace)
                        fprintf(stderr, "LB_SAME %d after %u %.60s cost %.2f looked at %.0fx%.0f px\n", same, resizing->same, object_getClassName(self), cost * 1000, lookedAt.size.width, lookedAt.size.height);
                    resizing->same = same ? resizing->same + 1 : 0;
                    if (!same && (resizing->way & 1) && ++resizing->trials > 2)
                        resizing->trials = 1, resizing->top = !resizing->top;
                    if (before != NULL)
                        LBLookCompare(graphicsPort, lookedAt, before, self);
                }
                if (resizing != NULL && NSContainsRect(rect, visibleRect))
                    resizing->pictured = _bounds.size;
                if (resizing != NULL)
                    resizing->cost = NSContainsRect(rect, visibleRect) ? cost : MAX(cost, resizing->cost * 0.8); // (a part of it may be cheap)
            }
        } @finally {
            @try {
                if (focusLocked) {
                    CFAbsoluteTime perfUnlock = LBPerfEnabled() ? CFAbsoluteTimeGetCurrent() : 0;
                    // Publish only the damage of a successfully completed draw.
                    // Failed drawing retains its original invalidation.
                    NSView *previousDrawnView = LBDrawnRectView;
                    NSRect previousDrawnRect = LBDrawnRect;
                    NSView *previousUnsuccessful = LBUnsuccessfulDrawView;
                    if (drawCompleted) {
                        LBDrawnRectView = self;
                        LBDrawnRect = rect;
                    } else
                        LBUnsuccessfulDrawView = self;
                    @try {
                        [self unlockFocus];
                        unlockCompleted = YES;
                    } @finally {
                        LBDrawnRectView = previousDrawnView;
                        LBDrawnRect = previousDrawnRect;
                        LBUnsuccessfulDrawView = previousUnsuccessful;
                    }
                    if (perfUnlock != 0)
                        LBPerfAdd("(unlockFocus)", CFAbsoluteTimeGetCurrent() - perfUnlock, 0);
                }
            } @finally {
                if (updatesLayer)
                    LBNoBackingFocusScopes = withoutBackingScope.previous;
                if (!drawCompleted || !unlockCompleted)
                    clearRectsBeingRedrawn(self);
            }
        }
        // Of several separate parts only their enclosing rectangle is known here: not recorded, the view counts as stale.
        if (layered && drawCompleted && unlockCompleted && !drawnInParts)
            LBNoteDrawn(self, rect, updatesLayer, LBKeyWindowAsked != keyWindowAsked);
        if (drawCompleted && unlockCompleted && NS_EXTRA(NSView, self)->_layerContext == nil)
            LBAskForTree(self);
        // A child has its own device transform. Propagating the rounded
        // area would grow the damage at every level of the view tree.
        rect = logicalDamage;
    subviews:;

        SubviewSnapshot snapshot;
        takeSubviewSnapshot(self, &snapshot);
        @try {
            for (NSUInteger index = 0; index < snapshot.count; ++index) {
                NSView *child = snapshot.views[index];
                NSRect check = [self convertRect: rect toView: child];

                check = NSIntersectionRect(check, [child bounds]);

                if (onlyStale) {
                    LBFromWindowFrame = _superview == nil && _layer == nil;
                    LBDisplayStaleSubview(child, check);
                    LBFromWindowFrame = NO;
                }
                else if (!NSIsEmptyRect(check))
                    [child displayRectIgnoringOpacity: check];
            }
        } @finally {
            releaseSubviewSnapshot(&snapshot);
        }

        if (anySubviewShowsFocusRing(self)) {
            [self lockFocus];
            BOOL ringsCompleted = NO;
            @try {
                CGContextRef port = [[NSGraphicsContext currentContext] graphicsPort];
                CGContextClipToRect(port, rect);
                drawSubviewFocusRings(self, port);
                ringsCompleted = YES;
            } @finally {
                NSView *previousUnsuccessful = LBUnsuccessfulDrawView;
                if (!ringsCompleted)
                    LBUnsuccessfulDrawView = self;
                @try {
                    [self unlockFocus];
                } @finally {
                    LBUnsuccessfulDrawView = previousUnsuccessful;
                }
            }
        }
    }

    // In a window's display pass the tree is composited once, after all marked views have drawn (the event loop renders what
    // was asked for before it waits, see -nextEventMatchingMask:...), not once more for the view at the top.
    if (onlyStale && NS_EXTRA(NSView, self)->_layerContext != nil && LBEventLoopRenders()) {
        [(id) NS_EXTRA(NSView, self)->_layerContext startTimerIfNeeded];
        shouldFlush = NO;
    } else if (LBPerfEnabled() && NS_EXTRA(NSView, self)->_layerContext != nil) {
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        [NS_EXTRA(NSView, self)->_layerContext render];
        LBPerfAdd("(layer tree render)", CFAbsoluteTimeGetCurrent() - started, 0);
    } else
        [NS_EXTRA(NSView, self)->_layerContext render];

    // Don't do anything to interfere with what will be drawn in non-debug mode
    if ([NSGraphicsContext inQuartzDebugMode] == NO) {
        removeRectFromInvalidInVisibleRect(self, entire ? _bounds : rect, visibleRect);

        // Rects being drawn are only valid while we redraw
        clearRectsBeingRedrawn(self);
    }

    if (shouldFlush) {
        [NS_EXTRA(NSView, self)->_layerContext flush];

        // We do the flushWindow here. If any of the display* methods are being
        // used, you want it to update on screen immediately. If the view
        // hierarchy is being displayed as needed at the end of an event,
        // flushing will be disabled and this will just mark the window as
        // needing flushing which will happen when all the views have finished
        // being displayed
        [[self window] flushWindow];
    }
}

- (void) displayRectIgnoringOpacity: (NSRect) rect
                          inContext: (NSGraphicsContext *) context
{
    NSUnimplementedMethod();
}

- (void) drawRect: (NSRect) rect {
    // do nothing
}

- (BOOL) autoscroll: (NSEvent *) event {
    return [[self superview] autoscroll: event];
}

- (void) scrollRect: (NSRect) rect by: (NSSize) delta {
    NSPoint point = rect.origin;

    point.x += delta.width;
    point.y += delta.height;

    if ([self lockFocusIfCanDraw]) {
        NSCopyBits([self gState], rect, point);
        [self unlockFocus];
    }
}

// A view that draws its whole frame is taken to handle the clicks in it; a
// transparent one lets them through to the window background.
- (BOOL) mouseDownCanMoveWindow {
    return ![self isOpaque];
}

- (void) print: sender {
    [[NSPrintOperation printOperationWithView: self] runOperation];
}

- (void) beginDocument {
    viewBeingPrinted = self;
}

- (void) endDocument {
    viewBeingPrinted = nil;
}

- (void) beginPageInRect: (NSRect) rect atPlacement: (NSPoint) placement {
    CGContextRef graphicsPort = NSCurrentGraphicsPort();
    CGRect mediaBox = NSMakeRect(0, 0, rect.size.width, rect.size.height);
    NSPrintOperation *operation = [NSPrintOperation currentOperation];
    CGFloat scale = [self _printScaleOfOperation: operation];
    CGAffineTransform transform = CGAffineTransformIdentity;

    [NSCurrentFocusStack() addObject: self];

    // A page of a PrintCore job is begun by the operation, in the session that owns the context; a second begin
    // would leave that page open
    if (![operation _printCorePageIsOpen])
        CGContextBeginPage(graphicsPort, &mediaBox);
    CGContextSaveGState(graphicsPort);

    // The rectangle of the view lands on the page at the placement (its lower left corner, or its upper left
    // one for a flipped view), scaled by the scaling factor of the print info, and nothing outside it is drawn.
    CGContextClipToRect(graphicsPort, CGRectMake(placement.x, placement.y, rect.size.width * scale,
                                                 rect.size.height * scale));
    if ([self isFlipped]) {
        transform = CGAffineTransformTranslate(transform, placement.x, placement.y + rect.size.height * scale);
        transform = CGAffineTransformScale(transform, scale, -scale);
    } else {
        transform = CGAffineTransformTranslate(transform, placement.x, placement.y);
        transform = CGAffineTransformScale(transform, scale, scale);
    }
    transform = CGAffineTransformTranslate(transform, -rect.origin.x, -rect.origin.y);

    CGContextConcatCTM(graphicsPort, transform);

    [self setUpGState];
}

// The scale the pages of a printing operation have; the PDF and EPS operations are made at the size of the view.
- (CGFloat) _printScaleOfOperation: (NSPrintOperation *) operation {
    CGFloat scale = [operation _usesPrintCore] ? [[operation printInfo] scalingFactor] : 1;

    return scale > 0 ? scale : 1;
}

- (void) endPage {
    CGContextRef graphicsPort = NSCurrentGraphicsPort();

    CGContextRestoreGState(graphicsPort);
    if (![[NSPrintOperation currentOperation] _printCorePageIsOpen])
        CGContextEndPage(graphicsPort);
    [NSCurrentFocusStack() removeLastObject];
}

- (NSAttributedString *) pageHeader {
    NSUnimplementedMethod();
    return nil;
}

- (NSAttributedString *) pageFooter {
    NSUnimplementedMethod();
    return nil;
}

// The window's document's display name, else the window's title.
- (NSString *) printJobTitle {
    NSWindow *window = [self window];
    NSDocument *document = [[window windowController] document];
    if (document != nil)
        return [document displayName];
    NSString *title = [window title];
    return [title length] > 0 ? title : nil;
}

- (void) drawSheetBorderWithSize: (NSSize) size {
    NSUnimplementedMethod();
}

- (void) drawPageBorderWithSize: (NSSize) size {
    NSUnimplementedMethod();
}

- (CGFloat) widthAdjustLimit {
    return 0.5;
}

- (CGFloat) heightAdjustLimit {
    return 0.5;
}

- (void) adjustPageWidthNew: (CGFloat *) adjusted
                       left: (CGFloat) left
                      right: (CGFloat) right
                      limit: (CGFloat) limit
{
    // FIX, give subviews a chance
}

- (void) adjustPageHeightNew: (CGFloat *) adjust
                         top: (CGFloat) top
                      bottom: (CGFloat) bottom
                       limit: (CGFloat) limit
{
    // FIX, give subviews a chance
}

- (BOOL) knowsPageRange: (NSRange *) range {
    return NO;
}

// The place of a page of the view on the paper: the upper left corner of the printable area (the page inside its
// margins), or the middle of it in the direction the print info centers in. The rectangle is as large on the paper
// as the scaling factor makes it. The operations that make PDF or EPS data have no paper: the rectangle is the page.
- (NSPoint) locationOfPrintRect: (NSRect) rect {
    NSPrintOperation *operation = [NSPrintOperation currentOperation];

    if (operation == nil || ![operation _usesPrintCore])
        return NSZeroPoint;

    NSPrintInfo *printInfo = [operation printInfo];
    NSRect area = [printInfo _printableArea];
    CGFloat scale = [self _printScaleOfOperation: operation];
    CGFloat width = rect.size.width * scale;
    CGFloat height = rect.size.height * scale;
    NSPoint location;

    location.x = [printInfo isHorizontallyCentered] ? NSMinX(area) + (NSWidth(area) - width) / 2 : NSMinX(area);
    location.y = [printInfo isVerticallyCentered] ? NSMinY(area) + (NSHeight(area) - height) / 2
                                                   : NSMaxY(area) - height;
    return location;
}

- (NSRect) rectForPage: (NSInteger) page {
    return NSZeroRect;
}

- (NSData *) dataWithEPSInsideRect: (NSRect) rect {
    NSMutableData *result = [NSMutableData data];
    NSPrintOperation *operation =
            [NSPrintOperation EPSOperationWithView: self
                                        insideRect: rect
                                            toData: result];

    [operation runOperation];

    return result;
}

- (NSData *) dataWithPDFInsideRect: (NSRect) rect {
    NSMutableData *result = [NSMutableData data];
    NSPrintOperation *operation =
            [NSPrintOperation PDFOperationWithView: self
                                        insideRect: rect
                                            toData: result];

    [operation runOperation];

    return result;
}

- (void) writeEPSInsideRect: (NSRect) rect
               toPasteboard: (NSPasteboard *) pasteboard
{
    NSData *data = [self dataWithEPSInsideRect: rect];

    [pasteboard declareTypes: [NSArray arrayWithObject: NSPostScriptPboardType]
                       owner: nil];
    [pasteboard setData: data forType: NSPostScriptPboardType];
}

- (void) writePDFInsideRect: (NSRect) rect
               toPasteboard: (NSPasteboard *) pasteboard
{
    NSData *data = [self dataWithPDFInsideRect: rect];

    [pasteboard declareTypes: [NSArray arrayWithObject: NSPDFPboardType]
                       owner: nil];
    [pasteboard setData: data forType: NSPDFPboardType];
}

- (void) dragImage: (NSImage *) image
                at: (NSPoint) location
            offset: (NSSize) offset
             event: (NSEvent *) event
        pasteboard: (NSPasteboard *) pasteboard
            source: source
         slideBack: (BOOL) slideBack
{
    [self _dragImage: image
        atWindowLocation: [self convertPoint: location toView: nil]
                  offset: offset
                   event: event
              pasteboard: pasteboard
                  source: source
               slideBack: slideBack];
}

// Writes each item's writer to the drag pasteboard as an item of its own; the drag itself starts when the event
// handler that called this has returned
- (NSDraggingSession *) beginDraggingSessionWithItems: (NSArray<NSDraggingItem *> *) items
                                                event: (NSEvent *) event
                                               source: (id<NSDraggingSource>) source
{
    // QUIRK: an item whose dragging frame has a zero size raises NSRangeException. Not documented. Evidence: black-box observation on macOS 26.7.3 and 10.14.4 (tier 2; darling's tests/collection-view.md).
    // Test: appkit-dragging-session.m test_begin_returns_session_with_pasteboard_items
    for (NSDraggingItem *item in items)
        if (NSEqualSizes([item draggingFrame].size, NSZeroSize))
            [NSException raise: NSRangeException
                        format: @"NSDraggingItem.draggingFrame cannot be set to a zero size %@",
                                NSStringFromRect([item draggingFrame])];

    // QUIRK: while a session is waiting to start or running, another one is
    // not started and nil is returned. Not documented. Evidence: black-box
    // observation on macOS 26.7.3 (tier 2): a second call made before the run
    // loop ran the first drag returns nil (an item with a zero-size frame
    // still raises first).
    // Test: tests/appkit-dragging-session.m, "a second session waits for none".
    if ([NSDraggingSession _isSessionPendingOrRunning])
        return nil;

    NSPasteboard *pasteboard = [NSPasteboard pasteboardWithName: NSPasteboardNameDrag];
    NSMutableArray *writers = [NSMutableArray arrayWithCapacity: [items count]];
    for (NSDraggingItem *item in items)
        [writers addObject: [item item]];
    [pasteboard clearContents];
    [pasteboard writeObjects: writers];

    NSDraggingSession *session = [[NSDraggingSession alloc] _initWithItems: items
                                                                      view: self
                                                                     event: event
                                                                    source: source
                                                                pasteboard: pasteboard];
    [session _scheduleStart];
    return [session autorelease];
}

// -dragImage:at:..., with the image's corner already in the window's coordinates
- (void) _dragImage: (NSImage *) image
     atWindowLocation: (NSPoint) location
               offset: (NSSize) offset
                event: (NSEvent *) event
           pasteboard: (NSPasteboard *) pasteboard
               source: (id) source
            slideBack: (BOOL) slideBack
{
    if ([NSDraggingManager draggingManager] == nil) {
        // The window runs the drag in-process.
        [[self window] dragImage: image
                              at: location
                          offset: offset
                           event: event
                      pasteboard: pasteboard
                          source: source
                       slideBack: slideBack];
        return;
    }
    [[NSDraggingManager draggingManager] dragImage: image
                                                at: location
                                            offset: offset
                                             event: event
                                        pasteboard: pasteboard
                                            source: source
                                         slideBack: slideBack];
}

- (BOOL) dragFile: (NSString *) path
         fromRect: (NSRect) rect
        slideBack: (BOOL) slideBack
            event: (NSEvent *) event
{
    NSUnimplementedMethod();
    return NO;
}

- (BOOL) acceptsFirstResponder {
    return NO;
}

- (void) scrollWheel: (NSEvent *) event {
    NSScrollView *scrollView = [self enclosingScrollView];

    if (scrollView == nil || scrollView == self) {
        [super scrollWheel: event];
    } else {
        [scrollView scrollWheel: event];
    }
}

- (BOOL) performKeyEquivalent: (NSEvent *) event {
    int i, count = [_subviews count];

    for (i = 0; i < count; i++) {
        NSView *check = [_subviews objectAtIndex: i];

        if ([check performKeyEquivalent: event])
            return YES;
    }
    return NO;
}

- (BOOL) performMnemonic: (NSString *) string {
    NSUnimplementedMethod();
    return NO;
}

- (void) setMenu: (NSMenu *) menu {
    menu = [menu retain];
    [NS_EXTRA(NSView, self)->_menu release];
    NS_EXTRA(NSView, self)->_menu = menu;
}

- (void) rightMouseDown: (NSEvent *) event {
    NSMenu *menu = [self menuForEvent: event];

    // A view with no context menu for the click leaves it to the next responder.
    if (menu == nil) {
        [super rightMouseDown: event];
        return;
    }
    [NSMenu popUpContextMenu: menu
                   withEvent: event
                     forView: self];
}

// default NSDraggingDestination
- (NSDragOperation) draggingEntered: (id<NSDraggingInfo>) sender {
    return NSDragOperationNone;
}

- (NSDragOperation) draggingUpdated: (id<NSDraggingInfo>) sender {
    return [sender draggingSourceOperationMask];
}

- (void) draggingExited: (id<NSDraggingInfo>) sender {
    // do nothing
}

- (BOOL) prepareForDragOperation: (id<NSDraggingInfo>) sender {
    // Apple documents prepareForDragOperation: as optional; an absent implementation
    // is treated as accepting (prepared to receive data). Return YES by default so
    // views implementing draggingEntered: and performDragOperation: accept drops.
    return YES;
}

- (BOOL) performDragOperation: (id<NSDraggingInfo>) sender {
    return NO;
}

- (void) concludeDragOperation: (id<NSDraggingInfo>) sender {
    // do nothing
}

- (NSArray *) _draggedTypes {
    return NS_EXTRA(NSView, self)->_draggedTypes;
}

- (BOOL) dragPromisedFilesOfTypes: (NSArray *) types
                         fromRect: (NSRect) rect
                           source: (id) source
                        slideBack: (BOOL) slideBack
                            event: (NSEvent *) event
{
    NSUnimplementedMethod();
    return NO;
}

- (NSPoint) convertPointFromBase: (NSPoint) aPoint; {
    return aPoint;
}

- (NSPoint) convertPointToBase: (NSPoint) aPoint; {
    return aPoint;
}

- (NSSize) convertSizeFromBase: (NSSize) aSize {
    return aSize;
}

- (NSSize) convertSizeToBase: (NSSize) aSize {
    return aSize;
}

- (NSRect) convertRectFromBase: (NSRect) aRect {
    return aRect;
}

- (NSRect) convertRectToBase: (NSRect) aRect {
    return aRect;
}

static NSRect scaleRect(NSRect rect, CGFloat scale) {
    return NSMakeRect(rect.origin.x * scale, rect.origin.y * scale,
                      rect.size.width * scale, rect.size.height * scale);
}

static CGFloat backingScaleFactor(NSView *view) {
    NSWindow *window = [view window];
    return window != nil ? [window backingScaleFactor] : 1.0;
}

- (NSRect) convertRectToBacking: (NSRect) rect {
    return scaleRect(rect, backingScaleFactor(self));
}

- (NSRect) convertRectFromBacking: (NSRect) rect {
    return scaleRect(rect, 1.0 / backingScaleFactor(self));
}

- (NSPoint) convertPointToBacking: (NSPoint) point {
    return [self convertRectToBacking: (NSRect){point, NSZeroSize}].origin;
}

- (NSPoint) convertPointFromBacking: (NSPoint) point {
    return [self convertRectFromBacking: (NSRect){point, NSZeroSize}].origin;
}

- (NSSize) convertSizeToBacking: (NSSize) size {
    return [self convertRectToBacking: (NSRect){NSZeroPoint, size}].size;
}

- (NSSize) convertSizeFromBacking: (NSSize) size {
    return [self convertRectFromBacking: (NSRect){NSZeroPoint, size}].size;
}

- (void) showDefinitionForAttributedString: (NSAttributedString *) string
                                   atPoint: (NSPoint) origin
{
    NSUnimplementedMethod();
}

// No implicit animations: a view animates only what its animations dictionary or an animation group asks for.
+ defaultAnimationForKey: (NSString *) key {
    return nil;
}

// The documented NSAnimatablePropertyContainer proxy: setting a property through it changes the view, as
// setting it on the view itself does (no animation is run, see NSAnimatorProxy).
- animator {
    return [NSAnimatorProxy animatorProxyForTarget: self];
}

- (NSDictionary *) animations {
    return NS_EXTRA(NSView, self)->_animations;
}

- animationForKey: (NSString *) key {
    return [NS_EXTRA(NSView, self)->_animations objectForKey: key];
}

- (void) setAnimations: (NSDictionary *) dictionary {
    dictionary = [dictionary copy];
    [NS_EXTRA(NSView, self)->_animations release];
    NS_EXTRA(NSView, self)->_animations = dictionary;
}

#ifdef __BLOCKS__
- (void) showDefinitionForAttributedString: (NSAttributedString *) string
                                     range: (NSRange) range
                                   options: (NSDictionary *) options
                    baselineOriginProvider:
                            (NSPoint (^)(NSRange adjustedRange)) originProvider
{
    NSUnimplementedMethod();
}
#endif

- (NSString *) description {
    return [NSString stringWithFormat: @"<%@[%p] frame: %@>", [self class],
                                       self, NSStringFromRect(_frame)];
}

+ (IBMetricsTable *) ibLayoutMetrics {
    NSUnimplementedMethod();
    return nil;
}

- (void) _nsib_setUsesPointIntegralizationForLayout: (BOOL) usesPointIntegralizationForLayout {
    NSUnimplementedMethod();
}

- (void) _setDefaultLayoutPriorities {
    NS_EXTRA(NSView, self)->_hasHorizontalContentHuggingPriority = NO;
    NS_EXTRA(NSView, self)->_hasVerticalContentHuggingPriority = NO;
    NS_EXTRA(NSView, self)->_horizontalContentCompressionResistancePriority = NSLayoutPriorityDefaultHigh;
    NS_EXTRA(NSView, self)->_verticalContentCompressionResistancePriority = NSLayoutPriorityDefaultHigh;
}

- (NSLayoutPriority) _defaultContentHuggingPriorityForOrientation: (NSLayoutConstraintOrientation) orientation {
    return NSLayoutPriorityDefaultLow;
}

- (NSLayoutPriority) contentHuggingPriorityForOrientation: (NSLayoutConstraintOrientation) orientation {
    if (orientation == NSLayoutConstraintOrientationHorizontal) {
        if (NS_EXTRA(NSView, self)->_hasHorizontalContentHuggingPriority)
            return NS_EXTRA(NSView, self)->_horizontalContentHuggingPriority;
    } else {
        if (NS_EXTRA(NSView, self)->_hasVerticalContentHuggingPriority)
            return NS_EXTRA(NSView, self)->_verticalContentHuggingPriority;
    }
    return [self _defaultContentHuggingPriorityForOrientation: orientation];
}

- (void) setContentHuggingPriority: (NSLayoutPriority) contentHuggingPriority forOrientation: (NSLayoutConstraintOrientation) orientation {
    // Compare with the effective priority: a view without its own value
    // reports its class default, which may differ from what is stored.
    NSLayoutPriority previous = [self contentHuggingPriorityForOrientation: orientation];
    if (orientation == NSLayoutConstraintOrientationHorizontal) {
        NS_EXTRA(NSView, self)->_horizontalContentHuggingPriority = contentHuggingPriority;
        NS_EXTRA(NSView, self)->_hasHorizontalContentHuggingPriority = YES;
    } else {
        NS_EXTRA(NSView, self)->_verticalContentHuggingPriority = contentHuggingPriority;
        NS_EXTRA(NSView, self)->_hasVerticalContentHuggingPriority = YES;
    }
    if (previous != contentHuggingPriority) {
        layoutInputsChanged(self);
        [[self superview] _subviewContentHuggingPriorityDidChange: self];
    }
}

- (void) _subviewContentHuggingPriorityDidChange: (NSView *) subview {
}

- (NSLayoutPriority) contentCompressionResistancePriorityForOrientation: (NSLayoutConstraintOrientation) orientation {
    if (orientation == NSLayoutConstraintOrientationHorizontal) {
        return NS_EXTRA(NSView, self)->_horizontalContentCompressionResistancePriority;
    } else {
        return NS_EXTRA(NSView, self)->_verticalContentCompressionResistancePriority;
    }
}

- (void) setContentCompressionResistancePriority: (NSLayoutPriority) contentCompressionResistancePriority forOrientation: (NSLayoutConstraintOrientation) orientation {
    NSLayoutPriority *slot = orientation == NSLayoutConstraintOrientationHorizontal
                                     ? &NS_EXTRA(NSView, self)->_horizontalContentCompressionResistancePriority
                                     : &NS_EXTRA(NSView, self)->_verticalContentCompressionResistancePriority;
    if (*slot == contentCompressionResistancePriority)
        return;
    *slot = contentCompressionResistancePriority;
    layoutInputsChanged(self);
}

- (NSSize) intrinsicContentSize {
    return NSMakeSize(NSViewNoIntrinsicMetric, NSViewNoIntrinsicMetric);
}

// What the constraint solver reads as the view's intrinsic size. It is the public size unless a view
// class has a size that is known to the layout only (NSTextField: wrapped text height).
- (NSSize) _intrinsicContentSizeForLayout {
    return [self intrinsicContentSize];
}

- (NSUserInterfaceLayoutDirection) userInterfaceLayoutDirection {
    return NS_EXTRA(NSView, self)->_hasExplicitUserInterfaceLayoutDirection
                   ? NS_EXTRA(NSView, self)->_userInterfaceLayoutDirection
                   : [NSApp userInterfaceLayoutDirection];
}

- (void) setUserInterfaceLayoutDirection:
        (NSUserInterfaceLayoutDirection) direction
{
    // QUIRK: any non-zero direction is stored as right-to-left (1), and out-of-range values do not
    // raise. Not documented. Evidence: black-box observation on macOS 26.7.3 (tier 2, MAC-EVIDENCE
    // MC26.3, setting 2, 99 and -1 each read back 1).
    // Test: tests/appkit-view-layout-direction.m (out-of-range directions read back as 1)
    direction = direction != 0 ? NSUserInterfaceLayoutDirectionRightToLeft
                               : NSUserInterfaceLayoutDirectionLeftToRight;
    BOOL changed = [self userInterfaceLayoutDirection] != direction;
    NS_EXTRA(NSView, self)->_hasExplicitUserInterfaceLayoutDirection = YES;
    NS_EXTRA(NSView, self)->_userInterfaceLayoutDirection = direction;
    if (!changed)
        return;
    layoutInputsChanged(self);
    [self setNeedsDisplay: YES];
}

- (void) invalidateIntrinsicContentSize {
    // A view that is laid out with constraints has its intrinsic size taken into the layout when the
    // constraints are updated, so it is queued for an update; the next layout pass reads the size again.
    // QUIRK: a view whose autoresizing mask is translated into constraints is not queued, and
    // -needsLayout of the view and its superview does not change. Not documented. Evidence: black-box
    // observation on macOS 26.7.3 and 10.14.4 (tier 2, MAC-EVIDENCE V619).
    // Test: tests/appkit-view-invalidate-intrinsic-size.m (flags after invalidation)
    if (![self translatesAutoresizingMaskIntoConstraints]) {
        if (!NS_EXTRA(NSView, self)->_needsUpdateConstraints)
            NS_EXTRA(NSView, self)->_updateOnlyForIntrinsicSize = YES;
        NS_EXTRA(NSView, self)->_needsUpdateConstraints = YES;
        LBConstraintFlagsSet();
    }
    // Not an input change of its own: the next pass over the tree reads the size again and is skipped when it
    // is what the last pass used, as it is for a label that gets a text of the same width.
    NS_EXTRA(NSView, self)->_intrinsicInvalidatedAt = DarlingLayoutIntrinsicSizeInvalidated();
    DarlingLayoutViewChanged(self, NO);
    [self->_window setViewsNeedDisplay: YES];
    [[self superview] _subviewIntrinsicContentSizeDidChange: self];
}

- (uint64_t) _intrinsicInvalidatedAt {
    return NS_EXTRA(NSView, self)->_intrinsicInvalidatedAt;
}

- (void) _subviewIntrinsicContentSizeDidChange: (NSView *) subview {
}

- (NSArray *) constraints {
    return NS_EXTRA(NSView, self)->_constraints ? [[NS_EXTRA(NSView, self)->_constraints copy] autorelease] : [NSArray array];
}

- (void) _constraintNamingDidChange {
}

// Tells the views a constraint names, other than the one that stores it, that they are named or no longer named.
- (void) _noteItemsOfConstraint: (NSLayoutConstraint *) constraint {
    id first = [constraint firstItem], second = [constraint secondItem];

    if (first != self && [first isKindOfClass: [NSView class]])
        [first _constraintNamingDidChange];
    if (second != self && second != first && [second isKindOfClass: [NSView class]])
        [second _constraintNamingDidChange];
}

// R578: a toolbar item as large as its view asks for is measured again before the next layout when a constraint inside it changes. It was
// measured only when the view's own intrinsic size changed: Logic's display, set to a wider mode, stayed cut off at its old width.
static void LBToolbarItemConstraintsChanged(NSView *self) {
    static Class itemView;
    if (itemView == Nil) itemView = objc_getClass("NSToolbarItemView");
    for (NSView *view = self; view != nil; view = view->_superview)
        if (object_getClass(view) == itemView) {
            [view _lbConstraintsInsideChanged];
            LBConstraintFlagsSet();
            return;
        }
}

- (void) addConstraint: (NSLayoutConstraint *) constraint {
    if ([NS_EXTRA(NSView, self)->_constraints containsObject: constraint])
        return;
    if (NS_EXTRA(NSView, self)->_constraints == nil)
        NS_EXTRA(NSView, self)->_constraints = [[NSMutableArray alloc] init];
    [NS_EXTRA(NSView, self)->_constraints addObject: constraint];
    [constraint _attachToOwner: self];
    [self setNeedsUpdateConstraints: YES];
    LBToolbarItemConstraintsChanged(self);
    [self _noteItemsOfConstraint: constraint];
}

- (void) addConstraints: (NSArray *) constraints {
    for (NSLayoutConstraint *constraint in constraints)
        [self addConstraint: constraint];
}

- (void) removeConstraint: (NSLayoutConstraint *) constraint {
    if (![NS_EXTRA(NSView, self)->_constraints containsObject: constraint])
        return;
    // Keep it alive until the owner link is cleared.
    [[constraint retain] autorelease];
    [NS_EXTRA(NSView, self)->_constraints removeObject: constraint];
    [constraint _detachFromOwner: self];
    [self setNeedsUpdateConstraints: YES];
    LBToolbarItemConstraintsChanged(self);
    [self _noteItemsOfConstraint: constraint];
}

// Sent by an installed constraint whose constant or priority changed.
- (void) _layoutConstraintDidChange: (NSLayoutConstraint *) constraint {
    layoutInputsChanged(self);
    LBToolbarItemConstraintsChanged(self);
}

- (void) removeConstraints: (NSArray *) constraints {
    for (NSLayoutConstraint *constraint in constraints)
        [self removeConstraint: constraint];
}

static char installedViewLayoutGuidesKey;

static NSMutableArray *installedViewLayoutGuides(NSView *view, BOOL create) {
    NSMutableArray *guides = objc_getAssociatedObject(view, &installedViewLayoutGuidesKey);
    if (guides == nil && create) {
        guides = [NSMutableArray array];
        objc_setAssociatedObject(view, &installedViewLayoutGuidesKey, guides,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return guides;
}

- (NSArray *) layoutGuides {
    NSArray *guides = installedViewLayoutGuides(self, NO);
    return guides ? [[guides copy] autorelease] : [NSArray array];
}

- (void) addLayoutGuide: (NSLayoutGuide *) guide {
    if (guide == nil) return;
    NSView *oldOwner = [guide owningView];
    if (oldOwner != nil && oldOwner != self) {
        [oldOwner removeLayoutGuide: guide];
    }
    NSMutableArray *guides = installedViewLayoutGuides(self, YES);
    if (![guides containsObject: guide]) {
        [guides addObject: guide];
        [guide setOwningView: self];
        layoutInputsChanged(self);
    }
}

- (void) removeLayoutGuide: (NSLayoutGuide *) guide {
    if (guide == nil) return;
    NSMutableArray *guides = installedViewLayoutGuides(self, NO);
    if ([guides containsObject: guide]) {
        [guides removeObject: guide];
        if ([guide owningView] == self)
            [guide setOwningView: nil];
        layoutInputsChanged(self);
    }
}

@end

@implementation NSView (NSViewGestureRecognizers)

- (NSArray *) gestureRecognizers {
    return NS_EXTRA(NSView, self)->_gestureRecognizers != nil ? [[NS_EXTRA(NSView, self)->_gestureRecognizers copy] autorelease]
                                      : [NSArray array];
}

- (void) setGestureRecognizers: (NSArray *) recognizers {
    for (NSGestureRecognizer *recognizer in [self gestureRecognizers])
        [self removeGestureRecognizer: recognizer];
    for (NSGestureRecognizer *recognizer in recognizers)
        [self addGestureRecognizer: recognizer];
}

// A recognizer belongs to one view; adding it here takes it from any other.
- (void) addGestureRecognizer: (NSGestureRecognizer *) recognizer {
    if ([recognizer view] == self)
        return;
    [[recognizer view] removeGestureRecognizer: recognizer];
    if (NS_EXTRA(NSView, self)->_gestureRecognizers == nil)
        NS_EXTRA(NSView, self)->_gestureRecognizers = [[NSMutableArray alloc] init];
    [NS_EXTRA(NSView, self)->_gestureRecognizers addObject: recognizer];
    [recognizer _setView: self];
}

- (void) removeGestureRecognizer: (NSGestureRecognizer *) recognizer {
    if ([recognizer view] != self)
        return;
    [recognizer _setView: nil];
    [NS_EXTRA(NSView, self)->_gestureRecognizers removeObjectIdenticalTo: recognizer];
}

@end

@implementation NSView (NSViewHooks)

- (void) prepareContentInRect: (NSRect) rect {
    // The recommended area is simply adopted.
    [self setPreparedContentRect: rect];
}

+ (BOOL) isCompatibleWithResponsiveScrolling {
    return YES;
}

- (NSRect) rectForSmartMagnificationAtPoint: (NSPoint) location
                                     inRect: (NSRect) visibleRect
{
    // Documented default: no suggestion, which makes the scroll view fall
    // back to its own smart magnification.
    return NSZeroRect;
}

- (BOOL) allowsVibrancy {
    return NO;
}

- (void) noteFocusRingMaskChanged {
    // Only a view that is drawing a ring has anything to redraw.
    if (focusRingViewForResponder([[self window] firstResponder]) != self)
        return;

    [self _focusRingStateChanged];
}

- (void) willOpenMenu: (NSMenu *) menu withEvent: (NSEvent *) event {
    // Notification hook; the default implementation does nothing.
}

- (void) didCloseMenu: (NSMenu *) menu withEvent: (NSEvent *) event {
    // Notification hook; the default implementation does nothing.
}

@end

@implementation NSView (NSViewLayerGeometry)

- (BOOL) layerUsesCoreImageFilters {
    return NS_EXTRA(NSView, self)->_layerUsesCoreImageFilters;
}

- (void) setLayerUsesCoreImageFilters: (BOOL) flag {
    NS_EXTRA(NSView, self)->_layerUsesCoreImageFilters = flag;
}

// In the old layout the layer's y axis points up, so a flipped view's y axis is mirrored within its bounds to get to
// layer coordinates (and back, which is the same mirroring). In the new layout the layer's own coordinates are
// flipped like the view's (geometryFlipped), so the value is unchanged.
// QUIRK: the old layout mirrors like this; the new one returns the value unchanged for a layer-backed flipped view. Which one
// applies follows the layer layout, see layersUseGeometryFlipped. Evidence: black-box observation on macOS 10.14.4 (x86_64
// and i386, SDK 10.7: mirrored, SDK 10.14: unchanged) and 26.7.3 (unchanged), tier 2.
// Test: appkit-view-geometry-api (old layout), appkit-layer-flipped-geometry-sdk (both).
- (NSPoint) _layerPoint: (NSPoint) point {
    if ([self layer] == nil || ![self isFlipped] || layersUseGeometryFlipped())
        return point;
    NSRect bounds = [self bounds];
    point.y = NSMinY(bounds) + NSMaxY(bounds) - point.y;
    return point;
}

- (NSPoint) convertPointToLayer: (NSPoint) point {
    return [self _layerPoint: point];
}

- (NSPoint) convertPointFromLayer: (NSPoint) point {
    return [self _layerPoint: point];
}

- (NSSize) convertSizeToLayer: (NSSize) size {
    return size;
}

- (NSSize) convertSizeFromLayer: (NSSize) size {
    return size;
}

- (NSRect) convertRectToLayer: (NSRect) rect {
    if ([self layer] == nil || ![self isFlipped] || layersUseGeometryFlipped())
        return rect;
    NSRect bounds = [self bounds];
    rect.origin.y = NSMinY(bounds) + NSMaxY(bounds) - NSMaxY(rect);
    return rect;
}

- (NSRect) convertRectFromLayer: (NSRect) rect {
    return [self convertRectToLayer: rect];
}

@end

@implementation NSView (NSViewSafeAreas)

- (BOOL) prefersCompactControlSizeMetrics {
    return NS_EXTRA(NSView, self)->_prefersCompactControlSizeMetrics;
}

- (void) setPrefersCompactControlSizeMetrics: (BOOL) flag {
    NS_EXTRA(NSView, self)->_prefersCompactControlSizeMetrics = flag;
}

- (NSEdgeInsets) additionalSafeAreaInsets {
    return NS_EXTRA(NSView, self)->_additionalSafeAreaInsets;
}

- (void) setAdditionalSafeAreaInsets: (NSEdgeInsets) insets {
    NS_EXTRA(NSView, self)->_additionalSafeAreaInsets = insets;
}

// The part of this view that the superview's safe area leaves out, as insets from the visual edges of the view.
- (NSEdgeInsets) _safeAreaInsetsFromSuperview {
    NSView *superview = [self superview];
    if (superview == nil)
        return NSEdgeInsetsMake(0, 0, 0, 0);

    NSRect bounds = [self bounds];
    NSRect safe = [self convertRect: [superview safeAreaRect] fromView: superview];
    CGFloat left = MIN(MAX(NSMinX(safe) - NSMinX(bounds), 0), NSWidth(bounds));
    CGFloat right = MIN(MAX(NSMaxX(bounds) - NSMaxX(safe), 0), NSWidth(bounds));
    CGFloat low = MIN(MAX(NSMinY(safe) - NSMinY(bounds), 0), NSHeight(bounds));
    CGFloat high = MIN(MAX(NSMaxY(bounds) - NSMaxY(safe), 0), NSHeight(bounds));
    // The top of a flipped view is at its low y end.
    if ([self isFlipped])
        return NSEdgeInsetsMake(low, left, high, right);
    return NSEdgeInsetsMake(high, left, low, right);
}

// The documentation: the insets "reflect the superview's safe area plus any additional insets you specify". A window
// gives its content view no safe area yet (a full size content view under the title bar should get one).
- (NSEdgeInsets) safeAreaInsets {
    NSEdgeInsets inherited = [self _safeAreaInsetsFromSuperview];
    NSEdgeInsets additional = [self additionalSafeAreaInsets];
    return NSEdgeInsetsMake(inherited.top + additional.top, inherited.left + additional.left,
                            inherited.bottom + additional.bottom, inherited.right + additional.right);
}

- (NSRect) safeAreaRect {
    NSRect rect = [self bounds];
    NSEdgeInsets insets = [self safeAreaInsets];
    rect.origin.x += insets.left;
    rect.size.width -= insets.left + insets.right;
    // The insets are given from the visual top/bottom: with a flipped view
    // the top is at the low y end.
    if ([self isFlipped]) {
        rect.origin.y += insets.top;
    } else {
        rect.origin.y += insets.bottom;
    }
    rect.size.height -= insets.top + insets.bottom;
    return rect;
}

@end

@implementation NSView (NSViewLayoutState)

- (BOOL) needsLayout {
    return NS_EXTRA(NSView, self)->_needsLayout;
}

- (void) setNeedsLayout: (BOOL) flag {
    NS_EXTRA(NSView, self)->_needsLayout = flag;
    if (flag) {
        for (NSView *p = self->_superview; p != nil && !NS_EXTRA(NSView, p)->_hasDescendantNeedsLayout; p = p->_superview)
            NS_EXTRA(NSView, p)->_hasDescendantNeedsLayout = YES;
        if (self != applyFrameNeedsLayoutView)
            layoutInputsChanged(self);
    }
}

- (BOOL) needsUpdateConstraints {
    return NS_EXTRA(NSView, self)->_needsUpdateConstraints;
}

- (void) setNeedsUpdateConstraints: (BOOL) flag {
    NS_EXTRA(NSView, self)->_needsUpdateConstraints = flag;
    NS_EXTRA(NSView, self)->_updateOnlyForIntrinsicSize = NO;
    if (flag) {
        LBConstraintFlagsSet();
        NS_EXTRA(NSView, self)->_needsLayout = YES;
        LBSubtreeNeedsLayout(self);
        layoutInputsChanged(self);
    }
}

- (BOOL) clipsToBounds {
    return NS_EXTRA(NSView, self)->_clipsToBounds;
}

// LogicBridge: a view that clips to its bounds clips its layer tree as well (on macOS content of sublayers that lie
// outside the view is cut off); the property used to be stored only. Logic's inspector relies on it: the channel
// strip view holds a layer as tall as the whole inspector, which covered the Region and Track boxes above it.
// A layer the application installed itself and masks on its own account is left alone when the flag is cleared.
- (void) setClipsToBounds: (BOOL) flag {
    BOOL was = NS_EXTRA(NSView, self)->_clipsToBounds;
    NS_EXTRA(NSView, self)->_clipsToBounds = flag;
    if (_layer != nil && (flag || was))
        [_layer setMasksToBounds: flag];
    if (was != flag)
        [self setNeedsDisplay: YES];
}

- (NSRect) preparedContentRect {
    return NS_EXTRA(NSView, self)->_hasPreparedContentRect ? NS_EXTRA(NSView, self)->_preparedContentRect : [self visibleRect];
}

- (void) setPreparedContentRect: (NSRect) rect {
    NS_EXTRA(NSView, self)->_preparedContentRect = rect;
    NS_EXTRA(NSView, self)->_hasPreparedContentRect = YES;
}

- (void) updateConstraints {
    NS_EXTRA(NSView, self)->_needsUpdateConstraints = NO;
}

- (void) updateConstraintsForSubtreeIfNeeded {
    BOOL whole = constraintWalkDepth == 0 && [NSThread isMainThread];
    uint64_t at = __atomic_load_n(&constraintFlagChanges, __ATOMIC_RELAXED);
    int walk = 0;
    if (whole) {
        while (walk < 8 && constraintWalks[walk].root != self) walk++;
        if (walk < 8 && constraintWalks[walk].at == at)
            return;
    }
    // Constraint updates run from descendants toward their containing view.
    // An update callback can remove or reparent a sibling. Keep the snapshot
    // alive through callbacks, but only visit children still belonging here.
    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    ++constraintWalkDepth;
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index)
            if (snapshot.views[index]->_superview == self)
                [snapshot.views[index] updateConstraintsForSubtreeIfNeeded];
    } @finally {
        --constraintWalkDepth;
        releaseSubviewSnapshot(&snapshot);
    }
    if (NS_EXTRA(NSView, self)->_needsUpdateConstraints) {
        NS_EXTRA(NSView, self)->_needsUpdateConstraints = NO;
        NS_EXTRA(NSView, self)->_updateOnlyForIntrinsicSize = NO;
        [self updateConstraints];
    }
    if (whole) {
        static int next;
        if (walk == 8) walk = next++ & 7;
        constraintWalks[walk].root = self;
        constraintWalks[walk].at = at;
    }
}

- (void) layout {
    NS_EXTRA(NSView, self)->_needsLayout = NO;
}

// R555: while a divider is dragged, a part of the window that costs a millisecond or more to lay out is laid out in turns, one per
// display pass, and not at every step: the cells of Logic's step sequencer (300 views, 1600 layers) and the lists of its library took 6 ms of
// each. It is moved with its superview at once; what is inside it follows a picture later, and when the drag rests at the latest (it
// stays marked, and LBFinishResizing asks for another display). Only in the display pass of a window: a program that asks for a
// layout itself gets it. LB_NO_LAYOUT_TURNS=1: off.
__attribute__((visibility("hidden"))) BOOL LBLayoutMayWait;
typedef struct { CFAbsoluteTime cost, at, sum; NSUInteger from; BOOL open; } LBLayoutCost;
// (R556: one with many parts that takes 3 ms and more in all, as the cells of the step sequencer do, is laid out in several pictures, 2 ms in each,
// going on where the last one stopped.)
static struct { const void *view; CFAbsoluteTime until; NSUInteger from; BOOL cut; } LBLayoutSlice;
static char LBLayoutCostKey;
static CFAbsoluteTime LBLayoutInside; // spent below the view that is being laid out, in parts that take turns themselves
__attribute__((visibility("hidden"))) BOOL LBLayoutTurnTaken;
static LBLayoutCost *LBLayoutCostOf(NSView *view) { return [(NSMutableData *) objc_getAssociatedObject(view, &LBLayoutCostKey) mutableBytes]; }

- (void) _layoutSubtreeAfterUpdatingConstraints {
    if (!LBLayoutMayWait || !(NS_EXTRA(NSView, self)->_needsLayout || NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout)) {
        [self _lbLayoutSubtree];
        return;
    }
    LBLayoutCost *known = LBLayoutCostOf(self);
    CFAbsoluteTime begin = CFAbsoluteTimeGetCurrent();
    if (known != NULL && known->cost >= 0.001) {
        // (R556: the more it costs, the longer it waits. All the layers it moves are gone through as well: as much again.)
        CFAbsoluteTime since = begin - known->at, wait = MAX(0.045, MIN(0.16, known->cost * 30));
        if (known->open ? LBLayoutTurnTaken : since < wait || (LBLayoutTurnTaken && since < wait * 2)) {
            LBSubtreeNeedsLayout(self); // the way to it stays marked
            return;
        }
        LBLayoutTurnTaken = YES;
    }
    CFAbsoluteTime outside = LBLayoutInside;
    LBLayoutInside = 0;
    BOOL sliced = known != NULL && known->cost >= 0.003 && [_subviews count] > 3 && LBLayoutSlice.view == NULL;
    if (sliced) {
        LBLayoutSlice.view = (const void *) self;
        LBLayoutSlice.until = begin + 0.002;
        LBLayoutSlice.from = known->from;
        LBLayoutSlice.cut = NO;
    }
    @try {
        [self _lbLayoutSubtree];
    } @finally {
        CFAbsoluteTime end = CFAbsoluteTimeGetCurrent(), own = end - begin - LBLayoutInside;
        if (sliced) {
            LBLayoutSlice.view = NULL;
            known->open = LBLayoutSlice.cut;
            known->from = LBLayoutSlice.cut ? LBLayoutSlice.from : 0;
            known->sum += own;
            own = MAX(known->sum, known->open ? 0.003 : 0);
            if (!known->open)
                known->sum = 0;
        }
        if (own >= 0.001 && self->_superview != nil && self != [_window contentView]) {
            if (known == NULL) {
                objc_setAssociatedObject(self, &LBLayoutCostKey, [NSMutableData dataWithLength: sizeof(LBLayoutCost)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                known = LBLayoutCostOf(self);
            }
            known->cost = own;
            known->at = end;
            static int trace = -1;
            if (trace < 0)
                trace = getenv("LB_TRACE_TURNS") != NULL;
            if (trace)
                fprintf(stderr, "LB_TURN layout %s %.2f ms\n", object_getClassName(self), own * 1000);
            LBLayoutInside = outside + (end - begin);
        } else {
            if (known != NULL)
                known->cost = own;
            LBLayoutInside += outside;
        }
    }
}

- (void) _lbLayoutSubtree {
    if (NS_EXTRA(NSView, self)->_needsLayout) {
        NSViewController *controller = [NS_EXTRA(NSView, self)->_viewController retain];
        @try {
            [controller viewWillLayout];
            [self layout];
            [controller viewDidLayout];
        } @finally {
            [controller release];
        }
    }
    // (Who marks a view for layout marks those around it; nothing below that is not marked needs a visit.)
    if (!NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout)
        return;
    NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout = NO;
    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    BOOL finished = NO;
    @try {
        BOOL sliced = LBLayoutSlice.view == (const void *) self;
        NSUInteger from = sliced && LBLayoutSlice.from < snapshot.count ? LBLayoutSlice.from : 0;
        finished = YES;
        for (NSUInteger index = from; index < snapshot.count; ++index) {
            if (sliced && index > from && CFAbsoluteTimeGetCurrent() > LBLayoutSlice.until) {
                LBLayoutSlice.from = index;
                LBLayoutSlice.cut = YES;
                finished = NO;
                break;
            }
            if (snapshot.views[index]->_superview == self) {
                finished = NO;
                [snapshot.views[index] _layoutSubtreeAfterUpdatingConstraints];
                finished = YES;
            }
        }
        // (Those before the one it went on with have had their turn in the pictures before; marked again meanwhile, they get the next.)
        if (sliced && from > 0 && finished)
            finished = NO;
    } @finally {
        releaseSubviewSnapshot(&snapshot);
        if (!finished) { // (an exception from a -layout: what was not visited stays marked, and so has the way to it)
            NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout = YES;
            LBSubtreeNeedsLayout(self);
        }
    }
}

// Whether a view of the subtree needs its constraints updated, after dropping the updates that the pass which began at
// generation `passStart` asked for by invalidating the intrinsic size of a view to what the pass had read from it:
// the update before that pass ran with this size, so it would only start the pass again (a host whose -layout
// invalidates its intrinsic size and whose -updateConstraints asks for a layout is one such loop).
- (BOOL) _subtreeNeedsUpdateConstraintsAfterPassAt: (uint64_t) passStart inPassOver: (NSView *) root {
    if (self == root && [NSThread isMainThread]) { // (none marked since the last walk)
        uint64_t at = __atomic_load_n(&constraintFlagChanges, __ATOMIC_RELAXED);
        for (int i = 0; i < 8; i++)
            if (constraintWalks[i].root == self && constraintWalks[i].at == at)
                return NO;
    }
    BOOL needs = NO;
    // The check below calls into the application, which may change the subviews.
    SubviewSnapshot snapshot;
    takeSubviewSnapshot(self, &snapshot);
    @try {
        for (NSUInteger index = 0; index < snapshot.count; ++index)
            if (snapshot.views[index]->_superview == self && [snapshot.views[index] _subtreeNeedsUpdateConstraintsAfterPassAt: passStart inPassOver: root])
                needs = YES;
    } @finally {
        releaseSubviewSnapshot(&snapshot);
    }
    if (!NS_EXTRA(NSView, self)->_needsUpdateConstraints)
        return needs;
    uint64_t invalidatedAt = NS_EXTRA(NSView, self)->_intrinsicInvalidatedAt;
    if (NS_EXTRA(NSView, self)->_updateOnlyForIntrinsicSize && invalidatedAt > passStart &&
        DarlingLayoutViewAnswersAsRead(self, root) && NS_EXTRA(NSView, self)->_intrinsicInvalidatedAt == invalidatedAt) {
        NS_EXTRA(NSView, self)->_needsUpdateConstraints = NO;
        NS_EXTRA(NSView, self)->_updateOnlyForIntrinsicSize = NO;
        return needs;
    }
    return YES;
}

// A pass can invalidate constraints: a view's -layout may change what its intrinsic size depends on
// (a wrapping label setting its preferredMaxLayoutWidth from its new width is the usual case). The
// passes then repeat until nothing is invalidated, so the sizes that result from the last layout
// are applied. The count is bounded so that views that keep invalidating each other cannot hang.
//
// Nothing is done when nothing a pass reads (constraints, frames, intrinsic sizes, the view tree,
// the layout flags) changed since the last pass over this subtree, so display cycles of an idle
// window do not lay it out again.
- (void) layoutSubtreeIfNeeded {
    BOOL selfOrDescendantNeedsLayout =
            NS_EXTRA(NSView, self)->_needsLayout || NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout;
    if (DarlingLayoutLastGeneration(self, DarlingLayoutKindLayout) == DarlingLayoutGeneration() &&
        !selfOrDescendantNeedsLayout)
        return;
    uint64_t generation = 0;
    for (int pass = 0; pass < 10; ++pass) {
        // Finish the update phase for the whole subtree before laying out any view.
        [self updateConstraintsForSubtreeIfNeeded];
        selfOrDescendantNeedsLayout =
                NS_EXTRA(NSView, self)->_needsLayout || NS_EXTRA(NSView, self)->_hasDescendantNeedsLayout;
        if (pass == 0 && !selfOrDescendantNeedsLayout && !DarlingLayoutPassNeeded(self, DarlingLayoutKindLayout))
            return;
        // Changes made while the pass runs (by -layout, by observers of the new frames) are
        // laid out by the next one.
        generation = DarlingLayoutGeneration();
        DarlingLayoutSubtree(self);
        ++layoutPhaseDepth;
        @try {
            [self _layoutSubtreeAfterUpdatingConstraints];
        } @finally {
            --layoutPhaseDepth;
        }
        if (![self _subtreeNeedsUpdateConstraintsAfterPassAt: generation inPassOver: self])
            break;
    }
    DarlingLayoutSetLastGeneration(self, DarlingLayoutKindLayout, generation);
}

@end

@implementation NSView (NSViewLayoutAnchors)

static id anchorForView(NSView *view, Class anchorClass, NSLayoutAttribute attribute)
{
    return [[[anchorClass alloc] initWithItem: view attribute: attribute] autorelease];
}

- (NSLayoutDimension *) widthAnchor {
    return anchorForView(self, [NSLayoutDimension class], NSLayoutAttributeWidth);
}

- (NSLayoutDimension *) heightAnchor {
    return anchorForView(self, [NSLayoutDimension class], NSLayoutAttributeHeight);
}

- (NSLayoutXAxisAnchor *) leadingAnchor {
    return anchorForView(self, [NSLayoutXAxisAnchor class], NSLayoutAttributeLeading);
}

- (NSLayoutXAxisAnchor *) trailingAnchor {
    return anchorForView(self, [NSLayoutXAxisAnchor class], NSLayoutAttributeTrailing);
}

- (NSLayoutXAxisAnchor *) leftAnchor {
    return anchorForView(self, [NSLayoutXAxisAnchor class], NSLayoutAttributeLeft);
}

- (NSLayoutXAxisAnchor *) rightAnchor {
    return anchorForView(self, [NSLayoutXAxisAnchor class], NSLayoutAttributeRight);
}

- (NSLayoutXAxisAnchor *) centerXAnchor {
    return anchorForView(self, [NSLayoutXAxisAnchor class], NSLayoutAttributeCenterX);
}

- (NSLayoutYAxisAnchor *) topAnchor {
    return anchorForView(self, [NSLayoutYAxisAnchor class], NSLayoutAttributeTop);
}

- (NSLayoutYAxisAnchor *) bottomAnchor {
    return anchorForView(self, [NSLayoutYAxisAnchor class], NSLayoutAttributeBottom);
}

- (NSLayoutYAxisAnchor *) firstBaselineAnchor {
    return anchorForView(self, [NSLayoutYAxisAnchor class], NSLayoutAttributeFirstBaseline);
}

- (NSLayoutYAxisAnchor *) lastBaselineAnchor {
    return anchorForView(self, [NSLayoutYAxisAnchor class], NSLayoutAttributeLastBaseline);
}

- (NSLayoutYAxisAnchor *) centerYAnchor {
    return anchorForView(self, [NSLayoutYAxisAnchor class], NSLayoutAttributeCenterY);
}

@end

@implementation NSView (NSViewEffectiveAppearance)

+ (NSSet *) keyPathsForValuesAffectingEffectiveAppearance {
    return [NSSet setWithObject: @"appearance"];
}

- (NSAppearance *) effectiveAppearance {
    if (NS_EXTRA(NSView, self)->_appearance != nil)
        return NS_EXTRA(NSView, self)->_appearance;
    if (_superview != nil)
        return [_superview effectiveAppearance];
    if (_window != nil)
        return [_window effectiveAppearance];
    return [NSAppearance currentAppearance];
}

@end

// Private AppKit methods that SwiftUI calls on the views of its hosting view. They are not in the public header (the macOS
// SDK has none of them, and a framework that declares them itself, as OpenSwiftUI does, would see two declarations).
// -ignoreHitTest: a view that ignores hit testing is never the result of -hitTest:, but its subviews still are (SwiftUI
// sets it on the views that draw its content, so that mouse events go to the hosting view). -setFlipped: makes -isFlipped
// answer the flag, for a class that does not override it.
@implementation NSView (NSViewSwiftUISPI)

- (BOOL) ignoreHitTest {
    return NS_EXTRA(NSView, self)->_ignoresHitTest;
}

- (void) setIgnoreHitTest: (BOOL) ignore {
    NS_EXTRA(NSView, self)->_ignoresHitTest = ignore;
}

- (void) setFlipped: (BOOL) flipped {
    NS_EXTRA(NSView, self)->_hasFlippedOverride = YES;
    NS_EXTRA(NSView, self)->_flippedOverride = flipped;
}

// The sizes a hosted view is measured with (a method that is not in the public headers; type v40@0:8^{CGSize=dd}16^{CGSize=dd}24
// ^{CGSize=dd}32, observed on macOS 26.7.3, Mac OS X 10.14.4 has no such method). The ideal size is the intrinsic content size of
// each axis that has one and the fitting size of the others; a view that resists compression at priority 750 or more is not smaller
// than that, one that hugs its content at 750 or more is not larger, otherwise the minimum is 0 and the maximum unbounded
// (CGFLOAT_MAX). Observed on macOS 26.7.3 for views with fixed intrinsic sizes, a button, a label and a view without content
// (0 x 0). macOS crashes for a NULL out parameter; here each one is optional. Test: appkit-view-swiftui-spi.
- (void) measureMin: (NSSize *) min max: (NSSize *) max ideal: (NSSize *) ideal {
    NSSize fitting = [self fittingSize];
    NSSize intrinsic = [self intrinsicContentSize];
    NSSize base = NSMakeSize(intrinsic.width != NSViewNoIntrinsicMetric ? intrinsic.width : fitting.width,
                             intrinsic.height != NSViewNoIntrinsicMetric ? intrinsic.height : fitting.height);
    NSSize compression = NSMakeSize([self contentCompressionResistancePriorityForOrientation: NSLayoutConstraintOrientationHorizontal],
                                    [self contentCompressionResistancePriorityForOrientation: NSLayoutConstraintOrientationVertical]);
    NSSize hugging = NSMakeSize([self contentHuggingPriorityForOrientation: NSLayoutConstraintOrientationHorizontal],
                                [self contentHuggingPriorityForOrientation: NSLayoutConstraintOrientationVertical]);
    if (ideal != NULL)
        *ideal = base;
    if (min != NULL)
        *min = NSMakeSize(compression.width >= NSLayoutPriorityDefaultHigh ? base.width : 0,
                          compression.height >= NSLayoutPriorityDefaultHigh ? base.height : 0);
    if (max != NULL)
        *max = NSMakeSize(hugging.width >= NSLayoutPriorityDefaultHigh ? base.width : CGFLOAT_MAX,
                          hugging.height >= NSLayoutPriorityDefaultHigh ? base.height : CGFLOAT_MAX);
}

- (void) measureMin: (NSSize *) min max: (NSSize *) max ideal: (NSSize *) ideal stretchingPriority: (NSLayoutPriority) priority {
    [self measureMin: min max: max ideal: ideal];
}

#if __BLOCKS__
// A method that is not in the public headers (SwiftUI's hosting view registers one to learn when its geometry in the window changed).
// The token is retained by the caller; releasing it stops the callbacks. The set of changes that call the block, and the call at the
// start, are what macOS 26.7.3 does (see _NSViewGeometryObserver). Test: appkit-view-geometry-observer.
- (id) _observerForChangesInGeometryInWindow: (void (^)(NSView *)) block {
    return [[[_NSViewGeometryObserver alloc] initWithView: self block: block] autorelease];
}
#endif /* __BLOCKS__ */

// Methods that are not in the public headers (SwiftUI sets them on the views that render its display list).
// The frame transform is the transform of the view about its frame origin (see configureLayerFrameTransform). Only the layer of a
// layer-backed view shows it: a view without a layer is drawn, hit-tested and converted as if it had none.
// Test: appkit-view-frame-transform.
- (CGAffineTransform) frameTransform {
    return NS_EXTRA(NSView, self)->_hasFrameTransform ? NS_EXTRA(NSView, self)->_frameTransform : CGAffineTransformIdentity;
}

- (void) setFrameTransform: (CGAffineTransform) transform {
    BOOL had = NS_EXTRA(NSView, self)->_hasFrameTransform;

    NS_EXTRA(NSView, self)->_hasFrameTransform = !CGAffineTransformIsIdentity(transform);
    NS_EXTRA(NSView, self)->_frameTransform = transform;
    if (NS_EXTRA(NSView, self)->_hasFrameTransform)
        configureLayerFrameTransform(self);
    else if (had) {
        if (NS_EXTRA(NSView, self)->_NSViewOwnsBackingLayer &&
                [_layer isKindOfClass: [NSViewBackingLayer class]])
            configureLayerFrameTransform(self);
        else
            [_layer setAffineTransform: CGAffineTransformIdentity];
    }
}

// The view whose layer masks this view's layer: the layer shows only where the mask view's layer has content. The mask
// view is not a subview. A mask view that is in a view hierarchy is taken out of it first (its layer is the mask, so it
// would lose its own place in the layer tree): macOS 26.7.3 accepts such a view the same way (the old superview no longer has
// it among its subviews), and does not raise. The compositor does not apply layer masks yet (see CALayer.h), so the mask is
// only handed to the layer. macOS also makes the view the mask view's superview and gives it the window; this does not.
// Test: appkit-view-frame-transform.
- (NSView *) maskView {
    return NS_EXTRA(NSView, self)->_maskView;
}

- (void) setMaskView: (NSView *) view {
    NSView *old = NS_EXTRA(NSView, self)->_maskView;

    if (view == old)
        return;
    if (view == self)
        [NSException raise: NSInvalidArgumentException format: @"A view cannot be its own mask view"];
    if (view != nil && [[view window] contentView] == view)
        [NSException raise: NSInvalidArgumentException format: @"A mask view cannot be the content view of a window"];
    if ([view superview] != nil)
        [view removeFromSuperview];
    NS_EXTRA(NSView, self)->_maskView = [view retain];
    if (old != nil && [_layer mask] == [old layer])
        [_layer setMask: nil];
    [old release];
    configureLayerMask(self);
}

@end
