// LogicBridge: BNNSGraph (Accelerate) on the engine of lb_nn.h. The functions and structures follow Apple's public header bnns_graph.h.
// A compiled graph is one block of bytes that programs may store in a file and hand in again in a later run (Logic does): it holds the model's text and its weights
// files, so it does not depend on where the program lies. The read form is kept per content for the life of the process; the names it gives stay valid.
#include "lb_nn.h"
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define EXPORT __attribute__((visibility("default")))
typedef struct { void *data; size_t size; } bnns_graph_t;
typedef struct { void *data; size_t size; } bnns_graph_context_t;
typedef struct { void *data; size_t size; } bnns_graph_compile_options_t;
typedef struct { uint32_t data_type; uint8_t rank; ssize_t shape[8], stride[8]; void *data; size_t data_size_in_bytes; const char *name; } BNNSTensor;
typedef struct { union { void *data_ptr; BNNSTensor *tensor; }; size_t data_ptr_size; } bnns_graph_argument_t;
typedef struct { size_t rank; const uint64_t *shape; } bnns_graph_shape_t;
_Static_assert(sizeof(BNNSTensor) == 160 && offsetof(BNNSTensor, data) == 0x88, "BNNSTensor");
enum { ARGUMENT_POINTER = 0, ARGUMENT_DESCRIPTOR = 1, ARGUMENT_TENSOR = 2, FLOAT32 = 0x10000 | 32, FAILED = -1 };

// The block: the head, the text, then for each weights file its name's length and its size (8 bytes each), the name and the bytes. Stored blocks are read by later
// versions: this form must not change; another one needs another mark.
static const char MARK[8] = "LBGRAPH1";
typedef struct { char mark[8]; uint64_t total, check[2], text, files; } head;
typedef struct { uint32_t single_thread; } options;
typedef struct entry { uint64_t check[2], total; lbnn_graph *graph; struct entry *next; } entry;
typedef struct { const lbnn_graph *graph; lbnn_context *run; uint32_t arguments; } context;
static entry *entries; static pthread_mutex_t entries_lock = PTHREAD_MUTEX_INITIALIZER;

static void report(const char *what, const char *why) { fprintf(stderr, "LB_BNNSGRAPH %s: %s\n", what, why); }
static void sum(const unsigned char *p, size_t n, uint64_t out[2]) {
    uint64_t a = 0xcbf29ce484222325u, b = 0x9e3779b97f4a7c15u;
    for (; n >= 8; p += 8, n -= 8) { uint64_t x; memcpy(&x, p, 8); a = (a ^ x) * 0x100000001b3u; a ^= a >> 29; b = (b + x) * 0xff51afd7ed558ccdu; b ^= b >> 33; }
    for (; n; p++, n--) { a = (a ^ *p) * 0x100000001b3u; b = (b + *p) * 0xff51afd7ed558ccdu; b ^= b >> 33; }
    out[0] = a; out[1] = b;
}
static const lbnn_graph *known(const head *h) {
    const lbnn_graph *g = NULL; pthread_mutex_lock(&entries_lock);
    for (entry *e = entries; e && !g; e = e->next) if (e->check[0] == h->check[0] && e->check[1] == h->check[1] && e->total == h->total) g = e->graph;
    pthread_mutex_unlock(&entries_lock); return g;
}
static const lbnn_graph *keep(const head *h, lbnn_graph *g) { // takes g
    entry *e = calloc(1, sizeof *e); if (e == NULL) { lbnn_free(g); return NULL; }
    e->check[0] = h->check[0]; e->check[1] = h->check[1]; e->total = h->total; e->graph = g; pthread_mutex_lock(&entries_lock);
    for (entry *o = entries; o; o = o->next) if (o->check[0] == e->check[0] && o->check[1] == e->check[1] && o->total == e->total) { pthread_mutex_unlock(&entries_lock); lbnn_free(g); free(e); return o->graph; }
    e->next = entries; entries = e; pthread_mutex_unlock(&entries_lock); return g;
}
static const lbnn_graph *opened(bnns_graph_t graph) {
    const unsigned char *p = graph.data; head h; if (p == NULL || graph.size < sizeof h) return NULL; memcpy(&h, p, sizeof h);
    if (memcmp(h.mark, MARK, 8) || h.total < sizeof h || h.total > graph.size) { report("open", "not a compiled graph"); return NULL; }
    const lbnn_graph *there = known(&h); if (there) return there;
    uint64_t check[2]; sum(p + sizeof h, h.total - sizeof h, check); if (check[0] != h.check[0] || check[1] != h.check[1]) { report("open", "a damaged graph"); return NULL; }
    size_t at = sizeof h; if (h.text > h.total - at || h.files > LBNN_FILES) return NULL; const char *text = (const char *) p + at; at += h.text;
    lbnn_file files[LBNN_FILES]; int n = 0;
    for (; n < (int) h.files; n++) {
        uint64_t size[2]; if (h.total - at < 16) return NULL; memcpy(size, p + at, 16); at += 16; if (size[0] >= sizeof files[n].name || size[0] > h.total - at || size[1] > h.total - at - size[0]) return NULL;
        memcpy(files[n].name, p + at, size[0]); files[n].name[size[0]] = 0; files[n].bytes = (unsigned char *) p + at + size[0]; files[n].size = size[1]; at += size[0] + size[1];
    }
    lbnn_graph *g = lbnn_read_mil_files(text, h.text, "", files, &n, 1); if (g == NULL || lbnn_reason(g)[0]) { report("open", lbnn_reason(g)); lbnn_free(g); return NULL; }
    return keep(&h, g);
}
static int is_main(const char *function) { return function == NULL || !strcmp(function, "main"); }

EXPORT bnns_graph_compile_options_t BNNSGraphCompileOptionsMakeDefault(void) { options *o = calloc(1, sizeof *o); return (bnns_graph_compile_options_t) {o, o ? sizeof *o : 0}; }
EXPORT void BNNSGraphCompileOptionsSetTargetSingleThread(bnns_graph_compile_options_t o, bool value) { if (o.data) ((options *) o.data)->single_thread = value; } // (a context always runs on the thread that calls it)
EXPORT void BNNSGraphCompileOptionsDestroy(bnns_graph_compile_options_t o) { free(o.data); }

EXPORT bnns_graph_t BNNSGraphCompileFromFile_v2(const char *filename, const char *function, bnns_graph_compile_options_t o) {
    bnns_graph_t none = {NULL, 0}; if (filename == NULL || !is_main(function)) return none;
    FILE *f = fopen(filename, "rb"); if (f == NULL) { report(filename, "cannot be opened"); return none; }
    fseek(f, 0, SEEK_END); const long length = ftell(f); fseek(f, 0, SEEK_SET); char *text = length > 0 ? malloc((size_t) length) : NULL; const int read = text && fread(text, 1, (size_t) length, f) == (size_t) length; fclose(f);
    if (!read) { free(text); report(filename, "cannot be read"); return none; }
    char folder[1024]; const char *slash = strrchr(filename, '/'); if (slash && (size_t) (slash - filename) >= sizeof folder) { free(text); return none; } if (slash) snprintf(folder, sizeof folder, "%.*s", (int) (slash - filename), filename); else strcpy(folder, ".");
    lbnn_file files[LBNN_FILES]; int n = 0; lbnn_graph *g = lbnn_read_mil_files(text, (size_t) length, folder, files, &n, 0); const char *why = lbnn_reason(g);
    for (int i = 0; g && !why[0] && i < lbnn_inputs(g); i++) if (lbnn_input_at(g, i)->type != LBNN_F32) why = "an input that is not of 32 bit floats";
    for (int i = 0; g && !why[0] && i < lbnn_outputs(g); i++) if (lbnn_output_at(g, i)->type != LBNN_F32) why = "an output that is not of 32 bit floats";
    size_t total = sizeof(head) + (size_t) length; for (int i = 0; i < n; i++) total += 16 + strlen(files[i].name) + files[i].size;
    unsigned char *block = NULL; if (!why[0] && posix_memalign((void **) &block, 64, total)) { block = NULL; why = "no memory"; }
    if (why[0]) { report(filename, why); lbnn_free(g); g = NULL; }
    else {
        head h = {.total = total, .text = (uint64_t) length, .files = (uint64_t) n}; memcpy(h.mark, MARK, 8); size_t at = sizeof h; memcpy(block + at, text, (size_t) length); at += (size_t) length;
        for (int i = 0; i < n; i++) { const uint64_t size[2] = {strlen(files[i].name), files[i].size}; memcpy(block + at, size, 16); at += 16; memcpy(block + at, files[i].name, size[0]); at += size[0]; memcpy(block + at, files[i].bytes, size[1]); at += size[1]; }
        sum(block + sizeof h, total - sizeof h, h.check); memcpy(block, &h, sizeof h); keep(&h, g);
    }
    for (int i = 0; i < n; i++) free(files[i].bytes); free(text); return block ? (bnns_graph_t) {block, total} : none;
}

// The arguments of a function: the results first, then what it takes.
static const lbnn_io *argument(const lbnn_graph *g, size_t i) { const size_t out = (size_t) lbnn_outputs(g); return i < out ? lbnn_output_at(g, (int) i) : i - out < (size_t) lbnn_inputs(g) ? lbnn_input_at(g, (int) (i - out)) : NULL; }
static size_t arguments(const lbnn_graph *g) { return (size_t) lbnn_outputs(g) + (size_t) lbnn_inputs(g); }
static int names(bnns_graph_t graph, const char *function, size_t first, size_t count, size_t room, const char **to) { // count 0: up to the end
    const lbnn_graph *g = is_main(function) ? opened(graph) : NULL; if (g == NULL || (to == NULL && room)) return FAILED; if (first) first = (size_t) lbnn_outputs(g); if (count == 0) count = arguments(g) - first; else count = (size_t) lbnn_outputs(g);
    if (room < count) return FAILED; for (size_t i = 0; i < count; i++) to[i] = argument(g, first + i)->name; for (size_t i = count; i < room; i++) to[i] = NULL; return 0;
}
EXPORT size_t BNNSGraphGetInputCount(bnns_graph_t graph, const char *function) { const lbnn_graph *g = is_main(function) ? opened(graph) : NULL; return g ? (size_t) lbnn_inputs(g) : 0; }
EXPORT size_t BNNSGraphGetOutputCount(bnns_graph_t graph, const char *function) { const lbnn_graph *g = is_main(function) ? opened(graph) : NULL; return g ? (size_t) lbnn_outputs(g) : 0; }
EXPORT size_t BNNSGraphGetArgumentCount(bnns_graph_t graph, const char *function) { const lbnn_graph *g = is_main(function) ? opened(graph) : NULL; return g ? arguments(g) : 0; }
EXPORT int BNNSGraphGetInputNames_v2(bnns_graph_t graph, const char *function, size_t count, const char **to) { return names(graph, function, 1, 0, count, to); }
EXPORT int BNNSGraphGetOutputNames_v2(bnns_graph_t graph, const char *function, size_t count, const char **to) { return names(graph, function, 0, 1, count, to); }
EXPORT int BNNSGraphGetArgumentNames(bnns_graph_t graph, const char *function, size_t count, const char **to) { return names(graph, function, 0, 0, count, to); }
static size_t position(const lbnn_graph *g, const char *name) { if (g && name) for (size_t i = 0; i < arguments(g); i++) if (!strcmp(argument(g, i)->name, name)) return i; return SIZE_MAX; }
EXPORT size_t BNNSGraphGetArgumentPosition(bnns_graph_t graph, const char *function, const char *name) { return position(is_main(function) ? opened(graph) : NULL, name); }

// R583: a context is small, the memory to work in comes from the caller, as Apple has it. Logic relies on that: it makes a new context over the old one without
// destroying that (Mil2BNNSModel), and each used to hold up to 6 MB, about 260 MB for a song with Session Players.
EXPORT bnns_graph_context_t BNNSGraphContextMake(bnns_graph_t graph) {
    const lbnn_graph *g = opened(graph); context *c = g ? calloc(1, sizeof *c) : NULL; if (c == NULL) return (bnns_graph_context_t) {NULL, 0};
    c->graph = g; c->run = lbnn_context_bare(g); if (c->run == NULL) { free(c); return (bnns_graph_context_t) {NULL, 0}; } return (bnns_graph_context_t) {c, sizeof *c};
}
// Running a model over a signal of any length, with the state kept inside, is not there: the caller is told so.
EXPORT bnns_graph_context_t BNNSGraphContextMakeStreaming(bnns_graph_t graph, const char *function, size_t states, bnns_graph_argument_t *initial) { report("streaming context", "not available"); return (bnns_graph_context_t) {NULL, 0}; }
EXPORT int BNNSGraphContextSetStreamingAdvanceCount(bnns_graph_context_t c, size_t count) { return FAILED; }
EXPORT void BNNSGraphContextDestroy_v2(bnns_graph_context_t x) { context *c = x.data; if (c) { lbnn_context_free(c->run); free(c); } }
EXPORT int BNNSGraphContextSetArgumentType(bnns_graph_context_t x, uint32_t type) { context *c = x.data; if (c == NULL || (type != ARGUMENT_POINTER && type != ARGUMENT_TENSOR)) return FAILED; c->arguments = type; return 0; }
// Every shape is fixed when the model is read; the call succeeds when it asks for these.
EXPORT int BNNSGraphContextSetDynamicShapes_v2(bnns_graph_context_t x, const char *function, size_t count, const bnns_graph_shape_t *shapes) {
    context *c = x.data; if (c == NULL || !is_main(function) || (count && shapes == NULL) || count > arguments(c->graph)) return FAILED;
    for (size_t i = 0; i < count; i++) { const lbnn_io *a = argument(c->graph, i); if (shapes[i].rank == 0 || shapes[i].shape == NULL) continue; if (shapes[i].rank != (size_t) a->rank) return FAILED; for (int k = 0; k < a->rank; k++) if (shapes[i].shape[k] != (uint64_t) a->dim[k]) return FAILED; }
    return 0;
}
EXPORT size_t BNNSGraphContextGetWorkspaceSize_v2(bnns_graph_context_t c, const char *function) { return c.data && is_main(function) ? lbnn_workspace(((context *) c.data)->graph) : SIZE_MAX; }
EXPORT int BNNSGraphContextGetTensor(bnns_graph_context_t x, const char *function, const char *name, bool known_shapes, BNNSTensor *to) {
    context *c = x.data; const size_t i = c && is_main(function) ? position(c->graph, name) : SIZE_MAX; if (i == SIZE_MAX || to == NULL) return FAILED;
    const lbnn_io *a = argument(c->graph, i); memset(to, 0, sizeof *to); to->data_type = FLOAT32; to->rank = (uint8_t) a->rank; ssize_t step = 1;
    for (int k = a->rank - 1; k >= 0; k--) { to->shape[k] = (ssize_t) a->dim[k]; to->stride[k] = step; step *= (ssize_t) a->dim[k]; } to->data_size_in_bytes = a->count * 4; to->name = a->name; return 0;
}
// On the thread that calls, without a lock, and without new memory when the caller gives a workspace of the size asked for.
EXPORT int BNNSGraphContextExecute_v2(bnns_graph_context_t x, const char *function, size_t count, bnns_graph_argument_t *list, size_t workspace_size, char *workspace) {
    context *c = x.data; if (c == NULL || !is_main(function) || list == NULL || count != arguments(c->graph) || count > 128) return FAILED;
    void *at[128]; const size_t outs = (size_t) lbnn_outputs(c->graph);
    for (size_t i = 0; i < count; i++) {
        size_t size = list[i].data_ptr_size; void *p = list[i].data_ptr; if (c->arguments == ARGUMENT_TENSOR) { const BNNSTensor *t = list[i].tensor; p = t ? t->data : NULL; size = t ? t->data_size_in_bytes : 0; }
        if (p == NULL || size < argument(c->graph, i)->count * 4) return FAILED; at[i] = p;
    }
    return lbnn_run_in(c->run, workspace, workspace_size, (const float *const *) (at + outs), (float *const *) at) ? FAILED : 0;
}
