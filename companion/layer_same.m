// LogicBridge: setting a text or gradient layer's property to the value it already has draws nothing new.
//
// Logic (MAGUI's text nodes, the event list, value displays) sets all of a layer's properties on every update, mostly to
// what they are. QuartzCore here marked the layer for display each time, so unchanged labels were drawn and uploaded to
// the GPU again. CAShapeLayer has the same check in QuartzCore itself (CAShapeLayer-unchanged-values.patch).
// The layers copy strings and arrays, so a kept value cannot have been changed from outside.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdlib.h>
#include <string.h>

#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
enum { kMaxHooks = 24 };
typedef struct { Class cls; SEL set, get; IMP original; } LBHooked;
static LBHooked sHooks[kMaxHooks];
static int sHookCount;

static const LBHooked *LBFind(id self, SEL set) {
    for (Class c = object_getClass(self); c != Nil; c = class_getSuperclass(c))
        for (int i = 0; i < sHookCount; i++)
            if (sHooks[i].cls == c && sHooks[i].set == set) return &sHooks[i];
    abort(); // only installed through LBHook
}
static void LBSetObject(id self, SEL cmd, id value) {
    const LBHooked *h = LBFind(self, cmd);
    id old = MSG(id)(self, h->get);
    // (the kept value is the layer's own copy, so the same object is an immutable one)
    if (old == value || (old != nil && value != nil && MSG(signed char, id)(old, sel_registerName("isEqual:"), value))) return;
    ((void (*)(id, SEL, id)) h->original)(self, cmd, value);
}
static void LBSetPointer(id self, SEL cmd, void *value) {
    const LBHooked *h = LBFind(self, cmd);
    if (MSG(void *)(self, h->get) == value) return;
    ((void (*)(id, SEL, void *)) h->original)(self, cmd, value);
}
static void LBSetColor(id self, SEL cmd, CGColorRef value) {
    const LBHooked *h = LBFind(self, cmd);
    CGColorRef old = MSG(CGColorRef)(self, h->get);
    if (old == value || (old != NULL && value != NULL && CGColorEqualToColor(old, value))) return;
    ((void (*)(id, SEL, CGColorRef)) h->original)(self, cmd, value);
}
static BOOL LBIsColor(id o) {
    Class color = objc_getClass("O2Color");
    for (Class c = object_getClass(o); c != Nil && color != Nil; c = class_getSuperclass(c))
        if (c == color) return YES;
    return NO;
}
static void LBSetColors(id self, SEL cmd, id value) { // an array of CGColors, usually made anew each time
    const LBHooked *h = LBFind(self, cmd);
    id old = MSG(id)(self, h->get);
    SEL count = sel_registerName("count"), at = sel_registerName("objectAtIndex:");
    if (old == value) return;
    if (old != nil && value != nil) {
        unsigned long n = MSG(unsigned long)(old, count), i = 0;
        if (MSG(unsigned long)(value, count) == n)
            for (; i < n; i++) {
                id a = MSG(id, unsigned long)(old, at, i), b = MSG(id, unsigned long)(value, at, i);
                if (a != b && !(LBIsColor(a) && LBIsColor(b) && CGColorEqualToColor((CGColorRef) a, (CGColorRef) b))) break;
            }
        if (n > 0 && i == n) return;
    }
    ((void (*)(id, SEL, id)) h->original)(self, cmd, value);
}
static void LBSetFloat(id self, SEL cmd, CGFloat value) {
    const LBHooked *h = LBFind(self, cmd);
    if (MSG(CGFloat)(self, h->get) == value) return;
    ((void (*)(id, SEL, CGFloat)) h->original)(self, cmd, value);
}
static void LBSetFlag(id self, SEL cmd, signed char value) {
    const LBHooked *h = LBFind(self, cmd);
    if (!MSG(signed char)(self, h->get) == !value) return;
    ((void (*)(id, SEL, signed char)) h->original)(self, cmd, value);
}
static void LBSetPoint(id self, SEL cmd, CGPoint value) {
    const LBHooked *h = LBFind(self, cmd);
    CGPoint old = MSG(CGPoint)(self, h->get);
    if (old.x == value.x && old.y == value.y) return;
    ((void (*)(id, SEL, CGPoint)) h->original)(self, cmd, value);
}
static void LBHook(const char *cls, const char *set, const char *get, IMP imp, const char *argument) {
    Class c = objc_getClass(cls);
    Method m = c ? class_getInstanceMethod(c, sel_registerName(set)) : NULL;
    if (m == NULL || sHookCount == kMaxHooks || !class_getInstanceMethod(c, sel_registerName(get))) return;
    char type[64] = {0};
    method_getArgumentType(m, 2, type, sizeof(type) - 1);
    if (strncmp(type, argument, strlen(argument)) != 0) return;
    // only the class's own method: an inherited one belongs to every layer
    if (class_getInstanceMethod(class_getSuperclass(c), sel_registerName(set)) == m) return;
    sHooks[sHookCount] = (LBHooked) {c, sel_registerName(set), sel_registerName(get), method_getImplementation(m)};
    sHookCount++;
    method_setImplementation(m, imp);
}
__attribute__((constructor)) static void LBInstallSameValues(void) {
    if (getenv("LB_NO_SAME_VALUES") != NULL) return;
    LBHook("CATextLayer", "setString:", "string", (IMP) LBSetObject, "@");
    LBHook("CATextLayer", "setFont:", "font", (IMP) LBSetPointer, "^");
    LBHook("CATextLayer", "setFontSize:", "fontSize", (IMP) LBSetFloat, "d");
    LBHook("CATextLayer", "setForegroundColor:", "foregroundColor", (IMP) LBSetColor, "^");
    LBHook("CATextLayer", "setWrapped:", "isWrapped", (IMP) LBSetFlag, "c");
    LBHook("CATextLayer", "setAlignmentMode:", "alignmentMode", (IMP) LBSetObject, "@");
    LBHook("CATextLayer", "setTruncationMode:", "truncationMode", (IMP) LBSetObject, "@");
    LBHook("CAGradientLayer", "setColors:", "colors", (IMP) LBSetColors, "@");
    LBHook("CAGradientLayer", "setLocations:", "locations", (IMP) LBSetObject, "@");
    LBHook("CAGradientLayer", "setStartPoint:", "startPoint", (IMP) LBSetPoint, "{CGPoint");
    LBHook("CAGradientLayer", "setEndPoint:", "endPoint", (IMP) LBSetPoint, "{CGPoint");
    LBHook("CAGradientLayer", "setType:", "type", (IMP) LBSetObject, "@");
}
