// LogicBridge R556: where an exception came from that the application caught and went on after.
//
// NSApplication says no more than "NSApplication got exception: index (3) beyond array bounds (3)", and by then the callers are gone. Those of the
// last exceptions are kept when they are thrown (a walk over the frame pointers; most exceptions are caught by those who expect them, and say
// nothing), and told with the report:  LB_REPORTED < CoreFoundation+0x1a2b < MAToolKit+0x3c4d …
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef id (*LBPreprocessor)(id);
extern LBPreprocessor objc_setExceptionPreprocessor(LBPreprocessor);
enum { LBKept = 8, LBDeep = 40 };
typedef struct { id exception; void *from[LBDeep]; int depth; } LBThrown;
static LBThrown sThrown[LBKept];
static unsigned sNext;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static LBPreprocessor sBefore;
static void (*sReport)(id, SEL, id);

static void say(const char *what, id e, const LBThrown *one) {
    char line[2400]; int n = snprintf(line, sizeof line, "%s %s", what, object_getClassName(e));
    for (int i = 1; i < one->depth && n < (int) sizeof line - 120; i++) {
        Dl_info d;
        if (!dladdr(one->from[i], &d) || d.dli_fname == NULL) continue;
        const char *f = strrchr(d.dli_fname, '/');
        n += snprintf(line + n, sizeof line - (size_t) n, " < %.60s+0x%lx", f ? f + 1 : d.dli_fname, (unsigned long) ((char *) one->from[i] - (char *) d.dli_fbase));
    }
    fprintf(stderr, "%s\n", line);
}
static int sAll; // LB_EXCEPTIONS=1: each one as it is thrown, also those somebody catches
static id thrown(id e) {
    LBThrown now; now.exception = e; now.depth = 0;
    const char *end = pthread_get_stackaddr_np(pthread_self()), *low = __builtin_frame_address(0);
    for (void **fp = __builtin_frame_address(0); now.depth < LBDeep && ((unsigned long) fp & 7) == 0 && (const char *) fp >= low && (const char *) (fp + 2) <= end && fp[1] != NULL; fp = (void **) fp[0]) {
        now.from[now.depth++] = fp[1];
        if ((void **) fp[0] <= fp) break;
    }
    pthread_mutex_lock(&sLock);
    sThrown[sNext++ % LBKept] = now;
    pthread_mutex_unlock(&sLock);
    if (sAll) {
        id why = class_respondsToSelector(object_getClass(e), sel_registerName("reason")) ? ((id (*)(id, SEL)) objc_msgSend)(e, sel_registerName("reason")) : nil;
        say("LB_THROWN", e, &now);
        fprintf(stderr, "LB_THROWN because: %s\n", why ? ((const char *(*)(id, SEL)) objc_msgSend)(why, sel_registerName("UTF8String")) : "-");
    }
    return sBefore ? sBefore(e) : e;
}
static void report(id self, SEL cmd, id e) {
    sReport(self, cmd, e);
    LBThrown one; one.depth = 0;
    pthread_mutex_lock(&sLock);
    for (unsigned i = 1; i <= LBKept && one.depth == 0; i++) { const LBThrown *t = &sThrown[(sNext - i) % LBKept]; if (e != nil && t->exception == e) one = *t; } // (the newest one at this address)
    pthread_mutex_unlock(&sLock);
    if (one.depth == 0) return;
    say("LB_REPORTED", e, &one);
}
__attribute__((constructor)) static void LBInstallReportedExceptions(void) {
    Class application = objc_getClass("NSApplication");
    Method m = application ? class_getInstanceMethod(application, sel_registerName("reportException:")) : NULL;
    if (m == NULL) return;
    sReport = (void (*)(id, SEL, id)) method_setImplementation(m, (IMP) report);
    sAll = getenv("LB_EXCEPTIONS") != NULL;
    sBefore = objc_setExceptionPreprocessor(thrown);
}
