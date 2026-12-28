// LogicBridge R540: where a bundle has the file of a named image. -[NSBundle pathForImageResource:] tries some twenty file types, each with
// several reads of the disk, before it finds that the image is in the asset catalog; the views of the Library's rows ask for their icons
// every time they are put into a window. The bundles of the application and of the system do not change while it runs: the answer is kept.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

static id (*sPath)(id, SEL, id);
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableDictionaryRef sBundles; // bundle (kept) -> names -> path or kCFNull; or kCFNull: not asked again
static id send(id o, const char *s) { return ((id (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s)); }
static BOOL within(const char *path, const char *folder) { size_t n = folder ? strlen(folder) : 0; return n > 1 && strncmp(path, folder, n) == 0 && (path[n] == '/' || path[n] == 0); }
static CFMutableDictionaryRef namesOf(id bundle) { // under the lock
    const void *known = CFDictionaryGetValue(sBundles, bundle);
    if (known != NULL) return known == kCFNull ? NULL : (CFMutableDictionaryRef) known;
    const char *path = (const char *) send(send(bundle, "bundlePath"), "UTF8String");
    static char application[1024];
    if (application[0] == 0) {
        const char *p = (const char *) send(send(send((id) objc_getClass("NSBundle"), "mainBundle"), "bundlePath"), "UTF8String");
        strlcpy(application, p ? p : "?", sizeof application);
    }
    BOOL fixed = path != NULL && (within(path, application) || within(path, "/System") || within(path, "/usr"));
    CFMutableDictionaryRef names = fixed ? CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) : NULL;
    CFDictionarySetValue(sBundles, ((id (*)(id, SEL)) objc_msgSend)(bundle, sel_registerName("retain")), names ? (const void *) names : kCFNull);
    if (names) CFRelease(names);
    return names;
}
static id LBPathForImage(id self, SEL cmd, id name) {
    if (name == nil) return sPath(self, cmd, name);
    pthread_mutex_lock(&sLock);
    CFMutableDictionaryRef names = namesOf(self);
    const void *known = names ? CFDictionaryGetValue(names, name) : NULL;
    if (known != NULL && known != kCFNull) CFRetain(known);
    pthread_mutex_unlock(&sLock);
    if (known == kCFNull) return nil;
    if (known != NULL) return send((id) known, "autorelease");
    id path = sPath(self, cmd, name);
    if (names != NULL) {
        CFStringRef key = CFStringCreateCopy(NULL, (CFStringRef) name);
        pthread_mutex_lock(&sLock);
        CFDictionarySetValue(names, key, path ? (const void *) path : kCFNull);
        pthread_mutex_unlock(&sLock);
        CFRelease(key);
    }
    return path;
}
__attribute__((constructor)) static void LBInstallImageNames(void) {
    if (getenv("LB_NO_IMAGE_NAMES")) return;
    Class c = objc_getClass("NSBundle");
    Method m = c ? class_getInstanceMethod(c, sel_registerName("pathForImageResource:")) : NULL;
    if (m == NULL) return;
    sBundles = CFDictionaryCreateMutable(NULL, 0, NULL, &kCFTypeDictionaryValueCallBacks);
    sPath = (id (*)(id, SEL, id)) method_setImplementation(m, (IMP) LBPathForImage);
}

// +[NSBundle bundleWithIdentifier:]: every symbol of Logic's mixer asks for its bundle this way, and for one that is not among the known bundles
// CoreFoundation went through all loaded images each time (65 ms for the strips of one patch). A bundle that was found stays; that there is none is
// believed for as long as no image was loaded, at most a quarter of a second (the application may make the bundle itself).
#include <mach-o/dyld.h>
static id (*sBundleWith)(id, SEL, id);
static pthread_mutex_t sIdentifierLock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableDictionaryRef sFound, sMissed;
static uint32_t sMissedImages;
static CFAbsoluteTime sMissedAt;
static id LBBundleWithIdentifier(id self, SEL cmd, id identifier) {
    if (identifier == nil) return sBundleWith(self, cmd, identifier);
    pthread_mutex_lock(&sIdentifierLock);
    id found = (id) CFDictionaryGetValue(sFound, identifier);
    BOOL missed = NO;
    if (found == nil && CFDictionaryGetCount(sMissed)) {
        if (sMissedImages != _dyld_image_count() || fabs(CFAbsoluteTimeGetCurrent() - sMissedAt) > 0.25) CFDictionaryRemoveAllValues(sMissed);
        else missed = CFDictionaryContainsKey(sMissed, identifier);
    }
    pthread_mutex_unlock(&sIdentifierLock);
    if (found != nil || missed) return found;
    uint32_t images = _dyld_image_count();
    found = sBundleWith(self, cmd, identifier);
    pthread_mutex_lock(&sIdentifierLock);
    if (found != nil) CFDictionarySetValue(sFound, identifier, found);
    else {
        if (CFDictionaryGetCount(sMissed) == 0) { sMissedImages = images; sMissedAt = CFAbsoluteTimeGetCurrent(); }
        CFDictionarySetValue(sMissed, identifier, kCFNull);
    }
    pthread_mutex_unlock(&sIdentifierLock);
    return found;
}
// A bundle the application makes may be the one that was missing.
static id (*sInitBundle)(id, SEL, id);
static id LBInitBundleWithPath(id self, SEL cmd, id path) {
    self = sInitBundle(self, cmd, path);
    pthread_mutex_lock(&sIdentifierLock);
    CFDictionaryRemoveAllValues(sMissed);
    pthread_mutex_unlock(&sIdentifierLock);
    return self;
}
__attribute__((constructor)) static void LBInstallBundleIdentifiers(void) {
    Method m = class_getClassMethod(objc_getClass("NSBundle"), sel_registerName("bundleWithIdentifier:"));
    if (m == NULL || getenv("LB_NO_BUNDLE_CACHE")) return;
    sFound = CFDictionaryCreateMutable(NULL, 0, &kCFCopyStringDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    sMissed = CFDictionaryCreateMutable(NULL, 0, &kCFCopyStringDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    sBundleWith = (id (*)(id, SEL, id)) method_setImplementation(m, (IMP) LBBundleWithIdentifier);
    Method path = class_getInstanceMethod(objc_getClass("NSBundle"), sel_registerName("initWithPath:"));
    if (path) { sInitBundle = (id (*)(id, SEL, id)) method_getImplementation(path); method_setImplementation(path, (IMP) LBInitBundleWithPath); }
}
