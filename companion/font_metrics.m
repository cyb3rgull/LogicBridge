// LogicBridge: the ascent of the system font.
//
// The font files of the SF Pro families that stand in for macOS's system font report an ascent of 1950/2048 em. The system
// font itself (.SFNS, .AppleSystemUIFont) reports 1980/2048 em; its lines are 16 points high at 13 points and 14 at 11,
// the heights of labels in every nib and in constraint-based layouts. With the files' ascent AppKit's line height (rounded
// ascent + rounded descent) came to 15 and 13, and labels cut the bottom or the top row of their text.
// [INFERRED: the em fraction is from memory of -[NSFont ascender] for the 13 point system font (12.568), not measured here;
// the line heights are those of Interface Builder's labels. The outlines are untouched, only the metric changes.]
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static IMP sAscender;
static char kSystemKey;

static CGFloat LBAscender(id self, SEL cmd) {
    CGFloat ascent = ((CGFloat (*)(id, SEL)) sAscender)(self, cmd);
    CGFloat size = ((CGFloat (*)(id, SEL)) objc_msgSend)(self, sel_registerName("pointSize"));
    if (!(size > 0) || fabs(ascent / size - 1950.0 / 2048) > 0.0002)
        return ascent;
    id known = objc_getAssociatedObject(self, &kSystemKey);
    if (known == nil) {
        id family = ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("familyName"));
        const char *name = family != nil ? ((const char *(*)(id, SEL)) objc_msgSend)(family, sel_registerName("UTF8String")) : NULL;
        BOOL system = name != NULL && (strncmp(name, "SF Pro", 6) == 0 || strncmp(name, "LB System", 9) == 0 || strncmp(name, ".SF", 3) == 0 || strncmp(name, ".AppleSystem", 12) == 0);
        known = (id) (system ? objc_getClass("NSString") : objc_getClass("NSObject")); // (two objects that live for ever)
        objc_setAssociatedObject(self, &kSystemKey, known, OBJC_ASSOCIATION_ASSIGN);
    }
    return known == (id) objc_getClass("NSString") ? size * 1980.0 / 2048 : ascent;
}

__attribute__((constructor)) static void LBInstallFontMetrics(void) {
    Class font = objc_getClass("KTFont");
    Method m = font != Nil ? class_getInstanceMethod(font, sel_registerName("ascender")) : NULL;
    if (m != NULL && getenv("LB_NO_SYSTEM_FONT_METRICS") == NULL)
        sAscender = method_setImplementation(m, (IMP) LBAscender);
}
