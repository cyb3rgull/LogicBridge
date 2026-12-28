// LogicBridge: CATextLayer draws an attributed string with its attributes.
//
// A text layer whose string is an NSAttributedString renders it with the string's own attributes; the layer's font,
// fontSize and foregroundColor are used only for a plain string (CATextLayer reference: font, fontSize, foregroundColor).
// QuartzCore here drew the characters of an attributed string with the layer's font, size and colour: Logic's
// MAVectorUIKit labels (MAVeScalableTextLayer, attributed values such as "0.0 dB", "124 Hz") were drawn in another font
// than the one their layer was sized for, wider, and centred text lost its first characters at the left edge.
//
// A plain string in a CTFont is drawn the same way, with the layer's font (at fontSize), and foregroundColor. QuartzCore here
// reduced the CTFont to its CGFont, losing what the CTFont adds (features such as monospaced digits, variations, kerning),
// so the text's width differed from the Core Text width the program had sized the layer with.
//
// One-line, unwrapped layers draw the attributed string as a Core Text line, placed and truncated as the plain-string
// path places and truncates (alignmentMode, truncationMode, the first line's top at the top of the bounds). Wrapped or
// multi-line strings keep QuartzCore's drawing.
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>

typedef const struct __CTLine *LBLineRef;
static LBLineRef (*lbLineCreate)(CFAttributedStringRef);
static LBLineRef (*lbLineTruncated)(LBLineRef, double, uint32_t, LBLineRef);
static double (*lbLineBounds)(LBLineRef, CGFloat *, CGFloat *, CGFloat *);
static void (*lbLineDraw)(LBLineRef, CGContextRef);
typedef const struct __CTFont *LBFontRef;
static CGFloat (*lbFontSize)(LBFontRef);
static LBFontRef (*lbFontCopy)(LBFontRef, CGFloat, const CGAffineTransform *, const void *);
static CFStringRef *lbFontKey, *lbColorKey;
static IMP LBTextOriginalDraw, LBLayerDraw;

static id LBSend(id object, const char *selector) {
    return ((id (*)(id, SEL)) objc_msgSend)(object, sel_registerName(selector));
}

static BOOL LBIsKind(id object, const char *className) {
    Class cls = objc_getClass(className);
    return cls != Nil && ((signed char (*)(id, SEL, Class)) objc_msgSend)(object, sel_registerName("isKindOfClass:"), cls);
}

static BOOL LBEqualString(id string, CFStringRef constant) {
    return string != nil && CFStringCompare((CFStringRef) string, constant, 0) == kCFCompareEqualTo;
}

// The attributed string to draw (+1), or NULL when QuartzCore's drawing is kept.
static CFAttributedStringRef LBCopyText(id self) {
    id string = LBSend(self, "string");
    if (string == nil || ((signed char (*)(id, SEL)) objc_msgSend)(self, sel_registerName("isWrapped")))
        return NULL;
    if (LBIsKind(string, "NSAttributedString"))
        return (CFAttributedStringRef) CFRetain((CFTypeRef) string);
    id font = LBSend(self, "font");
    CGFloat size = ((CGFloat (*)(id, SEL)) objc_msgSend)(self, sel_registerName("fontSize"));
    CGColorRef color = (CGColorRef) LBSend(self, "foregroundColor");
    if (!LBIsKind(string, "NSString") || font == nil || !LBIsKind(font, "KTFont") || !(size > 0) || color == NULL ||
        lbFontSize == NULL || lbFontCopy == NULL || lbFontKey == NULL || lbColorKey == NULL)
        return NULL;
    CGFloat own = lbFontSize((LBFontRef) font);
    LBFontRef sized = own > size - 0.001 && own < size + 0.001 ? (LBFontRef) CFRetain((CFTypeRef) font)
                                                               : lbFontCopy((LBFontRef) font, size, NULL, NULL);
    if (sized == NULL)
        return NULL;
    const void *keys[] = {*lbFontKey, *lbColorKey}, *values[] = {sized, color};
    CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef text = CFAttributedStringCreate(NULL, (CFStringRef) string, attributes);
    CFRelease(attributes);
    CFRelease(sized);
    return text;
}

static void LBTextLayerDraw(id self, SEL cmd, CGContextRef context) {
    CFAttributedStringRef string = LBCopyText(self);
    CFStringRef text = string != NULL ? CFAttributedStringGetString(string) : NULL;
    if (text == NULL || CFStringGetLength(text) == 0 || CFStringFind(text, CFSTR("\n"), 0).location != kCFNotFound ||
        CFStringFind(text, CFSTR("\r"), 0).location != kCFNotFound) {
        if (string != NULL)
            CFRelease(string);
        ((void (*)(id, SEL, CGContextRef)) LBTextOriginalDraw)(self, cmd, context);
        return;
    }
    // What -[CALayer drawInContext:] draws (a drawing delegate), as QuartzCore's text layer does first.
    ((void (*)(id, SEL, CGContextRef)) LBLayerDraw)(self, cmd, context);

    CGRect bounds = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(self, sel_registerName("bounds"));
    LBLineRef line = lbLineCreate(string);
    if (line == NULL) {
        CFRelease(string);
        return;
    }
    CGFloat ascent = 0, descent = 0, leading = 0;
    double width = lbLineBounds(line, &ascent, &descent, &leading);

    static int trace = -1;
    if (trace < 0)
        trace = getenv("LB_TRACE_TEXT_LAYER") != NULL;
    if (trace) {
        char utf8[96] = {0};
        CFStringGetCString(text, utf8, sizeof(utf8), kCFStringEncodingUTF8);
        CGAffineTransform m = CGContextGetCTM(context);
        fprintf(stderr, "LB_TEXT_LAYER %s \"%s\" plain=%d bounds=%.2fx%.2f line=%.2f asc=%.2f desc=%.2f lead=%.2f ctm=%.2f,%.2f,%.2f,%.2f\n",
                object_getClassName(self), utf8, !LBIsKind(LBSend(self, "string"), "NSAttributedString"), bounds.size.width,
                bounds.size.height, width, ascent, descent, leading, m.a, m.d, m.tx, m.ty);
    }

    id mode = LBSend(self, "truncationMode");
    if (width > bounds.size.width && lbLineTruncated != NULL && mode != nil && !LBEqualString(mode, CFSTR("none"))) {
        uint32_t type = LBEqualString(mode, CFSTR("start")) ? 0 : LBEqualString(mode, CFSTR("middle")) ? 2 : 1;
        // The token: an ellipsis with the attributes of the string's first character.
        CFDictionaryRef attributes = CFAttributedStringGetAttributes(string, 0, NULL);
        CFAttributedStringRef ellipsis = CFAttributedStringCreate(NULL, CFSTR("\u2026"), attributes);
        LBLineRef token = ellipsis != NULL ? lbLineCreate(ellipsis) : NULL;
        LBLineRef truncated = lbLineTruncated(line, bounds.size.width, type, token);
        if (token != NULL)
            CFRelease(token);
        if (ellipsis != NULL)
            CFRelease(ellipsis);
        if (truncated != NULL) {
            CFRelease(line);
            line = truncated;
            width = lbLineBounds(line, &ascent, &descent, &leading);
        }
    }

    id alignment = LBSend(self, "alignmentMode");
    CGFloat x = CGRectGetMinX(bounds);
    if (LBEqualString(alignment, CFSTR("right")))
        x = CGRectGetMaxX(bounds) - width;
    else if (LBEqualString(alignment, CFSTR("center")))
        x = CGRectGetMinX(bounds) + (bounds.size.width - width) / 2;

    CGContextSaveGState(context);
    // The first line's top is at the top of the content. A layer whose content is flipped is drawn in a y-down space:
    // its top is the smallest y, and the glyphs are turned back upright by the text matrix.
    if (((signed char (*)(id, SEL)) objc_msgSend)(self, sel_registerName("contentsAreFlipped"))) {
        CGContextSetTextMatrix(context, CGAffineTransformMakeScale(1, -1));
        CGContextSetTextPosition(context, x, CGRectGetMinY(bounds) + ascent);
    } else {
        CGContextSetTextMatrix(context, CGAffineTransformIdentity);
        CGContextSetTextPosition(context, x, CGRectGetMaxY(bounds) - ascent);
    }
    lbLineDraw(line, context);
    CGContextRestoreGState(context);
    CFRelease(line);
    CFRelease(string);
}

__attribute__((constructor)) static void LBInstallTextLayerAttributedDrawing(void) {
    Class textLayer = objc_getClass("CATextLayer"), layer = objc_getClass("CALayer");
    if (textLayer == Nil || layer == Nil)
        return;
    lbLineCreate = (LBLineRef (*)(CFAttributedStringRef)) dlsym(RTLD_DEFAULT, "CTLineCreateWithAttributedString");
    lbLineTruncated = (LBLineRef (*)(LBLineRef, double, uint32_t, LBLineRef)) dlsym(RTLD_DEFAULT, "CTLineCreateTruncatedLine");
    lbLineBounds = (double (*)(LBLineRef, CGFloat *, CGFloat *, CGFloat *)) dlsym(RTLD_DEFAULT, "CTLineGetTypographicBounds");
    lbLineDraw = (void (*)(LBLineRef, CGContextRef)) dlsym(RTLD_DEFAULT, "CTLineDraw");
    lbFontSize = (CGFloat (*)(LBFontRef)) dlsym(RTLD_DEFAULT, "CTFontGetSize");
    lbFontCopy = (LBFontRef (*)(LBFontRef, CGFloat, const CGAffineTransform *, const void *)) dlsym(RTLD_DEFAULT, "CTFontCreateCopyWithAttributes");
    lbFontKey = (CFStringRef *) dlsym(RTLD_DEFAULT, "kCTFontAttributeName");
    lbColorKey = (CFStringRef *) dlsym(RTLD_DEFAULT, "kCTForegroundColorAttributeName");
    if (lbLineCreate == NULL || lbLineBounds == NULL || lbLineDraw == NULL)
        return;
    SEL draw = sel_registerName("drawInContext:");
    LBLayerDraw = class_getMethodImplementation(layer, draw);
    Method own = class_getInstanceMethod(textLayer, draw);
    if (own != NULL)
        LBTextOriginalDraw = method_setImplementation(own, (IMP) LBTextLayerDraw);
}
