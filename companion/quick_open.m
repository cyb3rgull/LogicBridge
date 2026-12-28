// LogicBridge: things a view needs again whenever it is shown are kept, not made anew (R548).
//
// - The keyboard layout. CoreGraphics built its table anew, asking Windows for every key with every modifier, whenever anyone asked for the current
//   layout; Logic does at every key press (17 ms each). One is kept for each layout of Windows' (its name tells them apart).
// - The picture of an image that draws itself (NSCustomImageRep) as the contents of a layer. -[NSImage layerContentsForContentsScale:] on macOS hands
//   out an object that draws when it is needed; here it drew at once. Logic's mixer asks for the symbols of all strips twice when it opens and shows
//   those of one time. Now the image itself is the contents: layer_image.m draws it for the layer when that is shown, once, in the appearance that was
//   the current one when it was asked for.
// LB_NO_QUICK_OPEN=1: off. LB_TRACE_CONTENTS=1: every bitmap made.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static id (*sLayout)(id, SEL);
static void (*sLayoutName)(char *, uint32_t);
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static struct { char name[128]; id layout; } sLayouts[8];
static id LBKeyboardLayout(id self, SEL cmd) { // (as created: the caller owns it)
    char name[128] = "";
    sLayoutName(name, sizeof name);
    if (!name[0]) return sLayout(self, cmd);
    pthread_mutex_lock(&sLock);
    int i = 0; while (i < 8 && sLayouts[i].layout != nil && strcmp(sLayouts[i].name, name) != 0) i++;
    id layout = i < 8 ? sLayouts[i].layout : nil;
    if (layout == nil && (layout = sLayout(self, cmd)) != nil && i < 8) { strcpy(sLayouts[i].name, name); sLayouts[i].layout = layout; }
    if (i < 8 && layout != nil) MSG(id)(layout, S("retain"));
    pthread_mutex_unlock(&sLock);
    return layout;
}
static id (*sLayerContents)(id, SEL, double);
__attribute__((visibility("hidden"))) char LBAskedAppearanceKey; // layer_image.m
static Class sCustom, sAppearance;
static id LBLayerContentsLater(id self, SEL cmd, double scale) {
    id reps = MSG(id)(self, S("representations"));
    CGSize size = MSG(CGSize)(self, S("size"));
    if (MSG(unsigned long)(reps, S("count")) != 1 || object_getClass(MSG(id, unsigned long)(reps, S("objectAtIndex:"), 0)) != sCustom || !(size.width > 0) || !(size.height > 0)) return sLayerContents(self, cmd, scale);
    objc_setAssociatedObject(self, &LBAskedAppearanceKey, MSG(id)((id) sAppearance, S("currentDrawingAppearance")), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return MSG(id)(MSG(id)(self, S("retain")), S("autorelease"));
}
static id LBLayerContents(id self, SEL cmd, double scale) {
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    id made = sLayerContents(self, cmd, scale);
    CGSize size = MSG(CGSize)(self, S("size"));
    id reps = MSG(id)(self, S("representations")), rep = MSG(unsigned long)(reps, S("count")) ? MSG(id, unsigned long)(reps, S("objectAtIndex:"), 0) : nil, name = MSG(id)(self, S("name"));
    fprintf(stderr, "LB_CONTENTS %.2f ms image %p %gx%g scale %g rep %s %p name %s made %s %p\n", (CFAbsoluteTimeGetCurrent() - t) * 1000, (void *) self, size.width, size.height, scale, rep ? object_getClassName(rep) : "-", (void *) rep,
            name ? MSG(const char *)(name, S("UTF8String")) : "-", made ? object_getClassName(made) : "-", (void *) made);
    return made;
}
__attribute__((constructor)) static void LBInstallQuickOpen(void) {
    if (getenv("LB_NO_QUICK_OPEN")) return;
    Class c = objc_getClass("CGSConnectionWin32");
    Method m = c ? class_getInstanceMethod(c, S("createKeyboardLayout")) : NULL;
    sLayoutName = (void (*)(char *, uint32_t)) dlsym(RTLD_DEFAULT, "lbws_keyboard_layout_name");
    if (m != NULL && sLayoutName != NULL) { sLayout = (id (*)(id, SEL)) method_getImplementation(m); method_setImplementation(m, (IMP) LBKeyboardLayout); }
    else fprintf(stderr, "LB_QUICK_OPEN no keyboard layouts (%d %d)\n", m != NULL, sLayoutName != NULL);
    c = objc_getClass("NSImage"); m = c ? class_getInstanceMethod(c, S("layerContentsForContentsScale:")) : NULL;
    if (m == NULL) { fprintf(stderr, "LB_QUICK_OPEN no layer contents\n"); return; }
    sCustom = objc_getClass("NSCustomImageRep"); sAppearance = objc_getClass("NSAppearance");
    BOOL later = getenv("LB_CONTENTS_AT_ONCE") == NULL && getenv("LB_NO_LAYER_IMAGE_SCALE") == NULL && sCustom && class_getClassMethod(sAppearance, S("currentDrawingAppearance"));
    if (later && getenv("LB_TRACE_CONTENTS") == NULL) { sLayerContents = (id (*)(id, SEL, double)) method_getImplementation(m); method_setImplementation(m, (IMP) LBLayerContentsLater); return; }
    if (getenv("LB_TRACE_CONTENTS")) { sLayerContents = (id (*)(id, SEL, double)) method_getImplementation(m); method_setImplementation(m, (IMP) LBLayerContents); }
}
