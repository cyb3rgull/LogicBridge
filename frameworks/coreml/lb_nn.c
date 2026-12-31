#include "lb_nn.h"
#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef float v8 __attribute__((vector_size(32)));
typedef int32_t v8i __attribute__((vector_size(32)));
typedef float v8u __attribute__((vector_size(32), aligned(4), may_alias));
#define LOAD(p) ((v8) *(const v8u *) (p))
#define STORE(p, v) (*(v8u *) (p) = (v8u) (v))
#ifdef __clang__
#define SWAPPED(v) __builtin_shufflevector(v, v, 1, 0, 3, 2, 5, 4, 7, 6)
#else
#define SWAPPED(v) __builtin_shuffle(v, (v8i) {1, 0, 3, 2, 5, 4, 7, 6})
#endif
#define V(f) ((v8) {f, f, f, f, f, f, f, f})
typedef void two(const float *, int, const float *, int, float *, long);
typedef struct {
    void (*sums)(const float *, const int32_t *, const float *, long, float, float *, long); float (*dot)(const float *, const float *, long);
    void (*sigmoid)(const float *, float *, long), (*expo)(const float *, float *, long), (*tanh)(const float *, float *, long);
    two *two[6]; void (*line)(const float *, float, float, float *, long), (*relu)(const float *, float, float *, long), (*abs)(const float *, float *, long), (*root)(const float *, float *, long);
    void (*gelu)(const float *, float *, long), (*strip)(const float *, long, const float *, long, const float *, float *, long, long), (*soft)(float *, float, long), (*more)(const float *, float, float *, long), (*turn)(const float *, const float *, const float *, float *, long); double (*sum)(const float *, long);
} kernels;
#pragma STDC FP_CONTRACT ON
#pragma clang diagnostic ignored "-Wpsabi"
#pragma GCC diagnostic ignored "-Wpsabi"
#define TARGET
#define K(x) x##_any
#include "lb_nn_kernels.inc"
#define TARGET __attribute__((target("avx2,fma")))
#define K(x) x##_fma
#include "lb_nn_kernels.inc"
static const kernels *best(void) {
    static const kernels *found;
    if (found == NULL) {
        unsigned a = 1, b, c = 0, d, x = 0, y = 0; __asm__("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d)); int good = (c >> 12 & 1) && (c >> 27 & 1) && (c >> 28 & 1);
        if (good) { __asm__("xgetbv" : "=a"(x), "=d"(y) : "c"(0)); a = 7; c = 0; __asm__("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d)); good = (x & 6) == 6 && (b >> 5 & 1); }
        found = good && getenv("LB_NN_PLAIN") == NULL ? &all_fma : &all_any;
    }
    return found;
}

// ---- the graph
enum { SOURCE_CONST, SOURCE_INPUT, SOURCE_NODE };
typedef struct { int rank; int64_t dim[LBNN_RANK]; size_t count; int source, which /* input or node */, root /* a view of this value */; size_t shift /* from its beginning */; float *numbers; int first, last /* node that makes it, the last that reads it */, overread; size_t offset; } value;
typedef struct { int32_t *at; long terms; size_t scratch, own /* for each thread */; int padded; float *strips /* a linear layer's weights, 16 results beside each other */; } plan;
struct lbnn_graph {
    value *values; int nvalues, room; lbnn_node *nodes; plan *plans; int nnodes, nroom; lbnn_io *in, *out; int *in_value, *out_value; int nin, nout; size_t memory, own; int finished; char reason[400];
};
typedef void work(void *, long from, long to, float *own);
typedef struct { pthread_mutex_t lock; pthread_cond_t go, ready; pthread_t *threads; struct lbnn_context *c; int n, stop, busy; unsigned turn; work *f; void *arg; long size, grain, next; } pool;
struct lbnn_context { const lbnn_graph *g; const kernels *k; char *raw; float *memory; const float **at; float **out_at; float *own; pool *pool; };
#define PAD LBNN_BEHIND // numbers behind every buffer that may be read, not used

lbnn_graph *lbnn_new(void) { return calloc(1, sizeof(lbnn_graph)); }
const char *lbnn_reason(const lbnn_graph *g) { return g == NULL ? "no memory" : g->reason; }
void lbnn_fail(lbnn_graph *g, const char *f, ...) { if (g == NULL || g->reason[0]) return; va_list a; va_start(a, f); vsnprintf(g->reason, sizeof g->reason, f, a); va_end(a); }
void lbnn_free(lbnn_graph *g) {
    if (g == NULL) return;
    for (int i = 0; i < g->nvalues; i++) free(g->values[i].numbers);
    if (g->plans) for (int i = 0; i < g->nnodes; i++) { free(g->plans[i].at); free(g->plans[i].strips); }
    free(g->values); free(g->nodes); free(g->plans); free(g->in); free(g->out); free(g->in_value); free(g->out_value); free(g);
}
static int new_value(lbnn_graph *g, int rank, const int64_t *dim) {
    if (g == NULL || g->reason[0]) return -1;
    if (rank < 0 || rank > LBNN_RANK) { lbnn_fail(g, "a value of %d dimensions", rank); return -1; }
    if (g->nvalues == g->room) { const int room = g->room ? g->room * 2 : 256; value *v = realloc(g->values, (size_t) room * sizeof *v); if (v == NULL) { lbnn_fail(g, "no memory"); return -1; } g->values = v; g->room = room; }
    value *v = &g->values[g->nvalues]; memset(v, 0, sizeof *v); v->rank = rank; v->count = 1; v->root = g->nvalues; v->first = v->last = -1;
    for (int i = 0; i < rank; i++) { if (dim[i] < 1 || dim[i] > (1 << 28)) { lbnn_fail(g, "a dimension of %lld", (long long) dim[i]); return -1; } v->dim[i] = dim[i]; v->count *= (size_t) dim[i]; if (v->count > ((size_t) 1 << 30)) { lbnn_fail(g, "too many numbers"); return -1; } }
    return g->nvalues++;
}
static int add_io(lbnn_graph *g, lbnn_io **list, int **values, int *n, const char *name, int type, int v) {
    lbnn_io *l = realloc(*list, (size_t) (*n + 1) * sizeof *l); if (l) *list = l; int *w = realloc(*values, (size_t) (*n + 1) * sizeof *w); if (w) *values = w;
    if (l == NULL || w == NULL) { lbnn_fail(g, "no memory"); return -1; }
    l += *n; memset(l, 0, sizeof *l); if (strlen(name) >= sizeof l->name) { lbnn_fail(g, "a name of %zu letters", strlen(name)); return -1; }
    strcpy(l->name, name); l->rank = g->values[v].rank; memcpy(l->dim, g->values[v].dim, sizeof l->dim); l->count = g->values[v].count; l->type = type; w[*n] = v; return (*n)++;
}
int lbnn_input(lbnn_graph *g, const char *name, int type, int rank, const int64_t *dim) {
    const int v = new_value(g, rank, dim); if (v < 0) return -1;
    g->values[v].source = SOURCE_INPUT; g->values[v].which = g->nin; return add_io(g, &g->in, &g->in_value, &g->nin, name, type, v) < 0 ? -1 : v;
}
int lbnn_const(lbnn_graph *g, int rank, const int64_t *dim, const float *numbers) {
    const int v = new_value(g, rank, dim); if (v < 0) return -1;
    value *x = &g->values[v]; x->source = SOURCE_CONST; x->numbers = malloc((x->count + PAD) * 4); if (x->numbers == NULL) { lbnn_fail(g, "no memory"); return -1; }
    memcpy(x->numbers, numbers, x->count * 4); memset(x->numbers + x->count, 0, PAD * 4); return v;
}
int lbnn_take(lbnn_graph *g, int rank, const int64_t *dim, float *numbers) {
    const int v = new_value(g, rank, dim); if (v < 0) { free(numbers); return -1; }
    value *x = &g->values[v]; x->source = SOURCE_CONST; x->numbers = numbers; memset(numbers + x->count, 0, PAD * 4); return v;
}
int lbnn_output(lbnn_graph *g, const char *name, int type, int v) { if (g == NULL || g->reason[0]) return -1; if (v < 0 || v >= g->nvalues) { lbnn_fail(g, "an output that is not made"); return -1; } return add_io(g, &g->out, &g->out_value, &g->nout, name, type, v); }
int lbnn_inputs(const lbnn_graph *g) { return g->nin; } int lbnn_outputs(const lbnn_graph *g) { return g->nout; }
const lbnn_io *lbnn_input_at(const lbnn_graph *g, int i) { return i < 0 || i >= g->nin ? NULL : &g->in[i]; }
const lbnn_io *lbnn_output_at(const lbnn_graph *g, int i) { return i < 0 || i >= g->nout ? NULL : &g->out[i]; }
const int64_t *lbnn_shape(const lbnn_graph *g, int v, int *rank) { if (g == NULL || v < 0 || v >= g->nvalues) return NULL; *rank = g->values[v].rank; return g->values[v].dim; }
size_t lbnn_memory(const lbnn_graph *g) { return g->memory * 4; }

// A picture (batch, channels, height, width) out of 3 or 4 dimensions.
typedef struct { int64_t n, c, h, w; } four;
static int as_four(const value *v, four *f) { if (v->rank == 4) *f = (four) {v->dim[0], v->dim[1], v->dim[2], v->dim[3]}; else if (v->rank == 3) *f = (four) {v->dim[0], v->dim[1], 1, v->dim[2]}; else return 0; return 1; }
static int64_t swept(int64_t size, int pad, int kernel, int dilation, int stride) { const int64_t r = size + pad - ((int64_t) dilation * (kernel - 1) + 1); return r < 0 ? 0 : r / stride + 1; }

// Borders, steps and sizes of a window: none a model needs is larger, and none smaller lets a sum or product run over.
static int sane(const lbnn_node *n) { for (int i = 0; i < 4; i++) if (n->pad[i] < 0 || n->pad[i] > 65536) return 0; for (int i = 0; i < 2; i++) if (n->stride[i] < 1 || n->stride[i] > 65536 || n->dilation[i] < 1 || n->dilation[i] > 65536 || n->kernel[i] < 1 || n->kernel[i] > 65536) return 0; return n->groups <= 65536; }

int lbnn_add(lbnn_graph *g, lbnn_node *n, int rank, const int64_t *dim) {
    if (g == NULL || g->reason[0]) return -1;
#define NO(...) do { lbnn_fail(g, __VA_ARGS__); return -1; } while (0)
    if (n->ins < 1 || n->ins > 64) NO("an operation with %d inputs", n->ins);
    for (int i = 0; i < n->ins; i++) if (n->in[i] < 0 || n->in[i] >= g->nvalues) NO("an input that is not made yet");
    if (g->nnodes == g->nroom) { const int room = g->nroom ? g->nroom * 2 : 256; lbnn_node *l = realloc(g->nodes, (size_t) room * sizeof *l); if (l == NULL) NO("no memory"); g->nodes = l; g->nroom = room; }
    const int out = new_value(g, rank, dim); if (out < 0) return -1;
    value *y = &g->values[out]; const value *x = &g->values[n->in[0]]; four a, b; size_t want = 1;
    switch (n->op) {
    case LBNN_CONV: { // x, weights, bias or not
        if (n->ins < 2) NO("a convolution without weights"); const value *w = &g->values[n->in[1]]; const int g1 = n->groups < 1 ? (n->groups = 1) : n->groups; four k;
        if (!as_four(x, &a) || !as_four(y, &b) || !as_four(w, &k) || x->rank != y->rank || w->rank != x->rank || w->source != SOURCE_CONST) NO("a convolution of these shapes");
        if (a.c % g1 || k.n % g1 || k.c * g1 != a.c || k.n != b.c || a.n != b.n || n->stride[0] < 1 || n->stride[1] < 1 || n->dilation[0] < 1 || n->dilation[1] < 1) NO("a convolution whose channels do not fit");
        n->kernel[0] = k.h > 65536 ? 0 : (int) k.h; n->kernel[1] = k.w > 65536 ? 0 : (int) k.w; if (!sane(n)) NO("a convolution with a border or a step out of range");
        if (b.h != swept(a.h, n->pad[0] + n->pad[1], (int) k.h, n->dilation[0], n->stride[0]) || b.w != swept(a.w, n->pad[2] + n->pad[3], (int) k.w, n->dilation[1], n->stride[1])) NO("a convolution of another size");
        if (n->ins > 2 && (g->values[n->in[2]].source != SOURCE_CONST || g->values[n->in[2]].count != (size_t) k.n)) NO("a convolution's bias");
        break; }
    case LBNN_MATMUL: {
        if (n->ins != 2) NO("a matrix product of %d values", n->ins); const value *z = &g->values[n->in[1]]; if ( x->rank < 2 || z->rank < 2 || y->rank < 2) NO("a matrix product of these shapes");
        const int64_t m = x->dim[x->rank - (n->transpose_x ? 1 : 2)], k = x->dim[x->rank - (n->transpose_x ? 2 : 1)], k2 = z->dim[z->rank - (n->transpose_y ? 1 : 2)], c = z->dim[z->rank - (n->transpose_y ? 2 : 1)];
        if (k != k2 || y->dim[y->rank - 2] != m || y->dim[y->rank - 1] != c) NO("a matrix product whose sizes do not fit");
        size_t p = m * k ? x->count / (size_t) (m * k) : 0, q = k * c ? z->count / (size_t) (k * c) : 0, r = m * c ? y->count / (size_t) (m * c) : 0; if ((p != r && p != 1) || (q != r && q != 1)) NO("a matrix product of these stacks"); break; }
    case LBNN_ADD: case LBNN_SUB: case LBNN_MUL: case LBNN_DIV: case LBNN_MAX: case LBNN_MIN: {
        if (n->ins != 2) NO("arithmetic with %d values", n->ins);
        for (int s = 0; s < 2; s++) { const value *z = &g->values[n->in[s]]; if (z->rank > y->rank) NO("arithmetic of these shapes"); for (int i = 0; i < z->rank; i++) { const int64_t d = z->dim[i], e = y->dim[y->rank - z->rank + i]; if (d != e && d != 1) NO("arithmetic of shapes that do not fit"); } } break; }
    case LBNN_RELU: case LBNN_LEAKY: case LBNN_SIGMOID: case LBNN_TANH: case LBNN_GELU: case LBNN_ABS: case LBNN_EXP: case LBNN_SQRT: case LBNN_VIEW: if (x->count != y->count) NO("a result of another size"); break;
    case LBNN_SOFTMAX: if (n->axis < 0) n->axis += x->rank; if (x->count != y->count || n->axis < 0 || n->axis >= x->rank) NO("a softmax of these shapes"); break;
    case LBNN_BATCHNORM: if (n->ins != 3 || x->rank < 2 || x->count != y->count) NO("a normalisation of these shapes"); for (int i = 1; i < 3; i++) if (g->values[n->in[i]].source != SOURCE_CONST || g->values[n->in[i]].count != (size_t) x->dim[1]) NO("a normalisation's numbers"); break;
    case LBNN_MAXPOOL: case LBNN_AVGPOOL:
        if (!as_four(x, &a) || !as_four(y, &b) || a.n != b.n || a.c != b.c || !sane(n)) NO("pooling of these shapes");
        if (b.h != swept(a.h, n->pad[0] + n->pad[1], n->kernel[0], 1, n->stride[0]) || b.w != swept(a.w, n->pad[2] + n->pad[3], n->kernel[1], 1, n->stride[1])) NO("pooling of another size"); break;
    case LBNN_CONCAT: { if (n->axis < 0) n->axis += y->rank; if (n->axis < 0 || n->axis >= y->rank) NO("joining along %d", n->axis); int64_t sum = 0;
        for (int i = 0; i < n->ins; i++) { const value *z = &g->values[n->in[i]]; if (z->rank != y->rank) NO("joining these shapes"); for (int d = 0; d < y->rank; d++) if (d == n->axis) sum += z->dim[d]; else if (z->dim[d] != y->dim[d]) NO("joining shapes that do not fit"); }
        if (sum != y->dim[n->axis]) NO("joining to another size"); break; }
    case LBNN_SLICE: if (x->rank != y->rank) NO("a part of these shapes"); for (int i = 0; i < x->rank; i++) { if (n->begin[i] < 0) n->begin[i] += x->dim[i]; if (n->begin[i] < 0 || n->begin[i] > x->dim[i] - y->dim[i]) NO("a part that is outside"); } break;
    case LBNN_TRANSPOSE: { int seen = 0; if (x->rank != y->rank) NO("turning these shapes"); for (int i = 0; i < x->rank; i++) { if (n->perm[i] < 0) n->perm[i] += x->rank; if (n->perm[i] < 0 || n->perm[i] >= x->rank || seen >> n->perm[i] & 1 || y->dim[i] != x->dim[n->perm[i]]) NO("turning to another shape"); seen |= 1 << n->perm[i]; } break; }
    case LBNN_LINEAR: { if (n->ins < 2 || n->ins > 3) NO("a linear layer of %d values", n->ins); const value *w = &g->values[n->in[1]]; if (x->rank < 1 || y->rank != x->rank || w->rank != 2 || w->source != SOURCE_CONST || w->numbers == NULL || w->dim[1] != x->dim[x->rank - 1] || w->dim[0] != y->dim[y->rank - 1]) NO("a linear layer of these shapes");
        for (int i = 0; i < x->rank - 1; i++) if (x->dim[i] != y->dim[i]) NO("a linear layer of another size"); if (n->ins > 2 && (g->values[n->in[2]].source != SOURCE_CONST || g->values[n->in[2]].count != (size_t) w->dim[0])) NO("a linear layer's bias"); break; }
    case LBNN_DECONV: { if (n->ins < 2 || n->ins > 3) NO("a convolution backwards of %d values", n->ins); const value *w = &g->values[n->in[1]]; if (x->rank != 3 || y->rank != 3 || w->rank != 3 || w->source != SOURCE_CONST || !sane(n) || n->groups != 1 || w->dim[0] != x->dim[1] || w->dim[1] != y->dim[1] || x->dim[0] != y->dim[0]) NO("a convolution backwards of these shapes");
        if (w->dim[2] > 65536 || y->dim[2] != (x->dim[2] - 1) * n->stride[1] + (w->dim[2] - 1) * n->dilation[1] + 1 - n->pad[2] - n->pad[3]) NO("a convolution backwards of another size"); n->kernel[1] = (int) w->dim[2];
        if (n->ins > 2 && (g->values[n->in[2]].source != SOURCE_CONST || g->values[n->in[2]].count != (size_t) w->dim[1])) NO("a convolution's bias"); break; }
    case LBNN_TILE: if (x->rank != y->rank) NO("repeating these shapes"); for (int i = 0; i < x->rank; i++) if (x->dim[i] != y->dim[i] && x->dim[i] != 1) NO("repeating more than one number"); break;
    case LBNN_PAD: if (x->rank < 1 || x->rank != y->rank || !sane(n)) NO("a border around these shapes"); for (int i = 0; i < x->rank - 1; i++) if (x->dim[i] != y->dim[i]) NO("a border in another dimension than the last");
        if (y->dim[y->rank - 1] != x->dim[x->rank - 1] + n->pad[2] + n->pad[3] || (n->axis && (n->pad[2] >= x->dim[x->rank - 1] || n->pad[3] >= x->dim[x->rank - 1]))) NO("a border of another size"); break;
    case LBNN_MEAN: case LBNN_NORM: { if (n->axis < 1 || n->axis > x->rank) NO("a mean of %d dimensions", n->axis); size_t rest = 1; for (int i = 0; i < x->rank - n->axis; i++) rest *= (size_t) x->dim[i]; if (rest != y->count) NO("a mean of another size"); break; }
    default: NO("the operation %d", n->op);
    }
    (void) want; y->source = SOURCE_NODE; y->which = g->nnodes; y->first = y->last = g->nnodes; n->out = out;
    if (n->op == LBNN_SLICE) { // a part that lies in one piece is a view as well
        size_t e = 1, start = 0; int whole = 1; for (int i = x->rank - 1; i >= 0; i--) { start += (size_t) n->begin[i] * e; e *= (size_t) x->dim[i]; } for (int i = 0, cut = 0; i < x->rank; i++) { if (cut && x->dim[i] != y->dim[i]) whole = 0; if (y->dim[i] != 1) cut = 1; }
        if (whole) { n->op = LBNN_VIEW; y->shift = start; }
    }
    if (n->op == LBNN_VIEW) { y->root = x->root; y->shift += x->shift; }
    g->nodes[g->nnodes++] = *n; return out;
#undef NO
}

// A linear layer's weights turned into strips of 16 results; the weights as they came go when nobody else reads them.
static int strips(lbnn_graph *g, const lbnn_node *n, plan *p) {
    value *w = &g->values[n->in[1]]; const size_t out = (size_t) w->dim[0], in = (size_t) w->dim[1], wide = (out + 15) / 16; if (w->numbers == NULL) { lbnn_fail(g, "weights that are gone"); return -1; }
    p->strips = calloc(wide * 16 * in + 16 * wide + PAD, 4); if (p->strips == NULL) { lbnn_fail(g, "no memory"); return -1; } p->terms = (long) in;
    for (size_t o = 0; o < out; o++) { float *to = p->strips + o / 16 * 16 * in + o % 16; const float *from = w->numbers + o * in; for (size_t t = 0; t < in; t++) to[t * 16] = from[t]; }
    if (n->ins > 2) memcpy(p->strips + wide * 16 * in, g->values[n->in[2]].numbers, out * 4);
    int readers = 0; for (int i = 0; i < g->nnodes; i++) for (int k = 0; k < g->nodes[i].ins; k++) readers += g->nodes[i].op != LBNN_NOTHING && g->values[g->nodes[i].in[k]].root == n->in[1]; for (int i = 0; i < g->nout; i++) readers += g->values[g->out_value[i]].root == n->in[1];
    if (readers == 1) { free(w->numbers); w->numbers = NULL; } return 0;
}
// matmul(softmax(alpha * matmul(q, k turned)), v), whose middle would take rows times rows numbers for each head: one operation that keeps six rows of it.
static int fuse(lbnn_graph *g) {
    int *uses = calloc((size_t) g->nvalues + 1, sizeof *uses); if (uses == NULL) { lbnn_fail(g, "no memory"); return -1; }
    for (int i = 0; i < g->nnodes; i++) if (g->nodes[i].op != LBNN_VIEW) for (int k = 0; k < g->nodes[i].ins; k++) uses[g->values[g->nodes[i].in[k]].root]++;
    for (int i = 0; i < g->nout; i++) uses[g->values[g->out_value[i]].root] += 2;
#define MAKER(v) (g->values[g->values[v].root].source == SOURCE_NODE && g->values[v].count == g->values[g->values[v].root].count && uses[g->values[v].root] == 1 ? &g->nodes[g->values[g->values[v].root].which] : NULL)
    for (int i = 0; i < g->nnodes; i++) {
        lbnn_node *n = &g->nodes[i]; if (n->op != LBNN_MATMUL || n->transpose_x || n->transpose_y) continue;
        lbnn_node *s = MAKER(n->in[0]), *m = NULL, *q = NULL; if (s == NULL || s->op != LBNN_SOFTMAX || s->axis != g->values[s->in[0]].rank - 1) continue; float alpha = 1;
        q = MAKER(s->in[0]); if (q && q->op == LBNN_MUL) { const int one = g->values[q->in[0]].count == 1 ? 0 : 1; const value *c = &g->values[q->in[one]]; if (c->count != 1 || c->source != SOURCE_CONST) continue; m = q; alpha = c->numbers[0]; q = MAKER(m->in[!one]); }
        if (q == NULL || q->op != LBNN_MATMUL || q->transpose_x || !q->transpose_y || !(alpha == alpha)) continue;
        int qin = q->in[0]; lbnn_node *before = MAKER(qin); // (the factor may stand in front of the product as well)
        if (before && before->op == LBNN_MUL && g->values[before->in[1]].count == 1 && g->values[before->in[1]].source == SOURCE_CONST && g->values[before->in[0]].rank == g->values[qin].rank && g->values[before->in[0]].count == g->values[qin].count) { alpha *= g->values[before->in[1]].numbers[0]; qin = before->in[0]; } else before = NULL;
        const value *a = &g->values[qin], *b = &g->values[q->in[1]], *v = &g->values[n->in[1]], *y = &g->values[n->out], *x = &g->values[n->in[0]], *w = &g->values[q->out];
        const int64_t rows = a->dim[a->rank - 2], d = a->dim[a->rank - 1], from = b->dim[b->rank - 2], wide = v->dim[v->rank - 1]; const size_t stacks = y->count / (size_t) (rows * wide);
        if (x->dim[x->rank - 2] != rows || x->dim[x->rank - 1] != from || g->values[s->out].dim[g->values[s->out].rank - 1] != from || g->values[s->in[0]].dim[g->values[s->in[0]].rank - 1] != from || w->count != x->count || a->count != stacks * (size_t) (rows * d) || b->count != stacks * (size_t) (from * d) || v->count != stacks * (size_t) (from * wide) || y->dim[y->rank - 2] != rows || from > (1 << 24)) continue;
        n->op = LBNN_ATTENTION; n->in[2] = n->in[1]; n->in[0] = qin; n->in[1] = q->in[1]; n->ins = 3; n->alpha = alpha; s->op = q->op = LBNN_NOTHING; if (m) m->op = LBNN_NOTHING; if (before) before->op = LBNN_NOTHING;
    }
    // x * c + (x's pairs, exchanged and one negated) * s, the turning of places in such a network: seven passes over the numbers made one.
    for (int i = 0; i < g->nnodes; i++) {
        lbnn_node *n = &g->nodes[i]; if (n->op != LBNN_ADD) continue; lbnn_node *a = MAKER(n->in[0]), *b = MAKER(n->in[1]), *j, *neg, *one, *two_; if (!a || !b || a->op != LBNN_MUL || b->op != LBNN_MUL) continue;
        if ((j = MAKER(b->in[0])) == NULL || j->op != LBNN_CONCAT || j->ins != 2) continue; const value *J = &g->values[j->out]; if (J->dim[J->rank - 1] != 2 || j->axis != J->rank - 1) continue;
        if ((neg = MAKER(j->in[0])) == NULL || neg->op != LBNN_MUL || g->values[neg->in[1]].count != 1 || g->values[neg->in[1]].source != SOURCE_CONST || g->values[neg->in[1]].numbers[0] != -1) continue;
        if ((one = MAKER(neg->in[0])) == NULL || (two_ = MAKER(j->in[1])) == NULL || one->op != LBNN_SLICE || two_->op != LBNN_SLICE) continue; const value *P = &g->values[one->in[0]], *Q = &g->values[two_->in[0]], *x = &g->values[a->in[0]], *y = &g->values[n->out], *c = &g->values[a->in[1]], *s = &g->values[b->in[1]];
        int good = P->root == x->root && Q->root == x->root && P->shift == x->shift && Q->shift == x->shift && P->count == x->count && Q->count == x->count && x->count == y->count && P->dim[P->rank - 1] == 2 && Q->dim[Q->rank - 1] == 2 && x->rank >= 2 && x->dim[x->rank - 1] % 2 == 0 && g->values[one->out].count * 2 == x->count && g->values[two_->out].count * 2 == x->count && x->rank == y->rank && g->values[b->in[0]].rank == x->rank && g->values[b->out].count == x->count;
        for (int d = 0; d < P->rank; d++) good &= one->begin[d] == (d == P->rank - 1); for (int d = 0; d < Q->rank; d++) good &= two_->begin[d] == 0; if (!good) continue;
        for (int d = 1; d <= x->rank; d++) good &= x->dim[x->rank - d] == y->dim[y->rank - d] && g->values[b->in[0]].dim[x->rank - d] == x->dim[x->rank - d]; for (int t = 0; t < 2; t++) { const value *z = t ? s : c; good &= z->source == SOURCE_CONST && z->rank >= 2 && z->count == (size_t) (x->dim[x->rank - 1] * x->dim[x->rank - 2]) && z->dim[z->rank - 1] == x->dim[x->rank - 1] && z->dim[z->rank - 2] == x->dim[x->rank - 2]; } if (!good) continue;
        n->op = LBNN_ROTATE; n->ins = 3; n->in[0] = a->in[0]; n->in[1] = a->in[1]; n->in[2] = b->in[1]; a->op = b->op = j->op = neg->op = one->op = two_->op = LBNN_NOTHING;
    }
#undef MAKER
    free(uses); return 0;
}
double lbnn_work(const lbnn_graph *g) {
    double all = 0; for (int i = 0; i < g->nnodes; i++) { const lbnn_node *n = &g->nodes[i]; const value *x = &g->values[n->in[0]], *y = &g->values[n->out];
        all += n->op == LBNN_CONV || n->op == LBNN_MATMUL || n->op == LBNN_LINEAR ? (double) y->count * (double) (g->plans ? g->plans[i].terms : 1) : n->op == LBNN_ATTENTION ? (double) x->count * (double) g->values[n->in[1]].dim[g->values[n->in[1]].rank - 2] * 2 : n->op == LBNN_DECONV ? (double) x->count * (double) y->dim[1] * n->kernel[1] : n->op == LBNN_VIEW || n->op == LBNN_NOTHING ? 0 : (double) x->count; }
    return all;
}

int lbnn_finish(lbnn_graph *g) {
    if (g == NULL || g->reason[0]) return -1;
    if (g->nout < 1) { lbnn_fail(g, "nothing comes out"); return -1; }
    g->plans = calloc((size_t) g->nnodes + 1, sizeof *g->plans); if (g->plans == NULL) { lbnn_fail(g, "no memory"); return -1; }
#ifndef LB_NN_NOFUSE
    if (fuse(g) < 0) return -1;
#endif
    for (int i = 0; i < g->nnodes; i++) {
        lbnn_node *n = &g->nodes[i]; plan *p = &g->plans[i]; if (n->op == LBNN_NOTHING) continue;
        for (int k = 0; k < n->ins; k++) { value *r = &g->values[g->values[n->in[k]].root]; r->last = i; if (n->op == LBNN_CONV || n->op == LBNN_MATMUL) r->overread = 1; }
        const value *x = &g->values[n->in[0]]; four a, k;
        if (n->op == LBNN_LINEAR) { if (strips(g, n, p) < 0) return -1; }
        else if (n->op == LBNN_DECONV) p->own = (size_t) x->dim[2] + (size_t) n->kernel[1] * (size_t) n->dilation[1] + 2 * PAD;
        else if (n->op == LBNN_ATTENTION) { const value *z = &g->values[n->in[1]], *v = &g->values[n->in[2]]; const size_t from = (size_t) z->dim[z->rank - 2], d = (size_t) z->dim[z->rank - 1], w = (size_t) v->dim[v->rank - 1]; p->own = (from + 15) / 16 * 16 * d + (w + 15) / 16 * 16 * from + 6 * ((from + 15) / 16 * 16 + PAD) + 6 * 16; }
        if (p->own > g->own) g->own = p->own;
        if (n->op == LBNN_CONV) {
            as_four(x, &a); as_four(&g->values[n->in[1]], &k); p->padded = n->pad[0] || n->pad[1] || n->pad[2] || n->pad[3];
            const int64_t w = a.w + n->pad[2] + n->pad[3], h = a.h + n->pad[0] + n->pad[1]; int64_t all;
            if (__builtin_mul_overflow(a.c, h, &all) || __builtin_mul_overflow(all, w, &all) || all > INT32_MAX) { lbnn_fail(g, "a picture that large"); return -1; }
            if (p->padded) p->scratch = (size_t) all + PAD;
            p->terms = (long) (k.c * k.h * k.w); p->at = malloc((size_t) p->terms * 4 + 4); if (p->at == NULL) { lbnn_fail(g, "no memory"); return -1; }
            long t = 0; for (int64_t c = 0; c < k.c; c++) for (int64_t r = 0; r < k.h; r++) for (int64_t s = 0; s < k.w; s++) p->at[t++] = (int32_t) (c * h * w + r * n->dilation[0] * w + s * n->dilation[1]);
        } else if (n->op == LBNN_MATMUL) {
            const value *z = &g->values[n->in[1]]; const int64_t kk = x->dim[x->rank - (n->transpose_x ? 2 : 1)], c = z->dim[z->rank - (n->transpose_y ? 2 : 1)]; p->terms = (long) kk;
            if (kk * c > INT32_MAX) { lbnn_fail(g, "a matrix that large"); return -1; }
            p->at = malloc((size_t) kk * 4 + 4); if (p->at == NULL) { lbnn_fail(g, "no memory"); return -1; } for (int64_t t = 0; t < kk; t++) p->at[t] = (int32_t) (t * c);
            const int64_t m = x->dim[x->rank - (n->transpose_x ? 1 : 2)]; p->scratch = (n->transpose_x ? (size_t) (m * kk) + PAD : 0) + (n->transpose_y ? (size_t) (kk * c) + PAD : 0);
        }
    }
    for (int i = 0; i < g->nout; i++) g->values[g->values[g->out_value[i]].root].last = g->nnodes;
    // Memory: every value from where it is made to where it is last read; first fit.
    int *live = malloc((size_t) (g->nvalues + 1) * sizeof *live), nlive = 0; size_t scratch = 0; if (live == NULL) { lbnn_fail(g, "no memory"); return -1; }
    for (int i = 0; i < g->nnodes; i++) if (g->plans[i].scratch > scratch) scratch = g->plans[i].scratch;
    g->memory = (scratch + 15) & ~(size_t) 15;
    const size_t base = g->memory;
    for (int step = -1; step < g->nnodes; step++) {
        int keep = 0; for (int i = 0; i < nlive; i++) if (g->values[live[i]].last >= step) live[keep++] = live[i]; nlive = keep;
        for (int v = 0, one = step >= 0; v < (one ? 1 : g->nin); v++) {
            const int id = one ? g->nodes[step].out : g->in_value[v]; value *x = &g->values[id]; if (x->root != id || (one && g->nodes[step].op == LBNN_NOTHING)) continue;
            const size_t need = (x->count + PAD + 15) & ~(size_t) 15; size_t at = base; const lbnn_node *n = one ? &g->nodes[step] : NULL; int place = -1;
            if (n && ((n->op >= LBNN_ADD && n->op <= LBNN_SQRT) || n->op == LBNN_ROTATE)) for (int i = 0; i < (n->op == LBNN_ROTATE ? 1 : n->ins) && place < 0; i++) { const int r = g->values[n->in[i]].root; if (g->values[r].source == SOURCE_NODE && g->values[r].last == step && g->values[r].count == x->count && g->values[n->in[i]].count == x->count) place = r; } // (over an operand that nobody needs any more)
            if (place >= 0) { x->offset = g->values[place].offset; live[nlive++] = id; continue; }
            for (int again = 1; again;) { again = 0; for (int i = 0; i < nlive; i++) { const value *o = &g->values[live[i]]; const size_t size = (o->count + PAD + 15) & ~(size_t) 15; if (at < o->offset + size && o->offset < at + need) { at = o->offset + size; again = 1; } } }
            x->offset = at; if (at + need > g->memory) g->memory = at + need; live[nlive++] = id;
        }
    }
    free(live); g->memory += PAD; g->finished = 1; return 0;
}

static size_t own_size(const lbnn_graph *g) { return (g->own + 47) & ~(size_t) 15; }
lbnn_context *lbnn_context_new(const lbnn_graph *g) {
    if (g == NULL || !g->finished) return NULL;
    lbnn_context *c = calloc(1, sizeof *c); if (c == NULL) return NULL;
    c->g = g; c->own = calloc(1, own_size(g) * 4); c->k = best(); c->raw = calloc(1, g->memory * 4 + 64); c->at = calloc((size_t) g->nvalues, sizeof *c->at);
    if (c->raw == NULL || c->at == NULL || c->own == NULL) { lbnn_context_free(c); return NULL; }
    c->memory = (float *) (((uintptr_t) c->raw + 63) & ~(uintptr_t) 63);
    return c;
}
lbnn_context *lbnn_context_bare(const lbnn_graph *g) {
    if (g == NULL || !g->finished) return NULL;
    lbnn_context *c = calloc(1, sizeof *c); if (c == NULL) return NULL;
    c->g = g; c->k = best(); c->at = calloc((size_t) g->nvalues, sizeof *c->at); if (c->at == NULL) { free(c); return NULL; }
    return c;
}
size_t lbnn_workspace(const lbnn_graph *g) { return g && g->finished ? (g->memory + own_size(g)) * 4 + 128 : 0; } // (each of the two parts begins at a multiple of 64)
static float *even(void *p) { return (float *) (((uintptr_t) p + 63) & ~(uintptr_t) 63); }
int lbnn_run_in(lbnn_context *c, void *workspace, size_t size, const float *const *in, float *const *out) {
    if (workspace == NULL || size < lbnn_workspace(c->g)) {
        if (c->raw == NULL) { c->raw = calloc(1, lbnn_workspace(c->g)); if (c->raw == NULL) return -1; }
        workspace = c->raw;
    }
    c->memory = even(workspace); c->own = even(c->memory + c->g->memory); lbnn_run(c, in, out); c->memory = c->own = NULL; return 0;
}
static void quit(pool *p) {
    if (p == NULL) return; pthread_mutex_lock(&p->lock); p->stop = 1; pthread_cond_broadcast(&p->go); pthread_mutex_unlock(&p->lock); for (int i = 1; i < p->n; i++) pthread_join(p->threads[i], NULL);
    pthread_cond_destroy(&p->go); pthread_cond_destroy(&p->ready); pthread_mutex_destroy(&p->lock); free(p->threads); free(p);
}
void lbnn_context_free(lbnn_context *c) { if (c) { quit(c->pool); free(c->own); free(c->raw); free(c->at); free(c); } }

// ---- threads: whoever is free takes the next piece
static void pieces(pool *p, int number) { float *own = p->c->own + (size_t) number * own_size(p->c->g); for (;;) { const long from = __atomic_fetch_add(&p->next, p->grain, __ATOMIC_ACQ_REL); if (from >= p->size) return; p->f(p->arg, from, from + p->grain < p->size ? from + p->grain : p->size, own); } }
typedef struct { pool *p; int number; } start;
static void *helper(void *x) {
    start s = *(start *) x; pool *p = s.p; free(x); unsigned seen = 0;
    for (;;) {
        for (int i = 0; i < 4000 && __atomic_load_n(&p->turn, __ATOMIC_ACQUIRE) == seen; i++) __builtin_ia32_pause();
        pthread_mutex_lock(&p->lock); while (p->turn == seen && !p->stop) pthread_cond_wait(&p->go, &p->lock); const int stop = p->stop; seen = p->turn; pthread_mutex_unlock(&p->lock); if (stop) return NULL;
        pieces(p, s.number); if (__atomic_sub_fetch(&p->busy, 1, __ATOMIC_ACQ_REL) == 0) { pthread_mutex_lock(&p->lock); pthread_cond_signal(&p->ready); pthread_mutex_unlock(&p->lock); }
    }
}
void lbnn_threads(lbnn_context *c, int n) {
    if (c == NULL || c->pool || n < 2) return; if (n > 64) n = 64; float *own = calloc((size_t) n * own_size(c->g), 4); pool *p = calloc(1, sizeof *p); if (p) p->threads = calloc((size_t) n, sizeof *p->threads); if (own == NULL || p == NULL || p->threads == NULL) { free(own); if (p) free(p->threads); free(p); return; }
    free(c->own); c->own = own; pthread_mutex_init(&p->lock, NULL); pthread_cond_init(&p->go, NULL); pthread_cond_init(&p->ready, NULL); p->c = c; p->n = 1; c->pool = p;
    for (int i = 1; i < n; i++) { start *s = malloc(sizeof *s); if (s == NULL) break; s->p = p; s->number = i; if (pthread_create(&p->threads[i], NULL, helper, s)) { free(s); break; } p->n = i + 1; }
}
static void share(lbnn_context *c, long size, long grain, work *f, void *arg) { // f over 0 .. size - 1, in pieces of at least `grain`
    pool *p = c->pool; if (p == NULL || p->n < 2 || size <= grain) { if (size > 0) f(arg, 0, size, c->own); return; }
    const long even = size / (4L * p->n) + 1; p->f = f; p->arg = arg; p->size = size; p->grain = even > grain ? even : grain; __atomic_store_n(&p->next, 0, __ATOMIC_RELEASE); __atomic_store_n(&p->busy, p->n - 1, __ATOMIC_RELEASE);
    pthread_mutex_lock(&p->lock); __atomic_add_fetch(&p->turn, 1, __ATOMIC_ACQ_REL); pthread_cond_broadcast(&p->go); pthread_mutex_unlock(&p->lock); pieces(p, 0);
    for (int i = 0; i < 4000 && __atomic_load_n(&p->busy, __ATOMIC_ACQUIRE); i++) __builtin_ia32_pause();
    pthread_mutex_lock(&p->lock); while (__atomic_load_n(&p->busy, __ATOMIC_ACQUIRE)) pthread_cond_wait(&p->ready, &p->lock); pthread_mutex_unlock(&p->lock);
}
#define SMALL 16384 // numbers a piece has at least

// ---- numbers from one place to another, both with steps of their own in every dimension
typedef struct { float *to; const float *from; int r; int64_t dim[LBNN_RANK], out[LBNN_RANK], in[LBNN_RANK]; } move;
static void moved(void *x, long lo, long hi, float *own) {
    const move *m = x; const int last = m->r - 1; const int64_t n = m->dim[last], a = m->out[last], b = m->in[last]; int64_t at[LBNN_RANK]; float *to = m->to; const float *from = m->from; (void) own;
    long rest = lo; for (int i = last - 1; i >= 0; i--) { at[i] = rest % m->dim[i]; rest /= m->dim[i]; to += at[i] * m->out[i]; from += at[i] * m->in[i]; }
    for (long k = lo; k < hi; k++) {
        if (a == 1 && b == 1) { if (n < 16) for (int64_t i = 0; i < n; i++) to[i] = from[i]; else memcpy(to, from, (size_t) n * 4); }
        else if (a == 1 && b == 0) { const float v = *from; for (int64_t i = 0; i < n; i++) to[i] = v; } else if (a == 1 && b == 2) for (int64_t i = 0; i < n; i++) to[i] = from[2 * i]; else for (int64_t i = 0; i < n; i++) to[i * a] = from[i * b];
        for (int i = last - 1; i >= 0; i--) { to += m->out[i]; from += m->in[i]; if (++at[i] < m->dim[i]) break; to -= m->out[i] * m->dim[i]; from -= m->in[i] * m->dim[i]; at[i] = 0; }
    }
}
static void put(lbnn_context *c, float *to, const float *from, int rank, const int64_t *dim, const int64_t *out, const int64_t *in) {
    move m = {to, from, 0, {0}, {0}, {0}}; long rows = 1;
    for (int i = 0; i < rank; i++) { if (dim[i] < 1) return; if (dim[i] == 1) continue; if (m.r && m.out[m.r - 1] == out[i] * dim[i] && m.in[m.r - 1] == in[i] * dim[i]) { m.dim[m.r - 1] *= dim[i]; m.out[m.r - 1] = out[i]; m.in[m.r - 1] = in[i]; } else { m.dim[m.r] = dim[i]; m.out[m.r] = out[i]; m.in[m.r++] = in[i]; } }
    if (m.r == 0) { *to = *from; return; }
    if (c->pool && m.r < LBNN_RANK && m.dim[0] > 4 * SMALL && (m.r == 1 || m.dim[1] < 64)) { const int64_t part = SMALL, whole = m.dim[0] / part * part; // (a long first dimension: in two)
        move t = m; for (int i = m.r; i > 0; i--) { t.dim[i] = m.dim[i - 1]; t.out[i] = m.out[i - 1]; t.in[i] = m.in[i - 1]; } t.r = m.r + 1; t.dim[0] = whole / part; t.dim[1] = part; t.out[0] = part * m.out[0]; t.in[0] = part * m.in[0];
        for (int i = 0; i < t.r - 1; i++) rows *= t.dim[i]; share(c, rows, SMALL / t.dim[t.r - 1] + 1, moved, &t); m.to += whole * m.out[0]; m.from += whole * m.in[0]; if ((m.dim[0] -= whole) == 0) return; rows = 1; }
    for (int i = 0; i < m.r - 1; i++) rows *= m.dim[i]; share(c, rows, SMALL / m.dim[m.r - 1] + 1, moved, &m);
}
static void steps(const value *v, int64_t *s) { int64_t e = 1; for (int i = v->rank - 1; i >= 0; i--) { s[i] = e; e *= v->dim[i]; } }

typedef struct { const kernels *k; const lbnn_node *n; const plan *p; const value *X, *Z, *Y; const float *x, *z, *v, *bias; float *y; void (*one)(const float *, float *, long); int64_t h, wide; } job;
static void ones(void *a, long lo, long hi, float *own) { const job *j = a; (void) own; j->one(j->x + lo, j->y + lo, hi - lo); }
static void linear(void *a, long lo, long hi, float *own) {
    const job *j = a; const long in = j->p->terms, out = (long) j->Y->dim[j->Y->rank - 1]; const float *bias = j->n->ins > 2 ? j->p->strips + (out + 15) / 16 * 16 * in : NULL; (void) own;
    for (; lo < hi; lo += 48) { const long rows = hi - lo < 48 ? hi - lo : 48; for (long o = 0; o < out; o += 16) { float *y = j->y + lo * out + o; const float *w = j->p->strips + o * in; if (o + 16 <= out) j->k->strip(j->x + lo * in, in, w, in, bias ? bias + o : NULL, y, out, rows);
        else { float t[48 * 16]; j->k->strip(j->x + lo * in, in, w, in, bias ? bias + o : NULL, t, 16, rows); for (long r = 0; r < rows; r++) memcpy(y + r * out, t + 16 * r, (size_t) (out - o) * 4); } } }
}
static void attention(void *a, long lo, long hi, float *own) {
    const job *j = a; const long rows = (long) j->X->dim[j->X->rank - 2], d = (long) j->X->dim[j->X->rank - 1], from = (long) j->Z->dim[j->Z->rank - 2], w = (long) j->Y->dim[j->Y->rank - 1], F = (from + 15) / 16 * 16, w16 = (w + 15) / 16 * 16; float *ks = own, *vs = ks + F * d, *s = vs + w16 * from, *t = s + 6 * (F + PAD);
    for (; lo < hi; lo++) {
        const float *q = j->x + lo * rows * d, *k = j->z + lo * from * d, *v = j->v + lo * from * w; float *y = j->y + lo * rows * w;
        for (long f = 0; f < F; f += 16) for (long i = 0; i < 16; i++) { float *to = ks + f * d + i; if (f + i < from) for (long e = 0; e < d; e++) to[16 * e] = k[(f + i) * d + e]; else for (long e = 0; e < d; e++) to[16 * e] = 0; }
        for (long o = 0; o < w; o += 16) { const long n = w - o < 16 ? w - o : 16; for (long f = 0; f < from; f++) { float *to = vs + o * from + 16 * f; memcpy(to, v + f * w + o, (size_t) n * 4); for (long i = n; i < 16; i++) to[i] = 0; } }
        for (long r = 0; r < rows; r += 6) { const long n = rows - r < 6 ? rows - r : 6;
            for (long f = 0; f < F; f += 16) j->k->strip(q + r * d, d, ks + f * d, d, NULL, s + f, F + PAD, n); for (long i = 0; i < n; i++) j->k->soft(s + i * (F + PAD), j->n->alpha, from);
            for (long o = 0; o < w; o += 16) if (o + 16 <= w) j->k->strip(s, F + PAD, vs + o * from, from, NULL, y + r * w + o, w, n); else { j->k->strip(s, F + PAD, vs + o * from, from, NULL, t, 16, n); for (long i = 0; i < n; i++) memcpy(y + (r + i) * w + o, t + 16 * i, (size_t) (w - o) * 4); } }
    }
}
static void deconv(void *a, long lo, long hi, float *own) { // one channel of the result after the other: for each step within the stride the inputs shifted and summed, then set beside each other
    const job *j = a; const lbnn_node *n = j->n; const int64_t in = j->X->dim[1], T = j->X->dim[2], out = j->Y->dim[1], L = j->Y->dim[2], K_ = n->kernel[1], S = n->stride[1];
    for (; lo < hi; lo++) { const int64_t q = lo / out, o = lo % out; float *y = j->y + lo * L; const float add = j->bias ? j->bias[o] : 0; for (int64_t t = 0; t < L; t++) y[t] = add;
        for (int64_t p = 0; p < S; p++) { float *sum = own; int64_t most = 0;
            for (int64_t u = 0; u < K_; u++) { const int64_t at = u * n->dilation[1]; if (at % S != p) continue; const int64_t shift = at / S; while (most < shift + T) sum[most++] = 0; for (int64_t c = 0; c < in; c++) j->k->more(j->x + (q * in + c) * T, j->z[(c * out + o) * K_ + u], sum + shift, (long) T); }
            for (int64_t t = 0; t < most; t++) { const int64_t to = t * S + p - n->pad[2]; if (to >= 0 && to < L) y[to] += sum[t]; } } }
}
static void border(void *a, long lo, long hi, float *own) {
    const job *j = a; const lbnn_node *n = j->n; const int64_t w = j->X->dim[j->X->rank - 1], l = n->pad[2], r = n->pad[3], W = w + l + r; (void) own;
    for (; lo < hi; lo++) { const float *x = j->x + lo * w; float *y = j->y + lo * W; for (int64_t i = 0; i < l; i++) y[i] = n->axis ? x[l - i] : n->alpha; memcpy(y + l, x, (size_t) w * 4); for (int64_t i = 0; i < r; i++) y[l + w + i] = n->axis ? x[w - 2 - i] : n->alpha; }
}
static void reduce(void *a, long lo, long hi, float *own) { const job *j = a; const size_t run = j->X->count / j->Y->count; (void) own; for (; lo < hi; lo++) { const float *x = j->x + (size_t) lo * run; j->y[lo] = j->n->op == LBNN_MEAN ? (float) (j->k->sum(x, (long) run) / (double) run) : sqrtf(j->k->dot(x, x, (long) run)); } }

static void flipped(const float *x, int64_t rows, int64_t columns, float *y) { for (int64_t r = 0; r < rows; r++) for (int64_t c = 0; c < columns; c++) y[c * rows + r] = x[r * columns + c]; }
static void arithmetic_(const kernels *k, const lbnn_node *n, const value *a, const float *pa, const value *b, const float *pb, const value *y, float *py) {
    two *const f = k->two[n->op - LBNN_ADD];
    if (a->count == y->count && b->count == y->count) { f(pa, 1, pb, 1, py, (long) y->count); return; }
    if ((a->count == 1 && b->count == y->count) || (b->count == 1 && a->count == y->count)) { f(pa, a->count != 1, pb, b->count != 1, py, (long) y->count); return; }
    // The last dimensions that both have (or both lack) go in one run.
    int64_t sa[LBNN_RANK], sb[LBNN_RANK], ea = 1, eb = 1; const int r = y->rank;
    for (int i = r - 1; i >= 0; i--) { const int ia = i - (r - a->rank), ib = i - (r - b->rank); const int64_t da = ia < 0 ? 1 : a->dim[ia], db = ib < 0 ? 1 : b->dim[ib]; sa[i] = da == 1 ? 0 : ea; sb[i] = db == 1 ? 0 : eb; ea *= da; eb *= db; }
    int split = r; int64_t run = 1; int one = -1, two_ = -1; // whether a, b step within the run
    while (split > 0) { const int i = split - 1; if (y->dim[i] != 1) { const int p = sa[i] != 0, q = sb[i] != 0; if (one >= 0 && (p != one || q != two_)) break; one = p; two_ = q; } run *= y->dim[i]; split--; }
    int64_t at[LBNN_RANK] = {0}; int64_t oa = 0, ob = 0;
    for (float *out = py, *end = py + y->count; out < end; out += run) {
        f(pa + oa, one > 0, pb + ob, two_ > 0, out, (long) run);
        for (int i = split - 1; i >= 0; i--) { oa += sa[i]; ob += sb[i]; if (++at[i] < y->dim[i]) break; oa -= sa[i] * y->dim[i]; ob -= sb[i] * y->dim[i]; at[i] = 0; }
    }
}
typedef struct { const kernels *k; const lbnn_node *n; value a, b, y; const float *pa, *pb; float *py; int d; int64_t sa, sb, sy; } two_job;
static void both(void *x, long lo, long hi, float *own) { two_job j = *(two_job *) x; (void) own; j.y.count = j.y.count / (size_t) j.y.dim[j.d] * (size_t) (hi - lo); j.y.dim[j.d] = hi - lo; const int ia = j.d - (j.y.rank - j.a.rank), ib = j.d - (j.y.rank - j.b.rank);
    if (j.sa) { j.a.count = j.a.count / (size_t) j.a.dim[ia] * (size_t) (hi - lo); j.a.dim[ia] = hi - lo; } if (j.sb) { j.b.count = j.b.count / (size_t) j.b.dim[ib] * (size_t) (hi - lo); j.b.dim[ib] = hi - lo; } arithmetic_(j.k, j.n, &j.a, j.pa + lo * j.sa, &j.b, j.pb + lo * j.sb, &j.y, j.py + lo * j.sy); }
static void arithmetic(lbnn_context *c, const lbnn_node *n, const value *a, const float *pa, const value *b, const float *pb, const value *y, float *py) {
    int d = 0; while (d < y->rank && y->dim[d] == 1) d++; if (c->pool == NULL || y->count < 2 * SMALL || d == y->rank) { arithmetic_(c->k, n, a, pa, b, pb, y, py); return; }
    two_job j = {c->k, n, *a, *b, *y, pa, pb, py, d, 0, 0, 0}; const int ia = d - (y->rank - a->rank), ib = d - (y->rank - b->rank); int64_t s = 1; for (int i = y->rank - 1; i > d; i--) s *= y->dim[i]; j.sy = s;
    if (ia >= 0 && a->dim[ia] > 1) j.sa = (int64_t) (a->count / (size_t) a->dim[ia]); if (ib >= 0 && b->dim[ib] > 1) j.sb = (int64_t) (b->count / (size_t) b->dim[ib]); share(c, (long) y->dim[d], (long) (SMALL / s + 1), both, &j);
}

static void rotate(void *a, long lo, long hi, float *own) { const job *j = a; const long d = (long) j->X->dim[j->X->rank - 1], T = (long) j->X->dim[j->X->rank - 2]; (void) own; for (; lo < hi; lo++) j->k->turn(j->x + lo * d, j->z + lo % T * d, j->v + lo % T * d, j->y + lo * d, d); }
typedef struct { const kernels *k; const lbnn_node *n; const plan *p; const float *w, *bias, *from; float *to; int64_t ci, co, h, wide; four b; } conv_job;
static void channels(void *a, long lo, long hi, float *own) {
    const conv_job *j = a; const lbnn_node *n = j->n; const plan *p = j->p; const four b = j->b; (void) own;
    for (long e = lo; e < hi; e++) {
        const float *weights = j->w + e * p->terms, *source = j->from + e / j->co * j->ci * j->h * j->wide; const float add = j->bias ? j->bias[e] : 0;
        for (int64_t r = 0; r < b.h; r++) {
            const float *row = source + r * n->stride[0] * j->wide; float *o = j->to + (e * b.h + r) * b.w;
            if (n->stride[1] == 1) j->k->sums(row, p->at, weights, p->terms, add, o, (long) b.w);
            else for (int64_t t = 0; t < b.w; t++) {
                float sum = add; const float *z = row + t * n->stride[1];
                if (n->dilation[1] == 1) for (long u = 0; u < p->terms; u += n->kernel[1]) sum += j->k->dot(z + p->at[u], weights + u, n->kernel[1]); else for (long u = 0; u < p->terms; u++) sum += z[p->at[u]] * weights[u];
                o[t] = sum;
            }
        }
    }
}

void lbnn_run(lbnn_context *c, const float *const *in, float *const *out) {
    const lbnn_graph *g = c->g; const kernels *k = c->k; const float **at = c->at;
    for (int i = 0; i < g->nvalues; i++) { const value *v = &g->values[i]; if (v->source == SOURCE_CONST) at[i] = v->numbers; else if (v->source == SOURCE_NODE) at[i] = c->memory + g->values[v->root].offset; }
    for (int i = 0; i < g->nin; i++) { const int v = g->in_value[i]; if (g->values[v].overread) { float *m = c->memory + g->values[v].offset; memcpy(m, in[i], g->values[v].count * 4); at[v] = m; } else at[v] = in[i]; }
    // A result that nothing reads beyond its end is made where it is wanted, unless that place is an input's as well.
    for (int i = 0; i < g->nout; i++) {
        const int v = g->out_value[i]; const value *x = &g->values[v]; if (out[i] == NULL || x->source != SOURCE_NODE || x->root != v || x->overread) continue;
        int free_ = 1; for (int j = 0; j < g->nin && free_; j++) { const float *p = in[j]; if (p < out[i] + x->count && out[i] < p + g->values[g->in_value[j]].count) free_ = 0; } for (int j = 0; j < i && free_; j++) if (g->out_value[j] == v) free_ = 0;
        if (free_) at[v] = out[i];
    }
    for (int i = 0; i < g->nvalues; i++) { const value *v = &g->values[i]; if (v->root != i) at[i] = at[v->root] + v->shift; }
    #define ALL(f) share(c, (long) Y->count, SMALL, ones, &(job) {.one = f, .x = x, .y = y})
#ifdef LB_NN_PROFILE
#include <time.h>
    static const char *const what[] = {"conv", "matmul", "add", "sub", "mul", "div", "max", "min", "relu", "leaky", "sigmoid", "tanh", "gelu", "abs", "exp", "sqrt", "norm", "maxpool", "avgpool", "concat", "slice", "transpose", "view", "softmax", "linear", "deconv", "tile", "pad", "mean", "l2", "attention", "rotate", "-"}; double spent[32] = {0}, was = 0; int kind = -1;
#define TICK { struct timespec z; clock_gettime(CLOCK_MONOTONIC, &z); const double t_ = (double) z.tv_sec + (double) z.tv_nsec / 1e9; if (kind >= 0) spent[kind] += t_ - was; was = t_; }
#else
#define TICK
#endif
    for (int s = 0; s < g->nnodes; s++) {
        TICK
#ifdef LB_NN_PROFILE
        kind = g->nodes[s].op;
#endif
        const lbnn_node *n = &g->nodes[s]; const plan *p = &g->plans[s]; const value *X = &g->values[n->in[0]], *Y = &g->values[n->out]; const float *x = at[n->in[0]]; float *y = (float *) at[n->out]; four a, b;
        switch (n->op) {
        case LBNN_CONV: {
            as_four(X, &a); as_four(Y, &b); const float *w = at[n->in[1]], *bias = n->ins > 2 ? at[n->in[2]] : NULL; int64_t h = a.h, wide = a.w; const int g1 = n->groups; const int64_t ci = a.c / g1, co = b.c / g1;
            for (int64_t q = 0; q < a.n; q++) {
                const float *from = x + q * a.c * a.h * a.w; float *to = y + q * b.c * b.h * b.w;
                if (p->padded) { h = a.h + n->pad[0] + n->pad[1]; wide = a.w + n->pad[2] + n->pad[3]; float *m = c->memory; memset(m, 0, (size_t) (a.c * h * wide) * 4); for (int64_t e = 0; e < a.c; e++) for (int64_t r = 0; r < a.h; r++) memcpy(m + (e * h + r + n->pad[0]) * wide + n->pad[2], from + (e * a.h + r) * a.w, (size_t) a.w * 4); from = m; }
                share(c, (long) b.c, 1 + (long) (SMALL * 16 / (p->terms * b.h * b.w + 1)), channels, &(conv_job) {k, n, p, w, bias, from, to, ci, co, h, wide, b});
            } break; }
        case LBNN_MATMUL: {
            const value *Z = &g->values[n->in[1]]; const float *z = at[n->in[1]]; const int64_t m = Y->dim[Y->rank - 2], t = p->terms, w = Y->dim[Y->rank - 1]; const size_t stacks = m * w ? Y->count / (size_t) (m * w) : 0; float *spare = c->memory;
            for (size_t q = 0; q < stacks; q++) {
                const float *l = x + (X->count == (size_t) (m * t) ? 0 : q * (size_t) (m * t)), *r = z + (Z->count == (size_t) (t * w) ? 0 : q * (size_t) (t * w)); float *room = spare;
                if (n->transpose_x) { flipped(l, t, m, room); l = room; room += m * t + PAD; } if (n->transpose_y) { flipped(r, w, t, room); r = room; }
                for (int64_t e = 0; e < m; e++) k->sums(r, p->at, l + e * t, (long) t, 0, y + q * (size_t) (m * w) + e * w, (long) w);
            } break; }
        case LBNN_ADD: case LBNN_SUB: case LBNN_MUL: case LBNN_DIV: case LBNN_MAX: case LBNN_MIN: arithmetic(c, n, X, x, &g->values[n->in[1]], at[n->in[1]], Y, y); break;
        case LBNN_RELU: k->relu(x, 0, y, (long) Y->count); break;
        case LBNN_LEAKY: k->relu(x, n->alpha, y, (long) Y->count); break;
        case LBNN_SIGMOID: ALL(k->sigmoid); break;
        case LBNN_TANH: ALL(k->tanh); break;
        case LBNN_EXP: ALL(k->expo); break;
        case LBNN_ABS: ALL(k->abs); break;
        case LBNN_SQRT: ALL(k->root); break;
        case LBNN_GELU: if (n->alpha != 0) for (size_t i = 0; i < Y->count; i++) y[i] = 0.5f * x[i] * (1 + tanhf(0.7978845608f * (x[i] + 0.044715f * x[i] * x[i] * x[i]))); else ALL(k->gelu); break;
        case LBNN_LINEAR: share(c, (long) (Y->count / (size_t) Y->dim[Y->rank - 1]), 6 * (1 + 4000 / p->terms), linear, &(job) {.k = k, .n = n, .p = p, .X = X, .Y = Y, .x = x, .y = y}); break;
        case LBNN_ATTENTION: share(c, (long) (Y->count / (size_t) (Y->dim[Y->rank - 1] * Y->dim[Y->rank - 2])), 1, attention, &(job) {.k = k, .n = n, .p = p, .X = X, .Z = &g->values[n->in[1]], .Y = Y, .x = x, .z = at[n->in[1]], .v = at[n->in[2]], .y = y}); break;
        case LBNN_ROTATE: share(c, (long) (Y->count / (size_t) Y->dim[Y->rank - 1]), (long) (SMALL / Y->dim[Y->rank - 1] + 1), rotate, &(job) {.k = k, .X = X, .x = x, .z = at[n->in[1]], .v = at[n->in[2]], .y = y}); break;
        case LBNN_DECONV: share(c, (long) (Y->dim[0] * Y->dim[1]), 1, deconv, &(job) {.k = k, .n = n, .p = p, .X = X, .Y = Y, .x = x, .z = at[n->in[1]], .bias = n->ins > 2 ? at[n->in[2]] : NULL, .y = y}); break;
        case LBNN_PAD: share(c, (long) (Y->count / (size_t) Y->dim[Y->rank - 1]), (long) (SMALL / Y->dim[Y->rank - 1] + 1), border, &(job) {.k = k, .n = n, .X = X, .Y = Y, .x = x, .y = y}); break;
        case LBNN_MEAN: case LBNN_NORM: share(c, (long) Y->count, (long) (SMALL / (X->count / Y->count) + 1), reduce, &(job) {.k = k, .n = n, .X = X, .Y = Y, .x = x, .y = y}); break;
        case LBNN_TILE: { int64_t to[LBNN_RANK], from[LBNN_RANK]; steps(Y, to); steps(X, from); for (int i = 0; i < X->rank; i++) if (X->dim[i] == 1) from[i] = 0; put(c, y, x, Y->rank, Y->dim, to, from); break; }
        case LBNN_SOFTMAX: { int64_t inner = 1, outer = 1; const int64_t d = X->dim[n->axis]; for (int i = 0; i < n->axis; i++) outer *= X->dim[i]; for (int i = n->axis + 1; i < X->rank; i++) inner *= X->dim[i];
            for (int64_t o = 0; o < outer; o++) for (int64_t i = 0; i < inner; i++) { const float *z = x + o * d * inner + i; float *r = y + o * d * inner + i, top = -INFINITY, sum = 0; for (int64_t j = 0; j < d; j++) if (z[j * inner] > top) top = z[j * inner]; for (int64_t j = 0; j < d; j++) sum += r[j * inner] = expf(z[j * inner] - top); for (int64_t j = 0; j < d; j++) r[j * inner] /= sum; } break; }
        case LBNN_BATCHNORM: { const float *f = at[n->in[1]], *o = at[n->in[2]]; const int64_t ch = X->dim[1], batches = X->dim[0]; const size_t run = ch * batches ? X->count / (size_t) (ch * batches) : 0; for (int64_t q = 0; q < batches * ch; q++) k->line(x + (size_t) q * run, f[q % ch], o[q % ch], y + (size_t) q * run, (long) run); break; }
        case LBNN_MAXPOOL: case LBNN_AVGPOOL: {
            as_four(X, &a); as_four(Y, &b); const int most = n->op == LBNN_MAXPOOL;
            for (int64_t q = 0; q < a.n * a.c; q++) for (int64_t r = 0; r < b.h; r++) for (int64_t t = 0; t < b.w; t++) {
                float v = most ? -INFINITY : 0; int count = 0; const float *plane = x + q * a.h * a.w;
                for (int e = 0; e < n->kernel[0]; e++) { const int64_t yy = r * n->stride[0] - n->pad[0] + e; if (yy < 0 || yy >= a.h) continue; for (int f = 0; f < n->kernel[1]; f++) { const int64_t xx = t * n->stride[1] - n->pad[2] + f; if (xx < 0 || xx >= a.w) continue; const float z = plane[yy * a.w + xx]; ++count; if (most) { if (z > v) v = z; } else v += z; } }
                y[(q * b.h + r) * b.w + t] = most ? v : v / (float) (n->exclude_padding ? (count ? count : 1) : n->kernel[0] * n->kernel[1]);
            } break; }
        case LBNN_CONCAT: { int64_t to[LBNN_RANK], from[LBNN_RANK], shift = 0; steps(Y, to); for (int i = 0; i < n->ins; i++) { const value *z = &g->values[n->in[i]]; steps(z, from); put(c, y + shift * to[n->axis], at[n->in[i]], Y->rank, z->dim, to, from); shift += z->dim[n->axis]; } break; }
        case LBNN_SLICE: { int64_t to[LBNN_RANK], from[LBNN_RANK], start = 0; steps(Y, to); steps(X, from); for (int i = 0; i < X->rank; i++) start += n->begin[i] * from[i]; put(c, y, x + start, Y->rank, Y->dim, to, from); break; }
        case LBNN_TRANSPOSE: { int64_t to[LBNN_RANK], own[LBNN_RANK], from[LBNN_RANK]; steps(Y, to); steps(X, own); for (int i = 0; i < X->rank; i++) from[i] = own[n->perm[i]]; put(c, y, x, Y->rank, Y->dim, to, from); break; }
        default: break;
        }
    }
    TICK
#ifdef LB_NN_PROFILE
    for (int i = 0; i < 32; i++) if (spent[i] > 0.01) fprintf(stderr, "LB_NN %s %.2f s\n", what[i], spent[i]);
#endif
    for (int i = 0; i < g->nout; i++) { const int v = g->out_value[i]; if (out[i] != NULL && out[i] != at[v]) memcpy(out[i], at[v], g->values[v].count * 4); }
}

// ---- for the graphics processor (lb_nn_gpu.h): the finished graph as plain lists
#include "lb_nn_gpu.h"
void lbnn_undescribe(lbgpu_model *m) { if (m == NULL) return; for (int i = 0; m->value && i < m->values; i++) if (m->value[i].which == -2) free((void *) m->value[i].numbers); free((void *) m->value); free(m); }
lbgpu_model *lbnn_describe(const lbnn_graph *g) {
    lbgpu_model *m = g && g->finished ? calloc(1, sizeof *m) : NULL; lbgpu_value *v = m ? calloc((size_t) g->nvalues, sizeof *v) : NULL; if (v == NULL) { free(m); return NULL; }
    m->values = g->nvalues; m->nodes = g->nnodes; m->inputs = g->nin; m->outputs = g->nout; m->value = v; m->node = g->nodes; m->input = g->in_value; m->output = g->out_value;
    for (int i = 0; i < g->nvalues; i++) { const value *x = &g->values[i]; v[i] = (lbgpu_value) {.rank = x->rank, .source = x->source == SOURCE_CONST ? LBGPU_CONST : x->source == SOURCE_INPUT ? LBGPU_INPUT : LBGPU_NODE, .which = x->which, .root = x->root, .count = x->count, .shift = x->shift, .numbers = x->numbers}; memcpy(v[i].dim, x->dim, sizeof v[i].dim); }
    for (int i = 0; i < g->nnodes; i++) { // a linear layer's weights stand in strips only: back into rows
        const lbnn_node *n = &g->nodes[i]; if (n->op != LBNN_LINEAR || v[n->in[1]].numbers) continue; const size_t out = (size_t) v[n->in[1]].dim[0], in = (size_t) v[n->in[1]].dim[1]; float *w = malloc(out * in * 4); if (w == NULL) { lbnn_undescribe(m); return NULL; }
        for (size_t o = 0; o < out; o++) { const float *from = g->plans[i].strips + o / 16 * 16 * in + o % 16; for (size_t t = 0; t < in; t++) w[o * in + t] = from[t * 16]; } v[n->in[1]].numbers = w; v[n->in[1]].which = -2;
    }
    return m;
}
