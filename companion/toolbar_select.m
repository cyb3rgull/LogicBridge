// LogicBridge (R559): another item of a toolbar is the selected one. NSToolbar marked its own view only; the items are views with pictures of their own, so the one
// selected before kept its field (Logic's settings showed every page visited as selected) and the new one had none when it was chosen by a menu.
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
static void (*sSelect)(id, SEL, id);
static ptrdiff_t oView;
static void selectItem(id self, SEL cmd, id identifier) {
    sSelect(self, cmd, identifier);
    id views = ((id (*)(id, SEL)) objc_msgSend)(*(id *) ((char *) (void *) self + oView), sel_registerName("subviews"));
    for (unsigned long i = 0, n = ((unsigned long (*)(id, SEL)) objc_msgSend)(views, sel_registerName("count")); i < n; i++)
        ((void (*)(id, SEL, signed char)) objc_msgSend)(((id (*)(id, SEL, unsigned long)) objc_msgSend)(views, sel_registerName("objectAtIndex:"), i), sel_registerName("setNeedsDisplay:"), 1);
}
__attribute__((constructor)) static void LBInstallToolbarSelect(void) {
    Class c = objc_getClass("NSToolbar");
    Ivar view = c ? class_getInstanceVariable(c, "_view") : NULL;
    Method set = c ? class_getInstanceMethod(c, sel_registerName("setSelectedItemIdentifier:")) : NULL;
    if (!view || !set) { fprintf(stderr, "LB_TOOLBAR_SELECT not installed\n"); return; }
    oView = ivar_getOffset(view);
    sSelect = (__typeof__(sSelect)) method_setImplementation(set, (IMP) selectItem);
}
