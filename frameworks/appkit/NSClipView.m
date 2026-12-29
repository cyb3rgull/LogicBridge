/* Copyright (c) 2006-2007 Christopher J. W. Lloyd <cjwl@objc.net>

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

#import <AppKit/NSClipView.h>
#import "NSCoder+AppKit.h"
#import <AppKit/NSColor.h>
#import <AppKit/NSCursor.h>
#import <AppKit/NSEvent.h>
#import <AppKit/NSGraphics.h>
#import <AppKit/NSRaise.h>
#import <AppKit/NSScrollView.h>
#import <AppKit/NSScroller.h>
#import <Foundation/NSKeyedArchiver.h>
#import <QuartzCore/CALayer.h>
#import <objc/runtime.h>
#include <stdlib.h>

@interface NSView (NSClipViewInvalidRects)
- (BOOL) _hasOnlyPartialInvalidRects;
- (void) _clipInvalidRectsToRect: (NSRect) clipRect;
@end

@implementation NSClipView

- (void) encodeWithCoder: (NSCoder *) coder {
    NSUnimplementedMethod();
}

- initWithCoder: (NSCoder *) coder {
    [super initWithCoder: coder];
    // A clip view clips its document view, also where the document's layer has more than it shows (macOS:
    // NSClipView's clipsToBounds is YES).
    [self setClipsToBounds: YES];

    if ([coder allowsKeyedCoding]) {
        NSKeyedUnarchiver *keyed = (NSKeyedUnarchiver *) coder;
        unsigned flags = [keyed decodeIntForKey: @"NScvFlags"];

        NS_EXTRA(NSClipView, self)->_drawsBackground = (flags & 0x04) ? YES : NO;
        _backgroundColor = [[keyed decodeObjectForKey: @"NSBGColor"] retain];
        _docView = [[keyed decodeObjectForKey: @"NSDocView"] retain];
        NS_EXTRA(NSClipView, self)->_automaticallyAdjustsContentInsets =
                [keyed containsValueForKey: @"NSAutomaticallyAdjustsContentInsets"]
                        ? [keyed decodeBoolForKey: @"NSAutomaticallyAdjustsContentInsets"]
                        : YES;

        if (_docView != nil)
            [[NSNotificationCenter defaultCenter]
                    addObserver: self
                       selector: @selector(viewFrameChanged:)
                           name: NSViewFrameDidChangeNotification
                         object: _docView];
        [[NSNotificationCenter defaultCenter]
                addObserver: self
                   selector: @selector(viewBoundsChanged:)
                       name: NSViewBoundsDidChangeNotification
                     object: _docView];
    } else {
        // Layouts per class version as recorded from Mac archives, with the same grouping
        // of the decode calls. From version 17 the document view, background colour and
        // document cursor come first (as one object, then a group of two from 41, as
        // three objects before), then bytes: one of unknown meaning, one that is set when
        // the view does not copy on scroll and, from 18, one that is set when the view
        // draws its background (always drawn at 17). Versions 4 to 16 have a group of
        // document view, background colour, a short and the cursor; versions 0 to 3 are
        // read and kept only in their sequence (their values are not interpreted).
        NSInteger version = [coder versionForClassName: @"NSClipView"];
        id docView = nil, background = nil, cursor = nil;
        char unknownByte = 0, noCopy = 0, drawsBackground = 1;

        [self setAutoresizesSubviews: YES];

        if (version >= 41) {
            docView = [[coder decodeObject] retain];
            [coder decodeValuesOfObjCTypes: "@@ccc", &background, &cursor, &unknownByte, &noCopy, &drawsBackground];
        } else if (version >= 17) {
            docView = [[coder decodeObject] retain];
            background = [[coder decodeObject] retain];
            cursor = [[coder decodeObject] retain];
            [coder decodeValuesOfObjCTypes: "c", &unknownByte];
            [coder decodeValuesOfObjCTypes: "c", &noCopy];
            if (version >= 18) {
                [coder decodeValuesOfObjCTypes: "c", &drawsBackground];
            }
        } else if (version >= 4) {
            short unknownShort = 0;
            [coder decodeValuesOfObjCTypes: "@@s@", &docView, &background, &unknownShort, &cursor];
        } else {
            // Values of unknown meaning.
            float unknownFloat = 0;
            short unknownShort = 0;
            char unknownChar = 0;
            id unknownObject = nil;
            if (version == 0) {
                [coder decodeValuesOfObjCTypes: "fc", &unknownFloat, &unknownChar];
            } else {
                [coder decodeValuesOfObjCTypes: "@fs", &unknownObject, &unknownFloat, &unknownShort];
                [unknownObject release];
                if (version >= 2) {
                    [coder decodeNXColor];
                }
                if (version >= 3) {
                    unknownObject = nil;
                    [coder decodeValuesOfObjCTypes: "@", &unknownObject];
                    [unknownObject release];
                }
            }
        }

        if ([background isKindOfClass: [NSColor class]]) {
            _backgroundColor = background;
        } else {
            [background release];
            _backgroundColor = [[NSColor controlBackgroundColor] retain];
        }
        if ([cursor isKindOfClass: [NSCursor class]]) {
            _documentCursor = cursor;
        } else {
            [cursor release];
        }
        NS_EXTRA(NSClipView, self)->_copiesOnScroll = noCopy ? NO : YES;
        NS_EXTRA(NSClipView, self)->_drawsBackground = drawsBackground ? YES : NO;

        // The document view is already a subview from NSView decoding.
        if ([docView isKindOfClass: [NSView class]]) {
            _docView = docView;
            [[NSNotificationCenter defaultCenter] addObserver: self
                                                     selector: @selector(viewFrameChanged:)
                                                         name: NSViewFrameDidChangeNotification
                                                       object: _docView];
            [[NSNotificationCenter defaultCenter] addObserver: self
                                                     selector: @selector(viewBoundsChanged:)
                                                         name: NSViewBoundsDidChangeNotification
                                                       object: _docView];
        } else {
            [docView release];
        }
    }
    return self;
}

- initWithFrame: (NSRect) frame {
    [super initWithFrame: frame];
    _backgroundColor = [[NSColor controlBackgroundColor] retain];
    NS_EXTRA(NSClipView, self)->_copiesOnScroll = YES;
    NS_EXTRA(NSClipView, self)->_drawsBackground = YES;
    NS_EXTRA(NSClipView, self)->_automaticallyAdjustsContentInsets = YES;
    [self setClipsToBounds: YES];
    return self;
}

- (void) dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver: self];
    [_backgroundColor release];
    [_docView release];
    NS_EXTRA_FREE(NSClipView, self);
    [super dealloc];
}

- (BOOL) drawsBackground {
    return NS_EXTRA(NSClipView, self)->_drawsBackground;
}

// Stored only: document view layout doesn't apply content insets yet.
- (BOOL) automaticallyAdjustsContentInsets {
    return NS_EXTRA(NSClipView, self)->_automaticallyAdjustsContentInsets;
}

- (void) setAutomaticallyAdjustsContentInsets: (BOOL) value {
    NS_EXTRA(NSClipView, self)->_automaticallyAdjustsContentInsets = value;
}

- (NSEdgeInsets) contentInsets {
    return NS_EXTRA(NSClipView, self)->_contentInsets;
}

- (void) setContentInsets: (NSEdgeInsets) insets {
    NS_EXTRA(NSClipView, self)->_contentInsets = insets;
}

- (BOOL) copiesOnScroll {
    return NS_EXTRA(NSClipView, self)->_copiesOnScroll;
}

- (NSColor *) backgroundColor {
    return _backgroundColor;
}

- (NSCursor *) documentCursor {
    return _documentCursor;
}

- (id) documentView {
    return _docView;
}

- (void) setDrawsBackground: (BOOL) value {
    NS_EXTRA(NSClipView, self)->_drawsBackground = value;
    [self setNeedsDisplay: YES];
}

- (void) setCopiesOnScroll: (BOOL) value {
    NS_EXTRA(NSClipView, self)->_copiesOnScroll = value;
}

- (void) setBackgroundColor: (NSColor *) color {
    color = [color copy];
    [_backgroundColor release];
    _backgroundColor = color;
}

- (void) setDocumentCursor: (NSCursor *) value {
    value = [value retain];
    [_documentCursor release];
    _documentCursor = value;
    NSUnimplementedMethod();
}

static void forgetPlaces(NSView *view) {
    NS_EXTRA(NSView, view)->_validTransforms = NO;
    NS_EXTRA(NSView, view)->_validTrackingAreas = NO;
    for (NSView *each in [view subviews])
        forgetPlaces(each);
}

- (void) setDocumentView: (NSView *) view {
    if (_docView != nil) {
        [[NSNotificationCenter defaultCenter]
                removeObserver: self
                          name: NSViewFrameDidChangeNotification
                        object: _docView];
        [[NSNotificationCenter defaultCenter]
                removeObserver: self
                          name: NSViewBoundsDidChangeNotification
                        object: _docView];
    }

    if ([_docView superview] == self) // (another clip view may have it by now)
        [_docView removeFromSuperview];

    BOOL flipped = [self isFlipped];
    view = [view retain];
    [_docView release];
    _docView = view;
    // LogicBridge (R565): a clip view is flipped as its document is. Its layer was made for the document before (or for none, which is not flipped): a
    // column of a browser that got its list later had it at the lower end, out of sight.
    if ([self isFlipped] != flipped)
        forgetPlaces(self); // (where a click falls)
    if ([self isFlipped] != flipped && [self layer] != nil) {
        [[self layer] setGeometryFlipped: ![[self layer] isGeometryFlipped]];
        for (NSView *each in [self subviews])
            [[each layer] setGeometryFlipped: ![[each layer] isGeometryFlipped]];
    }

    [self addSubview: view];

    if (_docView != nil) {
        [[NSNotificationCenter defaultCenter]
                addObserver: self
                   selector: @selector(viewFrameChanged:)
                       name: NSViewFrameDidChangeNotification
                     object: _docView];
        [[NSNotificationCenter defaultCenter]
                addObserver: self
                   selector: @selector(viewBoundsChanged:)
                       name: NSViewBoundsDidChangeNotification
                     object: _docView];
    }
}

// The document view's frame, with a side that is shorter than the clip view's bounds made as long as
// that side; a scroll view measures its knobs against this and the clip view's bounds.
- (NSRect) documentRect {
    // GUESS: with no document view there is no frame to adjust, so the rectangle is empty.
    if (_docView == nil)
        return NSZeroRect;

    NSRect result = [_docView frame];
    NSSize size = [self bounds].size;

    result.size.width = MAX(result.size.width, size.width);
    result.size.height = MAX(result.size.height, size.height);
    return result;
}

- (NSRect) documentVisibleRect {
    return [self convertRect: [self bounds] toView: _docView];
}

// One axis of -constrainScrollPoint:. The content insets extend the document on both sides: the
// clip view scrolls until the document's edge is the inset away from its own, so with a leading
// inset the bounds origin goes below the document's.
// Test: tests/appkit-clipview-content-insets-scroll-range.m
static CGFloat constrainedScrollOrigin(CGFloat origin, CGFloat length, CGFloat documentMin, CGFloat documentMax,
                                       CGFloat insetBefore, CGFloat insetAfter) {
    CGFloat lowest = documentMin - insetBefore;
    CGFloat highest = documentMax + insetAfter - length;

    if (highest < lowest || origin < lowest)
        return lowest;
    return MIN(origin, highest);
}

- (NSPoint) constrainScrollPoint: (NSPoint) point {
    NSRect bounds = [self bounds];
    NSRect docFrame = [[self documentView] frame];
    NSEdgeInsets insets = NS_EXTRA(NSClipView, self)->_contentInsets;
    BOOL flipped = [self isFlipped];

    point.x = constrainedScrollOrigin(point.x, bounds.size.width, NSMinX(docFrame), NSMaxX(docFrame), insets.left,
                                      insets.right);
    point.y = constrainedScrollOrigin(point.y, bounds.size.height, NSMinY(docFrame), NSMaxY(docFrame),
                                      flipped ? insets.top : insets.bottom, flipped ? insets.bottom : insets.top);
    return point;
}

- (NSRect) constrainBoundsRect: (NSRect) proposedBounds {
    proposedBounds.origin = [self constrainScrollPoint: proposedBounds.origin];
    return proposedBounds;
}

- (NSPoint) _scrollPoint {
    return [self bounds].origin;
}

static void _syncScrollView(NSClipView *self) {
    NSScrollView *sv = [[self superview] isKindOfClass: [NSScrollView class]]
            ? (NSScrollView *) [self superview]
            : nil;
    BOOL vHiddenBefore = sv != nil ? [[sv verticalScroller] isHidden] : NO;
    BOOL hHiddenBefore = sv != nil ? [[sv horizontalScroller] isHidden] : NO;

    [self scrollToPoint: [self _scrollPoint]];

    if (sv == nil)
        return;

    [sv reflectScrolledClipView: self];
    if ([sv autohidesScrollers] &&
        ([[sv verticalScroller] isHidden] != vHiddenBefore ||
         [[sv horizontalScroller] isHidden] != hHiddenBefore))
        [sv tile];
}

- (void) viewBoundsChanged: (NSNotification *) note {
    _syncScrollView(self);
}

- (void) viewFrameChanged: (NSNotification *) note {
    _syncScrollView(self);

    // if the docview doesn't completely fill the clip view, we need a redraw
    // because some of our content has been revealed
    NSRect visibleRect = [self visibleRect];
    NSRect frame = [_docView frame];
    if (NSContainsRect(frame, visibleRect) == NO) {
        [self setNeedsDisplay: YES];
    }
}

static BOOL hasOverlappingSiblingAbove(NSView *view) {
    NSRect visible = [view visibleRect];
    for (NSView *v = view; [v superview] != nil; v = [v superview]) {
        NSView *superview = [v superview];
        NSArray *siblings = [superview subviews];
        NSUInteger idx = [siblings indexOfObjectIdenticalTo: v];
        if (idx == NSNotFound)
            continue;
        NSRect rectInSuper = [view convertRect: visible toView: superview];
        for (NSUInteger i = idx + 1; i < [siblings count]; i++) {
            NSView *sib = [siblings objectAtIndex: i];
            if (![sib isHidden] && NSIntersectsRect(rectInSuper, [sib frame]))
                return YES;
        }
    }
    return NO;
}

- (BOOL) isOpaque {
    if (!NS_EXTRA(NSClipView, self)->_drawsBackground || _backgroundColor == nil)
        return NO;
    NSColor *resolved = [(id)_backgroundColor _resolvedColor];
    return resolved != nil && [resolved type] != NSColorTypePattern &&
           [resolved alphaComponent] >= 1.;
}

- (BOOL) isFlipped {
    return [_docView isFlipped];
}

// LogicBridge: a layer-backed clip view of one plain colour gives its layer that colour instead of a bitmap of it, and one
// without a background gives it nothing (macOS: -[NSClipView updateLayer]). The bitmap, as large as the clip view, was
// cleared, filled and handed to the GPU anew whenever the clip view changed its size.
static char layerBackgroundKey;
static Class backingLayerClass;
static BOOL drawsItself(NSClipView *self) {
    static IMP own;
    if (own == NULL)
        own = [NSClassFromString(@"NSClipView") instanceMethodForSelector: @selector(drawRect:)];
    return [self methodForSelector: @selector(drawRect:)] != own;
}

static BOOL colorIsPlain(NSClipView *self) {
    if (![self drawsBackground] || self->_backgroundColor == nil)
        return YES;
    NSColor *resolved = [(id) self->_backgroundColor _resolvedColor];
    return resolved != nil && [resolved type] != NSColorTypePattern;
}

- (BOOL) wantsUpdateLayer {
    static int off = -1;
    if (off < 0)
        off = getenv("LB_CLIP_BITMAP") != NULL;
    if (backingLayerClass == Nil)
        backingLayerClass = NSClassFromString(@"NSViewBackingLayer");
    if (off || _layer == nil || object_getClass(_layer) != backingLayerClass || drawsItself(self) || !colorIsPlain(self))
        return NO;
    for (NSView *view in _subviews) // (one without a layer draws into the clip view's bitmap)
        if (view->_layer == nil)
            return NO;
    return YES;
}

- (void) updateLayer {
    CGColorRef color = [self drawsBackground] ? [[(id) _backgroundColor _resolvedColor] CGColor] : NULL;

    [_layer setContents: nil];
    if (color != NULL || objc_getAssociatedObject(self, &layerBackgroundKey) != nil)
        [_layer setBackgroundColor: color];
    objc_setAssociatedObject(self, &layerBackgroundKey, color != NULL ? _layer : nil, OBJC_ASSOCIATION_ASSIGN);
}

- (void) drawRect: (NSRect) rect {
    if (objc_getAssociatedObject(self, &layerBackgroundKey) != nil) {
        [_layer setBackgroundColor: NULL];
        objc_setAssociatedObject(self, &layerBackgroundKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    if ([_docView isOpaque]) {
        NSRect frame = [_docView frame];

        // if the docview completely fills the drawing rect, don't draw the
        // background
        if (NSContainsRect(frame, rect))
            return;
    }

    if ([self drawsBackground] && _backgroundColor != nil) {
        [_backgroundColor setFill];
        NSRectFillUsingOperation(rect, NSCompositeSourceOver);
    }
}

- (BOOL) autoscroll: (NSEvent *) event {
    NSRect bounds = [self bounds];
    NSPoint point = [self convertPoint: [event locationInWindow] fromView: nil];
    int deltax = 0, deltay = 0;
    NSView *superview = [self superview];

    if (NSMouseInRect(point, bounds, [self isFlipped]))
        return NO;

    if (![superview isKindOfClass: [NSScrollView class]] ||
        [(NSScrollView *) [self superview] hasVerticalScroller]) {
        if (point.y < NSMinY(bounds))
            deltay = NSMinY(bounds) - point.y;
        else if (point.y > NSMaxY(bounds))
            deltay = NSMaxY(bounds) - point.y;
        if (deltay < -bounds.size.height)
            deltay = -bounds.size.height;
        if (deltay > bounds.size.height)
            deltay = bounds.size.height;
    }
    if (![superview isKindOfClass: [NSScrollView class]] ||
        [(NSScrollView *) [self superview] hasHorizontalScroller]) {
        if (point.x < NSMinX(bounds))
            deltax = NSMinX(bounds) - point.x;
        else if (point.x > NSMaxX(bounds))
            deltax = NSMaxX(bounds) - point.x;
        if (deltax < -bounds.size.width)
            deltax = -bounds.size.width;
        if (deltax > bounds.size.width)
            deltax = bounds.size.width;
    }

    // "Returns YES if any scrolling is performed; otherwise returns NO." -
    // AppKit documentation
    if (deltax != 0.f || deltay != 0.f) {
        bounds.origin.y -= deltay;
        bounds.origin.x -= deltax;
        [self scrollToPoint: bounds.origin];
        // Return YES only if some scrolling really happened
        return NSEqualPoints(bounds.origin, _bounds.origin) == NO;
    } else {
        return NO;
    }
}

// LogicBridge: a layer-backed clip view of one plain colour, or of none, looks the same wherever its document is: its
// layer keeps its picture, the layers of its subviews move, and only what came into view is drawn (macOS: only the
// exposed part of the document). Marking the clip view drew its background and the whole visible document at every step.
static BOOL backgroundIsPlain(NSClipView *self) {
    return !drawsItself(self) && colorIsPlain(self);
}

extern __attribute__((visibility("hidden"))) BOOL LBViewStillShows(NSView *view, NSRect rect); // NSView.m
static void markExposed(NSClipView *self, NSRect strip) {
    if (NSIsEmptyRect(strip))
        return;
    for (NSView *view in [self subviews]) {
        NSRect part = NSIntersectionRect([self convertRect: strip toView: view], [view bounds]);
        // (Logic scrolls by a fraction of a point and back at every step of a drag: two hairlines, at the top and at the bottom, had all of it
        // drawn again.)
        if (!LBViewStillShows(view, part))
            [view setNeedsDisplayInRect: part];
    }
}

// At an uneven scale (135 %) a clip view is a fraction of a point wider than a document that was made as wide as it (Logic cuts its document sizes
// to whole points). Logic then puts the document's end at the clip view's end, which is -0.04 where macOS has 0, and asks whether the origin is
// exactly 0: the mixer slid under its legend after each new instrument. Such an origin is the document's start.
static CGFloat startOfFittingDocument(CGFloat origin, CGFloat length, CGFloat documentMin, CGFloat documentMax) {
    CGFloat missing = length - (documentMax - documentMin);
    return missing > 0 && missing < 1 && fabs(documentMin - missing - origin) < 0.001 ? documentMin : origin;
}
static NSPoint settledOrigin(NSClipView *self, NSPoint point) {
    NSView *document = [self documentView];
    if (document == nil) return point;
    NSRect frame = [document frame], bounds = [self bounds];
    return NSMakePoint(startOfFittingDocument(point.x, NSWidth(bounds), NSMinX(frame), NSMaxX(frame)),
                       startOfFittingDocument(point.y, NSHeight(bounds), NSMinY(frame), NSMaxY(frame)));
}
- (void) setBoundsOrigin: (NSPoint) origin {
    [super setBoundsOrigin: settledOrigin(self, origin)];
}

- (void) scrollToPoint: (NSPoint) point {
    point = settledOrigin(self, [self constrainScrollPoint: point]);
    // Not need for more work and a full redislay if we don't really scroll
    if (!NSEqualPoints(point, _bounds.origin)) {
        NSRect oldBounds = _bounds;
        NSRect oldVisible = [self visibleRect];
        CGFloat dx = oldBounds.origin.x - point.x;
        CGFloat dy = oldBounds.origin.y - point.y;
        NSRect newBounds = NSMakeRect(point.x, point.y, oldBounds.size.width, oldBounds.size.height);
        NSRect newVisible = NSMakeRect(oldVisible.origin.x - dx, oldVisible.origin.y - dy,
                                       oldVisible.size.width, oldVisible.size.height);
        NSRect overlap = NSIntersectionRect(oldVisible, newVisible);
        BOOL didCopy = NO;

        BOOL canReusePartial = ![self needsDisplay] || ([self isOpaque] && [self _hasOnlyPartialInvalidRects]);
        if (NS_EXTRA(NSClipView, self)->_copiesOnScroll &&
            _layer == nil &&
            !NSIsEmptyRect(overlap) &&
            canReusePartial &&
            dx == floor(dx) && dy == floor(dy) &&
            NSEqualSizes(oldBounds.size, _frame.size) &&
            ([self isOpaque] || ([[self documentView] isOpaque] && NSContainsRect([_docView frame], overlap))) &&
            !hasOverlappingSiblingAbove(self) &&
            [self canDraw]) {
            [self scrollRect: overlap by: NSMakeSize(dx, dy)];
            didCopy = YES;
        }

        [self setBoundsOrigin: point];

        if (didCopy) {
            if ([self needsDisplay])
                [self _clipInvalidRectsToRect: newVisible];
            if (point.y > oldBounds.origin.y) {
                NSRect strip = NSMakeRect(newVisible.origin.x, NSMaxY(oldVisible),
                                          newVisible.size.width, point.y - oldBounds.origin.y);
                [self setNeedsDisplayInRect: NSIntersectionRect(strip, newVisible)];
            } else if (point.y < oldBounds.origin.y) {
                NSRect strip = NSMakeRect(newVisible.origin.x, newVisible.origin.y,
                                          newVisible.size.width, oldBounds.origin.y - point.y);
                [self setNeedsDisplayInRect: NSIntersectionRect(strip, newVisible)];
            }
            if (point.x > oldBounds.origin.x) {
                NSRect strip = NSMakeRect(NSMaxX(oldVisible), newVisible.origin.y,
                                          point.x - oldBounds.origin.x, newVisible.size.height);
                [self setNeedsDisplayInRect: NSIntersectionRect(strip, newVisible)];
            } else if (point.x < oldBounds.origin.x) {
                NSRect strip = NSMakeRect(newVisible.origin.x, newVisible.origin.y,
                                          oldBounds.origin.x - point.x, newVisible.size.height);
                [self setNeedsDisplayInRect: NSIntersectionRect(strip, newVisible)];
            }
        } else if (_layer != nil && !NSIsEmptyRect(overlap) && ![self needsDisplay] && backgroundIsPlain(self)) {
            markExposed(self, NSMakeRect(NSMinX(newVisible), NSMinY(newVisible), NSWidth(newVisible), NSMinY(overlap) - NSMinY(newVisible)));
            markExposed(self, NSMakeRect(NSMinX(newVisible), NSMaxY(overlap), NSWidth(newVisible), NSMaxY(newVisible) - NSMaxY(overlap)));
            markExposed(self, NSMakeRect(NSMinX(newVisible), NSMinY(newVisible), NSMinX(overlap) - NSMinX(newVisible), NSHeight(newVisible)));
            markExposed(self, NSMakeRect(NSMaxX(overlap), NSMinY(newVisible), NSMaxX(newVisible) - NSMaxX(overlap), NSHeight(newVisible)));
        } else {
            [self setNeedsDisplay: YES];
        }

        if ([[self superview] isKindOfClass: [NSScrollView class]])
            [[self superview] reflectScrolledClipView: self];
        if ([_docView respondsToSelector: @selector(_lbVisibleRectChanged)])
            [_docView performSelector: @selector(_lbVisibleRectChanged)];
    }
}

@end
