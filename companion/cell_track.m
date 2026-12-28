// LogicBridge: -[NSCell trackMouse:inRect:ofView:untilMouseUp:] in the control view's coordinates (R537).
//
// The older companion's loop (lb_appkit_compat.c, LBTrackMouse) gives the cell the points of the window, which the cells of AppKit
// expected then. They take the view's now, as documented and as applications' own cells rely on. Everything else is as it was: the
// modifiers of the press are kept for -mouseDownFlags, and the previous point stays the previous one, on release too.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static BOOL (*sTrack)(id, SEL, id, CGRect, id, BOOL); static char kFlags;
static long LBPressFlags(id self, SEL cmd) { id kept = objc_getAssociatedObject(self, &kFlags); return kept ? MSG(long)(kept, S("longValue")) : 0; }
static BOOL LBTrackCell(id self, SEL cmd, id event, CGRect rect, id view, BOOL untilUp) {
    if (event == nil || view == nil || MSG(long)(event, S("type")) != 1 /* left mouse down */) return sTrack(self, cmd, event, rect, view, untilUp);
    long flags = MSG(long)(event, S("modifierFlags"));
    objc_setAssociatedObject(self, &kFlags, flags ? MSG(id, long)((id) objc_getClass("NSNumber"), S("numberWithLong:"), flags) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    #define POINT(e) MSG(CGPoint, CGPoint, id)(view, S("convertPoint:fromView:"), MSG(CGPoint)(e, S("locationInWindow")), nil)
    CGPoint previous = POINT(event);
    if (!MSG(BOOL, CGPoint, id)(self, S("startTrackingAt:inView:"), previous, view)) return NO;
    for (;;) {
        CGPoint current = POINT(event); BOOL up = MSG(long)(event, S("type")) == 2, inside = YES;
        if (!untilUp) {
            double x = current.x - rect.origin.x, y = current.y - rect.origin.y;
            inside = x >= 0 && x < rect.size.width && (MSG(BOOL)(view, S("isFlipped")) ? y >= 0 && y < rect.size.height : y > 0 && y <= rect.size.height);
        }
        if (up || !inside) {
            MSG(void, CGPoint, CGPoint, id, BOOL)(self, S("stopTracking:at:inView:mouseIsUp:"), previous, current, view, up && inside);
            return up && inside;
        }
        if (!MSG(BOOL, CGPoint, CGPoint, id)(self, S("continueTracking:at:inView:"), previous, current, view)) return NO;
        previous = current;
        if (MSG(BOOL)(self, S("isContinuous"))) MSG(BOOL, SEL, id)(view, S("sendAction:to:"), MSG(SEL)(view, S("action")), MSG(id)(view, S("target")));
        id window = MSG(id)(view, S("window"));
        MSG(void)(window, S("flushWindow"));
        event = MSG(id, unsigned long)(window, S("nextEventMatchingMask:"), 1ul << 2 | 1ul << 6 /* left mouse up, dragged */);
        if (event == nil) return NO;
    }
}
__attribute__((constructor)) static void LBInstallCellTracking(void) { // (after the older hook: its object comes first in the link)
    Class cell = objc_getClass("NSCell"); Method m = cell ? class_getInstanceMethod(cell, S("trackMouse:inRect:ofView:untilMouseUp:")) : NULL, f = cell ? class_getInstanceMethod(cell, S("mouseDownFlags")) : NULL;
    if (m != NULL) sTrack = (BOOL (*)(id, SEL, id, CGRect, id, BOOL)) method_setImplementation(m, (IMP) LBTrackCell);
    if (f != NULL) method_setImplementation(f, (IMP) LBPressFlags); else if (cell) class_addMethod(cell, S("mouseDownFlags"), (IMP) LBPressFlags, "q16@0:8");
}
