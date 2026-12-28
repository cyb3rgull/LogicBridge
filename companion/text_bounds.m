// LogicBridge: CTLineGetImageBounds and CTRunGetImageBounds give the rectangle that tightly encloses the glyphs, moved by the
// context's text position (CTLine.h, CTRun.h). CoreText here gave the typographic bounds: from the descent to the ascent. Logic's
// graphics framework places every label around a knob, on a button or in a display by these bounds; its texts stood a descent
// too high or too low, and those at the edge of their view were cut off. CTLineGetBoundsWithOptions honours the glyph path bounds
// and the exclusion of the leading as well.
// The functions are exported by our own CoreText (Darling), which binds its callers directly: their first bytes are replaced
// by a jump to the ones here. LB_NO_TEXT_BOUNDS=1: the old way.
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

typedef const void *Ref;
static CFArrayRef (*sRuns)(Ref);
static CFIndex (*sCount)(Ref);
static const CGGlyph *(*sGlyphs)(Ref);
static const CGPoint *(*sPositions)(Ref);
static CFDictionaryRef (*sAttributes)(Ref);
static CGRect (*sGlyphBounds)(Ref font, uint32_t orientation, const CGGlyph *, CGRect *, CFIndex);
static double (*sTypographic)(Ref, CGFloat *, CGFloat *, CGFloat *);
static CFStringRef sFontKey;

static CGRect ofRun(Ref run, CFIndex first, CFIndex count) {
    CGRect total = CGRectNull, few[32], *rects = few;
    CFIndex all = run ? sCount(run) : 0;
    if (first < 0 || first >= all) return total;
    if (count <= 0 || count > all - first) count = all - first; // (a length of 0: to the end of the run)
    const CGGlyph *glyphs = sGlyphs(run);
    const CGPoint *at = sPositions(run);
    CFDictionaryRef attributes = sAttributes(run);
    Ref font = attributes ? CFDictionaryGetValue(attributes, sFontKey) : NULL;
    if (glyphs == NULL || at == NULL || font == NULL) return total;
    if (count > 32 && (rects = malloc((size_t) count * sizeof(*rects))) == NULL) return total;
    sGlyphBounds(font, 0, glyphs + first, rects, count);
    for (CFIndex i = 0; i < count; i++)
        if (rects[i].size.width > 0 && rects[i].size.height > 0) // (a space has no picture)
            total = CGRectUnion(total, CGRectOffset(rects[i], at[first + i].x, at[first + i].y));
    if (rects != few) free(rects);
    return total;
}
static CGRect ofLine(Ref line) {
    CGRect total = CGRectNull;
    CFArrayRef runs = line ? sRuns(line) : NULL;
    for (CFIndex i = 0, n = runs ? CFArrayGetCount(runs) : 0; i < n; i++) total = CGRectUnion(total, ofRun(CFArrayGetValueAtIndex(runs, i), 0, 0));
    return total;
}
static CGRect placed(CGRect r, CGContextRef context) {
    if (CGRectIsNull(r)) r = CGRectZero;
    if (context == NULL) return r;
    CGPoint origin = CGContextGetTextPosition(context);
    return CGRectOffset(r, origin.x, origin.y);
}

static CGRect LBLineImageBounds(Ref line, CGContextRef context) { return line ? placed(ofLine(line), context) : CGRectNull; }
static CGRect LBRunImageBounds(Ref run, CGContextRef context, CFRange range) { return run ? placed(ofRun(run, range.location, range.length), context) : CGRectNull; }
static CGRect LBLineBounds(Ref line, unsigned long options) {
    if (options & 8) return placed(ofLine(line), NULL); // kCTLineBoundsUseGlyphPathBounds
    CGFloat ascent = 0, descent = 0, leading = 0, width = sTypographic(line, &ascent, &descent, &leading);
    return CGRectMake(0, -descent, width, ascent + descent + (options & 1 ? 0 : leading)); // kCTLineBoundsExcludeTypographicLeading
}

// Diagnostic LB_TRACE_TEXT=1: each line of text drawn with CTLineDraw: its font, size, metrics, baseline and matrix.
static void (*sRunDraw)(Ref, CGContextRef, CFRange);
static CFStringRef (*sFontName)(Ref);
static CGFloat (*sFontSize)(Ref);
static void LBTracedLineDraw(Ref line, CGContextRef context) {
    if (line == NULL || context == NULL) return;
    CFArrayRef runs = sRuns(line);
    CGPoint at = CGContextGetTextPosition(context);
    CGAffineTransform m = CGContextGetCTM(context), t = CGContextGetTextMatrix(context);
    for (CFIndex i = 0, n = runs ? CFArrayGetCount(runs) : 0; i < n; i++) {
        Ref run = CFArrayGetValueAtIndex(runs, i), font = CFDictionaryGetValue(sAttributes(run), sFontKey);
        char name[96] = "";
        CFStringRef wanted = font ? sFontName(font) : NULL;
        if (wanted) { CFStringGetCString(wanted, name, sizeof name, kCFStringEncodingUTF8); CFRelease(wanted); }
        CGFloat up = 0, down = 0, gap = 0, wide = sTypographic(line, &up, &down, &gap);
        CGRect ink = ofRun(run, 0, 0);
        fprintf(stderr, "LB_TEXT %s %.2f up %.3f down %.3f gap %.3f wide %.2f ink %.2f,%.2f %.2fx%.2f at %.2f,%.2f ctm %.2f %.2f %.2f,%.2f text %.2f %.2f\n", name, font ? sFontSize(font) : 0, up, down, gap, wide,
                ink.origin.x, ink.origin.y, ink.size.width, ink.size.height, at.x, at.y, m.a, m.d, m.tx, m.ty, t.a, t.d);
        CGContextSetTextPosition(context, at.x, at.y);
        sRunDraw(run, context, CFRangeMake(0, 0));
    }
}

static BOOL replace(void *image, const char *name, void *with) {
    uint8_t *code = dlsym(image, name);
    static const uint8_t prologue[] = {0x55, 0x48, 0x89, 0xE5}; // push rbp; mov rbp, rsp
    if (code == NULL || memcmp(code, prologue, sizeof prologue) != 0) return NO;
    uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) code & ~(page - 1), to = ((uintptr_t) code + 12 + page - 1) & ~(page - 1);
    if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE | PROT_EXEC) != 0) return NO;
    uint8_t jump[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0}; // movabs rax, with; jmp rax
    memcpy(jump + 2, &with, 8);
    memcpy(code, jump, sizeof jump);
    mprotect((void *) from, to - from, PROT_READ | PROT_EXEC);
    return YES;
}

__attribute__((constructor)) static void LBInstallTextBounds(void) {
    if (getenv("LB_NO_TEXT_BOUNDS")) return;
    void *ct = dlopen("/System/Library/Frameworks/CoreText.framework/Versions/A/CoreText", RTLD_LAZY | RTLD_NOLOAD);
    if (ct == NULL) ct = dlopen("/System/Library/Frameworks/CoreText.framework/Versions/A/CoreText", RTLD_LAZY);
    CFStringRef *key = ct ? dlsym(ct, "kCTFontAttributeName") : NULL;
    if (ct) {
        sRuns = dlsym(ct, "CTLineGetGlyphRuns"); sCount = dlsym(ct, "CTRunGetGlyphCount"); sGlyphs = dlsym(ct, "CTRunGetGlyphsPtr"); sPositions = dlsym(ct, "CTRunGetPositionsPtr");
        sAttributes = dlsym(ct, "CTRunGetAttributes"); sGlyphBounds = dlsym(ct, "CTFontGetBoundingRectsForGlyphs"); sTypographic = dlsym(ct, "CTLineGetTypographicBounds");
    }
    if (!key || !*key || !sRuns || !sCount || !sGlyphs || !sPositions || !sAttributes || !sGlyphBounds || !sTypographic) { fprintf(stderr, "LB_TEXT_BOUNDS not installed: functions\n"); return; }
    sFontKey = *key;
    BOOL line = replace(ct, "CTLineGetImageBounds", LBLineImageBounds), run = replace(ct, "CTRunGetImageBounds", LBRunImageBounds), bounds = replace(ct, "CTLineGetBoundsWithOptions", LBLineBounds);
    if (!line || !run || !bounds) fprintf(stderr, "LB_TEXT_BOUNDS not installed: line %d run %d bounds %d\n", line, run, bounds);
    if (getenv("LB_TRACE_TEXT")) {
        sRunDraw = dlsym(ct, "CTRunDraw"); sFontName = dlsym(ct, "CTFontCopyPostScriptName"); sFontSize = dlsym(ct, "CTFontGetSize");
        void *image = ct; uint8_t *code = dlsym(image, "CTLineDraw");
        uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) code & ~(page - 1);
        if (code && sRunDraw && sFontName && sFontSize && mprotect((void *) from, 2 * page, PROT_READ | PROT_WRITE | PROT_EXEC) == 0) {
            uint8_t jump[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0};
            void *with = LBTracedLineDraw;
            memcpy(jump + 2, &with, 8); memcpy(code, jump, sizeof jump);
            mprotect((void *) from, 2 * page, PROT_READ | PROT_EXEC);
        }
    }
}
