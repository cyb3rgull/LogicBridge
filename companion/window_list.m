// LogicBridge: -[NSApplication windows] answers with the windows of this moment.
//
// It handed out its own list. Whoever went through it and made or closed a window on the way (the Auto Sampler does, for its progress bar) got an
// exception in the middle of the work. The copy keeps its windows alive, and -_checkForReleasedWindows, which lets go of a window that nobody but the
// application holds, does not count what the copies hold.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct Held { const void *window; long count; } *held; // by the copies
static long heldCount, heldRoom;
static void change(const void *window, long by) {
    pthread_mutex_lock(&lock);
    long i = 0; while (i < heldCount && held[i].window != window) i++;
    if (i == heldCount && by > 0) {
        if (heldCount == heldRoom) held = realloc(held, (heldRoom = heldRoom * 2 + 32) * sizeof *held);
        held[heldCount++] = (struct Held) {window, 0};
    }
    if (i < heldCount && (held[i].count += by) == 0) held[i] = held[--heldCount];
    pthread_mutex_unlock(&lock);
}
static long heldBy(const void *window) {
    long n = 0;
    pthread_mutex_lock(&lock);
    for (long i = 0; i < heldCount; i++) if (held[i].window == window) n = held[i].count;
    pthread_mutex_unlock(&lock);
    return n;
}
static const void *hold(CFAllocatorRef a, const void *window) { MSG(id)((id) window, S("retain")); change(window, 1); return window; }
static void letGo(CFAllocatorRef a, const void *window) { change(window, -1); MSG(void)((id) window, S("release")); }
static Boolean same(const void *a, const void *b) { return a == b || MSG(signed char, id)((id) a, S("isEqual:"), (id) b); }
static CFStringRef describe(const void *window) { return (CFStringRef) MSG(id)(MSG(id)((id) window, S("description")), S("copy")); }
static id (*sWindows)(id, SEL);
static id LBWindows(id self, SEL cmd) {
    CFArrayRef own = (CFArrayRef) sWindows(self, cmd);
    if (own == NULL) return nil;
    CFIndex n = CFArrayGetCount(own);
    const void **each = malloc((size_t) (n + 1) * sizeof *each);
    CFArrayGetValues(own, CFRangeMake(0, n), each);
    CFArrayCallBacks calls = {0, hold, letGo, describe, same};
    CFArrayRef list = CFArrayCreate(NULL, each, n, &calls);
    free(each);
    return MSG(id)((id) list, S("autorelease"));
}
static void LBCheckReleased(id self, SEL cmd) {
    CFMutableArrayRef own = (CFMutableArrayRef) sWindows(self, S("windows"));
    for (CFIndex i = own ? CFArrayGetCount(own) - 1 : -1; i >= 0; i--) {
        if (i >= CFArrayGetCount(own)) continue;
        id window = (id) CFArrayGetValueAtIndex(own, i);
        if (MSG(unsigned long)(window, S("retainCount")) != (unsigned long) heldBy(window) + 1) continue;
        void *key = NULL, *main = NULL;
        object_getInstanceVariable(self, "_keyWindow", &key); object_getInstanceVariable(self, "_mainWindow", &main);
        if (key == window) MSG(void, id)(self, S("_setKeyWindow:"), nil);
        if (main == window) MSG(void, id)(self, S("_setMainWindow:"), nil);
        MSG(void, unsigned long)((id) own, S("removeObjectAtIndex:"), (unsigned long) i);
        MSG(void)(self, S("_updateOcclusionState"));
    }
}
__attribute__((constructor)) static void LBInstallWindowList(void) {
    Class c = objc_getClass("NSApplication");
    Method list = c ? class_getInstanceMethod(c, S("windows")) : NULL, check = c ? class_getInstanceMethod(c, S("_checkForReleasedWindows")) : NULL;
    if (list == NULL || check == NULL || !class_getInstanceVariable(c, "_windows")) { fprintf(stderr, "LB_WINDOW_LIST no list of windows\n"); return; }
    sWindows = (id (*)(id, SEL)) method_getImplementation(list);
    method_setImplementation(check, (IMP) LBCheckReleased);
    method_setImplementation(list, (IMP) LBWindows);
}
