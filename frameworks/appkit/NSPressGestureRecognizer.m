/*
 This file is part of Darling.

 Copyright (C) 2021 Lubos Dolezel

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

#import "NSGestureRecognizer-Private.h"
@interface NSGestureRecognizer (LBPendingRecognition)
- (NSGestureRecognizerState) _lbTrackingState;
@end
#import <AppKit/NSPressGestureRecognizer.h>
#import <AppKit/NSEvent.h>
#import <CoreGraphics/CGEventSource.h>
#include <math.h>

#define EXTRA NS_EXTRA(NSPressGestureRecognizer, self)

static BOOL buttonInMask(NSUInteger mask, NSInteger button) {
    return button >= 0 && button < (NSInteger) (sizeof(NSUInteger) * 8) && (mask & ((NSUInteger) 1 << button)) != 0;
}

static CGFloat distanceBetween(NSPoint a, NSPoint b) {
    return hypot(a.x - b.x, a.y - b.y);
}

// A continuous recognizer: it begins once a button of buttonMask has been held
// for minimumPressDuration without the pointer moving more than
// allowableMovement, changes with each drag after that and ends when the button
// comes up. Coming up early or moving away first fails it. Defaults 0.5 s and
// 10 points as in UIKit's long press; provisional, to be checked against macOS.
@implementation NSPressGestureRecognizer

+ (unsigned int) _defaultDelayedEvents {
    return _NSGestureRecognizerDelaysPrimaryMouseButtonEvents;
}

- (void) _setDefaults {
    EXTRA->_buttonMask = 1;
    EXTRA->_minimumPressDuration = 0.5;
    EXTRA->_allowableMovement = 10.0;
    EXTRA->_numberOfTouchesRequired = 1;
}

- (instancetype) initWithTarget: (id) target action: (SEL) action {
    if ((self = [super initWithTarget: target action: action]))
        [self _setDefaults];
    return self;
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    if ((self = [super initWithCoder: coder])) {
        [self _setDefaults];
        if ([coder containsValueForKey: @"NSPressGestureRecognizer.buttonMask"])
            EXTRA->_buttonMask = [coder decodeIntegerForKey: @"NSPressGestureRecognizer.buttonMask"];
        if ([coder containsValueForKey: @"NSPressGestureRecognizer.minimumPressDuration"])
            EXTRA->_minimumPressDuration = [coder decodeDoubleForKey: @"NSPressGestureRecognizer.minimumPressDuration"];
        if ([coder containsValueForKey: @"NSPressGestureRecognizer.allowableMovement"])
            EXTRA->_allowableMovement = [coder decodeDoubleForKey: @"NSPressGestureRecognizer.allowableMovement"];
    }
    return self;
}

- (void) _stopTimer {
    [EXTRA->_timer invalidate];
    [EXTRA->_timer release];
    EXTRA->_timer = nil;
}

- (void) dealloc {
    [self _stopTimer];
    NS_EXTRA_FREE(NSPressGestureRecognizer, self);
    [super dealloc];
}

- (NSUInteger) buttonMask { return EXTRA->_buttonMask; }
- (void) setButtonMask: (NSUInteger) mask { EXTRA->_buttonMask = mask; }
- (NSTimeInterval) minimumPressDuration { return EXTRA->_minimumPressDuration; }
- (void) setMinimumPressDuration: (NSTimeInterval) duration { EXTRA->_minimumPressDuration = duration; }
- (CGFloat) allowableMovement { return EXTRA->_allowableMovement; }
- (void) setAllowableMovement: (CGFloat) movement { EXTRA->_allowableMovement = movement; }
// Darling has no touch input; the value is kept for those who read it back.
- (NSInteger) numberOfTouchesRequired { return EXTRA->_numberOfTouchesRequired; }
- (void) setNumberOfTouchesRequired: (NSInteger) count { EXTRA->_numberOfTouchesRequired = count; }

- (void) reset {
    [self _stopTimer];
    EXTRA->_tracking = NO;
    [super reset];
}

- (void) _pressHeld: (NSTimer *) timer {
    [self _stopTimer];
    // LogicBridge: the timer measures the press in run-loop time. When the application was busy past the press's end
    // (Logic opening a plug-in window on the click that opens it), the timer fires before the button-up event that is
    // already waiting is handled: a click would begin a long press (Logic then dragged the mixer insert slot). A press
    // whose button is no longer down was released before it lasted long enough; its button-up event fails it.
    // (+[NSEvent pressedMouseButtons] answers from the same state.)
    if (EXTRA->_trackedButton >= 0 && EXTRA->_trackedButton < 32 &&
        !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, (CGMouseButton) EXTRA->_trackedButton))
        return;
    if (EXTRA->_tracking && [self _lbTrackingState] == NSGestureRecognizerStatePossible)
        [self setState: NSGestureRecognizerStateBegan];
}

- (void) _buttonDown: (NSEvent *) event button: (NSInteger) button {
    if (EXTRA->_tracking || [self _lbTrackingState] != NSGestureRecognizerStatePossible || !buttonInMask(EXTRA->_buttonMask, button))
        return;
    EXTRA->_tracking = YES;
    EXTRA->_trackedButton = button;
    EXTRA->_startLocation = [event locationInWindow];
    [self _stopTimer];
    if (EXTRA->_minimumPressDuration <= 0) {
        [self setState: NSGestureRecognizerStateBegan];
        return;
    }
    EXTRA->_timer = [[NSTimer timerWithTimeInterval: EXTRA->_minimumPressDuration
                                             target: self
                                           selector: @selector(_pressHeld:)
                                           userInfo: nil
                                            repeats: NO] retain];
    // Held buttons run the event-tracking mode, so the timer fires in it too.
    [[NSRunLoop currentRunLoop] addTimer: EXTRA->_timer forMode: NSRunLoopCommonModes];
}

- (void) _buttonDragged: (NSEvent *) event button: (NSInteger) button {
    if (!EXTRA->_tracking || button != EXTRA->_trackedButton)
        return;
    NSGestureRecognizerState state = [self _lbTrackingState];
    if (state == NSGestureRecognizerStatePossible) {
        if (distanceBetween([event locationInWindow], EXTRA->_startLocation) > EXTRA->_allowableMovement) {
            [self _stopTimer];
            [self setState: NSGestureRecognizerStateFailed];
        }
    } else if (state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateChanged)
        [self setState: NSGestureRecognizerStateChanged];
}

- (void) _buttonUp: (NSEvent *) event button: (NSInteger) button {
    if (!EXTRA->_tracking || button != EXTRA->_trackedButton)
        return;
    [self _stopTimer];
    EXTRA->_tracking = NO;
    NSGestureRecognizerState state = [self _lbTrackingState];
    if (state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateChanged)
        [self setState: NSGestureRecognizerStateEnded];
    else if (state == NSGestureRecognizerStatePossible)
        [self setState: NSGestureRecognizerStateFailed];
}

- (void) mouseDown: (NSEvent *) event { [self _buttonDown: event button: 0]; }
- (void) rightMouseDown: (NSEvent *) event { [self _buttonDown: event button: 1]; }
- (void) otherMouseDown: (NSEvent *) event { [self _buttonDown: event button: [event buttonNumber]]; }
- (void) mouseDragged: (NSEvent *) event { [self _buttonDragged: event button: 0]; }
- (void) rightMouseDragged: (NSEvent *) event { [self _buttonDragged: event button: 1]; }
- (void) otherMouseDragged: (NSEvent *) event { [self _buttonDragged: event button: [event buttonNumber]]; }
- (void) mouseUp: (NSEvent *) event { [self _buttonUp: event button: 0]; }
- (void) rightMouseUp: (NSEvent *) event { [self _buttonUp: event button: 1]; }
- (void) otherMouseUp: (NSEvent *) event { [self _buttonUp: event button: [event buttonNumber]]; }

@end
