// LogicBridge: a small inference engine for the neural networks applications ship as compiled CoreML models (.mlmodelc), used by
// CoreML (MLModel) and Accelerate (BNNSGraph). A graph is a list of operations on 32 bit floats, read from a model description
// (MIL text, or the older layer list); a context is a graph with memory of its own to run in: running takes no locks and allocates
// nothing, so it may be done on an audio thread. What the engine does not know makes the graph fail to load, with the reason.
#ifndef LB_NN_H
#define LB_NN_H
#include <stddef.h>
#include <stdint.h>
#define LBNN_RANK 6
typedef struct lbnn_graph lbnn_graph;
typedef struct lbnn_context lbnn_context;
typedef struct { char name[128]; int rank; int64_t dim[LBNN_RANK]; size_t count; int type; } lbnn_io; // type: the one the model declares (LBNN_F32 ...)
enum { LBNN_F32 = 1, LBNN_F16, LBNN_I32, LBNN_BOOL, LBNN_STRING, LBNN_U8, LBNN_U64, LBNN_I8, LBNN_U16, LBNN_I16, LBNN_I64, LBNN_U32, LBNN_F64 };
enum { LBNN_CONV, LBNN_MATMUL, LBNN_ADD, LBNN_SUB, LBNN_MUL, LBNN_DIV, LBNN_MAX, LBNN_MIN, LBNN_RELU, LBNN_LEAKY, LBNN_SIGMOID, LBNN_TANH, LBNN_GELU, LBNN_ABS, LBNN_EXP, LBNN_SQRT, LBNN_BATCHNORM,
       LBNN_MAXPOOL, LBNN_AVGPOOL, LBNN_CONCAT, LBNN_SLICE, LBNN_TRANSPOSE, LBNN_VIEW /* the same numbers in another shape */, LBNN_SOFTMAX,
       LBNN_LINEAR /* x, weights (out, in), bias or not */, LBNN_DECONV /* x, weights (in, out, width), bias or not */, LBNN_TILE, LBNN_PAD /* of the last dimension; pad[2], pad[3]; axis: 0 = alpha, 1 = mirrored */, LBNN_MEAN, LBNN_NORM /* of the last `axis` dimensions together */,
       LBNN_ATTENTION, LBNN_ROTATE, LBNN_NOTHING /* made by lbnn_finish */ };
typedef struct {
    int op, in[64], ins, out;
    int stride[2], dilation[2], pad[4] /* top, bottom, left, right */, kernel[2], groups, exclude_padding;
    int axis, transpose_x, transpose_y, perm[LBNN_RANK]; int64_t begin[LBNN_RANK]; float alpha;
} lbnn_node;
// Building. Values are known by number; constants are copied. Functions return -1 (and keep the first reason) when something is wrong.
lbnn_graph *lbnn_new(void);
int lbnn_input(lbnn_graph *, const char *name, int type, int rank, const int64_t *dim);
int lbnn_const(lbnn_graph *, int rank, const int64_t *dim, const float *numbers);
int lbnn_take(lbnn_graph *, int rank, const int64_t *dim, float *numbers); // the same without a copy: malloc'ed, with room for LBNN_BEHIND more numbers
#define LBNN_BEHIND 16
int lbnn_add(lbnn_graph *, lbnn_node *node, int rank, const int64_t *dim); // the result's shape, checked against the operation; gives node->out
int lbnn_output(lbnn_graph *, const char *name, int type, int value);
int lbnn_finish(lbnn_graph *); // plans the memory; 0 when the graph can run
const char *lbnn_reason(const lbnn_graph *);
void lbnn_fail(lbnn_graph *, const char *format, ...);
void lbnn_free(lbnn_graph *);
// Reading MIL text; `folder` stands for @model_path.
lbnn_graph *lbnn_read_mil(const char *text, size_t length, const char *folder);
// The same with the weights files in memory: with `given` they come from files[0 .. *n - 1] (no file is opened), without it the files that were read are handed over there
// (names as in the text after "@model_path/", bytes to be freed by the caller; at most LBNN_FILES).
typedef struct { char name[256]; unsigned char *bytes; size_t size; } lbnn_file;
#define LBNN_FILES 8
lbnn_graph *lbnn_read_mil_files(const char *text, size_t length, const char *folder, lbnn_file *files, int *n, int given);
// What it takes and gives.
int lbnn_inputs(const lbnn_graph *); int lbnn_outputs(const lbnn_graph *);
const lbnn_io *lbnn_input_at(const lbnn_graph *, int); const lbnn_io *lbnn_output_at(const lbnn_graph *, int);
const int64_t *lbnn_shape(const lbnn_graph *, int value, int *rank);
// Running. The graph must outlive its contexts. in/out: as many numbers as each input/output has; an output may be NULL.
lbnn_context *lbnn_context_new(const lbnn_graph *);
void lbnn_context_free(lbnn_context *);
// A context without memory of its own (R583). It runs in the memory it is given for the call, at least lbnn_workspace() bytes; with less or none it gets its own then.
lbnn_context *lbnn_context_bare(const lbnn_graph *);
size_t lbnn_workspace(const lbnn_graph *);
int lbnn_run_in(lbnn_context *, void *workspace, size_t size, const float *const *in, float *const *out); // 0, or -1 without memory
void lbnn_threads(lbnn_context *, int n); // from now on it runs with n threads (it then takes locks: not for an audio thread)
double lbnn_work(const lbnn_graph *); // about how many multiplications one run takes
size_t lbnn_memory(const lbnn_graph *);
void lbnn_run(lbnn_context *, const float *const *in, float *const *out);

#endif
