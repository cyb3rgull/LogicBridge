// LogicBridge R567: a project that is to be opened waits until Logic's sound library is ready.
//
// At the start Logic locks its package manager on the main thread and unlocks it in a task that comes once the database of the packages is there. A project
// opened in between asks the manager for the project's files: the same thread, the same lock, and Logic waits for itself for ever (seen at every start in
// Chinese, whose database takes longer; possible in any language). Logic has the means to wait: files it cannot take yet are put on a list, which it looks
// through whenever it is idle. So it cannot take any while its manager is locked. LB_NO_OPEN_LATER=1: as before.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
static _Atomic int sHeld;
static double sSince;
static int sAsked;
static void (*sLock)(id, SEL), (*sUnlock)(id, SEL);
static signed char (*sAccept)(id, SEL);
static void lock(id self, SEL cmd) { sLock(self, cmd); sSince = CFAbsoluteTimeGetCurrent(); sHeld = 1; }
static void unlock(id self, SEL cmd) {
    const double took = CFAbsoluteTimeGetCurrent() - sSince;
    sHeld = 0;
    sUnlock(self, cmd);
    fprintf(stderr, "LB_OPEN_LATER the sound library was ready after %.0f ms%s\n", took * 1000, sAsked ? ", a project waited for it" : "");
}
static signed char accept(id self, SEL cmd) {
    if (sHeld) { sAsked = 1; return 0; }
    return sAccept(self, cmd);
}
static void install(void) {
    Class manager = objc_getClass("MAContentPackageManager"), app = objc_getClass("CLgAppManager");
    Method l = manager ? class_getClassMethod(manager, sel_registerName("lockSharedInstance")) : NULL, u = manager ? class_getClassMethod(manager, sel_registerName("unlockSharedInstance")) : NULL;
    Method a = app ? class_getInstanceMethod(app, sel_registerName("doAcceptOpenFiles")) : NULL;
    if (!l || !u || !a) { fprintf(stderr, "LB_OPEN_LATER not installed\n"); return; }
    sLock = (__typeof__(sLock)) method_setImplementation(l, (IMP) lock);
    sUnlock = (__typeof__(sUnlock)) method_setImplementation(u, (IMP) unlock);
    sAccept = (__typeof__(sAccept)) method_setImplementation(a, (IMP) accept);
}
__attribute__((constructor)) static void LBInstallOpenLater(void) {
    if (getenv("LB_NO_OPEN_LATER")) return;
    ((id (*)(id, SEL, id, id, id, void (^)(id))) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSNotificationCenter"), sel_registerName("defaultCenter")), sel_registerName("addObserverForName:object:queue:usingBlock:"),
        (id) CFSTR("NSApplicationWillFinishLaunchingNotification"), nil, nil, ^(id note) { install(); });
}
