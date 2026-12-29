// LogicBridge: AppKit API of newer macOS releases that Cocotron's AppKit lacks, added to the existing classes at load
// time (built into /usr/lib/liblbappkitcompat.dylib, loaded through the Cocoa umbrella). Each method is a real
// implementation; nothing is stubbed.
//
// -[NSBezierPath CGPath] (macOS 14): the path as a CGPath. Logic 13 asks for it while it builds the project window
// (CreateDocwEditorWindow); without it the window was created but never shown.
#include <objc/runtime.h>
#include <objc/message.h>
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <limits.h>
#include <mach-o/loader.h>

typedef double CGFloat;
typedef struct { CGFloat x, y; } CGPoint;
typedef const struct CGPath *CGPathRef;
typedef struct CGPath *CGMutablePathRef;
typedef struct CGAffineTransform CGAffineTransform;
extern CGMutablePathRef CGPathCreateMutable(void);
extern void CGPathMoveToPoint(CGMutablePathRef, const CGAffineTransform *, CGFloat, CGFloat);
extern void CGPathAddLineToPoint(CGMutablePathRef, const CGAffineTransform *, CGFloat, CGFloat);
extern void CGPathAddCurveToPoint(CGMutablePathRef, const CGAffineTransform *, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat);
extern void CGPathAddQuadCurveToPoint(CGMutablePathRef, const CGAffineTransform *, CGFloat, CGFloat, CGFloat, CGFloat);
extern void CGPathCloseSubpath(CGMutablePathRef);
extern void CGPathRelease(CGPathRef);

enum { LBMoveTo = 0, LBLineTo = 1, LBCurveTo = 2, LBClosePath = 3, LBQuadraticCurveTo = 4 };
static char kLBCGPathKey;

// The CGPath belongs to the bezier path (as on macOS the caller does not release it); it stays valid until the next
// call or until the bezier path is deallocated.
static CGPathRef LBBezierPathCGPath(id self, SEL _cmd) {
    (void) _cmd;
    long count = ((long (*)(id, SEL)) objc_msgSend)(self, sel_registerName("elementCount"));
    SEL elementSel = sel_registerName("elementAtIndex:associatedPoints:");
    CGMutablePathRef path = CGPathCreateMutable();
    for (long i = 0; i < count; i++) {
        CGPoint p[3] = {{0, 0}, {0, 0}, {0, 0}};
        long kind = ((long (*)(id, SEL, long, CGPoint *)) objc_msgSend)(self, elementSel, i, p);
        switch (kind) {
        case LBMoveTo: CGPathMoveToPoint(path, NULL, p[0].x, p[0].y); break;
        case LBLineTo: CGPathAddLineToPoint(path, NULL, p[0].x, p[0].y); break;
        case LBCurveTo: CGPathAddCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y); break;
        case LBQuadraticCurveTo: CGPathAddQuadCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y); break;
        case LBClosePath: CGPathCloseSubpath(path); break;
        default: break;
        }
    }
    objc_setAssociatedObject(self, &kLBCGPathKey, (id) path, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGPathRelease(path);
    return path;
}

// -[NSCell importsGraphics] / -setImportsGraphics: (AppKit, NSCell.h). Default NO. Turning it on also allows editing
// text attributes; turning off attribute editing turns it off (Apple's documented coupling). Cocotron's NSCell has
// allowsEditingTextAttributes but not this flag.
static char kLBImportsGraphicsKey;
static signed char LBCellImportsGraphics(id self, SEL _cmd) {
    (void) _cmd;
    return objc_getAssociatedObject(self, &kLBImportsGraphicsKey) != nil;
}
static void LBCellSetImportsGraphics(id self, SEL _cmd, signed char value) {
    (void) _cmd;
    objc_setAssociatedObject(self, &kLBImportsGraphicsKey, value ? (id) &kLBImportsGraphicsKey : nil, OBJC_ASSOCIATION_ASSIGN);
    if (value)
        ((void (*)(id, SEL, signed char)) objc_msgSend)(self, sel_registerName("setAllowsEditingTextAttributes:"), 1);
}
static IMP gCellSetAllowsEditing;
static void LBCellSetAllowsEditingTextAttributes(id self, SEL _cmd, signed char value) {
    ((void (*)(id, SEL, signed char)) gCellSetAllowsEditing)(self, _cmd, value);
    if (!value) objc_setAssociatedObject(self, &kLBImportsGraphicsKey, nil, OBJC_ASSOCIATION_ASSIGN);
}

// -[NSButtonCell setAttributedAlternateTitle:] (Cocotron: NSUnimplementedMethod). The attributed alternate title is
// kept with the cell; -alternateTitle (Cocotron's _alternateTitle ivar) becomes its string, as on macOS, and
// -attributedAlternateTitle returns it as long as no plain alternate title replaced it since.
static char kLBAttributedAlternateTitleKey;
static IMP gButtonAttributedAlternateTitle;
static id LBSend(id obj, const char *sel) { return ((id (*)(id, SEL)) objc_msgSend)(obj, sel_registerName(sel)); }
static void LBButtonSetAttributedAlternateTitle(id self, SEL _cmd, id title) {
    (void) _cmd;
    Ivar iv = class_getInstanceVariable(objc_getClass("NSButtonCell"), "_alternateTitle");
    id copy = title != nil ? LBSend(title, "copy") : nil;
    objc_setAssociatedObject(self, &kLBAttributedAlternateTitleKey, copy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (iv != NULL) {
        id *slot = (id *) ((char *) self + ivar_getOffset(iv));
        id string = copy != nil ? LBSend(LBSend(copy, "string"), "copy") : nil;
        id old = *slot; *slot = string;
        if (old != nil) LBSend(old, "release");
    }
    if (copy != nil) LBSend(copy, "release");
}
static id LBButtonAttributedAlternateTitle(id self, SEL _cmd) {
    id stored = objc_getAssociatedObject(self, &kLBAttributedAlternateTitleKey);
    if (stored != nil) {
        id current = ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("alternateTitle"));
        if (((signed char (*)(id, SEL, id)) objc_msgSend)(LBSend(stored, "string"), sel_registerName("isEqualToString:"), current))
            return stored;
    }
    return ((id (*)(id, SEL)) gButtonAttributedAlternateTitle)(self, _cmd);
}

// -[NSToolbar setItemIdentifiers:] (macOS 15): replaces the toolbar's items by the items for these identifiers, in
// order. Built on Cocotron's own item handling (the delegate creates each item, the toolbar view and the
// will-add/did-remove notifications follow), so it behaves like removing every item and inserting the new ones.
static void LBToolbarSetItemIdentifiers(id self, SEL _cmd, id identifiers) {
    (void) _cmd;
    id current = LBSend(self, "itemIdentifiers");
    if (current != nil && identifiers != nil &&
        ((signed char (*)(id, SEL, id)) objc_msgSend)(current, sel_registerName("isEqualToArray:"), identifiers)) return;
    long count = ((long (*)(id, SEL)) objc_msgSend)(LBSend(self, "items"), sel_registerName("count"));
    for (long i = count - 1; i >= 0; i--)
        ((void (*)(id, SEL, long)) objc_msgSend)(self, sel_registerName("_removeItemAtIndex:"), i);
    long n = identifiers ? ((long (*)(id, SEL)) objc_msgSend)(identifiers, sel_registerName("count")) : 0, at = 0;
    for (long i = 0; i < n; i++) {
        id identifier = ((id (*)(id, SEL, long)) objc_msgSend)(identifiers, sel_registerName("objectAtIndex:"), i);
        id item = ((id (*)(id, SEL, id, signed char)) objc_msgSend)(self, sel_registerName("_itemForItemIdentifier:willBeInsertedIntoToolbar:"), identifier, 1);
        if (item == nil) continue;   // the delegate has no item for this identifier
        ((void (*)(id, SEL, id, long)) objc_msgSend)(self, sel_registerName("_insertItem:atIndex:"), item, at++);
    }
    if (((signed char (*)(id, SEL)) objc_msgSend)(self, sel_registerName("autosavesConfiguration")))
        ((void (*)(id, SEL)) objc_msgSend)(self, sel_registerName("saveConfiguration"));
}

// -[NSMatrix addRowWithCells:] / -addColumnWithCells: (classic AppKit; Cocotron has only the insert forms).
static void LBMatrixAddRowWithCells(id self, SEL _cmd, id cells) {
    (void) _cmd;
    long rows = ((long (*)(id, SEL)) objc_msgSend)(self, sel_registerName("numberOfRows"));
    ((void (*)(id, SEL, long, id)) objc_msgSend)(self, sel_registerName("insertRow:withCells:"), rows, cells);
}
static void LBMatrixAddColumnWithCells(id self, SEL _cmd, id cells) {
    (void) _cmd;
    long columns = ((long (*)(id, SEL)) objc_msgSend)(self, sel_registerName("numberOfColumns"));
    ((void (*)(id, SEL, long, id)) objc_msgSend)(self, sel_registerName("insertColumn:withCells:"), columns, cells);
}

// -[NSSlider trackFillColor] / -setTrackFillColor: (macOS 10.12.2): the color of the filled part of the track, nil
// for the default. The value is kept and the slider redrawn. Cocotron's own NSSliderCell does not draw a fill color
// yet (open); cells that draw themselves, like Logic's zoom slider, read the property.
static char kLBTrackFillColorKey;
static id LBSliderTrackFillColor(id self, SEL _cmd) { (void) _cmd; return objc_getAssociatedObject(self, &kLBTrackFillColorKey); }
static void LBSliderSetTrackFillColor(id self, SEL _cmd, id color) {
    (void) _cmd;
    objc_setAssociatedObject(self, &kLBTrackFillColorKey, color, OBJC_ASSOCIATION_COPY_NONATOMIC);
    ((void (*)(id, SEL, signed char)) objc_msgSend)(self, sel_registerName("setNeedsDisplay:"), 1);
}

// -[NSControl borderShape] / -setBorderShape: (macOS 26, NSControlBorderShape: automatic 0, capsule, rounded
// rectangle, circle): the outline of the control's bezel. The value is kept and the control redrawn; Cocotron's
// cells draw their own bezel shapes and do not read it yet (open).
static char kLBBorderShapeKey;
static long LBControlBorderShape(id self, SEL _cmd) {
    (void) _cmd;
    id number = objc_getAssociatedObject(self, &kLBBorderShapeKey);
    return number ? ((long (*)(id, SEL)) objc_msgSend)(number, sel_registerName("integerValue")) : 0;
}
static void LBControlSetBorderShape(id self, SEL _cmd, long shape) {
    (void) _cmd;
    id number = ((id (*)(id, SEL, long)) objc_msgSend)((id) objc_getClass("NSNumber"), sel_registerName("numberWithInteger:"), shape);
    objc_setAssociatedObject(self, &kLBBorderShapeKey, number, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, signed char)) objc_msgSend)(self, sel_registerName("setNeedsDisplay:"), 1);
}

// -[NSMenu selectedItems] / -setSelectedItems: (macOS 14): the items whose state is on. Setting turns exactly those
// items on and every other item of the menu off (Apple: "the menu items that are selected").
static id LBMenuSelectedItems(id self, SEL _cmd) {
    (void) _cmd;
    id items = LBSend(self, "itemArray");
    id result = LBSend((id) objc_getClass("NSMutableArray"), "array");
    long n = items ? ((long (*)(id, SEL)) objc_msgSend)(items, sel_registerName("count")) : 0;
    for (long i = 0; i < n; i++) {
        id item = ((id (*)(id, SEL, long)) objc_msgSend)(items, sel_registerName("objectAtIndex:"), i);
        if (((long (*)(id, SEL)) objc_msgSend)(item, sel_registerName("state")) == 1)
            ((void (*)(id, SEL, id)) objc_msgSend)(result, sel_registerName("addObject:"), item);
    }
    return result;
}
static void LBMenuSetSelectedItems(id self, SEL _cmd, id selected) {
    (void) _cmd;
    id items = LBSend(self, "itemArray");
    long n = items ? ((long (*)(id, SEL)) objc_msgSend)(items, sel_registerName("count")) : 0;
    for (long i = 0; i < n; i++) {
        id item = ((id (*)(id, SEL, long)) objc_msgSend)(items, sel_registerName("objectAtIndex:"), i);
        signed char on = selected && ((signed char (*)(id, SEL, id)) objc_msgSend)(selected, sel_registerName("containsObject:"), item);
        ((void (*)(id, SEL, long)) objc_msgSend)(item, sel_registerName("setState:"), on ? 1 : 0);
    }
}

// Adds an instance method the class (and its superclasses) does not have yet.
static id LBColorString(const char *text) {
    return ((id (*)(id, SEL, const char *))objc_msgSend)((id)objc_getClass("NSString"),
            sel_registerName("stringWithUTF8String:"), text);
}

// Describe the resolved color, including alpha. Hue buckets approximate spoken
// color names; keep exact component values available for similar shades.
static id LBColorAccessibilityName(id self, SEL cmd) {
    (void)cmd;
    id rgb = ((id (*)(id, SEL, id))objc_msgSend)(self, sel_registerName("colorUsingColorSpaceName:"),
            LBColorString("NSDeviceRGBColorSpace"));
    if (!rgb) {
        fprintf(stderr, "LB_COMPAT accessibilityName: cannot convert color to RGB\n");
        return ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("description"));
    }
    const char *components[] = {"redComponent", "greenComponent", "blueComponent", "alphaComponent"};
    int c[4];
    for (int i = 0; i < 4; ++i) {
        double v = ((double (*)(id, SEL))objc_msgSend)(rgb, sel_registerName(components[i]));
        c[i] = !(v > 0) ? 0 : v >= 1 ? 255 : (int)(255 * v + 0.5);
    }
    int r = c[0], g = c[1], b = c[2];
    int hi = r > g ? r : g, lo = r < g ? r : g;
    if (b > hi) hi = b;
    if (b < lo) lo = b;
    const char *name;
    if (!c[3]) return LBColorString("Transparent");
    if (hi - lo < 8) name = hi < 8 ? "Black" : lo > 247 ? "White" : "Gray";
    else {
        static const char *hues[] = {"Red", "Orange", "Yellow", "Lime", "Green", "Spring green",
                                     "Cyan", "Azure", "Blue", "Violet", "Magenta", "Rose"};
        double hue = hi == r ? (g-b)/(double)(hi-lo) :
                     hi == g ? 2 + (b-r)/(double)(hi-lo) : 4 + (r-g)/(double)(hi-lo);
        name = hues[(int)(2 * hue + 12.5) % 12];
    }
    char text[100];
    if (c[3] == 255) snprintf(text, sizeof text, "%s, RGB %d, %d, %d", name, r, g, b);
    else snprintf(text, sizeof text, "%s, RGB %d, %d, %d, %d%% opacity", name, r, g, b, (100*c[3]+127)/255);
    return LBColorString(text);
}

static void LBAdd(Class cls, const char *name, IMP imp, const char *types) {
    SEL sel = sel_registerName(name);
    int added = class_getInstanceMethod(cls, sel) == NULL && class_addMethod(cls, sel, imp, types);
    if (getenv("LB_TRACE_COMPAT") != NULL)
        fprintf(stderr, "LB_COMPAT -[%s %s] %s\n", class_getName(cls), name, added ? "added" : "already present");
}

// Cocotron uses fittingSize for both ends of a toolbar item's size range.
// A horizontally resizable container pinned to its children can fit down to
// their minimum width. Preserve its requested width when the container has
// neither an intrinsic width nor a width constraint of its own. Explicit
// toolbar item sizes bypass _viewSize in Cocotron.
typedef struct { double width, height; } LBSize;
typedef struct { CGPoint origin; LBSize size; } LBRect;

// NSBrowser tiles in logical points. Ask the browser for the current column
// frame so a resize, column separator or subclass layout is reflected at once.
static double LBBrowserWidth(id browser, SEL cmd, long column) {
    LBRect frame = {0};
    ((void (*)(LBRect *, id, SEL, long))objc_msgSend_stret)(
        &frame, browser, sel_registerName("frameOfColumn:"), column);
    return frame.size.width;
}

static IMP originalToolbarSize;

static long LBInteger(id obj, const char *name) {
    return ((long (*)(id, SEL))objc_msgSend)(obj, sel_registerName(name));
}

static LBRect LBFrame(id view);
static id LBAt(id items, long i);
static const char *LBDescribe(id obj) {
    return obj ? (const char *)LBSend(LBSend(obj, "description"), "UTF8String") : "-";
}
// Typed reads from property-list dictionaries. Preserve any implementation
// already provided by the Foundation runtime or the application.
static id LBPropertyValue(id dict, id key, const char *conversion) {
    id value = ((id (*)(id,SEL,id))objc_msgSend)(dict,sel_registerName("objectForKey:"),key);
    if (getenv("LB_TRACE_COMPAT")) fprintf(stderr, "LB_PROPERTY %s type=%s\n", conversion, value ? object_getClassName(value) : "-");
    return value && class_getInstanceMethod(object_getClass(value), sel_registerName(conversion)) ? value : nil;
}
static long LBIntegerForKey(id dict, SEL cmd, id key) {
    return LBInteger(LBPropertyValue(dict, key, "integerValue"), "integerValue");
}

// TextKit 1 container policy. Do not overwrite the attributed string's
// paragraph style: the container controls only its last available line.
static char lbBreakKey, lbLineLimitKey;
static unsigned long LBContainerRead(id self, SEL cmd) {
    char *key = cmd == sel_registerName("lineBreakMode") ? &lbBreakKey : &lbLineLimitKey;
    id value = objc_getAssociatedObject(self, key);
    return value ? (unsigned long)LBInteger(value, "unsignedLongValue") : 0;
}
static void LBContainerWrite(id self, SEL cmd, unsigned long value) {
    int mode = cmd == sel_registerName("setLineBreakMode:");
    char *key = mode ? &lbBreakKey : &lbLineLimitKey;
    if (getenv("LB_TRACE_COMPAT")) fprintf(stderr, "LB_TEXT %s=%lu\n", sel_getName(cmd), value);
    if (LBContainerRead(self, sel_registerName(mode ? "lineBreakMode" : "maximumNumberOfLines")) == value) return;
    id number = value ? ((id (*)(id,SEL,unsigned long))objc_msgSend)((id)objc_getClass("NSNumber"),
                                  sel_registerName("numberWithUnsignedLong:"), value) : nil;
    objc_setAssociatedObject(self, key, number, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id manager = LBSend(self, "layoutManager");
    SEL changed = sel_registerName("textContainerChangedGeometry:");
    if (manager && class_getInstanceMethod(object_getClass(manager), changed))
        ((void (*)(id,SEL,id))objc_msgSend)(manager, changed, self);
}

static LBSize LBToolbarSize(id item, SEL cmd) {
    LBSize size = ((LBSize (*)(id, SEL))originalToolbarSize)(item, cmd);
    id view = LBSend(item, "_contentView");
    if (!view) return size;
    id sub = LBSend(view, "subviews");
    if (LBInteger(sub, "count") == 1) {
        id child = LBAt(sub, 0);
        LBRect content = LBFrame(child);
        if (getenv("LB_TRACE_TOOLBAR") && size.width > 64)
            fprintf(stderr, "LB_FIT id=%s size=%.1fx%.1f frameH=%.1f mask=%ld child=%.1fx%.1f y=%.1f mask=%ld\n",
                    LBDescribe(LBSend(item, "itemIdentifier")),size.width,size.height,LBFrame(view).size.height,
                    LBInteger(view,"autoresizingMask"),content.size.width,content.size.height,content.origin.y,
                    LBInteger(child,"autoresizingMask"));
        if (content.size.height > size.height && content.size.width == size.width &&
            !(LBInteger(child, "autoresizingMask") & 16) &&
            ((LBSize (*)(id, SEL))objc_msgSend)(view, sel_registerName("intrinsicContentSize")).height < 0)
            size.height = content.size.height;
    }
    if (!(LBInteger(view, "autoresizingMask") & 2)) return size; // NSViewWidthSizable
    LBRect frame;
    ((void (*)(LBRect *, id, SEL))objc_msgSend_stret)(&frame, view, sel_registerName("frame"));
    if (frame.size.width <= size.width) return size;
    LBSize intrinsic = ((LBSize (*)(id, SEL))objc_msgSend)(view, sel_registerName("intrinsicContentSize"));
    if (intrinsic.width >= 0) return size;
    id constraints = LBSend(view, "constraints");
    long count = constraints ? LBInteger(constraints, "count") : 0;
    int leading = 0, trailing = 0;
    for (long i = 0; i < count; ++i) {
        id c = ((id (*)(id, SEL, long))objc_msgSend)(constraints, sel_registerName("objectAtIndex:"), i);
        id first = LBSend(c, "firstItem"), second = LBSend(c, "secondItem");
        long a = first == view ? LBInteger(c, "firstAttribute") : 0;
        long b = second == view ? LBInteger(c, "secondAttribute") : 0;
        if (a == 7 || b == 7) return size; // NSLayoutAttributeWidth
        if (!first || !second || LBInteger(c, "relation") != 0) continue;
        if (a == 5 || b == 5) leading = 1;
        if (a == 6 || b == 6) trailing = 1;
    }
    if (leading && trailing) size.width = frame.size.width;
    return size;
}

static IMP lbToolbarDraw, lbImageDraw;
// Cocotron draws overflow controls but leaves custom toolbar views without
// a bezel. Build contiguous groups from the visible button frames, keeping
// spacers, flexible display views and the original hit targets intact.

static LBRect LBFrame(id view) {
    LBRect r;
    ((void (*)(LBRect *, id, SEL))objc_msgSend_stret)(&r, view, sel_registerName("frame"));
    return r;
}

static id LBAt(id items, long i) {
    return ((id (*)(id, SEL, long))objc_msgSend)(items, sel_registerName("objectAtIndex:"), i);
}

static id LBGray(double white, double alpha) {
    return ((id (*)(id, SEL, double, double))objc_msgSend)((id)objc_getClass("NSColor"),
            sel_registerName("colorWithCalibratedWhite:alpha:"), white, alpha);
}

extern void *CGBitmapContextGetData(void *);
extern size_t CGBitmapContextGetWidth(void *), CGBitmapContextGetHeight(void *), CGBitmapContextGetBytesPerRow(void *), CGBitmapContextGetBitsPerPixel(void *);
extern unsigned CGBitmapContextGetBitmapInfo(void *);
extern LBRect CGContextConvertRectToDeviceSpace(void *, LBRect);

#include "lb_frost.h"
extern void *CGColorSpaceCreateDeviceRGB(void);
extern void CGColorSpaceRelease(void *);
extern void *CGBitmapContextCreate(void *, size_t, size_t, size_t, size_t, void *, unsigned);
extern void *CGBitmapContextCreateImage(void *);
extern void CGContextRelease(void *);
extern void CGImageRelease(void *);

// Only sample a complete, freshly invalidated group. On smaller redraws
// the backing store can already contain glyphs from the previous frame.
static int LBPaintFrost(id owner, LBRect rect, LBRect dirty, int dark) {
    static char keys[2];
    id graphics = LBSend((id)objc_getClass("NSGraphicsContext"), "currentContext");
    void *ctx = (void *)LBSend(graphics, "graphicsPort");
    if (!ctx || !((signed char (*)(id,SEL,Class))objc_msgSend)((id)ctx,
            sel_registerName("isKindOfClass:"), objc_getClass("O2BitmapContext"))) return 0;
    LBRect r = CGContextConvertRectToDeviceSpace(ctx, rect);
    if (!(r.origin.x >= 0 && r.origin.y >= 0 && r.size.width >= r.size.height &&
          r.size.width <= 4096 && r.size.height >= 4 && r.size.height <= 256 &&
          r.origin.x+r.size.width <= CGBitmapContextGetWidth(ctx) &&
          r.origin.y+r.size.height <= CGBitmapContextGetHeight(ctx))) return 0;
    int x = (int)r.origin.x, y = (int)r.origin.y;
    int w = (int)r.size.width, h = (int)r.size.height;
    int full = dirty.origin.x <= rect.origin.x && dirty.origin.y <= rect.origin.y &&
        dirty.origin.x+dirty.size.width >= rect.origin.x+rect.size.width &&
        dirty.origin.y+dirty.size.height >= rect.origin.y+rect.size.height;
    id cached = objc_getAssociatedObject(owner,&keys[dark]);
    const char *mode = "cache";
    if (cached) {
        LBSize size = ((LBSize (*)(id, SEL))objc_msgSend)(cached, sel_registerName("size"));
        if (size.width != w || size.height != h) cached = nil;
    }
    if (full || !cached) {
        if (!full || CGBitmapContextGetBitmapInfo(ctx) != 0x2002 ||
            CGBitmapContextGetBitsPerPixel(ctx) != 32) return 0;
        size_t stride = CGBitmapContextGetBytesPerRow(ctx);
        unsigned char *src = CGBitmapContextGetData(ctx);
        if (!src || stride < (size_t)(x+w)*4) return 0;
        void *rgb = CGColorSpaceCreateDeviceRGB();
        void *bmp = CGBitmapContextCreate(NULL,w,h,8,w*4,rgb,0x4001);
        CGColorSpaceRelease(rgb);
        if (!bmp) return 0;
        void *cg = NULL;
        if (CGBitmapContextGetBytesPerRow(bmp) == (size_t)w*4 &&
            LBFrost(src+y*stride+x*4,stride,CGBitmapContextGetData(bmp),w,h,dark))
            cg = CGBitmapContextCreateImage(bmp);
        CGContextRelease(bmp);
        if (!cg) return 0;
        cached = ((id (*)(id, SEL, void *, LBSize))objc_msgSend)(LBSend((id)objc_getClass("NSImage"),"alloc"),
                sel_registerName("initWithCGImage:size:"),cg,(LBSize){w,h});
        CGImageRelease(cg);
        objc_setAssociatedObject(owner,&keys[dark],cached,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!cached) return 0;
        ((void (*)(id, SEL))objc_msgSend)(cached,sel_registerName("release"));
        mode = "sample";
    }
    ((void (*)(id, SEL, LBRect, LBRect, long, double))lbImageDraw)(cached,
        sel_registerName("drawInRect:fromRect:operation:fraction:"),rect,(LBRect){0},2,1);
    if (getenv("LB_TRACE_GLASS"))
        fprintf(stderr,"LB_GLASS AppKit frost %s frame=%dx%d\n",mode,w,h);
    return 1;
}

static void LBPaintGroup(id bar, id owner, LBRect dirty, LBRect rect, int dark, int flipped) {
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    // Include the antialiased edge in partial invalidations.
    if (rect.origin.x > dirty.origin.x + dirty.size.width + 1 ||
        dirty.origin.x > rect.origin.x + rect.size.width + 1 ||
        rect.origin.y > dirty.origin.y + dirty.size.height + 1 ||
        dirty.origin.y > rect.origin.y + rect.size.height + 1) return;
    if (lbImageDraw && LBPaintFrost(owner,rect,dirty,dark)) return;
    if (getenv("LB_TRACE_GLASS")) fprintf(stderr, "LB_GLASS AppKit gradient frame=%.1fx%.1f\n",rect.size.width,rect.size.height);
    double radius = rect.size.height / 2;
    id path = ((id (*)(id, SEL, LBRect, double, double))objc_msgSend)((id)objc_getClass("NSBezierPath"),
            sel_registerName("bezierPathWithRoundedRect:xRadius:yRadius:"), rect, radius, radius);
    static char paintKeys[2];
    id gradient = objc_getAssociatedObject(bar, &paintKeys[dark]);
    if (!gradient) {
        gradient = ((id (*)(id, SEL, id, id))objc_msgSend)(LBSend((id)objc_getClass("NSGradient"), "alloc"),
                sel_registerName("initWithStartingColor:endingColor:"),
                LBGray(dark ? .36 : 1, .84), LBGray(dark ? .23 : .81, .78));
        objc_setAssociatedObject(bar, &paintKeys[dark], gradient, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL))objc_msgSend)(gradient, sel_registerName("release"));
    }
    ((void (*)(id, SEL, id, double))objc_msgSend)(gradient, sel_registerName("drawInBezierPath:angle:"),
            path, flipped ? 90 : 270);
    ((void (*)(id, SEL))objc_msgSend)(LBGray(1, dark ? .19 : .48), sel_registerName("setStroke"));
    ((void (*)(id, SEL, double))objc_msgSend)(path, sel_registerName("setLineWidth:"), .7);
    ((void (*)(id, SEL))objc_msgSend)(path, sel_registerName("stroke"));
}

static char lbToolbarInk, lbToolbarDark;
extern void CGContextClearRect(void *, LBRect);

// Resolve only small monochrome masks. Draw once at double resolution, then
// reuse the coverage for the lifetime of the image. Never mutate the source.
static id LBToolbarInk(id image) {
    LBSize size = ((LBSize (*)(id, SEL))objc_msgSend)(image, sel_registerName("size"));
    if (!(size.width > 0 && size.height > 0 && size.width <= 64 && size.height <= 64)) return nil;
    size_t w = (size_t)(size.width * 2 + .5), h = (size_t)(size.height * 2 + .5);
    if (!w || !h) return nil;
    void *space = CGColorSpaceCreateDeviceRGB();
    void *bitmap = CGBitmapContextCreate(NULL, w, h, 8, w*4, space, 0x4001); // RGBA, premultiplied last
    CGColorSpaceRelease(space);
    if (!bitmap) return nil;
    unsigned char *pixels = CGBitmapContextGetData(bitmap);
    if (!pixels) { CGContextRelease(bitmap); return nil; }
    CGContextClearRect(bitmap, (LBRect){{0,0},{w,h}});
    id graphics = (id)objc_getClass("NSGraphicsContext");
    id ctx = ((id (*)(id, SEL, void *, signed char))objc_msgSend)(graphics,
                    sel_registerName("graphicsContextWithGraphicsPort:flipped:"), bitmap, 0);
    id result = nil;
    if (ctx) {
        ((void (*)(id, SEL))objc_msgSend)(graphics, sel_registerName("saveGraphicsState"));
        ((void (*)(id, SEL, id))objc_msgSend)(graphics, sel_registerName("setCurrentContext:"), ctx);
        ((void (*)(id, SEL, LBRect, LBRect, long, double))lbImageDraw)(image,
            sel_registerName("drawInRect:fromRect:operation:fraction:"), (LBRect){{0,0},{w,h}}, (LBRect){0}, 2, 1);
        ((void (*)(id, SEL))objc_msgSend)(graphics, sel_registerName("restoreGraphicsState"));
        int ink = 0, transparent = 0;
        for (size_t i = 0; i < w*h; i++) {
            unsigned char *p = pixels + i*4;
            if (p[3] == 0) { transparent = 1; continue; }
            // Some monochrome symbols include secondary dark-gray strokes.
            // Compare premultiplied components to alpha. Complement luminance
            // without touching alpha, colored artwork or light backgrounds.
            if (p[0]!=p[1] || p[1]!=p[2] || 3u*p[0]>(unsigned)p[3]+2u) { ink = 0; break; }
            if (p[3] > 32) ink = 1;
            p[0] = p[1] = p[2] = p[3]-p[0];
        }
        if (ink && transparent) {
            void *cg = CGBitmapContextCreateImage(bitmap);
            if (cg) {
                result = ((id (*)(id, SEL, void *, LBSize))objc_msgSend)(LBSend((id)objc_getClass("NSImage"), "alloc"),
                            sel_registerName("initWithCGImage:size:"), cg, size);
                CGImageRelease(cg);
            }
        }
    }
    CGContextRelease(bitmap);
    return result;
}

static int LBIsButton(id view) {
    return ((signed char (*)(id, SEL, Class))objc_msgSend)(view, sel_registerName("isKindOfClass:"), objc_getClass("NSButton"));
}

static id LBControlInk(id image) {
    if (!image) return nil;
    id cached=objc_getAssociatedObject(image,&lbToolbarInk);
    if (cached) return cached==(id)&lbToolbarInk ? nil : cached;
    id ink = LBToolbarInk(image);
    if (getenv("LB_TRACE_TOOLBAR")) fprintf(stderr, "LB_INK mask=%d\n", ink != nil);
    if (ink) {
        objc_setAssociatedObject(image, &lbToolbarInk, ink, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL))objc_msgSend)(ink, sel_registerName("release"));
    } else objc_setAssociatedObject(image, &lbToolbarInk, (id)&lbToolbarInk, OBJC_ASSOCIATION_ASSIGN);
    return ink;
}

static void LBPrepareInk(id button, int dark) {
    int automatic = dark && lbImageDraw && !LBSend(button, "contentTintColor");
    if (!!objc_getAssociatedObject(button, &lbToolbarDark) != automatic)
        objc_setAssociatedObject(button, &lbToolbarDark, automatic ? (id)&lbToolbarDark : nil, OBJC_ASSOCIATION_ASSIGN);
    if (!automatic) return;
    id image = LBSend(button, "image");
    LBControlInk(image);
}

static void LBImageDraw(id image, SEL cmd, LBRect dest, LBRect source, long operation, double fraction) {
    // NSCompositeSourceOver only. Keep the original image for all other views.
    if (operation == 2 && dest.size.width <= 64 && dest.size.height <= 64) {
        id ink = objc_getAssociatedObject(image, &lbToolbarInk);
        if (ink && ink != (id)&lbToolbarInk) {
            id view = LBSend((id)objc_getClass("NSView"), "focusView");
            if (view && objc_getAssociatedObject(view, &lbToolbarDark)) image = ink;
        }
    }
    ((void (*)(id, SEL, LBRect, LBRect, long, double))lbImageDraw)(image, cmd, dest, source, operation, fraction);
}

// QuartzCore's quad renderer already supports clipped corner radii. Promote
// only a closed, full-bounds rounded rectangle with four equal circular arcs.
// Keep the original mask for callers and release the derived radius on removal.
typedef struct { int type; CGPoint *points; } LBPathElement;
extern void CGPathApply(CGPathRef, void *, void (*)(void *, const LBPathElement *));
#include "lb_round_mask.h"

static IMP lbOriginalMask;
static char lbDerivedRadius;
static void LBSetLayerMask(id self, SEL cmd, id mask) {
    ((void (*)(id,SEL,id))lbOriginalMask)(self,cmd,mask);
    id previous = objc_getAssociatedObject(self,&lbDerivedRadius);
    if (!mask && !previous) return;
    double current = ((double (*)(id,SEL))objc_msgSend)(self,sel_registerName("cornerRadius"));
    double saved = previous ? ((double (*)(id,SEL))objc_msgSend)(previous,sel_registerName("doubleValue")) : 0;
    if (previous && saved != current) objc_setAssociatedObject(self,&lbDerivedRadius,nil,OBJC_ASSOCIATION_ASSIGN);
    if (current != 0 && current != saved) return;
    double radius = 0;
    if (mask && class_getInstanceMethod(object_getClass(mask),sel_registerName("path")) &&
        ((signed char (*)(id,SEL))objc_msgSend)(self,sel_registerName("masksToBounds"))) {
        LBRect box = LBFrame(mask), bounds;
        ((void (*)(LBRect *,id,SEL))objc_msgSend_stret)(&bounds,self,sel_registerName("bounds"));
        CGPathRef path = (CGPathRef)LBSend(mask,"path");
        if (path && box.origin.x == bounds.origin.x && box.origin.y == bounds.origin.y &&
            box.size.width == bounds.size.width && box.size.height == bounds.size.height) {
            LBRoundMask shape = {.w=box.size.width, .h=box.size.height};
            CGPathApply(path, &shape, LBMaskSegment);
            radius = LBMaskRadius(&shape);
        }
    }
    if (current == radius) return;
    id derived = radius > 0 ? ((id (*)(id,SEL,double))objc_msgSend)((id)objc_getClass("NSNumber"),
                                  sel_registerName("numberWithDouble:"),radius) : nil;
    objc_setAssociatedObject(self,&lbDerivedRadius,derived,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id,SEL,double))objc_msgSend)(self,sel_registerName("setCornerRadius:"),radius);
    if (getenv("LB_TRACE_GLASS")) fprintf(stderr, "LB_ROUND_MASK radius=%.2f\n",radius);
}
static void LBInstallMask(void) {
    Class layer = objc_getClass("CALayer");
    if (!layer || lbOriginalMask) return;
    Method m = class_getInstanceMethod(layer,sel_registerName("setMask:"));
    if (!m) return;
    lbOriginalMask = method_getImplementation(m);
    class_replaceMethod(layer,method_getName(m),(IMP)LBSetLayerMask,method_getTypeEncoding(m));
}

static void LBToolbarDraw(id view, SEL cmd, LBRect dirty) {
    id children = LBSend(view, "subviews");
    long count = LBInteger(children, "count");
    Class item = objc_getClass("NSToolbarItemView");
    id appearance = LBSend(LBSend(view, "effectiveAppearance"), "name");
    int dark = !!((signed char (*)(id, SEL, id))objc_msgSend)(appearance, sel_registerName("containsString:"), LBColorString("Dark"));
    int flipped = ((signed char (*)(id, SEL))objc_msgSend)(view, sel_registerName("isFlipped"));
    id graphics = (id)objc_getClass("NSGraphicsContext");
    ((void (*)(id, SEL))objc_msgSend)(graphics, sel_registerName("saveGraphicsState"));
    id owner = nil;
    LBRect group = {0};
    for (long i = 0; i < count; ++i) {
        id child = LBAt(children, i);
        if (object_getClass(child) != item || ((signed char (*)(id, SEL))objc_msgSend)(child, sel_registerName("isHidden"))) continue;
        id sub = LBSend(child, "subviews");
        if (LBInteger(sub, "count") != 1) continue;
        id content = LBAt(sub, 0);
        LBRect r = LBFrame(child);
        id button = content;
        if (!LBIsButton(content)) {
            id children = LBSend(content, "subviews");
            if (LBInteger(children, "count") != 1) continue;
            button = LBAt(children, 0);
            if (!LBIsButton(button)) continue;
        }
        if (getenv("LB_TRACE_TOOLBAR")) {
            id image = LBSend(button, "image");
            LBSize icon = image ? ((LBSize (*)(id, SEL))objc_msgSend)(image, sel_registerName("size")) : (LBSize){0};
            fprintf(stderr, "LB_BUTTON x=%.0f img=%s %.1fx%.1f template=%d tint=%s state=%ld enabled=%d alt=%s\n",
                    r.origin.x, LBDescribe(LBSend(image, "name")), icon.width,icon.height,
                    (int)((signed char (*)(id,SEL))objc_msgSend)(image,sel_registerName("isTemplate")),
                    LBDescribe(LBSend(button,"contentTintColor")),LBInteger(button,"state"),
                    (int)((signed char (*)(id,SEL))objc_msgSend)(button,sel_registerName("isEnabled")),
                    LBDescribe(LBSend(LBSend(button,"alternateImage"),"name")));
        }
        LBPrepareInk(button, dark);
        if (group.size.width && group.origin.x + group.size.width == r.origin.x &&
            group.origin.y == r.origin.y && group.size.height == r.size.height)
            group.size.width += r.size.width;
        else {
            LBPaintGroup(view, owner, dirty, group, dark, flipped);
            owner = child;
            group = r;
        }
    }
    LBPaintGroup(view, owner, dirty, group, dark, flipped);
    ((void (*)(id, SEL))objc_msgSend)(graphics, sel_registerName("restoreGraphicsState"));
    ((void (*)(id, SEL, LBRect))lbToolbarDraw)(view, cmd, dirty);
}

static void LBInstallToolbarPaint(void) {
    Class bar = objc_getClass("NSToolbarView"), image = objc_getClass("NSImage");
    if (bar && !lbToolbarDraw) {
        Method m = class_getInstanceMethod(bar, sel_registerName("drawRect:"));
        if (m) {
            lbToolbarDraw = method_getImplementation(m);
            class_replaceMethod(bar, method_getName(m), (IMP)LBToolbarDraw, method_getTypeEncoding(m));
        }
    }
    if (image && !lbImageDraw) {
        Method m = class_getInstanceMethod(image, sel_registerName("drawInRect:fromRect:operation:fraction:"));
        if (m) {
            lbImageDraw = method_getImplementation(m);
            class_replaceMethod(image, method_getName(m), (IMP)LBImageDraw, method_getTypeEncoding(m));
        }
    }
}

// NSCell keeps the modifiers of the initiating left click, even when the
// application dispatches its action after tracking has consumed mouse-up.
static IMP lbTrackMouse;
static char lbMouseFlags;
static long LBMouseDownFlags(id self, SEL cmd) {
    return LBInteger(objc_getAssociatedObject(self,&lbMouseFlags),"longValue");
}
static signed char LBTrackMouse(id self, SEL cmd, id event, LBRect rect, id view, signed char untilUp) {
    if (event && LBInteger(event,"type") == 1) {
        long flags = LBInteger(event,"modifierFlags");
        id value = flags ? ((id(*)(id,SEL,long))objc_msgSend)((id)objc_getClass("NSNumber"),
                                  sel_registerName("numberWithLong:"),flags) : nil;
        objc_setAssociatedObject(self,&lbMouseFlags,value,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Cocotron's default loop overwrites lastPoint before calling the
    // cell. Keep a separate previous point, including on button release.
    // The existing slider cells expect window coordinates for both points.
    if (!event || !view || LBInteger(event,"type")!=1)
        return ((signed char(*)(id,SEL,id,LBRect,id,signed char))lbTrackMouse)(self,cmd,event,rect,view,untilUp);
    typedef signed char Bool;
    typedef CGPoint (*Location)(id,SEL);
    SEL location=sel_registerName("locationInWindow");
    CGPoint previous=((Location)objc_msgSend)(event,location);
    if (!((Bool(*)(id,SEL,CGPoint,id))objc_msgSend)(self,sel_registerName("startTrackingAt:inView:"),previous,view))
        return 0;
    for (;;) {
        CGPoint current=((Location)objc_msgSend)(event,location);
        Bool up=LBInteger(event,"type")==2;
        Bool inside=1;
        if (!untilUp) {
            CGPoint p=((CGPoint(*)(id,SEL,CGPoint,id))objc_msgSend)(view,
                sel_registerName("convertPoint:fromView:"),current,nil);
            double x=p.x-rect.origin.x,y=p.y-rect.origin.y;
            inside=x>=0 && x<rect.size.width && ((Bool)LBInteger(view,"isFlipped") ?
                (y>=0 && y<rect.size.height) : (y>0 && y<=rect.size.height));
        }
        if (up || !inside) {
            ((void(*)(id,SEL,CGPoint,CGPoint,id,Bool))objc_msgSend)(self,
                sel_registerName("stopTracking:at:inView:mouseIsUp:"),previous,current,view,up && inside);
            return up && inside;
        }
        if (!((Bool(*)(id,SEL,CGPoint,CGPoint,id))objc_msgSend)(self,
                sel_registerName("continueTracking:at:inView:"),previous,current,view)) return 0;
        previous=current;
        if ((Bool)LBInteger(self,"isContinuous"))
            ((Bool(*)(id,SEL,SEL,id))objc_msgSend)(view,sel_registerName("sendAction:to:"),
                ((SEL(*)(id,SEL))objc_msgSend)(view,sel_registerName("action")),LBSend(view,"target"));
        id window=LBSend(view,"window");
        ((void(*)(id,SEL))objc_msgSend)(window,sel_registerName("flushWindow"));
        // NSLeftMouseUpMask | NSLeftMouseDraggedMask.
        event=((id(*)(id,SEL,unsigned long))objc_msgSend)(window,sel_registerName("nextEventMatchingMask:"),(1ul<<2)|(1ul<<6));
        if (!event) return 0;
    }
}

// Cocotron asks only the delegate. The AppKit overlay exposes diffable
// providers on the data source, which can coexist with a separate delegate.
static IMP lbMakesViews, lbMakeCell, lbMakeRow, lbGroupRow;
static int LBImplements(id obj, const char *name) {
    return obj && class_getInstanceMethod(object_getClass(obj),sel_registerName(name)) != NULL;
}
static id LBTableProvider(id table) {
    id data = LBSend(table,"dataSource");
    if (!LBImplements(data,"tableView:viewForTableColumn:row:") ||
        LBImplements(data,"tableView:objectValueForTableColumn:row:")) return nil;
    return data;
}
static signed char LBMakesViews(id table, SEL cmd) {
    return ((signed char(*)(id,SEL))lbMakesViews)(table,cmd) || LBTableProvider(table) != nil;
}
static id LBMakeCell(id table, SEL cmd, id column, long row) {
    id source = LBTableProvider(table);
    if (!source) return ((id(*)(id,SEL,id,long))lbMakeCell)(table,cmd,column,row);
    return ((id(*)(id,SEL,id,id,long))objc_msgSend)(source,sel_registerName("tableView:viewForTableColumn:row:"),table,column,row);
}
static id LBMakeRow(id table, SEL cmd, long row) {
    id source = LBTableProvider(table);
    if (LBImplements(source,"tableView:rowViewForRow:")) {
        id provided = ((id(*)(id,SEL,id,long))objc_msgSend)(source,sel_registerName("tableView:rowViewForRow:"),table,row);
        if (provided || source == LBSend(table,"delegate")) return provided;
    }
    return ((id(*)(id,SEL,long))lbMakeRow)(table,cmd,row);
}
static signed char LBGroupRow(id table, SEL cmd, long row) {
    id source = LBTableProvider(table);
    if (LBImplements(source,"tableView:isGroupRow:"))
        return ((signed char(*)(id,SEL,id,long))objc_msgSend)(source,sel_registerName("tableView:isGroupRow:"),table,row);
    return ((signed char(*)(id,SEL,long))lbGroupRow)(table,cmd,row);
}

// The original row geometry walks from row zero for every lookup. Keep its
// column metrics, hidden-column behavior and variable-height path. Uniform
// integral pitches can use direct indexing without accumulation error.
typedef struct { unsigned long start,length; } LBRowRange;
typedef LBRect (*LBRowRectFn)(id,SEL,long);
typedef LBRect (*LBCellRectFn)(id,SEL,long,long);
static IMP lbRowRect, lbSpacedCell, lbRowsInRect, lbRowAtPoint;
static double LBFixedPitch(id table) {
    if (LBImplements(LBSend(table,"delegate"),"tableView:heightOfRow:")) return 0;
    LBSize spacing = ((LBSize(*)(id,SEL))objc_msgSend)(table,sel_registerName("intercellSpacing"));
    double pitch = ((double(*)(id,SEL))objc_msgSend)(table,sel_registerName("_effectiveRowHeight")) + spacing.height;
    return pitch >= 1 && pitch <= 0x7fffffff && pitch == (long)pitch ? pitch : 0;
}
static LBRect LBRowRect(id table, SEL cmd, long row) {
    double pitch;
    if (row <= 0 || !(pitch = LBFixedPitch(table)) || row >= LBInteger(table,"numberOfRows"))
        return ((LBRowRectFn)lbRowRect)(table,cmd,row);
    LBRect box = ((LBRowRectFn)lbRowRect)(table,cmd,0);
    box.origin.y = pitch*row;
    return box;
}
static LBRect LBSpacedCell(id table, SEL cmd, long column, long row) {
    double pitch;
    if (row <= 0 || !(pitch = LBFixedPitch(table)) || row >= LBInteger(table,"numberOfRows"))
        return ((LBCellRectFn)lbSpacedCell)(table,cmd,column,row);
    LBRect box = ((LBCellRectFn)lbSpacedCell)(table,cmd,column,0);
    if (box.size.height > 0) box.origin.y = pitch*row;
    return box;
}
static double LBTableWidth(id table) {
    return ((double(*)(id,SEL))objc_msgSend)(table,sel_registerName("_widthOfRows"));
}
static long LBRowAtPoint(id table, SEL cmd, CGPoint point) {
    double pitch = LBFixedPitch(table);
    if (!pitch) return ((long(*)(id,SEL,CGPoint))lbRowAtPoint)(table,cmd,point);
    if (!(point.x >= 0 && point.x < LBTableWidth(table) && point.y >= 0 &&
          point.y < pitch*LBInteger(table,"numberOfRows"))) return -1;
    return (long)(point.y/pitch);
}
static LBRowRange LBRowsInRect(id table, SEL cmd, LBRect rect) {
    double pitch = LBFixedPitch(table);
    if (!pitch) return ((LBRowRange(*)(id,SEL,LBRect))lbRowsInRect)(table,cmd,rect);
    long count = LBInteger(table,"numberOfRows");
    double bottom = rect.origin.y+rect.size.height, top = rect.origin.y > 0 ? rect.origin.y : 0;
    if (!(count>0 && rect.size.width>0 && rect.size.height>0 && bottom>0 && top<count*pitch &&
          rect.origin.x+rect.size.width>0 && rect.origin.x<LBTableWidth(table))) return (LBRowRange){0};
    // Cocotron counts the last row only after one point of overlap.
    long first=(long)(top/pitch);
    long last = bottom-1 >= count*pitch ? count-1 : bottom>1 ? (long)((bottom-1)/pitch) : 0;
    return (LBRowRange){first,last>=first ? last-first+1 : 0};
}

// A layer-backed clip moves the document's retained layer tree when its
// bounds change. The software copy path in NSClipView cannot run on layers.
// Forward only newly exposed strips for ordinary, axis-aligned scrolls.
static IMP lbClipScroll, lbClipInvalidate;
static char lbScrollingFrom;
static LBRect LBReadRect(id obj, const char *name) {
    LBRect rect;
    ((void(*)(LBRect*,id,SEL))objc_msgSend_stret)(&rect,obj,sel_registerName(name));
    return rect;
}
static void LBScroll(id clip, SEL cmd, CGPoint point) {
    id previous = objc_getAssociatedObject(clip,&lbScrollingFrom);
    if (getenv("LB_TRACE_SCROLL_VERBOSE")) {
        LBRect b=LBReadRect(clip,"bounds");
        fprintf(stderr,"LB_CLIP begin %s %.1fx%.1f delta %.2f %.2f copies=%d bg=%d dirty=%d layers=%d/%d\n",
            object_getClassName(clip),b.size.width,b.size.height,point.x-b.origin.x,point.y-b.origin.y,
            (signed char)LBInteger(clip,"copiesOnScroll"),(signed char)LBInteger(clip,"drawsBackground"),
            (signed char)LBInteger(clip,"needsDisplay"),LBSend(clip,"layer")!=nil,LBSend(LBSend(clip,"documentView"),"layer")!=nil);
    }
    if (!previous && object_getClass(clip)==objc_getClass("NSClipView") &&
        LBSend(clip,"layer") && LBSend(LBSend(clip,"documentView"),"layer") &&
        ((signed char)LBInteger(clip,"copiesOnScroll") || !(signed char)LBInteger(clip,"drawsBackground"))) {
        LBRect from = LBReadRect(clip,"bounds");
        id value = ((id(*)(id,SEL,LBRect))objc_msgSend)((id)objc_getClass("NSValue"),sel_registerName("valueWithRect:"),from);
        objc_setAssociatedObject(clip,&lbScrollingFrom,value,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ((void(*)(id,SEL,CGPoint))lbClipScroll)(clip,cmd,point);
    if (!previous) objc_setAssociatedObject(clip,&lbScrollingFrom,nil,OBJC_ASSOCIATION_ASSIGN);
}
// A control which has just entered the viewport may draw its focus ring
// or state outside the dirty strip. Include the visible portion of the
// boundary child, but do not walk large or virtualized documents.
static LBRect LBClipBoundary(id clip, LBRect strip) {
    id doc=LBSend(clip,"documentView");
    if (object_getClass(doc)!=objc_getClass("NSView")) return strip;
    id children=LBSend(doc,"subviews");
    long count=LBInteger(children,"count");
    if (count<2 || count>128) return strip;
    LBRect box=LBFrame(doc), bounds=LBReadRect(doc,"bounds");
    if (box.size.width!=bounds.size.width || box.size.height!=bounds.size.height) return strip;
    double lo=strip.origin.y, hi=lo+strip.size.height;
    for (long i=0; i<count; ++i) {
        id child=LBAt(children,i);
        LBRect r=LBFrame(child);
        double y=r.origin.y+box.origin.y-bounds.origin.y, end=y+r.size.height;
        if (y>=strip.origin.y+strip.size.height || end<=strip.origin.y ||
            (signed char)LBInteger(child,"isHidden")) continue;
        if (y<lo) lo=y;
        if (end>hi) hi=end;
    }
    strip.origin.y=lo;
    strip.size.height=hi-lo;
    return strip;
}
static void LBClipInvalidate(id clip, SEL cmd, signed char dirty) {
    id from = objc_getAssociatedObject(clip,&lbScrollingFrom);
    if (from && dirty) {
        LBRect old=LBReadRect(from,"rectValue"), now=LBReadRect(clip,"bounds");
        objc_setAssociatedObject(clip,&lbScrollingFrom,nil,OBJC_ASSOCIATION_ASSIGN);
        double dx=now.origin.x-old.origin.x, dy=now.origin.y-old.origin.y;
        if (now.size.width==old.size.width && now.size.height==old.size.height &&
            ((dx==0) != (dy==0)) && fabs(dx)<now.size.width && fabs(dy)<now.size.height &&
            (!(signed char)LBInteger(clip,"needsDisplay") || (signed char)LBInteger(clip,"_hasOnlyPartialInvalidRects"))) {
            LBRect strip=now;
            if (dx) {
                strip.size.width=fabs(dx);
                if (dx>0) strip.origin.x=old.origin.x+old.size.width;
            } else {
                strip.size.height=fabs(dy);
                if (dy>0) strip.origin.y=old.origin.y+old.size.height;
                strip=LBClipBoundary(clip,strip);
            }
            ((void(*)(id,SEL,LBRect))objc_msgSend)(clip,sel_registerName("_clipInvalidRectsToRect:"),now);
            ((void(*)(id,SEL,LBRect))objc_msgSend)(clip,sel_registerName("setNeedsDisplayInRect:"),strip);
            if (getenv("LB_TRACE_SCROLL"))
                fprintf(stderr,"LB_CLIP strip %.2fx%.2f of %.2fx%.2f\n",strip.size.width,strip.size.height,now.size.width,now.size.height);
            return;
        }
    }
    ((void(*)(id,SEL,signed char))lbClipInvalidate)(clip,cmd,dirty);
}

static void LBHook(Class cls, const char *name, IMP replacement, IMP *previous) {
    if (!cls || *previous) return;
    Method method = class_getInstanceMethod(cls,sel_registerName(name));
    if (!method) return;
    *previous = method_getImplementation(method);
    class_replaceMethod(cls,method_getName(method),replacement,method_getTypeEncoding(method));
}
// Cocotron lays out CATextLayer baselines in a bottom-up coordinate system.
// CALayer.display has already flipped the context when an odd number of
// ancestors (including this layer) are flipped. Keep other layers untouched.
extern void CGContextSaveGState(void *);
extern void CGContextRestoreGState(void *);
extern void CGContextTranslateCTM(void *,CGFloat,CGFloat);
extern void CGContextScaleCTM(void *,CGFloat,CGFloat);
static IMP lbTextDraw;
static double LBMetric(id obj,const char *name) {
    return ((double(*)(id,SEL))objc_msgSend)(obj,sel_registerName(name));
}

// NSBrowser uses titleFrameOfColumn: for the title and scroll view alike.
// Keep its spacing and vertical metrics. Only explicit width changes override
// the existing equal-width tiling, and automatic mode always uses the latter.
static char lbBrowserWidths;
static IMP lbBrowserTitleFrame;

static id LBBrowserKey(long column) {
    return ((id(*)(id,SEL,long))objc_msgSend)((id)objc_getClass("NSNumber"),
        sel_registerName("numberWithInteger:"),column);
}
static double LBColumnValue(id widths, id key, double fallback, double minimum) {
    id value = ((id(*)(id,SEL,id))objc_msgSend)(widths,sel_registerName("objectForKey:"),key);
    return value ? fmax(minimum,LBMetric(value,"doubleValue")) : fallback;
}
static LBRect LBBrowserTitleFrame(id browser, SEL cmd, long column) {
    LBRect rect = ((LBRect(*)(id,SEL,long))lbBrowserTitleFrame)(browser,cmd,column);
    id widths = objc_getAssociatedObject(browser,&lbBrowserWidths);
    if (!widths || LBInteger(browser,"columnResizingType") == 1) return rect;

    double minimum = LBMetric(browser,"minColumnWidth");
    double base = LBColumnValue(widths,LBBrowserKey(-1),rect.size.width,minimum);
    long first = LBInteger(browser,"firstVisibleColumn");
    rect.origin.x += ((double)column - first) * (base - rect.size.width);
    id keys = ((id(*)(id,SEL))objc_msgSend)(widths,sel_registerName("allKeys"));
    long count = LBInteger(keys,"count");
    for (long i=0; i<count; i++) {
        id key = LBAt(keys,i);
        long idx = LBInteger(key,"integerValue");
        if (idx < 0) continue;
        if (idx >= first && idx < column)
            rect.origin.x += LBColumnValue(widths,key,base,minimum) - base;
        else if (idx >= column && idx < first)
            rect.origin.x -= LBColumnValue(widths,key,base,minimum) - base;
    }
    rect.size.width = LBColumnValue(widths,LBBrowserKey(column),base,minimum);
    return rect;
}
// The component cell supplies a font but omits its foreground color.
// Respect explicit client attributes. Otherwise let NSColor resolve the
// active appearance and enabled state when the text is drawn.
static IMP lbPathAttributes, lbBrowserBranch;
static id *lbForegroundKey;
static id LBPathAttributes(id cell, SEL cmd) {
    id attrs = ((id(*)(id,SEL))lbPathAttributes)(cell,cmd);
    if (!attrs || !lbForegroundKey || !*lbForegroundKey ||
        ((id(*)(id,SEL,id))objc_msgSend)(attrs,sel_registerName("objectForKey:"),*lbForegroundKey))
        return attrs;
    id color = LBSend((id)objc_getClass("NSColor"),(signed char)LBInteger(cell,"isEnabled")
        ? "controlTextColor" : "disabledControlTextColor");
    if (!color) return attrs;
    id resolved = LBSend(LBSend(attrs,"mutableCopy"),"autorelease");
    ((void(*)(id,SEL,id,id))objc_msgSend)(resolved,sel_registerName("setObject:forKey:"),color,*lbForegroundKey);
    return resolved;
}

static id LBBrowserBranch(id cell, SEL cmd) {
    id image = ((id(*)(id,SEL))lbBrowserBranch)(cell,cmd);
    if (!image || (signed char)LBInteger(cell,"isHighlighted") || LBInteger(cell,"state"))
        return image;
    // NSMatrix can draw a cell without assigning its controlView. AppKit
    // scopes currentDrawingAppearance to the drawing pass in that case.
    id appearance = LBSend(LBSend(cell,"controlView"),"effectiveAppearance");
    if (!appearance) appearance = LBSend((id)objc_getClass("NSAppearance"),"currentDrawingAppearance");
    id name = LBSend(appearance,"name");
    if (name && ((signed char(*)(id,SEL,id))objc_msgSend)(name,
            sel_registerName("containsString:"),LBColorString("Dark"))) {
        id browser = (id)objc_getClass("NSBrowserCell");
        if (image == LBSend(browser,"branchImage")) {
            id light = LBSend(browser,"highlightedBranchImage");
            if (light) return light;
        }
    }
    return image;
}

// The base implementation uses the requested count for navigation but a
// smaller count when creating scroll views. Keep its working count in sync
// with what fits, without changing the caller's configured upper bound.
static IMP lbBrowserTile, lbBrowserMax, lbBrowserSetMax, lbBrowserSelect;
static char lbBrowserLimit;
static long LBBrowserMax(id browser, SEL cmd) {
    id limit = objc_getAssociatedObject(browser,&lbBrowserLimit);
    return limit ? LBInteger(limit,"integerValue") : ((long(*)(id,SEL))lbBrowserMax)(browser,cmd);
}
static void LBBrowserSetMax(id browser, SEL cmd, long count) {
    objc_setAssociatedObject(browser,&lbBrowserLimit,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void(*)(id,SEL,long))lbBrowserSetMax)(browser,cmd,count);
}
static void LBBrowserTile(id browser, SEL cmd) {
    id widths = objc_getAssociatedObject(browser,&lbBrowserWidths);
    if (!widths) {
        ((void(*)(id,SEL))lbBrowserTile)(browser,cmd);
        return;
    }
    SEL maxSel = sel_registerName("maxVisibleColumns");
    long limit = LBBrowserMax(browser,maxSel);
    long current = ((long(*)(id,SEL))lbBrowserMax)(browser,maxSel);
    long fit = limit;
    double available = LBFrame(browser).size.width;
    if (limit > 1 && available > 0 && LBInteger(browser,"columnResizingType") != 1) {
        long first = LBInteger(browser,"firstVisibleColumn");
        double minimum = fmax(LBMetric(browser,"minColumnWidth"),LBMetric(browser,"defaultColumnWidth"));
        double gap = LBInteger(browser,"separatesColumns") ? LBMetric(browser,"seperatorWidth") : 0;
        double base = LBColumnValue(widths,LBBrowserKey(-1),minimum,minimum);
        double used = 0;
        for (long i=0; i<limit; i++) {
            double w = LBColumnValue(widths,LBBrowserKey(first+i),base,minimum);
            used += w + (i ? gap : 0);
            if (i && used > available) { fit = i; break; }
        }
    }
    if (fit != current) {
        objc_setAssociatedObject(browser,&lbBrowserLimit,LBBrowserKey(limit),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // The original setter invokes tile once with the new working count.
        ((void(*)(id,SEL,long))lbBrowserSetMax)(browser,sel_registerName("setMaxVisibleColumns:"),fit);
        return;
    }
    ((void(*)(id,SEL))lbBrowserTile)(browser,cmd);
}
static void LBBrowserSelect(id browser, SEL cmd, long column) {
    ((void(*)(id,SEL,long))lbBrowserSelect)(browser,cmd,column);
    if (!objc_getAssociatedObject(browser,&lbBrowserWidths)) return;
    long child = column+1;
    if (LBInteger(browser,"lastColumn") >= child && LBInteger(browser,"lastVisibleColumn") < child)
        ((void(*)(id,SEL,long))objc_msgSend)(browser,sel_registerName("scrollColumnToVisible:"),child);
}
// Cocotron populates an entire matrix in reloadColumn: (including the
// delegate's willDisplayCell:). Never send that callback a second time.
static id LBBrowserLoadedCell(id browser, SEL cmd, long row, long column) {
    if (row < 0 || column < 0) return nil;
    SEL matrixSel = sel_registerName("matrixInColumn:");
    id matrix = ((id(*)(id,SEL,long))objc_msgSend)(browser,matrixSel,column);
    if (!matrix) {
        if (column > 0) {
            if (column - 1 != LBInteger(browser,"lastColumn")) return nil;
            id parent = ((id(*)(id,SEL,long))objc_msgSend)(browser,
                sel_registerName("selectedCellInColumn:"),column-1);
            if (!parent || LBInteger(parent,"isLeaf")) return nil;
        }
        ((void(*)(id,SEL,long))objc_msgSend)(browser,sel_registerName("reloadColumn:"),column);
        matrix = ((id(*)(id,SEL,long))objc_msgSend)(browser,matrixSel,column);
    }
    if (!matrix || row >= LBInteger(matrix,"numberOfRows")) return nil;
    id cell = ((id(*)(id,SEL,long,long))objc_msgSend)(matrix,sel_registerName("cellAtRow:column:"),row,0);
    if (cell && class_getInstanceMethod(object_getClass(cell),sel_registerName("setLoaded:")))
        ((void(*)(id,SEL,signed char))objc_msgSend)(cell,sel_registerName("setLoaded:"),1);
    return cell;
}
static void LBBrowserSetWidth(id browser, SEL cmd, double width, long column) {
    if (column < -1 || !isfinite(width) || LBInteger(browser,"columnResizingType")==1) return;
    width = fmax(width,LBMetric(browser,"minColumnWidth"));
    id widths = objc_getAssociatedObject(browser,&lbBrowserWidths);
    if (!widths) {
        widths = ((id(*)(id,SEL))objc_msgSend)((id)objc_getClass("NSMutableDictionary"),
            sel_registerName("dictionary"));
        objc_setAssociatedObject(browser,&lbBrowserWidths,widths,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id key = LBBrowserKey(column);
    if (LBColumnValue(widths,key,-1,0) == width) return;
    id value = ((id(*)(id,SEL,double))objc_msgSend)((id)objc_getClass("NSNumber"),
        sel_registerName("numberWithDouble:"),width);
    ((void(*)(id,SEL,id,id))objc_msgSend)(widths,sel_registerName("setObject:forKey:"),value,key);
    if (getenv("LB_TRACE_BROWSER"))
        fprintf(stderr,"LB_BROWSER width[%ld]=%.3f\n",column,width);
    if (column == -1)
        ((void(*)(id,SEL,double))objc_msgSend)(browser,sel_registerName("setDefaultColumnWidth:"),width);
    else
        ((void(*)(id,SEL))objc_msgSend)(browser,sel_registerName("tile"));
    ((void(*)(id,SEL,signed char))objc_msgSend)(browser,sel_registerName("setNeedsDisplay:"),1);
}


// The legacy CATextLayer rounds a full ascender + descender + leading
// upwards for each line. If that clips a wrapped label, use the actual cap
// and descender metrics for the compact lines. Preserve size, alignment,
// the caller's CTM and the original word breaks. For overflow, pass the
// remaining text to the original single-line CoreText truncation path.
extern LBRect CGContextConvertRectToUserSpace(void *,LBRect);
extern LBRect CGContextGetClipBoundingBox(void *);
static int LBCompactLayer(id layer,void *ctx) {
    if (!(signed char)LBInteger(layer,"isWrapped")) return 0;
    id text=LBSend(layer,"string"),font=LBSend(layer,"font");
    if (!text || !font || !((signed char(*)(id,SEL,Class))objc_msgSend)(text,
        sel_registerName("isKindOfClass:"),objc_getClass("NSString")) ||
        !class_getInstanceMethod(object_getClass(font),sel_registerName("_coreTextFont")) ||
        !class_getInstanceMethod(object_getClass(layer),sel_registerName("_linesForText:font:width:"))) return 0;
    LBRect b=LBReadRect(layer,"bounds");
    double em=LBMetric(layer,"fontSize");
    if (!(em>0 && b.size.height>=2*em && b.size.width>0 && LBMetric(font,"pointSize")==em)) return 0;
    id ct=LBSend(font,"_coreTextFont");
    if (!ct) return 0;
    id lines=((id(*)(id,SEL,id,id,double))objc_msgSend)(layer,sel_registerName("_linesForText:font:width:"),text,ct,b.size.width);
    long n=LBInteger(lines,"count");
    if (n<2) return 0;
    long total=n;
    id mode=LBSend(layer,"truncationMode");
    if (n*em>b.size.height) {
        if (!((signed char(*)(id,SEL,id))objc_msgSend)(mode,sel_registerName("isEqual:"),LBColorString("middle")) &&
            !((signed char(*)(id,SEL,id))objc_msgSend)(mode,sel_registerName("isEqual:"),LBColorString("start")) &&
            !((signed char(*)(id,SEL,id))objc_msgSend)(mode,sel_registerName("isEqual:"),LBColorString("end"))) return 0;
        n=(long)__builtin_floor(b.size.height/em);
    }
    double asc=LBMetric(font,"ascender"),desc=__builtin_fabs(LBMetric(font,"descender"));
    double full=__builtin_ceil(asc+desc+LBMetric(font,"leading"));
    if (full*total<=b.size.height) return 0;
    double cap=LBMetric(font,"capHeight"), pitch=cap+desc;
    if (pitch<em) pitch=em;
    double density=LBMetric(layer,"contentsScale");
    if (density>0) pitch=__builtin_ceil(pitch*density)/density;
    if (!(cap>0 && pitch<full && pitch*n<=b.size.height)) return 0;
    // A full-width, symmetrically inset text box on the layer's own
    // bitmap is a smaller layout area. Exclude ordinary damage clips.
    // Re-resolve the font at the available point size, never scale pixels.
    if (density>0 && ((signed char(*)(id,SEL,Class))objc_msgSend)((id)ctx,
            sel_registerName("isKindOfClass:"),objc_getClass("O2BitmapContext"))) {
        double w=CGBitmapContextGetWidth(ctx), h=CGBitmapContextGetHeight(ctx);
        LBRect surface=CGContextConvertRectToUserSpace(ctx,(LBRect){{0,0},{w,h}});
        LBRect clip=CGContextGetClipBoundingBox(ctx);
        double lower=clip.origin.y-surface.origin.y;
        double upper=surface.origin.y+surface.size.height-clip.origin.y-clip.size.height;
        if (lower>0 && upper>0 && __builtin_fabs(lower-upper)*density<=1 &&
            __builtin_fabs(clip.size.width-b.size.width)*density<=1 &&
            clip.size.height<n*pitch && clip.size.height>=n*cap) {
            // Keep at least one device pixel between adjacent ink boxes.
            double available=__builtin_floor(clip.size.height*density);
            double step=(available-(n-1))/(n*density);
            id smaller=((id(*)(id,SEL,id,double))objc_msgSend)((id)objc_getClass("NSFont"),
                sel_registerName("fontWithName:size:"),LBSend(font,"fontName"),step);
            if (!smaller) return 0;
            font=smaller;
            cap=LBMetric(font,"capHeight");
            // Share the remaining whole device pixels between baselines.
            pitch=__builtin_ceil((available-step*density)/(n-1))/density;
            b.origin.y=clip.origin.y;
            b.size.height=clip.size.height;
        }
    }
    id align=LBSend(layer,"alignmentMode");
    int center=((signed char(*)(id,SEL,id))objc_msgSend)(align,sel_registerName("isEqual:"),LBColorString("center"));
    int right=((signed char(*)(id,SEL,id))objc_msgSend)(align,sel_registerName("isEqual:"),LBColorString("right"));
    if (!center && !right && !((signed char(*)(id,SEL,id))objc_msgSend)(align,sel_registerName("isEqual:"),LBColorString("left"))) return 0;
    id cg=LBSend(layer,"foregroundColor");
    if (!cg) return 0;
    id color=((id(*)(id,SEL,id))objc_msgSend)((id)objc_getClass("NSColor"),sel_registerName("colorWithCGColor:"),cg);
    if (!color) return 0;
    id attrs=LBSend((id)objc_getClass("NSMutableDictionary"),"dictionary");
    SEL set=sel_registerName("setObject:forKey:");
    ((void(*)(id,SEL,id,id))objc_msgSend)(attrs,set,font,LBColorString("NSFont"));
    ((void(*)(id,SEL,id,id))objc_msgSend)(attrs,set,color,LBColorString("NSColor"));
    id last=nil;
    if (total>n) {
        // Never change the live layer while it is being displayed. A separate
        // text layout keeps the original CTLine truncation and glyph metrics.
        id tail=((id(*)(id,SEL,LBRowRange))objc_msgSend)(lines,sel_registerName("subarrayWithRange:"),
            (LBRowRange){n-1,total-n+1});
        id rest=((id(*)(id,SEL,id))objc_msgSend)(tail,sel_registerName("componentsJoinedByString:"),LBColorString(" "));
        last=LBSend((id)objc_getClass("CATextLayer"),"layer");
        if (!last || !rest) return 0;
        ((void(*)(id,SEL,id))objc_msgSend)(last,sel_registerName("setString:"),rest);
        ((void(*)(id,SEL,id))objc_msgSend)(last,sel_registerName("setFont:"),font);
        ((void(*)(id,SEL,double))objc_msgSend)(last,sel_registerName("setFontSize:"),LBMetric(font,"pointSize"));
        ((void(*)(id,SEL,id))objc_msgSend)(last,sel_registerName("setForegroundColor:"),cg);
        ((void(*)(id,SEL,id))objc_msgSend)(last,sel_registerName("setAlignmentMode:"),align);
        ((void(*)(id,SEL,id))objc_msgSend)(last,sel_registerName("setTruncationMode:"),mode);
        ((void(*)(id,SEL,LBRect))objc_msgSend)(last,sel_registerName("setBounds:"),(LBRect){{0,0},{b.size.width,full}});
    }
    id runs=((id(*)(id,SEL,long))objc_msgSend)((id)objc_getClass("NSMutableArray"),sel_registerName("arrayWithCapacity:"),n);
    for (long i=0;i<n-(last!=nil);++i) {
        id run=((id(*)(id,SEL,id,id))objc_msgSend)(LBSend((id)objc_getClass("NSAttributedString"),"alloc"),
            sel_registerName("initWithString:attributes:"),LBAt(lines,i),attrs);
        if (!run) return 0;
        ((void(*)(id,SEL,id))objc_msgSend)(runs,sel_registerName("addObject:"),run);
        ((void(*)(id,SEL))objc_msgSend)(run,sel_registerName("release"));
        LBSize size=((LBSize(*)(id,SEL))objc_msgSend)(run,sel_registerName("size"));
        if (size.width>b.size.width) return 0;
    }
    id graphics=(id)objc_getClass("NSGraphicsContext");
    id gc=((id(*)(id,SEL,void*,signed char))objc_msgSend)(graphics,
        sel_registerName("graphicsContextWithGraphicsPort:flipped:"),ctx,0);
    if (!gc) return 0;
    CGContextSaveGState(ctx);
    ((void(*)(id,SEL))objc_msgSend)(graphics,sel_registerName("saveGraphicsState"));
    ((void(*)(id,SEL,id))objc_msgSend)(graphics,sel_registerName("setCurrentContext:"),gc);
    double y=b.origin.y+b.size.height-cap;
    for (long i=0;i<n;++i,y-=pitch) {
        if (last && i==n-1) {
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx,b.origin.x,y+LBMetric(font,"ascender")-full);
            ((void(*)(id,SEL,void*))lbTextDraw)(last,sel_registerName("drawInContext:"),ctx);
            CGContextRestoreGState(ctx);
            break;
        }
        id run=LBAt(runs,i);
        LBSize size=((LBSize(*)(id,SEL))objc_msgSend)(run,sel_registerName("size"));
        double x=b.origin.x+(b.size.width-size.width)*(center?.5:right?1:0);
        ((void(*)(id,SEL,LBRect,long))objc_msgSend)(run,sel_registerName("drawWithRect:options:"),
            (LBRect){{x,y},b.size},0);
    }
    ((void(*)(id,SEL))objc_msgSend)(graphics,sel_registerName("restoreGraphicsState"));
    CGContextRestoreGState(ctx);
    if (getenv("LB_TRACE_TEXTMETRICS"))
        fprintf(stderr,"LB_COMPACT lines=%ld full=%.2f pitch=%.2f asc=%.2f cap=%.2f descent=%.2f\n",n,full,pitch,asc,cap,desc);
    return 1;
}

static void LBDrawTextLayer(id self,SEL cmd,void *ctx) {
    signed char flipped=((signed char(*)(id,SEL))objc_msgSend)(self,sel_registerName("contentsAreFlipped"));
    if (flipped) {
        LBRect b=LBReadRect(self,"bounds");
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx,0,2*b.origin.y+b.size.height);
        CGContextScaleCTM(ctx,1,-1);
    }
    if (!LBCompactLayer(self,ctx))
        ((void(*)(id,SEL,void*))lbTextDraw)(self,cmd,ctx);
    if (flipped) CGContextRestoreGState(ctx);
}
// NSSlider calls interpretKeyEvents: for every key. Cocotron silently
// drops unbound keys if the recipient cannot insert text, preventing
// parent views from handling shortcuts after a slider drag.
static IMP lbSliderKey;
static void LBSliderKey(id self, SEL cmd, id event) {
    id manager=LBSend((id)objc_getClass("NSKeyboardBindingManager"),"defaultKeyBindingManager");
    if (manager && event && !class_getInstanceMethod(object_getClass(self),sel_registerName("insertText:")) &&
        !class_getInstanceMethod(object_getClass(self),sel_registerName("insertText:replacementRange:"))) {
        id binding=((id(*)(id,SEL,id,unsigned long))objc_msgSend)(manager,
            sel_registerName("keyBindingWithString:modifierFlags:"),
            LBSend(event,"charactersIgnoringModifiers"),LBInteger(event,"modifierFlags"));
        if (!LBSend(binding,"selectorNames")) {
            ((void(*)(id,SEL,id))objc_msgSend)(LBSend(self,"nextResponder"),cmd,event);
            return;
        }
    }
    ((void(*)(id,SEL,id))lbSliderKey)(self,cmd,event);
}
// AppKit's built-in check only accepts NSViewBackingLayer. A view can
// supply a plain CALayer from makeBackingLayer and paint via drawRect:.
// Remember only newly created, view-owned layers, never a setLayer: host.
static IMP lbCreateLayers,lbViewPublishes;
static Class lbPlainLayer;
static char lbBackingOwner,lbBackingSurface;
static void LBCreateLayers(id view,SEL cmd) {
    int fresh=!LBSend(view,"layer");
    ((void(*)(id,SEL))lbCreateLayers)(view,cmd);
    if (!fresh) return;
    id layer=LBSend(view,"layer");
    if (layer && object_getClass(layer)==lbPlainLayer && LBSend(layer,"delegate")==view) {
        SEL draw=sel_registerName("drawRect:");
        if (class_getMethodImplementation(object_getClass(view),draw)!=
            class_getMethodImplementation(objc_getClass("NSView"),draw))
            objc_setAssociatedObject(layer,&lbBackingOwner,view,OBJC_ASSOCIATION_ASSIGN);
    }
}
static signed char LBViewPublishes(id view,SEL cmd) {
    if (((signed char(*)(id,SEL))lbViewPublishes)(view,cmd)) return 1;
    id layer=LBSend(view,"layer");
    if (!layer || object_getClass(layer)!=lbPlainLayer) return 0;
    id owner=objc_getAssociatedObject(layer,&lbBackingOwner);
    id content=LBSend(layer,"contents");
    if (LBSend(layer,"delegate")!=view || (signed char)LBInteger(view,"wantsUpdateLayer")) return 0;
    Class cls=object_getClass(view),base=objc_getClass("NSView");
    SEL display=sel_registerName("displayLayer:");
    if (class_getMethodImplementation(cls,display)!=class_getMethodImplementation(base,display)) return 0;
    if (owner!=view) {
        // NSView's inherited displayLayer: draws the view. A self-delegating
        // host that supplies both drawing paths needs that completed surface,
        // not another setNeedsDisplay (which re-enters displayLayer:).
        SEL draw=sel_registerName("drawLayer:inContext:"),rect=sel_registerName("drawRect:");
        if (class_getMethodImplementation(cls,draw)==class_getMethodImplementation(base,draw) ||
            class_getMethodImplementation(cls,rect)==class_getMethodImplementation(base,rect)) return 0;
    }
    // Keep an application-supplied image, including a replacement after a
    // previous view draw. AppKit publishes its own kept surface on unlock.
    id last=objc_getAssociatedObject(layer,&lbBackingSurface);
    if (content && content!=last) return 0;
    id gc=LBSend((id)objc_getClass("NSGraphicsContext"),"currentContext");
    id ctx=LBSend(gc,"graphicsPort");
    if (!ctx || !class_getInstanceMethod(object_getClass(ctx),sel_registerName("surface"))) return 0;
    id surface=LBSend(ctx,"surface");
    if (!surface) return 0;
    if (last!=surface)
        objc_setAssociatedObject(layer,&lbBackingSurface,surface,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return 1;
}
// A replacement platform surface has no saved pixels. This can happen on
// a move-only frame event when integral device pixels round-trip to a
// fractional logical size. Schedule the next display; do not draw from
// inside the platform callback or let the old partial damage survive.
static IMP lbInvalidateWindowContext;
static void LBInvalidateWindowContext(id window,SEL cmd,id platform) {
    ((void(*)(id,SEL,id))lbInvalidateWindowContext)(window,cmd,platform);
    if (!(signed char)LBInteger(window,"isVisible")) return;
    id content=LBSend(window,"contentView"),root=LBSend(content,"superview");
    if (getenv("LB_TRACE_SURFACE_LOSS"))
        fprintf(stderr,"LB_SURFACE_LOSS %s root=%s\n",object_getClassName(window),
                root ? object_getClassName(root) : "nil");
    ((void(*)(id,SEL,signed char))objc_msgSend)(root ? root : content,sel_registerName("setNeedsDisplay:"),1);
}
// NSWindow's flush methods use a nesting count, but its getter reads
// an unrelated flag. Track paired calls without forcing platformWindow
// creation or reading the framework's private storage layout.
static char lbFlushDepth;
static IMP lbDisableFlush,lbEnableFlush,lbFlushDisabled;
static long LBFlushDepth(id window) {
    return LBInteger(objc_getAssociatedObject(window,&lbFlushDepth),"longValue");
}
static void LBChangeFlush(id window,SEL cmd) {
    int disable=cmd==sel_registerName("disableFlushWindow");
    ((void(*)(id,SEL))(disable?lbDisableFlush:lbEnableFlush))(window,cmd);
    long depth=LBFlushDepth(window)+(disable?1:-1);
    id value=depth>0 ? ((id(*)(id,SEL,long))objc_msgSend)((id)objc_getClass("NSNumber"),
                                  sel_registerName("numberWithLong:"),depth) : nil;
    objc_setAssociatedObject(window,&lbFlushDepth,value,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static signed char LBFlushDisabled(id window,SEL cmd) {
    return LBFlushDepth(window)>0 || ((signed char(*)(id,SEL))lbFlushDisabled)(window,cmd);
}

// A timer can fire after scroll input but before AppKit's next window
// display pass. Refresh the backing views before this tick composites
// their tree. Do not start a recursive display while drawing the window.
static IMP lbLayerTimer;
static void LBLayerTimer(id ctx, SEL cmd, id timer) {
    id root=LBSend(ctx,"layer"), view=LBSend(root,"delegate");
    if (view && ((signed char(*)(id,SEL,Class))objc_msgSend)(view,sel_registerName("isKindOfClass:"),objc_getClass("NSView"))) {
        id window=LBSend(view,"window");
        if ((signed char)LBInteger(window,"viewsNeedDisplay") &&
            !(signed char)LBInteger(window,"isFlushWindowDisabled")) {
            if (getenv("LB_TRACE_LAYER_TIMER"))
                fprintf(stderr,"LB_TIMER display %s before composite\n",object_getClassName(view));
            ((void(*)(id,SEL))objc_msgSend)(window,sel_registerName("displayIfNeeded"));
        }
    }
    ((void(*)(id,SEL,id))lbLayerTimer)(ctx,cmd,timer);
}
// Cocotron infers a button cell's opacity from its border. A rounded
// bezel or a custom cell can still blend translucent pixels. NSView has
// already clipped the backing bitmap to all dirty rects at this point.
// Clear the retained pixels before the cell paints, preserving partial
// updates and keeping the public isOpaque behaviour unchanged.
static IMP lbControlDraw;
static void LBDrawControl(id view,SEL cmd,LBRect dirty) {
    if (LBIsButton(view) && (signed char)LBInteger(view,"isOpaque") &&
        (signed char)LBInteger(view,"_viewDrawingBecomesLayerContents") &&
        LBSend(LBSend(view,"layer"),"contents") &&
        LBSend((id)objc_getClass("NSView"),"focusView")==view) {
        id context=LBSend((id)objc_getClass("NSGraphicsContext"),"currentContext");
        id port=LBSend(context,"graphicsPort");
        if (port && ((signed char(*)(id,SEL,Class))objc_msgSend)(port,sel_registerName("isKindOfClass:"),objc_getClass("O2BitmapContext")))
            CGContextClearRect((void*)port,dirty);
    }
    ((void(*)(id,SEL,LBRect))lbControlDraw)(view,cmd,dirty);
}
// Cocotron's Aqua title inset predates compact toolbars. Preserve the arrow
// and the trailing edge. Only borrow surplus leading padding if it makes the
// complete title fit. Keep the existing truncation for genuinely long items.
static IMP lbPopupDraw;
static LBRect LBPopupTitle(id cell, SEL cmd, id text, LBRect rect, id view) {
    if (view && text && LBInteger(cell,"arrowPosition") &&
        class_getInstanceMethod(object_getClass(view),sel_registerName("cell")) &&
        LBSend(view,"cell")==cell &&
        (!class_getInstanceMethod(object_getClass(view),sel_registerName("userInterfaceLayoutDirection")) ||
         !LBInteger(view,"userInterfaceLayoutDirection"))) {
        LBRect b=LBReadRect(view,"bounds");
        double lead=rect.origin.x-b.origin.x;
        double trail=b.size.width-lead-rect.size.width;
        if (!(signed char)LBInteger(cell,"isBordered")) {
            // The borderless arrow is drawn separately by the cell. Exclude its
            // actual artwork even if a subclass provided a wider title rect.
            LBRect arrow;
            ((void(*)(LBRect*,id,SEL,LBRect))objc_msgSend_stret)(&arrow,cell,
                sel_registerName("_arrowRectForRect:"),b);
            double available=arrow.origin.x-rect.origin.x;
            if (available<rect.size.width) rect.size.width=available;
            if (rect.size.width<=0) return (LBRect){rect.origin,{0,0}};
        } else if (LBInteger(cell,"bezelStyle")==1 && !LBSend(cell,"image")) {
            // Same regular/large, small and mini cap metrics as NSGraphicsStyle.
            long size=LBInteger(cell,"controlSize");
            double cap=size==1 ? 14 : size==2 ? 12 : 16;
            double gap=trail-cap;
            if (gap>0 && lead>gap) {
                LBSize ink=((LBSize(*)(id,SEL))objc_msgSend)(text,sel_registerName("size"));
                double extra=__builtin_ceil(ink.width)-rect.size.width;
                if (extra>0 && extra<=lead-gap) {
                    rect.origin.x-=extra;
                    rect.size.width+=extra;
                }
            }
        }
    }
    return ((LBRect(*)(id,SEL,id,LBRect,id))lbPopupDraw)(cell,cmd,text,rect,view);
}

// A custom display delegate can enumerate discrete bitmap variants and
// require an exact pixels/point ratio. Provide a backing-aligned variant
// for this draw only. The stored NSImage, bounds and monitor DPI stay intact.
typedef struct { double a,b,c,d,tx,ty; } LBMatrix;
static LBMatrix (*lbDeviceMatrix)(id);
extern void CGContextDrawImage(void *,LBRect,void *);
static IMP lbDisplayCatalog,lbCatalogSize,lbCatalogReps;
typedef struct { double scale, selected; id image; LBSize logical, aligned; } LBCatalogDraw;
static __thread LBCatalogDraw lbCatalog;

static void LBDisplayCatalog(id layer, SEL cmd) {
    LBCatalogDraw saved=lbCatalog;
    lbCatalog=(LBCatalogDraw){0};
    double scale=LBMetric(layer,"contentsScale");
    if (scale>1 && scale!=2 && scale<=4) {
        id owner=LBSend(layer,"delegate");
        if (owner && ((signed char(*)(id,SEL,SEL))objc_msgSend)(owner,
                sel_registerName("respondsToSelector:"),sel_registerName("displayLayer:")))
            lbCatalog.scale=scale;
    }
    ((void(*)(id,SEL))lbDisplayCatalog)(layer,cmd);
    lbCatalog=saved;
}

// Direct Core Graphics offscreen passes may have no focused NSView or
// current AppKit port. Track the per-thread raster without extending its
// lifetime. A new bitmap replaces the previous target.
#include <pthread.h>
extern void objc_destroyWeak(id *);
extern id objc_loadWeakRetained(id *);
static pthread_key_t lbRasterKey;
static IMP lbInitRaster;
static char lbCatalogTarget;
static __thread int lbCreatingVariant;
static void LBRasterDestroy(void *slot) {
    objc_destroyWeak((id*)slot);
    free(slot);
}
typedef id (*LBInitRasterFn)(id,SEL,void*,size_t,size_t,size_t,size_t,void*,unsigned,void*,void*);
static id LBInitRaster(id obj, SEL cmd, void *bytes, size_t width, size_t height,
                       size_t bits, size_t row, void *space, unsigned info, void *release, void *data) {
    id result=((LBInitRasterFn)lbInitRaster)(obj,cmd,bytes,width,height,bits,row,space,info,release,data);
    if (!result || lbCreatingVariant || lbCatalog.scale) return result;
    int sliced=lbCatalog.image!=nil;
    lbCatalog.image=nil;
    id *slot=pthread_getspecific(lbRasterKey);
    if (!slot) {
        slot=calloc(1,sizeof(id));
        if (!slot || pthread_setspecific(lbRasterKey,slot)) {free(slot);return result;}
    }
    // A sliced image may be assembled on a second same-size raster
    // before being composited onto its destination.
    if (sliced) {
        id parent=objc_loadWeakRetained(slot);
        if (parent && CGBitmapContextGetWidth(parent)==width &&
            CGBitmapContextGetHeight(parent)==height && objc_getAssociatedObject(parent,&lbCatalogTarget))
            objc_setAssociatedObject(result,&lbCatalogTarget,(id)&lbCatalogTarget,OBJC_ASSOCIATION_ASSIGN);
        LBSend(parent,"release");
    }
    objc_storeWeak(slot,result);
    return result;
}
static id LBRasterTarget(void) {
    if (!lbInitRaster) return nil;
    id *slot=pthread_getspecific(lbRasterKey);
    return slot ? objc_loadWeakRetained(slot) : nil;
}
static double LBRasterScale(void) {
    id target=LBRasterTarget();
    if (!target) return 0;
    LBMatrix m=lbDeviceMatrix(target);
    LBSend(target,"release");
    // R563: the image of a drawing handler has whole pixels, so its two scales differ a little (36x22 points at 1.25: 45 and 28 pixels). Logic
    // takes the vertical one and got no picture: the buttons of the inspector's channel strips had no background.
    double s=__builtin_fabs(m.d);
    return s>1 && s!=2 && s<=4 && __builtin_fabs(m.b)<1e-8 && __builtin_fabs(m.c)<1e-8 &&
        __builtin_fabs(__builtin_fabs(m.a)-s)<0.2 ? s : 0;
}

// R577: the caller looks for the picture whose pixels are exactly (==) its size times the scale. For about every tenth pair of size and scale no
// number times the scale gives the whole number of pixels: the quotient is off by the last bit (22 points at 135.4 %: 29.999999999999996, not 30).
// Then no picture fitted, and every button of the mixer and the inspector lost its background, the active plug-ins their blue. The picture gets
// one or two pixels more in that direction instead; it is stretched onto its place anyway. Returns the size in points, *pixels is what was taken.
static double LBExactSize(double points, double scale, int *pixels) {
    int first=(int)__builtin_ceil(points*scale-1e-6);
    for (int more=0;more<32;more++) {
        double want=first+more, size=want/scale;
        double tries[3]={size,__builtin_nextafter(size,1e9),__builtin_nextafter(size,0)};
        for (int i=0;i<3;i++) if (tries[i]*scale==want) {*pixels=first+more;return tries[i];}
    }
    *pixels=first;
    return first/scale;
}

static LBSize LBCatalogSize(id image, SEL cmd) {
    LBSize s=((LBSize(*)(id,SEL))lbCatalogSize)(image,cmd);
    if (lbCatalog.image==image && (lbCatalog.scale || LBRasterScale()==lbCatalog.selected) &&
        lbCatalog.logical.width==s.width && lbCatalog.logical.height==s.height)
        return lbCatalog.aligned;
    return s;
}

// R577: a picture can hold the states of a control side by side (the mixer's level fields: normal, clipped orange, clipped red). A program cuts
// the state it needs out of the raster above. At 125 % the border between two states of 33 points lies inside a pixel, and this pixel holds both:
// the master's level field had an orange line at its right end. Such a part is scaled from its own part of the original (image_later.m calls this for
// a rectangle that is not on whole pixels). NULL: not one of our rasters, or not a clean part of the original.
static char lbVariantSource;
extern void *CGImageCreateWithImageInRect(void *,LBRect);
extern size_t CGImageGetWidth(void *),CGImageGetHeight(void *);
__attribute__((visibility("hidden"))) void *LBCutVariant(void *image,LBRect r,double left,double top,size_t w,size_t h) {
    id src=objc_getAssociatedObject((id)image,&lbVariantSource);
    if (!src || w<1 || h<1) return NULL;
    double sx=(double)CGImageGetWidth(src)/CGImageGetWidth(image), sy=(double)CGImageGetHeight(src)/CGImageGetHeight(image);
    double x0=r.origin.x*sx, y0=r.origin.y*sy, x1=(r.origin.x+r.size.width)*sx, y1=(r.origin.y+r.size.height)*sy;
    LBRect from={{__builtin_floor(x0+0.5),__builtin_floor(y0+0.5)},{0,0}};
    from.size.width=__builtin_floor(x1+0.5)-from.origin.x; from.size.height=__builtin_floor(y1+0.5)-from.origin.y;
    if (getenv("LB_TRACE_CUT")) fprintf(stderr,"LB_CUT %.3f,%.3f %.3fx%.3f original %.3f,%.3f %.3f,%.3f\n",r.origin.x,r.origin.y,r.size.width,r.size.height,x0,y0,x1,y1);
    if (__builtin_fabs(x0-from.origin.x)>0.45 || __builtin_fabs(y0-from.origin.y)>0.45 || from.size.width<1 || from.size.height<1) return NULL;
    void *part=CGImageCreateWithImageInRect(src,from);
    if (!part) return NULL;
    void *rgb=CGColorSpaceCreateDeviceRGB();
    lbCreatingVariant++;
    void *bmp=CGBitmapContextCreate(NULL,w,h,8,w*4,rgb,0x4001), *out=NULL;
    lbCreatingVariant--;
    CGColorSpaceRelease(rgb);
    if (bmp) {
        CGContextDrawImage(bmp,(LBRect){{r.origin.x-left,(double)h-(r.origin.y-top)-r.size.height},r.size},part);
        out=CGBitmapContextCreateImage(bmp);
        CGContextRelease(bmp);
    }
    CGImageRelease(part);
    return out;
}

static id LBCatalogReps(id image, SEL cmd) {
    id reps=((id(*)(id,SEL))lbCatalogReps)(image,cmd);
    double scale=lbCatalog.scale;
    if (LBInteger(reps,"count")!=2) return reps;
    if (!scale) scale=LBRasterScale();
    if (!scale) return reps;
    id low=LBAt(reps,0), high=LBAt(reps,1);
    Class bitmap=objc_getClass("NSBitmapImageRep");
    if (object_getClass(low)!=bitmap || object_getClass(high)!=bitmap) return reps;
    LBSize s=((LBSize(*)(id,SEL))lbCatalogSize)(image,sel_registerName("size"));
    if (!(s.width>=1 && s.height>=1 && s.width*s.height<=1024*1024)) return reps;
    if (LBInteger(low,"pixelsWide")>LBInteger(high,"pixelsWide")) {
        id swap=high; high=low; low=swap;
    }
    if (LBInteger(low,"pixelsWide")!=s.width || LBInteger(low,"pixelsHigh")!=s.height ||
        LBInteger(high,"pixelsWide")!=2*s.width || LBInteger(high,"pixelsHigh")!=2*s.height ||
        LBInteger(high,"bitsPerSample")!=8 || LBInteger(high,"bitsPerPixel")!=32 ||
        (signed char)LBInteger(high,"isPlanar") || (signed char)LBInteger(image,"isTemplate")) return reps;
    int w, h;
    LBSize aligned;
    aligned.width=LBExactSize(s.width,scale,&w);
    aligned.height=LBExactSize(s.height,scale,&h);
    id src=LBSend(high,"CGImage");
    if (!src) return reps;
    // Immutable CGImage-backed representations have stable identity.
    // Keep at most one raster per source. Re-check the actual scale even
    // when adjacent fractional DPIs would round to the same pixel size.
    static char variantKey;
    id rep=objc_getAssociatedObject(src,&variantKey);
    if (rep) {
        LBSize natural=((LBSize(*)(id,SEL))objc_msgSend)(rep,sel_registerName("size"));
        if (natural.width!=aligned.width || natural.height!=aligned.height ||
            LBInteger(rep,"pixelsWide")!=w || LBInteger(rep,"pixelsHigh")!=h) rep=nil;
    }
    if (!rep) {
        void *rgb=CGColorSpaceCreateDeviceRGB();
        lbCreatingVariant++;
        void *bmp=CGBitmapContextCreate(NULL,w,h,8,w*4,rgb,0x4001);
        lbCreatingVariant--;
        CGColorSpaceRelease(rgb);
        if (!bmp) return reps;
        CGContextDrawImage(bmp,(LBRect){{0,0},{w,h}},(void*)src);
        void *cg=CGBitmapContextCreateImage(bmp);
        CGContextRelease(bmp);
        if (!cg) return reps;
        objc_setAssociatedObject((id)cg,&lbVariantSource,src,OBJC_ASSOCIATION_RETAIN);
        rep=((id(*)(id,SEL,void*))objc_msgSend)(LBSend((id)bitmap,"alloc"),sel_registerName("initWithCGImage:"),cg);
        CGImageRelease(cg);
        if (!rep) return reps;
        ((void(*)(id,SEL,LBSize))objc_msgSend)(rep,sel_registerName("setSize:"),aligned);
        objc_setAssociatedObject(src,&variantKey,rep,OBJC_ASSOCIATION_RETAIN);
        LBSend(rep,"autorelease");
    }
    id out=((id(*)(id,SEL,id))objc_msgSend)(reps,sel_registerName("arrayByAddingObject:"),rep);
    if (!out) return reps;
    if (!lbCatalog.scale) {
        id port=LBRasterTarget();
        if (port) objc_setAssociatedObject(port,&lbCatalogTarget,(id)&lbCatalogTarget,OBJC_ASSOCIATION_ASSIGN);
        LBSend(port,"release");
    }
    lbCatalog.selected=scale;
    lbCatalog.image=image;
    lbCatalog.logical=s;
    lbCatalog.aligned=aligned;
    return out;
}

// CARenderer otherwise converts NSImage into a bitmap at the point
// dimensions of the layer. Pass through an already backing-sized bitmap
// for resize gravity. Keep AppKit's drawing and appearance handling for
// multi-rep, flipped, template, tinted and nine-part images.
static IMP lbLayerContent;
static id *lbResizeGravity;
static id LBLayerContent(id layer, SEL cmd, LBRect *rect) {
    id image=((id(*)(id,SEL,LBRect*))lbLayerContent)(layer,cmd,rect);
    if (!rect || !image || object_getClass(image)!=objc_getClass("NSImage")) return image;
    double scale=LBMetric(layer,"contentsScale");
    if (!(scale>1 && rect->size.width>0 && rect->size.height>0)) return image;
    id reps=LBSend(image,"representations");
    if (LBInteger(reps,"count")!=1) return image;
    id rep=LBAt(reps,0);
    if (object_getClass(rep)!=objc_getClass("NSBitmapImageRep") ||
        LBInteger(rep,"bitsPerPixel")!=32 || LBInteger(rep,"bitsPerSample")!=8 ||
        (signed char)LBInteger(rep,"isPlanar")) return image;
    long w=LBInteger(rep,"pixelsWide"), h=LBInteger(rep,"pixelsHigh");
    if (w<=0 || h<=0 || __builtin_fabs(rect->size.width*scale-w)>=1 ||
        __builtin_fabs(rect->size.height*scale-h)>=1) return image;
    id gravity=LBSend(layer,"contentsGravity");
    id resize=lbResizeGravity ? *lbResizeGravity : LBColorString("resize");
    if (!resize || (gravity!=resize && !((signed char(*)(id,SEL,id))objc_msgSend)(gravity,
            sel_registerName("isEqualToString:"),resize)) ||
        (signed char)LBInteger(image,"isFlipped") || (signed char)LBInteger(image,"isTemplate") ||
        LBSend(image,"backgroundColor")) return image;
    typedef struct { double top,left,bottom,right; } Insets;
    Insets caps;
    ((void(*)(Insets*,id,SEL))objc_msgSend_stret)(&caps,image,sel_registerName("capInsets"));
    if (caps.top || caps.left || caps.bottom || caps.right) return image;
    // Plane-backed reps create a fresh wrapper on each CGImage call.
    // Its data provider references the planes owned by this exact rep.
    // Tie the wrapper's lifetime to the rep, preserving texture identity
    // while still rechecking the layer and image on each render.
    static char pixelKey;
    id pixels=objc_getAssociatedObject(rep,&pixelKey);
    if (!pixels) {
        pixels=LBSend(rep,"CGImage");
        if (pixels) objc_setAssociatedObject(rep,&pixelKey,pixels,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return pixels ? pixels : image;
}

// _drawPlainInRect: used logical area only. Reuse NSImage's destination-aware
// selector so the real CTM, including a fractional backing scale, determines
// the required pixel density. Keep the legacy fallback for device queries.
static IMP lbImageRep;
static id LBImageRepForSize(id image, SEL cmd, id device, LBSize size) {
    if (!device && size.width>0 && size.height>0 &&
        LBInteger(LBSend(image,"representations"),"count")>1) {
        id best=((id(*)(id,SEL,LBRect,id,id))objc_msgSend)(image,
            sel_registerName("bestRepresentationForRect:context:hints:"),
            (LBRect){{0,0},size},nil,nil);
        if (best) return best;
    }
    return ((id(*)(id,SEL,id,LBSize))lbImageRep)(image,cmd,device,size);
}

// The partial bitmap fast path in NSImage handles unflipped contexts only.
// In a flipped view its window cache instead treats the representation's
// pixel dimensions as image points. Clip in user space and let the normal
// full-image path select and draw the rep. respectFlipped: has already
// installed its transform, so do not invert the source or the CTM again.
extern void CGContextClipToRect(void *,LBRect);
static IMP lbPlainImage;
static void LBPlainImage(id image, SEL cmd, LBRect dest, LBRect src, long op, double fraction) {
    void (*draw)(id,SEL,LBRect,LBRect,long,double)=(void*)lbPlainImage;
    if (src.size.width>0 && src.size.height>0 && dest.size.width>0 && dest.size.height>0 &&
        src.origin.x>=0 && src.origin.y>=0) {
        LBSize size=((LBSize(*)(id,SEL))objc_msgSend)(image,sel_registerName("size"));
        if ((src.size.width<size.width || src.size.height<size.height) &&
            src.origin.x+src.size.width<=size.width && src.origin.y+src.size.height<=size.height &&
            !(signed char)LBInteger(image,"isFlipped")) {
            id gc=LBSend((id)objc_getClass("NSGraphicsContext"),"currentContext");
            void *ctx=(void*)LBSend(gc,"graphicsPort");
            if (ctx && (signed char)LBInteger(gc,"isFlipped")) {
                double sx=dest.size.width/src.size.width, sy=dest.size.height/src.size.height;
                LBRect whole={{dest.origin.x-src.origin.x*sx,dest.origin.y-src.origin.y*sy},
                              {size.width*sx,size.height*sy}};
                id rep=((id(*)(id,SEL,id,LBSize))objc_msgSend)(image,
                    sel_registerName("_bestUncachedFallbackCachedRepresentationForDevice:size:"),nil,whole.size);
                if (((signed char(*)(id,SEL,Class))objc_msgSend)(rep,
                    sel_registerName("isKindOfClass:"),objc_getClass("NSBitmapImageRep"))) {
                    CGContextSaveGState(ctx);
                    CGContextClipToRect(ctx,dest);
                    draw(image,cmd,whole,(LBRect){0},op,fraction);
                    CGContextRestoreGState(ctx);
                    return;
                }
            }
        }
    }
    draw(image,cmd,dest,src,op,fraction);
}

// Small bitmap symbol sets can have several optical sizes at each
// density. The catalog orders by density alone. The first 1x entry is
// arbitrary, so it must not decide how much room an icon-only cell uses.
// For unconfigured regular controls use the middle optical size. Only
// consider complete 1x/2x families with matching proportions.
static LBSize LBRegularIconSize(id image, LBSize original) {
    id reps=LBSend(image,"representations");
    long n=LBInteger(reps,"count");
    if (n<6 || n>32 || n%2 || original.width>64 || original.height>64) return original;
    LBSize sizes[16], hi[16];
    long loCount=0, hiCount=0;
    for (long i=0;i<n;++i) {
        id rep=LBAt(reps,i);
        LBSize s=((LBSize(*)(id,SEL))objc_msgSend)(rep,sel_registerName("size"));
        long w=LBInteger(rep,"pixelsWide"),h=LBInteger(rep,"pixelsHigh");
        if (!(s.width>0 && s.height>0 && s.width<=64 && s.height<=64)) return original;
        if (w==s.width && h==s.height && loCount<16) {
            long j=loCount++;
            while (j>0 && sizes[j-1].width*sizes[j-1].height>s.width*s.height) {
                sizes[j]=sizes[j-1]; j--;
            }
            sizes[j]=s;
        } else if (w==2*s.width && h==2*s.height && hiCount<16) hi[hiCount++]=s;
        else return original;
    }
    if (loCount!=hiCount) return original;
    LBSize target=sizes[(loCount-1)/2];
    if (target.height<=sizes[0].height || target.height>=sizes[loCount-1].height) return original;
    int natural=0;
    for (long i=0;i<loCount;++i) {
        LBSize s=sizes[i];
        if (s.width==original.width && s.height==original.height) natural=1;
        if (__builtin_fabs(s.width*target.height-s.height*target.width)>s.height+target.height)
            return original;
        long j=0;
        while (j<hiCount && (__builtin_fabs(hi[j].width-s.width)>.5 ||
               __builtin_fabs(hi[j].height-s.height)>.5)) j++;
        if (j==hiCount) return original;
        hi[j]=hi[--hiCount];
    }
    return natural ? target : original;
}

static IMP lbButtonImage;
static void LBControlImage(id cell, SEL cmd, id image, LBRect rect, id view) {
    int segment=view && ((signed char(*)(id,SEL,Class))objc_msgSend)(view,
        sel_registerName("isKindOfClass:"),objc_getClass("NSSegmentedControl"));
    int button=view && object_getClass(view)==objc_getClass("NSButton") &&
        !LBSend(view,"contentTintColor");
    if (image && (segment || button || objc_getAssociatedObject(view,&lbToolbarDark)) &&
        LBInteger(cell,"imagePosition")==1 && LBInteger(cell,"imageScaling")==0) {
        LBSize size=((LBSize(*)(id,SEL))objc_msgSend)(image,sel_registerName("size"));
        LBSize normal=LBInteger(cell,"controlSize")==0 ? LBRegularIconSize(image,size) : size;
        if (getenv("LB_TRACE_ICON"))
            fprintf(stderr,"LB_ICON %s %.1fx%.1f -> %.1fx%.1f in %.1fx%.1f\n",
                object_getClassName(view),size.width,size.height,normal.width,normal.height,
                rect.size.width,rect.size.height);
        if (normal.width<size.width && normal.height<size.height &&
            normal.width<=rect.size.width && normal.height<=rect.size.height) {
            rect.origin.x+=(rect.size.width-normal.width)*.5;
            rect.origin.y+=(rect.size.height-normal.height)*.5;
            rect.size=normal;
        }
    }
    // A segmented cell draws its images through temporary button cells.
    // Reuse the toolbar's neutral mask only when the image has no tint of
    // its own. Leave true templates to AppKit's state-aware template path.
    if ((segment || button) && image && lbImageDraw && LBInteger(cell,"imagePosition")==1 &&
        !(signed char)LBInteger(image,"isTemplate")) {
        id appearance=LBSend(LBSend(view,"effectiveAppearance"),"name");
        if (((signed char(*)(id,SEL,id))objc_msgSend)(appearance,sel_registerName("containsString:"),LBColorString("Dark"))) {
            id ink=LBControlInk(image);
            if (ink) image=ink;
        }
    }
    ((void(*)(id,SEL,id,LBRect,id))lbButtonImage)(cell,cmd,image,rect,view);
}

// AppKit contentInsets extend the document scroll range. When a client
// changes them while looking at the leading edge, keep that edge pinned.
// A scrolled document retains its location, subject to the new limits.
typedef struct { double top,left,bottom,right; } LBInsets;
static IMP lbSetClipInsets,lbSyncFloating;
static LBInsets LBClipInsets(id clip) {
    LBInsets insets={0};
    ((void(*)(LBInsets*,id,SEL))objc_msgSend_stret)(&insets,clip,sel_registerName("contentInsets"));
    return insets;
}
static void LBSetClipInsets(id clip,SEL cmd,LBInsets next) {
    LBInsets old=LBClipInsets(clip);
    ((void(*)(id,SEL,LBInsets))lbSetClipInsets)(clip,cmd,next);
    if (old.left==next.left && old.top==next.top && old.bottom==next.bottom && old.right==next.right) return;
    id doc=LBSend(clip,"documentView");
    if (doc) {
        CGPoint origin=LBReadRect(clip,"bounds").origin;
        LBRect frame=LBFrame(doc);
        int flipped=(signed char)LBInteger(clip,"isFlipped");
        if (origin.x==frame.origin.x-old.left) origin.x=frame.origin.x-next.left;
        double before=flipped ? old.top : old.bottom;
        if (origin.y==frame.origin.y-before) origin.y=frame.origin.y-(flipped ? next.top : next.bottom);
        ((void(*)(id,SEL,CGPoint))objc_msgSend)(clip,sel_registerName("scrollToPoint:"),origin);
    }
    id parent=LBSend(clip,"superview");
    if (parent && class_getInstanceMethod(object_getClass(parent),sel_registerName("_updateFloatingSubviewContainers")))
        ((void(*)(id,SEL))objc_msgSend)(parent,sel_registerName("_updateFloatingSubviewContainers"));
}

// A floating view occupying a reserved column is outside the scrollable
// document. Do not treat an arbitrary overlay or plain padding as a column.
static IMP lbClipVisible,lbMotionMove;
static double LBFixedLeft(id clip) {
    double left=LBClipInsets(clip).left;
    if (!(left>0)) return 0;
    id parent=LBSend(clip,"superview");
    SEL lookup=sel_registerName("_floatingSubviewsContainerForAxis:");
    if (!parent || !class_getInstanceMethod(object_getClass(parent),lookup) ||
        LBSend(parent,"contentView")!=clip) return 0;
    id container=((id(*)(id,SEL,long))objc_msgSend)(parent,lookup,1);
    id children=LBSend(container,"subviews");
    long n=LBInteger(children,"count");
    for (long i=0;i<n;++i) {
        id child=LBAt(children,i);
        LBRect r=LBFrame(child);
        if (r.origin.x==-left && r.size.width==left && r.size.height>0 &&
            !(signed char)LBInteger(child,"isHidden")) return left;
    }
    return 0;
}
static LBRect LBClipVisible(id clip,SEL cmd) {
    LBRect visible=((LBRect(*)(id,SEL))lbClipVisible)(clip,cmd);
    double left=LBFixedLeft(clip);
    if (left>0) {
        LBRect b=LBReadRect(clip,"bounds");
        double dx=b.origin.x+left-visible.origin.x;
        if (dx>0) {
            if (dx>visible.size.width) dx=visible.size.width;
            visible.origin.x+=dx;
            visible.size.width-=dx;
        }
    }
    return visible;
}
// Motion positions are expressed in document coordinates. Convert to
// clip coordinates before subtracting the space occupied by the column.
static void LBMotionMove(id scroll,SEL cmd,CGPoint point) {
    id clip=LBSend(scroll,"contentView"),doc=LBSend(clip,"documentView");
    double left=clip ? LBFixedLeft(clip) : 0;
    if (doc && left>0) {
        CGPoint dest=((CGPoint(*)(id,SEL,CGPoint,id))objc_msgSend)(doc,
            sel_registerName("convertPoint:toView:"),point,clip);
        dest.x-=left;
        ((void(*)(id,SEL,CGPoint))objc_msgSend)(clip,sel_registerName("scrollToPoint:"),dest);
    } else ((void(*)(id,SEL,CGPoint))lbMotionMove)(scroll,cmd,point);
}

// AppKit layers are retained and can extend behind a transparent
// frozen column. Clip the document layer tree to the same exposed
// interval used by visibleRect. Preserve its document-to-screen transform.
static char lbTrimmed;
static void LBTrimClipLayer(id clip) {
    id layer=LBSend(clip,"layer");
    if (!layer) return;
    double left=LBFixedLeft(clip);
    int trimmed=!!objc_getAssociatedObject(layer,&lbTrimmed);
    if (!left && !trimmed) return;
    (void)LBReadRect(clip,"visibleRect");
    LBRect b=LBReadRect(clip,"bounds"),frame=LBFrame(clip);
    CGPoint anchor=((CGPoint(*)(id,SEL))objc_msgSend)(layer,sel_registerName("anchorPoint"));
    if (b.size.width!=frame.size.width || left>=b.size.width || anchor.x!=0) return;
    CGPoint pos=((CGPoint(*)(id,SEL))objc_msgSend)(layer,sel_registerName("position"));
    b.origin.x+=left;
    b.size.width-=left;
    pos.x=frame.origin.x+left;
    id tx=(id)objc_getClass("CATransaction");
    ((void(*)(id,SEL))objc_msgSend)(tx,sel_registerName("begin"));
    ((void(*)(id,SEL,signed char))objc_msgSend)(tx,sel_registerName("setDisableActions:"),1);
    ((void(*)(id,SEL,LBRect))objc_msgSend)(layer,sel_registerName("setBounds:"),b);
    ((void(*)(id,SEL,CGPoint))objc_msgSend)(layer,sel_registerName("setPosition:"),pos);
    if (left>0 && !trimmed) {
        long restore=(signed char)LBInteger(layer,"masksToBounds") ? 1 : 2;
        objc_setAssociatedObject(layer,&lbTrimmed,(id)(uintptr_t)restore,OBJC_ASSOCIATION_ASSIGN);
        if (restore==2) ((void(*)(id,SEL,signed char))objc_msgSend)(layer,sel_registerName("setMasksToBounds:"),1);
    } else if (!left && trimmed) {
        if ((uintptr_t)objc_getAssociatedObject(layer,&lbTrimmed)==2)
            ((void(*)(id,SEL,signed char))objc_msgSend)(layer,sel_registerName("setMasksToBounds:"),0);
        objc_setAssociatedObject(layer,&lbTrimmed,nil,OBJC_ASSOCIATION_ASSIGN);
    }
    ((void(*)(id,SEL))objc_msgSend)(tx,sel_registerName("commit"));
}

// Floating rows/columns use document coordinates. Follow the clip view
// on the scrolling axis and include the reserved inset on the frozen axis.
static void LBSyncFloating(id scroll,SEL cmd,id container,long axis) {
    if (!container) return;
    id clip=LBSend(scroll,"contentView");
    LBInsets insets=LBClipInsets(clip);
    int flipped=(signed char)LBInteger(clip,"isFlipped");
    double inset=axis==1 ? insets.left : (flipped ? insets.top : insets.bottom);
    if (axis==1) LBTrimClipLayer(clip);
    if (!inset || (axis!=1 && axis!=2)) {
        ((void(*)(id,SEL,id,long))lbSyncFloating)(scroll,cmd,container,axis);
        return;
    }
    LBRect frame=LBFrame(clip),current=LBFrame(container);
    if (frame.origin.x!=current.origin.x || frame.origin.y!=current.origin.y ||
        frame.size.width!=current.size.width || frame.size.height!=current.size.height)
        ((void(*)(id,SEL,LBRect))objc_msgSend)(container,sel_registerName("setFrame:"),frame);
    CGPoint origin=LBReadRect(clip,"bounds").origin;
    if (axis==1) origin.x=-inset;
    else origin.y=-inset;
    CGPoint was=LBReadRect(container,"bounds").origin;
    if (was.x!=origin.x || was.y!=origin.y)
        ((void(*)(id,SEL,CGPoint))objc_msgSend)(container,sel_registerName("setBoundsOrigin:"),origin);
    if (getenv("LB_TRACE_FLOATING"))
        fprintf(stderr,"LB_FLOAT axis=%ld inset=%.2f clipX=%.2f origin=%.2f,%.2f\n",
            axis,inset,LBReadRect(clip,"bounds").origin.x,origin.x,origin.y);
}

// Onyx2D's built-in transparency stack contains full backing surfaces.
// Its endTransparencyLayer removes the user transform but retains backing
// scale. A surface is already in device pixels. Composite it (and its
// shadow) once in pixel space, preserving the caller's CTM and clipping.
// Ordinary draws and explicit CGLayer draws retain their transforms.
static IMP lbEndGroup,lbSurfaceDraw;
static void *(*lbGroupState)(id);
static void (*lbSetDeviceMatrix)(void *,LBMatrix);
static char lbCompositing;
static void LBEndGroup(id ctx,SEL cmd) {
    id previous=objc_getAssociatedObject(ctx,&lbCompositing);
    objc_setAssociatedObject(ctx,&lbCompositing,(id)&lbCompositing,OBJC_ASSOCIATION_ASSIGN);
    ((void(*)(id,SEL))lbEndGroup)(ctx,cmd);
    objc_setAssociatedObject(ctx,&lbCompositing,previous,OBJC_ASSOCIATION_ASSIGN);
}
// Adjacent image slices cover one row of a backing raster. Antialiasing
// each boundary independently leaves a translucent line even for two
// opaque tiles. Quantize shared interior edges using the same transform,
// keeping the outer bounds, clipping, and arbitrary image draws intact.
static LBRect LBAlignRasterSlice(id ctx, LBRect rect) {
    LBMatrix m=lbDeviceMatrix(ctx);
    if (!(m.a>1 && m.a!=2 && m.a<=4 && __builtin_fabs(m.a-__builtin_fabs(m.d))<0.2 &&
          __builtin_fabs(m.b)<1e-8 && __builtin_fabs(m.c)<1e-8)) return rect;
    double width=CGBitmapContextGetWidth((void*)ctx), height=CGBitmapContextGetHeight((void*)ctx);
    double y=m.d*rect.origin.y+m.ty;
    double endY=y+m.d*rect.size.height;
    if (!((__builtin_fabs(y)<1 && __builtin_fabs(endY-height)<1) ||
          (__builtin_fabs(endY)<1 && __builtin_fabs(y-height)<1))) return rect;
    double x=m.a*rect.origin.x+m.tx, end=x+m.a*rect.size.width;
    if (!(x>=0 && end<=width+1 && end-x>=1 && end-x<width-1)) return rect;
    double left=x>=1 ? __builtin_floor(x+0.5) : x;
    double right=end<=width-1 ? __builtin_floor(end+0.5) : end;
    if (left<right && (left!=x || right!=end)) {
        rect.origin.x=(left-m.tx)/m.a;
        rect.size.width=(right-left)/m.a;
    }
    return rect;
}
static void LBSurfaceDraw(id ctx,SEL cmd,id image,LBRect rect) {
    void (*draw)(id,SEL,id,LBRect)=(void*)lbSurfaceDraw;
    if (objc_getAssociatedObject(ctx,&lbCompositing)) {
        LBMatrix m=lbDeviceMatrix(ctx);
        if (__builtin_fabs(m.b)<1e-8 && __builtin_fabs(m.c)<1e-8 &&
            m.a>0 && m.d<0 && (__builtin_fabs(m.a-1)>1e-8 || __builtin_fabs(m.d+1)>1e-8)) {
            void *state=lbGroupState(ctx);
            // The layer covers the entire surface, even when the group's
            // bounding rect is small. Offsets in rect are shadow offsets.
            lbSetDeviceMatrix(state,(LBMatrix){1,0,0,-1,0,rect.size.height});
            draw(ctx,cmd,image,rect);
            lbSetDeviceMatrix(state,m);
            return;
        }
    }
    if (objc_getAssociatedObject(ctx,&lbCatalogTarget)) rect=LBAlignRasterSlice(ctx,rect);
    draw(ctx,cmd,image,rect);
}
static void LBInstallTransparency(void) {
    Class ctx=objc_getClass("O2Context_builtin");
    if (!ctx || !class_getInstanceMethod(ctx,sel_registerName("endTransparencyLayer")) ||
        !class_getInstanceMethod(ctx,sel_registerName("drawImage:inRect:"))) return;
    lbGroupState=dlsym(RTLD_DEFAULT,"O2ContextCurrentGState");
    lbSetDeviceMatrix=dlsym(RTLD_DEFAULT,"O2GStateSetDeviceSpaceCTM");
    lbDeviceMatrix=dlsym(RTLD_DEFAULT,"CGContextGetUserSpaceToDeviceSpaceTransform");
    if (!lbGroupState || !lbSetDeviceMatrix || !lbDeviceMatrix) return;
    LBHook(ctx,"drawImage:inRect:",(IMP)LBSurfaceDraw,&lbSurfaceDraw);
    LBHook(ctx,"endTransparencyLayer",(IMP)LBEndGroup,&lbEndGroup);
}

// O2ContextRestoreGState asks the bitmap renderer to rasterize the clip
// again, even if a nested draw changed only its transform or fill color.
// An opaque RGB expansion of a grayscale mask has no useful alpha
// variation. Recover its DeviceGray samples for clipping only. Preserve
// real image masks (inverse samples), colors, flat fills and actual alpha.
extern size_t CGImageGetWidth(void *),CGImageGetHeight(void *),CGImageGetBitsPerComponent(void *);
extern unsigned CGImageGetAlphaInfo(void *);
extern signed char CGImageIsMask(void *);
extern void *CGColorSpaceCreateDeviceGray(void);
static IMP lbInitClipMask;
typedef struct { unsigned char b,g,r,a; } LBMaskPixel;
static LBMaskPixel *(*lbMaskRead)(id,int,int,LBMaskPixel *,int);

// The installed x86_64 objc4 image exposes Protocol as a root class.
// CoreFoundation's __CFInitializeProtocolObjectMethods handles this case
// only on the legacy ABI. Use its strategy when NSObject is not inherited.
// Do not replace Protocol's own name, equality or hashing implementations.
static void LBInstallProtocolMethods(void) {
    Class protocol=objc_lookUpClass("Protocol"), base=objc_lookUpClass("NSObject");
    if (!protocol || !base || class_getSuperclass(protocol)) return;
    static const char *const names[]={
        "retain","release","autorelease","retainCount","zone","description","class","superclass",
        "respondsToSelector:","conformsToProtocol:","isKindOfClass:","isMemberOfClass:","isProxy",
        "performSelector:","performSelector:withObject:","performSelector:withObject:withObject:",
        "methodSignatureForSelector:","doesNotRecognizeSelector:","forwardInvocation:"
    };
    for (size_t i=0;i<sizeof(names)/sizeof(*names);++i) {
        SEL cmd=sel_registerName(names[i]);
        if (class_getInstanceMethod(protocol,cmd)) continue;
        Method method=class_getInstanceMethod(base,cmd);
        if (method) class_addMethod(protocol,cmd,method_getImplementation(method),method_getTypeEncoding(method));
    }
    Protocol *object=objc_getProtocol("NSObject");
    if (object && !class_conformsToProtocol(protocol,object)) class_addProtocol(protocol,object);
}

// The shipped one-bit readers expand all remaining pixels in a row even
// when the rasterizer requests a single sample. Install length-aware
// readers at image initialization for both grayscale images and masks.
extern size_t CGImageGetBytesPerRow(void *);
static IMP lbInitMonoImage;
static ptrdiff_t lbColorReaderOffset,lbAlphaReaderOffset,lbDirectLengthOffset,lbDecodeOffset;
static void *(*lbMonoAllocate)(void *,size_t);
static inline unsigned char LBMonoLevel(double x) {
    return !(x>0) ? 0 : x>=1 ? 255 : (unsigned char)(x*255+.5);
}
// Decode grayscale samples exactly once. O2Paint performs the mask
// inversion after resampling. A NULL decode is the identity mapping.
static inline void LBMonoLevels(id image,unsigned char levels[2]) {
    const double *d=*(const double **)((char *)image+lbDecodeOffset);
    levels[0]=d?LBMonoLevel(d[0]):0;
    levels[1]=d?LBMonoLevel(d[1]):255;
}
static const unsigned char *LBMonoRow(id image,int x,int y,int n) {
    if (x<0 || y<0 || n<=0 || (size_t)y>=CGImageGetHeight(image) ||
        (size_t)x+(size_t)n>CGImageGetWidth(image)) return NULL;
    size_t stride=CGImageGetBytesPerRow(image);
    if (!stride || ((size_t)x+n+7)/8>stride) return NULL;
    const unsigned char *bytes=((const unsigned char *(*)(id,SEL))objc_msgSend)(image,sel_registerName("directBytes"));
    size_t total=*(size_t *)((char *)image+lbDirectLengthOffset);
    return bytes && (size_t)y<total/stride ? bytes+(size_t)y*stride : NULL;
}
static LBMaskPixel *LBMonoColor(id image,int x,int y,LBMaskPixel *span,int n) {
    const unsigned char *row=LBMonoRow(image,x,y,n);
    if (!row || !span) return NULL;
    unsigned char levels[2]; LBMonoLevels(image,levels);
    for (int i=0;i<n;++i) {
        size_t k=(size_t)x+i;
        unsigned char g=levels[(row[k>>3]>>(7-(k&7)))&1];
        span[i]=(LBMaskPixel){g,g,g,255};
    }
    return NULL; // copied span, no direct pointer to provider pixels
}
static unsigned char *LBMonoAlpha(id image,int x,int y,unsigned char *span,int n) {
    const unsigned char *row=LBMonoRow(image,x,y,n);
    if (!row || !span) return NULL;
    unsigned char levels[2]; LBMonoLevels(image,levels);
    for (int i=0;i<n;++i) {
        size_t k=(size_t)x+i;
        span[i]=levels[(row[k>>3]>>(7-(k&7)))&1];
    }
    return NULL;
}
// O2Paint expects a positive DeviceGray coverage image for a soft mask.
// Quartz image-mask samples mean exclusion, whereas gray images mean coverage.
// Keep the original data provider and image immutable.
extern void *CGImageGetColorSpace(void *);
extern int CGColorSpaceGetModel(void *);
extern size_t CGImageGetBitsPerPixel(void *);
static IMP lbCopyMaskedImage;
static ptrdiff_t lbImageMaskOffset,lbPixelBitsOffset;
static id LBCopyMaskedImage(id image, SEL cmd, id mask) {
    if (!mask || CGImageIsMask(image) || !lbMaskRead ||
        *(id *)((char *)image+lbImageMaskOffset) || *(id *)((char *)mask+lbImageMaskOffset)) return nil;
    int inverse=CGImageIsMask(mask);
    if (!inverse && (CGImageGetAlphaInfo(mask)!=0 || !CGImageGetColorSpace(mask) ||
        CGColorSpaceGetModel(CGImageGetColorSpace(mask))!=0)) return nil;
    size_t w=CGImageGetWidth(mask),h=CGImageGetHeight(mask);
    if (!w || !h || w>INT_MAX || h>INT_MAX || w>SIZE_MAX/h) return nil;
    id coverage=mask;
    if (inverse) {
        void *gray=CGColorSpaceCreateDeviceGray();
        if (!gray) return nil;
        void *ctx=CGBitmapContextCreate(NULL,w,h,8,w,gray,0);
        CGColorSpaceRelease(gray);
        if (!ctx) return nil;
        unsigned char *data=CGBitmapContextGetData(ctx);
        size_t pitch=CGBitmapContextGetBytesPerRow(ctx);
        LBMaskPixel *row=calloc(w,sizeof(*row));
        if (!row || !data || pitch<w || h>SIZE_MAX/pitch) {
            free(row); CGContextRelease(ctx); return nil;
        }
        for (size_t y=0;y<h;y++) {
            const LBMaskPixel *p=lbMaskRead(mask,0,(int)y,row,(int)w);
            if (!p) p=row;
            for (size_t x=0;x<w;x++) data[pitch*y+x]=255-p[x].r;
        }
        free(row);
        coverage=(id)CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        if (!coverage) return nil;
    }
    id result=((id(*)(id,SEL,id))objc_msgSend)(image,sel_registerName("copyWithColorSpace:"),(id)CGImageGetColorSpace(image));
    if (result) ((void(*)(id,SEL,id))objc_msgSend)(result,sel_registerName("setMask:"),coverage);
    if (inverse) CGImageRelease(coverage);
    return result;
}

// A grayscale sample can reside in a padded pixel. Preserve its public
// stride, skip padding in both readers and apply the decode range once.
static void LBGraySpan(id image,int x,int y,int n,LBMaskPixel *color,unsigned char *alpha) {
    const unsigned char *row=LBMonoRow(image,x,y,n);
    size_t step=CGImageGetBitsPerPixel(image)/8;
    if (!row || !step || (size_t)x+n>CGImageGetBytesPerRow(image)/step) return;
    const double *d=*(const double **)((char *)image+lbDecodeOffset);
    for (int i=0;i<n;i++) {
        unsigned char v=row[((size_t)x+i)*step];
        if (d) v=LBMonoLevel(d[0]+(v/255.)*(d[1]-d[0]));
        if (color) color[i]=(LBMaskPixel){v,v,v,255};
        if (alpha) alpha[i]=v;
    }
}
static LBMaskPixel *LBGrayColor(id image,int x,int y,LBMaskPixel *span,int n) {
    LBGraySpan(image,x,y,n,span,NULL);
    return NULL;
}
static unsigned char *LBGrayAlpha(id image,int x,int y,unsigned char *span,int n) {
    LBGraySpan(image,x,y,n,NULL,span);
    return NULL;
}

typedef id (*LBImageInitializer)(id,SEL,size_t,size_t,size_t,size_t,size_t,id,unsigned,id,id,const double *,signed char,int);
static id LBMonoImage(id self,SEL sel,size_t w,size_t h,size_t bpc,size_t bpp,size_t stride,id space,
                      unsigned info,id decoder,id provider,const double *decode,signed char interpolate,int intent) {
    int gray=bpc==8 && !info && space && CGColorSpaceGetModel(space)==0;
    int padded=gray && bpp==32 && lbPixelBitsOffset && w<=stride/4;
    id image=((LBImageInitializer)lbInitMonoImage)(self,sel,w,h,bpc,padded?8:bpp,stride,space,info,decoder,provider,
                                                  decode,interpolate,intent);
    if (image && ((bpp==1 && bpc==1) || padded || (gray && bpp==8 && decode))) {
        if (padded) *(size_t *)((char *)image+lbPixelBitsOffset)=bpp;
        // O2Image dealloc owns _decode and calls NSZoneFree(NULL,...).
        // The input can be a temporary pair on the caller's stack.
        double **saved=(double **)((char *)image+lbDecodeOffset);
        if (decode && !*saved && lbMonoAllocate) {
            double *copy=lbMonoAllocate(NULL,2*sizeof(*copy));
            if (copy) { copy[0]=decode[0]; copy[1]=decode[1]; *saved=copy; }
        }
        *(LBMaskPixel *(**)(id,int,int,LBMaskPixel *,int))((char *)image+lbColorReaderOffset)=gray?LBGrayColor:LBMonoColor;
        *(unsigned char *(**)(id,int,int,unsigned char *,int))((char *)image+lbAlphaReaderOffset)=gray?LBGrayAlpha:LBMonoAlpha;
    }
    return image;
}
static void LBInstallMonoImage(void) {
    Class image=objc_getClass("O2Image");
    if (!image || lbInitMonoImage) return;
    Ivar color=class_getInstanceVariable(image,"_read_argb8u");
    Ivar alpha=class_getInstanceVariable(image,"_read_a8u");
    Ivar length=class_getInstanceVariable(image,"_directLength");
    Ivar decode=class_getInstanceVariable(image,"_decode");
    if (!color || !alpha || !length || !decode || !class_getInstanceMethod(image,sel_registerName("directBytes"))) return;
    lbColorReaderOffset=ivar_getOffset(color);
    lbAlphaReaderOffset=ivar_getOffset(alpha);
    lbDirectLengthOffset=ivar_getOffset(length);
    lbDecodeOffset=ivar_getOffset(decode);
    Ivar bits=class_getInstanceVariable(image,"_bitsPerPixel");
    Ivar mask=class_getInstanceVariable(image,"_mask");
    if (bits) lbPixelBitsOffset=ivar_getOffset(bits);
    if (mask && class_getInstanceMethod(image,sel_registerName("copyWithColorSpace:")) &&
        class_getInstanceMethod(image,sel_registerName("setMask:"))) {
        lbImageMaskOffset=ivar_getOffset(mask);
        LBHook(image,"copyWithMask:",(IMP)LBCopyMaskedImage,&lbCopyMaskedImage);
    }
    lbMonoAllocate=dlsym(RTLD_DEFAULT,"NSZoneMalloc");
    LBHook(image,"initWithWidth:height:bitsPerComponent:bitsPerPixel:bytesPerRow:colorSpace:bitmapInfo:decoder:provider:decode:interpolate:renderingIntent:",
           (IMP)LBMonoImage,&lbInitMonoImage);
}

static void *LBExpandedGray(id image) {
    if (!image || CGImageIsMask(image) || CGImageGetBitsPerComponent(image)!=8) return NULL;
    unsigned alpha=CGImageGetAlphaInfo(image);
    if (alpha<1 || alpha>4) return NULL;
    size_t w=CGImageGetWidth(image),h=CGImageGetHeight(image);
    if (!w || !h || w>INT_MAX || h>INT_MAX || w>SIZE_MAX/h) return NULL;
    LBMaskPixel *row=malloc(w*sizeof(*row));
    if (!row) return NULL;
    void *result=NULL,*ctx=NULL;
    unsigned char *data=NULL;
    size_t stride=0;
    int first=-1,varied=0;
    for (size_t y=0;y<h;y++) {
        const LBMaskPixel *pixels=lbMaskRead(image,0,(int)y,row,(int)w);
        if (!pixels) pixels=row;
        for (size_t x=0;x<w;x++) {
            LBMaskPixel p=pixels[x];
            if (p.a!=255 || p.r!=p.g || p.g!=p.b) goto done;
            if (first<0) first=p.r;
            if (p.r!=first) varied=1;
        }
        if (!ctx) {
            void *gray=CGColorSpaceCreateDeviceGray();
            if (!gray) goto done;
            ctx=CGBitmapContextCreate(NULL,w,h,8,w,gray,0);
            CGColorSpaceRelease(gray);
            if (!ctx || !(data=CGBitmapContextGetData(ctx))) goto done;
            stride=CGBitmapContextGetBytesPerRow(ctx);
        }
        for (size_t x=0;x<w;x++) data[y*stride+x]=pixels[x].r;
    }
    if (varied) result=CGBitmapContextCreateImage(ctx);
done:
    if (ctx) CGContextRelease(ctx);
    free(row);
    return result;
}
static id LBClipMaskInit(id phase,SEL cmd,id image,LBRect rect,LBMatrix matrix) {
    void *gray=LBExpandedGray(image);
    id result=((id(*)(id,SEL,id,LBRect,LBMatrix))lbInitClipMask)(phase,cmd,gray?(id)gray:image,rect,matrix);
    if (gray) CGImageRelease(gray);
    return result;
}

// O2ClipStateCreateCopy copies the array but shares its immutable path
// phases. Keep one snapshot per context, never a bitmap or a graphics state.
static IMP lbApplyClip,lbReallocateSurface;
static int (*lbPhaseType)(id);
static char lbLastClip;
static id (*lbPhaseObject)(id);
static signed char (*lbPathIsRect)(id,LBRect *);
static LBRect (*lbPathBounds)(id);
static id (*lbNewRectPath)(LBRect,const void *);
static void (*lbResetViewport)(id);
static void (*lbDevicePath)(id,id);
static int lbRectClips;

static int LBRectSuffix(id phases,long first,long count) {
    LBRect r;
    for (long i=first;i<count;i++) {
        id phase=LBAt(phases,i);
        if ((unsigned)lbPhaseType(phase)>=2 || !lbPathIsRect(lbPhaseObject(phase),&r)) return 0;
    }
    return 1;
}

// O2Context_builtin intersects its viewport with the integral bounds of
// each path, but only non-rectangular paths change the coverage mask.
// Reuse that mask if every phase up to its last contributor is identical.
// Never expand beyond the original prefix, including any earlier rectangles
// which limited the pixels initialized when the mask was first built.
static int LBUpdateViewport(id ctx,id phases,long count,id previous,long old,long common) {
    if (!lbRectClips || !common || !LBRectSuffix(previous,common,old) ||
        !LBRectSuffix(phases,common,count)) return 0;
    if (common<old) {
        lbResetViewport(ctx);
        for (long i=0;i<common;i++) {
            id path=lbPhaseObject(LBAt(phases,i));
            LBRect r;
            if (lbPathIsRect(path,&r)) lbDevicePath(ctx,path);
            else {
                id box=lbNewRectPath(lbPathBounds(path),NULL);
                if (!box || !lbPathIsRect(box,&r)) {
                    if (box) CGPathRelease((CGPathRef)box);
                    return 0;
                }
                lbDevicePath(ctx,box);
                CGPathRelease((CGPathRef)box);
            }
        }
    }
    for (long i=common;i<count;i++) lbDevicePath(ctx,lbPhaseObject(LBAt(phases,i)));
    return 1;
}

// R563: a path clip within another one (a picture with round corners in a list with round corners). The original built both masks anew for
// the inner clip, and that of the outer one once more, over all of it, when the inner one went: for every row of a list. A new path only
// lowers the mask within its own bounds. That part is kept, and put back when the stack is again what it was before.
typedef struct { long x,y,w,h; unsigned char bytes[]; } LBMaskPart;
static char lbMaskParts;    // an array: the stack of clips, the part of its mask that the next path changed, and so on
static void (*lbDevicePathEO)(id,id);
static unsigned char *(*lbSurfaceBytes)(id);
static unsigned long (*lbSurfaceRow)(id),(*lbSurfaceWidth)(id),(*lbSurfaceHeight)(id);
static ptrdiff_t lbMaskAt,lbViewAt[4];
static int lbKeepsMasks;

static int LBNarrowView(id ctx,id path) {
    LBRect r;
    if (lbPathIsRect(path,&r)) { lbDevicePath(ctx,path); return 1; }
    id box=lbNewRectPath(lbPathBounds(path),NULL);
    int is=box && lbPathIsRect(box,&r);
    if (is) lbDevicePath(ctx,box);
    if (box) CGPathRelease((CGPathRef)box);
    return is;
}
static id LBClipMask(id ctx) { return *(id *)((char *)ctx+lbMaskAt); }
static LBMaskPart *LBPart(id parts,long i) { return (LBMaskPart *)LBSend(LBAt(parts,2*i+1),"mutableBytes"); }
static void LBCopyPart(id mask,LBMaskPart *part,int back) {
    unsigned char *all=lbSurfaceBytes(mask); unsigned long row=lbSurfaceRow(mask);
    for (long y=0;y<part->h;y++) {
        unsigned char *a=all+(part->y+y)*row+part->x, *b=part->bytes+y*part->w;
        if (back) __builtin_memcpy(a,b,part->w); else __builtin_memcpy(b,a,part->w);
    }
}
static void LBForgetParts(id parts,long from) {
    for (long n=parts?LBInteger(parts,"count"):0;n>2*from;n--) LBSend(parts,"removeLastObject");
}
static int LBStepClip(id ctx,id phases,long count,long old,long common) {
    id mask=LBClipMask(ctx), parts=objc_getAssociatedObject(ctx,&lbMaskParts);
    if (!mask) return 0;
    long at=common==old?common:-1;  // so many phases are in the mask as it is
    for (long k=(parts?LBInteger(parts,"count"):0)/2-1;k>=0;k--) {
        id was=LBAt(parts,2*k);
        long n=LBInteger(was,"count"), c=0;
        while (c<n && c<count && LBAt(was,c)==LBAt(phases,c)) ++c;
        if (!LBRectSuffix(was,c,n) || (c<n && !LBRectSuffix(phases,c,count))) { if (at>=0) break; continue; }
        if (at>=0) break;
        for (long i=LBInteger(parts,"count")/2-1;i>=k;i--) LBCopyPart(mask,LBPart(parts,i),1);
        LBForgetParts(parts,k);
        lbResetViewport(ctx);
        for (long i=0;i<c;i++) if (!LBNarrowView(ctx,lbPhaseObject(LBAt(phases,i)))) return 0;
        at=c;
    }
    if (at<0) return 0;
    for (long i=at;i<count;i++) {
        id phase=LBAt(phases,i), path=lbPhaseObject(phase);
        LBRect r;
        if ((unsigned)lbPhaseType(phase)>=2) return 0;
        if (lbPathIsRect(path,&r)) { lbDevicePath(ctx,path); continue; }
        if (LBRectSuffix(phases,0,i)) return 0;     // (no mask to go on with)
        long kept=parts?LBInteger(parts,"count")/2:0;
        if (kept>=8 || !LBNarrowView(ctx,path)) return 0;
        long view[4];
        for (int j=0;j<4;j++) view[j]=*(int *)((char *)ctx+lbViewAt[j]);
        if (view[2]<=0 || view[3]<=0) view[0]=view[1]=view[2]=view[3]=0;
        if (view[0]<0 || view[1]<0 || view[0]+view[2]>(long)lbSurfaceWidth(mask) || view[1]+view[3]>(long)lbSurfaceHeight(mask)) return 0;
        id data=((id(*)(id,SEL,unsigned long))objc_msgSend)(LBSend((id)objc_getClass("NSMutableData"),"alloc"),sel_registerName("initWithLength:"),
                sizeof(LBMaskPart)+view[2]*view[3]);
        if (!data) return 0;
        LBMaskPart *part=(LBMaskPart *)LBSend(data,"mutableBytes");
        part->x=view[0]; part->y=view[1]; part->w=view[2]; part->h=view[3];
        LBCopyPart(mask,part,0);
        if (!parts) {
            parts=LBSend((id)objc_getClass("NSMutableArray"),"array");
            objc_setAssociatedObject(ctx,&lbMaskParts,parts,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        struct { unsigned long at,length; } first={0,(unsigned long)i};
        id before=((id(*)(id,SEL,__typeof__(first)))objc_msgSend)(phases,sel_registerName("subarrayWithRange:"),first);
        ((void(*)(id,SEL,id))objc_msgSend)(parts,sel_registerName("addObject:"),before);
        ((void(*)(id,SEL,id))objc_msgSend)(parts,sel_registerName("addObject:"),data);
        LBSend(data,"release");
        (lbPhaseType(phase)==1?lbDevicePathEO:lbDevicePath)(ctx,path);
    }
    return 1;
}
static void LBApplyClip(id ctx,SEL cmd,id state) {
    id phases=LBSend(state,"clipPhases");
    long count=LBInteger(phases,"count");
    id previous=objc_getAssociatedObject(ctx,&lbLastClip);
    long old=previous?LBInteger(previous,"count"):0, common=0;
    while (common<count && common<old && LBAt(phases,common)==LBAt(previous,common)) ++common;
    if (previous && common==old && common==count) return;
    int fast=LBUpdateViewport(ctx,phases,count,previous,old,common);
    if (!fast && lbKeepsMasks && previous) fast=LBStepClip(ctx,phases,count,old,common);
    if (!fast) {
        if (lbKeepsMasks) LBForgetParts(objc_getAssociatedObject(ctx,&lbMaskParts),0);
        ((void(*)(id,SEL,id))lbApplyClip)(ctx,cmd,state);
    }
    // Images used as clip masks can be mutable. A reset or a new stack
    // must discard the previous snapshot, even at the same nesting depth.
    int reusable=count>0;
    for (long i=0;i<count && reusable;++i)
        reusable=(unsigned)lbPhaseType(LBAt(phases,i))<2;
    if (previous || reusable)
        objc_setAssociatedObject(ctx,&lbLastClip,reusable ? phases : nil,OBJC_ASSOCIATION_COPY_NONATOMIC);
}
static void LBResizeSurface(id ctx,SEL cmd) {
    objc_setAssociatedObject(ctx,&lbLastClip,nil,OBJC_ASSOCIATION_ASSIGN);
    if (lbKeepsMasks) LBForgetParts(objc_getAssociatedObject(ctx,&lbMaskParts),0);
    ((void(*)(id,SEL))lbReallocateSurface)(ctx,cmd);
}
// O2Paint_image normally asks the source reader for one pixel at a time
// during nearest-neighbor scaling. Read a bounded contiguous range instead.
// Keep the original accumulation order: replacing repeated addition with a
// multiplication changes which side of a source pixel boundary we land on.
typedef int (*LBPointPainter)(id,int,int,LBMaskPixel *,int);
typedef id (*LBPaintInit)(id,SEL,id,id,int,id,int,LBMatrix,LBMatrix);
static IMP lbInitPointPaint;
static LBPointPainter lbOriginalPointPaint;
static ptrdiff_t lbPaintReader,lbPaintImage,lbPaintMask,lbPaintMatrix,lbMaskMatrix,lbPaintAlpha;
static void (*lbApplyPaintMask)(LBMaskPixel *,LBMaskPixel *,int);
static int LBPointMatrix(LBMatrix m) {
    return m.b==0 && m.c==0 && m.a>0 && m.a<=2 && __builtin_isfinite(m.d)
        && __builtin_isfinite(m.tx) && __builtin_isfinite(m.ty);
}
static int LBPointIndex(double x,int count) {
    return !(x>0) ? 0 : x>=count ? count-1 : (int)x;
}
static void LBPointRow(id image,LBMatrix m,int x,int y,LBMaskPixel *out,int n) {
    int width=(int)CGImageGetWidth(image),height=(int)CGImageGetHeight(image);
    int line=LBPointIndex((y+.5)*m.d+m.ty,height);
    double u=(x+.5)*m.a+m.tx;
    enum { batch=256 };
    unsigned short indexes[batch];
    LBMaskPixel row[batch*2+1]={{0}};
    while (n>0) {
        int count=n>batch ? batch : n;
        int first=LBPointIndex(u,width);
        for (int i=0;i<count;i++,u+=m.a)
            indexes[i]=(unsigned short)(LBPointIndex(u,width)-first);
        int size=indexes[count-1]+1;
        const LBMaskPixel *pixels=lbMaskRead(image,first,line,row,size);
        if (!pixels) pixels=row;
        for (int i=0;i<count;i++) out[i]=pixels[indexes[i]];
        out+=count;
        n-=count;
    }
}
static int LBBatchPointPaint(id paint,int x,int y,LBMaskPixel *out,int n) {
    char *p=(char *)paint;
    id mask=*(id *)(p+lbPaintMask);
    // Keep short runs, partial opacity and oversized masks on the stock path.
    if (n<12 || (mask && n>2048) || (float)*(double *)(p+lbPaintAlpha)<.999f)
        return __atomic_load_n(&lbOriginalPointPaint,__ATOMIC_ACQUIRE)(paint,x,y,out,n);
    LBPointRow(*(id *)(p+lbPaintImage),*(LBMatrix *)(p+lbPaintMatrix),x,y,out,n);
    if (mask) {
        LBMaskPixel samples[n];
        LBPointRow(mask,*(LBMatrix *)(p+lbMaskMatrix),x,y,samples,n);
        lbApplyPaintMask(out,samples,n);
    }
    return n;
}
static int LBPointSource(id image) {
    size_t w=CGImageGetWidth(image),h=CGImageGetHeight(image);
    return w && h && w<=INT_MAX && h<=INT_MAX;
}
static id LBPointPaintInit(id self,SEL sel,id image,id mask,int mode,id base,
                            int quality,LBMatrix m,LBMatrix mm) {
    id paint=((LBPaintInit)lbInitPointPaint)(self,sel,image,mask,mode,base,quality,m,mm);
    if (!paint || !image || mode!=0 || (quality!=0 && quality!=1) || !LBPointMatrix(m) ||
        (m.a==1 && __builtin_fabs(m.d)==1 && m.tx==__builtin_floor(m.tx) && m.ty==__builtin_floor(m.ty)) ||
        !LBPointSource(image) || (mask && (!LBPointMatrix(mm) || !LBPointSource(mask)))) return paint;
    LBPointPainter *reader=(LBPointPainter *)((char *)paint+lbPaintReader);
    if (!*reader) return paint;
    LBPointPainter original=__atomic_load_n(&lbOriginalPointPaint,__ATOMIC_ACQUIRE);
    if ((!original && __atomic_compare_exchange_n(&lbOriginalPointPaint,&original,*reader,0,
                                                  __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)) || original==*reader)
        *reader=LBBatchPointPaint;
    return paint;
}
static void LBInstallPointPaint(void) {
    Class paint=objc_getClass("O2Paint_image");
    if (!paint || !lbMaskRead || lbInitPointPaint) return;
    lbApplyPaintMask=dlsym(RTLD_DEFAULT,"O2PaintApplyMaskSpan");
    if (!lbApplyPaintMask) return;
    struct { const char *name; ptrdiff_t *offset; } fields[]={
        {"_paint_largb8u_PRE",&lbPaintReader},{"_image",&lbPaintImage},{"_mask",&lbPaintMask},
        {"m_surfaceToPaintMatrix",&lbPaintMatrix},{"_surfaceToMask",&lbMaskMatrix},{"_alpha",&lbPaintAlpha}
    };
    for (size_t i=0;i<sizeof(fields)/sizeof(fields[0]);i++) {
        Ivar iv=class_getInstanceVariable(paint,fields[i].name);
        if (!iv) return;
        if (fields[i].offset==&lbPaintAlpha && ivar_getTypeEncoding(iv)[0]!='d') return;
        *fields[i].offset=ivar_getOffset(iv);
    }
    LBHook(paint,"initWithImage:mask:mode:paint:interpolationQuality:surfaceToImage:surfaceToMask:",
           (IMP)LBPointPaintInit,&lbInitPointPaint);
}

static void LBInstallClipReuse(void) {
    LBInstallMonoImage();
    lbMaskRead=dlsym(RTLD_DEFAULT,"O2Image_read_argb8u");
    LBInstallPointPaint();
    if (lbMaskRead) LBHook(objc_getClass("O2ClipPhase"),"initWithMask:rect:transform:",(IMP)LBClipMaskInit,&lbInitClipMask);
    Class ctx=objc_getClass("O2Context_builtin");
    lbPhaseType=dlsym(RTLD_DEFAULT,"O2ClipPhasePhaseType");
    if (!ctx || !lbPhaseType || !class_getInstanceMethod(ctx,sel_registerName("reallocateForSurface")) ||
        !class_getInstanceMethod(objc_getClass("O2ClipState"),sel_registerName("clipPhases"))) return;
    lbPhaseObject=dlsym(RTLD_DEFAULT,"O2ClipPhaseObject");
    lbPathIsRect=dlsym(RTLD_DEFAULT,"O2PathIsRect");
    lbPathBounds=dlsym(RTLD_DEFAULT,"O2PathGetBoundingBox");
    lbNewRectPath=dlsym(RTLD_DEFAULT,"O2PathCreateWithRect");
    lbResetViewport=dlsym(RTLD_DEFAULT,"O2ContextDeviceClipReset_builtin");
    lbDevicePath=dlsym(RTLD_DEFAULT,"O2ContextDeviceClipToNonZeroPath_builtin");
    lbRectClips=lbPhaseObject && lbPathIsRect && lbPathBounds && lbNewRectPath && lbResetViewport && lbDevicePath;
    lbDevicePathEO=dlsym(RTLD_DEFAULT,"O2ContextDeviceClipToEvenOddPath_builtin");
    lbSurfaceBytes=dlsym(RTLD_DEFAULT,"O2SurfaceGetPixelBytes"); lbSurfaceRow=dlsym(RTLD_DEFAULT,"O2SurfaceGetBytesPerRow");
    lbSurfaceWidth=dlsym(RTLD_DEFAULT,"O2ImageGetWidth"); lbSurfaceHeight=dlsym(RTLD_DEFAULT,"O2ImageGetHeight");
    static const char *const place[]={"_vpx","_vpy","_vpwidth","_vpheight"};
    Ivar mask=class_getInstanceVariable(ctx,"_clipMask");
    lbKeepsMasks=lbRectClips && lbDevicePathEO && lbSurfaceBytes && lbSurfaceRow && lbSurfaceWidth && lbSurfaceHeight && mask && !getenv("LB_NO_KEPT_MASKS");
    if (mask) lbMaskAt=ivar_getOffset(mask);
    for (int i=0;i<4;i++) {
        Ivar v=class_getInstanceVariable(ctx,place[i]);
        const char *type=v?ivar_getTypeEncoding(v):NULL;
        if (!type || type[0]!='i') lbKeepsMasks=0; else lbViewAt[i]=ivar_getOffset(v);
    }
    if (getenv("LB_TRACE_COMPAT")) fprintf(stderr,"LB_CLIP keeps masks %d\n",lbKeepsMasks);
    LBHook(ctx,"reallocateForSurface",(IMP)LBResizeSurface,&lbReallocateSurface);
    LBHook(ctx,"clipToState:",(IMP)LBApplyClip,&lbApplyClip);
}

// Cocotron sets the parent before _setWindow:, but only inserts the
// child into subviews when window callbacks return. A callback can resize
// the parent during that interval. Replay the missed autoresize exactly
// once, before insertion, unless a callback has already laid out the child.
static IMP lbMoveWindow;
static void LBMoveWindow(id child,SEL cmd,id window) {
    id parent=window ? LBSend(child,"superview") : nil;
    long mask=parent ? LBInteger(child,"autoresizingMask") : 0;
    int pending=mask && (signed char)LBInteger(parent,"autoresizesSubviews");
    LBRect before={0},frame={0};
    if (pending) {
        before=LBReadRect(parent,"bounds");
        frame=LBFrame(child);
    }
    ((void(*)(id,SEL,id))lbMoveWindow)(child,cmd,window);
    if (!pending || LBSend(child,"superview")!=parent || LBSend(child,"window")!=window) return;
    LBRect after=LBReadRect(parent,"bounds");
    if (before.size.width==after.size.width && before.size.height==after.size.height) return;
    if (mask!=LBInteger(child,"autoresizingMask") || !(signed char)LBInteger(parent,"autoresizesSubviews")) return;
    LBRect now=LBFrame(child);
    if (now.origin.x!=frame.origin.x || now.origin.y!=frame.origin.y ||
        now.size.width!=frame.size.width || now.size.height!=frame.size.height) return;
    id children=LBSend(parent,"subviews");
    if (((unsigned long(*)(id,SEL,id))objc_msgSend)(children,sel_registerName("indexOfObjectIdenticalTo:"),child)
        < (unsigned long)LBInteger(children,"count")) return;
    ((void(*)(id,SEL,LBSize))objc_msgSend)(child,sel_registerName("resizeWithOldSuperviewSize:"),before.size);
}

// Paragraph attributes apply to complete paragraphs. A change of font
// in the middle of a label must not reset its alignment or indentation.
typedef struct { unsigned long location,length; } LBTextRange;
static IMP lbFixParagraph;
static id *lbParagraphKey;
static LBTextRange LBParagraphRange(id text, LBTextRange range) {
    return ((LBTextRange(*)(id,SEL,LBTextRange))objc_msgSend)(text,
        sel_registerName("paragraphRangeForRange:"),range);
}
static id LBParagraphAt(id string,id key,unsigned long index,LBTextRange *run) {
    return ((id(*)(id,SEL,id,unsigned long,LBTextRange*))objc_msgSend)(string,
        sel_registerName("attribute:atIndex:effectiveRange:"),key,index,run);
}
static void LBFixParagraph(id string, SEL cmd, LBTextRange range) {
    unsigned long n=LBInteger(string,"length");
    id text=LBSend(string,"string");
    if (range.location>n || range.length>n-range.location) {
        // Delegate range validation to NSString, including overflow.
        ((id(*)(id,SEL,LBTextRange))objc_msgSend)(text,sel_registerName("substringWithRange:"),range);
        return;
    }
    if (!range.length || n<2) return;
    id key=lbParagraphKey ? *lbParagraphKey : LBColorString("NSParagraphStyle");
    unsigned long i=range.location,end=i+range.length;
    LBTextRange run={0};
    id style=LBParagraphAt(string,key,i,&run);
    if (!run.location && run.length==n) return;
    while (i<end) {
        LBTextRange paragraph=LBParagraphRange(text,(LBTextRange){i,1});
        unsigned long next=paragraph.location+paragraph.length;
        if (next<=i || next>n) break;
        unsigned long pos=paragraph.location;
        style=LBParagraphAt(string,key,pos,&run);
        int changed=0;
        while (run.location+run.length<next) {
            unsigned long after=run.location+run.length;
            if (after<=pos) break;
            pos=after;
            id other=LBParagraphAt(string,key,pos,&run);
            if (!style && other) { style=other; changed=1; break; }
            if (style && style!=other &&
                !((signed char(*)(id,SEL,id))objc_msgSend)(style,sel_registerName("isEqual:"),other)) {
                changed=1;
                break;
            }
        }
        if (changed)
            ((void(*)(id,SEL,id,id,LBTextRange))objc_msgSend)(string,
                sel_registerName("addAttribute:value:range:"),key,style,paragraph);
        i=next;
    }
}

// Cocotron's initializer constrains every window to mainScreen, even when
// the supplied content rect is on a different display. Resolve the intended
// display in AppKit points before creating the platform window. Match
// -[NSWindow screen] (largest intersection), retaining the default on ties.
static IMP lbInitWindow,lbSetWindowFrame,lbWindowFrame;
static double LBOverlap(double x,double w,double a,double b) {
    double left=x>a?x:a, right=x+w<a+b?x+w:a+b;
    return right>left?right-left:0;
}
static double LBScreenArea(LBRect r,LBRect d) {
    return LBOverlap(r.origin.x,r.size.width,d.origin.x,d.size.width)*
           LBOverlap(r.origin.y,r.size.height,d.origin.y,d.size.height);
}
static id LBInitWindow(id obj,SEL cmd,LBRect content,unsigned long style,unsigned long backing,signed char defer) {
    id window=((id(*)(id,SEL,LBRect,unsigned long,unsigned long,signed char))lbInitWindow)
        (obj,cmd,content,style,backing,defer);
    if (!window || content.size.width<=0 || content.size.height<=0) return window;
    id screens=LBSend((id)objc_getClass("NSScreen"),"screens");
    long count=LBInteger(screens,"count");
    if (count<2) return window;
    id main=LBSend((id)objc_getClass("NSScreen"),"mainScreen"), target=main;
    double best=main?LBScreenArea(content,LBFrame(main)):0;
    for (long i=0;i<count;i++) {
        id screen=LBAt(screens,i);
        double area=LBScreenArea(content,LBFrame(screen));
        if (area>best) { target=screen; best=area; }
    }
    if (target==main) return window;
    // Use the base instance methods during initialization so subclass
    // geometry overrides cannot run before their initializer has returned.
    LBRect current=((LBRect(*)(id,SEL))lbWindowFrame)(window,sel_registerName("frame"));
    LBRect wanted;
    ((void(*)(LBRect*,id,SEL,LBRect,unsigned long))objc_msgSend_stret)(&wanted,
        (id)object_getClass(window),sel_registerName("frameRectForContentRect:styleMask:"),content,style);
    if (wanted.size.width!=current.size.width || wanted.size.height!=current.size.height) return window;
    LBRect work=LBReadRect(target,"visibleFrame");
    double right=work.origin.x+work.size.width-wanted.size.width;
    double top=work.origin.y+work.size.height-wanted.size.height;
    if (wanted.origin.x>right) wanted.origin.x=right;
    if (wanted.origin.x<work.origin.x) wanted.origin.x=work.origin.x;
    if (wanted.origin.y<work.origin.y) wanted.origin.y=work.origin.y;
    if (wanted.origin.y>top) wanted.origin.y=top;
    if (wanted.origin.x!=current.origin.x || wanted.origin.y!=current.origin.y)
        ((void(*)(id,SEL,LBRect,signed char,signed char))lbSetWindowFrame)
            (window,sel_registerName("setFrame:display:animate:"),wanted,0,0);
    return window;
}

static void LBInstallTableAndTracking(Class cell) {
    if (!lbFixParagraph) lbParagraphKey=dlsym(RTLD_DEFAULT,"NSParagraphStyleAttributeName");
    LBHook(objc_getClass("NSMutableAttributedString"),"fixParagraphStyleAttributeInRange:",(IMP)LBFixParagraph,&lbFixParagraph);

    LBHook(objc_getClass("NSView"),"_setWindow:",(IMP)LBMoveWindow,&lbMoveWindow);
    LBInstallProtocolMethods();
    Class windowClass=objc_getClass("NSWindow");
    if (windowClass && !lbInitWindow) {
        lbSetWindowFrame=method_getImplementation(class_getInstanceMethod(windowClass,sel_registerName("setFrame:display:animate:")));
        lbWindowFrame=method_getImplementation(class_getInstanceMethod(windowClass,sel_registerName("frame")));
        if (lbSetWindowFrame && lbWindowFrame)
            LBHook(windowClass,"initWithContentRect:styleMask:backing:defer:",(IMP)LBInitWindow,&lbInitWindow);
    }
    LBInstallClipReuse();
    LBInstallTransparency();
    LBHook(objc_getClass("NSButtonCell"),"drawImage:withFrame:inView:",(IMP)LBControlImage,&lbButtonImage);
    Class image=objc_getClass("NSImage");
    if (class_getInstanceMethod(image,sel_registerName("bestRepresentationForRect:context:hints:")))
        LBHook(image,"_bestUncachedFallbackCachedRepresentationForDevice:size:",(IMP)LBImageRepForSize,&lbImageRep);
    if (lbImageRep)
        LBHook(image,"_drawPlainInRect:fromRect:operation:fraction:",(IMP)LBPlainImage,&lbPlainImage);
    LBHook(image,"representations",(IMP)LBCatalogReps,&lbCatalogReps);
    LBHook(image,"size",(IMP)LBCatalogSize,&lbCatalogSize);
    LBHook(objc_getClass("CALayer"),"display",(IMP)LBDisplayCatalog,&lbDisplayCatalog);
    if (lbDeviceMatrix && !lbInitRaster && !pthread_key_create(&lbRasterKey,LBRasterDestroy))
        LBHook(objc_getClass("O2BitmapContext"),
            "initWithBytes:width:height:bitsPerComponent:bytesPerRow:colorSpace:bitmapInfo:releaseCallback:releaseInfo:",
            (IMP)LBInitRaster,&lbInitRaster);
    if (!lbLayerContent) lbResizeGravity=dlsym(RTLD_DEFAULT,"kCAGravityResize");
    if (class_getInstanceMethod(objc_getClass("NSBitmapImageRep"),sel_registerName("CGImage")) &&
        class_getInstanceMethod(image,sel_registerName("capInsets")))
        LBHook(objc_getClass("CALayer"),"_contentsForRendering:",(IMP)LBLayerContent,&lbLayerContent);
    LBHook(objc_getClass("NSPopUpButtonCell"),"drawTitle:withFrame:inView:",(IMP)LBPopupTitle,&lbPopupDraw);
    if (class_getInstanceMethod(objc_getClass("NSView"),sel_registerName("_viewDrawingBecomesLayerContents")))
        LBHook(objc_getClass("NSControl"),"drawRect:",(IMP)LBDrawControl,&lbControlDraw);
    Class win=objc_getClass("NSWindow");
    if (class_getInstanceMethod(win,sel_registerName("disableFlushWindow")) &&
        class_getInstanceMethod(win,sel_registerName("enableFlushWindow")) &&
        class_getInstanceMethod(win,sel_registerName("isFlushWindowDisabled"))) {
        lbPlainLayer=objc_getClass("CALayer");
        LBHook(objc_getClass("NSView"),"_createLayersInTreeIfNeeded",(IMP)LBCreateLayers,&lbCreateLayers);
        LBHook(objc_getClass("NSView"),"_viewDrawingBecomesLayerContents",(IMP)LBViewPublishes,&lbViewPublishes);
        LBHook(win,"platformWindowDidInvalidateCGContext:",(IMP)LBInvalidateWindowContext,&lbInvalidateWindowContext);
        LBHook(win,"disableFlushWindow",(IMP)LBChangeFlush,&lbDisableFlush);
        LBHook(win,"enableFlushWindow",(IMP)LBChangeFlush,&lbEnableFlush);
        LBHook(win,"isFlushWindowDisabled",(IMP)LBFlushDisabled,&lbFlushDisabled);
    }
    Class ctx=objc_getClass("CALayerContext");
    if (class_getInstanceMethod(ctx,sel_registerName("layer")))
        LBHook(ctx,"timer:",(IMP)LBLayerTimer,&lbLayerTimer);
    LBHook(objc_getClass("NSSlider"),"keyDown:",(IMP)LBSliderKey,&lbSliderKey);
    LBHook(objc_getClass("CATextLayer"),"drawInContext:",(IMP)LBDrawTextLayer,&lbTextDraw);
    if (!class_getInstanceMethod(cell,sel_registerName("mouseDownFlags"))) {
        LBHook(cell,"trackMouse:inRect:ofView:untilMouseUp:",(IMP)LBTrackMouse,&lbTrackMouse);
        if (lbTrackMouse) LBAdd(cell,"mouseDownFlags",(IMP)LBMouseDownFlags,"q16@0:8");
    }
    Class clip = objc_getClass("NSClipView");
    Class scroll=objc_getClass("NSScrollView");
    if (class_getInstanceMethod(clip,sel_registerName("contentInsets")) &&
        class_getInstanceMethod(scroll,sel_registerName("_syncFloatingContainer:forAxis:"))) {
        LBHook(clip,"setContentInsets:",(IMP)LBSetClipInsets,&lbSetClipInsets);
        if (class_getInstanceMethod(scroll,sel_registerName("_motionMoveTo:"))) {
            LBHook(clip,"visibleRect",(IMP)LBClipVisible,&lbClipVisible);
            LBHook(scroll,"_motionMoveTo:",(IMP)LBMotionMove,&lbMotionMove);
        }
        LBHook(scroll,"_syncFloatingContainer:forAxis:",(IMP)LBSyncFloating,&lbSyncFloating);
    }
    if (clip && !getenv("LB_DISABLE_LAYER_SCROLL") &&
        class_getInstanceMethod(clip,sel_registerName("_hasOnlyPartialInvalidRects")) &&
        class_getInstanceMethod(clip,sel_registerName("_clipInvalidRectsToRect:"))) {
        LBHook(clip,"setNeedsDisplay:",(IMP)LBClipInvalidate,&lbClipInvalidate);
        LBHook(clip,"scrollToPoint:",(IMP)LBScroll,&lbClipScroll);
    }
    Class table = objc_getClass("NSTableView");
    if (!table || !class_getInstanceMethod(table,sel_registerName("_delegateCellViewForTableColumn:row:"))) return;
    if (class_getInstanceMethod(table,sel_registerName("_effectiveRowHeight")) &&
        class_getInstanceMethod(table,sel_registerName("_widthOfRows"))) {
        LBHook(table,"rectOfRow:",(IMP)LBRowRect,&lbRowRect);
        LBHook(table,"_spacedFrameOfCellAtColumn:row:",(IMP)LBSpacedCell,&lbSpacedCell);
        LBHook(table,"rowsInRect:",(IMP)LBRowsInRect,&lbRowsInRect);
        LBHook(table,"rowAtPoint:",(IMP)LBRowAtPoint,&lbRowAtPoint);
    }
    LBHook(table,"_delegateCellViewForTableColumn:row:",(IMP)LBMakeCell,&lbMakeCell);
    LBHook(table,"_delegateRowViewForRow:",(IMP)LBMakeRow,&lbMakeRow);
    LBHook(table,"_isGroupRow:",(IMP)LBGroupRow,&lbGroupRow);
    LBHook(table,"_delegateMakesCellViews",(IMP)LBMakesViews,&lbMakesViews);
}

// Cocotron's segment drawing paths read the item directly. Keep each
// alternate image with its item so reducing the segment count releases it.
// The public imageForSegment: accessor still returns the normal image.
static char lbSegmentAlternateKey;
static IMP lbItemImage, lbCellImage;
static id LBSegmentItem(id cell, long index) {
    Ivar items = class_getInstanceVariable(object_getClass(cell), "_segments");
    return LBAt(object_getIvar(cell,items),index);
}
static id LBSegmentAlternate(id cell, SEL cmd, long index) {
    return objc_getAssociatedObject(LBSegmentItem(cell,index),&lbSegmentAlternateKey);
}
static void LBSetSegmentAlternate(id cell, SEL cmd, id image, long index) {
    id item = LBSegmentItem(cell,index);
    if (objc_getAssociatedObject(item,&lbSegmentAlternateKey) == image) return;
    objc_setAssociatedObject(item,&lbSegmentAlternateKey,image,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id view = LBSend(cell,"controlView");
    if (view) ((void(*)(id,SEL,signed char))objc_msgSend)(view,sel_registerName("setNeedsDisplay:"),1);
}
static id LBSegmentDisplayImage(id item, SEL cmd) {
    id image = objc_getAssociatedObject(item,&lbSegmentAlternateKey);
    if (image && ((signed char(*)(id,SEL))objc_msgSend)(item,sel_registerName("isSelected"))) return image;
    return ((id(*)(id,SEL))lbItemImage)(item,cmd);
}
static id LBSegmentNormalImage(id cell, SEL cmd, long index) {
    return ((id(*)(id,SEL))lbItemImage)(LBSegmentItem(cell,index),sel_registerName("image"));
}
static void LBInstallSegmentImages(void) {
    Class cell = objc_getClass("NSSegmentedCell"), item = objc_getClass("NSSegmentItem");
    if (!cell || !item || !class_getInstanceVariable(cell,"_segments") ||
        !class_getInstanceMethod(item,sel_registerName("image")) ||
        !class_getInstanceMethod(cell,sel_registerName("imageForSegment:")) ||
        class_getInstanceMethod(cell,sel_registerName("setAlternateImage:forSegment:"))) return;
    LBHook(item,"image",(IMP)LBSegmentDisplayImage,&lbItemImage);
    LBHook(cell,"imageForSegment:",(IMP)LBSegmentNormalImage,&lbCellImage);
    LBAdd(cell,"alternateImageForSegment:",(IMP)LBSegmentAlternate,"@24@0:8q16");
    LBAdd(cell,"setAlternateImage:forSegment:",(IMP)LBSetSegmentAlternate,"v32@0:8@16q24");
}

#include "lb_dpi.h"

#ifdef LB_BUILD_WINDOW_FIT
extern void LBWindowFit(id, SEL);
static IMP lbOriginalFit;
#endif

// NSAlertPanel measures an unstyled string before it makes its selectable
// text field. Use the actual wrapping cell at the final width. Keep the
// button row fixed and align the icon with the top of the message.
static IMP lbInitAlert;
static id LBInitAlert(id self, SEL cmd, id title, id message, id primary,
                      id alternate, id other, signed char sheet) {
    id panel=((id(*)(id,SEL,id,id,id,id,id,signed char))lbInitAlert)(
        self,cmd,title,message,primary,alternate,other,sheet);
    if (!panel) return nil;
    id content=LBSend(panel,"contentView"), views=LBSend(content,"subviews");
    id field=nil, icon=nil;
    for (long i=0,n=LBInteger(views,"count");i<n;i++) {
        id view=LBAt(views,i);
        if (((signed char(*)(id,SEL,Class))objc_msgSend)(view,sel_registerName("isKindOfClass:"),objc_getClass("NSTextField"))) field=view;
        if (((signed char(*)(id,SEL,Class))objc_msgSend)(view,sel_registerName("isKindOfClass:"),objc_getClass("NSImageView"))) icon=view;
    }
    if (!field) return panel;
    ((void(*)(id,SEL,signed char))objc_msgSend)(field,sel_registerName("setDrawsBackground:"),0);
    LBRect frame=LBFrame(field), room=frame;
    LBSize size=LBReadRect(content,"bounds").size;
    // Reuse horizontal slack on short messages when buttons set panel width.
    double margin=icon ? LBFrame(icon).origin.x : frame.origin.x;
    double width=size.width-frame.origin.x-margin;
    if (width>frame.size.width) frame.size.width=width;
    room.size.width=frame.size.width;
    room.size.height=480; // same bound used by NSAlertPanel
    LBSize fit=((LBSize(*)(id,SEL,LBRect))objc_msgSend)(LBSend(field,"cell"),
        sel_registerName("cellSizeForBounds:"),room);
    double grow=__builtin_ceil(fit.height)-frame.size.height;
    if (grow>0) {
        size.height+=grow;
        ((void(*)(id,SEL,LBSize))objc_msgSend)(panel,sel_registerName("setContentSize:"),size);
        frame.size.height+=grow;
        if (icon) {
            LBRect image=LBFrame(icon);
            image.origin.y=frame.origin.y+frame.size.height-image.size.height;
            ((void(*)(id,SEL,LBRect))objc_msgSend)(icon,sel_registerName("setFrame:"),image);
        }
    }
    ((void(*)(id,SEL,LBRect))objc_msgSend)(field,sel_registerName("setFrame:"),frame);
    return panel;
}

// A document can clear its public modification date after reading. Keep
// its last known baseline for the same URL only. Cocotron compares its
// backing field directly, so a nil timestamp otherwise conflicts with
// every existing file. Never use a fresh stat as a substitute baseline.
static IMP lbDocURL, lbDocDate, lbDocSave;
static char lbPriorDocDate;
static void LBDocSetURL(id self,SEL sel,id url) {
    objc_setAssociatedObject(self,&lbPriorDocDate,nil,OBJC_ASSOCIATION_ASSIGN);
    ((void(*)(id,SEL,id))lbDocURL)(self,sel,url);
}
static void LBDocSetDate(id self,SEL sel,id date) {
    id previous = date ? nil : LBSend(self,"fileModificationDate");
    if (date || previous)
        objc_setAssociatedObject(self,&lbPriorDocDate,previous,OBJC_ASSOCIATION_COPY_NONATOMIC);
    ((void(*)(id,SEL,id))lbDocDate)(self,sel,date);
}
static void LBDocSave(id self,SEL sel,id delegate,SEL callback,void *context) {
    id previous = objc_getAssociatedObject(self,&lbPriorDocDate);
    if (previous && !LBSend(self,"fileModificationDate"))
        ((void(*)(id,SEL,id))lbDocDate)(self,sel_registerName("setFileModificationDate:"),previous);
    ((void(*)(id,SEL,id,SEL,void*))lbDocSave)(self,sel,delegate,callback,context);
}
static int LBInstall(void) {
    Class bezier = objc_getClass("NSBezierPath"), cell = objc_getClass("NSCell");
    if (bezier == Nil || cell == Nil) return 0;
    // Compiled view-based NSTableColumns can still carry an IBCustomCell
    // as their data cell. Its archive declares NSCell as the superclass and
    // uses NSCell's keyed flags and controlView. Preserve its class identity
    // and inherited coding/copying instead of losing the object in UINibDecoder.
    if (!objc_lookUpClass("IBCustomCell")) {
        Class custom = objc_allocateClassPair(cell, "IBCustomCell", 0);
        if (custom) objc_registerClassPair(custom);
    }
#ifdef LB_BUILD_WINDOW_FIT
    if (!lbOriginalFit && getenv("LB_TEST_PRUNED_FIT"))
        LBHook(objc_getClass("NSWindow"),"_fitContentSizeToConstraints",(IMP)LBWindowFit,&lbOriginalFit);
#endif
    LBHook(objc_getClass("NSAlertPanel"),"initWithTitle:message:defaultButton:alternateButton:otherButton:sheet:",(IMP)LBInitAlert,&lbInitAlert);
    // Keep the experiment isolated until real project reloads pass.
    if (getenv("LB_TEST_DOCUMENT_DATE")) {
        Class doc=objc_getClass("NSDocument");
        LBHook(doc,"setFileURL:",(IMP)LBDocSetURL,&lbDocURL);
        LBHook(doc,"setFileModificationDate:",(IMP)LBDocSetDate,&lbDocDate);
        LBHook(doc,"saveDocumentWithDelegate:didSaveSelector:contextInfo:",(IMP)LBDocSave,&lbDocSave);
    }
    LBInstallDpi();
    LBInstallSegmentImages();
    Class dict = objc_getClass("NSDictionary");
    if (dict && !class_getInstanceMethod(dict, sel_registerName("integerForKey:")))
        LBAdd(dict, "integerForKey:", (IMP)LBIntegerForKey, "q24@0:8@16");
    Class container = objc_getClass("NSTextContainer");
    if (container && !class_getInstanceMethod(container, sel_registerName("lineBreakMode")) &&
        !class_getInstanceMethod(container, sel_registerName("setLineBreakMode:"))) {
        LBAdd(container, "lineBreakMode", (IMP)LBContainerRead, "q16@0:8");
        LBAdd(container, "setLineBreakMode:", (IMP)LBContainerWrite, "v24@0:8q16");
    }
    if (container && !class_getInstanceMethod(container, sel_registerName("maximumNumberOfLines")) &&
        !class_getInstanceMethod(container, sel_registerName("setMaximumNumberOfLines:"))) {
        LBAdd(container, "maximumNumberOfLines", (IMP)LBContainerRead, "Q16@0:8");
        LBAdd(container, "setMaximumNumberOfLines:", (IMP)LBContainerWrite, "v24@0:8Q16");
    }
    LBAdd(bezier, "CGPath", (IMP) LBBezierPathCGPath, "^{CGPath=}16@0:8");
    if (class_getInstanceMethod(cell, sel_registerName("importsGraphics")) == NULL) {
        Method allow = class_getInstanceMethod(cell, sel_registerName("setAllowsEditingTextAttributes:"));
        if (allow != NULL) {
            gCellSetAllowsEditing = method_getImplementation(allow);
            class_replaceMethod(cell, sel_registerName("setAllowsEditingTextAttributes:"), (IMP) LBCellSetAllowsEditingTextAttributes,
                                method_getTypeEncoding(allow));
        }
        LBAdd(cell, "importsGraphics", (IMP) LBCellImportsGraphics, "c16@0:8");
        LBAdd(cell, "setImportsGraphics:", (IMP) LBCellSetImportsGraphics, "v20@0:8c16");
    }
    Class toolbar = objc_getClass("NSToolbar");
    if (toolbar != Nil && class_getInstanceMethod(toolbar, sel_registerName("_insertItem:atIndex:")) != NULL)
        LBAdd(toolbar, "setItemIdentifiers:", (IMP) LBToolbarSetItemIdentifiers, "v24@0:8@16");
    Class matrix = objc_getClass("NSMatrix"), slider = objc_getClass("NSSlider");
    if (matrix != Nil && class_getInstanceMethod(matrix, sel_registerName("insertRow:withCells:")) != NULL)
        LBAdd(matrix, "addRowWithCells:", (IMP) LBMatrixAddRowWithCells, "v24@0:8@16");
    if (matrix != Nil && class_getInstanceMethod(matrix, sel_registerName("insertColumn:withCells:")) != NULL)
        LBAdd(matrix, "addColumnWithCells:", (IMP) LBMatrixAddColumnWithCells, "v24@0:8@16");
    if (slider != Nil) {
        LBAdd(slider, "trackFillColor", (IMP) LBSliderTrackFillColor, "@16@0:8");
        LBAdd(slider, "setTrackFillColor:", (IMP) LBSliderSetTrackFillColor, "v24@0:8@16");
    }
    LBInstallTableAndTracking(cell);
    LBInstallMask();
    LBInstallToolbarPaint();
    Class tbItem = objc_getClass("NSToolbarItem");
    if (tbItem && !originalToolbarSize) {
        Method m = class_getInstanceMethod(tbItem, sel_registerName("_viewSize"));
        if (m) {
            originalToolbarSize = method_getImplementation(m);
            class_replaceMethod(tbItem, sel_registerName("_viewSize"), (IMP)LBToolbarSize, method_getTypeEncoding(m));
        }
    }
    Class color = objc_getClass("NSColor");
    if (color != Nil) LBAdd(color, "accessibilityName", (IMP) LBColorAccessibilityName, "@16@0:8");
    extern void LBInstallMenuEvent(void);
    LBInstallMenuEvent();
    if (!lbForegroundKey) lbForegroundKey = dlsym(RTLD_DEFAULT,"NSForegroundColorAttributeName");
    LBHook(objc_getClass("NSPathComponentCell"),"textAttributes",(IMP)LBPathAttributes,&lbPathAttributes);
    LBHook(objc_getClass("NSBrowserCell"),"branchImage",(IMP)LBBrowserBranch,&lbBrowserBranch);
    Class browser = objc_getClass("NSBrowser");
    if (browser && class_getInstanceMethod(browser, sel_registerName("frameOfColumn:")))
        LBAdd(browser, "widthOfColumn:", (IMP)LBBrowserWidth, "d24@0:8q16");
    if (browser) LBAdd(browser,"loadedCellAtRow:column:",(IMP)LBBrowserLoadedCell,"@32@0:8q16q24");
    if (browser && !class_getInstanceMethod(browser, sel_registerName("setWidth:ofColumn:"))) {
        LBHook(browser,"titleFrameOfColumn:",(IMP)LBBrowserTitleFrame,&lbBrowserTitleFrame);
        LBHook(browser,"maxVisibleColumns",(IMP)LBBrowserMax,&lbBrowserMax);
        LBHook(browser,"setMaxVisibleColumns:",(IMP)LBBrowserSetMax,&lbBrowserSetMax);
        if (lbBrowserMax && lbBrowserSetMax)
            LBHook(browser,"tile",(IMP)LBBrowserTile,&lbBrowserTile);
        LBHook(browser,"_reloadSelectionInColumn:",(IMP)LBBrowserSelect,&lbBrowserSelect);
        if (lbBrowserTitleFrame)
            LBAdd(browser,"setWidth:ofColumn:",(IMP)LBBrowserSetWidth,"v32@0:8d16q24");
    }
    Class control = objc_getClass("NSControl");
    // A browser lays out a scrolling viewport, not a single cell. The
    // inherited NSControl implementation measures a prototype cell whose
    // default cellSize is the unconstrained measurement canvas. Restore
    // NSView's lack of intrinsic metrics only for that inherited method.
    if (browser && control) {
        SEL sizing = sel_registerName("intrinsicContentSize");
        Method base = class_getInstanceMethod(objc_getClass("NSView"), sizing);
        if (base && class_getInstanceMethod(browser, sizing) == class_getInstanceMethod(control, sizing))
            class_addMethod(browser, sizing, method_getImplementation(base), method_getTypeEncoding(base));
    }
    if (control != Nil) {
        LBAdd(control, "borderShape", (IMP) LBControlBorderShape, "q16@0:8");
        LBAdd(control, "setBorderShape:", (IMP) LBControlSetBorderShape, "v24@0:8q16");
    }
    Class menu = objc_getClass("NSMenu");
    if (menu != Nil) {
        LBAdd(menu, "selectedItems", (IMP) LBMenuSelectedItems, "@16@0:8");
        LBAdd(menu, "setSelectedItems:", (IMP) LBMenuSetSelectedItems, "v24@0:8@16");
    }
    Class button = objc_getClass("NSButtonCell");
    Method getter = button ? class_getInstanceMethod(button, sel_registerName("attributedAlternateTitle")) : NULL;
    if (getter != NULL && gButtonAttributedAlternateTitle == NULL) {
        // Replaces Cocotron's NSUnimplementedMethod body; the getter keeps Cocotron's version for plain titles.
        gButtonAttributedAlternateTitle = method_getImplementation(getter);
        class_replaceMethod(button, sel_registerName("attributedAlternateTitle"), (IMP) LBButtonAttributedAlternateTitle, method_getTypeEncoding(getter));
        class_replaceMethod(button, sel_registerName("setAttributedAlternateTitle:"), (IMP) LBButtonSetAttributedAlternateTitle, "v24@0:8@16");
        if (getenv("LB_TRACE_COMPAT") != NULL) fprintf(stderr, "LB_COMPAT -[NSButtonCell setAttributedAlternateTitle:] implemented\n");
    }
    return 1;
}

// The bootstrap maps the Objective-C classes before it runs constructors.
// objc_addLoadImageFunc invokes callbacks with runtimeLock held. Looking
// up classes from that callback deadlocks even for already loaded images.
__attribute__((constructor)) static void LBAppKitCompatInit(void) {
    if (!LBInstall()) fprintf(stderr,"LB_COMPAT AppKit classes unavailable at image initialization\n");
}
