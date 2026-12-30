// LogicBridge: performSelector:withObject:afterDelay: lets go of its object when it is done (R581).
// Foundation makes the timer of a delayed message with the delay as its interval too, so the timer repeats; after the first time it is only taken out
// of its modes. Its entry in the run loop's list stays, and with it the receiver and the argument - for good, unless the same message to the same
// object is cancelled or sent again later (cancelling goes through the whole list, too, which grew with every message). A window that had checked
// its toolbar half a second after a click was never freed, with all its bitmaps: more than 300 MB for each song that had been closed.
// Here the timer has no interval: it goes off once, and is invalidated by CoreFoundation after it. Everything else, the layout of the entry included
// (the cancelling methods read it), is as Foundation has it. LB_NO_DELAYED_ONCE=1: off.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <libkern/OSAtomic.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { id object; SEL selector; id argument; CFRunLoopTimerRef timer; NSArray *modes; int retainCount; NSMutableArray *allTimers; } LBPerformer;
static ptrdiff_t sList;

static const void *keep(const void *info) {
    OSAtomicIncrement32(&((LBPerformer *) info)->retainCount);
    return info;
}
static void drop(const void *info) {
    LBPerformer *p = (LBPerformer *) info;
    if (OSAtomicDecrement32(&p->retainCount) > 0) return;
    [p->modes release];
    [p->object release];
    [p->argument release];
    @synchronized(p->allTimers) { [p->allTimers removeObjectIdenticalTo: (id) p->timer]; }
    [p->allTimers release];
    free(p);
}
static CFStringRef describe(const void *info) { return CFSTR("NSDelayedPerformer"); }
static void fire(CFRunLoopTimerRef timer, void *info) {
    LBPerformer *p = (LBPerformer *) info;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    ((void (*)(id, SEL, id)) objc_msgSend)(p->object, p->selector, p->argument);
    [pool drain];
}
static void performLater(id self, SEL cmd, SEL selector, id argument, NSTimeInterval delay, NSArray *modes) {
    NSRunLoop *here = [NSRunLoop currentRunLoop];
    CFRunLoopRef loop = [here getCFRunLoop];
    NSMutableArray *list = *(NSMutableArray **) ((char *) (void *) here + sList);
    LBPerformer *p = malloc(sizeof *p);
    *p = (LBPerformer) {.object = [self retain], .selector = selector, .argument = [argument retain], .modes = [modes copy], .retainCount = 1, .allTimers = [list retain]};
    CFRunLoopTimerContext context = {0, p, keep, drop, describe};
    CFRunLoopTimerRef timer = p->timer = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0, fire, &context);
    @synchronized(list) {
        [list addObject: (id) timer];
        for (NSString *mode in modes) CFRunLoopAddTimer(loop, timer, (CFStringRef) mode);
    }
    drop(p);
    CFRelease(timer);
}
__attribute__((constructor)) static void install(void) {
    if (getenv("LB_NO_DELAYED_ONCE")) return;
    Method m = class_getInstanceMethod(objc_getClass("NSObject"), @selector(performSelector:withObject:afterDelay:inModes:));
    Ivar v = class_getInstanceVariable(objc_getClass("NSRunLoop"), "_perft");
    if (m == NULL || v == NULL) { fprintf(stderr, "LB_DELAYED not installed\n"); return; }
    sList = ivar_getOffset(v);
    method_setImplementation(m, (IMP) performLater);
}
