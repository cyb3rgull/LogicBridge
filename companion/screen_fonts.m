// LogicBridge: text is laid out with the fonts' exact advances.
//
// Up to OS X 10.7 the text system replaced a font of 16 points or less by its screen font, whose advances are whole points.
// Since 10.8 it does not: the default of NSFontDefaultScreenFontSubstitutionEnabled is NO (High Resolution Guidelines for OS X,
// "Floating-Point Glyph Advancements Result in Improved Text Layout"), for NSLayoutManager, cells and string drawing alike;
// usesScreenFonts is deprecated since 10.11. The layout manager here still started with screen fonts: at 13 points an "i" was
// 3 points wide instead of 3.14 and a "W" 13 instead of 12.5, letters stood unevenly, and sizes did not agree with Core Text.
// A program can still ask for screen fonts, by the user default or with setUsesScreenFonts:.
// LB_SCREEN_FONTS=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
#include <stdlib.h>

static IMP sInit, sInitCoder;
static BOOL wanted(void) { // (the user default, asked once)
    static int known = -1;
    if (known < 0) {
        id defaults = ((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSUserDefaults"), sel_registerName("standardUserDefaults"));
        id key = ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "NSFontDefaultScreenFontSubstitutionEnabled");
        known = defaults != nil && ((signed char (*)(id, SEL, id)) objc_msgSend)(defaults, sel_registerName("boolForKey:"), key) != 0;
    }
    return known;
}
static id exact(id manager) {
    if (manager != nil && !wanted()) ((void (*)(id, SEL, signed char)) objc_msgSend)(manager, sel_registerName("setUsesScreenFonts:"), 0);
    return manager;
}
// A CTFont may stand for an NSFont in text (they are toll-free bridged). Here it is an object of its own whose methods of the same
// names take glyphs of 16 bits: the layout manager gets the NSFont of it. (The screen font it used to ask for was one.)
static IMP sLayoutFont;
static Class sCoreTextFont;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static id LBLayoutFont(id self, SEL cmd, id font) {
    id result = ((id (*)(id, SEL, id)) sLayoutFont)(self, cmd, font);
    if (result == nil || !((signed char (*)(id, SEL, Class)) objc_msgSend)(result, sel_registerName("isKindOfClass:"), sCoreTextFont)) return result;
    static id lastFont, lastResult; // (runs of text have one font mostly)
    pthread_mutex_lock(&sLock);
    id known = lastFont == result ? ((id (*)(id, SEL)) objc_msgSend)(lastResult, sel_registerName("retain")) : nil;
    pthread_mutex_unlock(&sLock);
    if (known != nil) return ((id (*)(id, SEL)) objc_msgSend)(known, sel_registerName("autorelease"));
    id made = ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("NSFont"), sel_registerName("_fontWithCoreTextFont:"), result);
    if (made == nil) return result;
    id a = ((id (*)(id, SEL)) objc_msgSend)(result, sel_registerName("retain")), b = ((id (*)(id, SEL)) objc_msgSend)(made, sel_registerName("retain"));
    pthread_mutex_lock(&sLock);
    id oldFont = lastFont, oldResult = lastResult;
    lastFont = a; lastResult = b;
    pthread_mutex_unlock(&sLock);
    ((void (*)(id, SEL)) objc_msgSend)(oldFont, sel_registerName("release")); ((void (*)(id, SEL)) objc_msgSend)(oldResult, sel_registerName("release"));
    return made;
}
static id LBInit(id self, SEL cmd) { return exact(((id (*)(id, SEL)) sInit)(self, cmd)); }
static id LBInitCoder(id self, SEL cmd, id coder) { return exact(((id (*)(id, SEL, id)) sInitCoder)(self, cmd, coder)); }

__attribute__((constructor)) static void LBInstallScreenFonts(void) {
    Class c = objc_getClass("NSLayoutManager");
    if (getenv("LB_SCREEN_FONTS") || c == Nil || !class_getInstanceMethod(c, sel_registerName("setUsesScreenFonts:"))) return;
    // The class's own methods only: an inherited one belongs to NSObject.
    unsigned count = 0;
    Method *own = class_copyMethodList(c, &count);
    for (unsigned i = 0; i < count; i++) {
        SEL name = method_getName(own[i]);
        if (sel_isEqual(name, sel_registerName("init"))) sInit = method_setImplementation(own[i], (IMP) LBInit);
        if (sel_isEqual(name, sel_registerName("initWithCoder:"))) sInitCoder = method_setImplementation(own[i], (IMP) LBInitCoder);
    }
    free(own);
    Method layout = class_getInstanceMethod(c, sel_registerName("_layoutFontForFont:"));
    sCoreTextFont = objc_getClass("KTFont");
    if (layout && sCoreTextFont && class_getClassMethod(objc_getClass("NSFont"), sel_registerName("_fontWithCoreTextFont:"))) sLayoutFont = method_setImplementation(layout, (IMP) LBLayoutFont);
}
