// LogicBridge: pair kerning from the fonts' OpenType tables.
//
// Core Text kerns pairs by default (kCTKernAttributeName absent), from the 'kern' feature of the GPOS table where a font has one.
// Core Text here knew only the older 'kern' table, which none of the SF fonts has ("Fonts that carry their pair adjustments
// only in OpenType layout tables (GPOS) have none here", KTFont_FT.m): "Tr", "Ty" or "AV" of the system font stood too far apart.
//
// -[KTFont_FT kerningBetweenGlyph:andGlyph:] is where CTLine, the layout manager and the string drawing ask. For a font whose
// GPOS table has the feature 'kern' (script latn, else DFLT, default language) the pair lookups of the feature answer: type 2,
// formats 1 and 2, also behind extension lookups (type 9), first matching subtable of every lookup, the horizontal advance of the
// first glyph. Contextual kerning (types 7, 8) and variation deltas are not read; the fonts at hand have neither.
// LB_NO_PAIR_KERNING=1: the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { kCache = 2048, kLookups = 16 };
typedef struct Face {
    struct Face *next;
    CFStringRef name; size_t glyphs;       // what face it is
    int units;
    const uint8_t *t; size_t length;       // the GPOS table, kept for ever
    size_t lookups[kLookups]; int count;   // offsets of the feature's lookups; count 0: none
    _Atomic uint64_t cache[kCache];        // first << 48 | second << 32 | 1 << 16 | value
} Face;
static Face *sFaces;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static IMP sKerning;
static char kFaceKey;

static unsigned at(const Face *f, size_t o) { return o + 2 <= f->length ? (unsigned) f->t[o] << 8 | f->t[o + 1] : 0; }
static size_t at32(const Face *f, size_t o) { return (size_t) at(f, o) << 16 | at(f, o + 2); }

static void readLookups(Face *f) {
    if (f->length < 10 || at(f, 0) != 1) return;
    size_t scripts = at(f, 4), features = at(f, 6), lookups = at(f, 8), script = 0;
    for (unsigned i = 0, n = at(f, scripts); i < n; i++) {
        size_t record = scripts + 2 + 6 * i, tag = at32(f, record);
        if (tag == 'latn' || (tag == 'DFLT' && script == 0)) script = scripts + at(f, record + 4);
    }
    if (script == 0 || at(f, script) == 0) return;
    size_t language = script + at(f, script);
    for (unsigned i = 0, n = at(f, language + 4); i < n; i++) {
        unsigned index = at(f, language + 6 + 2 * i);
        if (index >= at(f, features)) continue;
        size_t record = features + 2 + 6 * index;
        if (at32(f, record) != 'kern') continue;
        size_t feature = features + at(f, record + 4);
        for (unsigned k = 0, m = at(f, feature + 2); k < m; k++) {
            unsigned lookup = at(f, feature + 4 + 2 * k);
            if (lookup >= at(f, lookups) || f->count == kLookups) continue;
            size_t offset = lookups + at(f, lookups + 2 + 2 * lookup);
            // Lookups apply in the order of the lookup list, each once.
            int p = f->count;
            while (p > 0 && f->lookups[p - 1] > offset) p--;
            if (p > 0 && f->lookups[p - 1] == offset) continue;
            memmove(f->lookups + p + 1, f->lookups + p, (size_t) (f->count - p) * sizeof(size_t));
            f->lookups[p] = offset;
            f->count++;
        }
    }
}
static int coverage(const Face *f, size_t c, unsigned glyph) {
    unsigned format = at(f, c), low = 0, high = at(f, c + 2);
    while (low < high) {
        unsigned mid = (low + high) / 2;
        if (format == 1) {
            unsigned g = at(f, c + 4 + 2 * mid);
            if (g == glyph) return (int) mid;
            if (g < glyph) low = mid + 1; else high = mid;
        } else if (format == 2) {
            size_t r = c + 4 + 6 * mid;
            if (glyph < at(f, r)) high = mid;
            else if (glyph > at(f, r + 2)) low = mid + 1;
            else return (int) (at(f, r + 4) + glyph - at(f, r));
        } else return -1;
    }
    return -1;
}
static unsigned classOf(const Face *f, size_t c, unsigned glyph) {
    if (at(f, c) == 1) {
        unsigned first = at(f, c + 2);
        return glyph >= first && glyph - first < at(f, c + 4) ? at(f, c + 6 + 2 * (glyph - first)) : 0;
    }
    if (at(f, c) != 2) return 0;
    for (unsigned low = 0, high = at(f, c + 2); low < high;) {
        unsigned mid = (low + high) / 2;
        size_t r = c + 4 + 6 * mid;
        if (glyph < at(f, r)) high = mid;
        else if (glyph > at(f, r + 2)) low = mid + 1;
        else return at(f, r + 4);
    }
    return 0;
}
static int bits(unsigned v) { return __builtin_popcount(v & 0xFF); }
// One pair subtable: whether it applies to the pair, and what it adds to the first glyph's advance.
static BOOL pairIn(const Face *f, size_t s, unsigned first, unsigned second, int *value) {
    unsigned format = at(f, s), one = at(f, s + 4), two = at(f, s + 6);
    int covered = coverage(f, s + at(f, s + 2), first);
    if (covered < 0) return NO;
    size_t record = 2 * (size_t) (bits(one) + bits(two)), found = 0;
    if (format == 1) {
        if ((unsigned) covered >= at(f, s + 8)) return NO;
        size_t set = s + at(f, s + 10 + 2 * (size_t) covered);
        for (unsigned low = 0, high = at(f, set); low < high && found == 0;) {
            unsigned mid = (low + high) / 2, g = at(f, set + 2 + (2 + record) * mid);
            if (g == second) found = set + 4 + (2 + record) * mid;
            else if (g < second) low = mid + 1; else high = mid;
        }
        if (found == 0) return NO;
    } else if (format == 2) {
        unsigned a = classOf(f, s + at(f, s + 8), first), b = classOf(f, s + at(f, s + 10), second);
        if (a >= at(f, s + 12) || b >= at(f, s + 14)) return NO;
        found = s + 16 + record * (a * (size_t) at(f, s + 14) + b);
    } else return NO;
    if (one & 4) *value += (int16_t) at(f, found + 2 * (size_t) bits(one & 3));
    return YES;
}
static int kerning(Face *f, unsigned first, unsigned second) {
    _Atomic uint64_t *slot = &f->cache[(first * 31u + second) % kCache];
    uint64_t key = (uint64_t) first << 48 | (uint64_t) second << 32 | 0x10000, known = *slot;
    if ((known & ~(uint64_t) 0xFFFF) == key) return (int16_t) (known & 0xFFFF);
    int value = 0;
    for (int i = 0; i < f->count; i++) {
        size_t lookup = f->lookups[i];
        unsigned type = at(f, lookup);
        for (unsigned k = 0, n = at(f, lookup + 4); k < n; k++) {
            size_t s = lookup + at(f, lookup + 6 + 2 * k);
            unsigned kind = type;
            if (type == 9) { kind = at(f, s + 2); s += at32(f, s + 4); }
            if (kind == 2 && pairIn(f, s, first, second, &value)) break;
        }
    }
    *slot = key | (uint16_t) (int16_t) value;
    return value;
}

static Face *faceOf(id self) {
    CGFontRef font = ((CGFontRef (*)(id, SEL)) objc_msgSend)(self, sel_registerName("copyGraphicsFont"));
    if (font == NULL) return NULL;
    CFStringRef name = CGFontCopyPostScriptName(font);
    size_t glyphs = CGFontGetNumberOfGlyphs(font);
    pthread_mutex_lock(&sLock);
    Face *f = sFaces;
    while (f && !(f->glyphs == glyphs && (f->name == name || (f->name && name && CFEqual(f->name, name))))) f = f->next;
    if (f == NULL && (f = calloc(1, sizeof *f)) != NULL) {
        CFDataRef table = CGFontCopyTableForTag(font, 'GPOS');
        f->name = name ? CFRetain(name) : NULL; f->glyphs = glyphs; f->units = CGFontGetUnitsPerEm(font);
        if (table) { f->t = CFDataGetBytePtr(table); f->length = (size_t) CFDataGetLength(table); readLookups(f); if (f->count == 0) { CFRelease(table); f->t = NULL; f->length = 0; } }
        f->next = sFaces; sFaces = f;
    }
    pthread_mutex_unlock(&sLock);
    if (name) CFRelease(name);
    CGFontRelease(font);
    return f;
}

static CGFloat LBKerning(id self, SEL cmd, CGGlyph first, CGGlyph second) {
    Face *f = (Face *) (void *) objc_getAssociatedObject(self, &kFaceKey); // (a face, never retained)
    if (f == NULL) {
        f = faceOf(self);
        if (f != NULL) objc_setAssociatedObject(self, &kFaceKey, (id) (void *) f, OBJC_ASSOCIATION_ASSIGN);
    }
    if (f == NULL || f->count == 0) return ((CGFloat (*)(id, SEL, CGGlyph, CGGlyph)) sKerning)(self, cmd, first, second);
    if (first == 0 || second == 0) return 0;
    int value = kerning(f, first, second);
    if (value == 0) return 0;
    return f->units > 0 ? value * ((CGFloat (*)(id, SEL)) objc_msgSend)(self, sel_registerName("pointSize")) / f->units : 0;
}

__attribute__((constructor)) static void LBInstallPairKerning(void) {
    if (getenv("LB_NO_PAIR_KERNING")) return;
    Class c = objc_getClass("KTFont_FT");
    unsigned count = 0;
    Method *own = c ? class_copyMethodList(c, &count) : NULL;
    for (unsigned i = 0; i < count; i++)
        if (sel_isEqual(method_getName(own[i]), sel_registerName("kerningBetweenGlyph:andGlyph:"))) sKerning = method_setImplementation(own[i], (IMP) LBKerning);
    free(own);
}
