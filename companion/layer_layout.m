// LogicBridge: a layer that changes its own bounds while it is being laid out is not marked for another layout by that.
//
// QuartzCore (Cocotron) clears the layout mark, sends -layoutSublayers, and marks the layer again whenever its bounds change.
// A layout method that sizes the layer itself - Logic's graph control points set the size and then the size rounded to
// pixels in -layoutSublayersOfLayer: of their own body layer - therefore stayed marked for ever: every frame laid it out
// again, gave it a new implicit animation of its bounds that never got to run, and that animation asked for the next frame.
// The main thread did nothing else any more and no event reached the program (Channel EQ).
// The same method has to come to rest on macOS, so the bounds a layer gets from its own layout are the result of that
// layout. When they differ from the bounds the layout began with, it runs once more (a layout that places sublayers first
// and sizes the layer afterwards), but not a third time. An explicit -setNeedsLayout, and changes to other layers, mark as
// before.
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define SELN(name) ({ static SEL lbSel; if (!lbSel) lbSel = sel_registerName(name); lbSel; })

typedef struct LBLayoutFrame { id layer; struct LBLayoutFrame *outer; BOOL dropped; } LBLayoutFrame;
static __thread LBLayoutFrame *sCurrent;
static void (*sLayoutIfNeeded)(id, SEL);
static void (*sSetBounds)(id, SEL, CGRect);
static ptrdiff_t sNeedsLayout;

static ptrdiff_t sBounds, sSublayers;
static char sAgainKey;
static CGRect LBBoundsOf(id layer) { return *(CGRect *) ((char *) (void *) layer + sBounds); }
static void LBLayOut(id self, SEL cmd) {
    if (*((signed char *) (void *) self + sNeedsLayout) == 0) { // nothing to do for this layer (this runs for every layer of every frame)
        id children = *(id *) ((char *) (void *) self + sSublayers);
        unsigned long count = children ? ((unsigned long (*)(id, SEL)) objc_msgSend)(children, SELN("count")) : 0;
        if (count == 0) return;
        ((id (*)(id, SEL)) objc_msgSend)(children, SELN("retain")); // kept: a sublayer's layout may give the layer other ones (a new array)
        @try {
            id some[32]; // R555: all of them at once, and those that are asked this same question without a message (thousands per frame)
            for (unsigned long from = 0; from < count; from += 32) {
                struct { unsigned long at, length; } part = { from, count - from < 32 ? count - from : 32 };
                ((void (*)(id, SEL, id *, __typeof__(part))) objc_msgSend)(children, SELN("getObjects:range:"), some, part);
                for (unsigned long i = 0; i < part.length; i++) {
                    static __thread Class ours;
                    Class class = object_getClass(some[i]);
                    if (class != ours) {
                        if (class_getMethodImplementation(class, cmd) != (IMP) LBLayOut) { ((void (*)(id, SEL)) objc_msgSend)(some[i], cmd); continue; }
                        ours = class;
                    }
                    if (*((signed char *) (void *) some[i] + sNeedsLayout) != 0 || *(id *) ((char *) (void *) some[i] + sSublayers) != nil) LBLayOut(some[i], cmd);
                }
            }
        } @finally { ((void (*)(id, SEL)) objc_msgSend)(children, SELN("release")); }
        return;
    }
    // The layers below push themselves, so self is on top only during its own -layoutSublayers.
    LBLayoutFrame frame = { self, sCurrent, NO };
    CGRect before = LBBoundsOf(self);
    BOOL marked = *((signed char *) (void *) self + sNeedsLayout) != 0;
    sCurrent = &frame;
    @try { sLayoutIfNeeded(self, cmd); }
    @finally { sCurrent = frame.outer; }
    if (!frame.dropped) { // laid out and at rest: the next change may ask for its second pass again
        if (marked && *((signed char *) (void *) self + sNeedsLayout) == 0 && objc_getAssociatedObject(self, &sAgainKey) != nil) objc_setAssociatedObject(self, &sAgainKey, nil, OBJC_ASSOCIATION_ASSIGN);
        return;
    }
    BOOL again = objc_getAssociatedObject(self, &sAgainKey) == nil && !CGRectEqualToRect(before, LBBoundsOf(self));
    objc_setAssociatedObject(self, &sAgainKey, again ? (id) objc_getClass("NSObject") : nil, OBJC_ASSOCIATION_ASSIGN);
    if (again) *((signed char *) (void *) self + sNeedsLayout) = 1; // the frame for it is asked for already
}
// R557: what -setBounds: does with the mark, for who sets the bounds without it (fast_render.m).
__attribute__((visibility("hidden"))) void LBBoundsMarkLayout(id self) {
    signed char *mark = (signed char *) (void *) self + sNeedsLayout;
    if (sSetBounds == NULL) { ((void (*)(id, SEL)) objc_msgSend)(self, SELN("setNeedsLayout")); return; }
    if (sCurrent != NULL && sCurrent->layer == self && !*mark) sCurrent->dropped = YES;
    else *mark = 1;
}
static void LBSetBounds(id self, SEL cmd, CGRect bounds) {
    signed char *mark = (signed char *) (void *) self + sNeedsLayout;
    BOOL own = sCurrent != NULL && sCurrent->layer == self && !*mark;
    sSetBounds(self, cmd, bounds);
    if (own && *mark) { *mark = 0; sCurrent->dropped = YES; }
}

__attribute__((constructor)) static void LBInstallLayerLayout(void) {
    if (getenv("LB_NO_LAYER_LAYOUT") != NULL) return;
    Class layer = objc_getClass("CALayer");
    Ivar ivar = layer ? class_getInstanceVariable(layer, "_needsLayout") : NULL;
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    Method layout = layer ? class_getInstanceMethod(layer, SELN("layoutIfNeeded")) : NULL;
    Method bounds = layer ? class_getInstanceMethod(layer, SELN("setBounds:")) : NULL;
    if (type == NULL || (type[0] != 'c' && type[0] != 'B') || type[1] != 0 || layout == NULL || bounds == NULL) {
        fprintf(stderr, "LB_LAYER_LAYOUT unsupported QuartzCore, not installed\n");
        return;
    }
    Ivar boundsIvar = class_getInstanceVariable(layer, "_bounds");
    const char *boundsType = boundsIvar ? ivar_getTypeEncoding(boundsIvar) : NULL;
    if (boundsType == NULL || strncmp(boundsType, "{CGRect=", 8) != 0) {
        fprintf(stderr, "LB_LAYER_LAYOUT unsupported QuartzCore bounds, not installed\n");
        return;
    }
    Ivar sublayers = class_getInstanceVariable(layer, "_sublayers");
    if (sublayers == NULL) { fprintf(stderr, "LB_LAYER_LAYOUT unsupported QuartzCore sublayers, not installed\n"); return; }
    sSublayers = ivar_getOffset(sublayers);
    sBounds = ivar_getOffset(boundsIvar);
    sNeedsLayout = ivar_getOffset(ivar);
    sLayoutIfNeeded = (void (*)(id, SEL)) method_setImplementation(layout, (IMP) LBLayOut);
    sSetBounds = (void (*)(id, SEL, CGRect)) method_setImplementation(bounds, (IMP) LBSetBounds);
}
