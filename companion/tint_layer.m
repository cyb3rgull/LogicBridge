// LogicBridge R554: a layer that colours the picture of the layer it lies in.
//
// The icons of the pads in Logic's Drum Machine Designer are a layer with the icon and in it one with a colour, set to be put over the icon
// where the icon is (compositingFilter = [CIFilter sourceAtopCompositingFilter]). CoreImage's class did not have that method, so there was no
// filter and each icon was a square of its colour. The method is here; such a layer is given a class of its own, and fast_render.m draws the
// picture of its parent in the colour in its place.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
__attribute__((visibility("hidden"))) Class LBTintLayer; // Nil until there is one
static id filter; static Class plain; static IMP sSet;
static id sourceAtop(id self, SEL cmd) { return filter; }
static void setFilter(id self, SEL cmd, id value) {
    ((void (*)(id, SEL, id)) sSet)(self, cmd, value);
    if (value == filter && object_getClass(self) == plain) {
        if (LBTintLayer == Nil) { Class c = objc_allocateClassPair(plain, "LBTintLayer", 0); objc_registerClassPair(c); LBTintLayer = c; }
        object_setClass(self, LBTintLayer);
    } else if (value != filter && LBTintLayer != Nil && object_getClass(self) == LBTintLayer) object_setClass(self, plain);
}
// The picture in the colour of the layer in it (kept with the layer until one of them is another).
__attribute__((visibility("hidden"))) id LBTintedPicture(id layer, id tint, id picture) {
    static char key;
    CGColorRef color = MSG(CGColorRef)(tint, S("backgroundColor"));
    if (color == NULL || MSG(signed char)(tint, S("isHidden"))) return picture;
    id kept = objc_getAssociatedObject(layer, &key); // picture, colour, the picture in it
    if (kept != nil && MSG(id, unsigned long)(kept, S("objectAtIndex:"), 0) == picture && CGColorEqualToColor((CGColorRef) MSG(id, unsigned long)(kept, S("objectAtIndex:"), 1), color))
        return MSG(id, unsigned long)(kept, S("objectAtIndex:"), 2);
    size_t w = CGImageGetWidth((CGImageRef) picture), h = CGImageGetHeight((CGImageRef) picture);
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, w, h, 8, w * 4, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    if (context == NULL) return picture;
    CGRect all = CGRectMake(0, 0, w, h);
    CGContextClearRect(context, all);
    CGContextDrawImage(context, all, (CGImageRef) picture);
    CGContextSetBlendMode(context, kCGBlendModeSourceAtop);
    CGContextSetFillColorWithColor(context, color);
    CGContextFillRect(context, all);
    CGImageRef made = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (made == NULL) return picture;
    id three[3] = {picture, (id) color, (id) made};
    kept = MSG(id, const id *, unsigned long)((id) objc_getClass("NSArray"), S("arrayWithObjects:count:"), three, 3);
    objc_setAssociatedObject(layer, &key, kept, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGImageRelease(made);
    return (id) made;
}
__attribute__((constructor)) static void begin(void) {
    Class filters = objc_getClass("CIFilter"); plain = objc_getClass("CALayer");
    if (filters == Nil || plain == Nil) return;
    filter = MSG(id)((id) CFSTR("sourceAtop"), S("retain"));
    if (!class_addMethod(object_getClass((id) filters), S("sourceAtopCompositingFilter"), (IMP) sourceAtop, "@@:")) return;
    sSet = method_setImplementation(class_getInstanceMethod(plain, S("setCompositingFilter:")), (IMP) setFilter);
}
