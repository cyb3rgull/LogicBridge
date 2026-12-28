// LogicBridge: the tracking of the system font.
//
// A font can carry a 'trak' table (TrueType Reference Manual, "The 'trak' table"): how much every advance grows or shrinks at a
// point size. Core Text applies the table's normal track by default; the Human Interface Guidelines list the result for the
// system font (13 pt: -0.08 pt, 15 pt: -0.23 pt, 10 pt: +0.12 pt) and say that it follows the size by itself in an app. The SF
// and New York files have the table; Core Text here did not read it. All text of 13 points and more was too wide: "IR Offset:"
// took 66.8 points where its label has 62, and lost its first letter.
//
// The value is added where the advances of a glyph come from, -[KTFont getAdvancements:forGlyphs:count:]. CTLine, NSFont, the
// layout manager and SwiftUI measure with them and draw with the same advances. Glyphs without an advance (combining marks)
// stay without. [On macOS the tracking belongs to the typesetter; the advances CTFontGetAdvancesForGlyphs reports may be the
// bare ones there. Not checked on a Mac.]
// LB_NO_FONT_TRACKING=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static IMP sAdvancements;
static char kTrackKey;

static uint32_t u32(const uint8_t *p) { return (uint32_t) p[0] << 24 | (uint32_t) p[1] << 16 | (uint32_t) p[2] << 8 | p[3]; }
static uint16_t u16(const uint8_t *p) { return (uint16_t) (p[0] << 8 | p[1]); }

// The normal track (0.0) of the horizontal table at `size`, in font units; sizes between two entries are interpolated, sizes
// outside take the nearest entry.
static double trackUnits(const uint8_t *t, size_t length, double size) {
    if (length < 12 || u32(t) != 0x00010000) return 0;
    size_t at = u16(t + 6);
    if (at == 0 || at + 8 > length) return 0;
    size_t tracks = u16(t + at), sizes = u16(t + at + 2), table = u32(t + at + 4);
    if (sizes == 0 || table > length || sizes * 4 > length - table || tracks * 8 > length - at - 8) return 0;
    for (size_t i = 0; i < tracks; i++) {
        const uint8_t *entry = t + at + 8 + 8 * i;
        if (u32(entry) != 0) continue;
        size_t values = u16(entry + 6);
        if (values + sizes * 2 > length) return 0;
#define SIZE(k) ((int32_t) u32(t + table + 4 * (k)) / 65536.0)
#define VALUE(k) ((double) (int16_t) u16(t + values + 2 * (k)))
        size_t k = 0;
        while (k < sizes && SIZE(k) < size) k++;
        if (k == 0) return VALUE(0);
        if (k == sizes) return VALUE(sizes - 1);
        double low = SIZE(k - 1), high = SIZE(k);
        return high > low ? VALUE(k - 1) + (VALUE(k) - VALUE(k - 1)) * (size - low) / (high - low) : VALUE(k);
#undef SIZE
#undef VALUE
    }
    return 0;
}

static double measure(id self) {
    CGFloat size = ((CGFloat (*)(id, SEL)) objc_msgSend)(self, sel_registerName("pointSize"));
    CGFontRef font = ((CGFontRef (*)(id, SEL)) objc_msgSend)(self, sel_registerName("copyGraphicsFont"));
    if (font == NULL) return 0;
    double points = 0;
    int units = CGFontGetUnitsPerEm(font);
    CFDataRef table = units > 0 && size > 0 ? CGFontCopyTableForTag(font, 'trak') : NULL;
    if (table != NULL) {
        points = trackUnits(CFDataGetBytePtr(table), (size_t) CFDataGetLength(table), size) * size / units;
        CFRelease(table);
    }
    CGFontRelease(font);
    return points;
}

static void LBAdvancements(id self, SEL cmd, CGSize *advances, const CGGlyph *glyphs, unsigned long count) {
    ((void (*)(id, SEL, CGSize *, const CGGlyph *, unsigned long)) sAdvancements)(self, cmd, advances, glyphs, count);
    if (advances == NULL || count == 0) return;
    // Kept with the font as a number in place of an object (never retained): twice the value in 2^-32 points, plus one.
    intptr_t known = (intptr_t) objc_getAssociatedObject(self, &kTrackKey);
    if (known == 0) {
        known = (intptr_t) llround(measure(self) * 4294967296.0) * 2 + 1;
        objc_setAssociatedObject(self, &kTrackKey, (id) known, OBJC_ASSOCIATION_ASSIGN);
    }
    double points = (known - 1) / 2 / 4294967296.0;
    if (points != 0)
        for (unsigned long i = 0; i < count; i++)
            if (advances[i].width > 0) advances[i].width += points;
}

__attribute__((constructor)) static void LBInstallFontTracking(void) {
    if (getenv("LB_NO_FONT_TRACKING")) return;
    Class font = objc_getClass("KTFont");
    Method m = font != Nil && class_getInstanceMethod(font, sel_registerName("copyGraphicsFont")) ? class_getInstanceMethod(font, sel_registerName("getAdvancements:forGlyphs:count:")) : NULL;
    if (m != NULL) sAdvancements = method_setImplementation(m, (IMP) LBAdvancements);
}
