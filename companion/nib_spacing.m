// LogicBridge: the standard space between two controls in a nib.
//
// Interface Builder's standard space ("NSSpace") depends on what it is between. CoreAutoLayout takes 8 for all siblings; the frames in Apple's
// own nibs say: push buttons side by side 12, check boxes or radio buttons below each other 6, pop-up buttons below each other 10.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
enum { Other, Push, Toggle, PopUp };
static id (*sInit)(id, SEL, id);
static int kindOf(id view) {
    Class button = objc_getClass("NSButton");
    if (view == nil || !MSG(signed char, Class)(view, S("isKindOfClass:"), button)) return Other;
    if (MSG(signed char, Class)(view, S("isKindOfClass:"), objc_getClass("NSPopUpButton"))) return PopUp;
    id cell = MSG(id)(view, S("cell"));
    if (cell == nil || !MSG(signed char, SEL)(cell, S("respondsToSelector:"), S("_stockToggleKind"))) return Other;
    if (MSG(long)(cell, S("_stockToggleKind")) != 0) return Toggle;
    return MSG(signed char)(cell, S("_hasStockRoundedPushBezel")) ? Push : Other;
}
static id LBConstraintWithCoder(id self, SEL cmd, id coder) {
    self = sInit(self, cmd, coder);
    if (self == nil || MSG(double)(self, S("constant")) != 8) return self;
    id name = MSG(id, id)(coder, S("decodeObjectForKey:"), (id) CFSTR("NSSymbolicConstant"));
    if (name == nil || !MSG(signed char, id)(name, S("isEqualToString:"), (id) CFSTR("NSSpace"))) return self;
    int kind = kindOf(MSG(id)(self, S("firstItem")));
    if (kind == Other || kind != kindOf(MSG(id)(self, S("secondItem")))) return self;
    long side = MSG(long)(self, S("firstAttribute")); // 1 left, 2 right, 3 top, 4 bottom, 5 leading, 6 trailing
    BOOL across = side == 1 || side == 2 || side == 5 || side == 6, below = side == 3 || side == 4;
    double space = kind == Push && across ? 12 : kind == Toggle && below ? 6 : kind == PopUp && below ? 10 : 8;
    if (space != 8) MSG(void, double)(self, S("setConstant:"), space);
    return self;
}
__attribute__((constructor)) static void LBInstallNibSpacing(void) {
    Method m = class_getInstanceMethod(objc_getClass("NSLayoutConstraint"), S("initWithCoder:"));
    if (m == NULL || getenv("LB_NO_NIB_SPACING")) return;
    sInit = (void *) method_getImplementation(m);
    method_setImplementation(m, (IMP) LBConstraintWithCoder);
}
