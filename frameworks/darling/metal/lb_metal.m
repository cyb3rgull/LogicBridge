// LogicBridge: Metal.framework on Direct3D 11.
//
// The Metal objects Logic and its frameworks use - device, command queue and buffer, render command encoder, buffers,
// textures, samplers, libraries, functions and render pipeline states - with the descriptor classes programs create
// themselves. Rendering happens on the GPU of the host (runtime/lb_metal_host.hpp): a command buffer is recorded as
// one stream and committed in one call; textures live on the GPU, and the window compositor draws a presented drawable
// from there.
//
// Shaders: a library's Metal AIR is translated to HLSL ahead of time by tools/air2hlsl.py into $LB_METAL_CACHE/<sha1
// of the .metallib>/; a function that has no translation is reported and the pipeline that needs it is not created
// (an NSError, as Metal does for a failing pipeline), so nothing pretends to draw.
//
// What is not implemented answers honestly: unknown messages are logged once per selector and return 0/nil.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

#include "lb_metal_types.h"

// Metal's MTLRegion: origin x, y, z and size width, height, depth.
typedef struct { NSUInteger x, y, z, w, h, d; } LBMTLRegion;

extern uint32_t lbws_gpu_available(void) __attribute__((weak_import));
extern void lbws_gpu_texture_release(uint64_t id) __attribute__((weak_import));
extern uint32_t lbws_mtl_texture_create(uint64_t id, uint32_t w, uint32_t h, uint32_t format, uint32_t usage) __attribute__((weak_import));
extern void lbws_mtl_texture_replace(uint64_t id, const void *bytes, uint32_t rowBytes, uint32_t x, uint32_t y, uint32_t w, uint32_t h)
    __attribute__((weak_import));
extern uint64_t lbws_mtl_shader_create(uint32_t stage, const char *hlsl, const char *entry) __attribute__((weak_import));
extern uint64_t lbws_mtl_sampler_create(const LBMtlSamplerDesc *desc) __attribute__((weak_import));
extern uint64_t lbws_mtl_pipeline_create(const LBMtlPipelineDesc *desc) __attribute__((weak_import));
extern void lbws_mtl_submit(const void *stream, uint32_t length) __attribute__((weak_import));
// R554 (depth, multisampling, mipmaps, arrays, reading back): a host without them answers as before
extern void lbws_gpu_texture_changed(uint64_t id) __attribute__((weak_import));
extern uint32_t lbws_mtl_texture_create2(uint64_t id, const LBMtlTextureDesc *desc) __attribute__((weak_import));
extern void lbws_mtl_texture_replace2(uint64_t id, const void *bytes, uint32_t rowBytes, const uint32_t *region) __attribute__((weak_import));
extern uint32_t lbws_mtl_texture_read(uint64_t id, void *bytes, uint32_t rowBytes, const uint32_t *region) __attribute__((weak_import));

static BOOL LBMtlTrace(void) {
    static int on = -1;
    if (on < 0)
        on = getenv("LB_TRACE_METAL") != NULL;
    return on;
}

// ------------------------------------------------------------------------------------------------ honest stubs
// A message no class here implements: logged once per class and selector, answered with 0 / nil.
static void LBMtlMissing(id self, SEL sel) {
    static NSMutableSet *seen;
    @synchronized ([NSObject class]) {
        if (seen == nil)
            seen = [NSMutableSet new];
        NSString *key = [NSString stringWithFormat: @"%s %s", object_getClassName(self), sel_getName(sel)];
        if ([seen containsObject: key])
            return;
        [seen addObject: key];
    }
    fprintf(stderr, "LB_METAL not implemented: -[%s %s] (answered with 0/nil)\n", object_getClassName(self), sel_getName(sel));
}

@interface LBMtlObject : NSObject {
@public
    NSString *_label;
}
@end
@implementation LBMtlObject
- (NSString *) label { return _label; }
- (void) setLabel: (NSString *) label { [_label autorelease]; _label = [label copy]; }
- (NSMethodSignature *) methodSignatureForSelector: (SEL) sel {
    NSMethodSignature *s = [super methodSignatureForSelector: sel];
    return s != nil ? s : [NSMethodSignature signatureWithObjCTypes: "@@:"];
}
- (void) forwardInvocation: (NSInvocation *) invocation {
    LBMtlMissing(self, [invocation selector]);
    id zero = nil;
    if ([[invocation methodSignature] methodReturnLength] == sizeof(id))
        [invocation setReturnValue: &zero];
}
- (void) dealloc { [_label release]; [super dealloc]; }
@end

// ------------------------------------------------------------------------------------------------ descriptors
@interface MTLTextureDescriptor : NSObject <NSCopying>
@property (nonatomic) NSUInteger pixelFormat, width, height, depth, mipmapLevelCount, sampleCount, arrayLength, textureType;
@property (nonatomic) NSUInteger usage, storageMode, resourceOptions, cpuCacheMode, hazardTrackingMode;
@property (nonatomic) BOOL allowGPUOptimizedContents;
+ (instancetype) texture2DDescriptorWithPixelFormat: (NSUInteger) format width: (NSUInteger) w height: (NSUInteger) h mipmapped: (BOOL) mip;
@end
@implementation MTLTextureDescriptor
- (instancetype) init {
    if ((self = [super init])) {
        _pixelFormat = 80; _width = _height = _depth = 1; _mipmapLevelCount = 1; _sampleCount = 1; _arrayLength = 1;
        _textureType = 2; _usage = 1; _allowGPUOptimizedContents = YES;
    }
    return self;
}
+ (instancetype) texture2DDescriptorWithPixelFormat: (NSUInteger) format width: (NSUInteger) w height: (NSUInteger) h mipmapped: (BOOL) mip {
    MTLTextureDescriptor *d = [[[self alloc] init] autorelease];
    d.pixelFormat = format; d.width = w; d.height = h;
    if (mip) { NSUInteger n = 1, m = MAX(w, h); while (m > 1) { m >>= 1; n++; } d.mipmapLevelCount = n; }
    return d;
}
- (id) copyWithZone: (NSZone *) zone {
    MTLTextureDescriptor *d = [[[self class] alloc] init];
    d.pixelFormat = _pixelFormat; d.width = _width; d.height = _height; d.depth = _depth; d.mipmapLevelCount = _mipmapLevelCount;
    d.sampleCount = _sampleCount; d.arrayLength = _arrayLength; d.textureType = _textureType; d.usage = _usage;
    d.storageMode = _storageMode; d.resourceOptions = _resourceOptions; d.cpuCacheMode = _cpuCacheMode;
    return d;
}
@end

@interface MTLSamplerDescriptor : NSObject <NSCopying>
@property (nonatomic) NSUInteger minFilter, magFilter, mipFilter, sAddressMode, tAddressMode, rAddressMode, maxAnisotropy;
@property (nonatomic) NSUInteger compareFunction, borderColor;
@property (nonatomic) float lodMinClamp, lodMaxClamp;
@property (nonatomic) BOOL normalizedCoordinates, supportArgumentBuffers, lodAverage;
@property (nonatomic, copy) NSString *label;
@end
@implementation MTLSamplerDescriptor
- (instancetype) init {
    if ((self = [super init])) { _maxAnisotropy = 1; _lodMaxClamp = 3.402823466e38f; _normalizedCoordinates = YES; _compareFunction = 0;
        _sAddressMode = _tAddressMode = _rAddressMode = 0; }
    return self;
}
- (id) copyWithZone: (NSZone *) zone {
    MTLSamplerDescriptor *d = [[[self class] alloc] init];
    d.minFilter = _minFilter; d.magFilter = _magFilter; d.mipFilter = _mipFilter; d.sAddressMode = _sAddressMode; d.tAddressMode = _tAddressMode;
    d.rAddressMode = _rAddressMode; d.maxAnisotropy = _maxAnisotropy; d.lodMinClamp = _lodMinClamp; d.lodMaxClamp = _lodMaxClamp;
    d.normalizedCoordinates = _normalizedCoordinates; d.borderColor = _borderColor; d.compareFunction = _compareFunction; d.label = _label;
    return d;
}
@end

@interface MTLRenderPipelineColorAttachmentDescriptor : NSObject <NSCopying>
@property (nonatomic) NSUInteger pixelFormat, writeMask, rgbBlendOperation, alphaBlendOperation;
@property (nonatomic) NSUInteger sourceRGBBlendFactor, destinationRGBBlendFactor, sourceAlphaBlendFactor, destinationAlphaBlendFactor;
@property (nonatomic, getter=isBlendingEnabled) BOOL blendingEnabled;
@end
@implementation MTLRenderPipelineColorAttachmentDescriptor
- (instancetype) init {
    if ((self = [super init])) { _writeMask = 0xF; _sourceRGBBlendFactor = _sourceAlphaBlendFactor = 1; }
    return self;
}
- (id) copyWithZone: (NSZone *) zone {
    MTLRenderPipelineColorAttachmentDescriptor *d = [[[self class] alloc] init];
    d.pixelFormat = _pixelFormat; d.writeMask = _writeMask; d.rgbBlendOperation = _rgbBlendOperation; d.alphaBlendOperation = _alphaBlendOperation;
    d.sourceRGBBlendFactor = _sourceRGBBlendFactor; d.destinationRGBBlendFactor = _destinationRGBBlendFactor;
    d.sourceAlphaBlendFactor = _sourceAlphaBlendFactor; d.destinationAlphaBlendFactor = _destinationAlphaBlendFactor;
    d.blendingEnabled = _blendingEnabled;
    return d;
}
@end

// An array of attachment descriptors that makes its elements on first access (Metal's behaviour).
@interface LBMtlAttachmentArray : NSObject {
@public
    Class _elementClass;
    NSMutableDictionary *_elements;
}
@end
@implementation LBMtlAttachmentArray
- (instancetype) initWithClass: (Class) cls { if ((self = [super init])) { _elementClass = cls; _elements = [NSMutableDictionary new]; } return self; }
- (id) objectAtIndexedSubscript: (NSUInteger) i {
    NSNumber *k = @(i);
    id e = [_elements objectForKey: k];
    if (e == nil) { e = [[[_elementClass alloc] init] autorelease]; [_elements setObject: e forKey: k]; }
    return e;
}
- (void) setObject: (id) obj atIndexedSubscript: (NSUInteger) i {
    if (obj != nil) [_elements setObject: [[obj copy] autorelease] forKey: @(i)]; else [_elements removeObjectForKey: @(i)];
}
- (void) dealloc { [_elements release]; [super dealloc]; }
@end
@interface MTLRenderPipelineColorAttachmentDescriptorArray : LBMtlAttachmentArray
@end
@implementation MTLRenderPipelineColorAttachmentDescriptorArray
@end

@interface MTLFunctionConstantValues : NSObject <NSCopying> {
@public
    NSMutableDictionary *_values;
}
- (void) setConstantValue: (const void *) value type: (NSUInteger) type atIndex: (NSUInteger) index;
- (void) setConstantValue: (const void *) value type: (NSUInteger) type withName: (NSString *) name;
- (void) setConstantValues: (const void *) values type: (NSUInteger) type withRange: (NSRange) range;
- (void) reset;
@end
@implementation MTLFunctionConstantValues
- (instancetype) init { if ((self = [super init])) _values = [NSMutableDictionary new]; return self; }
static NSUInteger LBMtlDataTypeSize(NSUInteger type) {
    switch (type) { case 53: return 1; /* bool */ case 3: return 4; case 4: return 8; case 5: return 12; case 6: return 16;
    case 29: return 4; case 33: return 4; case 41: return 2; case 45: return 1; case 49: return 1; default: return 4; }
}
- (void) setConstantValue: (const void *) value type: (NSUInteger) type atIndex: (NSUInteger) index {
    [_values setObject: [NSData dataWithBytes: value length: LBMtlDataTypeSize(type)] forKey: @(index)];
}
- (void) setConstantValue: (const void *) value type: (NSUInteger) type withName: (NSString *) name {
    [_values setObject: [NSData dataWithBytes: value length: LBMtlDataTypeSize(type)] forKey: name];
}
- (void) setConstantValues: (const void *) values type: (NSUInteger) type withRange: (NSRange) range {
    NSUInteger size = LBMtlDataTypeSize(type);
    for (NSUInteger i = 0; i < range.length; i++)
        [_values setObject: [NSData dataWithBytes: (const char *) values + i * size length: size] forKey: @(range.location + i)];
}
- (void) reset { [_values removeAllObjects]; }
- (id) copyWithZone: (NSZone *) zone { MTLFunctionConstantValues *c = [[[self class] alloc] init]; [c->_values addEntriesFromDictionary: _values]; return c; }
- (void) dealloc { [_values release]; [super dealloc]; }
@end

@interface MTLRenderPipelineDescriptor : NSObject <NSCopying>
@property (nonatomic, copy) NSString *label;
@property (nonatomic, retain) id vertexFunction, fragmentFunction, vertexDescriptor;
@property (nonatomic, readonly) MTLRenderPipelineColorAttachmentDescriptorArray *colorAttachments;
@property (nonatomic) NSUInteger depthAttachmentPixelFormat, stencilAttachmentPixelFormat, sampleCount, rasterSampleCount, inputPrimitiveTopology;
@property (nonatomic, getter=isAlphaToCoverageEnabled) BOOL alphaToCoverageEnabled;
@property (nonatomic, getter=isAlphaToOneEnabled) BOOL alphaToOneEnabled;
@property (nonatomic, getter=isRasterizationEnabled) BOOL rasterizationEnabled;
@property (nonatomic) BOOL supportIndirectCommandBuffers;
- (void) reset;
@end
@implementation MTLRenderPipelineDescriptor
- (instancetype) init {
    if ((self = [super init])) {
        _colorAttachments = [[MTLRenderPipelineColorAttachmentDescriptorArray alloc] initWithClass: [MTLRenderPipelineColorAttachmentDescriptor class]];
        _sampleCount = _rasterSampleCount = 1; _rasterizationEnabled = YES;
    }
    return self;
}
- (void) reset { [_colorAttachments->_elements removeAllObjects]; self.vertexFunction = nil; self.fragmentFunction = nil; }
- (id) copyWithZone: (NSZone *) zone {
    MTLRenderPipelineDescriptor *d = [[[self class] alloc] init];
    d.label = _label; d.vertexFunction = _vertexFunction; d.fragmentFunction = _fragmentFunction; d.vertexDescriptor = _vertexDescriptor;
    d.depthAttachmentPixelFormat = _depthAttachmentPixelFormat; d.stencilAttachmentPixelFormat = _stencilAttachmentPixelFormat;
    d.sampleCount = _sampleCount; d.rasterSampleCount = _rasterSampleCount; d.inputPrimitiveTopology = _inputPrimitiveTopology;
    d.alphaToCoverageEnabled = _alphaToCoverageEnabled; d.alphaToOneEnabled = _alphaToOneEnabled; d.rasterizationEnabled = _rasterizationEnabled;
    for (NSNumber *k in _colorAttachments->_elements) [d.colorAttachments setObject: [_colorAttachments->_elements objectForKey: k] atIndexedSubscript: [k unsignedIntegerValue]];
    return d;
}
- (void) dealloc { [_label release]; [_vertexFunction release]; [_fragmentFunction release]; [_vertexDescriptor release]; [_colorAttachments release]; [super dealloc]; }
@end

typedef struct { double red, green, blue, alpha; } LBMTLClearColor;


@interface MTLRenderPassAttachmentDescriptor : NSObject <NSCopying>
@property (nonatomic, retain) id texture, resolveTexture;
@property (nonatomic) NSUInteger level, slice, depthPlane, loadAction, storeAction, resolveLevel, resolveSlice;
@end
@implementation MTLRenderPassAttachmentDescriptor
- (id) copyWithZone: (NSZone *) zone {
    MTLRenderPassAttachmentDescriptor *d = [[[self class] alloc] init];
    d.texture = _texture; d.level = _level; d.slice = _slice; d.depthPlane = _depthPlane; d.loadAction = _loadAction; d.storeAction = _storeAction;
    d.resolveTexture = _resolveTexture; d.resolveLevel = _resolveLevel; d.resolveSlice = _resolveSlice;
    return d;
}
- (void) dealloc { [_texture release]; [_resolveTexture release]; [super dealloc]; }
@end
@interface MTLRenderPassColorAttachmentDescriptor : MTLRenderPassAttachmentDescriptor
@property (nonatomic) LBMTLClearColor clearColor;
@end
@implementation MTLRenderPassColorAttachmentDescriptor
- (instancetype) init { if ((self = [super init])) _clearColor = (LBMTLClearColor) {0, 0, 0, 1}; return self; }
- (id) copyWithZone: (NSZone *) zone { MTLRenderPassColorAttachmentDescriptor *d = [super copyWithZone: zone]; d.clearColor = _clearColor; return d; }
@end
@interface MTLRenderPassDepthAttachmentDescriptor : MTLRenderPassAttachmentDescriptor
@property (nonatomic) double clearDepth;
@end
@implementation MTLRenderPassDepthAttachmentDescriptor
- (instancetype) init { if ((self = [super init])) _clearDepth = 1; return self; }
- (id) copyWithZone: (NSZone *) zone { MTLRenderPassDepthAttachmentDescriptor *d = [super copyWithZone: zone]; d.clearDepth = _clearDepth; return d; }
@end
@interface MTLRenderPassStencilAttachmentDescriptor : MTLRenderPassAttachmentDescriptor
@property (nonatomic) uint32_t clearStencil;
@end
@implementation MTLRenderPassStencilAttachmentDescriptor
@end
@interface MTLRenderPassColorAttachmentDescriptorArray : LBMtlAttachmentArray
@end
@implementation MTLRenderPassColorAttachmentDescriptorArray
@end

@interface MTLRenderPassDescriptor : NSObject <NSCopying>
@property (nonatomic, readonly) MTLRenderPassColorAttachmentDescriptorArray *colorAttachments;
@property (nonatomic, copy) MTLRenderPassDepthAttachmentDescriptor *depthAttachment;
@property (nonatomic, copy) MTLRenderPassStencilAttachmentDescriptor *stencilAttachment;
@property (nonatomic) NSUInteger renderTargetWidth, renderTargetHeight, defaultRasterSampleCount, renderTargetArrayLength;
+ (instancetype) renderPassDescriptor;
@end
@implementation MTLRenderPassDescriptor
+ (instancetype) renderPassDescriptor { return [[[self alloc] init] autorelease]; }
- (instancetype) init {
    if ((self = [super init])) {
        _colorAttachments = [[MTLRenderPassColorAttachmentDescriptorArray alloc] initWithClass: [MTLRenderPassColorAttachmentDescriptor class]];
        _depthAttachment = [MTLRenderPassDepthAttachmentDescriptor new];
        _stencilAttachment = [MTLRenderPassStencilAttachmentDescriptor new];
    }
    return self;
}
- (id) copyWithZone: (NSZone *) zone {
    MTLRenderPassDescriptor *d = [[[self class] alloc] init];
    for (NSNumber *k in _colorAttachments->_elements) [d.colorAttachments setObject: [_colorAttachments->_elements objectForKey: k] atIndexedSubscript: [k unsignedIntegerValue]];
    d.depthAttachment = _depthAttachment; d.stencilAttachment = _stencilAttachment;
    return d;
}
- (void) dealloc { [_colorAttachments release]; [_depthAttachment release]; [_stencilAttachment release]; [super dealloc]; }
@end

@interface MTLDepthStencilDescriptor : NSObject <NSCopying>
@property (nonatomic) NSUInteger depthCompareFunction;
@property (nonatomic, getter=isDepthWriteEnabled) BOOL depthWriteEnabled;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) id frontFaceStencil, backFaceStencil;
@end
@implementation MTLDepthStencilDescriptor
- (instancetype) init { if ((self = [super init])) _depthCompareFunction = 7; return self; }
- (id) copyWithZone: (NSZone *) zone { MTLDepthStencilDescriptor *d = [[[self class] alloc] init]; d.depthCompareFunction = _depthCompareFunction; d.depthWriteEnabled = _depthWriteEnabled; return d; }
@end

// ------------------------------------------------------------------------------------------------ resources
static uint64_t LBMtlNewTextureId(void) {
    static uint64_t next;
    return 0x7E00000000000000ull | __sync_add_and_fetch(&next, 1);
}

@interface LBMTLBuffer : LBMtlObject {
@public
    void *_bytes;
    NSUInteger _length;
    id _device;
    BOOL _borrowed;                             // newBufferWithBytesNoCopy: the memory is the caller's
    void (^_deallocator)(void *, NSUInteger);
}
@end
@implementation LBMTLBuffer
- (void *) contents { return _bytes; }
- (NSUInteger) length { return _length; }
- (NSUInteger) allocatedSize { return _length; }
- (id) device { return _device; }
- (NSUInteger) storageMode { return 0; }
- (NSUInteger) cpuCacheMode { return 0; }
- (NSUInteger) resourceOptions { return 0; }
- (void) didModifyRange: (NSRange) range {}
- (uint64_t) gpuAddress { return (uint64_t) (uintptr_t) _bytes; }
- (NSUInteger) setPurgeableState: (NSUInteger) state { return 1; }
- (void) dealloc { if (!_borrowed) free(_bytes); if (_deallocator) { _deallocator(_bytes, _length); [_deallocator release]; } [super dealloc]; }
@end

@interface LBMTLTexture : LBMtlObject {
@public
    uint64_t _id;
    NSUInteger _width, _height, _pixelFormat, _usage, _samples, _mips, _layers, _type, _storage;
    BOOL _onGPU;
    id _device;
}
@end
@implementation LBMTLTexture
- (NSUInteger) width { return _width; }
- (NSUInteger) height { return _height; }
- (NSUInteger) depth { return 1; }
- (NSUInteger) pixelFormat { return _pixelFormat; }
- (NSUInteger) usage { return _usage; }
// what a layer shows of it is to be drawn again (the companion's metal_layer.m)
- (BOOL) _lbPixelsChanged { if (lbws_gpu_texture_changed == NULL) return NO; lbws_gpu_texture_changed(_id); return YES; }
- (NSUInteger) textureType { return _type; }
- (NSUInteger) mipmapLevelCount { return _mips; }
- (NSUInteger) sampleCount { return _samples; }
- (NSUInteger) arrayLength { return _layers; }
- (NSUInteger) storageMode { return _storage; }
- (BOOL) isFramebufferOnly { return NO; }
- (id) device { return _device; }
- (uint64_t) _lbGpuTextureId { return _onGPU ? _id : 0; }
- (size_t) _lbGpuWidth { return _width; }
- (size_t) _lbGpuHeight { return _height; }
// Metal's region is three NSUIntegers of origin and three of size.
- (void) replaceRegion: (LBMTLRegion) region mipmapLevel: (NSUInteger) level withBytes: (const void *) bytes
           bytesPerRow: (NSUInteger) rowBytes {
    if (level != 0) {
        [self replaceRegion: region mipmapLevel: level slice: 0 withBytes: bytes bytesPerRow: rowBytes bytesPerImage: 0];
        return;
    }
    if (!_onGPU || lbws_mtl_texture_replace == NULL)
        return;
    if (getenv("LB_TRACE_METAL_BYTES") && bytes != NULL) {
        // The texels of the middle row, as stored (BGRA for format 80).
        const uint8_t *row = (const uint8_t *) bytes + rowBytes * (region.h / 2);
        fprintf(stderr, "LB_METAL texture %llx replace %lux%lu row %lu:", (unsigned long long) _id, (unsigned long) region.w,
                (unsigned long) region.h, (unsigned long) region.h / 2);
        for (NSUInteger x = 0; x < region.w && x < 24; x++) fprintf(stderr, " %02x%02x%02x%02x", row[4*x], row[4*x+1], row[4*x+2], row[4*x+3]);
        fprintf(stderr, "\n");
    }
    lbws_mtl_texture_replace(_id, bytes, (uint32_t) rowBytes, (uint32_t) region.x, (uint32_t) region.y, (uint32_t) region.w, (uint32_t) region.h);
}
- (void) replaceRegion: (LBMTLRegion) region mipmapLevel: (NSUInteger) level slice: (NSUInteger) slice
             withBytes: (const void *) bytes bytesPerRow: (NSUInteger) rowBytes bytesPerImage: (NSUInteger) imageBytes {
    if (slice == 0 && level == 0) {
        [self replaceRegion: region mipmapLevel: 0 withBytes: bytes bytesPerRow: rowBytes];
        return;
    }
    uint32_t r[6] = {(uint32_t) region.x, (uint32_t) region.y, (uint32_t) region.w, (uint32_t) region.h, (uint32_t) level, (uint32_t) slice};
    if (_onGPU && bytes != NULL && lbws_mtl_texture_replace2 != NULL)
        lbws_mtl_texture_replace2(_id, bytes, (uint32_t) rowBytes, r);
}
- (void) getBytes: (void *) bytes bytesPerRow: (NSUInteger) rowBytes bytesPerImage: (NSUInteger) imageBytes fromRegion: (LBMTLRegion) region
      mipmapLevel: (NSUInteger) level slice: (NSUInteger) slice {
    uint32_t r[6] = {(uint32_t) region.x, (uint32_t) region.y, (uint32_t) region.w, (uint32_t) region.h, (uint32_t) level, (uint32_t) slice};
    if (!_onGPU || bytes == NULL || lbws_mtl_texture_read == NULL || !lbws_mtl_texture_read(_id, bytes, (uint32_t) rowBytes, r))
        fprintf(stderr, "LB_METAL texture %llx could not be read back\n", (unsigned long long) _id);
}
- (void) getBytes: (void *) bytes bytesPerRow: (NSUInteger) rowBytes fromRegion: (LBMTLRegion) region mipmapLevel: (NSUInteger) level {
    [self getBytes: bytes bytesPerRow: rowBytes bytesPerImage: 0 fromRegion: region mipmapLevel: level slice: 0];
}
- (void) dealloc {
    if (_onGPU && lbws_gpu_texture_release != NULL)
        lbws_gpu_texture_release(_id);
    [super dealloc];
}
@end

@interface LBMTLSamplerState : LBMtlObject {
@public
    uint64_t _handle;
    id _device;
}
@end
@implementation LBMTLSamplerState
- (id) device { return _device; }
@end

static void LBMtlFillSampler(LBMtlSamplerDesc *d, NSUInteger s, NSUInteger t, NSUInteger r, NSUInteger mag, NSUInteger min, NSUInteger mip,
                             NSUInteger aniso, float lodMin, float lodMax, NSUInteger border) {
    // Metal's MTLSamplerAddressMode: 0 clamp to edge, 1 mirror clamp to edge, 2 repeat, 3 mirror repeat, 4 clamp to
    // zero, 5 clamp to border colour. The host's codes: 0 clamp to zero, 1 clamp to edge, 2 repeat, 3 mirrored, 4 border.
    static const uint32_t map[] = {1, 3, 2, 3, 0, 4};
    d->address[0] = map[s < 6 ? s : 0]; d->address[1] = map[t < 6 ? t : 0]; d->address[2] = map[r < 6 ? r : 0];
    d->mag = (uint32_t) mag; d->min = (uint32_t) min;
    d->mip = (uint32_t) (mip == 0 ? 0 : mip == 1 ? 1 : 2);
    d->anisotropy = (uint32_t) MAX(1, aniso); d->compare = 0; d->lodMin = lodMin; d->lodMax = lodMax; d->border = (float) border;
}

// ------------------------------------------------------------------------------------------------ libraries
static NSString *LBMtlSHA1(NSData *data);

@interface LBMTLFunction : LBMtlObject {
@public
    NSString *_name, *_hlsl;
    NSDictionary *_info;
    id _device;
    uint64_t _shader;
    NSMutableDictionary *_variants;   // definitions put before the text -> shader
}
@end
@implementation LBMTLFunction
- (NSString *) name { return _name; }
- (NSUInteger) functionType { NSString *s = [_info objectForKey: @"stage"]; return [s isEqualToString: @"vertex"] ? 1 : [s isEqualToString: @"kernel"] ? 3 : 2; }
- (id) device { return _device; }
- (NSDictionary *) functionConstantsDictionary { return @{}; }
- (NSArray *) vertexAttributes { return @[]; }
- (NSArray *) stageInputAttributes { return @[]; }
- (uint64_t) _lbShader {
    if (_shader == 0 && lbws_mtl_shader_create != NULL)
        _shader = lbws_mtl_shader_create([self functionType] == 1 ? 0 : 1, [_hlsl UTF8String], [_name UTF8String]);
    return _shader;
}
// R562: the text for one case that Direct3D has to know beforehand: points drawn as squares, the size of a kernel's groups and what its texels are.
- (uint64_t) _lbShaderWith: (NSString *) definitions {
    @synchronized (self) {
        NSNumber *made = [_variants objectForKey: definitions];
        if (made == nil && lbws_mtl_shader_create != NULL) {
            made = [NSNumber numberWithUnsignedLongLong: lbws_mtl_shader_create((uint32_t) [self functionType] - 1, [[definitions stringByAppendingString: _hlsl] UTF8String], [_name UTF8String])];
            if (_variants == nil) _variants = [NSMutableDictionary new];
            [_variants setObject: made forKey: definitions];
        }
        return [made unsignedLongLongValue];
    }
}
- (void) dealloc { [_name release]; [_hlsl release]; [_info release]; [_variants release]; [super dealloc]; }
@end

@interface LBMTLLibrary : LBMtlObject {
@public
    NSString *_dir;
    NSArray *_names;
    id _device;
}
@end
@implementation LBMTLLibrary
- (NSArray *) functionNames { return _names; }
- (id) device { return _device; }
- (id) newFunctionWithName: (NSString *) name {
    NSString *hlslPath = [_dir stringByAppendingPathComponent: [name stringByAppendingPathExtension: @"hlsl"]];
    NSString *jsonPath = [_dir stringByAppendingPathComponent: [name stringByAppendingPathExtension: @"json"]];
    NSString *hlsl = [NSString stringWithContentsOfFile: hlslPath encoding: NSUTF8StringEncoding error: NULL];
    NSData *json = [NSData dataWithContentsOfFile: jsonPath];
    if (hlsl == nil || json == nil) {
        NSDictionary *report = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfFile: [_dir stringByAppendingPathComponent: @"library.json"]] ?: [NSData data]
                                                               options: 0 error: NULL];
        NSString *why = [[report objectForKey: @"refused"] objectForKey: name];
        fprintf(stderr, "LB_METAL function %s has no translation%s%s\n", [name UTF8String], why ? ": " : "", why ? [why UTF8String] : "");
        return nil;
    }
    LBMTLFunction *f = [LBMTLFunction new];
    f->_name = [name copy]; f->_hlsl = [hlsl retain]; f->_info = [[NSJSONSerialization JSONObjectWithData: json options: 0 error: NULL] retain];
    f->_device = _device;
    if (LBMtlTrace())
        fprintf(stderr, "LB_METAL function %s (%s)\n", [name UTF8String], [[f->_info objectForKey: @"stage"] UTF8String]);
    return f;
}
// A function with constants: the text reads them as MTL_FC_<index>.
- (id) newFunctionWithName: (NSString *) name constantValues: (MTLFunctionConstantValues *) values error: (NSError **) error {
    LBMTLFunction *f = [self newFunctionWithName: name];
    NSMutableString *head = [NSMutableString string];
    for (NSDictionary *c in f != nil ? [f->_info objectForKey: @"functionConstants"] : nil) {
        NSData *v = values != nil ? [values->_values objectForKey: [c objectForKey: @"index"]] : nil;
        if (v == nil && values != nil) v = [values->_values objectForKey: [c objectForKey: @"name"]];
        int32_t n = 0;
        if (v != nil) memcpy(&n, [v bytes], MIN(sizeof n, [v length]));
        [head appendFormat: @"#define MTL_FC_%@ %d\n", [c objectForKey: @"index"], n];
    }
    if ([head length] > 0) { NSString *all = [[head stringByAppendingString: f->_hlsl] retain]; [f->_hlsl release]; f->_hlsl = all; }
    if (f == nil && error) *error = [NSError errorWithDomain: @"MTLLibraryErrorDomain" code: 5 userInfo: @{NSLocalizedDescriptionKey: @"function not translated"}];
    return f;
}
- (void) newFunctionWithName: (NSString *) name constantValues: (id) values completionHandler: (void (^)(id, NSError *)) handler {
    NSError *error = nil;
    id f = [self newFunctionWithName: name constantValues: values error: &error];
    handler(f, error);
    [f release];
}
- (void) dealloc { [_dir release]; [_names release]; [super dealloc]; }
@end

// ------------------------------------------------------------------------------------------------ pipelines
@interface LBMTLRenderPipelineState : LBMtlObject {
@public
    uint64_t _handle, _points;   // _points: for points of more than one pixel, which are drawn as two triangles each
    id _device;
}
@end
@implementation LBMTLRenderPipelineState
- (id) device { return _device; }
- (NSUInteger) maxTotalThreadsPerThreadgroup { return 0; }
- (BOOL) supportIndirectCommandBuffers { return NO; }
@end

@interface LBMTLComputePipelineState : LBMtlObject {
@public
    LBMTLFunction *_function;
    id _device;
    uint32_t _constCount, _constRegister[4];   // samplers written in the shader itself
    uint64_t _const[4];
}
@end
@implementation LBMTLComputePipelineState
- (id) device { return _device; }
- (NSUInteger) threadExecutionWidth { return 32; }
- (NSUInteger) maxTotalThreadsPerThreadgroup { return 1024; }
- (NSUInteger) staticThreadgroupMemoryLength { return 0; }
- (BOOL) supportIndirectCommandBuffers { return NO; }
- (void) dealloc { [_function release]; [super dealloc]; }
@end

@interface LBMTLDepthStencilState : LBMtlObject {
@public
    uint32_t _state[2];   // compare function, write
}
@end
@implementation LBMTLDepthStencilState
@end

// ------------------------------------------------------------------------------------------------ command encoding
enum { kOpBeginPass = 1, kOpEndPass = 2, kOpPipeline = 3, kOpViewport = 4, kOpBuffer = 5, kOpTexture = 6, kOpSampler = 7, kOpDraw = 8, kOpScissor = 9,
       kOpBeginPass2 = 10, kOpDepthState = 11, kOpRaster = 12, kOpDrawIndexed = 13, kOpMipmaps = 14, kOpCopy = 15, kOpBlur = 16, kOpBlendColor = 17,
       kOpComputePipeline = 18, kOpStorage = 19, kOpDispatch = 20 };

@interface LBMTLCommandBuffer : LBMtlObject {
@public
    NSMutableData *_stream;
    NSMutableArray *_completed, *_scheduled, *_drawables, *_retained;
    id _queue;
    NSUInteger _status;
}
- (void) _append: (uint32_t) op bytes: (const void *) bytes length: (uint32_t) length;
@end

typedef struct { const void *bytes; NSUInteger length; id buffer; NSUInteger offset; } LBMtlBinding;

@interface LBMTLRenderCommandEncoder : LBMtlObject {
@public
    LBMTLCommandBuffer *_buffer;   // not retained (the command buffer outlives its encoders' use)
    BOOL _ended;
    LBMTLBuffer *_bound[2][16];    // for a new offset alone (the command buffer retains them)
    LBMTLRenderPipelineState *_state;   // (retained by the command buffer)
    float _viewport[2];
}
@end
@implementation LBMTLRenderCommandEncoder
- (id) device { return [_buffer->_queue device]; }
- (void) setRenderPipelineState: (LBMTLRenderPipelineState *) state {
    _state = [state isKindOfClass: [LBMTLRenderPipelineState class]] ? state : nil;
    if (_state != nil) [_buffer->_retained addObject: _state];
    uint64_t h = _state != nil ? _state->_handle : 0;
    [_buffer _append: kOpPipeline bytes: &h length: 8];
}
- (void) setViewport: (struct { double x, y, w, h, znear, zfar; }) v { _viewport[0] = v.w; _viewport[1] = v.h; [_buffer _append: kOpViewport bytes: &v length: sizeof v]; }
- (void) setViewports: (const void *) v count: (NSUInteger) n { if (n > 0) { _viewport[0] = ((const double *) v)[2]; _viewport[1] = ((const double *) v)[3]; [_buffer _append: kOpViewport bytes: v length: 48]; } }
- (void) setScissorRect: (struct { NSUInteger x, y, w, h; }) r { uint32_t v[4] = {(uint32_t) r.x, (uint32_t) r.y, (uint32_t) r.w, (uint32_t) r.h}; [_buffer _append: kOpScissor bytes: v length: 16]; }
- (void) _bytes: (const void *) bytes length: (NSUInteger) length index: (NSUInteger) index stage: (uint32_t) stage {
    if (bytes == NULL || index > 15)
        return;
    static int traceBytes = -1;
    if (traceBytes < 0) traceBytes = getenv("LB_TRACE_METAL_BYTES") != NULL;
    if (traceBytes && length <= 320) {
        fprintf(stderr, "LB_METAL bytes stage %u index %lu:", stage, (unsigned long) index);
        for (NSUInteger i = 0; i + 4 <= length; i += 4) fprintf(stderr, " %g", *(const float *) ((const char *) bytes + i));
        fprintf(stderr, "\n");
    }
    NSMutableData *rec = [NSMutableData dataWithLength: 16];
    uint32_t *h = [rec mutableBytes]; h[0] = stage; h[1] = (uint32_t) index; h[2] = (uint32_t) length;
    [rec appendBytes: bytes length: length];
    [_buffer _append: kOpBuffer bytes: [rec bytes] length: (uint32_t) [rec length]];
}
- (void) setVertexBytes: (const void *) b length: (NSUInteger) l atIndex: (NSUInteger) i { [self _bytes: b length: l index: i stage: 0]; }
- (void) setFragmentBytes: (const void *) b length: (NSUInteger) l atIndex: (NSUInteger) i { [self _bytes: b length: l index: i stage: 1]; }
- (void) _buffer: (LBMTLBuffer *) buf offset: (NSUInteger) o index: (NSUInteger) i stage: (uint32_t) stage {
    if (i > 15) return;
    if (![buf isKindOfClass: [LBMTLBuffer class]]) { _bound[stage][i] = nil; return; }
    if (_bound[stage][i] != buf) { [_buffer->_retained addObject: buf]; _bound[stage][i] = buf; }
    if (o < buf->_length) [self _bytes: (char *) buf->_bytes + o length: buf->_length - o index: i stage: stage];
}
- (void) setVertexBuffer: (id) buf offset: (NSUInteger) o atIndex: (NSUInteger) i { [self _buffer: buf offset: o index: i stage: 0]; }
- (void) setFragmentBuffer: (id) buf offset: (NSUInteger) o atIndex: (NSUInteger) i { [self _buffer: buf offset: o index: i stage: 1]; }
- (void) setVertexBufferOffset: (NSUInteger) o atIndex: (NSUInteger) i { if (i < 16 && _bound[0][i] != nil) [self _buffer: _bound[0][i] offset: o index: i stage: 0]; }
- (void) setFragmentBufferOffset: (NSUInteger) o atIndex: (NSUInteger) i { if (i < 16 && _bound[1][i] != nil) [self _buffer: _bound[1][i] offset: o index: i stage: 1]; }
- (void) setVertexBuffers: (const id *) b offsets: (const NSUInteger *) o withRange: (NSRange) r { for (NSUInteger k = 0; k < r.length; k++) [self setVertexBuffer: b[k] offset: o[k] atIndex: r.location + k]; }
- (void) setFragmentBuffers: (const id *) b offsets: (const NSUInteger *) o withRange: (NSRange) r { for (NSUInteger k = 0; k < r.length; k++) [self setFragmentBuffer: b[k] offset: o[k] atIndex: r.location + k]; }
- (void) setFragmentTextures: (const id *) t withRange: (NSRange) r { for (NSUInteger k = 0; k < r.length; k++) [self setFragmentTexture: t[k] atIndex: r.location + k]; }
- (void) setFragmentSamplerStates: (const id *) t withRange: (NSRange) r { for (NSUInteger k = 0; k < r.length; k++) [self setFragmentSamplerState: t[k] atIndex: r.location + k]; }
- (void) _texture: (LBMTLTexture *) t index: (NSUInteger) i stage: (uint32_t) stage {
    struct { uint32_t stage, index; uint64_t tex; } r = {stage, (uint32_t) i, [t isKindOfClass: [LBMTLTexture class]] ? [t _lbGpuTextureId] : 0};
    if (t != nil) [_buffer->_retained addObject: t];
    if (LBMtlTrace() && getenv("LB_TRACE_METAL_BYTES")) fprintf(stderr, "LB_METAL uses texture %llx %lux%lu index %lu sampler next\n", (unsigned long long) r.tex, (unsigned long) [t width], (unsigned long) [t height], (unsigned long) i);
    [_buffer _append: kOpTexture bytes: &r length: sizeof r];
}
- (void) setFragmentTexture: (id) t atIndex: (NSUInteger) i { [self _texture: t index: i stage: 1]; }
- (void) setVertexTexture: (id) t atIndex: (NSUInteger) i { [self _texture: t index: i stage: 0]; }
- (void) _sampler: (LBMTLSamplerState *) s index: (NSUInteger) i stage: (uint32_t) stage {
    struct { uint32_t stage, index; uint64_t h; } r = {stage, (uint32_t) i, [s isKindOfClass: [LBMTLSamplerState class]] ? s->_handle : 0};
    if (LBMtlTrace() && getenv("LB_TRACE_METAL_BYTES")) fprintf(stderr, "LB_METAL uses sampler %llx index %lu\n", (unsigned long long) r.h, (unsigned long) i);
    [_buffer _append: kOpSampler bytes: &r length: sizeof r];
}
- (void) setFragmentSamplerState: (id) s atIndex: (NSUInteger) i { [self _sampler: s index: i stage: 1]; }
- (void) setVertexSamplerState: (id) s atIndex: (NSUInteger) i { [self _sampler: s index: i stage: 0]; }
// Metal's vertex_id counts from the first vertex drawn or includes the base vertex; Direct3D's leaves both out: such draws carry their numbers as indices.
- (void) _indexed: (NSUInteger) type count: (NSUInteger) count instances: (NSUInteger) n index: (uint32_t (^)(NSUInteger)) at {
    NSMutableData *rec = [NSMutableData dataWithLength: 16 + count * 4];
    uint32_t *v = [rec mutableBytes]; v[0] = (uint32_t) type; v[1] = (uint32_t) count; v[2] = 4; v[3] = (uint32_t) n;
    for (NSUInteger k = 0; k < count; k++) v[4 + k] = at(k);
    [_buffer _append: kOpDrawIndexed bytes: v length: (uint32_t) [rec length]];
}
// Points with a size of their own: six corners each (two triangles); the shader takes the point from the number and moves the corner by the size in pixels.
- (BOOL) _points: (NSUInteger) type count: (NSUInteger) count instances: (NSUInteger) n index: (uint32_t (^)(NSUInteger)) at {
    if (type != 0 || _state == nil || _state->_points == 0) return NO;
    if (count == 0 || n == 0 || !(_viewport[0] > 0) || !(_viewport[1] > 0)) return YES;
    [self _bytes: _viewport length: 8 index: 15 stage: 0];
    [_buffer _append: kOpPipeline bytes: &_state->_points length: 8];
    if (at == nil) {
        struct { uint32_t prim, start, count, instances; } r = {3, 0, (uint32_t) count * 6, (uint32_t) n};
        [_buffer _append: kOpDraw bytes: &r length: sizeof r];
    } else [self _indexed: 3 count: count * 6 instances: n index: ^(NSUInteger k) { return at(k / 6) * 6 + (uint32_t) (k % 6); }];
    [_buffer _append: kOpPipeline bytes: &_state->_handle length: 8];
    return YES;
}
- (void) drawIndexedPrimitives: (NSUInteger) type indexCount: (NSUInteger) count indexType: (NSUInteger) wide indexBuffer: (LBMTLBuffer *) buf
             indexBufferOffset: (NSUInteger) o instanceCount: (NSUInteger) n baseVertex: (NSInteger) base baseInstance: (NSUInteger) first {
    if (![buf isKindOfClass: [LBMTLBuffer class]] || count == 0 || n == 0 || o + count * (wide ? 4 : 2) > buf->_length) return;
    if (first != 0) { static BOOL said; if (!said) { said = YES; fprintf(stderr, "LB_METAL a base instance other than 0 is not implemented yet\n"); } }
    const void *p = (const char *) buf->_bytes + o;
    if ([self _points: type count: count instances: n index: ^(NSUInteger k) { return (uint32_t) ((wide ? ((const uint32_t *) p)[k] : ((const uint16_t *) p)[k]) + base); }]) return;
    if (base == 0) {
        NSMutableData *rec = [NSMutableData dataWithLength: 16];
        uint32_t *v = [rec mutableBytes]; v[0] = (uint32_t) type; v[1] = (uint32_t) count; v[2] = wide ? 4 : 2; v[3] = (uint32_t) n;
        [rec appendBytes: p length: count * v[2]];
        [_buffer _append: kOpDrawIndexed bytes: [rec bytes] length: (uint32_t) [rec length]];
    } else
        [self _indexed: type count: count instances: n index: ^(NSUInteger k) { return (uint32_t) ((wide ? ((const uint32_t *) p)[k] : ((const uint16_t *) p)[k]) + base); }];
}
- (void) drawIndexedPrimitives: (NSUInteger) type indexCount: (NSUInteger) count indexType: (NSUInteger) wide indexBuffer: (id) buf
             indexBufferOffset: (NSUInteger) o instanceCount: (NSUInteger) n {
    [self drawIndexedPrimitives: type indexCount: count indexType: wide indexBuffer: buf indexBufferOffset: o instanceCount: n baseVertex: 0 baseInstance: 0];
}
- (void) drawIndexedPrimitives: (NSUInteger) type indexCount: (NSUInteger) count indexType: (NSUInteger) wide indexBuffer: (id) buf indexBufferOffset: (NSUInteger) o {
    [self drawIndexedPrimitives: type indexCount: count indexType: wide indexBuffer: buf indexBufferOffset: o instanceCount: 1 baseVertex: 0 baseInstance: 0];
}
- (void) drawPrimitives: (NSUInteger) type vertexStart: (NSUInteger) start vertexCount: (NSUInteger) count instanceCount: (NSUInteger) n {
    if ([self _points: type count: count instances: n index: start == 0 ? nil : ^(NSUInteger k) { return (uint32_t) (start + k); }]) return;
    if (start != 0 && count != 0) { [self _indexed: type count: count instances: n index: ^(NSUInteger k) { return (uint32_t) (start + k); }]; return; }
    struct { uint32_t prim, start, count, instances; } r = {(uint32_t) type, (uint32_t) start, (uint32_t) count, (uint32_t) n};
    [_buffer _append: kOpDraw bytes: &r length: sizeof r];
}
- (void) drawPrimitives: (NSUInteger) type vertexStart: (NSUInteger) start vertexCount: (NSUInteger) count {
    [self drawPrimitives: type vertexStart: start vertexCount: count instanceCount: 1];
}
- (void) endEncoding { if (!_ended) { _ended = YES; [_buffer _append: kOpEndPass bytes: NULL length: 0]; } }
- (void) setCullMode: (NSUInteger) m {}
- (void) setFrontFacingWinding: (NSUInteger) w {}
- (void) setTriangleFillMode: (NSUInteger) m {}
- (void) setDepthStencilState: (LBMTLDepthStencilState *) s {
    uint32_t none[2] = {7, 0};
    [_buffer _append: kOpDepthState bytes: [s isKindOfClass: [LBMTLDepthStencilState class]] ? s->_state : none length: 8];
}
- (void) setDepthClipMode: (NSUInteger) mode { uint32_t v[2] = {mode == 1, 0}; [_buffer _append: kOpRaster bytes: v length: 8]; }
- (void) setBlendColorRed: (float) r green: (float) g blue: (float) b alpha: (float) a { float v[4] = {r, g, b, a}; [_buffer _append: kOpBlendColor bytes: v length: 16]; }
- (void) pushDebugGroup: (NSString *) s {}
- (void) popDebugGroup {}
- (void) insertDebugSignpost: (NSString *) s {}
@end

typedef struct { NSUInteger x, y, z; } LBMTLOrigin;
typedef struct { NSUInteger w, h, d; } LBMTLSize;
@interface LBMTLBlitCommandEncoder : LBMtlObject {
@public
    LBMTLCommandBuffer *_buffer;   // not retained
}
@end
@implementation LBMTLBlitCommandEncoder
- (id) device { return [_buffer->_queue device]; }
- (void) endEncoding {}
- (void) pushDebugGroup: (NSString *) s {}
- (void) popDebugGroup {}
- (void) insertDebugSignpost: (NSString *) s {}
- (void) generateMipmapsForTexture: (LBMTLTexture *) t {
    if (![t isKindOfClass: [LBMTLTexture class]]) return;
    [_buffer->_retained addObject: t]; uint64_t h = [t _lbGpuTextureId]; [_buffer _append: kOpMipmaps bytes: &h length: 8];
}
// Buffers are memory of the program: what draws read is taken when they are encoded, so a copy between buffers is made at once.
- (void) copyFromBuffer: (LBMTLBuffer *) a sourceOffset: (NSUInteger) ao toBuffer: (LBMTLBuffer *) b destinationOffset: (NSUInteger) bo size: (NSUInteger) n {
    if ([a isKindOfClass: [LBMTLBuffer class]] && [b isKindOfClass: [LBMTLBuffer class]] && ao + n <= a->_length && bo + n <= b->_length)
        memmove((char *) b->_bytes + bo, (const char *) a->_bytes + ao, n);
}
- (void) copyFromTexture: (LBMTLTexture *) a sourceSlice: (NSUInteger) as sourceLevel: (NSUInteger) al sourceOrigin: (LBMTLOrigin) ao sourceSize: (LBMTLSize) size
               toTexture: (LBMTLTexture *) b destinationSlice: (NSUInteger) bs destinationLevel: (NSUInteger) bl destinationOrigin: (LBMTLOrigin) bo {
    if (![a isKindOfClass: [LBMTLTexture class]] || ![b isKindOfClass: [LBMTLTexture class]]) return;
    [_buffer->_retained addObject: a]; [_buffer->_retained addObject: b];
    struct { uint64_t t[2]; uint32_t v[10]; } r = {{[a _lbGpuTextureId], [b _lbGpuTextureId]}, {(uint32_t) ao.x, (uint32_t) ao.y, (uint32_t) size.w, (uint32_t) size.h,
        (uint32_t) bo.x, (uint32_t) bo.y, (uint32_t) al, (uint32_t) as, (uint32_t) bl, (uint32_t) bs}};
    [_buffer _append: kOpCopy bytes: &r length: sizeof r];
}
- (void) copyFromTexture: (LBMTLTexture *) a toTexture: (LBMTLTexture *) b {
    [self copyFromTexture: a sourceSlice: 0 sourceLevel: 0 sourceOrigin: (LBMTLOrigin) {0, 0, 0} sourceSize: (LBMTLSize) {[a width], [a height], 1}
                toTexture: b destinationSlice: 0 destinationLevel: 0 destinationOrigin: (LBMTLOrigin) {0, 0, 0}];
}
// getBytes: fetches from the graphics card itself.
- (void) synchronizeTexture: (id) t slice: (NSUInteger) slice level: (NSUInteger) level {}
- (void) synchronizeResource: (id) r {}
- (void) optimizeContentsForGPUAccess: (id) t {}
- (void) optimizeContentsForCPUAccess: (id) t {}
@end

// R562: kernels. What is bound is written down at the dispatch: only then is it known which textures the kernel writes and in how large groups it runs.
@interface LBMTLComputeCommandEncoder : LBMtlObject {
@public
    LBMTLCommandBuffer *_buffer;   // not retained
    LBMTLComputePipelineState *_state;
    LBMTLTexture *_textures[16];
    LBMTLSamplerState *_samplers[12];
    LBMTLBuffer *_buffers[16];
    NSUInteger _offsets[16];
    NSData *_bytes[16];
}
@end
@implementation LBMTLComputeCommandEncoder
- (id) device { return [_buffer->_queue device]; }
- (void) endEncoding {}
- (void) pushDebugGroup: (NSString *) s {}
- (void) popDebugGroup {}
- (void) insertDebugSignpost: (NSString *) s {}
- (void) setComputePipelineState: (LBMTLComputePipelineState *) s { _state = [s isKindOfClass: [LBMTLComputePipelineState class]] ? s : nil; if (_state) [_buffer->_retained addObject: _state]; }
- (void) setTexture: (LBMTLTexture *) t atIndex: (NSUInteger) i {
    if (i > 15) return;
    _textures[i] = [t isKindOfClass: [LBMTLTexture class]] ? t : nil;
    if (_textures[i]) [_buffer->_retained addObject: t];
}
- (void) setTextures: (const id *) t withRange: (NSRange) r { for (NSUInteger k = 0; k < r.length; k++) [self setTexture: t[k] atIndex: r.location + k]; }
- (void) setSamplerState: (LBMTLSamplerState *) s atIndex: (NSUInteger) i {
    if (i > 11) return;
    _samplers[i] = [s isKindOfClass: [LBMTLSamplerState class]] ? s : nil;
    if (_samplers[i]) [_buffer->_retained addObject: s];
}
- (void) setBuffer: (LBMTLBuffer *) b offset: (NSUInteger) o atIndex: (NSUInteger) i {
    if (i > 15) return;
    [_bytes[i] release]; _bytes[i] = nil;
    _buffers[i] = [b isKindOfClass: [LBMTLBuffer class]] ? b : nil; _offsets[i] = o;
    if (_buffers[i]) [_buffer->_retained addObject: b];
}
- (void) setBuffers: (const id *) b offsets: (const NSUInteger *) o withRange: (NSRange) r { for (NSUInteger k = 0; k < r.length; k++) [self setBuffer: b[k] offset: o[k] atIndex: r.location + k]; }
- (void) setBufferOffset: (NSUInteger) o atIndex: (NSUInteger) i { if (i < 16) _offsets[i] = o; }
- (void) setBytes: (const void *) p length: (NSUInteger) length atIndex: (NSUInteger) i {
    if (i > 15) return;
    _buffers[i] = nil; [_bytes[i] release]; _bytes[i] = p != NULL ? [[NSData alloc] initWithBytes: p length: length] : nil;
}
- (void) dispatchThreadgroups: (LBMTLSize) groups threadsPerThreadgroup: (LBMTLSize) size {
    if (_state == nil || groups.w * groups.h * groups.d == 0 || size.w * size.h * size.d == 0) return;
    LBMTLFunction *f = _state->_function;
    NSMutableString *defs = [NSMutableString stringWithFormat: @"#define LB_GROUP %lu, %lu, %lu\n", (unsigned long) size.w, (unsigned long) size.h, (unsigned long) size.d];
    NSDictionary *bindings = [f->_info objectForKey: @"bindings"];
    uint32_t written = 0;
    for (NSDictionary *t in [bindings objectForKey: @"textures"]) {
        NSUInteger i = [[t objectForKey: @"index"] unsignedIntegerValue];
        if (i > 15 || ![[t objectForKey: @"access"] isEqualToString: @"write"]) continue;
        written |= 1u << i;
        NSUInteger format = _textures[i] != nil ? _textures[i]->_pixelFormat : 0;
        if (!(format == 25 || format == 55 || format == 65 || format == 115 || format == 125)) [defs appendFormat: @"#define LB_TEXEL_%lu unorm float4\n", (unsigned long) i];
    }
    uint64_t shader = [f _lbShaderWith: defs];
    if (shader == 0) return; // (the host has said why)
    [_buffer _append: kOpComputePipeline bytes: &shader length: 8];
    for (uint32_t i = 0; i < 16; i++) {
        if (_textures[i] != nil) {
            struct { uint32_t stage, index; uint64_t tex; } r = {2, i, [_textures[i] _lbGpuTextureId]};
            [_buffer _append: written & 1u << i ? kOpStorage : kOpTexture bytes: &r length: sizeof r];
        }
        const void *p = _bytes[i] != nil ? [_bytes[i] bytes] : _buffers[i] != nil && _offsets[i] < _buffers[i]->_length ? (const char *) _buffers[i]->_bytes + _offsets[i] : NULL;
        if (p != NULL) {
            uint32_t length = (uint32_t) (_bytes[i] != nil ? [_bytes[i] length] : _buffers[i]->_length - _offsets[i]), h[4] = {2, i, length, 0};
            NSMutableData *rec = [NSMutableData dataWithBytes: h length: 16];
            [rec appendBytes: p length: length];
            [_buffer _append: kOpBuffer bytes: [rec bytes] length: (uint32_t) [rec length]];
        }
        if (i < 12 && _samplers[i] != nil) {
            struct { uint32_t stage, index; uint64_t h; } r = {2, i, _samplers[i]->_handle};
            [_buffer _append: kOpSampler bytes: &r length: sizeof r];
        }
    }
    for (uint32_t i = 0; i < _state->_constCount; i++) {
        struct { uint32_t stage, index; uint64_t h; } r = {2, _state->_constRegister[i], _state->_const[i]};
        [_buffer _append: kOpSampler bytes: &r length: sizeof r];
    }
    uint32_t n[4] = {(uint32_t) groups.w, (uint32_t) groups.h, (uint32_t) groups.d, 0};
    [_buffer _append: kOpDispatch bytes: n length: 16];
}
// As many threads as said, also where the groups do not divide them: then in groups of one.
- (void) dispatchThreads: (LBMTLSize) n threadsPerThreadgroup: (LBMTLSize) size {
    if (size.w * size.h * size.d == 0) return;
    if (n.w % size.w) size.w = 1;
    if (n.h % size.h) size.h = 1;
    if (n.d % size.d) size.d = 1;
    [self dispatchThreadgroups: (LBMTLSize) {n.w / size.w, n.h / size.h, n.d / size.d} threadsPerThreadgroup: size];
}
- (void) dealloc { for (int i = 0; i < 16; i++) [_bytes[i] release]; [super dealloc]; }
@end

@interface LBMTLCommandQueue : LBMtlObject {
@public
    id _device;
}
@end

@implementation LBMTLCommandBuffer
- (instancetype) init {
    if ((self = [super init])) {
        _stream = [NSMutableData new]; _completed = [NSMutableArray new]; _scheduled = [NSMutableArray new];
        _drawables = [NSMutableArray new]; _retained = [NSMutableArray new];
    }
    return self;
}
- (void) _append: (uint32_t) op bytes: (const void *) bytes length: (uint32_t) length {
    uint32_t size = 8 + length, header[2] = {op, size};
    [_stream appendBytes: header length: 8];
    if (length) [_stream appendBytes: bytes length: length];
    static const uint8_t zeros[8];
    if (size & 7) [_stream appendBytes: zeros length: 8 - (size & 7)];
}
- (id) device { return [_queue device]; }
- (id) commandQueue { return _queue; }
- (NSUInteger) status { return _status; }
- (NSError *) error { return nil; }
- (id) renderCommandEncoderWithDescriptor: (MTLRenderPassDescriptor *) pass {
    MTLRenderPassColorAttachmentDescriptor *c = [pass.colorAttachments objectAtIndexedSubscript: 0];
    MTLRenderPassDepthAttachmentDescriptor *z = pass.depthAttachment;
    LBMTLTexture *t = c.texture, *to = c.resolveTexture, *d = z.texture;
#define ID_OF(x) ([(x) isKindOfClass: [LBMTLTexture class]] ? [(x) _lbGpuTextureId] : 0)
    if (t != nil) [_retained addObject: t];
    if (to != nil) [_retained addObject: to];
    if (d != nil) [_retained addObject: d];
    if (lbws_mtl_texture_create2 != NULL) {
        struct { uint64_t color, resolve, depth; uint32_t colorLoad, colorStore, depthLoad, pad; float clear[4], clearDepth, pad2; } r = {
            ID_OF(t), ID_OF(to), ID_OF(d), (uint32_t) c.loadAction, (uint32_t) c.storeAction, (uint32_t) z.loadAction, 0,
            {(float) c.clearColor.red, (float) c.clearColor.green, (float) c.clearColor.blue, (float) c.clearColor.alpha}, (float) z.clearDepth, 0};
        [self _append: kOpBeginPass2 bytes: &r length: sizeof r];
    } else {
        struct { uint64_t tex; uint32_t load, pad; float clear[4]; } r = {
            ID_OF(t), (uint32_t) c.loadAction, 0,
            {(float) c.clearColor.red, (float) c.clearColor.green, (float) c.clearColor.blue, (float) c.clearColor.alpha}};
        [self _append: kOpBeginPass bytes: &r length: sizeof r];
    }
    LBMTLRenderCommandEncoder *e = [[LBMTLRenderCommandEncoder new] autorelease];
    e->_buffer = self;
    LBMTLTexture *into = t != nil ? t : d;
    e->_viewport[0] = [into width]; e->_viewport[1] = [into height];
    return e;
}
- (id) blitCommandEncoder { LBMTLBlitCommandEncoder *e = [[LBMTLBlitCommandEncoder new] autorelease]; e->_buffer = self; return e; }
- (id) blitCommandEncoderWithDescriptor: (id) d { return [self blitCommandEncoder]; }
// For MPSImageGaussianBlur (the companion's metal_layer.m).
- (void) _lbBlur: (LBMTLTexture *) a to: (LBMTLTexture *) b sigma: (float) sigma {
    [_retained addObject: a]; [_retained addObject: b];
    struct { uint64_t t[2]; float sigma, pad; } r = {{ID_OF(a), ID_OF(b)}, sigma, 0};
    [self _append: kOpBlur bytes: &r length: sizeof r];
}
- (id) computeCommandEncoder { LBMTLComputeCommandEncoder *e = [[LBMTLComputeCommandEncoder new] autorelease]; e->_buffer = self; return e; }
- (id) computeCommandEncoderWithDescriptor: (id) d { return [self computeCommandEncoder]; }
- (id) computeCommandEncoderWithDispatchType: (NSUInteger) type { return [self computeCommandEncoder]; }
- (void) presentDrawable: (id) drawable { if (drawable) [_drawables addObject: drawable]; }
- (void) presentDrawable: (id) drawable atTime: (double) t { [self presentDrawable: drawable]; }
- (void) addCompletedHandler: (void (^)(id)) h { [_completed addObject: [[h copy] autorelease]]; }
- (void) addScheduledHandler: (void (^)(id)) h { [_scheduled addObject: [[h copy] autorelease]]; }
- (void) enqueue {}
- (void) commit {
    if (_status >= 2)
        return;
    _status = 2;
    if (lbws_mtl_submit != NULL && [_stream length] > 0)
        lbws_mtl_submit([_stream bytes], (uint32_t) [_stream length]);
    _status = 3;
    for (void (^h)(id) in _scheduled) h(self);
    for (id d in _drawables)
        if ([d respondsToSelector: @selector(_lbPresentNow)]) [d performSelector: @selector(_lbPresentNow)];
    _status = 4;
    for (void (^h)(id) in _completed) h(self);
    [_retained removeAllObjects];
}
- (void) waitUntilScheduled {}
- (void) waitUntilCompleted {}
- (void) pushDebugGroup: (NSString *) s {}
- (void) popDebugGroup {}
- (void) dealloc { [_stream release]; [_completed release]; [_scheduled release]; [_drawables release]; [_retained release]; [super dealloc]; }
@end

@implementation LBMTLCommandQueue
- (id) device { return _device; }
- (id) commandBuffer { LBMTLCommandBuffer *b = [[LBMTLCommandBuffer new] autorelease]; b->_queue = self; return b; }
- (id) commandBufferWithUnretainedReferences { return [self commandBuffer]; }
- (id) commandBufferWithDescriptor: (id) d { return [self commandBuffer]; }
- (void) insertDebugCaptureBoundary {}
@end

// ------------------------------------------------------------------------------------------------ the device
@interface LBMTLDevice : LBMtlObject
@end
@implementation LBMTLDevice
- (NSString *) name { return @"LogicBridge Direct3D 11"; }
- (uint64_t) registryID { return 1; }
- (BOOL) isLowPower { return NO; }
- (BOOL) isHeadless { return NO; }
- (BOOL) isRemovable { return NO; }
- (BOOL) hasUnifiedMemory { return NO; }
- (uint64_t) recommendedMaxWorkingSetSize { return 4ull << 30; }
- (NSUInteger) currentAllocatedSize { return 0; }
- (NSUInteger) maxBufferLength { return 256u << 20; }
- (BOOL) supportsFamily: (NSInteger) family { return family == 1001 /* MTLGPUFamilyCommon1 */ || family == 2001 /* Mac1 */ || family == 2002; }
- (BOOL) supportsFeatureSet: (NSUInteger) set { return YES; }
- (BOOL) supportsTextureSampleCount: (NSUInteger) n { return n == 1 || (lbws_mtl_texture_create2 != NULL && (n == 2 || n == 4)); }
- (BOOL) areProgrammableSamplePositionsSupported { return NO; }
- (BOOL) supportsRaytracing { return NO; }
- (id) newCommandQueue { LBMTLCommandQueue *q = [LBMTLCommandQueue new]; q->_device = self; return q; }
- (id) newCommandQueueWithMaxCommandBufferCount: (NSUInteger) n { return [self newCommandQueue]; }
- (id) newBufferWithLength: (NSUInteger) length options: (NSUInteger) options {
    LBMTLBuffer *b = [LBMTLBuffer new];
    b->_bytes = calloc(1, MAX(length, 1)); b->_length = length; b->_device = self;
    return b;
}
- (id) newBufferWithBytes: (const void *) bytes length: (NSUInteger) length options: (NSUInteger) options {
    LBMTLBuffer *b = [self newBufferWithLength: length options: options];
    if (bytes) memcpy(b->_bytes, bytes, length);
    return b;
}
- (id) newBufferWithBytesNoCopy: (void *) bytes length: (NSUInteger) length options: (NSUInteger) options deallocator: (void (^)(void *, NSUInteger)) deallocator {
    if (bytes == NULL) return nil;
    LBMTLBuffer *b = [LBMTLBuffer new];
    b->_bytes = bytes; b->_length = length; b->_device = self; b->_borrowed = YES; b->_deallocator = [deallocator copy];
    return b;
}
- (id) newTextureWithDescriptor: (MTLTextureDescriptor *) d {
    LBMTLTexture *t = [LBMTLTexture new];
    t->_id = LBMtlNewTextureId(); t->_width = d.width; t->_height = d.height; t->_pixelFormat = d.pixelFormat; t->_usage = d.usage; t->_device = self;
    t->_type = d.textureType; t->_storage = d.storageMode; t->_samples = MAX(1, d.sampleCount); t->_mips = MAX(1, d.mipmapLevelCount); t->_layers = MAX(1, d.arrayLength);
    if (lbws_mtl_texture_create2 != NULL) {
        LBMtlTextureDesc td = {(uint32_t) d.width, (uint32_t) d.height, (uint32_t) d.pixelFormat, (uint32_t) d.usage, (uint32_t) t->_samples, (uint32_t) t->_mips,
                               (uint32_t) t->_layers, (uint32_t) t->_type};
        t->_onGPU = lbws_mtl_texture_create2(t->_id, &td) != 0;
    } else
        t->_onGPU = lbws_mtl_texture_create != NULL &&
                    lbws_mtl_texture_create(t->_id, (uint32_t) d.width, (uint32_t) d.height, (uint32_t) d.pixelFormat, (uint32_t) d.usage) != 0;
    if (LBMtlTrace())
        fprintf(stderr, "LB_METAL texture %llx %lux%lu format %lu usage %lu type %lu samples %lu mips %lu layers %lu\n", (unsigned long long) t->_id, (unsigned long) d.width,
                (unsigned long) d.height, (unsigned long) d.pixelFormat, (unsigned long) d.usage, (unsigned long) t->_type, (unsigned long) t->_samples,
                (unsigned long) t->_mips, (unsigned long) t->_layers);
    if (!t->_onGPU)
        fprintf(stderr, "LB_METAL texture %lux%lu format %lu could not be created on the GPU\n", (unsigned long) d.width,
                (unsigned long) d.height, (unsigned long) d.pixelFormat);
    return t;
}
- (id) newSamplerStateWithDescriptor: (MTLSamplerDescriptor *) d {
    LBMtlSamplerDesc s;
    LBMtlFillSampler(&s, d.sAddressMode, d.tAddressMode, d.rAddressMode, d.magFilter, d.minFilter, d.mipFilter, d.maxAnisotropy,
                     d.lodMinClamp, d.lodMaxClamp, d.borderColor);
    LBMTLSamplerState *st = [LBMTLSamplerState new];
    st->_handle = lbws_mtl_sampler_create != NULL ? lbws_mtl_sampler_create(&s) : 0;
    st->_device = self;
    if (LBMtlTrace()) fprintf(stderr, "LB_METAL sampler %llx address %u %u mag %u min %u mip %u anisotropy %u lod %g %g\n", (unsigned long long) st->_handle, s.address[0], s.address[1], s.mag, s.min, s.mip, s.anisotropy, s.lodMin, s.lodMax);
    return st;
}
- (id) newDepthStencilStateWithDescriptor: (MTLDepthStencilDescriptor *) d {
    LBMTLDepthStencilState *s = [LBMTLDepthStencilState new];
    s->_state[0] = (uint32_t) d.depthCompareFunction; s->_state[1] = d.depthWriteEnabled;
    if (d.frontFaceStencil != nil || d.backFaceStencil != nil) fprintf(stderr, "LB_METAL stencil tests are not implemented yet\n");
    return s;
}
// The translation of a library: $LB_METAL_CACHE/<sha1 of its bytes>.
- (id) _lbLibraryAtPath: (NSString *) path error: (NSError **) error {
    NSData *data = path != nil ? [NSData dataWithContentsOfFile: path] : nil;
    const char *cache = getenv("LB_METAL_CACHE");
    NSString *dir = data != nil && cache != NULL ? [[NSString stringWithUTF8String: cache] stringByAppendingPathComponent: LBMtlSHA1(data)] : nil;
    NSData *report = dir != nil ? [NSData dataWithContentsOfFile: [dir stringByAppendingPathComponent: @"library.json"]] : nil;
    if (report == nil) {
        fprintf(stderr, "LB_METAL library %s has no translation (run tools/air2hlsl.py on it)\n", path ? [path UTF8String] : "(none)");
        if (error) *error = [NSError errorWithDomain: @"MTLLibraryErrorDomain" code: 6 userInfo: @{NSLocalizedDescriptionKey: @"library not translated"}];
        return nil;
    }
    NSDictionary *info = [NSJSONSerialization JSONObjectWithData: report options: 0 error: NULL];
    LBMTLLibrary *lib = [LBMTLLibrary new];
    lib->_dir = [dir copy];
    lib->_names = [[[[info objectForKey: @"functions"] allKeys] arrayByAddingObjectsFromArray: [[info objectForKey: @"refused"] allKeys]] retain];
    lib->_device = self;
    if (LBMtlTrace())
        fprintf(stderr, "LB_METAL library %s: %lu functions translated, %lu refused\n", [path UTF8String],
                (unsigned long) [[info objectForKey: @"functions"] count], (unsigned long) [[info objectForKey: @"refused"] count]);
    return lib;
}
- (id) newDefaultLibraryWithBundle: (NSBundle *) bundle error: (NSError **) error {
    return [self _lbLibraryAtPath: [bundle pathForResource: @"default" ofType: @"metallib"] error: error];
}
- (id) newDefaultLibrary { return [self newDefaultLibraryWithBundle: [NSBundle mainBundle] error: NULL]; }
- (id) newLibraryWithURL: (NSURL *) url error: (NSError **) error { return [self _lbLibraryAtPath: [url path] error: error]; }
- (id) newLibraryWithFile: (NSString *) path error: (NSError **) error { return [self _lbLibraryAtPath: path error: error]; }
- (id) newLibraryWithSource: (NSString *) source options: (id) options error: (NSError **) error {
    fprintf(stderr, "LB_METAL a library from Metal source is not compiled (no Metal compiler)\n");
    if (error) *error = [NSError errorWithDomain: @"MTLLibraryErrorDomain" code: 3 userInfo: @{NSLocalizedDescriptionKey: @"no Metal source compiler"}];
    return nil;
}
static void LBMtlConstSamplers(NSDictionary *info, uint32_t *count, uint32_t *registers, LBMtlSamplerDesc *descs) {
    NSArray *list = [[info objectForKey: @"bindings"] objectForKey: @"constSamplers"];
    *count = 0;
    for (NSDictionary *c in list) {
        if (*count >= 4) break;
        NSDictionary *s = [c objectForKey: @"state"];
        NSArray *a = [s objectForKey: @"address"];
        LBMtlSamplerDesc *d = &descs[*count];
        // The constexpr encoding's address codes are the host's own (0 clamp to zero, 1 edge, 2 repeat, 3 mirrored).
        for (int k = 0; k < 3; k++) d->address[k] = [[a objectAtIndex: k] unsignedIntValue];
        if ([[s objectForKey: @"border"] unsignedIntValue] != 0)
            for (int k = 0; k < 3; k++) if (d->address[k] == 0) d->address[k] = 4;
        d->mag = [[s objectForKey: @"mag"] unsignedIntValue]; d->min = [[s objectForKey: @"min"] unsignedIntValue];
        d->mip = [[s objectForKey: @"mip"] unsignedIntValue]; d->anisotropy = [[s objectForKey: @"maxAnisotropy"] unsignedIntValue];
        d->compare = 0; d->lodMin = [[s objectForKey: @"lodMin"] floatValue]; d->lodMax = [[s objectForKey: @"lodMax"] floatValue];
        d->border = [[s objectForKey: @"border"] floatValue];
        registers[*count] = [[c objectForKey: @"register"] unsignedIntValue];
        (*count)++;
    }
}
- (id) newRenderPipelineStateWithDescriptor: (MTLRenderPipelineDescriptor *) d error: (NSError **) error {
    LBMTLFunction *vf = d.vertexFunction, *ff = d.fragmentFunction;
    LBMtlPipelineDesc p;
    memset(&p, 0, sizeof p);
    if (![vf isKindOfClass: [LBMTLFunction class]]) vf = nil;
    if (![ff isKindOfClass: [LBMTLFunction class]]) ff = nil;
    // A fragment function that asks where in the point it is goes with points alone; a vertex function with a point's size may draw lines too.
    BOOL sized = [[vf->_info objectForKey: @"pointSize"] boolValue], pointsOnly = sized && ff != nil && [[ff->_info objectForKey: @"pointCoord"] boolValue];
    NSString *asSquares = @"#define LB_POINTS 1\n";
    p.vs = vf == nil ? 0 : pointsOnly ? [vf _lbShaderWith: asSquares] : [vf _lbShader];
    p.ps = [ff isKindOfClass: [LBMTLFunction class]] ? [ff _lbShader] : 0;
    MTLRenderPipelineColorAttachmentDescriptor *c = [d.colorAttachments objectAtIndexedSubscript: 0];
    p.blending = (c.blendingEnabled ? 1 : 0) | (d.alphaToCoverageEnabled && lbws_mtl_texture_create2 != NULL ? 2 : 0); p.rgbOp = (uint32_t) c.rgbBlendOperation; p.alphaOp = (uint32_t) c.alphaBlendOperation;
    p.srcRGB = (uint32_t) c.sourceRGBBlendFactor; p.dstRGB = (uint32_t) c.destinationRGBBlendFactor;
    p.srcAlpha = (uint32_t) c.sourceAlphaBlendFactor; p.dstAlpha = (uint32_t) c.destinationAlphaBlendFactor; p.writeMask = (uint32_t) c.writeMask;
    if (vf != nil) LBMtlConstSamplers(vf->_info, &p.vsConstCount, p.vsConstRegister, p.vsConst);
    if (ff != nil) LBMtlConstSamplers(ff->_info, &p.psConstCount, p.psConstRegister, p.psConst);
    uint64_t h = (p.vs != 0 && (ff == nil || p.ps != 0) && lbws_mtl_pipeline_create != NULL) ? lbws_mtl_pipeline_create(&p) : 0;
    if (h == 0) {
        fprintf(stderr, "LB_METAL render pipeline %s (%s, %s) could not be made\n", [d.label UTF8String] ?: "-",
                vf ? [vf->_name UTF8String] : "no vertex function", ff ? [ff->_name UTF8String] : "no fragment function");
        if (error) *error = [NSError errorWithDomain: @"MTLLibraryErrorDomain" code: 1 userInfo: @{NSLocalizedDescriptionKey: @"pipeline not available"}];
        return nil;
    }
    LBMTLRenderPipelineState *s = [LBMTLRenderPipelineState new];
    s->_handle = h; s->_device = self;
    s->_label = [d.label copy];
    if (pointsOnly) s->_points = h;
    else if (sized && (p.vs = [vf _lbShaderWith: asSquares]) != 0) s->_points = lbws_mtl_pipeline_create(&p);
    if (LBMtlTrace())
        fprintf(stderr, "LB_METAL render pipeline %s ready: format %lu blending %u rgb %u*src %u*dst op %u, alpha %u*src %u*dst op %u, mask %u\n",
                [d.label UTF8String] ?: "-", (unsigned long) c.pixelFormat, p.blending, p.srcRGB, p.dstRGB, p.rgbOp, p.srcAlpha, p.dstAlpha, p.alphaOp, p.writeMask);
    return s;
}
- (id) newComputePipelineStateWithFunction: (LBMTLFunction *) f error: (NSError **) error {
    if (![f isKindOfClass: [LBMTLFunction class]] || [f functionType] != 3) {
        fprintf(stderr, "LB_METAL compute pipeline (%s) could not be made\n", [f isKindOfClass: [LBMTLFunction class]] ? [f->_name UTF8String] : "no function");
        if (error) *error = [NSError errorWithDomain: @"MTLLibraryErrorDomain" code: 1 userInfo: @{NSLocalizedDescriptionKey: @"pipeline not available"}];
        return nil;
    }
    LBMTLComputePipelineState *s = [LBMTLComputePipelineState new];
    s->_function = [f retain]; s->_device = self;
    LBMtlSamplerDesc made[4];
    LBMtlConstSamplers(f->_info, &s->_constCount, s->_constRegister, made);
    for (uint32_t i = 0; i < s->_constCount; i++) s->_const[i] = lbws_mtl_sampler_create != NULL ? lbws_mtl_sampler_create(&made[i]) : 0;
    return s;
}
- (void) newComputePipelineStateWithFunction: (id) f completionHandler: (void (^)(id, NSError *)) handler {
    NSError *error = nil;
    id s = [self newComputePipelineStateWithFunction: f error: &error];
    handler(s, error);
    [s release];
}
- (void) newRenderPipelineStateWithDescriptor: (id) d completionHandler: (void (^)(id, NSError *)) handler {
    NSError *error = nil;
    id s = [self newRenderPipelineStateWithDescriptor: d error: &error];
    handler(s, error);
    [s release];
}
@end

static LBMTLDevice *LBMtlSystemDevice(void) {
    static LBMTLDevice *device;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (lbws_gpu_available != NULL && lbws_gpu_available() != 0 && lbws_mtl_submit != NULL)
            device = [LBMTLDevice new];
        else
            fprintf(stderr, "LB_METAL no GPU in the host: no Metal device\n");
    });
    return device;
}

id MTLCreateSystemDefaultDevice(void) { return [LBMtlSystemDevice() retain]; }
NSArray *MTLCopyAllDevices(void) { LBMTLDevice *d = LBMtlSystemDevice(); return d ? [[NSArray alloc] initWithObjects: d, nil] : [NSArray new]; }

// ------------------------------------------------------------------------------------------------ SHA-1 (library identity)
static NSString *LBMtlSHA1(NSData *data) {
    uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    uint64_t bitlen = (uint64_t) [data length] * 8;
    NSMutableData *m = [data mutableCopy];
    uint8_t pad = 0x80; [m appendBytes: &pad length: 1];
    uint8_t zero = 0; while (([m length] % 64) != 56) [m appendBytes: &zero length: 1];
    for (int i = 7; i >= 0; i--) { uint8_t b = (uint8_t) (bitlen >> (i * 8)); [m appendBytes: &b length: 1]; }
    const uint8_t *p = [m bytes];
    for (NSUInteger off = 0; off < [m length]; off += 64) {
        uint32_t w[80];
        for (int i = 0; i < 16; i++) w[i] = (uint32_t) p[off + 4 * i] << 24 | (uint32_t) p[off + 4 * i + 1] << 16 | (uint32_t) p[off + 4 * i + 2] << 8 | p[off + 4 * i + 3];
        for (int i = 16; i < 80; i++) { uint32_t x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]; w[i] = (x << 1) | (x >> 31); }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
        for (int i = 0; i < 80; i++) {
            uint32_t f, k;
            if (i < 20) { f = (b & c) | (~b & d); k = 0x5A827999; } else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1; }
            else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC; } else { f = b ^ c ^ d; k = 0xCA62C1D6; }
            uint32_t t = ((a << 5) | (a >> 27)) + f + e + k + w[i];
            e = d; d = c; c = (b << 30) | (b >> 2); b = a; a = t;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
    }
    [m release];
    return [NSString stringWithFormat: @"%08x%08x%08x%08x%08x", h[0], h[1], h[2], h[3], h[4]];
}
