// LogicBridge R587: drawing calls of CoreGraphics that gave nothing.
//  - CGGradientCreateWithColors without a colour space (allowed, and the usual way from AppKit) or with colours of another kind than the space (a grey in
//    an RGB gradient) returned no gradient, so nothing was drawn. The colours are turned into the space, RGB when none is named.
//  - CGContextDrawTiledImage only said that it was a stub.
//  - NSFrameRect stroked a line of one point on the edge, half of it outside and both halves pale. It is a sharp frame inside the rectangle.
// LB_NO_MISSING_DRAWING=1: as before.
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#define CALL(name) static __typeof__(name) *s##name
CALL(CGColorSpaceCreateDeviceRGB); CALL(CGColorSpaceGetModel); CALL(CGColorSpaceRelease); CALL(CGColorGetNumberOfComponents); CALL(CGColorGetComponents); CALL(CGGradientCreateWithColorComponents);
CALL(CGContextGetClipBoundingBox); CALL(CGContextDrawImage);

static int asRGB(CGColorRef color, CGFloat out[4]) { // 0: not a plain colour
    size_t n = color ? sCGColorGetNumberOfComponents(color) : 0;
    const CGFloat *c = n ? sCGColorGetComponents(color) : NULL;
    if (c == NULL) return 0;
    if (n == 2) { out[0] = out[1] = out[2] = c[0]; out[3] = c[1]; }
    else if (n == 4) memcpy(out, c, 4 * sizeof *c);
    else if (n == 5) { for (int i = 0; i < 3; i++) out[i] = (1 - c[i]) * (1 - c[3]); out[3] = c[4]; }
    else return 0;
    return 1;
}
static CGGradientRef LBGradientWithColors(CGColorSpaceRef space, CFArrayRef colors, const CGFloat locations[]) {
    CFIndex count = colors ? CFArrayGetCount(colors) : 0;
    if (count <= 0) return NULL;
    CGColorSpaceModel model = space ? sCGColorSpaceGetModel(space) : kCGColorSpaceModelRGB;
    if (model != kCGColorSpaceModelRGB && model != kCGColorSpaceModelMonochrome) {
        size_t n = sCGColorGetNumberOfComponents((CGColorRef) CFArrayGetValueAtIndex(colors, 0)); // as they are, if they are all alike
        CGFloat *all = calloc((size_t) count * (n + 1), sizeof *all);
        for (CFIndex i = 0; i < count; i++) {
            CGColorRef color = (CGColorRef) CFArrayGetValueAtIndex(colors, i);
            if (sCGColorGetNumberOfComponents(color) != n) { free(all); return NULL; }
            memcpy(all + (size_t) i * n, sCGColorGetComponents(color), n * sizeof *all);
        }
        CGGradientRef made = sCGGradientCreateWithColorComponents(space, all, locations, (size_t) count);
        free(all);
        return made;
    }
    CGColorSpaceRef own = space ? NULL : sCGColorSpaceCreateDeviceRGB();
    CGFloat *all = calloc((size_t) count * 4, sizeof *all), one[4];
    CGGradientRef made = NULL;
    for (CFIndex i = 0; i < count; i++) {
        if (!asRGB((CGColorRef) CFArrayGetValueAtIndex(colors, i), one)) goto out;
        if (model == kCGColorSpaceModelRGB) memcpy(all + i * 4, one, sizeof one);
        else { all[i * 2] = one[0] == one[1] && one[1] == one[2] ? one[0] : 0.2126 * one[0] + 0.7152 * one[1] + 0.0722 * one[2]; all[i * 2 + 1] = one[3]; }
    }
    made = sCGGradientCreateWithColorComponents(space ? space : own, all, locations, (size_t) count);
out:
    if (own) sCGColorSpaceRelease(own);
    free(all);
    return made;
}
static void LBDrawTiled(CGContextRef c, CGRect rect, CGImageRef image) { // over all that the clip lets through, one tile in `rect`
    if (c == NULL || image == NULL) return;
    rect = CGRectStandardize(rect);
    CGRect clip = sCGContextGetClipBoundingBox(c);
    if (!(rect.size.width > 0) || !(rect.size.height > 0) || CGRectIsNull(clip) || CGRectIsInfinite(clip) || CGRectIsEmpty(clip)) return;
    double x0 = floor((CGRectGetMinX(clip) - rect.origin.x) / rect.size.width), x1 = ceil((CGRectGetMaxX(clip) - rect.origin.x) / rect.size.width);
    double y0 = floor((CGRectGetMinY(clip) - rect.origin.y) / rect.size.height), y1 = ceil((CGRectGetMaxY(clip) - rect.origin.y) / rect.size.height);
    if (!((x1 - x0) * (y1 - y0) < 4e6)) return;
    for (double y = y0; y < y1; y++) for (double x = x0; x < x1; x++) sCGContextDrawImage(c, CGRectMake(rect.origin.x + x * rect.size.width, rect.origin.y + y * rect.size.height, rect.size.width, rect.size.height), image);
}
static void (*sFrameWidth)(CGRect, CGFloat);
static void LBFrameRect(CGRect rect) { sFrameWidth(rect, 1); }

static int replace(void *image, const char *name, void *with) {
    unsigned char *at = dlsym(image, name);
    if (at == NULL) { fprintf(stderr, "LB_DRAWING %s not found\n", name); return 0; } // (the whole function is given up: what it starts with does not matter, it is longer than the jump)
    const uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) at & ~(page - 1), to = ((uintptr_t) at + 12 + page - 1) & ~(page - 1);
    if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE | PROT_EXEC) != 0) return 0;
    const uint64_t target = (uint64_t) (uintptr_t) with;
    at[0] = 0x48; at[1] = 0xb8; memcpy(at + 2, &target, 8); at[10] = 0xff; at[11] = 0xe0; // mov rax, target; jmp rax
    mprotect((void *) from, to - from, PROT_READ | PROT_EXEC);
    return 1;
}
__attribute__((constructor)) static void LBInstallMissingDrawing(void) {
    if (getenv("LB_NO_MISSING_DRAWING") != NULL) return;
    void *cg = RTLD_DEFAULT;
    #define GETS(name) if ((s##name = (__typeof__(s##name)) dlsym(cg, #name)) == NULL) { fprintf(stderr, "LB_DRAWING no %s\n", #name); return; }
    GETS(CGColorSpaceCreateDeviceRGB) GETS(CGColorSpaceGetModel) GETS(CGColorSpaceRelease) GETS(CGColorGetNumberOfComponents) GETS(CGColorGetComponents) GETS(CGGradientCreateWithColorComponents)
    GETS(CGContextGetClipBoundingBox) GETS(CGContextDrawImage)
    replace(cg, "CGGradientCreateWithColors", (void *) LBGradientWithColors);
    replace(cg, "CGContextDrawTiledImage", (void *) LBDrawTiled);
    if ((sFrameWidth = (__typeof__(sFrameWidth)) dlsym(cg, "NSFrameRectWithWidth")) != NULL) replace(cg, "NSFrameRect", (void *) LBFrameRect);
    else fprintf(stderr, "LB_DRAWING no NSFrameRectWithWidth yet\n");
}
