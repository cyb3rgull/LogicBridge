// LogicBridge: a graph of lb_nn.h on the graphics processor. The engine describes its finished graph (lbnn_describe in lb_nn.c); this side makes one list of
// commands out of it and runs that. Whatever it cannot do it refuses with a reason, and the engine calculates on the processor as before.
#ifndef LB_NN_GPU_H
#define LB_NN_GPU_H
#include "lb_nn.h"
#ifdef __cplusplus
extern "C" {
#endif
enum { LBGPU_NODE, LBGPU_INPUT, LBGPU_CONST }; // where a value comes from
typedef struct { int32_t rank, source, which, root; int64_t dim[LBNN_RANK]; uint64_t count, shift; const float *numbers; } lbgpu_value; // root and shift: a view of that value, from this number on
typedef struct { int32_t values, nodes, inputs, outputs; const lbgpu_value *value; const lbnn_node *node; const int32_t *input, *output; } lbgpu_model;
#ifdef __cplusplus
}
#endif
#endif
