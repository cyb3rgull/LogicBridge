// LogicBridge: -[NSTextField alignmentRectInsets].
//
// The alignment rectangle of a label (a text field without border and bezel) is its text: 2 points less than the frame at both sides, the
// margin its cell keeps. Interface Builder's nibs are made with it ("Options" of the metronome settings: 20 points from the edge, frame at 18).
// Without it every label that layout places was 4 points narrower than its text needs once it had no room to grow, and 2 points off.
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>
#define ASK(o, name) ((signed char (*)(id, SEL)) objc_msgSend)(o, sel_registerName(name))
typedef struct { double top, left, bottom, right; } Insets;
static Insets (*sView)(id, SEL);
static Insets LBTextFieldInsets(id self, SEL cmd) {
    if (ASK(self, "isBezeled") || ASK(self, "isBordered")) return sView(self, cmd);
    return (Insets){0, 2, 0, 2};
}

// A separator is a line one point thick in a frame of five, and takes no more room across. (Without a size of its own the one in Logic's project settings,
// General, became as tall as the screen, and so did the window.)
typedef struct { double width, height; } Size;
static Size (*sBoxSize)(id, SEL);
static Insets (*sBoxInsets)(id, SEL);
static int separator(id box) { // 1 = lies, 2 = stands
    if (((unsigned long (*)(id, SEL)) objc_msgSend)(box, sel_registerName("boxType")) != 2) return 0;
    float (*hugs)(id, SEL, long) = (float (*)(id, SEL, long)) objc_msgSend; SEL s = sel_registerName("contentHuggingPriorityForOrientation:");
    const float across = hugs(box, s, 0), down = hugs(box, s, 1);
    if (across != down) return across > down ? 2 : 1;
    struct { double x, y, width, height; } f = ((__typeof__(f) (*)(id, SEL)) objc_msgSend_stret)(box, sel_registerName("frame"));
    return f.width >= f.height ? 1 : 2;
}
static Size LBBoxSize(id self, SEL cmd) { const int k = separator(self); return k == 1 ? (Size){-1, 1} : k == 2 ? (Size){1, -1} : sBoxSize(self, cmd); }
static Insets LBBoxInsets(id self, SEL cmd) { const int k = separator(self); return k == 1 ? (Insets){2, 0, 2, 0} : k == 2 ? (Insets){0, 2, 0, 2} : sBoxInsets(self, cmd); }

// A text that wraps is as high as its lines at the width layout gave it. Before the first layout that width is the nib's, which can belong to another text (4 points
// for an empty label): then the text counts as one line until layout has been there. (The same window was measured with a letter to each line.)
static Size (*sLayoutSize)(id, SEL);
static void (*sTextLayout)(id, SEL);
static char sLaidOut;
static Size LBTextLayoutSize(id self, SEL cmd) {
    const Size size = sLayoutSize(self, cmd);
    if (size.height < 40 || objc_getAssociatedObject(self, &sLaidOut) != nil) return size;
    struct { double x, y, width, height; } f = ((__typeof__(f) (*)(id, SEL)) objc_msgSend_stret)(self, sel_registerName("frame"));
    return f.height > 0 && size.height > 3 * f.height ? ((Size (*)(id, SEL)) objc_msgSend)(self, sel_registerName("intrinsicContentSize")) : size;
}
static void LBTextLayout(id self, SEL cmd) {
    if (objc_getAssociatedObject(self, &sLaidOut) == nil) objc_setAssociatedObject(self, &sLaidOut, (id) object_getClass(self), OBJC_ASSOCIATION_ASSIGN);
    sTextLayout(self, cmd);
}

// R573: a heading in a field that is a point lower than its line (24 points in a field of 28: "What's New in Logic Pro") lost the lower edge of its "g". Its
// line takes the missing point above, where it has nothing. Only large letters: small ones stand where they always stood.
typedef struct { double x, y, width, height; } Rect;
static void (*sInterior)(id, SEL, Rect, id);
static void LBInterior(id self, SEL cmd, Rect frame, id view) {
    id font = ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("font"));
    double (*of)(id, SEL) = (double (*)(id, SEL)) objc_msgSend;
    if (font != nil && of(font, sel_registerName("pointSize")) >= 20 && !ASK(self, "isBezeled") && !ASK(self, "isBordered")) {
        const double more = of(font, sel_registerName("ascender")) - of(font, sel_registerName("descender")) - frame.height;
        if (more > 0 && more <= 2) { frame.height += more; if (ASK(view, "isFlipped")) frame.y -= more; }
    }
    sInterior(self, cmd, frame, view);
}

__attribute__((constructor)) static void LBInstallLabelInsets(void) {
    Class c = objc_getClass("NSTextField");
    SEL s = sel_registerName("alignmentRectInsets");
    Method m = class_getInstanceMethod(c, s);
    if (m == NULL || getenv("LB_NO_LABEL_INSETS")) return;
    sView = (void *) method_getImplementation(m);
    class_addMethod(c, s, (IMP) LBTextFieldInsets, method_getTypeEncoding(m));
    Class cell = objc_getClass("NSTextFieldCell"); Method inside = class_getInstanceMethod(cell, sel_registerName("drawInteriorWithFrame:inView:"));
    if (inside != NULL) { sInterior = (void *) method_getImplementation(inside); if (!class_addMethod(cell, method_getName(inside), (IMP) LBInterior, method_getTypeEncoding(inside))) method_setImplementation(inside, (IMP) LBInterior); }
    Class box = objc_getClass("NSBox"); SEL size = sel_registerName("intrinsicContentSize");
    Method a = class_getInstanceMethod(box, size), b = class_getInstanceMethod(box, s);
    if (a == NULL || b == NULL) return;
    sBoxSize = (void *) method_getImplementation(a); sBoxInsets = (void *) method_getImplementation(b);
    class_addMethod(box, size, (IMP) LBBoxSize, method_getTypeEncoding(a)); class_addMethod(box, s, (IMP) LBBoxInsets, method_getTypeEncoding(b));
    Method l = class_getInstanceMethod(c, sel_registerName("_intrinsicContentSizeForLayout")), t = class_getInstanceMethod(c, sel_registerName("layout"));
    if (l == NULL || t == NULL) return;
    sLayoutSize = (void *) method_getImplementation(l); sTextLayout = (void *) method_getImplementation(t);
    if (!class_addMethod(c, method_getName(l), (IMP) LBTextLayoutSize, method_getTypeEncoding(l))) method_setImplementation(l, (IMP) LBTextLayoutSize);
    if (!class_addMethod(c, method_getName(t), (IMP) LBTextLayout, method_getTypeEncoding(t))) method_setImplementation(t, (IMP) LBTextLayout);
}
