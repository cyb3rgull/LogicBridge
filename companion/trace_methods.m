// LogicBridge diagnostic: LB_TRACE_METHODS="Class:selector:;Class:other" (up to 16) prints each call with its receiver, first
// argument and integer result. Arguments and results may be pointers, integers or doubles (no structures). The classes are looked up
// again until they exist (each time a window becomes visible is not needed: the first 120 s once per 200 ms).
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
#include <dispatch/dispatch.h>
#include <execinfo.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define kSlots 16
typedef struct { long i; double d; } LBBoth; // rax and xmm0: integer, pointer and floating-point results alike
typedef LBBoth (*LBFn)(id, SEL, long, long, long, long, double, double, double, double);
static struct { char cls[96], sel[128]; LBFn orig; int done; char back, first; } sSlot[kSlots];
static int sSlots;
static const char *LBWhat(char type, long v) { // an object that is an argument or a result: what it says it is
    if (type != '@' || v == 0) return "";
    id text = ((id (*)(id, SEL)) objc_msgSend)((id) v, sel_registerName("description"));
    const char *t = text ? ((const char *(*)(id, SEL)) objc_msgSend)(text, sel_registerName("UTF8String")) : NULL; return t ? t : "";
}
static LBBoth LBTraced(int k, id self, SEL cmd, long a, long b, long c, long d, double w, double x, double y, double z) {
    fprintf(stderr, "LB_METHOD > %s -%s self=%p (%s) arg=%#lx (%.2f %.2f) %.1800s\n", sSlot[k].cls, sSlot[k].sel, (void *) self, object_getClassName(self), a, w, x, LBWhat(sSlot[k].first, a));
    static int from = -1; if (from < 0) from = getenv("LB_TRACE_METHODS_FROM") ? atoi(getenv("LB_TRACE_METHODS_FROM")) : 0; // so many callers of each
    if (from) { void *pc[32]; int n = 0; for (void **fp = __builtin_frame_address(0); n < 32 && n < from + 2 && fp && ((unsigned long) fp & 7) == 0 && fp[1]; fp = (void **) fp[0]) { pc[n++] = fp[1]; if ((void **) fp[0] <= fp) break; } fprintf(stderr, "LB_METHOD from");
        for (int i = 2; i < n; i++) { Dl_info d; if (dladdr(pc[i], &d) && d.dli_fname) { const char *f = strrchr(d.dli_fname, '/'); fprintf(stderr, " < %s+%lx %s", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) pc[i] - (char *) d.dli_fbase), d.dli_sname ? d.dli_sname : ""); } }
        fprintf(stderr, "\n"); }
    LBBoth both = sSlot[k].orig(self, cmd, a, b, c, d, w, x, y, z); long r = both.i;
    fprintf(stderr, "LB_METHOD < %s -%s = %#lx (al %ld) %.3f %.1800s\n", sSlot[k].cls, sSlot[k].sel, r, r & 0xff, both.d, LBWhat(sSlot[k].back, r));
    return both;
}
#define T(k) static LBBoth LBTraced##k(id s, SEL c, long a, long b, long d, long e, double w, double x, double y, double z) { return LBTraced(k, s, c, a, b, d, e, w, x, y, z); }
T(0) T(1) T(2) T(3) T(4) T(5) T(6) T(7) T(8) T(9) T(10) T(11) T(12) T(13) T(14) T(15)
static LBFn sTraced[kSlots] = { LBTraced0, LBTraced1, LBTraced2, LBTraced3, LBTraced4, LBTraced5, LBTraced6, LBTraced7, LBTraced8, LBTraced9,
                                LBTraced10, LBTraced11, LBTraced12, LBTraced13, LBTraced14, LBTraced15 };
static void *LBLookUp(void *unused) {
    for (int turn = 0, left = sSlots; turn < 1500 && left > 0; turn++, usleep(200000))
        for (int k = 0; k < sSlots; k++) {
            if (sSlot[k].done) continue;
            const int meta = sSlot[k].cls[0] == '+'; Class cls = objc_lookUpClass(sSlot[k].cls + meta); // ("+Class:selector": a method of the class)
            if (cls == Nil) continue;
            if (meta) cls = object_getClass((id) cls);
            sSlot[k].done = 1; left--;
            SEL sel = sel_registerName(sSlot[k].sel);
            Method m = class_getInstanceMethod(cls, sel);
            if (m == NULL) { fprintf(stderr, "LB_METHOD no %s in %s\n", sSlot[k].sel, sSlot[k].cls); continue; }
            char *back = method_copyReturnType(m), *first = method_copyArgumentType(m, 2); sSlot[k].back = back ? back[0] : 0; sSlot[k].first = first ? first[0] : 0; free(back); free(first);
            sSlot[k].orig = (LBFn) method_getImplementation(m);
            if (!class_addMethod(cls, sel, (IMP) sTraced[k], method_getTypeEncoding(m))) method_setImplementation(m, (IMP) sTraced[k]);
            fprintf(stderr, "LB_METHOD tracing %s -%s\n", sSlot[k].cls, sSlot[k].sel);
        }
    return unused;
}
__attribute__((constructor)) static void LBInstallMethodTrace(void) {
    const char *list = getenv("LB_TRACE_METHODS");
    if (list == NULL) return;
    char *copy = strdup(list), *state = NULL;
    for (char *t = strtok_r(copy, ";", &state); t != NULL && sSlots < kSlots; t = strtok_r(NULL, ";", &state)) {
        char *colon = strchr(t, ':');
        if (colon == NULL) continue;
        snprintf(sSlot[sSlots].cls, sizeof(sSlot[0].cls), "%.*s", (int) (colon - t), t);
        snprintf(sSlot[sSlots].sel, sizeof(sSlot[0].sel), "%s", colon + 1);
        sSlots++;
    }
    free(copy);
    pthread_t thread;
    if (sSlots > 0 && pthread_create(&thread, NULL, LBLookUp, NULL) == 0) pthread_detach(thread);
}

// LB_TRACE_FRAME="Class;Class": every change of the size of views of these classes, with the superview's size.
#include <CoreGraphics/CoreGraphics.h>
#include <execinfo.h>
#include <dlfcn.h>
static void (*sSetSize)(id, SEL, CGSize); static const char *sFrames;
static void LBSetFrameSize(id self, SEL cmd, CGSize size) {
    const char *name = object_getClassName(self), *at = strstr(sFrames, name); size_t n = strlen(name);
    if (at != NULL && (at == sFrames || at[-1] == ';') && (at[n] == ';' || at[n] == 0)) {
        CGRect old = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(self, sel_registerName("frame")), up = {{0, 0}, {-1, -1}};
        id over = ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("superview"));
        if (over) up = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(over, sel_registerName("frame"));
        fprintf(stderr, "LB_FRAME %s %p %.1fx%.1f -> %.1fx%.1f in %s %.1fx%.1f", name, (void *) self, old.size.width, old.size.height, size.width, size.height, over ? object_getClassName(over) : "-", up.size.width, up.size.height);
        void *pc[14]; int depth = backtrace(pc, 14);
        for (int i = 1; i < depth; i++) { Dl_info d; if (dladdr(pc[i], &d) && d.dli_fname) { const char *f = strrchr(d.dli_fname, '/'); fprintf(stderr, " < %s+%lx", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) pc[i] - (char *) d.dli_fbase)); } }
        fprintf(stderr, "\n");
    }
    sSetSize(self, cmd, size);
}
static void (*sSetOrigin)(id, SEL, CGPoint);
static void LBSetFrameOrigin(id self, SEL cmd, CGPoint at) {
    const char *name = object_getClassName(self), *found = strstr(sFrames, name); size_t n = strlen(name);
    if (found != NULL && (found == sFrames || found[-1] == ';') && (found[n] == ';' || found[n] == 0)) {
        CGRect old = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(self, sel_registerName("frame"));
        fprintf(stderr, "LB_FRAME %s %p at %.1f,%.1f -> %.1f,%.1f", name, (void *) self, old.origin.x, old.origin.y, at.x, at.y);
        int depth = 0;
        for (void **fp = __builtin_frame_address(0); depth < 9 && fp != NULL && ((unsigned long) fp & 7) == 0 && fp[1] != NULL; fp = (void **) fp[0], depth++) {
            Dl_info d; if (dladdr(fp[1], &d) && d.dli_fname) { const char *f = strrchr(d.dli_fname, '/'); fprintf(stderr, " < %s+0x%lx", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) fp[1] - (char *) d.dli_fbase)); }
            if ((void **) fp[0] <= fp) break;
        }
        fprintf(stderr, "\n");
    }
    sSetOrigin(self, cmd, at);
}
__attribute__((constructor)) static void LBInstallFrameTrace(void) {
    if ((sFrames = getenv("LB_TRACE_FRAME")) == NULL) return;
    Method o = class_getInstanceMethod(objc_getClass("NSView"), sel_registerName("setFrameOrigin:"));
    if (o) sSetOrigin = (void (*)(id, SEL, CGPoint)) method_setImplementation(o, (IMP) LBSetFrameOrigin);
    Method m = class_getInstanceMethod(objc_getClass("NSView"), sel_registerName("setFrameSize:"));
    if (m) sSetSize = (void (*)(id, SEL, CGSize)) method_setImplementation(m, (IMP) LBSetFrameSize);
}

// LB_TRACE_MIRROR=1: text whose rendering matrix turns it upside down on the surface, once per place it is drawn from.
typedef struct { double a, b, c, d, tx, ty; } LBMatrix6;
static void (*sShowGlyphs)(id, SEL, const void *, const void *, unsigned long);
static void LBShowGlyphs(id self, SEL cmd, const void *glyphs, const void *advances, unsigned long count) {
    static void (*get)(LBMatrix6 *, id); if (get == NULL) *(void **) &get = dlsym(RTLD_DEFAULT, "O2ContextGetTextRenderingMatrix");
    if (get != NULL) {
        LBMatrix6 m = ((LBMatrix6 (*)(id)) get)(self);
        if (m.d > 0 && m.b == 0 && m.c == 0) {
            static unsigned long seen[256]; static int n; void *pc[24]; int depth = 0; for (void **fp = __builtin_frame_address(0); depth < 24 && fp != NULL && ((unsigned long) fp & 7) == 0 && fp[1] != NULL; fp = (void **) fp[0]) { pc[depth++] = fp[1]; if ((void **) fp[0] <= fp || (char *) fp[0] - (char *) fp > 1 << 20) break; } unsigned long key = 0; for (int i = 0; i < depth && i < 12; i++) key = key * 31 + (unsigned long) pc[i];
            int k = 0; while (k < n && seen[k] != key) k++;
            if (k == n && n < 256) { seen[n++] = key; fprintf(stderr, "LB_MIRROR %s d=%.2f n=%lu", object_getClassName(self), m.d, count);
                for (int i = 0; i < depth; i++) { Dl_info d; if (dladdr(pc[i], &d) && d.dli_fname) { const char *f = strrchr(d.dli_fname, '/'); fprintf(stderr, " < %s+%lx %s", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) pc[i] - (char *) d.dli_fbase), d.dli_sname ? d.dli_sname : ""); } } fprintf(stderr, "\n"); }
        }
    }
    sShowGlyphs(self, cmd, glyphs, advances, count);
}
__attribute__((constructor)) static void LBInstallMirrorTrace(void) {
    if (getenv("LB_TRACE_MIRROR") == NULL) return;
    Method m = class_getInstanceMethod(objc_getClass("O2Context_builtin_FT"), sel_registerName("showGlyphs:advances:count:"));
    if (m) sShowGlyphs = (void (*)(id, SEL, const void *, const void *, unsigned long)) method_setImplementation(m, (IMP) LBShowGlyphs);
}

// LB_TRACE_WINDOW_FRAME="Class": every -setFrame:display: a window of this class is sent, before the class's own method has its say, with the callers.
static void (*sWindowFrame)(id, SEL, CGRect, BOOL);
static void LBWindowFrame(id self, SEL cmd, CGRect r, BOOL display) {
    CGRect o = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(self, sel_registerName("frame"));
    fprintf(stderr, "LB_WINDOW_FRAME %.17g,%.17g %.17gx%.17g top %.17g (is %.17g,%.17g %.17gx%.17g top %.17g)", r.origin.x, r.origin.y, r.size.width, r.size.height, r.origin.y + r.size.height,
            o.origin.x, o.origin.y, o.size.width, o.size.height, o.origin.y + o.size.height);
    int depth = 0;
    for (void **fp = __builtin_frame_address(0); depth < 9 && fp != NULL && ((unsigned long) fp & 7) == 0 && fp[1] != NULL; fp = (void **) fp[0], depth++) {
        Dl_info d; if (dladdr(fp[1], &d) && d.dli_fname) { const char *f = strrchr(d.dli_fname, '/'); fprintf(stderr, " < %s+0x%lx", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) fp[1] - (char *) d.dli_fbase)); }
        if ((void **) fp[0] <= fp) break;
    }
    fprintf(stderr, "\n");
    sWindowFrame(self, cmd, r, display);
}
static void *LBLookUpWindow(void *name) {
    for (int turn = 0; turn < 1500; turn++, usleep(200000)) {
        Class cls = objc_lookUpClass(name);
        Method m = cls ? class_getInstanceMethod(cls, sel_registerName("setFrame:display:")) : NULL;
        if (m == NULL) continue;
        sWindowFrame = (void (*)(id, SEL, CGRect, BOOL)) method_getImplementation(m);
        if (!class_addMethod(cls, sel_registerName("setFrame:display:"), (IMP) LBWindowFrame, method_getTypeEncoding(m))) method_setImplementation(m, (IMP) LBWindowFrame);
        break;
    }
    return name;
}
__attribute__((constructor)) static void LBInstallWindowFrameTrace(void) {
    char *name = getenv("LB_TRACE_WINDOW_FRAME");
    pthread_t thread;
    if (name && pthread_create(&thread, NULL, LBLookUpWindow, name) == 0) pthread_detach(thread);
}

// LB_TRACE_EXCEPTIONS=1: every exception when it is thrown, also those that are caught, with its callers.
typedef id (*LBPreprocessor)(id);
extern LBPreprocessor objc_setExceptionPreprocessor(LBPreprocessor);
static LBPreprocessor sPreprocessor;
static id LBSeeException(id e) {
    const char *(*text)(id, SEL) = (const char *(*)(id, SEL)) objc_msgSend;
    id (*get)(id, SEL) = (id (*)(id, SEL)) objc_msgSend;
    SEL utf8 = sel_registerName("UTF8String");
    if (class_respondsToSelector(object_getClass(e), sel_registerName("reason"))) {
        id name = get(e, sel_registerName("name")), reason = get(e, sel_registerName("reason"));
        fprintf(stderr, "LB_EXCEPTION %s: %.300s", name ? text(name, utf8) : "-", reason ? text(reason, utf8) : "-");
    } else fprintf(stderr, "LB_EXCEPTION of class %s", object_getClassName(e));
    int depth = 0;
    for (void **fp = __builtin_frame_address(0); depth < 26 && fp != NULL && ((unsigned long) fp & 7) == 0 && fp[1] != NULL; fp = (void **) fp[0], depth++) {
        Dl_info d; if (depth > 1 && dladdr(fp[1], &d) && d.dli_fname) { const char *f = strrchr(d.dli_fname, '/'); fprintf(stderr, " < %s+0x%lx", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) fp[1] - (char *) d.dli_fbase)); }
        if ((void **) fp[0] <= fp) break;
    }
    fprintf(stderr, "\n");
    return sPreprocessor ? sPreprocessor(e) : e;
}
__attribute__((constructor)) static void LBInstallExceptionTrace(void) {
    if (getenv("LB_TRACE_EXCEPTIONS") != NULL) sPreprocessor = objc_setExceptionPreprocessor(LBSeeException);
}
// LB_TRACE_SLIDER=1: geometry of MAToolKit's sliders whenever one is pressed or followed.
#define SL(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
static BOOL (*sSlStart)(id, SEL, CGPoint, id); static BOOL (*sSlGo)(id, SEL, CGPoint, CGPoint, id);
static void LBSliderShow(const char *what, id self, CGPoint p, id view, BOOL r) {
    extern void objc_msgSend_stret(void); CGRect (*rect)(id, SEL) = (CGRect (*)(id, SEL)) objc_msgSend_stret; BOOL f = SL(BOOL)(view, sel_registerName("isFlipped"));
    CGRect b = rect(view, sel_registerName("bounds")), t = rect(self, sel_registerName("trackRect")), k = ((CGRect (*)(id, SEL, BOOL)) objc_msgSend_stret)(self, sel_registerName("knobRectFlipped:"), f);
    id e = SL(id)(SL(id)(view, sel_registerName("window")), sel_registerName("currentEvent"));
    fprintf(stderr, "LB_SLIDER %s %s p=%.1f,%.1f flipped=%d bounds=%.1f,%.1f,%.1f,%.1f track=%.1f,%.1f,%.1f,%.1f knob=%.1f,%.1f,%.1f,%.1f thick=%.1f value=%.4f of %.3f..%.3f part=%ld event=%ld/%ld = %d\n", what, object_getClassName(self), p.x, p.y, f,
        b.origin.x, b.origin.y, b.size.width, b.size.height, t.origin.x, t.origin.y, t.size.width, t.size.height, k.origin.x, k.origin.y, k.size.width, k.size.height, SL(double)(self, sel_registerName("knobThickness")),
        SL(double)(self, sel_registerName("doubleValue")), SL(double)(self, sel_registerName("minValue")), SL(double)(self, sel_registerName("maxValue")), SL(long)(self, sel_registerName("zoomSliderHitPart")), e ? SL(long)(e, sel_registerName("type")) : -1, e ? SL(long)(e, sel_registerName("eventNumber")) : -1, r);
}
static void LBSliderChain(id v) {
    extern void objc_msgSend_stret(void); id e = SL(id)(SL(id)(v, sel_registerName("window")), sel_registerName("currentEvent")); CGPoint l = SL(CGPoint)(e, sel_registerName("locationInWindow"));
    fprintf(stderr, "LB_SLIDER at window %.1f,%.1f\n", l.x, l.y);
    for (int i = 0; v && i < 12; i++, v = SL(id)(v, sel_registerName("superview"))) { CGRect b = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(v, sel_registerName("bounds")), f = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(v, sel_registerName("frame")), w = ((CGRect (*)(id, SEL, CGRect, id)) objc_msgSend_stret)(v, sel_registerName("convertRect:toView:"), b, nil);
        fprintf(stderr, "LB_SLIDER  %s flipped=%d frame=%.1f,%.1f,%.1f,%.1f bounds=%.1f,%.1f window=%.1f,%.1f,%.1f,%.1f layer=%s\n", object_getClassName(v), SL(BOOL)(v, sel_registerName("isFlipped")), f.origin.x, f.origin.y, f.size.width, f.size.height, b.origin.x, b.origin.y, w.origin.x, w.origin.y, w.size.width, w.size.height, SL(id)(v, sel_registerName("layer")) ? object_getClassName(SL(id)(v, sel_registerName("layer"))) : "-"); }
}
static BOOL LBSlStart(id self, SEL cmd, CGPoint p, id view) { LBSliderShow("press", self, p, view, 0); LBSliderChain(view); BOOL r = sSlStart(self, cmd, p, view); LBSliderShow("pressed", self, p, view, r); return r; }
static BOOL LBSlGo(id self, SEL cmd, CGPoint a, CGPoint p, id view) { BOOL r = sSlGo(self, cmd, a, p, view); LBSliderShow("drag", self, p, view, r); return r; }
static void *LBSlLook(void *unused) {
    for (int i = 0; i < 600; i++, usleep(100000)) { Class c = objc_getClass("MANSSliderCell"); if (c == NULL) continue;
        sSlStart = (BOOL (*)(id, SEL, CGPoint, id)) method_setImplementation(class_getInstanceMethod(c, sel_registerName("startTrackingAt:inView:")), (IMP) LBSlStart);
        sSlGo = (BOOL (*)(id, SEL, CGPoint, CGPoint, id)) method_setImplementation(class_getInstanceMethod(c, sel_registerName("continueTracking:at:inView:")), (IMP) LBSlGo); fprintf(stderr, "LB_SLIDER on\n"); break; }
    return NULL;
}
__attribute__((constructor)) static void LBInstallSliderTrace(void) { pthread_t t; if (getenv("LB_TRACE_SLIDER")) pthread_create(&t, NULL, LBSlLook, NULL); }

// LB_DUMP_MASTER=<seconds>: what the search for the output of the master volume in Logic's control bar finds, so often (the audio configurations of
// the project and its channels). For a look at new projects only; reads, changes nothing.
static id (*sOutInst)(id, SEL, char *); static double sDumpEvery;
static id LBOutInst(id self, SEL cmd, char *level) {
    id out = sOutInst(self, cmd, level); static double last; double now = CFAbsoluteTimeGetCurrent();
    if (now - last < sDumpEvery) return out;
    last = now;
    char *song = (char *) ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("song"));
    if (song == NULL || (*(unsigned *) song != 0xabc04723 && *(unsigned *) song != 0xabc04713)) { fprintf(stderr, "LB_MASTER no song %p\n", song); return out; }
    char *core = *(char **) (song + 0x7b8); if (core == NULL) { fprintf(stderr, "LB_MASTER no core\n"); return out; }
    char **conf = *(char ***) (core + 0x150), **end = *(char ***) (core + 0x158);
    fprintf(stderr, "LB_MASTER out %p, %ld configurations\n", (void *) out, (long) (end - conf));
    for (long i = 0; i < end - conf; i++) if (i == 9 && conf[i] != NULL) {
        char **v = *(char ***) (conf[i] + 0x50), **ve = *(char ***) (conf[i] + 0x58); long set = 0; for (char **p = v; p < ve; p++) set += *p != NULL;
        fprintf(stderr, "LB_MASTER   configuration %ld flags %#x channels %ld (%ld set) kinds", i, *(unsigned *) (conf[i] + 0x20), (long) (ve - v), set);
        for (int k = 0x6a; k < 0x90; k += 2) fprintf(stderr, " %d", *(short *) (conf[i] + k)); fprintf(stderr, "\n"); }
    char *nine = end - conf > 9 ? conf[9] : NULL; fprintf(stderr, "LB_MASTER   song flags 130.. %02x %02x %02x %02x, conf 0x8c %#x\n", (unsigned char) song[0x130], (unsigned char) song[0x131], (unsigned char) song[0x132], (unsigned char) song[0x133], nine ? *(unsigned *) (nine + 0x8c) : 0);
    if (nine != NULL) { char **v = *(char ***) (nine + 0x50), **ve = *(char ***) (nine + 0x58); for (long i = 0; i < ve - v; i++) if (v[i] != NULL && (v[i][0x6a] || i < 10 || i == 97))
        fprintf(stderr, "LB_MASTER   channel %ld type %#x number %d object %d group %d flags 6c.. %02x %02x %02x %02x %02x d4 %d\n", i, *(unsigned short *) v[i], *(short *) (v[i] + 2), v[i][0x6a], *(short *) (v[i] + 0x48), (unsigned char) v[i][0x6c], (unsigned char) v[i][0x6d], (unsigned char) v[i][0x6e], (unsigned char) v[i][0x6f], (unsigned char) v[i][0x70], v[i][0xd4]); }
    char **inst = *(char ***) (core + 0x1e0), **ie = *(char ***) (core + 0x1e8);
    for (long i = 0; i < ie - inst; i++) if (inst[i] != NULL && inst[i][0x69] == 0x11)
        fprintf(stderr, "LB_MASTER   object %ld kind %d channel %d id %#x flags %#x\n", i, inst[i][0x14d], *(short *) (inst[i] + 0x138), *(unsigned *) (inst[i] + 0x30), *(unsigned *) inst[i]);
    return out;
}
__attribute__((constructor)) static void LBInstallMasterDump(void) {
    const char *t = getenv("LB_DUMP_MASTER"); if (t == NULL) return; sDumpEvery = atof(t);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        Method m = class_getInstanceMethod(objc_getClass("CLgMasterLevelMeter"), sel_registerName("outInst:")); fprintf(stderr, "LB_MASTER hook %p\n", (void *) m);
        if (m != NULL) { sOutInst = (id (*)(id, SEL, char *)) method_getImplementation(m); method_setImplementation(m, (IMP) LBOutInst); }
    });
}
