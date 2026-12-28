// Paired GPU damage and quad generation for the Win32 Cocotron backend.
// No app-specific selector, renderer subclass or redrawing shortcut.
#include "gpu.inc"
#include <pthread.h>
#include <stdio.h>
#include <string.h>
_Static_assert(sizeof(LBGpuQuad)==128, "Win32/QuartzCore GPU quad ABI");
_Static_assert(sizeof(LBDamage)==264, "QuartzCore damage ABI");
_Static_assert(sizeof(LBGpuHooks)==16, "Win32 texture callback ABI");

typedef struct {
    CALayerContext *context;
    CARenderer *renderer;
    BOOL ready, busy;
    CGFloat scale;
    CGSize size;
} LayerPass;
static __thread LayerPass *frame;
static void (*oldRender)(CALayerContext *,SEL);
static BOOL (*oldDamage)(CARenderer *,SEL,LBDamage *,CGFloat,CGSize,BOOL);
static void (*oldQuads)(CARenderer *,SEL,NSMutableData *,CGFloat,CGSize);
static char gpuMarker;
static Class winSubwindow;
static BOOL traceRenderer;
static unsigned pairCount;

// Limit the optimized pair to the actual subwindow composition operation.
// A directly invoked software renderer, a secondary context and nested
// rendering must not read another invocation's state.
static void scopeRenderer(CALayerContext *ctx,SEL cmd) {
    LayerPass local = {.context=ctx};
    LayerPass *previous=frame;
    frame=&local;
    @try {
        oldRender(ctx,cmd);
    } @finally {
        frame=previous;
    }
}

static BOOL isGpuPass(LayerPass *f,CARenderer *r) {
    if (!f || f->busy || f->renderer || !pthread_main_np() ||
        !liveHooks->upload || !liveHooks->release || ![r layer] ||
        [f->context layer]!=[r layer] || [[r layer] _context]!=f->context)
        return NO;
    id sub=[f->context subwindow];
    if (!sub || object_getClass(sub)!=winSubwindow) return NO;
    // This is the backend's established GPU decision, including the
    // software override. Never install a replacement texture provider.
    return ((BOOL (*)(id,SEL))objc_msgSend)(sub,sel_registerName("lbGpuEnabled"));
}
static BOOL collectDamage(CARenderer *r,SEL cmd,LBDamage *damage,CGFloat scale,CGSize size,BOOL full) {
    LayerPass *f=frame;
    BOOL prior=objc_getAssociatedObject(r,&gpuMarker)!=nil;
    if (!isGpuPass(f,r)) {
        if (prior) {
            objc_setAssociatedObject(r,&gpuMarker,nil,OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(r,&LBSoftRecordsKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // The software path retains its own original private record table.
        return oldDamage(r,cmd,damage,scale,size,full || prior);
    }
    f->renderer=r;
    f->scale=scale;
    f->size=size;
    f->busy=YES;
    if (!prior) objc_setAssociatedObject(r,&gpuMarker,r,OBJC_ASSOCIATION_ASSIGN);
    BOOL changed=measureLayerDamage(r,damage,scale,size,full || !prior);
    f->ready=changed;
    f->busy=NO;
    return changed;
}
static void submitQuads(CARenderer *r,SEL cmd,NSMutableData *quads,CGFloat scale,CGSize size) {
    LayerPass *f=frame;
    if (!f || !f->ready || f->busy || f->renderer!=r) {
        oldQuads(r,cmd,quads,scale,size);
        return;
    }
    f->ready=NO;
    if (f->scale!=scale || !CGSizeEqualToSize(f->size,size)) {
        // A changed target must not use a partial upload just measured
        // for the previous target. The next measurement is also full.
        objc_setAssociatedObject(r,&gpuMarker,nil,OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(r,&LBSoftRecordsKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        fprintf(stderr,"LB_LAYER_RENDERER target changed between measurement and emission\n");
    }
    emitLayerQuads(r,quads,scale,size);
    if (traceRenderer && (++pairCount==1 || pairCount==500)) {
        fprintf(stderr,"LB_LAYER_RENDERER GPU pair=%u target=%.0fx%.0f quads=%lu\n",
                pairCount,size.width,size.height,(unsigned long)([quads length]/sizeof(LBGpuQuad)));
    }
}

// Verify the private method ABI before installing any of the three methods.
// The exact installed framework is hash-checked by build.py.
static BOOL matchesABI(Method m,const char *pattern) {
    return m && method_getTypeEncoding(m) &&
        !strcmp(method_getTypeEncoding(m),pattern) && method_getImplementation(m)!=NULL;
}
__attribute__((constructor)) static void installLayerRenderer(void) {
    const char *enabled=getenv("LB_GPU_LAYER_REUSE");
    if ((enabled && !strcmp(enabled,"0")) || getenv("LB_SOFTWARE_COMPOSITOR")) return;
    Class ctx=objc_getClass("CALayerContext"), r=objc_getClass("CARenderer");
    winSubwindow=objc_getClass("LBSoftSubWindow");
    liveHooks=(LBGpuHooks *)dlsym(RTLD_DEFAULT,"LBGpuTextureHooks");
    Method scope=class_getInstanceMethod(ctx,sel_registerName("_softwareRender"));
    Method damage=class_getInstanceMethod(r,sel_registerName("_softDamage:scale:size:full:"));
    Method quads=class_getInstanceMethod(r,sel_registerName("_lbGpuQuads:scale:size:"));
    if (!ctx || !r || !liveHooks || !winSubwindow ||
        !class_getInstanceMethod(winSubwindow,sel_registerName("lbGpuEnabled")) ||
        !class_getInstanceMethod(winSubwindow,sel_registerName("setGpuQuads:pixelSize:")) ||
        !class_getInstanceMethod(ctx,sel_registerName("subwindow")) ||
        !class_getInstanceMethod(ctx,sel_registerName("layer")) ||
        !class_getInstanceMethod(r,sel_registerName("layer")) ||
        !class_getInstanceMethod(objc_getClass("CALayer"),sel_registerName("_context")) ||
        !matchesABI(scope,"v16@0:8") || !matchesABI(damage,"c52@0:8^{?=[8{CGRect={CGPoint=dd}{CGSize=dd}}]i}16d24{CGSize=dd}32c48") || !matchesABI(quads,"v48@0:8@16d24{CGSize=dd}32")) {
        fprintf(stderr,"LB_LAYER_RENDERER unsupported backend hooks=%d win=%d scope=%s damage=%s quads=%s\n",
                !!liveHooks,!!winSubwindow,scope?method_getTypeEncoding(scope):"-",
                damage?method_getTypeEncoding(damage):"-",quads?method_getTypeEncoding(quads):"-");
        return;
    }
    // Constructors run before event delivery. Install the scope last.
    // Until then every invocation goes to the unmodified framework.
    oldRender=(__typeof__(oldRender))method_getImplementation(scope);
    oldDamage=(__typeof__(oldDamage))method_getImplementation(damage);
    oldQuads=(__typeof__(oldQuads))method_getImplementation(quads);
    method_setImplementation(damage,(IMP)collectDamage);
    method_setImplementation(quads,(IMP)submitQuads);
    method_setImplementation(scope,(IMP)scopeRenderer);
    traceRenderer = getenv("LB_TRACE_COMPAT") != NULL;
    if (traceRenderer) fprintf(stderr,"LB_LAYER_RENDERER installed paired GPU renderer\n");
}

