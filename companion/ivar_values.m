// LogicBridge: key-value coding reads instance variables that are no objects. The Foundation at hand reads each with object_getInstanceVariable(), which
// always copies a pointer's width: over the end of a char, an int or a float on the stack (Logic's Smart Tempo editor ended the program with it), and only
// the first eight bytes of a point or a rectangle. Here the variable is read where it lies, in its own size.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>
#define AT(type) (*(const type *) ((const char *) object + ivar_getOffset(variable)))
#define NUMBER(name, type) static id get##name(id object, SEL cmd, Ivar variable) { return [NSNumber numberWith##name: AT(type)]; }
NUMBER(Char, char) NUMBER(UnsignedChar, unsigned char) NUMBER(Short, short) NUMBER(UnsignedShort, unsigned short) NUMBER(Int, int) NUMBER(UnsignedInt, unsigned int) NUMBER(Long, long) NUMBER(UnsignedLong, unsigned long)
NUMBER(LongLong, long long) NUMBER(UnsignedLongLong, unsigned long long) NUMBER(Float, float) NUMBER(Double, double) NUMBER(Bool, bool)
static id getStruct(id object, SEL cmd, Ivar variable) { return [NSValue valueWithBytes: (const char *) object + ivar_getOffset(variable) objCType: ivar_getTypeEncoding(variable)]; }
static IMP getterFor(const char *type) {
    while (*type && strchr("rnNoORV", *type)) type++; // const and the like
    switch (*type) {
    case 'c': return (IMP) getChar; case 'C': return (IMP) getUnsignedChar; case 's': return (IMP) getShort; case 'S': return (IMP) getUnsignedShort; case 'i': return (IMP) getInt; case 'I': return (IMP) getUnsignedInt;
    case 'l': return (IMP) getLong; case 'L': return (IMP) getUnsignedLong; case 'q': return (IMP) getLongLong; case 'Q': return (IMP) getUnsignedLongLong; case 'f': return (IMP) getFloat; case 'd': return (IMP) getDouble; case 'B': return (IMP) getBool; }
    return NULL;
}
// A structure's encoding in the metadata has the names of its fields; the known ones get the encoding that NSValue compares with.
static id getRange(id object, SEL cmd, Ivar v) { Ivar variable = v; return [NSValue valueWithRange: AT(NSRange)]; }
static id getPoint(id object, SEL cmd, Ivar v) { Ivar variable = v; return [NSValue valueWithBytes: &AT(CGPoint) objCType: @encode(CGPoint)]; }
static id getSize(id object, SEL cmd, Ivar v) { Ivar variable = v; return [NSValue valueWithBytes: &AT(CGSize) objCType: @encode(CGSize)]; }
static id getRect(id object, SEL cmd, Ivar v) { Ivar variable = v; return [NSValue valueWithBytes: &AT(CGRect) objCType: @encode(CGRect)]; }

static id (*sInit)(id, SEL, Class, NSString *, Ivar);
static id initGetter(id self, SEL cmd, Class container, NSString *key, Ivar variable) {
    const char *t = variable ? ivar_getTypeEncoding(variable) : NULL; IMP get = t ? getterFor(t) : NULL;
    if (t && *t == '{') get = !strncmp(t, "{_NSRange=", 10) ? (IMP) getRange : !strncmp(t, "{CGPoint=", 9) || !strncmp(t, "{_NSPoint=", 10) ? (IMP) getPoint : !strncmp(t, "{CGSize=", 8) || !strncmp(t, "{_NSSize=", 9) ? (IMP) getSize : !strncmp(t, "{CGRect=", 8) || !strncmp(t, "{_NSRect=", 9) ? (IMP) getRect : (IMP) getStruct;
    if (!get) return sInit(self, cmd, container, key, variable);
    void *extra[1] = {variable}; struct objc_super up = {self, class_getSuperclass(objc_getClass("NSKeyValueIvarGetter"))};
    return ((id (*)(struct objc_super *, SEL, Class, NSString *, IMP, SEL, void **, NSUInteger)) objc_msgSendSuper)(&up, sel_registerName("initWithContainerClassID:key:implementation:selector:extraArguments:count:"), container, key, get, NULL, extra, 1);
}
__attribute__((constructor)) static void LBInstallIvarValues(void) {
    Method m = class_getInstanceMethod(objc_getClass("NSKeyValueIvarGetter"), sel_registerName("initWithContainerClassID:key:ivar:")); if (m) sInit = (id (*)(id, SEL, Class, NSString *, Ivar)) method_setImplementation(m, (IMP) initGetter);
}
