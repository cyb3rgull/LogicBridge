// gtest <file.mil>…: BNNSGraph against the engine itself: compile, store and open again, run; the same numbers, how long
#include "lb_nn.c"
#include "lb_graph.c"
#include <time.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
int main(int c, char **v) {
    int bad = 0; for (int m = 1; m < c; m++) {
        double a = now(); bnns_graph_compile_options_t o = BNNSGraphCompileOptionsMakeDefault(); bnns_graph_t g = BNNSGraphCompileFromFile_v2(v[m], NULL, o); BNNSGraphCompileOptionsDestroy(o); double b = now(); if (!g.data) { bad++; continue; }
        void *again = NULL; posix_memalign(&again, 4096, g.size); memcpy(again, g.data, g.size); const lbnn_graph *first = opened(g); entries = NULL; bnns_graph_t h = {again, g.size}; bnns_graph_context_t x = BNNSGraphContextMake(h); double d = now();
        size_t in = BNNSGraphGetInputCount(h, NULL), out = BNNSGraphGetOutputCount(h, NULL), n = BNNSGraphGetArgumentCount(h, "main"); const char *names[128]; if (BNNSGraphGetArgumentNames(h, NULL, n, names) || n != in + out || opened(h) == first) bad++;
        bnns_graph_argument_t A[128]; float *w[128]; const float *I[64]; float *O[64]; for (size_t i = 0; i < n; i++) { BNNSTensor t; if (BNNSGraphContextGetTensor(x, NULL, names[i], false, &t) || BNNSGraphGetArgumentPosition(h, NULL, names[i]) != i) bad++; A[i].data_ptr = malloc(t.data_size_in_bytes); A[i].data_ptr_size = t.data_size_in_bytes; w[i] = malloc(t.data_size_in_bytes); if (i >= out) { for (size_t k = 0; k < t.data_size_in_bytes / 4; k++) ((float *) A[i].data_ptr)[k] = (rand() % 2001 - 1000) / 1000.f; I[i - out] = A[i].data_ptr; } else O[i] = w[i]; }
        lbnn_context *r = lbnn_context_new(first); lbnn_run(r, I, O); if (BNNSGraphContextExecute_v2(x, NULL, n, A, 0, NULL)) bad++; for (size_t i = 0; i < out; i++) if (memcmp(A[i].data_ptr, w[i], A[i].data_ptr_size)) bad++;
        // the caller's workspace, full of rubbish, at an uneven place, with a fence behind it; and one that is too small
        const size_t ws = BNNSGraphContextGetWorkspaceSize_v2(x, NULL); unsigned char *W = malloc(ws + 4 + 256); for (int turn = 0; turn < 4; turn++) {
            memset(W, turn & 1 ? 0xFF : 0x5A, ws + 260); for (size_t i = 0; i < out; i++) memset(A[i].data_ptr, 7, A[i].data_ptr_size); bnns_graph_context_t fresh = BNNSGraphContextMake(h);
            if (BNNSGraphContextExecute_v2(fresh, NULL, n, A, turn == 3 ? ws - 1 : ws, (char *) W + 4)) bad++; for (size_t i = 0; i < out; i++) if (memcmp(A[i].data_ptr, w[i], A[i].data_ptr_size)) bad++;
            for (int i = 0; i < 256; i++) if (W[ws + 4 + i] != (turn & 1 ? 0xFF : 0x5A)) { bad++; break; } if ((((context *) fresh.data)->run->raw != NULL) != (turn == 3)) bad++; BNNSGraphContextDestroy_v2(fresh); } free(W);
        double s = now(); for (int k = 0; k < 20; k++) BNNSGraphContextExecute_v2(x, NULL, n, A, 0, NULL); s = (now() - s) / 20; A[0].data_ptr_size -= 4; if (BNNSGraphContextExecute_v2(x, NULL, n, A, 0, NULL) == 0) bad++;
        ((unsigned char *) again)[sizeof(head) + 100] ^= 1; entries = NULL; if (BNNSGraphContextMake(h).data) bad++;
        const char *p = strstr(v[m], "Resources/"); printf("%-70s %zu+%zu, %zu kB, compile %.0f ms, open %.0f ms, run %.3f ms, first %s\n", p ? p + 10 : v[m], in, out, g.size / 1024, b - a, d - b, s, names[0]);
    }
    printf("%d wrong\n", bad); return bad != 0;
}
