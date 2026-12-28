// LogicBridge: -[NSPopUpButtonCell performClickWithFrame:inView:], which was missing.
//
// "Displays the pop-up button's menu": the way VSTGUI opens every option menu of a plug-in (COptionMenu::takeFocus makes a cell
// for it, selects the current item, sends this and then reads what the item's action left behind). Alchemy, ES2, the EXS and all
// other plug-ins drawn with it raised an exception instead, and no menu came. The menu is NSMenu's own: a pop-up shows it with the
// selected item over the control, a pull-down below it, without its first item, which is the title.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static id sChosen, sShown; // while a menu is up (main thread; a menu runs modally)

static void sent(id note) {
    id info = MSG(id)(note, S("userInfo")), item = info ? MSG(id, id)(info, S("objectForKey:"), (id) CFSTR("MenuItem")) : nil;
    if (item != nil && MSG(id)(item, S("menu")) == sShown) sChosen = item;
}
static void LBPerformClickWithFrame(id self, SEL cmd, CGRect frame, id view) {
    id menu = MSG(id)(self, S("menu"));
    if (menu == nil || view == nil || !MSG(signed char)(self, S("isEnabled"))) return;
    long count = MSG(long)(menu, S("numberOfItems"));
    BOOL pullsDown = MSG(signed char)(self, S("pullsDown")) != 0, flipped = MSG(signed char)(view, S("isFlipped")) != 0;
    id title = pullsDown && count > 0 ? MSG(id, long)(menu, S("itemAtIndex:"), 0) : nil, positioned = pullsDown ? nil : MSG(id)(self, S("selectedItem"));
    BOOL wasHidden = title != nil && MSG(signed char)(title, S("isHidden"));
    CGPoint at = CGPointMake(CGRectGetMinX(frame), flipped == pullsDown ? CGRectGetMaxY(frame) : CGRectGetMinY(frame));
    id shown = sShown, chosen = sChosen;
    sShown = menu; sChosen = nil;
    MSG(id)(self, S("retain")); MSG(id)(menu, S("retain"));
    // (CoreFoundation's local center is another one here: AppKit's notifications come through NSNotificationCenter only)
    id center = MSG(id)((id) objc_getClass("NSNotificationCenter"), S("defaultCenter"));
    id token = MSG(id, id, id, id, void (^)(id))(center, S("addObserverForName:object:queue:usingBlock:"), (id) CFSTR("NSMenuDidSendActionNotification"), nil, nil, ^(id note) { sent(note); });
    if (title != nil && !wasHidden) MSG(void, signed char)(title, S("setHidden:"), 1);
    @try {
        MSG(signed char, id, CGPoint, id)(menu, S("popUpMenuPositioningItem:atLocation:inView:"), positioned, at, view);
    } @finally {
        MSG(void, id)(center, S("removeObserver:"), token);
        if (title != nil && !wasHidden) MSG(void, signed char)(title, S("setHidden:"), 0);
        if (sChosen != nil && MSG(long, id)(menu, S("indexOfItem:"), sChosen) >= 0 && MSG(id)(self, S("menu")) == menu) MSG(void, id)(self, S("selectItem:"), sChosen);
        sShown = shown; sChosen = chosen;
        MSG(void)(menu, S("release")); MSG(void)(self, S("release"));
    }
}
__attribute__((constructor)) static void LBInstallPopUpClick(void) {
    Class c = objc_getClass("NSPopUpButtonCell");
    if (c == Nil || class_getInstanceMethod(c, S("performClickWithFrame:inView:"))) return;
    class_addMethod(c, S("performClickWithFrame:inView:"), (IMP) LBPerformClickWithFrame, "v56@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16@48");
}

// The tag of a pop-up button without a selected item is -1. It was 0, so that a binding with the value 0 found nothing to change, and the button
// stayed empty (Velocity Response of the Auto Sampler: "Linear" has the tag 0).
#import <objc/runtime.h>
#import <objc/message.h>
static long (*sSelectedTag)(id, SEL);
static long LBSelectedTag(id self, SEL cmd) {
    return ((long (*)(id, SEL)) objc_msgSend)(self, sel_registerName("indexOfSelectedItem")) < 0 ? -1 : sSelectedTag(self, cmd);
}
__attribute__((constructor)) static void LBInstallSelectedTag(void) {
    Class c = objc_getClass("NSPopUpButton");
    Method m = c ? class_getInstanceMethod(c, sel_registerName("selectedTag")) : NULL;
    if (m) sSelectedTag = (long (*)(id, SEL)) method_setImplementation(m, (IMP) LBSelectedTag);
}
