// LogicBridge diagnostic: LB_TRACE_REQUESTS=1 counts, every five seconds, who asks CALayerContext for frames (call paths by
// address, resolved with dladdr) and which animations keep a layer tree running.
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
enum { kPaths = 512, kDepth = 14 };
typedef struct { uint64_t hash; unsigned count; void *pc[kDepth]; const char *cls; } LBPath;
static LBPath sPaths[kPaths];
static unsigned sTotal;
static double sNext;
static IMP sStart, sAdd, sNeeds;
static __thread id sLayer;

static double LBNow(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static id LBAt(id a, unsigned long i) { return MSG(id, unsigned long)(a, S("objectAtIndex:"), i); }
static unsigned long LBCount(id a) { return a ? MSG(unsigned long)(a, S("count")) : 0; }

// The frame pointer chain; every step has to move up inside this thread's stack.
static int LBWalk(void **out) {
    uintptr_t fp = (uintptr_t) __builtin_frame_address(0), top = (uintptr_t) pthread_get_stackaddr_np(pthread_self());
    uintptr_t low = fp;
    int n = 0;
    while (n < kDepth && fp >= low && fp + 16 <= top && (fp & 7) == 0) {
        uintptr_t next = ((uintptr_t *) fp)[0], pc = ((uintptr_t *) fp)[1];
        if (pc < 0x10000) break;
        out[n++] = (void *) pc;
        if (next <= fp) break;
        fp = next;
    }
    return n;
}
static void LBRecord(const char *cls) {
    void *pc[kDepth] = {0};
    sTotal++; // every one: a sampled count hides callers whose calls repeat in step with the sampling
    int n = LBWalk(pc);
    uint64_t h = 1469598103934665603ull;
    for (int i = 0; i < n; i++) h = (h ^ (uintptr_t) pc[i]) * 1099511628211ull;
    for (unsigned i = 0; i < kPaths; i++) {
        LBPath *p = &sPaths[(h + i) % kPaths];
        if (p->count == 0) { p->hash = h; memcpy(p->pc, pc, sizeof(pc)); p->cls = cls; }
        if (p->hash == h) { p->count++; return; }
    }
}
static void LBWalkAnimations(id layer, int depth, int *left) {
    if (layer == nil || depth > 80 || *left <= 0) return;
    id keys = MSG(id)(layer, S("animationKeys"));
    for (unsigned long i = 0; i < LBCount(keys) && *left > 0; i++) {
        id key = LBAt(keys, i), a = MSG(id, id)(layer, S("animationForKey:"), key), delegate = MSG(id)(layer, S("delegate"));
        if (a == nil) continue;
        --*left;
        fprintf(stderr, "LB_ANIMATION %s (%s) key %s %s begin %.3f duration %.3f repeat %.1f speed %.2f removed %d hidden %d now %.3f\n", object_getClassName(layer),
                delegate ? object_getClassName(delegate) : "-", MSG(const char *)(key, S("UTF8String")), object_getClassName(a),
                MSG(double)(a, S("beginTime")), MSG(double)(a, S("duration")), MSG(float)(a, S("repeatCount")), MSG(float)(a, S("speed")),
                MSG(signed char)(a, S("isRemovedOnCompletion")), MSG(signed char)(layer, S("isHidden")), LBNow());
    }
    LBWalkAnimations(MSG(id)(layer, S("mask")), depth + 1, left);
    id subs = MSG(id)(layer, S("sublayers"));
    for (unsigned long i = 0; i < LBCount(subs); i++) LBWalkAnimations(LBAt(subs, i), depth + 1, left);
}
static void LBReport(id context) {
    fprintf(stderr, "LB_REQUESTS total %u\n", sTotal);
    for (int k = 0; k < 14; k++) {
        LBPath *best = NULL;
        for (int i = 0; i < kPaths; i++) if (sPaths[i].count && (!best || sPaths[i].count > best->count)) best = &sPaths[i];
        if (!best) break;
        fprintf(stderr, "LB_REQUEST %u %s", best->count, best->cls);
        for (int i = 0; i < kDepth && best->pc[i]; i++) {
            Dl_info info = {0};
            dladdr(best->pc[i], &info);
            const char *file = info.dli_fname ? strrchr(info.dli_fname, '/') : NULL;
            fprintf(stderr, " < %s`%s+0x%lx@0x%lx", file ? file + 1 : "?", info.dli_sname ? info.dli_sname : "?",
                    info.dli_saddr ? (unsigned long) ((char *) best->pc[i] - (char *) info.dli_saddr) : 0,
                    (unsigned long) ((char *) best->pc[i] - (char *) info.dli_fbase));
        }
        fputc('\n', stderr);
        best->count = 0;
    }
    memset(sPaths, 0, sizeof(sPaths));
    sTotal = 0;
    int left = 24;
    LBWalkAnimations(MSG(id)(context, S("layer")), 0, &left);
    fflush(stderr);
}
static void LBStart(id self, SEL cmd) {
    if (pthread_main_np()) {
        LBRecord(object_getClassName(MSG(id)(self, S("layer")) ?: self));
        double now = LBNow();
        if (now > sNext) { if (sNext > 0) LBReport(self); sNext = now + 5; }
    }
    ((void (*)(id, SEL)) sStart)(self, cmd);
}
static unsigned sAdded;
static void LBAdd(id self, SEL cmd, id animation, id key) {
    if (sAdded++ < 60000 && sAdded % 97 == 1) {
        id delegate = MSG(id)(self, S("delegate"));
        fprintf(stderr, "LB_ANIMATION_ADD #%u %s (%s) key %s %s\n", sAdded, object_getClassName(self), delegate ? object_getClassName(delegate) : "-",
                key ? MSG(const char *)(key, S("UTF8String")) : "-", object_getClassName(animation));
    }
    ((void (*)(id, SEL, id, id)) sAdd)(self, cmd, animation, key);
}
static void LBNeeds(id self, SEL cmd) {
    if (pthread_main_np()) { LBRecord(MSG(id)(self, S("delegate")) ? object_getClassName(MSG(id)(self, S("delegate"))) : object_getClassName(self)); }
    ((void (*)(id, SEL)) sNeeds)(self, cmd);
}
__attribute__((constructor)) static void LBInstallRequestTrace(void) {
    if (getenv("LB_TRACE_REQUESTS") == NULL) return;
    Class context = objc_getClass("CALayerContext"), layer = objc_getClass("CALayer");
    Method m = context ? class_getInstanceMethod(context, S("startTimerIfNeeded")) : NULL, a = layer ? class_getInstanceMethod(layer, S("addAnimation:forKey:")) : NULL;
    if (m) sStart = method_setImplementation(m, (IMP) LBStart);
    Method n = layer ? class_getInstanceMethod(layer, S("setNeedsLayout")) : NULL;
    if (n) sNeeds = method_setImplementation(n, (IMP) LBNeeds);
    if (a) sAdd = method_setImplementation(a, (IMP) LBAdd);
}
