// LogicBridge: Core ML models that run. The CoreML of this system has every class but loads no model ("models cannot be loaded"); here a
// compiled model (.mlmodelc) becomes a graph of the engine in lb_nn.c: from model.mil, or from the layer list of older models
// (model.espresso.net, .shape, .weights). What the engine does not know is refused with its reason, as before.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "lb_nn.h"
#include "lb_nn_gpu.h"
#include <dlfcn.h>
lbgpu_model *lbnn_describe(const lbnn_graph *); void lbnn_undescribe(lbgpu_model *);
#define LOCAL __attribute__((visibility("hidden")))

@interface MLMultiArray : NSObject
- (instancetype) initWithShape: (NSArray *) shape dataType: (NSInteger) type error: (NSError **) error;
@property(readonly) void *dataPointer; @property(readonly) NSInteger dataType, count; @property(readonly) NSArray *shape, *strides;
@end
@interface MLFeatureValue : NSObject
+ (instancetype) featureValueWithMultiArray: (MLMultiArray *) value; @property(readonly) MLMultiArray *multiArrayValue;
@end
@protocol MLFeatureProvider @property(readonly) NSSet *featureNames; - (MLFeatureValue *) featureValueForName: (NSString *) name; @end
@protocol MLBatchProvider @property(readonly) NSInteger count; - (id <MLFeatureProvider>) featuresAtIndex: (NSInteger) index; @end
@interface MLDictionaryFeatureProvider : NSObject <MLFeatureProvider> - (instancetype) initWithDictionary: (NSDictionary *) values error: (NSError **) error; @end
@interface MLArrayBatchProvider : NSObject <MLBatchProvider> - (instancetype) initWithFeatureProviderArray: (NSArray *) array; @end
@interface NSObject (LBPredictionOptions) - (NSDictionary *) outputBackings; @end
@interface MLModel : NSObject + (instancetype) modelWithContentsOfURL: (NSURL *) url configuration: (id) configuration error: (NSError **) error; @end
enum { kFloat64 = 65600, kFloat32 = 65568, kInt32 = 131104 };

// ---- older models: a list of layers, picture by picture (n, k channels, h, w)
typedef struct { const unsigned char *bytes; size_t size; } bytes;
static double value(NSDictionary *l, NSString *key, double otherwise) { id v = [l objectForKey: key]; return [v respondsToSelector: @selector(doubleValue)] ? [v doubleValue] : otherwise; }
static float *weights(lbnn_graph *g, bytes w, NSDictionary *l, NSString *key, size_t count) { // the blob: a list of (number, size) stands first, the numbers follow in its order
    const int halves = [l objectForKey: [key stringByAppendingString: @"_f16"]] != nil; const uint64_t want = (uint64_t) value(l, halves ? [key stringByAppendingString: @"_f16"] : key, -1);
    uint64_t n = 0; if (w.size >= 8) memcpy(&n, w.bytes, 8); if (n > (w.size - 8) / 16) { lbnn_fail(g, "the weights file"); return NULL; }
    uint64_t at = 8 + 16 * n; for (uint64_t i = 0; i < n; i++) {
        uint64_t e[2]; memcpy(e, w.bytes + 8 + 16 * i, 16); if (e[1] > w.size - at) break;
        if (e[0] == want) {
            const size_t each = halves ? 2 : 4; if (e[1] < count * each) break; float *f = malloc((count + 1) * 4); if (f == NULL) break;
            for (size_t k = 0; k < count; k++) if (!halves) memcpy(&f[k], w.bytes + at + 4 * k, 4); else { uint16_t h; memcpy(&h, w.bytes + at + 2 * k, 2); const uint32_t s = (uint32_t) (h & 0x8000) << 16, x = h >> 10 & 31, m = h & 1023; uint32_t b = x == 31 ? s | 0x7F800000 | m << 13 : x ? s | (x + 112) << 23 | m << 13 : 0; if (x == 0) { float z = m * 5.9604644775390625e-8f; memcpy(&b, &z, 4); b |= s; } memcpy(&f[k], &b, 4); }
            return f;
        }
        at += e[1];
    }
    lbnn_fail(g, "weights %s are not there", [key UTF8String]); return NULL;
}
static BOOL shape_of(NSDictionary *shapes, NSString *name, int64_t *d) { NSDictionary *s = [shapes objectForKey: name]; if (![s isKindOfClass: [NSDictionary class]]) return NO; d[0] = value(s, @"n", 1); d[1] = value(s, @"k", 1); d[2] = value(s, @"h", 1); d[3] = value(s, @"w", 1); return d[0] > 0 && d[1] > 0 && d[2] > 0 && d[3] > 0; }
static lbnn_graph *read_layers(NSString *folder) {
    lbnn_graph *g = lbnn_new(); NSString *base = [folder stringByAppendingPathComponent: @"model.espresso"];
    NSData *net = [NSData dataWithContentsOfFile: [base stringByAppendingString: @".net"]], *sh = [NSData dataWithContentsOfFile: [base stringByAppendingString: @".shape"]], *we = [NSData dataWithContentsOfFile: [base stringByAppendingString: @".weights"]];
    NSDictionary *n = net ? [NSJSONSerialization JSONObjectWithData: net options: 0 error: NULL] : nil, *s = sh ? [NSJSONSerialization JSONObjectWithData: sh options: 0 error: NULL] : nil;
    NSArray *layers = [n isKindOfClass: [NSDictionary class]] ? [n objectForKey: @"layers"] : nil; NSDictionary *shapes = [s isKindOfClass: [NSDictionary class]] ? [s objectForKey: @"layer_shapes"] : nil;
    if (![layers isKindOfClass: [NSArray class]] || ![shapes isKindOfClass: [NSDictionary class]] || we == nil) { lbnn_fail(g, "the layer list cannot be read"); return g; }
    const bytes w = {[we bytes], [we length]}; NSMutableDictionary *made = [NSMutableDictionary dictionary]; NSMutableSet *used = [NSMutableSet set]; NSMutableArray *marked = [NSMutableArray array], *tops = [NSMutableArray array];
    for (NSDictionary *l in layers) {
        NSString *type = [l objectForKey: @"type"], *top = [l objectForKey: @"top"], *bottom = [l objectForKey: @"bottom"]; int64_t x[4], y[4]; if (lbnn_reason(g)[0]) return g;
        if (![type isKindOfClass: [NSString class]] || ![top isKindOfClass: [NSString class]] || ![bottom isKindOfClass: [NSString class]]) { lbnn_fail(g, "a layer without a type, a top or a bottom"); return g; }
        NSArray *from = [bottom componentsSeparatedByString: @","]; lbnn_node d; memset(&d, 0, sizeof d); d.groups = d.stride[0] = d.stride[1] = d.dilation[0] = d.dilation[1] = d.kernel[0] = d.kernel[1] = 1; if ([from count] > 60) { lbnn_fail(g, "a layer with too many bottoms"); return g; }
        for (NSString *b in from) {
            if (!shape_of(shapes, b, x)) { lbnn_fail(g, "the shape of %.60s is not known", [b UTF8String]); return g; }
            if ([made objectForKey: b] == nil) [made setObject: [NSNumber numberWithInt: lbnn_input(g, [b UTF8String], LBNN_F32, 4, x)] forKey: b];
            d.in[d.ins++] = [[made objectForKey: b] intValue]; [used addObject: b];
        }
        shape_of(shapes, [from objectAtIndex: 0], x); if (!shape_of(shapes, top, y)) { lbnn_fail(g, "the shape of %.60s is not known", [top UTF8String]); return g; }
        int relu = 0, tanh_ = 0; const int k1 = (int) value(l, @"nB", 0), c1 = (int) value(l, @"nC", 0);
        if ([type isEqualToString: @"convolution"] || [type isEqualToString: @"inner_product"]) {
            const BOOL full = [type isEqualToString: @"inner_product"]; const int64_t k = full ? k1 : (int64_t) value(l, @"K", 0), c = full ? c1 : (int64_t) value(l, @"C", 0), kh = full ? 1 : (int64_t) value(l, @"Ny", 1), kw = full ? 1 : (int64_t) value(l, @"Nx", 1); d.op = LBNN_CONV; d.groups = (int) value(l, @"n_groups", 1);
            if (k < 1 || c < 1 || kh < 1 || kw < 1 || d.groups < 1 || k % d.groups || value(l, @"has_batch_norm", 0) || value(l, @"has_prelu", 0) || value(l, @"n_parallel", 1) != 1 || value(l, @"is_atrous", 0) || value(l, @"pad_fill_mode", 0) || value(l, @"deconvolution", 0)) { lbnn_fail(g, "a convolution of another kind (%.60s)", [top UTF8String]); return g; }
            float *f = weights(g, w, l, @"blob_weights", (size_t) (c * (k / d.groups) * kh * kw)); if (f == NULL) return g; const int64_t ws[4] = {c, k / d.groups, kh, kw}; d.in[1] = lbnn_const(g, 4, ws, f); free(f); d.ins = 2;
            if (value(l, @"has_biases", 0)) { f = weights(g, w, l, @"blob_biases", (size_t) c); if (f == NULL) return g; d.in[2] = lbnn_const(g, 1, &c, f); free(f); d.ins = 3; }
            d.stride[0] = (int) value(l, @"stride_y", 1); d.stride[1] = (int) value(l, @"stride_x", 1); d.dilation[0] = (int) value(l, @"dilation_y", value(l, @"dilation_h", 1)); d.dilation[1] = (int) value(l, @"dilation_x", value(l, @"dilation_w", 1)); relu = value(l, full ? @"has_relu" : @"fused_relu", 0) != 0; tanh_ = value(l, full ? @"has_tanh" : @"fused_tanh", 0) != 0;
            if (full && x[0] * x[1] * x[2] * x[3] != k) { lbnn_fail(g, "a full layer of another size"); return g; }
            if (full) { lbnn_node v = d; const int64_t vs[4] = {1, k, 1, 1}; v.op = LBNN_VIEW; v.ins = 1; d.in[0] = lbnn_add(g, &v, 4, vs); x[0] = 1; x[1] = k; x[2] = x[3] = 1; }
        } else if ([type isEqualToString: @"pool"]) {
            d.op = value(l, @"avg_or_max", 0) == 1 ? LBNN_MAXPOOL : LBNN_AVGPOOL; d.kernel[0] = (int) value(l, @"size_y", 1); d.kernel[1] = (int) value(l, @"size_x", 1); d.stride[0] = (int) value(l, @"stride_y", 1); d.stride[1] = (int) value(l, @"stride_x", 1); d.exclude_padding = value(l, @"average_count_exclude_padding", 0) != 0;
            if (value(l, @"is_global", 0)) { d.kernel[0] = (int) x[2]; d.kernel[1] = (int) x[3]; d.stride[0] = d.stride[1] = 1; }
        } else if ([type isEqualToString: @"batchnorm"]) { // for each channel: gamma, beta, mean, sqrt(variance + epsilon)
            const int64_t c = (int64_t) value(l, @"C", 0); d.op = LBNN_BATCHNORM; if (c < 1 || c != x[1]) { lbnn_fail(g, "a normalisation of another size"); return g; } float *f = weights(g, w, l, @"blob_batchnorm_params", (size_t) c * 4); if (f == NULL) return g;
            float *a = malloc((size_t) c * 8); if (a == NULL) { free(f); lbnn_fail(g, "no memory"); return g; } for (int64_t i = 0; i < c; i++) { a[i] = f[4 * i] / f[4 * i + 3]; a[c + i] = f[4 * i + 1] - f[4 * i + 2] * a[i]; } d.in[1] = lbnn_const(g, 1, &c, a); d.in[2] = lbnn_const(g, 1, &c, a + c); d.ins = 3; free(a); free(f);
        } else if ([type isEqualToString: @"activation"]) {
            switch ((int) value(l, @"mode", -1)) { case 0: d.op = LBNN_RELU; break; case 1: d.op = LBNN_TANH; break; case 2: d.op = LBNN_LEAKY; d.alpha = (float) value(l, @"alpha", 0); break; case 3: d.op = LBNN_SIGMOID; break; default: lbnn_fail(g, "the activation %d", (int) value(l, @"mode", -1)); return g; }
        } else if ([type isEqualToString: @"cast"] || [type isEqualToString: @"reshape"] || [type isEqualToString: @"flatten"] || [type isEqualToString: @"copy"]) {
            d.op = LBNN_VIEW; const int mode = (int) value(l, @"mode", 0), flat = [type isEqualToString: @"flatten"]; if (mode && !flat && [type isEqualToString: @"reshape"]) { lbnn_fail(g, "a reshape of another order"); return g; }
            if (mode && flat) { lbnn_node v = d; const int64_t vs[4] = {x[0], x[2], x[3], x[1]}; v.op = LBNN_TRANSPOSE; v.perm[0] = 0; v.perm[1] = 2; v.perm[2] = 3; v.perm[3] = 1; d.in[0] = lbnn_add(g, &v, 4, vs); } // (the channel last)
        }
        else { lbnn_fail(g, "the layer %.40s", [type UTF8String]); return g; }
        if (d.op == LBNN_CONV || d.op == LBNN_MAXPOOL || d.op == LBNN_AVGPOOL) { // pad_mode 0: these borders; 1: the result keeps the size; 2: none
            const int mode = (int) value(l, @"pad_mode", 0); if (mode == 0) { d.pad[0] = (int) value(l, @"pad_t", 0); d.pad[1] = (int) value(l, @"pad_b", 0); d.pad[2] = (int) value(l, @"pad_l", 0); d.pad[3] = (int) value(l, @"pad_r", 0); }
            else if (mode == 1) for (int i = 0; i < 2; i++) { const int64_t out = (x[2 + i] + d.stride[i] - 1) / d.stride[i], size = i ? value(l, @"Nx", d.kernel[1]) : value(l, @"Ny", d.kernel[0]); int64_t t = (out - 1) * d.stride[i] + (int64_t) d.dilation[i] * (size - 1) + 1 - x[2 + i]; if (t < 0) t = 0; d.pad[2 * i] = (int) (t / 2); d.pad[2 * i + 1] = (int) (t - t / 2); }
        }
        int out; if (d.op == LBNN_CONV && [type isEqualToString: @"inner_product"]) { const int64_t flat[4] = {1, c1, 1, 1}; lbnn_node v; memset(&v, 0, sizeof v); v.op = LBNN_VIEW; v.ins = 1; v.in[0] = lbnn_add(g, &d, 4, flat); out = lbnn_add(g, &v, 4, y); } else out = lbnn_add(g, &d, 4, y);
        if (relu || tanh_) { lbnn_node v; memset(&v, 0, sizeof v); v.op = relu ? LBNN_RELU : LBNN_TANH; v.ins = 1; v.in[0] = out; out = lbnn_add(g, &v, 4, y); }
        if (out < 0) return g;
        [made setObject: [NSNumber numberWithInt: out] forKey: top]; [tops addObject: top]; id a = [l objectForKey: @"attributes"]; if ([a isKindOfClass: [NSDictionary class]] && value(a, @"is_output", 0)) [marked addObject: top];
    }
    if ([marked count] == 0) for (NSString *t in tops) if (![used containsObject: t]) [marked addObject: t];
    for (NSString *t in marked) lbnn_output(g, [t UTF8String], LBNN_F32, [[made objectForKey: t] intValue]);
    lbnn_finish(g); return g;
}
static lbnn_graph *read_model(NSString *folder) {
    NSData *mil = [NSData dataWithContentsOfFile: [folder stringByAppendingPathComponent: @"model.mil"]];
    return mil ? lbnn_read_mil([mil bytes], [mil length], [folder fileSystemRepresentation]) : read_layers(folder);
}

// ---- the model
typedef struct idle { lbnn_context *context; struct idle *next; } idle;
LOCAL @interface LBModel : MLModel @end
static char sState;
typedef struct { lbnn_graph *graph; void *card; int card_state /* 0: not asked yet, 1: there, 2: none */; pthread_mutex_t lock, asking; idle *ready; NSString *names[64]; NSArray *shapes[64]; id configuration; } state; // names and shapes: of the outputs
LOCAL @interface LBModelState : NSObject { @public state s; } @end
// The large models run on the graphics card (the host's lb_nn_gpu_*, DirectML), if there is one that can: the stem splitter's then take a quarter of the time and leave
// the processors alone. Asked at the first run, kept with the model; when the card fails, this model goes on without it. LB_COREML_NO_GPU=1: never.
static void *(*sCardOpen)(const lbgpu_model *, char *, size_t); static int (*sCardRun)(void *, const float *const *, float *const *); static void (*sCardClose)(void *);
static void find_card(void) { if (getenv("LB_COREML_NO_GPU")) return; sCardRun = dlsym(RTLD_DEFAULT, "lb_nn_gpu_run"); sCardClose = dlsym(RTLD_DEFAULT, "lb_nn_gpu_close"); if (sCardRun && sCardClose) sCardOpen = dlsym(RTLD_DEFAULT, "lb_nn_gpu_open"); }
static int on_card(state *s, const float *const *in, float *const *out) {
    static pthread_once_t once = PTHREAD_ONCE_INIT; pthread_once(&once, find_card); if (sCardOpen == NULL || __atomic_load_n(&s->card_state, __ATOMIC_ACQUIRE) == 2) return 0;
    pthread_mutex_lock(&s->asking); // (one run at a time: the card does nothing side by side)
    if (s->card_state == 0) {
        char why[400] = "no memory"; lbgpu_model *m = lbnn_work(s->graph) > 2e10 ? lbnn_describe(s->graph) : NULL; if (m) { s->card = sCardOpen(m, why, sizeof why); lbnn_undescribe(m); fprintf(stderr, "LB_COREML on the graphics card: %s%s\n", s->card ? "" : "no, ", why); }
        __atomic_store_n(&s->card_state, s->card ? 1 : 2, __ATOMIC_RELEASE);
    }
    int done = 0; if (s->card_state == 1) { done = sCardRun(s->card, in, out) == 0; if (!done) { sCardClose(s->card); s->card = NULL; __atomic_store_n(&s->card_state, 2, __ATOMIC_RELEASE); } }
    pthread_mutex_unlock(&s->asking); return done;
}
@implementation LBModelState
- (void) dealloc { if (s.card) sCardClose(s.card); pthread_mutex_destroy(&s.asking); while (s.ready) { idle *i = s.ready; s.ready = i->next; lbnn_context_free(i->context); free(i); } lbnn_free(s.graph); for (int i = 0; i < 64; i++) { [s.names[i] release]; [s.shapes[i] release]; } [s.configuration release]; pthread_mutex_destroy(&s.lock); [super dealloc]; }
@end
static NSError *trouble(NSString *what) { return [NSError errorWithDomain: @"com.apple.CoreML" code: 0 userInfo: [NSDictionary dictionaryWithObject: what forKey: NSLocalizedDescriptionKey]]; }
static BOOL plain(MLMultiArray *a) { NSArray *sh = a.shape, *st = a.strides; NSInteger e = 1; for (NSInteger i = (NSInteger) [sh count] - 1; i >= 0; i--) { const NSInteger d = [[sh objectAtIndex: i] integerValue]; if (d != 1 && [[st objectAtIndex: i] integerValue] != e) return NO; e *= d; } return YES; }
static void each(MLMultiArray *a, float *numbers, size_t count, BOOL out) { // numbers <-> the array, in the order of its shape
    const NSInteger type = a.dataType; char *p = a.dataPointer; if (type == kFloat32 && plain(a)) { if (out) memcpy(p, numbers, count * 4); else memcpy(numbers, p, count * 4); return; }
    NSArray *sh = a.shape, *st = a.strides; const int r = (int) [sh count]; NSInteger d[16], s[16], i_[16] = {0}, at = 0; for (int i = 0; i < r && i < 16; i++) { d[i] = [[sh objectAtIndex: i] integerValue]; s[i] = [[st objectAtIndex: i] integerValue]; }
    for (size_t k = 0; k < count; k++) {
        if (type == kFloat32) { float *q = (float *) p + at; if (out) *q = numbers[k]; else numbers[k] = *q; } else if (type == kFloat64) { double *q = (double *) p + at; if (out) *q = numbers[k]; else numbers[k] = (float) *q; } else if (type == kInt32) { int32_t *q = (int32_t *) p + at; if (out) *q = (int32_t) numbers[k]; else numbers[k] = (float) *q; }
        for (int i = r - 1; i >= 0; i--) { at += s[i]; if (++i_[i] < d[i]) break; at -= s[i] * d[i]; i_[i] = 0; }
    }
}
static int sTrace;
// Large models (the stem splitter's take 3e12 multiplications for 13 seconds of music) share the processors, two of which stay free; the small ones run on the caller's thread alone, which may be one for audio.
static lbnn_context *prepared(const lbnn_graph *g) { lbnn_context *c = lbnn_context_new(g); if (c && lbnn_work(g) > 1e9) { const char *n = getenv("LB_COREML_THREADS"); int most = n ? atoi(n) : (int) sysconf(_SC_NPROCESSORS_ONLN) - 2; lbnn_threads(c, most > 24 ? 24 : most); } return c; }
static void traced(const lbnn_graph *g, const float *const *in, float *const *out) { // LB_TRACE_COREML=2: what goes in and comes out, now and then
    static unsigned runs; const unsigned n = __sync_add_and_fetch(&runs, 1); if (n > 20 && n % 50) return;
    double sum = 0, top = -1e30; size_t at = 0; const size_t a = lbnn_input_at(g, 0)->count, b = lbnn_output_at(g, 0)->count; for (size_t i = 0; i < a; i++) sum += in[0][i] * in[0][i]; for (size_t i = 0; i < b; i++) if (out[0][i] > top) { top = out[0][i]; at = i; }
    fprintf(stderr, "LB_COREML run %u: in rms %g (first %g %g %g), out most %g at %zu\n", n, sqrt(sum / (double) a), in[0][0], in[0][1], in[0][2], top, at);
}
static void dumped(const lbnn_graph *g, const float *const *in, float *const *out) { // LB_COREML_DUMP=<folder>: the numbers of the first 40 runs (LB_COREML_DUMP_MOST), as files
    static unsigned runs; const char *to = getenv("LB_COREML_DUMP"), *most = getenv("LB_COREML_DUMP_MOST"); if (to == NULL) return; const unsigned n = __sync_add_and_fetch(&runs, 1); if (n > (most ? (unsigned) atoi(most) : 40)) return;
    for (int k = 0, a = lbnn_inputs(g), b = lbnn_outputs(g); k < a + b; k++) { const lbnn_io *d = k < a ? lbnn_input_at(g, k) : lbnn_output_at(g, k - a); char name[1200]; snprintf(name, sizeof name, "%s/run%02u-%s%d-%zu.f32", to, n, k < a ? "in" : "out", k < a ? k : k - a, d->count); FILE *f = fopen(name, "wb"); if (f == NULL) return; fwrite(k < a ? in[k] : out[k - a], 4, d->count, f); fclose(f); }
}
@implementation LBModel
- (id) configuration { LBModelState *m = objc_getAssociatedObject(self, &sState); return m ? m->s.configuration : nil; }
- (id) predictionFromFeatures: (id <MLFeatureProvider>) input options: (id) options error: (NSError **) error {
    LBModelState *m = objc_getAssociatedObject(self, &sState); const lbnn_graph *g = m->s.graph; const int nin = lbnn_inputs(g), nout = lbnn_outputs(g); const float *in[64]; float *out[64]; float *own[64] = {0}, *made[64] = {0}; id result = nil; NSString *wrong = nil; MLMultiArray *arrays[64] = {nil};
    for (int i = 0; i < nin && !wrong; i++) {
        const lbnn_io *d = lbnn_input_at(g, i); MLMultiArray *a = [[input featureValueForName: [NSString stringWithUTF8String: d->name]] multiArrayValue];
        if (a == nil) wrong = [NSString stringWithFormat: @"The input %s is missing.", d->name]; else if ((size_t) a.count != d->count) wrong = [NSString stringWithFormat: @"The input %s has %ld numbers instead of %zu.", d->name, (long) a.count, d->count];
        else if (a.dataType != kFloat32 && a.dataType != kFloat64 && a.dataType != kInt32) wrong = @"An input is of a type that is not known.";
        else if (a.dataType == kFloat32 && plain(a)) in[i] = a.dataPointer; else { if ((own[i] = malloc(d->count * 4 + 4)) == NULL) { wrong = @"no memory"; break; } each(a, own[i], d->count, NO); in[i] = own[i]; }
    }
    NSDictionary *places = [options respondsToSelector: @selector(outputBackings)] ? [options outputBackings] : nil;
    for (int i = 0; i < nout && !wrong; i++) {
        const lbnn_io *d = lbnn_output_at(g, i); id place = [places objectForKey: m->s.names[i]];
        arrays[i] = [place isKindOfClass: [MLMultiArray class]] && (size_t) [place count] == d->count && ([place dataType] == kFloat32 || [place dataType] == kFloat64 || [place dataType] == kInt32) ? [place retain] : [[MLMultiArray alloc] initWithShape: m->s.shapes[i] dataType: kFloat32 error: NULL];
        if (arrays[i] == nil) wrong = @"no memory"; else if (arrays[i].dataType == kFloat32 && plain(arrays[i])) out[i] = arrays[i].dataPointer; else if ((out[i] = made[i] = malloc(d->count * 4 + 4)) == NULL) wrong = @"no memory";
    }
    if (!wrong && on_card(&m->s, in, out)) { if (sTrace) traced(g, in, out); dumped(g, in, out); }
    else if (!wrong) {
        pthread_mutex_lock(&m->s.lock); idle *c = m->s.ready; if (c) m->s.ready = c->next; pthread_mutex_unlock(&m->s.lock);
        if (c == NULL && (c = calloc(1, sizeof *c)) != NULL && (c->context = prepared(g)) == NULL) { free(c); c = NULL; }
        if (c == NULL) wrong = @"no memory"; else { lbnn_run(c->context, in, out); if (sTrace) traced(g, in, out); dumped(g, in, out); pthread_mutex_lock(&m->s.lock); c->next = m->s.ready; m->s.ready = c; pthread_mutex_unlock(&m->s.lock); }
    }
    if (!wrong) { NSMutableDictionary *values = [NSMutableDictionary dictionaryWithCapacity: nout]; for (int i = 0; i < nout; i++) { if (made[i]) each(arrays[i], made[i], lbnn_output_at(g, i)->count, YES); [values setObject: [MLFeatureValue featureValueWithMultiArray: arrays[i]] forKey: m->s.names[i]]; } result = [[[MLDictionaryFeatureProvider alloc] initWithDictionary: values error: error] autorelease]; }
    else if (error) *error = trouble(wrong);
    for (int i = 0; i < 64; i++) { free(own[i]); free(made[i]); [arrays[i] release]; }
    return result;
}
- (id) predictionFromFeatures: (id <MLFeatureProvider>) input error: (NSError **) error { return [self predictionFromFeatures: input options: nil error: error]; }
- (void) predictionFromFeatures: (id <MLFeatureProvider>) input options: (id) options completionHandler: (void (^)(id, NSError *)) handler { NSError *e = nil; id r = [self predictionFromFeatures: input options: options error: &e]; handler(r, r ? nil : e); }
- (void) predictionFromFeatures: (id <MLFeatureProvider>) input completionHandler: (void (^)(id, NSError *)) handler { [self predictionFromFeatures: input options: nil completionHandler: handler]; }
- (id) predictionsFromBatch: (id <MLBatchProvider>) batch options: (id) options error: (NSError **) error { NSMutableArray *all = [NSMutableArray array]; for (NSInteger i = 0; i < [batch count]; i++) { id r = [self predictionFromFeatures: [batch featuresAtIndex: i] options: options error: error]; if (r == nil) return nil; [all addObject: r]; } return [[[MLArrayBatchProvider alloc] initWithFeatureProviderArray: all] autorelease]; }
- (id) predictionsFromBatch: (id <MLBatchProvider>) batch error: (NSError **) error { return [self predictionsFromBatch: batch options: nil error: error]; }
@end

static NSArray *declared(NSString *folder, NSString *name) { // the shape the model declares for an output, where it says one
    NSData *d = [NSData dataWithContentsOfFile: [folder stringByAppendingPathComponent: @"metadata.json"]]; id all = d ? [NSJSONSerialization JSONObjectWithData: d options: 0 error: NULL] : nil; if (![all isKindOfClass: [NSArray class]] || [all count] == 0) return nil;
    for (NSDictionary *o in [[all objectAtIndex: 0] objectForKey: @"outputSchema"]) if ([[o objectForKey: @"name"] isEqual: name]) { NSData *s = [[o objectForKey: @"shape"] dataUsingEncoding: NSUTF8StringEncoding]; id shape = s ? [NSJSONSerialization JSONObjectWithData: s options: 0 error: NULL] : nil; return [shape isKindOfClass: [NSArray class]] && [shape count] ? shape : nil; }
    return nil;
}
static id (*sLoad)(id, SEL, NSURL *, id, NSError **);
static id load(id self, SEL cmd, NSURL *url, id configuration, NSError **error) {
    NSString *folder = [url isFileURL] ? [url path] : nil; lbnn_graph *g = folder ? read_model(folder) : NULL;
    // Models that need more memory than this are not taken on: the application goes its way without them. LB_COREML_MAX_MB=<n>: another limit.
    const char *most = getenv("LB_COREML_MAX_MB");
    if (g && !lbnn_reason(g)[0] && lbnn_memory(g) >> 20 > (size_t) (most ? atoi(most) : 2048)) { fprintf(stderr, "LB_COREML %s: needs %zu MB\n", [[folder lastPathComponent] UTF8String], lbnn_memory(g) >> 20); lbnn_free(g); return sLoad(self, cmd, url, configuration, error); }
    if (g == NULL || lbnn_reason(g)[0] || lbnn_inputs(g) > 64 || lbnn_outputs(g) > 64) { fprintf(stderr, "LB_COREML %s: %s\n", [[folder lastPathComponent] UTF8String], g ? lbnn_reason(g) : "not a file"); lbnn_free(g); return sLoad(self, cmd, url, configuration, error); }
    LBModelState *m = [[LBModelState alloc] init]; m->s.graph = g; pthread_mutex_init(&m->s.lock, NULL); pthread_mutex_init(&m->s.asking, NULL); m->s.configuration = [configuration retain];
    for (int i = 0; i < lbnn_outputs(g); i++) {
        const lbnn_io *o = lbnn_output_at(g, i); m->s.names[i] = [[NSString alloc] initWithUTF8String: o->name]; NSArray *s = declared(folder, m->s.names[i]); size_t n = 1; for (NSNumber *k in s) n *= (size_t) [k integerValue];
        if (s == nil || n != o->count) { NSMutableArray *w = [NSMutableArray array]; for (int k = 0; k < o->rank; k++) [w addObject: [NSNumber numberWithLongLong: o->dim[k]]]; s = w; } m->s.shapes[i] = [s copy];
    }
    if (lbnn_work(g) <= 2e10 && (m->s.ready = calloc(1, sizeof(idle))) != NULL && (m->s.ready->context = prepared(g)) == NULL) { free(m->s.ready); m->s.ready = NULL; }
    if (getenv("LB_TRACE_COREML")) fprintf(stderr, "LB_COREML %s loaded: %d inputs, %d outputs, %zu kB\n", [[folder lastPathComponent] UTF8String], lbnn_inputs(g), lbnn_outputs(g), lbnn_memory(g) / 1024);
    id model = [[LBModel alloc] init]; objc_setAssociatedObject(model, &sState, m, OBJC_ASSOCIATION_RETAIN); [m release]; return [model autorelease];
}
static id load_plain(id self, SEL cmd, NSURL *url, NSError **error) { return [MLModel modelWithContentsOfURL: url configuration: nil error: error]; }
static void load_later(id self, SEL cmd, NSURL *url, id configuration, void (^handler)(id, NSError *)) {
    handler = [[handler copy] autorelease]; dispatch_async(dispatch_get_global_queue(0, 0), ^{ @autoreleasepool { NSError *e = nil; id m = [MLModel modelWithContentsOfURL: url configuration: configuration error: &e]; handler(m, m ? nil : e); } });
}
__attribute__((constructor)) static void install(void) {
    Class c = object_getClass(objc_getClass("MLModel")); Method one = class_getInstanceMethod(c, @selector(modelWithContentsOfURL:configuration:error:)), two = class_getInstanceMethod(c, sel_registerName("modelWithContentsOfURL:error:")), later = class_getInstanceMethod(c, sel_registerName("loadContentsOfURL:configuration:completionHandler:"));
    const char *trace = getenv("LB_TRACE_COREML"); sTrace = trace && trace[0] == '2';
    if (one == NULL || getenv("LB_NO_COREML")) return; /* as before: models are not loaded */ sLoad = (id (*)(id, SEL, NSURL *, id, NSError **)) method_setImplementation(one, (IMP) load); if (two) method_setImplementation(two, (IMP) load_plain); if (later) method_setImplementation(later, (IMP) load_later);
}
