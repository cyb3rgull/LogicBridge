// LogicBridge diagnostic: LB_DUMP_TREE=<seconds> prints every window's view tree once, at the first frame after that many
// seconds (called from the renderer's damage pass, on the main thread).
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static CGRect R(id o, const char *s) { return ((CGRect (*)(id, SEL)) objc_msgSend_stret)(o, S(s)); }

static void LBImageOf(id layer) {
    id contents = layer ? MSG(id)(layer, S("contents")) : nil;
    CFTypeID (*typeOf)(void *) = (CFTypeID (*)(void *)) dlsym(RTLD_DEFAULT, "CFGetTypeID"), (*imageType)(void) = (CFTypeID (*)(void)) dlsym(RTLD_DEFAULT, "CGImageGetTypeID");
    size_t (*width)(void *) = (size_t (*)(void *)) dlsym(RTLD_DEFAULT, "CGImageGetWidth"), (*height)(void *) = (size_t (*)(void *)) dlsym(RTLD_DEFAULT, "CGImageGetHeight");
    if (contents && typeOf && imageType && width && height && typeOf((void *) contents) == imageType()) {
        id gravity = MSG(id)(layer, S("contentsGravity"));
        CGRect lb = R(layer, "bounds");
        fprintf(stderr, " image %zux%zu scale %.2f layer %.2fx%.2f %s", width((void *) contents), height((void *) contents),
                MSG(double)(layer, S("contentsScale")), lb.size.width, lb.size.height, gravity ? MSG(const char *)(gravity, S("UTF8String")) : "-");
        static int pixels = -1; if (pixels < 0) pixels = getenv("LB_DUMP_PIXELS") != NULL; // (is there anything in the picture?)
        if (pixels) {
            CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider((CGImageRef) contents));
            const unsigned *at = data ? (const unsigned *) CFDataGetBytePtr(data) : NULL; long n = data ? CFDataGetLength(data) / 4 : 0, others = 0, clear = 0;
            for (long i = 0; i < n; i++) { others += at[i] != at[0]; clear += at[i] == 0; }
            fprintf(stderr, " pixels first %08x others %ld clear %ld of %ld", n ? at[0] : 0, others, clear, n);
            if (data) CFRelease(data);
        }
    }
    else if (contents) {
        fprintf(stderr, " contents %s scale %.2f", object_getClassName(contents), MSG(double)(layer, S("contentsScale")));
        if (class_getInstanceMethod(object_getClass(contents), S("representations"))) {
            CGSize z = MSG(CGSize)(contents, S("size"));
            id reps = MSG(id)(contents, S("representations"));
            fprintf(stderr, " size %.2fx%.2f", z.width, z.height);
            for (unsigned long i = 0, n = MSG(unsigned long)(reps, S("count")); i < n; i++) {
                id r = MSG(id, unsigned long)(reps, S("objectAtIndex:"), i);
                fprintf(stderr, " rep %s %ldx%ld", object_getClassName(r), MSG(long)(r, S("pixelsWide")), MSG(long)(r, S("pixelsHigh")));
            }
        }
    }
}
// LB_DUMP_LAYERS=1: the layer tree as well
static void LBDumpLayer(id l, int depth) {
    if (l == nil || depth > 80) return;
    CGRect f = R(l, "frame"), b = R(l, "bounds");
    id d = MSG(id)(l, S("delegate")), name = MSG(id)(l, S("name"));
    fprintf(stderr, "LB_LAYER %*s%s %p of %s frame %.3f,%.3f %.3fx%.3f bounds %.3f,%.3f%s%s", depth, "", object_getClassName(l), (void *) l, d ? object_getClassName(d) : "-",
            f.origin.x, f.origin.y, f.size.width, f.size.height, b.origin.x, b.origin.y, MSG(signed char)(l, S("isHidden")) ? " HIDDEN" : "", MSG(signed char)(l, S("masksToBounds")) ? " MASKS" : "");
    LBImageOf(l);
    if (name) fprintf(stderr, " \"%s\"", MSG(const char *)(name, S("UTF8String")));
    CGColorRef fill = MSG(CGColorRef)(l, S("backgroundColor")); float opacity = MSG(float)(l, S("opacity"));
    if (fill) { const CGFloat *v = CGColorGetComponents(fill); fprintf(stderr, " fill"); for (size_t i = 0, n = CGColorGetNumberOfComponents(fill); v && i < n; i++) fprintf(stderr, " %.2f", v[i]); }
    if (opacity != 1) fprintf(stderr, " opacity %.2f", opacity);
    id filter = MSG(id)(l, S("compositingFilter")); if (filter) fprintf(stderr, " filter %s", MSG(const char *)(MSG(id)(filter, S("description")), S("UTF8String")));
    if (class_getInstanceMethod(object_getClass(l), S("string"))) {
        id text = MSG(id)(l, S("string"));
        if (text && class_getInstanceMethod(object_getClass(text), S("UTF8String"))) fprintf(stderr, " text \"%.40s\"", MSG(const char *)(text, S("UTF8String")));
    }
    fputc('\n', stderr);
    id subs = MSG(id)(l, S("sublayers"));
    for (unsigned long i = 0, n = subs ? MSG(unsigned long)(subs, S("count")) : 0; i < n; i++) LBDumpLayer(MSG(id, unsigned long)(subs, S("objectAtIndex:"), i), depth + 1);
}

static void LBDumpView(id v, int depth) {
    if (v == nil || depth > 60) return;
    CGRect f = R(v, "frame"), b = R(v, "bounds");
    id text = nil;
    if (class_getInstanceMethod(object_getClass(v), S("stringValue"))) text = MSG(id)(v, S("stringValue"));
    fprintf(stderr, "LB_TREE %*s%s %p frame %.1f,%.1f %.1fx%.1f", depth, "", object_getClassName(v), (void *) v, f.origin.x, f.origin.y, f.size.width, f.size.height);
    if (b.origin.x != 0 || b.origin.y != 0 || b.size.width != f.size.width || b.size.height != f.size.height)
        fprintf(stderr, " bounds %.1f,%.1f %.1fx%.1f", b.origin.x, b.origin.y, b.size.width, b.size.height);
    fprintf(stderr, "%s%s%s mask %lu", MSG(signed char)(v, S("isHidden")) ? " HIDDEN" : "", MSG(signed char)(v, S("isFlipped")) ? " flipped" : "",
            MSG(id)(v, S("layer")) ? " layer" : "", MSG(unsigned long)(v, S("autoresizingMask")));
    LBImageOf(MSG(id)(v, S("layer")));
    const char *c = text ? MSG(const char *)(text, S("UTF8String")) : NULL;
    if (c && *c) fprintf(stderr, " \"%.40s\"", c);
    if (MSG(signed char, Class)(v, S("isKindOfClass:"), objc_getClass("NSButton"))) {
        id image = MSG(id)(v, S("image")), name = image ? MSG(id)(image, S("name")) : nil;
        if (image == nil) fprintf(stderr, " no image");
        else { CGSize z = MSG(CGSize)(image, S("size")); fprintf(stderr, " image %s %.0fx%.0f reps %lu", name ? MSG(const char *)(name, S("UTF8String")) : "unnamed", z.width, z.height, MSG(unsigned long)(MSG(id)(image, S("representations")), S("count"))); }
        id rep = image ? MSG(id)(MSG(id)(image, S("representations")), S("firstObject")) : nil;
        if (rep) fprintf(stderr, " %s %ldx%ld%s", object_getClassName(rep), MSG(long)(rep, S("pixelsWide")), MSG(long)(rep, S("pixelsHigh")), MSG(signed char)(image, S("isTemplate")) ? " template" : "");
        if (getenv("LB_DUMP_IMAGES") && image) { char path[200]; snprintf(path, sizeof path, "/private/tmp/lb-image-%p.tiff", (void *) v); MSG(signed char, id, signed char)(MSG(id)(image, S("TIFFRepresentation")), S("writeToFile:atomically:"), MSG(id, const char *)((id) objc_getClass("NSString"), S("stringWithUTF8String:"), path), 0); }
        fprintf(stderr, " action %s", MSG(SEL)(v, S("action")) ? sel_getName(MSG(SEL)(v, S("action"))) : "-");
    }
    fputc('\n', stderr);
    id subs = MSG(id)(v, S("subviews"));
    for (unsigned long i = 0, n = subs ? MSG(unsigned long)(subs, S("count")) : 0; i < n; i++)
        LBDumpView(MSG(id, unsigned long)(subs, S("objectAtIndex:"), i), depth + 1);
}

static void LBDumpLayersUnder(id v) {
    id layer = MSG(id)(v, S("layer")), subs = MSG(id)(v, S("subviews"));
    if (layer) { LBDumpLayer(layer, 0); return; }
    for (unsigned long i = 0, n = subs ? MSG(unsigned long)(subs, S("count")) : 0; i < n; i++) LBDumpLayersUnder(MSG(id, unsigned long)(subs, S("objectAtIndex:"), i));
}

static double due = -1;
static int done;
__attribute__((visibility("hidden"))) void LBDumpTreeAgain(void) { due = 0; done = 0; } // (wheel_test.m "tree")
__attribute__((visibility("hidden"))) void LBDumpTreeIfDue(void) {
    if (done || !pthread_main_np()) return;
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    double now = t.tv_sec + t.tv_nsec / 1e9;
    if (due < 0) {
        const char *v = getenv("LB_DUMP_TREE");
        if (v == NULL) { done = 1; return; }
        due = now + atof(v);
    }
    if (now < due) return;
    done = 1;
    const char *symbol = getenv("LB_PROBE_SYMBOL");
    if (symbol != NULL) { // where a named image comes from and whether it is a template
        id name = MSG(id, const char *)((id) objc_getClass("NSString"), S("stringWithUTF8String:"), symbol);
        id bundles = MSG(id)((id) objc_getClass("NSBundle"), S("allFrameworks"));
        bundles = MSG(id, id)(bundles, S("arrayByAddingObject:"), MSG(id)((id) objc_getClass("NSBundle"), S("mainBundle")));
        for (unsigned long i = 0, n = MSG(unsigned long)(bundles, S("count")); i < n; i++) {
            id b = MSG(id, unsigned long)(bundles, S("objectAtIndex:"), i), image = MSG(id, id)(b, S("imageForResource:"), name);
            if (image == nil) continue;
            CGSize size = MSG(CGSize)(image, S("size"));
            id reps = MSG(id)(image, S("representations")), path = MSG(id)(b, S("bundlePath"));
            fprintf(stderr, "LB_SYMBOL %s in %s: template %d size %.1fx%.1f rep %s\n", symbol, MSG(const char *)(path, S("UTF8String")), MSG(signed char)(image, S("isTemplate")),
                    size.width, size.height, MSG(unsigned long)(reps, S("count")) ? object_getClassName(MSG(id, unsigned long)(reps, S("objectAtIndex:"), 0)) : "-");
        }
    }
    Class app = objc_getClass("NSApplication");
    id screens = MSG(id)((id) objc_getClass("NSScreen"), S("screens"));
    for (unsigned long i = 0, n = MSG(unsigned long)(screens, S("count")); i < n; i++) {
        id s = MSG(id, unsigned long)(screens, S("objectAtIndex:"), i);
        CGRect f = R(s, "frame");
        fprintf(stderr, "LB_SCREEN %.0f,%.0f %.0fx%.0f scale %.2f\n", f.origin.x, f.origin.y, f.size.width, f.size.height, MSG(double)(s, S("backingScaleFactor")));
    }
    id windows = MSG(id)(MSG(id)((id) app, S("sharedApplication")), S("windows"));
    for (unsigned long i = 0, n = MSG(unsigned long)(windows, S("count")); i < n; i++) {
        id w = MSG(id, unsigned long)(windows, S("objectAtIndex:"), i);
        if (!MSG(signed char)(w, S("isVisible"))) continue;
        id title = MSG(id)(w, S("title"));
        fprintf(stderr, "LB_TREE WINDOW %s \"%s\"\n", object_getClassName(w), title ? MSG(const char *)(title, S("UTF8String")) : "");
        id top = MSG(id)(w, S("contentView"));
        for (id up = top; up != nil; up = MSG(id)(up, S("superview"))) top = up;
        LBDumpView(top, 0);
        if (getenv("LB_DUMP_LAYERS")) LBDumpLayersUnder(top);
    }
    fflush(stderr);
}
