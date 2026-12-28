// LogicBridge: the family name of the system font.
//
// On macOS the system font's family is ".AppleSystemUIFont"; here it named the font files that stand in for it ("SF Pro
// Text"). Programs recognise the system font by that name: Logic's isGalaSystemFont() (MACore) asks for the prefix
// ".AppleSystemUI" and then moves the text of its value fields up by two points; without it "0.370", "2400 ms" or the filter
// name in Retro Synth stood two points too low.
// Only the answer to familyName changes. Font descriptors, and the questions the font manager answers about a family of this
// name, go on using the family of the files. A font asked for by the files' own name ("SFProText-Regular") is not told apart
// from the system font: AppKit turns the system font into that name (nsFontFromCoreTextFont).
// LB_NO_SYSTEM_FONT_FAMILY=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdlib.h>
#include <string.h>

static IMP sFamily, sDescriptor, sWithFamily, sMembers;
static _Thread_local int tFiles; // > 0: the family of the files is wanted
static id sName;

static const char *text(id string) { return string ? ((const char *(*)(id, SEL)) objc_msgSend)(string, sel_registerName("UTF8String")) : NULL; }
static BOOL ours(const char *name) { // (not the rounded and monospaced designs)
    return name != NULL && (strcmp(name, "SF Pro Text") == 0 || strcmp(name, "SF Pro Display") == 0 || strcmp(name, "SF Pro") == 0 || strcmp(name, "LB System Text") == 0 || strcmp(name, "LB System Display") == 0 || strcmp(name, "San Francisco") == 0);
}
static id LBFamilyName(id self, SEL cmd) {
    id family = ((id (*)(id, SEL)) sFamily)(self, cmd);
    return tFiles == 0 && ours(text(family)) ? sName : family;
}
static id LBFontDescriptor(id self, SEL cmd) {
    tFiles++;
    id descriptor = ((id (*)(id, SEL)) sDescriptor)(self, cmd);
    tFiles--;
    return descriptor;
}
// The family of the files, for the name a program got from familyName.
static id files(id family) {
    const char *name = text(family);
    if (name == NULL || strcmp(name, ".AppleSystemUIFont") != 0) return family;
    id font = ((id (*)(id, SEL, CGFloat)) objc_msgSend)((id) objc_getClass("NSFont"), sel_registerName("systemFontOfSize:"), 13);
    id real = font ? ((id (*)(id, SEL)) sFamily)(font, sel_registerName("familyName")) : nil;
    return real ?: family;
}
static id LBWithFamily(id self, SEL cmd, id family, unsigned long traits, long weight, CGFloat size) {
    return ((id (*)(id, SEL, id, unsigned long, long, CGFloat)) sWithFamily)(self, cmd, files(family), traits, weight, size);
}
static id LBMembers(id self, SEL cmd, id family) { return ((id (*)(id, SEL, id)) sMembers)(self, cmd, files(family)); }

static IMP hook(const char *className, const char *name, IMP with) {
    Class c = objc_getClass(className);
    Method m = c ? class_getInstanceMethod(c, sel_registerName(name)) : NULL;
    return m ? method_setImplementation(m, with) : NULL;
}
__attribute__((constructor)) static void LBInstallFontFamily(void) {
    if (getenv("LB_NO_SYSTEM_FONT_FAMILY")) return;
    Class font = objc_getClass("NSFont"), manager = objc_getClass("NSFontManager");
    if (!font || !manager || !class_getInstanceMethod(font, sel_registerName("familyName")) || !class_getInstanceMethod(font, sel_registerName("fontDescriptor")) ||
        !class_getInstanceMethod(manager, sel_registerName("fontWithFamily:traits:weight:size:")) || !class_getInstanceMethod(manager, sel_registerName("availableMembersOfFontFamily:"))) return;
    sName = ((id (*)(id, SEL)) objc_msgSend)(((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), ".AppleSystemUIFont"), sel_registerName("retain"));
    sFamily = class_getMethodImplementation(font, sel_registerName("familyName")); // (needed by the others at once)
    sDescriptor = hook("NSFont", "fontDescriptor", (IMP) LBFontDescriptor);
    sWithFamily = hook("NSFontManager", "fontWithFamily:traits:weight:size:", (IMP) LBWithFamily);
    sMembers = hook("NSFontManager", "availableMembersOfFontFamily:", (IMP) LBMembers);
    hook("NSFont", "familyName", (IMP) LBFamilyName);
}
