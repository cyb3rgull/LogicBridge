// LogicBridge: how often Logic shows what a drag has changed.
//
// While the mouse button is down Logic takes in every move of the mouse, but passes on what it changed (playhead, position display, regions, fades) at most
// 30 times a second: uperiodic() returns at once when its last pass is less than 1/30 s ago. The playhead therefore follows the hand in steps of 36 ms, however
// little there is to do (5 ms per step, measured), and at a display with 144 pictures a second one sees four of them without a change and then a jump.
//
// The limit is there to leave time for the drag itself. Here it follows what a pass costs: the next one may begin once twice the time of the last (with its
// picture) is over, 6.5 ms at the least and never later than Logic's own 1/30 s. The moment of the last pass is a variable of Logic's; it is put back to the
// beginning when that time has come, and Logic then does its pass with the move it has just been handed. The program itself stays as it is. The variable is found
// through the code of uperiodic(), and only if that is exactly the comparison described here; otherwise nothing is done.
// LB_NO_DRAG_STEPS=1: as before. LB_TRACE_DRAG_STEPS=1: each pass and its cost.
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern double CACurrentMediaTime(void);
static double *sLast; // Logic's: when the last pass began, in seconds
static int sTrace;
static const unsigned char *target(const unsigned char *at, int length) { int32_t d; memcpy(&d, at + length - 4, 4); return at + length + d; } // of a RIP-relative instruction
static double *find(void) {
    const unsigned char *f = (const unsigned char *) dlsym(RTLD_DEFAULT, "_Z9uperiodicv");
    static const unsigned char subtract[] = {0xf2, 0x0f, 0x5c, 0x0d}, load[] = {0xf2, 0x0f, 0x10, 0x15}, compare[] = {0x66, 0x0f, 0x2e, 0xd1, 0x73}, store[] = {0xf2, 0x0f, 0x11, 0x05};
    for (int i = 0; f != NULL && i < 0x100; i++) { // now - last; 1/30; not over yet: back; last = now
        const unsigned char *p = f + i;
        if (memcmp(p, subtract, 4) || memcmp(p + 8, load, 4) || memcmp(p + 16, compare, 5) || memcmp(p + 22, store, 4)) continue;
        const double *limit = (const double *) target(p + 8, 8);
        if (target(p, 8) != target(p + 22, 8) || *limit < 0.0333 || *limit > 0.0334) break;
        return (double *) target(p, 8);
    }
    fprintf(stderr, "LB_DRAG_STEPS not installed\n");
    return NULL;
}
static double sSeen, sCost; // the pass that was looked at last (0: it may begin), and what it cost with its picture
// The event loop has drawn everything a turn has changed.
__attribute__((visibility("hidden"))) void LBDragStepShown(void) {
    if (sLast == NULL || *sLast == sSeen) return;
    sSeen = *sLast; sCost = CACurrentMediaTime() - sSeen;
    if (sTrace) fprintf(stderr, "LB_DRAG_STEP %.1f took %.1f ms\n", sSeen * 1000, sCost * 1000);
}
// A move with the button down is about to be handed over.
__attribute__((visibility("hidden"))) void LBDragStepHanded(void) {
    static int state;
    if (state == 0) { state = getenv("LB_NO_DRAG_STEPS") ? -1 : 1; sTrace = getenv("LB_TRACE_DRAG_STEPS") != NULL; if (state > 0) sLast = find(); }
    if (sLast == NULL || *sLast != sSeen) return; // (a pass whose picture is still to come)
    if (CACurrentMediaTime() - sSeen < (sCost * 2 < 0.0065 ? 0.0065 : sCost * 2)) return; // (Logic's own limit holds: after 1/30 s it goes on by itself)
    *sLast = sSeen = 0;
}
