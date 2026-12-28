// LogicBridge: right, centre and decimal tab stops.
//
// UIFoundation's typesetter puts the text after every tab at the location of its stop, as a left tab does. The text in front of a right tab
// stop ends at it: a clock value ("1 1 1 1" in Bounce) has right stops, the last one 5 points before the end of the line, and its last number
// went into a second line. The typesetter asks -actionForControlCharacterAtIndex: for each tab and then -textTabForGlyphLocation:…: for its
// stop; the first call tells the character, so that the second can measure the text up to the next tab and answer with a left stop there.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdlib.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
typedef struct { unsigned long location, length; } Range;
enum { Left, Right, Center, Decimal }; // NSTextTabType
static unsigned long (*sAction)(id, SEL, unsigned long);
static id (*sTab)(id, SEL, double, long, double);
static __thread struct { id typesetter; unsigned long index; BOOL valid; } sAsked;

static unsigned long LBActionForControlCharacter(id self, SEL cmd, unsigned long index) {
    sAsked.typesetter = self; sAsked.index = index; sAsked.valid = YES;
    return sAction(self, cmd, index);
}
// The width of the text after the tab at `index`, up to the next tab or the end of the line; for a decimal stop up to the decimal separator.
static double widthAfter(id self, unsigned long index, BOOL decimal) {
    id text = MSG(id)(self, S("attributedString")), manager = MSG(id)(self, S("layoutManager")), string = MSG(id)(text, S("string"));
    unsigned long length = MSG(unsigned long)(string, S("length"));
    double width = 0;
    unsigned short point = '.';
    if (decimal) {
        id separator = MSG(id, id)(MSG(id)((id) objc_getClass("NSLocale"), S("currentLocale")), S("objectForKey:"), (id) kCFLocaleDecimalSeparator);
        if (separator != nil && MSG(unsigned long)(separator, S("length")) > 0) point = MSG(unsigned short, unsigned long)(separator, S("characterAtIndex:"), 0);
    }
    Range run = {0, 0};
    id font = nil, kern = nil;
    for (unsigned long i = index + 1; i < length; i++) {
        unsigned short c = MSG(unsigned short, unsigned long)(string, S("characterAtIndex:"), i);
        if (c == '\t' || c == '\n' || c == '\r' || c == 0x2028 || c == 0x2029 || (decimal && c == point)) break;
        if (i >= run.location + run.length) {
            id attributes = MSG(id, unsigned long, Range *)(text, S("attributesAtIndex:effectiveRange:"), i, &run);
            font = MSG(id, id)(attributes, S("objectForKey:"), (id) CFSTR("NSFont"));
            kern = MSG(id, id)(attributes, S("objectForKey:"), (id) CFSTR("NSKern"));
            if (font == nil) font = MSG(id, double)((id) objc_getClass("NSFont"), S("userFontOfSize:"), 0);
        }
        unsigned int glyph[2] = {0, 0};
        Range at = {MSG(unsigned long, unsigned long)(manager, S("glyphIndexForCharacterAtIndex:"), i), 1};
        MSG(unsigned long, unsigned int *, Range)(manager, S("getGlyphs:range:"), glyph, at);
        if (glyph[0] == 0 || glyph[0] == 0x00ffffff) continue; // (no glyph, a control glyph)
        width += MSG(CGSize, unsigned int)(font, S("advancementForGlyph:"), glyph[0]).width;
        if (kern != nil) width += MSG(double)(kern, S("doubleValue"));
    }
    return width;
}
static id LBTextTab(id self, SEL cmd, double x, long direction, double limit) {
    BOOL asked = sAsked.valid && sAsked.typesetter == self;
    sAsked.valid = NO;
    id stops = MSG(id)(MSG(id)(self, S("currentParagraphStyle")), S("tabStops"));
    BOOL plain = YES;
    for (unsigned long i = 0, n = MSG(unsigned long)(stops, S("count")); i < n && plain; i++)
        plain = MSG(unsigned long)(MSG(id, unsigned long)(stops, S("objectAtIndex:"), i), S("tabStopType")) == Left;
    if (plain || !asked) return sTab(self, cmd, x, direction, limit);
    // (text that ends at a stop may do so a fraction of a point before it)
    id tab = sTab(self, cmd, x + .75, direction, limit);
    unsigned long type = tab != nil ? MSG(unsigned long)(tab, S("tabStopType")) : Left;
    if (type == Left) return sTab(self, cmd, x, direction, limit);
    double at = MSG(double)(tab, S("location")), start = at - widthAfter(self, sAsked.index, type == Decimal) * (type == Center ? .5 : 1);
    id moved = MSG(id, unsigned long, double)(MSG(id)((id) objc_getClass("NSTextTab"), S("alloc")), S("initWithType:location:"), Left, start > x ? start : x);
    return MSG(id)(moved, S("autorelease"));
}
__attribute__((constructor)) static void LBInstallTextTabs(void) {
    Class c = objc_getClass("NSTypesetter");
    Method action = class_getInstanceMethod(c, S("actionForControlCharacterAtIndex:")), tab = class_getInstanceMethod(c, S("textTabForGlyphLocation:writingDirection:maxLocation:"));
    if (action == NULL || tab == NULL || getenv("LB_NO_TEXT_TABS")) return;
    sAction = (void *) method_getImplementation(action); sTab = (void *) method_getImplementation(tab);
    method_setImplementation(action, (IMP) LBActionForControlCharacter);
    method_setImplementation(tab, (IMP) LBTextTab);
}
