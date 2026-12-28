// LogicBridge: work about fonts that gave the same answer every time.
//
// 1. -[O2Font_freetype fetchAdvances] loaded the outline of every glyph of a font (thousands) to learn its width, for every font
//    object that is asked for one. A font without variations has the widths in its 'hmtx' table (OpenType), where FreeType
//    takes them from. TrueType outlines go the old way (a composite glyph may take the width of a part).
// 2. +[NSFont fontWithDescriptor:size:] searched the installed fonts for every label Logic sets up again. A descriptor and a font
//    do not change; the answers are kept for a minute, unless the font is only the substitute for one that is not installed
//    (a program may register it any time): then for a quarter of a second, as the parts of a mixer ask for the same hundreds of times in a row.
// 3. Every drawn piece of text read the preference AppleFontSmoothing. It is read once a second at most.
// 4. Segoe UI stands in for Lucida Grande (fonts.conf), the font of the older plug-in windows, but its lines are 13 % higher: a line
//    of 11 pt no longer fits the 13 pt fields the plug-ins made for it, starts at the upper edge then and loses its lower edge.
//    It gets the ascent (1980/2048), descent (432/2048) and leading (0) of Lucida Grande; its glyphs stay as they are.
// LB_NO_FONT_CACHE=1: the old way. LB_VERIFY_FONTS=1: the widths are compared with the old way.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#define SEND(type, o, s) ((type (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s))
#define AT(type, object, offset) (*(type *) ((char *) (void *) (object) + (offset)))
static double seconds(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

// ---- 1
static IMP sFetch;
static ptrdiff_t oAdvances, oGlyphs;
static id tableOf(id font, uint32_t tag) { return ((id (*)(id, SEL, uint32_t)) objc_msgSend)(font, sel_registerName("copyTableForTag:"), tag); }
static unsigned be16(const uint8_t *p) { return (unsigned) p[0] << 8 | p[1]; }
static void LBFetchAdvances(id self, SEL cmd) {
    long *made = NULL, glyphs = AT(long, self, oGlyphs);
    id cff = tableOf(self, 'CFF '), variations = cff ? tableOf(self, 'fvar') : nil, header = cff && !variations ? tableOf(self, 'hhea') : nil, metrics = header ? tableOf(self, 'hmtx') : nil;
    if (metrics && glyphs > 0 && glyphs < 65536 && CFDataGetLength((CFDataRef) header) >= 36) {
        long wide = be16(CFDataGetBytePtr((CFDataRef) header) + 34);
        const uint8_t *m = CFDataGetBytePtr((CFDataRef) metrics);
        if (wide > 0 && CFDataGetLength((CFDataRef) metrics) >= wide * 4) {
            made = malloc_zone_malloc(malloc_default_zone(), sizeof(long) * (size_t) glyphs);
            for (long g = 0; made && g < glyphs; g++) made[g] = (long) be16(m + 4 * (g < wide ? g : wide - 1));
        }
    }
    if (cff) CFRelease((CFTypeRef) cff);
    if (variations) CFRelease((CFTypeRef) variations);
    if (header) CFRelease((CFTypeRef) header);
    if (metrics) CFRelease((CFTypeRef) metrics);
    if (made == NULL) { ((void (*)(id, SEL)) sFetch)(self, cmd); return; }
    static int verify = -1;
    if (verify < 0) verify = getenv("LB_VERIFY_FONTS") != NULL;
    if (verify) {
        ((void (*)(id, SEL)) sFetch)(self, cmd);
        long *old = AT(long *, self, oAdvances), bad = 0;
        for (long g = 0; g < glyphs; g++) bad += old[g] != made[g];
        fprintf(stderr, "LB_VERIFY widths: %ld glyphs, %ld differ\n", glyphs, bad);
        free(old);
    }
    AT(long *, self, oAdvances) = made;
}

// ---- 2
enum { kFonts = 128 };
typedef struct { id attributes, font; double size, until; unsigned long hash; } Kept;
static Kept sFonts[kFonts];
static IMP sFontOf;
static id key(const char *name) { return ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), name); }
static BOOL answers(id descriptor, id font, const char *attribute, const char *getter) {
    id wanted = ((id (*)(id, SEL, id)) objc_msgSend)(descriptor, sel_registerName("objectForKey:"), key(attribute));
    if (wanted == nil) return YES;
    id got = SEND(id, font, getter);
    return got != nil && (((signed char (*)(id, SEL, id)) objc_msgSend)(wanted, sel_registerName("hasPrefix:"), key(".")) || ((signed char (*)(id, SEL, id)) objc_msgSend)(wanted, sel_registerName("isEqual:"), got));
}
// (A descriptor has no -hash and -isEqual: of its own here; its attributes tell. The hash of a dictionary is only its size.)
static unsigned long hashOf(CFTypeRef value);
static void hashPair(const void *k, const void *v, void *sum) { *(unsigned long *) sum += (CFHash(k) * 31) ^ hashOf(v); }
static unsigned long hashOf(CFTypeRef value) {
    if (CFGetTypeID(value) != CFDictionaryGetTypeID()) return CFHash(value);
    unsigned long sum = 0;
    CFDictionaryApplyFunction((CFDictionaryRef) value, hashPair, &sum);
    return sum;
}
static id LBFontOf(id self, SEL cmd, id descriptor, double size) {
    if (descriptor == nil || !pthread_main_np()) return ((id (*)(id, SEL, id, double)) sFontOf)(self, cmd, descriptor, size);
    id attributes = SEND(id, descriptor, "fontAttributes");
    if (attributes == nil) return ((id (*)(id, SEL, id, double)) sFontOf)(self, cmd, descriptor, size);
    unsigned long hash = hashOf((CFTypeRef) attributes);
    double now = seconds();
    Kept *slot = &sFonts[(hash ^ hash >> 17 ^ (unsigned long) (size * 16) * 2654435761u) % kFonts];
    if (slot->font != nil && slot->hash == hash && slot->size == size && now < slot->until && (slot->attributes == attributes || CFEqual((CFTypeRef) slot->attributes, (CFTypeRef) attributes)))
        return SEND(id, SEND(id, slot->font, "retain"), "autorelease");
    id font = ((id (*)(id, SEL, id, double)) sFontOf)(self, cmd, descriptor, size);
    if (font == nil) return font;
    BOOL itself = answers(descriptor, font, "NSFontNameAttribute", "fontName") && answers(descriptor, font, "NSFontFamilyAttribute", "familyName");
    Kept old = *slot;
    *slot = (Kept) { SEND(id, attributes, "copy"), SEND(id, font, "retain"), size, now + (itself ? 60 : 0.25), hash };
    if (old.font) { SEND(void, old.font, "release"); SEND(void, old.attributes, "release"); }
    return font;
}

// ---- 3
static CFPropertyListRef (*sCopyPreference)(CFStringRef, CFStringRef, CFStringRef, CFStringRef);
static CFPropertyListRef LBCopyPreference(CFStringRef key, CFStringRef application, CFStringRef user, CFStringRef host) {
    if (!pthread_main_np() || !CFEqual(key, CFSTR("AppleFontSmoothing"))) return sCopyPreference(key, application, user, host);
    static double read;
    static CFPropertyListRef value;
    double now = seconds();
    if (read == 0 || now - read > 1) {
        CFPropertyListRef old = value;
        value = sCopyPreference(key, application, user, host);
        if (old) CFRelease(old);
        read = now;
    }
    return value ? CFRetain(value) : NULL;
}
// The pointers through which one image calls a function.
static unsigned rebind(const char *suffix, void *from, void *to) {
    unsigned done = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        size_t n = name ? strlen(name) : 0, s = strlen(suffix);
        if (n < s || strcmp(name + n - s, suffix) != 0) continue;
        const struct mach_header_64 *h = (const struct mach_header_64 *) _dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct load_command *c = (const struct load_command *) (h + 1);
        for (uint32_t k = 0; k < h->ncmds; k++, c = (const struct load_command *) ((const char *) c + c->cmdsize)) {
            if (c->cmd != LC_SEGMENT_64) continue;
            const struct segment_command_64 *g = (const struct segment_command_64 *) c;
            const struct section_64 *t = (const struct section_64 *) (g + 1);
            for (uint32_t j = 0; j < g->nsects; j++, t++) {
                uint32_t type = t->flags & SECTION_TYPE;
                if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
                void **p = (void **) (uintptr_t) (t->addr + (uint64_t) slide);
                for (uint64_t q = 0; q < t->size / 8; q++) {
                    if (p[q] != from) continue;
                    uintptr_t page = (uintptr_t) getpagesize(), at = (uintptr_t) (p + q) & ~(page - 1);
                    if (mprotect((void *) at, page, PROT_READ | PROT_WRITE) != 0) continue;
                    p[q] = to; done++;
                }
            }
        }
    }
    return done;
}

// ---- 4
static IMP sWithFace;
static ptrdiff_t oUnits, oAscent, oDescent, oLeading;
static id LBWithFace(id self, SEL cmd, void *face) {
    id font = ((id (*)(id, SEL, void *)) sWithFace)(self, cmd, face), family = font ? SEND(id, font, "copyFamilyName") : nil;
    if (family == nil) return font;
    if (CFEqual((CFTypeRef) family, CFSTR("Segoe UI"))) {
        long units = AT(long, font, oUnits);
        AT(long, font, oAscent) = (units * 1980 + 1024) / 2048;
        AT(long, font, oDescent) = -((units * 432 + 1024) / 2048);
        AT(long, font, oLeading) = 0;
    }
    CFRelease((CFTypeRef) family);
    return font;
}
static BOOL whole(Class c, const char *name, ptrdiff_t *offset) {
    Ivar v = c ? class_getInstanceVariable(c, name) : NULL;
    if (v == NULL || strcmp(ivar_getTypeEncoding(v), "q") != 0) return NO;
    *offset = ivar_getOffset(v);
    return YES;
}

__attribute__((constructor)) static void LBInstallFontCache(void) {
    if (getenv("LB_NO_FONT_CACHE")) return;
    Class free_type = objc_getClass("O2Font_freetype"), base = objc_getClass("O2Font"), font = objc_getClass("NSFont");
    Ivar a = base ? class_getInstanceVariable(base, "_advances") : NULL, g = base ? class_getInstanceVariable(base, "_numberOfGlyphs") : NULL;
    Method fetch = free_type ? class_getInstanceMethod(free_type, sel_registerName("fetchAdvances")) : NULL;
    if (a && g && fetch && class_getInstanceMethod(free_type, sel_registerName("copyTableForTag:"))) {
        oAdvances = ivar_getOffset(a); oGlyphs = ivar_getOffset(g);
        sFetch = method_setImplementation(fetch, (IMP) LBFetchAdvances);
    }
    Method made = free_type ? class_getInstanceMethod(free_type, sel_registerName("initWithFace:")) : NULL;
    if (made && whole(base, "_unitsPerEm", &oUnits) && whole(base, "_ascent", &oAscent) && whole(base, "_descent", &oDescent) && whole(base, "_leading", &oLeading)) sWithFace = method_setImplementation(made, (IMP) LBWithFace);
    else fprintf(stderr, "LB_FONT_CACHE no font metrics\n");
    Method of = font ? class_getClassMethod(font, sel_registerName("fontWithDescriptor:size:")) : NULL;
    if (of) sFontOf = method_setImplementation(of, (IMP) LBFontOf);
    sCopyPreference = (__typeof__(sCopyPreference)) dlsym(RTLD_DEFAULT, "CFPreferencesCopyValue");
    if (sCopyPreference && rebind("/Onyx2D", (void *) sCopyPreference, (void *) LBCopyPreference) == 0) fprintf(stderr, "LB_FONT_CACHE no preference pointer\n");
}
