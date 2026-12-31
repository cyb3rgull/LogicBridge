// LogicBridge: only the layers that have animations are asked about them.
//
// For every frame QuartzCore here walked the whole layer tree of the window twice (2400 layers in Logic's main window): to start and
// advance animations, and to find out whether another frame is due (an animation running, a drawable waiting in a Metal layer, an
// asynchronous OpenGL layer). A tenth of the time of a scrolled list went into it, mostly for no animation at all.
// Here a list is kept of the layers that got an animation and still have one, and of the Metal and OpenGL layers in a context. The
// steps are QuartzCore's own (startAnimationsInLayer in CARenderer.m, layerTreeNeedsAnotherFrame and -timer: in CALayerContext.m).
// LB_NO_ANIMATION_LIST=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SEND(type, o, s) ((type (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s))
typedef struct { id *at; unsigned count, room; } List;
static List sAnimated, sSpecial; // retained
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static IMP sAdd, sSetContext, sBegin, sTimer;
static Class sMetal, sOpenGL, sProperty;
static ptrdiff_t oHidden, oRequested, oTimer, oRenderer, oRoot;
extern double CACurrentMediaTime(void);

static void add(List *l, id layer) {
    pthread_mutex_lock(&sLock);
    unsigned i = 0;
    while (i < l->count && l->at[i] != layer) i++;
    if (i == l->count) {
        if (l->count == l->room) {
            unsigned room = l->room ? l->room * 2 : 32;
            id *more = realloc(l->at, room * sizeof *more);
            if (more != NULL) { l->at = more; l->room = room; }
        }
        if (l->count < l->room) l->at[l->count++] = SEND(id, layer, "retain");
    }
    pthread_mutex_unlock(&sLock);
}
static void drop(List *l, id layer) {
    BOOL had = NO;
    pthread_mutex_lock(&sLock);
    for (unsigned i = 0; i < l->count; i++)
        if (l->at[i] == layer) { memmove(l->at + i, l->at + i + 1, (l->count - i - 1) * sizeof *l->at); l->count--; had = YES; break; }
    pthread_mutex_unlock(&sLock);
    if (had) SEND(void, layer, "release");
}
// The listed layers of a context, retained; the caller releases them and frees the array.
static id *copyOf(List *l, id context, unsigned *count) {
    pthread_mutex_lock(&sLock);
    id *copy = l->count ? malloc(l->count * sizeof *copy) : NULL;
    unsigned n = 0;
    for (unsigned i = 0; copy != NULL && i < l->count; i++)
        if (SEND(id, l->at[i], "_context") == context) copy[n++] = SEND(id, l->at[i], "retain");
    pthread_mutex_unlock(&sLock);
    *count = n;
    return copy;
}

static void LBAddAnimation(id self, SEL cmd, id animation, id key) {
    ((void (*)(id, SEL, id, id)) sAdd)(self, cmd, animation, key);
    static int trace = -1; // LB_TRACE_ANIMATIONS=1: every animation that is added
    if (trace < 0) trace = getenv("LB_TRACE_ANIMATIONS") != NULL;
    if (trace && animation != nil) {
        id path = sProperty != Nil && ((signed char (*)(id, SEL, Class)) objc_msgSend)(animation, sel_registerName("isKindOfClass:"), sProperty) ? SEND(id, animation, "keyPath") : nil;
        fprintf(stderr, "LB_ANIMATION %s (%s) key %s path %s %s begin %.3f for %.3f times %g back %d offset %.3f context %d\n", object_getClassName(self), SEND(id, self, "delegate") ? object_getClassName(SEND(id, self, "delegate")) : "-",
                key ? SEND(const char *, key, "UTF8String") : "-", path ? SEND(const char *, path, "UTF8String") : "-", object_getClassName(animation), SEND(double, animation, "beginTime"), SEND(double, animation, "duration"),
                SEND(float, animation, "repeatCount"), SEND(signed char, animation, "autoreverses"), SEND(double, animation, "timeOffset"), SEND(id, self, "_context") != nil);
    }
    if (animation != nil && SEND(id, self, "_context") != nil) add(&sAnimated, self); // (one without a window is listed when it gets one)
}
static BOOL animated(id layer) { id keys = SEND(id, layer, "animationKeys"); return keys != nil && SEND(unsigned long, keys, "count") != 0; }
static void LBSetContext(id self, SEL cmd, id context) {
    // (R559: known by class; every layer that enters or leaves a window was asked twice, by name.)
    static struct { Class of; signed char special; } known[64];
    Class own = object_getClass(self);
    const size_t slot = ((uintptr_t) own >> 4) % 64;
    BOOL special;
    if (pthread_main_np() && known[slot].of == own) special = known[slot].special;
    else {
        special = NO;
        for (Class c = own; c != Nil && !special; c = class_getSuperclass(c)) special = (sMetal && c == (Class) sMetal) || (sOpenGL && c == (Class) sOpenGL);
        if (pthread_main_np()) { known[slot].of = own; known[slot].special = special; }
    }
    if (special && context != nil) add(&sSpecial, self);
    const BOOL changes = SEND(id, self, "_context") != context;
    ((void (*)(id, SEL, id)) sSetContext)(self, cmd, context);
    if (special && context == nil) drop(&sSpecial, self);
    if (!changes) return;
    if (context == nil) drop(&sAnimated, self); // (the list keeps its layers alive)
    else if (animated(self)) add(&sAnimated, self);
}

static void advance(id layer, double now) {
    id keys = SEND(id, layer, "animationKeys");
    for (unsigned long i = 0, n = keys ? SEND(unsigned long, keys, "count") : 0; i < n; i++) {
        id key = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(keys, sel_registerName("objectAtIndex:"), i);
        id check = SEND(id, SEND(id, ((id (*)(id, SEL, id)) objc_msgSend)(layer, sel_registerName("animationForKey:"), key), "retain"), "autorelease");
        if (check == nil) continue;
        if (SEND(double, check, "beginTime") == 0.0) ((void (*)(id, SEL, double)) objc_msgSend)(check, sel_registerName("setBeginTime:"), now);
        if (now < SEND(double, check, "beginTime")) continue;
        // R583: a property the program's layer draws itself from (its needsDisplayForKey:) has a new value in every frame.
        if (sProperty != Nil && ((signed char (*)(id, SEL, Class)) objc_msgSend)(check, sel_registerName("isKindOfClass:"), sProperty)) {
            id path = SEND(id, check, "keyPath");
            if (path != nil && ((signed char (*)(id, SEL, id)) objc_msgSend)((id) object_getClass(layer), sel_registerName("needsDisplayForKey:"), path)) SEND(void, layer, "setNeedsDisplay");
        }
        float speed = SEND(float, check, "speed");
        double effective = INFINITY;
        if (speed > 0.0f) {
            double repeated = SEND(double, check, "repeatDuration");
            if (repeated > 0.0) {
                if (isfinite(repeated)) effective = repeated / speed;
            } else {
                double duration = SEND(double, check, "duration");
                if (isfinite(duration) && duration >= 0.0) {
                    double cycle = SEND(signed char, check, "autoreverses") ? duration * 2.0 : duration;
                    float times = SEND(float, check, "repeatCount");
                    double total = times > 0.0f ? cycle * times : cycle;
                    if (isfinite(total)) effective = total / speed;
                }
            }
        }
        ((void (*)(id, SEL, id, double, double)) objc_msgSend)(layer, sel_registerName("_stepAnimationForKey:currentTime:effectiveDuration:"), key, now, effective);
    }
}
static void LBBeginFrame(id self, SEL cmd, double now, void *stamp) {
    id root = SEND(id, self, "layer"), context = root ? SEND(id, root, "_context") : nil;
    if (root != nil && context == nil) { ((void (*)(id, SEL, double, void *)) sBegin)(self, cmd, now, stamp); return; } // (a renderer of its own)
    unsigned n = 0;
    id *layers = context ? copyOf(&sAnimated, context, &n) : NULL;
    for (unsigned i = 0; i < n; i++) {
        advance(layers[i], now);
        if (!animated(layers[i])) {
            drop(&sAnimated, layers[i]);
            if (animated(layers[i])) add(&sAnimated, layers[i]); // (another thread gave it one just now)
        }
        SEND(void, layers[i], "release");
    }
    free(layers);
}
static BOOL anotherFrame(id context) {
    unsigned n = 0;
    BOOL needed = NO;
    id *layers = copyOf(&sAnimated, context, &n);
    for (unsigned i = 0; i < n; i++) { if (!needed) needed = SEND(signed char, layers[i], "_hasActiveAnimations") != 0; SEND(void, layers[i], "release"); }
    free(layers);
    if (needed) return YES;
    layers = copyOf(&sSpecial, context, &n);
    for (unsigned i = 0; i < n; i++) {
        if (!needed) needed = sMetal && ((signed char (*)(id, SEL, Class)) objc_msgSend)(layers[i], sel_registerName("isKindOfClass:"), sMetal)
                                ? SEND(signed char, layers[i], "hasQueuedDrawables") != 0 : SEND(signed char, layers[i], "isAsynchronous") != 0;
        SEND(void, layers[i], "release");
    }
    free(layers);
    return needed;
}
#define IVAR(type, o, offset) (*(type *) ((char *) (void *) (o) + (offset)))
__attribute__((visibility("hidden"))) extern void LBDisplayBeforeFrame(void); // display_pass.m
__attribute__((visibility("hidden"))) extern signed char LBTimerMayWait(void);
static void LBTimerFired(id self, SEL cmd, id timer) {
    if (LBTimerMayWait()) return; // (fires again; what was asked for stays asked for)
    // (Everything asked for was drawn by the event loop's pass meanwhile and nothing goes on by itself: no frame.)
    BOOL stop = IVAR(signed char, self, oHidden) != 0 || (!IVAR(signed char, self, oRequested) && (IVAR(id, self, oRoot) == nil || !anotherFrame(self)));
    IVAR(signed char, self, oRequested) = NO; // before callbacks can ask for another frame
    if (!stop) {
        LBDisplayBeforeFrame();
        id renderer = IVAR(id, self, oRenderer);
        ((void (*)(id, SEL, double, void *)) objc_msgSend)(renderer, sel_registerName("beginFrameAtTime:timeStamp:"), CACurrentMediaTime(), NULL);
        SEND(void, self, "render");
        SEND(void, renderer, "endFrame");
        SEND(void, self, "flush");
        stop = !IVAR(signed char, self, oRequested) && (IVAR(id, self, oRoot) == nil || !anotherFrame(self));
    }
    if (stop) {
        id old = IVAR(id, self, oTimer);
        SEND(void, old, "invalidate"); SEND(void, old, "release");
        IVAR(id, self, oTimer) = nil;
    }
}

static BOOL offsetOf(Class c, const char *name, ptrdiff_t *offset) {
    Ivar v = class_getInstanceVariable(c, name);
    if (v == NULL) return NO;
    *offset = ivar_getOffset(v);
    return YES;
}
__attribute__((constructor)) static void LBInstallAnimationWalk(void) {
    if (getenv("LB_NO_ANIMATION_LIST")) return;
    Class layer = objc_getClass("CALayer"), context = objc_getClass("CALayerContext"), renderer = objc_getClass("CARenderer");
    sProperty = objc_getClass("CAPropertyAnimation"); sMetal = objc_getClass("CAMetalLayer"); sOpenGL = objc_getClass("CAOpenGLLayer");
    if (!layer || !context || !renderer || !offsetOf(context, "_hidden", &oHidden) || !offsetOf(context, "_renderRequested", &oRequested) || !offsetOf(context, "_timer", &oTimer) ||
        !offsetOf(context, "_renderer", &oRenderer) || !offsetOf(context, "_layer", &oRoot)) return;
    Method adding = class_getInstanceMethod(layer, sel_registerName("addAnimation:forKey:")), hosting = class_getInstanceMethod(layer, sel_registerName("_setContext:")),
           begin = class_getInstanceMethod(renderer, sel_registerName("beginFrameAtTime:timeStamp:")), fire = class_getInstanceMethod(context, sel_registerName("timer:"));
    if (!adding || !hosting || !begin || !fire || !class_getInstanceMethod(layer, sel_registerName("_hasActiveAnimations")) ||
        !class_getInstanceMethod(layer, sel_registerName("_stepAnimationForKey:currentTime:effectiveDuration:"))) return;
    sAdd = method_setImplementation(adding, (IMP) LBAddAnimation);
    sSetContext = method_setImplementation(hosting, (IMP) LBSetContext);
    sBegin = method_setImplementation(begin, (IMP) LBBeginFrame);
    sTimer = method_setImplementation(fire, (IMP) LBTimerFired);
}
