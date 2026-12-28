// LogicBridge: letters with their accents apart (a, then two dots: how macOS writes the names of files) are drawn with the composed letter.
//
// Characters became glyphs one by one, so "für" from a file's name had its dots beside the u, and those over a capital were cut off. The letter's
// place gets the glyph of the composed character, the accent's place an empty one without width; the characters keep their glyphs one to one.
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdint.h>
#include <stdlib.h>
typedef unsigned short Uni;
typedef void *(*GetGlyphs)(id, SEL, CGGlyph *, const Uni *, unsigned long);
static GetGlyphs sGet[2];
static Uni composed(Uni base, Uni mark) { // 0: there is no such letter
    static _Atomic uint64_t kept[1024];
    uint64_t key = (uint64_t) base << 16 | mark, slot = (key * 0x9E3779B97F4A7C15ull) >> 54, v = kept[slot];
    if (v >> 16 == key && v != 0) return (Uni) v;
    Uni pair[2] = {base, mark}, out = 0;
    CFMutableStringRef s = CFStringCreateMutable(NULL, 0);
    CFStringAppendCharacters(s, pair, 2);
    CFStringNormalize(s, kCFStringNormalizationFormC);
    if (CFStringGetLength(s) == 1) out = CFStringGetCharacterAtIndex(s, 0);
    CFRelease(s);
    kept[slot] = key << 16 | out;
    return out;
}
static void *glyphs(int which, id self, SEL cmd, CGGlyph *to, const Uni *from, unsigned long n) {
    void *result = sGet[which](self, cmd, to, from, n);
    Uni base = 0;
    unsigned long at = 0;
    for (unsigned long i = 0; i < n; i++) {
        if (from[i] < 0x300 || from[i] > 0x36F) { base = from[i]; at = i; continue; }
        Uni c = base ? composed(base, from[i]) : 0;
        if (c == 0) { base = 0; continue; }
        CGGlyph letter = 0, none = 0;
        sGet[which](self, cmd, &letter, &c, 1);
        for (int k = 0; none == 0 && k < 4; k++) sGet[which](self, cmd, &none, (const Uni[]) {0x200B, 0x200D, 0x2060, 0xFEFF} + k, 1);
        if (letter == 0 || none == 0) { base = 0; continue; }
        to[at] = letter; to[i] = none; base = c;
    }
    return result;
}
static void *LBGlyphs(id self, SEL cmd, CGGlyph *to, const Uni *from, unsigned long n) { return glyphs(0, self, cmd, to, from, n); }
__attribute__((constructor)) static void LBInstallComposing(void) {
    if (getenv("LB_NO_TEXT_COMPOSE")) return;
    Class c = objc_getClass("KTFont_FT");
    Method m = c ? class_getInstanceMethod(c, sel_registerName("getGlyphs:forCharacters:length:")) : NULL;
    if (m) sGet[0] = (GetGlyphs) method_setImplementation(m, (IMP) LBGlyphs);
}
