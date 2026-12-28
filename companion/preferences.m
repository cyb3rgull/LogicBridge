// LogicBridge: setting a preference without a file and without reading all others again.
//
// On macOS a preference that is set goes to a daemon, which writes the file in its own time. CoreFoundation here wrote the application's whole
// property list within every -[NSUserDefaults setObject:forKey:] (14 ms with Logic's), and threw away the table all reads are answered from, so
// that the next read copied every domain again (9 ms). Logic sets preferences while it loads a patch, shows a window or changes a tool.
// Here the value goes into the domain and the table, and the domain writes itself 0.4 s after the last change (3 s at the most) in the background,
// with the means it has for setting several values at once. -synchronize and the end of the process write at once.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
typedef struct { void *create, *destroy; CFTypeRef (*fetch)(void *, void *, CFStringRef); void (*write)(void *, void *, CFStringRef, CFTypeRef); void *synchronize, *keys, *copy, *readable; void (*several)(void *, void *, Boolean); } Calls;
typedef struct { void *isa; uint64_t info; const Calls *calls; void *context, *data; } Domain;
typedef struct { CFMutableArrayRef search; CFMutableDictionaryRef table; CFStringRef name; } Prefs;
static void (*sSet)(CFStringRef, CFTypeRef, CFStringRef);
static Prefs *(*sStandard)(CFStringRef);
static Domain *(*sDomain)(CFStringRef, CFStringRef, CFStringRef);
static pthread_mutex_t *sLock;
static Domain **sRegistration;

static pthread_mutex_t sHeldLock = PTHREAD_MUTEX_INITIALIZER; // the domains that keep their changes to themselves for now
static Domain *sHeld[16];
static int sHeldCount;
static double sFirst, sLast;
static BOOL sWaiting;
static dispatch_queue_t sQueue;

static void writeHeld(void) {
    pthread_mutex_lock(&sHeldLock);
    Domain *held[16];
    int count = sHeldCount;
    memcpy(held, sHeld, sizeof(held));
    sHeldCount = 0;
    pthread_mutex_unlock(&sHeldLock);
    for (int i = 0; i < count; i++) held[i]->calls->several(held[i]->context, held[i]->data, false); // (writes what has changed when it was the last to hold it)
}
static void later(void *unused) {
    double now = CFAbsoluteTimeGetCurrent();
    pthread_mutex_lock(&sHeldLock);
    double wait = sLast + .4 - now;
    if (now - sFirst > 3) wait = 0;
    if (wait <= 0) sWaiting = NO;
    pthread_mutex_unlock(&sHeldLock);
    if (wait > 0) dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (wait * 1e9)), sQueue, NULL, later);
    else writeHeld();
}
// Before the value is set. NO when the domain has to write by itself.
static void hold(Domain *domain) {
    if (domain->calls->several == NULL) return;
    pthread_mutex_lock(&sHeldLock);
    int i = 0;
    while (i < sHeldCount && sHeld[i] != domain) i++;
    BOOL begins = i == sHeldCount && i < 16;
    if (begins) {
        if (i == 0) sFirst = CFAbsoluteTimeGetCurrent();
        sHeld[sHeldCount++] = domain;
        domain->calls->several(domain->context, domain->data, true); // (only counts)
    }
    sLast = CFAbsoluteTimeGetCurrent();
    BOOL start = !sWaiting && sHeldCount > 0;
    if (start) sWaiting = YES;
    pthread_mutex_unlock(&sHeldLock);
    if (start) dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (.4 * 1e9)), sQueue, NULL, later);
}
static CFTypeRef valueOf(Domain *domain, CFStringRef key) { return domain->calls->fetch(domain->context, domain->data, key); }

static void LBSetAppValue(CFStringRef key, CFTypeRef value, CFStringRef application) {
    Prefs *prefs = key && application ? sStandard(application) : NULL;
    if (prefs == NULL) { sSet(key, value, application); return; }
    pthread_mutex_lock(sLock);
    Domain *domain = sDomain(prefs->name, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (domain != NULL) {
        hold(domain);
        domain->calls->write(domain->context, domain->data, key, value);
        CFIndex count = CFArrayGetCount(prefs->search);
        if (prefs->table != NULL && CFArrayContainsValue(prefs->search, CFRangeMake(0, count), domain)) {
            if (CFGetRetainCount(prefs->table) == 1) { // the table all reads are answered from: this one value, from the first domain that has it, the registered defaults last
                CFTypeRef now = NULL;
                for (CFIndex i = 0; i < count && now == NULL; i++) {
                    Domain *one = (Domain *) CFArrayGetValueAtIndex(prefs->search, i);
                    if (one != NULL && one != *sRegistration) now = valueOf(one, key);
                }
                if (now == NULL && *sRegistration != NULL && CFArrayContainsValue(prefs->search, CFRangeMake(0, count), *sRegistration)) now = valueOf(*sRegistration, key);
                if (now != NULL) { CFDictionarySetValue(prefs->table, key, now); CFRelease(now); }
                else CFDictionaryRemoveValue(prefs->table, key);
            } else { // somebody holds it (-dictionaryRepresentation)
                CFRelease(prefs->table);
                prefs->table = NULL;
            }
        }
    }
    pthread_mutex_unlock(sLock);
}

static unsigned rebind(void *from, void *to) {
    unsigned done = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header_64 *h = (const struct mach_header_64 *) _dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        if (h == NULL || h->magic != MH_MAGIC_64) continue;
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
__attribute__((constructor)) static void LBInstallPreferences(void) {
    if (getenv("LB_NO_PREFERENCE_BATCH")) return;
    sSet = (__typeof__(sSet)) dlsym(RTLD_DEFAULT, "CFPreferencesSetAppValue");
    if (sSet == NULL) return;
    // CoreFoundation's own means, which it does not export: found from its exported function, and only in the build they are known of.
    const unsigned char *base = (const unsigned char *) sSet - 0x1470;
    static const unsigned char set[] = {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x50, 0x49, 0x89, 0xd6, 0x49, 0x89, 0xf7, 0x48, 0x89, 0xfb, 0x48, 0x8d, 0x3d, 0x8e, 0xf9, 0x13, 0x00};
    static const unsigned char several[] = {0x48, 0x8b, 0x40, 0x40, 0x48, 0x85, 0xc0};
    if (memcmp(base + 0x14b0, set, sizeof(set)) || memcmp(base + 0x67f50, several, sizeof(several)) || memcmp(base + 0x67950, set, 4) || memcmp(base + 0x10d0, set, 4)) {
        fprintf(stderr, "LB_PREFERENCES another CoreFoundation, left as it is\n");
        return;
    }
    sStandard = (__typeof__(sStandard)) (void *) (base + 0x10d0);
    sDomain = (__typeof__(sDomain)) (void *) (base + 0x67950);
    sLock = (pthread_mutex_t *) (base + 0x14c3 + 7 + 0x13f98e);
    sRegistration = (Domain **) (base + 0x1569c8);
    sQueue = dispatch_queue_create("LogicBridge.preferences", NULL);
    if (rebind((void *) sSet, (void *) LBSetAppValue) == 0) fprintf(stderr, "LB_PREFERENCES no caller\n");
    atexit(writeHeld);
}
