// LogicBridge R540: images of another colour space.
//
// Before Onyx2D draws an image whose colour space has another name than that of the bitmap it converts each pixel, with six powers per pixel.
// The icons of a mixer are such images, and a new one is made whenever its strips are set up; they hold a few dozen different colours. The
// colours that were converted are remembered (their pixel tells: 8 bits a component), the rest is as in createImageInSurfaceSpace
// (O2Context_builtin.m). LB_NO_IMAGE_SPACE=1: the old way. LB_VERIFY_SPACE=1: every pixel is converted, and compared.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define AT(type, object, offset) (*(type *) ((char *) (void *) (object) + (offset)))
typedef struct { uint8_t b, g, r, a; } Pixel;
typedef struct { bool isGray, isExtended; int transfer; double gamma, toXYZ[9], fromXYZ[9]; } Profile;
static void (*sDraw)(id, SEL, id, CGRect);
static ptrdiff_t oSurface;
static struct {
    id (*space)(id); CFStringRef (*name)(id); signed char (*profile)(id, Profile *); bool (*named)(const char *, Profile *); int (*model)(id); id (*mask)(id);
    size_t (*width)(id), (*height)(id); void (*convert)(const Profile *, const Profile *, const double *, double *); Pixel *(*read)(id, int, int, Pixel *, int);
    id (*provider)(void *, const void *, size_t, void (*)(void *, const void *, size_t)); void (*dropProvider)(id), (*dropImage)(id); signed char (*smooth)(id);
    uint8_t *(*bytes)(id); size_t (*rowBytes)(id);
    id (*make)(size_t, size_t, size_t, size_t, size_t, id, unsigned, id, const double *, signed char, int);
} f;
static void freeBytes(void *info, const void *data, size_t size) { free(info); }
static BOOL look(id space, CFStringRef *name, Profile *profile) { // profileForImageSpace
    *name = f.name(space);
    if (*name != NULL) return f.profile(space, profile);
    if (f.model(space) != kCGColorSpaceModelRGB) return NO;
    *name = CFSTR("kCGColorSpaceSRGB");
    return f.named("kCGColorSpaceSRGB", profile);
}
static uint32_t converted(const Profile *from, const Profile *to, Pixel p) {
    uint8_t out[4];
    double a = p.a / 255.0;
    double in[3] = {0, 0, 0}, result[3] = {0, 0, 0};
    if (a > 0) {
        in[0] = p.r / 255.0 / a; in[1] = p.g / 255.0 / a; in[2] = p.b / 255.0 / a;
        f.convert(from, to, in, result);
    }
    for (int i = 0; i < 3; i++) out[i] = (uint8_t) floor(fmin(fmax(result[i], 0), 1) * a * 255 + 0.5);
    out[3] = p.a;
    uint32_t all;
    memcpy(&all, out, 4);
    return all;
}
enum { kKept = 8192 };
static void LBConvertAndDraw(id self, SEL cmd, id image, CGRect rect) {
    id surface = AT(id, self, oSurface), to = surface ? f.space(surface) : nil, from = image ? f.space(image) : nil;
    CFStringRef toName, fromName;
    Profile toProfile, fromProfile;
    size_t width = image ? f.width(image) : 0, height = image ? f.height(image) : 0;
    if (!pthread_main_np() || to == nil || from == nil || to == from || width == 0 || height == 0 || width > 4096 || height > 4096 || f.mask(image) != nil ||
        CGImageGetBitsPerPixel((CGImageRef) image) != 32 || CGImageGetBitsPerComponent((CGImageRef) image) != 8 || !look(to, &toName, &toProfile) || !look(from, &fromName, &fromProfile) ||
        CFEqual(toName, fromName) || toProfile.isGray || fromProfile.isGray) { sDraw(self, cmd, image, rect); return; }
    static CFStringRef keptTo, keptFrom;
    static uint32_t keptIn[kKept], keptOut[kKept];
    if (keptTo == NULL || !CFEqual(keptTo, toName) || !CFEqual(keptFrom, fromName)) {
        if (keptTo) { CFRelease(keptTo); CFRelease(keptFrom); }
        keptTo = CFStringCreateCopy(NULL, toName);
        keptFrom = CFStringCreateCopy(NULL, fromName);
        memset(keptIn, 0, sizeof keptIn); // (nothing drawn stays nothing)
        memset(keptOut, 0, sizeof keptOut);
    }
    static int verify = -1;
    if (verify < 0) verify = getenv("LB_VERIFY_SPACE") != NULL;
    uint32_t *bytes = malloc(width * height * 4);
    Pixel *span = malloc(width * sizeof(Pixel));
    size_t bad = 0;
    if (bytes == NULL || span == NULL) { free(bytes); free(span); sDraw(self, cmd, image, rect); return; }
    for (size_t y = 0; y < height; y++) {
        Pixel *row = f.read(image, 0, (int) y, span, (int) width);
        if (row == NULL) row = span;
        uint32_t *out = bytes + y * width;
        for (size_t x = 0; x < width; x++) {
            uint32_t p;
            memcpy(&p, row + x, 4);
            unsigned at = (p * 2654435761u) >> 19;
            if (keptIn[at] != p) { keptIn[at] = p; keptOut[at] = converted(&fromProfile, &toProfile, row[x]); }
            out[x] = keptOut[at];
            if (verify && out[x] != converted(&fromProfile, &toProfile, row[x])) bad++;
        }
    }
    free(span);
    if (verify) {
        static unsigned images;
        if (++images % 20 == 1 || bad) fprintf(stderr, "LB_VERIFY_SPACE %u images, %zu pixels differ\n", images, bad);
    }
    id provider = f.provider(bytes, bytes, width * height * 4, freeBytes);
    id copy = f.make(width, height, 8, 32, width * 4, to, kCGImageAlphaPremultipliedLast, provider, NULL, f.smooth(image), 0);
    f.dropProvider(provider);
    if (copy == nil) { sDraw(self, cmd, image, rect); return; }
    ((void (*)(id, SEL, id, CGRect)) objc_msgSend)(self, sel_registerName("drawImageAsIs:inRect:"), copy, rect);
    f.dropImage(copy);
}
// ---- images drawn in another size (R555) ----
// Logic draws the icons of its tracks from large images, resampled pixel by pixel whenever a track header is drawn: a third of the time the
// headers take while the tracks are zoomed. What came out is kept (as the pixels the image leaves on an empty bitmap) and laid over the next
// time the same image is drawn in the same size at the same place within a pixel. LB_NO_SCALED_IMAGES=1: the old way. LB_VERIFY_SCALED=1:
// compared with what Onyx2D draws (where it takes the nearest pixel, a tie between two may go the other way).
static ptrdiff_t oState, oLayers, oMask, oView, oDevice, oBlend, oAlpha, oQuality, oAntialias, oAntialiasQuality;
static BOOL sScaled;
static Class sPlainImage;
typedef struct { uint64_t pixels, spaces; double a, d, x, y, w, h; uint32_t info, rows, width, height; int quality, antialias, antialiasQuality; } Key;
typedef struct { Key key; uint32_t *bytes; long width, height, x, y; uint64_t used; } Kept;
enum { kScaled = 384, kMostBytes = 24 << 20 };
static Kept kept[kScaled];
static size_t keptBytes;
static uint64_t uses;
static uint64_t hashOf(const uint8_t *p, size_t size) {
    uint64_t h[4] = {1, 2, 3, 4};
    size_t i = 0;
    for (; i + 32 <= size; i += 32) for (int k = 0; k < 4; k++) {
        uint64_t v;
        memcpy(&v, p + i + k * 8, 8);
        h[k] = (h[k] ^ v) * 0x9E3779B97F4A7C15ull;
        h[k] ^= h[k] >> 32;
    }
    for (; i < size; i++) h[0] = (h[0] ^ p[i]) * 0x100000001B3ull;
    uint64_t all = size;
    for (int k = 0; k < 4; k++) { all = (all ^ h[k]) * 0x9E3779B97F4A7C15ull; all ^= all >> 29; }
    return all;
}
static void forget(Kept *k) {
    if (k->bytes) keptBytes -= (size_t) (k->width * k->height * 4);
    free(k->bytes);
    memset(k, 0, sizeof *k);
}
static BOOL LBDrawScaled(id self, SEL cmd, id image, CGRect rect) {
    static BOOL making;
    id surface = AT(id, self, oSurface), state = AT(id, self, oState), layers = AT(id, self, oLayers);
    if (!sScaled || making || image == nil || surface == nil || state == nil || !pthread_main_np() || AT(id, self, oMask) != nil || (layers && ((unsigned long (*)(id, SEL)) objc_msgSend)(layers, sel_registerName("count")) > 0) ||
        AT(int, state, oBlend) != 0 || AT(CGFloat, state, oAlpha) != 1 || CGImageIsMask((CGImageRef) image) || CGImageGetDecode((CGImageRef) image) != NULL || f.mask(image) != nil) return NO;
    // (The surface of a transparency layer is laid over in a way of its own, and changes all the time.)
    if (object_getClass(image) != sPlainImage) return NO;
    const size_t w = f.width(image), h = f.height(image), rows = CGImageGetBytesPerRow((CGImageRef) image);
    if (w < 2 || h < 2 || w > 512 || h > 512 || CGImageGetBitsPerPixel((CGImageRef) image) != 32 || CGImageGetBitsPerComponent((CGImageRef) image) != 8) return NO;
    const uint32_t kind = CGImageGetBitmapInfo((CGImageRef) surface);
    if (CGImageGetBitsPerPixel((CGImageRef) surface) != 32 || (kind & kCGBitmapByteOrderMask) != kCGBitmapByteOrder32Little ||
        ((kind & kCGBitmapAlphaInfoMask) != kCGImageAlphaPremultipliedFirst && (kind & kCGBitmapAlphaInfoMask) != kCGImageAlphaNoneSkipFirst)) return NO;
    const CGAffineTransform t = AT(CGAffineTransform, state, oDevice);
    if (fabs(t.b) > 1e-9 || fabs(t.c) > 1e-9 || !(rect.size.width > 0) || !(rect.size.height > 0)) return NO;
    const double x0 = rect.origin.x * t.a + t.tx, x1 = (rect.origin.x + rect.size.width) * t.a + t.tx, y0 = rect.origin.y * t.d + t.ty, y1 = (rect.origin.y + rect.size.height) * t.d + t.ty;
    const double left = fmin(x0, x1), right = fmax(x0, x1), top = fmin(y0, y1), bottom = fmax(y0, y1);
    if (!(right - left > 0.5) || !(bottom - top > 0.5) || right - left > 512 || bottom - top > 512 || !(fabs(left) < 1e6) || !(fabs(top) < 1e6)) return NO;
    if (fabs(right - left - w) < 1e-3 && fabs(bottom - top - h) < 1e-3 && fabs(left - round(left)) < 1e-4 && fabs(top - round(top)) < 1e-4) return NO; // pixel for pixel: fast already
    const uint8_t *bytes = ((const uint8_t *(*)(id, SEL)) objc_msgSend)(image, sel_registerName("directBytes"));
    id data = ((id (*)(id, SEL)) objc_msgSend)(image, sel_registerName("directData"));
    if (bytes == NULL || data == nil || ((unsigned long (*)(id, SEL)) objc_msgSend)(data, sel_registerName("length")) < rows * h) return NO;
    const long ix = (long) floor(left), iy = (long) floor(top); // the size is part of the kept picture, see below
    long wide = (long) ceil(right) - ix + 1, high = (long) ceil(bottom) - iy + 1;
    // (To 1/1024 of a pixel: what differs by less looks the same, and the sums above are not exact.)
    CFStringRef from = f.name(f.space(image)), to = f.name(f.space(surface));
    Key key;
    memset(&key, 0, sizeof key);
    key.pixels = hashOf(bytes, rows * h); key.spaces = (from ? CFHash(from) : 1) * 31 + (to ? CFHash(to) : 1);
    key.a = t.a > 0 ? 1 : -1; key.d = t.d > 0 ? 1 : -1; key.x = round((left - ix) * 1024); key.y = round((top - iy) * 1024); key.w = round((right - left) * 1024); key.h = round((bottom - top) * 1024);
    key.info = CGImageGetBitmapInfo((CGImageRef) image) | (f.smooth(image) ? 0x80000000u : 0); key.rows = (uint32_t) rows; key.width = (uint32_t) w; key.height = (uint32_t) h;
    key.quality = AT(int, state, oQuality); key.antialias = AT(signed char, state, oAntialias) != 0; key.antialiasQuality = AT(int, state, oAntialiasQuality);
    Kept *found = NULL, *oldest = kept;
    for (Kept *k = kept; k < kept + kScaled; k++) {
        if (k->bytes && memcmp(&k->key, &key, sizeof key) == 0) { found = k; break; }
        if (k->used < oldest->used) oldest = k;
    }
    static unsigned made, drawn;
    if (found == NULL) {
        CGContextRef c = CGBitmapContextCreate(NULL, (size_t) wide, (size_t) high, 8, 0, (CGColorSpaceRef) f.space(surface), kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        id its = c ? AT(id, (id) c, oState) : nil;
        if (its == nil) { if (c) CGContextRelease(c); return NO; }
        CGAffineTransform moved = t;
        moved.tx -= ix; moved.ty -= iy;
        AT(CGAffineTransform, its, oDevice) = moved;
        AT(int, its, oQuality) = key.quality;
        AT(signed char, its, oAntialias) = AT(signed char, state, oAntialias);
        AT(int, its, oAntialiasQuality) = key.antialiasQuality;
        making = YES;
        ((void (*)(id, SEL, id, CGRect)) objc_msgSend)((id) c, cmd, image, rect);
        making = NO;
        const uint8_t *result = CGBitmapContextGetData(c);
        const size_t line = CGBitmapContextGetBytesPerRow(c);
        uint32_t *copy = result ? malloc((size_t) (wide * high * 4)) : NULL;
        if (copy) for (long y = 0; y < high; y++) memcpy(copy + y * wide, result + (size_t) y * line, (size_t) wide * 4);
        CGContextRelease(c);
        if (copy == NULL) return NO;
        forget(oldest);
        while (keptBytes + (size_t) (wide * high * 4) > kMostBytes) {
            Kept *first = NULL;
            for (Kept *k = kept; k < kept + kScaled; k++) if (k->bytes && (first == NULL || k->used < first->used)) first = k;
            if (first == NULL) break;
            forget(first);
        }
        *oldest = (Kept) {key, copy, wide, high, 0, 0, 0};
        keptBytes += (size_t) (wide * high * 4);
        found = oldest;
        made++;
    }
    drawn++;
    found->used = ++uses;
    // (Two places that are the same to 1/1024 of a pixel may round up to sizes one apart: the kept picture's own size counts, R556. Before,
    // the last row or column was read from behind it.)
    wide = found->width; high = found->height;
    // Laid over what is there, inside the clip.
    const int *v = &AT(int, self, oView);
    const long W = (long) f.width(surface), H = (long) f.height(surface);
    const long l = (long) fmax(ix, fmax(v[0], 0)), r = (long) fmin(ix + wide, fmin((double) v[0] + v[2], W)), u = (long) fmax(iy, fmax(v[1], 0)), b = (long) fmin(iy + high, fmin((double) v[1] + v[3], H));
    uint8_t *pixels = f.bytes(surface);
    const size_t line = f.rowBytes(surface);
    static int verify = -1;
    if (verify < 0) verify = getenv("LB_VERIFY_SCALED") != NULL;
    uint8_t *right_way = NULL, *old = NULL;
    if (pixels == NULL) return NO;
    if (l >= r || u >= b) return YES;
    if (verify) {
        uint8_t *before = malloc(line * (size_t) H);
        right_way = malloc(line * (size_t) H);
        memcpy(before, pixels, line * (size_t) H);
        making = YES;
        LBConvertAndDraw(self, cmd, image, rect);
        making = NO;
        memcpy(right_way, pixels, line * (size_t) H);
        memcpy(pixels, before, line * (size_t) H);
        old = before;
    }
    for (long y = u; y < b; y++) {
        const uint32_t *source = found->bytes + (y - iy) * wide + (l - ix);
        uint32_t *target = (uint32_t *) (void *) (pixels + (size_t) y * line) + l;
        for (long i = 0; i < r - l; i++) {
            uint32_t pixel = source[i], under = target[i], keep = 255 - (pixel >> 24);
            uint32_t rb = (under & 0x00FF00FF) * keep + 0x00800080, ag = ((under >> 8) & 0x00FF00FF) * keep + 0x00800080;
            rb = ((rb + ((rb >> 8) & 0x00FF00FF)) >> 8) & 0x00FF00FF;
            ag = (ag + ((ag >> 8) & 0x00FF00FF)) & 0xFF00FF00;
            target[i] = pixel + rb + ag;
        }
    }
    if (right_way) {
        int most = 0;
        size_t bad = 0;
        for (size_t i = 0; i < line * (size_t) H; i++) { int n = abs(pixels[i] - right_way[i]); if (n > 1) bad++; if (n > most) most = n; }
        if (most > 2 || drawn % 200 == 1) fprintf(stderr, "LB_VERIFY_SCALED %u drawn, %u made, %zu bytes kept: %zux%zu at %.3f,%.3f %.3fx%.3f: most %d, %zu bytes by more than 1\n", drawn, made, keptBytes, w, h, left, top, right - left, bottom - top, most, bad);
        free(right_way); free(old);
    }
    return YES;
}
static void LBDrawImage(id self, SEL cmd, id image, CGRect rect) {
    if (!LBDrawScaled(self, cmd, image, rect)) LBConvertAndDraw(self, cmd, image, rect);
}
static BOOL LBFindScaled(void) {
    Class context = objc_getClass("O2Context_builtin"), base = objc_getClass("O2Context"), state = objc_getClass("O2GState");
    struct { Class cls; const char *name, *type; ptrdiff_t *to; } ivars[] = {{base, "_layerStack", "@", &oLayers}, {base, "_currentState", "@", &oState}, {context, "_clipMask", "@", &oMask}, {context, "_vpx", "i", &oView},
        {state, "_deviceSpaceTransform", "{", &oDevice}, {state, "_blendMode", "", &oBlend}, {state, "_alpha", "d", &oAlpha}, {state, "_interpolationQuality", "", &oQuality}, {state, "_shouldAntialias", "", &oAntialias},
        {state, "_antialiasingQuality", "i", &oAntialiasQuality}};
    for (unsigned i = 0; i < sizeof ivars / sizeof *ivars; i++) {
        Ivar v = ivars[i].cls ? class_getInstanceVariable(ivars[i].cls, ivars[i].name) : NULL;
        const char *type = v ? ivar_getTypeEncoding(v) : NULL;
        if (type == NULL || strncmp(type, ivars[i].type, strlen(ivars[i].type)) != 0) { fprintf(stderr, "LB_SCALED_IMAGES not installed: %s\n", ivars[i].name); return NO; }
        *ivars[i].to = ivar_getOffset(v);
    }
    Class image = sPlainImage = objc_getClass("O2Image");
    return getenv("LB_NO_SCALED_IMAGES") == NULL && image && class_getInstanceMethod(image, sel_registerName("directBytes")) && class_getInstanceMethod(image, sel_registerName("directData"));
}
__attribute__((constructor)) static void LBInstallImageSpace(void) {
    if (getenv("LB_NO_IMAGE_SPACE")) return;
    Class c = objc_getClass("O2Context_builtin"), bitmap = objc_getClass("O2BitmapContext");
    Ivar s = bitmap ? class_getInstanceVariable(bitmap, "_surface") : NULL;
    Method m = c ? class_getInstanceMethod(c, sel_registerName("drawImage:inRect:")) : NULL;
    struct { void *to; const char *name; } all[] = {{&f.space, "O2ImageGetColorSpace"}, {&f.name, "O2ColorSpaceGetName"}, {&f.profile, "O2ColorSpaceGetColorProfile"}, {&f.named, "O2ColorProfileForName"},
        {&f.model, "O2ColorSpaceGetModel"}, {&f.mask, "O2ImageGetMask"}, {&f.width, "O2ImageGetWidth"}, {&f.height, "O2ImageGetHeight"}, {&f.convert, "O2ColorProfileConvert"}, {&f.read, "O2Image_read_argb8u"},
        {&f.provider, "O2DataProviderCreateWithData"}, {&f.dropProvider, "O2DataProviderRelease"}, {&f.dropImage, "O2ImageRelease"}, {&f.smooth, "O2ImageGetShouldInterpolate"}, {&f.make, "O2ImageCreate"}, {&f.bytes, "O2SurfaceGetPixelBytes"}, {&f.rowBytes, "O2SurfaceGetBytesPerRow"}};
    BOOL complete = s && m && class_getInstanceMethod(c, sel_registerName("drawImageAsIs:inRect:"));
    for (unsigned i = 0; complete && i < sizeof all / sizeof *all; i++) if ((*(void **) all[i].to = dlsym(RTLD_DEFAULT, all[i].name)) == NULL) complete = NO;
    if (!complete) { fprintf(stderr, "LB_IMAGE_SPACE not installed\n"); return; }
    oSurface = ivar_getOffset(s);
    sScaled = LBFindScaled();
    sDraw = (void (*)(id, SEL, id, CGRect)) method_setImplementation(m, (IMP) LBDrawImage);
}
