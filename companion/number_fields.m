// LogicBridge R584: the number fields of closed windows go away.
//
// A number field of MAToolKit (MAAKSegmentedScrubber) and the text in it (MAAKSegmentedTextView) keep each other: the text takes the field it lies in
// with two strong references and gives them back only when it is taken out of it, which nobody does when a window closes. So every such window left all its
// fields behind, and because the clock fields among them listen to the frame changes of ALL views, each of them went on calculating: the window
// "Transform" took 0.2 s at the first opening and 1.2 s at the seventieth. The text gives the field back when it leaves its window, and takes it again
// if it comes into one. And the parts of a field (text, two buttons) have helpers (mouse, selection, pictures…) that keep them just as strongly: when the
// field is gone, its parts let go of their helpers, and go too. LB_KEEP_NUMBER_FIELDS=1: as before.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define S(name) sel_registerName(name)
#define SEND(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
enum { HELD = 2 };
static Ivar sHeld[HELD]; static const char *const kHeld[HELD] = {"referenceViewForScrubbingArrows", "_hitTestDelegate"};
static void (*sWillMove)(id, SEL, id);
static const char kGivenBack;   // on the text: which of the two (bits) it has given back
static void LBFieldWillMove(id self, SEL cmd, id window) {
    sWillMove(self, cmd, window);
    id field = SEND(id)(self, S("superview")); if (!field) return;
    if (!window) {
        int given = 0; for (int i = 0; i < HELD; i++) if (object_getIvar(self, sHeld[i]) == field) given |= 1 << i;
        if (!given) return;
        objc_setAssociatedObject(self, &kGivenBack, @(given), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (int i = 0; i < HELD; i++) if (given & 1 << i) object_setIvarWithStrongDefault(self, sHeld[i], nil);
        return;
    }
    const int given = [objc_getAssociatedObject(self, &kGivenBack) intValue]; if (!given) return;
    for (int i = 0; i < HELD; i++) if ((given & 1 << i) && !object_getIvar(self, sHeld[i])) object_setIvarWithStrongDefault(self, sHeld[i], field);
    objc_setAssociatedObject(self, &kGivenBack, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// Takes the parts of a field that is gone apart: their own variables (not those of NSView and its like) are emptied.
static void letGo(id part) {
    for (Class c = object_getClass(part); c && !strncmp(class_getName(c), "MA", 2); c = class_getSuperclass(c)) {
        unsigned n = 0; Ivar *all = class_copyIvarList(c, &n);
        for (unsigned i = 0; i < n; i++) { const char *type = ivar_getTypeEncoding(all[i]); if (type && type[0] == '@' && object_getIvar(part, all[i])) object_setIvar(part, all[i], nil); }
        free(all);
    }
}
static Class sFieldClass;
static void LBFieldDealloc(id self, SEL cmd) {
    NSArray *parts = [[NSArray alloc] initWithArray:SEND(id)(self, S("subviews"))];
    struct objc_super up = {self, class_getSuperclass(sFieldClass)}; ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&up, cmd);
    for (id part in parts) if (!SEND(id)(part, S("superview"))) letGo(part);
    [parts release];
}
static void install(void) {
    Class text = objc_getClass("MAAKSegmentedTextView"); if (!text || sWillMove) return;
    Method m = class_getInstanceMethod(text, S("viewWillMoveToWindow:")); BOOL all = m != NULL;
    for (int i = 0; i < HELD; i++) all &= (sHeld[i] = class_getInstanceVariable(text, kHeld[i])) != NULL;
    if (!all) { fprintf(stderr, "LB_NUMBER_FIELDS not installed\n"); return; }
    sWillMove = (__typeof__(sWillMove)) method_getImplementation(m);
    sFieldClass = objc_getClass("MAAKSegmentedScrubber");
    if (sFieldClass && !class_addMethod(sFieldClass, S("dealloc"), (IMP)LBFieldDealloc, "v@:")) fprintf(stderr, "LB_NUMBER_FIELDS a field has its own -dealloc\n");
    class_replaceMethod(text, S("viewWillMoveToWindow:"), (IMP)LBFieldWillMove, method_getTypeEncoding(m));
}
__attribute__((constructor)) static void LBInstallNumberFields(void) {
    if (getenv("LB_KEEP_NUMBER_FIELDS")) return;
    [[NSNotificationCenter defaultCenter] addObserverForName:@"NSApplicationWillFinishLaunchingNotification" object:nil queue:nil usingBlock:^(NSNotification *note) { install(); }];
}
