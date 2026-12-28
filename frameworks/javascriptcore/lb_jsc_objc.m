// LogicBridge: JavaScriptCore.framework's Objective-C half (JSContext, JSValue, JSVirtualMachine, JSManagedValue, JSExport) on its C interface (lb_jsc.c).
// No ARC. Not there: structures as arguments of exported methods, and a JSManagedValue holds its value strongly (its owner lets go of it, not the collector).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <ctype.h>
#include <math.h>
#include "lb_jsc.h"

@class JSContext, JSValue;
@interface JSVirtualMachine : NSObject { @public JSContextGroupRef _group; NSMutableArray *_managed; } @end
@interface JSContext : NSObject { @public JSGlobalContextRef _ref; JSVirtualMachine *_machine; JSValue *_exception; void (^_handler)(JSContext *, JSValue *); NSMutableDictionary *_wrappers, *_constructors, *_prototypes; } @end
@interface JSValue : NSObject { @public JSContext *_context; JSValueRef _ref; } @end
@interface JSManagedValue : NSObject { @public JSValue *_value; } @end
@interface JSContext (LB) + (JSContext *)contextWithJSGlobalContextRef:(JSGlobalContextRef)ref; - (void)_lbRaise:(JSValueRef)e; @end
@interface JSValue (LB) + (JSValue *)valueWithJSValueRef:(JSValueRef)v inContext:(JSContext *)c; - (id)toObject; - (NSString *)toString; - (void)setObject:(id)o forKeyedSubscript:(id)k; - (JSValue *)objectForKeyedSubscript:(id)k; @end

NSString *const JSPropertyDescriptorWritableKey = @"writable", *const JSPropertyDescriptorEnumerableKey = @"enumerable", *const JSPropertyDescriptorConfigurableKey = @"configurable";
NSString *const JSPropertyDescriptorValueKey = @"value", *const JSPropertyDescriptorGetKey = @"get", *const JSPropertyDescriptorSetKey = @"set";

static JSStringRef textOf(NSString *s) { return JSStringCreateWithCFString((CFStringRef) s); }
static NSString *stringOf(JSStringRef s) { if (!s) return nil; NSString *r = (NSString *) JSStringCopyCFString(NULL, s); JSStringRelease(s); return [r autorelease]; }
static JSObjectRef builtin(JSContextRef c, const char *name) { JSStringRef s = JSStringCreateWithUTF8CString(name); JSValueRef v = JSObjectGetProperty(c, JSContextGetGlobalObject(c), s, NULL); JSStringRelease(s); return (JSObjectRef) v; }

// ---- calls from JavaScript that are running, for +currentContext and so on
typedef struct Call { JSContext *context; JSValue *self, *callee; NSArray *arguments; struct Call *before; } Call;
static _Thread_local Call *sCall;

// ---- native functions: a block, or a method of an exported protocol
typedef struct { id target; SEL selector; BOOL onClass, constructor; char *types; Class cls; } Native; // target: the block, or nil for a method of `this`
static JSClassRef sObjectClass, sFunctionClass;
static JSValueRef callNative(JSContextRef, JSObjectRef, JSObjectRef, size_t, const JSValueRef[], JSValueRef *);
static JSObjectRef constructNative(JSContextRef, JSObjectRef, size_t, const JSValueRef[], JSValueRef *);
static void freeObject(JSObjectRef o) { id object = JSObjectGetPrivate(o); [object release]; }
static void freeNative(JSObjectRef o) { Native *n = JSObjectGetPrivate(o); if (n) { [n->target release]; free(n->types); free(n); } }
static void classes(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        JSClassDefinition d = kJSClassDefinitionEmpty; d.className = "Object"; d.finalize = freeObject; sObjectClass = JSClassCreate(&d);
        d = kJSClassDefinitionEmpty; d.className = "Function"; d.finalize = freeNative; d.callAsFunction = callNative; d.callAsConstructor = constructNative; sFunctionClass = JSClassCreate(&d);
    });
}
static JSObjectRef makeNative(JSContextRef c, id target, SEL selector, BOOL onClass, const char *types, Class cls) {
    Native *n = calloc(1, sizeof *n); n->target = [target retain]; n->selector = selector; n->onClass = onClass; n->types = strdup(types ? types : "v"); n->cls = cls; n->constructor = cls != Nil;
    classes();
    return JSObjectMake(c, sFunctionClass, n);
}
static JSValueRef fromObject(JSContext *, id, CFMutableDictionaryRef);
static id toObject(JSContext *, JSValueRef, CFMutableDictionaryRef);

static const char *nextType(const char *t, char *kind, char *name, size_t room) { // one type of a method's or block's encoding
    name[0] = 0;
    while (*t && strchr("rnNoORVA", *t)) t++;
    *kind = *t;
    if (*t == '^') { char k, n[64]; t = nextType(t + 1, &k, n, sizeof n); }
    else if (*t == '{' || *t == '(' || *t == '[') { char open = *t, shut = open == '{' ? '}' : open == '(' ? ')' : ']'; int depth = 0; do { if (*t == open) depth++; if (*t == shut) depth--; t++; } while (*t && depth); }
    else if (*t) {
        t++;
        if (*kind == '@' && *t == '?') { *kind = '?'; t++; if (*t == '<') { int depth = 0; do { if (*t == '<') depth++; if (*t == '>') depth--; t++; } while (*t && depth); } }
        else if (*kind == '@' && *t == '"') { const char *end = strchr(t + 1, '"'); if (end) { size_t n = (size_t) (end - t - 1); if (n >= room) n = room - 1; memcpy(name, t + 1, n); name[n] = 0; t = end + 1; } }
    }
    while (isdigit((unsigned char) *t) || *t == '-' || *t == '+') t++;
    return t;
}
static JSValueRef throwText(JSContextRef c, JSValueRef *exception, NSString *text) { JSStringRef s = textOf(text); JSValueRef v = JSValueMakeString(c, s); JSStringRelease(s); *exception = JSObjectMakeError(c, 1, &v, NULL); return NULL; }

// Calls `target` as its types say. Whole numbers and pointers go in one set of registers, floating point in another, so one shape of call serves all of them.
static JSValueRef invoke(JSContext *context, id target, SEL selector, const char *types, size_t n, const JSValueRef args[], JSValueRef *exception) {
    uint64_t whole[14] = {0}; double real[8] = {0}; int wholes = 0, reals = 0; char kind, back, name[128];
    const char *t = nextType(types, &back, name, sizeof name);
    t = nextType(t, &kind, name, sizeof name); whole[wholes++] = (uint64_t) target;
    if (selector) { t = nextType(t, &kind, name, sizeof name); whole[wholes++] = (uint64_t) selector; }
    for (size_t i = 0; *t; i++) {
        t = nextType(t, &kind, name, sizeof name);
        JSValueRef v = i < n ? args[i] : JSValueMakeUndefined(context->_ref); uint64_t w = 0; double d = 0; BOOL isReal = NO;
        switch (kind) {
            case '@': {
                id o; Class cls = name[0] ? objc_getClass(name) : Nil; JSValue *value = [JSValue valueWithJSValueRef:v inContext:context];
                if (cls == [JSValue class]) o = value;
                else if (cls == [NSString class]) o = i < n ? [value toString] : nil;
                else { o = toObject(context, v, NULL); if (cls && o && ![o isKindOfClass:cls]) { if (cls == [NSNumber class]) o = [NSNumber numberWithDouble:JSValueToNumber(context->_ref, v, exception)]; else o = nil; } }
                w = (uint64_t) o; break;
            }
            case '#': w = (uint64_t) toObject(context, v, NULL); break;
            case 'B': case 'c': if (JSValueIsBoolean(context->_ref, v) || kind == 'B') { w = JSValueToBoolean(context->_ref, v); break; } // fall through
            case 'C': case 's': case 'S': case 'i': case 'I': case 'l': case 'L': case 'q': case 'Q': { double x = JSValueToNumber(context->_ref, v, exception); w = isfinite(x) ? x < 0 ? (uint64_t) (int64_t) x : (uint64_t) x : 0; break; }
            case 'd': d = JSValueToNumber(context->_ref, v, exception); isReal = YES; break;
            case 'f': { float f = (float) JSValueToNumber(context->_ref, v, exception); memcpy(&d, &f, 4); isReal = YES; break; }
            default: return throwText(context->_ref, exception, [NSString stringWithFormat:@"argument %d of %s cannot be passed", (int) i + 1, selector ? sel_getName(selector) : "the block"]);
        }
        if (*exception) return NULL;
        if (isReal ? reals == 8 : wholes == 14) return throwText(context->_ref, exception, @"too many arguments");
        if (isReal) real[reals++] = d; else whole[wholes++] = w;
    }
    void *f = selector ? (void *) objc_msgSend : ((void **) target)[2]; // (a block's code is its third word)
    #define SHAPE(R) ((R (*)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, double, double, double, double, double, double, double, double, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t)) f) \
        (whole[0], whole[1], whole[2], whole[3], whole[4], whole[5], real[0], real[1], real[2], real[3], real[4], real[5], real[6], real[7], whole[6], whole[7], whole[8], whole[9], whole[10], whole[11], whole[12], whole[13])
    JSContextRef c = context->_ref;
    switch (back) {
        case 'v': SHAPE(void); return JSValueMakeUndefined(c);
        case '@': case '?': case '#': return fromObject(context, SHAPE(id), NULL);
        case 'B': return JSValueMakeBoolean(c, SHAPE(bool));
        case 'c': return JSValueMakeBoolean(c, SHAPE(signed char) != 0); // (BOOL here)
        case 'C': return JSValueMakeNumber(c, SHAPE(unsigned char)); case 's': return JSValueMakeNumber(c, SHAPE(short)); case 'S': return JSValueMakeNumber(c, SHAPE(unsigned short));
        case 'i': return JSValueMakeNumber(c, SHAPE(int)); case 'I': return JSValueMakeNumber(c, SHAPE(unsigned)); case 'l': case 'q': return JSValueMakeNumber(c, (double) SHAPE(int64_t)); case 'L': case 'Q': return JSValueMakeNumber(c, (double) SHAPE(uint64_t));
        case 'f': return JSValueMakeNumber(c, SHAPE(float)); case 'd': return JSValueMakeNumber(c, SHAPE(double));
        default: return throwText(c, exception, @"the result cannot be passed");
    }
}
static JSValueRef run(JSContextRef ctx, JSObjectRef f, JSObjectRef self, id target, SEL selector, const char *types, size_t n, const JSValueRef args[], JSValueRef *exception) {
    JSContext *context = [JSContext contextWithJSGlobalContextRef:JSContextGetGlobalContext(ctx)];
    NSAutoreleasePool *pool = [NSAutoreleasePool new]; // (the result is JavaScript's own before the pool goes)
    NSMutableArray *all = [NSMutableArray array];
    for (size_t i = 0; i < n; i++) [all addObject:[JSValue valueWithJSValueRef:args[i] inContext:context]];
    Call call = {context, self ? [JSValue valueWithJSValueRef:self inContext:context] : nil, [JSValue valueWithJSValueRef:f inContext:context], all, sCall};
    JSValue *before = [context->_exception retain]; [context->_exception release]; context->_exception = nil;
    sCall = &call;
    JSValueRef thrown = NULL, r = NULL;
    @try { r = invoke(context, target, selector, types, n, args, &thrown); } @finally { sCall = call.before; }
    if (!thrown && context->_exception) thrown = context->_exception->_ref; // (native code throws by setting the context's exception)
    if (thrown) { JSValueProtect(ctx, thrown); *exception = thrown; r = NULL; } else if (r) JSValueProtect(ctx, r);
    [context->_exception release]; context->_exception = before;
    [pool drain];
    if (thrown) JSValueUnprotect(ctx, thrown); else if (r) JSValueUnprotect(ctx, r);
    return r;
}
static JSValueRef callNative(JSContextRef c, JSObjectRef f, JSObjectRef self, size_t n, const JSValueRef args[], JSValueRef *exception) {
    Native *native = JSObjectGetPrivate(f);
    if (native->constructor) return throwText(c, exception, @"a constructor needs `new`");
    if (native->target) return run(c, f, self, native->target, NULL, native->types, n, args, exception);
    id target = nil;
    if (self && JSValueIsObjectOfClass(c, self, sObjectClass)) target = JSObjectGetPrivate(self);
    else if (self && JSValueIsObjectOfClass(c, self, sFunctionClass)) target = ((Native *) JSObjectGetPrivate(self))->cls;
    if (!target || ![target respondsToSelector:native->selector]) return throwText(c, exception, @"self type check failed for Objective-C instance method");
    return run(c, f, self, target, native->selector, native->types, n, args, exception);
}

// ---- JSExport: what the protocols of a class that are JSExport's give to JavaScript
static NSString *scriptName(SEL selector) { // moveX:toY: is moveXToY
    NSArray *parts = [NSStringFromSelector(selector) componentsSeparatedByString:@":"]; NSMutableString *s = [NSMutableString stringWithString:[parts objectAtIndex:0]];
    for (NSUInteger i = 1; i < [parts count]; i++) { NSString *p = [parts objectAtIndex:i]; if ([p length]) { [s appendString:[[p substringToIndex:1] uppercaseString]]; [s appendString:[p substringFromIndex:1]]; } }
    return s;
}
static const char *typesIn(Protocol *p, SEL s, BOOL required, BOOL instance) {
    extern const char *_protocol_getMethodTypeEncoding(Protocol *, SEL, BOOL, BOOL) __attribute__((weak_import));
    const char *t = _protocol_getMethodTypeEncoding ? _protocol_getMethodTypeEncoding(p, s, required, instance) : NULL; // (with the classes of the arguments)
    return t ? t : protocol_getMethodDescription(p, s, required, instance).types;
}
static void put(JSContext *c, JSObjectRef on, NSString *name, JSValueRef v, JSPropertyAttributes a) { JSStringRef s = textOf(name); JSObjectSetProperty(c->_ref, on, s, v, a, NULL); JSStringRelease(s); }
static void exportProtocol(JSContext *c, Protocol *p, Class cls, JSObjectRef on, BOOL instance, NSMutableSet *done) {
    Protocol *root = objc_getProtocol("JSExport"); NSString *key = [NSString stringWithUTF8String:protocol_getName(p)];
    if (!root || protocol_isEqual(p, root) || !protocol_conformsToProtocol(p, root) || [done containsObject:key]) return;
    [done addObject:key];
    unsigned n = 0; Protocol **up = protocol_copyProtocolList(p, &n);
    for (unsigned i = 0; i < n; i++) exportProtocol(c, up[i], cls, on, instance, done);
    free(up);
    NSMutableSet *accessors = [NSMutableSet set]; NSMutableDictionary *renamed = [NSMutableDictionary dictionary];
    if (instance) {
        objc_property_t *props = protocol_copyPropertyList(p, &n); JSObjectRef define = NULL;
        for (unsigned i = 0; i < n; i++) {
            NSString *name = [NSString stringWithUTF8String:property_getName(props[i])]; char *g = property_copyAttributeValue(props[i], "G"), *s = property_copyAttributeValue(props[i], "S"), *ro = property_copyAttributeValue(props[i], "R");
            SEL get = g ? sel_registerName(g) : NSSelectorFromString(name), set = s ? sel_registerName(s) : NSSelectorFromString([NSString stringWithFormat:@"set%@%@:", [[name substringToIndex:1] uppercaseString], [name substringFromIndex:1]]);
            const char *gt = typesIn(p, get, YES, YES), *st = typesIn(p, set, YES, YES); if (!gt) gt = typesIn(p, get, NO, YES); if (!st) st = typesIn(p, set, NO, YES);
            [accessors addObject:NSStringFromSelector(get)]; [accessors addObject:NSStringFromSelector(set)];
            if (gt) {
                if (!define) { JSStringRef t = JSStringCreateWithUTF8CString("(function(o,n,g,s){Object.defineProperty(o,n,{get:g,set:s,enumerable:false,configurable:true})})"); define = (JSObjectRef) JSEvaluateScript(c->_ref, t, NULL, NULL, 1, NULL); JSStringRelease(t); }
                JSStringRef t = textOf(name); JSValueRef a[4] = {on, JSValueMakeString(c->_ref, t), makeNative(c->_ref, nil, get, NO, gt, Nil), !ro && st ? makeNative(c->_ref, nil, set, NO, st, Nil) : JSValueMakeUndefined(c->_ref)}; JSStringRelease(t);
                JSObjectCallAsFunction(c->_ref, define, NULL, 4, a, NULL);
            }
            free(g); free(s); free(ro);
        }
        free(props);
    }
    struct objc_method_description *m = protocol_copyMethodDescriptionList(p, NO, instance, &n); // JSExportAs(name, method) is an optional method "method__JS_EXPORT_AS__name:"
    for (unsigned i = 0; i < n; i++) { NSArray *parts = [NSStringFromSelector(m[i].name) componentsSeparatedByString:@"__JS_EXPORT_AS__"]; if ([parts count] == 2) { NSString *as = [parts objectAtIndex:1]; if ([as hasSuffix:@":"]) as = [as substringToIndex:[as length] - 1]; [renamed setObject:as forKey:[parts objectAtIndex:0]]; } }
    free(m);
    m = protocol_copyMethodDescriptionList(p, YES, instance, &n);
    for (unsigned i = 0; i < n; i++) {
        NSString *s = NSStringFromSelector(m[i].name);
        if ([accessors containsObject:s] || (instance && [s hasPrefix:@"init"])) continue;
        NSString *name = [renamed objectForKey:s]; if (!name) name = scriptName(m[i].name);
        put(c, on, name, makeNative(c->_ref, nil, m[i].name, !instance, typesIn(p, m[i].name, YES, instance), Nil), kJSPropertyAttributeDontEnum);
    }
    free(m);
}
static void exportClass(JSContext *c, Class cls, JSObjectRef on, BOOL instance) {
    unsigned n = 0; Protocol **list = class_copyProtocolList(cls, &n); NSMutableSet *done = [NSMutableSet set];
    for (unsigned i = 0; i < n; i++) exportProtocol(c, list[i], cls, on, instance, done);
    free(list);
}
static NSValue *keyOf(void *p) { return [NSValue valueWithPointer:p]; }
static JSObjectRef prototypeOf(JSContext *c, Class cls) {
    if (!cls || cls == [NSObject class]) return NULL;
    JSValue *known = [c->_prototypes objectForKey:keyOf(cls)]; if (known) return (JSObjectRef) known->_ref;
    JSObjectRef up = prototypeOf(c, class_getSuperclass(cls)), p = JSObjectMake(c->_ref, NULL, NULL);
    if (up) JSObjectSetPrototype(c->_ref, p, up);
    JSValueProtect(c->_ref, p);
    exportClass(c, cls, p, YES);
    [c->_prototypes setObject:[JSValue valueWithJSValueRef:p inContext:nil] forKey:keyOf(cls)]; ((JSValue *) [c->_prototypes objectForKey:keyOf(cls)])->_ref = p; // (no context in it: that would be a circle; protected above)
    return p;
}
static JSObjectRef constructorOf(JSContext *c, Class cls) {
    JSValue *known = [c->_constructors objectForKey:keyOf(cls)]; if (known) return (JSObjectRef) known->_ref;
    JSObjectRef f = makeNative(c->_ref, nil, NULL, YES, NULL, cls), p = prototypeOf(c, cls);
    JSValueProtect(c->_ref, f);
    for (Class k = cls; k && k != [NSObject class]; k = class_getSuperclass(k)) exportClass(c, k, f, NO);
    if (p) { put(c, f, @"prototype", p, kJSPropertyAttributeReadOnly | kJSPropertyAttributeDontEnum | kJSPropertyAttributeDontDelete); put(c, p, @"constructor", f, kJSPropertyAttributeDontEnum); }
    JSValue *v = [JSValue valueWithJSValueRef:f inContext:nil]; v->_ref = f; [c->_constructors setObject:v forKey:keyOf(cls)];
    return f;
}
static JSObjectRef wrap(JSContext *c, id object) {
    classes();
    JSObjectRef o = JSObjectMake(c->_ref, sObjectClass, [object retain]), p = prototypeOf(c, object_getClass(object));
    if (p) JSObjectSetPrototype(c->_ref, o, p);
    return o;
}
static JSObjectRef constructNative(JSContextRef ctx, JSObjectRef f, size_t n, const JSValueRef args[], JSValueRef *exception) {
    Native *native = JSObjectGetPrivate(f); if (!native->constructor) return (JSObjectRef) throwText(ctx, exception, @"not a constructor");
    JSContext *c = [JSContext contextWithJSGlobalContextRef:JSContextGetGlobalContext(ctx)];
    SEL found = NULL; const char *types = NULL; Protocol *root = objc_getProtocol("JSExport"); // the one init method the class exports
    for (Class k = native->cls; k && !found; k = class_getSuperclass(k)) {
        unsigned count = 0, m = 0; Protocol **list = class_copyProtocolList(k, &count);
        for (unsigned i = 0; i < count && !found; i++) if (root && protocol_conformsToProtocol(list[i], root)) {
            struct objc_method_description *d = protocol_copyMethodDescriptionList(list[i], YES, YES, &m);
            for (unsigned j = 0; j < m && !found; j++) if (strncmp(sel_getName(d[j].name), "init", 4) == 0) { found = d[j].name; types = typesIn(list[i], found, YES, YES); }
            free(d);
        }
        free(list);
    }
    if (!found) return (JSObjectRef) throwText(ctx, exception, @"the class exports no init method");
    JSValueRef r = run(ctx, f, NULL, [native->cls alloc], found, types, n, args, exception);
    if (r && JSValueIsObjectOfClass(ctx, r, sObjectClass)) [(id) JSObjectGetPrivate((JSObjectRef) r) release]; // (alloc's own reference)
    return (JSObjectRef) r;
}

// ---- values
static const char *blockTypes(id block) { // what the compiler wrote beside the block's code
    struct { void *isa; int flags, reserved; void *invoke; struct { unsigned long reserved, size; } *descriptor; } *b = (void *) block;
    if (!(b->flags & 1 << 30)) return NULL;
    const char **rest = (const char **) (b->descriptor + 1); if (b->flags & 1 << 25) rest += 2;
    return *rest;
}
static JSValueRef fromObject(JSContext *c, id o, CFMutableDictionaryRef seen) {
    JSContextRef js = c->_ref;
    if (!o) return JSValueMakeUndefined(js);
    if (object_isClass(o)) return constructorOf(c, o);
    if ([o isKindOfClass:[JSValue class]]) return ((JSValue *) o)->_ref;
    if ([o isKindOfClass:[JSManagedValue class]]) { JSValue *v = ((JSManagedValue *) o)->_value; return v ? v->_ref : JSValueMakeUndefined(js); }
    if (o == [NSNull null]) return JSValueMakeNull(js);
    if ([o isKindOfClass:[NSString class]]) { JSStringRef s = textOf(o); JSValueRef v = JSValueMakeString(js, s); JSStringRelease(s); return v; }
    if ([o isKindOfClass:[NSNumber class]]) return CFGetTypeID((CFTypeRef) o) == CFBooleanGetTypeID() ? JSValueMakeBoolean(js, [o boolValue]) : JSValueMakeNumber(js, [o doubleValue]);
    if ([o isKindOfClass:[NSDate class]]) { JSValueRef t = JSValueMakeNumber(js, [o timeIntervalSince1970] * 1000); return JSObjectMakeDate(js, 1, &t, NULL); }
    const BOOL list = [o isKindOfClass:[NSArray class]], table = [o isKindOfClass:[NSDictionary class]];
    if (list || table) {
        const BOOL first = seen == NULL; if (first) seen = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
        JSObjectRef r = (JSObjectRef) CFDictionaryGetValue(seen, o);
        if (!r) {
            r = list ? JSObjectMakeArray(js, 0, NULL, NULL) : JSObjectMake(js, NULL, NULL); JSValueProtect(js, r); CFDictionarySetValue(seen, o, r);
            if (list) { unsigned i = 0; for (id x in o) JSObjectSetPropertyAtIndex(js, r, i++, fromObject(c, x, seen), NULL); }
            else for (id k in o) if ([k isKindOfClass:[NSString class]]) put(c, r, k, fromObject(c, [o objectForKey:k], seen), 0);
        }
        if (first) {
            CFIndex n = CFDictionaryGetCount(seen); const void **v = malloc((size_t) n * sizeof *v); CFDictionaryGetKeysAndValues(seen, NULL, v);
            for (CFIndex i = 0; i < n; i++) JSValueUnprotect(js, v[i]);
            free(v); CFRelease(seen);
        }
        return r;
    }
    Class block = objc_getClass("NSBlock"); const char *types;
    if (block && [o isKindOfClass:block] && (types = blockTypes(o))) { id copy = [o copy]; JSObjectRef f = makeNative(js, copy, NULL, NO, types, Nil); [copy release]; return f; }
    return wrap(c, o);
}
static BOOL isDate(JSContextRef c, JSValueRef v) { return JSValueIsDate(c, v); }
static id toObject(JSContext *c, JSValueRef v, CFMutableDictionaryRef seen) {
    JSContextRef js = c->_ref; classes();
    switch (JSValueGetType(js, v)) {
        case kJSTypeUndefined: case kJSTypeSymbol: return nil;
        case kJSTypeNull: return [NSNull null];
        case kJSTypeBoolean: return [NSNumber numberWithBool:JSValueToBoolean(js, v)];
        case kJSTypeNumber: case kJSTypeBigInt: return [NSNumber numberWithDouble:JSValueToNumber(js, v, NULL)];
        case kJSTypeString: return stringOf(JSValueToStringCopy(js, v, NULL));
        default: break;
    }
    JSObjectRef o = (JSObjectRef) v;
    if (JSValueIsObjectOfClass(js, v, sObjectClass)) return JSObjectGetPrivate(o);
    if (JSValueIsObjectOfClass(js, v, sFunctionClass)) { Native *n = JSObjectGetPrivate(o); if (n->constructor) return n->cls; if (n->target) return n->target; }
    if (isDate(js, v)) return [NSDate dateWithTimeIntervalSince1970:JSValueToNumber(js, v, NULL) / 1000];
    const BOOL first = seen == NULL; if (first) seen = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    id r = (id) CFDictionaryGetValue(seen, v);
    if (!r && JSValueIsArray(js, v)) {
        r = [NSMutableArray array]; CFDictionarySetValue(seen, v, r);
        JSStringRef s = JSStringCreateWithUTF8CString("length"); unsigned n = (unsigned) JSValueToNumber(js, JSObjectGetProperty(js, o, s, NULL), NULL); JSStringRelease(s);
        for (unsigned i = 0; i < n; i++) { JSValueRef e = JSObjectGetPropertyAtIndex(js, o, i, NULL); id x = e ? toObject(c, e, seen) : nil; [r addObject:x ? x : [NSNull null]]; }
    } else if (!r) {
        r = [NSMutableDictionary dictionary]; CFDictionarySetValue(seen, v, r);
        JSPropertyNameArrayRef names = JSObjectCopyPropertyNames(js, o);
        for (size_t i = 0; i < JSPropertyNameArrayGetCount(names); i++) { JSStringRef s = JSPropertyNameArrayGetNameAtIndex(names, i); JSValueRef e = JSObjectGetProperty(js, o, s, NULL); id x = e ? toObject(c, e, seen) : nil; if (x) [r setObject:x forKey:stringOf(JSStringRetain(s))]; }
        JSPropertyNameArrayRelease(names);
    }
    if (first) CFRelease(seen);
    return r;
}

@implementation JSVirtualMachine
- (id)init { if ((self = [super init])) { _group = JSContextGroupCreate(); _managed = [NSMutableArray new]; } return self; }
- (void)dealloc { [_managed release]; JSContextGroupRelease(_group); [super dealloc]; }
- (void)addManagedReference:(id)object withOwner:(id)owner {}   // (a managed value holds its value itself)
- (void)removeManagedReference:(id)object withOwner:(id)owner {}
@end

@implementation JSContext
- (id)initWithVirtualMachine:(JSVirtualMachine *)machine {
    if ((self = [super init])) {
        _machine = machine ? [machine retain] : [JSVirtualMachine new]; _ref = JSGlobalContextCreateInGroup(_machine->_group, NULL); LBJSContextSetOwner(_ref, self);
        _constructors = [NSMutableDictionary new]; _prototypes = [NSMutableDictionary new];
    }
    return self;
}
- (id)init { return [self initWithVirtualMachine:nil]; }
+ (JSContext *)contextWithJSGlobalContextRef:(JSGlobalContextRef)ref {
    JSContext *c = LBJSContextGetOwner(ref); if (c) return [[c retain] autorelease];
    c = class_createInstance(self, 0); c->_ref = JSGlobalContextRetain(ref); LBJSContextSetOwner(ref, c); c->_constructors = [NSMutableDictionary new]; c->_prototypes = [NSMutableDictionary new];
    return [c autorelease];
}
- (void)dealloc {
    for (JSValue *v in [_constructors allValues]) JSValueUnprotect(_ref, v->_ref);
    for (JSValue *v in [_prototypes allValues]) JSValueUnprotect(_ref, v->_ref);
    LBJSContextSetOwner(_ref, NULL);
    [_exception release]; [_handler release]; [_constructors release]; [_prototypes release]; JSGlobalContextRelease(_ref); [_machine release]; [super dealloc];
}
- (void)_lbRaise:(JSValueRef)e { JSValue *v = [JSValue valueWithJSValueRef:e inContext:self]; if (_handler) _handler(self, v); else [self performSelector:@selector(setException:) withObject:v]; }
- (JSValue *)_lbResult:(JSValueRef)v exception:(JSValueRef)e { if (e) [self _lbRaise:e]; return [JSValue valueWithJSValueRef:v && !e ? v : JSValueMakeUndefined(_ref) inContext:self]; }
- (JSValue *)evaluateScript:(NSString *)script { return [self evaluateScript:script withSourceURL:nil]; }
- (JSValue *)evaluateScript:(NSString *)script withSourceURL:(NSURL *)url {
    JSStringRef s = textOf(script), u = url ? textOf([url absoluteString]) : NULL; JSValueRef e = NULL, v = JSEvaluateScript(_ref, s, NULL, u, 1, &e); JSStringRelease(s); JSStringRelease(u);
    return [self _lbResult:v exception:e];
}
+ (JSContext *)currentContext { return sCall ? sCall->context : nil; }
+ (JSValue *)currentThis { return sCall ? sCall->self : nil; }
+ (JSValue *)currentCallee { return sCall ? sCall->callee : nil; }
+ (NSArray *)currentArguments { return sCall ? sCall->arguments : nil; }
- (JSValue *)globalObject { return [JSValue valueWithJSValueRef:JSContextGetGlobalObject(_ref) inContext:self]; }
- (JSValue *)exception { return _exception; }
- (void)setException:(JSValue *)v { if (v != _exception) { [_exception release]; _exception = [v retain]; } }
- (void (^)(JSContext *, JSValue *))exceptionHandler { return _handler; }
- (void)setExceptionHandler:(void (^)(JSContext *, JSValue *))h { if (h != _handler) { [_handler release]; _handler = [h copy]; } }
- (JSVirtualMachine *)virtualMachine { return _machine; }
- (NSString *)name { return stringOf(JSGlobalContextCopyName(_ref)); }
- (void)setName:(NSString *)n { JSStringRef s = n ? textOf(n) : NULL; JSGlobalContextSetName(_ref, s); JSStringRelease(s); }
- (BOOL)isInspectable { return NO; }
- (void)setInspectable:(BOOL)on {}
- (JSGlobalContextRef)JSGlobalContextRef { return _ref; }
- (JSValue *)objectForKeyedSubscript:(id)key { return [[self globalObject] objectForKeyedSubscript:key]; }
- (void)setObject:(id)o forKeyedSubscript:(id)key { [[self globalObject] setObject:o forKeyedSubscript:key]; }
@end

@implementation JSValue
+ (JSValue *)valueWithJSValueRef:(JSValueRef)v inContext:(JSContext *)c {
    JSValue *r = [[self new] autorelease];
    if (c) { r->_context = [c retain]; r->_ref = v ? v : JSValueMakeUndefined(c->_ref); JSValueProtect(c->_ref, r->_ref); }
    return r;
}
- (void)dealloc { if (_context) { JSValueUnprotect(_context->_ref, _ref); [_context release]; } [super dealloc]; }
#define MAKE(name, type, what) + (JSValue *)valueWith##name:(type)v inContext:(JSContext *)c { return [self valueWithJSValueRef:what inContext:c]; }
MAKE(Object, id, fromObject(c, v, NULL)) MAKE(Bool, BOOL, JSValueMakeBoolean(c->_ref, v)) MAKE(Double, double, JSValueMakeNumber(c->_ref, v)) MAKE(Int32, int32_t, JSValueMakeNumber(c->_ref, v)) MAKE(UInt32, uint32_t, JSValueMakeNumber(c->_ref, v))
+ (JSValue *)valueWithNewObjectInContext:(JSContext *)c { return [self valueWithJSValueRef:JSObjectMake(c->_ref, NULL, NULL) inContext:c]; }
+ (JSValue *)valueWithNewArrayInContext:(JSContext *)c { return [self valueWithJSValueRef:JSObjectMakeArray(c->_ref, 0, NULL, NULL) inContext:c]; }
+ (JSValue *)valueWithNullInContext:(JSContext *)c { return [self valueWithJSValueRef:JSValueMakeNull(c->_ref) inContext:c]; }
+ (JSValue *)valueWithUndefinedInContext:(JSContext *)c { return [self valueWithJSValueRef:JSValueMakeUndefined(c->_ref) inContext:c]; }
+ (JSValue *)valueWithNewErrorFromMessage:(NSString *)m inContext:(JSContext *)c { JSValueRef a = fromObject(c, m, NULL); return [self valueWithJSValueRef:JSObjectMakeError(c->_ref, 1, &a, NULL) inContext:c]; }
+ (JSValue *)valueWithNewRegularExpressionFromPattern:(NSString *)p flags:(NSString *)f inContext:(JSContext *)c { JSValueRef a[2] = {fromObject(c, p, NULL), fromObject(c, f, NULL)}; return [self valueWithJSValueRef:JSObjectMakeRegExp(c->_ref, 2, a, NULL) inContext:c]; }
+ (JSValue *)valueWithPoint:(CGPoint)p inContext:(JSContext *)c { return [self valueWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithDouble:p.x], @"x", [NSNumber numberWithDouble:p.y], @"y", nil] inContext:c]; }
+ (JSValue *)valueWithSize:(CGSize)s inContext:(JSContext *)c { return [self valueWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithDouble:s.width], @"width", [NSNumber numberWithDouble:s.height], @"height", nil] inContext:c]; }
+ (JSValue *)valueWithRange:(NSRange)r inContext:(JSContext *)c { return [self valueWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedInteger:r.location], @"location", [NSNumber numberWithUnsignedInteger:r.length], @"length", nil] inContext:c]; }
+ (JSValue *)valueWithRect:(CGRect)r inContext:(JSContext *)c { return [self valueWithObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithDouble:r.origin.x], @"x", [NSNumber numberWithDouble:r.origin.y], @"y", [NSNumber numberWithDouble:r.size.width], @"width", [NSNumber numberWithDouble:r.size.height], @"height", nil] inContext:c]; }
- (JSContext *)context { return _context; }
- (JSValueRef)JSValueRef { return _ref; }
- (id)toObject { return toObject(_context, _ref, NULL); }
- (id)toObjectOfClass:(Class)k { id o = [self toObject]; return [o isKindOfClass:k] ? o : nil; }
- (BOOL)toBool { return JSValueToBoolean(_context->_ref, _ref); }
- (double)toDouble { JSValueRef e = NULL; double d = JSValueToNumber(_context->_ref, _ref, &e); if (e) [_context _lbRaise:e]; return d; }
- (int32_t)toInt32 { return (int32_t) [self toUInt32]; }
- (uint32_t)toUInt32 { double d = [self toDouble]; if (!isfinite(d)) return 0; d = fmod(trunc(d), 4294967296.0); if (d < 0) d += 4294967296.0; return (uint32_t) d; }
- (NSNumber *)toNumber { return JSValueIsBoolean(_context->_ref, _ref) ? [NSNumber numberWithBool:[self toBool]] : [NSNumber numberWithDouble:[self toDouble]]; }
- (NSString *)toString { JSValueRef e = NULL; JSStringRef s = JSValueToStringCopy(_context->_ref, _ref, &e); if (e) [_context _lbRaise:e]; return stringOf(s); }
- (NSDate *)toDate { return [NSDate dateWithTimeIntervalSince1970:[self toDouble] / 1000]; }
- (id)_lbCollection:(Class)k { if ([self isUndefined] || [self isNull]) return nil; if (![self isObject]) { [_context _lbRaise:[JSValue valueWithNewErrorFromMessage:@"Cannot convert primitive to a collection" inContext:_context]->_ref]; return nil; } return [self toObjectOfClass:k]; }
- (NSArray *)toArray { return [self _lbCollection:[NSArray class]]; }
- (NSDictionary *)toDictionary { return [self _lbCollection:[NSDictionary class]]; }
- (CGPoint)toPoint { return CGPointMake([[self valueForProperty:@"x"] toDouble], [[self valueForProperty:@"y"] toDouble]); }
- (CGSize)toSize { return CGSizeMake([[self valueForProperty:@"width"] toDouble], [[self valueForProperty:@"height"] toDouble]); }
- (CGRect)toRect { CGRect r; r.origin = [self toPoint]; r.size = [self toSize]; return r; }
- (NSRange)toRange { return NSMakeRange([[self valueForProperty:@"location"] toUInt32], [[self valueForProperty:@"length"] toUInt32]); }
#define KIND(name) - (BOOL)is##name { return JSValueIs##name(_context->_ref, _ref); }
KIND(Undefined) KIND(Null) KIND(Boolean) KIND(Number) KIND(String) KIND(Object) KIND(Array) KIND(Date) KIND(Symbol)
- (JSObjectRef)_lbObject { JSValueRef e = NULL; JSObjectRef o = JSValueToObject(_context->_ref, _ref, &e); if (e) { [_context _lbRaise:e]; return NULL; } return o; }
static JSStringRef keyText(JSValue *v, id key) { return textOf([key isKindOfClass:[NSString class]] ? key : [[JSValue valueWithObject:key inContext:v->_context] toString]); }
- (JSValue *)valueForProperty:(id)key {
    JSObjectRef o = [self _lbObject]; if (!o) return [JSValue valueWithUndefinedInContext:_context];
    JSStringRef s = keyText(self, key); JSValueRef e = NULL, v = JSObjectGetProperty(_context->_ref, o, s, &e); JSStringRelease(s); return [_context _lbResult:v exception:e];
}
- (void)setValue:(id)value forProperty:(id)key { JSObjectRef o = [self _lbObject]; if (!o) return; JSStringRef s = keyText(self, key); JSValueRef e = NULL; JSObjectSetProperty(_context->_ref, o, s, fromObject(_context, value, NULL), 0, &e); JSStringRelease(s); if (e) [_context _lbRaise:e]; }
- (BOOL)deleteProperty:(id)key { JSObjectRef o = [self _lbObject]; if (!o) return NO; JSStringRef s = keyText(self, key); JSValueRef e = NULL; BOOL r = JSObjectDeleteProperty(_context->_ref, o, s, &e); JSStringRelease(s); if (e) [_context _lbRaise:e]; return r; }
- (BOOL)hasProperty:(id)key { JSObjectRef o = [self _lbObject]; if (!o) return NO; JSStringRef s = keyText(self, key); BOOL r = JSObjectHasProperty(_context->_ref, o, s); JSStringRelease(s); return r; }
- (void)defineProperty:(id)key descriptor:(id)d { [[JSValue valueWithJSValueRef:builtin(_context->_ref, "Object") inContext:_context] invokeMethod:@"defineProperty" withArguments:[NSArray arrayWithObjects:self, key, d, nil]]; }
- (JSValue *)valueAtIndex:(NSUInteger)i { JSObjectRef o = [self _lbObject]; if (!o) return [JSValue valueWithUndefinedInContext:_context]; JSValueRef e = NULL, v = JSObjectGetPropertyAtIndex(_context->_ref, o, (unsigned) i, &e); return [_context _lbResult:v exception:e]; }
- (void)setValue:(id)value atIndex:(NSUInteger)i { JSObjectRef o = [self _lbObject]; if (!o) return; JSValueRef e = NULL; JSObjectSetPropertyAtIndex(_context->_ref, o, (unsigned) i, fromObject(_context, value, NULL), &e); if (e) [_context _lbRaise:e]; }
- (JSValue *)objectForKeyedSubscript:(id)key { return [self valueForProperty:key]; }
- (JSValue *)objectAtIndexedSubscript:(NSUInteger)i { return [self valueAtIndex:i]; }
- (void)setObject:(id)o forKeyedSubscript:(id)key { [self setValue:o forProperty:key]; }
- (void)setObject:(id)o atIndexedSubscript:(NSUInteger)i { [self setValue:o atIndex:i]; }
- (BOOL)isEqualToObject:(id)o { return JSValueIsStrictEqual(_context->_ref, _ref, fromObject(_context, o, NULL)); }
- (BOOL)isEqualWithTypeCoercionToObject:(id)o { JSValueRef e = NULL; BOOL r = JSValueIsEqual(_context->_ref, _ref, fromObject(_context, o, NULL), &e); if (e) [_context _lbRaise:e]; return r; }
- (BOOL)isInstanceOf:(id)o { JSValueRef e = NULL, f = fromObject(_context, o, NULL); BOOL r = JSValueIsObject(_context->_ref, f) && JSValueIsInstanceOfConstructor(_context->_ref, _ref, (JSObjectRef) f, &e); if (e) [_context _lbRaise:e]; return r; }
- (JSValue *)_lbCall:(NSArray *)list on:(JSObjectRef)self_ construct:(BOOL)construct {
    JSObjectRef f = [self _lbObject]; if (!f) return [JSValue valueWithUndefinedInContext:_context];
    JSContextRef c = _context->_ref; NSUInteger n = [list count], i = 0; JSValueRef *a = calloc(n + 1, sizeof *a), e = NULL, v;
    for (id x in list) { a[i] = fromObject(_context, x, NULL); JSValueProtect(c, a[i++]); }
    if (!(construct ? JSObjectIsConstructor(c, f) : JSObjectIsFunction(c, f))) { v = NULL; e = [JSValue valueWithNewErrorFromMessage:construct ? @"not a constructor" : @"not a function" inContext:_context]->_ref; }
    else v = construct ? JSObjectCallAsConstructor(c, f, n, a, &e) : JSObjectCallAsFunction(c, f, self_, n, a, &e);
    for (i = 0; i < n; i++) JSValueUnprotect(c, a[i]);
    free(a);
    return [_context _lbResult:v exception:e];
}
- (JSValue *)callWithArguments:(NSArray *)a { return [self _lbCall:a on:NULL construct:NO]; }
- (JSValue *)constructWithArguments:(NSArray *)a { return [self _lbCall:a on:NULL construct:YES]; }
- (JSValue *)invokeMethod:(NSString *)name withArguments:(NSArray *)a { JSObjectRef o = [self _lbObject]; return o ? [[self valueForProperty:name] _lbCall:a on:o construct:NO] : [JSValue valueWithUndefinedInContext:_context]; }
- (NSString *)description { if (!_context) return [super description]; id o = [self toObject]; return o && [self isObject] && !JSObjectIsFunction(_context->_ref, (JSObjectRef) _ref) ? [o description] : [self toString]; }
@end

@implementation JSManagedValue
+ (JSManagedValue *)managedValueWithValue:(JSValue *)v { return [[[self alloc] initWithValue:v] autorelease]; }
+ (JSManagedValue *)managedValueWithValue:(JSValue *)v andOwner:(id)owner { return [self managedValueWithValue:v]; }
- (id)initWithValue:(JSValue *)v { if ((self = [super init])) _value = [v retain]; return self; }
- (void)dealloc { [_value release]; [super dealloc]; }
- (JSValue *)value { return _value; }
@end
