/* Copyright (c) 2009 Christopher J. W. Lloyd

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
#import "NSToolbarItemView.h"
#include <stdlib.h>
#include <math.h>
#include <objc/runtime.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSAttributedString.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSBezierPath.h>
#import <AppKit/NSGradient.h>
#import <AppKit/NSGraphicsContext.h>
#import <AppKit/NSStringDrawer.h>
#import <AppKit/NSToolbar.h>
#import <AppKit/NSToolbarItem.h>
#import <AppKit/NSWindow.h>

@interface NSToolbarItem (private)
- (void) drawInRect: (NSRect) bounds highlighted: (BOOL) highlighted;
- (NSSize) _labelSize;
- (BOOL) _sizeFollowsView;
- (NSSize) _viewSize;
- (NSView *) _contentView;
@end

@interface NSToolbar (private)
- (void) didSelectToolbarItem: (NSString *) identifier;
- (void) _itemViewIntrinsicSizeDidChange: (NSToolbarItem *) item;
@end

@implementation NSToolbarItemView

- initWithFrame: (NSRect) frame {
    [super initWithFrame: frame];
    [self setAutoresizesSubviews: NO];
    _toolbarItem = nil;
    // R556: a layer of its own, as every view has on macOS: it is moved, not drawn again, while the window's edge is dragged (all buttons of
    // Logic's toolbar were drawn at every step, 4 ms). LB_PLAIN_TOOLBAR=1: into the bitmap of the window's frame, as before.
    static int plain = -1;
    if (plain < 0)
        plain = getenv("LB_PLAIN_TOOLBAR") != NULL;
    if (!plain)
        [self setWantsLayer: YES];
    return self;
}

- (void) dealloc {
    _toolbarItem = nil;
    [super dealloc];
}

- (void) setToolbarItem: (NSToolbarItem *) item {
    _toolbarItem = item;
}

- (void) setSubview: (NSView *) view {
    while ([[self subviews] count])
        [[[self subviews] lastObject] removeFromSuperview];

    if (view != nil) {
        [self addSubview: view];
        [self _layoutSubview];
    }
}

- (NSRect) availableRectForSubview {
    NSRect rect = [self bounds];
    CGFloat labelHeight = [_toolbarItem _labelSize].height;

    // The label is drawn at the bottom, 4 points below the view (see -[NSToolbarItem drawInRect:]);
    // without a label (icon-only mode) the view has the whole height.
    if (labelHeight > 0) {
        rect.size.height -= labelHeight + 4;
        rect.origin.y += labelHeight + 4;
    }
    return rect;
}

- (void) _layoutSubview {
    if (NSIsEmptyRect([self bounds]))
        return;
    if ([_toolbarItem _contentView] != nil) {
        // Fix up the item viewWe
        NSView *view = [_toolbarItem _contentView];
        // Center the subview within the bounds
        NSRect availableRect = [self availableRectForSubview];
        NSRect viewRect = [view frame];

        // An item that has no sizes of its own makes its view the size it asks for;
        // explicit-size items resize flexible subviews directly from availableRect
        // (clamped to min/max) rather than letting superview autoresizing compound.
        if ([_toolbarItem _sizeFollowsView]) {
            viewRect.size = [_toolbarItem _viewSize];
        } else {
            NSSize minSize = [_toolbarItem minSize];
            NSSize maxSize = [_toolbarItem maxSize];
            NSUInteger mask = [view autoresizingMask];

            // An item whose sizes allow a range of widths is flexible: its view fills the item (between the
            // sizes) whatever its autoresizing mask says.
            if ((mask & NSViewWidthSizable) || maxSize.width > minSize.width) {
                CGFloat targetW = NSWidth(availableRect);
                if (maxSize.width > 0 && targetW > maxSize.width)
                    targetW = maxSize.width;
                if (minSize.width > 0 && targetW < minSize.width)
                    targetW = minSize.width;
                viewRect.size.width = MAX(0.f, MIN(targetW, NSWidth(availableRect)));
            }
            if (mask & NSViewHeightSizable) {
                CGFloat targetH = NSHeight(availableRect);
                if (maxSize.height > 0 && targetH > maxSize.height)
                    targetH = maxSize.height;
                if (minSize.height > 0 && targetH < minSize.height)
                    targetH = minSize.height;
                viewRect.size.height = MAX(0.f, MIN(targetH, NSHeight(availableRect)));
            }
        }

        // Center the subview within the available bounds, both ways, so that views of
        // different heights line up on the middle of the toolbar and none sticks out of it.
        viewRect.origin.x = NSMinX(availableRect) +
                            (NSWidth(availableRect) - NSWidth(viewRect)) / 2.f;
        viewRect.origin.y = NSMinY(availableRect) +
                            floor((NSHeight(availableRect) - NSHeight(viewRect)) / 2);
        [view setFrame: viewRect];
    }
}

// -setFrame: goes through -setFrameSize: as well.
- (void) setFrameSize: (NSSize) size {
    [super setFrameSize: size];
    [self _layoutSubview];
}
- (NSView *) view {
    return [[self subviews] lastObject];
}

// An item that has no sizes of its own is laid out again when its view's intrinsic
// content size changes (a pop-up button shows a longer title, for example).
- (void) _subviewIntrinsicContentSizeDidChange: (NSView *) subview {
    [super _subviewIntrinsicContentSizeDidChange: subview];
    if (subview == [_toolbarItem _contentView] && [_toolbarItem _sizeFollowsView])
        [[_toolbarItem toolbar] _itemViewIntrinsicSizeDidChange: _toolbarItem];
}

// (R578: see LBToolbarItemConstraintsChanged in NSView.m)
static char LBConstraintsInsideChanged;
- (void) _lbConstraintsInsideChanged {
    objc_setAssociatedObject(self, &LBConstraintsInsideChanged, self, OBJC_ASSOCIATION_ASSIGN);
}
- (void) updateConstraintsForSubtreeIfNeeded {
    [super updateConstraintsForSubtreeIfNeeded];
    if (objc_getAssociatedObject(self, &LBConstraintsInsideChanged) == nil)
        return;
    objc_setAssociatedObject(self, &LBConstraintsInsideChanged, nil, OBJC_ASSOCIATION_ASSIGN);
    NSView *view = [_toolbarItem _contentView];
    if (view == nil || ![_toolbarItem _sizeFollowsView] || NSIsEmptyRect([self bounds]))
        return;
    NSSize asks = [_toolbarItem _viewSize], has = [view frame].size;
    if (fabs(asks.width - has.width) > 0.01 || fabs(asks.height - has.height) > 0.01)
        [[_toolbarItem toolbar] _itemViewIntrinsicSizeDidChange: _toolbarItem];
}

// (exported by this image)
const CGFloat kFillGrayLevel = 0.75;
const CGFloat kEdgeGrayLevel = 0.5;
const CGFloat kEdgeThickness = 2.f;

- (void) drawRect: (NSRect) rect {
    NSString *identifier = [_toolbarItem itemIdentifier];
    // The selected item (of a settings window) has a rounded field behind it.
    if (identifier != nil && [identifier isEqual: [[_toolbarItem toolbar] selectedItemIdentifier]]) {
        [[[NSColor controlTextColor] colorWithAlphaComponent: 0.1] set];
        [[NSBezierPath bezierPathWithRoundedRect: NSInsetRect([self bounds], 1, 0) xRadius: 6 yRadius: 6] fill];
        if (getenv("LB_AQUA_CONTROLS") == NULL) { // (Windows 11 marks it by a line of the accent colour, and leaves text and icon as they are)
            NSRect all = [self bounds];
            [[NSColor controlAccentColor] set];
            [[NSBezierPath bezierPathWithRoundedRect: NSMakeRect(NSMidX(all) - 8, NSMinY(all), 16, 2.4) xRadius: 1.2 yRadius: 1.2] fill];
        }
    }
    [_toolbarItem drawInRect: [self bounds] highlighted: _isHighlighted];
}

- (void) mouseDown: (NSEvent *) event {
    BOOL sendAction = NO;

    if (![_toolbarItem isEnabled])
        return;

    do {
        NSPoint point = [self convertPoint: [event locationInWindow]
                                  fromView: nil];

        _isHighlighted = NSMouseInRect(point, [self bounds], [self isFlipped]);

        [self setNeedsDisplay: YES];
        event = [[self window] nextEventMatchingMask: NSLeftMouseUpMask |
                                                      NSLeftMouseDraggedMask];
    } while ([event type] != NSLeftMouseUp);

    if (_isHighlighted) {
        _isHighlighted = NO;
        [[_toolbarItem toolbar]
                didSelectToolbarItem: [_toolbarItem itemIdentifier]];
        [NSApp sendAction: [_toolbarItem action]
                       to: [_toolbarItem target]
                     from: _toolbarItem];
        [self setNeedsDisplay: YES];
    }
}

@end
