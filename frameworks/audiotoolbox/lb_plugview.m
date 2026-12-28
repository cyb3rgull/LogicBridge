// LogicBridge: the view that holds a Windows plug-in's own editor (part of lb_audiounits.m). The editor is a child window of the
// window this view is in; the view keeps its place free and tells the host where it is. AudioToolbox does not link AppKit: the
// classes are made when a program asks for the view, and by then AppKit is there.
#include <CoreGraphics/CoreGraphics.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define SELN(s) sel_registerName(s)
#define RECT(o, s) ((CGRect (*)(id, SEL)) objc_msgSend_stret)(o, SELN(s))
HOST int32_t lbv3_editor_size(void *, double scale, int32_t *w, int32_t *h, int32_t *resizable);
static Class sViewClass, sFactoryClass;
static char sPlugKey;
typedef struct { Plug *plug; BOOL open, sizing; uint64_t window; int32_t resizable, x, y, w, h, shown; double scale; } ViewState;
static ViewState *stateOf(id view) { return (ViewState *) [(NSMutableData *) objc_getAssociatedObject(view, &sPlugKey) mutableBytes]; }
static void toView(id view, SEL selector, int w, int h) { MSG(void, int, int)(view, selector, w, h); }
static double scaleOf(id window) { double s = window ? MSG(double)(window, SELN("backingScaleFactor")) : 0; if (!(s > 0)) { id screen = MSG(id)((id) objc_getClass("NSScreen"), SELN("mainScreen")); s = screen ? MSG(double)(screen, SELN("backingScaleFactor")) : 1; } return s > 0 ? s : 1; }

// Where the view is: pixels from the top left corner of the window's frame.
static BOOL placeOf(id view, ViewState *s, int32_t *x, int32_t *y, int32_t *w, int32_t *h, int32_t *shown) {
    id window = MSG(id)(view, SELN("window")); if (!window) return NO;
    CGRect b = RECT(view, "bounds"), f = RECT(window, "frame"), r = ((CGRect (*)(id, SEL, CGRect, id)) objc_msgSend_stret)(view, SELN("convertRect:toView:"), b, nil);
    const double k = scaleOf(window); s->scale = k;
    *x = (int32_t) lround(r.origin.x * k); *y = (int32_t) lround((f.size.height - (r.origin.y + r.size.height)) * k); *w = (int32_t) lround(r.size.width * k); *h = (int32_t) lround(r.size.height * k);
    *shown = !MSG(signed char)(view, SELN("isHiddenOrHasHiddenAncestor")) && MSG(signed char)(window, SELN("isVisible"));
    return YES;
}
static void setSize(id view, ViewState *s, int32_t w, int32_t h) { // the editor chose its size
    s->sizing = YES; s->w = w; s->h = h;
    MSG(void, CGSize)(view, SELN("setFrameSize:"), CGSizeMake(w / s->scale, h / s->scale));
    s->sizing = NO;
}
static void openEditor(id view) {
    ViewState *s = stateOf(view); int32_t x, y, w, h, shown;
    if (s->open || !s->plug || !placeOf(view, s, &x, &y, &w, &h, &shown)) return;
    const uint64_t number = (uint64_t) MSG(long)(MSG(id)(view, SELN("window")), SELN("windowNumber"));
    if ((int64_t) number <= 0) return;
    int32_t r = lbv3_editor_open(s->plug->v3, number, x, y, s->scale, &w, &h, &s->resizable);
    TRACE("editor in window %llu at %d,%d %dx%d scale %g -> %d\n", (unsigned long long) number, x, y, w, h, s->scale, r);
    if (r != 0) return;
    s->open = YES; s->window = number; s->x = x; s->y = y; s->shown = 1;
    setSize(view, s, w, h);
}
static void closeEditor(id view) { ViewState *s = stateOf(view); if (s->open && s->plug) lbv3_editor_close(s->plug->v3); s->open = NO; }
static void viewFollow(id self, SEL cmd, int a, int b) {
    ViewState *s = stateOf(self); int32_t x, y, w, h, shown;
    if (!s->open) { if (MSG(id)(self, SELN("window"))) openEditor(self); return; }
    if (!placeOf(self, s, &x, &y, &w, &h, &shown)) { closeEditor(self); return; }
    const uint64_t number = (uint64_t) MSG(long)(MSG(id)(self, SELN("window")), SELN("windowNumber"));
    if (x == s->x && y == s->y && w == s->w && h == s->h && shown == s->shown && number == s->window) return;
    const BOOL sized = w != s->w || h != s->h; int32_t nw = sized ? w : 0, nh = sized ? h : 0;
    if (lbv3_editor_place(s->plug->v3, number, x, y, &nw, &nh, shown) != 0) { s->open = NO; if (shown) openEditor(self); return; } // (it went with its window)
    s->x = x; s->y = y; s->shown = shown; s->window = number;
    if (nw != w || nh != h) setSize(self, s, nw, nh); else { s->w = w; s->h = h; }
}
static void viewWants(id self, SEL cmd, int w, int h) { setSize(self, stateOf(self), w, h); }
static void viewGone(id self, SEL cmd, int a, int b) { ViewState *s = stateOf(self); s->plug = NULL; s->open = NO; }
static void viewMoved(id self, SEL cmd) {
    struct objc_super up = {self, class_getSuperclass(sViewClass)}; ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&up, cmd);
    if (MSG(id)(self, SELN("window"))) viewFollow(self, NULL, 0, 0); else closeEditor(self);
}
static void viewDealloc(id self, SEL cmd) {
    ViewState *s = stateOf(self); closeEditor(self); if (s->plug && s->plug->view == self) s->plug->view = nil;
    struct objc_super up = {self, class_getSuperclass(sViewClass)}; ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&up, cmd);
}
static signed char viewYes(id self, SEL cmd) { return 1; }
static void viewDraw(id self, SEL cmd, CGRect r) { CGContextRef c = MSG(CGContextRef)(MSG(id)((id) objc_getClass("NSGraphicsContext"), SELN("currentContext")), SELN("CGContext")); if (c) { CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, r); } }

static unsigned factoryVersion(id self, SEL cmd) { return 0; }
static id factoryDescription(id self, SEL cmd) { return @"Editor"; }
static id factoryView(id self, SEL cmd, Unit unit, CGSize preferred) {
    Plug *p = plugOf(unit); int32_t w = 0, h = 0, resizable = 0; const double k = scaleOf(nil);
    if (p == NULL || lbv3_editor_size(p->v3, k, &w, &h, &resizable) != 0) { TRACE("the plug-in has no editor\n"); return nil; }
    id view = MSG(id, CGRect)(MSG(id)((id) sViewClass, SELN("alloc")), SELN("initWithFrame:"), CGRectMake(0, 0, w / k, h / k));
    ViewState s = {.plug = p, .scale = k, .resizable = resizable, .w = w, .h = h};
    objc_setAssociatedObject(view, &sPlugKey, [NSMutableData dataWithBytes: &s length: sizeof s], OBJC_ASSOCIATION_RETAIN);
    MSG(void, unsigned long)(view, SELN("setAutoresizingMask:"), resizable ? 18 : 0);
    if (p->view) { closeEditor(p->view); viewGone(p->view, NULL, 0, 0); } // (a plug-in has one editor)
    p->view = view;
    TRACE("view %dx%d px\n", w, h);
    return MSG(id)(view, SELN("autorelease"));
}
static CFDictionaryRef makeViewClasses(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class base = objc_getClass("NSView"); if (!base) return;
        Class v = objc_allocateClassPair(base, "LBWindowsPlugInView", 0);
        class_addMethod(v, SELN("lbPlugInFollow"), (IMP) viewFollow, "v24@0:8i16i20"); class_addMethod(v, SELN("lbPlugInWants:height:"), (IMP) viewWants, "v24@0:8i16i20"); class_addMethod(v, SELN("lbPlugInGone"), (IMP) viewGone, "v24@0:8i16i20");
        class_addMethod(v, SELN("viewDidMoveToWindow"), (IMP) viewMoved, "v16@0:8"); class_addMethod(v, SELN("dealloc"), (IMP) viewDealloc, "v16@0:8");
        class_addMethod(v, SELN("isFlipped"), (IMP) viewYes, "c16@0:8"); class_addMethod(v, SELN("isOpaque"), (IMP) viewYes, "c16@0:8"); class_addMethod(v, SELN("drawRect:"), (IMP) viewDraw, "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16");
        objc_registerClassPair(v); sViewClass = v;
        Class f = objc_allocateClassPair(objc_getClass("NSObject"), "LBWindowsPlugInViewFactory", 0);
        class_addMethod(f, SELN("interfaceVersion"), (IMP) factoryVersion, "I16@0:8"); class_addMethod(f, SELN("description"), (IMP) factoryDescription, "@16@0:8");
        class_addMethod(f, SELN("uiViewForAudioUnit:withSize:"), (IMP) factoryView, "@40@0:8^{Instance=}16{CGSize=dd}24");
        Protocol *ui = objc_getProtocol("AUCocoaUIBase"); if (ui) class_addProtocol(f, ui);
        objc_registerClassPair(f); sFactoryClass = f;
    });
    return NULL;
}
