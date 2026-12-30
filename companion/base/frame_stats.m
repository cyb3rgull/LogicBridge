// LogicBridge R525 diagnostic, off unless LB_FRAME_STATS=1: where a real application's interaction cadence is lost.
// Per one-second window with input activity it reports, on the main thread: pointer drag/move/scroll events handed
// out by -nextEventMatchingMask:untilDate:inMode:dequeue: (main loop and tracking loops alike), receive calls that
// returned nil, view invalidations (-setNeedsDisplay:, -setNeedsDisplayInRect:), CALayerContext render requests
// (-startTimerIfNeeded) and composited renders (-render) with their largest interval. Repeating NSTimers of at most
// 100 ms and display links are listed once each with interval and selector. Fixed storage, no per-event I/O.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static mach_timebase_info_data_t tb;
static double nowMs(void) { return (double) mach_absolute_time() * tb.numer / tb.denom / 1e6; }

typedef struct {
    double start;
    unsigned drags, moves, scrolls, nils, invalidations, requests, renders, renderTimer, calls, sendDrags, sendEvents;
    double lastDrag, dragGapMax, lastRender, renderGapMax, receiveMs, renderMs;
} Window;
static Window w;
static unsigned windows;

static IMP myNext;
extern unsigned LBHIDisplayPolls, LBHIDisplayPasses, LBPresentationReads, LBPresentationReadCaptures;
static unsigned lastReads, lastReadCaptures;
static unsigned lastPolls, lastPasses;
static unsigned beats;
static void flushWindow(double t) {
    if (beats < 40 && (beats++ % 5 == 0)) {
        id app = [NSClassFromString(@"NSApplication") performSelector: sel_registerName("sharedApplication")];
        Method m = app ? class_getInstanceMethod(object_getClass(app), sel_registerName("nextEventMatchingMask:untilDate:inMode:dequeue:")) : NULL;
        fprintf(stderr, "LB_FRAME_STATS beat app=%s next_hooked=%d calls=%u send_events=%u send_drags=%u renders=%u\n",
                app ? class_getName(object_getClass(app)) : "nil", m && method_getImplementation(m) == myNext, w.calls,
                w.sendEvents, w.sendDrags, w.renders);
    }
    unsigned polls = LBHIDisplayPolls - lastPolls, passes = LBHIDisplayPasses - lastPasses;
    lastPolls = LBHIDisplayPolls; lastPasses = LBHIDisplayPasses;
    unsigned reads = LBPresentationReads - lastReads, readCaptures = LBPresentationReadCaptures - lastReadCaptures;
    lastReads = LBPresentationReads; lastReadCaptures = LBPresentationReadCaptures;
    if ((w.drags + w.moves + w.scrolls + w.sendDrags > 0 || w.invalidations > 0 || reads > 0) && windows < 400) {
        ++windows;
        fprintf(stderr, "LB_FRAME_STATS t=%.0f span=%.0f drags=%u moves=%u scrolls=%u nil_receives=%u receive_ms=%.1f "
                "invalidations=%u ca_requests=%u renders=%u render_ms=%.1f render_gap_max=%.1f drag_gap_max=%.1f "
                "window_send_drags=%u calls=%u hi_polls=%u hi_passes=%u presentation_reads=%u read_captures=%u\n",
                w.start, t - w.start, w.drags, w.moves, w.scrolls, w.nils, w.receiveMs, w.invalidations, w.requests,
                w.renders, w.renderMs, w.renderGapMax, w.dragGapMax, w.sendDrags, w.calls, polls, passes, reads, readCaptures);
    }
    memset(&w, 0, sizeof w);
    w.start = t;
}
static inline void tick(double t) {
    if (w.start == 0) w.start = t;
    else if (t - w.start >= 1000) flushWindow(t);
}

static id (*origNext)(id, SEL, unsigned long long, id, id, signed char);
static id nextEvent(id self, SEL cmd, unsigned long long mask, id until, id mode, signed char dequeue) {
    double t0 = nowMs();
    id event = origNext(self, cmd, mask, until, mode, dequeue);
    ++w.calls;
    if (![NSThread isMainThread]) return event;
    double t = nowMs();
    tick(t);
    w.receiveMs += t - t0;
    if (event == nil) { ++w.nils; return event; }
    if (!dequeue) return event;
    long type = ((long (*)(id, SEL)) objc_msgSend)(event, sel_registerName("type"));
    if (type == 6 || type == 7 || type == 27) { // left/right/other mouse dragged
        ++w.drags;
        if (w.lastDrag > 0 && t - w.lastDrag > w.dragGapMax) w.dragGapMax = t - w.lastDrag;
        w.lastDrag = t;
    } else if (type == 5) ++w.moves;
    else if (type == 22) ++w.scrolls;
    return event;
}

static void (*origWinSend)(id, SEL, id);
static void winSend(id self, SEL cmd, id event) {
    if ([NSThread isMainThread]) {
        double t = nowMs();
        tick(t);
        ++w.sendEvents;
        long type = ((long (*)(id, SEL)) objc_msgSend)(event, sel_registerName("type"));
        if (type == 6 || type == 7 || type == 27) ++w.sendDrags;
    }
    origWinSend(self, cmd, event);
}

static void (*origNeeds)(id, SEL, signed char);
static void needsDisplay(id self, SEL cmd, signed char flag) {
    if (flag && [NSThread isMainThread]) ++w.invalidations;
    origNeeds(self, cmd, flag);
}
typedef struct { double x, y, wd, ht; } LBRect;
static void (*origNeedsRect)(id, SEL, LBRect);
static void needsDisplayRect(id self, SEL cmd, LBRect r) {
    if ([NSThread isMainThread]) ++w.invalidations;
    origNeedsRect(self, cmd, r);
}

static void (*origStart)(id, SEL);
static void startTimer(id self, SEL cmd) {
    if ([NSThread isMainThread]) ++w.requests;
    origStart(self, cmd);
}
static void (*origRender)(id, SEL);
static void render(id self, SEL cmd) {
    double t0 = nowMs();
    origRender(self, cmd);
    double t = nowMs();
    if ([NSThread isMainThread]) tick(t);
    ++w.renders;
    w.renderMs += t - t0;
    if (w.lastRender > 0 && t - w.lastRender > w.renderGapMax && w.invalidations) w.renderGapMax = t - w.lastRender;
    w.lastRender = t;
}

static unsigned timersListed;
static void noteTimer(double interval, SEL selector, BOOL repeats, const char *how) {
    if (!repeats || interval <= 0 || interval > 0.1 || timersListed >= 64) return;
    static struct { long ms10; SEL sel; } seen[64];
    long key = (long) (interval * 10000 + 0.5);
    for (unsigned i = 0; i < timersListed; ++i)
        if (seen[i].ms10 == key && seen[i].sel == selector) return;
    seen[timersListed].ms10 = key;
    seen[timersListed++].sel = selector;
    fprintf(stderr, "LB_FRAME_STATS timer interval_ms=%.2f selector=%s via=%s\n", interval * 1000,
            selector ? sel_getName(selector) : "?", how);
}
static id (*origScheduled)(id, SEL, double, id, SEL, id, signed char);
static id scheduled(id self, SEL cmd, double interval, id target, SEL selector, id info, signed char repeats) {
    noteTimer(interval, selector, repeats, "scheduled");
    return origScheduled(self, cmd, interval, target, selector, info, repeats);
}
static id (*origTimerWith)(id, SEL, double, id, SEL, id, signed char);
static id timerWith(id self, SEL cmd, double interval, id target, SEL selector, id info, signed char repeats) {
    noteTimer(interval, selector, repeats, "timerWith");
    return origTimerWith(self, cmd, interval, target, selector, info, repeats);
}
static id (*origInitFire)(id, SEL, id, double, id, SEL, id, signed char);
static id initFire(id self, SEL cmd, id date, double interval, id target, SEL selector, id info, signed char repeats) {
    noteTimer(interval, selector, repeats, "initWithFireDate");
    return origInitFire(self, cmd, date, interval, target, selector, info, repeats);
}
static id (*origLinkWith)(id, SEL, id, SEL);
static id linkWith(id self, SEL cmd, id target, SEL selector) {
    fprintf(stderr, "LB_FRAME_STATS display_link class=%s selector=%s\n", class_getName(object_getClass(self)),
            selector ? sel_getName(selector) : "?");
    return origLinkWith(self, cmd, target, selector);
}
static id (*origViewLink)(id, SEL, id, SEL);
static id viewLink(id self, SEL cmd, id target, SEL selector) {
    fprintf(stderr, "LB_FRAME_STATS view_display_link selector=%s\n", selector ? sel_getName(selector) : "?");
    return origViewLink(self, cmd, target, selector);
}
static void (*origPreferred)(id, SEL, long);
static void preferred(id self, SEL cmd, long fps) {
    fprintf(stderr, "LB_FRAME_STATS display_link preferredFramesPerSecond=%ld\n", fps);
    origPreferred(self, cmd, fps);
}

static BOOL hook(Class cls, BOOL meta, const char *name, const char *prefix, IMP replacement, IMP *original) {
    Class target = meta ? object_getClass((id) cls) : cls;
    Method m = target ? class_getInstanceMethod(target, sel_registerName(name)) : NULL;
    if (!m || strncmp(method_getTypeEncoding(m), prefix, strlen(prefix)) != 0) {
        fprintf(stderr, "LB_FRAME_STATS unavailable %s%s %s\n", meta ? "+" : "-", name, m ? method_getTypeEncoding(m) : "missing");
        return NO;
    }
    *original = method_setImplementation(m, replacement);
    return YES;
}

__attribute__((constructor)) static void installFrameStats(void) {
    if (getenv("LB_FRAME_STATS") == NULL) return;
    mach_timebase_info(&tb);
    Class app = objc_getClass("NSApplication"), view = objc_getClass("NSView"), timer = objc_getClass("NSTimer");
    Class ctx = objc_getClass("CALayerContext"), link = objc_getClass("CADisplayLink");
    hook(app, NO, "nextEventMatchingMask:untilDate:inMode:dequeue:", "@", (IMP) nextEvent, (IMP *) &origNext);
    myNext = (IMP) nextEvent;
    hook(objc_getClass("NSWindow"), NO, "sendEvent:", "v24@0:8@16", (IMP) winSend, (IMP *) &origWinSend);
    hook(view, NO, "setNeedsDisplay:", "v", (IMP) needsDisplay, (IMP *) &origNeeds);
    hook(view, NO, "setNeedsDisplayInRect:", "v48@0:8{", (IMP) needsDisplayRect, (IMP *) &origNeedsRect);
    hook(ctx, NO, "startTimerIfNeeded", "v16@0:8", (IMP) startTimer, (IMP *) &origStart);
    hook(ctx, NO, "render", "v16@0:8", (IMP) render, (IMP *) &origRender);
    hook(timer, YES, "scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:", "@", (IMP) scheduled, (IMP *) &origScheduled);
    hook(timer, YES, "timerWithTimeInterval:target:selector:userInfo:repeats:", "@", (IMP) timerWith, (IMP *) &origTimerWith);
    hook(timer, NO, "initWithFireDate:interval:target:selector:userInfo:repeats:", "@", (IMP) initFire, (IMP *) &origInitFire);
    hook(link, YES, "displayLinkWithTarget:selector:", "@", (IMP) linkWith, (IMP *) &origLinkWith);
    hook(link, NO, "setPreferredFramesPerSecond:", "v", (IMP) preferred, (IMP *) &origPreferred);
    hook(view, NO, "displayLinkWithTarget:selector:", "@", (IMP) viewLink, (IMP *) &origViewLink);
    fprintf(stderr, "LB_FRAME_STATS installed\n");
}
