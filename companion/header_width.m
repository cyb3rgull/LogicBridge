// LogicBridge R577: the step sequencer's column of row names keeps its smallest whole width at every display scale.
//
// Logic puts the column's width (367 points at first) on whole pixels: round(width * scale) / scale. On a Mac the scale is 1 or 2 and a whole number of points stays
// what it is. At 175 % the 642.25 pixels became 642 = 366.86 points, 0.14 points less than the row's controls need beside each other, and every row
// lost its "/16" menu. So the width given to Logic is already on whole pixels, and never on fewer than were asked for. LB_NO_HEADER_WIDTH=1: as before.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdlib.h>
static void (*sUpdate)(id, SEL, double, signed char, id);
static void update(id self, SEL cmd, double width, signed char cursor, id block) {
    id screen = ((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSScreen"), sel_registerName("mainScreen"));
    const double scale = screen ? ((double (*)(id, SEL)) objc_msgSend)(screen, sel_registerName("backingScaleFactor")) : 1;
    if (scale > 1 && scale != floor(scale) && isfinite(width)) {
        // A width kept in a project may already have lost its part of a pixel.
        const double whole = rint(width);
        if (fabs(whole - width) * scale <= 0.5) width = whole;
        width = ceil(width * scale - 1e-3) / scale;
    }
    sUpdate(self, cmd, width, cursor, block);
}
static void install(void) {
    Class c = objc_getClass("LgStepSequencerView");
    Method m = c ? class_getInstanceMethod(c, sel_registerName("updateHeaderWidth:updateCursor:block:")) : NULL;
    if (m) sUpdate = (__typeof__(sUpdate)) method_setImplementation(m, (IMP) update);
}
__attribute__((constructor)) static void LBInstallHeaderWidth(void) {
    if (getenv("LB_NO_HEADER_WIDTH")) return;
    ((id (*)(id, SEL, id, id, id, void (^)(id))) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSNotificationCenter"), sel_registerName("defaultCenter")), sel_registerName("addObserverForName:object:queue:usingBlock:"),
        (id) CFSTR("NSApplicationWillFinishLaunchingNotification"), nil, nil, ^(id note) { install(); });
}
