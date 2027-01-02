/*
 LogicBridge: the Win32 backend of darling-cocotron's AppKit (AppKit.framework/Resources/Backends/Win32.backend).
 Windows are CoreGraphics toplevels of its Win32 backend (CGSWin32.m); input reaches AppKit as CGEvents through
 the event stream and HIToolbox like on every other backend. This is the UI layer: NSWindow's platform window
 (a CGWindow drawing into an Onyx2D surface that is presented as the toplevel's pixels) and the NSDisplay.

 Modeled on the X11 backend of darling-cocotron (AppKit/X11.backend); GPL-3.0 like it.
*/
#include <pthread.h>
#include <unistd.h>
#import <AppKit/AppKit.h>
#import <AppKit/NSDisplay.h>
#import <AppKit/NSRaise.h>
#import <AppKit/NSMenuWindow.h>
#import <AppKit/NSPopUpWindow.h>
#import <AppKit/NSPanel.h>
#import "../private-include/AppKit/DarlingDisplay.h"
#import "../NSCGSDraggingManager.h"
#import "../NSWindow-Private.h"
#import <CoreGraphics/CGWindowPrivate.h>
#import <CoreGraphics/CGSWindow.h>
#import <CoreGraphics/CGSConnection.h>
#import <CoreGraphics/CoreGraphicsPrivate.h>
#import <CoreGraphics/CGSServerSPI.h>
#import <CoreGraphics/CGSubWindow.h>
#import <Onyx2D/O2Context_builtin_FT.h>
#import <Onyx2D/O2Surface.h>
#include <math.h>
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <objc/runtime.h>
#include <objc/message.h>
#import <QuartzCore/QuartzCore.h>

extern void lbws_beep(void) __attribute__((weak_import));
// Pointers (R537): a standard one by the name of NSCursor's method, or a picture (premultiplied BGRA, device pixels); 0 when there is none.
extern uint64_t lbws_cursor_named(const char *name) __attribute__((weak_import));
extern uint64_t lbws_cursor_image(const uint32_t *pixels, uint32_t width, uint32_t height, int32_t hotX, int32_t hotY) __attribute__((weak_import));
extern void lbws_cursor_set(uint64_t cursor) __attribute__((weak_import));
// Whether the user holds an edge of this window (R538).
extern uint32_t lbws_window_sizing(uint64_t window) __attribute__((weak_import));
extern void lbws_window_takes(uint64_t window, uint32_t flags) __attribute__((weak_import));
// Unlike showing a toplevel, reordering it never requests keyboard focus.
extern void lbws_window_order(uint64_t handle, int32_t place, uint32_t relativeTo,
                              int32_t level) __attribute__((weak_import));
// LogicBridge GPU compositor of the host (runtime/lb_gpu.hpp).
extern uint32_t lbws_gpu_available(void) __attribute__((weak_import));
extern void lbws_gpu_texture_update(uint64_t id, const void *bytes, uint32_t width, uint32_t height, uint32_t rowBytes,
                                    int32_t x, int32_t y, int32_t w, int32_t h) __attribute__((weak_import));
extern void lbws_gpu_texture_release(uint64_t id) __attribute__((weak_import));
extern void lbws_gpu_frame(uint64_t window, uint32_t width, uint32_t height, const void *quads, uint32_t count,
                           uint32_t quadSize) __attribute__((weak_import));
// Keep in sync with LBGpuQuad (QuartzCore CARenderer.m) and GpuQuad (runtime/lb_gpu.hpp).
typedef struct {
    uint64_t tex;
    float m[6], uv[4], color[4], clip[4], shape[4], rclip[4];
    float shapeRadius, border, rclipRadius;
    uint32_t flags;
} LBGpuQuad;

// Textures of one colour. Many of the large views in a window only hold others: their bitmaps are clear, or filled with one
// colour, but have millions of pixels each, and all of them went to the GPU again whenever a splitter moved or a container
// was marked. Such a picture is sent as a single pixel under the same id (the quads address textures in units of their
// size), and in full as soon as it has something in it.
typedef struct { uint64_t id; uint32_t pixel; } LBPlainTexture;
static LBPlainTexture *LBPlainTextures;
static size_t LBPlainCount, LBPlainCapacity;
static pthread_mutex_t LBPlainLock = PTHREAD_MUTEX_INITIALIZER;

static BOOL LBPlainPixels(const uint8_t *bytes, size_t width, size_t height, size_t rowBytes, uint32_t *pixel) {
    const uint32_t *first = (const uint32_t *) bytes;
    for (size_t i = 1; i < width; i++)
        if (first[i] != first[0])
            return NO;
    for (size_t y = 1; y < height; y++)
        if (memcmp(bytes + y * rowBytes, bytes, width * 4) != 0)
            return NO;
    *pixel = first[0];
    return YES;
}

static LBPlainTexture *LBFindPlain(uint64_t id) {
    for (size_t i = 0; i < LBPlainCount; i++)
        if (LBPlainTextures[i].id == id)
            return &LBPlainTextures[i];
    return NULL;
}

static void LBForgetPlain(uint64_t id) {
    LBPlainTexture *plain = LBFindPlain(id);
    if (plain != NULL)
        *plain = LBPlainTextures[--LBPlainCount];
}

static void LBUploadTexture(uint64_t id, const void *bytes, uint32_t width, uint32_t height, uint32_t rowBytes, int32_t x, int32_t y, int32_t w, int32_t h) {
    enum { kWorthwhile = 64 * 1024 };
    static int off = -1;
    if (off < 0)
        off = getenv("LB_NO_PLAIN_TEXTURES") != NULL;
    if (off || bytes == NULL || width == 0 || height == 0) {
        lbws_gpu_texture_update(id, bytes, width, height, rowBytes, x, y, w, h);
        return;
    }
    BOOL whole = w <= 0 || h <= 0;
    uint32_t pixel = 0;
    pthread_mutex_lock(&LBPlainLock);
    LBPlainTexture *plain = LBFindPlain(id);
    BOOL send = YES;
    if (plain != NULL && !whole) {
        // A part of a picture the GPU has as one pixel: nothing to do while it stays that way, else all of it.
        const uint8_t *part = (const uint8_t *) bytes + (size_t) y * rowBytes + (size_t) x * 4;
        if (LBPlainPixels(part, w, h, rowBytes, &pixel) && pixel == plain->pixel)
            send = NO;
        else {
            LBForgetPlain(id);
            x = y = w = h = 0;
        }
    } else if (whole && (size_t) width * height >= kWorthwhile && LBPlainPixels(bytes, width, height, rowBytes, &pixel)) {
        if (plain == NULL && LBPlainCount == LBPlainCapacity) {
            size_t capacity = LBPlainCapacity ? LBPlainCapacity * 2 : 64;
            LBPlainTexture *grown = realloc(LBPlainTextures, capacity * sizeof(*grown));
            if (grown != NULL) {
                LBPlainTextures = grown;
                LBPlainCapacity = capacity;
            }
        }
        if (plain == NULL && LBPlainCount < LBPlainCapacity) {
            plain = &LBPlainTextures[LBPlainCount++];
            plain->id = id;
        }
        if (plain != NULL) {
            plain->pixel = pixel;
            if (getenv("LB_TRACE_GPU_UPLOADS") != NULL)
                fprintf(stderr, "LB_GPU_UPLOAD plain %ux%u as one pixel %08x\n", width, height, pixel);
            bytes = &pixel;
            width = height = 1;
            rowBytes = 4;
            x = y = w = h = 0;
        }
    } else if (plain != NULL)
        LBForgetPlain(id);
    pthread_mutex_unlock(&LBPlainLock);
    if (send)
        lbws_gpu_texture_update(id, bytes, width, height, rowBytes, x, y, w, h);
}

static void LBReleaseTexture(uint64_t id) {
    pthread_mutex_lock(&LBPlainLock);
    LBForgetPlain(id);
    pthread_mutex_unlock(&LBPlainLock);
    lbws_gpu_texture_release(id);
}
typedef struct {
    void (*upload)(uint64_t, const void *, uint32_t, uint32_t, uint32_t, int32_t, int32_t, int32_t, int32_t);
    void (*release)(uint64_t);
} LBGpuHooks;

// Whether windows are composited by the host's GPU (once: the host's answer, and QuartzCore told where textures go).
static BOOL LBGpuCompositing(void) {
    static int on = -1;
    if (on < 0) {
        on = lbws_gpu_available != NULL && lbws_gpu_frame != NULL && lbws_gpu_texture_update != NULL &&
             getenv("LB_SOFTWARE_COMPOSITOR") == NULL && lbws_gpu_available() != 0;
        LBGpuHooks *hooks = on ? (LBGpuHooks *) dlsym(RTLD_DEFAULT, "LBGpuTextureHooks") : NULL;
        if (hooks != NULL) {
            hooks->upload = LBUploadTexture;
            hooks->release = LBReleaseTexture;
        } else {
            on = 0;
        }
        fprintf(stderr, "LB_GPU windows are composited %s\n", on ? "by the GPU (Direct3D 11)" : "in software");
    }
    return on;
}
extern double lbws_double_click_interval(void) __attribute__((weak_import));

@class Win32Window;

@interface Win32Display : DarlingDisplay {
    NSWindow *_lastFocused;
@private
    __typeof__(&_CGSConnectionForID) _connectionForID;
}
- (void) window: (Win32Window *) window focusChanged: (BOOL) gained;
@end

// The backing scale lives in the device transform (see X11DrawingContext): NSView replaces the CTM on lockFocus.
@interface Win32DrawingContext : O2Context_builtin_FT
- (id) initWithSurface: (O2Surface *) surface logicalSize: (NSSize) logicalSize;
@end

@interface O2Context_builtin (LBFastClear)
- (BOOL) _fastClearUserRect: (O2Rect) rect;
@end
extern void LBWindowBitmapLost(O2Context *context, CGRect reach) __attribute__((visibility("hidden"))); // NSView.m
extern void LBWindowGlyphsLost(O2Context *context, const O2Size *advances, size_t count) __attribute__((visibility("hidden")));
// The window's bitmap on the GPU without the part that is of one colour: up to four strips around it, and that colour.
typedef struct { long l, t, r, b; } LBStrip;
typedef struct { BOOL on; LBStrip plain; uint32_t pixel; } LBBackingParts;
static uint64_t LBPartId(const void *window, int part) { return 0xFE00000000000000ull | ((uint64_t) (part + 1) << 48) | ((uint64_t) (uintptr_t) window & 0xFFFFFFFFFFFFull); }
static char LBBackingPartsKey;
static LBBackingParts *LBBackingPartsOf(id window) { return [(NSMutableData *) objc_getAssociatedObject(window, &LBBackingPartsKey) mutableBytes]; }
static LBStrip LBStripAround(const LBStrip *p, long width, long height, int part) {
    return part == 0 ? (LBStrip) {0, 0, width, p->t} : part == 1 ? (LBStrip) {0, p->b, width, height} : part == 2 ? (LBStrip) {0, p->t, p->l, p->b} : (LBStrip) {p->r, p->t, width, p->b};
}
@implementation Win32DrawingContext
- (id) initWithSurface: (O2Surface *) surface logicalSize: (NSSize) logicalSize {
    if ((self = [super initWithSurface: surface flipped: NO]) != nil) {
        CGFloat sx = O2SurfaceGetWidth(surface) / logicalSize.width;
        CGFloat sy = O2SurfaceGetHeight(surface) / logicalSize.height;
        _userToDeviceTransform = O2AffineTransformMake(sx, 0, 0, -sy, 0, O2SurfaceGetHeight(surface));
        O2ContextSetCTM(self, O2AffineTransformIdentity);
    }
    return self;
}
// LogicBridge: which part of the window's bitmap is of one colour (companion/fast_fill.m; paths say it themselves). All else that draws
// makes it forget: everything the clip lets through, or what a picture or text can reach.
- (void) _lbTellsWhatIsLost {}
- (void) showGlyphs: (const O2Glyph *) glyphs advances: (const O2Size *) advances count: (size_t) count {
    LBWindowGlyphsLost(self, advances, count);
    [super showGlyphs: glyphs advances: advances count: count];
}
- (void) copyBitsInRect: (O2Rect) rect toPoint: (O2Point) point gState: (NSInteger) number { LBWindowBitmapLost(self, CGRectNull); [super copyBitsInRect: rect toPoint: point gState: number]; }
- (void) drawShading: (O2Shading *) shading { LBWindowBitmapLost(self, CGRectNull); [super drawShading: shading]; }
- (void) drawImage: (O2Image *) image inRect: (O2Rect) rect {
    LBWindowBitmapLost(self, CGRectApplyAffineTransform(CGRectStandardize(CGRectMake(rect.origin.x, rect.origin.y, rect.size.width, rect.size.height)), CGContextGetUserSpaceToDeviceSpaceTransform((CGContextRef) self)));
    [super drawImage: image inRect: rect];
}
- (void) drawLayer: (O2LayerRef) layer inRect: (O2Rect) rect { LBWindowBitmapLost(self, CGRectNull); [super drawLayer: layer inRect: rect]; }
- (void) beginTransparencyLayerWithInfo: (NSDictionary *) info { LBWindowBitmapLost(self, CGRectNull); [super beginTransparencyLayerWithInfo: info]; }
- (void) endTransparencyLayer { LBWindowBitmapLost(self, CGRectNull); [super endTransparencyLayer]; }
- (BOOL) _fastClearUserRect: (O2Rect) rect { LBWindowBitmapLost(self, CGRectNull); return [super _fastClearUserRect: rect]; }
@end

// LogicBridge: damage as a few rectangles (as in QuartzCore's CARenderer.m): changes far apart stay apart.
#define LB_DAMAGE_MAX 8
typedef struct {
    CGRect rects[LB_DAMAGE_MAX];
    int count;
} LBDamage;

static CGFloat lbArea(CGRect r) {
    return CGRectIsNull(r) ? 0 : r.size.width * r.size.height;
}

static void lbDamageAdd(LBDamage *d, CGRect r) {
    if (CGRectIsNull(r) || CGRectIsEmpty(r))
        return;
    for (;;) {
        int merged = -1;
        for (int i = 0; i < d->count; i++)
            if (CGRectIntersectsRect(CGRectInset(d->rects[i], -16, -16), r)) {
                merged = i;
                break;
            }
        if (merged < 0)
            break;
        r = CGRectUnion(r, d->rects[merged]);
        d->rects[merged] = d->rects[--d->count];
    }
    if (d->count == LB_DAMAGE_MAX) {
        int best = 0;
        CGFloat bestGrowth = INFINITY;
        for (int i = 0; i < d->count; i++) {
            CGFloat growth = lbArea(CGRectUnion(d->rects[i], r)) - lbArea(d->rects[i]);
            if (growth < bestGrowth) {
                bestGrowth = growth;
                best = i;
            }
        }
        r = CGRectUnion(r, d->rects[best]);
        d->rects[best] = d->rects[--d->count];
        lbDamageAdd(d, r);
        return;
    }
    d->rects[d->count++] = r;
}

// LogicBridge diagnostic: the platform-side chokepoint of a window order-in/order-out. The host's LB_WINDOW_PATH
// records the resulting show/hide; this records the AppKit window number, class, ordering direction and the immediate
// NSWindow-level caller at the same boundary. LB_MANUAL_TRACE gates it so the reopen/close lifecycle can be correlated
// with the host events. Frame 0 (__builtin_return_address(0)) is reliable; deeper frames are not walked here because
// the -O2 build omits frame pointers and __builtin_return_address(N>0) faults.
static void LBTraceOrder(const char *op, id delegate, intptr_t detail, void *caller)
{
    if (getenv("LB_MANUAL_TRACE") == NULL)
        return;
    long w = delegate ? (long) [delegate windowNumber] : -1;
    const char *cls = delegate ? object_getClassName(delegate) : "-";
    fprintf(stderr, "LB_ORDER %s w=%ld class=%s detail=%ld\n", op, w, cls, (long) detail);
    if (caller != NULL) {
        Dl_info info = {0};
        if (dladdr(caller, &info) != 0 && info.dli_fname != NULL) {
            const char *slash = strrchr(info.dli_fname, '/');
            const char *back = strrchr(info.dli_fname, '\\');
            const char *image = back ? back + 1 : slash ? slash + 1 : info.dli_fname;
            fprintf(stderr, "LB_ORDER   #0 %s+0x%lx %s\n", image,
                    (unsigned long) ((char *) caller - (char *) info.dli_fbase),
                    info.dli_sname ? info.dli_sname : "");
        }
    }
}
#define LB_ORDER_TRACE(op, delegate, detail) LBTraceOrder(op, delegate, detail, __builtin_return_address(0))

@interface Win32Window : CGWindow {
    NSWindow *_delegate;
    CGSWindow *_cgsWindow;
    O2Context *_context;
    NSRect _frame;
    NSUInteger _styleMask;
    int _level;
    BOOL _mapped;
    BOOL _unmanaged;
    BOOL _ownChrome;     // titled, with a frame view of its own that draws the title bar (see lb_updateHostChrome)
    BOOL _receivingFocus;
    BOOL _keyRequested;
    int _flushDisabled;
    NSMutableDictionary *_deviceDictionary;
    NSPoint _lastMotionPos;
    // Software-composited layer trees shown above the window's own drawing, back to front (not retained: a
    // subwindow removes itself when it goes).
    CFMutableArrayRef _softSubWindows;
    void *_compositeBytes;
    size_t _compositeSize;
    // LogicBridge: what changed since the last present, in backing pixels (y down); everything when _damageAll.
    LBDamage _damage;
    BOOL _damageAll;
    // GPU compositing: a frame is due (a layer tree changed); the backing store's texture and its size.
    BOOL _gpuFrameNeeded;
    BOOL _gpuFlushScheduled;
    O2Surface *_gpuBacking;
    size_t _gpuBackingWidth, _gpuBackingHeight;
    NSMutableData *_gpuQuads;
}
- (void) lb_gpuFrameNeeded;
- (void) lb_subWindowLayoutChanged;
- (void) lb_damagePixels: (CGRect) rect;
- (void) lb_damageAll;
- (instancetype) initWithDelegate: (NSWindow *) delegate;
- (void) lb_removeSoftSubWindow: (id) subwindow;
- (void) flushBuffer;
- (BOOL) isMapped;
- (uint64_t) lb_hostHandle;
- (void) setReceivingFocus: (BOOL) flag;
@end

static void Win32WindowToplevelEvent(CGSWindow *window, const CGSToplevelEvent *event, void *info);

// LogicBridge: the "native child window" of a layer tree. There is no OpenGL child window on this backend; the layer
// context composites its tree with CoreGraphics (CALayerContext software mode) and hands the picture over here, and
// the parent window blends it over its own backing store when it presents.
// LogicBridge: the window system reports a toplevel's frame asynchronously, and a report queued before the program
// last set the frame describes the window as it was. Applied, it reset the NSWindow to its old frame: Logic creates a
// plug-in window at 400x300, sets it to the size of the plug-in editor, and the late 400x300 report made it lay the
// editor out again at 50 % (and back, the window size alternating). Frames a program-set frame replaced in the last
// five seconds (a busy main thread delays the reports that long) are remembered; a report of the size of one of them
// is stale and leaves the frame as set.
static char LBSupersededFramesKey;
typedef struct {
    CGRect frame;
    CFAbsoluteTime time;
} LBSupersededFrame;

static BOOL LBSameFrame(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) < 0.5 && fabs(a.origin.y - b.origin.y) < 0.5 &&
           fabs(a.size.width - b.size.width) < 0.5 && fabs(a.size.height - b.size.height) < 0.5;
}

static CFMutableArrayRef LBSupersededFrames(id window, BOOL create) {
    CFMutableArrayRef list = (CFMutableArrayRef) objc_getAssociatedObject(window, &LBSupersededFramesKey);
    if (list == NULL && create) {
        list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        objc_setAssociatedObject(window, &LBSupersededFramesKey, (id) list, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CFRelease(list);
    }
    if (list != NULL) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        for (CFIndex i = CFArrayGetCount(list) - 1; i >= 0; i--) {
            const LBSupersededFrame *entry = (const LBSupersededFrame *) CFDataGetBytePtr(CFArrayGetValueAtIndex(list, i));
            if (now - entry->time > 5.0)
                CFArrayRemoveValueAtIndex(list, i);
        }
    }
    return list;
}

// The frame of a window whose pixels are not whole points (a pixel is 0.8 points at 125 %) as programs can calculate with it: on macOS
// frames are of whole points, sums and differences of them exact, and programs compare them so - Logic's plug-in window takes a new size only
// if its top edge stays where it is, y + height == y + height, and kept the size of the plug-in before when the sums differed in their last
// bit. Multiples of 2^-32 points add up exactly, and are the same pixels.
static CGFloat LBExactLength(CGFloat x) { return fabs(x) < 1048576 ? round(x * 4294967296.0) / 4294967296.0 : x; }
static CGRect LBExactFrame(CGRect r) {
    if (CGRectIsNull(r)) return r;
    return CGRectMake(LBExactLength(r.origin.x), LBExactLength(r.origin.y), LBExactLength(r.size.width), LBExactLength(r.size.height));
}

static void LBRememberSupersededFrame(id window, CGRect before, CGRect after) {
    if (CGRectIsNull(before) || LBSameFrame(before, after))
        return;
    CFMutableArrayRef list = LBSupersededFrames(window, YES);
    LBSupersededFrame entry = {before, CFAbsoluteTimeGetCurrent()};
    CFDataRef data = CFDataCreate(NULL, (const UInt8 *) &entry, sizeof(entry));
    CFArrayAppendValue(list, data);
    CFRelease(data);
}

// A report of the size a replaced frame had (the window system may have moved the window, keeping it on screen) is
// stale while the window has another size. Each replaced frame excuses one report: one the window system keeps
// sending (a size it does not allow) is the window's size after all.
static BOOL LBIsSupersededFrame(id window, CGRect reported, CGRect current) {
    if (fabs(reported.size.width - current.size.width) < 0.5 && fabs(reported.size.height - current.size.height) < 0.5)
        return NO;
    CFMutableArrayRef list = LBSupersededFrames(window, NO);
    if (list == NULL)
        return NO;
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        const LBSupersededFrame *entry = (const LBSupersededFrame *) CFDataGetBytePtr(CFArrayGetValueAtIndex(list, i));
        if (fabs(entry->frame.size.width - reported.size.width) < 0.5 &&
            fabs(entry->frame.size.height - reported.size.height) < 0.5) {
            CFArrayRemoveValueAtIndex(list, i);
            return YES;
        }
    }
    return NO;
}

// LogicBridge: a frame view the program draws itself (Logic's MAHUDWindowFrame) also draws an outline with rounded corners
// along the window's edge. The Windows frame replaces that decoration as it does the title bar: with the title bar cut
// off, the outline ended open at the top. Such a frame view is drawn a little larger than the window, so that its
// outline and corners lie outside and its background reaches the Windows frame on every side. The content view and all
// other subviews are not affected.
static char LBHostFramedKey, LBFrameDrawKey;
enum { LBFrameOutset = 16 };

static void LBDrawFrameView(id view, SEL cmd, NSRect dirty, void (*draw)(id, SEL, NSRect));

static void LBDrawHostFramed(id view, SEL cmd, NSRect dirty) {
    // The class whose drawing runs now: its [super drawRect:] may come here again, for a class further up.
    static id drawing;
    static Class drawingClass;
    id outer = drawing;
    Class outerClass = drawingClass, cls = outer == view ? class_getSuperclass(outerClass) : object_getClass(view);
    void (*draw)(id, SEL, NSRect) = NULL;
    for (; cls != Nil; cls = class_getSuperclass(cls))
        if ((draw = (void (*)(id, SEL, NSRect)) objc_getAssociatedObject((id) cls, &LBFrameDrawKey)) != NULL)
            break;
    if (draw == NULL)
        return;
    if (outer == view) {
        drawingClass = cls;
        @try { draw(view, cmd, dirty); } @finally { drawingClass = outerClass; }
        return;
    }
    drawing = view;
    drawingClass = cls;
    @try { LBDrawFrameView(view, cmd, dirty, draw); } @finally { drawing = outer; drawingClass = outerClass; }
}

static void LBDrawFrameView(id view, SEL cmd, NSRect dirty, void (*draw)(id, SEL, NSRect)) {
    NSRect bounds = [(NSView *) view bounds];
    if (objc_getAssociatedObject(view, &LBHostFramedKey) == nil || bounds.size.width < 1 || bounds.size.height < 1) {
        draw(view, cmd, dirty);
        return;
    }
    CGContextRef context = (CGContextRef) [[objc_getClass("NSGraphicsContext") currentContext] graphicsPort];
    CGFloat sx = (bounds.size.width + 2 * LBFrameOutset) / bounds.size.width;
    CGFloat sy = (bounds.size.height + 2 * LBFrameOutset) / bounds.size.height;
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, NSMidX(bounds), NSMidY(bounds));
    CGContextScaleCTM(context, sx, sy);
    CGContextTranslateCTM(context, -NSMidX(bounds), -NSMidY(bounds));
    draw(view, cmd, bounds);
    CGContextRestoreGState(context);
}

static void LBMarkHostFramed(NSView *frameView) {
    if (objc_getAssociatedObject(frameView, &LBHostFramedKey) != nil)
        return;
    SEL selector = @selector(drawRect:);
    Class cls = object_getClass(frameView);
    Method method = class_getInstanceMethod(cls, selector);
    // the class that implements it
    while (class_getSuperclass(cls) != Nil && class_getInstanceMethod(class_getSuperclass(cls), selector) == method)
        cls = class_getSuperclass(cls);
    if (method == NULL || strncmp(class_getName(cls), "NS", 2) == 0)
        return;
    if (objc_getAssociatedObject((id) cls, &LBFrameDrawKey) == nil)
        objc_setAssociatedObject((id) cls, &LBFrameDrawKey, (id) method_setImplementation(method, (IMP) LBDrawHostFramed),
                                 OBJC_ASSOCIATION_ASSIGN);
    objc_setAssociatedObject(frameView, &LBHostFramedKey, @"1", OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [frameView setNeedsDisplay: YES];
}

// The buttons of the title bar the Windows frame replaces (its own do their work): buttons beside the content view that
// begin above its top edge or at it. One reaching a pixel below the cut showed there (the close button's red edge).
static void LBHideTitleBarButtons(NSView *parent, NSView *contentView, CGFloat contentTop, int depth) {
    for (NSView *view in [parent subviews]) {
        if (view == contentView || [contentView isDescendantOf: view]) {
            if (view != contentView && depth < 4)
                LBHideTitleBarButtons(view, contentView, contentTop, depth + 1);
            continue;
        }
        NSRect inWindow = [view convertRect: [view bounds] toView: nil];
        BOOL titleBar = NSMidY(inWindow) > contentTop;
        if (getenv("LB_TRACE_WINDOWS") != NULL)
            fprintf(stderr, "LB_WINDOWS frame subview %s %.1f,%.1f %.1fx%.1f content top %.1f titleBar=%d\n", object_getClassName(view),
                    inWindow.origin.x, inWindow.origin.y, inWindow.size.width, inWindow.size.height, contentTop, titleBar);
        if (titleBar && [view isKindOfClass: objc_getClass("NSButton")])
            [view setHidden: YES];
        else if (titleBar && depth < 4)
            LBHideTitleBarButtons(view, contentView, contentTop, depth + 1);
    }
}

@interface LBSoftSubWindow : CGSubWindow {
@public
    Win32Window *_parent; // not retained; cleared when the window goes first
    CGRect _frame;        // window coordinates, y up
    CGRect _clip;
    BOOL _shown;
    CGImageRef _image;
    NSData *_gpuQuads;     // the layer tree as GPU quads (pixels of the sub-window, y up)
    CGSize _gpuSize;
}
@end

@implementation LBSoftSubWindow
- (void *) nativeWindow { return NULL; }
- (BOOL) requiresMainThreadPresentation { return YES; }
- (CGFloat) backingScaleFactor { return _parent != nil ? [(id) _parent backingScaleFactor] : 1.0; }
- (void) show {
    if (!_shown) {
        _shown = YES;
        [_parent lb_subWindowLayoutChanged];
    }
}
- (void) hide {
    if (_shown) {
        _shown = NO;
        [_parent lb_subWindowLayoutChanged];
        [_parent flushBuffer];
    }
}
- (void) setFrame: (CGRect) frame {
    if (!CGRectEqualToRect(frame, _frame)) {
        _frame = frame;
        [_parent lb_subWindowLayoutChanged];
    }
}
- (void) setClipRect: (CGRect) clip {
    if (!CGRectEqualToRect(clip, _clip)) {
        _clip = clip;
        [_parent lb_subWindowLayoutChanged];
    }
}
- (void) setOpaque: (BOOL) opaque {}
- (void) setSoftwareContents: (id) image {
    CGImageRef retained = CGImageRetain((CGImageRef) image);
    CGImageRelease(_image);
    _image = retained;
    if (LBGpuCompositing())
        [_parent lb_subWindowLayoutChanged]; // (drawn from its own textures: the backing store has not changed)
    else
        [_parent lb_damageAll];
}
// Only these parts (pixels of the image, y up) changed since the image was last given.
- (void) setSoftwareContents: (id) image damageRects: (const CGRect *) rects count: (int) count {
    if ((CGImageRef) image != _image || _parent == nil) {
        [self setSoftwareContents: image];
        return;
    }
    CGFloat scale = [_parent backingScaleFactor];
    for (int i = 0; i < count; i++)
        [_parent lb_damagePixels: CGRectOffset(rects[i], round(_frame.origin.x * scale), round(_frame.origin.y * scale))];
}
- (void) flush { [_parent flushBuffer]; }
- (BOOL) lbGpuEnabled { return LBGpuCompositing(); }
- (void) setGpuQuads: (NSData *) quads pixelSize: (CGSize) size {
    [_gpuQuads release];
    _gpuQuads = [quads copy];
    _gpuSize = size;
    [_parent lb_gpuFrameNeeded];
}
- (void) dealloc {
    [_parent lb_removeSoftSubWindow: self];
    [_gpuQuads release];
    CGImageRelease(_image);
    [super dealloc];
}
@end

static void LBNativeMenuSyncSoon(void);
static Win32Window *LBSizingWindow; // the window whose edge the user drags (compared; cleared when it goes)
static void LBSizingEnd(BOOL tell);

@implementation Win32Window

- (instancetype) initWithDelegate: (NSWindow *) delegate {
    if ((self = [super init]) == nil)
        return nil;
    _delegate = delegate;
    _damageAll = YES;
    _level = [delegate level];
    _styleMask = [delegate styleMask];
    _deviceDictionary = [NSMutableDictionary new];
    _frame = [delegate frame];
    _frame.size = NSMakeSize(fmax(_frame.size.width, 1.0), fmax(_frame.size.height, 1.0));

    BOOL isPanel = [delegate isKindOfClass: [NSPanel class]];
    BOOL isSheet = isPanel && (_styleMask & NSDocModalWindowMask);
    BOOL isMenu = [delegate isKindOfClass: [NSMenuWindow class]] || [delegate isKindOfClass: [NSPopUpWindow class]];
    // A window without a title bar (no NSWindowStyleMaskTitled) has no Win32 frame either, whatever else its style
    // asks for (Logic's plug-in windows are closable and resizable and draw their own title bar).
    BOOL borderless = !(_styleMask & NSWindowStyleMaskTitled);
    BOOL keyWindow = [delegate canBecomeKeyWindow];
    _unmanaged = isSheet || (borderless && (isMenu || (!isPanel && !keyWindow)));
    // A borderless window that can become key (custom chrome, like Logic's main window) still has no Win32 frame:
    // the host decorates only titled windows.
    // A window whose frame view is not AppKit's own draws its title bar and buttons itself (Logic's plug-in windows:
    // MAHUDWindowFrame): Windows gives it no title bar of its own either, as macOS shows only the app's chrome.
    NSView *frameView = [delegate respondsToSelector: @selector(_backgroundView)] ? [delegate _backgroundView] : nil;
    Class frameClass = frameView != nil ? [frameView class]
                     : [[delegate class] respondsToSelector: @selector(frameViewClassForStyleMask:)]
                       ? [[delegate class] frameViewClassForStyleMask: _styleMask] : Nil;
    // A window that draws its own frame (a frame view that is not AppKit's: Logic's plug-in and HUD windows,
    // MAHUDWindowFrame, titled or not) and can become key is a window of its own for the user: it gets the Windows
    // frame, and the title bar its frame view draws above its content view is cut off (lb_updateHostChrome).
    BOOL ownChrome = frameClass != Nil && ![NSStringFromClass(frameClass) hasPrefix: @"NS"] && !isMenu && !isSheet &&
                     keyWindow;
    static int traceCreators = 0;
    if (getenv("LB_TRACE_WINDOWS") != NULL && (_styleMask & 0x8000000) && traceCreators++ < 3) {
        NSArray *stack = [NSThread callStackReturnAddresses];
        for (NSUInteger i = 0; i < [stack count] && i < 14; i++) {
            void *pc = (void *) [[stack objectAtIndex: i] unsignedLongValue];
            Dl_info info = {0};
            dladdr(pc, &info);
            const char *image = info.dli_fname ? (strrchr(info.dli_fname, '\\') ? strrchr(info.dli_fname, '\\') + 1
                                                 : strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname) : "?";
            fprintf(stderr, "LB_WINDOWS   creator %s+0x%lx %s\n", image, (unsigned long) ((char *) pc - (char *) info.dli_fbase),
                    info.dli_sname ? info.dli_sname : "");
        }
    }
    if (getenv("LB_TRACE_WINDOWS") != NULL && !(_styleMask & 0x8000000))
        fprintf(stderr, "LB_WINDOWS new %s \"%s\" style=0x%lx frame view %s%s\n", object_getClassName(delegate),
                [[delegate title] UTF8String] ?: "", (unsigned long) _styleMask, frameClass != Nil ? class_getName(frameClass) : "-",
                ownChrome ? " (own chrome)" : "");
    // A titled window with a frame view of its own (Logic's plug-in and HUD windows: MAHUDWindowFrame) gets the Windows
    // frame like any titled window; the title bar its frame view draws is cut off when it is shown
    // (lb_updateHostChrome), so that there is one title bar, Windows', with Windows' buttons.
    _ownChrome = ownChrome;
    CGSToplevelAttributes attributes = {
        .frame = NSRectToCGRect(_frame),
        // A borderless window that can become key (Logic's plug-in editors, e.g. LgHUDPluginWindow) is an interactive
        // toplevel of its own and must show activated, not as SW_SHOWNOACTIVATE. Whether it draws its own title bar
        // (ownChrome) decides only the decoration, never the focus policy.
        .unmanaged = _unmanaged || (borderless && !keyWindow),
    };
    if (ownChrome) _unmanaged = NO;
    if (getenv("LB_MANUAL_TRACE") != NULL)
        fprintf(stderr, "LB_WINCLASS %s style=0x%lx panel=%d sheet=%d menu=%d borderless=%d key=%d frame=%s ownChrome=%d attrsUnmanaged=%d\n",
                object_getClassName(delegate), (unsigned long) _styleMask, (int) isPanel, (int) isSheet, (int) isMenu,
                (int) borderless, (int) [delegate canBecomeKeyWindow],
                frameClass != Nil ? class_getName(frameClass) : "-", (int) ownChrome, (int) attributes.unmanaged);
    _cgsWindow = [_CGSNewToplevelWindow(&attributes) retain];
    if (_cgsWindow == nil) {
        [self release];
        return nil;
    }
    // From the start, not only when it is shown: Windows gives a window with a title bar a least width, which a small one made
    // meanwhile keeps (the field for the value of a send in Logic's mixer).
    if (borderless && !ownChrome && [_cgsWindow respondsToSelector: @selector(lbSetDecorated:)])
        [(id) _cgsWindow lbSetDecorated: NO];
    [_cgsWindow setToplevelEventProc: Win32WindowToplevelEvent info: self];
    [_cgsWindow setProperty: kCGSWindowTitle value: (CFTypeRef) [delegate title]];
    return self;
}

- (void) dealloc {
    [self invalidate];
    [_deviceDictionary release];
    [super dealloc];
}

- (void) lb_removeSoftSubWindow: (id) subwindow {
    if (_softSubWindows == NULL)
        return;
    CFIndex index = CFArrayGetFirstIndexOfValue(_softSubWindows, CFRangeMake(0, CFArrayGetCount(_softSubWindows)), subwindow);
    if (index != kCFNotFound)
        CFArrayRemoveValueAtIndex(_softSubWindows, index);
    [self lb_subWindowLayoutChanged];
}

- (void) invalidate {
    if (LBSizingWindow == self)
        LBSizingEnd(NO);
    if (_softSubWindows != NULL) {
        for (CFIndex i = 0, n = CFArrayGetCount(_softSubWindows); i < n; i++)
            ((LBSoftSubWindow *) CFArrayGetValueAtIndex(_softSubWindows, i))->_parent = nil;
        CFRelease(_softSubWindows);
        _softSubWindows = NULL;
    }
    if (_gpuBacking != nil && lbws_gpu_texture_release != NULL)
        lbws_gpu_texture_release(0xFF00000000000000ull | (uint64_t) (uintptr_t) self);
    [self lb_dropBackingParts];
    _gpuBacking = nil;
    [_gpuQuads release];
    _gpuQuads = nil;
    free(_compositeBytes);
    _compositeBytes = NULL;
    _compositeSize = 0;
    [_context release];
    _context = nil;
    [_cgsWindow setToplevelEventProc: NULL info: NULL];
    [_delegate platformWindowDidInvalidateCGContext: self];
    _delegate = nil;
    if (_cgsWindow != nil) {
        CGSReleaseWindow(CGSMainConnectionID(), [_cgsWindow windowId]);
        [_cgsWindow release];
        _cgsWindow = nil;
    }
}

- (void) setDelegate: delegate { _delegate = delegate; }
- delegate { return _delegate; }
// A press on a window that cannot become the key one (a menu, a tool tip) leaves the focus where it is. Windows gave it to the menu, the
// window with the pop-up button lost it, and the menu took that for the end: what had been pressed was not chosen.
- (void) lb_tellWhatItTakes {
    if (lbws_window_takes != NULL && _delegate != nil)
        lbws_window_takes([self lb_hostHandle], (_styleMask == NSBorderlessWindowMask && ![_delegate canBecomeKeyWindow] ? 1 : 0) | ([_delegate ignoresMouseEvents] ? 2 : 0));
}
- (void) syncDelegateProperties {
    if (_mapped)
        [self lb_tellWhatItTakes];
}
- (NSUInteger) styleMask { return _styleMask; }
- (void) setStyleMask: (NSUInteger) mask {
    _styleMask = mask;
    if (_mapped)
        [self lb_tellWhatItTakes];
}
- (void) setLevel: (int) value {
    _level = value;
    [_cgsWindow setToplevelLevel: value];
    if (_mapped && lbws_window_order)
        lbws_window_order([self lb_hostHandle], 0, 0, _level);
}
- (void) setOpaque: (BOOL) value {}
- (void) setAlphaValue: (CGFloat) value { [_cgsWindow setToplevelAlpha: value]; }
- (void) setHasShadow: (BOOL) value {}
- (void) setTitlebarKind: (int) kind {}
- (BOOL) moveByWindowSystem { return NO; }
- (BOOL) isMapped { return _mapped; }
- (uint64_t) lb_hostHandle { return (uint64_t) (uintptr_t) [_cgsWindow nativeWindow]; }
- (void) setReceivingFocus: (BOOL) flag { _receivingFocus = flag; }

- (NSInteger) _assignedWindowNumber {
    return _cgsWindow != nil ? (NSInteger) [_cgsWindow windowId] : 0;
}

- (unsigned long) platformWindowID {
    return (unsigned long) (uintptr_t) [_cgsWindow nativeWindow];
}

- (CGFloat) backingScaleFactor {
    return _cgsWindow != nil ? [_cgsWindow toplevelBackingScaleFactor] : 1;
}

- (NSSize) deviceSize: (NSSize) size {
    return NSSizeFromCGSize([_cgsWindow toplevelDeviceSizeForSize: NSSizeToCGSize(size)]);
}

// R556: while one drags an edge, a window's bitmap stays where it is in memory, its upper left corner fixed; only what is new at the right and
// at the bottom is drawn (see applyFrame in NSView.m). A new one for every step were 31 MB of fresh pages, filled with the colour of the
// window's frame, to show its tool bar. LB_NEW_BACKINGS=1: as before.
typedef struct { size_t row, rows; BOOL used, kept; NSSize drawn; long l, t, r, b; uint32_t pixel; } LBBackingPool;
static char LBBackingPoolKey, LBBackingBytesKey;
static LBBackingPool *LBPoolOf(id window) { return [(NSMutableData *) objc_getAssociatedObject(window, &LBBackingPoolKey) mutableBytes]; }
static BOOL LBBackingsStay(void) {
    static int off = -1;
    if (off < 0)
        off = getenv("LB_NEW_BACKINGS") != NULL;
    return !off && LBGpuCompositing() && pthread_main_np() && ((signed char (*)(id, SEL)) objc_msgSend)((id) objc_getClass("NSView"), @selector(_lbResizesLive)) != 0;
}
// Whether what the window's bitmap showed when its views had drawn it last is still there, and how large it was then.
__attribute__((visibility("hidden"))) BOOL LBBackingKept(id window, NSSize *drawn) {
    LBBackingPool *pool = window != nil ? LBPoolOf(window) : NULL;
    if (pool == NULL || !pool->kept || pool->drawn.width <= 0)
        return NO;
    *drawn = pool->drawn;
    return YES;
}
// The views of the window have drawn all that was marked.
__attribute__((visibility("hidden"))) void LBBackingDrawn(id window, NSSize size) {
    LBBackingPool *pool = window != nil ? LBPoolOf(window) : NULL;
    if (pool != NULL && pool->used)
        pool->drawn = size;
}
- (O2Surface *) lb_surfaceInPlaceWidth: (size_t) width height: (size_t) height colorSpace: (O2ColorSpaceRef) colorSpace {
    if (width * height < 1 << 20 || !LBBackingsStay())
        return nil;
    LBBackingPool *pool = LBPoolOf(self);
    NSMutableData *bytes = objc_getAssociatedObject(self, &LBBackingBytesKey);
    if (pool == NULL || bytes == nil || pool->row < width * 4 || pool->rows < height) {
        LBBackingPool made = {.row = ((width + 640) * 4 + 63) & ~(size_t) 63, .rows = height + 480};
        bytes = [NSMutableData dataWithLength: made.row * made.rows];
        if (bytes == nil)
            return nil;
        objc_setAssociatedObject(self, &LBBackingBytesKey, bytes, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &LBBackingPoolKey, [NSMutableData dataWithBytes: &made length: sizeof(made)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        pool = LBPoolOf(self);
    }
    O2Surface *surface = [[O2Surface alloc] initWithBytes: [bytes mutableBytes] width: width height: height bitsPerComponent: 8 bytesPerRow: pool->row
                                               colorSpace: colorSpace bitmapInfo: kO2ImageAlphaPremultipliedFirst | kO2BitmapByteOrder32Little];
    if (surface == nil)
        return nil;
    objc_setAssociatedObject(surface, &LBBackingBytesKey, bytes, OBJC_ASSOCIATION_RETAIN_NONATOMIC); // (it does not own them)
    if (pool->kept && pool->drawn.width > 0) {
        static void (*given)(id, long, long, long, long, uint32_t);
        static BOOL looked;
        if (!looked) {
            looked = YES;
            given = (__typeof__(given)) dlsym(RTLD_DEFAULT, "LBWindowPlainGiven");
        }
        if (given != NULL)
            given(surface, pool->l, pool->t, MIN(pool->r, (long) width), MIN(pool->b, (long) height), pool->pixel);
    } else
        pool->drawn = NSZeroSize;
    pool->used = YES;
    return surface;
}
- (void) lb_keepBackingForSize: (NSSize) size {
    LBBackingPool *pool = LBPoolOf(self);
    if (pool == NULL)
        return;
    NSSize device = [self deviceSize: size];
    if (!LBBackingsStay() || device.width * 4 > pool->row || device.height > pool->rows) {
        pool->kept = pool->used = NO;
        objc_setAssociatedObject(self, &LBBackingPoolKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &LBBackingBytesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); // (the bitmap in use holds it as long as it is there)
        return;
    }
    if (_context == nil || !pool->used)
        return;
    static BOOL (*plainPart)(id, long *, long *, long *, long *, uint32_t *);
    if (plainPart == NULL)
        plainPart = (__typeof__(plainPart)) dlsym(RTLD_DEFAULT, "LBWindowPlainPart");
    O2Surface *surface = [_context surface];
    pool->l = pool->t = 0;
    pool->r = (long) O2SurfaceGetWidth(surface);
    pool->b = (long) O2SurfaceGetHeight(surface);
    if (plainPart == NULL || !plainPart(surface, &pool->l, &pool->t, &pool->r, &pool->b, &pool->pixel))
        pool->r = pool->l;
    pool->kept = YES;
}

- (O2Context *) createCGContextIfNeeded {
    if (_context == nil) {
        NSSize device = [self deviceSize: _frame.size];
        if (!isfinite(_frame.size.width) || !isfinite(_frame.size.height) || _frame.size.width < 1 ||
            _frame.size.height < 1 || device.width > 16384 || device.height > 16384)
            return nil;
        O2ColorSpaceRef colorSpace = O2ColorSpaceCreateDeviceRGB();
        O2Surface *surface = [self lb_surfaceInPlaceWidth: (size_t) device.width height: (size_t) device.height colorSpace: colorSpace];
        if (surface == nil)
            surface = [[O2Surface alloc] initWithBytes: NULL
                                                        width: device.width
                                                       height: device.height
                                             bitsPerComponent: 8
                                                  bytesPerRow: 0
                                                   colorSpace: colorSpace
                                                   bitmapInfo: kO2ImageAlphaPremultipliedFirst | kO2BitmapByteOrder32Little];
        O2ColorSpaceRelease(colorSpace);
        _context = [[Win32DrawingContext alloc] initWithSurface: surface logicalSize: _frame.size];
        [surface release];
    }
    return _context;
}

- (O2Context *) cgContext {
    return [self createCGContextIfNeeded];
}

- (void) invalidateContextWithNewSize: (NSSize) size forceRebuild: (BOOL) force {
    _damageAll = YES;
    if (!NSEqualSizes(_frame.size, size) || force) {
        _frame.size = size;
        [self lb_keepBackingForSize: size];
        if (![_context resizeWithNewSize: size]) {
            [_context release];
            _context = nil;
            [_delegate platformWindowDidInvalidateCGContext: self];
        }
    }
}

- (void) setTitle: (NSString *) title {
    [_cgsWindow setProperty: kCGSWindowTitle value: (CFTypeRef) title];
}

- (void) setFrame: (CGRect) frame {
    NSSize previous = _frame.size;
    frame.size = CGSizeMake(fmax(frame.size.width, 1.0), fmax(frame.size.height, 1.0));
    BOOL sizeChanged = !NSEqualSizes(previous, NSSizeFromCGSize(frame.size));
    _frame.origin = NSPointFromCGPoint(frame.origin);
    CGRect before = [_cgsWindow toplevelFrame];
    [_cgsWindow setToplevelFrame: frame];
    LBRememberSupersededFrame(self, before, [_cgsWindow toplevelFrame]);
    if (getenv("LB_TRACE_WINDOWS") != NULL)
        fprintf(stderr, "LB_WINDOWS set frame %s %.1f,%.1f %.1fx%.1f (was %.1f,%.1f %.1fx%.1f)\n", object_getClassName(_delegate),
                frame.origin.x, frame.origin.y, frame.size.width, frame.size.height, before.origin.x, before.origin.y,
                before.size.width, before.size.height);
    [self invalidateContextWithNewSize: NSSizeFromCGSize(frame.size) forceRebuild: sizeChanged];
}

- (CGRect) frame {
    CGRect frame = LBExactFrame([_cgsWindow toplevelFrame]);
    return CGRectIsNull(frame) ? NSRectToCGRect(_frame) : frame;
}

// LogicBridge: a titled window whose title bar is part of its content and shows nothing of its own - full-size
// content view, transparent title bar, hidden title, and no close, minimize or zoom button (Logic's splash panel) -
// has no visible window chrome on macOS, so it gets no Windows frame either. Decided when the window is shown,
// after the program has set these properties.
// The title bar has the buttons for what the window can do: a dialog of Windows has none to minimize it, and one that must be answered cannot be closed.
static void LBTitleBarButtons(NSWindow *window, NSUInteger mask) {
    static void (*set)(unsigned long long, unsigned) = NULL;
    static BOOL sought = NO;
    if (!sought)
        sought = YES, set = (__typeof__(set)) dlsym(RTLD_DEFAULT, "lbws_window_set_buttons");
    if (set != NULL)
        set((unsigned long long) [window windowNumber], (mask & NSWindowStyleMaskMiniaturizable ? 0 : 1) | (mask & NSWindowStyleMaskClosable ? 0 : 2));
}

- (void) lb_updateHostChrome {
    if (getenv("LB_TRACE_WINDOWS") != NULL)
        fprintf(stderr, "LB_WINDOWS show %s unmanaged=%d frame view %s key=%d\n", object_getClassName(_delegate), (int) _unmanaged,
                [_delegate respondsToSelector: @selector(_backgroundView)] ? object_getClassName([_delegate _backgroundView]) : "-",
                (int) [_delegate canBecomeKeyWindow]);
    if (_unmanaged || _delegate == nil || ![_cgsWindow respondsToSelector: @selector(lbSetDecorated:)])
        return;
    NSUInteger mask = [_delegate styleMask];
    // Decided now, when the window is shown: the program may have replaced the frame view after creating the window
    // (Logic's plug-in windows get their MAHUDWindowFrame after -init).
    // (Logic's plug-in windows put their MAHUDWindowFrame between AppKit's frame view and the content view.)
    NSView *frameView = [[_delegate contentView] superview];
    BOOL isMenuWindow = [_delegate isKindOfClass: [NSMenuWindow class]] || [_delegate isKindOfClass: [NSPopUpWindow class]];
    _ownChrome = frameView != nil && ![NSStringFromClass([frameView class]) hasPrefix: @"NS"] && !isMenuWindow &&
                 [_delegate canBecomeKeyWindow];
    if (_ownChrome) {
        // The Windows frame replaces the title bar the window's frame view draws: the part of the frame view above
        // the content view (its title, close and zoom buttons). The content view and all below stay as drawn.
        NSView *contentView = [_delegate contentView];
        NSRect frame = [_delegate frame];
        CGFloat titleBar = contentView != nil ? [frameView frame].size.height - NSMaxY([contentView frame]) : 0;
        if (titleBar < 0 || titleBar > frame.size.height / 2) titleBar = 0;
        if (getenv("LB_TRACE_WINDOWS") != NULL)
            fprintf(stderr, "LB_WINDOWS own chrome %s \"%s\": title bar %.1f, %s\n", object_getClassName(_delegate),
                    [[_delegate title] UTF8String] ?: "", titleBar, (mask & NSWindowStyleMaskResizable) ? "resizable" : "fixed");
        if (titleBar > 0) {
            NSRect content = [contentView convertRect: [contentView bounds] toView: nil];
            LBHideTitleBarButtons([_delegate respondsToSelector: @selector(_backgroundView)] ? [_delegate _backgroundView] : frameView,
                                  contentView, NSMaxY(content), 0);
            LBMarkHostFramed(frameView);
        }
        [(id) _cgsWindow lbSetDecorated: YES];
        if ([_cgsWindow respondsToSelector: @selector(lbSetChromeCrop:fixed:)])
            [(id) _cgsWindow lbSetChromeCrop: titleBar fixed: !(mask & NSWindowStyleMaskResizable)];
        LBTitleBarButtons(_delegate, mask);
        return;
    }
    if (!(mask & NSWindowStyleMaskTitled)) { // (one that can become key is a window of its own for the host, which gives such a frame)
        [(id) _cgsWindow lbSetDecorated: NO];
        return;
    }
    BOOL chromeless = (mask & NSWindowStyleMaskFullSizeContentView) && [_delegate titlebarAppearsTransparent] &&
                      [_delegate titleVisibility] == NSWindowTitleHidden &&
                      !(mask & (NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable));
    [(id) _cgsWindow lbSetDecorated: !chromeless];
    if (!chromeless)
        LBTitleBarButtons(_delegate, mask);
}

- (void) ensureMapped {
    if (!_mapped) {
        [self lb_updateHostChrome];
        [self lb_tellWhatItTakes];
        [_cgsWindow orderWindow: kCGSOrderIn relativeTo: nil];
        _mapped = YES;
        LB_ORDER_TRACE("show", _delegate, 0);
        // NSPanel can initialize its level after creating the platform window.
        // Keep the existing initial show and activation policy.
        if (_delegate) _level = (int)[_delegate level];
        if (lbws_window_order) lbws_window_order([self lb_hostHandle], 0, 0, _level);
        _damageAll = YES;
        // The first frame: nothing has been presented for this showing yet.
        [self flushBuffer];
        LBNativeMenuSyncSoon();
    }
}

- (void) showWindowWithoutActivation { [self ensureMapped]; }
- (void) showWindowForAppActivation: (NSRect) frame { [self ensureMapped]; }
- (void) hideWindowForAppDeactivation: (NSRect) frame {}

- (void) hideWindow {
    if (!_mapped)
        return;
    LB_ORDER_TRACE("hide", _delegate, 0);
    [_cgsWindow orderWindow: kCGSOrderOut relativeTo: nil];
    _mapped = NO;
    _keyRequested = NO;
}

- (void) sheetOrderFrontFromFrame: (NSRect) frame aboveWindow: (CGWindow *) aboveWindow {
    [self ensureMapped];
    // LogicBridge (R566): 2 = the sheet of that window. The host keeps it directly before it, also when Windows raises the window.
    if (lbws_window_order && aboveWindow != nil)
        lbws_window_order([self lb_hostHandle], 2, (uint32_t) [(Win32Window *) aboveWindow _assignedWindowNumber], _level);
}

- (void) sheetOrderOutToFrame: (NSRect) frame {
    [self hideWindow];
    if (lbws_window_order)
        lbws_window_order([self lb_hostHandle], 2, 0, _level);
}

- (void) placeAboveWindow: (NSInteger) otherNumber {
    LB_ORDER_TRACE("above", _delegate, otherNumber);
    if (_delegate && ![_delegate isVisible]) return;
    BOOL wasMapped = _mapped;
    [self ensureMapped];
    // AppKit window numbers are CGS window IDs, not host handles.
    if (lbws_window_order && (wasMapped || otherNumber != 0))
        lbws_window_order([self lb_hostHandle], 1, (uint32_t)otherNumber, _level);
}

- (void) placeBelowWindow: (NSInteger) otherNumber {
    LB_ORDER_TRACE("below", _delegate, otherNumber);
    if (_delegate && ![_delegate isVisible]) return;
    [self ensureMapped];
    if (lbws_window_order)
        lbws_window_order([self lb_hostHandle], -1, (uint32_t)otherNumber, _level);
}

- (BOOL) takeKeyRequest {
    BOOL requested = _keyRequested;
    _keyRequested = NO;
    return requested;
}

- (void) makeKey {
    if (_receivingFocus)
        return;
    _keyRequested = YES;
    if (!_mapped)
        return;
    [_cgsWindow requestToplevelKeyboardFocus];
    if ([_cgsWindow toplevelHoldsKeyboardFocus] && ![_delegate isKeyWindow])
        [(Win32Display *) [NSDisplay currentDisplay] window: self focusChanged: YES];
}

- (void) makeMain {}
- (void) captureEvents {}
- (void) miniaturize {}
- (void) deminiaturize {}
- (BOOL) isMiniaturized { return NO; }
- (BOOL) isOccluded { return NO; }
- (void) flashWindow {}

- (void) disableFlushWindow { _flushDisabled++; }
- (void) enableFlushWindow { if (_flushDisabled > 0) _flushDisabled--; }

static BOOL LBGpuShowing; // the windows that wait are shown now, whatever pass this is called in (an event loop started by a view's drawing)
- (void) flushBuffer {
    if (_context == nil || _flushDisabled > 0 || !_mapped)
        return;
    // In the event loop's pass (the views draw, then the layer trees are rendered) the window is shown once, at its end
    // (LBGpuFlushPendingWindows): a frame now would have the new views with the old layers, or some of the trees only.
    static signed char (*inPass)(void); static BOOL looked;
    if (!looked) { looked = YES; inPass = (signed char (*)(void)) dlsym(RTLD_DEFAULT, "LBInEventLoopFrame"); }
    if (LBGpuCompositing() && !LBGpuShowing && inPass != NULL && inPass()) {
        if (_damageAll || _damage.count > 0 || [_context surface] != _gpuBacking)
            [self lb_gpuFrameNeeded];
        return;
    }
    static int perf = -1;
    if (perf < 0)
        perf = getenv("LB_PERF") != NULL;
    CFAbsoluteTime perfStarted = perf ? CFAbsoluteTimeGetCurrent() : 0;
    O2ContextFlush(_context);
    O2Surface *surface = [_context surface];
    size_t width = O2SurfaceGetWidth(surface), height = O2SurfaceGetHeight(surface);
    const void *bytes = O2SurfaceGetPixelBytes(surface);
    size_t rowBytes = O2SurfaceGetBytesPerRow(surface);

    // LogicBridge: only what changed since the last present is composited and presented (y up here). Nothing
    // changed: nothing to do. LB_FULL_DAMAGE=1 presents everything every time.
    static int fullDamage = -1;
    if (fullDamage < 0)
        fullDamage = getenv("LB_FULL_DAMAGE") != NULL;
    CGRect whole = CGRectMake(0, 0, width, height);
    BOOL newSize = !LBGpuCompositing() && rowBytes * height > _compositeSize && _softSubWindows != NULL;
    LBDamage damage = {.count = 0};
    if (_damageAll || fullDamage || newSize)
        lbDamageAdd(&damage, whole);
    else
        for (int i = 0; i < _damage.count; i++)
            lbDamageAdd(&damage, CGRectIntersection(CGRectIntegral(_damage.rects[i]), whole));
    _damageAll = NO;
    _damage.count = 0;
    if (LBGpuCompositing()) {
        if (damage.count == 0 && !_gpuFrameNeeded && surface == _gpuBacking)
            return;
        _gpuFrameNeeded = NO;
        [self lb_gpuFlush: surface damage: &damage];
        if (perf)
            fprintf(stderr, "LB_PERF flushBuffer gpu %zux%zu damage %d rects %.1fms\n", width, height, damage.count,
                    (CFAbsoluteTimeGetCurrent() - perfStarted) * 1000.0);
        return;
    }
    if (damage.count == 0) {
        if (perf)
            fprintf(stderr, "LB_PERF flushBuffer %zux%zu nothing changed\n", width, height);
        return;
    }
    BOOL wholeDamaged = damage.count == 1 && CGRectEqualToRect(damage.rects[0], whole);
    // Layer trees are blended over a copy of the backing store, which keeps what the views themselves drew.
    BOOL composite = NO;
    for (CFIndex i = 0, n = _softSubWindows != NULL ? CFArrayGetCount(_softSubWindows) : 0; i < n && !composite; i++) {
        LBSoftSubWindow *sub = (LBSoftSubWindow *) CFArrayGetValueAtIndex(_softSubWindows, i);
        composite = sub->_shown && sub->_image != NULL;
    }
    if (composite && bytes != NULL && width > 0 && height > 0) {
        size_t size = rowBytes * height;
        if (size > _compositeSize) {
            free(_compositeBytes);
            _compositeBytes = malloc(size);
            _compositeSize = _compositeBytes != NULL ? size : 0;
        }
        if (_compositeBytes != NULL) {
            if (wholeDamaged)
                memcpy(_compositeBytes, bytes, size);
            else
                for (int i = 0; i < damage.count; i++) {
                    CGRect r = damage.rects[i];
                    size_t firstRow = height - (size_t) CGRectGetMaxY(r), rows = (size_t) r.size.height;
                    for (size_t row = firstRow; row < firstRow + rows; row++)
                        memcpy((uint8_t *) _compositeBytes + row * rowBytes + (size_t) r.origin.x * 4,
                               (const uint8_t *) bytes + row * rowBytes + (size_t) r.origin.x * 4, (size_t) r.size.width * 4);
                }
            CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
            CGContextRef over = CGBitmapContextCreate(_compositeBytes, width, height, 8, rowBytes, colorSpace,
                                                      kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
            CGColorSpaceRelease(colorSpace);
            if (over != NULL) {
                // One pass per rectangle (a clip of several rectangles is a slow mask).
                for (int d = 0; d < damage.count; d++) {
                CGContextSaveGState(over);
                CGContextClipToRect(over, damage.rects[d]);
                for (CFIndex i = 0, n = CFArrayGetCount(_softSubWindows); i < n; i++) {
                    LBSoftSubWindow *sub = (LBSoftSubWindow *) CFArrayGetValueAtIndex(_softSubWindows, i);
                    if (!sub->_shown || sub->_image == NULL)
                        continue;
                    CGContextSaveGState(over);
                    // Frame and clip are in points; this bitmap is in pixels, and the picture is drawn pixel for
                    // pixel at the nearest whole pixel.
                    CGFloat scale = [self backingScaleFactor];
                    if (!CGRectIsInfinite(sub->_clip) && !CGRectIsNull(sub->_clip))
                        CGContextClipToRect(over, CGRectMake(sub->_clip.origin.x * scale, sub->_clip.origin.y * scale,
                                                             sub->_clip.size.width * scale, sub->_clip.size.height * scale));
                    CGRect frame = sub->_frame;
                    frame.origin = CGPointMake(round(frame.origin.x * scale), round(frame.origin.y * scale));
                    frame.size = CGSizeMake(CGImageGetWidth(sub->_image), CGImageGetHeight(sub->_image));
                    CGContextDrawImage(over, frame, sub->_image);
                    CGContextRestoreGState(over);
                }
                CGContextRestoreGState(over);
                }
                CGContextRelease(over);
                bytes = _compositeBytes;
            }
        }
    }
    CGFloat damagedPixels = 0;
    for (int i = 0; i < damage.count; i++) {
        CGRect r = damage.rects[i];
        damagedPixels += r.size.width * r.size.height;
        // Rows top first, as the memory has them.
        [_cgsWindow presentBackingBytes: bytes
                                  width: width
                                 height: height
                            bytesPerRow: rowBytes
                                 damage: CGRectMake(r.origin.x, height - CGRectGetMaxY(r), r.size.width, r.size.height)
                                 opaque: YES
                                  owner: _context];
    }
    if (perf)
        fprintf(stderr, "LB_PERF flushBuffer %zux%zu damage %d rects %.0f%% composite=%d %.1fms\n", width, height, damage.count,
                100.0 * damagedPixels / ((CGFloat) width * height), (int) composite,
                (CFAbsoluteTimeGetCurrent() - perfStarted) * 1000.0);
}

// The parts of the backing that changed (window coordinates in points, y up): only they are presented again.
- (void) dirtyRect: (CGRect) rect {
    CGFloat scale = [self backingScaleFactor];
    [self lb_damagePixels: CGRectMake(rect.origin.x * scale, rect.origin.y * scale, rect.size.width * scale, rect.size.height * scale)];
}

// Pixels of the backing, y up.
- (void) lb_damagePixels: (CGRect) rect {
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_GPU_UPLOADS") != NULL;
    if (trace) fprintf(stderr, "LB_GPU_DAMAGE %s %.0f,%.0f %.0fx%.0f\n", object_getClassName(_delegate), rect.origin.x, rect.origin.y, rect.size.width, rect.size.height);
    lbDamageAdd(&_damage, rect);
}

- (void) lb_damageAll {
    _damageAll = YES;
}

// A layer tree drew a new picture: the window presents it once the event loop has rendered all pending layer trees
// (LBGpuFlushPendingWindows, called by -[NSApplication nextEventMatchingMask:...]), once for all the trees that
// changed, also when nothing in the window's own drawing asks for a flush (a scrolled layer-backed view).
static CFMutableArrayRef LBGpuPendingWindows;
- (void) lb_gpuFrameNeeded {
    _gpuFrameNeeded = YES;
    if (_gpuFlushScheduled)
        return;
    _gpuFlushScheduled = YES;
    if (LBGpuPendingWindows == NULL)
        LBGpuPendingWindows = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFArrayAppendValue(LBGpuPendingWindows, self);
}
- (void) lb_flushIfGpuFrameNeeded {
    _gpuFlushScheduled = NO;
    if (_gpuFrameNeeded)
        [self flushBuffer];
}
void LBGpuFlushPendingWindows(void) {
    if (LBGpuPendingWindows == NULL || CFArrayGetCount(LBGpuPendingWindows) == 0 || !pthread_main_np())
        return;
    CFArrayRef windows = LBGpuPendingWindows;
    LBGpuPendingWindows = NULL;
    BOOL before = LBGpuShowing;
    LBGpuShowing = YES;
    @try {
        for (CFIndex i = 0; i < CFArrayGetCount(windows); i++)
            [(Win32Window *) CFArrayGetValueAtIndex(windows, i) lb_flushIfGpuFrameNeeded];
    } @finally { LBGpuShowing = before; }
    CFRelease(windows);
}

// A layer tree was shown, hidden, moved or clipped: the GPU draws a new frame from what it has; the CPU path
// composites everything again.
- (void) lb_subWindowLayoutChanged {
    if (LBGpuCompositing())
        [self lb_gpuFrameNeeded];
    else
        _damageAll = YES;
}

// One frame on the GPU: the backing store (the views' own drawing) as a texture, updated in the damaged rows only,
// then the layer trees of the sub-windows over it, as their quads. Pixels of the window, y down.
- (void) lb_dropBackingParts {
    LBBackingParts *known = LBBackingPartsOf(self);
    if (known == NULL || !known->on)
        return;
    for (int i = 0; i < 5 && lbws_gpu_texture_release != NULL; i++)
        lbws_gpu_texture_release(LBPartId(self, i));
    known->on = NO;
}
// A window's bitmap of 4K is 31 MB, a new one for every step of its edge, and all but the title and tool bar is one colour under the
// views. NO: it goes to the GPU as a whole.
- (BOOL) lb_sendBackingParts: (O2Surface *) surface damage: (const LBDamage *) damage fresh: (BOOL) fresh {
    static BOOL (*plainPart)(id, long *, long *, long *, long *, uint32_t *);
    static BOOL looked;
    if (!looked) {
        looked = YES;
        plainPart = getenv("LB_NO_BACKING_PARTS") != NULL ? NULL : (__typeof__(plainPart)) dlsym(RTLD_DEFAULT, "LBWindowPlainPart");
    }
    LBBackingParts *known = LBBackingPartsOf(self);
    if (plainPart == NULL || (!fresh && (known == NULL || !known->on)))
        return NO;
    if (!fresh && damage->count == 0)
        return YES;
    long width = (long) O2SurfaceGetWidth(surface), height = (long) O2SurfaceGetHeight(surface);
    const uint8_t *bytes = O2SurfaceGetPixelBytes(surface);
    size_t row = O2SurfaceGetBytesPerRow(surface);
    LBStrip p = {0, 0, width, height};
    uint32_t pixel = 0;
    if (!plainPart(surface, &p.l, &p.t, &p.r, &p.b, &pixel))
        return NO;
    if (fresh) {
        if ((p.r - p.l) * (p.b - p.t) < 1 << 20 || (p.r - p.l) * (p.b - p.t) * 2 < width * height)
            return NO;
        if (known == NULL) {
            objc_setAssociatedObject(self, &LBBackingPartsKey, [NSMutableData dataWithLength: sizeof(LBBackingParts)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            known = LBBackingPartsOf(self);
        }
        *known = (LBBackingParts) {YES, p, pixel};
        lbws_gpu_texture_update(LBPartId(self, 4), &pixel, 1, 1, 4, 0, 0, 0, 0);
    } else if (pixel != known->pixel || p.l > known->plain.l || p.t > known->plain.t || p.r < known->plain.r || p.b < known->plain.b)
        return NO; // something was drawn there
    for (int i = 0; i < 4; i++) {
        LBStrip s = LBStripAround(&known->plain, width, height, i);
        if (s.r <= s.l || s.b <= s.t)
            continue;
        const uint8_t *from = bytes + (size_t) s.t * row + (size_t) s.l * 4;
        if (fresh)
            lbws_gpu_texture_update(LBPartId(self, i), from, (uint32_t) (s.r - s.l), (uint32_t) (s.b - s.t), (uint32_t) row, 0, 0, 0, 0);
        else
            for (int k = 0; k < damage->count; k++) {
                CGRect r = CGRectIntegral(damage->rects[k]);
                long l = MAX(s.l, (long) CGRectGetMinX(r)), t = MAX(s.t, height - (long) CGRectGetMaxY(r)), e = MIN(s.r, (long) CGRectGetMaxX(r)), b = MIN(s.b, height - (long) CGRectGetMinY(r));
                if (e > l && b > t)
                    lbws_gpu_texture_update(LBPartId(self, i), from, (uint32_t) (s.r - s.l), (uint32_t) (s.b - s.t), (uint32_t) row, (int32_t) (l - s.l), (int32_t) (t - s.t), (int32_t) (e - l), (int32_t) (b - t));
            }
    }
    return YES;
}
- (void) lb_gpuFlush: (O2Surface *) surface damage: (const LBDamage *) damage {
    size_t width = O2SurfaceGetWidth(surface), height = O2SurfaceGetHeight(surface);
    const void *bytes = O2SurfaceGetPixelBytes(surface);
    size_t rowBytes = O2SurfaceGetBytesPerRow(surface);
    uint64_t host = [self lb_hostHandle];
    if (bytes == NULL || width == 0 || height == 0 || host == 0)
        return;
    const uint64_t backingId = 0xFF00000000000000ull | (uint64_t) (uintptr_t) self;
    BOOL fresh = surface != _gpuBacking || width != _gpuBackingWidth || height != _gpuBackingHeight, had = LBBackingPartsOf(self) != NULL && LBBackingPartsOf(self)->on;
    BOOL parts = [self lb_sendBackingParts: surface damage: damage fresh: fresh];
    if (!parts)
        [self lb_dropBackingParts];
    if (parts) {
        if (!had)
            lbws_gpu_texture_release(backingId);
        _gpuBacking = surface;
        _gpuBackingWidth = width;
        _gpuBackingHeight = height;
    } else if (fresh || had) {
        lbws_gpu_texture_update(backingId, bytes, (uint32_t) width, (uint32_t) height, (uint32_t) rowBytes, 0, 0, 0, 0);
        _gpuBacking = surface;
        _gpuBackingWidth = width;
        _gpuBackingHeight = height;
    } else {
        for (int i = 0; i < damage->count; i++) {
            CGRect r = CGRectIntegral(damage->rects[i]);
            if (getenv("LB_TRACE_GPU_UPLOADS") != NULL)
                fprintf(stderr, "LB_GPU_UPLOAD backing %s %.0f,%.0f %.0fx%.0f\n", object_getClassName(_delegate), r.origin.x, r.origin.y,
                        r.size.width, r.size.height);
            lbws_gpu_texture_update(backingId, bytes, (uint32_t) width, (uint32_t) height, (uint32_t) rowBytes, (int32_t) r.origin.x,
                                    (int32_t) (height - CGRectGetMaxY(r)), (int32_t) r.size.width, (int32_t) r.size.height);
        }
    }
    if (_gpuQuads == nil)
        _gpuQuads = [[NSMutableData alloc] initWithCapacity: 256 * 1024];
    [_gpuQuads setLength: 0];
    LBGpuQuad backing;
    memset(&backing, 0, sizeof(backing));
    backing.tex = backingId;
    backing.m[0] = width; backing.m[3] = height;
    backing.uv[2] = backing.uv[3] = 1;
    backing.color[0] = backing.color[1] = backing.color[2] = backing.color[3] = 1;
    backing.clip[2] = width; backing.clip[3] = height;
    backing.flags = 1;
    for (int i = 4; parts && i >= 0; i--) {
        LBStrip s = i == 4 ? LBBackingPartsOf(self)->plain : LBStripAround(&LBBackingPartsOf(self)->plain, (long) width, (long) height, i);
        if (s.r <= s.l || s.b <= s.t)
            continue;
        LBGpuQuad part = backing;
        part.tex = LBPartId(self, i);
        part.m[0] = s.r - s.l; part.m[3] = s.b - s.t; part.m[4] = s.l; part.m[5] = s.t;
        [_gpuQuads appendBytes: &part length: sizeof(part)];
    }
    if (!parts)
        [_gpuQuads appendBytes: &backing length: sizeof(backing)];
    CGFloat scale = [self backingScaleFactor];
    float H = (float) height;
    for (CFIndex i = 0, n = _softSubWindows != NULL ? CFArrayGetCount(_softSubWindows) : 0; i < n; i++) {
        LBSoftSubWindow *sub = (LBSoftSubWindow *) CFArrayGetValueAtIndex(_softSubWindows, i);
        if (!sub->_shown || sub->_gpuQuads == nil)
            continue;
        float ox = (float) round(sub->_frame.origin.x * scale), oy = (float) round(sub->_frame.origin.y * scale);
        // The sub-window's picture and its clip, in window pixels, y up.
        CGRect area = CGRectMake(ox, oy, sub->_gpuSize.width, sub->_gpuSize.height);
        if (!CGRectIsInfinite(sub->_clip) && !CGRectIsNull(sub->_clip))
            area = CGRectIntersection(area, CGRectMake(sub->_clip.origin.x * scale, sub->_clip.origin.y * scale,
                                                       sub->_clip.size.width * scale, sub->_clip.size.height * scale));
        if (CGRectIsNull(area) || CGRectIsEmpty(area))
            continue;
        float ax0 = CGRectGetMinX(area), ax1 = CGRectGetMaxX(area), ay0 = H - CGRectGetMaxY(area), ay1 = H - CGRectGetMinY(area);
        const LBGpuQuad *q = [sub->_gpuQuads bytes];
        size_t count = [sub->_gpuQuads length] / sizeof(LBGpuQuad);
        for (size_t k = 0; k < count; k++) {
            LBGpuQuad t = q[k];
            t.m[1] = -t.m[1]; t.m[3] = -t.m[3];
            t.m[4] += ox; t.m[5] = H - (t.m[5] + oy);
            float r[4];
            #define LB_FLIP_RECT(a) do { r[0] = a[0] + ox; r[1] = H - (a[3] + oy); r[2] = a[2] + ox; r[3] = H - (a[1] + oy); \
                                        memcpy(a, r, sizeof(r)); } while (0)
            LB_FLIP_RECT(t.clip);
            LB_FLIP_RECT(t.shape);
            LB_FLIP_RECT(t.rclip);
            #undef LB_FLIP_RECT
            t.clip[0] = fmaxf(t.clip[0], ax0); t.clip[1] = fmaxf(t.clip[1], ay0);
            t.clip[2] = fminf(t.clip[2], ax1); t.clip[3] = fminf(t.clip[3], ay1);
            if (t.clip[2] <= t.clip[0] || t.clip[3] <= t.clip[1])
                continue;
            [_gpuQuads appendBytes: &t length: sizeof(t)];
        }
    }
    lbws_gpu_frame(host, (uint32_t) width, (uint32_t) height, [_gpuQuads bytes], (uint32_t) ([_gpuQuads length] / sizeof(LBGpuQuad)),
                   (uint32_t) sizeof(LBGpuQuad));
}

- (NSPoint) mouseLocationOutsideOfEventStream {
    // (R557: known for a millisecond. Logic asks before it draws each of its views and whenever it looks through them, 0.5 ms of a picture.)
    static CFAbsoluteTime asked;
    static CGPoint global;
    static CGRect screen;
    CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
    if (![NSThread isMainThread] || !(time - asked < 0.001 && time >= asked)) {
        CGEventRef now = CGEventCreate(NULL);
        CGPoint there = now != NULL ? CGEventGetLocation(now) : CGPointZero;
        if (now != NULL)
            CFRelease(now);
        global = there;
        screen = CGDisplayBounds(CGMainDisplayID());
        asked = time;
    }
    CGRect frame = [self frame];
    // Global (y down) to the window's base coordinates (y up).
    return NSMakePoint(global.x - frame.origin.x, (screen.size.height - global.y) - frame.origin.y);
}

- (void) addEntriesToDeviceDictionary: (NSDictionary *) entries {
    [_deviceDictionary addEntriesFromDictionary: entries];
}

- (CGSubWindow *) createSubWindowWithFrame: (CGRect) frame {
    LBSoftSubWindow *sub = [[[LBSoftSubWindow alloc] init] autorelease];
    sub->_parent = self;
    sub->_frame = frame;
    sub->_clip = CGRectInfinite;
    if (_softSubWindows == NULL)
        _softSubWindows = CFArrayCreateMutable(NULL, 0, NULL);
    CFArrayAppendValue(_softSubWindows, sub);
    [self lb_subWindowLayoutChanged];
    return sub;
}

// Back to front, as the views that own them are ordered.
- (void) orderSubWindows: (NSArray *) subwindows {
    if (_softSubWindows == NULL)
        return;
    CFIndex at = 0;
    for (id sub in subwindows) {
        CFIndex index = CFArrayGetFirstIndexOfValue(_softSubWindows, CFRangeMake(0, CFArrayGetCount(_softSubWindows)), sub);
        if (index == kCFNotFound)
            continue;
        if (index != at) {
            CFArrayExchangeValuesAtIndices(_softSubWindows, index, at);
            [self lb_subWindowLayoutChanged];
        }
        at++;
    }
}

// The time the user drags an edge of a window (macOS: live resize). Views and delegates are told of its start and end: applications draw
// from what they have meanwhile (Logic: its live resize cache). The window system only answers the question; the end is asked for.
static CFRunLoopTimerRef LBSizingTimer;
static void LBSizingEnd(BOOL tell) {
    Win32Window *window = LBSizingWindow;
    LBSizingWindow = nil;
    if (LBSizingTimer != NULL) { CFRunLoopTimerInvalidate(LBSizingTimer); CFRelease(LBSizingTimer); LBSizingTimer = NULL; }
    if (window != nil && tell)
        [window->_delegate platformWindowDidEndSizing: (id) window];
}
static void LBSizingAsk(CFRunLoopTimerRef timer, void *info) {
    if (LBSizingWindow != nil && !lbws_window_sizing([LBSizingWindow lb_hostHandle]))
        LBSizingEnd(YES);
}
static void LBSizingBegin(Win32Window *window) {
    if (LBSizingWindow == window || lbws_window_sizing == NULL || !lbws_window_sizing([window lb_hostHandle]))
        return;
    LBSizingEnd(YES);
    LBSizingWindow = window;
    LBSizingTimer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 0.05, 0.05, 0, 0, LBSizingAsk, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), LBSizingTimer, kCFRunLoopCommonModes);
    [window->_delegate platformWindowWillBeginSizing: (id) window];
}

- (void) toplevelEvent: (const CGSToplevelEvent *) event {
    switch (event->kind) {
    case kCGSToplevelEventCloseRequested:
        [[NSRunLoop currentRunLoop] performSelector: @selector(platformWindowWillClose:)
                                             target: _delegate
                                           argument: self
                                              order: 0
                                              modes: [NSArray arrayWithObjects: NSDefaultRunLoopMode,
                                                         NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode, nil]];
        break;
    case kCGSToplevelEventFrameChanged: {
        // A stale report (see LBSupersededFrames): the window keeps the frame it was given. The window system is not
        // asked for that frame again: the report that follows tells where it put the window (it keeps a window that
        // would extend below the screen on it).
        CGRect current = NSRectToCGRect([_delegate frame]);
        if (getenv("LB_TRACE_WINDOWS") != NULL)
            fprintf(stderr, "LB_WINDOWS frame report %s %.1f,%.1f %.1fx%.1f (frame %.1f,%.1f %.1fx%.1f)\n",
                    object_getClassName(_delegate), event->rect.origin.x, event->rect.origin.y, event->rect.size.width,
                    event->rect.size.height, current.origin.x, current.origin.y, current.size.width, current.size.height);
        if (LBIsSupersededFrame(self, event->rect, current)) {
            if (getenv("LB_TRACE_WINDOWS") != NULL)
                fprintf(stderr, "LB_WINDOWS stale frame report %.1f,%.1f %.1fx%.1f ignored, frame %.1f,%.1f %.1fx%.1f\n",
                        event->rect.origin.x, event->rect.origin.y, event->rect.size.width, event->rect.size.height,
                        current.origin.x, current.origin.y, current.size.width, current.size.height);
            break;
        }
        NSRect frame = NSRectFromCGRect(LBExactFrame(event->rect));
        if (event->resized)
            LBSizingBegin(self);
        [self invalidateContextWithNewSize: frame.size forceRebuild: NO];
        _frame = frame;
        [_delegate platformWindow: self frameChanged: frame didSize: event->resized];
        break;
    }
    case kCGSToplevelEventExposed: {
        [self flushBuffer];
        [_delegate platformWindowExposed: self inRect: NSMakeRect(0, 0, _frame.size.width, _frame.size.height)];
        break;
    }
    case kCGSToplevelEventFocusGained:
        [(Win32Display *) [NSDisplay currentDisplay] window: self focusChanged: YES];
        break;
    case kCGSToplevelEventFocusLost:
        [(Win32Display *) [NSDisplay currentDisplay] window: self focusChanged: NO];
        break;
    default:
        break;
    }
}
@end

static void Win32WindowToplevelEvent(CGSWindow *window, const CGSToplevelEvent *event, void *info) {
    Win32Window *platform = [(Win32Window *) info retain];
    [platform toplevelEvent: event];
    [platform release];
}

@implementation Win32Display

- init {
    if ((self = [super init]) == nil)
        return nil;
    // The window server is CoreGraphics' Win32 backend; without it there is nothing to show windows on.
    if (CGSMainConnectionID() == 0 || lbws_beep == NULL) {
        [self release];
        return nil;
    }
    // Resolve the private SPI once. Keep the public import surface usable
    // with an older CoreGraphics that only has the display accumulator.
    _connectionForID = dlsym(RTLD_DEFAULT, "_CGSConnectionForID");
    return self;
}

// Win32 decodes movement in CGSConnection, but leaves cursor control with
// NSDisplay. Consume the same accumulator that receives the raw movement.
// CGSConnection serializes readers and keeps fractional units between reads.
- (void) takeMouseDeltaX: (int32_t *) dx y: (int32_t *) dy {
    CGSConnection *connection = _connectionForID ? _connectionForID(CGSMainConnectionID()) : nil;
    if (connection)
        [connection takeMouseDeltaX: dx y: dy];
    else
        [super takeMouseDeltaX: dx y: dy];
}

- (CGWindow *) newWindowWithDelegate: (NSWindow *) delegate {
    return [[Win32Window alloc] initWithDelegate: delegate];
}

- (NSDraggingManager *) draggingManager {
    return [NSCGSDraggingManager sharedManager];
}

- (void) hideCursor {}
- (void) unhideCursor {}

// The window system keeps a pointer as long as the application runs; its handle in a number is all that is needed here.
- (id) cursorWithName: (NSString *) name {
    uint64_t handle = lbws_cursor_named != NULL ? lbws_cursor_named([name UTF8String]) : 0;

    return handle != 0 ? [NSNumber numberWithUnsignedLongLong: handle] : [super cursorWithName: name];
}

- (id) cursorWithImage: (NSImage *) image hotSpot: (NSPoint) hotSpot {
    NSSize size = [image size];
    CGFloat scale = [[NSScreen mainScreen] backingScaleFactor];
    double width = ceil(size.width * scale), height = ceil(size.height * scale);

    if (lbws_cursor_image == NULL || !(width >= 1 && height >= 1 && width <= 256 && height <= 256))
        return [self cursorWithName: @"arrowCursor"];
    size_t row = (size_t) width * 4;
    NSMutableData *pixels = [NSMutableData dataWithLength: row * (size_t) height];
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate([pixels mutableBytes], width, height, 8, row, colorSpace,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);
    if (context == NULL)
        return [self cursorWithName: @"arrowCursor"];
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext: [NSGraphicsContext graphicsContextWithGraphicsPort: context flipped: NO]];
    CGContextScaleCTM(context, scale, scale);
    [image drawInRect: NSMakeRect(0, height / scale - size.height, size.width, size.height)
             fromRect: NSZeroRect
            operation: NSCompositeCopy
             fraction: 1.0];
    [NSGraphicsContext restoreGraphicsState];
    [pool drain];
    CGContextFlush(context);
    CGContextRelease(context);
    if (getenv("LB_TRACE_CURSOR") != NULL) { // the picture as text, for tests
        fprintf(stderr, "LB_CURSOR %gx%g points %gx%g hot %g,%g%s\n", width, height, size.width, size.height, hotSpot.x, hotSpot.y, "");
        for (int y = 0; y < (int) height; y++) {
            char line[260];
            for (int x = 0; x < (int) width; x++) {
                const unsigned char *c = (const unsigned char *) [pixels bytes] + row * y + 4 * x;
                line[x] = c[3] < 64 ? '.' : c[1] > 128 ? 'o' : '#';
            }
            line[(int) width] = 0;
            fprintf(stderr, "LB_CURSOR %s\n", line);
        }
    }
    uint64_t handle = lbws_cursor_image([pixels bytes], width, height, lround(hotSpot.x * scale), lround(hotSpot.y * scale));

    return handle != 0 ? [NSNumber numberWithUnsignedLongLong: handle] : [self cursorWithName: @"arrowCursor"];
}

- (void) setCursor: (id) cursor {
    if (lbws_cursor_set == NULL || ![cursor isKindOfClass: [NSNumber class]])
        [super setCursor: cursor];
    else
        lbws_cursor_set([cursor unsignedLongLongValue]);
}

- (void) beep {
    if (lbws_beep != NULL)
        lbws_beep();
}

- (CGFloat) doubleClickInterval {
    return lbws_double_click_interval != NULL ? lbws_double_click_interval() : 0.5;
}

- (NSArray *) orderedWindowNumbers {
    return _CGSOrderedToplevelWindowIDs();
}

- (void) window: (Win32Window *) window focusChanged: (BOOL) gained {
    NSWindow *delegate = [window delegate];
    if (gained) {
        if (window != nil && ![window isMapped])
            return;
        if ([delegate attachedSheet]) {
            [[delegate attachedSheet] makeKeyAndOrderFront: delegate];
            return;
        }
        // _lastFocused is not retained: a window that was released without a focus-out event leaves a stale pointer
        // here (its memory was seen reused by an NSTableRowView). Only a window the application still has is told.
        if (_lastFocused != nil && _lastFocused != delegate) {
            if ([[NSApp windows] indexOfObjectIdenticalTo: _lastFocused] != NSNotFound)
                [_lastFocused platformWindowDeactivated: [_lastFocused platformWindow] checkForAppDeactivation: NO];
            _lastFocused = nil;
        }
        [window setReceivingFocus: YES];
        [delegate platformWindowActivated: window displayIfNeeded: YES];
        [window setReceivingFocus: NO];
        _lastFocused = delegate;
        return;
    }
    [delegate platformWindowDeactivated: window checkForAppDeactivation: NO];
    if (_lastFocused == delegate)
        _lastFocused = nil;
}
@end

// ---- AppKit names Logic 12 refers to that this AppKit did not define (LogicBridge) ----
NSString *const NSControlDidCancelContinuousTrackingNotification = @"NSControlDidCancelContinuousTrackingNotification";
NSString *const NSImageNameTouchBarCloseTemplate = @"NSTouchBarCloseTemplate";
NSString *const NSRecentDocumentsMenuName = @"NSRecentDocumentsMenu";
// Mac "simple text" (TEXT + styl) data is not decoded here.
NSAttributedString *NSAttributedStringFromMacSimpleTextData(NSData *text, NSData *style) { return nil; }
// Private text-cell helpers of AppKit: no cell editing through them on this platform.
id _NSEditTextCell(void) { return nil; }
// _NSTextCellSize(cell, bounds): the size the text of a cell takes inside `bounds`. MAToolKit centres the LCD digits
// and every other segmented scrubber vertically with its height ((frame height - text height) / 2); the former
// answer of zero put the digits half a frame too low, outside the control.
// [INFERRED: the signature from MAToolKit's call (cell in rdi, an NSRect by value, an NSSize returned), the content
// from the cell sizes AppKit reports for text cells: the text laid out in the width of the bounds, one line of the
// cell's font at least, rounded up, plus the 2-point padding cell text has on both sides. To be checked on macOS.]
NSSize _NSTextCellSize(NSCell *cell, NSRect bounds)
{
    if (cell == nil) return NSZeroSize;
    NSAttributedString *text = [cell attributedStringValue];
    NSFont *font = [cell font];
    NSSize size = NSZeroSize;
    if ([text length] > 0) {
        size = [text boundingRectWithSize:NSMakeSize(MAX(bounds.size.width - 4, 0), 1.0e7)
                                  options:NSStringDrawingUsesLineFragmentOrigin].size;
        if (font == nil) font = [text attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
    }
    if (font != nil) size.height = MAX(size.height, [font defaultLineHeightForFont]);
    return NSMakeSize(MIN(ceil(size.width) + 4, MAX(bounds.size.width, 0)), ceil(size.height));
}

// ---- AppKit methods Logic 12 sends that this AppKit lacked (LogicBridge) ----
@interface NSHelpManager (LogicBridge)
- (BOOL) registerBooksInBundle: (NSBundle *) bundle;
@end
@implementation NSHelpManager (LogicBridge)
// Apple Help books cannot be shown here: none is registered.
- (BOOL) registerBooksInBundle: (NSBundle *) bundle { return NO; }
@end

// LogicBridge: the SF Symbols API (imageWithSystemSymbolName:…) is AppKit's own now (NSImage.m with
// NSImageSymbolGlyphs.m: substitute artwork from free icon sets); the nil-returning category that stood here hid it.

// LogicBridge: +[NSMenu _menusWithName:] (private AppKit): every menu in the application's menu tree whose nib name
// (NSName, e.g. "_NSWindowsMenu") matches. Built on cocotron's -_name.
@interface NSMenu (LBMenusWithName)
- (NSString *)_name;
@end
static void LBCollectMenus(NSMenu *menu, NSString *name, NSMutableArray *out)
{
    if (menu == nil) return;
    if ([[menu _name] isEqual:name]) [out addObject:menu];
    for (NSMenuItem *item in [menu itemArray])
        if ([item hasSubmenu]) LBCollectMenus([item submenu], name, out);
}
@implementation NSMenu (LBMenusWithName)
+ (NSArray *)_menusWithName:(NSString *)name
{
    NSMutableArray *out = [NSMutableArray array];
    if (name != nil) LBCollectMenus([NSApp mainMenu], name, out);
    return out;
}
@end

// LogicBridge: private AppKit methods that Logic sends (found by scanning Logic's selector references against every
// implemented selector in the guest images). Only methods whose behaviour follows from their public counterparts.
@interface NSObject (LBPrivateAppKit)
@end
@implementation NSObject (LBPrivateAppKit)
- (BOOL)_isRunningInIB { return NO; }                       // never inside Interface Builder
@end
@implementation NSDocumentController (LBPrivateAppKit)
- (void)_installOpenRecentMenus { }                          // recent-documents menu is not populated (no LS database)
@end
@implementation NSApplication (LBPrivateAppKit)
- (BOOL)_hasForceCapableTouchDevice { return NO; }
@end
@implementation NSWindow (LBPrivateAppKit)
- (NSWindow *)_parentWindow { return [self parentWindow]; }
- (NSView *)_borderView { return [[self contentView] superview]; }
- (void)_setDefaultKeyViewLoop { [self recalculateKeyViewLoop]; }
- (void)_setCursorForMouseLocation:(NSPoint)point { }
@end
@implementation NSView (LBPrivateAppKit)
- (NSClipView *)_clipViewAncestor
{
    for (NSView *v = [self superview]; v != nil; v = [v superview])
        if ([v isKindOfClass:[NSClipView class]]) return (NSClipView *)v;
    return nil;
}
- (BOOL)_isAncestorOfViewIdenticalTo:(NSView *)view { return view != nil && [view isDescendantOf:self]; }
- (NSFocusRingType)_effectiveFocusRingType { return [self focusRingType]; }
- (NSRect)_focusRingVisibleRect { return [self visibleRect]; }
- (NSView *)_focusRingClipAncestor { return nil; }
- (BOOL)_shouldShowFocusRingInView:(NSView *)view { return NO; }    // focus rings are not drawn by this AppKit
- (void)_setLastFocusRingView:(NSView *)view bleedRegion:(id)region { }
- (void)_startLiveResizeAsTopLevel { [self viewWillStartLiveResize]; }
- (void)_endLiveResizeAsTopLevel { [self viewDidEndLiveResize]; }
- (NSView *)_findLastViewInKeyViewLoopStartingAtView:(NSView *)start
{
    NSView *last = start, *next = [start nextKeyView];
    for (int guard = 0; next != nil && next != start && guard < 10000; guard++) { last = next; next = [next nextKeyView]; }
    return last;
}
@end
@implementation NSScrollView (LBPrivateAppKit)
- (void)_setHasHorizontalScroller:(BOOL)flag { [self setHasHorizontalScroller:flag]; }
@end
@implementation NSCell (LBPrivateAppKit)
- (void)_drawKeyboardFocusRingWithFrame:(NSRect)frame inView:(NSView *)view { }
- (NSAttributedString *)_unformattedAttributedStringValue:(BOOL)flag { return [self attributedStringValue]; }
@end
@implementation NSButtonCell (LBPrivateAppKit)
// The button type is not stored by this AppKit; it follows from what -setButtonType: configured.
- (NSButtonType)_buttonType
{
    NSInteger h = [self highlightsBy], s = [self showsStateBy];
    if (s == NSNoCellMask) {
        if (h == NSContentsCellMask) return NSMomentaryChangeButton;
        if (h & NSPushInCellMask) return NSMomentaryPushInButton;
        return NSMomentaryLightButton;
    }
    if (s == NSContentsCellMask) {
        if (h & NSPushInCellMask) return NSToggleButton;
        return [self image] == [NSImage imageNamed:@"NSRadioButton"] ? NSRadioButton : NSSwitchButton;
    }
    return (h & NSPushInCellMask) ? NSPushOnPushOffButton : NSOnOffButton;
}
@end
@implementation NSColor (LBPrivateAppKit)
// [INFERRED] private AppKit: the colour as a CGColor, under the name the caller uses (seen from the views of a
// Software Instrument track; only the catalog colours answered it here, any other colour raised "unrecognized
// selector" on every redraw).
- (CGColorRef)CGColorRef { return [self CGColor]; }
- (BOOL)_isWhite
{
    NSColor *c = [self colorUsingColorSpaceName:NSCalibratedWhiteColorSpace];
    return c != nil && [c whiteComponent] >= 1.0 && [c alphaComponent] >= 1.0;
}
@end

// LogicBridge: text-style fonts (macOS 10.11+). Sizes and weights are macOS's defaults for each NSFontTextStyle.
@implementation NSFont (LBTextStyles)
+ (NSFont *)preferredFontForTextStyle:(NSString *)style options:(NSDictionary *)options
{
    static NSDictionary *table;
    if (table == nil)
        table = [@{ NSFontTextStyleLargeTitle: @[@26, @NO], NSFontTextStyleTitle1: @[@22, @NO],
                    NSFontTextStyleTitle2: @[@17, @NO], NSFontTextStyleTitle3: @[@15, @NO],
                    NSFontTextStyleHeadline: @[@13, @YES], NSFontTextStyleSubheadline: @[@11, @NO],
                    NSFontTextStyleBody: @[@13, @NO], NSFontTextStyleCallout: @[@12, @NO],
                    NSFontTextStyleFootnote: @[@10, @NO], NSFontTextStyleCaption1: @[@10, @NO],
                    NSFontTextStyleCaption2: @[@10, @NO] } retain];
    NSArray *e = style ? table[style] : nil;
    CGFloat size = e ? [e[0] doubleValue] : 13.0;
    return (e && [e[1] boolValue]) ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
}
@end
@implementation NSFontDescriptor (LBTextStyles)
+ (NSFontDescriptor *)preferredFontDescriptorForTextStyle:(NSString *)style options:(NSDictionary *)options
{ return [[NSFont preferredFontForTextStyle:style options:options] fontDescriptor]; }
@end
// LogicBridge: cocotron's MacWorkspace leaves -runningApplications unimplemented. Other processes are not visible
// from here; the list holds this application.
@interface MacWorkspace : NSWorkspace
@end
@implementation MacWorkspace (LBRunningApps)
- (NSArray *)runningApplications
{
    Class ra = NSClassFromString(@"NSRunningApplication");
    id me = [ra respondsToSelector:@selector(currentApplication)] ? [ra currentApplication] : nil;
    return me ? @[me] : @[];
}
@end

// LogicBridge diagnostic (LB_TRACE_THROW=1): report every Objective-C exception where it is thrown, with the guest stack.
extern void lb_dump_guest_stack(const char *label);
// The call chain by frame pointers ("LB_BT[n]=Image+0xoffset symbol"): exact for code that keeps frame pointers, which
// Logic and the guest frameworks do. lb_dump_guest_stack scans the stack instead and also lists stale addresses.
#include <dlfcn.h>
static void LBBacktrace(void)
{
    void **frame = __builtin_frame_address(0);
    for (int i = 0; i < 48 && frame != NULL; i++) {
        void *ret = frame[1];
        if (ret == NULL) break;
        Dl_info info;
        if (dladdr(ret, &info) && info.dli_fname != NULL) {
            const char *slash = strrchr(info.dli_fname, '/'), *back = strrchr(info.dli_fname, '\\'); if (back > slash) slash = back;
            fprintf(stderr, "LB_BT[%d]=%s+0x%lX %s\n", i, slash ? slash + 1 : info.dli_fname,
                    (unsigned long)((char *)ret - (char *)info.dli_fbase), info.dli_sname ? info.dli_sname : "");
        } else {
            fprintf(stderr, "LB_BT[%d]=%p\n", i, ret);
        }
        void **next = frame[0];
        if (next <= frame || (char *)next - (char *)frame > (1 << 20)) break;
        frame = next;
    }
}
extern id (*objc_setExceptionPreprocessor(id (*fn)(id)))(id);
static id LBTraceThrow(id exception)
{
    static __thread int busy;
    if (!busy) {
        busy = 1;
        const char *name = "?", *reason = "";
        if ([exception isKindOfClass:[NSException class]]) {
            name = [[exception name] UTF8String] ?: "?";
            reason = [[exception reason] UTF8String] ?: "";
        }
        fprintf(stderr, "LB_THROW %s: %s\n", name, reason);
        LBBacktrace();
        lb_dump_guest_stack("objc_exception_throw");
        busy = 0;
    }
    return exception;
}
__attribute__((constructor)) static void LBInstallThrowTrace(void)
{
    if (getenv("LB_TRACE_THROW") != NULL) objc_setExceptionPreprocessor(LBTraceThrow);
}


// ---- LogicBridge: native Windows menus ----
// The application's main menu is shown as a Win32 menu bar in the non-client area of its main windows (under the
// title bar, above the content), and contextual menus as Win32 pop-up menus. The native menus are built from the
// NSMenus and nothing else: titles, submenus, separators, key equivalents (as text), enabled and checked state. A
// menu is refreshed from its NSMenu when Windows is about to open it (-menuNeedsUpdate:, -update for validation),
// and a chosen item goes through -[NSMenu performActionForItemAtIndex:], so targets, actions, validation and dynamic
// contents stay Logic's. LB_INWINDOW_MENU=1 brings back the bar drawn inside the window.
extern uint64_t lbws_menu_create(uint32_t bar);
extern void lbws_menu_reset(uint64_t menu);
extern void lbws_menu_destroy(uint64_t menu);
extern void lbws_menu_append(uint64_t menu, uint32_t ident, uint32_t flags, const char *utf8, uint64_t submenu);
extern void lbws_menu_image(uint64_t menu, const uint32_t *pixels, uint32_t width, uint32_t height) __attribute__((weak_import)); // (of the entry appended last; premultiplied BGRA, device pixels)
extern void lbws_window_set_menu(uint64_t window, uint64_t menu);
extern uint32_t lbws_menu_popup(uint64_t window, uint64_t menu, double sx, double sy);
extern void lbws_menu_ready(void);
extern void lbws_menu_search(uint32_t on);
extern void lbws_menu_search_text(char *utf8, uint32_t size);
extern uint32_t lbws_menu_popup_more(uint64_t menu); // (as lbws_menu_popup: the chosen entry, 0, or 0xFFFFFFFF when the search text changed)
extern void lbws_mouse_location(double *x, double *y);
extern void (*LBHostMenuEventHandler)(uint32_t type, uint64_t menu, uint32_t ident);
extern NSMenuItem *(*LBNativeTrackContextMenu)(NSMenu *menu, NSWindow *window);
extern uint32_t lbws_menu_tracking(void);
@interface NSMenu (LBUpdateWithoutSubmenus)
- (void) _updateWithoutSubmenus;
@end
@interface NSWindow (LBHasMainMenu)
- (BOOL) hasMainMenu;
@end
@interface Win32Window (LBHostHandle)
- (uint64_t) lb_hostHandle;
@end

static NSMapTable *LBNativeHandleByMenu;   // NSMenu (weak) -> NSNumber (HMENU)
static NSMapTable *LBMenuByNativeHandle;   // NSNumber -> NSMenu (weak)
static NSMapTable *LBItemByIdent;          // NSNumber -> NSMenuItem (weak)
static NSMapTable *LBIdentByItem;          // NSMenuItem (weak) -> NSNumber
static uint64_t LBNativeBar;
static BOOL LBNativeMenuSyncPending;

BOOL LBNativeMenusEnabled(void) {
    static int enabled = -1;
    if (enabled < 0)
        enabled = getenv("LB_INWINDOW_MENU") == NULL;
    return enabled;
}

static void LBNativeMenuTables(void) {
    if (LBNativeHandleByMenu != nil)
        return;
    LBNativeHandleByMenu = [[NSMapTable weakToStrongObjectsMapTable] retain];
    LBMenuByNativeHandle = [[NSMapTable strongToWeakObjectsMapTable] retain];
    LBItemByIdent = [[NSMapTable strongToWeakObjectsMapTable] retain];
    LBIdentByItem = [[NSMapTable weakToStrongObjectsMapTable] retain];
}

// The Windows menu of an NSMenu goes with it (R581: before, each project left the 18 of its menu bar behind, each contextual menu its own; Windows
// gives a program 10,000). Not at once: a bar or a menu that is on the screen may still name it until the next sync.
static NSMutableDictionary *LBAllMenus;    // NSNumber (HMENU) -> NSNumber (when its NSMenu was first seen gone, 0 while it is there)

static void LBDestroyOldMenus(void) {
    static NSTimeInterval last;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (LBAllMenus == nil || now - last < 2 || lbws_menu_tracking())
        return;
    last = now;
    for (NSNumber *handle in [LBAllMenus allKeys]) {
        if ([LBMenuByNativeHandle objectForKey: handle] != nil)
            continue;
        double gone = [[LBAllMenus objectForKey: handle] doubleValue];
        if (gone == 0) {
            [LBAllMenus setObject: [NSNumber numberWithDouble: now] forKey: handle];
        } else if (now - gone > 3) {
            // (Windows destroys submenus with their menu; each of them has its own NSMenu here, so they are taken out first)
            lbws_menu_reset([handle unsignedLongLongValue]);
            lbws_menu_destroy([handle unsignedLongLongValue]);
            [LBMenuByNativeHandle removeObjectForKey: handle];
            [LBAllMenus removeObjectForKey: handle];
        }
    }
}

static uint64_t LBNativeHandleForMenu(NSMenu *menu, BOOL bar) {
    LBNativeMenuTables();
    LBDestroyOldMenus();
    NSNumber *known = [LBNativeHandleByMenu objectForKey: menu];
    if (known != nil)
        return [known unsignedLongLongValue];
    uint64_t handle = lbws_menu_create(bar ? 1 : 0);
    if (handle == 0)
        return 0;
    NSNumber *number = [NSNumber numberWithUnsignedLongLong: handle];
    [LBNativeHandleByMenu setObject: number forKey: menu];
    [LBMenuByNativeHandle setObject: menu forKey: number];
    if (LBAllMenus == nil)
        LBAllMenus = [[NSMutableDictionary alloc] init];
    [LBAllMenus setObject: [NSNumber numberWithDouble: 0] forKey: number];
    return handle;
}

static uint32_t LBIdentForItem(NSMenuItem *item) {
    static uint32_t next = 1000;
    NSNumber *known = [LBIdentByItem objectForKey: item];
    if (known != nil)
        return [known unsignedIntValue];
    NSNumber *number = [NSNumber numberWithUnsignedInt: ++next];
    [LBIdentByItem setObject: number forKey: item];
    [LBItemByIdent setObject: item forKey: number];
    return next;
}

extern __attribute__((visibility("hidden"))) NSString *LBKeyWord(NSString *english); // NSTextFieldCell.m
// The key equivalent as Windows shows it. Command is the Ctrl key on this port (as the keyboard mapping has it);
// the Mac's Control key is the Windows key (as the host maps it).
__attribute__((visibility("hidden"))) NSString *LBKeyEquivalentText(NSMenuItem *item) {
    NSString *key = [item keyEquivalent];
    if ([key length] == 0)
        return nil;
    NSUInteger flags = [item keyEquivalentModifierMask];
    unichar c = [key characterAtIndex: 0];
    NSMutableString *text = [NSMutableString string];
    if (flags & NSControlKeyMask) [text appendString: @"Win+"];
    if (flags & NSCommandKeyMask) [text appendString: LBKeyWord(@"Ctrl+")];
    if (flags & NSAlternateKeyMask) [text appendString: @"Alt+"];
    if ((flags & NSShiftKeyMask) || (c >= 'A' && c <= 'Z')) [text appendString: LBKeyWord(@"Shift+")];
    NSString *name = nil;
    switch (c) {
    case '\r': case 0x03: name = @"Enter"; break;
    case '\t': name = @"Tab"; break;
    case ' ': name = @"Space"; break;
    case 0x1b: name = @"Esc"; break;
    case 0x08: case 0x7f: name = @"Backspace"; break;
    case NSDeleteFunctionKey: name = @"Del"; break;
    case NSUpArrowFunctionKey: name = @"Up"; break;
    case NSDownArrowFunctionKey: name = @"Down"; break;
    case NSLeftArrowFunctionKey: name = @"Left"; break;
    case NSRightArrowFunctionKey: name = @"Right"; break;
    case NSHomeFunctionKey: name = @"Home"; break;
    case NSEndFunctionKey: name = @"End"; break;
    case NSPageUpFunctionKey: name = @"PgUp"; break;
    case NSPageDownFunctionKey: name = @"PgDn"; break;
    default:
        if (c >= NSF1FunctionKey && c <= NSF35FunctionKey)
            name = [NSString stringWithFormat: @"F%d", (int) (c - NSF1FunctionKey + 1)];
        else if (c < 0x20 || (c >= 0xF700 && c <= 0xF8FF))
            return nil;
        else
            name = [[NSString stringWithCharacters: &c length: 1] uppercaseString];
    }
    [text appendString: LBKeyWord(name)];
    return text;
}

// Whether an item that opens a submenu can be chosen itself, as on macOS: it has an action of its own and stands for something. Logic gives every
// entry of its pop-up menus an action and a dictionary of values; a plug-in's name carries the plug-in in it (Logic then takes the format that fits
// the channel strip), a folder like "Dynamics" only zeros. A folder goes on opening at a click, as Windows menus do.
static BOOL LBSubmenuItemIsChoice(NSMenuItem *item) {
    SEL action = [item action];
    if (action == NULL || action == @selector(submenuAction:) || ![item isEnabled])
        return NO;
    id object = [item representedObject];
    if (![object isKindOfClass: [NSDictionary class]])
        return NO;
    for (NSString *key in [NSArray arrayWithObjects: @"UserPtr", @"UserValue", @"UserValue2", nil]) {
        id value = [object objectForKey: key];
        if ([value respondsToSelector: @selector(longLongValue)] ? [value longLongValue] != 0
                : [value respondsToSelector: @selector(pointerValue)] && strcmp([value objCType], @encode(void *)) == 0 && [value pointerValue] != NULL)
            return YES;
    }
    return NO;
}

// Logic's plug-in menus begin with an entry that is only a search field; what is typed there makes Logic build the entries below it anew. A Windows
// menu cannot hold a field, so its first line shows the text, and what is typed while the menu is open goes to Logic's field (R583).
static NSMenu *LBSearchedMenu;   // while it is open
static NSString *LBSearchedText;
static NSSearchField *LBSearchFieldIn(NSView *view) {
    if ([view isKindOfClass: objc_getClass("NSSearchField")])
        return (NSSearchField *) view;
    for (NSView *below in [view subviews]) {
        NSSearchField *field = LBSearchFieldIn(below);
        if (field != nil)
            return field;
    }
    return nil;
}
static NSSearchField *LBSearchFieldOfMenu(NSMenu *menu) {
    NSMenuItem *first = [menu numberOfItems] > 0 ? [menu itemAtIndex: 0] : nil;
    NSSearchField *field = first != nil && [first view] != nil ? LBSearchFieldIn([first view]) : nil;
    return field != nil && [[field delegate] respondsToSelector: @selector(controlTextDidChange:)] ? field : nil;
}
static NSString *LBSearchWord(void) { // what an empty search field says by itself on macOS
    static const char *const words[][2] = {{"de", "Suchen"}, {"fr", "Rechercher"}, {"es", "Buscar"}, {"it", "Cerca"}, {"pt", "Buscar"}, {"ja", "\u691C\u7D22"},
                                           {"ko", "\uAC80\uC0C9"}, {"zh_TW", "\u641C\u5C0B"}, {"zh-Hant", "\u641C\u5C0B"}, {"zh", "\u641C\u7D22"}};
    NSArray *running = [[NSBundle mainBundle] preferredLocalizations];
    const char *language = [running count] > 0 ? [[running objectAtIndex: 0] UTF8String] : NULL;
    for (size_t i = 0; language != NULL && i < sizeof words / sizeof words[0]; i++)
        if (strncmp(language, words[i][0], strlen(words[i][0])) == 0)
            return [NSString stringWithUTF8String: words[i][1]];
    return @"Search";
}
static void LBAppendSearchLine(uint64_t handle, NSSearchField *field) {
    BOOL typed = [LBSearchedText length] > 0;
    NSString *text = typed ? [LBSearchedText stringByAppendingString: @"\u258F"] : nil;
    if (text == nil) {
        text = [[field cell] respondsToSelector: @selector(placeholderString)] ? [[field cell] placeholderString] : nil;
        if ([text length] == 0)
            text = LBSearchWord();
    }
    text = [@"\U0001F50D\uFE0E  " stringByAppendingString: [text stringByReplacingOccurrencesOfString: @"&" withString: @"&&"]];
    lbws_menu_append(handle, 0xFFFE, typed ? 0 : 2, [text UTF8String], 0);
    lbws_menu_append(handle, 0, 1, NULL, 0);
}

// The picture of an entry, as macOS shows it before the title: a template in the colour of the text, paler when the entry cannot be chosen.
// Windows shows the picture in place of the check mark: where a menu has both, each picture brings a column for the mark (marked), with the
// mark of this entry's state.
static void LBAppendMenuImage(uint64_t handle, NSImage *image, BOOL disabled, BOOL marked, NSInteger state) {
    NSSize size = [image size];
    CGFloat column = marked ? 17 : 0;
    size.width += column;
    CGFloat scale = [[NSScreen mainScreen] backingScaleFactor];
    double width = ceil(size.width * scale), height = ceil(size.height * scale);
    if (lbws_menu_image == NULL || !(width >= 1 && height >= 1 && width <= 512 && height <= 512))
        return;
    size_t row = (size_t) width * 4;
    NSMutableData *pixels = [NSMutableData dataWithLength: row * (size_t) height];
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate([pixels mutableBytes], width, height, 8, row, colorSpace, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    if (context == NULL) {
        CGColorSpaceRelease(colorSpace);
        return;
    }
    CGContextScaleCTM(context, scale, scale);
    NSRect all = NSMakeRect(column, 0, size.width - column, size.height);
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext: [NSGraphicsContext graphicsContextWithGraphicsPort: context flipped: NO]];
    [image drawInRect: all fromRect: NSZeroRect operation: NSCompositeSourceOver fraction: 1.0];
    [NSGraphicsContext restoreGraphicsState];
    CGContextFlush(context);
    CGContextRelease(context);
    uint8_t *byte = [pixels mutableBytes];
    BOOL mask = [image isTemplate];
    for (size_t n = row * (size_t) height; n > 0; n -= 4, byte += 4) {
        if (mask)
            byte[0] = byte[1] = byte[2] = byte[3]; // (white, premultiplied: the menus are dark)
    }
    if (marked && state != NSOffState) {
        CGFloat middle = size.height / 2;
        context = CGBitmapContextCreate([pixels mutableBytes], width, height, 8, row, colorSpace, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
        if (context != NULL) {
            CGContextScaleCTM(context, scale, scale);
            CGContextSetRGBStrokeColor(context, 1, 1, 1, 1);
            CGContextSetLineWidth(context, 1.1);
            CGContextMoveToPoint(context, 1.5, state == NSOnState ? middle - 0.5 : middle);
            if (state == NSOnState)
                CGContextAddLineToPoint(context, 4.5, middle - 3.5);
            CGContextAddLineToPoint(context, state == NSOnState ? 11 : 9.5, state == NSOnState ? middle + 3.5 : middle);
            CGContextStrokePath(context);
            CGContextFlush(context);
            CGContextRelease(context);
        }
    }
    CGColorSpaceRelease(colorSpace);
    byte = [pixels mutableBytes];
    for (size_t n = row * (size_t) height; n > 0; n -= 4, byte += 4) {
        if (disabled)
            for (int c = 0; c < 4; c++)
                byte[c] = byte[c] * 2 / 5;
    }
    lbws_menu_image(handle, [pixels bytes], width, height);
}

// Fills the native menu from the NSMenu as it is now. deep 1 updates and fills the submenus too (a pop-up tracked
// while the main thread waits cannot be refreshed submenu by submenu); deep 2 fills them as they are, without
// asking anyone (the menu bar: every submenu is refreshed again when it opens, this is what shows if the
// application does not answer in time).
static void LBFillNativeMenu(NSMenu *menu, uint64_t handle, BOOL bar, int deep) {
    lbws_menu_reset(handle);
    static int traced = -1;
    if (traced < 0) traced = getenv("LB_TRACE_MENU_ITEMS") != NULL;
    BOOL marked = NO;
    for (NSMenuItem *item in bar ? nil : [menu itemArray])
        marked |= ![item isHidden] && [item image] != nil && [item state] != NSOffState;
    for (NSMenuItem *item in [menu itemArray]) {
        if (traced && !bar && ![item isHidden] && ([item image] || [[item attributedTitle] length] || [item indentationLevel] || [item view] || [item state] == NSMixedState || [[item subtitle] length] || [item isSectionHeader] || [[item toolTip] length]))
            NSLog(@"LB_MENUITEM \"%@\" / \"%@\" image=%@ text=%@ indent=%ld view=%@ state=%ld subtitle=%@ header=%d tip=%@ key=%@", [menu title], [item title], [item image] ? NSStringFromSize([[item image] size]) : nil,
                  [[item attributedTitle] length] ? [[item attributedTitle] description] : nil, (long) [item indentationLevel], [item view], (long) [item state], [item subtitle], [item isSectionHeader], [item toolTip], [item keyEquivalent]);
        if ([item isHidden])
            continue;
        // An alternate item replaces its predecessor while its modifier keys are held; without them it is not shown.
        if ([item respondsToSelector: @selector(isAlternate)] && [item isAlternate])
            continue;
        if ([item isSeparatorItem]) {
            if (!bar)
                lbws_menu_append(handle, 0, 1, NULL, 0);
            continue;
        }
        NSString *title = [item title] ?: @"";
        // An item that is only a view (Logic's plug-in menus begin with a search field): a Windows menu has no place for it, and it was an
        // empty line there.
        if ([title length] == 0 && [item view] != nil && [item submenu] == nil) {
            if (menu == LBSearchedMenu && item == [menu itemAtIndex: 0])
                LBAppendSearchLine(handle, LBSearchFieldIn([item view]));
            continue;
        }
        // The first item of the main menu is the application menu; macOS shows it under the application's name
        // whatever the item's own title is.
        if (bar && item == [menu itemAtIndex: 0]) {
            NSString *name = [[NSBundle mainBundle] objectForInfoDictionaryKey: @"CFBundleName"];
            if ([name length] == 0)
                name = [[NSProcessInfo processInfo] processName];
            if ([name length] > 0)
                title = name;
        }
        // "&" starts an access key in a Win32 menu title.
        title = [title stringByReplacingOccurrencesOfString: @"&" withString: @"&&"];
        uint32_t flags = 0;
        uint64_t sub = 0;
        NSMenu *submenu = [item submenu];
        if (submenu != nil) {
            sub = LBNativeHandleForMenu(submenu, NO);
            flags |= 8;
            if (!bar && LBSubmenuItemIsChoice(item))
                flags |= 16;
            if (deep && sub != 0) {
                if (deep == 1)
                    [submenu _updateWithoutSubmenus];
                LBFillNativeMenu(submenu, sub, NO, deep);
            }
        } else if (!bar) {
            NSString *keys = LBKeyEquivalentText(item);
            if (keys != nil)
                title = [NSString stringWithFormat: @"%@\t%@", title, keys];
        }
        // An item with a submenu needs no action of its own to be enabled (Logic makes Import, Export and Bounce without one, and they were
        // grey): only a menu that does not enable its items itself says so.
        if (![item isEnabled] && !bar && (submenu == nil || ![menu autoenablesItems]))
            flags |= 2;
        if ([item state] == NSOnState)
            flags |= 4;
        lbws_menu_append(handle, LBIdentForItem(item), flags, [title UTF8String], sub);
        if (!bar && [item image] != nil)
            LBAppendMenuImage(handle, [item image], (flags & 2) != 0, marked, [item state]);
    }
}

static void LBNativeMenuSync(void *unused) {
    LBNativeMenuSyncPending = NO;
    if (!LBNativeMenusEnabled())
        return;
    // Not under the user's hands: while Windows tracks a menu, the bar is brought up to date afterwards.
    if (lbws_menu_tracking()) {
        LBNativeMenuSyncPending = YES;
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), NULL, LBNativeMenuSync);
        return;
    }
    NSMenu *mainMenu = [NSApp mainMenu];
    if (mainMenu == nil || [mainMenu numberOfItems] == 0)
        return;
    LBNativeMenuTables();
    // R583: a change of any entry of the bar came here (its state, a title set to what it is), and each time the bar and all menus below it
    // were written anew, while a window could be taking the bar over at that moment and get half of it. Now it is written only when it looks
    // different, and into the other one of two bars, so that nobody reads the one that is being written.
    static NSString *shown;
    static uint64_t bars[2];
    static unsigned turn, asked;
    NSMutableString *looks = [NSMutableString stringWithFormat: @"%p", mainMenu];
    for (NSMenuItem *item in [mainMenu itemArray])
        [looks appendFormat: @"|%p %p %d%d %@", item, [item submenu], [item isHidden], (int) [item state], [item title]];
    asked++;
    if (LBNativeBar == 0 || ![looks isEqualToString: shown]) {
        turn ^= 1;
        if (bars[turn] == 0)
            bars[turn] = lbws_menu_create(1);
        if (bars[turn] == 0)
            return;
        if (getenv("LB_TRACE_MENU") != NULL)
            fprintf(stderr, "LB_MENUBAR written, asked %u times: %s\n", asked, [[looks stringByReplacingOccurrencesOfString: @"\n" withString: @" "] UTF8String]);
        asked = 0;
        LBNativeBar = bars[turn];
        [LBMenuByNativeHandle setObject: mainMenu forKey: [NSNumber numberWithUnsignedLongLong: LBNativeBar]];
        LBFillNativeMenu(mainMenu, LBNativeBar, YES, 2);
        [shown release];
        shown = [looks copy];
    }
    for (NSWindow *window in [NSApp windows]) {
        id platform = [window platformWindow];
        if (![platform isKindOfClass: [Win32Window class]] || ![(Win32Window *) platform isMapped])
            continue;
        if (![window respondsToSelector: @selector(hasMainMenu)] || ![window hasMainMenu])
            continue;
        // A palette that floats above the documents (Logic's keyboard) has no menu bar, as in any Windows program: it is as wide as what it
        // shows, and a menu that needs two lines there took the place of the palette's own controls.
        if ([window level] >= NSFloatingWindowLevel)
            continue;
        uint64_t host = [(Win32Window *) platform lb_hostHandle];
        if (host != 0)
            lbws_window_set_menu(host, LBNativeBar);
    }
}

static void LBNativeMenuSyncSoon(void) {
    if (LBNativeMenuSyncPending || !LBNativeMenusEnabled())
        return;
    LBNativeMenuSyncPending = YES;
    dispatch_async_f(dispatch_get_main_queue(), NULL, LBNativeMenuSync);
}

// Files that Windows drags over the windows (host: runtime/lb_drop.hpp). The event is a menu command with this handle.
#define LB_DROP_MARK 0x4C4244524F50ull
typedef struct { uint32_t phase, window, serial, files; double x, y; } LBDropStep;
@interface NSWindow (LBWindowsDrag)
+ (NSDragOperation) _lbWindowsDrag: (NSInteger) phase of: (NSArray *) paths over: (NSWindow *) window at: (NSPoint) screenPoint;
@end
// The event arrives in the callback of the run loop source that wakes the application for its window events. That source does not run
// again within its own callback: a dialog opened there never got an event (R552). So what can open one runs from a timer of its own.
static void LBRunFromLoop(void (*work)(CFRunLoopTimerRef timer, void *info), uint32_t number) {
    CFRunLoopTimerContext context = {0, (void *) (uintptr_t) number, NULL, NULL, NULL};
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent(), 0, 0, 0, work, &context);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    CFRelease(timer);
}

// Files that a second start of the program hands over (host: runtime/lb_drop.hpp, step 6): opened as by the Finder. Behind a question that is
// still open they wait.
static void LBOpenHanded(NSArray *paths) {
    if ([NSApp modalWindow] != nil) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ LBOpenHanded(paths); });
        return;
    }
    id delegate = [NSApp delegate];
    if ([delegate respondsToSelector: @selector(application:openURLs:)]) {
        NSMutableArray *urls = [NSMutableArray array];
        for (NSString *path in paths)
            [urls addObject: [NSURL fileURLWithPath: path]];
        [delegate application: NSApp openURLs: urls];
    } else if ([delegate respondsToSelector: @selector(application:openFiles:)])
        [delegate application: NSApp openFiles: paths];
    else if ([delegate respondsToSelector: @selector(application:openFile:)])
        for (NSString *path in paths)
            [delegate application: NSApp openFile: path];
}
static void LBWindowsDropEvent(CFRunLoopTimerRef timer, void *info) {
    static uint32_t (*next)(LBDropStep *), (*pathsOf)(char *, uint32_t);
    static void (*answer)(uint32_t, uint32_t);
    static BOOL looked;
    if (!looked) {
        looked = YES;
        next = (uint32_t (*)(LBDropStep *)) dlsym(RTLD_DEFAULT, "lbws_drop_next");
        pathsOf = (uint32_t (*)(char *, uint32_t)) dlsym(RTLD_DEFAULT, "lbws_drop_paths");
        answer = (void (*)(uint32_t, uint32_t)) dlsym(RTLD_DEFAULT, "lbws_drop_answer");
    }
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    LBDropStep step;
    while (next != NULL && pathsOf != NULL && answer != NULL && next(&step)) {
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        NSArray *paths = nil;
        static uint32_t last;
        if (step.phase == 6 || (step.phase == 1 && step.serial != last)) {
            if (step.phase == 1)
                last = step.serial;
            uint32_t size = pathsOf(NULL, 0);
            char *text = malloc(size);
            if (text != NULL) {
                pathsOf(text, size);
                paths = [[NSString stringWithUTF8String: text] componentsSeparatedByString: @"\n"];
                free(text);
            }
        }
        if (step.phase == 6) {
            fprintf(stderr, "LB_DROP opens %lu files\n", (unsigned long) [paths count]);
            LBOpenHanded(paths);
            continue;
        }
        NSPoint point = NSMakePoint(step.x, CGDisplayBounds(CGMainDisplayID()).size.height - step.y);
        NSWindow *window = [NSApp windowWithWindowNumber: step.window];
        NSDragOperation operation = [NSWindow _lbWindowsDrag: step.phase of: paths over: window at: point];
        if (step.phase < 3)
            answer(step.serial, (uint32_t) operation);
        if (getenv("LB_TRACE_DROP") != NULL)
            fprintf(stderr, "LB_DROP step %u window %u at %.0f %.0f operation %lu, %.1f ms\n", step.phase, step.window, point.x, point.y,
                    (unsigned long) operation, (CFAbsoluteTimeGetCurrent() - began) * 1000.0);
    }
    [pool drain];
}

static void LBNativeMenuCommand(CFRunLoopTimerRef timer, void *info) {
    uint32_t ident = (uint32_t) (uintptr_t) info;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMenuItem *item = [LBItemByIdent objectForKey: [NSNumber numberWithUnsignedInt: ident]];
    if (getenv("LB_TRACE_MENU") != NULL)
        fprintf(stderr, "LB_MENU command %u \"%s\" action=%s\n", ident, [[item title] UTF8String] ?: "(gone)", sel_getName([item action]) ?: "");
    NSMenu *owner = [item menu];
    NSInteger index = owner != nil ? [owner indexOfItem: item] : NSNotFound;
    if (index != NSNotFound)
        [owner performActionForItemAtIndex: index];
    [pool drain];
}

static void LBNativeMenuEvent(uint32_t type, uint64_t handle, uint32_t ident) {
    if (type == 15 && handle == LB_DROP_MARK) {
        LBRunFromLoop(LBWindowsDropEvent, 0);
        return;
    }
    LBNativeMenuTables();
    if (type == 14) { // about to open: refresh from the NSMenu, then let the host show it
        NSMenu *menu = [LBMenuByNativeHandle objectForKey: [NSNumber numberWithUnsignedLongLong: handle]];
        @try {
            if (menu != nil && handle != LBNativeBar) {
                // The delegate's -menuNeedsUpdate: and the validation of this menu's own items, as when AppKit
                // shows a menu itself; its submenus follow when they open.
                CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
                [menu _updateWithoutSubmenus];
                CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
                LBFillNativeMenu(menu, handle, NO, 0);
                if (getenv("LB_TRACE_MENU") != NULL)
                    fprintf(stderr, "LB_MENU open \"%s\" items=%d update=%.0f ms fill=%.0f ms\n", [[menu title] UTF8String] ?: "",
                        (int) [menu numberOfItems], (t1 - t0) * 1000.0, (CFAbsoluteTimeGetCurrent() - t1) * 1000.0);
            }
        } @finally {
            lbws_menu_ready();
        }
    } else if (type == 15) {
        LBRunFromLoop(LBNativeMenuCommand, ident);
    }
}

// A contextual menu, tracked by Windows at the pointer; answers the chosen item or nil.
static NSMenuItem *LBNativeTrackContext(NSMenu *menu, NSWindow *window) {
    if (!LBNativeMenusEnabled())
        return (NSMenuItem *) [NSNull null];
    id platform = [window platformWindow];
    if (![platform isKindOfClass: [Win32Window class]])
        return (NSMenuItem *) [NSNull null];
    uint64_t handle = LBNativeHandleForMenu(menu, NO);
    uint64_t host = [(Win32Window *) platform lb_hostHandle];
    if (handle == 0 || host == 0)
        return (NSMenuItem *) [NSNull null];
    NSSearchField *field = LBSearchFieldOfMenu(menu);
    NSMenu *searched = LBSearchedMenu; NSString *before = LBSearchedText;
    LBSearchedMenu = field != nil ? menu : nil; LBSearchedText = nil;
    LBFillNativeMenu(menu, handle, NO, 1);
    double x = 0, y = 0;
    lbws_mouse_location(&x, &y);
    if (field != nil)
        lbws_menu_search(1);
    uint32_t ident = lbws_menu_popup(host, handle, x, y);
    while (ident == 0xFFFFFFFF && field != nil) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        char text[512];
        lbws_menu_search_text(text, sizeof text);
        [LBSearchedText release];
        LBSearchedText = [[NSString alloc] initWithUTF8String: text];
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        [field setStringValue: LBSearchedText ?: @""];
        [[field delegate] controlTextDidChange: [(Class) objc_getClass("NSNotification") notificationWithName: NSControlTextDidChangeNotification object: field]];
        LBFillNativeMenu(menu, handle, NO, 1);
        if (getenv("LB_TRACE_MENU") != NULL)
            fprintf(stderr, "LB_MENU search \"%s\" items=%d %.0f ms\n", text, (int) [menu numberOfItems], (CFAbsoluteTimeGetCurrent() - t0) * 1000.0);
        [pool drain];
        ident = lbws_menu_popup_more(handle);
    }
    [LBSearchedText release];
    LBSearchedMenu = searched; LBSearchedText = before;
    return ident != 0 ? [LBItemByIdent objectForKey: [NSNumber numberWithUnsignedInt: ident]] : nil;
}

static void LBNativeMenuChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    NSMenu *menu = (NSMenu *) object;
    // The bar shows the main menu's own items; what is inside a submenu is read when it opens.
    if (menu == [NSApp mainMenu])
        LBNativeMenuSyncSoon();
}

__attribute__((constructor)) static void LBInstallNativeMenus(void) {
    if (!LBNativeMenusEnabled())
        return;
    LBHostMenuEventHandler = LBNativeMenuEvent;
    LBNativeTrackContextMenu = LBNativeTrackContext;
    CFNotificationCenterRef center = CFNotificationCenterGetLocalCenter();
    CFNotificationCenterAddObserver(center, NULL, LBNativeMenuChanged, CFSTR("NSMenuDidAddItemNotification"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, NULL, LBNativeMenuChanged, CFSTR("NSMenuDidRemoveItemNotification"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, NULL, LBNativeMenuChanged, CFSTR("NSMenuDidChangeItemNotification"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}

// LogicBridge diagnostic (LB_TRACE_MSG="Class.selector,Class.selector2:,..."): logs every time one of the named
// instance methods runs, with the receiver and up to four pointer-sized arguments and the returned value. Only for
// methods whose arguments and result are objects, pointers or integers. Classes that are not loaded yet are retried
// twice a second, so methods of frameworks loaded later can be named too.
#include <objc/runtime.h>
static NSMutableArray *LBTraceMsgPending;
// One C function per traced method (block IMPs need libobjc-trampolines.dylib, which this prefix does not have).
#define LB_TRACE_SLOTS 16
static struct { IMP original; const char *cls; const char *sel; int objectArgument; int objectResult; } LBTraceSlots[LB_TRACE_SLOTS];
static int LBTraceSlotCount;
// Seconds since the process started (approximately: since this image was first asked), for LB_TRACE_MSG lines.
static CFAbsoluteTime LBTraceStartTime(void) {
    static CFAbsoluteTime start;
    if (start == 0) {
        const char *s = getenv("LB_PROCESS_START");
        start = s != NULL ? atof(s) : CFAbsoluteTimeGetCurrent();
    }
    return start;
}
// (The numbers are passed on as well: points, sizes and rectangles' neighbours; without them a traced -scrollToPoint: got garbage.)
static void *LBTraceCall(int slot, void *caller, id self, SEL sel, void *a, void *b, void *c, void *d, double x, double y, double z, double w)
{
    Dl_info from; const char *image = "?"; unsigned long long offset = 0;
    if (caller != NULL && dladdr(caller, &from) != 0 && from.dli_fname != NULL) {
        const char *slash = strrchr(from.dli_fname, '/'), *back = strrchr(from.dli_fname, '\\');
        image = slash > back ? slash + 1 : back != NULL ? back + 1 : from.dli_fname;
        offset = (unsigned long long)((uintptr_t)caller - (uintptr_t)from.dli_fbase);
    }
    fprintf(stderr, "LB_MSG > -[%s %s] self=%p(%s) args=%p %p %p %p (%g %g %g %g) from=%s+0x%llx t=%.2f\n", LBTraceSlots[slot].cls, LBTraceSlots[slot].sel, self,
            object_getClassName(self), a, b, c, d, x, y, z, w, image, offset, CFAbsoluteTimeGetCurrent() - LBTraceStartTime());
    static int stack = -1; // LB_TRACE_MSG_STACK=<frames>: who called, from the inside out
    if (stack < 0) stack = getenv("LB_TRACE_MSG_STACK") != NULL ? atoi(getenv("LB_TRACE_MSG_STACK")) : 0;
    if (stack > 0) {
        void *at[34];
        int n = 0;
        for (uintptr_t *frame = __builtin_frame_address(0), *next; frame != NULL && n < 34 && n < stack + 2; frame = next) {
            next = (uintptr_t *) frame[0];
            at[n++] = (void *) frame[1];
            if (next <= frame || (uintptr_t) next - (uintptr_t) frame > 1u << 20 || ((uintptr_t) next & 7) != 0)
                break;
        }
        fprintf(stderr, "LB_MSG   by");
        for (int i = 2; i < n; i++) {
            const char *name = "?"; offset = 0;
            if (dladdr(at[i], &from) != 0 && from.dli_fname != NULL) { name = strrchr(from.dli_fname, '/') ? strrchr(from.dli_fname, '/') + 1 : from.dli_fname; offset = (uintptr_t)at[i] - (uintptr_t)from.dli_fbase; }
            fprintf(stderr, " %s+0x%llx", name, offset);
        }
        fprintf(stderr, "\n");
    }
    void *objects[3] = {a, b, c};
    static const char *const ordinal[3] = {"first", "second", "third"};
    for (int i = 0; i < LBTraceSlots[slot].objectArgument && i < 3; i++)
        fprintf(stderr, "LB_MSG   %s argument: %s\n", ordinal[i], objects[i] != NULL ? [[(id)objects[i] description] UTF8String] : "nil");
    void *result = ((void *(*)(id, SEL, void *, void *, void *, void *, double, double, double, double))LBTraceSlots[slot].original)(self, sel, a, b, c, d, x, y, z, w);
    fprintf(stderr, "LB_MSG < -[%s %s] = %p\n", LBTraceSlots[slot].cls, LBTraceSlots[slot].sel, result);
    // A trailing "=" on the selector asks for the description of the returned object.
    if (LBTraceSlots[slot].objectResult)
        fprintf(stderr, "LB_MSG   result: %s\n", result != NULL ? [[(id)result description] UTF8String] : "nil");
    return result;
}
#define LB_SLOT(n) static void *LBTraceSlot##n(id self, SEL sel, void *a, void *b, void *c, void *d, double x, double y, double z, double w) { return LBTraceCall(n, __builtin_return_address(0), self, sel, a, b, c, d, x, y, z, w); }
LB_SLOT(0) LB_SLOT(1) LB_SLOT(2) LB_SLOT(3) LB_SLOT(4) LB_SLOT(5) LB_SLOT(6) LB_SLOT(7)
LB_SLOT(8) LB_SLOT(9) LB_SLOT(10) LB_SLOT(11) LB_SLOT(12) LB_SLOT(13) LB_SLOT(14) LB_SLOT(15)
static const IMP LBTraceSlotIMPs[LB_TRACE_SLOTS] = {
    (IMP)LBTraceSlot0, (IMP)LBTraceSlot1, (IMP)LBTraceSlot2, (IMP)LBTraceSlot3, (IMP)LBTraceSlot4, (IMP)LBTraceSlot5,
    (IMP)LBTraceSlot6, (IMP)LBTraceSlot7, (IMP)LBTraceSlot8, (IMP)LBTraceSlot9, (IMP)LBTraceSlot10, (IMP)LBTraceSlot11,
    (IMP)LBTraceSlot12, (IMP)LBTraceSlot13, (IMP)LBTraceSlot14, (IMP)LBTraceSlot15 };
static void LBTraceMsgInstall(void *unused)
{
    for (NSString *spec in [[LBTraceMsgPending copy] autorelease]) {
        NSRange dot = [spec rangeOfString:@"."];
        if (dot.location == NSNotFound) { [LBTraceMsgPending removeObject:spec]; continue; }
        NSString *className = [spec substringToIndex:dot.location], *selName = [spec substringFromIndex:dot.location + 1];
        // Trailing "@"s say that the first one, two or three arguments are objects, whose descriptions are logged too.
        int objectArgument = 0, objectResult = 0;
        if ([selName hasSuffix:@"="]) { objectResult = 1; selName = [selName substringToIndex:[selName length] - 1]; }
        while ([selName hasSuffix:@"@"]) { objectArgument++; selName = [selName substringToIndex:[selName length] - 1]; }
        // A leading "^" on the class name traces a class method ("^NewTrackBounds.minTrackCountFor:inSong:").
        BOOL classMethod = [className hasPrefix:@"^"];
        if (classMethod) className = [className substringFromIndex:1];
        Class cls = NSClassFromString(className);
        if (cls == Nil) continue;
        if (classMethod) cls = object_getClass(cls);
        SEL sel = NSSelectorFromString(selName);
        Method method = class_getInstanceMethod(cls, sel);
        [LBTraceMsgPending removeObject:spec];
        if (method == NULL || LBTraceSlotCount >= LB_TRACE_SLOTS) {
            fprintf(stderr, "LB_MSG cannot trace -[%s %s] (%s)\n", [className UTF8String], [selName UTF8String],
                    method == NULL ? "no such method" : "all trace slots are in use");
            continue;
        }
        int slot = LBTraceSlotCount++;
        LBTraceSlots[slot].original = method_getImplementation(method);
        LBTraceSlots[slot].cls = strdup([className UTF8String]);
        LBTraceSlots[slot].sel = strdup([selName UTF8String]);
        LBTraceSlots[slot].objectArgument = objectArgument;
        LBTraceSlots[slot].objectResult = objectResult;
        // The method may be inherited: add it to the named class so only that class is traced.
        if (!class_addMethod(cls, sel, LBTraceSlotIMPs[slot], method_getTypeEncoding(method)))
            method_setImplementation(method, LBTraceSlotIMPs[slot]);
        fprintf(stderr, "LB_MSG tracing -[%s %s]\n", LBTraceSlots[slot].cls, LBTraceSlots[slot].sel);
    }
    if ([LBTraceMsgPending count] > 0)
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), NULL, LBTraceMsgInstall);
}
__attribute__((constructor)) static void LBInstallTraceMsg(void)
{
    const char *list = getenv("LB_TRACE_MSG");
    if (list == NULL) return;
    LBTraceMsgPending = [[[NSString stringWithUTF8String:list] componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",+;"]] mutableCopy];
    dispatch_async_f(dispatch_get_main_queue(), NULL, LBTraceMsgInstall);
}

// LogicBridge diagnostics: run a diagnostic on the main queue after some seconds. [The main queue is not served while
// a modal window runs; a run-loop timer in all modes was tried and did not fire here.]
@interface LBDiagnosticCall : NSObject { @public void (*_function)(void *); void *_context; }
@end
@implementation LBDiagnosticCall
- (void) fire { _function(_context); }
@end
// From the main thread (a diagnostic that runs again): an NSRunLoop timer in the default, modal-panel and
// event-tracking modes, which also fires while Logic's run loop does not serve the main queue.
static void LBDiagnosticAgain(double seconds, void (*function)(void *), void *context)
{
    LBDiagnosticCall *call = [[[LBDiagnosticCall alloc] init] autorelease];
    call->_function = function;
    call->_context = context;
    [call performSelector: @selector(fire) withObject: nil afterDelay: seconds
                  inModes: [NSArray arrayWithObjects: NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                                                      NSEventTrackingRunLoopMode, nil]];
}
static void LBDiagnosticAfter(double seconds, void (*function)(void *), void *context)
{
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), context, function);
}
// LogicBridge diagnostic (LB_DUMP_VIEWS=<seconds>): after that many seconds print every window's view tree
// (class, frame, hidden, layer) so that missing content can be told apart from content that is not drawn.
// LB_DUMP_LAYERS=<view class substring>: below such views also the layer tree (class, frame, hidden, opacity,
// contents, delegate), at most 400 layers per view.
static int LBLayerBudget;
static void LBDumpLayer(CALayer *layer, int depth)
{
    if (layer == nil || LBLayerBudget-- <= 0) return;
    id contents = [layer contents];
    fprintf(stderr, "LB_LAYER %*s%s frame=%s%s opacity=%.2f contents=%s delegate=%s sublayers=%lu\n", depth * 2, "",
            class_getName([layer class]), [NSStringFromRect(NSRectFromCGRect([layer frame])) UTF8String], [layer isHidden] ? " hidden" : "",
            [layer opacity], contents ? class_getName(object_getClass(contents)) : "-", class_getName([[layer delegate] class]),
            (unsigned long) [[layer sublayers] count]);
    for (CALayer *sub in [layer sublayers]) LBDumpLayer(sub, depth + 1);
}
static void LBDumpView(NSView *view, int depth)
{
    {
        const char *want = getenv("LB_DUMP_LAYERS");
        if (want != NULL && strstr(class_getName([view class]), want) != NULL && [view layer] != nil) {
            LBLayerBudget = 400;
            LBDumpLayer([view layer], depth + 1);
        }
    }
    CALayer *layer = [view respondsToSelector:@selector(layer)] ? [view layer] : nil;
    NSString *extra = @"";
    if ([view respondsToSelector:@selector(title)]) extra = [NSString stringWithFormat:@" title=\"%@\"", [(id)view title]];
    else if ([view respondsToSelector:@selector(stringValue)] && [view isKindOfClass:[NSControl class]])
        extra = [NSString stringWithFormat:@" value=\"%@\" object=%s:%@ formatter=%s cell=%s", [(id)view stringValue],
                 class_getName([[(id)view objectValue] class]), [(id)view objectValue],
                 class_getName([[(id)view formatter] class]), class_getName([[(id)view cell] class])];
    fprintf(stderr, "LB_VIEW %*s%s frame=%s%s%s%s%s\n", depth * 2, "", class_getName([view class]),
            [NSStringFromRect([view frame]) UTF8String], [view isHidden] ? " hidden" : "",
            [view wantsLayer] ? " wantsLayer" : "", layer != nil ? " layer" : "", [extra UTF8String]);
    for (NSView *sub in [view subviews]) LBDumpView(sub, depth + 1);
}
static void LBDumpWindows(void *unused);
static double LBDumpDelaySeconds(void);
static void LBDumpScheduleAgain(void *unused);
static void LBDumpWindows(void *unused);
// LB_DUMP_VIEWS=key: NSApplication calls this when F12 goes down (see NSApplication.m), on the main thread in
// whatever run loop mode is running.
static char *LBKVCSpec;
static void LBKVCRun(void *unused);
// With LB_KVC set too, F12 also prints those values (its timers from an early initializer can be lost).
// LB_MENU_ACTION="Menu/Item": F11 chooses that item as the user would - the menu is updated as when it opens
// (delegate -menuNeedsUpdate:, validation), then the item's action is sent if it is enabled.
void LBPerformMenuPath(void)
{
    const char *spec = getenv("LB_MENU_ACTION");
    if (spec == NULL) return;
    // "_" stands for a space (the cycle tool splits its arguments at spaces)
    NSArray *parts = [[[NSString stringWithUTF8String:spec] stringByReplacingOccurrencesOfString:@"_" withString:@" "] componentsSeparatedByString:@"/"];
    NSMenu *menu = [NSApp mainMenu];
    for (NSUInteger i = 0; i < [parts count] && menu != nil; i++) {
        id d = [menu delegate];
        if ([d respondsToSelector:@selector(menuNeedsUpdate:)]) [d menuNeedsUpdate:menu];
        if ([d respondsToSelector:@selector(menuWillOpen:)]) [d menuWillOpen:menu];
        [menu update];
        NSInteger index = [menu indexOfItemWithTitle:[parts objectAtIndex:i]];
        if (index < 0) { fprintf(stderr, "LB_MENU_ACTION no item \"%s\"\n", [[parts objectAtIndex:i] UTF8String]); return; }
        NSMenuItem *item = [menu itemAtIndex:index];
        if (i + 1 < [parts count]) { menu = [item submenu]; continue; }
        fprintf(stderr, "LB_MENU_ACTION \"%s\" enabled=%d action=%s target=%s\n", spec, [item isEnabled],
                [item action] ? sel_getName([item action]) : "-", class_getName([[item target] class]));
        [menu performActionForItemAtIndex:index];
        if ([d respondsToSelector:@selector(menuDidClose:)]) [d menuDidClose:menu];
    }
}
void LBDumpWindowsNow(void) { LBDumpWindows(NULL); if (LBKVCSpec != NULL) LBKVCRun(NULL); }
// Every menu item with a key equivalent: path, key (as code points), modifier mask, enabled, action
static void LBDumpMenuKeys(NSMenu *menu, NSString *path)
{
    for (NSMenuItem *item in [menu itemArray]) {
        NSString *here = [path stringByAppendingFormat:@"/%@", [item title]];
        NSString *key = [item keyEquivalent];
        if ([key length] > 0) {
            NSMutableString *codes = [NSMutableString string];
            for (NSUInteger i = 0; i < [key length]; i++) [codes appendFormat:@"%04x", [key characterAtIndex:i]];
            fprintf(stderr, "LB_MENUKEY %s key=%s mask=0x%lx enabled=%d action=%s\n", [here UTF8String], [codes UTF8String],
                    (unsigned long)[item keyEquivalentModifierMask], [item isEnabled], [item action] ? sel_getName([item action]) : "-");
        }
        if ([item submenu]) {
            NSMenu *sub = [item submenu];
            id d = [sub delegate];
            fprintf(stderr, "LB_MENU %s autoenables=%d delegate=%s hasKeyEq=%d needsUpdate=%d\n", [here UTF8String], [sub autoenablesItems],
                    class_getName([d class]), [d respondsToSelector:@selector(menuHasKeyEquivalent:forEvent:target:action:)],
                    [d respondsToSelector:@selector(menuNeedsUpdate:)]);
            LBDumpMenuKeys(sub, here);
        }
    }
}
static void LBDumpWindows(void *unused)
{
    fprintf(stderr, "LB_DUMP_VIEWS firing\n"); fflush(stderr);
    {
        const char *sels[] = { "setFrameSize:", "setFrame:", "setFrameOrigin:", "resizeSubviewsWithOldSize:", "resizeWithOldSuperviewSize:" };
        for (unsigned i = 0; i < sizeof sels / sizeof sels[0]; i++) {
            IMP imp = method_getImplementation(class_getInstanceMethod([NSView class], sel_registerName(sels[i])));
            Dl_info info = { 0 };
            dladdr((void *) imp, &info);
            fprintf(stderr, "LB_NSVIEW_IMP %s %p %s+%lx %s\n", sels[i], (void *) imp, info.dli_fname ? info.dli_fname : "?",
                    (unsigned long) ((char *) imp - (char *) info.dli_fbase), info.dli_sname ?: "?");
        }
    }
    for (NSWindow *window in [NSApp windows]) {
        fprintf(stderr, "LB_WINDOW_TREE %s title=\"%s\" frame=%s visible=%d key=%d modal=%d\n", class_getName([window class]),
                [[window title] UTF8String] ?: "", [NSStringFromRect([window frame]) UTF8String], [window isVisible],
                [window isKeyWindow], [NSApp modalWindow] == window);
        fprintf(stderr, "LB_WINDOW_STATE firstResponder=%s defaultButton=%s sheet=%s attached=%d\n",
                class_getName([[window firstResponder] class]), [[[window defaultButtonCell] title] UTF8String] ?: "(none)",
                class_getName([[window attachedSheet] class]), [window isSheet]);
        NSView *root = [[window contentView] superview] ?: [window contentView];
        if (root != nil) LBDumpView(root, 1);
    }
    fprintf(stderr, "LB_MAIN_MENU items=%ld\n", (long)[[[NSApp mainMenu] itemArray] count]);
    LBDumpMenuKeys([NSApp mainMenu], @"");
    fflush(stderr);
}
static double LBDumpDelaySeconds(void) { const char *s = getenv("LB_DUMP_VIEWS"); return s ? atof(s) : 0; }
static CFAbsoluteTime LBDumpStart;
// The delay counts from process start: the main queue may first be drained long after the 3 s.
static void LBDumpScheduleAgain(void *unused)
{
    double remaining = LBDumpDelaySeconds() - (CFAbsoluteTimeGetCurrent() - LBDumpStart);
    fprintf(stderr, "LB_DUMP_VIEWS scheduled in %.1f s (main=%d mode=%s)\n", remaining, pthread_main_np(), [[[NSRunLoop currentRunLoop] currentMode] UTF8String] ?: "-");
    fflush(stderr);
    LBDiagnosticAgain(remaining > 0 ? remaining : 0, LBDumpWindows, NULL);
}
// LogicBridge diagnostic (LB_TRACE_TIMERS=1): from the main thread a repeating 1 s NSTimer in the common modes and a
// CFRunLoopObserver count what the main run loop does; every 5 s both counts are printed with the current mode.
static unsigned long LBTimerTicks, LBObserverPasses;
@interface LBTimerProbe : NSObject @end
@implementation LBTimerProbe
- (void) tick: (NSTimer *) t { LBTimerTicks++; }
@end
static void LBTimerObserver(CFRunLoopObserverRef o, CFRunLoopActivity a, void *info) { LBObserverPasses++; }
// The main run loop's state, from the main queue (never inside a run loop callout: the run loop is locked there)
static void LBTimerDumpLoop(void *unused)
{
    CFStringRef d = CFCopyDescription(CFRunLoopGetMain());
    fprintf(stderr, "LB_TIMERS stalled; main run loop:\n%s\n", [(NSString *) d UTF8String]); fflush(stderr);
    CFRelease(d);
}
static void LBInstallTimerProbe(void *unused)
{
    NSTimer *timer = [NSTimer timerWithTimeInterval: 1.0 target: [LBTimerProbe new] selector: @selector(tick:) userInfo: nil repeats: YES];
    [[NSRunLoop currentRunLoop] addTimer: timer forMode: NSRunLoopCommonModes];
    CFRunLoopObserverRef o = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting, true, 0, LBTimerObserver, NULL);
    CFRunLoopAddObserver(CFRunLoopGetCurrent(), o, kCFRunLoopCommonModes);
    fprintf(stderr, "LB_TIMERS installed on main=%d\n", pthread_main_np()); fflush(stderr);
}
static void *LBTimerReportThread(void *unused)
{
    unsigned long last = 0; BOOL dumped = NO;
    for (int i = 0; i < 40; i++) {
        sleep(5);
        fprintf(stderr, "LB_TIMERS t=%ds ticks=%lu observer=%lu\n", (i + 1) * 5, LBTimerTicks, LBObserverPasses); fflush(stderr);
        if (!dumped && last > 0 && LBTimerTicks == last) { dumped = YES; dispatch_async_f(dispatch_get_main_queue(), NULL, LBTimerDumpLoop); }
        last = LBTimerTicks;
    }
    return NULL;
}
static void *LBDumpArmThread(void *unused)
{
    sleep(3);
    if (getenv("LB_TRACE_TIMERS") != NULL) {
        dispatch_async_f(dispatch_get_main_queue(), NULL, LBInstallTimerProbe);
        pthread_t t; if (pthread_create(&t, NULL, LBTimerReportThread, NULL) == 0) pthread_detach(t);
    }
    if (getenv("LB_DUMP_VIEWS") == NULL || strcmp(getenv("LB_DUMP_VIEWS"), "key") == 0) return NULL;
    dispatch_async_f(dispatch_get_main_queue(), NULL, LBDumpScheduleAgain);
    return NULL;
}
__attribute__((constructor)) static void LBInstallViewDump(void)
{
    const char *seconds = getenv("LB_DUMP_VIEWS");
    if (getenv("LB_TRACE_TIMERS") != NULL) { pthread_t t; if (pthread_create(&t, NULL, LBDumpArmThread, NULL) == 0) pthread_detach(t); }
    if (seconds == NULL || strcmp(seconds, "key") == 0) return;
    // Scheduled from the main queue shortly after start (before any modal window), as a run-loop timer that
    // also fires in modal and tracking modes.
    static double dumpDelay;
    dumpDelay = atof(seconds);
    LBDumpStart = CFAbsoluteTimeGetCurrent();
    fprintf(stderr, "LB_DUMP_VIEWS armed for %s s\n", seconds); fflush(stderr);
    // A dispatch_after from this early initializer can be lost (libdispatch's main queue is not set up yet), so a
    // short helper thread hands it to the main queue once the process runs.
    pthread_t thread;
    if (pthread_create(&thread, NULL, LBDumpArmThread, NULL) == 0) pthread_detach(thread);
}

// LogicBridge diagnostic (LB_KVC="<seconds>:<Class>:key1/key2/..."): after that many seconds print the named
// key-value-coding values of every view of that class, or of the cell of that class, in all windows. Reads the
// properties whose getters answer doubles or structs, which LB_TRACE_MSG cannot show. Read-only.
static int LBKVCFound;
static void LBKVCView(NSView *view, const char *className, NSArray *keys)
{
    id target = nil;
    if (strcmp(class_getName([view class]), className) == 0) target = view;
    else if ([view respondsToSelector:@selector(cell)] && [(id)view cell] != nil &&
             strcmp(class_getName([[(id)view cell] class]), className) == 0) target = [(id)view cell];
    if (target != nil) {
        LBKVCFound++;
        NSMutableString *line = [NSMutableString stringWithFormat:@"LB_KVC %s %p in %s frame=%@:", className, target,
                                 class_getName([view class]), NSStringFromRect([view frame])];
        for (NSString *key in keys) {
            id value = nil;
            @try { value = [target valueForKeyPath:key]; } @catch (id exception) { value = @"<exception>"; }
            NSString *text = [[[value description] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                              componentsJoinedByString:@" "];
            while ([text rangeOfString:@"  "].location != NSNotFound) text = [text stringByReplacingOccurrencesOfString:@"  " withString:@" "];
            [line appendFormat:@" %@=%@", key, text];
        }
        fprintf(stderr, "%s\n", [line UTF8String]);
    }
    for (NSView *sub in [view subviews]) LBKVCView(sub, className, keys);
}
static void LBKVCRun(void *unused)
{
    char *spec = strdup(LBKVCSpec), *colon = strchr(spec, ':'), *second = colon != NULL ? strchr(colon + 1, ':') : NULL;
    if (second != NULL) {
        *second = 0;
        NSArray *keys = [[NSString stringWithUTF8String:second + 1] componentsSeparatedByString:@"/"];
        fprintf(stderr, "LB_KVC class %s, %ld keys, %ld windows\n", colon + 1, (long)[keys count], (long)[[NSApp windows] count]);
        LBKVCFound = 0;
        for (NSWindow *window in [NSApp windows]) {
            NSView *root = [[window contentView] superview] ?: [window contentView];
            if (root != nil) LBKVCView(root, colon + 1, keys);
        }
        // Not found yet (the window may not exist yet): look again every 4 seconds, up to 25 times.
        static int retries;
        if (LBKVCFound == 0 && retries++ < 25)
            LBDiagnosticAgain(4, LBKVCRun, NULL);
    }
    free(spec);
    fflush(stderr);
}
__attribute__((constructor)) static void LBInstallKVC(void)
{
    const char *value = getenv("LB_KVC");
    if (value == NULL) return;
    LBKVCSpec = strdup(value);   // the environment block may be reallocated before the timer fires
    // "t1@t2@t3:Class:keys": printed at each of the times (the start of AppKit varies from run to run).
    for (const char *t = LBKVCSpec; t != NULL && *t != ':' && *t != 0; t = strchr(t, '@') ? strchr(t, '@') + 1 : NULL)
        LBDiagnosticAfter(atof(t), LBKVCRun, NULL);
}

// LogicBridge test input (LB_MENU_PERFORM="<seconds>:<item_title>+<seconds>:<title>..."): after that many seconds
// (from the start of AppKit) the first item of the main menu with that title, searched through all submenus, is
// chosen the way a click on it would be: its menu is updated (delegate, validation) and the item's action is sent
// if the item is enabled. Opens Logic's own windows and dialogs for screenshots and regression tests. The times are
// those of the run loop: nothing fires while a modal window blocks the main queue.
static void LBMenuPerformRun(void *context)
{
    char *title = context;
    // In the variable "_" stands for a space and the closing ellipsis is left out (neither survives the way a test
    // request is passed on).
    NSString *wanted = [[NSString stringWithUTF8String: title] stringByReplacingOccurrencesOfString: @"_" withString: @" "];
    NSMutableArray *queue = [NSMutableArray arrayWithObject: [NSApp mainMenu] ?: (id) [NSNull null]];
    NSMenuItem *found = nil;
    while (found == nil && [queue count] > 0) {
        NSMenu *menu = [queue objectAtIndex: 0];
        [queue removeObjectAtIndex: 0];
        if (![menu isKindOfClass: [NSMenu class]])
            continue;
        if (menu != [NSApp mainMenu])
            [menu _updateWithoutSubmenus];
        for (NSMenuItem *item in [menu itemArray]) {
            NSString *shown = [item title] ?: @"";
            if ([shown hasSuffix: @"\u2026"]) shown = [shown substringToIndex: [shown length] - 1];
            else if ([shown hasSuffix: @"..."]) shown = [shown substringToIndex: [shown length] - 3];
            if ([shown isEqualToString: wanted] && [item submenu] == nil) { found = item; break; }
            if ([item submenu] != nil)
                [queue addObject: [item submenu]];
        }
    }
    if (found == nil) {
        fprintf(stderr, "LB_MENU_PERFORM \"%s\": no such item\n", title);
    } else if (![found isEnabled]) {
        fprintf(stderr, "LB_MENU_PERFORM \"%s\": disabled, not sent\n", title);
    } else {
        fprintf(stderr, "LB_MENU_PERFORM \"%s\": action=%s\n", title, sel_getName([found action]) ?: "");
        [[found menu] performActionForItemAtIndex: [[found menu] indexOfItem: found]];
    }
    free(title);
    fflush(stderr);
}
__attribute__((constructor)) static void LBInstallMenuPerform(void)
{
    const char *value = getenv("LB_MENU_PERFORM");
    if (value == NULL) return;
    char *spec = strdup(value), *save = NULL;
    for (char *part = strtok_r(spec, "+", &save); part != NULL; part = strtok_r(NULL, "+", &save)) {
        char *colon = strchr(part, ':');
        if (colon == NULL) continue;
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(atof(part) * NSEC_PER_SEC)), dispatch_get_main_queue(),
                         strdup(colon + 1), LBMenuPerformRun);
    }
    free(spec);
}

// LogicBridge diagnostics for reading a guest's state without changing it (used to find out why Logic answers what it
// answers): LB_PEEK="sec:Image+0xoff:count+..." prints `count` 8-byte words at an image-relative address after `sec`
// seconds; LB_CALL="sec:Image+0xoff:arg1:arg2[:peekoff]+..." calls the function at that address on the main thread with
// two integer arguments, prints the result and, with peekoff, the 8 bytes at result+peekoff. Image is the last path
// component of a loaded image ("Logic Pro" for the main program is written as "Logic"). Numbers are hexadecimal.
#include <sys/mman.h>
extern uint32_t _dyld_image_count(void);
extern const char *_dyld_get_image_name(uint32_t index);
extern const struct mach_header *_dyld_get_image_header(uint32_t index);
static uintptr_t LBImageBase(const char *wanted)
{
    uint32_t count = _dyld_image_count();
    // "Logic" is the main program (image 0); Logic.framework's binary has the same leaf name and is not meant.
    if (strcmp(wanted, "Logic") == 0 && count > 0) {
        // The address the image is really mapped at comes from dladdr of one of its functions (the header that
        // _dyld_get_image_header answers is not where the segments are); any Objective-C class of the main bundle will do.
        Class anyClass = [[NSApp delegate] class];
        Dl_info info;
        unsigned int methodCount = 0;
        Method *methods = anyClass != Nil ? class_copyMethodList(anyClass, &methodCount) : NULL;
        uintptr_t base = 0;
        if (methodCount > 0 && dladdr((void *)method_getImplementation(methods[0]), &info) != 0) base = (uintptr_t)info.dli_fbase;
        free(methods);
        fprintf(stderr, "LB_PEEK main image %s via %s: base %p (dyld header %p)\n", _dyld_get_image_name(0),
                anyClass != Nil ? class_getName(anyClass) : "?", (void *)base, (void *)_dyld_get_image_header(0));
        return base;
    }
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name == NULL) continue;
        const char *slash = strrchr(name, '/'), *back = strrchr(name, '\\');
        const char *leaf = slash > back ? slash : back;
        leaf = leaf != NULL ? leaf + 1 : name;
        if (strcmp(leaf, wanted) == 0 || (strcmp(wanted, "Logic") == 0 && strcmp(leaf, "Logic Pro") == 0))
            return (uintptr_t)_dyld_get_image_header(i);
    }
    return 0;
}
static void LBPeekRun(void *context)
{
    char *spec = context, image[64] = "";
    unsigned long long off = 0, a = 0, b = 0, peek = ~0ull;
    int isCall = spec[0] == 'C';
    int fields = sscanf(spec + 1, "%63[^+]+0x%llx:%llx:%llx:%llx", image, &off, &a, &b, &peek);
    uintptr_t base = LBImageBase(image);
    if (base == 0 || fields < 2) { fprintf(stderr, "LB_PEEK image \"%s\" not loaded or bad request\n", image); free(spec); return; }
    if (spec[0] == 'T') {
        // LB_TRAP="sec:Image+0xoff": from then on the first execution of that address stops the process with the
        // loader's exception report, i.e. with the guest stack of whoever reached it (an undefined instruction is
        // written there). A one-shot "who calls this" for code that cannot be traced as an Objective-C message.
        uint8_t *at = (uint8_t *)(base + off);
        uintptr_t page = (uintptr_t)at & ~(uintptr_t)0xFFF;
        int r = mprotect((void *)page, 0x2000, PROT_READ | PROT_WRITE | PROT_EXEC);
        fprintf(stderr, "LB_TRAP %s+0x%llx armed (mprotect=%d, was %02x %02x)\n", image, off, r, at[0], at[1]);
        if (r == 0) { at[0] = 0x0F; at[1] = 0x0B; }
        free(spec);
        return;
    }
    if (isCall) {
        unsigned long long result = ((unsigned long long (*)(unsigned long long, unsigned long long))(base + off))(a, b);
        fprintf(stderr, "LB_CALL %s+0x%llx(0x%llx, 0x%llx) = 0x%llx", image, off, a, b, result);
        if (fields >= 5 && result > 0x10000) fprintf(stderr, " [+0x%llx]=0x%016llx", peek, *(unsigned long long *)(uintptr_t)(result + peek));
        fprintf(stderr, "\n");
    } else {
        unsigned long long count = fields >= 3 && a > 0 ? a : 1;
        fprintf(stderr, "LB_PEEK %s+0x%llx:", image, off);
        for (unsigned long long i = 0; i < count; i++) fprintf(stderr, " %016llx", ((unsigned long long *)(base + off))[i]);
        fprintf(stderr, "\n");
    }
    free(spec);
}
static void LBPeekSchedule(const char *env, char kind)
{
    const char *list = getenv(env);
    if (list == NULL) return;
    char *copy = strdup(list), *save = NULL;
    for (char *item = strtok_r(copy, "+;", &save); item != NULL; ) {
        // an item is "sec:Image+0x..." and contains a '+', so two tokens belong together
        char *rest = strtok_r(NULL, "+;", &save);
        if (rest == NULL) break;
        double seconds = atof(item);
        const char *colon = strchr(item, ':');
        if (colon != NULL) {
            char *spec = NULL;
            asprintf(&spec, "%c%s+%s", kind, colon + 1, rest);
            dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), spec, LBPeekRun);
        }
        item = strtok_r(NULL, "+;", &save);
    }
    free(copy);
}
__attribute__((constructor)) static void LBInstallPeek(void)
{
    LBPeekSchedule("LB_PEEK", 'P');
    LBPeekSchedule("LB_CALL", 'C');
    LBPeekSchedule("LB_TRAP", 'T');
}
