// LogicBridge R581, for tests only: LB_WATCH_RETAINS=<class>[,<class>…] writes down who keeps and who lets go of the objects of these classes (and of
// classes below them): one record of 128 bytes for each -retain, -release, -autorelease, weak load and -dealloc, with 14 callers, to /private/tmp/lb-retains.
// r581/retains.py adds them up. Without the variable nothing here runs.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct { uint64_t object; uint32_t kind, thread; uint64_t from[14]; } Record;
static int sFile = -1, sCount;
static Class sClass[16];
static __attribute__((noinline)) void note(id self, uint32_t kind, void **frame) {
    Record r = {(uint64_t) self, kind, (uint32_t) pthread_mach_thread_np(pthread_self()), {0}};
    uintptr_t top = (uintptr_t) pthread_get_stackaddr_np(pthread_self()), at = (uintptr_t) frame;
    for (int i = 0; i < 14; i++) {
        if (at < (uintptr_t) &r || at + 16 > top || at % 8) break;
        void **f = (void **) at;
        if (!f[1]) break;
        r.from[i] = (uint64_t) f[1];
        if ((uintptr_t) f[0] <= at) break;
        at = (uintptr_t) f[0];
    }
    write(sFile, &r, sizeof r);
}
static Class owner(id self) {
    for (Class c = object_getClass(self); c; c = class_getSuperclass(c))
        for (int i = 0; i < sCount; i++) if (sClass[i] == c) return class_getSuperclass(c);
    return class_getSuperclass(object_getClass(self));
}
#define UP(type, ...) struct objc_super s = {self, owner(self)}; ((type (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&s, cmd)
static id watchRetain(id self, SEL cmd) { note(self, 1, __builtin_frame_address(0)); struct objc_super s = {self, owner(self)}; return ((id (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&s, cmd); }
static void watchRelease(id self, SEL cmd) { note(self, 2, __builtin_frame_address(0)); struct objc_super s = {self, owner(self)}; ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&s, cmd); }
static id watchAutorelease(id self, SEL cmd) { note(self, 3, __builtin_frame_address(0)); struct objc_super s = {self, owner(self)}; return ((id (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&s, cmd); }
static signed char watchWeak(id self, SEL cmd) { struct objc_super s = {self, owner(self)}; signed char yes = ((signed char (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&s, cmd); if (yes) note(self, 4, __builtin_frame_address(0)); return yes; }
static void install(void) {
    if (sFile >= 0) return;
    sFile = open("/private/tmp/lb-retains", O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    char *names = strdup(getenv("LB_WATCH_RETAINS")), *rest = names, *one;
    while ((one = strsep(&rest, ",")) && sCount < 16) {
        Class k = objc_getClass(one);
        fprintf(stderr, "LB_WATCH_RETAINS %s %s\n", one, k ? "watched" : "not there");
        if (!k) continue;
        sClass[sCount++] = k;
        class_addMethod(k, sel_registerName("retain"), (IMP) watchRetain, "@@:"); class_addMethod(k, sel_registerName("release"), (IMP) watchRelease, "v@:");
        class_addMethod(k, sel_registerName("autorelease"), (IMP) watchAutorelease, "@@:"); class_addMethod(k, sel_registerName("retainWeakReference"), (IMP) watchWeak, "c@:");
    }
}
static void *waitForApp(void *none) { // (too early for an observer: the application is not there yet)
    id *app = NULL;
    while (!app || !*app || !((signed char (*)(id, SEL)) objc_msgSend)(*app, sel_registerName("isRunning"))) { usleep(20000); app = (id *) dlsym(RTLD_DEFAULT, "NSApp"); }
    install();
    return NULL;
}
__attribute__((constructor)) static void start(void) {
    pthread_t t;
    if (getenv("LB_WATCH_RETAINS")) pthread_create(&t, NULL, waitForApp, NULL);
}
