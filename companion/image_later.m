// LogicBridge R569: images are decoded beside the main thread.
//
// ImageIO gives an application its image at once and decodes the pixels when they are first needed; the image source of Onyx2D decoded a TIFF or PNG
// file before it answered. A plug-in's window is made of dozens of such files (one picture holds many parts, which are cut out of it), and opening one
// waited 100 to 200 ms for that. Now -createImageAtIndex:options: answers with an image of the right size and format whose data provider gets its
// bytes from the same decoder on another thread; who needs the pixels before waits for that one image, or decodes it if nobody has begun.
// O2ImageCreateWithImageInRect cuts the same way: an image cut out of one that is not decoded yet copies its rows when they are first needed.
// Files of the program's own bundle are mapped, not read, and their images are kept (kBudget): the second window with the same pictures finds them
// decoded, and what is cut out of such a picture is copied when it is drawn, not before.
// Small images, and formats whose result cannot be told from the header, are decoded at once as before. LB_NO_LATER_IMAGES=1: the old way.
// LB_VERIFY_LATER=1: every image is decoded at once as well, and compared. LB_TRACE_LATER=1: a line for every image and every wait.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#define AT(type, object, offset) (*(type *) ((char *) (void *) (object) + (offset)))
#define SEND(type, object, name) ((type (*)(id, SEL)) objc_msgSend)((object), sel_registerName(name))
extern void *objc_autoreleasePoolPush(void);
extern void objc_autoreleasePoolPop(void *);
extern id objc_retain(id);
extern void objc_release(id);

enum { kWaiting, kRunning, kDone };
typedef struct { // what a provider's bytes come from
    int users, state;
    id source; unsigned long index; IMP decode; SEL sel;      // an image source and the image in it, or
    id whole; size_t x, y; bool cut;                          // the image this one is cut out of (x in bytes)
    size_t row, rows, wholeRow;                               // the image's own bytes per row and height
    uint8_t *bytes;                                           // (malloc) once decoded
    id image;                                                 // the decoded image, whose bytes are used where they are
    id reference;                                             // LB_VERIFY_LATER: decoded at once
} Job;
static struct {
    id (*make)(size_t, size_t, size_t, size_t, size_t, id, unsigned, id, const double *, signed char, int); id (*rgb)(void), (*gray)(void); void (*dropProvider)(id);
} f;
static size_t (*sWidth)(id), (*sHeight)(id);
static Class sLater;
static ptrdiff_t oJob, oSequential, oReader, oPNG;
static struct { ptrdiff_t bpc, bpp, row, space, info, provider, decode, smooth, intent, bytes, length, headroom; } o;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t sReady = PTHREAD_COND_INITIALIZER;
static bool sTrace, sVerify;
static double now(void) { return CFAbsoluteTimeGetCurrent() * 1000; }

static void drop(Job *j) {
    pthread_mutex_lock(&sLock);
    const int left = --j->users;
    pthread_mutex_unlock(&sLock);
    if (left) return;
    objc_release(j->source); objc_release(j->whole); objc_release(j->image); objc_release(j->reference);
    free(j->bytes); free(j);
}
static const uint8_t *directBytes(id image) { return SEND(const uint8_t *, image, "directBytes"); }
static size_t directLength(id image) { return SEND(unsigned long, SEND(id, image, "directData"), "length"); }
static void work(Job *j) { // (by whoever claimed it)
    void *pool = objc_autoreleasePoolPush();
    const size_t size = j->row * j->rows;
    if (j->cut) {
        const uint8_t *from = directBytes(j->whole);
        uint8_t *to = malloc(size ? size : 1);
        if (from && directLength(j->whole) >= (j->y + j->rows - 1) * j->wholeRow + j->x + j->row) for (size_t y = 0; y < j->rows; y++) memcpy(to + y * j->row, from + (j->y + y) * j->wholeRow + j->x, j->row);
        else memset(to, 0, size);
        j->bytes = to;
        objc_release(j->whole); j->whole = nil;
    } else {
        id image = ((id (*)(id, SEL, unsigned long, id)) j->decode)(j->source, j->sel, j->index, nil);
        if (image && directBytes(image) && directLength(image) >= size) j->image = image;
        else { // a broken file: nothing is drawn (the old way answered no image)
            fprintf(stderr, "LB_LATER an image could not be decoded\n");
            objc_release(image);
            j->bytes = calloc(size ? size : 1, 1);
        }
        objc_release(j->source); j->source = nil; // (the file's bytes)
    }
    objc_autoreleasePoolPop(pool);
}
static bool claim(Job *j) { pthread_mutex_lock(&sLock); const bool mine = j->state == kWaiting; if (mine) j->state = kRunning; pthread_mutex_unlock(&sLock); return mine; }
static void finish(Job *j) { pthread_mutex_lock(&sLock); j->state = kDone; pthread_cond_broadcast(&sReady); pthread_mutex_unlock(&sLock); }
static void beside(void *info) { // on a thread of the pool
    Job *j = info;
    pthread_mutex_lock(&sLock); const bool wanted = j->users > 1; pthread_mutex_unlock(&sLock); // (its image can be gone by now)
    if (wanted && claim(j)) { work(j); finish(j); }
    drop(j);
}

// ---------------------------------------------------------------- the provider: O2DataProvider whose bytes come when they are asked for
static Job *jobOf(id self) { return AT(Job *, self, oJob); }
static void fill(id self, SEL _cmd) {
    Job *j = jobOf(self);
    if (j == NULL) return;
    static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER; // (two threads can draw the same image for the first time)
    const double began = sTrace ? now() : 0;
    const bool mine = claim(j);
    if (mine) { work(j); finish(j); }
    else { pthread_mutex_lock(&sLock); while (j->state != kDone) pthread_cond_wait(&sReady, &sLock); pthread_mutex_unlock(&sLock); }
    pthread_mutex_lock(&one);
    if (AT(signed char, self, oSequential)) {
        const size_t size = j->row * j->rows;
        const uint8_t *bytes = j->image ? directBytes(j->image) : j->bytes;
        if (sVerify && j->reference && (directLength(j->reference) < size || memcmp(bytes, directBytes(j->reference), size) != 0)) fprintf(stderr, "LB_LATER differs: %zu x %zu\n", j->row, j->rows);
        CFDataRef data = j->image ? (CFDataRef) objc_retain(SEND(id, j->image, "directData")) : CFDataCreateWithBytesNoCopy(NULL, bytes, (CFIndex) size, kCFAllocatorMalloc);
        j->bytes = NULL; // (the data owns them now)
        struct objc_super up = {self, class_getSuperclass(sLater)};
        ((id (*)(struct objc_super *, SEL, id)) objc_msgSendSuper)(&up, sel_registerName("initWithData:"), (id) data);
        CFRelease(data);
        __sync_synchronize();
        AT(signed char, self, oSequential) = 0;
        if (sTrace && now() - began > 0.3) fprintf(stderr, "LB_LATER %s %.1f ms for %zu x %zu%s\n", mine ? "decoded at the first look" : "waited", now() - began, j->row, j->rows, j->cut ? " (cut)" : "");
    }
    pthread_mutex_unlock(&one);
}
static void laterMaterialize(id self, SEL _cmd) { if (__atomic_load_n(&AT(signed char, self, oSequential), __ATOMIC_ACQUIRE)) fill(self, _cmd); }
static id laterCopy(id self, SEL _cmd) { laterMaterialize(self, _cmd); return (id) CFDataCreateCopy(NULL, (CFDataRef) SEND(id, self, "data")); }
static void laterDealloc(id self, SEL _cmd) {
    Job *j = jobOf(self);
    AT(Job *, self, oJob) = NULL;
    AT(signed char, self, oSequential) = 0;
    struct objc_super up = {self, class_getSuperclass(sLater)};
    ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&up, _cmd);
    if (j) drop(j);
}
static id providerFor(Job *j) {
    id p = class_createInstance(sLater, 0);
    AT(Job *, p, oJob) = j;
    AT(signed char, p, oSequential) = 1;
    return p;
}

// ---------------------------------------------------------------- the pictures of the program's own bundle, kept between two windows
enum { kKept = 2 /* images per file */, kMapWhole = 0x02000000 /* host: the whole file, also when its length is no multiple of a page */ };
typedef struct Picture { struct Picture *next; char *path; id source, images[kKept]; size_t bytes; uint64_t used; } Picture;
static const size_t kBudget = 192u << 20; // bytes of decoded pixels
static Picture *sPictures[512];
static size_t sKept;
static uint64_t sClock;
static pthread_mutex_t sShelf = PTHREAD_MUTEX_INITIALIZER;
static unsigned slotOf(const char *path) { unsigned h = 5381; for (; *path; path++) h = h * 33 + (unsigned char) *path; return h % 512; }
static const char *bundlePath(void) { // "/…/Logic Pro.app/"
    static char path[PATH_MAX + 2]; static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFBundleRef main = CFBundleGetMainBundle(); CFURLRef url = main ? CFBundleCopyBundleURL(main) : NULL;
        if (url && CFURLGetFileSystemRepresentation(url, true, (UInt8 *) path, PATH_MAX) && strlen(path) > 5 && strcmp(path + strlen(path) - 4, ".app") == 0) strcat(path, "/"); else path[0] = 0;
        if (url) CFRelease(url);
    });
    return path;
}
static id keptImage(id source, unsigned long index) {
    if (index >= kKept) return nil;
    id found = nil;
    pthread_mutex_lock(&sShelf);
    for (unsigned i = 0; i < 512 && !found; i++) for (Picture *p = sPictures[i]; p; p = p->next) if (p->source == source) { found = objc_retain(p->images[index]); p->used = ++sClock; i = 512; break; }
    pthread_mutex_unlock(&sShelf);
    return found;
}
static void freePicture(Picture *p) { for (int i = 0; i < kKept; i++) objc_release(p->images[i]); objc_release(p->source); free(p->path); free(p); }
static void keepImage(id source, unsigned long index, id image, size_t bytes) {
    if (index >= kKept || image == nil) return;
    Picture *gone = NULL;
    pthread_mutex_lock(&sShelf);
    for (unsigned i = 0; i < 512; i++) for (Picture *p = sPictures[i]; p; p = p->next) if (p->source == source) {
        if (p->images[index] == nil) { p->images[index] = objc_retain(image); p->bytes += bytes; sKept += bytes; }
        i = 512; break;
    }
    while (sKept > kBudget) { // the one nobody asked for the longest time goes first
        Picture **oldest = NULL;
        for (unsigned i = 0; i < 512; i++) for (Picture **p = &sPictures[i]; *p; p = &(*p)->next) if ((*p)->bytes && (*p)->source != source && (!oldest || (*p)->used < (*oldest)->used)) oldest = p;
        if (!oldest) break;
        Picture *p = *oldest; *oldest = p->next; sKept -= p->bytes; p->next = gone; gone = p;
    }
    pthread_mutex_unlock(&sShelf);
    while (gone) { Picture *p = gone; gone = p->next; freePicture(p); }
}
static void unmap(void *bytes, void *info) { munmap(bytes, (size_t) (uintptr_t) info); }
static IMP sFromURL;
static id sourceFromURL(id self, SEL _cmd, id url, id options) {
    char path[PATH_MAX]; const char *bundle = bundlePath();
    struct stat st;
    if (url == nil || !bundle[0] || !CFURLGetFileSystemRepresentation((CFURLRef) url, true, (UInt8 *) path, sizeof path) || strncmp(path, bundle, strlen(bundle)) != 0)
        return ((id (*)(id, SEL, id, id)) sFromURL)(self, _cmd, url, options);
    const unsigned slot = slotOf(path);
    id found = nil;
    pthread_mutex_lock(&sShelf);
    for (Picture *p = sPictures[slot]; p; p = p->next) if (strcmp(p->path, path) == 0) { found = objc_retain(p->source); p->used = ++sClock; break; }
    pthread_mutex_unlock(&sShelf);
    if (found) return found;
    id made = nil;
    const int file = open(path, O_RDONLY);
    if (file >= 0) {
        if (fstat(file, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {
            void *bytes = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE | kMapWhole, file, 0);
            if (bytes != MAP_FAILED) {
                CFAllocatorContext context = {0, (void *) (uintptr_t) st.st_size, NULL, NULL, NULL, NULL, NULL, unmap, NULL};
                CFAllocatorRef end = CFAllocatorCreate(NULL, &context);
                CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, bytes, (CFIndex) st.st_size, end);
                CFRelease(end);
                id provider = ((id (*)(id, SEL, id)) objc_msgSend)(SEND(id, objc_getClass("O2DataProvider"), "alloc"), sel_registerName("initWithData:"), (id) data);
                CFRelease(data);
                made = ((id (*)(id, SEL, id, id)) objc_msgSend)(self, sel_registerName("newImageSourceWithDataProvider:options:"), provider, options);
                f.dropProvider(provider);
            }
        }
        close(file);
    }
    if (sTrace && made == nil) fprintf(stderr, "LB_LATER could not be mapped: %s\n", path);
    if (made == nil && (made = ((id (*)(id, SEL, id, id)) sFromURL)(self, _cmd, url, options)) == nil) return nil;
    const char *kind = object_getClassName(made);
    if (strcmp(kind, "O2ImageSource_TIFF") != 0 && strcmp(kind, "O2ImageSource_PNG") != 0) return made;
    Picture *p = calloc(1, sizeof *p);
    p->path = strdup(path); p->source = objc_retain(made);
    pthread_mutex_lock(&sShelf);
    p->used = ++sClock; p->next = sPictures[slot]; sPictures[slot] = p;
    pthread_mutex_unlock(&sShelf);
    return made;
}

// ---------------------------------------------------------------- the image sources
static IMP sTIFF, sPNG;
enum { kSmall = 4096, kSmallPNG = 512 }; // pixels; below that a decode costs less than handing it over
static id answer(id self, SEL _cmd, unsigned long index, id options, IMP decode, size_t width, size_t height, size_t bpp, id space, unsigned info) {
    Job *j = calloc(1, sizeof *j);
    j->users = 2; j->source = objc_retain(self); j->index = index; j->decode = decode; j->sel = _cmd; j->row = width * bpp / 8; j->rows = height;
    if (sVerify) j->reference = ((id (*)(id, SEL, unsigned long, id)) decode)(self, _cmd, index, options);
    id provider = providerFor(j), image = f.make(width, height, 8, bpp, j->row, space, info, provider, NULL, 0, 0);
    if (sVerify) {
        id r = j->reference;
        #define SAME(type, k) (r && AT(type, r, o.k) == AT(type, image, o.k))
        if (!SAME(size_t, bpc) || !SAME(size_t, bpp) || !SAME(size_t, row) || !SAME(unsigned, info) || !SAME(signed char, smooth) || !SAME(unsigned, intent) || !SAME(float, headroom)
            || memcmp((char *) (void *) r + 8, (char *) (void *) image + 8, 16) != 0) fprintf(stderr, "LB_LATER another format: %zu x %zu x %zu\n", width, height, bpp);
        else { static int same; if (++same % 200 == 0) fprintf(stderr, "LB_LATER %d images of the same format\n", same); }
    }
    objc_release(space); f.dropProvider(provider);
    if (sTrace) fprintf(stderr, "LB_LATER image %zu x %zu\n", width, height);
    dispatch_async_f(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), j, beside);
    return image;
}
static id tiffImageMade(id self, SEL _cmd, unsigned long index, id options) {
    id all = SEND(id, AT(id, self, oReader), "imageFileDirectory");
    if (index < SEND(unsigned long, all, "count")) {
        id one = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(all, sel_registerName("objectAtIndex:"), index);
        const int width = SEND(int, one, "imageWidth"), height = SEND(int, one, "imageLength"), opaque = SEND(int, one, "opaqueSamplesPerPixel");
        if (width > 0 && height > 0 && width < 16384 && height < 16384 && width * height >= kSmall)
            return answer(self, _cmd, index, options, sTIFF, (size_t) width, (size_t) height, opaque ? (size_t) opaque * 8 : 32, opaque == 1 ? f.gray() : f.rgb(), opaque ? 0 : 0x4001);
    }
    return ((id (*)(id, SEL, unsigned long, id)) sTIFF)(self, _cmd, index, options);
}
static uint32_t big32(const uint8_t *p) { return (uint32_t) p[0] << 24 | (uint32_t) p[1] << 16 | (uint32_t) p[2] << 8 | p[3]; }
static id pngImageMade(id self, SEL _cmd, unsigned long index, id options) {
    id data = AT(id, self, oPNG);
    const uint8_t *p = SEND(const uint8_t *, data, "bytes"); const size_t size = SEND(unsigned long, data, "length");
    if (p && size > 57 && memcmp(p, "\x89PNG\r\n\x1a\n", 8) == 0 && big32(p + 8) == 13 && memcmp(p + 12, "IHDR", 4) == 0 && p[25] <= 6) {
        const uint32_t width = big32(p + 16), height = big32(p + 20);
        bool alpha = p[25] >= 4, known = alpha; // (without alpha a colour, or entries of the palette, can stand for "clear", and then the image has alpha)
        for (size_t at = 33; !known && at + 12 <= size; at += 12 + (size_t) big32(p + at)) { if (memcmp(p + at + 4, "tRNS", 4) == 0) alpha = known = true; else if (memcmp(p + at + 4, "IDAT", 4) == 0) known = true; }
        if (known && width > 0 && height > 0 && width < 16384 && height < 16384 && (size_t) width * height >= kSmallPNG)
            return answer(self, _cmd, index, options, sPNG, width, height, 32, f.rgb(), alpha ? 0x4001 : 0x4005);
    }
    return ((id (*)(id, SEL, unsigned long, id)) sPNG)(self, _cmd, index, options);
}

static id shelved(id self, SEL _cmd, unsigned long index, id options, IMP make) {
    id image = keptImage(self, index);
    if (image) { if (sTrace) fprintf(stderr, "LB_LATER kept\n"); return image; }
    image = ((id (*)(id, SEL, unsigned long, id)) make)(self, _cmd, index, options);
    if (image) keepImage(self, index, image, AT(size_t, image, o.row) * sHeight(image));
    return image;
}
static id tiffImage(id self, SEL _cmd, unsigned long index, id options) { return shelved(self, _cmd, index, options, (IMP) tiffImageMade); }
static id pngImage(id self, SEL _cmd, unsigned long index, id options) { return shelved(self, _cmd, index, options, (IMP) pngImageMade); }

// ---------------------------------------------------------------- an image cut out of another one (O2ImageCreateWithImageInRect)
extern void *LBCutVariant(void *image, CGRect r, double left, double top, size_t w, size_t h) __attribute__((visibility("hidden"))); // lb_appkit_compat.c
static id cutImage(id image, CGRect r) {
    if (image == nil || !isfinite(r.origin.x) || !isfinite(r.origin.y) || !isfinite(r.size.width) || !isfinite(r.size.height)) return nil;
    const double width = (double) sWidth(image), height = (double) sHeight(image);
    double x0 = floor(r.origin.x), y0 = floor(r.origin.y), x1 = ceil(r.size.width + r.origin.x), y1 = ceil(r.size.height + r.origin.y);
    x0 = fmax(x0, 0); y0 = fmax(y0, 0); x1 = fmin(x1, width); y1 = fmin(y1, height);
    if (!(x1 - x0 > 0) || !(y1 - y0 > 0)) return nil;
    if (r.origin.x != x0 || r.origin.y != y0 || r.origin.x + r.size.width != x1 || r.origin.y + r.size.height != y1) {
        id part = (id) LBCutVariant((void *) image, r, x0, y0, (size_t) (x1 - x0), (size_t) (y1 - y0));
        if (part != nil) return part;
    }
    const size_t bpp = AT(size_t, image, o.bpp), wholeRow = AT(size_t, image, o.row), x = (size_t) x0, y = (size_t) y0, w = (size_t) (x1 - x0), h = (size_t) (y1 - y0);
    if ((x * bpp) & 7) return nil;
    const size_t row = (w * bpp + 7) >> 3, left = (x * bpp) >> 3, need = (h + y - 1) * wholeRow + left + row;
    id provider = AT(id, image, o.provider), made;
    const bool later = AT(void *, image, o.bytes) == NULL && object_getClass(provider) == sLater && AT(signed char, provider, oSequential);
    if (later) { if (need > jobOf(provider)->row * jobOf(provider)->rows) return nil; }
    else if (directBytes(image) == NULL || need > AT(size_t, image, o.length)) return nil;
    Job *j = calloc(1, sizeof *j);
    j->users = 1; j->whole = objc_retain(image); j->cut = true; j->x = left; j->y = y; j->row = row; j->rows = h; j->wholeRow = wholeRow;
    if (!later && object_getClass(provider) != sLater) { // its bytes are there: they are copied now, and the big image is not kept for the small one
        j->state = kRunning; work(j); j->state = kDone;
    }
    id p = providerFor(j);
    made = f.make(w, h, AT(size_t, image, o.bpc), bpp, row, AT(id, image, o.space), AT(unsigned, image, o.info), p, AT(const double *, image, o.decode), AT(signed char, image, o.smooth), AT(int, image, o.intent));
    f.dropProvider(p);
    if (made) AT(float, made, o.headroom) = AT(float, image, o.headroom);
    return made;
}

__attribute__((constructor)) static void LBInstallLaterImages(void) {
    if (getenv("LB_NO_LATER_IMAGES") != NULL) return;
    Class provider = objc_getClass("O2DataProvider"), image = objc_getClass("O2Image"), tiff = objc_getClass("O2ImageSource_TIFF"), png = objc_getClass("O2ImageSource_PNG");
    Ivar sequential = provider ? class_getInstanceVariable(provider, "_sequential") : NULL, reader = tiff ? class_getInstanceVariable(tiff, "_reader") : NULL, file = png ? class_getInstanceVariable(png, "_png") : NULL;
    const struct { const char *name; ptrdiff_t *to; } ivars[] = {{"_bitsPerComponent", &o.bpc}, {"_bitsPerPixel", &o.bpp}, {"_bytesPerRow", &o.row}, {"_colorSpace", &o.space}, {"_bitmapInfo", &o.info}, {"_provider", &o.provider},
        {"_decode", &o.decode}, {"_interpolate", &o.smooth}, {"_renderingIntent", &o.intent}, {"_directBytes", &o.bytes}, {"_directLength", &o.length}, {"_contentHeadroom", &o.headroom}};
    const struct { const char *name; void *to; } all[] = {{"O2ImageCreate", &f.make}, {"O2ColorSpaceCreateDeviceRGB", &f.rgb}, {"O2ColorSpaceCreateDeviceGray", &f.gray}, {"O2DataProviderRelease", &f.dropProvider},
        {"O2ImageGetWidth", &sWidth}, {"O2ImageGetHeight", &sHeight}};
    const char *missing = !sequential ? "_sequential" : !reader ? "_reader" : !file ? "_png" : NULL;
    for (unsigned i = 0; i < sizeof ivars / sizeof *ivars && !missing; i++) { Ivar v = class_getInstanceVariable(image, ivars[i].name); if (v) *ivars[i].to = ivar_getOffset(v); else missing = ivars[i].name; }
    for (unsigned i = 0; i < sizeof all / sizeof *all && !missing; i++) if ((*(void **) all[i].to = dlsym(RTLD_DEFAULT, all[i].name)) == NULL) missing = all[i].name;
    unsigned char *cut = (unsigned char *) dlsym(RTLD_DEFAULT, "O2ImageCreateWithImageInRect");
    const SEL create = sel_registerName("createImageAtIndex:options:");
    Method t = tiff ? class_getInstanceMethod(tiff, create) : NULL, p = png ? class_getInstanceMethod(png, create) : NULL;
    if (!missing && (!cut || !t || !p)) missing = "a function";
    if (missing) { fprintf(stderr, "LB_LATER not installed: %s\n", missing); return; }
    oSequential = ivar_getOffset(sequential); oReader = ivar_getOffset(reader); oPNG = ivar_getOffset(file);
    sTrace = getenv("LB_TRACE_LATER") != NULL; sVerify = getenv("LB_VERIFY_LATER") != NULL;
    sLater = objc_allocateClassPair(provider, "LBLaterDataProvider", 0);
    class_addIvar(sLater, "_lbJob", sizeof(Job *), 3, "^v");
    class_addMethod(sLater, sel_registerName("_materialize"), (IMP) laterMaterialize, "v@:");
    class_addMethod(sLater, sel_registerName("_copySequentialContent"), (IMP) laterCopy, "@@:");
    class_addMethod(sLater, sel_registerName("dealloc"), (IMP) laterDealloc, "v@:");
    objc_registerClassPair(sLater);
    oJob = ivar_getOffset(class_getInstanceVariable(sLater, "_lbJob"));
    const uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) cut & ~(page - 1), to = ((uintptr_t) cut + 12 + page - 1) & ~(page - 1);
    if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE | PROT_EXEC) == 0) {
        const uint64_t target = (uint64_t) (uintptr_t) cutImage;
        cut[0] = 0x48; cut[1] = 0xb8; memcpy(cut + 2, &target, 8); cut[10] = 0xff; cut[11] = 0xe0; // mov rax, target; jmp rax
        mprotect((void *) from, to - from, PROT_READ | PROT_EXEC);
    }
    Method url = class_getClassMethod(objc_getClass("O2ImageSource"), sel_registerName("newImageSourceWithURL:options:"));
    if (url && getenv("LB_NO_KEPT_IMAGES") == NULL) sFromURL = method_setImplementation(url, (IMP) sourceFromURL);
    sTIFF = method_setImplementation(t, (IMP) tiffImage); sPNG = method_setImplementation(p, (IMP) pngImage);
}
