// LogicBridge: JavaScriptCore's C interface (JSBase.h … JSTypedArray.h) as programs see it, and what the Objective-C half needs of the C half.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef const struct OpaqueJSContextGroup *JSContextGroupRef;
typedef const struct OpaqueJSContext *JSContextRef;
typedef struct OpaqueJSContext *JSGlobalContextRef;
typedef struct OpaqueJSString *JSStringRef;
typedef struct OpaqueJSClass *JSClassRef;
typedef struct OpaqueJSPropertyNameArray *JSPropertyNameArrayRef;
typedef struct OpaqueJSPropertyNameAccumulator *JSPropertyNameAccumulatorRef;
typedef const struct OpaqueJSValue *JSValueRef;
typedef struct OpaqueJSValue *JSObjectRef;
typedef uint16_t JSChar;
typedef void (*JSTypedArrayBytesDeallocator)(void *bytes, void *context);
typedef enum { kJSTypeUndefined, kJSTypeNull, kJSTypeBoolean, kJSTypeNumber, kJSTypeString, kJSTypeObject, kJSTypeSymbol, kJSTypeBigInt } JSType;
typedef enum { kJSTypedArrayTypeInt8Array, kJSTypedArrayTypeInt16Array, kJSTypedArrayTypeInt32Array, kJSTypedArrayTypeUint8Array, kJSTypedArrayTypeUint8ClampedArray, kJSTypedArrayTypeUint16Array,
    kJSTypedArrayTypeUint32Array, kJSTypedArrayTypeFloat32Array, kJSTypedArrayTypeFloat64Array, kJSTypedArrayTypeArrayBuffer, kJSTypedArrayTypeNone, kJSTypedArrayTypeBigInt64Array,
    kJSTypedArrayTypeBigUint64Array } JSTypedArrayType;
enum { kJSPropertyAttributeNone = 0, kJSPropertyAttributeReadOnly = 1 << 1, kJSPropertyAttributeDontEnum = 1 << 2, kJSPropertyAttributeDontDelete = 1 << 3 };
typedef unsigned JSPropertyAttributes;
enum { kJSClassAttributeNone = 0, kJSClassAttributeNoAutomaticPrototype = 1 << 1 };
typedef unsigned JSClassAttributes;
typedef void (*JSObjectInitializeCallback)(JSContextRef, JSObjectRef);
typedef void (*JSObjectFinalizeCallback)(JSObjectRef);
typedef bool (*JSObjectHasPropertyCallback)(JSContextRef, JSObjectRef, JSStringRef);
typedef JSValueRef (*JSObjectGetPropertyCallback)(JSContextRef, JSObjectRef, JSStringRef, JSValueRef *);
typedef bool (*JSObjectSetPropertyCallback)(JSContextRef, JSObjectRef, JSStringRef, JSValueRef, JSValueRef *);
typedef bool (*JSObjectDeletePropertyCallback)(JSContextRef, JSObjectRef, JSStringRef, JSValueRef *);
typedef void (*JSObjectGetPropertyNamesCallback)(JSContextRef, JSObjectRef, JSPropertyNameAccumulatorRef);
typedef JSValueRef (*JSObjectCallAsFunctionCallback)(JSContextRef, JSObjectRef function, JSObjectRef self, size_t, const JSValueRef[], JSValueRef *);
typedef JSObjectRef (*JSObjectCallAsConstructorCallback)(JSContextRef, JSObjectRef, size_t, const JSValueRef[], JSValueRef *);
typedef bool (*JSObjectHasInstanceCallback)(JSContextRef, JSObjectRef, JSValueRef, JSValueRef *);
typedef JSValueRef (*JSObjectConvertToTypeCallback)(JSContextRef, JSObjectRef, JSType, JSValueRef *);
typedef struct { const char *name; JSObjectGetPropertyCallback getProperty; JSObjectSetPropertyCallback setProperty; JSPropertyAttributes attributes; } JSStaticValue;
typedef struct { const char *name; JSObjectCallAsFunctionCallback callAsFunction; JSPropertyAttributes attributes; } JSStaticFunction;
typedef struct {
    int version;
    JSClassAttributes attributes;
    const char *className;
    JSClassRef parentClass;
    const JSStaticValue *staticValues;
    const JSStaticFunction *staticFunctions;
    JSObjectInitializeCallback initialize;
    JSObjectFinalizeCallback finalize;
    JSObjectHasPropertyCallback hasProperty;
    JSObjectGetPropertyCallback getProperty;
    JSObjectSetPropertyCallback setProperty;
    JSObjectDeletePropertyCallback deleteProperty;
    JSObjectGetPropertyNamesCallback getPropertyNames;
    JSObjectCallAsFunctionCallback callAsFunction;
    JSObjectCallAsConstructorCallback callAsConstructor;
    JSObjectHasInstanceCallback hasInstance;
    JSObjectConvertToTypeCallback convertToType;
} JSClassDefinition;
extern const JSClassDefinition kJSClassDefinitionEmpty;

JSContextGroupRef JSContextGroupCreate(void);
JSContextGroupRef JSContextGroupRetain(JSContextGroupRef);
void JSContextGroupRelease(JSContextGroupRef);
JSGlobalContextRef JSGlobalContextCreate(JSClassRef);
JSGlobalContextRef JSGlobalContextCreateInGroup(JSContextGroupRef, JSClassRef);
JSGlobalContextRef JSGlobalContextRetain(JSGlobalContextRef);
void JSGlobalContextRelease(JSGlobalContextRef);
JSObjectRef JSContextGetGlobalObject(JSContextRef);
JSContextGroupRef JSContextGetGroup(JSContextRef);
JSGlobalContextRef JSContextGetGlobalContext(JSContextRef);
JSStringRef JSGlobalContextCopyName(JSGlobalContextRef);
void JSGlobalContextSetName(JSGlobalContextRef, JSStringRef);

JSValueRef JSEvaluateScript(JSContextRef, JSStringRef, JSObjectRef, JSStringRef, int, JSValueRef *);
bool JSCheckScriptSyntax(JSContextRef, JSStringRef, JSStringRef, int, JSValueRef *);
void JSGarbageCollect(JSContextRef);

JSType JSValueGetType(JSContextRef, JSValueRef);
bool JSValueIsUndefined(JSContextRef, JSValueRef); bool JSValueIsNull(JSContextRef, JSValueRef); bool JSValueIsBoolean(JSContextRef, JSValueRef); bool JSValueIsNumber(JSContextRef, JSValueRef);
bool JSValueIsString(JSContextRef, JSValueRef); bool JSValueIsSymbol(JSContextRef, JSValueRef); bool JSValueIsObject(JSContextRef, JSValueRef); bool JSValueIsArray(JSContextRef, JSValueRef);
bool JSValueIsDate(JSContextRef, JSValueRef); bool JSValueIsObjectOfClass(JSContextRef, JSValueRef, JSClassRef);
JSTypedArrayType JSValueGetTypedArrayType(JSContextRef, JSValueRef, JSValueRef *);
bool JSValueIsEqual(JSContextRef, JSValueRef, JSValueRef, JSValueRef *); bool JSValueIsStrictEqual(JSContextRef, JSValueRef, JSValueRef);
bool JSValueIsInstanceOfConstructor(JSContextRef, JSValueRef, JSObjectRef, JSValueRef *);
JSValueRef JSValueMakeUndefined(JSContextRef); JSValueRef JSValueMakeNull(JSContextRef); JSValueRef JSValueMakeBoolean(JSContextRef, bool); JSValueRef JSValueMakeNumber(JSContextRef, double);
JSValueRef JSValueMakeString(JSContextRef, JSStringRef); JSValueRef JSValueMakeSymbol(JSContextRef, JSStringRef); JSValueRef JSValueMakeFromJSONString(JSContextRef, JSStringRef);
JSStringRef JSValueCreateJSONString(JSContextRef, JSValueRef, unsigned, JSValueRef *);
bool JSValueToBoolean(JSContextRef, JSValueRef); double JSValueToNumber(JSContextRef, JSValueRef, JSValueRef *); JSStringRef JSValueToStringCopy(JSContextRef, JSValueRef, JSValueRef *);
JSObjectRef JSValueToObject(JSContextRef, JSValueRef, JSValueRef *);
void JSValueProtect(JSContextRef, JSValueRef); void JSValueUnprotect(JSContextRef, JSValueRef);

JSClassRef JSClassCreate(const JSClassDefinition *); JSClassRef JSClassRetain(JSClassRef); void JSClassRelease(JSClassRef);
JSObjectRef JSObjectMake(JSContextRef, JSClassRef, void *); JSObjectRef JSObjectMakeFunctionWithCallback(JSContextRef, JSStringRef, JSObjectCallAsFunctionCallback);
JSObjectRef JSObjectMakeConstructor(JSContextRef, JSClassRef, JSObjectCallAsConstructorCallback); JSObjectRef JSObjectMakeArray(JSContextRef, size_t, const JSValueRef[], JSValueRef *);
JSObjectRef JSObjectMakeDate(JSContextRef, size_t, const JSValueRef[], JSValueRef *); JSObjectRef JSObjectMakeError(JSContextRef, size_t, const JSValueRef[], JSValueRef *);
JSObjectRef JSObjectMakeRegExp(JSContextRef, size_t, const JSValueRef[], JSValueRef *); JSObjectRef JSObjectMakeDeferredPromise(JSContextRef, JSObjectRef *, JSObjectRef *, JSValueRef *);
JSObjectRef JSObjectMakeFunction(JSContextRef, JSStringRef, unsigned, const JSStringRef[], JSStringRef, JSStringRef, int, JSValueRef *);
JSValueRef JSObjectGetPrototype(JSContextRef, JSObjectRef); void JSObjectSetPrototype(JSContextRef, JSObjectRef, JSValueRef);
bool JSObjectHasProperty(JSContextRef, JSObjectRef, JSStringRef); JSValueRef JSObjectGetProperty(JSContextRef, JSObjectRef, JSStringRef, JSValueRef *);
void JSObjectSetProperty(JSContextRef, JSObjectRef, JSStringRef, JSValueRef, JSPropertyAttributes, JSValueRef *); bool JSObjectDeleteProperty(JSContextRef, JSObjectRef, JSStringRef, JSValueRef *);
JSValueRef JSObjectGetPropertyAtIndex(JSContextRef, JSObjectRef, unsigned, JSValueRef *); void JSObjectSetPropertyAtIndex(JSContextRef, JSObjectRef, unsigned, JSValueRef, JSValueRef *);
void *JSObjectGetPrivate(JSObjectRef); bool JSObjectSetPrivate(JSObjectRef, void *);
bool JSObjectIsFunction(JSContextRef, JSObjectRef); JSValueRef JSObjectCallAsFunction(JSContextRef, JSObjectRef, JSObjectRef, size_t, const JSValueRef[], JSValueRef *);
bool JSObjectIsConstructor(JSContextRef, JSObjectRef); JSObjectRef JSObjectCallAsConstructor(JSContextRef, JSObjectRef, size_t, const JSValueRef[], JSValueRef *);
JSPropertyNameArrayRef JSObjectCopyPropertyNames(JSContextRef, JSObjectRef); JSPropertyNameArrayRef JSPropertyNameArrayRetain(JSPropertyNameArrayRef); void JSPropertyNameArrayRelease(JSPropertyNameArrayRef);
size_t JSPropertyNameArrayGetCount(JSPropertyNameArrayRef); JSStringRef JSPropertyNameArrayGetNameAtIndex(JSPropertyNameArrayRef, size_t); void JSPropertyNameAccumulatorAddName(JSPropertyNameAccumulatorRef, JSStringRef);

JSStringRef JSStringCreateWithCharacters(const JSChar *, size_t); JSStringRef JSStringCreateWithUTF8CString(const char *); JSStringRef JSStringRetain(JSStringRef); void JSStringRelease(JSStringRef);
size_t JSStringGetLength(JSStringRef); const JSChar *JSStringGetCharactersPtr(JSStringRef); size_t JSStringGetMaximumUTF8CStringSize(JSStringRef); size_t JSStringGetUTF8CString(JSStringRef, char *, size_t);
bool JSStringIsEqual(JSStringRef, JSStringRef); bool JSStringIsEqualToUTF8CString(JSStringRef, const char *);
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
JSStringRef JSStringCreateWithCFString(CFStringRef); CFStringRef JSStringCopyCFString(CFAllocatorRef, JSStringRef);
#endif

JSObjectRef JSObjectMakeTypedArray(JSContextRef, JSTypedArrayType, size_t, JSValueRef *);
JSObjectRef JSObjectMakeTypedArrayWithBytesNoCopy(JSContextRef, JSTypedArrayType, void *, size_t, JSTypedArrayBytesDeallocator, void *, JSValueRef *);
JSObjectRef JSObjectMakeTypedArrayWithArrayBuffer(JSContextRef, JSTypedArrayType, JSObjectRef, JSValueRef *);
JSObjectRef JSObjectMakeTypedArrayWithArrayBufferAndOffset(JSContextRef, JSTypedArrayType, JSObjectRef, size_t, size_t, JSValueRef *);
void *JSObjectGetTypedArrayBytesPtr(JSContextRef, JSObjectRef, JSValueRef *); size_t JSObjectGetTypedArrayLength(JSContextRef, JSObjectRef, JSValueRef *);
size_t JSObjectGetTypedArrayByteLength(JSContextRef, JSObjectRef, JSValueRef *); size_t JSObjectGetTypedArrayByteOffset(JSContextRef, JSObjectRef, JSValueRef *);
JSObjectRef JSObjectGetTypedArrayBuffer(JSContextRef, JSObjectRef, JSValueRef *); JSObjectRef JSObjectMakeArrayBufferWithBytesNoCopy(JSContextRef, void *, size_t, JSTypedArrayBytesDeallocator, void *, JSValueRef *);
void *JSObjectGetArrayBufferBytesPtr(JSContextRef, JSObjectRef, JSValueRef *); size_t JSObjectGetArrayBufferByteLength(JSContextRef, JSObjectRef, JSValueRef *);

// For lb_jsc_objc.m
void *LBJSContextGetOwner(JSContextRef); void LBJSContextSetOwner(JSContextRef, void *);
#ifdef __cplusplus
}
#endif
