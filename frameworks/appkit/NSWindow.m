/* Copyright (c) 2006-2007 Christopher J. W. Lloyd <cjwl@objc.net>
                 2009 Markus Hitter <mah@jump-ing.de>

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

#include <dlfcn.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSOpenGLView.h>
#import <AppKit/NSBezierPath.h>
#import <AppKit/NSButtonCell.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSCursor.h>
#import <AppKit/NSDisplay.h>
#import <AppKit/NSDraggingManager.h>
#import <AppKit/NSEvent.h>
#import <AppKit/NSEvent_mouse.h>
#import <AppKit/NSEvent_CoreGraphics.h>
#import <AppKit/NSEvent_touch.h>
#import <AppKit/NSTouchBackend.h>
#import <AppKit/NSGraphics.h>
#import <AppKit/NSImage.h>
#import <AppKit/NSImageView.h>
#import <AppKit/NSMainMenuView.h>
#import <AppKit/NSGlobalMenu+Private.h>
#import <AppKit/NSMenu.h>
#import <AppKit/NSMenuItem.h>
#import <AppKit/NSPanel.h>
#import <AppKit/NSMenuWindow.h>
#import <AppKit/NSPopUpWindow.h>
#import <AppKit/NSPasteboard.h>
#import <AppKit/NSRaise.h>
#import <AppKit/NSScreen.h>
#import <AppKit/NSSheetContext.h>
#import <AppKit/NSTextView.h>
#import <AppKit/NSClipView.h>
#import <AppKit/NSThemeFrame.h>
#import <AppKit/NSToolTipWindow.h>
#import <AppKit/NSToolbar.h>
#import <AppKit/NSToolbar-Private.h>
#import <AppKit/NSTrackingArea.h>
#import <AppKit/NSView.h>
#import <AppKit/NSWindow-Private.h>
#import <Onyx2D/O2Context.h>
#import <AppKit/NSViewController-Private.h>
#import <AppKit/NSLinkedOnOrAfter.h>
#import <AppKit/NSLayoutAnchor.h>
#import <AppKit/NSLayoutGuide.h>
#import <AppKit/NSWindow.h>
#import <AppKit/NSWindowTabGroup+Private.h>
#import "DarlingLayout.h"
#import "NSDelegateNotifications.h"
#import "NSDisplayLinkInternal.h"
#import "DarlingWindowPresentation.h"
#import <AppKit/NSWindowAnimationContext.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CGWindowPrivate.h>
#import <CoreGraphics/CGSWindow.h>
#import <CoreGraphics/CGSNativeConnection.h>
#import <CoreGraphics/CGWindow.h>
#import <CoreGraphics/CGDirectDisplay.h>
#include <unistd.h>
#include <math.h>
#import <objc/runtime.h>
#import <objc/objc-internal.h>
#import "NSGestureRecognizer-Private.h"
@interface NSObject (LBFailureContextInvalidation)
- (void) invalidate;
- (BOOL) hasUnresolvedRecognizers;
@end
@interface NSGestureRecognizer (LBDeferredActions)
+ (id) _lbFailureContextForRecognizers: (NSArray *) recognizers;
- (void) _lbBeginGestureEvent;
- (void) _lbEndGestureEvent;
- (void) _lbPreparePrimaryPress: (NSEvent *) event;
- (BOOL) _lbParticipatesInPrimary;
@end
#import "private-include/AppKit/NSEventTime.h"
#include <pthread.h>
static char lbPrimaryFailureContext;

const NSNotificationName NSWindowDidBecomeKeyNotification =
        @"NSWindowDidBecomeKeyNotification";
const NSNotificationName NSWindowDidResignKeyNotification =
        @"NSWindowDidResignKeyNotification";
const NSNotificationName NSWindowDidBecomeMainNotification =
        @"NSWindowDidBecomeMainNotification";
const NSNotificationName NSWindowDidResignMainNotification =
        @"NSWindowDidResignMainNotification";
const NSNotificationName NSWindowWillMiniaturizeNotification =
        @"NSWindowWillMiniaturizeNotification";
const NSNotificationName NSWindowDidMiniaturizeNotification =
        @"NSWindowDidMiniaturizeNotification";
const NSNotificationName NSWindowDidDeminiaturizeNotification =
        @"NSWindowDidDeminiaturizeNotification";
const NSNotificationName NSWindowDidMoveNotification =
        @"NSWindowDidMoveNotification";
const NSNotificationName NSWindowDidResizeNotification =
        @"NSWindowDidResizeNotification";
const NSNotificationName NSWindowDidUpdateNotification =
        @"NSWindowDidUpdateNotification";
const NSNotificationName NSWindowWillCloseNotification =
        @"NSWindowWillCloseNotification";
const NSNotificationName NSWindowWillMoveNotification =
        @"NSWindowWillMoveNotification";
const NSNotificationName NSWindowWillStartLiveResizeNotification =
        @"NSWindowWillStartLiveResizeNotification";
const NSNotificationName NSWindowDidEndLiveResizeNotification =
        @"NSWindowDidEndLiveResizeNotification";
const NSNotificationName NSWindowWillBeginSheetNotification =
        @"NSWindowWillBeginSheetNotification";

const NSNotificationName NSWindowWillAnimateNotification =
        @"NSWindowWillAnimateNotification";
const NSNotificationName NSWindowAnimatingNotification =
        @"NSWindowAnimatingNotification";
const NSNotificationName NSWindowDidAnimateNotification =
        @"NSWindowDidAnimateNotification";

const NSNotificationName NSWindowDidChangeBackingPropertiesNotification =
        @"NSWindowDidChangeBackingPropertiesNotification";
// Not in the macOS SDK: posted when the window's contents move into or out
// of a layer surface. Windows here are never hosted in one, so it is never
// posted. The name is the one macOS 26.7.3 gives it.
const NSNotificationName _NSWindowDidChangeContentsHostedInLayerSurfaceNotification =
        @"_NSWindowDidChangeContentsHostedInLayerSurfaceNotification";
const NSNotificationName NSWindowDidChangeScreenProfileNotification =
        @"NSWindowDidChangeScreenProfileNotification";
NSString *const NSBackingPropertyOldScaleFactorKey =
        @"NSBackingPropertyOldScaleFactorKey";
const NSNotificationName NSWindowDidChangeOcclusionStateNotification =
        @"NSWindowDidChangeOcclusionStateNotification";
const NSNotificationName NSWindowDidChangeScreenNotification =
        @"NSWindowDidChangeScreenNotification";
const NSNotificationName NSWindowDidEndSheetNotification =
        @"NSWindowDidEndSheetNotification";
const NSNotificationName NSWindowDidEnterFullScreenNotification =
        @"NSWindowDidEnterFullScreenNotification";
const NSNotificationName NSWindowDidExitFullScreenNotification =
        @"NSWindowDidExitFullScreenNotification";
const NSNotificationName NSWindowDidOrderOffScreenNotification =
        @"NSWindowDidOrderOffScreenNotification";
const NSNotificationName NSWindowDidOrderOnScreenNotification =
        @"_NSWindowDidBecomeVisible";
// Not in the macOS SDK either. The names are the ones macOS 26.7.3 and
// Mac OS X 10.14.4 give them; the first does not match its symbol.
const NSNotificationName NSWindowWillOrderOnScreenNotification = @"_NSWindowWillBecomeVisible";
const NSNotificationName NSWindowWillOrderOffScreenNotification =
        @"NSWindowWillOrderOffScreenNotification";
const NSNotificationName NSWindowWillEnterFullScreenNotification =
        @"NSWindowWillEnterFullScreenNotification";
const NSNotificationName NSWindowWillExitFullScreenNotification =
        @"NSWindowWillExitFullScreenNotification";
const NSNotificationName NSWindowDidExposeNotification =
        @"NSWindowDidExposeNotification";
const NSNotificationName NSWindowWillEnterVersionBrowserNotification =
        @"NSWindowWillEnterVersionBrowserNotification";
const NSNotificationName NSWindowDidEnterVersionBrowserNotification =
        @"NSWindowDidEnterVersionBrowserNotification";
const NSNotificationName NSWindowWillExitVersionBrowserNotification =
        @"NSWindowWillExitVersionBrowserNotification";
const NSNotificationName NSWindowDidExitVersionBrowserNotification =
        @"NSWindowDidExitVersionBrowserNotification";

NSInteger NSBitsPerPixelFromDepth(NSWindowDepth depth) {
    switch (depth) {
    case NSWindowDepthOnehundredtwentyeightBitRGB:
        return 128;
    case NSWindowDepthSixtyfourBitRGB:
        return 64;
    case NSWindowDepthTwentyfourBitRGB:
        return 24;
    }

    return 0;
}

@interface CGWindow (private)
- (void) dirtyRect: (CGRect) rect;
@end

@interface NSToolbar (NSToolbar_privateForWindow)
- (void) _setWindow: (NSWindow *) window;
- (NSView *) _view;
- (CGFloat) visibleHeight;
- (void) layoutFrameSizeWithWidth: (CGFloat) width;
@end

@interface NSWindow ()

- (NSRect) zoomedFrame;
- (void) _updateOcclusionState;
- (NSArray *) _willChangeViewAppearanceForVisible: (BOOL) visible;
- (void) _willOrderOnScreen: (BOOL) visible;
- (NSResponder *) _currentFirstResponder;
- (void) _setCurrentFirstResponder: (NSResponder *) responder;

- (BOOL) hasMainMenu;
- (NSRect) _restoredFrameFromSavedFrame: (NSRect) saved;
- (void) _sizeLimitsChanged;
- (void) _updateMenuViewForFullScreen;
- (BOOL) _participatesInTabbing;
- (void) _titlebarVisibilityChanged;
- (void) textInputFirstResponderChanged;
- (BOOL) _hasEstablishedKeyViewLoop;
- (void) _makeFirstResponder: (NSResponder *) responder selecting: (NSSelectionDirection) direction;
- (void) _passKeyToFrontmostWindow;
@end

@interface NSApplication (private)
- (void) _setMainWindow: (NSWindow *) window;
- (void) _setKeyWindow: (NSWindow *) window;
@end

@interface _NSKeyViewPosition : NSObject {
    NSView *_view;
    NSRect _rect;
}

+ (NSArray *) sortedKeyViewPositionsWithView: (NSView *) view;

- initWithView: (NSView *) view;

- (NSView *) view;

@end

@implementation _NSKeyViewPosition

// The loop a window builds for itself visits a view, then its subviews, each level in reading order: rows from
// the top down, left to right inside a row; a view belongs to the row of the highest one remaining when
// their vertical extents overlap (views that only touch are in different rows). Black-box observation on
// macOS 26.7.3 and 10.14.4 (tier 2, mac-probes p794c): a left view whose top is up to 23 points below the top
// of a right view 24 points tall comes first, from 24 points on (the extents only touch) it comes second; a
// view of a third row whose extent overlaps only the second member of a row is not part of that row; the
// subviews of a container are visited before the views that come after the container.
// Test: appkit-window-recalculate-key-view-loop-order.m
// Orders of the key view positions; equal ones keep their order in the array before the sort (the context).
static NSComparisonResult keepOrder(id a, id b, NSArray *before) {
    NSUInteger ia = [before indexOfObjectIdenticalTo: a], ib = [before indexOfObjectIdenticalTo: b];
    return ia < ib ? NSOrderedAscending : (ia > ib ? NSOrderedDescending : NSOrderedSame);
}

static NSInteger compareTops(id a, id b, void *before) {
    CGFloat top = NSMaxY(((_NSKeyViewPosition *) a)->_rect), otherTop = NSMaxY(((_NSKeyViewPosition *) b)->_rect);

    return top > otherTop ? NSOrderedAscending : (top < otherTop ? NSOrderedDescending : keepOrder(a, b, before));
}

static NSInteger compareLefts(id a, id b, void *before) {
    CGFloat left = NSMinX(((_NSKeyViewPosition *) a)->_rect), otherLeft = NSMinX(((_NSKeyViewPosition *) b)->_rect);

    return left < otherLeft ? NSOrderedAscending : (left > otherLeft ? NSOrderedDescending : keepOrder(a, b, before));
}

// The view a control puts its field editor in while it is edited: the editor itself, or the clip view that holds it. The loop
// does not visit it, so a loop calculated while a field is being edited links the field to the next one, as it does
// otherwise. Black-box observation on macOS 10.14.4 (tier 2): a shown window that recalculates its loop automatically
// and one that is asked with -recalculateKeyViewLoop link a field to the next field while it is the first responder, with
// the editor inside it, and other subviews of a field (a plain view, a button) are visited. macOS 26.7.3 shows the same for
// the automatic loop; its text fields also hold subviews of their own that an explicit recalculation visits.
// Test: appkit-window-recalculate-key-view-loop-order.m (field editor case)
static BOOL hostsFieldEditor(NSView *view) {
    if ([view isKindOfClass: [NSClipView class]])
        view = [(NSClipView *) view documentView];
    return [view isKindOfClass: [NSText class]] && [(NSText *) view isFieldEditor];
}

+ (void) addKeyViewPositionsWithView: (NSView *) view
                             toArray: (NSMutableArray *) array
{
    NSMutableArray *remaining = [NSMutableArray array];

    [array addObject: [[[_NSKeyViewPosition alloc] initWithView: view]
                              autorelease]];

    for (NSView *child in [view subviews])
        if (!hostsFieldEditor(child))
            [remaining addObject: [[[_NSKeyViewPosition alloc] initWithView: child]
                                          autorelease]];

    // Highest first; the sort is stable for equal tops.
    [remaining sortUsingFunction: compareTops context: [NSArray arrayWithArray: remaining]];

    while ([remaining count] > 0) {
        _NSKeyViewPosition *leader = [remaining objectAtIndex: 0];
        NSMutableArray *row = [NSMutableArray array];

        for (_NSKeyViewPosition *candidate in remaining)
            if (candidate == leader ||
                (NSMinY(candidate->_rect) < NSMaxY(leader->_rect) &&
                 NSMaxY(candidate->_rect) > NSMinY(leader->_rect)))
                [row addObject: candidate];
        [remaining removeObjectsInArray: row];
        [row sortUsingFunction: compareLefts context: [NSArray arrayWithArray: row]];
        for (_NSKeyViewPosition *position in row)
            [self addKeyViewPositionsWithView: position->_view toArray: array];
    }
}

+ (NSArray *) sortedKeyViewPositionsWithView: (NSView *) view {
    NSMutableArray *result = [NSMutableArray array];

    [self addKeyViewPositionsWithView: view toArray: result];

    return result;
}

- (instancetype) initWithView: (NSView *) view {
    _view = view;
    _rect = [[_view superview] convertRect: [_view frame] toView: nil];
    return self;
}

- (NSView *) view {
    return _view;
}

@end

#if __BLOCKS__
// Modal delegate that hands the return code of a sheet to a completion handler.
@interface NSWindowSheetCompletion : NSObject {
    void (^_handler)(NSInteger returnCode);
}
@end
#endif /* __BLOCKS__ */

@interface NSView (NSWindowBackingProperties)
- (void) _backingPropertiesDidChange;
- (void) _updateLayerContextFrames;
@end

@interface NSOpenGLContext (FullScreenUpdate)
+ (void) _updateContextsAttachedToWindow: (NSWindow *) window;
@end

#if __BLOCKS__
@interface NSView (NativeSubWindows)
- (CGSubWindow *) _layerContextSubWindow;
@end

@interface NSOpenGLContext (NativeSubWindows)
- (CGSubWindow *) _presentationSubwindow;
@end

extern void LBPerfReport(int top);
@interface NSWindow (LBPrivateClose)
- (void) _close: (id) sender;
@end

@interface NSView (LBResizesLive)
+ (BOOL) _lbResizesLive;
@end
@implementation NSWindowSheetCompletion

- initWithHandler: (void (^)(NSInteger returnCode)) handler {
    if ((self = [super init]))
        _handler = [handler copy];
    return self;
}

- (void) dealloc {
    [_handler release];
    [super dealloc];
}

- (void) sheetDidEnd: (NSWindow *) sheet
          returnCode: (NSInteger) returnCode
         contextInfo: (void *) contextInfo
{
    if (_handler != nil)
        _handler(returnCode);
    // NSSheetContext doesn't retain its delegate, so this balances the alloc
    // in -beginSheet:completionHandler:.
    [self release];
}

@end
#endif /* __BLOCKS__ */

// Every drag has a number of its own: destinations tell a new drag from the last one by it (R552). There is one drag at a time.
static NSInteger LBDragNumber;
// Every destination a drag was over hears of its end, wherever that is: Logic closes the panel its track headers open that way.
static NSMutableArray *LBDragVisited;

static void LBDragVisits(id destination) {
    if (LBDragVisited == nil)
        LBDragVisited = [[NSMutableArray alloc] init];
    if (destination != nil && [LBDragVisited indexOfObjectIdenticalTo: destination] == NSNotFound)
        [LBDragVisited addObject: destination];
}

static void LBDragEnded(id info) {
    NSArray *visited = LBDragVisited;
    LBDragVisited = nil;
    for (id destination in visited)
        if ([destination respondsToSelector: @selector(draggingEnded:)])
            [destination draggingEnded: info];
    [visited release];
}

// The dragging information handed to destinations by an in-process drag
// (see -_dragImageInProcess:...).
@interface NSWindowLocalDraggingInfo : NSObject <NSDraggingInfo> {
  @public
    NSPasteboard *_pasteboard;
    NSImage *_image;
    id _source;
    NSWindow *_destinationWindow;
    NSPoint _screenPoint;
    NSDragOperation _sourceMask;
    NSInteger _validItems; // -1 until a destination sets numberOfValidItemsForDrop
    NSDraggingFormation _formation;
    BOOL _animatesToDestination;
}
@end

@protocol LBPlacedDrag
- (BOOL) _lbTakesDrag: (id) info;
@end
@implementation NSWindowLocalDraggingInfo

- (void) dealloc {
    [_destinationWindow release];
    [super dealloc];
}

- (NSPasteboard *) draggingPasteboard {
    return _pasteboard;
}

- (NSDragOperation) draggingSourceOperationMask {
    return [NSDraggingSession _operationMask: _sourceMask narrowedForSource: _source];
}

- (NSPoint) draggingLocation {
    if (_destinationWindow == nil)
        return _screenPoint;
    return [_destinationWindow convertScreenToBase: _screenPoint];
}

- (NSImage *) draggedImage {
    return _image;
}

- (NSPoint) draggedImageLocation {
    return [self draggingLocation];
}

- (NSWindow *) draggingDestinationWindow {
    return _destinationWindow;
}

- (id) draggingSource {
    return [NSDraggingSession _sourceForDestination: _source];
}

- (NSDraggingFormation) draggingFormation {
    return _formation;
}

- (void) setDraggingFormation: (NSDraggingFormation) formation {
    _formation = formation;
}

- (BOOL) animatesToDestination {
    return _animatesToDestination;
}

- (void) setAnimatesToDestination: (BOOL) animates {
    _animatesToDestination = animates;
}

- (NSInteger) numberOfValidItemsForDrop {
    return _validItems >= 0 ? _validItems : (NSInteger) [[_pasteboard pasteboardItems] count];
}

- (void) setNumberOfValidItemsForDrop: (NSInteger) count {
    _validItems = count;
}

#if __BLOCKS__
- (void) enumerateDraggingItemsWithOptions: (NSDraggingItemEnumerationOptions) enumOpts
                                   forView: (NSView *) view
                                   classes: (NSArray<Class> *) classArray
                             searchOptions: (NSDictionary *) searchOptions
                                usingBlock: (void (^)(NSDraggingItem *, NSInteger, BOOL *)) block
{
    [NSDraggingSession _enumerateItemsOfDraggingInfo: self
                                              source: _source
                                             forView: view
                                             classes: classArray
                                       searchOptions: searchOptions
                                          usingBlock: block];
}
#endif /* __BLOCKS__ */

- (NSSpringLoadingHighlight) springLoadingHighlight {
    return NSSpringLoadingHighlightNone;
}

- (void) resetSpringLoading {
}

- (void) slideDraggedImageTo: (NSPoint) point {
}

- (NSInteger) draggingSequenceNumber {
    return LBDragNumber;
}

- (NSArray *) namesOfPromisedFilesDroppedAtDestination: (NSURL *) destination {
    return nil;
}

@end

// Shows the dragged image under the pointer. It never becomes key, so the
// window system leaves it alone.
@interface NSWindowDragImageWindow : NSWindow
@end

@implementation NSWindowDragImageWindow

- (BOOL) canBecomeKeyWindow {
    return NO;
}

- (BOOL) canBecomeMainWindow {
    return NO;
}

@end

// Lets run loop sources (timers, other threads' replies) run while a drag
// holds the main thread, until none is pending or the time is up.
static void runPendingSourcesDuringDrag(NSTimeInterval budget) {
    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + budget;

    while (CFAbsoluteTimeGetCurrent() < deadline) {
        SInt32 result = CFRunLoopRunInMode(
                (CFStringRef) NSEventTrackingRunLoopMode, 0, true);
        if (result != kCFRunLoopRunHandledSource)
            break;
    }
}

// A close, miniaturize or zoom button: a coloured disc, grey when disabled.
@interface NSStandardWindowButtonCell : NSButtonCell {
    NSWindowButton _kind;
}
@end

@implementation NSStandardWindowButtonCell

- (void) setKind: (NSWindowButton) kind {
    _kind = kind;
}

- (void) drawWithFrame: (NSRect) frame inView: (NSView *) view {
    NSColor *fill;
    if (![self isEnabled])
        fill = [NSColor colorWithCalibratedWhite: 0.82 alpha: 1];
    else if (_kind == NSWindowCloseButton)
        fill = [NSColor colorWithCalibratedRed: 1.0 green: 0.37 blue: 0.34 alpha: 1];
    else if (_kind == NSWindowMiniaturizeButton)
        fill = [NSColor colorWithCalibratedRed: 1.0 green: 0.74 blue: 0.18 alpha: 1];
    else
        fill = [NSColor colorWithCalibratedRed: 0.16 green: 0.78 blue: 0.25 alpha: 1];

    NSBezierPath *disc = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect(NSMidX(frame) - 6, NSMidY(frame) - 6, 12, 12)];
    [fill setFill];
    [disc fill];
    [[NSColor colorWithCalibratedWhite: 0 alpha: 0.15] setStroke];
    [disc setLineWidth: 0.5];
    [disc stroke];
    if ([self isHighlighted]) {
        [[NSColor colorWithCalibratedWhite: 0 alpha: 0.25] setFill];
        [disc fill];
    }
}

@end

@interface NSStandardWindowButton : NSButton
@end

@implementation NSStandardWindowButton

+ (Class) cellClass {
    return [NSStandardWindowButtonCell class];
}

@end

// The SPI protocol of views that register with -registerScrollViewSeparatorTrackingAdapter:.
// What a platform window can be asked, once it says it can answer (-respondsToSelector:); the replies are BOOLs, and a
// call that the compiler cannot see the declaration of reads them as pointers
@protocol NSWindowPlatformWindowQueries <NSObject>
@optional
- (BOOL) isFullScreen;
- (BOOL) takeKeyRequest;
- (BOOL) awaitsActivation;
- (BOOL) isFullyTransparent;
- (void) presentationChanged;
@end

@protocol NSScrollViewSeparatorTrackingAdapter
- (NSRect) scrollViewFrame;
- (BOOL) hasScrolledContentsUnderTitlebar;
@end

@interface NSApplication (DarlingTerminateCheck)
- (void) _windowWasOrderedOut: (NSWindow *) window;
@end

// What a window that has rounded corners of its own (a menu window) answers.
@protocol NSWindowShapedCorners
- (CGFloat) _shapedCornerRadius;
@end

// Views (not kept; a view that goes takes itself out) that were placed anew and whose cursor rectangles are to be asked for again.
static CFMutableSetRef lbCursorRectsMoved;
static pthread_mutex_t lbCursorRectsLock = PTHREAD_MUTEX_INITIALIZER; // (layout may run on another thread)
__attribute__((visibility("hidden"))) void LBForgetMovedView(const void *view) {
    pthread_mutex_lock(&lbCursorRectsLock);
    if (lbCursorRectsMoved != NULL)
        CFSetRemoveValue(lbCursorRectsMoved, view);
    pthread_mutex_unlock(&lbCursorRectsLock);
}

@implementation NSWindow

static NSRect constrainRectToScreen(NSRect rect, NSScreen *screen);

static id loadWeakRetained(id *location) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    id object = [objc_loadWeak(location) retain];
    [pool drain];
    return object;
}

static void updateWindowDelegateNotifications(NSWindow *window, id oldDelegate, id newDelegate) {
    if (oldDelegate == nil && newDelegate == nil)
        return;
    const NSDelegateNotification notes[] = {
            {NSWindowDidBecomeKeyNotification, @selector(windowDidBecomeKey:)},
            {NSWindowDidBecomeMainNotification,
             @selector(windowDidBecomeMain:)},
            {NSWindowDidDeminiaturizeNotification,
             @selector(windowDidDeminiaturize:)},
            {NSWindowDidMiniaturizeNotification,
             @selector(windowDidMiniaturize:)},
            {NSWindowDidMoveNotification, @selector(windowDidMove:)},
            {NSWindowDidChangeOcclusionStateNotification,
             @selector(windowDidChangeOcclusionState:)},
            {NSWindowDidResignKeyNotification, @selector(windowDidResignKey:)},
            {NSWindowDidResignMainNotification,
             @selector(windowDidResignMain:)},
            {NSWindowDidResizeNotification, @selector(windowDidResize:)},
            {NSWindowWillStartLiveResizeNotification,
             @selector(windowWillStartLiveResize:)},
            {NSWindowDidEndLiveResizeNotification,
             @selector(windowDidEndLiveResize:)},
            {NSWindowDidUpdateNotification, @selector(windowDidUpdate:)},
            {NSWindowDidChangeScreenNotification,
             @selector(windowDidChangeScreen:)},
            {NSWindowDidChangeScreenProfileNotification,
             @selector(windowDidChangeScreenProfile:)},
            {NSWindowDidExposeNotification, @selector(windowDidExpose:)},
            {NSWindowDidChangeBackingPropertiesNotification,
             @selector(windowDidChangeBackingProperties:)},
            {NSWindowWillBeginSheetNotification,
             @selector(windowWillBeginSheet:)},
            {NSWindowDidEndSheetNotification, @selector(windowDidEndSheet:)},
            {NSWindowWillEnterFullScreenNotification,
             @selector(windowWillEnterFullScreen:)},
            {NSWindowDidEnterFullScreenNotification,
             @selector(windowDidEnterFullScreen:)},
            {NSWindowWillExitFullScreenNotification,
             @selector(windowWillExitFullScreen:)},
            {NSWindowDidExitFullScreenNotification,
             @selector(windowDidExitFullScreen:)},
            {NSWindowWillEnterVersionBrowserNotification,
             @selector(windowWillEnterVersionBrowser:)},
            {NSWindowDidEnterVersionBrowserNotification,
             @selector(windowDidEnterVersionBrowser:)},
            {NSWindowWillExitVersionBrowserNotification,
             @selector(windowWillExitVersionBrowser:)},
            {NSWindowDidExitVersionBrowserNotification,
             @selector(windowDidExitVersionBrowser:)},
            {NSWindowWillCloseNotification, @selector(windowWillClose:)},
            {NSWindowWillMiniaturizeNotification,
             @selector(windowWillMiniaturize:)},
            {NSWindowWillMoveNotification, @selector(windowWillMove:)},
            {nil, NULL}};

    NSDelegateNotificationsRemove(oldDelegate, window, notes);
    NSDelegateNotificationsAdd(newDelegate, window, notes);
}

// LogicBridge (R562): the height of the bars below the title bar and the toolbar (NSTitlebarAccessoryViewController at the bottom) that are laid out
// now. Logic's own toolbar, View > Show Toolbar, is one: they were kept in a list and never shown.
static const char LBAccessoryHeightKey;
static CGFloat LBAccessoryHeight(NSWindow *window) {
    NSNumber *height = objc_getAssociatedObject(window, &LBAccessoryHeightKey);
    return height != nil ? [height doubleValue] : 0;
}

// -contentRectForFrameRect:, without sending it to a subclass.
static NSRect contentRectInFrame(NSWindow *window, NSRect frameRect) {
    NSRect result = [[NSDisplay currentDisplay] insetRect: frameRect
                           forNativeWindowBorderWithStyle: NS_EXTRA(NSWindow, window)->_styleMask];

    if ([window hasMainMenu]) {
        result.size.height -= [NSMainMenuView menuHeight];
    }

    NSToolbar *toolbar = window->_toolbar;
    if ([toolbar _view] != nil && ![[toolbar _view] isHidden]) {
        result.size.height -= [[toolbar _view] frame].size.height;
    }
    result.size.height -= LBAccessoryHeight(window);

    return result;
}

NS_EXTRA_SYNTHESIZE_RETAIN(NSWindow, appearance, _appearance, NSAppearance *, appearance, setAppearance:)
NS_EXTRA_SYNTHESIZE_COPY(NSWindow, identifier, _identifier, NSUserInterfaceItemIdentifier, identifier, setIdentifier:)
NS_EXTRA_SYNTHESIZE_ASSIGN(NSWindow, restorable, _restorable, BOOL, isRestorable, setRestorable:)
NS_EXTRA_SYNTHESIZE_ASSIGN(NSWindow, restorationClass, _restorationClass, Class, restorationClass, setRestorationClass:)

// Keys of the window's own entries in its restorable state.
static NSString *const NSWindowRestorationFrameKey = @"NSWindowRestorationFrame";
static NSString *const NSWindowRestorationClassKey = @"NSWindowRestorationClass";

- (void) encodeRestorableStateWithCoder: (NSCoder *) coder {
    [super encodeRestorableStateWithCoder: coder];
    [coder encodeRect: [self frame] forKey: NSWindowRestorationFrameKey];
    Class restorationClass = NS_EXTRA(NSWindow, self)->_restorationClass;
    if (restorationClass != Nil)
        [coder encodeObject: NSStringFromClass(restorationClass) forKey: NSWindowRestorationClassKey];
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(window:willEncodeRestorableState:)])
        [delegate window: self willEncodeRestorableState: coder];
}

- (void) restoreStateWithCoder: (NSCoder *) coder {
    [super restoreStateWithCoder: coder];
    if ([coder containsValueForKey: NSWindowRestorationFrameKey]) {
        NSRect saved = [coder decodeRectForKey: NSWindowRestorationFrameKey];
        [self setFrame: [self _restoredFrameFromSavedFrame: saved] display: YES];
    }
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(window:didDecodeRestorableState:)])
        [delegate window: self didDecodeRestorableState: coder];
}

// QUIRK: a window that is not resizable keeps its size when its state is
// restored and only moves to the saved origin. A resizable window takes the
// whole saved frame. Not documented. Evidence: black-box runs of the test
// below on Mac OS X 10.14.4 (i386) and macOS 26.7.3 (x86_64) (tier 2): 10.14.4
// keeps the saved bottom-left corner, 26.7.3 the saved top-left corner; the
// older behaviour is followed.
// Test: test_quirk_fixed_size_window_keeps_size in appkit-window-restoration.m.
- (NSRect) _restoredFrameFromSavedFrame: (NSRect) saved {
    if (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskResizable)
        return saved;
    NSRect frame = [self frame];
    frame.origin = saved.origin;
    return frame;
}

+ (Class) _restorationClassFromState: (NSCoder *) state {
    if (![state containsValueForKey: NSWindowRestorationClassKey])
        return Nil;
    id name = [state decodeObjectOfClass: [NSString class] forKey: NSWindowRestorationClassKey];
    if (![name isKindOfClass: [NSString class]])
        return Nil;
    return NSClassFromString(name);
}

- (BOOL) _isClosedForRestoration {
    return NS_EXTRA(NSWindow, self)->_isClosed;
}

// Snapshots of windows are not kept, so there is nothing to turn off.
- (void) disableSnapshotRestoration {
}

- (void) enableSnapshotRestoration {
}

static BOOL _allowsAutomaticWindowTabbing;

+ (NSWindowDepth) defaultDepthLimit {
    return 0;
}

static BOOL usesInWindowMenuBar;
static pthread_once_t _usesInWindowMenuBarOnce = PTHREAD_ONCE_INIT;

static void _usesInWindowMenuBarInit(void) {
  // Whether the desktop has a global menu is looked for first (a display answers once and tells CoreGraphics),
  // unless the strips are asked for whatever the desktop has
  if (_CGSMenuBarStyle() != kCGSMenuBarStyleWindow) {
      NSDisplay *display = [NSDisplay currentDisplay];

      if (_CGSMenuBarStyle() == kCGSMenuBarStyleScreen)
          [display _showsMainMenuOutsideWindows];
      else
          [display _desktopShowsMainMenu];
  }
  usesInWindowMenuBar = _CGSMenuBarUsesWindows();
}

// Where the main menu is shown is a Darling setting, DarlingMenuBarStyle (read by CoreGraphics, which
// the Menu Manager of HIToolbox asks as well, see _CGSMenuBarStyle() and _CGSMenuBarUsesWindows()):
//   "window": a strip inside each window that can carry one, always;
//   "screen": outside the windows, in the desktop's global menu or in a menu
//             bar along the top of the screen, whenever the display backend
//             can show it there;
//   "auto" (the default, also for any other value): the desktop's global menu
//             when the desktop has one, and the strips otherwise.
// The older boolean DarlingInWindowMenuBar means "window" when it is YES, if
// DarlingMenuBarStyle is not set.
// Whichever the style, the menu bar along the top of the screen is also shown
// while the application has a main menu and no visible window carries a strip
// (see NSMenuBarController), when the backend can show one.
// The answer is fixed at first use, because the frame of every window depends on it.
+ (BOOL) _usesInWindowMenuBar {
    pthread_once(&_usesInWindowMenuBarOnce, _usesInWindowMenuBarInit);
    return usesInWindowMenuBar;
}

/* This method is Cococtron specific and can be override by subclasses, do not
 * change method name */
+ (BOOL) hasMainMenuForStyleMask: (NSWindowStyleMask) styleMask {
    // The main menu is shown by the desktop or by the application's menu bar
    // window unless the in-window strip is asked for.
    if (![NSWindow _usesInWindowMenuBar])
        return NO;

    // The menu bar is out of the way in full screen: the content fills the frame.
    if (styleMask & NSWindowStyleMaskFullScreen)
        return NO;

    // A full-size content view covers the whole frame, leaving no room for
    // the menu.
    return (styleMask & NSTitledWindowMask) &&
           !(styleMask & NSWindowStyleMaskFullSizeContentView);
}

/* This method is Cococtron specific and can be override by subclasses, do not
 * change method name. */
// Whether the strip has a menu to show: a window that has the application's menu (or its own, set with -setMenu:) with
// no items shows nothing, so it reserves no strip for it either.
- (BOOL) _hasMenuItemsToShow {
    NSMenu *menu = NS_EXTRA(NSWindow, self)->_menuView != nil ? NS_EXTRA(NSWindow, self)->_menu : [NSApp mainMenu];

    return [menu numberOfItems] > 0;
}

// Whether the window's style leaves room for the strip, with or without a menu to put in it.
- (BOOL) _menuStripPossible {
    return [[self class] hasMainMenuForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask] &&
           ![self _hasInvisibleTitlebarForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask];
}

- (BOOL) hasMainMenu {
    // A window that shows no title bar of its own (the application's content covers the title bar area) has
    // no room for the strip either, as with a full-size content view: the frame is the content. Nor is there
    // a strip when there is no menu item to show.
    return [self _menuStripPossible] && [self _hasMenuItemsToShow];
}

// The strip a window of this class and style takes out of the frame while the application's main menu has items.
// The class-level frame computations use it, as they run before there is a window to ask.
+ (BOOL) _reservesMenuStripForStyleMask: (NSWindowStyleMask) styleMask {
    return [self hasMainMenuForStyleMask: styleMask] && [[NSApp mainMenu] numberOfItems] > 0;
}

+ (NSRect) frameRectForContentRect: (NSRect) contentRect
                         styleMask: (NSWindowStyleMask) styleMask
{
    NSRect result = [[NSDisplay currentDisplay] outsetRect: contentRect
                            forNativeWindowBorderWithStyle: styleMask];

    if ([self _reservesMenuStripForStyleMask: styleMask])
        result.size.height += [NSMainMenuView menuHeight];

    return result;
}

+ (NSRect) contentRectForFrameRect: (NSRect) frameRect
                         styleMask: (NSWindowStyleMask) styleMask
{
    NSRect result = [[NSDisplay currentDisplay] insetRect: frameRect
                           forNativeWindowBorderWithStyle: styleMask];

    if ([self _reservesMenuStripForStyleMask: styleMask])
        result.size.height -= [NSMainMenuView menuHeight];

    return result;
}

+ (CGFloat) minFrameWidthWithTitle: (NSString *) title
                         styleMask: (NSWindowStyleMask) styleMask
{
    NSUnimplementedMethod();
    return 0;
}

// The windows that are ordered in, as CoreGraphics lists them: front to back, each by its window number (which is the
// number of the NSWindow of this application that it is). AppKit has no list of its own, so what other applications show
// is seen as well.
static NSArray *onScreenWindowDescriptions(void) {
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);

    return [(NSArray *) list autorelease];
}

// The window at a point of the screen (the lower left corner of the main screen is its origin, as for all of AppKit's
// points): the frontmost window below the given one that has the point, or 0 when no window has it. A window number
// that names no window starts at the frontmost window.
+ (NSInteger) windowNumberAtPoint: (NSPoint) point
        belowWindowWithWindowNumber: (NSInteger) window
{
    NSArray *descriptions = onScreenWindowDescriptions();
    CGFloat mainHeight = CGDisplayBounds(CGMainDisplayID()).size.height;
    CGPoint cgPoint = CGPointMake(point.x, mainHeight - point.y);
    NSUInteger start = 0;

    if (window > 0) {
        for (NSUInteger i = 0; i < [descriptions count]; i++) {
            NSNumber *number = [[descriptions objectAtIndex: i] objectForKey: (NSString *) kCGWindowNumber];

            if ([number integerValue] == window) {
                start = i + 1;
                break;
            }
        }
    }

    for (NSUInteger i = start; i < [descriptions count]; i++) {
        NSDictionary *description = [descriptions objectAtIndex: i];
        CGRect bounds = CGRectNull;

        if (!CGRectMakeWithDictionaryRepresentation((CFDictionaryRef) [description objectForKey: (NSString *) kCGWindowBounds],
                                                    &bounds))
            continue;
        if (CGRectContainsPoint(bounds, cgPoint))
            return [[description objectForKey: (NSString *) kCGWindowNumber] integerValue];
    }
    return 0;
}

// The numbers of the windows that are ordered in, front to back: the application's own, or, for
// NSWindowNumberListAllApplications, every application's. There is a single space here, so the all-spaces option
// changes nothing.
+ (NSArray *) windowNumbersWithOptions: (NSWindowNumberListOptions) options {
    NSMutableArray *numbers = [NSMutableArray array];
    pid_t pid = getpid();

    for (NSDictionary *description in onScreenWindowDescriptions()) {
        if (!(options & NSWindowNumberListAllApplications) &&
            [[description objectForKey: (NSString *) kCGWindowOwnerPID] intValue] != pid)
            continue;
        [numbers addObject: [description objectForKey: (NSString *) kCGWindowNumber]];
    }
    return numbers;
}

// -_autosaveFrameKeyWithName: gives a saved frame one defaults key per screen
// layout: the fixed text, the name, then the screen frame as text. Remove every
// such key of this name. The screen frame text starts with "{", which keeps the
// keys of a longer name that begins with this one out of the match.
+ (void) removeFrameUsingName: (NSString *) name {
    if ([name length] == 0)
        return;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *prefix = [NSString stringWithFormat: @"NSWindow frame %@ ", name];

    for (NSString *key in [[defaults dictionaryRepresentation] allKeys]) {
        if ([key hasPrefix: prefix] &&
            [[key substringFromIndex: [prefix length]] hasPrefix: @"{"])
            [defaults removeObjectForKey: key];
    }
}

// The window manager's frame shows these buttons for a window with a title
// bar; the window's frame view shows them itself when the window shows no
// title bar (see NSThemeFrame). They let callers query and configure the
// buttons a window has either way.
+ (NSButton *) standardWindowButton: (NSWindowButton) button
                       forStyleMask: (NSWindowStyleMask) styleMask
{
    // QUIRK: a titled window has either none of the close, miniaturize and zoom
    // buttons (when its style is none of closable, miniaturizable and resizable) or all
    // three, each enabled only if the style asks for it. Not documented. Evidence:
    // black-box observation on macOS 27.0.1 (tier 2), for Titled, Titled|Closable,
    // Titled|Miniaturizable, Titled|Resizable and untitled styles.
    // Test: appkit_view_window_macos_defaults ("window buttons").
    const NSWindowStyleMask buttonStyles = NSWindowStyleMaskClosable
            | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    NSWindowStyleMask enabling;
    switch (button) {
    case NSWindowCloseButton:
        enabling = NSWindowStyleMaskClosable;
        break;
    case NSWindowMiniaturizeButton:
        enabling = NSWindowStyleMaskMiniaturizable;
        break;
    case NSWindowZoomButton:
        enabling = NSWindowStyleMaskResizable;
        break;
    default:
        return nil;
    }
    if (!(styleMask & NSWindowStyleMaskTitled) || !(styleMask & buttonStyles))
        return nil;

    // 14 by 16 points, as on Mac OS X 10.14.4 (14 by 14 on macOS 26.7.3).
    NSButton *result = [[NSStandardWindowButton alloc] initWithFrame: NSMakeRect(0, 0, 14, 16)];
    [result setBordered: NO];
    [result setTitle: @""];
    [(NSStandardWindowButtonCell *) [result cell] setKind: button];
    [result setEnabled: (styleMask & enabling) != 0];
    return [result autorelease];
}

+ (void) menuChanged: (NSMenu *) menu {
    NSUnimplementedMethod();
}

- (void) encodeWithCoder: (NSCoder *) coder {
    NSUnimplementedMethod();
}

// This is Apple private API
+ (Class) frameViewClassForStyleMask: (NSWindowStyleMask) styleMask {
    return [NSThemeFrame class];
}

- (instancetype) init {
    return [self initWithContentRect: NSMakeRect(100, 100, 100, 100)
                           styleMask: NSTitledWindowMask
                             backing: NSBackingStoreBuffered
                               defer: NO];
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    [NSException raise: NSInvalidArgumentException
                format: @"-[%@ %s] is not implemented for coder %@",
                        [self class], sel_getName(_cmd), coder];
    return self;
}

- (instancetype) initWithContentRect: (NSRect) contentRect
                           styleMask: (NSWindowStyleMask) styleMask
                             backing: (NSBackingStoreType) backing
                               defer: (BOOL) defer
{
    // Make sure NSApplication is initialized.
    if (!NSApp) {
        [NSApplication sharedApplication];
    }
    NS_EXTRA(NSWindow, self)->_styleMask = styleMask;
    NS_EXTRA(NSWindow, self)->_isMovable = YES;
    NS_EXTRA(NSWindow, self)->_isOpaque = YES;
    NS_EXTRA(NSWindow, self)->_alphaValue = 1.0;
    NS_EXTRA(NSWindow, self)->_backingType = backing;
    NS_EXTRA(NSWindow, self)->_isDeferred = defer;

    // QUIRK: the initializer computes the frame with the class method
    // +frameRectForContentRect:styleMask: and installs the default content
    // view with -setContentView:, but sends neither -frameRectForContentRect:
    // nor -contentRectForFrameRect: to the instance. A subclass override of
    // those two methods therefore does not run before the subclass's own
    // initializer has. The frame is moved onto the screen here, without
    // sending -constrainFrameRect:toScreen: either; ordering the window in
    // later does not move it again. Not documented. Evidence: black-box
    // observation on macOS 27.0.1 arm64 (tier 2) of an NSWindow subclass
    // that records the overrides called during
    // -initWithContentRect:styleMask:backing:defer:, for titled and
    // borderless windows, deferred or not, and of the frame of a window
    // created partly off screen, after init and after -orderFront:.
    // Test: appkit_window_init_overrides.m (window init QUIRK).
    _frame = [[self class] frameRectForContentRect: contentRect
                                         styleMask: styleMask];
    _frame = constrainRectToScreen(_frame, [NSScreen mainScreen]);
    NS_EXTRA(NSWindow, self)->_savedFrame = _frame;

    _level = NSNormalWindowLevel;
    // "The default maximum size of a window is {FLT_MAX, FLT_MAX}". The limits are kept as content
    // sizes (see -minSize), so that is the maximum of the content too.
    NS_EXTRA(NSWindow, self)->_contentMinSize = NSZeroSize;
    NS_EXTRA(NSWindow, self)->_contentMaxSize = NSMakeSize(FLT_MAX, FLT_MAX);
    NS_EXTRA(NSWindow, self)->_title = @"";
    NS_EXTRA(NSWindow, self)->_miniwindowTitle = @"";
    _backgroundColor = [[NSColor windowBackgroundColor] copy];
    NS_EXTRA(NSWindow, self)->_makeSureIsOnAScreen = YES;
    NS_EXTRA(NSWindow, self)->_releaseWhenClosed = YES;
    NS_EXTRA(NSWindow, self)->_viewsNeedDisplay = YES;
    // Titled windows are restorable by default, borderless ones are not.
    NS_EXTRA(NSWindow, self)->_restorable = (styleMask & NSWindowStyleMaskTitled) != 0;
    NS_EXTRA(NSWindow, self)->_bottomCornerRounded = YES;
    NS_EXTRA(NSWindow, self)->_flushNeeded = YES;
    NS_EXTRA(NSWindow, self)->_resizeIncrements = NSMakeSize(1, 1);
    NS_EXTRA(NSWindow, self)->_contentResizeIncrements = NSMakeSize(1, 1);

    NS_EXTRA(NSWindow, self)->_threadToContext = [[NSMutableDictionary alloc] init];

    NSRect backgroundFrame = {NSZeroPoint, _frame.size};
    _backgroundView = [[[[self class] frameViewClassForStyleMask: styleMask]
            alloc] initWithFrame: backgroundFrame];
    [_backgroundView setAutoresizesSubviews: YES];
    [_backgroundView
            setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    [_backgroundView _setWindow: self];
    [_backgroundView setNextResponder: self];

    // See the QUIRK above: not -contentRectForFrameRect:.
    NSRect contentViewFrame = contentRectInFrame(self, backgroundFrame);
    NSView *contentView = [[NSView alloc] initWithFrame: contentViewFrame];
    [contentView setAutoresizesSubviews: YES];
    [contentView
            setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];

    if ([self _menuStripPossible]) {
        NSRect menuFrame = NSMakeRect(
                contentViewFrame.origin.x, NSMaxY(contentViewFrame),
                contentViewFrame.size.width, [NSMainMenuView menuHeight]);

        // We all need to share the main menu!
        NS_EXTRA(NSWindow, self)->_menu = [[NSApp mainMenu] retain];

        NS_EXTRA(NSWindow, self)->_menuView = [[NSMainMenuView alloc] initWithFrame: menuFrame
                                                     menu: NS_EXTRA(NSWindow, self)->_menu];
        [NS_EXTRA(NSWindow, self)->_menuView setAutoresizingMask: NSViewWidthSizable | NSViewMinYMargin];
        [_backgroundView addSubview: NS_EXTRA(NSWindow, self)->_menuView];
        // The strip is there for a menu set later, and takes no room until there are items to show.
        if (![self hasMainMenu])
            [NS_EXTRA(NSWindow, self)->_menuView setHidden: YES];
    }

    [self setContentView: contentView];
    // A subclass may put a view of its own around the first content view (Logic's utility windows: the colour palette was empty): it fills the window as well.
    if (_contentView != nil && _contentView != contentView)
        [_contentView setFrame: contentViewFrame];
    [contentView release];
    [_backgroundView setNeedsDisplay: YES];

    if (!(NS_EXTRA(NSWindow, self)->_styleMask & NSAppKitPrivateWindow)) {
        [[NSApplication sharedApplication] _addWindow: self];
    }
    return self;
}

- (instancetype) initWithContentRect: (NSRect) contentRect
                           styleMask: (NSWindowStyleMask) styleMask
                             backing: (NSBackingStoreType) backing
                               defer: (BOOL) defer
                              screen: (NSScreen *) screen
{
    // FIX, relocate contentRect
    return [self initWithContentRect: contentRect
                           styleMask: styleMask
                             backing: backing
                               defer: defer];
}

+ defaultAnimationForKey: (NSString *) key {
    return nil;
}

- (instancetype) animator {
    // Property changes are applied immediately, so the window is its own
    // animator rather than a proxy that animates them. LogicBridge: animations the application gave the window
    // have delegates to tell (NSAnimatorProxy).
    if ([NS_EXTRA(NSWindow, self)->_animations count] > 0)
        return [objc_getClass("NSAnimatorProxy") animatorProxyForTarget: self];
    return self;
}

- (NSDictionary *) animations {
    return NS_EXTRA(NSWindow, self)->_animations;
}

- animationForKey: (NSString *) key {
    return [NS_EXTRA(NSWindow, self)->_animations objectForKey: key];
}

- (void) setAnimations: (NSDictionary *) dictionary {
    dictionary = [dictionary copy];
    [NS_EXTRA(NSWindow, self)->_animations release];
    NS_EXTRA(NSWindow, self)->_animations = dictionary;
}

- (NSWindow *) initWithWindowRef: (void *) carbonRef {
    NSUnimplementedMethod();
    return nil;
}

- (void) dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver: self];
    for (NSUInteger i = 0; i < 3; i++)
        [NS_EXTRA(NSWindow, self)->_standardWindowButtons[i] release];
    [NS_EXTRA(NSWindow, self)->_animations release];
    [NS_EXTRA(NSWindow, self)->_tabGroup _windowWillDeallocate];
    [NS_EXTRA(NSWindow, self)->_tabGroup release];
    [NS_EXTRA(NSWindow, self)->_separatorTrackingAdapters release];
    [NS_EXTRA(NSWindow, self)->_tabbingIdentifier release];
    [NS_EXTRA(NSWindow, self)->_sessionToplevelName release];
    [NS_EXTRA(NSWindow, self)->_subtitle release];
    [NS_EXTRA(NSWindow, self)->_childWindows release];
    [NS_EXTRA(NSWindow, self)->_drawers release];
    [NS_EXTRA(NSWindow, self)->_representedFilename release];
    [_representedURL release];
    [NS_EXTRA(NSWindow, self)->_title release];
    [NS_EXTRA(NSWindow, self)->_miniwindowTitle release];
    [_miniwindowImage release];
    [NS_EXTRA(NSWindow, self)->_appearance release];
    id<NSWindowDelegate> delegate = loadWeakRetained((id *) &_delegate);
    objc_storeWeak((id *) &_delegate, nil);
    updateWindowDelegateNotifications(self, delegate, nil);
    [delegate release];
    objc_storeWeak((id *) &NS_EXTRA(NSWindow, self)->_windowController, nil);
    objc_storeWeak(&NS_EXTRA(NSWindow, self)->_appearanceSource, nil);
    [objc_getAssociatedObject(self, &lbPrimaryFailureContext) invalidate];
    objc_setAssociatedObject(self, &lbPrimaryFailureContext, nil, OBJC_ASSOCIATION_ASSIGN);
    [_toolbar _setWindow: nil]; // (it was never released: its items, their views and what those hold stayed)
    [_toolbar release];
    _toolbar = nil;
    [_defaultButtonCell release];
    _defaultButtonCell = nil;
    [_backgroundView setNextResponder: nil];
    [_backgroundView _setWindow: nil];
    [_backgroundView release];
    // -[platformWindow invalidate] below calls back: whoever asks this window for its views then must not get
    // released ones (a panel that is still visible when it goes, like the one that asks to save).
    if ([NSApp mainWindow] == self)
        [NSApp _setMainWindow: nil];
    if ([NSApp keyWindow] == self)
        [NSApp _setKeyWindow: nil];
    _backgroundView = nil;
    [NS_EXTRA(NSWindow, self)->_menu release];
    [NS_EXTRA(NSWindow, self)->_menuView release];
    [_contentView release];
    _contentView = nil;
    [NS_EXTRA(NSWindow, self)->_contentViewController release];
    NS_EXTRA(NSWindow, self)->_contentViewController = nil;
    [_backgroundColor release];
    _backgroundColor = nil;
    [_sharedFieldEditor release];
    _sharedFieldEditor = nil;
    [NS_EXTRA(NSWindow, self)->_draggedTypes release];
    [NS_EXTRA(NSWindow, self)->_trackingAreas release];
    [NS_EXTRA(NSWindow, self)->_mouseDownViews release];
    [_autosaveFrameName release];
    [_platformWindow invalidate];
    [_platformWindow release];
    _platformWindow = nil;
    [NS_EXTRA(NSWindow, self)->_threadToContext release];
    [NS_EXTRA(NSWindow, self)->_undoManager release];
    [NS_EXTRA(NSWindow, self)->_identifier release];
    [NS_EXTRA(NSWindow, self)->_colorSpace release];
    [NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers release];
    // A weak slot has to be unregistered before the memory holding it goes.
    objc_storeWeak((id *) &_initialFirstResponder, nil);
    objc_storeWeak((id *) &_firstResponder, nil);
    NS_EXTRA_FREE(NSWindow, self);
    [super dealloc];
}

- (void) _updatePlatformWindowTitle {
    NSString *title;

    if ([self isMiniaturized])
        title = [self miniwindowTitle];
    else
        title = [self title];
    if (title == nil)
        title = @"";

    // A file's path as the title (the audio file editor in a window of its own) is written the Windows way.
    if ([title length] > 11 && [title hasPrefix: @"/Volumes/"] && [title characterAtIndex: 10] == '/')
        title = [NSString stringWithFormat: @"%C:%@", [title characterAtIndex: 9],
                                            [[title substringFromIndex: 10] stringByReplacingOccurrencesOfString: @"/" withString: @"\\"]];

    if (NS_EXTRA(NSWindow, self)->_isDocumentEdited && [title length] > 0) // (a plug-in window without a title was named "*")
        title = [@"* " stringByAppendingString: title];

    [_platformWindow setTitle: title];
}

// A window that keeps its title itself (-setTitle: and -title overridden, for a title bar of its own) does not say when it
// changes: looked at when the window is drawn.
- (void) _followOwnTitle {
    static IMP standard;
    static char shown;
    if (standard == NULL)
        standard = class_getMethodImplementation([NSWindow class], @selector(title));
    if (class_getMethodImplementation(object_getClass(self), @selector(title)) == standard)
        return;
    NSString *title = [self title], *last = objc_getAssociatedObject(self, &shown);
    if (title == last || [title isEqualToString: last])
        return;
    objc_setAssociatedObject(self, &shown, title, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [self _updatePlatformWindowTitle];
}

/*
  There are issues when creating a Win32 handle on a non-main thread, so we
  always do it on the main thread
 */
- (void) _createPlatformWindowOnMainThread {
    if (_platformWindow != nil)
        return;
    _platformWindow = [[NSDisplay currentDisplay] newWindowWithDelegate: self];
    [self _updatePlatformTitlebarKindForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask];

    // A window recreated from saved state can have its session name before the native window
    // exists. The session request must precede the first surface commit.
    if ([NS_EXTRA(NSWindow, self)->_sessionToplevelName length] > 0 &&
        [_platformWindow respondsToSelector: @selector(setSessionToplevelName:restoring:)])
        [_platformWindow setSessionToplevelName: NS_EXTRA(NSWindow, self)->_sessionToplevelName
                                       restoring: NS_EXTRA(NSWindow, self)->_restoringSessionToplevel];

    [self _updatePlatformWindowTitle];

    [[NSDraggingManager draggingManager] registerWindow: self dragTypes: nil];
}

- (CGContextRef) cgContext {
    return [[self platformWindow] cgContext];
}

// What the window shows of a title bar, for the window system's window to follow (see CGSToplevelTitlebarKind): none, the
// standard one, or a title bar that is there but shows nothing of its own (the application draws its header).
- (int) _titlebarKindForStyleMask: (NSUInteger) styleMask {
    if (![self _hasTitlebarForStyleMask: styleMask])
        return kCGSToplevelTitlebarNone;
    return [self _hasInvisibleTitlebarForStyleMask: styleMask] ? kCGSToplevelTitlebarHidden : kCGSToplevelTitlebarStandard;
}

- (void) _updatePlatformTitlebarKindForStyleMask: (NSUInteger) styleMask {
    [_platformWindow setTitlebarKind: [self _titlebarKindForStyleMask: styleMask]];
    [self _updateMenuViewForInvisibleTitlebar];
}

- (void) setStyleMask: (NSWindowStyleMask) mask {
    NS_EXTRA(NSWindow, self)->_styleMask = mask;
    // Update the fullscreen menu strip before _updatePlatformTitlebarKindForStyleMask: runs
    // _updateMenuViewForInvisibleTitlebar with the previous frame size.
    [self _updateMenuViewForFullScreen];
    [self _updatePlatformTitlebarKindForStyleMask: mask];
    [_platformWindow setStyleMask: NS_EXTRA(NSWindow, self)->_styleMask];
    // What the frame adds around the content, and so the frame size limits, depend on the style.
    [self _sizeLimitsChanged];

    [_backgroundView resizeSubviewsWithOldSize: [_backgroundView frame].size];
    [_backgroundView setNeedsDisplay: YES]; // FIXME: verify this is done
}

- (void) postNotificationName: (NSNotificationName) name {
    [[NSNotificationCenter defaultCenter] postNotificationName: name
                                                        object: self];
}

- (NSGraphicsContext *) graphicsContext {
    NSValue *key = [NSValue valueWithPointer: [NSThread currentThread]];
    NSGraphicsContext *context = [NS_EXTRA(NSWindow, self)->_threadToContext objectForKey: key];

    if (!context) {
        context = [NSGraphicsContext graphicsContextWithWindow: self];
        [NS_EXTRA(NSWindow, self)->_threadToContext setObject: context forKeyedSubscript: key];
    }

    return context;
}

- (void) platformWindowDidInvalidateCGContext: (CGWindow *) window {
    [NS_EXTRA(NSWindow, self)->_threadToContext removeAllObjects];
}

- (NSDictionary *) deviceDescription {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSValue valueWithSize: NSMakeSize(72.0, 72.0)], NSDeviceResolution,
        [NSValue valueWithSize: [self frame].size], NSDeviceSize,
        NSDeviceRGBColorSpace, NSDeviceColorSpaceName,
        [NSNumber numberWithInt: 8], NSDeviceBitsPerSample,
        [NSNumber numberWithBool: YES], NSDeviceIsScreen, nil
    ];
}

- (void *) windowRef {
    NSUnimplementedMethod();
    return NULL;
}

// Views are drawn on the main thread one after another whatever this says,
// which the documentation allows: the flag only permits concurrent drawing.
- (BOOL) allowsConcurrentViewDrawing {
    return !NS_EXTRA(NSWindow, self)->_concurrentViewDrawingDisabled;
}

- (void) setAllowsConcurrentViewDrawing: (BOOL) allows {
    NS_EXTRA(NSWindow, self)->_concurrentViewDrawingDisabled = !allows;
}

- (NSView *) contentView {
    return _contentView;
}

- (id) delegate {
    return objc_loadWeak((id *) &_delegate);
}

- (NSString *) title {
    return NS_EXTRA(NSWindow, self)->_title;
}

- (NSString *) representedFilename {
    return NS_EXTRA(NSWindow, self)->_representedFilename;
}

- (NSURL *) representedURL {
    return _representedURL;
}

- (NSWindowLevel) level {
    return _level;
}

- (NSRect) frame {
    return _frame;
}

- (NSWindowStyleMask) styleMask {
    return NS_EXTRA(NSWindow, self)->_styleMask;
}

- (NSBackingStoreType) backingType {
    return NS_EXTRA(NSWindow, self)->_backingType;
}

- (NSWindowBackingLocation) preferredBackingLocation {
    NSUnimplementedMethod();
    return 0;
}

- (void) setPreferredBackingLocation: (NSWindowBackingLocation) location {
    NSUnimplementedMethod();
}

- (NSWindowBackingLocation) backingLocation {
    NSUnimplementedMethod();
    return 0;
}

// minSize and contentMinSize (and maxSize and contentMaxSize) are two views of one limit: the
// content size is kept, and the frame size is that plus what the frame adds around the content
// (title bar, toolbar) in the current style. The last setter called wins. The _minSize and
// _maxSize ivars are unused.
- (NSSize) _frameChrome {
    return [self frameRectForContentRect: NSZeroRect].size;
}

- (NSSize) minSize {
    NSSize content = NS_EXTRA(NSWindow, self)->_contentMinSize;
    NSSize chrome = [self _frameChrome];
    return NSMakeSize(content.width + chrome.width, content.height + chrome.height);
}

- (NSSize) maxSize {
    NSSize content = NS_EXTRA(NSWindow, self)->_contentMaxSize;
    NSSize chrome = [self _frameChrome];
    return NSMakeSize(content.width + chrome.width, content.height + chrome.height);
}

- (NSSize) contentMinSize {
    return NS_EXTRA(NSWindow, self)->_contentMinSize;
}

- (NSSize) contentMaxSize {
    return NS_EXTRA(NSWindow, self)->_contentMaxSize;
}

// Stored only: Cocotron has no full screen mode that applies them.
- (NSSize) minFullScreenContentSize {
    return NS_EXTRA(NSWindow, self)->_minFullScreenContentSize;
}

- (void) setMinFullScreenContentSize: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_minFullScreenContentSize = value;
}

- (NSSize) maxFullScreenContentSize {
    return NS_EXTRA(NSWindow, self)->_maxFullScreenContentSize;
}

- (void) setMaxFullScreenContentSize: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_maxFullScreenContentSize = value;
}

- (BOOL) isOneShot {
    return NS_EXTRA(NSWindow, self)->_isOneShot;
}

- (BOOL) isOpaque {
    return NS_EXTRA(NSWindow, self)->_isOpaque;
}

- (BOOL) hasDynamicDepthLimit {
    return NS_EXTRA(NSWindow, self)->_dynamicDepthLimit;
}

- (BOOL) isReleasedWhenClosed {
    return NS_EXTRA(NSWindow, self)->_releaseWhenClosed;
}

- (BOOL) preventsApplicationTerminationWhenModal {
    return !NS_EXTRA(NSWindow, self)->_allowsTerminationWhenModal;
}

- (void) setPreventsApplicationTerminationWhenModal: (BOOL) prevents {
    NS_EXTRA(NSWindow, self)->_allowsTerminationWhenModal = !prevents;
}

- (BOOL) hidesOnDeactivate {
    return NS_EXTRA(NSWindow, self)->_hidesOnDeactivate;
}

- (BOOL) worksWhenModal {
    // We do work when we're running a modal session
    return (NS_EXTRA(NSWindow, self)->_sheetContext && [NS_EXTRA(NSWindow, self)->_sheetContext modalSession] != nil);
}

- (BOOL) isSheet {
    return (NS_EXTRA(NSWindow, self)->_styleMask & NSDocModalWindowMask) ? YES : NO;
}

- (BOOL) acceptsMouseMovedEvents {
    return NS_EXTRA(NSWindow, self)->_acceptsMouseMovedEvents;
}

- (BOOL) isExcludedFromWindowsMenu {
    return NS_EXTRA(NSWindow, self)->_excludedFromWindowsMenu;
}

- (BOOL) isAutodisplay {
    return NS_EXTRA(NSWindow, self)->_isAutodisplay;
}

- (BOOL) isFlushWindowDisabled {
    return NS_EXTRA(NSWindow, self)->_isFlushWindowDisabled;
}

- (NSString *) frameAutosaveName {
    return _autosaveFrameName;
}

- (BOOL) hasShadow {
    return NS_EXTRA(NSWindow, self)->_hasShadow;
}

- (BOOL) ignoresMouseEvents {
    return NS_EXTRA(NSWindow, self)->_ignoresMouseEvents;
}

- (NSSize) aspectRatio {
    return NSMakeSize(1.0, NS_EXTRA(NSWindow, self)->_resizeIncrements.height / NS_EXTRA(NSWindow, self)->_resizeIncrements.width);
}

- (NSSize) contentAspectRatio {
    return NSMakeSize(1.0, NS_EXTRA(NSWindow, self)->_contentResizeIncrements.height /
                                   NS_EXTRA(NSWindow, self)->_contentResizeIncrements.width);
}

- (BOOL) autorecalculatesKeyViewLoop {
    return NS_EXTRA(NSWindow, self)->_autorecalculatesKeyViewLoop;
}

- (BOOL) canHide {
    return NS_EXTRA(NSWindow, self)->_canHide;
}

- (BOOL) canStoreColor {
    return NS_EXTRA(NSWindow, self)->_canStoreColor;
}

- (BOOL) showsResizeIndicator {
    return NS_EXTRA(NSWindow, self)->_showsResizeIndicator;
}

- (BOOL) showsToolbarButton {
    return NS_EXTRA(NSWindow, self)->_showsToolbarButton;
}

- (BOOL) displaysWhenScreenProfileChanges {
    return NS_EXTRA(NSWindow, self)->_displaysWhenScreenProfileChanges;
}

- (BOOL) isMovableByWindowBackground {
    return NS_EXTRA(NSWindow, self)->_isMovableByWindowBackground;
}

- (BOOL) allowsToolTipsWhenApplicationIsInactive {
    return NS_EXTRA(NSWindow, self)->_allowsToolTipsWhenApplicationIsInactive;
}

- (NSImage *) miniwindowImage {
    return _miniwindowImage;
}

- (NSString *) miniwindowTitle {
    return NS_EXTRA(NSWindow, self)->_miniwindowTitle;
}

- (NSDockTile *) dockTile {
    NSUnimplementedMethod();
    return nil;
}

- (NSColor *) backgroundColor {
    return _backgroundColor;
}

- (CGFloat) alphaValue {
    return NS_EXTRA(NSWindow, self)->_alphaValue;
}

- (NSWindowDepth) depthLimit {
    return 0;
}

- (NSSize) resizeIncrements {
    return NS_EXTRA(NSWindow, self)->_resizeIncrements;
}

- (NSSize) contentResizeIncrements {
    return NS_EXTRA(NSWindow, self)->_contentResizeIncrements;
}

- (BOOL) preservesContentDuringLiveResize {
    return NO;
}

- (NSToolbar *) toolbar {
    return _toolbar;
}

- (NSView *) initialFirstResponder {
    return objc_loadWeak((id *) &_initialFirstResponder);
}

- (void) setDelegate: (id<NSWindowDelegate>) delegate {
    id<NSWindowDelegate> oldDelegate = loadWeakRetained((id *) &_delegate);
    objc_storeWeak((id *) &_delegate, delegate);
    updateWindowDelegateNotifications(self, oldDelegate, delegate);
    [oldDelegate release];
}

- (void) _makeSureIsOnAScreen {
    if (!NS_EXTRA(NSWindow, self)->_makeSureIsOnAScreen || ![self isVisible] || [self isMiniaturized]) {
        return;
    }

    NSRect frame = _frame;
    BOOL changed = NO;
#if 1
    BOOL tooFarLeft = YES, tooFarRight = YES, tooFarUp = YES, tooFarDown = YES;
    CGFloat leastX = 0, maxX = 0, leastY = 0, maxY = 0;

    for (NSScreen *screen in [NSScreen screens]) {
        NSRect screenFrame = [screen frame];

        if (NSMaxX(frame) > screenFrame.origin.x + 20)
            tooFarLeft = NO;
        if (frame.origin.x < NSMaxX(screenFrame) - 20)
            tooFarRight = NO;
        if (frame.origin.y < NSMaxY(screenFrame) - 20)
            tooFarUp = NO;
        if (NSMaxY(frame) > screenFrame.origin.y + 20)
            tooFarDown = NO;

        if (screenFrame.origin.x < leastX)
            leastX = screenFrame.origin.x;
        if (screenFrame.origin.y < leastY)
            leastY = screenFrame.origin.y;
        if (NSMaxX(screenFrame) > maxX)
            maxX = NSMaxX(screenFrame);
        if (NSMaxY(screenFrame) > maxY)
            maxY = NSMaxY(screenFrame);
    }

    if (tooFarLeft) {
        frame.origin.x = (leastX + 20) - frame.size.width;
        changed = YES;
    }
    if (tooFarRight) {
        frame.origin.x = maxX - 20;
        changed = YES;
    }
    if (tooFarUp) {
        frame.origin.y = (maxY - 20) - frame.size.height;
        changed = YES;
    }
    if (tooFarDown) {
        changed = YES;
        frame.origin.y = (leastY + 20) - frame.size.height;
    }
#else
    NSRect virtual = NSZeroRect;

    for (NSScreen *screen in [NSScreen screens]) {
        NSRect screenFrame = [screen frame];
        virtual = NSUnionRect(virtual, screen);
    }
    virtual = NSInsetRect(virtual, 20, 20);

    if (NSMaxX(frame) < virtual.origin.x) {
        frame.origin.x = virtual.origin.x - frame.size.width;
        changed = YES;
    }
    if (frame.origin.x > NSMaxX(virtual)) {
        frame.origin.x = NSMaxX(virtual);
        changed = YES;
    }

    if (NSMaxY(frame) > NSMaxY(virtual)) {
        frame.origin.y = NSMaxY(virtual) - frame.size.height;
        changed = YES;
    }
    if (NSMaxY(frame) < virtual.origin.y) {
        changed = YES;
        frame.origin.y = virtual.origin.y - frame.size.height;
    }
#endif

    // A window that sits exactly at the limit (a window an application keeps hidden at the screen's corner)
    // computes its own frame back. Setting it would only restart the check (-setFrame:display: asks for
    // another one) and make the platform window reconfigure itself, which the window system reports
    // back: a loop that spins the application's main thread while it is idle.
    if (changed && !NSEqualRects(frame, _frame)) {
        [self setFrame: frame display: YES];
    }
    NS_EXTRA(NSWindow, self)->_makeSureIsOnAScreen = NO;
}

- (void) setFrame: (NSRect) frame display: (BOOL) display {
    [self setFrame: frame display: display animate: NO];
}

- (void) _animateWithContext: (NSWindowAnimationContext *) context {
    NSRect frame = [self frame];
    NSDictionary *userInfo = [NSDictionary dictionaryWithObject: context forKey: @"NSWindowAnimationContext"];

    if (NS_EXTRA(NSWindow, self)->_animationContext == nil)
        NS_EXTRA(NSWindow, self)->_animationContext = [context retain];

    if (NS_EXTRA(NSWindow, self)->_animationContext != context)
        [NSException raise: NSInvalidArgumentException
                    format: @"-[%@ %@]: attempt to animate frame while "
                            @"animation still in progress",
                            [self class], NSStringFromSelector(_cmd)];

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSWindowWillAnimateNotification
                          object: self
                        userInfo: userInfo];

    [context decrement];

    if ([context stepCount] > 0) {
        frame.origin.x += [context stepRect].origin.x;
        frame.origin.y += [context stepRect].origin.y;
        frame.size.width += [context stepRect].size.width;
        frame.size.height += [context stepRect].size.height;
    } else
        frame = [context targetRect];

    [self setFrame: frame display: [context display]];

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSWindowAnimatingNotification
                          object: self
                        userInfo: userInfo];

    if ([context stepCount] > 0) {
        [self performSelector: _cmd
                   withObject: context
                   afterDelay: [context stepInterval]];
    } else {
        [[NSNotificationCenter defaultCenter]
                postNotificationName: NSWindowDidAnimateNotification
                              object: self
                            userInfo: userInfo];

        [NS_EXTRA(NSWindow, self)->_animationContext release];
        NS_EXTRA(NSWindow, self)->_animationContext = nil;
#if 0
        if ([_backgroundView cachesImageForAnimation])
            [_backgroundView invalidateCachedImage];
#endif
    }
}

- (NSWindowAnimationContext *) _animationContext {
    return NS_EXTRA(NSWindow, self)->_animationContext;
}

// LB_TRACE_FRAMES=1: every change of a window's frame with its callers.
static void LBTraceFrame(NSWindow *window, NSRect from, NSRect to) {
    static int on = -1;
    if (on < 0) on = getenv("LB_TRACE_FRAMES") != NULL;
    if (!on || NSEqualRects(from, to)) return;
    fprintf(stderr, "LB_FRAME_SET %s w=%ld visible=%d %.0f,%.0f %.0fx%.0f -> %.0f,%.0f %.0fx%.0f", object_getClassName(window), (long) [window windowNumber], [window isVisible],
            from.origin.x, from.origin.y, from.size.width, from.size.height, to.origin.x, to.origin.y, to.size.width, to.size.height);
    void **fp = __builtin_frame_address(0);
    for (int i = 0; i < 14 && fp != NULL && ((uintptr_t) fp & 7) == 0 && fp[1] != NULL; i++) {
        Dl_info info = {0};
        if (dladdr(fp[1], &info) == 0 || info.dli_fname == NULL) break;
        const char *slash = strrchr(info.dli_fname, '/');
        fprintf(stderr, " < %s+0x%lx %s", slash ? slash + 1 : info.dli_fname, (unsigned long) ((char *) fp[1] - (char *) info.dli_fbase), info.dli_sname ? info.dli_sname : "");
        if ((void **) fp[0] <= fp) break;
        fp = (void **) fp[0];
    }
    fprintf(stderr, "\n");
}

- (void) setFrame: (NSRect) newFrame
          display: (BOOL) display
          animate: (BOOL) animate
{
    LBTraceFrame(self, _frame, newFrame);
    BOOL didSize = !NSEqualSizes(newFrame.size, _frame.size);
    BOOL didMove = !NSEqualPoints(newFrame.origin, _frame.origin);
    NSSize moved = NSMakeSize(newFrame.origin.x - _frame.origin.x, newFrame.origin.y - _frame.origin.y);

    _frame = newFrame;
    NS_EXTRA(NSWindow, self)->_clampedPlatformFrameSize = NSZeroSize;
    NS_EXTRA(NSWindow, self)->_makeSureIsOnAScreen = YES;

    [_backgroundView setFrameSize: _frame.size];
    [_platformWindow setFrame: _frame];

    if (didSize) {
        // The views were resized before the platform window, which places the native windows of root layers
        // from its own height; place them again now that it has the new size.
        [_backgroundView _updateLayerContextFrames];
        [self resetCursorRects];
        [self postNotificationName: NSWindowDidResizeNotification];
    }

    if (didMove) {
        [self _moveChildWindowsBy: moved];
        [self postNotificationName: NSWindowDidMoveNotification];
    }
    if ((didSize || didMove) && NS_EXTRA(NSWindow, self)->_sheetContext != nil && [[NS_EXTRA(NSWindow, self)->_sheetContext sheet] isVisible])
        [self _setSheetOrigin]; // LogicBridge (R566): a sheet stays at its window, whoever moves that

    // If you setFrame:display:YES before rearranging views with only setFrame:
    // calls (which do not mark the view for display) Cocoa will properly
    // redisplay the views. So, doing a hard display right here is not the right
    // thing to do, delay it.
    if (display) {
        if (!NS_EXTRA(NSWindow, self)->_isDeferred || _platformWindow != nil)
            [self platformWindow];
        [_backgroundView setNeedsDisplay: YES];
    }

    if (animate) {
        NSWindowAnimationContext *context;
        context = [NSWindowAnimationContext
                contextToTransformWindow: self
                               startRect: [self frame]
                              targetRect: newFrame
                              resizeTime: [self animationResizeTime: newFrame]
                                 display: display];
        [self _animateWithContext: context];
    }
}

- (void) setContentSize: (NSSize) size {
    NSRect content = [self contentRectForFrameRect: [self frame]];
    content.size = size;
    NSRect frame = [self frameRectForContentRect: content];
    [self setFrame: frame display: YES];
}

// Moving a window sends no -setFrame:display: a subclass overrides: Logic's plug-in window overrides it to keep the top edge
// where it is whatever is asked for (-[CLgPluginWindow setFrame:display:]), and moves itself with the methods below. Sent on to the
// override, its windows all stayed at the lower left corner of the screen, where they were made.
static void moveWindowTo(NSWindow *self, NSPoint origin) {
    static void (*setFrame)(id, SEL, NSRect, BOOL, BOOL);
    if (setFrame == NULL)
        setFrame = (void (*)(id, SEL, NSRect, BOOL, BOOL)) [NSWindow instanceMethodForSelector: @selector(setFrame:display:animate:)];
    NSRect frame = [self frame];
    frame.origin = origin;
    setFrame(self, @selector(setFrame:display:animate:), frame, NO, NO);
}

- (void) setFrameOrigin: (NSPoint) point {
    moveWindowTo(self, point);
}

- (void) setFrameTopLeftPoint: (NSPoint) point {
    moveWindowTo(self, NSMakePoint(point.x, point.y - [self frame].size.height));
}

// The window system limits user resizing to the sizes below, which a platform window reads when
// it is told they changed.
- (void) _sizeLimitsChanged {
    id platform = _platformWindow;
    if ([platform respondsToSelector: @selector(sizeLimitsChanged)])
        [platform sizeLimitsChanged];
}

// QUIRK: the minimum and maximum of the frame and of the content are two views of one limit: setting
// either changes what the other returns and the last call wins (the documentation lists them as
// separate properties). A minimum below what the frame adds around the content is zero as a content
// size, a maximum below it goes negative, and a titled window with no minimum reports a minSize one
// title bar high. Evidence: black-box observation on macOS 26.7.3 (tier 2): after setMinSize 300x200
// contentMinSize is 300x168, a later setContentMinSize 100x100 makes minSize 100x132, and setMaxSize
// 0x0 gives contentMaxSize 0x-32.
// Test: tests/appkit-window-frame-size-limits.m (the quirk_ checks).
- (NSSize) _minFrameSize {
    NSSize content = NS_EXTRA(NSWindow, self)->_contentMinSize;
    NSSize chrome = [self _frameChrome];
    return NSMakeSize(content.width > 0 ? content.width + chrome.width : 0,
                      content.height > 0 ? content.height + chrome.height : 0);
}

- (NSSize) _maxFrameSize {
    NSSize content = NS_EXTRA(NSWindow, self)->_contentMaxSize;
    NSSize chrome = [self _frameChrome];
    return NSMakeSize(content.width > 0 && content.width < FLT_MAX ? content.width + chrome.width : FLT_MAX,
                      content.height > 0 && content.height < FLT_MAX ? content.height + chrome.height : FLT_MAX);
}

- (void) setMinSize: (NSSize) size {
    NSSize chrome = [self _frameChrome];
    NS_EXTRA(NSWindow, self)->_contentMinSize =
            NSMakeSize(MAX(0, size.width - chrome.width), MAX(0, size.height - chrome.height));
    [self _sizeLimitsChanged];
}

- (void) setMaxSize: (NSSize) size {
    NSSize chrome = [self _frameChrome];
    NS_EXTRA(NSWindow, self)->_contentMaxSize =
            NSMakeSize(size.width - chrome.width, size.height - chrome.height);
    [self _sizeLimitsChanged];
}

- (void) setContentMinSize: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_contentMinSize = value;
    [self _sizeLimitsChanged];
}

- (void) setContentMaxSize: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_contentMaxSize = value;
    [self _sizeLimitsChanged];
}

- (void) setContentBorderThickness: (CGFloat) thickness
                           forEdge: (NSRectEdge) edge
{
    // FIXME: should warn, but low priority cosmetic, so we dont, still needs to
    // be implemented
    //   NSUnimplementedMethod();
}

- (void) setMovable: (BOOL) movable {
    NS_EXTRA(NSWindow, self)->_isMovable = movable;
}

- (void) performWindowDragWithEvent: (NSEvent *) event {
    if (!NS_EXTRA(NSWindow, self)->_isMovable || [event type] != NSLeftMouseDown)
        return;

    // The window system moves the window itself where it can, as the window
    // server does on macOS: the window manager or compositor then keeps the
    // window under the pointer until the button is released, and the release
    // goes to it rather than to the application.
    if ([_platformWindow moveByWindowSystem])
        return;

    // Otherwise follow the pointer in screen coordinates. An event's location in the
    // window is measured against where the window really is, which lags
    // behind -setFrameOrigin: while the window system catches up, so
    // converting it with the new frame would feed that lag back in.
    NSPoint origin = [self frame].origin;
    NSPoint first = [NSEvent mouseLocation];
    for (;;) {
        NSEvent *next = [self nextEventMatchingMask: NSLeftMouseUpMask |
                                                     NSLeftMouseDraggedMask];
        if (next == nil || [next type] == NSLeftMouseUp)
            break;

        NSPoint point = [NSEvent mouseLocation];
        [self setFrameOrigin: NSMakePoint(origin.x + point.x - first.x,
                                          origin.y + point.y - first.y)];
    }
}

- (void) setBackingType: (NSBackingStoreType) value {
    NS_EXTRA(NSWindow, self)->_backingType = value;
    NSUnimplementedMethod();
}

- (void) setDynamicDepthLimit: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_dynamicDepthLimit = value;
}

- (void) setOneShot: (BOOL) flag {
    NS_EXTRA(NSWindow, self)->_isOneShot = flag;
}

- (void) setReleasedWhenClosed: (BOOL) flag {
    NS_EXTRA(NSWindow, self)->_releaseWhenClosed = flag;
}

- (void) setHidesOnDeactivate: (BOOL) flag {
    NS_EXTRA(NSWindow, self)->_hidesOnDeactivate = flag;
}

- (void) setAcceptsMouseMovedEvents: (BOOL) flag {
    NS_EXTRA(NSWindow, self)->_acceptsMouseMovedEvents = flag;
    [_platformWindow syncDelegateProperties];
}

- (void) setExcludedFromWindowsMenu: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_excludedFromWindowsMenu = value;
}

- (void) setAutodisplay: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_isAutodisplay = value;
}

- (void) setAutorecalculatesContentBorderThickness: (BOOL) automatic
                                           forEdge: (NSRectEdge) edge
{
    // FIXME: should warn, but low priority cosmetic, so we dont, still needs to
    // be implemented
    //   NSUnimplementedMethod();
}

- (BOOL) _isApplicationWindow {
    return ![self isKindOfClass: [NSPanel class]] && [self isVisible] &&
           ![self isExcludedFromWindowsMenu];
}

- (void) setTitle: (NSString *) title {
    title = [title copy];
    [NS_EXTRA(NSWindow, self)->_title release];
    NS_EXTRA(NSWindow, self)->_title = title;

    [NS_EXTRA(NSWindow, self)->_miniwindowTitle release];
    NS_EXTRA(NSWindow, self)->_miniwindowTitle = [title copy];

    [self _updatePlatformWindowTitle];

    if ([self _isApplicationWindow])
        [NSApp changeWindowsItem: self title: title filename: NO];
}

- (void) setTitleWithRepresentedFilename: (NSString *) filename {
    [self setTitle: [NSString
                            stringWithFormat:
                                    @"%@  --  %@", [filename lastPathComponent],
                                    [filename
                                            stringByDeletingLastPathComponent]]];

    if ([self _isApplicationWindow])
        [NSApp changeWindowsItem: self title: filename filename: YES];
}

+ (instancetype) windowWithContentViewController: (NSViewController *) controller {
    NSSize size = [controller preferredContentSize];
    if (NSEqualSizes(size, NSZeroSize))
        size = [[controller view] frame].size;
    if (size.width <= 0 || size.height <= 0) // LogicBridge: a view that has no frame yet is as large as its constraints or its content say
        size = [[controller view] fittingSize];
    NSWindow *window = [[[self alloc]
            initWithContentRect: NSMakeRect(0, 0, size.width, size.height)
                      styleMask: NSTitledWindowMask | NSClosableWindowMask |
                                 NSMiniaturizableWindowMask | NSResizableWindowMask
                        backing: NSBackingStoreBuffered
                          defer: YES] autorelease];
    [window setContentViewController: controller];
    if ([controller title] != nil)
        [window setTitle: [controller title]];
    return window;
}

- (NSViewController *) contentViewController {
    return NS_EXTRA(NSWindow, self)->_contentViewController;
}

- (void) setContentViewController: (NSViewController *) controller {
    [controller retain];
    [NS_EXTRA(NSWindow, self)->_contentViewController release];
    NS_EXTRA(NSWindow, self)->_contentViewController = controller;
    if (controller != nil)
        [self setContentView: [controller view]];
}

- (void) setContentView: (NSView *) view {
    view = [view retain];
    // The initializer installs the first content view with its frame set.
    if (_contentView != nil)
        [view setFrame: [_contentView frame]];

    // LogicBridge: the window gives its content view its frame, always: the view fills the content rectangle. One from a nib that
    // does not translate its autoresizing mask (Logic's splash) has no constraint to its superview, and the layout of the frame view
    // gave it a height of 0 somewhere else. Its own constraints still size the window (-_fitContentSizeToConstraints).
    if (view != nil && ![view translatesAutoresizingMaskIntoConstraints]) {
        [view setTranslatesAutoresizingMaskIntoConstraints: YES];
        [view setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    }
    [_contentView removeFromSuperview];
    [_contentView release];

    _contentView = view;

    [_backgroundView addSubview: _contentView];
}

- (void) setInitialFirstResponder: (NSView *) view {
    // This view can be removed and released before the window is first shown.
    objc_storeWeakOrNil((id *) &_initialFirstResponder, view);
}

- (void) setMiniwindowImage: (NSImage *) image {
    image = [image retain];
    [_miniwindowImage release];
    _miniwindowImage = image;
}

- (void) setMiniwindowTitle: (NSString *) title {
    title = [title copy];
    [NS_EXTRA(NSWindow, self)->_miniwindowTitle release];
    NS_EXTRA(NSWindow, self)->_miniwindowTitle = title;

    [self _updatePlatformWindowTitle];
}

- (void) setBackgroundColor: (NSColor *) color {
    if (color == nil)
        color = [NSColor windowBackgroundColor];
    color = [color copy];
    [_backgroundColor release];
    _backgroundColor = color;
    [_backgroundView setNeedsDisplay: YES];
}

- (void) setAlphaValue: (CGFloat) value {
    NS_EXTRA(NSWindow, self)->_alphaValue = value;
    [_platformWindow setAlphaValue: value];
}

- (void) _toolbarSizeDidChangeFromOldHeight: (CGFloat) oldHeight {
    NSView *toolbarView = [_toolbar _view];
    NSAutoresizingMaskOptions mask = [[self contentView] autoresizingMask];
    NSRect frame = [self frame];

    [_toolbar
            layoutFrameSizeWithWidth: NSWidth([[self _backgroundView] bounds])];
    CGFloat newHeight = [_toolbar visibleHeight];
    CGFloat contentHeightDelta = newHeight - oldHeight;

    frame.size.height += contentHeightDelta;
    frame.origin.y -= contentHeightDelta;

    NSRect backgroundBounds = [self _backgroundView].bounds;
    NSPoint toolbarOrigin;
    toolbarOrigin.x = backgroundBounds.origin.x;
    toolbarOrigin.y = NSMaxY([[self contentView] frame]) + LBAccessoryHeight(self) - contentHeightDelta;
    [toolbarView setFrameOrigin: toolbarOrigin];

    NSRect before = [self frame];
    // LogicBridge (R565): a window that keeps its height whatever it is asked for (Logic's floating transport: -setFrame:display: puts the old one back)
    // does not grow for its toolbar on macOS either. Its height has room for the title bar there, which lies outside of the frame here: when no more than
    // that is left below the toolbar, it is taken away, else an empty strip would show.
    static const CGFloat kTitleBar = 28;
    if (contentHeightDelta > 0 && oldHeight == 0 && before.size.height - newHeight <= kTitleBar && before.size.height >= newHeight) {
        [[self contentView] setAutoresizingMask: NSViewNotSizable];
        [self setFrame: frame display: NO];
        if ([self frame].size.height == before.size.height) {
            frame.size.height = newHeight;
            frame.origin.y = NSMaxY(before) - newHeight;
            [[self contentView] setFrameSize: NSMakeSize(NSWidth([[self contentView] frame]), 0)];
            [toolbarView setFrameOrigin: NSMakePoint(toolbarOrigin.x, 0)];
        }
    }
    [[self contentView] setAutoresizingMask: NSViewNotSizable];
    [self setFrame: frame display: NO animate: NO];

    [[self contentView] setAutoresizingMask: mask];
    if (getenv("LB_TRACE_TOOLBAR") != NULL)
        fprintf(stderr, "LB_TOOLBAR window %s height %g wanted %g now %g toolbar %g -> %g content %g min %g\n", object_getClassName(self), before.size.height, frame.size.height, [self frame].size.height, oldHeight, newHeight, [[self contentView] frame].size.height, [self minSize].height);
}

- (void) setToolbar: (NSToolbar *) toolbar {
    if (toolbar == _toolbar) {
        return;
    }
    toolbar = [toolbar retain];

    CGFloat oldHeight = [_toolbar visibleHeight];
    [_toolbar _setWindow: nil];
    [[_toolbar _view] removeFromSuperview];
    [_toolbar release];
    if (_toolbar != nil) {
        [[self _backgroundView] setNeedsDisplay: YES];
    }

    _toolbar = toolbar;

    if (_toolbar != nil) {
        [_toolbar _setWindow: self];
        [[self _backgroundView] addSubview: [_toolbar _view]];
        [[self _backgroundView] setNeedsDisplay: YES];
    }
    [self _toolbarSizeDidChangeFromOldHeight: oldHeight];
}

- (void) setDefaultButtonCell: (NSButtonCell *) buttonCell {
    [_defaultButtonCell autorelease];
    _defaultButtonCell = [buttonCell retain];
    [_defaultButtonCell setKeyEquivalent: @"\r"];
    [[_defaultButtonCell controlView] setNeedsDisplay: YES];
}

- (void) setWindowController: (NSWindowController *) value {
    // The responder chain is left alone: the window controller puts itself after the window (-[NSWindowController
    // setWindow:]). Observed on macOS 26.7.3 and Mac OS X 10.14.4: setWindowController: nil leaves the controller as
    // the window's next responder, and setWindowController: on a window with another next responder does not insert it.
    objc_storeWeak((id *) &NS_EXTRA(NSWindow, self)->_windowController, value);
    /*
      Cocoa does not setReleasedWhenClosed: NO when setWindowController: is
      called. The NSWindowController class does setReleasedWhenClosed: NO in
      conjunction with setWindowController:

      However, there is one application (AC), which calls setWindowController:
      standalone and does _something else_ which also does
      setReleasedWhenClosed: NO. Perhaps some byproduct of NSDocument,
      NSWindowController or NSWindow. THis hasn't been figured out yet. So, in
      the meantime we do setReleasedWhenClosed: NO since all cases which do call
      setWindowController: also want setReleasedWhenClosed: NO.
    */
    [self setReleasedWhenClosed: NO];
}

- (void) setDocumentEdited: (BOOL) flag {
    NS_EXTRA(NSWindow, self)->_isDocumentEdited = flag;
    [self _updatePlatformWindowTitle];
}

- (void) setContentAspectRatio: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_resizeIncrements.width = 1.0;
    NS_EXTRA(NSWindow, self)->_resizeIncrements.height = value.height / value.width;
}

- (void) setHasShadow: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_hasShadow = value;
    [_platformWindow setHasShadow: value];
}

- (void) setIgnoresMouseEvents: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_ignoresMouseEvents = value;
    [_platformWindow syncDelegateProperties];
}

- (void) setAspectRatio: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_resizeIncrements.width = 1.0;
    NS_EXTRA(NSWindow, self)->_resizeIncrements.height = value.height / value.width;
}

- (void) setAutorecalculatesKeyViewLoop: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_autorecalculatesKeyViewLoop = value;
}

- (void) setCanHide: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_canHide = value;
}

// There is no login window to show windows on, so the flag is only stored.
- (void) setCanBecomeVisibleWithoutLogin: (BOOL) flag {
    NS_EXTRA(NSWindow, self)->_canBecomeVisibleWithoutLogin = flag;
}

- (NSArray<NSWindow *> *) tabbedWindows {
    // Windows without a tab bar have no tab group. Cocotron does not yet
    // provide native window tabbing.
    return nil;
}

- (BOOL) bottomCornerRounded {
    return NS_EXTRA(NSWindow, self)->_bottomCornerRounded;
}

// QUIRK: whether a window has a tab group. Not documented. Evidence:
// black-box observation on macOS 10.14.4 and 26.7.3 (tier 2): a window has
// one once it has a tabbing identifier set explicitly, or prefers tabs, and
// not when tabbing is disallowed; the group keeps the identifier it was made
// with. macOS 26.7.3 gives a borderless window none; 10.14.4 does, and that
// is followed here.
// Test: appkit-window-tab-group (cases named "quirk").
- (NSWindowTabGroup *) tabGroup {
    NSWindowTabGroup *group = NS_EXTRA(NSWindow, self)->_tabGroup;

    if (group == nil && [self _participatesInTabbing]) {
        group = [[NSWindowTabGroup alloc] _initWithWindow: self];
        NS_EXTRA(NSWindow, self)->_tabGroup = group;
    }
    return group;
}

- (BOOL) _participatesInTabbing {
    NSWindowTabbingMode mode = NS_EXTRA(NSWindow, self)->_tabbingMode;

    if (mode == NSWindowTabbingModeDisallowed)
        return NO;
    return NS_EXTRA(NSWindow, self)->_tabbingIdentifier != nil ||
           mode == NSWindowTabbingModePreferred;
}

- (id) tab {
    // A window without a tab group has no tab object.
    return nil;
}

- (void) setBottomCornerRounded: (BOOL) rounded {
    NS_EXTRA(NSWindow, self)->_bottomCornerRounded = rounded;
}

- (void) setLevel: (NSInteger) value {
    _level = value;
    [_platformWindow setLevel: _level];
}

- (void) setOpaque: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_isOpaque = value;
    [_platformWindow setOpaque: NS_EXTRA(NSWindow, self)->_isOpaque];
    [_backgroundView setNeedsDisplay: YES];
}

- (void) setParentWindow: (NSWindow *) value {
    NS_EXTRA(NSWindow, self)->_parentWindow = value;
}

- (void) setPreservesContentDuringLiveResize: (BOOL) value {
    // _preservesContentDuringLiveResize=value;
}

// The represented filename and URL describe the same file; setting one updates
// the other. A non-file URL has no filename.
- (void) setRepresentedFilename: (NSString *) value {
    value = [value copy];
    [NS_EXTRA(NSWindow, self)->_representedFilename release];
    NS_EXTRA(NSWindow, self)->_representedFilename = value;

    [_representedURL release];
    _representedURL = [value length] > 0
            ? [[NSURL fileURLWithPath: value] retain] : nil;
}

- (void) setRepresentedURL: (NSURL *) newURL {
    newURL = [newURL copy];
    [_representedURL release];
    _representedURL = newURL;

    [NS_EXTRA(NSWindow, self)->_representedFilename release];
    NS_EXTRA(NSWindow, self)->_representedFilename = [newURL isFileURL] ? [[newURL path] copy] : nil;
}

- (void) setResizeIncrements: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_resizeIncrements = value;
}

- (void) setShowsResizeIndicator: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_showsResizeIndicator = value;
}

// QUIRK: setting the property has no effect, showsToolbarButton keeps answering NO (with or without a toolbar, before and after the
// window is shown). The property is deprecated and its behaviour is not documented. Evidence: black-box observation on macOS 10.14.4 and
// 26.7.3 (tier 2). Test: tests/appkit-recessed-pulldown-aqua-controls.m (section 5)
- (void) setShowsToolbarButton: (BOOL) value {
}

- (void) setContentResizeIncrements: (NSSize) value {
    NS_EXTRA(NSWindow, self)->_contentResizeIncrements = value;
}

- (void) setDepthLimit: (NSWindowDepth) value {
    NSUnimplementedMethod();
}

- (void) setDisplaysWhenScreenProfileChanges: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_displaysWhenScreenProfileChanges = value;
}

- (void) setMovableByWindowBackground: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_isMovableByWindowBackground = value;
}

- (void) setAllowsToolTipsWhenApplicationIsInactive: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_allowsToolTipsWhenApplicationIsInactive = value;
}

- (BOOL) autorecalculatesContentBorderThicknessForEdge: (NSRectEdge) edge {
    NSUnimplementedMethod();
    return NO;
}

- (CGFloat) contentBorderThicknessForEdge: (NSRectEdge) edge {
    NSUnimplementedMethod();
    return 0.;
}

- (NSString *) _autosaveFrameKeyWithName: (NSString *) name {
    return [NSString stringWithFormat: @"NSWindow frame %@ %@", name,
                                       NSStringFromRect([[self screen] frame])];
}

- (BOOL) setFrameUsingName: (NSString *) name {
    return [self setFrameUsingName: name force: NO];
}

- (BOOL) setFrameUsingName: (NSString *) name force: (BOOL) force {
    NSString *key = [self _autosaveFrameKeyWithName: name];
    NSString *value = [[NSUserDefaults standardUserDefaults] objectForKey: key];

    if ([value length] == 0)
        return NO;

    [self setFrameFromString: value];
    return YES;
}

- (void) _setFrameAutosaveNameNoIO: (NSString *) name {
    name = [name copy];
    [_autosaveFrameName release];
    _autosaveFrameName = name;
}

- (BOOL) setFrameAutosaveName: (NSString *) name {
    [self _setFrameAutosaveNameNoIO: name];

    [self setFrameUsingName: _autosaveFrameName];
    [self saveFrameUsingName: _autosaveFrameName];
    return YES;
}

- (void) postAwakeFromNib {
    /*
      We do this after awakeFromNib because a saved frame is also post
      awakeFromNib. If awakeFromNib modifies the windows adornments we need to
      wait until here to actually set it.
    */
    if ([_autosaveFrameName length] > 0) {
        [self setFrameUsingName: _autosaveFrameName];
        [self saveFrameUsingName: _autosaveFrameName];
    }
}

- (void) saveFrameUsingName: (NSString *) name {
    if ([name length] > 0) {
        NSString *key = [self _autosaveFrameKeyWithName: name];
        NSString *value = [self stringWithSavedFrame];

        [[NSUserDefaults standardUserDefaults] setObject: value forKey: key];
    }
}

- (void) setFrameFromString: (NSString *) value {
    NSRect rect = NSRectFromString(value);

    if (!NSIsEmptyRect(rect)) {
        [self setFrame: rect display: YES];
    }
}

- (NSString *) stringWithSavedFrame {
    return NSStringFromRect([self frame]);
}

- (NSEventModifierFlags) resizeFlags {
    NSUnimplementedMethod();
    return 0;
}

- (CGFloat) userSpaceScaleFactor {
    return 1.0;
}

// The window does not retain its first responder. The slot is a zeroing weak reference, so a responder that is
// deallocated while it is still recorded here (a view that was released without leaving the window, or that was
// made first responder without ever being in it) cannot be messaged afterwards. An empty slot is the window itself.
// The SDK declares firstResponder weak. Black-box observation on macOS 10.14.4 and 26.7.3 (x86_64): once the first
// responder has been deallocated (a view made first responder without being in the window, or a view that refused
// to resign and was removed), -firstResponder answers the window itself; it also does after -endEditingFor: nil
// while a field editor was the first responder. Test: tests/appkit-window-first-responder-dealloc.m
// -objc_storeWeakOrNil stores nil for a responder that is already deallocating (a responder that makes itself the
// first responder, or ends editing for itself, from its own -dealloc), where objc_storeWeak would abort.
- (NSResponder *) _currentFirstResponder {
    NSResponder *responder = objc_loadWeak((id *) &_firstResponder);
    return responder != nil ? responder : self;
}

- (void) _setCurrentFirstResponder: (NSResponder *) responder {
    objc_storeWeakOrNil((id *) &_firstResponder, responder == self ? nil : responder);
}

- (NSResponder *) firstResponder {
    NSResponder *responder = [self _currentFirstResponder];

    if ([responder isKindOfClass: [NSDrawer class]])
        return [responder nextResponder];
    else
        return responder;
}

- (NSButton *) standardWindowButton: (NSWindowButton) value {
    if (value > NSWindowZoomButton)
        return nil;
    if (NS_EXTRA(NSWindow, self)->_standardWindowButtons[value] == nil) {
        NSButton *button = [[[self class] standardWindowButton: value
                                                 forStyleMask: NS_EXTRA(NSWindow, self)->_styleMask] retain];
        // A window's own buttons act on it (on Mac OS X 10.14.4 and macOS 26.7.3
        // their target is the window).
        [button setTarget: self];
        [button setAction: value == NSWindowCloseButton         ? @selector(performClose:)
                          : value == NSWindowMiniaturizeButton ? @selector(miniaturize:)
                                                               : @selector(zoom:)];
        NS_EXTRA(NSWindow, self)->_standardWindowButtons[value] = button;
    }
    return NS_EXTRA(NSWindow, self)->_standardWindowButtons[value];
}

- (NSButtonCell *) defaultButtonCell {
    return _defaultButtonCell;
}

- (NSWindow *) attachedSheet {
    return [NS_EXTRA(NSWindow, self)->_sheetContext sheet];
}

- (NSWindow *) sheetParent {
    // The sheet is recorded on the window it is attached to.
    for (NSWindow *window in [NSApp windows]) {
        if (window != self && [window attachedSheet] == self)
            return window;
    }
    return nil;
}

- (NSWindowController *) windowController {
    return objc_loadWeak((id *) &NS_EXTRA(NSWindow, self)->_windowController);
}

- (NSArray *) drawers {
    return NS_EXTRA(NSWindow, self)->_drawers;
}

- (NSInteger) windowNumber {
    // A deferred window has no window device, and so no number, until it is
    // first ordered in; asking for the number must not create the device.
    if (NS_EXTRA(NSWindow, self)->_isDeferred && _platformWindow == nil)
        return -1;
    return [[self platformWindow] windowNumber];
}

- (int) gState {
    NSUnimplementedMethod();
    return 0;
}

- (NSScreen *) screen {
    NSRect mostRect = NSZeroRect;
    NSScreen *mostScreen = nil;

    for (NSScreen *screen in [NSScreen screens]) {
        NSRect intersect = NSIntersectionRect([screen frame], _frame);
        if (intersect.size.width * intersect.size.height >
            mostRect.size.width * mostRect.size.height) {
            mostRect = intersect;
            mostScreen = screen;
        }
    }

    return mostScreen;
}

// A display link that calls back only while the window is visible on a screen, at that screen's refresh rate.
- (CADisplayLink *) displayLinkWithTarget: (id) target selector: (SEL) selector {
    _NSDisplayLinkTarget *proxy = [[_NSDisplayLinkTarget alloc] initWithOwner: self target: target selector: selector];
    CADisplayLink *link = [proxy displayLink];

    [proxy release];
    return link;
}

- (NSScreen *) deepestScreen {
    NSUnimplementedMethod();
    return 0;
}

// The color space the window's content is in. Without one set (or after setting
// nil) it is that of the window's screen. The platform window is told so a backend
// can describe the content to the window system.
- (NSColorSpace *) colorSpace {
    NSColorSpace *colorSpace = NS_EXTRA(NSWindow, self)->_colorSpace;
    return colorSpace != nil ? colorSpace : [[self screen] colorSpace];
}

- (void) setColorSpace: (NSColorSpace *) newColorSpace {
    if (newColorSpace == NS_EXTRA(NSWindow, self)->_colorSpace)
        return;
    NSColorSpace *old = NS_EXTRA(NSWindow, self)->_colorSpace;
    NS_EXTRA(NSWindow, self)->_colorSpace = [newColorSpace retain];
    [old release];
    if ([_platformWindow respondsToSelector: @selector(colorSpaceChanged)])
        [_platformWindow colorSpaceChanged];
}

// There is a single space, so every window is on the active one.
- (BOOL) isOnActiveSpace {
    return YES;
}

- (NSWindowAnimationBehavior) animationBehavior {
    return NS_EXTRA(NSWindow, self)->_animationBehavior;
}

- (void) setAnimationBehavior: (NSWindowAnimationBehavior) behavior {
    NS_EXTRA(NSWindow, self)->_animationBehavior = behavior;
}

- (NSWindowSharingType) sharingType {
    NSUnimplementedMethod();
    return 0;
}

- (void) setSharingType: (NSWindowSharingType) type {
    NSUnimplementedMethod();
}

- (BOOL) isDocumentEdited {
    return NS_EXTRA(NSWindow, self)->_isDocumentEdited;
}

- (BOOL) isZoomed {
    NSRect zoomedFrame = [self zoomedFrame];
    return NSEqualRects(_frame, zoomedFrame);
}

- (BOOL) isVisible {
    return NS_EXTRA(NSWindow, self)->_isVisible;
}

// Visible while the window is ordered in, not miniaturized, and the window system does not
// report it as unseen (suspended or covered, see -[CGWindow isOccluded]).
- (NSWindowOcclusionState) occlusionState {
    if (![self isVisible] || [self isMiniaturized] || [_platformWindow isOccluded])
        return 0;
    return NSWindowOcclusionStateVisible;
}

// (Counted: a view that asks while it draws is drawn again when the answer changes, NSView.m.)
extern unsigned LBKeyWindowAsked __attribute__((visibility("hidden")));
- (BOOL) isKeyWindow {
    LBKeyWindowAsked++;
    return ([NSApp keyWindow] == self) ? YES : NO;
}

- (BOOL) isMainWindow {
    LBKeyWindowAsked++;
    return ([NSApp mainWindow] == self) ? YES : NO;
}

- (BOOL) isMiniaturized {
    return [_platformWindow isMiniaturized];
}

- (BOOL) isMovable {
    return NS_EXTRA(NSWindow, self)->_isMovable;
}

- (BOOL) inLiveResize {
    return NS_EXTRA(NSWindow, self)->_isInLiveResize;
}

// QUIRK: a window whose style mask has Resizable but not Titled has a title
// bar (+frameRectForContentRect:styleMask: adds it, and the window can become
// key) only in a program built against an SDK older than 10.7; from SDK 10.7
// on it has none and cannot become key. Not documented. Evidence: black-box
// observation (tier 2) on Mac OS X 10.14.4 and macOS 26.7.3, the same probe
// recording SDK 10.6 (22 and 28 point title bar) and SDK 10.7 to 14.0 (none),
// for Resizable and Miniaturizable|Resizable.
// Test: appkit-window-hidden-title-chrome.m ("resizable", "mini-resizable"),
// built for SDK 10.6 and for a newer SDK.
- (BOOL) _hasTitlebarForStyleMask: (NSUInteger) styleMask {
    if (styleMask & NSWindowStyleMaskTitled)
        return YES;
    return (styleMask & NSWindowStyleMaskResizable) && !NSProgramLinkedOnOrAfterSDK(NS_SDK_VERSION_MACOSX_10_7);
}

- (BOOL) canBecomeKeyWindow {
    // Sheets always accept key focus even though they have no title bar.
    if ([self isSheet])
        return YES;
    // The NSWindow implementation returns YES if the window has a title bar
    // (see the QUIRK above), or NO otherwise.
    return [self _hasTitlebarForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask];
}

- (BOOL) canBecomeMainWindow {
    if ([self isSheet])
        return NO;
    // The NSWindow implementation returns YES if the window is visible and has
    // a title bar. Otherwise it returns NO
    return [self isVisible] && [self _hasTitlebarForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask];
}

// What the window is to the window system, for the backends to map onto their hints (see
// DarlingWindowPresentation.h for the rule and its basis). Asked when the window is about to be
// shown, as the answers depend on the window's state then (a child window is attached by then, the
// window is visible, so -canBecomeMainWindow answers for a window that is on screen).
- (int) _windowPresentation {
    DarlingWindowTraits traits = {
        .leavesWindowCycle = ([self collectionBehavior] & (NSWindowCollectionBehaviorTransient |
                                                          NSWindowCollectionBehaviorStationary |
                                                          NSWindowCollectionBehaviorIgnoresCycle)) != 0,
        .hasTitlebar = [self _hasTitlebarForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask],
        .canBecomeMain = [self canBecomeMainWindow],
        .canBecomeKey = [self canBecomeKeyWindow],
        .hasParent = [self parentWindow] != nil,
        .isPanel = [self isKindOfClass: [NSPanel class]],
        .isMenu = [self isKindOfClass: [NSMenuWindow class]] || [self isKindOfClass: [NSPopUpWindow class]],
        .isTooltip = [self isKindOfClass: [NSToolTipWindow class]],
        .isModal = [self isSheet] || [NSApp modalWindow] == self,
        .ignoresMouse = [self ignoresMouseEvents],
        .level = [self level],
    };
    return DarlingWindowPresentationFor(&traits);
}

- (BOOL) canBecomeVisibleWithoutLogin {
    return NS_EXTRA(NSWindow, self)->_canBecomeVisibleWithoutLogin;
}

- (NSWindowCollectionBehavior) collectionBehavior {
    return NS_EXTRA(NSWindow, self)->_collectionBehavior;
}

- (void) setCollectionBehavior: (NSWindowCollectionBehavior) behavior {
    // Terminal sets this on every window it creates, and the previous
    // unimplemented marker made the setter raise, so ordinary window setup
    // aborted. The value is plain window state and is kept.
    NS_EXTRA(NSWindow, self)->_collectionBehavior = behavior;
    // The collection behavior decides whether the window is an application window (see
    // -_windowPresentation), which a window that is already on screen has to tell the window system.
    id<NSWindowPlatformWindowQueries> platform = [self platformWindow];
    if ([platform respondsToSelector: @selector(presentationChanged)])
        [platform presentationChanged];
}

- (NSWindowTabbingMode) tabbingMode {
    return NS_EXTRA(NSWindow, self)->_tabbingMode;
}

- (void) setTabbingMode: (NSWindowTabbingMode)tabbingMode {
    NS_EXTRA(NSWindow, self)->_tabbingMode = tabbingMode;
}

// Until one is set, windows of the same class share an identifier.
- (NSWindowTabbingIdentifier) tabbingIdentifier {
    if (NS_EXTRA(NSWindow, self)->_tabbingIdentifier == nil)
        return NSStringFromClass([self class]);
    return NS_EXTRA(NSWindow, self)->_tabbingIdentifier;
}

- (void) setTabbingIdentifier: (NSWindowTabbingIdentifier) value {
    value = [value copy];
    [NS_EXTRA(NSWindow, self)->_tabbingIdentifier release];
    NS_EXTRA(NSWindow, self)->_tabbingIdentifier = value;
}

- (NSString *) subtitle {
    return NS_EXTRA(NSWindow, self)->_subtitle != nil ? NS_EXTRA(NSWindow, self)->_subtitle : @"";
}

- (void) setSubtitle: (NSString *) value {
    value = [value copy];
    [NS_EXTRA(NSWindow, self)->_subtitle release];
    NS_EXTRA(NSWindow, self)->_subtitle = value;
}

- (NSWindowTitleVisibility) titleVisibility {
    return NS_EXTRA(NSWindow, self)->_titleVisibility;
}

- (void) setTitleVisibility: (NSWindowTitleVisibility) value {
    NS_EXTRA(NSWindow, self)->_titleVisibility = value;
    [self _titlebarVisibilityChanged];
}

// A titled window shows nothing of a title bar of its own when the title bar
// is transparent and either the content view extends under it or there is
// nothing in it to show: the title is hidden and so are the close, miniaturize
// and zoom buttons. The application then draws whatever header the window
// has, so the window system must not add a title bar around it either. A
// window with a hidden title that keeps a button, and no full-size content
// view, keeps its frame: the button would otherwise have nowhere to go.
- (BOOL) _hasInvisibleTitlebarForStyleMask: (NSUInteger) styleMask {
    if (!(styleMask & NSWindowStyleMaskTitled) ||
        !NS_EXTRA(NSWindow, self)->_titlebarAppearsTransparent)
        return NO;
    if (styleMask & NSWindowStyleMaskFullSizeContentView)
        return YES;
    if (NS_EXTRA(NSWindow, self)->_titleVisibility != NSWindowTitleHidden)
        return NO;
    for (NSWindowButton b = NSWindowCloseButton; b <= NSWindowZoomButton; b++) {
        NSButton *button = NS_EXTRA(NSWindow, self)->_standardWindowButtons[b];
        // A button that was never asked for is created visible.
        if (button == nil)
            button = [self standardWindowButton: b];
        if (button != nil && ![button isHidden])
            return NO;
    }
    return YES;
}

// Whether the platform draws a title bar depends on the transparency of the
// title bar, the title's visibility and the standard buttons.
- (void) _titlebarVisibilityChanged {
    [self _updatePlatformTitlebarKindForStyleMask: NS_EXTRA(NSWindow, self)->_styleMask];
    // LogicBridge: a titled window has Windows' title bar with its buttons in every case (see lb_updateHostChrome in Win32Display.m): the frame view does not show
    // the three of macOS as well (a red dot in the corner of Logic's colour palette).
}

- (BOOL) titlebarAppearsTransparent {
    return NS_EXTRA(NSWindow, self)->_titlebarAppearsTransparent;
}

- (void) setTitlebarAppearsTransparent: (BOOL) value {
    NS_EXTRA(NSWindow, self)->_titlebarAppearsTransparent = value;
    [self _titlebarVisibilityChanged];
}

- (NSTitlebarSeparatorStyle) titlebarSeparatorStyle {
    return NS_EXTRA(NSWindow, self)->_titlebarSeparatorStyle;
}

- (void) setTitlebarSeparatorStyle: (NSTitlebarSeparatorStyle) value {
    NS_EXTRA(NSWindow, self)->_titlebarSeparatorStyle = value;
}

- (NSWindowToolbarStyle) toolbarStyle {
    return NS_EXTRA(NSWindow, self)->_toolbarStyle;
}

- (void) setToolbarStyle: (NSWindowToolbarStyle) value {
    NS_EXTRA(NSWindow, self)->_toolbarStyle = value;
}

- (NSPoint) convertBaseToScreen: (NSPoint) point {
    NSRect frame = [self frame];

    point.x += frame.origin.x;
    point.y += frame.origin.y;

    return point;
}

- (NSPoint) convertScreenToBase: (NSPoint) point {
    NSRect frame = [self frame];

    point.x -= frame.origin.x;
    point.y -= frame.origin.y;

    return point;
}

- (NSRect) frameRectForContentRect: (NSRect) contentRect {
    // hasMainMenu is an instance method so we can't just use the class method
    //  frameRectForContentRect:styleMask:

    NSRect result = [[NSDisplay currentDisplay] outsetRect: contentRect
                            forNativeWindowBorderWithStyle: [self styleMask]];

    if ([self hasMainMenu]) {
        result.size.height += [NSMainMenuView menuHeight];
    }

    if ([_toolbar _view] != nil && ![[_toolbar _view] isHidden]) {
        result.size.height += [[_toolbar _view] frame].size.height;
    }
    result.size.height += LBAccessoryHeight(self);

    return result;
}

- (NSRect) contentRectForFrameRect: (NSRect) frameRect {
    return contentRectInFrame(self, frameRect);
}

// Borderless windows are left where they are; titled ones are kept inside
// the visible frame of the screen. A window taller than the visible frame
// keeps its top edge (and with it the title bar) on the screen.
- (NSRect) constrainFrameRect: (NSRect) rect toScreen: (NSScreen *) screen {
    if (!(NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskTitled)) {
        return rect;
    }
    // As documented: a resizable window taller than the screen is made as tall as what is free there. (Logic's Controller Assignments reached below the screen.)
    if (screen != nil && (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskResizable)) {
        NSRect visible = [screen visibleFrame];
        CGFloat height = MAX(visible.size.height, [self minSize].height);
        if (rect.size.height > height) {
            rect.origin.y = NSMaxY(visible) - height;
            rect.size.height = height;
        }
    }
    return constrainRectToScreen(rect, screen);
}

// Run when a window that was not on screen is ordered in: the frame may have
// been set to an off-screen position since the window was created, and the
// subclass-overridable -constrainFrameRect:toScreen: decides what to do.
// Windows that are already visible are not moved again.
- (void) _constrainFrameBeforeOrderingIn {
    NSScreen *screen = [self screen];
    if (screen == nil) {
        screen = [NSScreen mainScreen];
    }
    NSRect constrained = [self constrainFrameRect: _frame toScreen: screen];
    if (!NSEqualRects(constrained, _frame)) {
        [self setFrame: constrained display: NO];
    }
}

// -constrainFrameRect:toScreen:, without sending it to a subclass.
static NSRect constrainRectToScreen(NSRect rect, NSScreen *screen) {
    if (!screen) {
        return rect;
    }
    NSRect visRect = [screen visibleFrame];

    if (NSMaxX(rect) > NSMaxX(visRect)) {
        rect.origin.x = NSMaxX(visRect) - rect.size.width;
    }
    if (NSMinX(rect) < NSMinX(visRect)) {
        rect.origin.x = NSMinX(visRect);
    }
    if (NSMinY(rect) < NSMinY(visRect)) {
        rect.origin.y = NSMinY(visRect);
    }
    // Last, so that the top edge wins for a window taller than the screen.
    if (NSMaxY(rect) > NSMaxY(visRect)) {
        rect.origin.y = NSMaxY(visRect) - rect.size.height;
    }
    return rect;
}

- (NSWindow *) parentWindow {
    return NS_EXTRA(NSWindow, self)->_parentWindow;
}

- (NSArray *) childWindows {
    return NS_EXTRA(NSWindow, self)->_childWindows;
}

// A child window is attached once (adding it again only orders it), is
// ordered next to this window if this window is on screen, and does not
// become key (black-box observation on Mac OS X 10.14.4 and macOS 26.7.3).
// A child added to a hidden parent stays hidden when the parent is shown on
// 10.14.4 (it appears on 26.7.3); we follow 10.14.4. Added to another parent,
// it leaves the previous one as on 26.7.3 (10.14.4 keeps listing it there
// too, although its parentWindow is the new one).
- (void) addChildWindow: (NSWindow *) child
                ordered: (NSWindowOrderingMode) ordered
{
    if (child == nil || child == self)
        return;
    NSWindow *previous = [child parentWindow];
    if (previous != nil && previous != self)
        [previous _detachChildWindow: child];

    if (NS_EXTRA(NSWindow, self)->_childWindows == nil) {
        NS_EXTRA(NSWindow, self)->_childWindows = [NSMutableArray new];
    }

    if ([NS_EXTRA(NSWindow, self)->_childWindows indexOfObjectIdenticalTo: child] == NSNotFound)
        [NS_EXTRA(NSWindow, self)->_childWindows addObject: child];
    [child setParentWindow: self];
    if ([self isVisible])
        [child orderWindow: ordered == NSWindowBelow ? NSWindowBelow : NSWindowAbove
                relativeTo: [self windowNumber]];
}

- (void) _detachChildWindow: (NSWindow *) child {
    if ([child parentWindow] == self)
        [child setParentWindow: nil];
    [NS_EXTRA(NSWindow, self)->_childWindows removeObjectIdenticalTo: child];
}

// Attached child windows keep their place relative to this window: they move
// by as much as this window's origin moved, also when it was resized (as on
// Mac OS X 10.14.4 and macOS 26.7.3).
- (void) _moveChildWindowsBy: (NSSize) delta {
    if (delta.width == 0 && delta.height == 0)
        return;
    for (NSWindow *child in [[NS_EXTRA(NSWindow, self)->_childWindows copy] autorelease]) {
        NSPoint origin = [child frame].origin;
        [child setFrameOrigin: NSMakePoint(origin.x + delta.width, origin.y + delta.height)];
    }
}

- (void) removeChildWindow: (NSWindow *) child {
    [child orderOut: nil];
    [child setParentWindow: nil];
    [NS_EXTRA(NSWindow, self)->_childWindows removeObjectIdenticalTo: child];
}

- (void) _parentWindowDidClose: (NSWindow *) parent {
    [self orderOut: nil];
}

- (void) _parentWindowDidActivate: (NSWindow *) parent {
    [self orderWindow: NSWindowAbove relativeTo: [NS_EXTRA(NSWindow, self)->_parentWindow windowNumber]];
}

- (void) _parentWindowDidDeactivate: (NSWindow *) parent {
    [self orderWindow: NSWindowAbove relativeTo: [NS_EXTRA(NSWindow, self)->_parentWindow windowNumber]];
}

- (void) _parentWindowDidMiniaturize: (NSWindow *) parent {
    [self orderOut: nil];
}


- (void) _parentWindowDidExitMove: (NSWindow *) parent {
    [self orderWindow: NSWindowAbove relativeTo: [NS_EXTRA(NSWindow, self)->_parentWindow windowNumber]];
}

- (BOOL) acceptsFirstResponder {
    return YES;
}

- (BOOL) makeFirstResponder: (NSResponder *) responder {
    if (getenv("LB_TRACE_RESPONDER") != NULL) {
        // LogicBridge diagnostic: who sets which first responder.
        Dl_info a = {0}, b = {0};
        void *c1 = __builtin_return_address(0);
        dladdr(c1, &a);
        fprintf(stderr, "LB_RESPONDER %s makeFirstResponder %s from %s+0x%lx\n", class_getName([self class]), class_getName([responder class]),
                (a.dli_fname && strrchr(a.dli_fname, '/') ? strrchr(a.dli_fname, '/') + 1 : (a.dli_fname ?: "?")), (unsigned long) ((char *) c1 - (char *) a.dli_fbase));
        (void) b;
    }

    NSResponder *previous = [self _currentFirstResponder];

    if (previous == responder) {
        return YES;
    }
    if ([responder isKindOfClass: [NSControl class]] &&
        previous == [(NSControl *) responder currentEditor]) {
        return YES;
    }

    // a field editor forgets its control once it resigns, so find the control first
    NSView *previousView = [NSView _focusRingViewForResponder: previous];

    if (![previous resignFirstResponder]) {
        return NO;
    }

    [self _setCurrentFirstResponder: responder];

    if ([responder becomeFirstResponder]) {
        [self textInputFirstResponderChanged];
        // the focus rings of both views are drawn by their superviews
        [previousView _focusRingStateChanged];
        [[NSView _focusRingViewForResponder: [self _currentFirstResponder]] _focusRingStateChanged];
        return YES;
    } else {
        [self _setCurrentFirstResponder: self];
        [self textInputFirstResponderChanged];
        [previousView _focusRingStateChanged];
        return NO;
    }
}

// An input method of the window system follows the first responder: it only wants to compose
// text for a text input client, next to that client's caret.
- (void) textInputFirstResponderChanged {
    NSDisplay *display = [NSDisplay currentDisplay];

    if ([display respondsToSelector: @selector(textInputCandidateRectChangedInWindow:)])
        [display textInputCandidateRectChangedInWindow: self];
}

// Private (not in the public documentation or headers). An application window class sends it to itself right after it has shown an editor,
// to hand over the key presses that were held back while the editor was being made; without the method the message raised unrecognized
// selector in the middle of the application's action. cocotron holds no key events back, so there is nothing to hand over. GUESS (not
// confirmed on a Mac): it only delivers events that were buffered, and returns when there are none.
- (void) flushBufferedKeyEvents {
}

- (void) makeKeyWindow {
    // An application that is not active does not take the input focus by making a window key.
    if ([NSApp _mayTakeInputFocus])
        [[self platformWindow] makeKey];

    if (NS_EXTRA(NSWindow, self)->_hasBeenOnScreen) {
        return;
    }
    NS_EXTRA(NSWindow, self)->_hasBeenOnScreen = YES;

    // Ref. http://www.cocoadev.com/index.pl?KeyViewLoopGuidelines
    // If there is an initial first responder there is a manual key view loop
    // and we don't calculate one
    if ([self initialFirstResponder] != nil) {
        [self makeFirstResponder: [self initialFirstResponder]];
    } else {
        // Otherwise calculate one and set the first responder. A window that
        // does not recalculate its loop automatically still gets one when it
        // has none (documented for -recalculateKeyViewLoop).
        if ([self autorecalculatesKeyViewLoop] ||
            ![self _hasEstablishedKeyViewLoop]) {
            [self recalculateKeyViewLoop];
        }
        if ([self firstResponder] == self) {
            [self makeFirstResponder: [_contentView nextValidKeyView]];
        }
    }
}

- (void) makeMainWindow {
    if ([self canBecomeMainWindow]) {
        [self becomeMainWindow];
    }
}

- (void) becomeKeyWindow {
    // The platform should always be told to become key when we want to become
    // key.
    [self makeKeyWindow];

    // If we don't return early we may resign ourselves.
    if ([self isKeyWindow]) {
        return;
    }

    // Become key window before the previous key window resigns so that the new
    // key window is valid before NSWindowDidResignKeyNotification is sent.
    NSWindow *keyWindow = [NSApp keyWindow];
    [NSApp _setKeyWindow: self];
    [keyWindow resignKeyWindow];

    NSResponder *responder = [self _currentFirstResponder];

    if (responder != self && [responder respondsToSelector: _cmd])
        [responder performSelector: _cmd];

    [self postNotificationName: NSWindowDidBecomeKeyNotification];
    // controls draw differently in a window that is not key (see NSGraphicsStyle), so redraw them
    [[self contentView] setNeedsDisplay: YES];
}

- (void) resignKeyWindow {
    NSResponder *responder = [self _currentFirstResponder];

    if (responder != self && [responder respondsToSelector: _cmd])
        [responder performSelector: _cmd];

    [self postNotificationName: NSWindowDidResignKeyNotification];
    [[self contentView] setNeedsDisplay: YES];
}

- (void) becomeMainWindow {
    if ([self isMainWindow]) {
        return;
    }

    NSWindow *mainWindow = [NSApp mainWindow];
    [[self platformWindow] makeMain];
    [NSApp _setMainWindow: self];
    [mainWindow resignMainWindow];

    [self postNotificationName: NSWindowDidBecomeMainNotification];
}

- (void) resignMainWindow {
    [self postNotificationName: NSWindowDidResignMainNotification];
}

- (NSTimeInterval) animationResizeTime: (NSRect) frame {
    return 0.20;
}

// With a view as the first responder, the next (previous) valid key view of that view takes the focus, and
// nothing changes when there is none; a text field's field editor is a view outside the loop, so while it is
// edited the call changes nothing (the editor's own handling of Tab moves on). With the window itself as the
// first responder the initial first responder is chosen when it accepts first responder status, and
// otherwise its next (previous) valid key view; without an initial first responder the first (last) valid
// key view of the loop is. Black-box observation on macOS 26.7.3 and 10.14.4 (tier 2, mac-probes p794b,
// p794d): selectNextKeyView: and selectPreviousKeyView: leave a field editor, and a custom view without
// next key view, as the first responder (also with an initial first responder set); with the window as
// first responder, Next gives the first valid key view of a loop that skips a button, Previous the last one,
// and a set initial first responder wins in both directions.
// Test: appkit-window-select-key-view-initial.m
- (void) selectNextKeyView: sender {
    NSResponder *responder = [self _currentFirstResponder];

    if ([responder isKindOfClass: [NSView class]]) {
        NSView *view = (NSView *) responder;

        if ([view nextValidKeyView] != nil)
            [self selectKeyViewFollowingView: view];
        return;
    }

    NSView *initial = [self initialFirstResponder];
    NSView *candidate = initial == nil ? [_contentView nextValidKeyView]
                                       : ([initial acceptsFirstResponder] ? initial : [initial nextValidKeyView]);

    if (candidate != nil)
        [self _makeFirstResponder: candidate selecting: NSSelectingNext];
}

- (void) selectPreviousKeyView: sender {
    NSResponder *responder = [self _currentFirstResponder];

    if ([responder isKindOfClass: [NSView class]]) {
        NSView *view = (NSView *) responder;

        if ([view previousValidKeyView] != nil)
            [self selectKeyViewPrecedingView: view];
        return;
    }

    NSView *initial = [self initialFirstResponder];
    NSView *candidate = initial == nil ? [_contentView previousValidKeyView]
                                       : ([initial acceptsFirstResponder] ? initial : [initial previousValidKeyView]);

    if (candidate != nil)
        [self _makeFirstResponder: candidate selecting: NSSelectingPrevious];
}

// While the new key view is made first responder, -keyViewSelectionDirection
// tells it which way the selection is moving (a view that tracks an inner
// selection can start from its first or last item).
// QUIRK: the direction is NSDirectSelection again once the method returns.
// Not documented. Evidence: black-box observation (tier 2) on macOS 26.7.3
// and 10.14.4.
// Test: tests/appkit-window-key-view-selection-direction.m
- (void) _makeFirstResponder: (NSResponder *) responder
                 selecting: (NSSelectionDirection) direction {
    NSSelectionDirection saved = NS_EXTRA(NSWindow, self)->_keyViewSelectionDirection;

    NS_EXTRA(NSWindow, self)->_keyViewSelectionDirection = direction;
    [self makeFirstResponder: responder];
    NS_EXTRA(NSWindow, self)->_keyViewSelectionDirection = saved;
}

- (void) selectKeyViewFollowingView: (NSView *) view {
    [self _makeFirstResponder: [view nextValidKeyView] selecting: NSSelectingNext];
}

- (void) selectKeyViewPrecedingView: (NSView *) view {
    [self _makeFirstResponder: [view previousValidKeyView] selecting: NSSelectingPrevious];
}

// YES when some view of the window can hand the key focus on to another one,
// that is when somebody has set up a key view loop. A manual chain whose next
// views are all hidden or refuse first responder status counts as no loop. The
// check runs once, when the window first becomes key, so views added later
// get no links from it.
- (BOOL) _hasEstablishedKeyViewLoop {
    NSMutableArray *pending = [NSMutableArray array];

    if (_contentView != nil)
        [pending addObject: _contentView];
    while ([pending count] > 0) {
        NSView *view = [pending lastObject];

        [pending removeLastObject];
        if ([view canBecomeKeyView] && [view nextValidKeyView] != nil)
            return YES;
        [pending addObjectsFromArray: [view subviews]];
    }
    return NO;
}

- (void) recalculateKeyViewLoopIfNeeded {
    // _needsKeyViewLoop = NO;
    NSArray<_NSKeyViewPosition *> *sorted =
            [_NSKeyViewPosition sortedKeyViewPositionsWithView: _contentView];
    NSUInteger count = [sorted count];

    for (NSUInteger i = 0; i < count; i++) {
        _NSKeyViewPosition *position = [sorted objectAtIndex: i];
        if (i + 1 < count) {
            [[position view] setNextKeyView: [[sorted objectAtIndex: i + 1] view]];
        } else {
            [[position view] setNextKeyView: [[sorted objectAtIndex: 0] view]];
        }
    }
}

- (void) recalculateKeyViewLoop {
    // A scheduled recalculation is this one: it is done once.
    if (NS_EXTRA(NSWindow, self)->_keyViewLoopPending)
        [self _flushKeyViewLoop];
    else
        [self recalculateKeyViewLoopIfNeeded];
}

// A view that joins the window asks for a new loop; every view of a subtree that joins asks, and a table adds the cell views of
// every scroll step this way, so the loop is built once, when the run loop is next idle or a view of the loop is asked for its
// neighbour (-[NSView nextKeyView]).
- (void) _scheduleKeyViewLoopRecalculation {
    if (NS_EXTRA(NSWindow, self)->_keyViewLoopPending)
        return;
    NS_EXTRA(NSWindow, self)->_keyViewLoopPending = YES;
    [self performSelector: @selector(_flushKeyViewLoop) withObject: nil afterDelay: 0 inModes: [NSArray arrayWithObject: NSRunLoopCommonModes]];
}

// QUIRK: private, not in any public header or documentation. A SwiftUI hosting view sends it to its window when it joins
// the window's view hierarchy (seen at run time in a guest, with a flag argument that was YES). A window that does not
// answer it makes that program abort. Black-box observation on macOS 26.7.3 (tier 2): a window answers it, and with
// either flag a key view loop that was set by hand stays as it is, on a window that recalculates its loop automatically
// or not, shown or not, also half a second of run loop time later; the call has no visible effect. So the message is
// accepted and nothing is done: rebuilding the loop on YES (the reading the name suggests) is not what macOS does.
// Test: tests/appkit-window-set-key-view-loop-needs-recalc.m
- (void) _setKeyViewLoopNeedsRecalc: (BOOL) needsRecalc {
}

- (void) _flushKeyViewLoop {
    if (!NS_EXTRA(NSWindow, self)->_keyViewLoopPending)
        return;
    NS_EXTRA(NSWindow, self)->_keyViewLoopPending = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(_flushKeyViewLoop) object: nil];
    [self recalculateKeyViewLoopIfNeeded];
}

- (NSSelectionDirection) keyViewSelectionDirection {
    return NS_EXTRA(NSWindow, self)->_keyViewSelectionDirection;
}

- (void) disableKeyEquivalentForDefaultButtonCell {
    NS_EXTRA(NSWindow, self)->_defaultButtonCellKeyEquivalentDisabled = YES;
}

- (void) enableKeyEquivalentForDefaultButtonCell {
    NS_EXTRA(NSWindow, self)->_defaultButtonCellKeyEquivalentDisabled = NO;
}

- (NSText *) fieldEditor: (BOOL) create forObject: (id) object {
    NSTextView *newFieldEditor = nil;
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(windowWillReturnFieldEditor:
                                                                    toObject:)])
        newFieldEditor = [delegate windowWillReturnFieldEditor: self
                                                       toObject: object];

    if (create && newFieldEditor == nil && _sharedFieldEditor == nil) {
        newFieldEditor = _sharedFieldEditor = [[NSTextView alloc] init];
        // The container of a field editor follows neither the width nor the height of the view (macOS 26.7.3
        // and 10.14.4, black-box, tier 2, mac-probes p783); the view sizes it to itself.
        [[_sharedFieldEditor textContainer] setWidthTracksTextView: NO];
        // Cells draw their titles without padding; keep editing aligned.
        [[_sharedFieldEditor textContainer] setLineFragmentPadding: 0];
    }

    if (newFieldEditor)
        NS_EXTRA(NSWindow, self)->_currentFieldEditor = newFieldEditor;
    else
        NS_EXTRA(NSWindow, self)->_currentFieldEditor = _sharedFieldEditor;

    if (NS_EXTRA(NSWindow, self)->_currentFieldEditor) {
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor setHorizontallyResizable: NO];
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor setVerticallyResizable: NO];
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor setFieldEditor: YES];
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor
                setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    }

    return NS_EXTRA(NSWindow, self)->_currentFieldEditor;
}

- (void) endEditingFor: (id) object {
    if (NS_EXTRA(NSWindow, self)->_currentFieldEditor) {
        if ((NSResponder *) NS_EXTRA(NSWindow, self)->_currentFieldEditor == [self _currentFirstResponder]) {
            [self _setCurrentFirstResponder: object];
            [NS_EXTRA(NSWindow, self)->_currentFieldEditor resignFirstResponder];
        }
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor setDelegate: nil];
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor removeFromSuperview];
        [NS_EXTRA(NSWindow, self)->_currentFieldEditor setString: @""];
        NS_EXTRA(NSWindow, self)->_currentFieldEditor = nil;
    }
}

- (void) disableScreenUpdatesUntilFlush {
    NSUnimplementedMethod();
}

- (void) useOptimizedDrawing: (BOOL) flag {
    // Do nothing.
}

- (BOOL) viewsNeedDisplay {
    return NS_EXTRA(NSWindow, self)->_viewsNeedDisplay;
}

// The whole pass of the event loop (-[NSApplication nextEventMatchingMask:...]), for a program that only runs the run loop: what the
// views draw in it is shown at its end, together with the layer trees. (A class method: the run loop keeps its target, and a window may
// be on its way out when one of its views asks for this.)
+ (void) _lbDisplayAndShowAll {
    static signed char (*made)(void);
    static BOOL looked;
    if (!looked) {
        looked = YES;
        made = (signed char (*)(void)) dlsym(RTLD_DEFAULT, "LBDragPassMade");
    }
    if (made != NULL && made())
        return;
    [NSApp performSelector: @selector(_displayAllWindowsIfNeeded)];
    [self _lbShowTrees];
}

+ (void) _lbShowTrees {
    static void (*show)(void);
    static BOOL looked;
    Class layers = NSClassFromString(@"CALayerContext");

    if (!looked) {
        looked = YES;
        show = (void (*)(void)) dlsym(RTLD_DEFAULT, "LBGpuFlushPendingWindows");
    }
    if (show == NULL)
        return;
    if ([layers respondsToSelector: @selector(_lbRenderAllPending)])
        [layers performSelector: @selector(_lbRenderAllPending)];
    show();
}

- (void) setViewsNeedDisplay: (BOOL) viewsNeedDisplay {
    if (viewsNeedDisplay == NS_EXTRA(NSWindow, self)->_viewsNeedDisplay) {
        // the desired state is already the active one; do nothing
        return;
    } else if (!viewsNeedDisplay && NS_EXTRA(NSWindow, self)->_viewsNeedDisplay) {
        // if we're told we don't need to display, set that
        // Apple's AppKit leaves the redraw queued, so lets do the same and not cancel the performer
        NS_EXTRA(NSWindow, self)->_viewsNeedDisplay = viewsNeedDisplay;
        return;
    }
    // otherwise, `viewsNeedDisplay && !_viewsNeedDisplay`, so let's set up a performer to re-draw us

    // NSApplication does a _displayAllWindowsIfNeeded before every event, but
    // there are some things which won't generate an event such as
    // performOnMainThread, so we do the callout here too. There is probably a
    // better way to do this.

    // Be sure we don't accumulate unneeded perform operations.
    NSRunLoop *runLoop = [NSRunLoop currentRunLoop];
    [runLoop cancelPerformSelector: @selector(_lbDisplayAndShowAll)
                            target: [NSWindow class]
                          argument: nil];
    [runLoop performSelector: @selector(_lbDisplayAndShowAll)
                      target: [NSWindow class]
                    argument: nil
                       order: 0
                       modes: [NSArray arrayWithObjects:
                           NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                           NSEventTrackingRunLoopMode, nil
                       ]];
    NS_EXTRA(NSWindow, self)->_viewsNeedDisplay = viewsNeedDisplay;
}

static char lbPendingSubwindowOrder;
- (void) disableFlushWindow {
    NS_EXTRA(NSWindow, self)->_flushDisabled++;
    [_platformWindow disableFlushWindow];
}

- (void) enableFlushWindow {
    NS_EXTRA(NSWindow, self)->_flushDisabled--;
    // Resolve the final view order once, before the outermost flush resumes.
    // The platform still has its flush disabled while we update the surfaces.
    if (NS_EXTRA(NSWindow, self)->_flushDisabled == 0 &&
        objc_getAssociatedObject(self, &lbPendingSubwindowOrder)) {
        objc_setAssociatedObject(self, &lbPendingSubwindowOrder, nil, OBJC_ASSOCIATION_ASSIGN);
        [self _restackSubWindows];
    }
    [_platformWindow enableFlushWindow];
}

- (void) flushWindow {
    if (NS_EXTRA(NSWindow, self)->_flushDisabled > 0) {
        NS_EXTRA(NSWindow, self)->_flushNeeded = YES;
        return;
    }

    NS_EXTRA(NSWindow, self)->_flushNeeded = NO;
    BOOL doFlush = YES;

    if ([self isOpaque] && [_contentView isKindOfClass: [NSOpenGLView class]] &&
        [_contentView isOpaque]) {
        doFlush = NO;
    }
    if (doFlush) {
        CGWindow *platform = [self platformWindow];
        BOOL flushCompleted = NO;
        @try {
            [platform flushBuffer];
            flushCompleted = YES;
        } @finally {
            if (!flushCompleted) {
                // A failed native flush can already have consumed its damage.
                // Keep the flush pending and restore backing damage without
                // invalidating the views which have completed their drawing.
                NS_EXTRA(NSWindow, self)->_flushNeeded = YES;
                [self setViewsNeedDisplay: YES];
                [platform dirtyRect: NSRectToCGRect([_backgroundView convertRect:
                                          [_backgroundView bounds] toView: nil])];
            }
        }
    }
}

- (void) flushWindowIfNeeded {
    if (NS_EXTRA(NSWindow, self)->_flushNeeded) {
        [self flushWindow];
    }
}

- (void) displayIfNeeded {
    if (![self isVisible] || [self isMiniaturized] ||
        ![self viewsNeedDisplay]) {
        return;
    }

    {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        [self _followOwnTitle];
        // Consume this display request before invoking view and flush callbacks.
        // A callback may invalidate a view already visited by the traversal.
        // Its new request must stay pending for the next display pass.
        [self setViewsNeedDisplay: NO];
        BOOL displayCompleted = NO;
        BOOL quartzDebugging = [NSGraphicsContext quartzDebuggingIsEnabled];
        BOOL previousQuartzDebugMode = [NSGraphicsContext inQuartzDebugMode];
        @try {
            if (quartzDebugging) {
                // Show all the views getting redrawn.
                [NSGraphicsContext setQuartzDebugMode: YES];
                [self disableFlushWindow];
                @try {
                    [_backgroundView displayIfNeeded];
                } @finally {
                    [self enableFlushWindow];
                }
                [self flushWindowIfNeeded];
                [NSGraphicsContext setQuartzDebugMode: NO];
            }

            // LogicBridge diagnostic (LB_PERF=1): time of each display pass of a window, split into drawing the views
            // (including the layer tree) and handing the pixels to the host window.
            static int perf = -1;
            if (perf < 0)
                perf = getenv("LB_PERF") != NULL;
            CFAbsoluteTime t0 = perf ? CFAbsoluteTimeGetCurrent() : 0;
            [self disableFlushWindow];
            @try {
                [_backgroundView displayIfNeeded];
            } @finally {
                [self enableFlushWindow];
            }
            CFAbsoluteTime t1 = perf ? CFAbsoluteTimeGetCurrent() : 0;
            extern void LBBackingDrawn(id, NSSize); // (Win32Display.m)
            LBBackingDrawn(_platformWindow, [_backgroundView frame].size);
            extern BOOL LBNextDrawBudget(void); // (NSView.m)
            if (LBNextDrawBudget())
                [self setViewsNeedDisplay: YES];
            [self flushWindowIfNeeded];
            extern BOOL LBTreesAsked; // (NSView.m)
            if (LBTreesAsked) {
                LBTreesAsked = NO;
                [NSWindow _lbShowTrees];
            }
            if (perf) {
                CFAbsoluteTime t2 = CFAbsoluteTimeGetCurrent();
                fprintf(stderr, "LB_PERF display \"%s\" %.0fx%.0f draw=%.1fms flush=%.1fms\n", [[self title] UTF8String] ?: "",
                        [self frame].size.width, [self frame].size.height, (t1 - t0) * 1000.0, (t2 - t1) * 1000.0);
                LBPerfReport(getenv("LB_PERF_TOP") ? atoi(getenv("LB_PERF_TOP")) : (t1 - t0) > 0.1 ? 14 : 5);
            }
            displayCompleted = YES;
        } @finally {
            if (quartzDebugging)
                [NSGraphicsContext setQuartzDebugMode: previousQuartzDebugMode];
            if (!displayCompleted)
                [self setViewsNeedDisplay: YES];
            [pool drain];
        }
    }
}

- (void) updateConstraintsIfNeeded {
    [_contentView updateConstraintsForSubtreeIfNeeded];
}

/* Resizes the window to the size its content view's constraints ask for. The window resists
   resizing at NSLayoutPriorityWindowSizeStayPut, so constraints of a higher priority (including
   required ones) win, even over the minimum and maximum content sizes. The top left corner stays
   where it is. Nothing is done when no layout input changed since the last fit, nor when all that changed
   is an intrinsic size that was invalidated and is the same when read again. */
- (void) _fitContentSizeToConstraints {
    if (_contentView == nil || [self isMiniaturized])
        return;
    if (DarlingLayoutLastGeneration(_contentView, DarlingLayoutKindWindowFit) == DarlingLayoutGeneration())
        return;

    [self updateConstraintsIfNeeded];
    if (!DarlingLayoutPassNeeded(_contentView, DarlingLayoutKindWindowFit))
        return;

    uint64_t generation = DarlingLayoutGeneration();
    NSRect content = [self contentRectForFrameRect: _frame];
    NSSize size = DarlingLayoutPreferredSize(_contentView, content.size);

    // The window gets the nearest whole points: a content view that needs at least 300.5 points
    // gets 301 and one that needs 300.25 gets 300 (macOS 26.7.3), with no further fitting. A
    // fractional size would not survive the window system's whole pixels and would ask for the
    // same fit again after every resize.
    // LogicBridge: a size the constraints leave as it is stays, also when it is not of whole points: the user gives a window one of whole
    // pixels, which are 0.8 points at 125 %. Rounded, every step of dragging its edge was followed by a second resize.
    size.width = fabs(size.width - content.size.width) < 0.01 ? content.size.width : round(size.width);
    size.height = fabs(size.height - content.size.height) < 0.01 ? content.size.height : round(size.height);

    if (size.width < 0 || size.height < 0 || NSEqualSizes(size, content.size)) {
        DarlingLayoutSetLastGeneration(_contentView, DarlingLayoutKindWindowFit, generation);
        return;
    }

    content.size = size;
    NSRect frame = [self frameRectForContentRect: content];
    frame.origin.y = NSMaxY(_frame) - NSHeight(frame);
    [self setFrame: frame display: YES];
    // The window now has the size the constraints ask for, so the frame changes that follow
    // from it do not call for another fit; they are still new input for the layout pass.
    DarlingLayoutSetLastGeneration(_contentView, DarlingLayoutKindWindowFit, DarlingLayoutGeneration());
}

// A display cycle of the window: the constraints and the layout of a window on screen are brought up to date before
// it draws, so the views it draws have their frames. Ordering a window in draws it at once, and with the same cycle:
// a view whose needsLayout was set before then is laid out without another event or display request.
// Test: tests/appkit-collection-view-scroll-position-none.m (a collection view set up before the window is ordered
// front gets its content size).
- (void) _layoutAndDisplayIfNeeded {
    if ([self isVisible] && ![self isMiniaturized]) {
        [self _fitContentSizeToConstraints];
        extern BOOL LBLayoutMayWait, LBLayoutTurnTaken;
        LBLayoutTurnTaken = NO;
        static int turns = -1;
        if (turns < 0)
            turns = getenv("LB_NO_LAYOUT_TURNS") == NULL;
        extern int LBExact(void); // (NSView.m)
        LBLayoutMayWait = turns && !LBExact() && [NSThread isMainThread] && [NSView _lbResizesLive];
        @try {
            [_backgroundView layoutSubtreeIfNeeded];
        } @finally {
            LBLayoutMayWait = NO;
        }
    }
    [self displayIfNeeded];
}

- (void) layoutIfNeeded {
    [self _fitContentSizeToConstraints];
    [self updateConstraintsIfNeeded];
    [_contentView layoutSubtreeIfNeeded];
}

- (void) display {
    // FIXME: See Issue #405, display when the window is not visible causes
    // layout problems (maybe the underlying Win32 window doesn't exist and
    // we're not getting resize feedback messages?), so there is a problem. The
    // fix is to not display when we aren't visible, displayIfNeeded does this
    // already so it makes sense. The underlying problem should be fixed too
    // though.
    if (![self isVisible]) {
        // If we were asked to display and weren't visible, mark it for display
        [_backgroundView setNeedsDisplay: YES];
        return;
    }
    {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        if ([NSGraphicsContext quartzDebuggingIsEnabled]) {
            // Show all the views getting redrawn.
            [NSGraphicsContext setQuartzDebugMode: YES];
            [self disableFlushWindow];
            [_backgroundView display];
            [self enableFlushWindow];
            [self flushWindowIfNeeded];
        }

        [NSGraphicsContext setQuartzDebugMode: NO];
        [self disableFlushWindow];
        [_backgroundView display];
        [self enableFlushWindow];
        [self flushWindowIfNeeded];
        [pool drain];
    }
}

- (void) invalidateShadow {
    // Do nothing.
}

- (void) cacheImageInRect: (NSRect) rect {
    NSUnimplementedMethod();
}

- (void) restoreCachedImage {
    NSUnimplementedMethod();
}

- (void) discardCachedImage {
    NSUnimplementedMethod();
}

- (BOOL) areCursorRectsEnabled {
    return (NS_EXTRA(NSWindow, self)->_cursorRectsDisabled <= 0) ? YES : NO;
}

- (void) disableCursorRects {
    NS_EXTRA(NSWindow, self)->_cursorRectsDisabled++;
    if (NS_EXTRA(NSWindow, self)->_cursorRectsDisabled == 1)
        [self _invalidateTrackingAreas];
}

- (void) enableCursorRects {
    NS_EXTRA(NSWindow, self)->_cursorRectsDisabled--;
    if (NS_EXTRA(NSWindow, self)->_cursorRectsDisabled == 0)
        [self _invalidateTrackingAreas];
}

- (void) discardCursorRects {
    [[self _backgroundView] discardCursorRects];
    [self _invalidateTrackingAreas];
}

// Apple docs say: "sends -resetCursorRects to every NSView object in the [...]
// hierarchy", and it means that. No [[self _backgroundView] resetCursorRects]
// and trusting in recursion through the view hierarchy.
- (void) _resetCursorRectsInView: (NSView *) view {
    for (NSView *subview in [view subviews]) {
        [self _resetCursorRectsInView: subview];
    }
    [view resetCursorRects];
}

- (void) resetCursorRects {
    [self discardCursorRects];
    [self _resetCursorRectsInView: _backgroundView];
    [self _invalidateTrackingAreas];
}

// A view was placed anew: its cursor rectangles and those below it are asked for again when the pointer needs them, not at every step.
- (void) _lbCursorRectsMovedInView: (NSView *) view {
    pthread_mutex_lock(&lbCursorRectsLock);
    if (lbCursorRectsMoved == NULL)
        lbCursorRectsMoved = CFSetCreateMutable(NULL, 0, NULL);
    CFSetAddValue(lbCursorRectsMoved, view);
    pthread_mutex_unlock(&lbCursorRectsLock);
    [self _invalidateTrackingAreas];
}
- (void) _lbAskForMovedCursorRects {
    NSMutableArray *views = nil;
    pthread_mutex_lock(&lbCursorRectsLock);
    CFIndex count = lbCursorRectsMoved != NULL ? CFSetGetCount(lbCursorRectsMoved) : 0;
    if (count > 0) {
        CFMutableSetRef moved = lbCursorRectsMoved, rest = CFSetCreateMutable(NULL, 0, NULL);
        const void **all = malloc(count * sizeof(*all));
        CFSetGetValues(moved, all);
        views = [NSMutableArray array];
        for (CFIndex i = 0; i < count; i++) {
            NSView *view = (NSView *) all[i];
            NSWindow *window = [view window];
            if (window == self) {
                NSView *above = [view superview];
                while (above != nil && !CFSetContainsValue(moved, above))
                    above = [above superview];
                if (above == nil) // (else it is asked with that one)
                    [views addObject: view];
            } else if (window != nil) // (one without a window is marked again when it gets one)
                CFSetAddValue(rest, view);
        }
        free(all);
        CFRelease(moved);
        lbCursorRectsMoved = rest;
    }
    pthread_mutex_unlock(&lbCursorRectsLock);
    for (NSView *view in views)
        if ([view window] == self) {
            [view discardCursorRects];
            [self _resetCursorRectsInView: view];
        }
}

static NSWindow *lbPointerWindow; // the one the pointer moved in last (compared only)
- (void) invalidateCursorRectsForView: (NSView *) view {
    if ([NSThread isMainThread] && [NSView _lbResizesLive]) { // R556: asked when the pointer moves over the window again, not at every step of a drag
        [self _lbCursorRectsMovedInView: view];
        return;
    }
    [view discardCursorRects];
    [self _resetCursorRectsInView: view];
    [self _invalidateTrackingAreas];
    // The view under the pointer says again what shape it wants (applications ask for that with this call: Logic when the tool changes).
    if (lbPointerWindow == self && [self isVisible]) {
        NSView *hit = [_backgroundView hitTest: [self mouseLocationOutsideOfEventStream]];

        if (hit != nil && [hit isDescendantOf: view])
            [self _askForCursor: hit];
    }
}

// -cursorUpdate: also comes to a view without a tracking area for it, when the pointer gets over it. A view that does not
// implement it leaves the question to its superviews; where nobody has an answer the pointer is the arrow.
- (void) _askForCursor: (NSView *) hit {
    static IMP standard;
    static BOOL asking, answered;
    NSView *view = hit;

    if (asking || [self areCursorRectsEnabled] == NO)
        return;
    if (standard == NULL)
        standard = class_getMethodImplementation([NSView class], @selector(cursorUpdate:));
    for (NSTrackingArea *area in NS_EXTRA(NSWindow, self)->_trackingAreas)
        if (([area options] & NSTrackingCursorUpdate) != 0 && [area _mouseInside])
            return; // (the area decides)
    while (view != nil && class_getMethodImplementation(object_getClass(view), @selector(cursorUpdate:)) == standard)
        view = [view superview];
    if (view == nil) {
        if (answered)
            [[NSCursor arrowCursor] set];
        answered = NO;
        return;
    }
    asking = YES;
    answered = YES;
    @try {
        [[view retain] autorelease];
        [view cursorUpdate: [NSEvent enterExitEventWithType: NSCursorUpdate
                                                   location: [self mouseLocationOutsideOfEventStream]
                                              modifierFlags: [NSEvent modifierFlags]
                                                  timestamp: NSEventCurrentTime()
                                               windowNumber: [self windowNumber]
                                                    context: [self graphicsContext]
                                                eventNumber: 0
                                             trackingNumber: 0
                                                   userData: NULL]];
    } @finally {
        asking = NO;
    }
}

// This shall be received in case of
// - -[NSWindows areCursorRectsEnabled] changes
// - -[NSApplication isActive] changes
// - the number or TrackingAreas has changed
// - a property of one of the TrackingAreas has changed
// - a frame of this window or one the relevant views has changed.
- (void) _invalidateTrackingAreas {
    // Rebuild it on demand.
    [NS_EXTRA(NSWindow, self)->_trackingAreas release];
    NS_EXTRA(NSWindow, self)->_trackingAreas = nil;
}

// Never send this directly, except you actually need _trackingAreas.
- (void) _resetTrackingAreas {
    if (NS_EXTRA(NSWindow, self)->_trackingAreas != nil) {
        return;
    }
    [self _lbAskForMovedCursorRects];
    NSInteger count;
    BOOL toolTipsAllowed =
            [NSApp isActive] || [self allowsToolTipsWhenApplicationIsInactive];

    NSMutableArray *collectedAreas = [[NSMutableArray alloc] init];
    [[self _backgroundView] _collectTrackingAreasForWindowInto: collectedAreas];
    NS_EXTRA(NSWindow, self)->_trackingAreas = collectedAreas;

    count = [NS_EXTRA(NSWindow, self)->_trackingAreas count];
    while (--count >= 0) {
        NSTrackingArea *area = [NS_EXTRA(NSWindow, self)->_trackingAreas objectAtIndex: count];

        if ((NS_EXTRA(NSWindow, self)->_cursorRectsDisabled > 0 &&
             [area options] & NSTrackingCursorUpdate) ||
            ([area _isToolTip] && !toolTipsAllowed)) {
            [NS_EXTRA(NSWindow, self)->_trackingAreas removeObjectAtIndex: count];
        }
    }

    if (!toolTipsAllowed) {
        // We have to do this here as Area handling won't even recignize
        // ToolTips now. Dismissing also lets go of the area the tool tip window keeps.
        [[NSToolTipWindow sharedToolTipWindow] _dismiss];
    }
}

// The exit of the area that raised a tool tip ends it (platformWindowSetCursorEvent:), but an area that a view
// replaced or removed is never exited: the pointer left an area the window does not have any more, and the tool
// tip would stay on screen. This is checked when the areas are rebuilt and when a
// delayed tool tip is about to show.
- (void) _dismissLostToolTip {
    NSToolTipWindow *toolTipWindow = [NSToolTipWindow _existingSharedToolTipWindow];
    NSTrackingArea *area = [toolTipWindow _trackingArea];

    if (area == nil || [toolTipWindow _trackingWindow] != self)
        return;
    [self _resetTrackingAreas];
    if ([NS_EXTRA(NSWindow, self)->_trackingAreas indexOfObjectIdenticalTo: area] == NSNotFound)
        [toolTipWindow _dismiss];
}

// A window that leaves the screen takes its tool tip with it, shown or waiting to show: no pointer event of the
// window would end it later.
- (void) _dismissToolTipOfWindow {
    NSToolTipWindow *toolTipWindow = [NSToolTipWindow _existingSharedToolTipWindow];

    if (toolTipWindow != nil && [toolTipWindow _trackingWindow] == self)
        [toolTipWindow _dismiss];
}

- (void) close {
    // A window that is already closed is not closed again, so that
    // NSWindowWillCloseNotification is posted once per close cycle and the
    // window is not released twice.
    if (NS_EXTRA(NSWindow, self)->_isClosed)
        return;
    NS_EXTRA(NSWindow, self)->_isClosed = YES;
    NSTouchCancelAll(self);
    // As on macOS the window is still there, and visible, when it says that it is about to close: what the delegate takes
    // down (Logic: the views of a project's window, then the project) is still whole then. It leaves the screen after that.
    [[self retain] autorelease];
    [objc_getAssociatedObject(self, &lbPrimaryFailureContext) invalidate];
    objc_setAssociatedObject(self, &lbPrimaryFailureContext, nil, OBJC_ASSOCIATION_ASSIGN);
    [self postNotificationName: NSWindowWillCloseNotification];

    [self orderOut: nil];

    // Only now the controller closes the document that was open in the window alone: the window's delegate was told first.
    NSWindowController *controller = [[[self windowController] retain] autorelease];
    if ([controller window] == self)
        [(id) controller _windowWillClose: nil];

    [NS_EXTRA(NSWindow, self)->_childWindows makeObjectsPerformSelector: @selector(_parentWindowDidClose:)
                                   withObject: self];
    [NS_EXTRA(NSWindow, self)->_drawers makeObjectsPerformSelector: @selector(parentWindowDidClose:)
                              withObject: self];

    if (NS_EXTRA(NSWindow, self)->_releaseWhenClosed)
        [self autorelease];
}

- (void) center {
    NSScreen *screen = [self screen];
    if (screen == nil)
        screen = [[NSScreen screens] objectAtIndex: 0];

    NSRect screenFrame = [screen frame];

    NSRect frame = [self frame];
    frame.origin.x = floor(screenFrame.origin.x + screenFrame.size.width / 2 -
                           frame.size.width / 2);
    frame.origin.y = floor(screenFrame.origin.y + screenFrame.size.height / 2 -
                           frame.size.height / 2);

    [self setFrame: frame display: YES];
}

- (void) orderWindow: (NSWindowOrderingMode) place
          relativeTo: (NSInteger) relativeTo
{
    BOOL wasVisible = NS_EXTRA(NSWindow, self)->_isVisible;
    NSArray *appearance = nil;

    // Ordering changes screen-list membership or relative stacking. Real moves
    // are reported by setFrame:display:animate: and the platform callbacks.
    switch (place) {
    case NSWindowAbove:
        [self _willOrderOnScreen: YES];
        NS_EXTRA(NSWindow, self)->_isClosed = NO;
        if (!wasVisible && ![self isMiniaturized]) {
            [self _constrainFrameBeforeOrderingIn];
            // The standard buttons have no way to tell the window they were
            // hidden, so the frame is decided again when the window is shown.
            [self _titlebarVisibilityChanged];
        }
        [self update];
        appearance = [self _willChangeViewAppearanceForVisible: YES];
        NS_EXTRA(NSWindow, self)->_isVisible = YES;
        [[self platformWindow] placeAboveWindow: relativeTo];
        /* In some instances when a COMMAND is issued from a menu item to bring
           a window front, the window is not displayed right (black,
           incomplete). This may be the right place to do this, maybe not,
           further investigation is required.
           LogicBridge: a window that is on screen already is displayed with all others at the end of the event, as on macOS.
           (Opening Logic's mixer brings its window to the front before the strips are complete: they were all drawn twice.)
        */
        if (!wasVisible || [self isMiniaturized])
            [self _layoutAndDisplayIfNeeded];
        // This is here since it would seem that doing this any earlier will not
        // work.
        if (![self isKindOfClass: [NSPanel class]] &&
            ![self isExcludedFromWindowsMenu]) {
            [NSApp changeWindowsItem: self title: NS_EXTRA(NSWindow, self)->_title filename: NO];
        }
        break;

    case NSWindowBelow:
        [self _willOrderOnScreen: YES];
        NS_EXTRA(NSWindow, self)->_isClosed = NO;
        if (!wasVisible && ![self isMiniaturized]) {
            [self _constrainFrameBeforeOrderingIn];
            // The standard buttons have no way to tell the window they were
            // hidden, so the frame is decided again when the window is shown.
            [self _titlebarVisibilityChanged];
        }
        [self update];
        appearance = [self _willChangeViewAppearanceForVisible: YES];
        NS_EXTRA(NSWindow, self)->_isVisible = YES;
        [[self platformWindow] placeBelowWindow: relativeTo];
        /* In some instances when a COMMAND is issued from a menu item to bring
           a window front, the window is not displayed right (black,
           incomplete). This may be the right place to do this, maybe not,
           further investigation is required.
           LogicBridge: a window that is on screen already is displayed with all others at the end of the event, as on macOS.
           (Opening Logic's mixer brings its window to the front before the strips are complete: they were all drawn twice.)
        */
        if (!wasVisible || [self isMiniaturized])
            [self _layoutAndDisplayIfNeeded];
        // This is here since it would seem that doing this any earlier will not
        // work.
        if (![self isKindOfClass: [NSPanel class]] &&
            ![self isExcludedFromWindowsMenu]) {
            [NSApp changeWindowsItem: self title: NS_EXTRA(NSWindow, self)->_title filename: NO];
        }
        break;

    case NSWindowOut:
        // Note: _isClosed is deliberately NOT reset here because -[NSWindow close]
        // calls -[self orderOut: nil] with _isClosed = YES already set.
        // Resetting here would immediately defeat double-close protection.
        // A child window that is ordered out leaves its parent: it no longer
        // moves with it or comes back with it (black-box observation on
        // Mac OS X 10.14.4 and macOS 26.7.3).
        if (NS_EXTRA(NSWindow, self)->_parentWindow != nil) {
            [[self retain] autorelease];
            [NS_EXTRA(NSWindow, self)->_parentWindow _detachChildWindow: self];
        }
        [self _willOrderOnScreen: NO];
        appearance = [self _willChangeViewAppearanceForVisible: NO];
        NS_EXTRA(NSWindow, self)->_isVisible = NO;
        [self _dismissToolTipOfWindow];
        [[self platformWindow] hideWindow];
        // A window that the application closes reports through its close
        // notification instead.
        if (wasVisible && !NS_EXTRA(NSWindow, self)->_isClosed)
            [NSApp _windowWasOrderedOut: self];
        if (![self isKindOfClass: [NSPanel class]]) {
            [NSApp removeWindowsItem: self];
        }
        if ([self isKeyWindow])
            [self _passKeyToFrontmostWindow];
        // The same for the main window: the application must not go on with one that is gone.
        if ([self isMainWindow]) {
            NSWindow *next = nil;
            for (NSWindow *window in [NSApp orderedWindows])
                if (window != self && [window isVisible] && [window canBecomeMainWindow]) {
                    next = window;
                    break;
                }
            if (next != nil) {
                [next becomeMainWindow];
            } else {
                [NSApp _setMainWindow: nil];
                [self resignMainWindow];
            }
        }
        break;
    }

    [self _updateOcclusionState];
    [NSViewController _didPerformAppearanceTransitions: appearance];
}

// Like macOS, ordering out the key window makes the frontmost remaining
// window that can become key the key window; without one, none is key.
- (void) _passKeyToFrontmostWindow {
    for (NSWindow *window in [NSApp orderedWindows]) {
        if (window != self && [window isVisible] &&
            [window canBecomeKeyWindow]) {
            [window becomeKeyWindow];
            return;
        }
    }
    [NSApp _setKeyWindow: nil];
    [self resignKeyWindow];
}

- (void) orderFrontRegardless {
    // XXX: this should maybe do something extra?
    [self orderFront: nil];
}

- (NSPoint) mouseLocationOutsideOfEventStream {
    return [_platformWindow mouseLocationOutsideOfEventStream];
}

- (NSEvent *) currentEvent {
    return [NSApp currentEvent];
}

- (NSEvent *) nextEventMatchingMask: (NSUInteger) mask {
    return [self nextEventMatchingMask: mask
                             untilDate: [NSDate distantFuture]
                                inMode: NSEventTrackingRunLoopMode
                               dequeue: YES];
}

- (NSEvent *) nextEventMatchingMask: (NSUInteger) mask
                          untilDate: (NSDate *) untilDate
                             inMode: (NSRunLoopMode) mode
                            dequeue: (BOOL) dequeue
{
    // This should get migrated down into event queue.
    [[self platformWindow] captureEvents];

    NSEvent *event;
    do {
        event = [NSApp nextEventMatchingMask: mask
                                   untilDate: untilDate
                                      inMode: mode
                                     dequeue: dequeue];
    } while (event != nil && !(mask & NSEventMaskFromType([event type])));

    return event;
}

- (void) discardEventsMatchingMask: (NSUInteger) mask
                       beforeEvent: (NSEvent *) event
{
    NSUnimplementedMethod();
}

// Each mouse button remembers the view that received its mouse-down; drags and
// the mouse-up of that button go to that view whatever the other buttons do in
// between. A view that has left the window by then receives nothing more.
- (NSInteger) _otherButtonOfEvent: (NSEvent *) event {
    NSInteger button = [event buttonNumber];

    return (button < 2) ? 2 : button;
}

- (void) _setMouseDownView: (NSView *) view forButton: (NSInteger) button {
    NSNumber *key = [NSNumber numberWithInteger: button];

    if (view == nil) {
        [NS_EXTRA(NSWindow, self)->_mouseDownViews removeObjectForKey: key];
        return;
    }
    if (NS_EXTRA(NSWindow, self)->_mouseDownViews == nil) {
        NS_EXTRA(NSWindow, self)->_mouseDownViews = [[NSMutableDictionary alloc] init];
    }
    [NS_EXTRA(NSWindow, self)->_mouseDownViews setObject: view forKey: key];
}

// Makes the view the one that the rest of the press of the event's button (drags and the release) goes to. SwiftUI's
// hosting view calls it once its gesture recognizer has taken a press, so that the following events find the view.
// Only a press or a drag latches: the release of a press has already taken its view away, and a view latched by a release
// would stay latched until the next press (the signature is the one macOS 26.7.3 has, v@:@@; its event routing could not be
// observed with synthesized events there, so what a release does is Darling's choice).
- (void) _latchView: (NSView *) view forEvent: (NSEvent *) event {
    switch ([event type]) {
    case NSEventTypeLeftMouseDown:
    case NSEventTypeLeftMouseDragged:
        [self _setMouseDownView: view forButton: 0];
        break;
    case NSEventTypeRightMouseDown:
    case NSEventTypeRightMouseDragged:
        [self _setMouseDownView: view forButton: 1];
        break;
    case NSEventTypeOtherMouseDown:
    case NSEventTypeOtherMouseDragged:
        [self _setMouseDownView: view forButton: [self _otherButtonOfEvent: event]];
        break;
    default:
        break;
    }
}

- (NSView *) _mouseDownViewForButton: (NSInteger) button {
    // Keep the view alive for the caller even if the entry is removed next.
    NSView *view = [[[NS_EXTRA(NSWindow, self)->_mouseDownViews objectForKey: [NSNumber numberWithInteger: button]] retain] autorelease];

    return ([view window] == self) ? view : nil;
}

- (NSView *) _takeMouseDownViewForButton: (NSInteger) button {
    NSView *view = [self _mouseDownViewForButton: button];

    [NS_EXTRA(NSWindow, self)->_mouseDownViews removeObjectForKey: [NSNumber numberWithInteger: button]];
    return view;
}

// The recognizers of the view an event goes to and of that view's ancestors,
// innermost first. Releases and drags go to the view that received the press
// of the same button.
- (NSArray *) _gestureRecognizersForEvent: (NSEvent *) event {
    NSView *target;

    switch ([event type]) {
    case NSEventTypeLeftMouseDown:
    case NSEventTypeRightMouseDown:
    case NSEventTypeOtherMouseDown:
    case NSEventTypeMagnify:
    case NSEventTypeRotate:
        target = [_backgroundView hitTest: [event locationInWindow]];
        break;
    case NSEventTypeLeftMouseUp:
    case NSEventTypeLeftMouseDragged:
        target = [self _mouseDownViewForButton: 0];
        break;
    case NSEventTypeRightMouseUp:
    case NSEventTypeRightMouseDragged:
        target = [self _mouseDownViewForButton: 1];
        break;
    case NSEventTypeOtherMouseUp:
    case NSEventTypeOtherMouseDragged:
        target = [self _mouseDownViewForButton: [self _otherButtonOfEvent: event]];
        break;
    default:
        return nil;
    }

    NSMutableArray *recognizers = [NSMutableArray array];
    for (NSView *view = target; view != nil; view = [view superview]) {
        [recognizers addObjectsFromArray: [view gestureRecognizers]];
    }
    return recognizers;
}

// A mouse click in a window that is not key makes it key (a click does not wait for the window
// system's focus, which on its own does not always hand out the key status). A panel that becomes key
// only if needed takes it only for a click on a view that needs the panel to be key.
// A panel that leaves the keyboard in the document does not use this
// click for activation. Its target needs the complete down/drag/up sequence.
- (BOOL) _lbPanelKeepsKeyboardFocusForClickInView: (NSView *) view {
    if (![self isKindOfClass: [NSPanel class]] || [view needsPanelToBecomeKey])
        return NO;
    if ([(NSPanel *) self becomesKeyOnlyIfNeeded])
        return YES;
    // A nonactivating panel takes key focus only when the hit view needs
    // keyboard input. Other panels follow the ordinary click-to-key path.
    return (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskNonactivatingPanel) != 0;
}

// The left click that finds a window not key (the click that activates it) is
// delivered only to a view that accepts first mouse; for any other view it only
// makes the window key (if it is not already), and the matching release and
// drags find no view to go to. A window that cannot become key is not activated by the click, so its
// views always get it. Only the view under the pointer is asked.
- (BOOL) _withholdsFirstMouseEvent: (NSEvent *) event fromView: (NSView *) view {
    if (view == nil || ![self canBecomeKeyWindow])
        return NO;
    // A press from the window system carries whether the window was key when it
    // arrived (the window system's activation for the same click may be applied
    // before the press is taken from the queue); other events are judged now.
    BOOL wasKey = [self isKeyWindow];
    if ([event isKindOfClass: [NSEvent_mouse class]] && [(NSEvent_mouse *) event _hasWindowKeyStateOnArrival])
        wasKey = [(NSEvent_mouse *) event _windowWasKeyOnArrival];
    if (wasKey || [self _lbPanelKeepsKeyboardFocusForClickInView: view])
        return NO;
    return ![view acceptsFirstMouse: event];
}

- (void) _makeKeyForMouseDownInView: (NSView *) view {
    if ([self isKeyWindow] || ![self canBecomeKeyWindow])
        return;
    if ([self _lbPanelKeepsKeyboardFocusForClickInView: view])
        return;
    [self makeKeyWindow];
}

// Each view with a finger that changed hears of it once per phase, began
// first, as in AppKit. A finger always goes to the view it began in.
- (void) _sendTouchEvent: (NSEvent *) event {
    NSMutableArray *views = [NSMutableArray array];
    NSTouchPhase phases = 0;
    for (NSTouch *touch in [event allTouches]) {
        if ([touch phase] == NSTouchPhaseStationary)
            continue;
        phases |= [touch phase];
        if (![views containsObject: [touch _view]])
            [views addObject: [touch _view]];
    }
    if ((phases & NSTouchPhaseBegan) && ![self isKeyWindow])
        [self makeKeyAndOrderFront: nil];
    for (NSView *view in views) {
        NSTouchPhase viewPhases = 0;
        for (NSTouch *touch in [event allTouches])
            if ([touch _view] == view)
                viewPhases |= [touch phase];
        if (viewPhases & NSTouchPhaseBegan)
            [view touchesBeganWithEvent: event];
        if (viewPhases & NSTouchPhaseMoved)
            [view touchesMovedWithEvent: event];
        if (viewPhases & NSTouchPhaseEnded)
            [view touchesEndedWithEvent: event];
        if (viewPhases & NSTouchPhaseCancelled)
            [view touchesCancelledWithEvent: event];
    }
}

// Recognizers on the same view compete too. Either delegate can grant
// simultaneous recognition, including across child/ancestor boundaries.
static char lbPrimarySequenceFinished;
static BOOL LBAllowsBoth(NSGestureRecognizer *first, NSGestureRecognizer *second) {
    id<NSGestureRecognizerDelegate> delegate = [first delegate];
    return [delegate respondsToSelector: @selector(gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:)] &&
           [delegate gestureRecognizer: first shouldRecognizeSimultaneouslyWithGestureRecognizer: second];
}

static BOOL LBPreventsRecognition(NSGestureRecognizer *winner, NSGestureRecognizer *other) {
    return winner != other && [other isEnabled] && [other _lbParticipatesInPrimary] &&
           [other state] == NSGestureRecognizerStatePossible &&
           [winner canPreventGestureRecognizer: other] &&
           [other canBePreventedByGestureRecognizer: winner] &&
           !LBAllowsBoth(winner, other) && !LBAllowsBoth(other, winner);
}

// AppKit resets terminal state after dispatch. A recognizer that finished
// or lost this press must nevertheless stay out until the next press.
// Keep this bookkeeping local to a window and only allocate on demand.
- (void) _lbSendPrimaryEvent: (NSEvent *) event toRecognizers: (NSArray *) chain {
    BOOL pressing = [event type] == NSLeftMouseDown;
    BOOL releasing = [event type] == NSLeftMouseUp;
    if (pressing) {
        [objc_getAssociatedObject(self, &lbPrimaryFailureContext) invalidate];
        objc_setAssociatedObject(self, &lbPrimaryFailureContext, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    NSMutableArray *finished = objc_getAssociatedObject(self, &lbPrimarySequenceFinished);
    if (pressing && finished) {
        objc_setAssociatedObject(self, &lbPrimarySequenceFinished, nil, OBJC_ASSOCIATION_ASSIGN);
        finished = nil;
    }
    if (!finished && ![chain count])
        return;
    [[finished retain] autorelease];
    if (releasing && finished)
        objc_setAssociatedObject(self, &lbPrimarySequenceFinished, nil, OBJC_ASSOCIATION_ASSIGN);

    // Every member must be admitted before any winner can query the
    // simultaneous-recognition delegate of a later member.
    if (pressing) {
        for (NSGestureRecognizer *recognizer in chain)
            [recognizer _lbPreparePrimaryPress: event];
        id context = [NSGestureRecognizer _lbFailureContextForRecognizers: chain];
        if (context)
            objc_setAssociatedObject(self, &lbPrimaryFailureContext, context, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL hasFailureContext = objc_getAssociatedObject(self, &lbPrimaryFailureContext) != nil;
    for (NSGestureRecognizer *recognizer in chain) {
        if (finished && [finished indexOfObjectIdenticalTo: recognizer] != NSNotFound)
            continue;
        NSGestureRecognizerState before = [recognizer state];
        [recognizer _receiveEvent: event];
        NSGestureRecognizerState state = [recognizer state];
        // A handler can begin and report its first change in the same event.
        if (!hasFailureContext && before == NSGestureRecognizerStatePossible &&
            (state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateChanged ||
             state == NSGestureRecognizerStateEnded)) {
            // A pan may still be waiting for motion when a later recognizer
            // wins. Check both earlier and later candidates in the chain.
            for (NSGestureRecognizer *other in chain) {
                if ((finished && [finished indexOfObjectIdenticalTo: other] != NSNotFound) ||
                    !LBPreventsRecognition(recognizer, other))
                    continue;
                [other setState: NSGestureRecognizerStateFailed];
            }
        }
    }
    if (releasing) {
        id context = objc_getAssociatedObject(self, &lbPrimaryFailureContext);
        if (context && ![context hasUnresolvedRecognizers]) {
            [context invalidate];
            objc_setAssociatedObject(self, &lbPrimaryFailureContext, nil, OBJC_ASSOCIATION_ASSIGN);
        }
        return;
    }
    for (NSGestureRecognizer *recognizer in chain) {
        NSGestureRecognizerState state = [recognizer state];
        if (state != NSGestureRecognizerStateEnded && state != NSGestureRecognizerStateFailed &&
            state != NSGestureRecognizerStateCancelled)
            continue;
        if (!finished) {
            finished = [NSMutableArray array];
            objc_setAssociatedObject(self, &lbPrimarySequenceFinished, finished,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if ([finished indexOfObjectIdenticalTo: recognizer] == NSNotFound)
            [finished addObject: recognizer];
    }
}

// LogicBridge (R563): "delaysPrimaryMouseButtonEvents". A recognizer that asks for it (pans, presses and clicks do unless told otherwise)
// keeps a press from its view until it is known whose it is: when the gesture is recognized, the view never hears of the press; when it
// is not, the view gets the press and the release as soon as that is clear, for a click at the release. Without it both acted on one
// click: a mouse that slipped by a pixel opened Logic's instrument window with the press and closed it with the end of the pan. Only
// recognizers of the very view that is pressed delay here; controls inside a view with gestures act at once, as before.
// LB_NO_PRESS_DELAY=1: off. LB_TRACE_PRESS=1: one line for each such press.
static char lbHeldPress, lbReleaseAgain;
static int LBPressTrace(void) { static int on = -1; if (on < 0) on = getenv("LB_TRACE_PRESS") != NULL; return on; }
static NSArray *LBRecognizersDelayingPress(NSArray *chain, NSView *view) {
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_PRESS_DELAY") != NULL;
    NSMutableArray *waiting = nil;
    if (off || view == nil) return nil;
    for (NSGestureRecognizer *recognizer in chain) {
        if (LBPressTrace()) fprintf(stderr, "LB_PRESS? %s of %s, view %s: enabled %d delays %d state %ld takes part %d\n", object_getClassName(recognizer),
            object_getClassName([recognizer view]), object_getClassName(view), [recognizer isEnabled], [recognizer delaysPrimaryMouseButtonEvents], (long) [recognizer state], [recognizer _lbParticipatesInPrimary]);
        if ([recognizer view] != view || ![recognizer isEnabled] || ![recognizer delaysPrimaryMouseButtonEvents] ||
            [recognizer state] != NSGestureRecognizerStatePossible || ![recognizer _lbParticipatesInPrimary])
            continue;
        if (!waiting) waiting = [NSMutableArray array];
        [waiting addObject: recognizer];
    }
    return waiting;
}
// 1: one of them has recognized its gesture, 0: still open, -1: none will
static int LBPressDecision(NSArray *waiting) {
    int open = 0;
    for (NSGestureRecognizer *recognizer in waiting) {
        NSGestureRecognizerState state = [recognizer state];
        if (state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateChanged || state == NSGestureRecognizerStateEnded)
            return 1;
        if (state == NSGestureRecognizerStatePossible) open = 1;
    }
    return open ? 0 : -1;
}

// This Windows runtime implements mach_absolute_time in QPC nanoseconds,
// the same clock that timestamps the original event in CGSWin32.
extern uint64_t mach_absolute_time(void);
static BOOL pressEscapeButton(NSView *view, NSEvent *event) {
    if (view == nil || [view isHidden])
        return NO;
    if ([view respondsToSelector: @selector(keyEquivalent)] && [view isKindOfClass: [NSControl class]] &&
        [[(id) view keyEquivalent] isEqual: @"\033"] && [view performKeyEquivalent: event])
        return YES;
    for (NSView *child in [[[view subviews] copy] autorelease])
        if (pressEscapeButton(child, event))
            return YES;
    return NO;
}

- (void) sendEvent: (NSEvent *) event {
    if (([event type] == NSEventTypeKeyDown || [event type] == NSEventTypeKeyUp) && getenv("LB_TRACE_EVENTS") != NULL)
        fprintf(stderr, "LB_EVENT window %s got key%s code=%u firstResponder=%s\n", class_getName([self class]),
                [event type] == NSEventTypeKeyDown ? "Down" : "Up", (unsigned) [event keyCode], class_getName([[self firstResponder] class]));

    // Some events can cause our window to be destroyed
    // So make sure self lives at least through this current run loop...
    [[self retain] autorelease];

    // LogicBridge (R563): a click, a turn of the wheel or a key ends a tool tip, shown or waiting to show, as on macOS and Windows. It comes back
    // when the pointer enters its area again. It lay over the menu, the list or the text that the click had opened.
    switch ([event type]) {
    case NSEventTypeLeftMouseDown:
    case NSEventTypeRightMouseDown:
    case NSEventTypeOtherMouseDown:
    case NSEventTypeScrollWheel:
    case NSEventTypeKeyDown: {
        NSToolTipWindow *toolTip = [NSToolTipWindow _existingSharedToolTipWindow];
        if (toolTip != nil && [toolTip _trackingArea] != nil)
            [toolTip _dismiss];
        break;
    }
    default:
        break;
    }

    if (NS_EXTRA(NSWindow, self)->_sheetContext != nil) {
        NSView *view = [_backgroundView hitTest: [event locationInWindow]];

        // Pretend that the event goes to the toolbar's view, no matter where it
        // really is. Could cause problems if custom views wanted to do
        // something while the palette is running; however they shouldn't be
        // doing that!
        if ([[self toolbar] customizationPaletteIsRunning] &&
            (view == [[self toolbar] _view] ||
             [[[[self toolbar] _view] subviews] containsObject: view])) {
            switch ([event type]) {
            case NSLeftMouseDown:
                [[[self toolbar] _view] mouseDown: event];
                break;
            case NSLeftMouseUp:
                [[[self toolbar] _view] mouseUp: event];
                break;
            case NSLeftMouseDragged:
                [[[self toolbar] _view] mouseDragged: event];
                break;
            default:
                break;
            }
            return;
        } else if ([event type] == NSPlatformSpecific) {
            // [self _setSheetOriginAndFront];
            [_platformWindow
                    sendEvent: [(NSEvent_CoreGraphics *)
                                               event coreGraphicsEvent]];
            return;
        } else if (([event type] == NSLeftMouseDown || [event type] == NSRightMouseDown || [event type] == NSOtherMouseDown) &&
                   ![[self toolbar] customizationPaletteIsRunning] && [[self attachedSheet] isVisible]) {
            // LogicBridge: a window with a sheet takes no clicks. The sheet comes to the front instead.
            [[self attachedSheet] makeKeyAndOrderFront: nil];
            return;
        }
    }

    // LogicBridge (R563): the release of a press that its view got only now. The recognizers have had it.
    if ([event type] == NSLeftMouseUp && objc_getAssociatedObject(self, &lbReleaseAgain) == event) {
        objc_setAssociatedObject(self, &lbReleaseAgain, nil, OBJC_ASSOCIATION_ASSIGN);
        [[self _takeMouseDownViewForButton: 0] mouseUp: event];
        return;
    }
    if ([event type] == NSLeftMouseDown) {
        objc_setAssociatedObject(self, &lbReleaseAgain, nil, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(self, &lbHeldPress, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    NSArray *recognizers = [self _gestureRecognizersForEvent: event];
    BOOL pointerSequence = [event type] == NSLeftMouseDown ||
                           [event type] == NSLeftMouseDragged || [event type] == NSLeftMouseUp;
    static int lbTraceMouse = -1;
    if (pointerSequence && lbTraceMouse < 0)
        lbTraceMouse = getenv("LB_MANUAL_TRACE") != NULL;
    uint64_t lbBegan = pointerSequence && lbTraceMouse ? mach_absolute_time() : 0;
    const char *lbHit = "-";
    BOOL lbWithheld = NO;
    // Do not deliver target actions on a recognizer's event-handler stack.
    // Open the next turn only after the whole chain has finished arbitration.
    for (NSGestureRecognizer *recognizer in recognizers)
        [recognizer _lbBeginGestureEvent];
    @try {
        // A new primary press supersedes the previous route, even when its
        // first mouse event is withheld. Prior pending actions have been
        // delivered; the new recognizer may still explicitly latch its view.
        if ([event type] == NSLeftMouseDown)
            [self _setMouseDownView: nil forButton: 0];
        if (pointerSequence && ([recognizers count] || [event type] != NSLeftMouseDragged))
            [self _lbSendPrimaryEvent: event toRecognizers: recognizers];
        else
            for (NSGestureRecognizer *recognizer in recognizers)
                [recognizer _receiveEvent: event];
    } @finally {
        for (NSGestureRecognizer *recognizer in recognizers)
            [recognizer _lbEndGestureEvent];
    }

    BOOL shouldValidateToolbarItems = YES;
    // OK let's see if anyone else wants it.
    switch ([event type]) {

    case NSLeftMouseDown: {
        NSView *view = [_backgroundView hitTest: [event locationInWindow]];

        if (lbBegan && view) lbHit = object_getClassName(view);
        if ([self _withholdsFirstMouseEvent: event fromView: view]) {
            lbWithheld = YES;
            [self _makeKeyForMouseDownInView: view];
            break;
        }
        [self _makeKeyForMouseDownInView: view];
        if ([view acceptsFirstResponder]) {
            if ([view needsPanelToBecomeKey]) {
                [self makeFirstResponder: view];
            }
        }

        // Event goes to view, not first responder.
        [self _setMouseDownView: view forButton: 0];
        NSArray *waiting = LBRecognizersDelayingPress(recognizers, view);
        if (waiting) {
            if (LBPressTrace()) fprintf(stderr, "LB_PRESS held for %s by %s\n", object_getClassName(view), [[waiting description] UTF8String]);
            objc_setAssociatedObject(self, &lbHeldPress, [NSArray arrayWithObjects: event, waiting, nil], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            break;
        }
        // Tracking can consume the release and synchronously dispatch a new
        // press. Keep this active callback's view alive if that press clears
        // the route and the view has meanwhile left its superview.
        [view retain];
        @try {
            [view mouseDown: event];
        } @finally {
            [view release];
        }
        break;
    }

    case NSLeftMouseUp: {
        NSArray *held = [[objc_getAssociatedObject(self, &lbHeldPress) retain] autorelease];
        if (held) {
            objc_setAssociatedObject(self, &lbHeldPress, nil, OBJC_ASSOCIATION_ASSIGN);
            int decision = LBPressDecision([held objectAtIndex: 1]);
            NSView *pressed = [self _mouseDownViewForButton: 0];
            if (LBPressTrace()) fprintf(stderr, "LB_PRESS release: %s\n", decision > 0 ? "a gesture" : "to the view");
            if (decision > 0 || pressed == nil) {
                [self _takeMouseDownViewForButton: 0];
                break;
            }
            // The view may follow the mouse in a loop of its own until the release: that comes from the queue, as always.
            objc_setAssociatedObject(self, &lbReleaseAgain, event, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [NSApp postEvent: event atStart: YES];
            [pressed mouseDown: [held objectAtIndex: 0]];
            break;
        }
        NSView *recipient = [self _takeMouseDownViewForButton: 0];
        if (lbBegan && recipient) lbHit = object_getClassName(recipient);
        [recipient mouseUp: event];
        break;
    }

    case NSRightMouseDown: {
        NSView *view = [_backgroundView hitTest: [event locationInWindow]];

        [self _makeKeyForMouseDownInView: view];
        [self _setMouseDownView: view forButton: 1];
        if (getenv("LB_TRACE_EVENTS") != NULL) {
            // LogicBridge diagnostic: the view under a right click and the views above it.
            fprintf(stderr, "LB_EVENT rightMouseDown view");
            for (NSView *each = view; each != nil; each = [each superview])
                fprintf(stderr, " < %s", class_getName([each class]));
            IMP imp = [view methodForSelector: @selector(rightMouseDown:)];
            IMP menuImp = [view methodForSelector: @selector(menuForEvent:)];
            Dl_info info = {0}, menuInfo = {0};
            dladdr((void *) imp, &info);
            dladdr((void *) menuImp, &menuInfo);
            fprintf(stderr, "; rightMouseDown: in %s+0x%lx, menuForEvent: in %s+0x%lx\n",
                info.dli_fname ? (strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname) : "?",
                (unsigned long) ((uintptr_t) imp - (uintptr_t) info.dli_fbase),
                menuInfo.dli_fname ? (strrchr(menuInfo.dli_fname, '/') ? strrchr(menuInfo.dli_fname, '/') + 1 : menuInfo.dli_fname) : "?",
                (unsigned long) ((uintptr_t) menuImp - (uintptr_t) menuInfo.dli_fbase));
        }
        [view rightMouseDown: event];
        break;
    }

    case NSRightMouseUp:
        [[self _takeMouseDownViewForButton: 1] rightMouseUp: event];
        break;

    case NSOtherMouseDown: {
        NSView *view = [_backgroundView hitTest: [event locationInWindow]];

        [self _makeKeyForMouseDownInView: view];
        [self _setMouseDownView: view forButton: [self _otherButtonOfEvent: event]];
        [view otherMouseDown: event];
        break;
    }

    case NSOtherMouseUp:
        [[self _takeMouseDownViewForButton: [self _otherButtonOfEvent: event]]
                otherMouseUp: event];
        break;

    case NSMouseMoved: {
        NSView *hit = [_backgroundView hitTest: [event locationInWindow]];

        // LogicBridge: what the pointer entered and left, the pointer's shape and tool tips. The Win32 display tells of motion with
        // its events only.
        [[hit retain] autorelease]; // (a view that is left may take it away)
        [self _followPointer];
        if (hit == nil) {
            [self mouseMoved: event];
        } else if (![self _areaTellsOfMotion: hit]) {
            [hit mouseMoved: event];
        }
        break;
    }

    case NSLeftMouseDragged: {
        NSView *recipient = [self _mouseDownViewForButton: 0];
        NSArray *held = [[objc_getAssociatedObject(self, &lbHeldPress) retain] autorelease];
        if (held) {
            int decision = LBPressDecision([held objectAtIndex: 1]);
            if (decision >= 0) break; // (a gesture keeps the press until the release)
            if (LBPressTrace()) fprintf(stderr, "LB_PRESS dragged: to the view\n");
            objc_setAssociatedObject(self, &lbHeldPress, nil, OBJC_ASSOCIATION_ASSIGN);
            [recipient mouseDown: [held objectAtIndex: 0]];
            recipient = [self _mouseDownViewForButton: 0];
        }
        if (lbBegan && recipient) lbHit = object_getClassName(recipient);
        [recipient mouseDragged: event];
        break;
    }

    case NSRightMouseDragged:
        [[self _mouseDownViewForButton: 1] rightMouseDragged: event];
        break;

    case NSOtherMouseDragged:
        [[self _mouseDownViewForButton: [self _otherButtonOfEvent: event]]
                otherMouseDragged: event];
        break;

    case NSMouseEntered:
        [[_backgroundView hitTest: [event locationInWindow]]
                mouseEntered: event];
        break;

    case NSMouseExited:
        [[_backgroundView hitTest: [event locationInWindow]]
                mouseExited: event];
        break;

    case NSKeyDown:
        // "The key window first searches the view hierarchy for a view whose key equivalent is Escape" (NSResponder's -cancelOperation:);
        // only then the first responder gets the key. Not while a text is being composed: there Escape belongs to the input method.
        if ([[event characters] isEqual: @"\033"] && ([event modifierFlags] & (NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask | NSShiftKeyMask)) == 0 &&
            !([[self firstResponder] respondsToSelector: @selector(hasMarkedText)] && [(id) [self firstResponder] hasMarkedText]) &&
            pressEscapeButton(_backgroundView, event))
            break;
        [[self _currentFirstResponder] keyDown: event];
        break;

    case NSKeyUp:
        [[self _currentFirstResponder] keyUp: event];
        break;

    case NSFlagsChanged:
        [[self _currentFirstResponder] flagsChanged: event];
        break;

    case NSPlatformSpecific:
        [_platformWindow
                sendEvent: [(NSEvent_CoreGraphics *) event coreGraphicsEvent]];
        break;

    case NSScrollWheel:
        [[_backgroundView hitTest: [event locationInWindow]]
                scrollWheel: event];
        break;

    case NSEventTypeMagnify:
        [[_backgroundView hitTest: [event locationInWindow]]
                magnifyWithEvent: event];
        break;

    case NSEventTypeRotate:
        [[_backgroundView hitTest: [event locationInWindow]]
                rotateWithEvent: event];
        break;

    case NSEventTypeTabletPoint:
        [[_backgroundView hitTest: [event locationInWindow]] tabletPoint: event];
        break;

    case NSEventTypeTabletProximity:
        [[_backgroundView hitTest: [event locationInWindow]] tabletProximity: event];
        break;

    case NSEventTypeDirectTouch:
        [self _sendTouchEvent: event];
        break;

    case NSAppKitDefined:
        // Nothing special to do.
        break;

    default:
        shouldValidateToolbarItems = NO;
        NSUnimplementedMethod();
        break;
    }
    for (NSGestureRecognizer *recognizer in recognizers)
        [recognizer _resetIfFinished];

    if (shouldValidateToolbarItems && [self toolbar]) {
        [NSObject cancelPreviousPerformRequestsWithTarget: self
                                                 selector: @selector(_validateToolbarIfShown)
                                                   object: nil];
        [self performSelector: @selector(_validateToolbarIfShown)
                   withObject: nil
                   afterDelay: .5];
    }
    if (lbBegan) {
        uint64_t done = mach_absolute_time();
        fprintf(stderr, "LB_APP_MOUSE w=%ld type=%ld received=%.0f begin=%llu done=%llu hit=%s withheld=%d recognizers=%lu\n",
                (long)[event windowNumber], (long)[event type], [event timestamp] * 1e9,
                (unsigned long long)lbBegan, (unsigned long long)done, lbHit, (int)lbWithheld,
                (unsigned long)[recognizers count]);
    }
}

// The toolbar is validated after events only while the window is shown: an event can close the window, and its
// toolbar items' targets may be gone by the time the validation would run.
// Test: tests/appkit-toolbar-closed-window-validation.m
- (void) _validateToolbarIfShown {
    if ([self isVisible])
        [[self toolbar] _validateAutovalidatingItems];
}

- (void) postEvent: (NSEvent *) event atStart: (BOOL) atStart {
    [NSApp postEvent: event atStart: atStart];
}

- (BOOL) tryToPerform: (SEL) selector with: (id) object {
    if ([super tryToPerform: selector with: object]) {
        return YES;
    }

    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: selector]) {
        [delegate performSelector: selector withObject: object];
        return YES;
    }
    return NO;
}

- (NSPoint) cascadeTopLeftFromPoint: (NSPoint) topLeftPoint {
    BOOL reposition = NO;
    NSSize screenSize = [[self screen] frame].size;
    NSRect frame = [self frame];

    if (frame.origin.x < 0.0 ||
        screenSize.width <= frame.origin.x + frame.size.width) {
        frame.origin.x = 2.0;
        reposition = YES;
    }

    if (frame.origin.y < 0.0 ||
        screenSize.height <= frame.origin.y + frame.size.height) {
        frame.origin.y = 2.0;
        reposition = YES;
    }

    if (topLeftPoint.x != 0.0 &&
        topLeftPoint.x + frame.size.width + 20.0 < screenSize.width) {
        topLeftPoint.x += 18.0;
        frame.origin.x = topLeftPoint.x;
        reposition = YES;
    } else {
        topLeftPoint.x = frame.origin.x;
    }

    if (topLeftPoint.y != 0.0 &&
        topLeftPoint.y - frame.size.height - 23.0 >= 0.0) {
        topLeftPoint.y -= 21.0;
        frame.origin.y = topLeftPoint.y - frame.size.height;
        reposition = YES;
    } else {
        topLeftPoint.y = frame.origin.y + frame.size.height;
    }

    if (reposition) {
        [self setFrame: frame display: YES];
    }

    return topLeftPoint;
}

- (NSData *) dataWithEPSInsideRect: (NSRect) rect {
    return [_backgroundView dataWithEPSInsideRect: rect];
}

- (NSData *) dataWithPDFInsideRect: (NSRect) rect {
    return [_backgroundView dataWithPDFInsideRect: rect];
}

- (void) registerForDraggedTypes: (NSArray *) types {
    NS_EXTRA(NSWindow, self)->_draggedTypes = [types copy];
}

- (void) unregisterDraggedTypes {
    [NS_EXTRA(NSWindow, self)->_draggedTypes release];
    NS_EXTRA(NSWindow, self)->_draggedTypes = nil;
}

// What a view registered for also names the types that are kinds of it: "public.url" takes the address of a file (Quick Sampler).
extern BOOL NSPasteboardTypeConformsTo(NSPasteboardType type, NSPasteboardType conformsTo);
static BOOL LBTakesOneOf(NSArray *wanted, NSArray *offered) {
    if ([wanted count] == 0)
        return NO;
    if ([wanted firstObjectCommonWithArray: offered] != nil)
        return YES;
    for (NSString *type in offered)
        for (NSString *kind in wanted)
            if (NSPasteboardTypeConformsTo(type, kind))
                return YES;
    return NO;
}

// The view of the window that takes the drag where it is now, if any. A SwiftUI view is registered as a whole and says for the place whether
// one of its parts wants it (-_lbTakesDrag:); where none does, the views behind it are asked, as if it was not there.
static NSView *LBDragDestination(NSWindow *window, NSWindowLocalDraggingInfo *info) {
    NSArray *types = [info->_pasteboard types];
    NSView *view = [[window _backgroundView] hitTest: [window convertScreenToBase: info->_screenPoint]];
    for (; view != nil; view = [view superview]) {
        if (!LBTakesOneOf([view registeredDraggedTypes], types))
            continue;
        if (getenv("LB_TRACE_DROP") != NULL)
            fprintf(stderr, "LB_DROP asks %s\n", object_getClassName(view));
        if (![view respondsToSelector: @selector(_lbTakesDrag:)] || [(id<LBPlacedDrag>) view _lbTakesDrag: info])
            break;
    }
    static int trace = -1;
    if (trace < 0)
        trace = getenv("LB_TRACE_DROP") != NULL;
    if (trace && view == nil) {
        fprintf(stderr, "LB_DROP nobody takes %s\n", [[types description] UTF8String]);
        for (NSView *v = [[window _backgroundView] hitTest: [window convertScreenToBase: info->_screenPoint]]; v != nil; v = [v superview])
            fprintf(stderr, "LB_DROP   %s wants %s\n", object_getClassName(v), [[[v registeredDraggedTypes] description] UTF8String] ?: "-");
    } else if (trace)
        fprintf(stderr, "LB_DROP taken by %s\n", object_getClassName(view));
    return view;
}

- (NSView *) _inProcessDragDestinationAt: (NSPoint) screenPoint types: (NSArray *) types {
    NSView *view = [_backgroundView hitTest: [self convertScreenToBase: screenPoint]];
    while (view != nil && [[view registeredDraggedTypes] firstObjectCommonWithArray: types] == nil)
        view = [view superview];
    return view;
}

// The visible window under screenPoint, preferring this one.
- (NSWindow *) _inProcessDragWindowAt: (NSPoint) screenPoint
                            excluding: (NSWindow *) excluded
{
    if (NSPointInRect(screenPoint, [self frame]))
        return self;

    for (NSWindow *window in [NSApp orderedWindows]) {
        if (window != excluded && [window isVisible] &&
            NSPointInRect(screenPoint, [window frame]))
            return window;
    }
    return nil;
}

// A drag for displays without a dragging manager. It covers drags between
// this application's own windows; nothing reaches other applications. As
// with a system drag, it returns once the drag is over, and the source is
// always told how it ended.
- (void) _dragImageInProcess: (NSImage *) image
                          at: (NSPoint) imageLocation
                       event: (NSEvent *) event
                  pasteboard: (NSPasteboard *) pasteboard
                      source: (id) source
{
    NSWindowLocalDraggingInfo *info = [[NSWindowLocalDraggingInfo alloc] init];
    LBDragNumber++;
    info->_validItems = -1;
    info->_pasteboard = pasteboard;
    info->_image = image;
    info->_source = source;
    info->_sourceMask = NSDragOperationEvery;
    if ([source respondsToSelector: @selector(draggingSourceOperationMaskForLocal:)])
        info->_sourceMask = [source draggingSourceOperationMaskForLocal: YES];

    NSPoint screenPoint;
    if ([event window] != nil)
        screenPoint = [[event window] convertBaseToScreen: [event locationInWindow]];
    else
        screenPoint = [self convertBaseToScreen: [self mouseLocationOutsideOfEventStream]];

    // The image keeps its offset from the pointer.
    NSWindowDragImageWindow *imageWindow = nil;
    NSPoint imageOffset = NSZeroPoint;
    NSSize imageSize = [image size];
    NSPoint imageOrigin = [self convertBaseToScreen: imageLocation];
    if (imageSize.width >= 1 && imageSize.height >= 1) {
        imageOffset = NSMakePoint(screenPoint.x - imageOrigin.x,
                                  screenPoint.y - imageOrigin.y);
        imageWindow = [[NSWindowDragImageWindow alloc]
                initWithContentRect: NSMakeRect(imageOrigin.x, imageOrigin.y,
                                                imageSize.width, imageSize.height)
                          styleMask: NSBorderlessWindowMask
                            backing: NSBackingStoreBuffered
                              defer: NO];
        [imageWindow setReleasedWhenClosed: NO];
        [imageWindow setIgnoresMouseEvents: YES];
        [imageWindow setLevel: NSPopUpMenuWindowLevel];
        [imageWindow setHasShadow: NO];
        NSImageView *imageView = [[NSImageView alloc]
                initWithFrame: NSMakeRect(0, 0, imageSize.width, imageSize.height)];
        [imageView setImage: image];
        [imageView setImageScaling: NSImageScaleNone];
        [imageWindow setContentView: imageView];
        [imageView release];
        [imageWindow orderFront: nil];
    }

    if ([source respondsToSelector: @selector(draggedImage:beganAt:)])
        [source draggedImage: image beganAt: imageOrigin];

    id destination = nil;
    NSDragOperation operation = NSDragOperationNone;
    BOOL dropped = NO;
    BOOL moved = YES;

    for (;;) {
        if (moved) {
            NSWindow *window = [self _inProcessDragWindowAt: screenPoint
                                                  excluding: imageWindow];
            info->_screenPoint = screenPoint;
            if (info->_destinationWindow != window) {
                [info->_destinationWindow release];
                info->_destinationWindow = [window retain];
            }
            NSView *view = LBDragDestination(window, info);

            if (view != destination) {
                if ([destination respondsToSelector: @selector(draggingExited:)])
                    [destination draggingExited: info];
                [destination release];
                destination = [view retain];
                LBDragVisits(destination);
                operation = NSDragOperationNone;
                if ([destination respondsToSelector: @selector(draggingEntered:)])
                    operation = [destination draggingEntered: info];
            } else if ([destination respondsToSelector: @selector(draggingUpdated:)]) {
                operation = [destination draggingUpdated: info];
            }
            [imageWindow setFrameOrigin: NSMakePoint(screenPoint.x - imageOffset.x,
                                                     screenPoint.y - imageOffset.y)];
            if ([source respondsToSelector: @selector(draggedImage:movedTo:)])
                [source draggedImage: image movedTo: screenPoint];
            runPendingSourcesDuringDrag(0.008);
        }
        if (dropped)
            break;

        // A short timeout: a button released before the loop started never
        // arrives as an event, so the button state is checked as well.
        NSEvent *next = [NSApp
                nextEventMatchingMask: NSLeftMouseUpMask | NSLeftMouseDraggedMask |
                                       NSMouseMovedMask | NSKeyDownMask
                            untilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]
                               inMode: NSEventTrackingRunLoopMode
                              dequeue: YES];
        moved = NO;
        if (next == nil) {
            if (([NSEvent pressedMouseButtons] & 1) == 0)
                dropped = moved = YES;
            continue;
        }
        if ([next type] == NSKeyDown) {
            // Escape cancels the drag.
            if ([[next characters] isEqual: @"\033"])
                break;
            continue;
        }
        if ([next window] != nil)
            screenPoint = [[next window] convertBaseToScreen: [next locationInWindow]];
        else
            screenPoint = [next locationInWindow];
        moved = YES;
        if ([next type] == NSLeftMouseUp)
            dropped = YES;
    }

    [imageWindow orderOut: nil];
    [imageWindow release];

    BOOL performed = NO;
    if (dropped && destination != nil && operation != NSDragOperationNone) {
        performed = YES;
        if ([destination respondsToSelector: @selector(prepareForDragOperation:)])
            performed = [destination prepareForDragOperation: info];
        if (performed)
            performed = [destination respondsToSelector: @selector(performDragOperation:)] &&
                        [destination performDragOperation: info];
        if (performed && [destination respondsToSelector: @selector(concludeDragOperation:)])
            [destination concludeDragOperation: info];
    } else if ([destination respondsToSelector: @selector(draggingExited:)]) {
        [destination draggingExited: info];
    }
    if (!performed)
        operation = NSDragOperationNone;
    LBDragEnded(info);

    if ([source respondsToSelector: @selector(draggedImage:endedAt:operation:)])
        [source draggedImage: image endedAt: screenPoint operation: operation];
    [destination release];
    [info release];
}

// A drag of files that Windows has over one of this application's windows (R552; the steps come from the host's drop target, see
// Win32Display.m). phase: 1 enters, 2 over, 3 leaves, 4 dropped, 5 ended
// elsewhere. The files are put on the drag pasteboard as the Finder puts them, and the
// views hear the same as from a drag of this application, without a source. A drag that goes on from one window to the next enters without
// paths: it stays the same one (Logic opens a panel beside the pointer to drop on). Answers what a drop does at that place, or did.
+ (NSDragOperation) _lbWindowsDrag: (NSInteger) phase of: (NSArray *) paths over: (NSWindow *) window at: (NSPoint) screenPoint {
    static NSWindowLocalDraggingInfo *info;
    static id destination;
    static NSDragOperation operation;

    if (phase == 1 && [paths count] > 0) {
        if ([destination respondsToSelector: @selector(draggingExited:)]) // (the last drag ended without a word)
            [destination draggingExited: info];
        LBDragEnded(info);
        [destination release];
        destination = nil;
        operation = NSDragOperationNone;
        [info release];
        NSPasteboard *pasteboard = [NSPasteboard pasteboardWithName: NSDragPboard];
        NSMutableArray *urls = [NSMutableArray array];
        for (NSString *path in paths)
            [urls addObject: [NSURL fileURLWithPath: path]];
        [pasteboard clearContents];
        [pasteboard writeObjects: urls];
        info = [[NSWindowLocalDraggingInfo alloc] init];
        LBDragNumber++;
        info->_validItems = -1;
        info->_pasteboard = [pasteboard retain];
        info->_sourceMask = NSDragOperationEvery;
    }
    if (info == nil)
        return NSDragOperationNone;

    if (phase != 3 && phase != 5) {
        // A window behind a modal one or below its sheet takes nothing, as with clicks.
        NSWindow *modal = [NSApp modalWindow];
        if (![window isVisible] || (modal != nil && modal != window) || [window attachedSheet] != nil)
            window = nil;
        info->_screenPoint = screenPoint;
        if (info->_destinationWindow != window) {
            [info->_destinationWindow release];
            info->_destinationWindow = [window retain];
        }
        NSView *view = LBDragDestination(window, info);
        if (view != destination) {
            id old = destination;
            destination = [view retain];
            LBDragVisits(destination);
            operation = NSDragOperationNone;
            if ([old respondsToSelector: @selector(draggingExited:)])
                [old draggingExited: info];
            [old release];
            if ([destination respondsToSelector: @selector(draggingEntered:)])
                operation = [destination draggingEntered: info];
        } else if ([destination respondsToSelector: @selector(draggingUpdated:)]) {
            operation = [destination draggingUpdated: info];
        }
        if (phase != 4)
            return operation;
    } else {
        id old = destination;
        destination = nil;
        operation = NSDragOperationNone;
        if ([old respondsToSelector: @selector(draggingExited:)])
            [old draggingExited: info];
        [old release];
        if (phase == 3)
            return NSDragOperationNone;
    }

    // The drag is over. What a drop starts can take long and handle events; the next drag does not find this one then.
    NSWindowLocalDraggingInfo *last = info;
    id target = destination;
    NSDragOperation done = operation;
    info = nil;
    destination = nil;
    operation = NSDragOperationNone;
    @try {
        BOOL performed = NO;
        if (target != nil && done != NSDragOperationNone) {
            performed = ![target respondsToSelector: @selector(prepareForDragOperation:)] || [target prepareForDragOperation: last];
            performed = performed && [target respondsToSelector: @selector(performDragOperation:)] && [target performDragOperation: last];
            if (performed && [target respondsToSelector: @selector(concludeDragOperation:)])
                [target concludeDragOperation: last];
        } else if ([target respondsToSelector: @selector(draggingExited:)]) {
            [target draggingExited: last];
        }
        if (!performed)
            done = NSDragOperationNone;
        LBDragEnded(last);
    } @finally {
        [target release];
        [last->_pasteboard release];
        [last release];
    }
    return done;
}

- (void) dragImage: (NSImage *) image
                at: (NSPoint) location
            offset: (NSSize) offset
             event: (NSEvent *) event
        pasteboard: (NSPasteboard *) pasteboard
            source: (id) source
         slideBack: (BOOL) slideBack
{
    if ([NSDraggingManager draggingManager] == nil) {
        [self _dragImageInProcess: image
                               at: location
                            event: event
                       pasteboard: pasteboard
                           source: source];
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

- validRequestorForSendType: (NSString *) sendType
                 returnType: (NSString *) returnType
{
    NSUnimplementedMethod();
    return nil;
}

- (void) update {
    [[self toolbar] _validateAutovalidatingItems];
    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSWindowDidUpdateNotification
                          object: self];
}

- (void) makeKeyAndOrderFront: (id) sender {
    if ([self isMiniaturized]) {
        [_platformWindow deminiaturize];
    }

    // Order window before making it key, per docs and behavior/

    [self orderWindow: NSWindowAbove relativeTo: 0];

    if ([self canBecomeKeyWindow]) {
        [self makeKeyWindow];
    }
    if ([self canBecomeMainWindow]) {
        [self makeMainWindow];
    }
}

- (void) setIsVisible: (BOOL) visible {
    if (NS_EXTRA(NSWindow, self)->_isVisible == visible) {
        return;
    }
    [self _willOrderOnScreen: visible];
    NSArray *appearance = [self _willChangeViewAppearanceForVisible: visible];
    NS_EXTRA(NSWindow, self)->_isVisible = visible;
    if (visible) {
        // Showing a retained window starts a new close cycle, just as
        // orderFront: does. The platform may deliver callbacks during show.
        NS_EXTRA(NSWindow, self)->_isClosed = NO;
        [[self platformWindow] showWindowWithoutActivation];
    } else {
        [[self platformWindow] hideWindow];
    }
    [self _updateOcclusionState];
    [NSViewController _didPerformAppearanceTransitions: appearance];
}

- (void) orderFront: (id) sender {
    [self orderWindow: NSWindowAbove relativeTo: 0];
}

- (void) orderBack: (id) sender {
    [self orderWindow: NSWindowBelow relativeTo: 0];
}

- (void) orderOut: (id) sender {
    [self orderWindow: NSWindowOut relativeTo: 0];
}

- (void) performClose: (id) sender {
    [self _close: sender];
}

// [INFERRED] AppKit's private step behind -performClose: (and the close button): asks whether the window should
// close and closes it. Applications call it from their own -performClose: (Logic's plug-in windows do).
- (void) _close: (id) sender {
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(windowShouldClose:)]) {
        if (![delegate windowShouldClose: self]) {
            return;
        }
    } else if ([self respondsToSelector: @selector(windowShouldClose:)]) {
        if (![(id<NSWindowDelegate>) self windowShouldClose: self]) {
            return;
        }
    }

    NSWindowController *wc = [self windowController];
    NSDocument *document = [wc document];
    if (document) {
        [document shouldCloseWindowController: wc
                                     delegate: self
                          shouldCloseSelector: @selector(_document:
                                                       shouldClose:contextInfo:)
                                  contextInfo: NULL];
    } else {
        // Clicking the close button on a Window generates a performClose:, in a
        // non-modal case we just close the window. If the window is a modal
        // window, we abort the session, but do not close the window. So far it
        // looks like we should not close the window too.
        if ([NSApp modalWindow] == self) {
            [NSApp abortModal];
        } else {
            [self _closeOnBehalfOfUser];
        }
    }
}

- (void) _document: (NSDocument *) document
        shouldClose: (BOOL) shouldClose
        contextInfo: (void *) context
{
    // Callback used by performClose:
    if (shouldClose) {
        [self _closeOnBehalfOfUser];
    }
}

// Closes the window as a result of the user asking for it (the close button,
// the window manager's close request, the Close menu item), as opposed to the
// application closing it by itself. NSApplication tells the two apart when it
// decides whether closing the last window should end the application.
- (void) _closeOnBehalfOfUser {
    NS_EXTRA(NSWindow, self)->_closingByUser = YES;
    [self close];
    NS_EXTRA(NSWindow, self)->_closingByUser = NO;
}

- (BOOL) _isClosingByUser {
    return NS_EXTRA(NSWindow, self)->_closingByUser;
}

- (void) performMiniaturize: (id) sender {
    [self miniaturize: sender];
}

- (void) performZoom: (id) sender {
    [self zoom: sender];
}

- (NSRect) zoomedFrame {
    NSScreen *screen = [self screen];
    NSRect zoomedFrame = [screen visibleFrame];

    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector
                   (windowWillUseStandardFrame:defaultFrame:)]) {
        zoomedFrame = [delegate windowWillUseStandardFrame: self
                                               defaultFrame: zoomedFrame];
    } else if ([self respondsToSelector: @selector
                       (windowWillUseStandardFrame:defaultFrame:)]) {
        zoomedFrame = [(id<NSWindowDelegate>) self
                windowWillUseStandardFrame: self
                              defaultFrame: zoomedFrame];
    }
    // zoomedFrame = [self constrainFrameRect: zoomedFrame toScreen: screen];

    return zoomedFrame;
}

- (void) zoom: (id) sender {
    NSRect zoomedFrame = [self zoomedFrame];
    if (NSEqualRects(_frame, zoomedFrame)) {
        zoomedFrame = NS_EXTRA(NSWindow, self)->_savedFrame;
    }

    // Make sure we obey our minimums.
    NSSize minSize = [self minSize];
    if (NSWidth(zoomedFrame) < minSize.width) {
        zoomedFrame.size.width = minSize.width;
    }
    if (NSHeight(zoomedFrame) < minSize.height) {
        zoomedFrame.size.height = minSize.height;
    }

    BOOL shouldZoom = YES;
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(windowShouldZoom:toFrame:)]) {
        shouldZoom = [delegate windowShouldZoom: self toFrame: zoomedFrame];
    } else if ([self respondsToSelector: @selector(windowShouldZoom:
                                                            toFrame:)]) {
        shouldZoom =
                [(id<NSWindowDelegate>) self windowShouldZoom: self
                                                      toFrame: zoomedFrame];
    }

    if (shouldZoom) {
        NS_EXTRA(NSWindow, self)->_savedFrame = [self frame];
        [self setFrame: zoomedFrame display: YES];
    }
}

- (void) platformWindowShouldZoom: (CGWindow *) window {
    [self zoom: nil];
}

- (void) miniaturize: (id) sender {
    if (![self isMiniaturized]) {
        [self postNotificationName: NSWindowWillMiniaturizeNotification];
    }
    [[self platformWindow] miniaturize];
}

- (void) deminiaturize: (id) sender {
    [[self platformWindow] deminiaturize];
}

// Private setter that applications call to change the miniaturized state. On
// macOS 26 it behaves like -miniaturize: / -deminiaturize: (the state changes
// asynchronously and the Will/Did notifications are posted); setting the
// state a window already has does nothing.
- (void) setIsMiniaturized: (BOOL) miniaturized {
    if (miniaturized == [self isMiniaturized]) {
        return;
    }
    if (miniaturized) {
        [self miniaturize: nil];
    } else {
        [self deminiaturize: nil];
    }
}

- (void) print: (id) sender {
    [_backgroundView print: sender];
}

// Full screen is a transition the window system has to confirm: the style mask
// gains NSWindowStyleMaskFullScreen when the request is made and the Did
// notification follows the platform window's confirmation, once the window has
// its new size (a window system may confirm before it resizes). A window the system
// does not put into (or take out of) full screen reports the failure to the
// delegate and returns to its previous state.
enum {
    FullScreenIdle,
    FullScreenEntering,
    FullScreenExiting,
};

// How long the window system has to confirm a full screen change.
static const NSTimeInterval FullScreenConfirmationTimeout = 3.0;

// QUIRK: when a window enters or leaves native full screen, AppKit itself sends
// -update to the NSOpenGLContexts attached to views of that window, once the
// window has its new size, so their drawables follow the views (they are not
// resized by a plain window resize, which sends no -update). Not documented.
// Evidence (tier 2, black-box): macOS 10.14.4 x86_64 sends -update to such a
// context (seen by overriding -update) twice on entering and once on leaving
// full screen, and the drawable follows; macOS 26.7.3 x86_64 sends none and
// the drawable stays at its old size. Followed per the widest-(older)-version
// policy. A window resize alone gets no update on either.
// Test: tests/nsopenglcontext-fullscreen-update.m
// (test_quirk_fullscreen_transition_sends_update, mode "follow"; "resize" is
// the control).
//
// The update has to follow the size change of the window, which a window
// system reports before or after it confirms the full screen state: it is sent
// at each size change of the transition, and when the confirmation came first
// at the size change that follows it (or, when the window does not change
// size, once the confirmation has been handled).
- (void) _updateOpenGLContextsForFullScreenChange {
    [NSOpenGLContext _updateContextsAttachedToWindow: self];
}

// The Did notification of a confirmed change, held until the window has its new size
- (void) _postPendingFullScreenNotification {
    NSNotificationName name = NS_EXTRA(NSWindow, self)->_fullScreenNotificationPending;
    NS_EXTRA(NSWindow, self)->_fullScreenNotificationPending = nil;
    if (name != nil)
        [self postNotificationName: name];
}

- (void) _fullScreenChangeConfirmed: (NSNotificationName) didNotification {
    NS_EXTRA(NSWindow, self)->_fullScreenNotificationPending = didNotification;
    if (NS_EXTRA(NSWindow, self)->_fullScreenSized) {
        [self _updateOpenGLContextsForFullScreenChange];
        [self _postPendingFullScreenNotification];
        return;
    }
    NS_EXTRA(NSWindow, self)->_fullScreenUpdatePending = YES;
    [self performSelector: @selector(_fullScreenSettled)
               withObject: nil
               afterDelay: 0
                  inModes: [NSArray arrayWithObject: NSRunLoopCommonModes]];
}

- (void) _fullScreenSettled {
    if (!NS_EXTRA(NSWindow, self)->_fullScreenUpdatePending)
        return;
    NS_EXTRA(NSWindow, self)->_fullScreenUpdatePending = NO;
    [self _updateOpenGLContextsForFullScreenChange];
    [self _postPendingFullScreenNotification];
}

- (void) toggleFullScreen: (id) sender {
    if (NS_EXTRA(NSWindow, self)->_fullScreenTransition != FullScreenIdle)
        return;

    BOOL entering = !(NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullScreen);

    NS_EXTRA(NSWindow, self)->_fullScreenTransition = entering ? FullScreenEntering : FullScreenExiting;
    NS_EXTRA(NSWindow, self)->_fullScreenTransitionGeneration++;
    NS_EXTRA(NSWindow, self)->_fullScreenSized = NO;
    NS_EXTRA(NSWindow, self)->_fullScreenUpdatePending = NO;
    [self _postPendingFullScreenNotification]; // the previous change's, if its size never came
    [self postNotificationName: entering ? NSWindowWillEnterFullScreenNotification
                                         : NSWindowWillExitFullScreenNotification];

    NSWindowStyleMask mask = NS_EXTRA(NSWindow, self)->_styleMask;
    if (entering)
        mask |= NSWindowStyleMaskFullScreen;
    else
        mask &= ~NSWindowStyleMaskFullScreen;
    [self setStyleMask: mask];

    // The window system may already be in the requested state.
    if ([_platformWindow respondsToSelector: @selector(isFullScreen)] &&
        [(id<NSWindowPlatformWindowQueries>) _platformWindow isFullScreen] == entering) {
        [self platformWindow: _platformWindow didChangeFullScreen: entering];
        return;
    }

    // Without a mapped window there is nobody to confirm: fail without waiting.
    NSTimeInterval wait = [self isVisible] ? FullScreenConfirmationTimeout : 0;
    [self performSelector: @selector(_fullScreenTransitionTimedOut:)
               withObject: [NSNumber numberWithUnsignedInteger: (NS_EXTRA(NSWindow, self)->_fullScreenTransitionGeneration)]
               afterDelay: wait
                  inModes: [NSArray arrayWithObject: NSRunLoopCommonModes]];
}

- (void) _finishFullScreenTransition {
    [NSObject cancelPreviousPerformRequestsWithTarget: self
                                             selector: @selector(_fullScreenTransitionTimedOut:)
                                               object: [NSNumber numberWithUnsignedInteger: (NS_EXTRA(NSWindow, self)->_fullScreenTransitionGeneration)]];
    NS_EXTRA(NSWindow, self)->_fullScreenTransition = FullScreenIdle;
}

- (void) _fullScreenTransitionTimedOut: (NSNumber *) generation {
    if ([generation unsignedIntegerValue] != NS_EXTRA(NSWindow, self)->_fullScreenTransitionGeneration)
        return;

    NSInteger transition = NS_EXTRA(NSWindow, self)->_fullScreenTransition;
    if (transition == FullScreenIdle)
        return;
    NS_EXTRA(NSWindow, self)->_fullScreenTransition = FullScreenIdle;

    // Return to the state before the request.
    NSWindowStyleMask mask = NS_EXTRA(NSWindow, self)->_styleMask;
    if (transition == FullScreenEntering)
        mask &= ~NSWindowStyleMaskFullScreen;
    else
        mask |= NSWindowStyleMaskFullScreen;
    [self setStyleMask: mask];

    SEL failure = transition == FullScreenEntering ? @selector(windowDidFailToEnterFullScreen:)
                                                   : @selector(windowDidFailToExitFullScreen:);
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: failure])
        [delegate performSelector: failure withObject: self];
}

// The window system reports whether the window is shown fullscreen now.
- (void) platformWindow: (CGWindow *) window didChangeFullScreen: (BOOL) fullScreen {
    NSInteger transition = NS_EXTRA(NSWindow, self)->_fullScreenTransition;

    if (transition == FullScreenEntering && fullScreen) {
        [self _finishFullScreenTransition];
        [self _fullScreenChangeConfirmed: NSWindowDidEnterFullScreenNotification];
    } else if (transition == FullScreenExiting && !fullScreen) {
        [self _finishFullScreenTransition];
        [self _fullScreenChangeConfirmed: NSWindowDidExitFullScreenNotification];
    } else if (transition == FullScreenIdle && !fullScreen &&
               (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullScreen)) {
        // The window system took the window out of full screen on its own.
        [self _postPendingFullScreenNotification];
        NS_EXTRA(NSWindow, self)->_fullScreenTransition = FullScreenExiting;
        [self postNotificationName: NSWindowWillExitFullScreenNotification];
        [self setStyleMask: NS_EXTRA(NSWindow, self)->_styleMask & ~NSWindowStyleMaskFullScreen];
        NS_EXTRA(NSWindow, self)->_fullScreenTransition = FullScreenIdle;
        NS_EXTRA(NSWindow, self)->_fullScreenSized = NO;
        [self _fullScreenChangeConfirmed: NSWindowDidExitFullScreenNotification];
    } else if (transition == FullScreenIdle && fullScreen &&
               (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskTitled) &&
               !(NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullScreen)) {
        // The window system put a titled window into full screen on its own (exclude
        // borderless windows promoted by backend fullscreen policies).
        [self _postPendingFullScreenNotification];
        NS_EXTRA(NSWindow, self)->_fullScreenTransition = FullScreenEntering;
        [self postNotificationName: NSWindowWillEnterFullScreenNotification];
        [self setStyleMask: NS_EXTRA(NSWindow, self)->_styleMask | NSWindowStyleMaskFullScreen];
        NS_EXTRA(NSWindow, self)->_fullScreenTransition = FullScreenIdle;
        NS_EXTRA(NSWindow, self)->_fullScreenSized = NO;
        [self _fullScreenChangeConfirmed: NSWindowDidEnterFullScreenNotification];
        NSSize clampedSize = NS_EXTRA(NSWindow, self)->_clampedPlatformFrameSize;
        if (!NSEqualSizes(clampedSize, NSZeroSize) &&
            window != nil && [window respondsToSelector: @selector(frame)]) {
            NSRect platformFrame = [window frame];
            if (NSEqualSizes(platformFrame.size, clampedSize) &&
                !NSEqualSizes(platformFrame.size, _frame.size)) {
                [self platformWindow: window
                        frameChanged: platformFrame
                             didSize: YES];
            }
        }
    }
}

// The sender's title is the application's to set (macOS leaves it as it is)
- (void) toggleToolbarShown: (id) sender {
    [_toolbar setVisible: ![_toolbar isVisible]];
}

- (void) runToolbarCustomizationPalette: (id) sender {
    [_toolbar runCustomizationPalette: sender];
}

- (void) keyDown: (NSEvent *) event {
    if ([self performKeyEquivalent: event])
        return;
    // A window that is its own first responder passes a key it does not handle along the responder chain
    // (an application can put its own responder after the window), the window controller included: a controller
    // that implements -keyDown: gets the key (observed on macOS 26.7.3 and Mac OS X 10.14.4). One that does not
    // would only pass it on, so it is skipped, and a window whose chain ends there interprets the key itself
    // (Tab moves along the key view loop) as a window without a next responder does.
    NSResponder *next = [self nextResponder];
    if (next != nil && next == (NSResponder *) [self windowController] &&
        [next methodForSelector: @selector(keyDown:)] == [NSResponder instanceMethodForSelector: @selector(keyDown:)])
        next = [next nextResponder];
    if (next != nil)
        [next keyDown: event];
    else
        [self interpretKeyEvents: [NSArray arrayWithObject: event]];
}

- (void) doCommandBySelector: (SEL) selector {
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: selector]) {
        [delegate performSelector: selector withObject: nil];
    } else {
        [super doCommandBySelector: selector];
    }
}

// Declared on NSResponder, so a subclass handling Escape may call super. Only the window answers it, so a view in
// front of the window still passes the action up to the window, whose -doCommandBySelector: asks the delegate first.
// QUIRK: NSWindow implements -cancelOperation: (NSResponder, NSView and NSApplication do not), and the window's own
// implementation hands the action to neither its delegate nor its next responder: Escape interpreted in a view or the
// window reaches a delegate that implements the action, never the window's next responder, and a direct call or
// tryToPerform: of the action reaches neither. Black-box observation on macOS 26.7.3 and 10.14.4 (tier 2).
// Test: tests/appkit-responder-cancel-operation.m
- (void) cancelOperation: (id) sender {
}

- (void) insertTab: (id) sender {
    [self selectNextKeyView: nil];
}

- (void) insertBacktab: (id) sender {
    [self selectPreviousKeyView: nil];
}

- (void) insertNewline: (id) sender {
    if (_defaultButtonCell != nil)
        [(NSControl *) [_defaultButtonCell controlView] performClick: nil];
}

// YES while the window is hidden only because the application was
// deactivated; it is still open.
- (BOOL) _isHiddenForDeactivation {
    return NS_EXTRA(NSWindow, self)->_hiddenForDeactivate;
}

- (void) _showForActivation {
    if (NS_EXTRA(NSWindow, self)->_hiddenForDeactivate) {
        NS_EXTRA(NSWindow, self)->_hiddenForDeactivate = NO;
        [[self platformWindow] showWindowForAppActivation: _frame];
    }
}

- (void) _hideForDeactivation {
    if ([self hidesOnDeactivate] && [self isVisible] &&
        ![self isMiniaturized]) {
        NS_EXTRA(NSWindow, self)->_hiddenForDeactivate = YES;
        [[self platformWindow] hideWindowForAppDeactivation: _frame];
    }
}

- (void) _forcedHideForDeactivation {
    if ([self isVisible]) {
        NS_EXTRA(NSWindow, self)->_hiddenForDeactivate = YES;
        // _hiddenKeyWindow=[self isKeyWindow];
        [[self platformWindow] hideWindowForAppDeactivation: _frame];
    }
}

- (BOOL) performKeyEquivalent: (NSEvent *) event {
    return [_backgroundView performKeyEquivalent: event];
}

#if 0
- (void) keyDown: (NSEvent *) event {
    if (![self performKeyEquivalent: event]) {
        NSString *characters = [event charactersIgnoringModifiers];

        if ([characters isEqualToString: @" "]) {
            [[self _currentFirstResponder] tryToPerform: @selector(performClick:) with: nil];
        } else if ([characters isEqualToString: @"\t"]) {
            if ([event modifierFlags] & NSShiftKeyMask) {
                [self selectPreviousKeyView: nil];
            } else {
                [self selectNextKeyView:nil];
            }
        }
    }
}
#endif

- (void) _resizeWithOldMenuViewSize: (NSSize) oldSize {
    NSSize backSize = [_backgroundView frame].size;
    NSSize newSize = [NS_EXTRA(NSWindow, self)->_menuView frame].size;
    if ([NS_EXTRA(NSWindow, self)->_menuView isHidden]) {
        newSize.height = 0;
    }

    backSize.height += newSize.height - oldSize.height;
    [_backgroundView setAutoresizesSubviews: NO];
    [_backgroundView setFrameSize: backSize];
    [_backgroundView setAutoresizesSubviews: YES];

    NSRect frame = [self frame];
    frame.size.height += newSize.height - oldSize.height;
    // No display because setMenu: is called before awakeFromNib.
    [self setFrame: frame display: NO];
    // Do we even need this?
    [_backgroundView setNeedsDisplay: YES];
}

- (void) _hideMenuViewIfNeeded {
    if ([self hasMainMenu] && NS_EXTRA(NSWindow, self)->_menuView != nil && ![NS_EXTRA(NSWindow, self)->_menuView isHidden]) {
        [NS_EXTRA(NSWindow, self)->_menuView setHidden: YES];
        [self _resizeWithOldMenuViewSize: [NS_EXTRA(NSWindow, self)->_menuView frame].size];
    }
}

// A window in full screen has no menu strip, and the content fills the frame (the screen's frame); the strip comes
// back when the window leaves full screen. Unlike -_hideMenuViewIfNeeded this does not resize the window: the
// window system decides the frame of a full screen window.
- (void) _updateMenuViewForFullScreen {
    NSView *menuView = NS_EXTRA(NSWindow, self)->_menuView;

    if (menuView == nil)
        return;
    if (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullScreen) {
        if (![menuView isHidden]) {
            [menuView setHidden: YES];
            NS_EXTRA(NSWindow, self)->_menuViewHiddenForFullScreen = YES;
        }
    } else if (NS_EXTRA(NSWindow, self)->_menuViewHiddenForFullScreen) {
        NS_EXTRA(NSWindow, self)->_menuViewHiddenForFullScreen = NO;
        if ([self hasMainMenu])
            [menuView setHidden: NO];
        else
            NS_EXTRA(NSWindow, self)->_menuViewHiddenForInvisibleTitlebar = YES;
    }
}

// The strip is taken out of a window that has no room for it (see -hasMainMenu: no title bar of its own, or a
// style without one, or a full-size content view) and put back when it has. The frame shrinks or grows by the strip's
// height, keeping its origin, so that it stays the frame of the same content. A window in full screen is left to
// -_updateMenuViewForFullScreen.
- (void) _updateMenuViewForInvisibleTitlebar {
    NSView *menuView = NS_EXTRA(NSWindow, self)->_menuView;
    NSUInteger styleMask = NS_EXTRA(NSWindow, self)->_styleMask;

    if (menuView == nil || (styleMask & NSWindowStyleMaskFullScreen))
        return;

    if (![self hasMainMenu]) {
        if (![menuView isHidden]) {
            NSSize oldSize = [menuView frame].size;

            [menuView setHidden: YES];
            NS_EXTRA(NSWindow, self)->_menuViewHiddenForInvisibleTitlebar = YES;
            [self _resizeWithOldMenuViewSize: oldSize];
        }
    } else if (NS_EXTRA(NSWindow, self)->_menuViewHiddenForInvisibleTitlebar || [menuView isHidden]) {
        NS_EXTRA(NSWindow, self)->_menuViewHiddenForInvisibleTitlebar = NO;
        [menuView setHidden: NO];
        [self _resizeWithOldMenuViewSize: NSZeroSize];
    }
}

- (void) _showMenuViewIfNeeded {
    if ([self hasMainMenu] && NS_EXTRA(NSWindow, self)->_menuView != nil && [NS_EXTRA(NSWindow, self)->_menuView isHidden]) {
        [NS_EXTRA(NSWindow, self)->_menuView setHidden: NO];
        [self _resizeWithOldMenuViewSize: NSZeroSize];
    }
}

- (void) setMenu: (NSMenu *) menu {
    [menu retain];
    [NS_EXTRA(NSWindow, self)->_menu release];
    NS_EXTRA(NSWindow, self)->_menu = menu;

    if (NS_EXTRA(NSWindow, self)->_menuView != nil) {
        [NS_EXTRA(NSWindow, self)->_menuView setMenu: menu];
        // The strip appears with the first item and goes with the last one.
        [self _updateMenuViewForInvisibleTitlebar];
    }
}

- (NSMenu *) menu {
    return NS_EXTRA(NSWindow, self)->_menu;
}

// Whether the window system has been asked to give this window the input focus (it was made key and shown) and
// has not answered yet.
- (BOOL) _awaitsPlatformActivation {
    id<NSWindowPlatformWindowQueries> platform = [self platformWindow];

    return [platform respondsToSelector: @selector(awaitsActivation)] && [platform awaitsActivation];
}

- (BOOL) _isActive {
    return NS_EXTRA(NSWindow, self)->_isActive;
}

// QUIRK: the three appearance queries below are private AppKit selectors that SwiftUI's NSHostingView sends while it
// infers its environment. They are not in the public headers; their answers were read from macOS 26.7.3 (black-box
// observation, evidence tier 2) over these window states: key and main; key only (a panel, a window made key
// beside the main one); main only (the owner of a sheet, a window made main with makeMainWindow while another is
// key); a sheet and its owner; a child window and its parent; unrelated windows; hidden windows. A window that is
// key counts as key, a window that is main but not key counts as main, and a window is active when it is either.
// Sheets, child windows and parents get no appearance from their relatives: only the window's own main and key
// state matters. Not observed: an inactive application. Test: tests/appkit-window-active-appearance.m
- (BOOL) _hasActiveAppearanceIgnoringKeyFocus {
    return [self isMainWindow] || [self isKeyWindow];
}

- (BOOL) hasMainAppearance {
    return [self isMainWindow] && ![self isKeyWindow];
}

- (BOOL) hasKeyAppearance {
    return [self isKeyWindow];
}

// QUIRK: private selector sent by SwiftUI's NSHostingView; no header or documentation. It answered NO in every window
// state probed on macOS 26.7.3 (key, main, panel, sheet, child window, borderless, hidden; black-box observation,
// evidence tier 2). NO also keeps the documented behavior: -acceptsFirstResponder decides.
// Test: tests/appkit-window-active-appearance.m
- (BOOL) _allowsAnyValidResponder {
    return NO;
}

// QUIRK: private selector sent by SwiftUI's NSHostingView; no header or documentation. NO in every window state probed
// on macOS 26.7.3 (black-box observation, evidence tier 2); Darling has no window sharing.
// Test: tests/appkit-window-shows-sharing-titlebar-button.m
- (BOOL) showsWindowSharingTitlebarButton {
    return NO;
}

- (void) _setVisible: (BOOL) visible {
    NSArray *appearance = [self _willChangeViewAppearanceForVisible: visible];
    NS_EXTRA(NSWindow, self)->_isVisible = visible;
    [self _updateOcclusionState];
    [NSViewController _didPerformAppearanceTransitions: appearance];
}

- (BOOL) _isShownForViewAppearance {
    return NS_EXTRA(NSWindow, self)->_isVisible && ![self isMiniaturized];
}

// The view controllers of the window's views hear -viewWillAppear or
// -viewWillDisappear before the window is shown or hidden, and the matching
// -viewDid... call after, which the caller sends with
// +[NSViewController _didPerformAppearanceTransitions:].
- (NSArray *) _willChangeViewAppearanceForVisible: (BOOL) visible {
    NSArray *appearance = [NSViewController _appearanceTransitionsUnder: _backgroundView
                                                                 window: self
                                                          windowVisible: visible
                                                          rootSuperview: nil
                                                          useRootHidden: NO
                                                             rootHidden: NO];
    [NSViewController _willPerformAppearanceTransitions: appearance];
    return appearance;
}

// Ordering a hidden window in, or a visible one out, is announced before the
// window changes, with the window as the object and no user info; ordering a
// window where it already is announces nothing (observed on macOS 26.7.3 and
// Mac OS X 10.14.4, test appkit-window-will-order-notifications.m).
- (void) _willOrderOnScreen: (BOOL) visible {
    if (NS_EXTRA(NSWindow, self)->_isVisible == visible)
        return;
    [self postNotificationName: visible ? NSWindowWillOrderOnScreenNotification
                                        : NSWindowWillOrderOffScreenNotification];
}

// Called wherever something -occlusionState depends on may have changed: posts the notification
// when the state differs from the one last reported.
- (void) _updateOcclusionState {
    NSWindowOcclusionState state = [self occlusionState];
    if (state == NS_EXTRA(NSWindow, self)->_occlusionState)
        return;
    NS_EXTRA(NSWindow, self)->_occlusionState = state;
    [self postNotificationName: NSWindowDidChangeOcclusionStateNotification];
    // The application is visible while any of its windows is.
    [NSApp _updateOcclusionState];
}

- (void) platformWindowOcclusionChanged: (CGWindow *) window {
    [self _updateOcclusionState];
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
    // is treated as accepting (prepared to receive data). Return YES by default.
    return YES;
}

- (BOOL) performDragOperation: (id<NSDraggingInfo>) sender {
    return NO;
}

- (void) concludeDragOperation: (id<NSDraggingInfo>) sender {
    // do nothing
}

- (NSArray *) _draggedTypes {
    return NS_EXTRA(NSWindow, self)->_draggedTypes;
}

- (void) _setSheetOrigin {
    NSWindow *sheet = [NS_EXTRA(NSWindow, self)->_sheetContext sheet];
    NSRect sheetFrame = [sheet frame];
    NSRect frame = [self frame];

    NSPoint origin;
    origin.y = frame.origin.y + (frame.size.height - sheetFrame.size.height);
    origin.x = frame.origin.x +
               floor((frame.size.width - sheetFrame.size.width) / 2);

    if ([self toolbar] != nil) {
        if (NS_EXTRA(NSWindow, self)->_menuView != nil)
            origin.y -= [NS_EXTRA(NSWindow, self)->_menuView frame].size.height;

        origin.y -= [[[self toolbar] _view] frame].size.height;

        // Depending on the final border types used on the toolbar and the
        // sheets, the sheet placement sometimes looks better with a little
        // "adjustment"....
        origin.y++;
    }

    [sheet setFrameOrigin: origin];
}

- (void) _setSheetOriginAndFront {
    if (NS_EXTRA(NSWindow, self)->_sheetContext != nil) {
        [self _setSheetOrigin];
        // LogicBridge (R566): it stands before its window all the time, put there anew at every step of a drag it flickered.
        if (![[NS_EXTRA(NSWindow, self)->_sheetContext sheet] isVisible])
            [[NS_EXTRA(NSWindow, self)->_sheetContext sheet] orderFront: nil];
    }
}

- (void) _attachSheetContextOrderFrontAndAnimate:
        (NSSheetContext *) sheetContext
{
    NSWindow *sheet = [sheetContext sheet];

    [self postNotificationName: NSWindowWillBeginSheetNotification];

    if ([sheet styleMask] != NSDocModalWindowMask)
        [sheet setStyleMask: NSDocModalWindowMask];

    [NS_EXTRA(NSWindow, self)->_sheetContext autorelease];
    NS_EXTRA(NSWindow, self)->_sheetContext = [sheetContext retain];

    [(NSThemeFrame *) [sheet _backgroundView]
            setWindowBorderType: NSWindowSheetBorderType];

    [self _setSheetOrigin];
    NSRect sheetFrame = [sheet frame];

    NSArray *sheetAppearance = [sheet _willChangeViewAppearanceForVisible: YES];
    NS_EXTRA(NSWindow, sheet)->_isVisible = YES;
    [sheet _updateOcclusionState];
    [NSViewController _didPerformAppearanceTransitions: sheetAppearance];
    [sheet display];
    [[sheet platformWindow] sheetOrderFrontFromFrame: sheetFrame
                                         aboveWindow: [self platformWindow]];
    [sheet makeKeyWindow];
    // LogicBridge: the sheet of the key window is the key window, also before (or without) the window system giving it the focus. (Logic's Stem
    // Splitter ends the sheet it finds as the application's key window; it stayed open.)
    if ([NSApp keyWindow] == self && [sheet canBecomeKeyWindow])
        [sheet becomeKeyWindow];
}

- (void) _setSheetContext: (NSSheetContext *) sheetContext {
    [sheetContext retain];
    [NS_EXTRA(NSWindow, self)->_sheetContext release];
    NS_EXTRA(NSWindow, self)->_sheetContext = sheetContext;
}

- (NSSheetContext *) _sheetContext {
    return NS_EXTRA(NSWindow, self)->_sheetContext;
}

- (void) _detachSheetContextAnimateAndOrderOut {
    NSWindow *sheet = [NS_EXTRA(NSWindow, self)->_sheetContext sheet];
    NSRect sheetFrame = [sheet frame];
    sheetFrame.origin.y = NSMaxY(sheetFrame);
    sheetFrame.size.height = 0;

    NSArray *sheetAppearance = [sheet _willChangeViewAppearanceForVisible: NO];
    NS_EXTRA(NSWindow, sheet)->_isVisible = NO;
    [[sheet platformWindow] sheetOrderOutToFrame: sheetFrame];
    [sheet _updateOcclusionState];
    [NSViewController _didPerformAppearanceTransitions: sheetAppearance];
    [(NSThemeFrame *) [sheet _backgroundView] setWindowBorderType: (NSWindowBorderType)NSNoBorder];

    [NS_EXTRA(NSWindow, self)->_sheetContext release];
    NS_EXTRA(NSWindow, self)->_sheetContext = nil;

    [self postNotificationName: NSWindowDidEndSheetNotification];
}

- (void) _flashWindow {
    if ([self _isApplicationWindow])
        [[self platformWindow] flashWindow];
}

// LogicBridge: a window that gains or loses the focus is drawn with everything else at the end of the pass of the event loop, as on macOS (R548).
// Opening a plug-in moves the focus four times; each time the window was drawn at once. LB_DISPLAY_ON_FOCUS=1: at once.
static BOOL LBDisplaysOnFocus(void) {
    static int on = -1;
    if (on < 0)
        on = getenv("LB_DISPLAY_ON_FOCUS") != NULL;
    return on;
}
- (void) platformWindowActivated: (CGWindow *) window
                 displayIfNeeded: (BOOL) displayIfNeeded
{
    [NSApp _windowWillBecomeActive: self];

    [self _setSheetOriginAndFront];
    [NS_EXTRA(NSWindow, self)->_childWindows
            makeObjectsPerformSelector: @selector(_parentWindowDidActivate:)
                            withObject: self];
    [NS_EXTRA(NSWindow, self)->_drawers makeObjectsPerformSelector: @selector(parentWindowDidActivate:)
                              withObject: self];

    NS_EXTRA(NSWindow, self)->_isActive = YES;
    // A key window that is fully transparent (alphaValue 0) has no focus of its own on a display
    // where the focus follows the visible windows; the focus arriving in another window of the
    // application must not take the key status away from it (ordering a window in does not make
    // it key). A window the application asked to make key (-makeKeyWindow,
    // -makeKeyAndOrderFront:, a modal session) does take it.
    id<NSWindowPlatformWindowQueries> platform = [self platformWindow];
    BOOL requested = [platform respondsToSelector: @selector(takeKeyRequest)] &&
                     [platform takeKeyRequest];
    NSWindow *currentKey = [NSApp keyWindow];
    id<NSWindowPlatformWindowQueries> currentKeyPlatform = currentKey != self ? [currentKey platformWindow] : nil;
    BOOL keyStays = !requested &&
                    [currentKeyPlatform respondsToSelector: @selector(isFullyTransparent)] &&
                    [currentKeyPlatform isFullyTransparent];
    if ([self attachedSheet] != nil) {
        [[self attachedSheet] makeKeyWindow];
    } else if ([self canBecomeKeyWindow] && !keyStays) {
        [self becomeKeyWindow];
    }
    if ([self canBecomeMainWindow] && ![self isMainWindow]) {
        [self becomeMainWindow];
    }

    [NS_EXTRA(NSWindow, self)->_menuView setNeedsDisplay: YES];
    if (displayIfNeeded && LBDisplaysOnFocus()) {
        [self displayIfNeeded];
    }

    [NSApp _windowDidBecomeActive: self];
    [NSApp updateWindows];
}

- (void) platformWindowDeactivated: (CGWindow *) window
           checkForAppDeactivation: (BOOL) checkForAppDeactivation
{
    [NSApp _windowWillBecomeDeactive: self];

    [NS_EXTRA(NSWindow, self)->_childWindows
            makeObjectsPerformSelector: @selector(_parentWindowDidDeactivate:)
                            withObject: self];
    [NS_EXTRA(NSWindow, self)->_drawers makeObjectsPerformSelector: @selector(parentWindowDidDeactivate:)
                              withObject: self];

    NS_EXTRA(NSWindow, self)->_isActive = NO;

    [NS_EXTRA(NSWindow, self)->_menuView setNeedsDisplay: YES];
    if (LBDisplaysOnFocus())
        [self displayIfNeeded];

    if (checkForAppDeactivation)
        [NSApp performSelector: @selector(_checkForAppActivation)];

    [NSApp _windowDidBecomeDeactive: self];
    [NSApp updateWindows];
}

- (void) platformWindowDeminiaturized: (CGWindow *) window {
    // The window is shown again, so its views appear again.
    NSArray *appearance = [self _willChangeViewAppearanceForVisible: [self isVisible]];
    [NSViewController _didPerformAppearanceTransitions: appearance];
    [self _updatePlatformWindowTitle];
    if (NS_EXTRA(NSWindow, self)->_sheetContext != nil) {
        [[NS_EXTRA(NSWindow, self)->_sheetContext sheet] orderWindow: NSWindowAbove
                                relativeTo: [self windowNumber]];
    }
    [self postNotificationName: NSWindowDidDeminiaturizeNotification];
    [self _updateOcclusionState];
    [NSApp updateWindows];
}

- (void) platformWindowMiniaturized: (CGWindow *) window {
    NS_EXTRA(NSWindow, self)->_isActive = NO;

    // A miniaturized window shows none of its views.
    NSArray *appearance = [self _willChangeViewAppearanceForVisible: NO];
    [NSViewController _didPerformAppearanceTransitions: appearance];

    [self _updatePlatformWindowTitle];
    if (NS_EXTRA(NSWindow, self)->_sheetContext != nil) {
        [[NS_EXTRA(NSWindow, self)->_sheetContext sheet] orderWindow: NSWindowOut relativeTo: 0];
    }

    [self postNotificationName: NSWindowDidMiniaturizeNotification];
    [self _updateOcclusionState];

    if ([self isKeyWindow]) {
        [self resignKeyWindow];
    }

    if ([self isMainWindow]) {
        [self resignMainWindow];
    }

    [NS_EXTRA(NSWindow, self)->_childWindows
            makeObjectsPerformSelector: @selector(_parentWindowDidMiniaturize:)
                            withObject: self];
    [NS_EXTRA(NSWindow, self)->_drawers makeObjectsPerformSelector: @selector(parentWindowDidMiniaturize:)
                              withObject: self];

    [NSApp updateWindows];
}

- (void) platformWindowExposed: (CGWindow *) window inRect: (NSRect) rect {
    NSValue *nsrect = [NSValue valueWithRect: rect];
    NSDictionary *userInfo = [NSDictionary dictionaryWithObject: nsrect forKey: @"NSExposedRect"];

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSWindowDidExposeNotification
                          object: self
                        userInfo: userInfo];
}

- (void) platformWindow: (CGWindow *) window
           frameChanged: (NSRect) frame
                didSize: (BOOL) didSize
{
    // A closed window gets no frame changes from the window system (macOS: it is out of the window list). The host
    // can still report a size for its hidden native window (Windows does when another window takes the screen);
    // views of a closed window must not be resized by that - their owners may already be torn down.
    if (NS_EXTRA(NSWindow, self)->_isClosed) {
        if (getenv("LB_TRACE_EVENTS") != NULL)
            fprintf(stderr, "LB_EVENT frame change of closed window %s ignored\n", class_getName([self class]));
        return;
    }
    // Don't allow the platform window changes to violate our window size limits
    // (if we have them). Windows (for example) likes to make the platform
    // window very small so it fits in the task bar...
    // The same limits the platform window is given (see -_minFrameSize), and the minimum wins over a
    // maximum below it, as in what is sent to the window system. Only a resize is limited: a move
    // reports the size the window has and must not change it (nothing would resize the views).
    if (didSize && !(NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullScreen)) {
        NSSize originalSize = frame.size;
        NSSize maxSize = [self _maxFrameSize];
        frame.size.width = MIN(NSWidth(frame), maxSize.width);
        frame.size.height = MIN(NSHeight(frame), maxSize.height);
        NSSize minSize = [self _minFrameSize];
        frame.size.width = MAX(NSWidth(frame), minSize.width);
        frame.size.height = MAX(NSHeight(frame), minSize.height);
        NS_EXTRA(NSWindow, self)->_clampedPlatformFrameSize =
                NSEqualSizes(originalSize, frame.size) ? NSZeroSize : originalSize;
    } else if (didSize) {
        NS_EXTRA(NSWindow, self)->_clampedPlatformFrameSize = NSZeroSize;
    }

    // We don't want the miniaturized frame.
    NSSize moved = NSZeroSize;
    if (![self isMiniaturized]) {
        moved = NSMakeSize(frame.origin.x - _frame.origin.x, frame.origin.y - _frame.origin.y);
        _frame = frame;
    }

    NS_EXTRA(NSWindow, self)->_makeSureIsOnAScreen = YES;

    [self _setSheetOriginAndFront];
    [self _moveChildWindowsBy: moved];
    [NS_EXTRA(NSWindow, self)->_drawers makeObjectsPerformSelector: @selector(parentWindowDidChangeFrame:)
                              withObject: self];

    // A change of size is reported as a resize alone, also when the origin moved with it, and a change of origin as a
    // move (black-box observation of the notifications on macOS 10.14.4 and 26.7.3, also when entering and leaving
    // full screen); a window that is miniaturized still reports a move.
    if (didSize) {
        // Don't redraw everything unless we really have to.
        [_backgroundView setFrameSize: _frame.size];
        extern BOOL LBKeepsPicture(NSView *); // (NSView.m)
        extern BOOL LBBackingKept(id, NSSize *); // (Win32Display.m)
        NSSize drawn;
        if (!LBKeepsPicture(_backgroundView) && !([_backgroundView layer] == nil && LBBackingKept(_platformWindow, &drawn))) // (R556: else it has marked what is new)
            [_backgroundView setNeedsDisplay: YES];
        [self _lbCursorRectsMovedInView: _backgroundView];
        [self saveFrameUsingName: _autosaveFrameName];
        [self postNotificationName: NSWindowDidResizeNotification];
        if (NS_EXTRA(NSWindow, self)->_fullScreenTransition != FullScreenIdle) {
            NS_EXTRA(NSWindow, self)->_fullScreenSized = YES;
            [self _updateOpenGLContextsForFullScreenChange];
        } else if (NS_EXTRA(NSWindow, self)->_fullScreenUpdatePending) {
            NS_EXTRA(NSWindow, self)->_fullScreenUpdatePending = NO;
            [self _updateOpenGLContextsForFullScreenChange];
            [self _postPendingFullScreenNotification];
        }
    } else {
        [self saveFrameUsingName: _autosaveFrameName];
        [self postNotificationName: NSWindowDidMoveNotification];
    }
}

- (void) platformWindowExitMove: (CGWindow *) window {
    [self _setSheetOriginAndFront];
    [NS_EXTRA(NSWindow, self)->_childWindows
            makeObjectsPerformSelector: @selector(_parentWindowDidExitMove:)
                            withObject: self];
    [NS_EXTRA(NSWindow, self)->_drawers makeObjectsPerformSelector: @selector(parentWindowDidExitMove:)
                              withObject: self];
}

- (NSSize) platformWindow: (CGWindow *) window
        frameSizeWillChange: (NSSize) size
{
    if (NS_EXTRA(NSWindow, self)->_resizeIncrements.width != 1 || NS_EXTRA(NSWindow, self)->_resizeIncrements.height != 1) {
        NSSize vertical = size;
        NSSize horizontal = size;

        vertical.width = vertical.height *
                         (NS_EXTRA(NSWindow, self)->_resizeIncrements.width / NS_EXTRA(NSWindow, self)->_resizeIncrements.height);
        horizontal.height = horizontal.width * (NS_EXTRA(NSWindow, self)->_resizeIncrements.height /
                                                NS_EXTRA(NSWindow, self)->_resizeIncrements.width);
        if (vertical.width * vertical.height >
            horizontal.width * horizontal.height) {
            size = vertical;
        } else {
            size = horizontal;
        }
    }

    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(windowWillResize:toSize:)])
        size = [delegate windowWillResize: self toSize: size];

    return size;
}

- (void) platformWindowWillBeginSizing: (CGWindow *) window {
    [self postNotificationName: NSWindowWillStartLiveResizeNotification];
    NS_EXTRA(NSWindow, self)->_isInLiveResize = YES;
    [_backgroundView viewWillStartLiveResize];
}

- (void) platformWindowDidEndSizing: (CGWindow *) window {
    NS_EXTRA(NSWindow, self)->_isInLiveResize = NO;
    [_backgroundView viewDidEndLiveResize];
    [self postNotificationName: NSWindowDidEndLiveResizeNotification];
}

- (void) platformWindow: (CGWindow *) window needsDisplayInRect: (NSRect) rect {
    [self display];
}

// The window's backing scale changed (it moved to an output with another
// scale, or the output's scale changed): post the notification, then tell the
// views so they can reload scale dependent resources before they redraw.
- (void) platformWindow: (CGWindow *) window didChangeBackingScaleFrom: (CGFloat) oldScale {
    if (oldScale == [self backingScaleFactor])
        return;

    NSMutableDictionary *info = [NSMutableDictionary
            dictionaryWithObject: [NSNumber numberWithDouble: oldScale]
                          forKey: NSBackingPropertyOldScaleFactorKey];
    NSColorSpace *colorSpace = [[self screen] colorSpace];
    if (colorSpace != nil)
        [info setObject: colorSpace forKey: NSBackingPropertyOldColorSpaceKey];
    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSWindowDidChangeBackingPropertiesNotification
                          object: self
                        userInfo: info];
    [_backgroundView _backingPropertiesDidChange];
}

- (void) platformWindowStyleChanged: (CGWindow *) window {
    [self display];
}

// The button that Esc presses (Cancel), or nil.
static NSButton *LBCancelButton(NSView *view) {
    for (NSView *sub in [view subviews]) {
        if ([sub isHidden])
            continue;
        if ([sub isKindOfClass: [NSButton class]] && [[(NSButton *) sub keyEquivalent] isEqual: @"\033"] && [(NSButton *) sub isEnabled])
            return (NSButton *) sub;
        NSButton *found = LBCancelButton(sub);
        if (found != nil)
            return found;
    }
    return nil;
}
// Windows asks a window to close (Alt+F4, the taskbar). One without a close button of its own cannot be closed on macOS; a dialog on Windows is
// cancelled then. (Ending the modal session instead made Logic go on as after OK: the bounce dialog went on to ask for the file.)
- (void) platformWindowWillClose: (CGWindow *) window {
    NSButton *close = [self standardWindowButton: NSWindowCloseButton];
    if (!([self styleMask] & NSWindowStyleMaskClosable) || (close != nil && ![close isEnabled])) {
        NSButton *cancel = LBCancelButton([self contentView]);
        if (cancel != nil) {
            [cancel performClick: nil];
            return;
        }
        // (R584: its Cancel button may be one of SwiftUI's, which is no button here; it answers to Escape. Closing the window itself left Logic waiting
        // for the answer of a dialog that could no longer be used: the stem splitter after Alt+F4.)
        NSString *escape = [NSString stringWithFormat: @"%C", (unichar) 27];
        for (int up = 0; up < 2; up++)
            [NSApp postEvent: [NSEvent keyEventWithType: up ? NSEventTypeKeyUp : NSEventTypeKeyDown location: NSZeroPoint modifierFlags: 0
                                              timestamp: [[NSApp currentEvent] timestamp] windowNumber: [self windowNumber] context: nil
                                             characters: escape charactersIgnoringModifiers: escape isARepeat: NO keyCode: 53]
                     atStart: NO];
        return;
    }
    [self performClose: nil];
}

- (void) platformWindowWillMove: (CGWindow *) window {
    [self postNotificationName: NSWindowWillMoveNotification];
}

- (void) platformWindowDidMove: (CGWindow *) window {
    [self postNotificationName: NSWindowDidMoveNotification];
}

- (BOOL) platformWindowIgnoreModalMessages: (CGWindow *) window {
    if ([NSApp modalWindow] == nil) {
        return NO;
    }

    if ([self worksWhenModal]) {
        return NO;
    }

    return [NSApp modalWindow] != self;
}

// The pointer moved in this window, or left it: the window it was in before hears of it, too.
- (void) _followPointer {
    NSWindow *before = lbPointerWindow;

    lbPointerWindow = self;
    if (before != self && before != nil && [[NSApp windows] indexOfObjectIdenticalTo: before] != NSNotFound && [before isVisible])
        [before platformWindowSetCursorEvent: nil];
    [[self retain] autorelease];
    NSCursor *shape = [NSCursor currentCursor];
    [self platformWindowSetCursorEvent: nil];

    static const void *over; // (compared only)
    NSView *hit = [_backgroundView hitTest: [self mouseLocationOutsideOfEventStream]];
    if (over != hit) {
        over = hit;
        if ([NSCursor currentCursor] == shape) // (else somebody chose one on being entered)
            [self _askForCursor: hit];
    }
}

- (BOOL) _areaTellsOfMotion: (NSView *) view {
    if ([self acceptsMouseMovedEvents])
        for (NSTrackingArea *area in NS_EXTRA(NSWindow, self)->_trackingAreas)
            if ([area owner] == view && ([area options] & NSTrackingMouseMoved) != 0 && [area _mouseInside])
                return YES;
    return NO;
}

- (BOOL) platformWindowSetCursorEvent: (CGWindow *) window {
    NSMutableArray *exited = [NSMutableArray array];
    NSMutableArray *entered = [NSMutableArray array];
    NSMutableArray *moved = [NSMutableArray array];
    NSMutableArray *update = [NSMutableArray array];
    // Cursor-update areas the pointer was in and still is in.
    NSMutableArray *remaining = [NSMutableArray array];
    BOOL cursorAreaExited = NO;

    BOOL cursorIsSet = NO;
    BOOL raiseToolTipWindow = NO;
    NSPoint mousePoint = [self mouseLocationOutsideOfEventStream];

    // This collects only the active ones.
    [self _resetTrackingAreas];
    [self _dismissLostToolTip];

    // The pointer is over another window that covers this one there: it is in none of the areas of this one. (The tool tip of a channel
    // strip behind a plug-in's window came up over that window's menu.)
    BOOL covered = lbPointerWindow != nil && lbPointerWindow != self && [[NSApp windows] indexOfObjectIdenticalTo: lbPointerWindow] != NSNotFound &&
                   [lbPointerWindow isVisible] && NSPointInRect([NSEvent mouseLocation], [lbPointerWindow frame]);

    for (NSTrackingArea *area in NS_EXTRA(NSWindow, self)->_trackingAreas) {
        BOOL mouseWasInside = [area _mouseInside];
        BOOL mouseIsInside = !covered && NSPointInRect(mousePoint, [area _rectInWindow]);
        id owner = [area owner];

        if ([area _isToolTip]) {
            NSToolTipWindow *toolTipWindow =
                    [NSToolTipWindow sharedToolTipWindow];

            if ((![NSApp isActive] && ![self allowsToolTipsWhenApplicationIsInactive]) ||
                [self _sheetContext] != nil) {
                mouseIsInside = NO;
            }

            if (mouseWasInside && !mouseIsInside &&
                [toolTipWindow _trackingArea] == area) {
                [toolTipWindow _dismiss];
            }
            if (!mouseWasInside && mouseIsInside) {
                // AllowsToolTipsWhenApplicationIsInactive
                // is handled when rebuilding areas.
                [NSObject cancelPreviousPerformRequestsWithTarget: toolTipWindow
                                                         selector: @selector
                                                         (orderFront:)
                                                           object: nil];
                [toolTipWindow orderOut: nil];
                NSString *tooltip = nil;

                if ([owner respondsToSelector: @selector
                            (view:stringForToolTip:point:userData:)]) {
                    NSPoint pt = [[area _view] convertPoint: mousePoint
                                                   fromView: nil];
                    tooltip = [owner view: [area _view]
                            stringForToolTip: [area _tag]
                                       point: pt
                                    userData: [area userInfo]];
                } else {
                    tooltip = [owner description];
                }

                if (tooltip) {
                    [toolTipWindow setToolTip: tooltip];
                    // This gives us some protection when ToolTip areas overlap.
                    [toolTipWindow _setTrackingArea: area inWindow: self];
                    raiseToolTipWindow = YES;
                }
            }
        } else {
            // Not ToolTip.
            NSTrackingAreaOptions options = [area options];

            // Options by view activation.
            if (options & NSTrackingActiveAlways) {
            } else if (options & NSTrackingActiveInActiveApp &&
                       ![NSApp isActive]) {
                mouseIsInside = NO;
            } else if (options & NSTrackingActiveInKeyWindow &&
                       (![self isKeyWindow] || [self _sheetContext] != nil)) {
                mouseIsInside = NO;
            } else if (options & NSTrackingActiveWhenFirstResponder &&
                       [area _view] != [self firstResponder]) {
                mouseIsInside = NO;
            }

            if (options & NSTrackingInVisibleRect) {
                // This does not do hit testing, it just checks if it's inside
                // the visible rect, child views will cause the test to fail if
                // they aren't tracking anything
                NSPoint check = [[area _view] convertPoint: mousePoint
                                                  fromView: nil];

                if (!NSMouseInRect(check, [[area _view] visibleRect],
                                   [[area _view] isFlipped]))
                    mouseIsInside = NO;
            }

            // FIXME:
            if (options & NSTrackingEnabledDuringMouseDrag) {
                // NSLog(@"NSTrackingEnabledDuringMouseDrag handling
                // unimplemented.");
            }

            // Send appropriate events.
            if (options & NSTrackingMouseEnteredAndExited && !mouseWasInside &&
                mouseIsInside) {
                [entered addObject: area];
            }
            if (options & (NSTrackingMouseEnteredAndExited |
                           NSTrackingCursorUpdate) &&
                mouseWasInside && !mouseIsInside) {
                [exited addObject: area];
            }
            if (options & NSTrackingMouseMoved && mouseIsInside &&
                [self acceptsMouseMovedEvents]) {
                [moved addObject: area];
            }
            if (options & NSTrackingCursorUpdate && !mouseWasInside &&
                mouseIsInside && !(options & NSTrackingActiveAlways)) {
                cursorIsSet = YES;
                [update addObject: area];
            }
            if (options & NSTrackingCursorUpdate && mouseWasInside &&
                mouseIsInside && !(options & NSTrackingActiveAlways)) {
                [remaining addObject: area];
            }
        }
        // (not) ToolTip

        [area _setMouseInside: mouseIsInside];
    }

    // Exited events need to be sent before entered events
    // The order of the other two is not specific at this time

    for (NSTrackingArea *check in exited) {
        if ([check options] & NSTrackingCursorUpdate) {
            cursorAreaExited = YES;
        }
    }

    // The cursor goes back to the arrow when the pointer leaves a cursor-update
    // area. This happens before the owners are told about exits and entries,
    // which may set a cursor of their own, and before cursorUpdate: is sent for
    // the areas the pointer entered.
    if (cursorAreaExited) {
        [[NSCursor arrowCursor] set];

        // If the pointer is still inside another cursor-update area (it left
        // an area nested in, or overlapping, a larger one) and entered no
        // other, that area decides the cursor again. Of several the one
        // collected last, which is the frontmost, is used.
        if ([update count] == 0 && [remaining count] > 0) {
            [update addObject: [remaining lastObject]];
            cursorIsSet = YES;
        }
    }

    for (NSTrackingArea *check in exited) {
        id owner = [check owner];

        if ([owner respondsToSelector: @selector(mouseExited:)]) {
            NSEvent *event = [NSEvent
                    enterExitEventWithType: NSMouseExited
                                  location: mousePoint
                             modifierFlags: [NSEvent modifierFlags]
                                 timestamp: NSEventCurrentTime()
                              windowNumber: [self windowNumber]
                                   context: [self graphicsContext]
                               eventNumber: 0 // NSEvent currently ignores this.
                            trackingNumber: [check _tag]
                                  userData: [check userInfo]];
            [(NSEvent_mouse *) event _setTrackingArea: check];
            [owner mouseExited: event];
        }
    }

    for (NSTrackingArea *check in entered) {
        id owner = [check owner];

        if ([owner respondsToSelector: @selector(mouseEntered:)]) {
            NSEvent *event = [NSEvent
                    enterExitEventWithType: NSMouseEntered
                                  location: mousePoint
                             modifierFlags: [NSEvent modifierFlags]
                                 timestamp: NSEventCurrentTime()
                              windowNumber: [self windowNumber]
                                   context: [self graphicsContext]
                               eventNumber: 0 // NSEvent currently ignores this.
                            trackingNumber: [check _tag]
                                  userData: [check userInfo]];
            [(NSEvent_mouse *) event _setTrackingArea: check];
            [owner mouseEntered: event];
        }
    }

    for (NSTrackingArea *check in moved) {
        id owner = [check owner];

        if ([owner respondsToSelector: @selector(mouseMoved:)]) {
            NSEvent *event = [NSEvent
                    mouseEventWithType: NSMouseMoved
                              location: mousePoint
                         modifierFlags: [NSEvent modifierFlags]
                             timestamp: NSEventCurrentTime()
                          windowNumber: [self windowNumber]
                               context: [self graphicsContext]
                           eventNumber: 0 // NSEvent currently ignores this.
                            clickCount: 0
                              pressure: 0.];
            [owner mouseMoved: event];
        }
    }

    for (NSTrackingArea *check in update) {
        id owner = [check owner];

        if ([owner respondsToSelector: @selector(cursorUpdate:)]) {
            NSEvent *event = [NSEvent
                    enterExitEventWithType: NSCursorUpdate
                                  location: mousePoint
                             modifierFlags: [NSEvent modifierFlags]
                                 timestamp: NSEventCurrentTime()
                              windowNumber: [self windowNumber]
                                   context: [self graphicsContext]
                               eventNumber: 0 // NSEvent currently ignores this.
                            trackingNumber: [check _tag]
                                  userData: [check userInfo]];
            [(NSEvent_mouse *) event _setTrackingArea: check];
            [owner cursorUpdate: event];
        }
    }

    if (raiseToolTipWindow) {
        NSTimeInterval delay =
                ((NSTimeInterval) [[NSUserDefaults standardUserDefaults]
                        integerForKey: @"NSInitialToolTipDelay"]) /
                1000.;

        if (delay <= 0.) {
            delay = 2.;
        }
        [[NSToolTipWindow sharedToolTipWindow]
                performSelector: @selector(orderFront:)
                     withObject: nil
                     afterDelay: delay];
    }

    if (!cursorIsSet) {
        NSPoint check = [_contentView convertPoint: mousePoint fromView: nil];

        // We set the cursor to the current cursor if it is inside the content
        // area, this will need to be changed if we're drawing out own window
        // frame.
        if (NSMouseInRect(check, [_contentView bounds],
                          [_contentView isFlipped])) {
            if ([NSCursor currentCursor] == nil) {
                [[NSCursor arrowCursor] set];
            } else {
                [[NSCursor currentCursor] set];
            }
            cursorIsSet = YES;
        }
    }

    return cursorIsSet;
}

- (NSUndoManager *) undoManager {
    id<NSWindowDelegate> delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(windowWillReturnUndoManager:)])
        return [delegate windowWillReturnUndoManager: self];

    // If this window is associated with a document, return the document's undo
    // manager. Apple's documentation says this is the delegate's
    // responsibility, but that's not how it works in real life.
    if (NS_EXTRA(NSWindow, self)->_undoManager == nil) {
        NS_EXTRA(NSWindow, self)->_undoManager =
                [[[[self windowController] document] undoManager] retain];
    }

    //  If the delegate does not implement this method, the NSWindow creates an
    //  NSUndoManager for the window and all its views. -- seems like some
    //  duplication vs. NSDocument, but oh well..
    if (NS_EXTRA(NSWindow, self)->_undoManager == nil) {
        NS_EXTRA(NSWindow, self)->_undoManager = [[NSUndoManager alloc] init];
        [NS_EXTRA(NSWindow, self)->_undoManager setRunLoopModes: [NSArray arrayWithObjects:
            NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
            NSEventTrackingRunLoopMode, nil
        ]];
    }

    return NS_EXTRA(NSWindow, self)->_undoManager;
}

- (void) undo: (id) sender {
    [[self undoManager] undo];
}

- (void) redo: (id) sender {
    [[self undoManager] redo];
}

- (BOOL) validateMenuItem: (NSMenuItem *) item {
    if ([item action] == @selector(undo:))
        return [[self undoManager] canUndo];
    if ([item action] == @selector(redo:))
        return [[self undoManager] canRedo];
    if ([item action] == @selector(toggleToolbarShown:))
        return _toolbar != nil;

    return YES;
}

- (void) _attachDrawer: (NSDrawer *) drawer {
    if (NS_EXTRA(NSWindow, self)->_drawers == nil)
        NS_EXTRA(NSWindow, self)->_drawers = [[NSMutableArray alloc] init];

    [NS_EXTRA(NSWindow, self)->_drawers addObject: drawer];
}

- (void) _detachDrawer: (NSDrawer *) drawer {
    [NS_EXTRA(NSWindow, self)->_drawers removeObject: drawer];
}

- (NSView *) _backgroundView {
    return _backgroundView;
}

- (void) dirtyRect: (NSRect) rect {
    [[self platformWindow] dirtyRect: rect];
}

// The native subwindows of the views in the tree below view, in the order the views are drawn: the lowest first.
static void collectSubWindows(NSView *view, NSMutableArray *subwindows) {
    // A layer-backed OpenGL view has both: its own layer is drawn behind the surface of its context.
    CGSubWindow *subwindow = [view _layerContextSubWindow];
    if (subwindow != nil)
        [subwindows addObject: subwindow];
    if ([view respondsToSelector: @selector(openGLContext)]) {
        subwindow = [[(NSOpenGLView *) view openGLContext] _presentationSubwindow];
        if (subwindow != nil)
            [subwindows addObject: subwindow];
    }
    for (NSView *child in [view subviews])
        collectSubWindows(child, subwindows);
}

- (void) _restackSubWindows {
    // Layer contexts can be added in batches (for example during table
    // drawing). No intermediate order is presented within a disabled flush.
    if (NS_EXTRA(NSWindow, self)->_flushDisabled > 0) {
        if (!objc_getAssociatedObject(self, &lbPendingSubwindowOrder))
            objc_setAssociatedObject(self, &lbPendingSubwindowOrder, self, OBJC_ASSOCIATION_ASSIGN);
        return;
    }
    NSMutableArray *subwindows = [NSMutableArray array];

    if ([self contentView] == nil)
        return;
    collectSubWindows([self contentView], subwindows);
    [[self platformWindow] orderSubWindows: subwindows];
}

- (CGSubWindow *) _createSubWindowWithFrame: (CGRect) frame {
    // A view can get a layer or an OpenGL context before the window is first
    // shown, which is when the platform window is otherwise created. The
    // subwindow needs its parent, so create the platform window now.
    return [[self platformWindow] createSubWindowWithFrame: frame];
}

+ (BOOL) allowsAutomaticWindowTabbing {
    return _allowsAutomaticWindowTabbing;
}

+ (void) setAllowsAutomaticWindowTabbing: (BOOL) allowsAutomaticWindowTabbing {
    _allowsAutomaticWindowTabbing = allowsAutomaticWindowTabbing;
}

- (NSAppearance *) effectiveAppearance {
    if (NS_EXTRA(NSWindow, self)->_appearance != nil)
        return NS_EXTRA(NSWindow, self)->_appearance;

    id source = [self appearanceSource];
    if (source != self && source != NSApp && source != nil)
        return [source effectiveAppearance];
    return [NSApp effectiveAppearance];
}

// QUIRK: a borderless window with a shadow has an edge line, one device pixel wide, just outside its bounds, as part of
// its shadow: on macOS 10.14.4 black at about 29% opacity in the light appearance and 94 to 99% in the dark one (a
// menu window in the dark appearance 94%, a plain borderless window 99%), over a shadow that fades out beyond it.
// Over white that composites to grey 185 (light) and 19 (dark) on the screen. Without a window server shadow the line
// is what tells such a window from what is behind it. Not documented. Evidence: window images
// (CGWindowListCreateImage) and screen images of borderless windows over uniform backgrounds on 10.14.4 (tier 2,
// black-box); a borderless window without a shadow has no line, and the line does not depend on the window level. The
// window cannot draw outside itself and cannot count on a compositor for translucency, so the line is drawn over the
// outermost pixels in the opaque colour it has over white. The corners follow -_shapedCornerRadius, if the window
// has one. The window's appearance decides light or dark. The shadow of a window that is not opaque follows the
// alpha of its content (checked with a filled circle on a clear background: no rectangular edge), so such a window
// gets the line only where its outline is known, which is when it has a corner radius of its own (a menu window).
// Test: appkit-menu-border.m (test_quirk_window_shadow_edge)
// Every pixel the line touches is the opaque line colour or untouched, so drawing it again on the same backing changes
// nothing: the sides are pixel-aligned rectangles and the corners are quarter arcs without antialiasing.
- (void) _drawShadowEdgeIntoContext: (O2ContextRef) context size: (CGSize) size scale: (CGFloat) scale {
    NSAppearanceName name = [[self effectiveAppearance]
        bestMatchFromAppearancesWithNames: [NSArray arrayWithObjects: NSAppearanceNameAqua, NSAppearanceNameDarkAqua, nil]];
    O2Float gray = [name isEqualToString: NSAppearanceNameDarkAqua] ? 19.0f / 255 : 185.0f / 255;
    CGFloat width = size.width, height = size.height;
    CGFloat radius = [self respondsToSelector: @selector(_shapedCornerRadius)]
                             ? [(id<NSWindowShapedCorners>) self _shapedCornerRadius]
                             : 0;
    CGFloat line = 1.0 / (scale > 0 ? scale : 1);
    CGFloat inset = line / 2;

    BOOL knownOutline = [self isOpaque] || [self respondsToSelector: @selector(_shapedCornerRadius)];

    if (context == nil || !knownOutline || width < 2 * radius + 2 || height < 2 * radius + 2)
        return;
    O2ContextSaveGState(context);
    O2ContextSetRGBFillColor(context, gray, gray, gray, 1.0);
    O2ContextSetRGBStrokeColor(context, gray, gray, gray, 1.0);
    O2ContextSetShouldAntialias(context, NO);
    O2ContextFillRect(context, O2RectMake(radius, 0, width - 2 * radius, line));
    O2ContextFillRect(context, O2RectMake(radius, height - line, width - 2 * radius, line));
    O2ContextFillRect(context, O2RectMake(0, radius, line, height - 2 * radius));
    O2ContextFillRect(context, O2RectMake(width - line, radius, line, height - 2 * radius));
    if (radius > 0) {
        O2ContextSetLineWidth(context, line);
        O2ContextBeginPath(context);
        O2ContextMoveToPoint(context, inset, inset + radius);
        O2ContextAddArcToPoint(context, inset, inset, inset + radius, inset, radius);
        O2ContextMoveToPoint(context, width - inset - radius, inset);
        O2ContextAddArcToPoint(context, width - inset, inset, width - inset, inset + radius, radius);
        O2ContextMoveToPoint(context, width - inset, height - inset - radius);
        O2ContextAddArcToPoint(context, width - inset, height - inset, width - inset - radius, height - inset, radius);
        O2ContextMoveToPoint(context, inset + radius, height - inset);
        O2ContextAddArcToPoint(context, inset, height - inset, inset, height - inset - radius, radius);
        O2ContextStrokePath(context);
    }
    O2ContextRestoreGState(context);
}

- (NSObject<NSAppearanceCustomization> *) appearanceSource {
    NSObject<NSAppearanceCustomization> *source =
            objc_loadWeak(&NS_EXTRA(NSWindow, self)->_appearanceSource);
    return source != nil ? source : (id) NSApp;
}

- (void) setAppearanceSource: (NSObject<NSAppearanceCustomization> *) source {
    [self willChangeValueForKey: @"effectiveAppearance"];
    objc_storeWeak(&NS_EXTRA(NSWindow, self)->_appearanceSource, source);
    [self didChangeValueForKey: @"effectiveAppearance"];
}

// Private AppKit method that applications call on a mouse down to find out
// whether the pointer is on a resize edge or corner of the window. The answer
// is -1 when the window cannot be resized there, otherwise a direction: 0
// right, 1 top right, 2 top, 3 top left, 4 left, 5 bottom left, 6 bottom, 7
// bottom right. The location is in window coordinates.
//
// The region geometry is approximate: it was observed on macOS at one pixel
// per point for a window of 300 by 200 points. An edge band is about 4 points
// wide inside the frame (titled windows also react up to 3 points outside it)
// and corners are squares of about 10 points (the observed arm lengths were
// between 6 and 11 points, depending on the window part). Resizing itself is
// done by the window manager, so these regions only drive the answer of this
// method.
- (NSInteger) _resizeDirectionForMouseLocation: (NSPoint) location {
    if (!(NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskResizable))
        return -1;

    NSSize size = [self frame].size;
    CGFloat outside = (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskTitled) ? 3.0 : 0.0;
    const CGFloat band = 4.0, corner = 10.0;

    if (location.x < -outside || location.y < -outside ||
        location.x >= size.width + outside || location.y >= size.height + outside)
        return -1;

    BOOL left = location.x < band;
    BOOL right = location.x >= size.width - band;
    BOOL bottom = location.y < band;
    BOOL top = location.y >= size.height - band;

    if (!left && !right && !bottom && !top) {
        // Inside the frame, away from every edge, except for the corner
        // squares.
        left = location.x < corner;
        right = location.x >= size.width - corner;
        bottom = location.y < corner;
        top = location.y >= size.height - corner;
        if (!((left || right) && (bottom || top)))
            return -1;
    } else {
        // On an edge band: near a corner it is the corner.
        if (left || right) {
            bottom = bottom || location.y < corner;
            top = top || location.y >= size.height - corner;
        }
        if (top || bottom) {
            left = left || location.x < corner;
            right = right || location.x >= size.width - corner;
        }
    }

    if (top)
        return left ? 3 : right ? 1 : 2;
    if (bottom)
        return left ? 5 : right ? 7 : 6;
    return left ? 4 : 0;
}

// SPI. A view whose contents scroll under the title bar registers with its window, which asks
// it for its frame (-scrollViewFrame) and whether contents are scrolled under the title bar
// (-hasScrolledContentsUnderTitlebar) to decide whether to draw the title bar separator.
// Observed on macOS 26.7.3: registering asks the adapter for its frame at once (an object
// without -scrollViewFrame raises), keeps it in a set (nil raises), and returns YES, also for a
// repeated registration or a view in another window; unregistering an adapter that is not
// registered does nothing. Darling's title bars have no separator, so the window only keeps the
// set. Test: tests/appkit-scroll-view-separator-tracking.m.
- (BOOL) registerScrollViewSeparatorTrackingAdapter: (id<NSScrollViewSeparatorTrackingAdapter>) adapter {
    [adapter scrollViewFrame];
    if (NS_EXTRA(NSWindow, self)->_separatorTrackingAdapters == nil)
        NS_EXTRA(NSWindow, self)->_separatorTrackingAdapters = [[NSMutableSet alloc] init];
    [NS_EXTRA(NSWindow, self)->_separatorTrackingAdapters addObject: adapter];
    return YES;
}

- (void) unregisterScrollViewSeparatorTrackingAdapter: (id<NSScrollViewSeparatorTrackingAdapter>) adapter {
    if (adapter != nil)
        [NS_EXTRA(NSWindow, self)->_separatorTrackingAdapters removeObject: adapter];
}

// The part of the content area that is not under the title bar or the
// toolbar, in window coordinates. A window whose content view is not
// full-size has the content rect itself; a full-size content view extends
// under the title bar, which is then still excluded here.
- (NSRect) contentLayoutRect {
    NSRect frame = [self frame];
    NSRect result;

    if (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullSizeContentView) {
        result = [[NSDisplay currentDisplay]
                         insetRect: frame
                forNativeWindowBorderWithStyle: NS_EXTRA(NSWindow, self)->_styleMask & ~NSWindowStyleMaskFullSizeContentView];
        NSToolbar *toolbar = _toolbar;
        if ([toolbar _view] != nil && ![[toolbar _view] isHidden])
            result.size.height -= [[toolbar _view] frame].size.height;
        result.size.height -= LBAccessoryHeight(self);
    } else {
        result = [self contentRectForFrameRect: frame];
    }
    result.origin.x -= frame.origin.x;
    result.origin.y -= frame.origin.y;
    return result;
}

// The rect, in screen coordinates, with its edges moved onto whole backing
// pixels of the window.
- (NSRect) backingAlignedRect: (NSRect) rect options: (NSAlignmentOptions) options {
    CGFloat scale = [self backingScaleFactor];

    if (!(scale > 0))
        scale = 1.0;
    rect = NSMakeRect(rect.origin.x * scale, rect.origin.y * scale,
                      rect.size.width * scale, rect.size.height * scale);
    rect = _NSAlignRectToPixelGrid(rect, options);
    return NSMakeRect(rect.origin.x / scale, rect.origin.y / scale,
                      rect.size.width / scale, rect.size.height / scale);
}

// effectiveAppearance follows the window's own appearance, and the
// application's through -[NSApplication setAppearance:].
+ (NSSet *) keyPathsForValuesAffectingEffectiveAppearance {
    return [NSSet setWithObject: @"appearance"];
}

- (CGFloat) backingScaleFactor {
    // Query only an existing native window: asking for a scale must not map it.
    if ([_platformWindow respondsToSelector: @selector(backingScaleFactor)]) {
        CGFloat scale = [_platformWindow backingScaleFactor];
        if (isfinite(scale) && scale > 0) return scale;
    }
    NSScreen *screen = [self screen];
    return screen != nil ? [screen backingScaleFactor] : 1.0;
}

- (NSPoint) convertPointToScreen: (NSPoint) point {
    return [self convertBaseToScreen: point];
}

- (NSPoint) convertPointFromScreen: (NSPoint) point {
    return [self convertScreenToBase: point];
}

- (NSRect) convertRectToScreen: (NSRect) rect {
    rect.origin = [self convertBaseToScreen: rect.origin];
    return rect;
}

- (NSRect) convertRectFromScreen: (NSRect) rect {
    rect.origin = [self convertScreenToBase: rect.origin];
    return rect;
}

static inline NSRect scaleWindowRect(NSRect rect, CGFloat scale) {
    return NSMakeRect(rect.origin.x * scale, rect.origin.y * scale,
                      rect.size.width * scale, rect.size.height * scale);
}

- (NSRect) convertRectToBacking: (NSRect) rect {
    CGFloat scale = [self backingScaleFactor];
    if (scale <= 0) scale = 1.0;
    return scaleWindowRect(rect, scale);
}

- (NSRect) convertRectFromBacking: (NSRect) rect {
    CGFloat scale = [self backingScaleFactor];
    if (scale <= 0) scale = 1.0;
    return scaleWindowRect(rect, 1.0 / scale);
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

#if __BLOCKS__
- (void) beginSheet: (NSWindow *) sheet
        completionHandler: (void (^)(NSInteger returnCode)) handler
{
    // Sheets aren't queued: attaching would drop the current sheet's context
    // without ending it, so a second sheet is refused and its handler never runs.
    if ([self attachedSheet] != nil) {
        NSLog(@"-[NSWindow beginSheet:completionHandler:] %@ already has a sheet", self);
        return;
    }
    [NSApp beginSheet: sheet
            modalForWindow: self
             modalDelegate: [[NSWindowSheetCompletion alloc]
                                    initWithHandler: handler]
            didEndSelector: @selector(sheetDidEnd:returnCode:contextInfo:)
               contextInfo: NULL];
}
#endif /* __BLOCKS__ */

- (void) endSheet: (NSWindow *) sheet {
    [NSApp endSheet: sheet];
}

- (void) endSheet: (NSWindow *) sheet returnCode: (NSInteger) returnCode {
    [NSApp endSheet: sheet returnCode: returnCode];
}

@end

@implementation NSWindow (NSStateRestoration)

- (void) _setSessionToplevelName: (NSString *) name restoring: (BOOL) restoring {
    [name retain];
    [NS_EXTRA(NSWindow, self)->_sessionToplevelName release];
    NS_EXTRA(NSWindow, self)->_sessionToplevelName = name;
    NS_EXTRA(NSWindow, self)->_restoringSessionToplevel = restoring;
    if (_platformWindow != nil &&
        [_platformWindow respondsToSelector: @selector(setSessionToplevelName:restoring:)])
        [_platformWindow setSessionToplevelName: name restoring: restoring];
}

- (NSString *) _sessionToplevelName {
    return NS_EXTRA(NSWindow, self)->_sessionToplevelName;
}

- (BOOL) _isRestoringSessionToplevel {
    return NS_EXTRA(NSWindow, self)->_restoringSessionToplevel;
}

@end

@implementation NSWindow (Darling)

- (CGWindow *) platformWindow {
    if (_platformWindow == nil) {
        [self performSelectorOnMainThread: @selector
                (_createPlatformWindowOnMainThread)
                               withObject: nil
                            waitUntilDone: YES
                                    modes: [NSArray arrayWithObject: NSDefaultRunLoopMode]];
    }

    return _platformWindow;
}

@end

@implementation NSWindow (NSWindowTitlebarAccessories)

- (NSArray *) titlebarAccessoryViewControllers {
    return NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers
            ? [NSArray arrayWithArray: NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers]
            : [NSArray array];
}

- (void) addTitlebarAccessoryViewController:
        (NSTitlebarAccessoryViewController *) controller
{
    if (controller == nil)
        return;
    if (NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers == nil)
        NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers = [[NSMutableArray alloc] init];
    [NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers addObject: controller];
    [self _lbLayoutTitlebarAccessories];
}

- (CGFloat) _lbTitlebarAccessoryHeight {
    return LBAccessoryHeight(self);
}

// The bars that are shown stand below each other under the toolbar, as wide as the window and as high as their views.
- (void) _lbPlaceTitlebarAccessories {
    NSView *background = [self _backgroundView];
    NSRect bounds = [background bounds];
    BOOL full = (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullSizeContentView) != 0;
    CGFloat y = (full ? NSMaxY([self contentLayoutRect]) : NSMaxY([_contentView frame])) + LBAccessoryHeight(self);

    for (NSTitlebarAccessoryViewController *controller in NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers) {
        if ([controller layoutAttribute] != NSLayoutAttributeBottom || ![controller isViewLoaded] || [[controller view] superview] != background)
            continue;
        NSView *view = [controller view];
        y -= NSHeight([view frame]);
        [view setFrame: NSMakeRect(NSMinX(bounds), y, NSWidth(bounds), NSHeight([view frame]))];
    }
}

// Bars that are shown are in the window, the others are not; the content has the rest. The window keeps its size.
- (void) _lbLayoutTitlebarAccessories {
    NSView *background = [self _backgroundView];
    CGFloat before = LBAccessoryHeight(self), height = 0;

    for (NSTitlebarAccessoryViewController *controller in NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers) {
        if ([controller layoutAttribute] != NSLayoutAttributeBottom)
            continue;
        NSView *view = [controller view];
        CGFloat own = NSHeight([view frame]);
        if ([controller isHidden] || own <= 0) {
            if ([view superview] == background)
                [view removeFromSuperview];
            continue;
        }
        [view setAutoresizingMask: NSViewWidthSizable | NSViewMinYMargin];
        if ([view superview] != background)
            [background addSubview: view];
        height += own;
    }
    objc_setAssociatedObject(self, &LBAccessoryHeightKey, [NSNumber numberWithDouble: height], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (height != before && (NS_EXTRA(NSWindow, self)->_styleMask & NSWindowStyleMaskFullSizeContentView) == 0) {
        NSRect content = [_contentView frame];
        content.size.height += before - height;
        [_contentView setFrame: content];
    }
    [self _lbPlaceTitlebarAccessories];
    if (height != before)
        [background setNeedsDisplay: YES];
}

@end

@implementation NSWindow (NSWindowTitlebarAccessoryIndexing)

- (void) insertTitlebarAccessoryViewController:
                 (NSTitlebarAccessoryViewController *) controller
                                       atIndex: (NSInteger) index
{
    NSMutableArray *accessories =
            NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers;

    if (index < 0 || index > (NSInteger) [accessories count]) {
        [NSException raise: NSInternalInconsistencyException
                    format: @"-[NSWindow insertTitlebarAccessoryViewController:atIndex:]: index %ld is out of range",
                            (long) index];
    }
    if (controller == nil || [accessories containsObject: controller])
        return;
    if (accessories == nil)
        accessories = NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers = [[NSMutableArray alloc] init];
    [accessories insertObject: controller atIndex: index];
    [self _lbLayoutTitlebarAccessories];
}

- (void) removeTitlebarAccessoryViewControllerAtIndex: (NSInteger) index {
    NSMutableArray *accessories =
            NS_EXTRA(NSWindow, self)->_titlebarAccessoryViewControllers;

    if (index < 0 || index >= (NSInteger) [accessories count]) {
        [NSException raise: NSRangeException
                    format: @"-[NSWindow removeTitlebarAccessoryViewControllerAtIndex:]: index %ld is out of range",
                            (long) index];
    }
    NSTitlebarAccessoryViewController *removed = [accessories objectAtIndex: index];
    if ([removed isViewLoaded] && [[removed view] superview] == [self _backgroundView])
        [[removed view] removeFromSuperview];
    [accessories removeObjectAtIndex: index];
    [self _lbLayoutTitlebarAccessories];
}

@end

@implementation NSWindow (NSWindowAdditionalAPI)

- (NSArray<NSWindow *> *) sheets {
    NSWindow *sheet = [self attachedSheet];
    return sheet != nil ? [NSArray arrayWithObject: sheet] : [NSArray array];
}

#if __BLOCKS__
- (void) beginCriticalSheet: (NSWindow *) sheetWindow
          completionHandler: (void (^)(NSModalResponse returnCode)) handler
{
    [self beginSheet: sheetWindow completionHandler: handler];
}
#endif /* __BLOCKS__ */

- (BOOL) canRepresentDisplayGamut: (NSDisplayGamut) displayGamut {
    return displayGamut == NSDisplayGamutSRGB;
}

+ (NSWindowUserTabbingPreference) userTabbingPreference {
    // The System Settings choice is stored as one of three strings; a missing
    // or unknown value means tabs in full screen only.
    NSString *mode = [[NSUserDefaults standardUserDefaults]
            stringForKey: @"AppleWindowTabbingMode"];

    if ([mode isEqualToString: @"always"])
        return NSWindowUserTabbingPreferenceAlways;
    if ([mode isEqualToString: @"manual"])
        return NSWindowUserTabbingPreferenceManual;
    return NSWindowUserTabbingPreferenceInFullScreen;
}

- (NSUserInterfaceLayoutDirection) windowTitlebarLayoutDirection {
    return [NSApp userInterfaceLayoutDirection];
}

- (NSRect) cascadingReferenceFrame {
    return [self frame];
}

- (void) selectNextTab: (id) sender {
    // No tab UI: nothing to select.
}

- (void) selectPreviousTab: (id) sender {
    // No tab UI: nothing to select.
}

- (void) moveTabToNewWindow: (id) sender {
    // A window that is the only tab of its group is already in its own window.
}

- (void) toggleTabBar: (id) sender {
    // No tab bar to show or hide.
}

- (void) toggleTabOverview: (id) sender {
    // No tab overview to show or hide.
}

#if __BLOCKS__
- (void) trackEventsMatchingMask: (NSEventMask) mask
                         timeout: (NSTimeInterval) timeout
                            mode: (NSRunLoopMode) mode
                         handler: (void (^)(NSEvent *event, BOOL *stop)) trackingHandler
{
    BOOL stop = NO;

    while (!stop) {
        NSDate *limit = timeout >= 1e9 ? [NSDate distantFuture]
                : [NSDate dateWithTimeIntervalSinceNow: timeout];
        NSEvent *event = [NSApp nextEventMatchingMask: mask
                                            untilDate: limit
                                               inMode: mode
                                              dequeue: YES];

        // A nil event reports that the timeout elapsed; tracking goes on
        // until the handler asks to stop.
        trackingHandler(event, &stop);
    }
}
#endif /* __BLOCKS__ */

@end

static char windowContentLayoutGuideKey;

@interface _NSWindowContentLayoutGuideState : NSObject {
@public
    NSLayoutGuide *_guide;
    NSArray *_constraints;
    id _weakHost;
}
@end

@implementation _NSWindowContentLayoutGuideState

- (void) dealloc {
    objc_storeWeak(&_weakHost, nil);
    [_constraints release];
    [_guide release];
    [super dealloc];
}

@end

@implementation NSWindow (NSWindowContentLayoutGuide)

- (id) contentLayoutGuide {
    _NSWindowContentLayoutGuideState *state = objc_getAssociatedObject(
            self, &windowContentLayoutGuideKey);
    if (state == nil) {
        state = [[[_NSWindowContentLayoutGuideState alloc] init] autorelease];
        state->_guide = [[NSLayoutGuide alloc] init];
        [state->_guide setIdentifier: @"NSWindowContentLayoutGuide"];
        objc_setAssociatedObject(self, &windowContentLayoutGuideKey, state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSView *host = _contentView != nil ? _contentView : _backgroundView;
    NSView *prevHost = objc_loadWeak(&state->_weakHost);
    if (host != nil && prevHost != host) {
        if (state->_constraints != nil) {
            [NSLayoutConstraint deactivateConstraints: state->_constraints];
            [state->_constraints release];
            state->_constraints = nil;
        }
        if (prevHost != nil)
            [prevHost removeLayoutGuide: state->_guide];
        else
            [state->_guide setOwningView: nil];
        [host addLayoutGuide: state->_guide];
        objc_storeWeak(&state->_weakHost, host);
        [state->_guide setFrame: [host bounds]];
        // Apple's CoreAutoLayout in split-cache mode (NSISEngine) calls nsli_layoutEngine on layout items;
        // only activate constraints when Cocotron's CoreAutoLayout (or nsli_layoutEngine) is present.
        if (NSClassFromString(@"NSISEngine") == Nil ||
            ([state->_guide respondsToSelector: @selector(nsli_layoutEngine)] &&
             [host respondsToSelector: @selector(nsli_layoutEngine)])) {
            state->_constraints = [[NSArray arrayWithObjects:
                [[state->_guide leadingAnchor] constraintEqualToAnchor: [host leadingAnchor]],
                [[state->_guide trailingAnchor] constraintEqualToAnchor: [host trailingAnchor]],
                [[state->_guide topAnchor] constraintEqualToAnchor: [host topAnchor]],
                [[state->_guide bottomAnchor] constraintEqualToAnchor: [host bottomAnchor]],
            nil] retain];
            [NSLayoutConstraint activateConstraints: state->_constraints];
        }
    }
    if (host != nil && state->_constraints == nil)
        [state->_guide setFrame: [host bounds]];
    return state->_guide;
}

@end

NSString * const NSBackingPropertyOldColorSpaceKey = @"NSBackingPropertyOldColorSpaceKey";
