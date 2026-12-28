// LogicBridge R554: CAMetalLayer (QuartzCore) and MPSImageGaussianBlur (MetalPerformanceShaders).
//
// Neither framework of the prefix has them, and a class that is not there is nil: Logic's MAWorkspace asks its CAMetalLayer for the device it
// has just set and says "Unable to Initialize Graphics" when none comes back - every Smart Controls pane stayed empty.
//
// A drawable is a texture of the graphics card. Presenting it makes the texture the contents of the layer (what the window compositor draws
// without a copy, fast_render.m), as MetalKit's MTKView does it here: once the layer shows a texture, presenting says that its pixels changed.
#import <QuartzCore/CALayer.h> // (the headers of the tree have a CAMetalLayer of their own)
#import <objc/runtime.h>
#import <objc/message.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdio.h>
#define EXPORTED __attribute__((visibility("default")))
#define ASK(type, object, name) ((type (*)(id, SEL)) objc_msgSend)((id) (object), sel_registerName(name))
#define TELL(object, name, type, value) ((void (*)(id, SEL, type)) objc_msgSend)((id) (object), sel_registerName(name), (value))

// what a presented drawable puts into the layer
@interface LBMetalLayerImage : NSObject { @public id _texture; }
@end
@implementation LBMetalLayerImage
- (uint64_t) _lbGpuTextureId { return ASK(uint64_t, _texture, "_lbGpuTextureId"); }
- (size_t) _lbGpuWidth { return ASK(size_t, _texture, "_lbGpuWidth"); }
- (size_t) _lbGpuHeight { return ASK(size_t, _texture, "_lbGpuHeight"); }
- (void) dealloc { [_texture release]; [super dealloc]; }
@end

EXPORTED @interface CAMetalLayer : CALayer {
@package
    id _device, _texture;
    unsigned long _pixelFormat, _maximumDrawableCount;
    CGSize _drawableSize; // 0: the bounds in pixels
    CGColorSpaceRef _colorspace;
    BOOL _framebufferOnly, _presentsWithTransaction, _displaySyncEnabled, _allowsNextDrawableTimeout, _extended;
    uint64_t _shownTexture;
    void *_pendingImage;   // an LBMetalLayerImage (retained) on its way to the main thread
    pthread_mutex_t _lock; // drawables are asked for on a render thread
}
- (void) _lbPresent: (id) texture;
@end

@interface LBMetalDrawable : NSObject { @public id _texture; CAMetalLayer *_layer; BOOL _presented; }
@end
@implementation LBMetalDrawable
- (id) texture { return _texture; }
- (id) layer { return _layer; }
- (double) presentedTime { return 0; }
- (unsigned long) drawableID { return 0; }
- (void) _lbPresentNow { if (!_presented) { _presented = YES; [_layer _lbPresent: _texture]; } }
- (void) present { [self _lbPresentNow]; }
- (void) presentAtTime: (double) t { [self _lbPresentNow]; }
- (void) presentAfterMinimumDuration: (double) d { [self _lbPresentNow]; }
- (void) addPresentedHandler: (void (^)(id)) h { h(self); }
- (void) dealloc { [_texture release]; [_layer release]; [super dealloc]; }
@end

@implementation CAMetalLayer
static void begin(CAMetalLayer *self) {
    pthread_mutex_init(&self->_lock, NULL);
    self->_pixelFormat = 80; // BGRA8Unorm
    self->_maximumDrawableCount = 3;
    self->_framebufferOnly = self->_displaySyncEnabled = self->_allowsNextDrawableTimeout = YES;
}
- (id) init { if ((self = [super init])) begin(self); return self; }
- (id) initWithLayer: (id) other { if ((self = [super initWithLayer: other])) begin(self); return self; }
- (void) dealloc {
    [(id) __atomic_exchange_n(&_pendingImage, (void *) 0, __ATOMIC_ACQ_REL) release];
    [_device release]; [_texture release]; CGColorSpaceRelease(_colorspace); pthread_mutex_destroy(&_lock);
    [super dealloc];
}
- (void) _lbNoTexture { pthread_mutex_lock(&_lock); id old = _texture; _texture = nil; pthread_mutex_unlock(&_lock); [old release]; }
- (id) device { return _device; }
- (void) setDevice: (id) d { if (d != _device) { id old = _device; _device = [d retain]; [old release]; [self _lbNoTexture]; } }
- (id) preferredDevice { return _device; }
- (unsigned long) pixelFormat { return _pixelFormat; }
- (void) setPixelFormat: (unsigned long) f { if (f != _pixelFormat) { _pixelFormat = f; [self _lbNoTexture]; } }
- (BOOL) framebufferOnly { return _framebufferOnly; }
- (void) setFramebufferOnly: (BOOL) f { _framebufferOnly = f; }
- (CGSize) drawableSize {
    if (_drawableSize.width > 0 && _drawableSize.height > 0) return _drawableSize;
    CGSize s = [self bounds].size; CGFloat scale = [self contentsScale]; if (!(scale > 0)) scale = 1;
    return CGSizeMake(s.width * scale, s.height * scale);
}
- (void) setDrawableSize: (CGSize) s { _drawableSize = s; }
- (CGColorSpaceRef) colorspace { return _colorspace; }
- (void) setColorspace: (CGColorSpaceRef) c { CGColorSpaceRetain(c); CGColorSpaceRelease(_colorspace); _colorspace = c; }
- (BOOL) presentsWithTransaction { return _presentsWithTransaction; }
- (void) setPresentsWithTransaction: (BOOL) p { _presentsWithTransaction = p; }
- (BOOL) displaySyncEnabled { return _displaySyncEnabled; }
- (void) setDisplaySyncEnabled: (BOOL) p { _displaySyncEnabled = p; }
- (BOOL) allowsNextDrawableTimeout { return _allowsNextDrawableTimeout; }
- (void) setAllowsNextDrawableTimeout: (BOOL) p { _allowsNextDrawableTimeout = p; }
- (BOOL) wantsExtendedDynamicRangeContent { return _extended; }
- (void) setWantsExtendedDynamicRangeContent: (BOOL) p { _extended = p; }
- (unsigned long) maximumDrawableCount { return _maximumDrawableCount; }
- (void) setMaximumDrawableCount: (unsigned long) n { _maximumDrawableCount = n; }
- (void) removeAllPresentedTextures {}
// for QuartzCore's walk over the layers of a window: what is presented is shown at once, nothing waits for a frame
- (void) prepareRender {}
- (BOOL) hasQueuedDrawables { return NO; }

// The contents are what is presented. The view of the layer draws as any view does (that is how Logic asks for a new picture of its own),
// and what it leaves in its bitmap is not shown.
- (void) setContents: (id) contents { if ([contents isKindOfClass: [LBMetalLayerImage class]]) [super setContents: contents]; }

- (id) nextDrawable {
    if (_device == nil) return nil;
    CGSize size = [self drawableSize];
    unsigned long w = MAX(1, (unsigned long) ceil(size.width - 0.001)), h = MAX(1, (unsigned long) ceil(size.height - 0.001));
    pthread_mutex_lock(&_lock);
    if (_texture == nil || w != ASK(unsigned long, _texture, "width") || h != ASK(unsigned long, _texture, "height")) {
        [_texture release];
        id d = ((id (*)(id, SEL, unsigned long, unsigned long, unsigned long, BOOL)) objc_msgSend)((id) objc_getClass("MTLTextureDescriptor"),
            sel_registerName("texture2DDescriptorWithPixelFormat:width:height:mipmapped:"), _pixelFormat, w, h, NO);
        TELL(d, "setUsage:", unsigned long, 5); // render target, shader read
        _texture = ((id (*)(id, SEL, id)) objc_msgSend)(_device, sel_registerName("newTextureWithDescriptor:"), d);
    }
    LBMetalDrawable *drawable = nil;
    if (_texture != nil) { drawable = [[LBMetalDrawable new] autorelease]; drawable->_texture = [_texture retain]; drawable->_layer = [self retain]; }
    pthread_mutex_unlock(&_lock);
    return drawable;
}
static void show(CAMetalLayer *self, LBMetalLayerImage *image) {
    [self setContents: image];
    __atomic_store_n(&self->_shownTexture, [image _lbGpuTextureId], __ATOMIC_RELEASE);
}
- (void) _lbPresent: (id) texture {
    uint64_t number = ASK(uint64_t, texture, "_lbGpuTextureId");
    if (number != 0 && __atomic_load_n(&_shownTexture, __ATOMIC_ACQUIRE) == number && ASK(BOOL, texture, "_lbPixelsChanged")) return;
    LBMetalLayerImage *image = [LBMetalLayerImage new];
    image->_texture = [texture retain];
    if (pthread_main_np()) { show(self, image); [image release]; return; }
    id previous = (id) __atomic_exchange_n(&_pendingImage, (void *) image, __ATOMIC_ACQ_REL);
    if (previous != nil) { [previous release]; return; } // the one on its way takes the newer image along
    [self retain];
    dispatch_async(dispatch_get_main_queue(), ^{
        id newest = (id) __atomic_exchange_n(&_pendingImage, (void *) 0, __ATOMIC_ACQ_REL);
        if (newest != nil) { show(self, newest); [newest release]; }
        [self release];
    });
}
@end

// ---- MetalPerformanceShaders ----
EXPORTED @interface MPSImageGaussianBlur : NSObject { @package id _device; float _sigma; unsigned long _edgeMode; }
@end
@implementation MPSImageGaussianBlur
- (id) initWithDevice: (id) device sigma: (float) sigma { if ((self = [super init])) { _device = [device retain]; _sigma = sigma; } return self; }
- (id) initWithDevice: (id) device { return [self initWithDevice: device sigma: 0]; }
- (void) dealloc { [_device release]; [super dealloc]; }
- (id) copyWithZone: (NSZone *) zone { MPSImageGaussianBlur *b = [[[self class] alloc] initWithDevice: _device sigma: _sigma]; b->_edgeMode = _edgeMode; return b; }
- (float) sigma { return _sigma; }
- (id) device { return _device; }
- (unsigned long) edgeMode { return _edgeMode; }
- (void) setEdgeMode: (unsigned long) m { _edgeMode = m; }
- (void) setLabel: (id) l {}
- (void) encodeToCommandBuffer: (id) buffer sourceTexture: (id) source destinationTexture: (id) destination {
    ((void (*)(id, SEL, id, id, float)) objc_msgSend)(buffer, sel_registerName("_lbBlur:to:sigma:"), source, destination, _sigma);
}
@end
EXPORTED BOOL MPSSupportsMTLDevice(id device) { return device != nil; }
