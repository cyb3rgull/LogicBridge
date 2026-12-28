// LogicBridge (R560): a scroll view that hides its scrollers when they are not needed, while something is dragged. When it got less high, the document was
// still as high as before: the scroller was shown, everything in the document laid out in 15 points less, and then, as the document had become less high too, the scroller
// went and everything was laid out again. The parameters beside Logic's piano roll did that at every step of a divider, 3 ms. A scroller appears only when the
// layout that is due has been done and the document is still too large. LB_SCROLLER_AT_ONCE=1: as before.
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
static void (*sReflect)(id, SEL, id), (*sLayout)(id, SEL);
static void (*sTile)(id, SEL);
static char sWaitsKey;
static id get(id object, const char *name) { return ((id (*)(id, SEL)) objc_msgSend)(object, sel_registerName(name)); }
static signed char is(id object, const char *name) { return object != nil && ((signed char (*)(id, SEL)) objc_msgSend)(object, sel_registerName(name)); }
static void set(id object, const char *name, signed char value) { ((void (*)(id, SEL, signed char)) objc_msgSend)(object, sel_registerName(name), value); }
static void reflect(id self, SEL cmd, id clip) {
    id document = get(self, "documentView");
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_SCROLLER") != NULL;
    if (trace) {
        struct { double x, y, w, h; } d = {0}, b = {0};
        if (document) d = ((__typeof__(d) (*)(id, SEL)) objc_msgSend_stret)(document, sel_registerName("frame"));
        if (clip) b = ((__typeof__(b) (*)(id, SEL)) objc_msgSend_stret)(clip, sel_registerName("frame"));
        fprintf(stderr, "LB_SCROLLER %s %p document %s %.0fx%.0f translates %d clip %.0fx%.0f needs %d own %d hidden %d %d by %p %p %p\n", object_getClassName(self), (void *) self, document ? object_getClassName(document) : "-", d.w, d.h, is(document, "translatesAutoresizingMaskIntoConstraints"),
                b.w, b.h, is(clip, "needsLayout"), get(self, "contentView") == clip, is(get(self, "verticalScroller"), "isHidden"), is(get(self, "horizontalScroller"), "isHidden"), __builtin_return_address(0), __builtin_return_address(1), __builtin_return_address(2));
    }
    if (clip == nil || document == nil || !is(self, "autohidesScrollers") || !is((id) objc_getClass("NSView"), "_lbResizesLive") || !is(clip, "needsLayout") || get(self, "contentView") != clip) { sReflect(self, cmd, clip); return; }
    id scrollers[2] = {get(self, "verticalScroller"), get(self, "horizontalScroller")};
    signed char hidden[2] = {is(scrollers[0], "isHidden"), is(scrollers[1], "isHidden")}, waits = 0;
    sReflect(self, cmd, clip);
    for (int i = 0; i < 2; i++)
        if (scrollers[i] != nil && hidden[i] && !is(scrollers[i], "isHidden")) { set(scrollers[i], "setEnabled:", 0); set(scrollers[i], "setHidden:", 1); waits = 1; }
    if (waits) objc_setAssociatedObject(clip, &sWaitsKey, (id) object_getClass(clip), OBJC_ASSOCIATION_ASSIGN);
}
// Laying out the parts of a scroll view ends with a look at its scrollers. When that one brings or takes a scroller away (the vertical one took
// 15 points of the width, so now the horizontal one is needed too), the parts are laid out again: Logic's library had one scroller over the other.
static void tile(id self, SEL cmd) {
    for (int i = 0; i < 3; i++) {
        id v = get(self, "verticalScroller"), h = get(self, "horizontalScroller");
        signed char a = is(v, "isHidden"), b = is(h, "isHidden");
        sTile(self, cmd);
        if (!is(self, "autohidesScrollers") || (get(self, "verticalScroller") == v && get(self, "horizontalScroller") == h && is(v, "isHidden") == a && is(h, "isHidden") == b)) break;
    }
}
static void layout(id self, SEL cmd) {
    sLayout(self, cmd);
    if (objc_getAssociatedObject(self, &sWaitsKey) == nil) return;
    objc_setAssociatedObject(self, &sWaitsKey, nil, OBJC_ASSOCIATION_ASSIGN);
    ((void (*)(id, SEL, id)) objc_msgSend)(self, sel_registerName("viewFrameChanged:"), nil); // (looks at the scrollers, and makes room for those that came)
}
__attribute__((constructor)) static void LBInstallScrollerWait(void) {
    Class scroll = objc_getClass("NSScrollView"), clip = objc_getClass("NSClipView");
    Method r = scroll ? class_getInstanceMethod(scroll, sel_registerName("reflectScrolledClipView:")) : NULL, l = clip ? class_getInstanceMethod(clip, sel_registerName("layout")) : NULL, t = scroll ? class_getInstanceMethod(scroll, sel_registerName("tile")) : NULL;
    if (!r || !l || !t || !class_getInstanceMethod(clip, sel_registerName("viewFrameChanged:")) || getenv("LB_SCROLLER_AT_ONCE")) { fprintf(stderr, "LB_SCROLLER_WAIT not installed\n"); return; }
    sLayout = (__typeof__(sLayout)) method_getImplementation(l);
    if (!class_addMethod(clip, method_getName(l), (IMP) layout, method_getTypeEncoding(l))) method_setImplementation(l, (IMP) layout);
    sTile = (__typeof__(sTile)) method_setImplementation(t, (IMP) tile);
    sReflect = (__typeof__(sReflect)) method_setImplementation(r, (IMP) reflect);
}
