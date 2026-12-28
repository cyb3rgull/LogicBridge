// LogicBridge: a pan begins where the button went down (R536).
//
// The first drag of a pan can come from some way off: moves that arrive while the application is busy are one message on Windows.
// The recognizer then asked its delegate whether to begin with a location that had already left what the user took hold of, and the
// pan failed: the divider between Logic's tracks and mixer, three points high, was only caught by a slow start. The pan now begins
// at the place of the button's press and changes to the place of the drag at once.
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
extern signed char LBInEventLoopFrame(void); // display_pass.m
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static void (*sDown)(id, SEL, id, long), (*sDragged)(id, SEL, id, long);
static char kDown;
// R555: what a gesture does at a step of the mouse is done before the next picture. (The recognizer calls its action from a timer; that came
// after the event loop's picture, and the next one was drawn with the next move of the mouse: every step of a divider was one move late.)
static id sWaiting[32]; // of the events since the last picture, in their order
static int sWaitingCount;
static void (*sEndEvent)(id, SEL);
static id sPressedView; // the view of the gesture that began last, until its first news were told
static void LBEndGestureEvent(id self, SEL cmd) {
    sEndEvent(self, cmd);
    if (!pthread_main_np()) return;
    long state = MSG(long)(self, S("state"));
    if (state == 0 || state == 5) return; // possible, failed
    if (state == 1 || state == 3) { id view = MSG(id)(self, S("view")); if (view != sPressedView) { MSG(id)(view, S("retain")); MSG(void)(sPressedView, S("autorelease")); sPressedView = view; } }
    for (int i = 0; i < sWaitingCount; i++) if (sWaiting[i] == self) return;
    if (sWaitingCount < 32) sWaiting[sWaitingCount++] = MSG(id)(self, S("retain"));
}
__attribute__((visibility("hidden"))) void LBDeliverPan(void) { // (display_pass.m)
    if (sWaitingCount == 0) return;
    id now[32]; int n = sWaitingCount;
    memcpy(now, sWaiting, sizeof now); sWaitingCount = 0;
    int i = 0;
    @try { for (; i < n; i++) MSG(void, id)(now[i], S("_lbDeliverGestureActions:"), nil); } @finally { for (i = 0; i < n; i++) MSG(void)(now[i], S("release")); }
}
// What was clicked is shown before the program goes on with everything that follows from it. (Logic selects a track within a millisecond, then
// tells its inspector, library and editors in the same turn of the run loop, a quarter of a second, and all of it appeared together at the
// end.) Called by notifications.m when Logic tells the others that something changed (its messages are called UM_<number>): the marked views
// of the editor that was clicked are drawn and shown, once for each click. LB_NO_EARLY_CLICK=1: off.
__attribute__((visibility("hidden"))) void LBShowClicked(void) {
    id view = sPressedView;
    if (view == nil) return;
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_EARLY_CLICK") != NULL;
    sPressedView = nil;
    MSG(id)(view, S("autorelease"));
    id window = off ? nil : MSG(id)(view, S("window"));
    if (window == nil || LBInEventLoopFrame() || !MSG(signed char)(window, S("isVisible"))) return;
    static Class body;
    if (body == Nil) body = objc_getClass("CLgDocwEditorBodyView");
    id shown = view;
    for (id v = view; body != Nil && v != nil; v = MSG(id)(v, S("superview"))) if (MSG(signed char, Class)(v, S("isKindOfClass:"), body)) { shown = v; break; }
    MSG(void)(shown, S("displayIfNeeded"));
    MSG(void)((id) objc_getClass("NSWindow"), S("_lbShowTrees"));
}
static void LBPanDown(id self, SEL cmd, id event, long button) {
    objc_setAssociatedObject(self, &kDown, event, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sDown(self, cmd, event, button);
}
static void LBPanDragged(id self, SEL cmd, id event, long button) {
    id down = objc_getAssociatedObject(self, &kDown);
    if (down != nil && MSG(long)(self, S("state")) == 0 /* possible */) {
        MSG(id)(down, S("retain")); MSG(id)(event, S("retain"));
        objc_setAssociatedObject(self, &kDown, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MSG(void, id)(self, S("_lbUseRecognitionEvent:"), down);
        sDragged(self, cmd, down, button);
        const BOOL began = MSG(long)(self, S("state")) == 1;
        MSG(void, id)(self, S("_lbUseRecognitionEvent:"), event);
        MSG(void)(down, S("release")); MSG(void)(event, S("autorelease"));
        if (!began) return;
    }
    sDragged(self, cmd, event, button);
}
__attribute__((constructor)) static void LBInstallPanBegin(void) {
    Class c = objc_getClass("NSPanGestureRecognizer");
    Method down = c ? class_getInstanceMethod(c, S("_buttonDown:button:")) : NULL, dragged = c ? class_getInstanceMethod(c, S("_buttonDragged:button:")) : NULL;
    if (!down || !dragged || !class_getInstanceMethod(c, S("_lbUseRecognitionEvent:"))) return;
    Method end = class_getInstanceMethod(c, S("_lbEndGestureEvent"));
    if (end) sEndEvent = (void (*)(id, SEL)) method_setImplementation(end, (IMP) LBEndGestureEvent);
    sDown = (void (*)(id, SEL, id, long)) method_setImplementation(down, (IMP) LBPanDown);
    sDragged = (void (*)(id, SEL, id, long)) method_setImplementation(dragged, (IMP) LBPanDragged);
}
