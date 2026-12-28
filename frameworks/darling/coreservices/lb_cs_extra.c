// LogicBridge: CoreServices pieces with no Darling implementation usable here.
// FSEvents: there is no fseventsd; streams cannot be created (NULL, as documented for failure) and every other call
// is a safe no-op on NULL. Volume/Spotlight configuration queries report failure. UT helpers are implemented.
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <sys/types.h>
typedef int32_t OSStatus; typedef uint32_t OSType; typedef uint64_t FSEventStreamEventId;
typedef struct __FSEventStream* FSEventStreamRef;
#define EXPORT __attribute__((visibility("default")))

EXPORT FSEventStreamRef FSEventStreamCreate(CFAllocatorRef a, void* cb, void* ctx, CFArrayRef paths, FSEventStreamEventId since, CFTimeInterval latency, uint32_t flags) { return NULL; }
EXPORT void FSEventStreamScheduleWithRunLoop(FSEventStreamRef s, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT void FSEventStreamSetDispatchQueue(FSEventStreamRef s, void* q) {}
EXPORT Boolean FSEventStreamStart(FSEventStreamRef s) { return false; }
EXPORT void FSEventStreamStop(FSEventStreamRef s) {}
EXPORT void FSEventStreamInvalidate(FSEventStreamRef s) {}
EXPORT void FSEventStreamRelease(FSEventStreamRef s) {}
EXPORT FSEventStreamEventId FSEventStreamFlushSync(FSEventStreamRef s) { return 0; }
EXPORT FSEventStreamEventId FSEventsGetCurrentEventId(void) { return 0; }

EXPORT OSStatus PBGetVolumeInfoSync(void* pb) { return -50; /* paramErr */ }
EXPORT OSStatus FSResolveNodeID(int16_t volume, uint32_t nodeID, void* ref) { return -43; /* fnfErr */ }
EXPORT int64_t CSDiskSpaceGetRecoveryEstimate(CFURLRef volume) { return 0; }
EXPORT CFDictionaryRef _MDConfigCopyStoreAttributes(CFStringRef path) { return NULL; }
#ifndef LB_DARLING_MDQUERY_EXTRAS /* newer Darling MDQuery.c implements it */
EXPORT void MDQuerySetSortComparator(void* query, void* comparator, void* context) {}
#endif

EXPORT Boolean UTTypeEqual(CFStringRef a, CFStringRef b) { return a && b && CFStringCompare(a, b, kCFCompareCaseInsensitive) == kCFCompareEqualTo; }
EXPORT CFDictionaryRef UTTypeCopyDeclaration(CFStringRef type) { return NULL; }
EXPORT CFStringRef UTCreateStringForOSType(OSType t)
{
	char c[5] = {(char)(t >> 24), (char)(t >> 16), (char)(t >> 8), (char)t, 0};
	return CFStringCreateWithCString(kCFAllocatorDefault, c, kCFStringEncodingMacRoman);
}
EXPORT OSType UTGetOSTypeFromString(CFStringRef s)
{
	char c[8] = {0};
	if (!s || !CFStringGetCString(s, c, sizeof c, kCFStringEncodingMacRoman) || c[4]) return 0;
	return ((OSType)(uint8_t)c[0] << 24) | ((OSType)(uint8_t)c[1] << 16) | ((OSType)(uint8_t)c[2] << 8) | (uint8_t)c[3];
}

// ---- UTType queries used by the UniformTypeIdentifiers framework (LogicBridge) ----
// The type table itself lives in liblbuicompat (UTTypeConformsTo, UTTypeCopyPreferredTagWithClass); these answer from it.
extern Boolean UTTypeConformsTo(CFStringRef uti, CFStringRef conformsTo);
extern CFStringRef UTTypeCopyPreferredTagWithClass(CFStringRef uti, CFStringRef tagClass);

EXPORT Boolean UTTypeIsDynamic(CFStringRef uti) { return uti != NULL && CFStringHasPrefix(uti, CFSTR("dyn.")); }

// Declared: a type the table has a filename extension for, or a type in Apple's own namespaces (which Launch Services
// declares on a Mac). There is no Launch Services database of third-party declarations here.
EXPORT Boolean UTTypeIsDeclared(CFStringRef uti)
{
    if (uti == NULL || UTTypeIsDynamic(uti)) return false;
    CFStringRef ext = UTTypeCopyPreferredTagWithClass(uti, CFSTR("public.filename-extension"));
    if (ext != NULL) { CFRelease(ext); return true; }
    return CFStringHasPrefix(uti, CFSTR("public.")) || CFStringHasPrefix(uti, CFSTR("com.apple."));
}

// The well-known supertypes the type conforms to (the table records one parent chain per type).
EXPORT CFArrayRef UTTypeCopyParentIdentifiers(CFStringRef uti)
{
    static const char *const known[] = {"public.item", "public.data", "public.content", "public.directory", "public.folder",
        "com.apple.package", "com.apple.bundle", "public.text", "public.plain-text", "public.image", "public.audio",
        "public.movie", "public.archive", "public.disk-image"};
    CFMutableArrayRef parents = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    if (uti == NULL) return parents;
    for (size_t i = 0; i < sizeof known / sizeof known[0]; i++) {
        CFStringRef candidate = CFStringCreateWithCString(kCFAllocatorDefault, known[i], kCFStringEncodingUTF8);
        if (CFStringCompare(candidate, uti, kCFCompareCaseInsensitive) != kCFCompareEqualTo && UTTypeConformsTo(uti, candidate))
            CFArrayAppendValue(parents, candidate);
        CFRelease(candidate);
    }
    return parents;
}

EXPORT CFArrayRef UTTypeCopyAllTagsWithClass(CFStringRef uti, CFStringRef tagClass)
{
    CFStringRef tag = uti != NULL && tagClass != NULL ? UTTypeCopyPreferredTagWithClass(uti, tagClass) : NULL;
    if (tag == NULL) return NULL;
    CFArrayRef tags = CFArrayCreate(kCFAllocatorDefault, (const void **) &tag, 1, &kCFTypeArrayCallBacks);
    CFRelease(tag);
    return tags;
}

// FSEventsCopyUUIDForDevice (Logic 13): the UUID of a device's FSEvents database. Without fseventsd no device has
// one; Apple documents NULL for that case (e.g. a device that is not journaled by FSEvents).
EXPORT CFUUIDRef FSEventsCopyUUIDForDevice(dev_t dev) { (void) dev; return NULL; }
