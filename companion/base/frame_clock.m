// LogicBridge R525: steady frame clock for CALayerContext.
//
// QuartzCore's CALayerContext renders a window's layer tree from a repeating NSTimer of 1/60 s. After every frame
// in which no new render request arrived during rendering, -timer: invalidates that timer, and the next request
// (-startTimerIfNeeded) creates a fresh timer whose first fire is one full period later. Under continuous input the
// frame clock therefore restarts at the time of each request: when requests arrive once per period (a 60 Hz
// pointer, a 60 Hz model change) the new timer's first fire coincides with the next request, two requests are
// coalesced into each frame and the visible update rate locks to 30 Hz, with up to a period of extra latency.
// The interval is also fixed at 60 Hz regardless of the display.
//
// This keeps the public contract of the context (render only when requested or while animations, Metal or
// asynchronous OpenGL layers need frames; nothing for a hidden context) and changes only the clock:
//  - the timer runs at the refresh rate of the main display (CGDisplayModeGetRefreshRate, 30..240 Hz; override
//    LB_CA_FRAME_RATE for tests), and a request arriving with no timer is served at once rather than a period later;
//  - after an idle frame the clock keeps running on the same grid for a short grace period (LB_CA_FRAME_GRACE_MS,
//    default 500 ms) without rendering, so requests arriving during interaction are served on a steady grid; it
//    stops after the grace period exactly as before.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { unsigned idle; BOOL kept; } LBFrameState;

static void (*origTimer)(id, SEL, id);
static void (*origStart)(id, SEL);
static ptrdiff_t timerOffset, requestedOffset, hiddenOffset;
static double frameInterval = 1.0 / 60.0;
static unsigned graceTicks = 30;
static char stateKey;
static SEL timerSel;

static inline id *timerSlot(id self) { return (id *) ((char *) (__bridge void *) self + timerOffset); }
static inline BOOL *requestedSlot(id self) { return (BOOL *) ((char *) (__bridge void *) self + requestedOffset); }
static inline BOOL *hiddenSlot(id self) { return (BOOL *) ((char *) (__bridge void *) self + hiddenOffset); }

static LBFrameState *stateFor(id self) {
    NSMutableData *data = objc_getAssociatedObject(self, &stateKey);
    if (data == nil) {
        data = [NSMutableData dataWithLength: sizeof(LBFrameState)];
        objc_setAssociatedObject(self, &stateKey, data, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return (LBFrameState *) [data mutableBytes];
}

// Same run loop modes as QuartzCore's own timer.
static void scheduleTimer(id self, NSDate *fireDate) {
    NSTimer *timer = [[NSTimer alloc] initWithFireDate: fireDate interval: frameInterval target: self
                                              selector: timerSel userInfo: nil repeats: YES];
    NSRunLoop *loop = [NSRunLoop mainRunLoop];
    [loop addTimer: timer forMode: NSDefaultRunLoopMode];
    [loop addTimer: timer forMode: NSRunLoopCommonModes];
    [loop addTimer: timer forMode: @"NSModalPanelRunLoopMode"];
    *timerSlot(self) = timer; // the context owns the +1 reference, as with its own timer
}

static void stopTimer(id self) {
    id timer = *timerSlot(self);
    *requestedSlot(self) = NO;
    [timer invalidate];
    [timer release];
    *timerSlot(self) = nil;
}

// The display mode is read on the first frame request rather than at load, when no display may be set up yet.
static void ensureRate(void) {
    static BOOL done;
    if (done) return;
    done = YES;
    double rate = 0;
    const char *forced = getenv("LB_CA_FRAME_RATE");
    if (forced != NULL) rate = atof(forced);
    if (!(rate > 0)) {
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(CGMainDisplayID());
        if (mode != NULL) { rate = CGDisplayModeGetRefreshRate(mode); CGDisplayModeRelease(mode); }
    }
    if (!(rate > 0) || !isfinite(rate)) rate = 60;
    rate = fmin(fmax(rate, 30), 240);
    frameInterval = 1.0 / rate;
    double grace = 500;
    const char *graceText = getenv("LB_CA_FRAME_GRACE_MS");
    if (graceText != NULL) grace = fmax(atof(graceText), 0);
    graceTicks = (unsigned) ceil(grace / 1000.0 / frameInterval);
    if (graceTicks == 0) graceTicks = 1;
    fprintf(stderr, "LB_FRAME_CLOCK rate=%.3f Hz grace=%u ticks\n", rate, graceTicks);
}

static void startTimerIfNeeded(id self, SEL cmd) {
    if (![NSThread isMainThread] || *timerSlot(self) != nil) {
        origStart(self, cmd); // posts itself to the main thread, or records the request for the running clock
        if ([NSThread isMainThread]) stateFor(self)->idle = 0;
        return;
    }
    ensureRate();
    *requestedSlot(self) = YES;
    LBFrameState *state = stateFor(self);
    state->idle = 0;
    state->kept = NO;
    scheduleTimer(self, [NSDate date]);
}

static void timerFired(id self, SEL cmd, id timer) {
    if (*hiddenSlot(self) || timer != *timerSlot(self)) { origTimer(self, cmd, timer); return; }
    LBFrameState *state = stateFor(self);
    if (!*requestedSlot(self) && state->kept) {
        // grace period: nothing requested and no frame-driving layer (else the context would not have stopped)
        if (++state->idle >= graceTicks) {
            state->kept = NO;
            stopTimer(self);
        }
        return;
    }
    NSTimeInterval fire = [[timer fireDate] timeIntervalSinceReferenceDate];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    double steps = fire < now ? ceil((now - fire) / frameInterval) : 1.0;
    NSDate *next = [NSDate dateWithTimeIntervalSinceReferenceDate: fire + fmax(steps, 1.0) * frameInterval];
    state->idle = 0;
    state->kept = NO;
    origTimer(self, cmd, timer);
    if (*timerSlot(self) == nil && !*hiddenSlot(self)) {
        // the context stopped its clock after this frame: keep it on the same grid for the grace period
        state->kept = YES;
        scheduleTimer(self, next);
    }
}

static BOOL ivarOffset(Class cls, const char *name, const char *type, ptrdiff_t *out) {
    Ivar ivar = class_getInstanceVariable(cls, name);
    const char *actual = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    BOOL scalarBool = type[0] == 'c' && (!strcmp(actual ?: "", "c") || !strcmp(actual ?: "", "B"));
    if (actual == NULL || (type[0] == '@' ? actual[0] != '@' : !scalarBool && strcmp(actual, type) != 0)) return NO;
    *out = ivar_getOffset(ivar);
    return YES;
}

__attribute__((constructor)) static void installFrameClock(void) {
    // R525: opt-in. Measured in real Logic, lazy presentation snapshots alone remove the 30 Hz limit; the clock
    // gave no measurable further gain, so it stays off unless LB_CA_FRAME_CLOCK=1.
    if (getenv("LB_CA_FRAME_CLOCK") == NULL || getenv("LB_CA_FRAME_CLOCK_OFF") != NULL) return;
    Class cls = objc_getClass("CALayerContext");
    timerSel = sel_registerName("timer:");
    Method timerMethod = cls ? class_getInstanceMethod(cls, timerSel) : NULL;
    Method startMethod = cls ? class_getInstanceMethod(cls, sel_registerName("startTimerIfNeeded")) : NULL;
    if (!timerMethod || !startMethod || strcmp(method_getTypeEncoding(timerMethod), "v24@0:8@16") != 0 ||
        strcmp(method_getTypeEncoding(startMethod), "v16@0:8") != 0 ||
        !ivarOffset(cls, "_timer", "@\"NSTimer\"", &timerOffset) ||
        !ivarOffset(cls, "_renderRequested", "c", &requestedOffset) ||
        !ivarOffset(cls, "_hidden", "c", &hiddenOffset)) {
        fprintf(stderr, "LB_FRAME_CLOCK incompatible CALayerContext, not installed\n");
        return;
    }
    origTimer = (void (*)(id, SEL, id)) method_getImplementation(timerMethod);
    origStart = (void (*)(id, SEL)) method_getImplementation(startMethod);
    method_setImplementation(timerMethod, (IMP) timerFired);
    method_setImplementation(startMethod, (IMP) startTimerIfNeeded);
    fprintf(stderr, "LB_FRAME_CLOCK installed\n");
}
