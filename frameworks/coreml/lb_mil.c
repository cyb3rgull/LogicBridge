// Reads the MIL text of a compiled CoreML model (model.mil) into a graph. The language: statements "type name = operation(argument = value, ...)
// [attributes];" where a value is a name, a constant written out, or one that lies in the weights file (BLOBFILE).
#include "lb_nn.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct item { char *name; int type, rank; int64_t dim[LBNN_RANK]; size_t count; float *numbers; int64_t *whole; char *text; int value /* in the graph, or -1 */; struct item *next; } item;
typedef struct { char key[40]; item *one; item **many; int n; } argument;
typedef struct blob { char path[512]; unsigned char *bytes; size_t size; struct blob *next; } blob;
typedef struct { const char *p, *end; lbnn_graph *g; const char *folder; item *names[4096]; item *loose; blob *blobs; int depth; const lbnn_file *given; int ngiven; } reader;

static void fail(reader *r, const char *what) { char near_[48]; size_t n = (size_t) (r->end - r->p); if (n > 40) n = 40; memcpy(near_, r->p, n); near_[n] = 0; for (char *c = near_; *c; c++) if (*c < ' ') *c = ' '; lbnn_fail(r->g, "%s near \"%s\"", what, near_); }
static int bad(reader *r) { return lbnn_reason(r->g)[0] != 0; }
static void space(reader *r) { for (;;) { while (r->p < r->end && (*r->p == ' ' || *r->p == '\n' || *r->p == '\t' || *r->p == '\r')) r->p++; if (r->end - r->p > 1 && r->p[0] == '/' && r->p[1] == '/') while (r->p < r->end && *r->p != '\n') r->p++; else return; } }
static int is(reader *r, char c) { space(r); if (r->p < r->end && *r->p == c) { r->p++; return 1; } return 0; }
static int need(reader *r, char c) { if (bad(r)) return 0; if (is(r, c)) return 1; char w[40]; snprintf(w, sizeof w, "expected '%c'", c); fail(r, w); return 0; }
static int letter(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '@' || c == '.' || c == '/' ; }
static int word(reader *r, char *out, size_t room) { space(r); size_t n = 0; while (r->p < r->end && letter(*r->p)) { if (n + 1 >= room) { fail(r, "a word too long"); return 0; } out[n++] = *r->p++; } out[n] = 0; if (n == 0) { fail(r, "expected a word"); return 0; } return 1; }
static int peek(reader *r, const char *w) { space(r); const size_t n = strlen(w); return (size_t) (r->end - r->p) > n && memcmp(r->p, w, n) == 0 && !letter(r->p[n]); }
static char *string(reader *r) { if (!need(r, '"')) return NULL; const char *from = r->p; char *s = malloc((size_t) (r->end - from) + 1 < 65536 ? (size_t) (r->end - from) + 1 : 65536); size_t n = 0; if (s == NULL) { fail(r, "no memory"); return NULL; }
    while (r->p < r->end && *r->p != '"') { char c = *r->p++; if (c == '\\' && r->p < r->end) { c = *r->p++; if (c == 'n') c = '\n'; } if (n > 65000) break; s[n++] = c; } s[n] = 0; if (r->p >= r->end || *r->p != '"') { free(s); fail(r, "a string without an end"); return NULL; } r->p++; return s; }
static int kind(const char *w) { static const struct { const char *n; int t; } all[] = {{"fp32", LBNN_F32}, {"fp16", LBNN_F16}, {"fp64", LBNN_F64}, {"int32", LBNN_I32}, {"bool", LBNN_BOOL}, {"string", LBNN_STRING}, {"uint8", LBNN_U8}, {"int8", LBNN_I8}, {"uint16", LBNN_U16}, {"int16", LBNN_I16}, {"uint32", LBNN_U32}, {"int64", LBNN_I64}, {"uint64", LBNN_U64}}; for (size_t i = 0; i < sizeof all / sizeof *all; i++) if (!strcmp(w, all[i].n)) return all[i].t; return 0; }
static int size_of(int t) { return t == LBNN_F64 || t == LBNN_I64 || t == LBNN_U64 ? 8 : t == LBNN_F32 || t == LBNN_I32 || t == LBNN_U32 ? 4 : t == LBNN_F16 || t == LBNN_I16 || t == LBNN_U16 ? 2 : 1; }
static int fractional(int t) { return t == LBNN_F32 || t == LBNN_F16 || t == LBNN_F64; }

// tensor<fp32, [1, 2]>, or fp32 alone; the shape into it.
static int typed(reader *r, item *v) {
    char w[64]; if (!word(r, w, sizeof w)) return 0;
    v->rank = 0; v->count = 1;
    if (strcmp(w, "tensor") != 0) { if ((v->type = kind(w)) == 0) { fail(r, "a type this engine does not know"); return 0; } return 1; }
    if (!need(r, '<') || !word(r, w, sizeof w)) return 0;
    if ((v->type = kind(w)) == 0) { fail(r, "a type this engine does not know"); return 0; }
    if (!need(r, ',') || !need(r, '[')) return 0;
    while (!is(r, ']')) {
        space(r); char *e; const long long d = strtoll(r->p, &e, 10); if (e == r->p) { fail(r, "a shape that is not fixed"); return 0; } r->p = e;
        if (v->rank == LBNN_RANK) { fail(r, "too many dimensions"); return 0; } if (d < 0 || d > (1 << 28)) { fail(r, "a dimension out of range"); return 0; }
        v->dim[v->rank++] = d; v->count *= (size_t) d; if (v->count > ((size_t) 1 << 30)) { fail(r, "too many numbers"); return 0; } is(r, ',');
    }
    return need(r, '>');
}
static float half(uint16_t h) { const uint32_t s = (uint32_t) (h & 0x8000) << 16, e = h >> 10 & 31, m = h & 1023; uint32_t b; if (e == 31) b = s | 0x7F800000 | m << 13; else if (e) b = s | (e + 112) << 23 | m << 13; else { float f = (float) m * 5.9604644775390625e-8f; memcpy(&b, &f, 4); b |= s; } float f; memcpy(&f, &b, 4); return f; }
static int room_for(reader *r, item *v) { if (fractional(v->type)) v->numbers = calloc(v->count + LBNN_BEHIND, 4); else v->whole = calloc(v->count + 1, 8); if (v->numbers == NULL && v->whole == NULL) { fail(r, "no memory"); return 0; } return 1; }
static void put(item *v, size_t i, const void *from) {
    double d = 0; int64_t w = 0; float f; uint16_t h;
    switch (v->type) { case LBNN_F32: memcpy(&f, from, 4); v->numbers[i] = f; return; case LBNN_F16: memcpy(&h, from, 2); v->numbers[i] = half(h); return; case LBNN_F64: memcpy(&d, from, 8); v->numbers[i] = (float) d; return;
    case LBNN_I32: { int32_t x; memcpy(&x, from, 4); w = x; break; } case LBNN_U32: { uint32_t x; memcpy(&x, from, 4); w = x; break; } case LBNN_I64: case LBNN_U64: memcpy(&w, from, 8); break; case LBNN_I16: { int16_t x; memcpy(&x, from, 2); w = x; break; } case LBNN_U16: memcpy(&h, from, 2); w = h; break; case LBNN_I8: w = *(const int8_t *) from; break; default: w = *(const uint8_t *) from; }
    v->whole[i] = w;
}
static const unsigned char *weights(reader *r, const char *path, uint64_t offset, size_t *left) {
    char full[512]; if (!strncmp(path, "@model_path/", 12) && r->folder) snprintf(full, sizeof full, "%s/%s", r->folder, path + 12); else { fail(r, "weights outside the model"); return NULL; }
    if (strstr(path, "..")) { fail(r, "weights outside the model"); return NULL; }
    blob *b = r->blobs; while (b && strcmp(b->path, full)) b = b->next;
    if (b == NULL && r->given) {
        const lbnn_file *f = NULL; for (int i = 0; i < r->ngiven; i++) if (!strcmp(r->given[i].name, path + 12)) f = &r->given[i];
        if (f == NULL) { fail(r, "weights that are not with the model"); return NULL; } b = calloc(1, sizeof *b); if (b == NULL || (b->bytes = malloc(f->size + 1)) == NULL) { free(b); fail(r, "no memory"); return NULL; }
        memcpy(b->bytes, f->bytes, f->size); b->size = f->size; b->next = r->blobs; r->blobs = b; strcpy(b->path, full);
    }
    if (b == NULL) {
        FILE *f = fopen(full, "rb"); if (f == NULL) { fail(r, "the weights file cannot be opened"); return NULL; } b = calloc(1, sizeof *b); if (b == NULL) { fclose(f); fail(r, "no memory"); return NULL; } b->next = r->blobs; r->blobs = b; strcpy(b->path, full);
        fseek(f, 0, SEEK_END); const long n = ftell(f); fseek(f, 0, SEEK_SET); if (n > 0 && (b->bytes = malloc((size_t) n)) != NULL) b->size = fread(b->bytes, 1, (size_t) n, f); fclose(f);
    }
    // At the offset: 0xDEADBEEF, the type, the size and where the numbers are.
    if (offset > b->size || b->size - offset < 24) { fail(r, "weights behind the end of their file"); return NULL; }
    uint32_t mark; uint64_t size, data; memcpy(&mark, b->bytes + offset, 4); memcpy(&size, b->bytes + offset + 8, 8); memcpy(&data, b->bytes + offset + 16, 8);
    if (mark != 0xDEADBEEF || data > b->size || size > b->size - data) { fail(r, "weights that are not what they should be"); return NULL; }
    *left = size; return b->bytes + data;
}
static item *constant(reader *r);
static void list(reader *r, item *v, size_t *n, int deep) {
    if (deep > 8) { fail(r, "a list too deep"); return; }
    if (is(r, '[') || is(r, '{')) { while (!bad(r) && !is(r, ']') && !is(r, '}')) { list(r, v, n, deep + 1); is(r, ','); } return; }
    space(r); if (*n >= v->count) { fail(r, "more numbers than the shape has"); return; }
    if (peek(r, "true") || peek(r, "false")) { const int yes = *r->p == 't'; r->p += yes ? 4 : 5; if (v->whole) v->whole[*n] = yes; else v->numbers[*n] = (float) yes; ++*n; return; }
    char *e; if (v->whole) { v->whole[*n] = strtoll(r->p, &e, 0); if (e < r->end && (*e == '.' || *e == 'p')) { v->whole[*n] = (int64_t) strtod(r->p, &e); } } else v->numbers[*n] = (float) strtod(r->p, &e);
    if (e == r->p || e > r->end) { fail(r, "expected a number"); return; } r->p = e; ++*n;
}
static item *loose(reader *r) { item *v = calloc(1, sizeof *v); if (v == NULL) { fail(r, "no memory"); return NULL; } v->value = -1; v->next = r->loose; r->loose = v; return v; }
// tensor<...>(what), string("...") and so on
static item *constant_(reader *r);
static item *constant(reader *r) { if (r->depth > 8) { fail(r, "constants too deep"); return NULL; } r->depth++; item *v = constant_(r); r->depth--; return v; }
static item *constant_(reader *r) {
    item *v = loose(r); if (v == NULL || !typed(r, v) || !need(r, '(')) return NULL;
    if (v->type == LBNN_STRING) { space(r); if (r->p >= r->end || *r->p != '"') { fail(r, "a list of strings"); return NULL; } v->text = string(r); if (!need(r, ')')) return NULL; return v; }
    if (!room_for(r, v)) return NULL;
    if (peek(r, "BLOBFILE")) {
        char w[64]; word(r, w, sizeof w); if (!need(r, '(')) return NULL; char path[256] = ""; uint64_t offset = 0;
        while (!bad(r) && !is(r, ')')) { if (!word(r, w, sizeof w) || !need(r, '=')) return NULL; item *a = constant(r); if (a == NULL) return NULL; if (a->text && !strcmp(w, "path")) snprintf(path, sizeof path, "%s", a->text); else if (a->whole && !strcmp(w, "offset")) offset = (uint64_t) a->whole[0]; is(r, ','); }
        size_t left = 0; const unsigned char *b = bad(r) ? NULL : weights(r, path, offset, &left); if (b == NULL) return NULL;
        const size_t s = (size_t) size_of(v->type); if (left < v->count * s) { fail(r, "fewer weights than the shape has"); return NULL; } if (v->type == LBNN_F16) for (size_t i = 0; i < v->count; i++) { uint16_t h; memcpy(&h, b + i * 2, 2); v->numbers[i] = half(h); } else for (size_t i = 0; i < v->count; i++) put(v, i, b + i * s);
    } else { size_t n = 0; list(r, v, &n, 0); if (!bad(r) && n != v->count) { if (n == 1 && v->count > 1) for (size_t i = 1; i < v->count; i++) { if (v->whole) v->whole[i] = v->whole[0]; else v->numbers[i] = v->numbers[0]; } else { fail(r, "fewer numbers than the shape has"); return NULL; } } }
    return need(r, ')') ? v : NULL;
}
static unsigned hash(const char *s) { unsigned h = 5381; while (*s) h = h * 33 + (unsigned char) *s++; return h % 4096; }
static item *find(reader *r, const char *n) { for (item *v = r->names[hash(n)]; v; v = v->next) if (!strcmp(v->name, n)) return v; return NULL; }
static void name_it(reader *r, item *from, const char *name) { item *v = calloc(1, sizeof *v); if (v == NULL || (v->name = malloc(strlen(name) + 1)) == NULL) { free(v); fail(r, "no memory"); return; } char *own = v->name; *v = *from; v->name = own; strcpy(own, name); from->numbers = NULL; from->whole = NULL; from->text = NULL; const unsigned h = hash(name); v->next = r->names[h]; r->names[h] = v; }
static item *operand(reader *r) {
    space(r); const char *at = r->p; char w[256]; if (!word(r, w, sizeof w)) return NULL; space(r);
    if (r->p < r->end && (*r->p == '<' || *r->p == '(')) { r->p = at; return constant(r); }
    item *v = find(r, w); if (v == NULL) { r->p = at; fail(r, "a name that was not made"); } return v;
}
static void attributes(reader *r) { if (!is(r, '[')) return; for (int deep = 1; deep && r->p < r->end; r->p++) { if (*r->p == '"') { for (r->p++; r->p < r->end && *r->p != '"'; r->p++) if (*r->p == '\\') r->p++; } else if (*r->p == '[') deep++; else if (*r->p == ']') deep--; } if (r->p > r->end) r->p = r->end; }

static argument *arg(argument *a, int n, const char *key) { for (int i = 0; i < n; i++) if (!strcmp(a[i].key, key)) return &a[i]; return NULL; }
static int tensor(reader *r, item *v) { // its number in the graph
    if (v == NULL) return -1; if (v->value >= 0) return v->value;
    if (v->numbers && v->count > 4096) { float *f = v->numbers; v->numbers = NULL; return v->value = lbnn_take(r->g, v->rank, v->dim, f); } // (large ones are weights, and nothing else)
    if (v->numbers) return v->value = lbnn_const(r->g, v->rank, v->dim, v->numbers);
    if (v->whole) { float *f = malloc((v->count + 1) * 4); if (f == NULL) return -1; for (size_t i = 0; i < v->count; i++) f[i] = (float) v->whole[i]; v->value = lbnn_const(r->g, v->rank, v->dim, f); free(f); return v->value; }
    fail(r, "words where numbers belong"); return -1;
}
static int whole(argument *a, int n, const char *key, int64_t *out, int room, int64_t otherwise) { argument *x = arg(a, n, key); if (x == NULL || x->one == NULL || x->one->whole == NULL) { for (int i = 0; i < room; i++) out[i] = otherwise; return 0; } int c = (int) x->one->count; if (c > room) c = room; for (int i = 0; i < c; i++) out[i] = x->one->whole[i]; for (int i = c; i < room; i++) out[i] = otherwise; return (int) x->one->count; }
static double number(argument *a, int n, const char *key, double otherwise) { argument *x = arg(a, n, key); if (x == NULL || x->one == NULL) return otherwise; return x->one->numbers ? x->one->numbers[0] : x->one->whole ? (double) x->one->whole[0] : otherwise; }
static const char *text(argument *a, int n, const char *key, const char *otherwise) { argument *x = arg(a, n, key); return x && x->one && x->one->text ? x->one->text : otherwise; }

static void operation(reader *r, item *made, const char *name, const char *op, argument *a, int n) {
#define X(key) tensor(r, arg(a, n, key) ? arg(a, n, key)->one : NULL)
    if (!strcmp(op, "const")) { argument *v = arg(a, n, "val"); if (v == NULL || v->one == NULL) { fail(r, "a constant without a value"); return; } name_it(r, v->one, name); return; }
    if (!strcmp(op, "constexpr_lut_to_dense")) {
        argument *i = arg(a, n, "indices"), *l = arg(a, n, "lut"); if (!i || !l || !i->one || !l->one || !i->one->whole || !l->one->numbers || !fractional(made->type)) { fail(r, "a table of weights in another form"); return; }
        int bits = 0; while (((size_t) 1 << bits) < l->one->count) bits++; if (bits < 1 || bits > 8 || ((size_t) 1 << bits) != l->one->count || i->one->type != LBNN_U8 || i->one->count * 8 < made->count * (size_t) bits) { fail(r, "a table of weights of another size"); return; }
        if (!room_for(r, made)) return; for (size_t k = 0; k < made->count; k++) { const size_t at = k * (size_t) bits, b = at / 8; unsigned w = (unsigned) i->one->whole[b]; if (b + 1 < i->one->count) w |= (unsigned) i->one->whole[b + 1] << 8; made->numbers[k] = l->one->numbers[w >> (at % 8) & ((1u << bits) - 1)]; }
        name_it(r, made, name); free(made->numbers); made->numbers = NULL; return;
    }
    lbnn_node d; memset(&d, 0, sizeof d); d.ins = 1; d.groups = 1; d.stride[0] = d.stride[1] = d.dilation[0] = d.dilation[1] = d.kernel[0] = d.kernel[1] = 1; d.op = -1;
    static const struct { const char *name; int op; } plain[] = {{"relu", LBNN_RELU}, {"square", LBNN_MUL}, {"sigmoid", LBNN_SIGMOID}, {"tanh", LBNN_TANH}, {"abs", LBNN_ABS}, {"exp", LBNN_EXP}, {"sqrt", LBNN_SQRT}, {"cast", LBNN_VIEW}, {"identity", LBNN_VIEW}, {"reshape", LBNN_VIEW}, {"expand_dims", LBNN_VIEW}, {"squeeze", LBNN_VIEW}, {"add", LBNN_ADD}, {"sub", LBNN_SUB}, {"mul", LBNN_MUL}, {"real_div", LBNN_DIV}, {"maximum", LBNN_MAX}, {"minimum", LBNN_MIN}};
    for (size_t i = 0; i < sizeof plain / sizeof *plain; i++) if (!strcmp(op, plain[i].name)) d.op = plain[i].op;
    int64_t w[8]; int rank = 0; d.in[0] = -1;
    if (strcmp(op, "concat") && strcmp(op, "stack")) { d.in[0] = X("x"); if (d.in[0] < 0) { fail(r, "an operation without its x"); return; } lbnn_shape(r->g, d.in[0], &rank); }
    const int one = rank == 3; // (a row instead of a picture)
    if (!strcmp(op, "cast")) { if (!fractional(made->type)) { fail(r, "turning numbers into whole ones"); return; } }
    else if (d.op >= LBNN_ADD && d.op <= LBNN_MIN) { d.ins = 2; d.in[1] = op[1] == 'q' ? d.in[0] : X("y"); }
    else if (d.op >= 0) { }
    else if (!strcmp(op, "leaky_relu")) { d.op = LBNN_LEAKY; d.alpha = (float) number(a, n, "alpha", 0.01); }
    else if (!strcmp(op, "gelu")) { d.op = LBNN_GELU; const char *m = text(a, n, "mode", "EXACT"); d.alpha = !strcmp(m, "TANH_APPROXIMATION"); if (strcmp(m, "EXACT") && !d.alpha) { fail(r, "a kind of gelu this engine does not know"); return; } }
    else if (!strcmp(op, "softmax")) { d.op = LBNN_SOFTMAX; d.axis = (int) number(a, n, "axis", -1); }
    else if (!strcmp(op, "matmul")) { d.op = LBNN_MATMUL; d.ins = 2; d.in[1] = X("y"); d.transpose_x = number(a, n, "transpose_x", 0) != 0; d.transpose_y = number(a, n, "transpose_y", 0) != 0; }
    else if (!strcmp(op, "transpose")) { d.op = LBNN_TRANSPOSE; if (whole(a, n, "perm", w, LBNN_RANK, 0) != rank) { fail(r, "turning without an order"); return; } for (int i = 0; i < LBNN_RANK; i++) d.perm[i] = (int) w[i]; }
    else if (!strcmp(op, "slice_by_size")) { d.op = LBNN_SLICE; if (whole(a, n, "begin", d.begin, LBNN_RANK, 0) != rank) { fail(r, "a part without a beginning"); return; } }
    else if (!strcmp(op, "concat") || !strcmp(op, "stack")) {
        d.op = LBNN_CONCAT; argument *v = arg(a, n, "values"); const int count = v == NULL ? 0 : v->one ? 1 : v->n, stack = op[0] == 's'; if (count < 1 || count > 64) { fail(r, "joining nothing, or too much"); return; } if (number(a, n, "interleave", 0) != 0) { fail(r, "joining in turns"); return; }
        if (count == 1 && !stack) d.op = LBNN_VIEW;
        d.ins = count; d.axis = (int) number(a, n, "axis", 0); if (stack && d.axis < 0) d.axis += made->rank; if (stack && (d.axis < 0 || d.axis >= made->rank)) { fail(r, "stacking along that dimension"); return; }
        for (int i = 0; i < count; i++) { d.in[i] = tensor(r, v->one ? v->one : v->many[i]); if (stack) { int64_t s[LBNN_RANK]; lbnn_node e; memset(&e, 0, sizeof e); e.op = LBNN_VIEW; e.ins = 1; e.in[0] = d.in[i]; memcpy(s, made->dim, sizeof s); s[d.axis] = 1; d.in[i] = lbnn_add(r->g, &e, made->rank, s); } }
    }
    else if (!strcmp(op, "linear")) { d.op = LBNN_LINEAR; d.in[1] = X("weight"); d.ins = 2; if (arg(a, n, "bias")) { d.in[2] = X("bias"); d.ins = 3; } }
    else if (!strcmp(op, "tile")) { d.op = LBNN_TILE; if (whole(a, n, "reps", w, LBNN_RANK, 1) != rank) { fail(r, "repeating without how often"); return; } const int64_t *s = lbnn_shape(r->g, d.in[0], &rank); for (int i = 0; i < rank && i < made->rank; i++) if (w[i] < 1 || w[i] > (1 << 28) || s[i] * w[i] != made->dim[i]) { fail(r, "repeating to another size"); return; } }
    else if (!strcmp(op, "reduce_mean") || !strcmp(op, "reduce_l2_norm")) { // over the last dimensions; those of one number before them do not matter
        d.op = op[7] == 'm' ? LBNN_MEAN : LBNN_NORM; const int k = whole(a, n, "axes", w, LBNN_RANK, 0); const int64_t *s = lbnn_shape(r->g, d.in[0], &rank); int seen = 0; if (k < 1 || k > rank) { fail(r, "a mean over nothing"); return; }
        for (int i = 0; i < k; i++) { if (w[i] < 0) w[i] += rank; if (w[i] < 0 || w[i] >= rank) { fail(r, "a mean over a dimension that is not there"); return; } seen |= 1 << w[i]; }
        for (int i = rank - 1; i >= 0 && (seen >> i & 1 || s[i] == 1); i--) { d.axis++; seen &= ~(1 << i); } int left = 0; for (int i = 0; i < rank; i++) left |= (seen >> i & 1) && s[i] != 1;
        if (left) { // others: turned to the end first
            lbnn_node t; memset(&t, 0, sizeof t); t.op = LBNN_TRANSPOSE; t.ins = 1; t.in[0] = d.in[0]; int64_t to[LBNN_RANK]; int all = 0, at = 0; for (int i = 0; i < k; i++) all |= 1 << w[i]; d.axis = 0; for (int last = 0; last < 2; last++) for (int i = 0; i < rank; i++) if ((all >> i & 1) == last) { to[at] = s[i]; t.perm[at++] = i; d.axis += last; } d.in[0] = lbnn_add(r->g, &t, rank, to);
        }
    }
    else if (!strcmp(op, "pad")) {
        d.op = LBNN_PAD; const char *m = text(a, n, "mode", "constant"); int64_t p[2 * LBNN_RANK]; const int k = whole(a, n, "pad", p, 2 * LBNN_RANK, 0); if (k < 2 || k % 2 || k > 2 * rank) { fail(r, "a border of nothing"); return; } for (int i = 0; i < k - 2; i++) if (p[i]) { fail(r, "a border in another dimension than the last"); return; }
        if (p[k - 2] < 0 || p[k - 1] < 0 || p[k - 2] > 65536 || p[k - 1] > 65536) { fail(r, "a border of that size"); return; } d.pad[2] = (int) p[k - 2]; d.pad[3] = (int) p[k - 1]; d.alpha = (float) number(a, n, "constant_val", 0); d.axis = !strcmp(m, "reflect"); if (!d.axis && strcmp(m, "constant")) { fail(r, "a border this engine does not know"); return; }
    }
    else if (!strcmp(op, "conv_transpose")) {
        d.op = LBNN_DECONV; if (rank != 3) { fail(r, "a convolution backwards of a picture"); return; } d.in[1] = X("weight"); d.ins = 2; if (arg(a, n, "bias")) { d.in[2] = X("bias"); d.ins = 3; } d.groups = (int) number(a, n, "groups", 1); whole(a, n, "strides", w, 1, 1); d.stride[1] = w[0] < 1 || w[0] > 65536 ? 0 : (int) w[0]; whole(a, n, "dilations", w, 1, 1); d.dilation[1] = w[0] < 1 || w[0] > 65536 ? 0 : (int) w[0];
        const char *p = text(a, n, "pad_type", "valid"); if (!strcmp(p, "custom")) { whole(a, n, "pad", w, 2, 0); if (w[0] < 0 || w[1] < 0 || w[0] > 65536 || w[1] > 65536) { fail(r, "a border of that size"); return; } d.pad[2] = (int) w[0]; d.pad[3] = (int) w[1]; } else if (strcmp(p, "valid")) { fail(r, "a border this engine does not know"); return; }
    }
    else if (!strcmp(op, "slice_by_index")) { // steps of one only; dimensions that are squeezed away are taken out at the end
        int64_t b[LBNN_RANK], e[LBNN_RANK], st[LBNN_RANK], bm[LBNN_RANK], em[LBNN_RANK], sm[LBNN_RANK], part[LBNN_RANK]; const int64_t *s = lbnn_shape(r->g, d.in[0], &rank); if (whole(a, n, "begin", b, LBNN_RANK, 0) != rank || whole(a, n, "end", e, LBNN_RANK, 0) != rank) { fail(r, "a part without a beginning or an end"); return; }
        whole(a, n, "stride", st, LBNN_RANK, 1); whole(a, n, "begin_mask", bm, LBNN_RANK, 0); whole(a, n, "end_mask", em, LBNN_RANK, 0); whole(a, n, "squeeze_mask", sm, LBNN_RANK, 0);
        for (int i = 0; i < rank; i++) { if (st[i] != 1) { fail(r, "a part with steps"); return; } if (b[i] < 0) b[i] += s[i]; if (e[i] < 0) e[i] += s[i]; if (bm[i]) b[i] = 0; if (em[i]) e[i] = s[i]; if (sm[i]) e[i] = b[i] + 1; if (e[i] > s[i]) e[i] = s[i]; if (b[i] < 0 || b[i] >= e[i]) { fail(r, "a part that is outside"); return; } d.begin[i] = b[i]; part[i] = e[i] - b[i]; }
        d.op = LBNN_SLICE; const int cut = lbnn_add(r->g, &d, rank, part); memset(&d, 0, sizeof d); d.op = LBNN_VIEW; d.ins = 1; d.in[0] = cut;
    }
    else if (!strcmp(op, "conv") || !strcmp(op, "max_pool") || !strcmp(op, "avg_pool")) {
        const int conv = op[0] == 'c'; d.op = conv ? LBNN_CONV : op[0] == 'm' ? LBNN_MAXPOOL : LBNN_AVGPOOL; if (rank != 3 && rank != 4) { fail(r, "a window over another shape"); return; }
        if (conv) { d.in[1] = X("weight"); d.ins = 2; if (arg(a, n, "bias")) { d.in[2] = X("bias"); d.ins = 3; } d.groups = (int) number(a, n, "groups", 1); int k; const int64_t *s = lbnn_shape(r->g, d.in[1], &k); if (s == NULL || k != rank) { fail(r, "weights of another shape"); return; } d.kernel[0] = one ? 1 : (int) s[k - 2]; d.kernel[1] = (int) s[k - 1]; }
        else { whole(a, n, "kernel_sizes", w, 2, 1); d.kernel[0] = one ? 1 : (int) w[0]; d.kernel[1] = (int) w[one ? 0 : 1]; d.exclude_padding = number(a, n, "exclude_padding_from_average", 0) != 0; if (number(a, n, "ceil_mode", 0) != 0) { fail(r, "pooling that rounds up"); return; } }
        whole(a, n, "strides", w, 2, 1); d.stride[0] = one ? 1 : (int) w[0]; d.stride[1] = (int) w[one ? 0 : 1]; whole(a, n, "dilations", w, 2, 1); d.dilation[0] = one ? 1 : (int) w[0]; d.dilation[1] = (int) w[one ? 0 : 1];
        const char *p = text(a, n, "pad_type", "valid");
        if (!strcmp(p, "custom")) { whole(a, n, "pad", w, 4, 0); if (one) { d.pad[2] = (int) w[0]; d.pad[3] = (int) w[1]; } else for (int i = 0; i < 4; i++) d.pad[i] = (int) w[i]; }
        else if (d.stride[0] < 1 || d.stride[1] < 1) { lbnn_fail(r->g, "stride"); }
        else if (!strcmp(p, "same") || !strcmp(p, "same_lower")) { const int64_t *s = lbnn_shape(r->g, d.in[0], &rank); for (int i = 0; i < 2; i++) { const int64_t size = i ? s[rank - 1] : one ? 1 : s[rank - 2], out = (size + d.stride[i] - 1) / d.stride[i]; int64_t t = (out - 1) * d.stride[i] + (int64_t) d.dilation[i] * (d.kernel[i] - 1) + 1 - size; if (t < 0) t = 0; const int64_t less = t / 2; d.pad[2 * i] = (int) (p[4] ? t - less : less); d.pad[2 * i + 1] = (int) (p[4] ? less : t - less); } }
        else if (strcmp(p, "valid")) { fail(r, "a border this engine does not know"); return; }
    } else if (!strcmp(op, "batch_norm")) { // (x - mean) / sqrt(variance + epsilon) * gamma + beta
        d.op = LBNN_BATCHNORM; item *m = arg(a, n, "mean") ? arg(a, n, "mean")->one : NULL, *v = arg(a, n, "variance") ? arg(a, n, "variance")->one : NULL, *g = arg(a, n, "gamma") ? arg(a, n, "gamma")->one : NULL, *b = arg(a, n, "beta") ? arg(a, n, "beta")->one : NULL; const double e = number(a, n, "epsilon", 1e-5);
        if (!m || !v || !m->numbers || !v->numbers || m->count != v->count || (g && (!g->numbers || g->count != m->count)) || (b && (!b->numbers || b->count != m->count))) { fail(r, "a normalisation without its numbers"); return; }
        float *f = malloc((m->count + 1) * 8); if (f == NULL) { fail(r, "no memory"); return; } for (size_t i = 0; i < m->count; i++) { const double s = (g ? g->numbers[i] : 1.0) / __builtin_sqrt(v->numbers[i] + e); f[i] = (float) s; f[m->count + i] = (float) ((b ? b->numbers[i] : 0.0) - m->numbers[i] * s); }
        d.ins = 3; d.in[1] = lbnn_const(r->g, m->rank, m->dim, f); d.in[2] = lbnn_const(r->g, m->rank, m->dim, f + m->count); free(f);
    } else { char t[80]; snprintf(t, sizeof t, "the operation %.40s", op); fail(r, t); return; }
    if (d.op == LBNN_MATMUL) { // a row or column written as a list: the product has that dimension no more
        int rx, ry; const int64_t *x = lbnn_shape(r->g, d.in[0], &rx), *y = lbnn_shape(r->g, d.in[1], &ry); int64_t dx[2], dy[2], out[LBNN_RANK]; int k = 0; if (x == NULL || y == NULL) return;
        if (rx == 1 || ry == 1) {
            lbnn_node v; memset(&v, 0, sizeof v); v.op = LBNN_VIEW; v.ins = 1; const int64_t nx = x[0], ny = y[0]; if (made->rank + (rx == 1) + (ry == 1) > LBNN_RANK) { fail(r, "a matrix product of these shapes"); return; }
            for (int i = 0; i < made->rank - (ry != 1); i++) out[k++] = made->dim[i]; if (rx == 1) out[k++] = 1; if (ry != 1) out[k++] = made->dim[made->rank - 1]; else out[k++] = 1;
            if (rx == 1) { dx[0] = 1; dx[1] = nx; v.in[0] = d.in[0]; d.in[0] = lbnn_add(r->g, &v, 2, dx); d.transpose_x = 0; } if (ry == 1) { dy[0] = ny; dy[1] = 1; v.in[0] = d.in[1]; d.in[1] = lbnn_add(r->g, &v, 2, dy); d.transpose_y = 0; }
            v.in[0] = lbnn_add(r->g, &d, k, out); d = v;
        }
    }
    made->value = lbnn_add(r->g, &d, made->rank, made->dim); if (made->value >= 0) name_it(r, made, name);
#undef X
}

static void split(reader *r, item **made, char **names, int results, argument *a, int n) {
    lbnn_node d; memset(&d, 0, sizeof d); d.op = LBNN_SLICE; d.ins = 1; int rank = 0; d.in[0] = tensor(r, arg(a, n, "x") ? arg(a, n, "x")->one : NULL); if (d.in[0] < 0) { fail(r, "an operation without its x"); return; } lbnn_shape(r->g, d.in[0], &rank);
    int axis = (int) number(a, n, "axis", 0); if (axis < 0) axis += rank; if (axis < 0 || axis >= rank) { fail(r, "parting along that dimension"); return; } int64_t sum = 0;
    for (int i = 0; i < results; i++) { if (made[i]->rank != rank) { fail(r, "parting to other shapes"); return; } d.begin[axis] = sum; lbnn_node one = d; made[i]->value = lbnn_add(r->g, &one, rank, made[i]->dim); if (made[i]->value < 0) return; sum += made[i]->dim[axis]; name_it(r, made[i], names[i]); }
    if (lbnn_shape(r->g, d.in[0], &rank)[axis] != sum) fail(r, "parting that leaves something over");
}

static void statement(reader *r) {
    item *made = loose(r); char name[256], op[64], w[256]; if (made == NULL || !typed(r, made) || !word(r, name, sizeof name)) return;
    item *more[128]; char *names[128]; int results = 1; more[0] = made; names[0] = name;
    while (!bad(r) && is(r, ',')) { item *m = loose(r); if (m == NULL || results == 128 || !typed(r, m) || !word(r, w, sizeof w) || (m->name = malloc(strlen(w) + 1)) == NULL) { fail(r, "too many results"); return; } strcpy(m->name, w); more[results] = m; names[results++] = m->name; }
    if (!need(r, '=') || !word(r, op, sizeof op) || !need(r, '(')) return;
    argument a[24]; int n = 0; memset(a, 0, sizeof a);
    while (!bad(r) && !is(r, ')')) {
        if (n == 24) { fail(r, "too many arguments"); break; } argument *x = &a[n++]; if (!word(r, w, sizeof w) || !need(r, '=')) break; if (strlen(w) >= sizeof x->key) { fail(r, "an argument's name"); break; } strcpy(x->key, w); space(r);
        if (r->p < r->end && *r->p == '(') { r->p++; while (!bad(r) && !is(r, ')')) { item **m = realloc(x->many, (size_t) (x->n + 1) * sizeof *m); if (m == NULL) { fail(r, "no memory"); break; } x->many = m; if ((m[x->n] = operand(r)) == NULL) break; x->n++; is(r, ','); } }
        else x->one = operand(r);
        is(r, ',');
    }
    if (!bad(r) && (!strcmp(op, "const") || !strncmp(op, "constexpr_", 10)) && is(r, '[')) { // (what a constant is made of stands in its attributes)
        while (!bad(r) && !is(r, ']')) { if (n == 24) { fail(r, "too many arguments"); break; } argument *x = &a[n++]; if (!word(r, w, sizeof w) || !need(r, '=')) break; if (strlen(w) >= sizeof x->key) { fail(r, "an argument's name"); break; } strcpy(x->key, w); x->one = operand(r); is(r, ','); }
    } else if (!bad(r)) attributes(r);
    if (!bad(r) && !strcmp(op, "split")) split(r, more, names, results, a, n); else if (!bad(r) && results > 1) fail(r, "an operation with several results"); else if (!bad(r)) operation(r, made, name, op, a, n);
    for (int i = 0; i < n; i++) free(a[i].many);
    need(r, ';');
}
static void clear(item *v) { while (v) { item *next = v->next; free(v->name); free(v->numbers); free(v->whole); free(v->text); free(v); v = next; } }
lbnn_graph *lbnn_read_mil(const char *t, size_t length, const char *folder) { return lbnn_read_mil_files(t, length, folder, NULL, NULL, 0); }
lbnn_graph *lbnn_read_mil_files(const char *t, size_t length, const char *folder, lbnn_file *files, int *n, int given) {
    lbnn_graph *g = lbnn_new(); char *copy = malloc(length + 1); reader *r = calloc(1, sizeof *r); if (g == NULL || copy == NULL || r == NULL) { free(copy); free(r); lbnn_fail(g, "no memory"); return g; }
    memcpy(copy, t, length); copy[length] = 0; r->p = copy; r->end = copy + length; r->g = g; r->folder = folder; if (given) { r->given = files; r->ngiven = *n; } char w[256];
    // program(1.0) [buildInfo = ...] { func main<ios15>(inputs) [options] { statements } -> (outputs); }
    if (!peek(r, "program") || !word(r, w, sizeof w) || !need(r, '(')) fail(r, "not a program"); else { while (r->p < r->end && *r->p != ')') r->p++; need(r, ')'); attributes(r); need(r, '{'); }
    if (!bad(r) && (!peek(r, "func") || !word(r, w, sizeof w) || !word(r, w, sizeof w))) fail(r, "expected a function");
    if (!bad(r) && is(r, '<')) { while (r->p < r->end && *r->p != '>') r->p++; need(r, '>'); }
    need(r, '(');
    while (!bad(r) && !is(r, ')')) { item *v = loose(r); if (v == NULL || !typed(r, v) || !word(r, w, sizeof w)) break; if (v->type != LBNN_F32 && v->type != LBNN_F16) { fail(r, "an input that is not of fractions"); break; } v->value = lbnn_input(g, w, v->type, v->rank, v->dim); if (v->value >= 0) name_it(r, v, w); attributes(r); is(r, ','); }
    if (!bad(r)) attributes(r);
    need(r, '{'); while (!bad(r) && !is(r, '}')) statement(r);
    if (!bad(r)) { need(r, '-'); need(r, '>'); need(r, '('); while (!bad(r) && !is(r, ')')) { if (!word(r, w, sizeof w)) break; item *v = find(r, w); if (v == NULL) { fail(r, "an output that was not made"); break; } lbnn_output(g, w, v->type, tensor(r, v)); is(r, ','); } }
    if (!bad(r)) lbnn_finish(g);
    if (n && !given) {
        *n = 0; const size_t skip = folder ? strlen(folder) + 1 : 0;
        for (blob *b = r->blobs; b; b = b->next) { if (*n == LBNN_FILES || strlen(b->path + skip) >= sizeof files->name) { lbnn_fail(g, "too many weights files"); break; } lbnn_file *f = &files[(*n)++]; strcpy(f->name, b->path + skip); f->bytes = b->bytes; f->size = b->size; b->bytes = NULL; }
    }
    for (size_t i = 0; i < 4096; i++) clear(r->names[i]); clear(r->loose); while (r->blobs) { blob *b = r->blobs; r->blobs = b->next; free(b->bytes); free(b); }
    free(r); free(copy); return g;
}
