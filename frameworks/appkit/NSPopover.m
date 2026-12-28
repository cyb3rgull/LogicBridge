/*
 This file is part of Darling.

 Copyright (C) 2026 Darling Developers

 Darling is free software: you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation, either version 3 of the License, or
 (at your option) any later version.

 Darling is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License
 along with Darling.  If not, see <http://www.gnu.org/licenses/>.
*/

#import <AppKit/NSApplication.h>
#import "NSDelegateNotifications.h"
#import <AppKit/NSPanel.h>
#import <AppKit/NSPopover.h>
#import <AppKit/NSScreen.h>
#import <AppKit/NSView.h>
#import <AppKit/NSViewController.h>
#import <objc/runtime.h>

NSNotificationName const NSPopoverDidCloseNotification = @"NSPopoverDidCloseNotification";
NSNotificationName const NSPopoverWillCloseNotification = @"NSPopoverWillCloseNotification";
NSNotificationName const NSPopoverWillShowNotification = @"NSPopoverWillShowNotification";
NSNotificationName const NSPopoverDidShowNotification = @"NSPopoverDidShowNotification";

// The popover's window: borderless, but it can become key (text fields, the keyboard and the scroll wheel reach
// its content as on macOS) and never main; Escape asks the popover to close.
@interface NSPopoverWindow : NSPanel {
@public
    NSPopover *_popover;
}
@end

@implementation NSPopoverWindow
- (BOOL) canBecomeKeyWindow { return YES; }
- (BOOL) canBecomeMainWindow { return NO; }
- (void) cancelOperation: (id) sender { [_popover performClose: sender]; }
@end

// R575: where a shown popover is attached: the place in screen coordinates and the edge it was shown at.
typedef struct { NSRect anchor; NSRectEdge edge; } LBPopoverPlace;
static char LBPopoverPlaceKey;

static NSRect LBPopoverFrame(NSRect anchor, NSSize size, NSRectEdge edge) {
    NSPoint origin;
    switch (edge) {
    case NSMinXEdge:
        origin = NSMakePoint(NSMinX(anchor) - size.width, NSMidY(anchor) - size.height / 2);
        break;
    case NSMaxXEdge:
        origin = NSMakePoint(NSMaxX(anchor), NSMidY(anchor) - size.height / 2);
        break;
    case NSMinYEdge:
        origin = NSMakePoint(NSMidX(anchor) - size.width / 2, NSMinY(anchor) - size.height);
        break;
    default:
        origin = NSMakePoint(NSMidX(anchor) - size.width / 2, NSMaxY(anchor));
        break;
    }
    return NSMakeRect(origin.x, origin.y, size.width, size.height);
}

// The edge at which there is room on the screen: the wanted one, else the one across; without room at either the wanted one.
static NSRectEdge LBPopoverEdge(NSRect anchor, NSSize size, NSRectEdge edge, NSRect screen) {
    NSRectEdge across = edge == NSMinXEdge ? NSMaxXEdge : edge == NSMaxXEdge ? NSMinXEdge : edge == NSMinYEdge ? NSMaxYEdge : NSMinYEdge;
    BOOL sideways = edge == NSMinXEdge || edge == NSMaxXEdge;
    NSRect here = LBPopoverFrame(anchor, size, edge), there = LBPopoverFrame(anchor, size, across);
    if (sideways)
        return (NSMinX(here) >= NSMinX(screen) && NSMaxX(here) <= NSMaxX(screen)) || NSMinX(there) < NSMinX(screen) || NSMaxX(there) > NSMaxX(screen) ? edge : across;
    return (NSMinY(here) >= NSMinY(screen) && NSMaxY(here) <= NSMaxY(screen)) || NSMinY(there) < NSMinY(screen) || NSMaxY(there) > NSMaxY(screen) ? edge : across;
}

// Moved as far as needed to be on the screen, and no larger than it.
static NSRect LBPopoverOnScreen(NSRect frame, NSRect screen) {
    if (NSIsEmptyRect(screen))
        return frame;
    if (frame.size.height > screen.size.height) {
        frame.origin.y = NSMinY(screen);
        frame.size.height = screen.size.height;
    }
    frame.size.width = MIN(frame.size.width, screen.size.width);
    if (NSMaxX(frame) > NSMaxX(screen))
        frame.origin.x = NSMaxX(screen) - frame.size.width;
    if (frame.origin.x < NSMinX(screen))
        frame.origin.x = NSMinX(screen);
    if (NSMinY(frame) < NSMinY(screen))
        frame.origin.y = NSMinY(screen);
    if (NSMaxY(frame) > NSMaxY(screen))
        frame.origin.y = NSMaxY(screen) - frame.size.height;
    return frame;
}

@interface NSPopover (LBTransient)
- (void) _lbPanelDidResignKey: (NSNotification *) note;
@end

@implementation NSPopover

@synthesize behavior = _behavior;
@synthesize animates = _animates;
@synthesize contentSize = _contentSize;
@synthesize contentViewController = _contentViewController;
@synthesize positioningRect = _positioningRect;

- (instancetype) init {
    if ((self = [super init]))
        _animates = YES;
    return self;
}

// Keyed-archive names as GNUstep's NSPopover (LGPL, libs-gui) reads them.
- (instancetype) initWithCoder: (NSCoder *) coder {
    if (![coder allowsKeyedCoding])
        [NSException raise: NSInvalidArgumentException
                    format: @"%@ only decodes keyed archives", [self class]];
    if ((self = [super initWithCoder: coder])) {
        _behavior = [coder decodeIntegerForKey: @"NSBehavior"];
        _animates = [coder decodeBoolForKey: @"NSAnimates"];
        _contentSize = NSMakeSize([coder decodeDoubleForKey: @"NSContentWidth"],
                                  [coder decodeDoubleForKey: @"NSContentHeight"]);
        _contentViewController = [[coder decodeObjectForKey: @"NSContentViewController"] retain];
    }
    return self;
}

// R575: a popover that is shown takes its new size at once and stays attached where it is.
- (void) setContentSize: (NSSize) size {
    if (NSEqualSizes(size, _contentSize))
        return;
    _contentSize = size;
    CFDataRef kept = (CFDataRef) objc_getAssociatedObject(self, &LBPopoverPlaceKey);
    if (![self isShown] || kept == NULL || size.width <= 0 || size.height <= 0)
        return;
    LBPopoverPlace place = *(const LBPopoverPlace *) CFDataGetBytePtr(kept);
    [_panel setFrame: LBPopoverOnScreen(LBPopoverFrame(place.anchor, size, place.edge), [[_panel screen] visibleFrame]) display: YES];
}

- (id<NSPopoverDelegate>) delegate {
    return _delegate;
}

// The delegate is an observer of the popover's notifications for the methods it implements.
- (void) setDelegate: (id<NSPopoverDelegate>) delegate {
    NSDelegateNotification notes[] = {{NSPopoverWillShowNotification, @selector(popoverWillShow:)},
                                      {NSPopoverDidShowNotification, @selector(popoverDidShow:)},
                                      {NSPopoverWillCloseNotification, @selector(popoverWillClose:)},
                                      {NSPopoverDidCloseNotification, @selector(popoverDidClose:)},
                                      {nil, NULL}};

    NSDelegateNotificationsRemove(_delegate, self, notes);
    _delegate = delegate;
    NSDelegateNotificationsAdd(_delegate, self, notes);
}

- (void) dealloc {
    [self setDelegate: nil];
    if (_panel != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver: self name: NSWindowDidResignKeyNotification object: _panel];
        ((NSPopoverWindow *) _panel)->_popover = nil;
    }
    [_panel orderOut: nil];
    [_panel release];
    [_appearance release];
    [_contentViewController release];
    [super dealloc];
}

- (NSAppearance *) appearance {
    return _appearance;
}

- (void) setAppearance: (NSAppearance *) appearance {
    [self willChangeValueForKey: @"effectiveAppearance"];
    [appearance retain];
    [_appearance release];
    _appearance = appearance;
    [self didChangeValueForKey: @"effectiveAppearance"];
    [_panel setAppearance: [self effectiveAppearance]];
}

// Private API: asks that the content be drawn with the popover's appearance. The content is
// always given the popover's effective appearance here (see -showRelativeToRect:...), so there
// is nothing to change.
- (void) _setRequiresCorrectContentAppearance: (BOOL) flag {
}

- (NSAppearance *) effectiveAppearance {
    if (_appearance != nil)
        return _appearance;
    // QUIRK: without an appearance of its own, a popover's effective
    // appearance is NSAppearanceNameVibrantLight or NSAppearanceNameVibrantDark,
    // whichever matches the application's effective appearance, not the
    // application's appearance itself. Not documented. Evidence: black-box
    // observation on macOS 26.7.3 (tier 2). Test: tests/appkit-popover-appearance.m
    NSAppearanceName name = [[NSApp effectiveAppearance]
            bestMatchFromAppearancesWithNames: [NSArray arrayWithObjects: NSAppearanceNameAqua, NSAppearanceNameDarkAqua, nil]];
    return [NSAppearance appearanceNamed: [name isEqualToString: NSAppearanceNameDarkAqua]
                                                  ? NSAppearanceNameVibrantDark
                                                  : NSAppearanceNameVibrantLight];
}

- (BOOL) isShown {
    return [_panel isVisible];
}

- (void) _notify: (NSNotificationName) name delegateSelector: (SEL) selector {
    [[NSNotificationCenter defaultCenter] postNotificationName: name object: self];
}

- (void) showRelativeToRect: (NSRect) positioningRect
                     ofView: (NSView *) positioningView
              preferredEdge: (NSRectEdge) preferredEdge
{
    NSWindow *window = [positioningView window];
    if (window == nil)
        [NSException raise: NSInternalInconsistencyException
                    format: @"NSPopover positioning view %@ is not in a window", positioningView];
    if (_contentViewController == nil)
        [NSException raise: NSInternalInconsistencyException
                    format: @"NSPopover %@ has no content view controller", self];

    NSView *content = [_contentViewController view];
    NSSize size = NSEqualSizes(_contentSize, NSZeroSize) ? [content frame].size : _contentSize;
    if (NSIsEmptyRect(positioningRect))
        positioningRect = [positioningView bounds];
    _positioningRect = positioningRect;

    // The edge is given in the positioning view's coordinates; screen coordinates are never flipped.
    if ([positioningView isFlipped] && (preferredEdge == NSMinYEdge || preferredEdge == NSMaxYEdge))
        preferredEdge = preferredEdge == NSMinYEdge ? NSMaxYEdge : NSMinYEdge;
    NSRect anchor = [window convertRectToScreen: [positioningView convertRect: positioningRect toView: nil]];
    LBPopoverPlace place = {.anchor = anchor, .edge = preferredEdge};
    NSScreen *screen = [window screen];
    NSRect frame;
    if (screen != nil) {
        place.edge = LBPopoverEdge(anchor, size, preferredEdge, [screen visibleFrame]);
        frame = LBPopoverOnScreen(LBPopoverFrame(anchor, size, place.edge), [screen visibleFrame]);
    } else
        frame = LBPopoverFrame(anchor, size, place.edge);
    CFDataRef kept = CFDataCreate(NULL, (const UInt8 *) &place, sizeof(place));
    objc_setAssociatedObject(self, &LBPopoverPlaceKey, (id) kept, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (kept != NULL)
        CFRelease(kept);

    if (_panel == nil) {
        NSPopoverWindow *panel = [[NSPopoverWindow alloc] initWithContentRect: NSMakeRect(0, 0, size.width, size.height)
                                                                    styleMask: NSWindowStyleMaskBorderless
                                                                      backing: NSBackingStoreBuffered
                                                                        defer: NO];
        panel->_popover = self;
        _panel = panel;
        [_panel setReleasedWhenClosed: NO];
        [_panel setLevel: NSPopUpMenuWindowLevel];
        [[NSNotificationCenter defaultCenter] addObserver: self
                                                 selector: @selector(_lbPanelDidResignKey:)
                                                     name: NSWindowDidResignKeyNotification
                                                   object: _panel];
    }
    [_panel setAppearance: [self effectiveAppearance]];
    [_panel setContentView: content];
    [_panel setFrame: frame display: NO];

    [self _notify: NSPopoverWillShowNotification delegateSelector: @selector(popoverWillShow:)];
    // A shown popover is the key window, so its content gets the keyboard and the scroll wheel.
    [_panel makeKeyAndOrderFront: nil];
    [self _notify: NSPopoverDidShowNotification delegateSelector: @selector(popoverDidShow:)];
}

- (void) performClose: (id) sender {
    if ([_delegate respondsToSelector: @selector(popoverShouldClose:)] &&
        ![_delegate popoverShouldClose: self])
        return;
    [self close];
}

- (void) close {
    if (![self isShown])
        return;
    [self _notify: NSPopoverWillCloseNotification delegateSelector: @selector(popoverWillClose:)];
    [_panel orderOut: nil];
    [self _notify: NSPopoverDidCloseNotification delegateSelector: @selector(popoverDidClose:)];
}

@end

@implementation NSPopover (LBTransient)
// NSPopoverBehaviorTransient closes when the user works anywhere else; NSPopoverBehaviorSemitransient only when the
// user works elsewhere in this application (not when another application becomes active).
- (void) _lbPanelDidResignKey: (NSNotification *) note {
    if (![self isShown])
        return;
    if (_behavior == NSPopoverBehaviorTransient || (_behavior == NSPopoverBehaviorSemitransient && [NSApp isActive]))
        [self performClose: nil];
}
@end

NSString * const NSPopoverCloseReasonKey = @"NSPopoverCloseReasonKey";
