// LogicBridge: the colour of text while it is typed.
//
// -[NSCell setUpFieldEditorAttributes:] gives the field editor the cell's string, font, alignment and background, but here not the
// colour of its text: a search typed into Logic's browser was black on dark grey until the editing ended. A text field cell
// draws in its textColor (controlTextColor unless set), and that is what AppKit gives the editor. The insertion point has the
// colour of the text too. The typing attributes are set as well: the editor starts empty.
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>

static IMP sSetUp;
static BOOL has(id o, const char *s) { return class_respondsToSelector(object_getClass(o), sel_registerName(s)); }
static id get(id o, const char *s) { return ((id (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s)); }
static void set(id o, const char *s, id v) { ((void (*)(id, SEL, id)) objc_msgSend)(o, sel_registerName(s), v); }

static id LBSetUpFieldEditor(id self, SEL cmd, id editor) {
    id result = ((id (*)(id, SEL, id)) sSetUp)(self, cmd, editor);
    id color = result && has(self, "textColor") ? get(self, "textColor") : nil;
    if (color == nil) return result;
    set(result, "setTextColor:", color);
    if (has(result, "setInsertionPointColor:")) set(result, "setInsertionPointColor:", color);
    if (has(result, "typingAttributes") && has(result, "setTypingAttributes:")) {
        id attributes = get(get(result, "typingAttributes"), "mutableCopy");
        if (attributes == nil) attributes = get(get((id) objc_getClass("NSMutableDictionary"), "alloc"), "init");
        id key = ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "NSColor");
        ((void (*)(id, SEL, id, id)) objc_msgSend)(attributes, sel_registerName("setObject:forKey:"), color, key);
        set(result, "setTypingAttributes:", attributes);
        get(attributes, "release");
    }
    return result;
}
// Typing attributes of a view with plain text follow the view: its font, its alignment and the colour of its text. Only the first
// two were taken over here after every change of the selection, so everything after the first typed letter lost its colour.
static IMP sUpdateTyping;
static void LBUpdateTyping(id self, SEL cmd) {
    id color = ((signed char (*)(id, SEL)) objc_msgSend)(self, sel_registerName("isRichText")) ? nil : get(self, "textColor");
    if (color == nil) { ((void (*)(id, SEL)) sUpdateTyping)(self, cmd); return; }
    SEL put = sel_registerName("setObject:forKey:");
    id (*key)(id, SEL, const char *) = (id (*)(id, SEL, const char *)) objc_msgSend;
    id strings = (id) objc_getClass("NSString"), font = get(self, "font");
    id style = get(get((id) objc_getClass("NSParagraphStyle"), "defaultParagraphStyle"), "mutableCopy");
    ((void (*)(id, SEL, unsigned long)) objc_msgSend)(style, sel_registerName("setAlignment:"), ((unsigned long (*)(id, SEL)) objc_msgSend)(self, sel_registerName("alignment")));
    if (font == nil) font = ((id (*)(id, SEL, double)) objc_msgSend)((id) objc_getClass("NSFont"), sel_registerName("userFontOfSize:"), 0);
    id attributes = get(get((id) objc_getClass("NSMutableDictionary"), "alloc"), "init");
    ((void (*)(id, SEL, id, id)) objc_msgSend)(attributes, put, style, key(strings, sel_registerName("stringWithUTF8String:"), "NSParagraphStyle"));
    ((void (*)(id, SEL, id, id)) objc_msgSend)(attributes, put, color, key(strings, sel_registerName("stringWithUTF8String:"), "NSColor"));
    if (font != nil) ((void (*)(id, SEL, id, id)) objc_msgSend)(attributes, put, font, key(strings, sel_registerName("stringWithUTF8String:"), "NSFont"));
    if (!((signed char (*)(id, SEL, id)) objc_msgSend)(attributes, sel_registerName("isEqualToDictionary:"), get(self, "typingAttributes"))) set(self, "setTypingAttributes:", attributes);
    get(attributes, "release"); get(style, "release");
}
__attribute__((constructor)) static void LBInstallFieldEditor(void) {
    Class view = objc_getClass("NSTextView");
    Method typing = view ? class_getInstanceMethod(view, sel_registerName("_updateTypingAttributes")) : NULL;
    if (typing) sUpdateTyping = method_setImplementation(typing, (IMP) LBUpdateTyping);
    Class c = objc_getClass("NSCell");
    Method m = c ? class_getInstanceMethod(c, sel_registerName("setUpFieldEditorAttributes:")) : NULL;
    if (m) sSetUp = method_setImplementation(m, (IMP) LBSetUpFieldEditor);
}
