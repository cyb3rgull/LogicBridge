// LogicBridge (R562): a flow layout that is told to start over while it is being prepared goes on with what it is doing. Sampler's list of modulators sets the
// layout's item size each time it is asked for the size of an item, that is inside -prepareLayout; ours then threw away the lines it had just made, found
// itself unprepared afterwards, and prepared again, without end (stack overflow when the window opened). A size that is the same changes nothing either.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
static id sPreparing;
static void (*sPrepare)(id, SEL);
static void (*sInvalidate)(id, SEL, id);
static void (*sSetItemSize)(id, SEL, CGSize);
static void prepare(id self, SEL cmd) {
    id outer = sPreparing;
    sPreparing = self;
    sPrepare(self, cmd);
    sPreparing = outer;
}
static void invalidate(id self, SEL cmd, id context) {
    if (self != sPreparing) sInvalidate(self, cmd, context);
}
static void setItemSize(id self, SEL cmd, CGSize size) {
    CGSize now = ((CGSize (*)(id, SEL)) objc_msgSend)(self, sel_registerName("itemSize"));
    if (now.width != size.width || now.height != size.height) sSetItemSize(self, cmd, size);
}
__attribute__((constructor)) static void LBInstallFlowLayout(void) {
    Class layout = objc_getClass("NSCollectionViewFlowLayout");
    Method p = layout ? class_getInstanceMethod(layout, sel_registerName("prepareLayout")) : NULL;
    Method i = layout ? class_getInstanceMethod(layout, sel_registerName("invalidateLayoutWithContext:")) : NULL;
    Method s = layout ? class_getInstanceMethod(layout, sel_registerName("setItemSize:")) : NULL;
    if (!p || !i || !s) { fprintf(stderr, "LB_FLOW_LAYOUT not installed\n"); return; }
    sPrepare = (__typeof__(sPrepare)) method_setImplementation(p, (IMP) prepare);
    sInvalidate = (__typeof__(sInvalidate)) method_setImplementation(i, (IMP) invalidate);
    sSetItemSize = (__typeof__(sSetItemSize)) method_setImplementation(s, (IMP) setItemSize);
}
