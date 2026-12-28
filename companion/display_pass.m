// LogicBridge: tells AppKit whether a window is displayed by the event loop, which composites all layer trees right after
// (-[NSApplication nextEventMatchingMask:...]: _displayAllWindowsIfNeeded, then +[CALayerContext _lbRenderAllPending]).
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
static int sDepth, sRendering;
extern void LBDeliverPan(void); // pan_begin.m
extern double CACurrentMediaTime(void);
static void (*sDisplayAll)(id, SEL);
__attribute__((visibility("default"))) signed char LBInEventLoopDisplay(void) { return sDepth > 0 && pthread_main_np(); }
// R555: while a divider or a window edge is dragged, one picture for each step. (The event loop comes by several times between two steps, and
// a layer tree's timer asks for frames of its own: what had been put off, lists and layouts that take turns, was drawn in two more pictures
// before the next step was looked at, 10 ms each.) 0: nothing is dragged, else another number after every step. LB_ALL_PASSES=1: as before.
static double sPassEnd;
static double sShownStep;
static BOOL sPassSkipped, sTimerWaited;
static signed char resizeStep(void) {
    static signed char (*step)(id, SEL);
    static int off = -1;
    if (off < 0) {
        Method m = class_getClassMethod(objc_getClass("NSView"), sel_registerName("_lbResizesLive"));
        step = m ? (signed char (*)(id, SEL)) method_getImplementation(m) : NULL;
        off = step == NULL || getenv("LB_ALL_PASSES") != NULL;
    }
    return off ? 0 : step(nil, NULL);
}
// R563: the same for the wheel with a modifier key (Logic's zoom): each notch is a step of its own, not a motion that goes on by itself. What the
// program put off at one notch (its own timer looks 30 times a second) was drawn in a picture of its own just before the next one, 6 ms at every
// second notch with an editor open. It comes with the picture of the next notch, or 30 ms later when there is none. LB_ALL_PASSES=1: as before.
static double wheelStep(void) {
    static int off = -1;
    if (off < 0) off = getenv("LB_ALL_PASSES") != NULL;
    if (off) return 0;
    id app = ((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSApplication"), sel_registerName("sharedApplication"));
    id event = app ? ((id (*)(id, SEL)) objc_msgSend)(app, sel_registerName("currentEvent")) : nil;
    if (event == nil || ((unsigned long (*)(id, SEL)) objc_msgSend)(event, sel_registerName("type")) != 22) return 0;
    if ((((unsigned long (*)(id, SEL)) objc_msgSend)(event, sel_registerName("modifierFlags")) & (1UL << 18 | 1UL << 19 | 1UL << 20)) == 0) return 0;
    return 1000 + ((double (*)(id, SEL)) objc_msgSend)(event, sel_registerName("timestamp"));
}
static double passStep(void) { signed char drag = resizeStep(); return drag != 0 ? drag : wheelStep(); }
static void lookAgain(CFRunLoopTimerRef t, void *info) { ((void (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSWindow"), sel_registerName("_lbDisplayAndShowAll")); }
static void passLater(void) { // (nobody else may come by after the last notch)
    static CFRunLoopTimerRef timer;
    if (timer == NULL) {
        timer = CFRunLoopTimerCreate(NULL, 1e300, 1e10, 0, 0, lookAgain, NULL);
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    }
    CFRunLoopTimerSetNextFireDate(timer, CFAbsoluteTimeGetCurrent() + 0.031 - (CACurrentMediaTime() - sPassEnd));
}
__attribute__((visibility("hidden"))) signed char LBTimerMayWait(void) { // (animation_walk.m) for the pass of the event loop
    if (!pthread_main_np() || sDepth > 0 || sRendering > 0 || resizeStep() == 0 || (sTimerWaited && CACurrentMediaTime() - sPassEnd >= 0.03)) return 0;
    sTimerWaited = YES;
    return 1;
}
// (-[NSWindow _lbDisplayAndShowAll]: a pass between two of the event loop, which are close to each other while one drags)
__attribute__((visibility("default"))) signed char LBDragPassMade(void) { return pthread_main_np() && resizeStep() != 0 && CACurrentMediaTime() - sPassEnd < 0.03; }
// LB_DRAG_STATS=1: every picture of a drag: when it began, how long the views and the layer trees took.
static int sStats = -1;
static double sStatBegin, sStatShown, sIdle, sIdleFrom;
#include <CoreFoundation/CoreFoundation.h>
static void idleSeen(CFRunLoopObserverRef o, CFRunLoopActivity what, void *info) {
    if (what == kCFRunLoopBeforeWaiting) sIdleFrom = CACurrentMediaTime();
    else if (sIdleFrom != 0) { sIdle += CACurrentMediaTime() - sIdleFrom; sIdleFrom = 0; }
}
// R564: a program that keeps its own time (Logic's idle timer, 30 times a second) takes up what a step of the divider changed only at its next tick: the
// divider ran ahead and the tracks above it followed up to 33 ms later, in jumps. While a divider is dragged that timer ticks once for every picture,
// before the views are drawn, so both are in the same one. LB_NO_TICK=1: as before.
static void (*sFire)(id, SEL);
static id sTickers[4]; // (the document's and the program's)
static int sTicking;
static BOOL valid(id timer) { return ((BOOL (*)(id, SEL)) objc_msgSend)(timer, sel_registerName("isValid")); }
static void LBTimerFire(id self, SEL cmd) {
    if (pthread_main_np() && sTicking == 0) {
        double every = ((double (*)(id, SEL)) objc_msgSend)(self, sel_registerName("timeInterval"));
        if (every >= 0.025 && every <= 0.05) {
            int place = -1;
            for (int i = 0; i < 4 && place != -2; i++) if (sTickers[i] == self) place = -2; else if (place < 0 && (sTickers[i] == nil || !valid(sTickers[i]))) place = i;
            if (place >= 0) {
                id old = sTickers[place]; sTickers[place] = ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("retain"));
                if (old) ((void (*)(id, SEL)) objc_msgSend)(old, sel_registerName("release"));
            }
        }
    }
    sFire(self, cmd);
}
// Logic lets its automatic zooms (track heights that fill the window, the horizontal one, those of its editors) run to their new value in
// 180 ms, and starts that run anew at every new size of the view. In a drag of an edge there is a new size at every picture: the tracks
// never got more than a few per cent of the way, and arrived only once the pointer had stopped. While an edge is dragged such a zoom
// therefore goes to its value at once, as it does with Logic's own setting "Show animations" off; every other animation stays as it is.
static signed char (*sAnimates)(void); static signed char (*sLive)(id, SEL);
static signed char animatesNow(void) { return !(pthread_main_np() && sLive != NULL && sLive((id) objc_getClass("NSView"), sel_registerName("_lbResizesLive"))) && sAnimates(); }
static void followEdges(void) {
    static int done; if (done) return; done = 1;
    Method m = class_getClassMethod(objc_getClass("NSView"), sel_registerName("_lbResizesLive"));
    sAnimates = (signed char (*)(void)) dlsym(RTLD_DEFAULT, "MADefaults_ShowAnimations");
    if (m == NULL || sAnimates == NULL || getenv("LB_NO_FOLLOW") != NULL) return;
    sLive = (signed char (*)(id, SEL)) method_getImplementation(m);
    extern unsigned LBRebind(const char *, void *, void *);
    unsigned n = LBRebind("/Logic", (void *) sAnimates, (void *) animatesNow);
    if (n == 0 || getenv("LB_TRACE_TICK") != NULL) fprintf(stderr, "LB_FOLLOW %u places\n", n);
}
static void tick(void) {
    static int off = -1, trace;
    if (off < 0) { off = getenv("LB_NO_TICK") != NULL; trace = getenv("LB_TRACE_TICK") != NULL; }
    if (off || sTicking) return;
    double from = CACurrentMediaTime(); double took[4] = {0};
    sTicking++;
    @try {
        for (int i = 0; i < 4; i++) if (sTickers[i] != nil && valid(sTickers[i])) { double at = CACurrentMediaTime(); sFire(sTickers[i], sel_registerName("fire")); took[i] = (CACurrentMediaTime() - at) * 1000; }
    } @finally { sTicking--; }
    if (trace) fprintf(stderr, "LB_TICK %.2f took %.2f %.2f %.2f %.2f\n", from * 1000, took[0], took[1], took[2], took[3]);
}
// R569: the event loop drew all windows and composited their layer trees after every single block of the main queue. Logic puts dozens of small ones there
// at once when an instrument is opened (one for each layout of the Smart Controls), and 45 pictures of 3.5 ms each came between them; macOS shows one picture per
// refresh of the display, whatever the main queue does meanwhile. What waits in the main queue is therefore done first while the last picture is younger than
// 8 ms. Nothing is waited for: as soon as nothing is ready the picture is drawn. LB_NO_GATHER=1: as before.
static CFStringRef sLoopMode; // (the mode the event loop is about to wait in)
static double sGathered; // when the last pass of the event loop was done
static id (*sNextEvent)(id, SEL, unsigned long, id, id, signed char);
extern void LBDragStepHanded(void), LBDragStepShown(void); // (drag_steps.m)
static id LBNextEvent(id self, SEL cmd, unsigned long mask, id until, id mode, signed char dequeue) {
    if (!pthread_main_np()) return sNextEvent(self, cmd, mask, until, mode, dequeue);
    CFStringRef outer = sLoopMode;
    const bool waits = until != nil && ((double (*)(id, SEL)) objc_msgSend)(until, sel_registerName("timeIntervalSinceNow")) > 0;
    sLoopMode = waits && mode != nil && CFEqual((CFStringRef) mode, kCFRunLoopDefaultMode) ? kCFRunLoopDefaultMode : NULL;
    id event = nil;
    @try { event = sNextEvent(self, cmd, mask, until, mode, dequeue); } @finally { sLoopMode = outer; }
    if (event != nil && dequeue && ((unsigned long (*)(id, SEL)) objc_msgSend)(event, sel_registerName("type")) == 6 /* left mouse dragged */) LBDragStepHanded();
    return event;
}
static void gather(void) {
    CFStringRef mode = sLoopMode;
    if (mode == NULL || CACurrentMediaTime() - sGathered >= 0.008) return;
    sLoopMode = NULL; // (a block can run a loop of its own)
    @try { while (CFRunLoopRunInMode(mode, 0, true) == kCFRunLoopRunHandledSource && CACurrentMediaTime() - sGathered < 0.008) {} } @finally { sLoopMode = mode; }
}
static void LBDisplayAll(id self, SEL cmd) {
    if (!pthread_main_np()) { sDisplayAll(self, cmd); return; }
    followEdges();
    if (sLoopMode != NULL && sDepth == 0 && sRendering == 0 && passStep() == 0) gather();
    if (sDepth == 0 && sRendering == 0) LBDeliverPan();
    double step = sDepth == 0 ? passStep() : 0;
    sPassSkipped = step != 0 && step == sShownStep && CACurrentMediaTime() - sPassEnd < 0.03;
    if (sPassSkipped) { if (step >= 1000) passLater(); return; }
    if (sStats < 0 && (sStats = getenv("LB_DRAG_STATS") != NULL)) {
        CFRunLoopObserverRef o = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopAfterWaiting, true, 0, idleSeen, NULL);
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
    }
    if (step != 0 && step < 1000 && step != sShownStep) tick();
    sStatBegin = sStats && step != 0 ? CACurrentMediaTime() : 0;
    sDepth++;
    @try { sDisplayAll(self, cmd); } @finally { sDepth--; }
    sStatShown = sStatBegin != 0 ? CACurrentMediaTime() : 0;
    if (step >= 1000) { if (step != sShownStep) { sShownStep = step; sPassEnd = CACurrentMediaTime(); } } // (from then on 30 ms, not again after every pass)
    else if (step != 0) { sShownStep = resizeStep(); sPassEnd = CACurrentMediaTime(); }
}
// The pass after it: each layer tree that changed is rendered and asks for its window to be shown. The windows are shown once, when
// all of them are done (LBGpuFlushPendingWindows): one at a time they appeared next to neighbours from before.
__attribute__((visibility("default"))) signed char LBInEventLoopFrame(void) { return (sDepth > 0 || sRendering > 0) && pthread_main_np(); }
static void (*sRenderAll)(id, SEL);
static void LBRenderAll(id self, SEL cmd) {
    if (!pthread_main_np()) { sRenderAll(self, cmd); return; }
    if (sPassSkipped) { sPassSkipped = NO; return; }
    sTimerWaited = NO;
    sRendering++;
    @try { sRenderAll(self, cmd); } @finally { sRendering--; }
    if (sRendering == 0) { sGathered = CACurrentMediaTime(); LBDragStepShown(); }
    if (sStatBegin != 0) { extern void LBMeasureStats(char *, int); char m[200] = ""; LBMeasureStats(m, sizeof m); fprintf(stderr, "LB_DRAG %.2f display %.2f render %.2f %s idle %.2f\n", sStatBegin * 1000, (sStatShown - sStatBegin) * 1000, (CACurrentMediaTime() - sStatShown) * 1000, m, sIdle * 1000); sIdle = 0; sStatBegin = 0; }
}
// A frame that a layer tree's timer asks for (an animation, Logic's playhead while it plays), between two passes of the event loop: a view that
// was scrolled or changed since then is drawn first, as everything a turn of the run loop changed appears at once on macOS. (R553: the view
// followed the playhead while one zoomed, and what came into sight was grey until the next event was dealt with.)
__attribute__((visibility("hidden"))) void LBDisplayBeforeFrame(void) { // (asked by animation_walk.m)
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_DISPLAY_BEFORE_FRAME") != NULL;
    if (off || sDepth > 0 || sRendering > 0 || !pthread_main_np()) return;
    id app = ((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSApplication"), sel_registerName("sharedApplication"));
    if (app) LBDisplayAll(app, sel_registerName("_displayAllWindowsIfNeeded"));
}
// LB_TRACE_EARLY=1: who composites a tree while views still have to be drawn.
#include <string.h>
#include <dlfcn.h>
static void (*sRenderLayer)(id, SEL, id);
static void LBRenderLayer(id self, SEL cmd, id layer) {
    id app = ((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSApplication"), sel_registerName("sharedApplication")), w = app ? ((id (*)(id, SEL)) objc_msgSend)(app, sel_registerName("mainWindow")) : nil;
    if (w && pthread_main_np() && ((BOOL (*)(id, SEL)) objc_msgSend)(w, sel_registerName("viewsNeedDisplay"))) {
        void *at[24]; int n = 0; for (void **f = __builtin_frame_address(0); f != NULL && n < 24; ) { at[n++] = f[1]; void **up = f[0]; if (up <= f || (char *) up - (char *) f > 1 << 20) break; f = up; } char line[1500]; int o = snprintf(line, sizeof line, "LB_EARLY depth %d rendering %d", sDepth, sRendering);
        for (int i = 0; i < n && o < 1400; i++) { Dl_info f; if (dladdr(at[i], &f) && f.dli_fname) { const char *b = strrchr(f.dli_fname, '/'); o += snprintf(line + o, sizeof line - o, " %.20s+0x%lx", b ? b + 1 : f.dli_fname, (unsigned long) ((char *) at[i] - (char *) f.dli_fbase)); } }
        fprintf(stderr, "%s\n", line);
    }
    sRenderLayer(self, cmd, layer);
}
// Changes of the system's appearance, colors, contrast and layout direction: AppKit marks only the content views after them,
// and every view below has to draw again.
static int sGeneration;
__attribute__((visibility("default"))) int LBPictureGeneration(void) { return sGeneration; }
static void (*sAppearanceChanged)(id, SEL);
static void LBAppearanceChanged(id self, SEL cmd) { sGeneration++; sAppearanceChanged(self, cmd); }
static void (*sDirectionChanged)(id, SEL, id);
// (AppKit looks at the direction again after every change of any default: a program that stores a size at every step of a divider
// had every view drawn again.)
static void LBDirectionChanged(id self, SEL cmd, id note) {
    long (*direction)(id, SEL) = (long (*)(id, SEL)) objc_msgSend;
    SEL which = sel_registerName("userInterfaceLayoutDirection");
    if (!pthread_main_np()) { sDirectionChanged(self, cmd, note); return; } // (comes again on the main thread)
    long before = direction(self, which);
    sDirectionChanged(self, cmd, note);
    if (direction(self, which) != before) sGeneration++;
}
__attribute__((constructor)) static void LBInstallDisplayPass(void) {
    Class app = objc_getClass("NSApplication");
    Method m = app ? class_getInstanceMethod(app, sel_registerName("_displayAllWindowsIfNeeded")) : NULL;
    if (m == NULL) { fprintf(stderr, "LB_DISPLAY_PASS no -[NSApplication _displayAllWindowsIfNeeded]\n"); return; }
    sDisplayAll = (void (*)(id, SEL)) method_setImplementation(m, (IMP) LBDisplayAll);
    if ((m = class_getInstanceMethod(objc_getClass("__NSCFTimer"), sel_registerName("fire"))) != NULL) sFire = (void (*)(id, SEL)) method_setImplementation(m, (IMP) LBTimerFire);
    if (getenv("LB_NO_GATHER") == NULL && (m = class_getInstanceMethod(app, sel_registerName("nextEventMatchingMask:untilDate:inMode:dequeue:"))) != NULL)
        sNextEvent = (id (*)(id, SEL, unsigned long, id, id, signed char)) method_setImplementation(m, (IMP) LBNextEvent);
    Class context = objc_getClass("CALayerContext");
    if (context && (m = class_getClassMethod(context, sel_registerName("_lbRenderAllPending"))) != NULL) sRenderAll = (void (*)(id, SEL)) method_setImplementation(m, (IMP) LBRenderAll);
    if (context && getenv("LB_TRACE_EARLY") && (m = class_getInstanceMethod(context, sel_registerName("renderLayer:"))) != NULL) sRenderLayer = (void (*)(id, SEL, id)) method_setImplementation(m, (IMP) LBRenderLayer);
    if ((m = class_getInstanceMethod(app, sel_registerName("_systemAppearanceDidChange"))) != NULL) sAppearanceChanged = (void (*)(id, SEL)) method_setImplementation(m, (IMP) LBAppearanceChanged);
    if ((m = class_getInstanceMethod(app, sel_registerName("_layoutDirectionInputsDidChange:"))) != NULL) sDirectionChanged = (void (*)(id, SEL, id)) method_setImplementation(m, (IMP) LBDirectionChanged);
}
