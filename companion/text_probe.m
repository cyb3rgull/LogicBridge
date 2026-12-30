// R534: how wide text of the system font is, what its image bounds are, and what the font calls itself. Exit 100 = all right.
// Expected numbers: hmtx, glyf/CFF bounds and trak of SF-Pro-Text-Regular.otf, read with fontTools (units of 2048 per em).
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
static int fails;
static void check(int ok, const char *what, double got, double want) { printf("TEXT_PROBE %s %s (%.3f, expected %.3f)\n", ok ? "ok  " : "FAIL", what, got, want); fflush(stdout); if (!ok) fails++; }
static void near(double got, double want, const char *what) { check(fabs(got - want) < 0.01, what, got, want); }
typedef const void *Ref;
static Ref (*lineMake)(CFAttributedStringRef);
static CGRect (*lineImage)(Ref, CGContextRef), (*lineOptions)(Ref, unsigned long), (*runImage)(Ref, CGContextRef, CFRange);
static double (*lineTypographic)(Ref, CGFloat *, CGFloat *, CGFloat *);
static CFArrayRef (*lineRuns)(Ref);
static Ref line(NSString *s, NSFont *f) { return lineMake((CFAttributedStringRef) [[[NSAttributedString alloc] initWithString: s attributes: [NSDictionary dictionaryWithObject: f forKey: @"NSFont"]] autorelease]); }
static double width(NSString *s, NSFont *f) { return lineTypographic(line(s, f), NULL, NULL, NULL); }
int main(void) {
    @autoreleasepool {
        void *ct = dlopen("/System/Library/Frameworks/CoreText.framework/Versions/A/CoreText", RTLD_LAZY);
        lineMake = dlsym(ct, "CTLineCreateWithAttributedString"); lineImage = dlsym(ct, "CTLineGetImageBounds"); lineOptions = dlsym(ct, "CTLineGetBoundsWithOptions");
        lineTypographic = dlsym(ct, "CTLineGetTypographicBounds"); runImage = dlsym(ct, "CTRunGetImageBounds"); lineRuns = dlsym(ct, "CTLineGetGlyphRuns");
        double (*fontAdvances)(Ref, int, const CGGlyph *, CGSize *, CFIndex) = dlsym(ct, "CTFontGetAdvancesForGlyphs");
        // widths: the advances and the normal track of the size
        struct { double size, track; } sizes[] = {{5, 82}, {6, 82}, {10, 24}, {11, 12}, {12, 0}, {12.5, -6}, {13, -12}, {15, -32}, {16.5, -43.5}, {18.5, -51}, {200, -92}};
        for (unsigned i = 0; i < sizeof sizes / sizeof *sizes; i++) {
            NSFont *f = [NSFont systemFontOfSize: sizes[i].size];
            char what[60]; snprintf(what, sizeof what, "width of \"IR Offset:\" at %.1f", sizes[i].size);
            near(width(@"IR Offset:", f), (9118 - 50 + 10 * sizes[i].track) * sizes[i].size / 2048, what);
        }
        NSFont *system = [NSFont systemFontOfSize: 15], *arial = [NSFont fontWithName: @"Arial" size: 15];
        near(width(@"0", arial), 1139 * 15 / 2048.0, "a font without the table");
        near([@"Quality:" sizeWithAttributes: [NSDictionary dictionaryWithObject: system forKey: @"NSFont"]].width, width(@"Quality:", system), "AppKit's string width");
        near(width(@"e\u0301e", system) - width(@"e\u0301", system), width(@"ee", system) - width(@"e", system), "a combining mark adds no track");
        check(fontAdvances(system, 0, NULL, NULL, 0) == 0, "no glyphs", 0, 0);
        {
            NSLayoutManager *lm = [[NSClassFromString(@"NSLayoutManager") alloc] init];
            CGGlyph gi = 0; unichar ui = 105; ((void (*)(Ref, const unichar *, CGGlyph *, CFIndex)) dlsym(ct, "CTFontGetGlyphsForCharacters"))([NSFont systemFontOfSize: 13], &ui, &gi, 1);
            NSFont *f13 = [NSFont systemFontOfSize: 13], *sub = [f13 screenFont];
            printf("TEXT_PROBE layout: screen fonts %d, same font %d, advance of i %.3f, substituted %.3f\n", (int) [lm usesScreenFonts], sub == f13, [f13 advancementForGlyph: gi].width, [sub advancementForGlyph: gi].width);
            NSDictionary *a = [NSDictionary dictionaryWithObject: f13 forKey: @"NSFont"];
            for (NSString *s in [NSArray arrayWithObjects: @"i", @"ii", @"iiiiiiii", @"Mixer", @"W", nil])
                printf("TEXT_PROBE layout: \"%s\" %.3f, line %.3f, attributed %.3f, rect %.3f\n", [s UTF8String], [s sizeWithAttributes: a].width, width(s, f13), [[[[NSAttributedString alloc] initWithString: s attributes: a] autorelease] size].width, [[[[NSAttributedString alloc] initWithString: s attributes: a] autorelease] boundingRectWithSize: NSMakeSize(1000, 1000) options: 1].size.width);
        }
        // pair kerning (GPOS, read with fontTools)
        {
            NSFont *f12 = [NSFont systemFontOfSize: 12]; double k = 12 / 2048.0;
            struct { NSString *a, *b; double kern; } pairs[] = {{@"T", @"r", -150}, {@"T", @"y", -130}, {@"A", @"V", -130}, {@"T", @"o", -200}, {@"1", @"1", 0}, {@"P", @".", -200}, {@"L", @"T", -190}, {@"r", @",", -130}, {@"E", @"l", 0}};
            for (unsigned i = 0; i < sizeof pairs / sizeof *pairs; i++) {
                NSString *both = [pairs[i].a stringByAppendingString: pairs[i].b];
                for (int again = 0; again < 2; again++) near(width(both, f12) - width(pairs[i].a, f12) - width(pairs[i].b, f12), pairs[i].kern * k, [[@"kerning of " stringByAppendingString: both] UTF8String]);
                near([both sizeWithAttributes: [NSDictionary dictionaryWithObject: f12 forKey: @"NSFont"]].width, width(both, f12), "  in AppKit's layout");
            }
            NSTextStorage *store = [[NSClassFromString(@"NSTextStorage") alloc] initWithString: @"Tray" attributes: [NSDictionary dictionaryWithObject: f12 forKey: @"NSFont"]];
            NSLayoutManager *lm = [[NSClassFromString(@"NSLayoutManager") alloc] init]; NSTextContainer *box = [[NSClassFromString(@"NSTextContainer") alloc] initWithContainerSize: NSMakeSize(500, 500)];
            [box setLineFragmentPadding: 0]; [lm addTextContainer: box]; [store addLayoutManager: lm]; [lm glyphRangeForTextContainer: box];
            for (int i = 1; i < 4; i++) near([lm locationForGlyphAtIndex: i].x, width([@"Tray" substringToIndex: i], f12) + (i == 1 ? -150 * k : i == 3 ? width(@"ay", f12) - width(@"a", f12) - width(@"y", f12) : width(@"ra", f12) - width(@"r", f12) - width(@"a", f12)), "place of a glyph of \"Tray\" in the layout");
        }
        // image bounds
        NSFont *big = [NSFont systemFontOfSize: 40]; double u = 40 / 2048.0, t = -72 * u; // (track at 40: -70 .. -78 between 36 and 50)
        t = (-70 - 8 * 4 / 14.0) * u;
        CGRect r = lineImage(line(@"g", big), NULL);
        near(r.origin.x, 108 * u, "image bounds: left"); near(r.origin.y, -380 * u, "image bounds: bottom"); near(r.size.width, 978 * u, "image bounds: width"); near(r.size.height, 1477 * u, "image bounds: height");
        r = lineImage(line(@"1:1", big), NULL);
        near(CGRectGetMaxX(r), 2252 * u + 2 * t, "image bounds of three glyphs: right"); near(r.size.height, 1453 * u, "image bounds of three glyphs: height");
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGContextRef c = CGBitmapContextCreate(NULL, 10, 10, 8, 40, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGContextSetTextPosition(c, 10, 20); r = lineImage(line(@"0", big), c);
        near(r.origin.x, 10 + 135 * u, "at the text position: left"); near(r.origin.y, 20 - 34 * u, "at the text position: bottom");
        Ref two = line(@"0g", big); Ref run = CFArrayGetValueAtIndex(lineRuns(two), 0);
        r = runImage(run, NULL, CFRangeMake(1, 1)); near(r.origin.x, (1290 + 108) * u + t, "second glyph of a run: left"); near(r.size.height, 1477 * u, "second glyph of a run: height");
        r = runImage(run, NULL, CFRangeMake(0, 0)); near(r.origin.x, 135 * u, "a whole run: left"); near(CGRectGetMaxX(r), (1290 + 1086) * u + t, "a whole run: right");
        r = lineImage(line(@"  ", big), NULL); check(r.size.width == 0 && r.size.height == 0, "spaces have no image", r.size.width, 0);
        r = lineOptions(line(@"g", big), 0); double plain = r.size.height; check(plain > 1477 * u + 5, "typographic bounds stay", plain, 47);
        r = lineOptions(line(@"g", big), 8); near(r.size.height, 1477 * u, "bounds by glyph paths");
        // the family
        NSFontManager *m = [NSFontManager sharedFontManager];
        check([[system familyName] isEqualToString: @".AppleSystemUIFont"], "family of the system font", 0, 0);
        check([[[NSFont boldSystemFontOfSize: 13] familyName] isEqualToString: @".AppleSystemUIFont"], "family of the bold system font", 0, 0);
        check([[arial familyName] isEqualToString: @"Arial"], "family of another font", 0, 0);
        NSFont *bold = [m fontWithFamily: [system familyName] traits: NSBoldFontMask weight: 9 size: 13];
        check(bold != nil && ([m traitsOfFont: bold] & NSBoldFontMask), "the family's bold font", [bold pointSize], 13);
        check([[m availableMembersOfFontFamily: [system familyName]] count] > 5, "members of the family", [[m availableMembersOfFontFamily: [system familyName]] count], 18);
        NSFont *again = [NSFont fontWithDescriptor: [system fontDescriptor] size: 15];
        check([[again fontName] isEqualToString: @"SFProText-Regular"] || [[again fontName] isEqualToString: [system fontName]], "through its descriptor", 0, 0);
        NSFont *strong = [m convertFont: system toHaveTrait: NSBoldFontMask];
        check(strong != nil && ([m traitsOfFont: strong] & NSBoldFontMask), "converted to bold", 0, 0);
        printf("TEXT_PROBE names: %s, %s, bold %s, converted %s\n", [[system fontName] UTF8String], [[again fontName] UTF8String], [[bold fontName] UTF8String], [[strong fontName] UTF8String]);
    }
    printf("TEXT_PROBE %d failures\n", fails);
    fflush(stdout); exit(fails ? 1 : 100);
}
