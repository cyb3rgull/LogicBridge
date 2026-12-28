// LogicBridge: key-value coding of a layer's Core Foundation-typed properties.
//
// A CALayer is a key-value coding container whose properties of CF types (CGColorRef, CGImageRef, CGPathRef,
// CFTypeRef - type encodings beginning with '^') are set and read through key-value coding as objects: Core Animation
// Programming Guide, "Key-Value Coding Extensions" ([layer setValue: (id) color forKey: @"backgroundColor"]). Foundation's
// NSObject key-value coding supports only object, number and structure types, so such a key went to
// -setValue:forUndefinedKey: and was only remembered. Logic's MAVectorUIKit applies the design parameters of its layers
// that way (design_font, font, foregroundColor, backgroundColor): its labels kept their default font (Marker Felt,
// substituted) instead of BlueGlyph and its colours, and Channel EQ's band symbols showed as letters.
//
// Here CALayer's -setValue:forUndefinedKey: and -valueForUndefinedKey: first call the key's accessor (-setKey: / -key,
// as key-value coding looks them up) when it takes or returns a pointer, with the value as the object; any other key is
// remembered as before.
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>
#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>

#include <stdio.h>
#include <dlfcn.h>
static IMP LBLayerOriginalSetValue, LBLayerOriginalValue;
static int LBTrace = -1;
static void LBTraceKey(const char *what, id self, SEL accessor, id value) {
    if (LBTrace < 0)
        LBTrace = getenv("LB_TRACE_LAYER_KVC") != NULL;
    if (!LBTrace)
        return;
    id text = value != nil ? ((id (*)(id, SEL)) objc_msgSend)(value, sel_registerName("description")) : nil;
    fprintf(stderr, "LB_LAYER_KVC %s %s %s %s %.160s\n", what, object_getClassName(self), sel_getName(accessor),
            value != nil ? object_getClassName(value) : "nil",
            text != nil ? ((const char *(*)(id, SEL)) objc_msgSend)(text, sel_registerName("UTF8String")) : "");
}

static SEL LBAccessor(id key, BOOL setter) {
    if (key == nil)
        return NULL;
    const char *name = ((const char *(*)(id, SEL)) objc_msgSend)(key, sel_registerName("UTF8String"));
    size_t length = name != NULL ? strlen(name) : 0;
    if (length == 0 || length > 200)
        return NULL;
    char buffer[208];
    if (setter) {
        memcpy(buffer, "set", 3);
        memcpy(buffer + 3, name, length);
        if (buffer[3] >= 'a' && buffer[3] <= 'z')
            buffer[3] = (char) (buffer[3] - 'a' + 'A');
        buffer[3 + length] = ':';
        buffer[4 + length] = '\0';
    } else {
        memcpy(buffer, name, length + 1);
    }
    return sel_registerName(buffer);
}

// A value fits a pointer-typed property when the property takes any CF object ('^v', CFTypeRef), or when it is an
// object of the CF type the pointer names ('^{CGColor=}' takes a CGColor, '^{__CTFont=}' a CTFont). Anything else
// (Logic's asset manager also offers unconverted strings such as "CGColorRefsRGBColor:{...}") stays an undefined key's
// value, as before: a CGColor setter given a string raised an exception in CGColorEqualToColor.
static BOOL LBValueFitsPointerType(id value, const char *type) {
    if (value == nil || strcmp(type, "^v") == 0)
        return YES;
    if (type[1] != '{')
        return NO;
    const char *name = type + 2;
    while (*name == '_')
        name++;
    size_t length = strcspn(name, "=}");
    if (length == 0 || length > 64)
        return NO;
    // Core Graphics and Core Text objects are Objective-C objects here whose CFTypeID does not tell them apart: their class
    // does.
    static const struct { const char *type, *cls; } classes[] = {
        {"CGColor", "O2Color"}, {"CGImage", "O2Image"}, {"CGPath", "O2Path"}, {"CGFont", "O2Font"},
        {"CTFont", "KTFont"}, {"CGColorSpace", "O2ColorSpace"},
        // the same types as QuartzCore's own methods are encoded here
        {"O2Color", "O2Color"}, {"O2Image", "O2Image"}, {"O2Path", "O2Path"}, {"O2MutablePath", "O2Path"},
        {"O2Font", "O2Font"}, {"KTFont", "KTFont"}, {"O2ColorSpace", "O2ColorSpace"}};
    for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++) {
        if (strlen(classes[i].type) != length || strncmp(classes[i].type, name, length) != 0)
            continue;
        Class cls = objc_getClass(classes[i].cls);
        for (Class c = object_getClass(value); c != Nil && cls != Nil; c = class_getSuperclass(c))
            if (c == cls)
                return YES;
        return NO;
    }
    // The type's own CFTypeID function (CGColorGetTypeID for CGColor, CTFontGetTypeID for CTFont).
    char symbol[96];
    memcpy(symbol, name, length);
    memcpy(symbol + length, "GetTypeID", sizeof("GetTypeID"));
    CFTypeID (*typeID)(void) = (CFTypeID (*)(void)) dlsym(RTLD_DEFAULT, symbol);
    return typeID != NULL && CFGetTypeID((CFTypeRef) value) == typeID();
}

static void LBLayerSetValueForKey(id self, SEL cmd, id value, id key) {
    SEL setter = LBAccessor(key, YES);
    Method method = setter != NULL ? class_getInstanceMethod(object_getClass(self), setter) : NULL;
    if (method != NULL && method_getNumberOfArguments(method) == 3) {
        char type[64];
        method_getArgumentType(method, 2, type, sizeof(type));
        static __thread id setting; // a setter that stores through key-value coding itself must not come back here
        static __thread SEL settingWith;
        if (type[0] == '^' && !(setting == self && settingWith == setter) && LBValueFitsPointerType(value, type)) {
            LBTraceKey("set", self, setter, value);
            id outer = setting;
            SEL outerWith = settingWith;
            setting = self; settingWith = setter;
            @try { ((void (*)(id, SEL, const void *)) objc_msgSend)(self, setter, (const void *) value); }
            @finally { setting = outer; settingWith = outerWith; }
            return;
        }
    }
    LBTraceKey("keep", self, setter != NULL ? setter : cmd, value);
    ((void (*)(id, SEL, id, id)) LBLayerOriginalSetValue)(self, cmd, value, key);
}

static id LBLayerValueForKey(id self, SEL cmd, id key) {
    SEL getter = LBAccessor(key, NO);
    Method method = getter != NULL ? class_getInstanceMethod(object_getClass(self), getter) : NULL;
    if (method != NULL && method_getNumberOfArguments(method) == 2) {
        char type[64];
        method_getReturnType(method, type, sizeof(type));
        // (only what the setter side takes too: not -zone)
        if (type[0] == '^' && class_getInstanceMethod(object_getClass(self), LBAccessor(key, YES)) != NULL) {
            LBTraceKey("get", self, getter, nil);
            return (id) ((const void *(*)(id, SEL)) objc_msgSend)(self, getter);
        }
    }
    return ((id (*)(id, SEL, id)) LBLayerOriginalValue)(self, cmd, key);
}

__attribute__((constructor)) static void LBInstallLayerKeyValueCoding(void) {
    Class layer = objc_getClass("CALayer");
    if (layer == Nil)
        return;
    // Foundation's key-value coding passes a key it has no supported accessor for to -setValue:forUndefinedKey: /
    // -valueForUndefinedKey:, which CALayer implements (an arbitrary key's value is remembered). The accessors of
    // CF-typed properties are tried there first, so nothing changes for any other key.
    Method set = class_getInstanceMethod(layer, sel_registerName("setValue:forUndefinedKey:"));
    Method get = class_getInstanceMethod(layer, sel_registerName("valueForUndefinedKey:"));
    if (set == NULL || get == NULL)
        return;
    LBLayerOriginalSetValue = method_setImplementation(set, (IMP) LBLayerSetValueForKey);
    LBLayerOriginalValue = method_setImplementation(get, (IMP) LBLayerValueForKey);
}

// CAEmitterCell: the class of the prefix had no methods at all, so the first message to it raised and the editor of the
// plug-in that sent it (Step FX, Phat FX: the glow under a dragged XY pad) was given up for the plain list of controls.
// A cell is a container of values here, as documented (each property, its default, a name, sub-cells, key-value coding).
// QUIRK: the particles themselves are not drawn; said once on stderr.
static const char LBCellKey;
static id LBCellValues(id cell, BOOL make) {
    id values = objc_getAssociatedObject(cell, &LBCellKey);
    if (values == nil && make) {
        values = ((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSMutableDictionary"), sel_registerName("dictionary"));
        objc_setAssociatedObject(cell, &LBCellKey, values, OBJC_ASSOCIATION_RETAIN);
    }
    return values;
}
static id LBCellString(const char *text) {
    return ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), text);
}
static id LBCellRead(id cell, const char *key) {
    return ((id (*)(id, SEL, id)) objc_msgSend)(LBCellValues(cell, NO), sel_registerName("objectForKey:"), LBCellString(key));
}
static void LBCellWrite(id cell, const char *key, id value) {
    id values = LBCellValues(cell, YES);
    if (value != nil)
        ((void (*)(id, SEL, id, id)) objc_msgSend)(values, sel_registerName("setObject:forKey:"), value, LBCellString(key));
    else
        ((void (*)(id, SEL, id)) objc_msgSend)(values, sel_registerName("removeObjectForKey:"), LBCellString(key));
}
static double LBCellNumber(id cell, const char *key, double other) {
    id value = LBCellRead(cell, key);
    return value != nil ? ((double (*)(id, SEL)) objc_msgSend)(value, sel_registerName("doubleValue")) : other;
}
static void LBCellPut(id cell, const char *key, double value) {
    LBCellWrite(cell, key, ((id (*)(id, SEL, double)) objc_msgSend)((id) objc_getClass("NSNumber"), sel_registerName("numberWithDouble:"), value));
}
#define LB_CELL_NUMBERS(X) \
    X(float, birthRate, BirthRate, 0) X(float, lifetime, Lifetime, 0) X(float, lifetimeRange, LifetimeRange, 0) \
    X(CGFloat, emissionLatitude, EmissionLatitude, 0) X(CGFloat, emissionLongitude, EmissionLongitude, 0) X(CGFloat, emissionRange, EmissionRange, 0) \
    X(CGFloat, velocity, Velocity, 0) X(CGFloat, velocityRange, VelocityRange, 0) \
    X(CGFloat, xAcceleration, XAcceleration, 0) X(CGFloat, yAcceleration, YAcceleration, 0) X(CGFloat, zAcceleration, ZAcceleration, 0) \
    X(CGFloat, scale, Scale, 1) X(CGFloat, scaleRange, ScaleRange, 0) X(CGFloat, scaleSpeed, ScaleSpeed, 0) \
    X(CGFloat, spin, Spin, 0) X(CGFloat, spinRange, SpinRange, 0) \
    X(float, redRange, RedRange, 0) X(float, greenRange, GreenRange, 0) X(float, blueRange, BlueRange, 0) X(float, alphaRange, AlphaRange, 0) \
    X(float, redSpeed, RedSpeed, 0) X(float, greenSpeed, GreenSpeed, 0) X(float, blueSpeed, BlueSpeed, 0) X(float, alphaSpeed, AlphaSpeed, 0) \
    X(CGFloat, contentsScale, ContentsScale, 1) X(float, minificationFilterBias, MinificationFilterBias, 0) \
    X(CFTimeInterval, beginTime, BeginTime, 0) X(CFTimeInterval, duration, Duration, 0) X(CFTimeInterval, timeOffset, TimeOffset, 0) \
    X(float, speed, Speed, 1) X(float, repeatCount, RepeatCount, 0) X(CFTimeInterval, repeatDuration, RepeatDuration, 0)
#define LB_CELL_OBJECTS(X) \
    X(name, Name) X(contents, Contents) X(color, Color) X(emitterCells, EmitterCells) X(style, Style) \
    X(magnificationFilter, MagnificationFilter) X(minificationFilter, MinificationFilter) X(fillMode, FillMode)
#define X(type, key, Key, other) \
    static type LBCell_##key(id cell, SEL _cmd) { return (type) LBCellNumber(cell, #key, other); } \
    static void LBCell_set##Key(id cell, SEL _cmd, type value) { LBCellPut(cell, #key, value); }
LB_CELL_NUMBERS(X)
#undef X
#define X(key, Key) \
    static id LBCell_##key(id cell, SEL _cmd) { return LBCellRead(cell, #key); } \
    static void LBCell_set##Key(id cell, SEL _cmd, id value) { LBCellWrite(cell, #key, value); }
LB_CELL_OBJECTS(X)
#undef X
static BOOL LBCell_isEnabled(id cell, SEL _cmd) { return LBCellNumber(cell, "enabled", 1) != 0; }
static void LBCell_setEnabled(id cell, SEL _cmd, BOOL value) { LBCellPut(cell, "enabled", value ? 1 : 0); }
static CGRect LBCell_contentsRect(id cell, SEL _cmd) {
    id value = LBCellRead(cell, "contentsRect");
    return value != nil ? ((CGRect (*)(id, SEL)) objc_msgSend_stret)(value, sel_registerName("rectValue")) : CGRectMake(0, 0, 1, 1);
}
static void LBCell_setContentsRect(id cell, SEL _cmd, CGRect rect) {
    LBCellWrite(cell, "contentsRect", ((id (*)(id, SEL, CGRect)) objc_msgSend)((id) objc_getClass("NSValue"), sel_registerName("valueWithRect:"), rect));
}
static BOOL LBCell_shouldArchive(id cell, SEL _cmd, id key) { return YES; }
static id LBCell_valueForUndefinedKey(id cell, SEL _cmd, id key) {
    return ((id (*)(id, SEL, id)) objc_msgSend)(LBCellValues(cell, NO), sel_registerName("objectForKey:"), key);
}
static void LBCell_setUndefined(id cell, SEL _cmd, id value, id key) {
    const char *name = ((const char *(*)(id, SEL)) objc_msgSend)(key, sel_registerName("UTF8String"));
    if (name != NULL)
        LBCellWrite(cell, name, value);
}
static id LBCell_make(id cls, SEL _cmd) {
    static BOOL said;
    if (!said) {
        said = YES;
        fprintf(stderr, "LogicBridge: particles (CAEmitterLayer) are not drawn\n");
    }
    id cell = ((id (*)(id, SEL)) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)(cls, sel_registerName("alloc")), sel_registerName("init"));
    return ((id (*)(id, SEL)) objc_msgSend)(cell, sel_registerName("autorelease"));
}
static id LBCell_defaultForKey(id cls, SEL _cmd, id key) { return nil; }
__attribute__((constructor)) static void LBInstallEmitterCell(void) {
    Class cls = objc_getClass("CAEmitterCell");
    if (cls == Nil || class_getInstanceMethod(cls, sel_registerName("setBirthRate:")) != NULL)
        return;
#define X(type, key, Key, other) \
    class_addMethod(cls, sel_registerName(#key), (IMP) LBCell_##key, sizeof(type) == 4 ? "f@:" : "d@:"); \
    class_addMethod(cls, sel_registerName("set" #Key ":"), (IMP) LBCell_set##Key, sizeof(type) == 4 ? "v@:f" : "v@:d");
    LB_CELL_NUMBERS(X)
#undef X
#define X(key, Key) \
    class_addMethod(cls, sel_registerName(#key), (IMP) LBCell_##key, "@@:"); \
    class_addMethod(cls, sel_registerName("set" #Key ":"), (IMP) LBCell_set##Key, "v@:@");
    LB_CELL_OBJECTS(X)
#undef X
    class_addMethod(cls, sel_registerName("isEnabled"), (IMP) LBCell_isEnabled, "c@:");
    class_addMethod(cls, sel_registerName("setEnabled:"), (IMP) LBCell_setEnabled, "v@:c");
    class_addMethod(cls, sel_registerName("contentsRect"), (IMP) LBCell_contentsRect, "{CGRect={CGPoint=dd}{CGSize=dd}}@:");
    class_addMethod(cls, sel_registerName("setContentsRect:"), (IMP) LBCell_setContentsRect, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
    class_addMethod(cls, sel_registerName("shouldArchiveValueForKey:"), (IMP) LBCell_shouldArchive, "c@:@");
    class_addMethod(cls, sel_registerName("valueForUndefinedKey:"), (IMP) LBCell_valueForUndefinedKey, "@@:@");
    class_addMethod(cls, sel_registerName("setValue:forUndefinedKey:"), (IMP) LBCell_setUndefined, "v@:@@");
    class_addMethod(object_getClass(cls), sel_registerName("emitterCell"), (IMP) LBCell_make, "@@:");
    class_addMethod(object_getClass(cls), sel_registerName("defaultValueForKey:"), (IMP) LBCell_defaultForKey, "@@:@");
}
