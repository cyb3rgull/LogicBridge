// LogicBridge: the two pointer requests the Win32 display did not know, -grabMouse: and -warpMouse:.
//
// CGAssociateMouseAndMouseCursorPosition and CGWarpMouseCursorPosition end in these NSDisplay methods. Win32Display had
// neither, so the call raised in the middle of the caller: Logic's value fields (MAVeNSScrubberView) hide and detach the
// pointer in their mouse-down handler, never got to record the value they start from, and every drag jumped to the minimum.
//
// The window service (lbws_*) has no call to hold or move the system pointer yet. Mouse motion produces deltas all the same,
// which is what the caller asks for; what is missing is that the pointer stands still meanwhile, so a drag ends at the edge
// of the screen. Once the service has the calls they are used.
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
typedef struct { double x, y; } LBPoint; // NSPoint
static void LBGrabMouse(id self, SEL cmd, signed char grab) {
    static void (*hold)(int); static int looked;
    if (!looked) { looked = 1; hold = (void (*)(int)) dlsym(RTLD_DEFAULT, "lbws_pointer_hold"); }
    if (hold != NULL) hold(grab != 0);
}
static void LBWarpMouse(id self, SEL cmd, LBPoint position) {
    static void (*warp)(double, double); static int looked;
    if (!looked) {
        looked = 1; warp = (void (*)(double, double)) dlsym(RTLD_DEFAULT, "lbws_pointer_warp");
        if (warp == NULL) fprintf(stderr, "LB_POINTER warp not available, the pointer stays where it is\n");
    }
    if (warp != NULL) warp(position.x, position.y);
}
__attribute__((constructor)) static void LBInstallPointer(void) {
    Class display = objc_getClass("Win32Display");
    if (display == Nil) { fprintf(stderr, "LB_POINTER no Win32Display\n"); return; }
    // Only where the class has none of its own.
    class_addMethod(display, sel_registerName("grabMouse:"), (IMP) LBGrabMouse, "v@:c");
    class_addMethod(display, sel_registerName("warpMouse:"), (IMP) LBWarpMouse, "v@:{CGPoint=dd}");
}
