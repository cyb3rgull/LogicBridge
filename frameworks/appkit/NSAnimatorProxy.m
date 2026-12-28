/*
 Copyright (C) 2026 Lubos Dolezel

 Licensed under the MIT license, the same as the rest of this project.
*/
#import <AppKit/NSAnimatorProxy.h>
#import <AppKit/NSLayoutConstraint.h>
#import <Foundation/NSInvocation.h>
#import <Foundation/NSMethodSignature.h>

#import <AppKit/NSAnimationContext.h>
#import <Foundation/NSString.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#include <string.h>

@interface NSObject (LBAnimationParts)
- (id) animationForKey: (NSString *) key;
- (void) animationDidStart: (id) animation;
- (void) animationDidStop: (id) animation finished: (BOOL) finished;
@end

@implementation NSAnimatorProxy

+ (instancetype) animatorProxyForTarget: (id) target {
    NSAnimatorProxy *proxy = [self alloc];
    proxy->_target = [target retain];
    return [proxy autorelease];
}

- (void) dealloc {
    [_target release];
    [super dealloc];
}

- (id) animatorTarget {
    return _target;
}

- (NSMethodSignature *) methodSignatureForSelector: (SEL) selector {
    return [_target methodSignatureForSelector: selector];
}

// The value is set at once. An animation the target has for the property ("animations") still reports to its delegate that
// it started and, after its duration, that it ended: applications do the rest there (Logic closes its popovers in
// -animationDidStop:finished: of their fade).
- (void) forwardInvocation: (NSInvocation *) invocation {
    const char *name = sel_getName([invocation selector]);
    id animation = nil;

    if (strncmp(name, "set", 3) == 0 && name[3] != 0 && strchr(name, ':') == name + strlen(name) - 1 &&
        [_target respondsToSelector: @selector(animationForKey:)]) {
        NSString *key = [NSString stringWithFormat: @"%c%.*s", name[3] >= 'A' && name[3] <= 'Z' ? name[3] + 32 : name[3], (int) (strlen(name) - 5), name + 4];
        animation = [_target animationForKey: key];
    }
    [invocation invokeWithTarget: _target];

    if (![animation respondsToSelector: @selector(delegate)] || [animation delegate] == nil)
        return;
    id delegate = [animation delegate];
    double duration = [animation respondsToSelector: @selector(duration)] ? [(NSAnimationContext *) animation duration] : 0;
    if ([delegate respondsToSelector: @selector(animationDidStart:)])
        [delegate animationDidStart: animation];
    // Set again before the end, the earlier animation has not finished (a popover that is shown again while it fades out).
    id target = _target;
    const void *latest = (const char *) name + 1;
    objc_setAssociatedObject(target, latest, invocation, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([delegate respondsToSelector: @selector(animationDidStop:finished:)])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) ((duration > 0 ? duration : 0.25) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            BOOL finished = objc_getAssociatedObject(target, latest) == invocation;
            if (finished)
                objc_setAssociatedObject(target, latest, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if ([animation delegate] == delegate) // it was taken back in the meantime otherwise
                [delegate animationDidStop: animation finished: finished];
        });
}

- (BOOL) respondsToSelector: (SEL) selector {
    return [_target respondsToSelector: selector];
}

- (BOOL) isKindOfClass: (Class) cls {
    return [_target isKindOfClass: cls];
}

- (BOOL) isMemberOfClass: (Class) cls {
    return [_target isMemberOfClass: cls];
}

- (BOOL) conformsToProtocol: (Protocol *) protocol {
    return [_target conformsToProtocol: protocol];
}

- (NSUInteger) hash {
    return [_target hash];
}

- (NSString *) description {
    return [_target description];
}

@end

@implementation NSLayoutConstraint (NSAnimatablePropertyContainer)

- (instancetype) animator {
    return (id)[NSAnimatorProxy animatorProxyForTarget: self];
}

@end
