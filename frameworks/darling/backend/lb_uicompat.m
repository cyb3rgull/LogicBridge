#include <dispatch/dispatch.h>
/*
 LogicBridge: /usr/lib/liblbuicompat.dylib — the system services the UI frameworks (AppKit, CoreGraphics,
 CoreText, QuartzCore) refer to that this platform does not have as frameworks yet.

 * ImageIO's image sources and destinations: Onyx2D's decoders and encoders (PNG, JPEG, TIFF, GIF, BMP, ICNS).
 * Uniform Type Identifiers (the CoreServices C API): a table of the common types, keyed by filename extension.
 * Everything else (LaunchServices launching, DiskArbitration, printing, AudioToolbox playback for NSSound,
   IOKit, IOSurface, ColorSync profiles, CGL/OpenGL, the Darling portal) reports failure the way the real API
   reports an unavailable service. Nothing claims success it did not have.
 GPL-3.0, as the darling-cocotron code it links with.
*/
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <Onyx2D/O2ImageSource.h>
#import <Onyx2D/O2ImageDestination.h>
#include <stdint.h>
#include <string.h>
#include <zlib.h>

#define EXPORT __attribute__((visibility("default")))
typedef int32_t OSStatus;
typedef int16_t OSErr;

// ---------------------------------------------------------------- ImageIO
EXPORT const CFStringRef kCGImagePropertyDPIWidth = CFSTR("DPIWidth");
EXPORT const CFStringRef kCGImagePropertyDPIHeight = CFSTR("DPIHeight");
EXPORT const CFStringRef kCGImageDestinationLossyCompressionQuality = CFSTR("kCGImageDestinationLossyCompressionQuality");

EXPORT void *CGImageSourceCreateWithData(CFDataRef data, CFDictionaryRef options) {
    return data != NULL ? [O2ImageSource newImageSourceWithData: data options: options] : NULL;
}
EXPORT size_t CGImageSourceGetCount(void *source) {
    return source != NULL ? [(O2ImageSource *) source count] : 0;
}
EXPORT void *CGImageSourceCreateImageAtIndex(void *source, size_t index, CFDictionaryRef options) {
    return source != NULL ? O2ImageSourceCreateImageAtIndex(source, index, options) : NULL;
}
EXPORT CFDictionaryRef CGImageSourceCopyPropertiesAtIndex(void *source, size_t index, CFDictionaryRef options) {
    return source != NULL ? [(O2ImageSource *) source copyPropertiesAtIndex: index options: options] : NULL;
}
EXPORT void *CGImageDestinationCreateWithData(CFMutableDataRef data, CFStringRef type, size_t count, CFDictionaryRef options) {
    return O2ImageDestinationCreateWithData(data, type, count, options);
}
EXPORT void CGImageDestinationAddImage(void *dest, void *image, CFDictionaryRef properties) {
    O2ImageDestinationAddImage(dest, image, properties);
}
EXPORT bool CGImageDestinationFinalize(void *dest) {
    return O2ImageDestinationFinalize(dest);
}

// The rest of the ImageIO surface Logic Pro uses. Until ImageIO.framework existed in the prefix (darling/umbrella), the
// loader bound Logic's two-level ImageIO imports to the Wintosh host stand-in, whose image sources are host objects: every
// image Logic read from a file failed, and sometimes crashed (host CFGetTypeID on a guest NSURL).
EXPORT const CFStringRef kCGImageSourceShouldCache = CFSTR("kCGImageSourceShouldCache");
EXPORT const CFStringRef kCGImageSourceShouldCacheImmediately = CFSTR("kCGImageSourceShouldCacheImmediately");
EXPORT const CFStringRef kCGImageSourceShouldAllowFloat = CFSTR("kCGImageSourceShouldAllowFloat");
EXPORT const CFStringRef kCGImageSourceTypeIdentifierHint = CFSTR("kCGImageSourceTypeIdentifierHint");
EXPORT const CFStringRef kCGImageSourceCreateThumbnailFromImageIfAbsent = CFSTR("kCGImageSourceCreateThumbnailFromImageIfAbsent");
EXPORT const CFStringRef kCGImageSourceCreateThumbnailFromImageAlways = CFSTR("kCGImageSourceCreateThumbnailFromImageAlways");
EXPORT const CFStringRef kCGImageSourceCreateThumbnailWithTransform = CFSTR("kCGImageSourceCreateThumbnailWithTransform");
EXPORT const CFStringRef kCGImageSourceThumbnailMaxPixelSize = CFSTR("kCGImageSourceThumbnailMaxPixelSize");
EXPORT const CFStringRef kCGImagePropertyPixelWidth = CFSTR("PixelWidth");
EXPORT const CFStringRef kCGImagePropertyPixelHeight = CFSTR("PixelHeight");
EXPORT const CFStringRef kCGImagePropertyOrientation = CFSTR("Orientation");
EXPORT const CFStringRef kCGImagePropertyHasAlpha = CFSTR("HasAlpha");
EXPORT const CFStringRef kCGImagePropertyDepth = CFSTR("Depth");
EXPORT const CFStringRef kCGImagePropertyColorModel = CFSTR("ColorModel");
EXPORT const CFStringRef kCGImagePropertyTIFFDictionary = CFSTR("{TIFF}");
EXPORT const CFStringRef kCGImagePropertyTIFFImageDescription = CFSTR("ImageDescription");
EXPORT const CFStringRef kCGImagePropertyGIFDictionary = CFSTR("{GIF}");
EXPORT const CFStringRef kCGImagePropertyGIFDelayTime = CFSTR("DelayTime");
EXPORT const CFStringRef kCGImagePropertyGIFUnclampedDelayTime = CFSTR("UnclampedDelayTime");
EXPORT const CFStringRef kCGImagePropertyGIFLoopCount = CFSTR("LoopCount");
EXPORT const CFStringRef kCGImagePropertyPNGDictionary = CFSTR("{PNG}");
EXPORT const CFStringRef kCGImagePropertyExifDictionary = CFSTR("{Exif}");

EXPORT void *CGImageSourceCreateWithURL(CFURLRef url, CFDictionaryRef options) {
    return url != NULL ? [O2ImageSource newImageSourceWithURL: (NSURL *) url options: options] : NULL;
}
EXPORT void *CGImageSourceCreateWithDataProvider(void *provider, CFDictionaryRef options) {
    return provider != NULL ? [O2ImageSource newImageSourceWithDataProvider: provider options: options] : NULL;
}
// The uniform type identifier of the container. Onyx2D's sources answer it per format; one that does not (the abstract
// base raises) has no known type, which is NULL here as for an unrecognised file in ImageIO.
EXPORT CFStringRef CGImageSourceGetType(void *source) {
    if (source == NULL) return NULL;
    @try { return [(O2ImageSource *) source type]; } @catch (id exception) { return NULL; }
}
EXPORT CFTypeID CGImageSourceGetTypeID(void) { return CFGetTypeID((CFTypeRef) [O2ImageSource class]); }
EXPORT int32_t CGImageSourceGetStatus(void *source) { return source != NULL ? 0 /* kCGImageStatusComplete */ : -4 /* kCGImageStatusInvalidData */; }
EXPORT int32_t CGImageSourceGetStatusAtIndex(void *source, size_t index) {
    return source != NULL && index < [(O2ImageSource *) source count] ? 0 : -4;
}
// Container-level properties: Onyx2D's decoders report properties per image only, so this dictionary is empty.
EXPORT CFDictionaryRef CGImageSourceCopyProperties(void *source, CFDictionaryRef options) {
    return source != NULL ? (CFDictionaryRef) [[NSDictionary alloc] init] : NULL;
}

// CoreGraphics is a client of this library, not a dependency: these are looked up in the flat namespace when first used.
extern size_t CGImageGetWidth(void *image);
extern size_t CGImageGetHeight(void *image);
extern void *CGColorSpaceCreateDeviceRGB(void);
extern void CGColorSpaceRelease(void *space);
extern void *CGBitmapContextCreate(void *data, size_t width, size_t height, size_t bitsPerComponent, size_t bytesPerRow, void *space, uint32_t bitmapInfo);
extern void CGContextSetInterpolationQuality(void *context, int32_t quality);
extern void CGContextDrawImage(void *context, CGRect rect, void *image);
extern void *CGBitmapContextCreateImage(void *context);
extern void CGContextRelease(void *context);

// The image at an index, scaled down so that neither side exceeds kCGImageSourceThumbnailMaxPixelSize (if that is given).
// These formats carry no embedded thumbnails Onyx2D reads, so the thumbnail is always made from the full image; without
// kCGImageSourceCreateThumbnailFromImageIfAbsent/Always ImageIO would answer NULL for such a file, and so does this.
EXPORT void *CGImageSourceCreateThumbnailAtIndex(void *source, size_t index, CFDictionaryRef options) {
    if (source == NULL) return NULL;
    NSDictionary *o = (NSDictionary *) options;
    if (![[o objectForKey: (id) kCGImageSourceCreateThumbnailFromImageIfAbsent] boolValue] &&
        ![[o objectForKey: (id) kCGImageSourceCreateThumbnailFromImageAlways] boolValue])
        return NULL;
    void *image = O2ImageSourceCreateImageAtIndex(source, index, options);
    if (image == NULL) return NULL;
    double limit = [[o objectForKey: (id) kCGImageSourceThumbnailMaxPixelSize] doubleValue];
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    size_t larger = width > height ? width : height;
    if (limit < 1 || larger <= (size_t) limit) return image;
    double scale = limit / (double) larger;
    size_t w = (size_t) (width * scale + 0.5), h = (size_t) (height * scale + 0.5);
    if (w < 1) w = 1;
    if (h < 1) h = 1;
    void *space = CGColorSpaceCreateDeviceRGB();
    void *context = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, 1 /* kCGImageAlphaPremultipliedLast */);
    CGColorSpaceRelease(space);
    if (context == NULL) return image;
    CGContextSetInterpolationQuality(context, 3 /* kCGInterpolationHigh */);
    CGContextDrawImage(context, CGRectMake(0, 0, w, h), image);
    void *scaled = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (scaled == NULL) return image;
    CFRelease(image);
    return scaled;
}
EXPORT void *CGImageDestinationCreateWithURL(CFURLRef url, CFStringRef type, size_t count, CFDictionaryRef options) {
    return url != NULL ? O2ImageDestinationCreateWithURL(url, type, count, options) : NULL;
}

// ---------------------------------------------------------------- Uniform Type Identifiers
EXPORT const CFStringRef kUTTagClassFilenameExtension = CFSTR("public.filename-extension");
EXPORT const CFStringRef kUTTagClassMIMEType = CFSTR("public.mime-type");
EXPORT const CFStringRef kUTTypeApplication = CFSTR("com.apple.application");
EXPORT const CFStringRef kUTTypeArchive = CFSTR("public.archive");
EXPORT const CFStringRef kUTTypeAudio = CFSTR("public.audio");
EXPORT const CFStringRef kUTTypeDirectory = CFSTR("public.directory");
EXPORT const CFStringRef kUTTypeDiskImage = CFSTR("public.disk-image");
EXPORT const CFStringRef kUTTypeImage = CFSTR("public.image");
EXPORT const CFStringRef kUTTypeMovie = CFSTR("public.movie");
EXPORT const CFStringRef kUTTypeText = CFSTR("public.text");
EXPORT const CFStringRef kUTTypeVolume = CFSTR("public.volume");

typedef struct { const char *uti, *ext, *parent; } LBType;
static const LBType kTypes[] = {
    {"public.item", NULL, NULL}, {"public.data", NULL, "public.item"}, {"public.content", NULL, NULL},
    {"public.directory", NULL, "public.item"}, {"public.folder", NULL, "public.directory"},
    {"public.volume", NULL, "public.folder"}, {"com.apple.package", NULL, "public.directory"},
    {"com.apple.bundle", NULL, "public.directory"}, {"com.apple.application", NULL, "public.data"},
    {"com.apple.application-bundle", "app", "com.apple.application"},
    {"public.text", NULL, "public.data"}, {"public.plain-text", "txt", "public.text"},
    {"public.utf8-plain-text", NULL, "public.plain-text"}, {"public.rtf", "rtf", "public.text"},
    {"public.html", "html", "public.text"}, {"public.xml", "xml", "public.text"},
    {"public.json", "json", "public.text"}, {"com.apple.property-list", "plist", "public.data"},
    {"public.image", NULL, "public.data"}, {"public.png", "png", "public.image"},
    {"public.jpeg", "jpg", "public.image"}, {"public.jpeg", "jpeg", "public.image"},
    {"public.tiff", "tiff", "public.image"}, {"public.tiff", "tif", "public.image"},
    {"com.compuserve.gif", "gif", "public.image"}, {"com.microsoft.bmp", "bmp", "public.image"},
    {"com.apple.icns", "icns", "public.image"}, {"com.adobe.pdf", "pdf", "public.data"},
    {"public.audio", NULL, "public.data"}, {"public.aiff-audio", "aif", "public.audio"},
    {"public.aiff-audio", "aiff", "public.audio"}, {"com.microsoft.waveform-audio", "wav", "public.audio"},
    {"public.mp3", "mp3", "public.audio"}, {"public.mpeg-4-audio", "m4a", "public.audio"},
    {"com.apple.coreaudio-format", "caf", "public.audio"}, {"public.midi-audio", "mid", "public.audio"},
    {"public.midi-audio", "midi", "public.audio"}, {"public.movie", NULL, "public.data"},
    {"public.mpeg-4", "mp4", "public.movie"}, {"com.apple.quicktime-movie", "mov", "public.movie"},
    {"public.archive", NULL, "public.data"}, {"public.zip-archive", "zip", "public.archive"},
    {"public.disk-image", NULL, "public.data"}, {"com.apple.disk-image-udif", "dmg", "public.disk-image"},
    {"com.apple.package", NULL, "public.directory"}, {"public.directory", NULL, "public.item"},
};
#define LB_NTYPES (sizeof kTypes / sizeof kTypes[0])

static const LBType *typeForUTI(const char *uti) {
    for (size_t i = 0; i < LB_NTYPES; i++)
        if (strcmp(kTypes[i].uti, uti) == 0) return &kTypes[i];
    return NULL;
}

// Types the bundles declare (UTExportedTypeDeclarations, then UTImportedTypeDeclarations of the main bundle and of
// every loaded bundle), as LaunchServices registers them: these come before the built-in table, so an application's
// own document types get their declared identifiers.
static CFMutableArrayRef gDeclared; // of CFDictionary (one declaration each)
static void AddDeclarations(CFBundleRef bundle, CFStringRef key) {
    CFArrayRef list = bundle ? CFBundleGetValueForInfoDictionaryKey(bundle, key) : NULL;
    if (list == NULL || CFGetTypeID(list) != CFArrayGetTypeID()) return;
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        CFDictionaryRef d = CFArrayGetValueAtIndex(list, i);
        if (CFGetTypeID(d) == CFDictionaryGetTypeID() && CFDictionaryGetValue(d, CFSTR("UTTypeIdentifier")) != NULL)
            CFArrayAppendValue(gDeclared, d);
    }
}
static CFArrayRef DeclaredTypes(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gDeclared = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        CFBundleRef main = CFBundleGetMainBundle();
        CFArrayRef all = CFBundleGetAllBundles();
        for (int pass = 0; pass < 2; pass++) {
            CFStringRef key = pass == 0 ? CFSTR("UTExportedTypeDeclarations") : CFSTR("UTImportedTypeDeclarations");
            AddDeclarations(main, key);
            for (CFIndex i = 0; all != NULL && i < CFArrayGetCount(all); i++)
                if (CFArrayGetValueAtIndex(all, i) != main) AddDeclarations((CFBundleRef) CFArrayGetValueAtIndex(all, i), key);
        }
    });
    return gDeclared;
}
// The value of a declaration entry as a list of strings (a single string counts as a list of one).
static CFIndex StringsOf(CFTypeRef v, CFStringRef *out, CFIndex max) {
    if (v == NULL) return 0;
    if (CFGetTypeID(v) == CFStringGetTypeID()) { out[0] = v; return 1; }
    if (CFGetTypeID(v) != CFArrayGetTypeID()) return 0;
    CFIndex n = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(v) && n < max; i++) {
        CFTypeRef e = CFArrayGetValueAtIndex(v, i);
        if (CFGetTypeID(e) == CFStringGetTypeID()) out[n++] = e;
    }
    return n;
}
static CFDictionaryRef DeclarationFor(CFStringRef uti) {
    CFArrayRef d = DeclaredTypes();
    for (CFIndex i = 0; i < CFArrayGetCount(d); i++) {
        CFDictionaryRef e = CFArrayGetValueAtIndex(d, i);
        CFStringRef id = CFDictionaryGetValue(e, CFSTR("UTTypeIdentifier"));
        if (CFGetTypeID(id) == CFStringGetTypeID() && CFStringCompare(id, uti, kCFCompareCaseInsensitive) == 0) return e;
    }
    return NULL;
}
static CFStringRef DeclaredForTag(CFStringRef tagClass, CFStringRef tag) {
    CFArrayRef d = DeclaredTypes();
    for (CFIndex i = 0; i < CFArrayGetCount(d); i++) {
        CFDictionaryRef e = CFArrayGetValueAtIndex(d, i);
        CFDictionaryRef spec = CFDictionaryGetValue(e, CFSTR("UTTypeTagSpecification"));
        if (spec == NULL || CFGetTypeID(spec) != CFDictionaryGetTypeID()) continue;
        CFStringRef tags[16];
        CFIndex n = StringsOf(CFDictionaryGetValue(spec, tagClass ? tagClass : kUTTagClassFilenameExtension), tags, 16);
        for (CFIndex k = 0; k < n; k++)
            if (CFStringCompare(tags[k], tag, kCFCompareCaseInsensitive) == 0) return CFDictionaryGetValue(e, CFSTR("UTTypeIdentifier"));
    }
    return NULL;
}

static Boolean ConformsDepth(CFStringRef uti, CFStringRef to, int depth) {
    if (depth > 16) return false;
    if (CFStringCompare(uti, to, kCFCompareCaseInsensitive) == 0) return true;
    CFDictionaryRef decl = DeclarationFor(uti);
    if (decl != NULL) {
        CFStringRef parents[16];
        CFIndex n = StringsOf(CFDictionaryGetValue(decl, CFSTR("UTTypeConformsTo")), parents, 16);
        for (CFIndex k = 0; k < n; k++) if (ConformsDepth(parents[k], to, depth + 1)) return true;
        return false;
    }
    char a[256], b[256];
    if (!CFStringGetCString(uti, a, sizeof a, kCFStringEncodingUTF8) || !CFStringGetCString(to, b, sizeof b, kCFStringEncodingUTF8)) return false;
    const LBType *t = typeForUTI(a);
    if (t == NULL || t->parent == NULL)
        // Every type that is not a directory is data.
        return strcmp(b, "public.data") == 0 || strcmp(b, "public.item") == 0;
    CFStringRef parent = CFStringCreateWithCString(NULL, t->parent, kCFStringEncodingUTF8);
    Boolean r = ConformsDepth(parent, to, depth + 1);
    CFRelease(parent);
    return r;
}
EXPORT Boolean UTTypeConformsTo(CFStringRef uti, CFStringRef to) {
    if (uti == NULL || to == NULL) return false;
    return ConformsDepth(uti, to, 0);
}

EXPORT CFStringRef UTTypeCreatePreferredIdentifierForTag(CFStringRef tagClass, CFStringRef tag, CFStringRef conformingTo) {
    if (tag == NULL) return NULL;
    CFStringRef declared = DeclaredForTag(tagClass, tag);
    if (declared != NULL && (conformingTo == NULL || UTTypeConformsTo(declared, conformingTo)))
        return CFStringCreateCopy(NULL, declared);
    char ext[128];
    if (!CFStringGetCString(tag, ext, sizeof ext, kCFStringEncodingUTF8)) return NULL;
    for (size_t i = 0; i < LB_NTYPES; i++)
        if (kTypes[i].ext != NULL && strcasecmp(kTypes[i].ext, ext) == 0)
            return CFStringCreateWithCString(NULL, kTypes[i].uti, kCFStringEncodingUTF8);
    // A type the table does not know: a dynamic identifier of this platform's own (not Apple's encoding).
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("dyn.logicbridge.%s"), ext);
}

EXPORT CFArrayRef UTTypeCreateAllIdentifiersForTag(CFStringRef tagClass, CFStringRef tag, CFStringRef conformingTo) {
    CFStringRef one = UTTypeCreatePreferredIdentifierForTag(tagClass, tag, conformingTo);
    if (one == NULL) return NULL;
    CFArrayRef result = CFArrayCreate(NULL, (const void **) &one, 1, &kCFTypeArrayCallBacks);
    CFRelease(one);
    return result;
}

EXPORT CFStringRef UTTypeCopyPreferredTagWithClass(CFStringRef uti, CFStringRef tagClass) {
    char a[256];
    if (uti == NULL || !CFStringGetCString(uti, a, sizeof a, kCFStringEncodingUTF8)) return NULL;
    CFDictionaryRef decl = DeclarationFor(uti);
    CFDictionaryRef spec = decl ? CFDictionaryGetValue(decl, CFSTR("UTTypeTagSpecification")) : NULL;
    if (spec != NULL && CFGetTypeID(spec) == CFDictionaryGetTypeID()) {
        CFStringRef tags[16];
        if (StringsOf(CFDictionaryGetValue(spec, tagClass ? tagClass : kUTTagClassFilenameExtension), tags, 16) > 0)
            return CFStringCreateCopy(NULL, tags[0]);
    }
    if (strncmp(a, "dyn.logicbridge.", 16) == 0)
        return CFStringCreateWithCString(NULL, a + 16, kCFStringEncodingUTF8);
    for (size_t i = 0; i < LB_NTYPES; i++)
        if (kTypes[i].ext != NULL && strcmp(kTypes[i].uti, a) == 0)
            return CFStringCreateWithCString(NULL, kTypes[i].ext, kCFStringEncodingUTF8);
    return NULL;
}

// A type identifier is a lookup key, not its display name. Prefer a bundle's
// declared description. For built-in types use the guest's preferred language.
// Returning NULL for an unknown type lets UTType look up its parent.
EXPORT CFStringRef UTTypeCopyDescription(CFStringRef uti) {
    if (!uti || CFGetTypeID(uti) != CFStringGetTypeID()) return NULL;
    CFDictionaryRef declaration = DeclarationFor(uti);
    CFStringRef name = declaration ? CFDictionaryGetValue(declaration, CFSTR("UTTypeDescription")) : NULL;
    if (name && CFGetTypeID(name) == CFStringGetTypeID() && CFStringGetLength(name))
        return CFStringCreateCopy(NULL, name);
    static const struct { const char *uti, *en, *de; } names[] = {
        {"public.computer", "computer", "Computer"},
        {"public.audio", "Audio", "Audio"},
        {"public.aiff-audio", "AIFF audio", "AIFF-Audio"},
        {"com.microsoft.waveform-audio", "WAVE audio", "WAVE-Audio"},
        {"public.mp3", "MP3 audio", "MP3-Audio"},
        {"public.mpeg-4-audio", "MPEG-4 audio", "MPEG-4-Audio"},
        {"public.midi-audio", "MIDI audio", "MIDI-Audio"},
        {"com.apple.coreaudio-format", "Core Audio file", "Core-Audio-Datei"},
        {"public.image", "Image", "Bild"},
        {"public.png", "PNG image", "PNG-Bild"},
        {"public.jpeg", "JPEG image", "JPEG-Bild"},
        {"public.movie", "Movie", "Film"},
        {"public.text", "Text", "Text"},
        {"public.directory", "Folder", "Ordner"},
        {"public.folder", "Folder", "Ordner"},
        {"public.volume", "Volume", "Volume"},
        {"public.archive", "Archive", "Archiv"},
        {"public.data", "Data", "Daten"},
        {"public.item", "Item", "Objekt"}
    };
    char key[128];
    if (!CFStringGetCString(uti, key, sizeof key, kCFStringEncodingUTF8)) return NULL;
    for (size_t i = 0; i < sizeof names / sizeof names[0]; i++) {
        if (strcasecmp(key, names[i].uti)) continue;
        NSArray *languages = [NSLocale preferredLanguages];
        NSString *lang = [languages count] ? [languages objectAtIndex:0] : nil;
        const char *title = [lang hasPrefix:@"de"] ? names[i].de : names[i].en;
        return CFStringCreateWithCString(NULL, title, kCFStringEncodingUTF8);
    }
    return NULL;
}

// ---------------------------------------------------------------- LaunchServices
enum { kLSApplicationNotFoundErr = -10814, kLSUnknownErr = -10810 };
EXPORT const CFStringRef _kLSOpenOptionBackgroundLaunchKey = CFSTR("LSOpenBackgroundLaunch");
EXPORT OSStatus LSRegisterURL(CFURLRef url, Boolean update) { return kLSUnknownErr; }
EXPORT CFArrayRef LSCopyApplicationURLsForBundleIdentifier(CFStringRef id, CFErrorRef *error) {
    if (error) *error = CFErrorCreate(NULL, kCFErrorDomainOSStatus, kLSApplicationNotFoundErr, NULL);
    return NULL;
}
EXPORT CFArrayRef LSCopyApplicationURLsForURL(CFURLRef url, uint32_t roles) { return NULL; }
EXPORT CFURLRef LSCopyDefaultApplicationURLForURL(CFURLRef url, uint32_t roles, CFErrorRef *error) {
    if (error) *error = CFErrorCreate(NULL, kCFErrorDomainOSStatus, kLSApplicationNotFoundErr, NULL);
    return NULL;
}
EXPORT OSStatus LSFindApplicationForInfo(uint32_t creator, CFStringRef bundleID, CFStringRef name, void *ref, CFURLRef *url) {
    if (url) *url = NULL;
    return kLSApplicationNotFoundErr;
}
EXPORT OSStatus LSOpenApplication(const void *params, void *psn) { return kLSApplicationNotFoundErr; }
EXPORT OSStatus LSOpenFromURLSpec(const void *spec, CFURLRef *launched) { if (launched) *launched = NULL; return kLSApplicationNotFoundErr; }
EXPORT OSStatus _LSOpenFromURLSpecWithParameters(const void *spec, const void *params, CFURLRef *launched) { if (launched) *launched = NULL; return kLSApplicationNotFoundErr; }
EXPORT OSStatus _LSOpenFileOnHost(const void *a, const void *b, const void *c) { return kLSApplicationNotFoundErr; }
EXPORT OSStatus LSOpenURLsWithRole(CFArrayRef urls, uint32_t role, const void *a, const void *b, void *psns, long max) { return kLSApplicationNotFoundErr; }
EXPORT OSStatus LSSetDefaultHandlerForURLScheme(CFStringRef scheme, CFStringRef bundleID) { return kLSUnknownErr; }
EXPORT OSStatus LSSetDefaultRoleHandlerForContentType(CFStringRef type, uint32_t role, CFStringRef bundleID) { return kLSUnknownErr; }
EXPORT OSStatus LB_FSRefMakePath(const void *ref, uint8_t *path, uint32_t max) __asm__("_FSRefMakePath");
EXPORT OSStatus LB_FSRefMakePath(const void *ref, uint8_t *path, uint32_t max) { return -50; /* paramErr: no FSRefs */ }

// ---------------------------------------------------------------- DiskArbitration
EXPORT const CFStringRef kDADiskDescriptionVolumeNameKey = CFSTR("DAVolumeName");
EXPORT const CFStringRef kDADiskDescriptionVolumePathKey = CFSTR("DAVolumePath");
EXPORT void *DASessionCreate(CFAllocatorRef a) { return NULL; }
EXPORT void DASessionScheduleWithRunLoop(void *s, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT void DASessionUnscheduleFromRunLoop(void *s, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT void *DADiskCreateFromVolumePath(CFAllocatorRef a, void *s, CFURLRef path) { return NULL; }
EXPORT void *DADiskCopyWholeDisk(void *disk) { return NULL; }
EXPORT CFDictionaryRef DADiskCopyDescription(void *disk) { return NULL; }
EXPORT const char *DADiskGetBSDName(void *disk) { return NULL; }
EXPORT void DADiskEject(void *disk, uint32_t options, void *cb, void *ctx) {}
EXPORT void DADiskUnmount(void *disk, uint32_t options, void *cb, void *ctx) {}
EXPORT void DARegisterDiskAppearedCallback(void *s, CFDictionaryRef m, void *cb, void *ctx) {}
EXPORT void DARegisterDiskDisappearedCallback(void *s, CFDictionaryRef m, void *cb, void *ctx) {}
EXPORT void DARegisterDiskDescriptionChangedCallback(void *s, CFDictionaryRef m, CFArrayRef w, void *cb, void *ctx) {}
EXPORT void DARegisterDiskUnmountApprovalCallback(void *s, CFDictionaryRef m, void *cb, void *ctx) {}

// ---------------------------------------------------------------- printing (no print system yet)
#define PM_ERR (-30870) /* kPMGeneralError */
#define PM_STUB(name) EXPORT OSStatus name() { return PM_ERR; }
PM_STUB(PMCopyPageFormat) PM_STUB(PMCreatePageFormat) PM_STUB(PMCreatePageFormatWithPMPaper) PM_STUB(PMCreatePrintSettings)
PM_STUB(PMCreateSession) PM_STUB(PMGetCollate) PM_STUB(PMGetCopies) PM_STUB(PMGetFirstPage) PM_STUB(PMGetLastPage)
PM_STUB(PMGetOrientation) PM_STUB(PMGetPageFormatPaper) PM_STUB(PMGetScale) PM_STUB(PMGetUnadjustedPageRect)
PM_STUB(PMGetUnadjustedPaperRect) PM_STUB(PMPaperCreateCustom) PM_STUB(PMPaperCreateLocalizedName) PM_STUB(PMPaperGetHeight)
PM_STUB(PMPaperGetWidth) PM_STUB(PMPrintSettingsSetJobName) PM_STUB(PMPrinterGetPaperList) PM_STUB(PMRelease)
PM_STUB(PMSessionBeginCGDocumentNoDialog) PM_STUB(PMSessionBeginPageNoDialog) PM_STUB(PMSessionCopyDestinationLocation)
PM_STUB(PMSessionDefaultPageFormat) PM_STUB(PMSessionDefaultPrintSettings) PM_STUB(PMSessionEndDocumentNoDialog)
PM_STUB(PMSessionEndPageNoDialog) PM_STUB(PMSessionGetCGGraphicsContext) PM_STUB(PMSessionGetCurrentPrinter)
PM_STUB(PMSessionGetDestinationType) PM_STUB(PMSessionSetDestination) PM_STUB(PMSessionValidatePageFormat)
PM_STUB(PMSetCollate) PM_STUB(PMSetCopies) PM_STUB(PMSetFirstPage) PM_STUB(PMSetLastPage) PM_STUB(PMSetOrientation)
PM_STUB(PMSetScale)

// ---------------------------------------------------------------- AudioToolbox (NSSound): not available here yet
#define AU_ERR (-4) /* kAudio_UnimplementedError */
#define AU_STUB(name) EXPORT OSStatus name() { return AU_ERR; }
AU_STUB(AudioFileClose) AU_STUB(AudioFileGetGlobalInfo) AU_STUB(AudioFileOpenURL) AU_STUB(AudioFileOpenWithCallbacks)
AU_STUB(AudioQueueAddPropertyListener) AU_STUB(AudioQueueAllocateBuffer) AU_STUB(AudioQueueDispose)
AU_STUB(AudioQueueEnqueueBuffer) AU_STUB(AudioQueueGetCurrentTime) AU_STUB(AudioQueueGetProperty) AU_STUB(AudioQueueNewOutput)
AU_STUB(AudioQueuePause) AU_STUB(AudioQueueSetParameter) AU_STUB(AudioQueueSetProperty) AU_STUB(AudioQueueStart)
AU_STUB(AudioQueueStop) AU_STUB(ExtAudioFileDispose) AU_STUB(ExtAudioFileGetProperty) AU_STUB(ExtAudioFileRead)
AU_STUB(ExtAudioFileSeek) AU_STUB(ExtAudioFileSetProperty) AU_STUB(ExtAudioFileWrapAudioFileID)

// ---------------------------------------------------------------- IOKit, IOSurface, ColorSync
EXPORT const CFStringRef kIOSurfaceWidth = CFSTR("IOSurfaceWidth");
EXPORT const CFStringRef kIOSurfaceHeight = CFSTR("IOSurfaceHeight");
EXPORT const CFStringRef kIOSurfaceBytesPerElement = CFSTR("IOSurfaceBytesPerElement");
EXPORT const CFStringRef kIOSurfacePixelFormat = CFSTR("IOSurfacePixelFormat");
EXPORT const CFStringRef kColorSyncGenericGrayProfile = CFSTR("com.apple.ColorSync.GenericGray");
EXPORT const CFStringRef kColorSyncGenericRGBProfile = CFSTR("com.apple.ColorSync.GenericRGB");
#define KERN_FAILURE 5
EXPORT CFMutableDictionaryRef IOServiceMatching(const char *name) { return NULL; }
// I/O Registry: only the primary network interface exists. macOS names the first built-in network interface en0 and
// keeps its hardware address in the IOMACAddress property of its controller (the interface's parent in the IOService
// plane; the parent link is IORegistryEntryGetParentEntry in IOKit's lb_iokit.c). Here en0 is this computer's primary
// physical adapter as Windows reports it (host export lbnet_primary_mac, runtime/lb_net.hpp). Other lookups find nothing.
enum { kLBEn0Interface = 0x1001, kLBEn0Controller = 0x1002, kLBIteratorFirst = 0x2000, kLBIterators = 64 };
extern int lbnet_primary_mac(unsigned char *out) __attribute__((weak_import));
static uint32_t lbIteratorNext[kLBIterators];   // the object an iterator returns next (0: none)
static int lbMatchesEn0(CFDictionaryRef m) {
    if (m == NULL || CFGetTypeID(m) != CFDictionaryGetTypeID()) return 0;
    CFTypeRef name = CFDictionaryGetValue(m, CFSTR("BSD Name"));
    if (name == NULL || CFGetTypeID(name) != CFStringGetTypeID() || !CFEqual(name, CFSTR("en0"))) return 0;
    unsigned char mac[6];
    return lbnet_primary_mac != NULL && lbnet_primary_mac(mac);
}
EXPORT int IOServiceGetMatchingServices(uint32_t port, CFDictionaryRef m, uint32_t *it) {
    int en0 = lbMatchesEn0(m);
    if (m) CFRelease(m);
    if (it == NULL) return KERN_FAILURE;
    *it = 0;
    if (!en0) return KERN_FAILURE;
    for (int i = 0; i < kLBIterators; ++i)
        if (__sync_bool_compare_and_swap(&lbIteratorNext[i], 0, kLBEn0Interface)) { *it = kLBIteratorFirst + i; return 0; }
    return KERN_FAILURE;
}
EXPORT uint32_t IOServiceGetMatchingService(uint32_t port, CFDictionaryRef m) {
    int en0 = lbMatchesEn0(m);
    if (m) CFRelease(m);
    return en0 ? kLBEn0Interface : 0;
}
EXPORT uint32_t IOIteratorNext(uint32_t it) {
    if (it < kLBIteratorFirst || it >= kLBIteratorFirst + kLBIterators) return 0;
    return __sync_lock_test_and_set(&lbIteratorNext[it - kLBIteratorFirst], 0);
}
EXPORT int IOObjectRelease(uint32_t o) {
    if (o >= kLBIteratorFirst && o < kLBIteratorFirst + kLBIterators) lbIteratorNext[o - kLBIteratorFirst] = 0;
    return 0;
}
EXPORT int IOServiceOpen(uint32_t s, uint32_t task, uint32_t type, uint32_t *c) { if (c) *c = 0; return KERN_FAILURE; }
EXPORT int IOServiceClose(uint32_t c) { return KERN_FAILURE; }
EXPORT int IOConnectCallStructMethod(uint32_t c, uint32_t sel, const void *in, size_t inSize, void *out, size_t *outSize) { return KERN_FAILURE; }
EXPORT CFTypeRef IORegistryEntryCreateCFProperty(uint32_t e, CFStringRef key, CFAllocatorRef a, uint32_t opts) {
    if (key == NULL) return NULL;
    if (e == kLBEn0Controller && CFEqual(key, CFSTR("IOMACAddress"))) {
        unsigned char mac[6];
        if (lbnet_primary_mac != NULL && lbnet_primary_mac(mac)) return CFDataCreate(a, mac, 6);
    }
    if (e == kLBEn0Interface && CFEqual(key, CFSTR("BSD Name"))) return CFRetain(CFSTR("en0"));
    return NULL;
}
EXPORT CFDictionaryRef IODisplayCreateInfoDictionary(uint32_t fb, uint32_t opts) { return NULL; }
EXPORT void *IOSurfaceCreate(CFDictionaryRef props) { return NULL; }
EXPORT void *IOSurfaceLookupFromMachPort(uint32_t port) { return NULL; }
EXPORT uint32_t IOSurfaceCreateMachPort(void *s) { return 0; }
EXPORT CFTypeID IOSurfaceGetTypeID(void) { return 0; }
EXPORT void *IOSurfaceGetBaseAddress(void *s) { return NULL; }
EXPORT size_t IOSurfaceGetBytesPerRow(void *s) { return 0; }
EXPORT size_t IOSurfaceGetWidth(void *s) { return 0; }
EXPORT size_t IOSurfaceGetHeight(void *s) { return 0; }
EXPORT uint32_t IOSurfaceGetPixelFormat(void *s) { return 0; }
EXPORT uint32_t IOSurfaceGetSeed(void *s) { return 0; }
EXPORT int IOSurfaceLock(void *s, uint32_t o, uint32_t *seed) { return KERN_FAILURE; }
EXPORT int IOSurfaceUnlock(void *s, uint32_t o, uint32_t *seed) { return KERN_FAILURE; }
EXPORT void IOSurfaceIncrementUseCount(void *s) {}
EXPORT void IOSurfaceDecrementUseCount(void *s) {}
EXPORT void *ColorSyncProfileCreateWithName(CFStringRef name) { return NULL; }
EXPORT CFDataRef ColorSyncProfileCopyData(void *p, CFErrorRef *e) { return NULL; }
EXPORT CFTypeID ColorSyncProfileGetTypeID(void) { return 0; }

// ---------------------------------------------------------------- CGL / OpenGL: no GL on this platform yet
#define kCGLBadRendererInfo 10016
EXPORT int CGLChoosePixelFormat(const int *attrs, void **pix, int *count) { if (pix) *pix = NULL; if (count) *count = 0; return kCGLBadRendererInfo; }
EXPORT int CGLDescribePixelFormat(void *pix, int n, int attr, int *value) { if (value) *value = 0; return kCGLBadRendererInfo; }
EXPORT void CGLReleasePixelFormat(void *pix) {}
EXPORT int CGLCreateContext(void *pix, void *share, void **ctx) { if (ctx) *ctx = NULL; return kCGLBadRendererInfo; }
EXPORT void *CGLGetCurrentContext(void) { return NULL; }
EXPORT int CGLSetCurrentContext(void *ctx) { return ctx == NULL ? 0 : kCGLBadRendererInfo; }
EXPORT void *CGLRetainContext(void *ctx) { return ctx; }
EXPORT void CGLReleaseContext(void *ctx) {}
EXPORT int CGLLockContext(void *ctx) { return 0; }
EXPORT int CGLUnlockContext(void *ctx) { return 0; }
EXPORT int CGLFlushDrawable(void *ctx) { return kCGLBadRendererInfo; }
EXPORT int CGLSetParameter(void *ctx, int p, const int *v) { return kCGLBadRendererInfo; }
EXPORT int CGLGetParameter(void *ctx, int p, int *v) { if (v) *v = 0; return kCGLBadRendererInfo; }
EXPORT void *CGLGetShareGroup(void *ctx) { return NULL; }
EXPORT int CGLTexImageIOSurface2D() { return kCGLBadRendererInfo; }
EXPORT int CGLContextMakeCurrentAndAttachToWindow() { return kCGLBadRendererInfo; }
EXPORT void CGLDestroyWindow(void *w) {}
EXPORT void *CGLGetWindowForContext(void *ctx) { return NULL; }
EXPORT int CGLSetDrawableRefreshRate() { return kCGLBadRendererInfo; }

// ---------------------------------------------------------------- the Darling portal (file panels)
EXPORT void *DarlingPortalBegin() { return NULL; }
EXPORT int DarlingPortalRunModal() { return -1; }

// ---------------------------------------------------------------- libcompression: zlib only
#define COMPRESSION_ZLIB 0x205
EXPORT size_t compression_decode_buffer(uint8_t *dst, size_t dstSize, const uint8_t *src, size_t srcSize, void *scratch, int algorithm) {
    if (algorithm != COMPRESSION_ZLIB || dst == NULL || src == NULL) return 0;
    z_stream s; memset(&s, 0, sizeof s);
    if (inflateInit2(&s, -15) != Z_OK) return 0;
    s.next_in = (Bytef *) src; s.avail_in = (uInt) srcSize;
    s.next_out = dst; s.avail_out = (uInt) dstSize;
    int r = inflate(&s, Z_FINISH);
    size_t produced = dstSize - s.avail_out;
    inflateEnd(&s);
    return (r == Z_STREAM_END || r == Z_OK || r == Z_BUF_ERROR) ? produced : 0;
}
