// LogicBridge R566: slow moments leave a trace. The host looks at the main thread while a turn of its run loop takes longer than LB_SLOW_WATCH ms (150 if it is
// not set, 0: never) and writes where it was into the log (lb_slow_watch, r566/host/slow_host.py). What a real session with a real mouse shows can be read there.
#import <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
static volatile uint64_t sBusy; static uint64_t sTurn;
static void turn(CFRunLoopObserverRef o, CFRunLoopActivity activity, void *info) { sBusy = activity == kCFRunLoopAfterWaiting ? ++sTurn : 0; }
__attribute__((constructor)) static void LBInstallSlowWatch(void) {
    const char *limit = getenv("LB_SLOW_WATCH"); int ms = limit != NULL ? atoi(limit) : 150; if (ms <= 0 || getenv("LB_SAMPLE_MAIN") != NULL) return;
    void (*watch)(const volatile uint64_t *, uint32_t) = dlsym(RTLD_DEFAULT, "lb_slow_watch"); if (watch == NULL) return;
    CFRunLoopObserverRef o = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopAfterWaiting, true, 0, turn, NULL);
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes); watch(&sBusy, (uint32_t) ms);
}
