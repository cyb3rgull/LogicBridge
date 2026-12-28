// Pass the event supplied to NSMenu through the two-argument Cocotron
// platform callback. The callback has no event argument in installed AppKit.
// Preserve the outer context on cancellation, nested menus and exceptions.
#include <objc/runtime.h>
#include <objc/message.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
typedef struct { double x,y; } MenuPoint;
typedef struct { uint64_t host; double x,y; } MenuAnchor;

static void (*exchangeAnchor)(MenuAnchor *);
static void (*original)(id,SEL,id,id,id);

static void popup(id cls, SEL cmd, id menu, id event, id view) {
    MenuAnchor scope={0};
    id window=((id(*)(id,SEL))objc_msgSend)(event,sel_registerName("window"));
    SEL platformSel=sel_registerName("platformWindow"), hostSel=sel_registerName("lb_hostHandle");
    if (window && class_respondsToSelector(object_getClass(window),platformSel)) {
        id platform=((id(*)(id,SEL))objc_msgSend)(window,platformSel);
        if (platform && class_respondsToSelector(object_getClass(platform),hostSel)) {
            scope.host=((uint64_t(*)(id,SEL))objc_msgSend)(platform,hostSel);
            MenuPoint p=((MenuPoint(*)(id,SEL))objc_msgSend)(event,sel_registerName("locationInWindow"));
            scope.x=p.x;
            scope.y=p.y;
        }
    }
    exchangeAnchor(&scope);
    @try {
        original(cls,cmd,menu,event,view);
    } @finally {
        exchangeAnchor(&scope);
    }
}

static void (*perform)(id,SEL,long);
static void traceAction(id menu, SEL cmd, long index) {
    id item=((id(*)(id,SEL,long))objc_msgSend)(menu,sel_registerName("itemAtIndex:"),index);
    id target=((id(*)(id,SEL))objc_msgSend)(item,sel_registerName("target"));
    SEL action=((SEL(*)(id,SEL))objc_msgSend)(item,sel_registerName("action"));
    id title=((id(*)(id,SEL))objc_msgSend)(item,sel_registerName("title"));
    const char *text=((const char*(*)(id,SEL))objc_msgSend)(title,sel_registerName("UTF8String"));
    fprintf(stderr,"LB_MENU perform owner=%s index=%ld title=%s enabled=%d target=%s selector=%s tag=%ld\n",
            object_getClassName(menu),index,text ?: "",
            (int)((signed char(*)(id,SEL))objc_msgSend)(item,sel_registerName("isEnabled")),
            target ? object_getClassName(target) : "(responder)",action ? sel_getName(action) : "(nil)",
            ((long(*)(id,SEL))objc_msgSend)(item,sel_registerName("tag")));
    perform(menu,cmd,index);
}

__attribute__((visibility("hidden"))) void LBInstallMenuEvent(void) {
    if (original) return;
    Class cls=objc_getClass("NSMenu");
    SEL sel=sel_registerName("popUpContextMenu:withEvent:forView:");
    Method m=cls ? class_getClassMethod(cls,sel) : NULL;
    if (!m) return;
    exchangeAnchor=dlsym(RTLD_DEFAULT,"lbws_menu_anchor");
    if (!exchangeAnchor) return;
    original=(void(*)(id,SEL,id,id,id))method_getImplementation(m);
    class_replaceMethod(object_getClass(cls),sel,(IMP)popup,method_getTypeEncoding(m));
    if (getenv("LB_TRACE_MENU")) {
        SEL dispatch=sel_registerName("performActionForItemAtIndex:");
        Method action=class_getInstanceMethod(cls,dispatch);
        if (action) {
            perform=(void(*)(id,SEL,long))method_getImplementation(action);
            class_replaceMethod(cls,dispatch,(IMP)traceAction,method_getTypeEncoding(action));
        }
    }
}
