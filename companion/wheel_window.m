// LogicBridge: the wheel goes to the window under the pointer, also when that is a panel.
//
// A CGEvent of the wheel keeps no window, so AppKit here asks +[NSWindow windowNumberAtPoint:belowWindowWithWindowNumber:]. The list of
// windows that takes is not there on this system (it answered 0), and what came next were the application's ordered windows, which
// leave out panels. All plug-in windows are panels: turning the wheel over Alchemy's preset list scrolled the tracks behind it.
// Windows has already said which window the wheel was turned over (-[CGSConnectionWin32 _postScroll:window:]): that is kept for a
// quarter of a second, and answered for a point inside that window. For any other question the frontmost level of the application's windows counts.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static IMP sAtPoint, sPostScroll;
static long sWheelWindow;
static double sWheelTime;
extern double CACurrentMediaTime(void);
__attribute__((visibility("hidden"))) void LBWheelTurnedOver(long number) { double now = CACurrentMediaTime(); __atomic_store_n(&sWheelWindow, number, __ATOMIC_RELAXED); __atomic_store(&sWheelTime, &now, __ATOMIC_RELEASE); }

static id windowAt(long number, CGPoint point) {
    id window = number > 0 ? MSG(id, long)(MSG(id)((id) objc_getClass("NSApplication"), S("sharedApplication")), S("windowWithWindowNumber:"), number) : nil;
    if (window == nil || !MSG(signed char)(window, S("isVisible")) || MSG(signed char)(window, S("isMiniaturized")) || MSG(signed char)(window, S("ignoresMouseEvents"))) return nil;
    CGRect frame = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(window, S("frame"));
    return CGRectContainsPoint(frame, point) ? window : nil;
}
static long LBWindowNumberAtPoint(id self, SEL cmd, CGPoint point, long below) {
    long number = ((long (*)(id, SEL, CGPoint, long)) sAtPoint)(self, cmd, point, below), told = __atomic_load_n(&sWheelWindow, __ATOMIC_RELAXED);
    if (number != 0 || below > 0) return number;
    double when; __atomic_load(&sWheelTime, &when, __ATOMIC_ACQUIRE);
    if (CACurrentMediaTime() - when < 0.25 && windowAt(told, point) != nil) return told;
    id windows = MSG(id)(MSG(id)((id) objc_getClass("NSApplication"), S("sharedApplication")), S("windows"));
    long level = 0;
    for (unsigned long i = 0, n = windows ? MSG(unsigned long)(windows, S("count")) : 0; i < n; i++) {
        id window = MSG(id, unsigned long)(windows, S("objectAtIndex:"), i);
        long each = MSG(long)(window, S("windowNumber")), at = MSG(long)(window, S("level"));
        if (windowAt(each, point) == nil) continue;
        if (number == 0 || at > level || (at == level && MSG(signed char)(window, S("isKeyWindow")))) { number = each; level = at; }
    }
    return number;
}
static void LBPostScroll(id self, SEL cmd, const void *event, unsigned window) {
    LBWheelTurnedOver((long) window);
    ((void (*)(id, SEL, const void *, unsigned)) sPostScroll)(self, cmd, event, window);
}
__attribute__((constructor)) static void LBInstallWheelWindow(void) {
    Class c = objc_getClass("NSWindow"), connection = objc_getClass("CGSConnectionWin32");
    Method m = c ? class_getClassMethod(c, S("windowNumberAtPoint:belowWindowWithWindowNumber:")) : NULL, post = connection ? class_getInstanceMethod(connection, S("_postScroll:window:")) : NULL;
    if (m) sAtPoint = method_setImplementation(m, (IMP) LBWindowNumberAtPoint);
    if (post) sPostScroll = method_setImplementation(post, (IMP) LBPostScroll);
}
