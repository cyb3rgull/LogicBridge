// LogicBridge R577: a graphics context for a bitmap image rep draws in the rep's points, not in its pixels.
//
// A rep of 28 x 87 pixels whose size was set to 21 x 64 points is how a program draws a picture for a display scale: on macOS the context made for it
// already carries the factor between the two. Ours had none, so everything drawn into such a rep came out smaller by the display scale (the head of
// Logic's playhead at every scale but 100 %). LB_NO_BITMAP_POINTS=1: as before.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdlib.h>
static id (*sMake)(id, SEL, id);
static id make(id self, SEL cmd, id rep) {
    id context = sMake(self, cmd, rep);
    if (context == nil || rep == nil) return context;
    const CGSize size = ((CGSize (*)(id, SEL)) objc_msgSend)(rep, sel_registerName("size"));
    const long wide = ((long (*)(id, SEL)) objc_msgSend)(rep, sel_registerName("pixelsWide")), high = ((long (*)(id, SEL)) objc_msgSend)(rep, sel_registerName("pixelsHigh"));
    if (!(size.width > 0 && size.height > 0 && isfinite(size.width) && isfinite(size.height)) || wide <= 0 || high <= 0) return context;
    double x = wide / size.width, y = high / size.height;
    // Never a rounding error too small: 30 / 22 * 22 is 29.999999999999996, and a program that makes its next bitmap with this factor cuts it to 29.
    for (int i = 0; i < 4 && x * size.width < wide; i++) x *= 1 + 2.220446049250313e-16;
    for (int i = 0; i < 4 && y * size.height < high; i++) y *= 1 + 2.220446049250313e-16;
    if (fabs(x - 1) < 1e-9 && fabs(y - 1) < 1e-9) return context;
    CGContextRef port = ((CGContextRef (*)(id, SEL)) objc_msgSend)(context, sel_registerName("graphicsPort"));
    if (port) CGContextScaleCTM(port, x, y);
    return context;
}
__attribute__((constructor)) static void LBInstallBitmapContext(void) {
    if (getenv("LB_NO_BITMAP_POINTS")) return;
    Class c = objc_getClass("NSGraphicsContext");
    Method m = c ? class_getClassMethod(c, sel_registerName("graphicsContextWithBitmapImageRep:")) : NULL;
    if (m) sMake = (__typeof__(sMake)) method_setImplementation(m, (IMP) make);
}
