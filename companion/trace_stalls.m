// LogicBridge diagnostic: LB_TRACE_STALLS=<ms> prints every stretch the main thread works without waiting for that long, with
// the time spent in events, window display, layer rendering and timers (nested parts are taken out of the outer one).
// LB_TRACE_LOOP=<ms, default 0.3>: every time the main thread wakes and works that long, one line "LB_LOOP <woke at, ms> <worked ms>:" with its
// parts in the order they began, each "<name>[<event type>/<ms since the host got the event>]@<ms after the wake>+<ms it took>" (nested parts follow the
// outer one). The clock is the host's (LB_FRAME, LB_INPUT, LB_SAMPLE_FOCUS), so the lines of a run can be laid side by side (r559/timeline.py).
#import <objc/runtime.h>
#import <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
enum { kEvent, kDisplay, kRender, kTimer, kPerform, kParts };
static const char *kNames[kParts] = { "event", "display", "render", "timer", "delayed" };
static double sPart[kParts], sChild, sBusySince, sLimit, sLongTimer;
static IMP sOld[kParts];
static long sEventType; static double sEventAge;
static int sLoop, sSegs; static double sLoopLimit;
static struct { char what; long type; float at, took, age; } sSeg[96];
static double LBMs(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
#define LB_TIMED(part, call) do { \
    if (!pthread_main_np()) { call; break; } \
    double outer = sChild, begin = LBMs(); sChild = 0; int seg = -1; \
    if (sLoop && sBusySince > 0 && sSegs < 96) { seg = sSegs++; sSeg[seg].what = part; sSeg[seg].type = part == kEvent ? sEventType : -1; sSeg[seg].at = begin - sBusySince; sSeg[seg].age = part == kEvent ? sEventAge : -1; sSeg[seg].took = -1; } \
    @try { call; } @finally { double all = LBMs() - begin; sPart[part] += all - sChild; sChild = outer + all; if (part == kTimer && all > sLongTimer) sLongTimer = all; if (seg >= 0) sSeg[seg].took = all; } \
} while (0)
static void LBEvent(id self, SEL cmd, id event) {
    if (pthread_main_np()) {
        sEventType = ((long (*)(id, SEL)) class_getMethodImplementation(object_getClass(event), sel_registerName("type")))(event, sel_registerName("type"));
        double stamp = ((double (*)(id, SEL)) class_getMethodImplementation(object_getClass(event), sel_registerName("timestamp")))(event, sel_registerName("timestamp")) * 1e3;
        sEventAge = stamp > 0 && LBMs() - stamp < 60000 && LBMs() >= stamp ? LBMs() - stamp : -1;
    }
    LB_TIMED(kEvent, ((void (*)(id, SEL, id)) sOld[kEvent])(self, cmd, event));
}
static void LBDisplay(id self, SEL cmd) { LB_TIMED(kDisplay, ((void (*)(id, SEL)) sOld[kDisplay])(self, cmd)); }
static void LBRender(id self, SEL cmd, id layer) { LB_TIMED(kRender, ((void (*)(id, SEL, id)) sOld[kRender])(self, cmd, layer)); }
static void LBTimer(id self, SEL cmd) { LB_TIMED(kTimer, ((void (*)(id, SEL)) sOld[kTimer])(self, cmd)); }
static void LBObserve(CFRunLoopObserverRef o, CFRunLoopActivity activity, void *info) {
    double now = LBMs();
    if (activity == kCFRunLoopAfterWaiting) { sBusySince = now; memset(sPart, 0, sizeof(sPart)); sLongTimer = 0; sEventType = -1; sSegs = 0; return; }
    if (sLoop && sBusySince > 0 && now - sBusySince >= sLoopLimit) {
        char line[4096]; int n = snprintf(line, sizeof(line), "LB_LOOP %.2f %.2f:", sBusySince, now - sBusySince);
        for (int i = 0; i < sSegs && n < 4000; i++) {
            n += snprintf(line + n, sizeof(line) - n, " %s", kNames[(int) sSeg[i].what]);
            if (sSeg[i].what == kEvent) n += snprintf(line + n, sizeof(line) - n, "[%ld/%.1f]", sSeg[i].type, sSeg[i].age);
            n += snprintf(line + n, sizeof(line) - n, "@%.2f+%.2f", sSeg[i].at, sSeg[i].took);
        }
        fprintf(stderr, "%s\n", line);
    }
    if (sLimit > 0 && sBusySince > 0 && now - sBusySince >= sLimit) {
        double rest = now - sBusySince;
        for (int i = 0; i < kPerform; i++) rest -= sPart[i];
        fprintf(stderr, "LB_STALL %.0f ms at %.0f:", now - sBusySince, sBusySince);
        for (int i = 0; i < kPerform; i++) fprintf(stderr, " %s %.0f", kNames[i], sPart[i]);
        fprintf(stderr, " other %.0f (last event type %ld, longest timer %.0f)\n", rest, sEventType, sLongTimer);
    }
    sBusySince = 0;
}
static void LBHook(const char *cls, const char *sel, int part, IMP with) {
    Class c = objc_getClass(cls);
    Method m = c ? class_getInstanceMethod(c, sel_registerName(sel)) : NULL;
    if (m == NULL) { fprintf(stderr, "LB_STALL no -[%s %s]\n", cls, sel); return; }
    sOld[part] = method_setImplementation(m, with);
}
__attribute__((constructor)) static void LBInstallStallTrace(void) {
    const char *limit = getenv("LB_TRACE_STALLS"), *loop = getenv("LB_TRACE_LOOP");
    if (limit == NULL && loop == NULL) return;
    sLimit = limit == NULL ? 0 : atof(limit) > 0 ? atof(limit) : 40;
    if (loop != NULL) { sLoop = 1; sLoopLimit = atof(loop) > 0 ? atof(loop) : 0.3; }
    CFRunLoopObserverRef o = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopAfterWaiting, true, 0, LBObserve, NULL);
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
    LBHook("NSApplication", "sendEvent:", kEvent, (IMP) LBEvent);
    LBHook("NSApplication", "_displayAllWindowsIfNeeded", kDisplay, (IMP) LBDisplay);
    LBHook("CALayerContext", "renderLayer:", kRender, (IMP) LBRender);
    LBHook("__NSCFTimer", "fire", kTimer, (IMP) LBTimer);
}
