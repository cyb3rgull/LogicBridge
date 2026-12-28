// LogicBridge R556: +[CIFilter filterWithName:] for the filters CoreImage only knows by name, and what the filters of a layer do to it.
//
// A program puts filters on a layer as an array of CIFilters. CoreImage here has classes for all of them, but most are plain objects and no filters, and
// then there was no filter at all: Drum Kit Designer puts the drum below the mouse closer with CIAffineTransform, added nil to its array and stopped
// ("Cannot insert nil into array"), so what comes after it in the same turn was never done. Those are filters now that keep what they are told; as before
// they make no picture of their own (-outputImage is nil). The renderer (fast_render.m) asks for the effect of a layer's filters: how bright
// (CIExposureAdjust: Drum Kit Designer dims every drum but the chosen one) and where (CIAffineTransform, CILanczosScaleTransform). LB_NO_FILTERS=1: as before.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static Class sFilter, sNamed;
static char sClassName, sValues, sLabel;
static id (*sWithName)(id, SEL, id);
static BOOL sOff;

static id filterWithName(id self, SEL cmd, id name) {
    id made = sWithName(self, cmd, name);
    const char *text = made == nil && name != nil ? MSG(const char *)(name, S("UTF8String")) : NULL;
    if (text == NULL || strncmp(text, "CI", 2) != 0 || objc_getClass(text) == Nil) return made;
    made = MSG(id)(MSG(id)((id) sNamed, S("alloc")), S("init"));
    if (made == nil) return nil;
    CFMutableDictionaryRef values = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    objc_setAssociatedObject(made, &sClassName, name, OBJC_ASSOCIATION_COPY);
    objc_setAssociatedObject(made, &sValues, (id) values, OBJC_ASSOCIATION_RETAIN);
    CFRelease(values);
    return MSG(id)(made, S("autorelease"));
}
static id className(id self, SEL cmd) { return objc_getAssociatedObject(self, &sClassName); }
static void setValue(id self, SEL cmd, id value, id key) {
    CFMutableDictionaryRef values = (CFMutableDictionaryRef) objc_getAssociatedObject(self, &sValues);
    if (values == NULL || key == nil) return;
    if (value) CFDictionarySetValue(values, key, value); else CFDictionaryRemoveValue(values, key);
}
static id valueOf(id self, SEL cmd, id key) {
    CFMutableDictionaryRef values = (CFMutableDictionaryRef) objc_getAssociatedObject(self, &sValues);
    return values && key ? (id) CFDictionaryGetValue(values, key) : nil;
}
static id inputKeys(id self, SEL cmd) {
    id values = objc_getAssociatedObject(self, &sValues);
    return values ? MSG(id)(values, S("allKeys")) : MSG(id)((id) objc_getClass("NSArray"), S("array"));
}
static id label(id self, SEL cmd) { return objc_getAssociatedObject(self, &sLabel); }
static void setLabel(id self, SEL cmd, id name) { objc_setAssociatedObject(self, &sLabel, name, OBJC_ASSOCIATION_COPY); }

static double number(id filter, const char *key, double none) {
    CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
    id v = MSG(id, id)(filter, S("valueForKey:"), (id) k);
    CFRelease(k);
    return v && class_respondsToSelector(object_getClass(v), S("doubleValue")) ? MSG(double)(v, S("doubleValue")) : none;
}
// Where the filters of a layer put it, in its own coordinates, and what they multiply its colours with (Core Image reckons in linear light: a stop is
// a factor of two there, and 2 to the 1/2.2 on the screen).
__attribute__((visibility("hidden"))) void LBFilterEffect(id filters, CGAffineTransform *place, float *gain) {
    *place = CGAffineTransformIdentity; *gain = 1;
    if (sOff || filters == nil) return;
    for (unsigned long i = 0, n = MSG(unsigned long)(filters, S("count")); i < n; i++) {
        id filter = MSG(id, unsigned long)(filters, S("objectAtIndex:"), i), name = sFilter && MSG(BOOL, Class)(filter, S("isKindOfClass:"), sFilter) ? MSG(id)(filter, S("className")) : nil;
        const char *kind = name ? MSG(const char *)(name, S("UTF8String")) : NULL;
        if (kind == NULL) continue;
        if (strcmp(kind, "CIExposureAdjust") == 0) {
            double stops = number(filter, "inputEV", 0);
            if (isfinite(stops)) *gain *= (float) pow(2, fmin(stops, 6) / 2.2);
        } else if (strcmp(kind, "CILanczosScaleTransform") == 0) {
            double scale = number(filter, "inputScale", 1), aspect = number(filter, "inputAspectRatio", 1);
            if (scale > 0 && aspect > 0 && isfinite(scale * aspect)) *place = CGAffineTransformConcat(*place, CGAffineTransformMakeScale(scale * aspect, scale));
        } else if (strcmp(kind, "CIAffineTransform") == 0) {
            id v = MSG(id, id)(filter, S("valueForKey:"), (id) CFSTR("inputTransform"));
            const char *type = v && class_respondsToSelector(object_getClass(v), S("objCType")) ? MSG(const char *)(v, S("objCType")) : NULL;
            if (type == NULL || strncmp(type, "{CGAffineTransform=", 19) != 0) continue;
            CGAffineTransform t; MSG(void, void *)(v, S("getValue:"), &t);
            if (isfinite(t.a + t.b + t.c + t.d + t.tx + t.ty)) *place = CGAffineTransformConcat(*place, t);
        }
    }
}
__attribute__((constructor)) static void LBInstallNamedFilters(void) { // (the frameworks of the application belong to the launch: CoreImage is there)
    sFilter = objc_getClass("CIFilter");
    sOff = getenv("LB_NO_FILTERS") != NULL;
    Method m = sFilter ? class_getClassMethod(sFilter, S("filterWithName:")) : NULL;
    if (sOff || m == NULL || (sNamed = objc_allocateClassPair(sFilter, "LBNamedFilter", 0)) == Nil) return;
    const struct { const char *name; IMP with; const char *types; } own[] = {{"className", (IMP) className, "@@:"}, {"setValue:forKey:", (IMP) setValue, "v@:@@"},
        {"valueForKey:", (IMP) valueOf, "@@:@"}, {"inputKeys", (IMP) inputKeys, "@@:"}};
    for (unsigned i = 0; i < sizeof own / sizeof *own; i++) class_addMethod(sNamed, S(own[i].name), own[i].with, own[i].types);
    objc_registerClassPair(sNamed);
    class_addMethod(sFilter, S("name"), (IMP) label, "@@:"); class_addMethod(sFilter, S("setName:"), (IMP) setLabel, "v@:@"); // (where it has none)
    sWithName = (id (*)(id, SEL, id)) method_setImplementation(m, (IMP) filterWithName);
}
