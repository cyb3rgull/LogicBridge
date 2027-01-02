/*
 This file is part of Darling.

 Copyright (C) 2019 Lubos Dolezel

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

#import <AppKit/NSEvent.h>
#import <AppKit/AppKitIvarLayout.h>
#import <AppKit/NSView.h>
#import "NSGestureRecognizer-Private.h"

#import <objc/runtime.h>
#import <Foundation/NSIndexSet.h>

@class _LBGestureFailureContext;

// Per-recognizer storage leaves the public superclass layout unchanged.
// A non-owning target may disappear before the next turn. Hold the selected
// target and selector for precisely the lifetime of the queued transition.
__attribute__((visibility("hidden")))
@interface _LBGestureTransition : NSObject {
@public
    NSGestureRecognizerState state;
    id target;
    SEL action;
}
@end
@implementation _LBGestureTransition
- (void)dealloc {
    [target release];
    [super dealloc];
}
@end

__attribute__((visibility("hidden")))
@interface _LBGestureDelivery : NSObject {
@public
    NSUInteger handlers;
    _LBGestureFailureContext *failureContext; // window owns context; context owns its members
    // Admission belongs to an input stream, independent of action delivery.
    BOOL primary;
    NSMutableIndexSet *otherButtons;
    unsigned char magnify, rotate;
    BOOL draining;
    BOOL reportedChange;
    NSGestureRecognizerState presented;
    NSMutableArray *pending;
    NSTimer *timer;
}
@end
@implementation _LBGestureDelivery
- (void)dealloc {
    [otherButtons release];
    [pending release];
    [timer invalidate];
    [timer release];
    [super dealloc];
}
@end

static char lbGestureDeliveryKey;
static _LBGestureDelivery *LBDelivery(NSGestureRecognizer *recognizer, BOOL create) {
    _LBGestureDelivery *delivery = objc_getAssociatedObject(recognizer, &lbGestureDeliveryKey);
    if (!delivery && create) {
        delivery = [_LBGestureDelivery new];
        objc_setAssociatedObject(recognizer, &lbGestureDeliveryKey, delivery, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [delivery release];
    }
    return delivery;
}

static void LBForgetStreams(NSGestureRecognizer *recognizer) {
    _LBGestureDelivery *delivery = LBDelivery(recognizer, NO);
    if (!delivery) return;
    delivery->primary = NO;
    [delivery->otherButtons removeAllIndexes];
    delivery->magnify = delivery->rotate = 0;
}

static void LBArmDelivery(NSGestureRecognizer *recognizer, _LBGestureDelivery *delivery) {
    if (delivery->handlers || delivery->draining || delivery->timer || !delivery->pending) return;
    delivery->timer = [[NSTimer timerWithTimeInterval: 0 target: recognizer
                                            selector: @selector(_lbDeliverGestureActions:)
                                            userInfo: nil repeats: NO] retain];
    [[NSRunLoop currentRunLoop] addTimer: delivery->timer forMode: NSRunLoopCommonModes];
}

// The public recognizer remains Possible while its recognition is blocked.
// Keep results past the normal automatic reset, for the lifetime of the attempt.
@interface NSGestureRecognizer (LBFailureArbitration)
- (void) _lbApplyState: (NSGestureRecognizerState) state;
- (NSGestureRecognizerState) _lbRawState;
- (BOOL) _lbParticipatesInPrimary;
- (NSEvent *) _lbRecognitionEvent;
- (void) _lbUseRecognitionEvent: (NSEvent *) event;
@end

typedef NS_ENUM(unsigned char, LBRecognitionResult) {
    LBUndecided, LBRecognized, LBFailed
};

__attribute__((visibility("hidden")))
@interface _LBGestureFailureEntry : NSObject {
@public
    NSGestureRecognizer *recognizer;
    NSMutableIndexSet *requirements;
    LBRecognitionResult result;
    BOOL requestedBegin;
    NSGestureRecognizerState waiting;
    NSEvent *event;
}
- (void) clearRequest;
@end
@implementation _LBGestureFailureEntry
- (void) clearRequest {
    waiting = NSGestureRecognizerStatePossible;
    requestedBegin = NO;
    [event release];
    event = nil;
}
- (void) dealloc {
    [self clearRequest];
    [requirements release];
    [recognizer release];
    [super dealloc];
}
@end

__attribute__((visibility("hidden")))
@interface _LBGestureFailureContext : NSObject {
    NSArray *members;
    BOOL active;
    BOOL resolving;
}
- (instancetype) initWithRecognizers: (NSArray *) recognizers;
- (void) requestState: (NSGestureRecognizerState) state forRecognizer: (NSGestureRecognizer *) recognizer;
- (BOOL) awaitsDiscreteRecognition: (NSGestureRecognizer *) recognizer;
- (NSGestureRecognizerState) requestedStateForRecognizer: (NSGestureRecognizer *) recognizer;
- (BOOL) hasUnresolvedRecognizers;
- (void) invalidate;
@end

static BOOL LBRequiresFailure(NSGestureRecognizer *waiting, NSGestureRecognizer *prerequisite) {
    if ([waiting shouldRequireFailureOfGestureRecognizer: prerequisite] ||
        [prerequisite shouldBeRequiredToFailByGestureRecognizer: waiting])
        return YES;
    id<NSGestureRecognizerDelegate> delegate = [waiting delegate];
    if ([delegate respondsToSelector: @selector(gestureRecognizer:shouldRequireFailureOfGestureRecognizer:)] &&
        [delegate gestureRecognizer: waiting shouldRequireFailureOfGestureRecognizer: prerequisite])
        return YES;
    delegate = [prerequisite delegate];
    return [delegate respondsToSelector: @selector(gestureRecognizer:shouldBeRequiredToFailByGestureRecognizer:)] &&
           [delegate gestureRecognizer: prerequisite shouldBeRequiredToFailByGestureRecognizer: waiting];
}

static BOOL LBStateRecognizes(NSGestureRecognizerState state) {
    return state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateChanged ||
           state == NSGestureRecognizerStateEnded;
}

static BOOL LBPermitsSimultaneous(NSGestureRecognizer *first, NSGestureRecognizer *second) {
    id<NSGestureRecognizerDelegate> delegate = [first delegate];
    return [delegate respondsToSelector: @selector(gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:)] &&
           [delegate gestureRecognizer: first shouldRecognizeSimultaneouslyWithGestureRecognizer: second];
}

@implementation _LBGestureFailureContext
- (instancetype) initWithRecognizers: (NSArray *) recognizers {
    if (!(self = [super init])) return nil;
    NSMutableArray *entries = [NSMutableArray array];
    for (NSGestureRecognizer *recognizer in recognizers) {
        if (![recognizer _lbParticipatesInPrimary]) continue;
        _LBGestureFailureEntry *entry = [_LBGestureFailureEntry new];
        entry->recognizer = [recognizer retain];
        entry->requirements = [NSMutableIndexSet new];
        [entries addObject: entry];
        [entry release];
    }
    members = [entries copy];
    BOOL needed = NO;
    for (_LBGestureFailureEntry *entry in members) {
        NSUInteger index = 0;
        for (_LBGestureFailureEntry *other in members) {
            if (other != entry && LBRequiresFailure(entry->recognizer, other->recognizer)) {
                [entry->requirements addIndex: index];
                needed = YES;
                if (getenv("LB_MANUAL_TRACE"))
                    fprintf(stderr, "LB_GESTURE_REQUIRE waiting=%s prerequisite=%s\n",
                            object_getClassName(entry->recognizer), object_getClassName(other->recognizer));
            }
            index++;
        }
    }
    if (!needed) {
        [self release];
        return nil;
    }
    active = YES;
    for (_LBGestureFailureEntry *entry in members)
        LBDelivery(entry->recognizer, YES)->failureContext = self;
    return self;
}

- (_LBGestureFailureEntry *) entryForRecognizer: (NSGestureRecognizer *) recognizer {
    for (_LBGestureFailureEntry *entry in members)
        if (entry->recognizer == recognizer) return entry;
    return nil;
}

- (BOOL) awaitsDiscreteRecognition: (NSGestureRecognizer *) recognizer {
    _LBGestureFailureEntry *entry = [self entryForRecognizer: recognizer];
    return active && entry && entry->waiting == NSGestureRecognizerStateEnded;
}

- (NSGestureRecognizerState) requestedStateForRecognizer: (NSGestureRecognizer *) recognizer {
    _LBGestureFailureEntry *entry = [self entryForRecognizer: recognizer];
    return active && entry ? entry->waiting : NSGestureRecognizerStatePossible;
}

- (BOOL) hasUnresolvedRecognizers {
    for (_LBGestureFailureEntry *entry in members)
        if (entry->result == LBUndecided) return YES;
    return NO;
}

// A committed recognition defeats its dependents even if the recognizers
// otherwise permit simultaneous recognition. Cancellation after Began does
// not turn a successfully recognized gesture into a failed prerequisite.
- (LBRecognitionResult) prerequisiteResult: (_LBGestureFailureEntry *) entry {
    BOOL blocked = NO;
    for (NSUInteger index = [entry->requirements firstIndex]; index != NSNotFound;
         index = [entry->requirements indexGreaterThanIndex: index]) {
        _LBGestureFailureEntry *other = [members objectAtIndex: index];
        if (other->result == LBRecognized) return LBRecognized;
        if (other->result == LBUndecided) blocked = YES;
    }
    return blocked ? LBUndecided : LBFailed;
}

- (void) applyState: (NSGestureRecognizerState) state toEntry: (_LBGestureFailureEntry *) entry {
    NSGestureRecognizer *recognizer = entry->recognizer;
    [recognizer _lbApplyState: state];
    NSGestureRecognizerState actual = [recognizer _lbRawState];
    if (!active || entry->result != LBUndecided) return;
    if (LBStateRecognizes(actual)) {
        entry->result = LBRecognized;
        [entry clearRequest];
        // Resolve ordinary recognition conflicts too, including a recognition
        // made by a timer between two pointer messages.
        for (_LBGestureFailureEntry *other in members) {
            if (other == entry || other->result != LBUndecided || !active) continue;
            NSGestureRecognizer *competitor = other->recognizer;
            if ([recognizer canPreventGestureRecognizer: competitor] &&
                [competitor canBePreventedByGestureRecognizer: recognizer] &&
                !LBPermitsSimultaneous(recognizer, competitor) &&
                !LBPermitsSimultaneous(competitor, recognizer)) {
                [other clearRequest];
                other->result = LBFailed;
                [competitor _lbApplyState: NSGestureRecognizerStateFailed];
                [competitor _resetIfFinished];
            }
        }
    } else if (actual == NSGestureRecognizerStateFailed || actual == NSGestureRecognizerStateCancelled) {
        entry->result = LBFailed;
        [entry clearRequest];
        _LBGestureDelivery *delivery = LBDelivery(recognizer, NO);
        if (!delivery || !delivery->handlers)
            [recognizer _resetIfFinished];
    }
}

- (void) settle {
    if (resolving || !active) return;
    resolving = YES;
    @try {
        BOOL changed;
        do {
            changed = NO;
            for (_LBGestureFailureEntry *entry in members) {
                if (!active || entry->result != LBUndecided) continue;
                LBRecognitionResult prerequisites = [self prerequisiteResult: entry];
                if (prerequisites == LBRecognized) {
                    [self applyState: NSGestureRecognizerStateFailed toEntry: entry];
                    changed = YES;
                } else if (prerequisites == LBFailed && entry->waiting != NSGestureRecognizerStatePossible) {
                    NSGestureRecognizerState pending = entry->waiting;
                    BOOL began = entry->requestedBegin;
                    NSEvent *event = [entry->event retain];
                    [entry clearRequest];
                    [entry->recognizer _lbUseRecognitionEvent: event];
                    [event release];
                    if (began && pending != NSGestureRecognizerStateBegan)
                        [self applyState: NSGestureRecognizerStateBegan toEntry: entry];
                    if (!began || pending == NSGestureRecognizerStateBegan || entry->result == LBRecognized)
                        [self applyState: pending toEntry: entry];
                    changed = YES;
                }
            }
        } while (changed && active);
    } @finally {
        resolving = NO;
    }
}

- (void) requestState: (NSGestureRecognizerState) state forRecognizer: (NSGestureRecognizer *) recognizer {
    _LBGestureFailureEntry *entry = [self entryForRecognizer: recognizer];
    if (!active || !entry) {
        [recognizer _lbApplyState: state];
        return;
    }
    if (entry->result == LBFailed ||
        (entry->result == LBRecognized && [recognizer _lbRawState] == NSGestureRecognizerStatePossible))
        return;
    if (entry->result == LBUndecided && LBStateRecognizes(state)) {
        LBRecognitionResult prerequisites = [self prerequisiteResult: entry];
        if (prerequisites == LBUndecided) {
            entry->requestedBegin |= state == NSGestureRecognizerStateBegan ||
                                     state == NSGestureRecognizerStateChanged;
            entry->waiting = state;
            NSEvent *event = [[recognizer _lbRecognitionEvent] retain];
            [entry->event release];
            entry->event = event;
            return;
        }
        if (prerequisites == LBRecognized) state = NSGestureRecognizerStateFailed;
    }
    if (entry->result == LBUndecided && state == NSGestureRecognizerStateCancelled)
        state = NSGestureRecognizerStateFailed;
    [self applyState: state toEntry: entry];
    [self settle];
}

- (void) invalidate {
    if (!active) return;
    active = NO;
    for (_LBGestureFailureEntry *entry in members) {
        _LBGestureDelivery *delivery = LBDelivery(entry->recognizer, NO);
        if (delivery && delivery->failureContext == self)
            delivery->failureContext = nil;
        [entry clearRequest];
    }
}

- (void) dealloc {
    [self invalidate];
    [members release];
    [super dealloc];
}
@end

// Private. Darling has no force touch input, so the recognizer never fires.
@interface NSImmediateActionGestureRecognizer : NSGestureRecognizer {
    id _animationController;
}
@end

@implementation NSImmediateActionGestureRecognizer

+ (unsigned int) _defaultDelayedEvents {
    return _NSGestureRecognizerDelaysPrimaryMouseButtonEvents;
}

- (void) dealloc {
    [_animationController release];
    [super dealloc];
}

// SPI. The object that animates the immediate action (a preview, for one);
// retained, nil unless set, and not archived.
- (id) animationController {
    return _animationController;
}

- (void) setAnimationController: (id) controller {
    [controller retain];
    [_animationController release];
    _animationController = controller;
}

// SPI. How far the immediate action's animation has gone. Darling doesn't
// recognize the force click that drives it, so it stays at its start.
- (CGFloat) animationProgress {
    return 0;
}

@end

@interface NSMagnificationGestureRecognizer : NSGestureRecognizer {
    NS_LEGACY_IVAR_PAD(_NSMagnificationGestureRecognizerReserved, 32)
}
@end

@interface NSRotationGestureRecognizer : NSGestureRecognizer {
    NS_LEGACY_IVAR_PAD(_NSRotationGestureRecognizerReserved, 32)
}
@end

@implementation NSGestureRecognizer
#if __OBJC2__
{
    _NSGESTURERECOGNIZER_IVARS
}
#endif

// Archive keys of the delays properties; each is written only when set.
static const struct {
    unsigned int flag;
    NSString *key;
} delayKeys[] = {
    { _NSGestureRecognizerDelaysPrimaryMouseButtonEvents, @"NSGestureRecognizer.delaysPrimaryMouseButtonEvents" },
    { _NSGestureRecognizerDelaysSecondaryMouseButtonEvents, @"NSGestureRecognizer.delaysSecondaryMouseButtonEvents" },
    { _NSGestureRecognizerDelaysOtherMouseButtonEvents, @"NSGestureRecognizer.delaysOtherMouseButtonEvents" },
    { _NSGestureRecognizerDelaysKeyEvents, @"NSGestureRecognizer.delaysKeyEvents" },
    { _NSGestureRecognizerDelaysMagnificationEvents, @"NSGestureRecognizer.delaysMagnificationEvents" },
    { _NSGestureRecognizerDelaysRotationEvents, @"NSGestureRecognizer.delaysRotationEvents" },
};

+ (unsigned int) _defaultDelayedEvents {
    return 0;
}

- (instancetype) initWithTarget: (id) target action: (SEL) action {
    if ((self = [super init])) {
        _target = target;
        _action = action;
        _enabled = YES;
        _delayedEvents = [[self class] _defaultDelayedEvents];
    }
    return self;
}

- (instancetype) init {
    return [self initWithTarget: nil action: NULL];
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    if (![coder allowsKeyedCoding])
        [NSException raise: NSInvalidArgumentException
                    format: @"-[%@ %s]: only keyed archiving is supported", [self class], sel_getName(_cmd)];
    NSString *action = [coder decodeObjectOfClass: [NSString class] forKey: @"NSGestureRecognizer.action"];
    self = [self initWithTarget: [coder decodeObjectForKey: @"NSGestureRecognizer.target"]
                         action: action ? NSSelectorFromString(action) : NULL];
    if (self) {
        _enabled = ![coder decodeBoolForKey: @"NSGestureRecognizer.disabled"];
        // An archive lists every kind of event it delays, whatever the class's
        // defaults are.
        _delayedEvents = 0;
        for (size_t i = 0; i < sizeof(delayKeys) / sizeof(delayKeys[0]); i++)
            if ([coder decodeBoolForKey: delayKeys[i].key])
                _delayedEvents |= delayKeys[i].flag;
        _allowedTouchTypes = [coder decodeIntegerForKey: @"NSGestureRecognizer.allowedTouchTypes"];
    }
    return self;
}

- (void) encodeWithCoder: (NSCoder *) coder {
    if (![coder allowsKeyedCoding])
        [NSException raise: NSInvalidArgumentException
                    format: @"-[%@ %s]: only keyed archiving is supported", [self class], sel_getName(_cmd)];
    // The name and the pressure configuration aren't archived.
    if (_target != nil)
        [coder encodeConditionalObject: _target forKey: @"NSGestureRecognizer.target"];
    if (_action != NULL)
        [coder encodeObject: NSStringFromSelector(_action) forKey: @"NSGestureRecognizer.action"];
    if (!_enabled)
        [coder encodeBool: YES forKey: @"NSGestureRecognizer.disabled"];
    for (size_t i = 0; i < sizeof(delayKeys) / sizeof(delayKeys[0]); i++)
        if (_delayedEvents & delayKeys[i].flag)
            [coder encodeBool: YES forKey: delayKeys[i].key];
    if (_allowedTouchTypes != 0)
        [coder encodeInteger: _allowedTouchTypes forKey: @"NSGestureRecognizer.allowedTouchTypes"];
}

- (void) dealloc {
    [_lastEvent release];
    [_pressureConfiguration release];
    [_name release];
    [super dealloc];
}

- (id) target {
    return _target;
}

- (void) setTarget: (id) target {
    _target = target;
}

- (SEL) action {
    return _action;
}

- (void) setAction: (SEL) action {
    _action = action;
}

- (id<NSGestureRecognizerDelegate>) delegate {
    return _delegate;
}

- (void) setDelegate: (id<NSGestureRecognizerDelegate>) delegate {
    _delegate = delegate;
}

- (NSView *) view {
    return _view;
}

- (void) _setView: (NSView *) view {
    if (_view != view) {
        _LBGestureDelivery *delivery = LBDelivery(self, NO);
        if (delivery && delivery->failureContext && _state == NSGestureRecognizerStatePossible) {
            [self setState: NSGestureRecognizerStateFailed];
            [self _resetIfFinished];
        }
        LBForgetStreams(self);
    }
    _view = view;
}

- (BOOL) isEnabled {
    return _enabled;
}

- (void) setEnabled: (BOOL) enabled {
    if (_enabled == enabled)
        return;
    _enabled = enabled;
    if (!enabled) {
        _LBGestureDelivery *delivery = LBDelivery(self, NO);
        if (delivery && delivery->failureContext && _state == NSGestureRecognizerStatePossible)
            [self setState: NSGestureRecognizerStateFailed];
        LBForgetStreams(self);
    }
    // A pending pan or press can already own a start point or timer even
    // though its threshold has not yet been reached.
    if (!enabled && _state == NSGestureRecognizerStatePossible && _lastEvent != nil) {
        switch ([_lastEvent type]) {
        case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseDragged:
        case NSEventTypeRightMouseDown: case NSEventTypeRightMouseDragged:
        case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseDragged:
            [self reset];
            break;
        default: break;
        }
        return;
    }
    if (!enabled && (_state == NSGestureRecognizerStateBegan || _state == NSGestureRecognizerStateChanged)) {
        // LogicBridge (R587): another recognizer of the same press can take it over and switch this one off before its target has heard
        // of anything (Remix FX: the view's own tracking and the dispatcher above it). Such a gesture never was: reported afterwards,
        // its "began" and "cancelled" pressed the pad a second time and let it go at once, while the mouse was still down.
        _LBGestureDelivery *delivery = LBDelivery(self, NO);
        NSUInteger kept = NSNotFound, count = delivery ? [delivery->pending count] : 0;
        for (NSUInteger i = 0; i < count; i++)
            if (((_LBGestureTransition *) [delivery->pending objectAtIndex: i])->state == NSGestureRecognizerStateBegan)
                kept = i;
        [self setState: NSGestureRecognizerStateCancelled];
        if (kept != NSNotFound && [delivery->pending count] > kept)
            [delivery->pending removeObjectsInRange: NSMakeRange(kept, [delivery->pending count] - kept)];
        if (kept != NSNotFound && ![delivery->pending count]) {
            [delivery->pending release];
            delivery->pending = nil;
        }
    }
    if (!enabled)
        [self _resetIfFinished];
}

- (void) _lbDeliverGestureActions: (NSTimer *) timer {
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    if (!delivery || (timer && timer != delivery->timer)) return;
    [self retain];
    [delivery->timer invalidate];
    [delivery->timer release];
    delivery->timer = nil;
    @try {
        if (delivery->handlers || delivery->draining || !delivery->pending) return;
        // Detach first. A target may disable the recognizer in its action.
        // Such a cancellation belongs to the next batch, never this iteration.
        NSMutableArray *batch = delivery->pending;
        delivery->pending = nil;
        delivery->draining = YES;
        @try {
            for (_LBGestureTransition *transition in batch) {
                delivery->presented = transition->state;
                static int traceDelivery = -1;
                if (traceDelivery < 0) traceDelivery = getenv("LB_MANUAL_TRACE") != NULL;
                if (transition->state == NSGestureRecognizerStateBegan) delivery->reportedChange = NO;
                if (traceDelivery && _lastEvent &&
                    (transition->state != NSGestureRecognizerStateChanged || !delivery->reportedChange)) {
                    delivery->reportedChange |= transition->state == NSGestureRecognizerStateChanged;
                    fprintf(stderr, "LB_APP_ACTION w=%ld received=%.0f state=%ld target=%s action=%s delta=%.2f,%.2f\n",
                            (long)[_lastEvent windowNumber], [_lastEvent timestamp] * 1e9,
                            (long)transition->state, object_getClassName(transition->target),
                            sel_getName(transition->action), (double)[_lastEvent deltaX], (double)[_lastEvent deltaY]);
                }
                [transition->target performSelector: transition->action withObject: self];
            }
        } @finally {
            delivery->presented = NSGestureRecognizerStatePossible;
            delivery->draining = NO;
            [self _resetIfFinished];
            [batch release];
            LBArmDelivery(self, delivery);
        }
    } @finally {
        [self release];
    }
}

// Direct sendEvent: dispatch can outrun the timer. Deliver the prior event
// before replacing _lastEvent or letting a subclass overwrite its samples.
- (void) _lbBeginGestureEvent {
    _LBGestureDelivery *delivery = LBDelivery(self, YES);
    if (!delivery->handlers && !delivery->draining && delivery->pending)
        [self _lbDeliverGestureActions: nil];
    delivery->handlers++;
}

- (void) _lbEndGestureEvent {
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    delivery->handlers--;
    LBArmDelivery(self, delivery);
}

- (NSGestureRecognizerState) state {
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    if (delivery && delivery->presented != NSGestureRecognizerStatePossible)
        return delivery->presented;
    return _state;
}

+ (id) _lbFailureContextForRecognizers: (NSArray *) recognizers {
    return [[[_LBGestureFailureContext alloc] initWithRecognizers: recognizers] autorelease];
}

- (NSGestureRecognizerState) _lbRawState { return _state; }
- (NSGestureRecognizerState) _lbTrackingState {
    if (_state == NSGestureRecognizerStatePossible) {
        _LBGestureDelivery *delivery = LBDelivery(self, NO);
        if (delivery && delivery->failureContext)
            return [delivery->failureContext requestedStateForRecognizer: self];
    }
    return _state;
}
- (NSEvent *) _lbRecognitionEvent { return _lastEvent; }
- (void) _lbUseRecognitionEvent: (NSEvent *) event {
    [event retain];
    [_lastEvent release];
    _lastEvent = event;
}

- (void) setState: (NSGestureRecognizerState) state {
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    _LBGestureFailureContext *context = delivery ? [delivery->failureContext retain] : nil;
    if (context) {
        @try {
            [context requestState: state forRecognizer: self];
        } @finally {
            [context release];
        }
    } else {
        [self _lbApplyState: state];
    }
}

- (void) _lbApplyState: (NSGestureRecognizerState) state {
    BOOL starting = _state == NSGestureRecognizerStatePossible &&
                    (state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateEnded);
    if (starting && [_delegate respondsToSelector: @selector(gestureRecognizerShouldBegin:)] &&
        ![_delegate gestureRecognizerShouldBegin: self])
        state = NSGestureRecognizerStateFailed;
    static int lbTraceMouse = -1;
    if (lbTraceMouse < 0) lbTraceMouse = getenv("LB_MANUAL_TRACE") != NULL;
    if (lbTraceMouse && _lastEvent && state != _state &&
        ([_lastEvent type] == NSLeftMouseDown || [_lastEvent type] == NSLeftMouseDragged ||
         [_lastEvent type] == NSLeftMouseUp)) {
        fprintf(stderr, "LB_APP_GESTURE w=%ld received=%.0f view=%s recognizer=%s state=%ld->%ld action=%s target=%s pos=%.2f,%.2f delta=%.2f,%.2f flags=0x%lx\n",
                (long)[_lastEvent windowNumber], [_lastEvent timestamp] * 1e9,
                _view ? object_getClassName(_view) : "-", object_getClassName(self),
                (long)_state, (long)state, _action ? sel_getName(_action) : "-",
                _target ? object_getClassName(_target) : "-",
                [_lastEvent locationInWindow].x, [_lastEvent locationInWindow].y,
                (double)[_lastEvent deltaX], (double)[_lastEvent deltaY],
                (unsigned long)[_lastEvent modifierFlags]);
    }
    if (state == NSGestureRecognizerStateCancelled || state == NSGestureRecognizerStateFailed ||
        state == NSGestureRecognizerStateEnded)
        LBForgetStreams(self);
    _state = state;
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    if (delivery) delivery->presented = NSGestureRecognizerStatePossible;
    if (state != NSGestureRecognizerStatePossible && state != NSGestureRecognizerStateFailed &&
        _action != NULL && _target != nil) {
        if (!delivery) delivery = LBDelivery(self, YES);
        _LBGestureTransition *transition = [_LBGestureTransition new];
        transition->target = [_target retain];
        transition->action = _action;
        transition->state = state;
        if (!delivery->pending) delivery->pending = [NSMutableArray new];
        [delivery->pending addObject: transition];
        [transition release];
        LBArmDelivery(self, delivery);
    }
}

- (void) reset {
    LBForgetStreams(self);
}

- (void) _resetIfFinished {
    if (_state == NSGestureRecognizerStateEnded || _state == NSGestureRecognizerStateCancelled ||
        _state == NSGestureRecognizerStateFailed) {
        _LBGestureDelivery *delivery = LBDelivery(self, NO);
        if (delivery && (delivery->pending || delivery->draining)) return;
        [self reset];
        _state = NSGestureRecognizerStatePossible;
    }
}

- (NSPressureConfiguration *) pressureConfiguration {
    return _pressureConfiguration;
}

- (void) setPressureConfiguration: (NSPressureConfiguration *) configuration {
    [configuration retain];
    [_pressureConfiguration release];
    _pressureConfiguration = configuration;
}

- (BOOL) _delays: (unsigned int) flag {
    return (_delayedEvents & flag) != 0;
}

- (void) _setDelays: (unsigned int) flag to: (BOOL) delays {
    if (delays)
        _delayedEvents |= flag;
    else
        _delayedEvents &= ~flag;
}

- (BOOL) delaysPrimaryMouseButtonEvents {
    return [self _delays: _NSGestureRecognizerDelaysPrimaryMouseButtonEvents];
}

- (void) setDelaysPrimaryMouseButtonEvents: (BOOL) delays {
    [self _setDelays: _NSGestureRecognizerDelaysPrimaryMouseButtonEvents to: delays];
}

- (BOOL) delaysSecondaryMouseButtonEvents {
    return [self _delays: _NSGestureRecognizerDelaysSecondaryMouseButtonEvents];
}

- (void) setDelaysSecondaryMouseButtonEvents: (BOOL) delays {
    [self _setDelays: _NSGestureRecognizerDelaysSecondaryMouseButtonEvents to: delays];
}

- (BOOL) delaysOtherMouseButtonEvents {
    return [self _delays: _NSGestureRecognizerDelaysOtherMouseButtonEvents];
}

- (void) setDelaysOtherMouseButtonEvents: (BOOL) delays {
    [self _setDelays: _NSGestureRecognizerDelaysOtherMouseButtonEvents to: delays];
}

- (BOOL) delaysKeyEvents {
    return [self _delays: _NSGestureRecognizerDelaysKeyEvents];
}

- (void) setDelaysKeyEvents: (BOOL) delays {
    [self _setDelays: _NSGestureRecognizerDelaysKeyEvents to: delays];
}

- (BOOL) delaysMagnificationEvents {
    return [self _delays: _NSGestureRecognizerDelaysMagnificationEvents];
}

- (void) setDelaysMagnificationEvents: (BOOL) delays {
    [self _setDelays: _NSGestureRecognizerDelaysMagnificationEvents to: delays];
}

- (BOOL) delaysRotationEvents {
    return [self _delays: _NSGestureRecognizerDelaysRotationEvents];
}

- (void) setDelaysRotationEvents: (BOOL) delays {
    [self _setDelays: _NSGestureRecognizerDelaysRotationEvents to: delays];
}

- (NSString *) name {
    return _name;
}

- (void) setName: (NSString *) name {
    name = [name copy];
    [_name release];
    _name = name;
}

- (NSEventModifierFlags) modifierFlags {
    return [_lastEvent modifierFlags];
}

- (NSTouchTypeMask) allowedTouchTypes {
    return _allowedTouchTypes;
}

- (void) setAllowedTouchTypes: (NSTouchTypeMask) types {
    _allowedTouchTypes = types;
}

// Without failure requirements, any two recognizers may prevent each other
// and none waits for another to fail.
- (BOOL) canPreventGestureRecognizer: (NSGestureRecognizer *) preventedGestureRecognizer {
    return YES;
}

- (BOOL) canBePreventedByGestureRecognizer: (NSGestureRecognizer *) preventingGestureRecognizer {
    return YES;
}

- (BOOL) shouldRequireFailureOfGestureRecognizer: (NSGestureRecognizer *) otherGestureRecognizer {
    return NO;
}

- (BOOL) shouldBeRequiredToFailByGestureRecognizer: (NSGestureRecognizer *) otherGestureRecognizer {
    return NO;
}

- (NSPoint) locationInView: (NSView *) view {
    NSPoint location = [_lastEvent locationInWindow];
    return view ? [view convertPoint: location fromView: nil] : location;
}

// AppKit asks once at the beginning of a stream. A veto excludes the
// recognizer from the rest of that stream, including delegate arbitration.
- (BOOL) _lbAskForStream: (NSEvent *) event {
    return _enabled && _state != NSGestureRecognizerStateFailed &&
        (![_delegate respondsToSelector: @selector(gestureRecognizer:shouldAttemptToRecognizeWithEvent:)] ||
         [_delegate gestureRecognizer: self shouldAttemptToRecognizeWithEvent: event]) && _enabled;
}

- (void) _lbPreparePrimaryPress: (NSEvent *) event {
    _LBGestureDelivery *delivery = LBDelivery(self, YES);
    delivery->primary = NO;
    delivery->primary = [self _lbAskForStream: event];
}

- (BOOL) _lbParticipatesInPrimary {
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    return delivery && delivery->primary;
}

- (BOOL) _lbAdmitsEvent: (NSEvent *) event {
    _LBGestureDelivery *delivery = LBDelivery(self, YES);
    NSEventType type = [event type];
    switch (type) {
    case NSLeftMouseDown: case NSLeftMouseDragged: case NSLeftMouseUp: {
        BOOL accepted = delivery->primary;
        if (type == NSLeftMouseUp) delivery->primary = NO;
        return accepted;
    }
    case NSRightMouseDown: case NSRightMouseDragged: case NSRightMouseUp:
    case NSOtherMouseDown: case NSOtherMouseDragged: case NSOtherMouseUp: {
        NSInteger button = (type == NSRightMouseDown || type == NSRightMouseDragged || type == NSRightMouseUp)
            ? 1 : MAX(2, [event buttonNumber]);
        if (type == NSRightMouseDown || type == NSOtherMouseDown) {
            [delivery->otherButtons removeIndex: button];
            if (![self _lbAskForStream: event]) return NO;
            if (!delivery->otherButtons) delivery->otherButtons = [NSMutableIndexSet new];
            [delivery->otherButtons addIndex: button];
            return YES;
        }
        BOOL accepted = [delivery->otherButtons containsIndex: button];
        if (type == NSRightMouseUp || type == NSOtherMouseUp)
            [delivery->otherButtons removeIndex: button];
        return accepted;
    }
    case NSEventTypeMagnify: case NSEventTypeRotate: {
        // MayBegin and the following Began share a decision. A new Began
        // also starts cleanly when the old view missed the final phase.
        enum { Asked = 1, Accepted = 2, Tentative = 4 };
        unsigned char *stream = type == NSEventTypeMagnify ? &delivery->magnify : &delivery->rotate;
        NSEventPhase phase = [event phase];
        if (phase == NSEventPhaseNone) {
            *stream = 0;
            return [self _lbAskForStream: event];
        }
        if ((phase & NSEventPhaseMayBegin) ||
            ((phase & NSEventPhaseBegan) && !(*stream & Tentative))) {
            *stream = Asked | ((phase & NSEventPhaseMayBegin) ? Tentative : 0);
            if ([self _lbAskForStream: event] && (*stream & Asked)) *stream |= Accepted;
        }
        if (phase & NSEventPhaseBegan) *stream &= ~Tentative;
        BOOL accepted = (*stream & Accepted) != 0;
        if (phase & (NSEventPhaseEnded | NSEventPhaseCancelled)) *stream = 0;
        return accepted;
    }
    default:
        return [self _lbAskForStream: event];
    }
}

// Called by NSWindow: returns NO when the recognizer does not take the event.
- (BOOL) _receiveEvent: (NSEvent *) event {
    BOOL available = _enabled && _state != NSGestureRecognizerStateFailed;
    BOOL accepts = available && [self _lbAdmitsEvent: event];
    // Distinguish a dormant recognizer, a delegate veto and a recognizer
    // that accepted the event without changing state. Never re-call a delegate.
    static int tracing = -1;
    if (tracing < 0) tracing = getenv("LB_MANUAL_TRACE") != NULL;
    if (tracing && ([event type] == NSLeftMouseDown || [event type] == NSLeftMouseUp)) {
        fprintf(stderr, "LB_APP_ATTEMPT w=%ld received=%.0f type=%ld view=%s recognizer=%s state=%ld available=%d accepted=%d action=%s\n",
                (long)[event windowNumber], [event timestamp] * 1e9, (long)[event type],
                _view ? object_getClassName(_view) : "-", object_getClassName(self),
                (long)_state, (int)available, (int)accepts, _action ? sel_getName(_action) : "-");
    }
    if (!accepts) return NO;
    _LBGestureDelivery *delivery = LBDelivery(self, NO);
    if (delivery && [delivery->failureContext awaitsDiscreteRecognition: self] &&
        ([event type] == NSLeftMouseDragged || [event type] == NSLeftMouseUp))
        return YES;
    [event retain];
    [_lastEvent release];
    _lastEvent = event;

    switch ([event type]) {
    case NSEventTypeLeftMouseDown: [self mouseDown: event]; break;
    case NSEventTypeRightMouseDown: [self rightMouseDown: event]; break;
    case NSEventTypeOtherMouseDown: [self otherMouseDown: event]; break;
    case NSEventTypeLeftMouseUp: [self mouseUp: event]; break;
    case NSEventTypeRightMouseUp: [self rightMouseUp: event]; break;
    case NSEventTypeOtherMouseUp: [self otherMouseUp: event]; break;
    case NSEventTypeLeftMouseDragged: [self mouseDragged: event]; break;
    case NSEventTypeRightMouseDragged: [self rightMouseDragged: event]; break;
    case NSEventTypeOtherMouseDragged: [self otherMouseDragged: event]; break;
    case NSEventTypeMagnify: [self magnifyWithEvent: event]; break;
    case NSEventTypeRotate: [self rotateWithEvent: event]; break;
    case NSEventTypeTabletPoint: [self tabletPoint: event]; break;
    default: return NO;
    }
    return YES;
}

// Subclasses override the ones they recognize.
- (void) mouseDown: (NSEvent *) event {}
- (void) rightMouseDown: (NSEvent *) event {}
- (void) otherMouseDown: (NSEvent *) event {}
- (void) mouseUp: (NSEvent *) event {}
- (void) rightMouseUp: (NSEvent *) event {}
- (void) otherMouseUp: (NSEvent *) event {}
- (void) mouseDragged: (NSEvent *) event {}
- (void) rightMouseDragged: (NSEvent *) event {}
- (void) otherMouseDragged: (NSEvent *) event {}
- (void) magnifyWithEvent: (NSEvent *) event {}
- (void) rotateWithEvent: (NSEvent *) event {}
- (void) mouseCancelled: (NSEvent *) event { LBForgetStreams(self); }
- (void) keyDown: (NSEvent *) event {}
- (void) keyUp: (NSEvent *) event {}
- (void) flagsChanged: (NSEvent *) event {}
- (void) tabletPoint: (NSEvent *) event {}
- (void) pressureChangeWithEvent: (NSEvent *) event {}
- (void) touchesBeganWithEvent: (NSEvent *) event {}
- (void) touchesMovedWithEvent: (NSEvent *) event {}
- (void) touchesEndedWithEvent: (NSEvent *) event {}
- (void) touchesCancelledWithEvent: (NSEvent *) event {}

@end

@implementation NSRotationGestureRecognizer

+ (unsigned int) _defaultDelayedEvents {
    return _NSGestureRecognizerDelaysRotationEvents;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)aSelector
{
    return [NSMethodSignature signatureWithObjCTypes: "v@:"];
}

- (void)forwardInvocation:(NSInvocation *)anInvocation
{
    NSLog(@"Stub called: %@ in %@", NSStringFromSelector([anInvocation selector]), [self class]);
}

@end

@implementation NSMagnificationGestureRecognizer

+ (unsigned int) _defaultDelayedEvents {
    return _NSGestureRecognizerDelaysMagnificationEvents;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)aSelector
{
    return [NSMethodSignature signatureWithObjCTypes: "v@:"];
}

- (void)forwardInvocation:(NSInvocation *)anInvocation
{
    NSLog(@"Stub called: %@ in %@", NSStringFromSelector([anInvocation selector]), [self class]);
}

@end
