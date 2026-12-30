// LogicBridge R525 candidate (on with LB_HI_DISPLAY=1): the AppKit display cycle also runs in HIToolbox's event
// wait. AppKit's own -nextEventMatchingMask:... lays out, displays and composites dirty windows before it looks at
// the queue, but an application that takes its events through HIToolbox (ReceiveNextEvent, TrackMouseLocation, as
// in Carbon-style control tracking loops) never passes there, so views it invalidates while tracking are drawn only
// when something else displays them. HIToolbox calls its event poll functions each time through its wait, before
// it looks at the queue; registered there, the same display cycle (layout and display of dirty windows, compositing
// of the layer trees drawn, presentation) runs at the same point as in AppKit's own event wait.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

unsigned LBHIDisplayPolls, LBHIDisplayPasses; // read by frame_stats.m
typedef void (*PollProc)(void *queue, void *info);
static void (*flushWindows)(void);
static BOOL active;

static Class gApp, gContext;
static SEL gShared, gDisplay, gRender;
static void displayCycleResolved(void *queue, void *info) {
    ++LBHIDisplayPolls;
    if (active || ![NSThread isMainThread]) return;
    id app = ((id (*)(id, SEL)) objc_msgSend)((id) gApp, gShared);
    if (app == nil) return;
    active = YES;
    @autoreleasepool {
        ++LBHIDisplayPasses;
        ((void (*)(id, SEL)) objc_msgSend)(app, gDisplay);
        if (gContext) ((void (*)(id, SEL)) objc_msgSend)((id) gContext, gRender);
        if (flushWindows) flushWindows();
    }
    active = NO;
    (void) queue; (void) info;
}

static BOOL installed;
static void tryInstall(BOOL last) {
    if (installed) return;
    OSStatus (*add)(PollProc, void *) = (OSStatus (*)(PollProc, void *)) dlsym(RTLD_DEFAULT, "_HIAddEventPollProc");
    gApp = objc_getClass("NSApplication");
    gContext = objc_getClass("CALayerContext");
    gShared = sel_registerName("sharedApplication");
    gDisplay = sel_registerName("_displayAllWindowsIfNeeded");
    gRender = sel_registerName("_lbRenderAllPending");
    flushWindows = (void (*)(void)) dlsym(RTLD_DEFAULT, "LBGpuFlushPendingWindows");
    if (!add || !gApp || !class_getInstanceMethod(gApp, gDisplay) ||
        (gContext && !class_getClassMethod(gContext, gRender))) {
        if (last) fprintf(stderr, "LB_HI_DISPLAY unavailable (poll=%d app=%d)\n", add != NULL, gApp != Nil);
        return;
    }
    installed = YES;
    OSStatus status = add(displayCycleResolved, NULL);
    fprintf(stderr, "LB_HI_DISPLAY installed status=%d flush=%d\n", (int) status, flushWindows != NULL);
}

__attribute__((constructor)) static void installHIDisplay(void) {
    if (getenv("LB_HI_DISPLAY") == NULL) return;
    tryInstall(NO);
    if (!installed)
        // HIToolbox may not be loaded yet when this library initializes: retry once the application has launched
        [[NSNotificationCenter defaultCenter] addObserverForName: @"NSApplicationWillFinishLaunchingNotification"
                                                          object: nil queue: nil usingBlock: ^(NSNotification *note) {
            tryInstall(YES);
        }];
}
