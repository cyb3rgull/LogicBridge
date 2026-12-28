// LogicBridge: crisp small text on a screen with ordinary pixels (R537).
//
// macOS draws outlines exactly where they are, which looks right with two pixels per point. At 1 to 1.5 the upper and lower edges of
// the letters fall between the rows and turn into soft grey ones. Small upright text is therefore fitted to the rows (FreeType's light
// hinting: baseline, x-height and capitals; widths, places and advances of the glyphs stay the exact ones), and its partly covered pixels
// count a little more, as the screen text of Windows does it. Above 24 pixels of type size and for rotated or stretched text nothing changes.
#import <objc/runtime.h>
#import <objc/message.h>
extern int objc_sync_enter(id), objc_sync_exit(id);
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
// FreeType's public structures (freetype.h, ftimage.h), as far as they are needed.
typedef struct { long x, y; } LBVector;
typedef struct { long xx, xy, yx, yy; } LBMatrix;
typedef struct { unsigned rows, width; int pitch; unsigned char *buffer; unsigned short num_grays; unsigned char pixel_mode, palette_mode; void *palette; } LBBitmap;
typedef struct { void *data, *finalizer; } LBGeneric;
typedef struct { void *library, *face, *next; unsigned glyph_index; LBGeneric generic; long metrics[8], linearHoriAdvance, linearVertAdvance; LBVector advance; int format;
                 LBBitmap bitmap; int bitmap_left, bitmap_top; unsigned char outline[1]; } LBSlot;
typedef struct { long num_faces, face_index, face_flags, style_flags, num_glyphs; char *family_name, *style_name; int num_fixed_sizes; void *available_sizes; int num_charmaps;
                 void *charmaps; LBGeneric generic; long bbox[4]; unsigned short units_per_EM; short ascender, descender, height, max_advance_width, max_advance_height,
                 underline_position, underline_thickness; LBSlot *glyph; } LBFace;
typedef struct { LBBitmap bitmap; } LBKept;
static int (*sSize)(LBFace *, long, long, unsigned, unsigned), (*sLoad)(LBFace *, unsigned, int), (*sRender)(LBSlot *, int), (*sWiden)(void *, long, long);
static void (*sTransform)(LBFace *, LBMatrix *, LBVector *), (*sMove)(const void *, long, long);
static void *(*sZoneMalloc)(void *, size_t); static void (*sZoneFree)(void *, void *);
static id (*sRasterize)(id, SEL, unsigned short, CGFloat, const long *, unsigned, unsigned, unsigned, unsigned);
static ptrdiff_t sBitmapAt, sLeftAt, sTopAt; static unsigned char sBoost[256];
enum { kOutline = 0x6F75746C /* 'outl' */, kDone = 0x4C };
static id LBRasterize(id self, SEL cmd, unsigned short glyph, CGFloat size, const long *matrix, unsigned options, unsigned smoothing, unsigned place, unsigned places) {
    id kept = sRasterize(self, cmd, glyph, size, matrix, options, smoothing, place, places);
    if (kept == nil || !(options & 1) || size < 6 || size > 24 || places == 0) return kept;
    if (matrix != NULL && (matrix[0] != 0x10000 || matrix[1] != 0 || matrix[2] != 0 || matrix[3] != 0x10000)) return kept;
    LBBitmap *b = (LBBitmap *) ((char *) kept + sBitmapAt);
    objc_sync_enter(self);
    if (b->palette_mode != kDone && b->buffer != NULL) {
        b->palette_mode = kDone; // (kept with the glyph: it comes from the font's cache the next time)
        LBFace *face = ((LBFace *(*)(id, SEL)) objc_msgSend)(self, sel_registerName("face"));
        LBMatrix one = {0x10000, 0, 0, 0x10000}; LBVector pen = {place * 64 / places, 0};
        if (face != NULL && sSize(face, 0, (long) (size * 64), 72, 72) == 0) {
            sTransform(face, &one, &pen);
            LBSlot *slot = sLoad(face, glyph, 8 /* no bitmap */ | 32 /* FreeType's own fitting: the hints of the fonts leave the round letters off the rows */ | 1 << 16 /* light: rows only */) == 0 ? face->glyph : NULL;
            if (slot != NULL && slot->format == kOutline) {
                if (smoothing > 0) { // the font smoothing's widening, across only: the rows stay sharp
                    long wide = lround(0.0125 * (smoothing / 2.0) * size * 64);
                    sWiden(slot->outline, wide, 0); sMove(slot->outline, -wide / 2, 0);
                }
                if (sRender(slot, 0) == 0 && slot->bitmap.pixel_mode == 2 && slot->bitmap.width > 0 && slot->bitmap.rows > 0 && slot->bitmap.width < 4096 && slot->bitmap.rows < 4096) {
                    unsigned w = slot->bitmap.width, h = slot->bitmap.rows; unsigned char *p = sZoneMalloc(NULL, (size_t) w * h);
                    if (p != NULL) {
                        for (unsigned y = 0; y < h; y++) { const unsigned char *from = slot->bitmap.buffer + (ptrdiff_t) y * slot->bitmap.pitch; for (unsigned x = 0; x < w; x++) p[(size_t) y * w + x] = sBoost[from[x]]; }
                        sZoneFree(NULL, b->buffer); b->buffer = p; b->width = w; b->rows = h; b->pitch = (int) w;
                        *(long *) ((char *) kept + sLeftAt) = slot->bitmap_left; *(long *) ((char *) kept + sTopAt) = slot->bitmap_top;
                    }
                }
            }
            sTransform(face, NULL, NULL);
        }
    }
    objc_sync_exit(self);
    return kept;
}
// Text that its matrices turn upside down on the surface is drawn that way. Onyx2D drew every upright or mirrored line upright; Logic's
// older plug-in editors (Multipressor) draw into a picture whose rows they turn round afterwards, and all their labels stood on their heads.
typedef struct { double a, b, c, d, tx, ty; } LBTextMatrix;
static LBTextMatrix (*sMatrixOf)(id); static void (*sShow)(id, SEL, const void *, const void *, unsigned long); static __thread int sMirrored; static char kMirrored;
static void LBShow(id self, SEL cmd, const void *glyphs, const void *advances, unsigned long count) {
    LBTextMatrix m = sMatrixOf(self); int before = sMirrored;
    sMirrored = m.d > 0 && fabs(m.b) <= 1e-6 && fabs(m.c) <= 1e-6;
    @try { sShow(self, cmd, glyphs, advances, count); } @finally { sMirrored = before; }
}
static id LBMirrored(id kept) { // about the baseline; kept with the glyph
    LBBitmap *b = (LBBitmap *) ((char *) kept + sBitmapAt); if (b->buffer == NULL || b->rows == 0) return kept;
    objc_sync_enter(kept);
    id turned = objc_getAssociatedObject(kept, &kMirrored);
    if (turned == nil) {
        LBBitmap t = *b; t.buffer = b->buffer + (ptrdiff_t) (b->rows - 1) * b->pitch; t.pitch = -b->pitch; t.pixel_mode = 2;
        long left = *(long *) ((char *) kept + sLeftAt), top = *(long *) ((char *) kept + sTopAt);
        turned = ((id (*)(id, SEL, const LBBitmap *, long, long, long)) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)((id) object_getClass(kept), sel_registerName("alloc")),
            sel_registerName("initWithBitmap:left:top:advance:"), &t, left, (long) b->rows - top, 0);
        if (turned != nil) { objc_setAssociatedObject(kept, &kMirrored, turned, OBJC_ASSOCIATION_RETAIN); ((void (*)(id, SEL)) objc_msgSend)(turned, sel_registerName("release")); }
    }
    objc_sync_exit(kept);
    return turned != nil ? turned : kept;
}
static BOOL sExact;
static id LBGlyph(id self, SEL cmd, unsigned short glyph, CGFloat size, const long *matrix, unsigned options, unsigned smoothing, unsigned place, unsigned places) {
    id kept = (sExact ? sRasterize : LBRasterize)(self, cmd, glyph, size, matrix, options, smoothing, place, places);
    return sMirrored && kept != nil ? LBMirrored(kept) : kept;
}
__attribute__((constructor)) static void LBInstallCrispText(void) {
    sExact = getenv("LB_TEXT_EXACT") != NULL; // comparison
    Class font = objc_getClass("O2Font_freetype"), glyph = objc_getClass("O2FreeTypeCachedGlyph");
    Method m = font ? class_getInstanceMethod(font, sel_registerName("rasterizeGlyph:pointSize:matrix:options:smoothing:subpixelIndex:subpixelSteps:")) : NULL;
    Ivar bitmap = glyph ? class_getInstanceVariable(glyph, "bitmap") : NULL, left = glyph ? class_getInstanceVariable(glyph, "left") : NULL, top = glyph ? class_getInstanceVariable(glyph, "top") : NULL;
    sSize = dlsym(RTLD_DEFAULT, "FT_Set_Char_Size"); sLoad = dlsym(RTLD_DEFAULT, "FT_Load_Glyph"); sRender = dlsym(RTLD_DEFAULT, "FT_Render_Glyph"); sTransform = dlsym(RTLD_DEFAULT, "FT_Set_Transform");
    sWiden = dlsym(RTLD_DEFAULT, "FT_Outline_EmboldenXY"); sMove = dlsym(RTLD_DEFAULT, "FT_Outline_Translate"); sZoneMalloc = dlsym(RTLD_DEFAULT, "NSZoneMalloc"); sZoneFree = dlsym(RTLD_DEFAULT, "NSZoneFree");
    if (m == NULL || !bitmap || !left || !top || !sSize || !sLoad || !sRender || !sTransform || !sWiden || !sMove || !sZoneMalloc || !sZoneFree) { fprintf(stderr, "LB_TEXT not crisp: the text renderer is another one\n"); return; }
    sBitmapAt = ivar_getOffset(bitmap); sLeftAt = ivar_getOffset(left); sTopAt = ivar_getOffset(top);
    for (int i = 0; i < 256; i++) { double a = i / 255.0; a *= 1 + 0.3 * (1 - a); sBoost[i] = (unsigned char) lround(fmin(1, a) * 255); }
    sRasterize = (id (*)(id, SEL, unsigned short, CGFloat, const long *, unsigned, unsigned, unsigned, unsigned)) method_setImplementation(m, (IMP) LBGlyph);
    Class context = objc_getClass("O2Context_builtin_FT"); Method show = context ? class_getInstanceMethod(context, sel_registerName("showGlyphs:advances:count:")) : NULL;
    sMatrixOf = dlsym(RTLD_DEFAULT, "O2ContextGetTextRenderingMatrix");
    if (show != NULL && sMatrixOf != NULL) sShow = (void (*)(id, SEL, const void *, const void *, unsigned long)) method_setImplementation(show, (IMP) LBShow);
}
