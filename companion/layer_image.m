// LogicBridge: an NSImage as a layer's contents is shown in the pixels of the layer (its contentsScale). An image made for
// screens of different scales carries one bitmap for each; the renderer asked for a bitmap of the layer's size in points,
// which is the one of scale 1, stretched and soft on any other screen.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static id (*sContents)(id, SEL, CGRect *);
static Class sImage;
static char sMadeKey;
extern char LBAskedAppearanceKey __attribute__((visibility("hidden"))); // quick_open.m
// How the renderer places the bitmap: it fills the layer, keeps its own shape, or is shown in its own size.
enum { LBFill, LBAspect, LBAspectFill, LBNatural };
typedef struct { CGSize size; CGFloat scale; void *appearance; unsigned long reps; long placing, generation; } LBImageKey; // size 0: a bitmap of the image, the same for every size
extern int LBPictureGeneration(void); // display_pass.m

static id LBDrawn(id image, CGFloat wide, CGFloat high) {
    CGRect r = CGRectMake(0, 0, ceil(wide - 1e-6), ceil(high - 1e-6));
    if (!(r.size.width >= 1) || !(r.size.height >= 1) || r.size.width > 16384 || r.size.height > 16384) return nil;
    return MSG(id, CGRect *, id, id)(image, S("CGImageForProposedRect:context:hints:"), &r, nil, nil);
}
static id LBMake(id image, const LBImageKey *key, id appearance, BOOL *own) {
    __block id made = nil;
    __block BOOL found = NO;
    void (^make)(void) = ^{
        // The bitmap with the fewest pixels that has as many as the image takes up at this scale (whole pixels: an image of
        // 66 points at 1.25 is made 82 pixels wide). Without one: drawn from a vector or by code, else the largest bitmap.
        CGFloat scale = key->scale;
        CGSize points = MSG(CGSize)(image, S("size"));
        id list = MSG(id)(image, S("representations")), enough = nil, largest = nil;
        long enoughPixels = 0, largestPixels = 0;
        BOOL drawable = NO;
        for (unsigned long i = 0; i < key->reps; i++) {
            id rep = MSG(id, unsigned long)(list, S("objectAtIndex:"), i);
            long wide = MSG(long)(rep, S("pixelsWide")), high = MSG(long)(rep, S("pixelsHigh"));
            if (wide <= 0 || high <= 0) { drawable = YES; continue; }
            if (!class_respondsToSelector(object_getClass(rep), S("CGImage"))) continue;
            if (wide > points.width * scale - 1 && high > points.height * scale - 1 && (enough == nil || wide * high < enoughPixels)) { enough = rep; enoughPixels = wide * high; }
            if (wide * high > largestPixels) { largest = rep; largestPixels = wide * high; }
        }
        id rep = enough ? enough : drawable ? nil : largest;
        if (rep && key->placing == LBNatural && // the renderer takes pixels / contentsScale as its size
            (fabs(MSG(long)(rep, S("pixelsWide")) - points.width * scale) > 1 || fabs(MSG(long)(rep, S("pixelsHigh")) - points.height * scale) > 1)) rep = nil;
        if (rep) { made = MSG(id)(rep, S("CGImage")); if (made) { found = YES; return; } }
        if (key->placing == LBFill) { made = LBDrawn(image, key->size.width * scale, key->size.height * scale); return; }
        CGFloat k = scale;
        CGFloat kx = points.width > 0 ? key->size.width / points.width : 1, ky = points.height > 0 ? key->size.height / points.height : 1;
        if (key->placing == LBAspect) k = fmin(kx, ky) * scale; else if (key->placing == LBAspectFill) k = fmax(kx, ky) * scale;
        made = LBDrawn(image, points.width * k, points.height * k);
    };
    // A drawing handler resolves its colors in the appearance of the view the layer belongs to.
    if (appearance && class_respondsToSelector(object_getClass(appearance), S("performAsCurrentDrawingAppearance:")))
        MSG(void, id)(appearance, S("performAsCurrentDrawingAppearance:"), (id) make);
    else make();
    *own = found;
    return made;
}

static id LBContents(id self, SEL cmd, CGRect *rect) {
    id contents = sContents(self, cmd, rect);
    if (contents == nil || rect == NULL || !MSG(signed char, Class)(contents, S("isKindOfClass:"), sImage)) return contents;
    CGFloat scale = MSG(CGFloat)(self, S("contentsScale"));
    if (!(scale > 0) || !(rect->size.width > 0) || !(rect->size.height > 0) || rect->size.width * scale > 16384 || rect->size.height * scale > 16384) return contents;
    id owner = MSG(id)(self, S("delegate")), appearance = nil;
    if (owner && class_respondsToSelector(object_getClass(owner), S("effectiveAppearance"))) appearance = MSG(id)(owner, S("effectiveAppearance"));
    else appearance = objc_getAssociatedObject(contents, &LBAskedAppearanceKey);
    id gravity = MSG(id)(self, S("contentsGravity"));
    const char *name = gravity ? MSG(const char *)(gravity, S("UTF8String")) : NULL;
    LBImageKey key;
    memset(&key, 0, sizeof key);
    key.placing = name == NULL || strcmp(name, "resize") == 0 ? LBFill : strcmp(name, "resizeAspect") == 0 ? LBAspect : strcmp(name, "resizeAspectFill") == 0 ? LBAspectFill : LBNatural;
    if (key.placing != LBNatural) key.size = rect->size;
    key.generation = LBPictureGeneration();
    key.scale = scale; key.appearance = (void *) appearance;
    key.reps = MSG(unsigned long)(MSG(id)(contents, S("representations")), S("count"));
    // Kept with the image, for a few layers that show it differently: [NSData of the key, bitmap, appearance]
    id kept = objc_getAssociatedObject(contents, &sMadeKey);
    for (unsigned long i = 0, n = kept ? MSG(unsigned long)(kept, S("count")) : 0; i < n; i++) {
        id entry = MSG(id, unsigned long)(kept, S("objectAtIndex:"), i);
        const LBImageKey *has = MSG(const void *)(MSG(id, unsigned long)(entry, S("objectAtIndex:"), 0), S("bytes"));
        LBImageKey want = key;
        if (has->size.width == 0) want.size = has->size;
        if (memcmp(has, &want, sizeof want) == 0) return MSG(id, unsigned long)(entry, S("objectAtIndex:"), 1);
    }
    BOOL own = NO;
    id made = LBMake(contents, &key, appearance, &own);
    static int trace = -1;
    static unsigned long makes;
    if (trace < 0) trace = getenv("LB_TRACE_LAYER_IMAGE") != NULL;
    if (trace) {
        size_t (*width)(void *) = (size_t (*)(void *)) dlsym(RTLD_DEFAULT, "CGImageGetWidth"), (*height)(void *) = (size_t (*)(void *)) dlsym(RTLD_DEFAULT, "CGImageGetHeight");
        fprintf(stderr, "LB_LAYER_IMAGE %lu %p %s %.1fx%.1f scale %.2f placing %ld reps %lu -> %zux%zu\n", ++makes, (void *) contents, owner ? object_getClassName(owner) : "-", rect->size.width,
                rect->size.height, scale, key.placing, key.reps, made && width ? width((void *) made) : 0, made && height ? height((void *) made) : 0);
    }
    if (made == nil) return contents;
    if (own) memset(&key.size, 0, sizeof key.size);
    Class array = objc_getClass("NSMutableArray");
    id entry = MSG(id)((id) array, S("array"));
    MSG(void, id)(entry, S("addObject:"), MSG(id, const void *, unsigned long)((id) objc_getClass("NSData"), S("dataWithBytes:length:"), &key, sizeof key));
    MSG(void, id)(entry, S("addObject:"), made);
    if (appearance) MSG(void, id)(entry, S("addObject:"), appearance);
    kept = objc_getAssociatedObject(contents, &sMadeKey);
    if (kept == nil) objc_setAssociatedObject(contents, &sMadeKey, kept = MSG(id)((id) array, S("array")), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (MSG(unsigned long)(kept, S("count")) >= 16) { // the bitmap of the oldest one may still be in use in this frame
        MSG(id)(MSG(id)(MSG(id, unsigned long)(kept, S("objectAtIndex:"), 0), S("retain")), S("autorelease"));
        MSG(void, unsigned long)(kept, S("removeObjectAtIndex:"), 0);
    }
    MSG(void, id)(kept, S("addObject:"), entry);
    return made;
}

// An image that changes loses the bitmaps made of it.
static void LBForget(id image) {
    id kept = objc_getAssociatedObject(image, &sMadeKey);
    if (kept == nil) return;
    MSG(id)(MSG(id)(kept, S("retain")), S("autorelease"));
    objc_setAssociatedObject(image, &sMadeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
#define LB_CHANGE(n) static void (*sChange##n)(id, SEL, id); static void LBChange##n(id self, SEL cmd, id value) { LBForget(self); sChange##n(self, cmd, value); LBForget(self); }
LB_CHANGE(0) LB_CHANGE(1) LB_CHANGE(2) LB_CHANGE(3) LB_CHANGE(4) LB_CHANGE(5) LB_CHANGE(6)

// R562: a layer given a colour of AppKit (MAVectorUIKit does so with the grid of MultiMeter's goniometer) takes the Core Graphics colour it stands for.
// The layer compared it as if it were one, and the exception ended the loading of the plug-in's view half way.
static Class sNSColor;
static void *plainColor(id color) { return color != nil && sNSColor != Nil && MSG(signed char, Class)(color, S("isKindOfClass:"), sNSColor) ? MSG(void *)(color, S("CGColor")) : (void *) color; }
#define LB_COLOR(n) static void (*sColor##n)(id, SEL, void *); static void LBColor##n(id self, SEL cmd, id color) { sColor##n(self, cmd, color != nil && object_getClass(color) != sPlainColor ? plainColor(color) : (void *) color); }
static Class sPlainColor;
LB_COLOR(1) LB_COLOR(2)
// R585: two patterns are not the same colour; the layer compares only the components, which are white for every one of them.
static void (*sColor0)(id, SEL, void *);
static void LBColor0(id self, SEL cmd, id color) {
    void *value = color != nil && object_getClass(color) != sPlainColor ? plainColor(color) : (void *) color;
    if (value != NULL && CGColorGetPattern((CGColorRef) value) != NULL) {
        CGColorRef old = MSG(CGColorRef)(self, S("backgroundColor"));
        if (old != NULL && CGColorGetPattern(old) != CGColorGetPattern((CGColorRef) value)) sColor0(self, cmd, NULL);
    }
    sColor0(self, cmd, value);
}
static void LBInstallLayerColors(Class layer) {
    sNSColor = objc_getClass("NSColor"); sPlainColor = objc_getClass("O2Color");
    struct { const char *name; void (**old)(id, SEL, void *); void (*changed)(id, SEL, id); } all[] = {
        {"setBackgroundColor:", &sColor0, LBColor0}, {"setBorderColor:", &sColor1, LBColor1}, {"setShadowColor:", &sColor2, LBColor2}};
    for (unsigned i = 0; layer && i < sizeof all / sizeof *all; i++) {
        Method m = class_getInstanceMethod(layer, S(all[i].name));
        if (m) *all[i].old = (void (*)(id, SEL, void *)) method_setImplementation(m, (IMP) all[i].changed);
    }
}

__attribute__((constructor)) static void LBInstallLayerImage(void) {
    LBInstallLayerColors(objc_getClass("CALayer"));
    if (getenv("LB_NO_LAYER_IMAGE_SCALE")) return;
    Class layer = objc_getClass("CALayer");
    sImage = objc_getClass("NSImage");
    Method m = layer ? class_getInstanceMethod(layer, S("_contentsForRendering:")) : NULL;
    if (m == NULL || sImage == Nil) { fprintf(stderr, "LB_LAYER_IMAGE not installed\n"); return; }
    sContents = (id (*)(id, SEL, CGRect *)) method_setImplementation(m, (IMP) LBContents);
    // Methods without an argument get an unused third one.
    struct { const char *name; void (**old)(id, SEL, id); void (*changed)(id, SEL, id); } changes[] = {
        {"recache", &sChange0, LBChange0}, {"addRepresentation:", &sChange1, LBChange1}, {"addRepresentations:", &sChange2, LBChange2},
        {"removeRepresentation:", &sChange3, LBChange3}, {"unlockFocus", &sChange4, LBChange4},
        {"setFlipped:", &sChange5, LBChange5}, {"setBackgroundColor:", &sChange6, LBChange6}};
    for (unsigned i = 0; i < sizeof changes / sizeof *changes; i++)
        if ((m = class_getInstanceMethod(sImage, S(changes[i].name))) != NULL) *changes[i].old = (void (*)(id, SEL, id)) method_setImplementation(m, (IMP) changes[i].changed);
}
