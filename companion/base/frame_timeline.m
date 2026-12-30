// LogicBridge R525 diagnostic, off unless LB_FRAME_TIMELINE=1: a main-thread timeline from the first pointer drag for
// four seconds, in the host's time base (mach_absolute_time in ns = the host's NowNs), dumped once afterwards.
// Spans: host event intake (-[CGSConnectionWin32 processPendingEvents]), window event dispatch (-[NSWindow sendEvent:]),
// window layout/display passes (-[NSWindow _layoutAndDisplayIfNeeded], only those over 0.1 ms), layer-tree renders
// (-[CALayerContext render]), and run-loop sleeps (BeforeWaiting -> AfterWaiting, common modes, with the mode).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CAP = 8192 };
typedef struct { char kind; unsigned char extra; uint64_t begin, end; } Span;
static Span spans[CAP];
static unsigned count;
static uint64_t windowStart, windowEnd;
static int state; // 0 waiting for first drag, 1 recording, 2 dumped
static mach_timebase_info_data_t tb;
static inline uint64_t now(void) { return mach_absolute_time() * tb.numer / tb.denom; }
static inline BOOL recording(uint64_t t) {
    if (state == 1 && t > windowEnd) { state = 3; }
    return state == 1;
}
static void add(char kind, unsigned char extra, uint64_t b, uint64_t e) {
    if (recording(e) && count < CAP) spans[count++] = (Span) {kind, extra, b, e};
}
static void dumpIfDone(void) {
    if (state != 3) return;
    state = 2;
    fprintf(stderr, "LB_TIMELINE begin count=%u start=%llu\n", count, (unsigned long long) windowStart);
    for (unsigned i = 0; i < count; ++i)
        fprintf(stderr, "LB_TL %c %u %llu %llu\n", spans[i].kind, spans[i].extra,
                (unsigned long long) spans[i].begin, (unsigned long long) spans[i].end);
    fprintf(stderr, "LB_TIMELINE end\n");
}

static void (*origIntake)(id, SEL);
static void intake(id self, SEL cmd) { uint64_t b = now(); origIntake(self, cmd); add('I', 0, b, now()); dumpIfDone(); }

static void hookOne(const char *cls, const char *sel, IMP repl, IMP *orig);
static BOOL intakeTried;
static void (*origSend)(id, SEL, id);
static void sendEv(id self, SEL cmd, id event) {
    dumpIfDone();
    if (!origIntake && !intakeTried) {
        intakeTried = YES; // the CoreGraphics backend bundle is loaded after this library
        hookOne("CGSConnectionWin32", "processPendingEvents", (IMP) intake, (IMP *) &origIntake);
    }
    long type = ((long (*)(id, SEL)) objc_msgSend)(event, sel_registerName("type"));
    uint64_t b = now();
    if (state == 0 && (type == 6 || type == 7)) { state = 1; windowStart = b; windowEnd = b + 4000000000ull; }
    origSend(self, cmd, event);
    add('S', (unsigned char) type, b, now());
}
static void (*origLayout)(id, SEL);
static void layoutDisplay(id self, SEL cmd) {
    uint64_t b = now(); origLayout(self, cmd); uint64_t e = now();
    if (e - b > 100000) add('D', 0, b, e);
}
static void (*origRender)(id, SEL);
static void renderSpan(id self, SEL cmd) { uint64_t b = now(); origRender(self, cmd); add('R', 0, b, now()); }

typedef struct { double w, h; } LBSize;
typedef struct { double x, y, w, h; } LBRectT;
static void (*oSoft)(id, SEL);
static void soft(id self, SEL cmd) { uint64_t b = now(); oSoft(self, cmd); add('w', 0, b, now()); }
static void (*oQuads)(id, SEL, id, double, LBSize);
static void quads(id self, SEL cmd, id q, double scale, LBSize size) { uint64_t b = now(); oQuads(self, cmd, q, scale, size); add('q', 0, b, now()); }
static void (*oDraw)(id, SEL, void *, const void *);
static void drawSoft(id self, SEL cmd, void *context, const void *damage) {
    double area = 0;
    if (damage) {
        const LBRectT *rects = (const LBRectT *) damage;
        int n = *(const int *) ((const char *) damage + 8 * sizeof(LBRectT));
        for (int i = 0; i < n && i < 8; ++i) area += rects[i].w * rects[i].h;
    }
    uint64_t b = now(); oDraw(self, cmd, context, damage);
    double units = area / 10000; add('x', (unsigned char) (units > 255 ? 255 : units), b, now());
}
static void (*oSetQuads)(id, SEL, id, LBSize);
static void setQuads(id self, SEL cmd, id q, LBSize size) { uint64_t b = now(); oSetQuads(self, cmd, q, size); add('g', 0, b, now()); }
static void (*oContents)(id, SEL, id);
static void contents(id self, SEL cmd, id c) { uint64_t b = now(); oContents(self, cmd, c); add('c', 0, b, now()); }
static void (*oDamageContents)(id, SEL, id, const LBRectT *, int);
static void damageContents(id self, SEL cmd, id c, const LBRectT *r, int n) {
    double area = 0; for (int i = 0; i < n; ++i) area += r[i].w * r[i].h;
    uint64_t b = now(); oDamageContents(self, cmd, c, r, n);
    double units = area / 10000; add('d', (unsigned char) (units > 255 ? 255 : units), b, now());
}

static uint64_t sleepBegin;
static void observer(CFRunLoopObserverRef o, CFRunLoopActivity activity, void *info) {
    if (!pthread_main_np()) return;
    if (activity == kCFRunLoopBeforeWaiting) sleepBegin = now();
    else if (activity == kCFRunLoopAfterWaiting && sleepBegin) {
        CFStringRef mode = CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent());
        unsigned char m = 0;
        if (mode) {
            if (CFEqual(mode, kCFRunLoopDefaultMode)) m = 1;
            else if (CFEqual(mode, CFSTR("NSEventTrackingRunLoopMode"))) m = 2;
            else if (CFEqual(mode, CFSTR("NSModalPanelRunLoopMode"))) m = 3;
            else m = 9;
            CFRelease(mode);
        }
        add('W', m, sleepBegin, now());
        sleepBegin = 0;
    }
}

static void hookOne(const char *cls, const char *sel, IMP repl, IMP *orig) {
    Class c = objc_getClass(cls);
    Method m = c ? class_getInstanceMethod(c, sel_registerName(sel)) : NULL;
    if (m) *orig = method_setImplementation(m, repl);
    else fprintf(stderr, "LB_TIMELINE unavailable -[%s %s]\n", cls, sel);
}

static void installObserver(void) {
    CFRunLoopObserverRef o = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopAfterWaiting, true,
                                                     0, observer, NULL);
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
}

__attribute__((constructor)) static void installTimeline(void) {
    if (getenv("LB_FRAME_TIMELINE") == NULL) return;
    mach_timebase_info(&tb);
    if (objc_getClass("CGSConnectionWin32")) {
        intakeTried = YES;
        hookOne("CGSConnectionWin32", "processPendingEvents", (IMP) intake, (IMP *) &origIntake);
    }
    hookOne("NSWindow", "sendEvent:", (IMP) sendEv, (IMP *) &origSend);
    hookOne("NSWindow", "_layoutAndDisplayIfNeeded", (IMP) layoutDisplay, (IMP *) &origLayout);
    hookOne("CALayerContext", "render", (IMP) renderSpan, (IMP *) &origRender);
    hookOne("CALayerContext", "_softwareRender", (IMP) soft, (IMP *) &oSoft);
    hookOne("CARenderer", "_lbGpuQuads:scale:size:", (IMP) quads, (IMP *) &oQuads);
    hookOne("CARenderer", "_renderInSoftwareContext:damage:", (IMP) drawSoft, (IMP *) &oDraw);
    hookOne("LBSoftSubWindow", "setGpuQuads:pixelSize:", (IMP) setQuads, (IMP *) &oSetQuads);
    hookOne("LBSoftSubWindow", "setSoftwareContents:", (IMP) contents, (IMP *) &oContents);
    hookOne("LBSoftSubWindow", "setSoftwareContents:damageRects:count:", (IMP) damageContents, (IMP *) &oDamageContents);
    if (pthread_main_np()) installObserver();
    else dispatch_async(dispatch_get_main_queue(), ^{ installObserver(); });
    fprintf(stderr, "LB_TIMELINE installed\n");
}
