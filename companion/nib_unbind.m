// LogicBridge: a view controller or window controller goes although the views of its nib are bound to it (R581).
// The binding of a view keeps the object it is bound to. Bound to the controller that owns the nib, the controller kept its views and they kept the controller:
// each song left Logic's inspectors behind, with all their pictures. macOS ends such bindings when nobody else holds the controller any more, and so does
// this. A binding made by a nib does not count as a holder of such a controller, and the last release takes these bindings off before the controller
// goes, while everything they look at is still there. LB_NO_NIB_UNBIND=1: off.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

#define SEND(r, ...) ((r (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
static char kWeak, kBound;
static Class sControllers[2];
static ptrdiff_t sSource, sDestination, sBinding, sBinderDestination;
static void (*sConnect)(id, SEL), (*sSetDestination)(id, SEL, id), (*sDealloc)(id, SEL), (*sUnbind)(id, SEL, id);
static id (*sBinders)(id, SEL);
static id at(id object, ptrdiff_t offset) { return *(id *) ((char *) (void *) object + offset); }

static void strong(id binder) { // the binder holds its object again, as its own code expects before it lets go
    if (objc_getAssociatedObject(binder, &kWeak) == nil) return;
    id object = at(binder, sBinderDestination);
    [object retain];
    objc_setAssociatedObject(binder, &kWeak, nil, OBJC_ASSOCIATION_ASSIGN);
    CFMutableSetRef bound = (CFMutableSetRef) objc_getAssociatedObject(object, &kBound);
    if (bound) CFSetRemoveValue(bound, binder);
}
static void setDestination(id self, SEL cmd, id value) { strong(self); sSetDestination(self, cmd, value); }
static void binderDealloc(id self, SEL cmd) { strong(self); sDealloc(self, cmd); }

static void connect(id self, SEL cmd) {
    sConnect(self, cmd);
    id source = at(self, sSource), object = at(self, sDestination), binding = at(self, sBinding);
    if (source == nil || object == nil || binding == nil || source == object || !pthread_main_np()) return;
    if (![object isKindOfClass:sControllers[0]] && ![object isKindOfClass:sControllers[1]]) return;
    id binder = SEND(id, id)(source, @selector(_binderForBinding:), binding);
    if (binder == nil || at(binder, sBinderDestination) != object || objc_getAssociatedObject(binder, &kWeak) != nil) return;
    CFMutableSetRef bound = (CFMutableSetRef) objc_getAssociatedObject(object, &kBound);
    if (bound == NULL) {
        bound = CFSetCreateMutable(NULL, 0, NULL); // (binders take themselves out)
        objc_setAssociatedObject(object, &kBound, (id) bound, OBJC_ASSOCIATION_RETAIN);
        CFRelease(bound);
    }
    CFSetAddValue(bound, binder);
    objc_setAssociatedObject(binder, &kWeak, (id) kCFBooleanTrue, OBJC_ASSOCIATION_ASSIGN);
    [object release];
}
static void unbindAll(id controller) {
    CFMutableSetRef bound = (CFMutableSetRef) objc_getAssociatedObject(controller, &kBound);
    CFIndex count = bound ? CFSetGetCount(bound) : 0;
    if (count == 0) return;
    id binders[count];
    CFSetGetValues(bound, (const void **) binders);
    for (CFIndex i = 0; i < count; i++) [binders[i] retain];
    for (CFIndex i = 0; i < count; i++) {
        id binder = binders[i], source = SEND(id)(binder, @selector(source));
        // The source can be gone already, with its binder still in a pool: these two only use its address.
        if (source != nil && [sBinders(source, @selector(_allUsedBinders)) indexOfObjectIdenticalTo:binder] != NSNotFound)
            sUnbind(source, @selector(unbind:), SEND(id)(binder, @selector(binding)));
        setDestination(binder, @selector(setDestination:), nil);
        [binder release];
    }
}
static void releaseController(id self, SEL cmd, Class above) {
    if ([self retainCount] == 1 && pthread_main_np() && objc_getAssociatedObject(self, &kBound) != nil) unbindAll(self);
    struct objc_super s = {self, above};
    ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&s, cmd);
}
static void releaseView(id self, SEL cmd) { releaseController(self, cmd, class_getSuperclass(sControllers[0])); }
static void releaseWindow(id self, SEL cmd) { releaseController(self, cmd, class_getSuperclass(sControllers[1])); }

static IMP swap(Class c, SEL s, IMP to) { Method m = class_getInstanceMethod(c, s); return m ? method_setImplementation(m, to) : NULL; }
static BOOL place(Class c, const char *name, ptrdiff_t *to) { Ivar v = c ? class_getInstanceVariable(c, name) : NULL; if (v) *to = ivar_getOffset(v); return v != NULL; }
__attribute__((constructor)) static void install(void) {
    if (getenv("LB_NO_NIB_UNBIND")) return;
    Class connector = objc_getClass("NSNibBindingConnector"), binder = objc_getClass("_NSBinder"), object = [NSObject class];
    sControllers[0] = objc_getClass("NSViewController"); sControllers[1] = objc_getClass("NSWindowController");
    sBinders = (id (*)(id, SEL)) class_getMethodImplementation(object, @selector(_allUsedBinders));
    sUnbind = (void (*)(id, SEL, id)) class_getMethodImplementation(object, @selector(unbind:));
    if (!place(connector, "_source", &sSource) || !place(connector, "_destination", &sDestination) || !place(connector, "_binding", &sBinding) || !place(binder, "_destination", &sBinderDestination) ||
        !sControllers[0] || !sControllers[1] || !class_getInstanceMethod(object, @selector(_allUsedBinders)) || !class_getInstanceMethod(object, @selector(_binderForBinding:)) ||
        !class_addMethod(sControllers[0], @selector(release), (IMP) releaseView, "Vv16@0:8") || !class_addMethod(sControllers[1], @selector(release), (IMP) releaseWindow, "Vv16@0:8")) {
        fprintf(stderr, "LB_NIB_UNBIND not installed\n"); return;
    }
    sSetDestination = (void (*)(id, SEL, id)) swap(binder, @selector(setDestination:), (IMP) setDestination);
    sDealloc = (void (*)(id, SEL)) swap(binder, @selector(dealloc), (IMP) binderDealloc);
    sConnect = (void (*)(id, SEL)) swap(connector, @selector(establishConnection), (IMP) connect);
}
