// LogicBridge: the shadow of a CALayer (part of fast_render.m). QuartzCore here had shadowOpacity and the rest as values and drew nothing.
//
// The shape is the layer's shadowPath, else what the layer covers: its rounded rectangle if the background is opaque, else the alpha of
// the layer with all in it (layer_mask.m draws that). It is softened once (shadowRadius is the deviation of the bell, as in Core
// Animation), kept as a picture of whites and tinted by the GPU. A rectangle is kept small: its corners, and one row and one column
// for all between them. Nothing for a layer that cuts off at its bounds, as the shadow lies outside of them.
// LB_NO_LAYER_SHADOWS=1: as before.
#ifndef LB_SHADOWS_LISTED // (first what the measuring needs, further down in fast_render.m the rest)
#include "blur.inc"
extern uint64_t LBTreeState(id layer); // layer_mask.m: 0: cannot be drawn on its own
extern CGRect LBTreeExtent(id layer);
extern CGContextRef LBTreePicture(id layer, double unit, CGRect local, long wide, long high, long margin); // the layer with all in it, drawn upright
@interface LBShadePicture : NSObject { @public CGImageRef image; uint64_t key; long wide, high, margin, left, top, cutWide, cutHigh; double unit; CGRect shape; } @end
@implementation LBShadePicture
- (void) dealloc { if (image != NULL) CGImageRelease(image); [super dealloc]; }
@end
typedef struct { double opacity, radius; CGSize offset; CGColorRef color; CGPathRef path; int kind; uint64_t state; CGRect shape; } LBShade; // kind 1: a path, 2: a rounded rectangle, 3: what is drawn
static char sShadeKey;
// Whether the layer has one, and what it is made of (shape: in the layer's coordinates without the origin of its bounds).
static BOOL shadeOf(CALayer *layer, const LBPlace *p, CFTimeInterval time, BOOL masks, LBShade *s) {
    static int off = -1;
    if (off < 0) off = getenv("LB_NO_LAYER_SHADOWS") != NULL;
    if (off || masks) return NO;
    double opacity = ((float (*)(id, SEL)) objc_msgSend)(layer, @selector(shadowOpacity));
    if (!p->still) LBAnimatedNumbers(layer, "shadowOpacity", LBNumber, time, &opacity);
    if (!(opacity > 0)) return NO;
    CGColorRef color = [layer shadowColor];
    if (!p->still) color = LBAnimatedColor(layer, "shadowColor", time, color);
    if (color == NULL || !(CGColorGetAlpha(color) > 0) || *(id *) ((char *) (void *) layer + sMask) != nil) return NO;
    s->opacity = MIN(1, opacity); s->color = color; s->radius = MAX(0, [layer shadowRadius]); s->offset = [layer shadowOffset]; s->path = [layer shadowPath]; s->state = 0;
    if (!p->still) { LBAnimatedNumbers(layer, "shadowRadius", LBNumber, time, &s->radius); LBAnimatedNumbers(layer, "shadowOffset", LBPair, time, &s->offset.width); }
    CGColorRef background = I_backgroundColor(layer);
    CGSize size = p->bounds.size;
    if (s->path != NULL) {
        s->kind = 1;
        CGRect box = CGPathGetBoundingBox(s->path);
        if (CGRectIsNull(box) || CGRectIsInfinite(box)) return NO;
        s->shape = CGRectOffset(box, -p->bounds.origin.x, -p->bounds.origin.y);
    } else if (background != NULL && CGColorGetPattern(background) == NULL && CGColorGetAlpha(background) >= 0.999) {
        s->kind = 2; s->shape = CGRectMake(0, 0, size.width, size.height);
    } else {
        s->kind = 3; s->state = LBTreeState(layer); s->shape = LBTreeExtent(layer);
        if (s->state == 0) return NO;
    }
    return s->shape.size.width > 0 && s->shape.size.height > 0 && s->shape.size.width < 16384 && s->shape.size.height < 16384;
}
static CGRect shadeReach(const LBShade *s, CGAffineTransform m) { // in pixels
    double soft = 3 * s->radius;
    return CGRectInset(CGRectApplyAffineTransform(CGRectOffset(CGRectInset(s->shape, -soft, -soft), s->offset.width, s->offset.height), m), -2, -2);
}
static NSUInteger shadeSignature(NSUInteger h, const LBShade *s) {
    h = mixFloat(mixFloat(mixFloat(mixFloat(h, s->opacity), s->radius), s->offset.width), s->offset.height);
    h = mix(mix(mix(h, colorSignature(s->color)), (NSUInteger) s->path), (NSUInteger) s->state);
    return mixFloat(mixFloat(mixFloat(mixFloat(h, s->shape.origin.x), s->shape.origin.y), s->shape.size.width), s->shape.size.height);
}
#define LB_SHADOWS_LISTED
#else
static void makeShade(LBShadePicture *to, CALayer *layer, const LBShade *s, double unit, double corner) {
    double fine = unit, area = s->shape.size.width * s->shape.size.height;
    while (s->radius * fine > 6) fine /= 2; // (soft enough to be enlarged)
    if (area * fine * fine > 3e6) fine = sqrt(3e6 / area);
    double deviation = s->radius * fine, w = s->shape.size.width * fine, h = s->shape.size.height * fine, r = MIN(corner * fine, MIN(w, h) / 2);
    long margin = reachOf(deviation) + 1, end = (long) ceil(r) + margin + 1;
    to->unit = fine; to->margin = margin; to->shape = s->shape; to->cutWide = to->cutHigh = 0; to->left = to->top = margin + end;
    if (s->kind == 2) { // what is alike between the corners: once
        if (w > 2 * end + 3) to->cutWide = (long) floor(w - (2 * end + 2));
        if (h > 2 * end + 3) to->cutHigh = (long) floor(h - (2 * end + 2));
    }
    w -= to->cutWide; h -= to->cutHigh;
    long W = to->wide = (long) ceil(w) + 2 * margin, H = to->high = (long) ceil(h) + 2 * margin;
    CGContextRef c = NULL;
    if (s->kind == 3) c = LBTreePicture(layer, fine, s->shape, W, H, margin);
    else {
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        c = CGBitmapContextCreate(NULL, W, H, 8, W * 4, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGColorSpaceRelease(rgb);
        if (c != NULL) {
            CGContextClearRect(c, CGRectMake(0, 0, W, H));
            const CGFloat high = H; // (the first row is the top: what is not a whole pixel lies at the lower end)
            CGContextSetRGBFillColor(c, 1, 1, 1, 1);
            if (s->kind == 2) {
                CGPathRef round = r > 0.01 ? CGPathCreateWithRoundedRect(CGRectMake(margin, high - margin - h, w, h), r, r, NULL) : CGPathCreateWithRect(CGRectMake(margin, high - margin - h, w, h), NULL);
                CGContextAddPath(c, round); CGPathRelease(round);
            } else {
                CGRect bounds = [layer bounds];
                CGContextTranslateCTM(c, margin, high - margin - h);
                CGContextScaleCTM(c, fine, fine);
                CGContextTranslateCTM(c, -s->shape.origin.x - bounds.origin.x, -s->shape.origin.y - bounds.origin.y);
                CGContextAddPath(c, s->path);
            }
            CGContextFillPath(c);
        }
    }
    unsigned char *px = c ? CGBitmapContextGetData(c) : NULL;
    if (px != NULL) {
        size_t row = CGBitmapContextGetBytesPerRow(c);
        float *a = calloc((size_t) W * H, sizeof *a), *b = malloc((size_t) W * H * sizeof *b);
        for (long y = 0; y < H; y++) for (long x = 0; x < W; x++) a[y * W + x] = px[y * row + x * 4 + 3];
        blur(a, b, W, H, deviation);
        for (long y = 0; y < H; y++) for (long x = 0; x < W; x++) memset(px + y * row + x * 4, (int) MIN(255, MAX(0, a[y * W + x] + .5f)), 4);
        free(a); free(b);
        to->image = CGBitmapContextCreateImage(c);
    }
    if (c != NULL) CGContextRelease(c);
}
static void listShade(LBPass *pass, CALayer *layer, const LBGpuQuad *base, const LBShade *s, CGAffineTransform m, double unit, double corner, CGFloat opacity, BOOL flipped) {
    LBShadePicture *p = objc_getAssociatedObject(layer, &sShadeKey);
    uint64_t key = mixFloat(mixFloat(mixFloat(mixFloat(mix(mix(mix(0x5ade, s->kind), (NSUInteger) s->path), (NSUInteger) s->state), unit), s->kind == 2 ? corner : 0), s->radius), flipped && s->kind == 3);
    key = mixFloat(mixFloat(mixFloat(mixFloat(key, s->shape.origin.x), s->shape.origin.y), s->shape.size.width), s->shape.size.height);
    if (p == nil || p->key != key) {
        p = [[LBShadePicture alloc] init];
        p->key = key;
        makeShade(p, layer, s, unit, corner);
        objc_setAssociatedObject(layer, &sShadeKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [p release];
        static int trace = -1;
        if (trace < 0) trace = getenv("LB_TRACE_SHADOWS") != NULL;
        if (trace) fprintf(stderr, "LB_LAYER_SHADOW %s of %s in %s: kind %d radius %g offset %g,%g opacity %.2f shape %gx%g picture %ldx%ld\n", object_getClassName(layer), [layer delegate] ? object_getClassName([layer delegate]) : "-",
                           [layer superlayer] && [[layer superlayer] delegate] ? object_getClassName([[layer superlayer] delegate]) : "-", s->kind, s->radius, s->offset.width, s->offset.height, s->opacity, s->shape.size.width, s->shape.size.height, p->wide, p->high);
    }
    LBGpuQuad q = *base;
    if (p->image == NULL || (q.tex = textureFor(pass, layer, (id) p->image, (id) p)) == 0) return;
    colorOut(s->color, opacity * s->opacity, q.color);
    const double one = 1 / p->unit, W = p->wide, H = p->high;
    const BOOL down = flipped && s->kind == 3; // (drawn as it is seen; a path is drawn for coordinates that run up)
    const double x0 = s->shape.origin.x + s->offset.width - p->margin * one, edge = down ? CGRectGetMinY(s->shape) + s->offset.height - p->margin * one : CGRectGetMaxY(s->shape) + s->offset.height + p->margin * one, way = down ? one : -one;
    // three columns and three rows at the most: {from, to} in the picture, and where they go
    double cut[2] = {p->cutWide, p->cutHigh}, at[2][4] = {{0, p->left, p->left + cut[0], W + cut[0]}, {0, p->top, p->top + cut[1], H + cut[1]}}, of[2][3][2];
    for (int i = 0; i < 2; i++) {
        double size = i ? H : W, mid = i ? p->top : p->left;
        if (cut[i] <= 0) { at[i][1] = at[i][2] = 0; at[i][0] = 0; mid = 0; }
        of[i][0][0] = 0; of[i][0][1] = mid; of[i][1][0] = of[i][1][1] = mid - 0.5; of[i][2][0] = mid; of[i][2][1] = size;
    }
    for (int j = 0; j < 3; j++) for (int i = 0; i < 3; i++) {
        double l = at[0][i], r = at[0][i + 1], t = at[1][j], b = at[1][j + 1];
        if (r <= l || b <= t) continue;
        LBGpuQuad each = q;
        CGPoint o = CGPointApplyAffineTransform(CGPointMake(x0 + l * one, edge + way * t), m);
        double wide = (r - l) * one, high = (b - t) * way;
        place(&each, o, CGPointMake(m.a * wide, m.b * wide), CGPointMake(m.c * high, m.d * high));
        each.uv[0] = of[0][i][0] / W; each.uv[2] = of[0][i][1] / W; each.uv[1] = of[1][j][0] / H; each.uv[3] = of[1][j][1] / H;
        addQuad(pass, &each, 0, 0, 0, 0, 0);
    }
}
#endif
