// LogicBridge: the system font in the weights between regular and bold.
//
// CTFontCreateUIFontForLanguage() knows, beside the published kinds, 102 to 108: the system font as thin, light, ultra light,
// medium, semibold, heavy and black. Logic's drawings (MACore's MAFontWithNameAndSize) ask for "System-Medium" and the like
// this way. Here these kinds gave no font at all, and MAVectorUIKit stopped at the text ("nil key or object": 11 texts in
// Match EQ and BPM Counter were not drawn).
//
// +[NSFont fontWithName:size:] knows these names as well: the titles of the mixer's M, S, R, I and Bnc buttons (MAGUI's MAButtonNode) take
// "System-Regular" that way and put the answer into a dictionary without a check. Here it was nil, and the titles came in the font for texts
// without one, 12 instead of 11 points.
// LB_NO_SYSTEM_WEIGHTS=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef id (*Init)(id, SEL, uint32_t, CGFloat, id);
static Init sInit;
static CGFontRef (*sFace)(const void *, void *);

static id LBInitWithKind(id self, SEL cmd, uint32_t kind, CGFloat size, id language) {
    static const CGFloat weights[] = { -0.6, -0.4, -0.8, 0.23, 0.3, 0.56, 0.62 }; // (NSFontWeightThin and so on)
    if (kind < 102 || kind > 108) return sInit(self, cmd, kind, size, language);
    if (size == 0) size = 13; else if (!(size > 0)) size = 12; // (as for the other kinds)
    id font = ((id (*)(id, SEL, CGFloat, CGFloat)) objc_msgSend)((id) objc_getClass("NSFont"), sel_registerName("systemFontOfSize:weight:"), size, weights[kind - 102]);
    CGFontRef face = font && sFace ? sFace(font, NULL) : NULL;
    if (face == NULL) return sInit(self, cmd, 2, size, language); // the regular weight rather than none
    self = ((id (*)(id, SEL, CGFontRef, CGFloat)) objc_msgSend)(self, sel_registerName("initWithFont:size:"), face, size);
    CGFontRelease(face);
    return self;
}
static id (*sNamed)(id, SEL, id, CGFloat);
static id LBFontWithName(id self, SEL cmd, id name, CGFloat size) {
    id font = sNamed(self, cmd, name, size);
    if (font != nil || name == nil) return font;
    const char *text = ((const char *(*)(id, SEL)) objc_msgSend)(name, sel_registerName("UTF8String"));
    if (text == NULL || strncmp(text, "System-", 7) != 0) return nil;
    static const struct { const char *name; CGFloat weight; } known[] = { { "Regular", 0 }, { "Medium", 0.23 }, { "Semibold", 0.3 }, { "Bold", 0.4 }, { "Heavy", 0.56 }, { "Black", 0.62 },
        { "Light", -0.4 }, { "Thin", -0.6 }, { "Ultralight", -0.8 } };
    for (size_t i = 0; i < sizeof known / sizeof *known; i++)
        if (strcmp(text + 7, known[i].name) == 0)
            return ((id (*)(id, SEL, CGFloat, CGFloat)) objc_msgSend)(self, sel_registerName("systemFontOfSize:weight:"), size, known[i].weight);
    return nil;
}
__attribute__((constructor)) static void LBInstallSystemWeights(void) {
    if (getenv("LB_NO_SYSTEM_WEIGHTS") != NULL) return;
    Class fonts = objc_lookUpClass("NSFont");
    Method named = fonts ? class_getClassMethod(fonts, sel_registerName("fontWithName:size:")) : NULL;
    if (named != NULL) sNamed = (__typeof__(sNamed)) method_setImplementation(named, (IMP) LBFontWithName);
    Class cls = objc_lookUpClass("KTFont_FT"); SEL sel = sel_registerName("initWithUIFontType:size:language:");
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (m == NULL) return;
    sFace = (__typeof__(sFace)) dlsym(RTLD_DEFAULT, "CTFontCopyGraphicsFont");
    sInit = (Init) method_getImplementation(m);
    if (!class_addMethod(cls, sel, (IMP) LBInitWithKind, method_getTypeEncoding(m))) method_setImplementation(m, (IMP) LBInitWithKind);
}
