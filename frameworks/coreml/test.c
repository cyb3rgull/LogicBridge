// test <folder.mlmodelc> <file.mil> <in.f32 | -> <out.f32>: runs a model once (inputs one after the other in the file, "-" for noise), says how long it takes
#include "lb_nn.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
int main(int c, char **v) {
    char p[1024]; snprintf(p, sizeof p, "%s/%s", v[1], v[2]); FILE *f = fopen(p, "rb"); if (!f) return 2; fseek(f, 0, SEEK_END); long n = ftell(f); rewind(f); char *t = malloc(n); if (fread(t, 1, n, f) != (size_t) n) return 2; fclose(f);
    double a = now(); lbnn_graph *g = lbnn_read_mil(t, n, v[1]); double b = now(); if (lbnn_reason(g)[0]) { printf("%s: %s\n", v[2], lbnn_reason(g)); return 1; }
    lbnn_context *x = lbnn_context_new(g); const float *in[64]; float *out[64]; size_t total = 0; for (int i = 0; i < lbnn_inputs(g); i++) total += lbnn_input_at(g, i)->count;
    float *all = malloc(total * 4 + 4); if (c > 3 && strcmp(v[3], "-")) { f = fopen(v[3], "rb"); if (fread(all, 4, total, f) != total) return 3; fclose(f); } else for (size_t i = 0; i < total; i++) all[i] = (rand() % 2001 - 1000) / 1000.0f;
    size_t at = 0, sum = 0; for (int i = 0; i < lbnn_inputs(g); i++) { in[i] = all + at; at += lbnn_input_at(g, i)->count; } for (int i = 0; i < lbnn_outputs(g); i++) { out[i] = malloc(lbnn_output_at(g, i)->count * 4); sum += lbnn_output_at(g, i)->count; }
    lbnn_run(x, in, out); double best = 1e9; for (int k = 0; k < 20; k++) { double s = now(); lbnn_run(x, in, out); s = now() - s; if (s < best) best = s; }
    printf("%s: read in %.0f ms, %d in (%zu), %d out (%zu), %zu kB, run %.3f ms, first %g %g %g\n", v[2], b - a, lbnn_inputs(g), total, lbnn_outputs(g), sum, lbnn_memory(g) / 1024, best, out[0][0], out[0][1], out[0][2]);
    if (c > 4) { f = fopen(v[4], "wb"); for (int i = 0; i < lbnn_outputs(g); i++) fwrite(out[i], 4, lbnn_output_at(g, i)->count, f); fclose(f); }
    for (int i = 0; i < lbnn_outputs(g); i++) free(out[i]); free(all); free(t); lbnn_context_free(x); lbnn_free(g); return 0;
}
