// LogicBridge: a thread of NSThread gives itself back when it ends (R581).
// Foundation prepares attributes for a detached thread and then starts the thread without them. Nobody joins such a thread, so its handle, its run loop's
// timer and its record stayed until the program ended, about 20 for each song. LB_NO_THREAD_DETACH=1: off.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

static void (*sStart)(id, SEL);
static ptrdiff_t sThread;
static void start(id self, SEL cmd) {
    [self retain]; // (it can have ended already)
    pthread_t *thread = (pthread_t *) ((char *) (void *) self + sThread), before = *thread;
    sStart(self, cmd);
    if (*thread != NULL && *thread != before) pthread_detach(*thread);
    [self release];
}
__attribute__((constructor)) static void install(void) {
    Method m = class_getInstanceMethod([NSThread class], @selector(start));
    Ivar v = class_getInstanceVariable([NSThread class], "_thread");
    if (getenv("LB_NO_THREAD_DETACH")) return;
    if (m == NULL || v == NULL) { fprintf(stderr, "LB_THREAD_DETACH not installed\n"); return; }
    sThread = ivar_getOffset(v);
    sStart = (void (*)(id, SEL)) method_setImplementation(m, (IMP) start);
}
