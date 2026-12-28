// LogicBridge: MetalKit.framework - MTKView over LogicBridge's Metal layer (Metal.framework on Direct3D 11).
//
// An MTKView is a layer-backed view whose drawable is a GPU texture of the size of its bounds in pixels. Presenting it
// (a committed command buffer that presents the drawable) makes that texture the contents of the view's layer: the
// window's GPU compositor draws it directly, without a copy through the CPU. With paused == NO the view draws itself
// at preferredFramesPerSecond on the main run loop, as MetalKit does; with paused == YES and enableSetNeedsDisplay == NO
// only an explicit -draw draws.
#import <AppKit/AppKit.h>
#import <QuartzCore/CALayer.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dispatch/dispatch.h>
// (newer than the AppKit headers of the tree; -width and -height: MTLTexture)
@interface NSView (LBMTKDeclared)
- (CALayer *) layer;
- (NSRect) convertRectToBacking: (NSRect) rect;
- (void) viewDidChangeBackingProperties;
@end
@interface NSObject (LBMTKTexture)
- (NSUInteger) width;
- (NSUInteger) height;
@end

typedef struct { double red, green, blue, alpha; } LBMTLClearColor;

@protocol MTKViewDelegate <NSObject>
- (void) mtkView: (id) view drawableSizeWillChange: (CGSize) size;
- (void) drawInMTKView: (id) view;
@end

// What a presented drawable puts into the layer: the GPU texture by id (see -[CARenderer _lbGpuQuads:...]).
@interface LBMTKPresentedImage : NSObject {
@public
    id _texture;
}
@end
@implementation LBMTKPresentedImage
- (uint64_t) _lbGpuTextureId { return ((uint64_t (*)(id, SEL)) objc_msgSend)(_texture, @selector(_lbGpuTextureId)); }
- (size_t) _lbGpuWidth { return ((size_t (*)(id, SEL)) objc_msgSend)(_texture, @selector(_lbGpuWidth)); }
- (size_t) _lbGpuHeight { return ((size_t (*)(id, SEL)) objc_msgSend)(_texture, @selector(_lbGpuHeight)); }
- (void) dealloc { [_texture release]; [super dealloc]; }
@end

@class MTKView;
@interface LBMTKDrawable : NSObject {
@public
    id _texture;
    MTKView *_view;   // not retained
    BOOL _presented;
}
@end

@interface MTKView : NSView {
@public
    id _device;
    id<MTKViewDelegate> _delegate;
    NSUInteger _colorPixelFormat, _depthStencilPixelFormat, _sampleCount;
    LBMTLClearColor _clearColor;
    double _clearDepth;
    uint32_t _clearStencil;
    CGSize _drawableSize, _toldSize;   // the size the delegate was told last
    BOOL _autoResizeDrawable, _paused, _enableSetNeedsDisplay, _framebufferOnly, _presentsWithTransaction;
    NSInteger _preferredFramesPerSecond;
    id _texture;                  // the drawable's texture (kept while its size does not change)
    LBMTKDrawable *_currentDrawable;
    id _currentPass;
    NSTimer *_timer;
    CGColorSpaceRef _colorspace;
    uint64_t _shownTexture;   // the texture id the layer shows (set on the main thread)
    void *_pendingImage;   // an LBMTKPresentedImage (retained) handed to the main thread
}
- (instancetype) initWithFrame: (NSRect) frame device: (id) device;
- (void) draw;
@end

@implementation LBMTKDrawable
- (id) texture { return _texture; }
- (id) layer { return [_view layer]; }
- (double) presentedTime { return 0; }
- (NSUInteger) drawableID { return 0; }
// Logic renders its playhead on its CVDisplayLink thread. The layer is the compositor's, which reads it on the main
// thread, so a drawable presented elsewhere is handed to the main thread: only the newest one is set (one pending per
// view), the ones in between are dropped like frames a display never showed.
extern void lbws_gpu_texture_changed(uint64_t id) __attribute__((weak_import));

static void LBMTKSetContents(MTKView *view, LBMTKPresentedImage *image) {
    CALayer *layer = [view layer];
    [layer setContents: image];
    __atomic_store_n(&view->_shownTexture, [image _lbGpuTextureId], __ATOMIC_RELEASE);
}
- (void) _lbPresentNow {
    if (_presented || _view == nil)
        return;
    _presented = YES;
    MTKView *view = _view;
    // The layer already shows this texture: only its pixels changed, which the window compositor draws again
    // directly, from any thread, without a layer tree pass.
    uint64_t texture = ((uint64_t (*)(id, SEL)) objc_msgSend)(_texture, @selector(_lbGpuTextureId));
    if (texture != 0 && lbws_gpu_texture_changed != NULL &&
        __atomic_load_n(&view->_shownTexture, __ATOMIC_ACQUIRE) == texture) {
        lbws_gpu_texture_changed(texture);
        return;
    }
    LBMTKPresentedImage *image = [LBMTKPresentedImage new];
    image->_texture = [_texture retain];
    if ([NSThread isMainThread]) {
        LBMTKSetContents(view, image);
        [image release];
        return;
    }
    LBMTKPresentedImage *previous = (id) __atomic_exchange_n(&view->_pendingImage, (void *) image, __ATOMIC_ACQ_REL);
    if (previous != nil) {
        [previous release];   // a hand-over already queued takes the newer image
        return;
    }
    [view retain];
    dispatch_async(dispatch_get_main_queue(), ^{
        LBMTKPresentedImage *newest = (id) __atomic_exchange_n(&view->_pendingImage, (void *) 0, __ATOMIC_ACQ_REL);
        if (newest != nil) {
            LBMTKSetContents(view, newest);
            [newest release];
        }
        [view release];
    });
}
- (void) present { [self _lbPresentNow]; }
- (void) presentAtTime: (double) t { [self _lbPresentNow]; }
- (void) presentAfterMinimumDuration: (double) d { [self _lbPresentNow]; }
- (void) addPresentedHandler: (void (^)(id)) h { h(self); }
- (void) dealloc { [_texture release]; [super dealloc]; }
@end

@implementation MTKView
static void MTKViewSetUp(MTKView *self) {
    self->_colorPixelFormat = 80;   // MTLPixelFormatBGRA8Unorm
    self->_sampleCount = 1;
    self->_clearColor = (LBMTLClearColor) {0, 0, 0, 1};
    self->_clearDepth = 1;
    self->_autoResizeDrawable = YES;
    self->_framebufferOnly = YES;
    self->_preferredFramesPerSecond = 60;
    [self setWantsLayer: YES];
}
- (instancetype) initWithFrame: (NSRect) frame device: (id) device {
    if ((self = [super initWithFrame: frame])) {
        MTKViewSetUp(self);
        _device = [device retain];
        [self _lbUpdateTimer];
    }
    return self;
}
- (instancetype) initWithFrame: (NSRect) frame { return [self initWithFrame: frame device: nil]; }
- (instancetype) initWithCoder: (NSCoder *) coder {
    if ((self = [super initWithCoder: coder])) { MTKViewSetUp(self); [self _lbUpdateTimer]; }
    return self;
}
- (void) dealloc {
    [_timer invalidate]; [_timer release];
    [_device release]; [_texture release]; [_currentDrawable release]; [_currentPass release];
    [(id) __atomic_exchange_n(&_pendingImage, (void *) 0, __ATOMIC_ACQ_REL) release];
    if (_colorspace) CGColorSpaceRelease(_colorspace);
    [super dealloc];
}

// The view's own drawing is its presented drawable (layer contents): nothing is drawn into a bitmap.
- (BOOL) wantsUpdateLayer { return YES; }
- (void) updateLayer {}
- (BOOL) isOpaque { return NO; }

- (id) device { return _device; }
- (void) setDevice: (id) device { if (device != _device) { [_device release]; _device = [device retain]; [self releaseDrawables]; } }
- (id) delegate { return _delegate; }
- (void) setDelegate: (id) delegate { _delegate = delegate; }
- (NSUInteger) colorPixelFormat { return _colorPixelFormat; }
- (void) setColorPixelFormat: (NSUInteger) f { if (f != _colorPixelFormat) { _colorPixelFormat = f; [self releaseDrawables]; } }
- (NSUInteger) depthStencilPixelFormat { return _depthStencilPixelFormat; }
- (void) setDepthStencilPixelFormat: (NSUInteger) f { _depthStencilPixelFormat = f; }
- (NSUInteger) sampleCount { return _sampleCount; }
- (void) setSampleCount: (NSUInteger) n { _sampleCount = n; }
- (LBMTLClearColor) clearColor { return _clearColor; }
- (void) setClearColor: (LBMTLClearColor) c { _clearColor = c; }
- (double) clearDepth { return _clearDepth; }
- (void) setClearDepth: (double) d { _clearDepth = d; }
- (uint32_t) clearStencil { return _clearStencil; }
- (void) setClearStencil: (uint32_t) s { _clearStencil = s; }
- (BOOL) framebufferOnly { return _framebufferOnly; }
- (void) setFramebufferOnly: (BOOL) f { _framebufferOnly = f; }
- (BOOL) presentsWithTransaction { return _presentsWithTransaction; }
- (void) setPresentsWithTransaction: (BOOL) p { _presentsWithTransaction = p; }
- (BOOL) autoResizeDrawable { return _autoResizeDrawable; }
- (void) setAutoResizeDrawable: (BOOL) a { _autoResizeDrawable = a; }
- (CGColorSpaceRef) colorspace { return _colorspace; }
- (void) setColorspace: (CGColorSpaceRef) c { if (c) CGColorSpaceRetain(c); if (_colorspace) CGColorSpaceRelease(_colorspace); _colorspace = c; }
- (id) preferredDevice { return _device; }
- (NSInteger) preferredFramesPerSecond { return _preferredFramesPerSecond; }
- (void) setPreferredFramesPerSecond: (NSInteger) fps { _preferredFramesPerSecond = fps; [self _lbUpdateTimer]; }
- (BOOL) isPaused { return _paused; }
- (void) setPaused: (BOOL) p { _paused = p; [self _lbUpdateTimer]; }
- (BOOL) enableSetNeedsDisplay { return _enableSetNeedsDisplay; }
- (void) setEnableSetNeedsDisplay: (BOOL) e { _enableSetNeedsDisplay = e; [self _lbUpdateTimer]; }
- (NSInteger) preferredDrawableSize { return 0; }

// Drawable size: the bounds in pixels while autoResizeDrawable is set (the backing scale of the window).
- (CGSize) _lbPixelSize {
    NSRect r = [self convertRectToBacking: [self bounds]];
    return CGSizeMake(MAX(1, ceil(r.size.width - 0.001)), MAX(1, ceil(r.size.height - 0.001)));
}
- (CGSize) drawableSize { return _autoResizeDrawable || _drawableSize.width <= 0 ? [self _lbPixelSize] : _drawableSize; }
- (void) setDrawableSize: (CGSize) size { _drawableSize = size; [self releaseDrawables]; }
- (void) _lbSizeChanged {
    if (!_autoResizeDrawable)
        return;
    // The display link's thread draws all the time: between the new size of the view and this it may have made a texture of that size already. The delegate has to
    // hear of the size all the same: Logic's playhead went on with the old height, and stopped in the middle of the tracks after the editor below them was closed.
    CGSize size = [self _lbPixelSize];
    @synchronized (self) {
        BOOL fits = _texture != nil && (NSUInteger) size.width == [_texture width] && (NSUInteger) size.height == [_texture height];
        if (fits && CGSizeEqualToSize(size, _toldSize))
            return;
        if (!fits)
            [self releaseDrawables];
        _toldSize = size;
    }
    {
        if ([_delegate respondsToSelector: @selector(mtkView:drawableSizeWillChange:)])
            [_delegate mtkView: self drawableSizeWillChange: size];
    }
}
- (void) setFrameSize: (NSSize) size { [super setFrameSize: size]; [self _lbSizeChanged]; }
- (void) viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self _lbSizeChanged]; }

// (Called on the main thread while the display link's thread asks for the next drawable: one at a time, and what was handed out stays until the caller's pool ends.)
- (void) releaseDrawables {
    @synchronized (self) {
    __atomic_store_n(&_shownTexture, 0, __ATOMIC_RELEASE);
    [_texture release]; _texture = nil;
    [_currentDrawable release]; _currentDrawable = nil;
    [_currentPass release]; _currentPass = nil;
    }
}

- (id) currentDrawable {
    @synchronized (self) {
        return [[[self _lbDrawable] retain] autorelease];
    }
}
- (id) _lbDrawable {
    if (_currentDrawable != nil && !_currentDrawable->_presented)
        return _currentDrawable;
    if (_device == nil)
        return nil;
    CGSize size = [self drawableSize];
    if (_texture == nil || (NSUInteger) size.width != [_texture width] || (NSUInteger) size.height != [_texture height]) {
        [_texture release];
        id d = ((id (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger, BOOL)) objc_msgSend)(
            NSClassFromString(@"MTLTextureDescriptor"), @selector(texture2DDescriptorWithPixelFormat:width:height:mipmapped:),
            _colorPixelFormat, (NSUInteger) size.width, (NSUInteger) size.height, NO);
        ((void (*)(id, SEL, NSUInteger)) objc_msgSend)(d, @selector(setUsage:), 5);   // render target + shader read
        _texture = ((id (*)(id, SEL, id)) objc_msgSend)(_device, @selector(newTextureWithDescriptor:), d);
    }
    [_currentDrawable release];
    _currentDrawable = [LBMTKDrawable new];
    _currentDrawable->_texture = [_texture retain];
    _currentDrawable->_view = self;
    [_currentPass release]; _currentPass = nil;
    return _currentDrawable;
}

- (id) currentRenderPassDescriptor {
    @synchronized (self) {
        return [[[self _lbPass] retain] autorelease];
    }
}
- (id) _lbPass {
    if (_currentPass != nil && _currentDrawable != nil && !_currentDrawable->_presented)
        return _currentPass;
    LBMTKDrawable *drawable = [self currentDrawable];
    if (drawable == nil)
        return nil;
    id pass = [[NSClassFromString(@"MTLRenderPassDescriptor") alloc] init];
    id color = ((id (*)(id, SEL, NSUInteger)) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)(pass, @selector(colorAttachments)),
                                                           @selector(objectAtIndexedSubscript:), 0);
    ((void (*)(id, SEL, id)) objc_msgSend)(color, @selector(setTexture:), drawable->_texture);
    ((void (*)(id, SEL, NSUInteger)) objc_msgSend)(color, @selector(setLoadAction:), 2);    // MTLLoadActionClear
    ((void (*)(id, SEL, NSUInteger)) objc_msgSend)(color, @selector(setStoreAction:), 1);   // MTLStoreActionStore
    ((void (*)(id, SEL, LBMTLClearColor)) objc_msgSend)(color, @selector(setClearColor:), _clearColor);
    [_currentPass release];
    _currentPass = pass;
    return pass;
}

- (void) draw {
    if ([_delegate respondsToSelector: @selector(drawInMTKView:)])
        [_delegate drawInMTKView: self];
    else
        [self drawRect: [self bounds]];
}
- (void) drawRect: (NSRect) rect {}

// The view's own loop (paused == NO and enableSetNeedsDisplay == NO), on the main run loop as MetalKit's display link.
- (void) _lbTick: (NSTimer *) timer {
    if ([self window] != nil && ![self isHiddenOrHasHiddenAncestor])
        [self draw];
}
- (void) _lbUpdateTimer {
    BOOL run = !_paused && !_enableSetNeedsDisplay && _preferredFramesPerSecond > 0;
    if (!run) { [_timer invalidate]; [_timer release]; _timer = nil; return; }
    if (_timer != nil) { [_timer invalidate]; [_timer release]; }
    _timer = [[NSTimer timerWithTimeInterval: 1.0 / _preferredFramesPerSecond target: self selector: @selector(_lbTick:) userInfo: nil repeats: YES] retain];
    [[NSRunLoop mainRunLoop] addTimer: _timer forMode: NSRunLoopCommonModes];
}
- (void) setNeedsDisplay: (BOOL) flag {
    [super setNeedsDisplay: flag];
    if (flag && _enableSetNeedsDisplay)
        [self performSelector: @selector(draw) withObject: nil afterDelay: 0];
}
@end

@interface MTKTextureLoader : NSObject
@end
@implementation MTKTextureLoader
- (instancetype) initWithDevice: (id) device { fprintf(stderr, "LB_METAL MTKTextureLoader is not implemented yet\n"); return [super init]; }
@end
