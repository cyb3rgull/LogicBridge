// LogicBridge: windows whose program sets their size as numbers that include the title bar of macOS.
//
// On Windows the title bar is Windows' own and stands outside of what AppKit calls the frame, so frame and content are the same size here. A program that
// computes its frames (+frameRectForContentRect:) notices nothing. Logic's keyboard window does not compute: it has the three heights of its frame as
// numbers, with the 28 points of the macOS title bar in them. Its content came out 28 points too tall, and the upper edge of a panel that is meant to lie
// just below the window looked in at the bottom ("A empty  T empty  K empty" under the Musical Typing keys).
//
// The three numbers are taken without the title bar, the upper edge of the window stays. Any other height passes as it is: the window reads its own frame
// back and sets it again.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#define S(name) sel_registerName(name)
static const double kTitleBar = 28;
static const double sHeights[] = {117, 313, 313 + 125}; // keyboard, Musical Typing, Musical Typing with its samples
static CGRect fitted(CGRect r) {
    for (int i = 0; i < 3; i++)
        if (r.size.height == sHeights[i]) { r.size.height -= kTitleBar; r.origin.y += kTitleBar; break; }
    return r;
}
static void (*sSet)(id, SEL, CGRect, signed char);
static void (*sAnimate)(id, SEL, CGRect, signed char, signed char);
static void set(id self, SEL cmd, CGRect r, signed char display) { sSet(self, cmd, fitted(r), display); }
static void animate(id self, SEL cmd, CGRect r, signed char display, signed char animated) { sAnimate(self, cmd, fitted(r), display, animated); }
static void install(void) {
    Class window = objc_getClass("DfNewKeyboardWindow");
    Method s = window ? class_getInstanceMethod(window, S("setFrame:display:")) : NULL, a = window ? class_getInstanceMethod(window, S("setFrame:display:animate:")) : NULL;
    if (!s || !a) { fprintf(stderr, "LB_FRAME_HEIGHTS not installed\n"); return; }
    sSet = (__typeof__(sSet)) method_getImplementation(s);
    sAnimate = (__typeof__(sAnimate)) method_getImplementation(a);
    class_addMethod(window, S("setFrame:display:"), (IMP) set, method_getTypeEncoding(s));
    class_addMethod(window, S("setFrame:display:animate:"), (IMP) animate, method_getTypeEncoding(a));
}
__attribute__((constructor)) static void LBInstallFrameHeights(void) {
    ((id (*)(id, SEL, id, id, id, void (^)(id))) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSNotificationCenter"), sel_registerName("defaultCenter")), sel_registerName("addObserverForName:object:queue:usingBlock:"),
        (id) CFSTR("NSApplicationWillFinishLaunchingNotification"), nil, nil, ^(id note) { install(); });
}
