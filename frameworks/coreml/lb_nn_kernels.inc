// The loops over numbers, once for every x86-64 processor (K(x) = x_any) and once for those with AVX2 and FMA (x_fma).
// Sums of products: y[i] = bias + sum over t of w[t] * x[at[t] + i], for 0 <= i < n. Up to 7 numbers behind the last one are read.
TARGET static void K(sums)(const float *x, const int32_t *at, const float *w, long terms, float bias, float *y, long n) {
    long i = 0;
    for (; i + 48 <= n; i += 48) {
        v8 a, b, c, d, e, f; a = b = c = d = e = f = (v8) {bias, bias, bias, bias, bias, bias, bias, bias};
        for (long t = 0; t < terms; t++) { const float *p = x + at[t] + i; const float q = w[t]; const v8 s = {q, q, q, q, q, q, q, q};
            a += s * LOAD(p); b += s * LOAD(p + 8); c += s * LOAD(p + 16); d += s * LOAD(p + 24); e += s * LOAD(p + 32); f += s * LOAD(p + 40); }
        STORE(y + i, a); STORE(y + i + 8, b); STORE(y + i + 16, c); STORE(y + i + 24, d); STORE(y + i + 32, e); STORE(y + i + 40, f);
    }
    for (; i < n; i += 8) {
        v8 a = {bias, bias, bias, bias, bias, bias, bias, bias};
        for (long t = 0; t < terms; t++) { const float q = w[t]; const v8 s = {q, q, q, q, q, q, q, q}; a += s * LOAD(x + at[t] + i); }
        if (i + 8 <= n) STORE(y + i, a); else { float rest[8]; STORE(rest, a); memcpy(y + i, rest, (size_t) (n - i) * 4); }
    }
}
TARGET static float K(dot)(const float *x, const float *w, long n) {
    v8 a = {0}, b = {0}, c = {0}, d = {0}; long i = 0;
    for (; i + 32 <= n; i += 32) { a += LOAD(x + i) * LOAD(w + i); b += LOAD(x + i + 8) * LOAD(w + i + 8); c += LOAD(x + i + 16) * LOAD(w + i + 16); d += LOAD(x + i + 24) * LOAD(w + i + 24); }
    for (; i + 8 <= n; i += 8) a += LOAD(x + i) * LOAD(w + i);
    a = a + b + (c + d); float s = a[0] + a[1] + a[2] + a[3] + (a[4] + a[5] + a[6] + a[7]);
    for (; i < n; i++) s += x[i] * w[i];
    return s;
}
// e^x, about 1e-7 of it wrong at most.
TARGET static inline __attribute__((always_inline)) v8 K(exp8)(v8 x) {
    const v8 hi = V(88.3762626647949f), lo = V(-87.3365447505531f); x = (v8) (((v8i) x & (x <= hi)) | ((v8i) hi & (x > hi))); x = (v8) (((v8i) x & (x >= lo)) | ((v8i) lo & (x < lo))); // (NaN: 0 bits; handled by the caller's data being finite)
    v8 t = x * 1.44269504088896341f + 12582912.0f; const v8i n = (v8i) t - 0x4B400000; t -= 12582912.0f; // to the nearest integer
    const v8 r = x - t * 0.693359375f + t * 2.12194440e-4f;
    v8 p = V(1.9875691500e-4f); p = p * r + 1.3981999507e-3f; p = p * r + 8.3334519073e-3f; p = p * r + 4.1665795894e-2f; p = p * r + 1.6666665459e-1f; p = p * r + 5.0000001201e-1f;
    p = p * r * r + r + 1.0f;
    return p * (v8) ((n + 127) << 23);
}
TARGET static void K(sigmoid)(const float *x, float *y, long n) {
    for (long i = 0; i < n; i += 8) { float in[8] = {0}, out[8]; const int whole = i + 8 <= n; if (!whole) memcpy(in, x + i, (size_t) (n - i) * 4); const v8 e = K(exp8)(-(whole ? LOAD(x + i) : LOAD(in))), r = 1.0f / (1.0f + e); if (whole) STORE(y + i, r); else { STORE(out, r); memcpy(y + i, out, (size_t) (n - i) * 4); } }
}
TARGET static void K(expo)(const float *x, float *y, long n) {
    for (long i = 0; i < n; i += 8) { float in[8] = {0}, out[8]; const int whole = i + 8 <= n; if (!whole) memcpy(in, x + i, (size_t) (n - i) * 4); const v8 r = K(exp8)(whole ? LOAD(x + i) : LOAD(in)); if (whole) STORE(y + i, r); else { STORE(out, r); memcpy(y + i, out, (size_t) (n - i) * 4); } }
}
TARGET static void K(tanh_)(const float *x, float *y, long n) {
    for (long i = 0; i < n; i += 8) { float in[8] = {0}, out[8]; const int whole = i + 8 <= n; if (!whole) memcpy(in, x + i, (size_t) (n - i) * 4); const v8 v = whole ? LOAD(x + i) : LOAD(in), e = K(exp8)(-2.0f * v), big = (1.0f - e) / (1.0f + e), s = v * v,
            small = v + v * s * (((((-5.70498872745e-3f * s + 2.06390887954e-2f) * s - 5.37397155531e-2f) * s + 1.33314422036e-1f) * s) - 3.33332819422e-1f), size = (v8) ((v8i) v & 0x7FFFFFFF);
        const v8i near = size < 0.625f; const v8 r = (v8) ((near & (v8i) small) | (~near & (v8i) big)); if (whole) STORE(y + i, r); else { STORE(out, r); memcpy(y + i, out, (size_t) (n - i) * 4); } }
}
// y = a op b, where b is one number (step 0) or as many as a.
#define TWO(name, expr) TARGET static void K(name)(const float *a, int sa, const float *b, int sb, float *y, long n) { \
    if (sa && sb) for (long i = 0; i < n; i++) { const float p = a[i], q = b[i]; y[i] = expr; } \
    else if (sa) { const float q = *b; for (long i = 0; i < n; i++) { const float p = a[i]; y[i] = expr; } } \
    else if (sb) { const float p = *a; for (long i = 0; i < n; i++) { const float q = b[i]; y[i] = expr; } } \
    else { const float p = *a, q = *b, r = expr; for (long i = 0; i < n; i++) y[i] = r; } }
TWO(add, p + q) TWO(sub, p - q) TWO(mul, p * q) TWO(div, p / q) TWO(max, p > q ? p : q) TWO(min, p < q ? p : q)
#undef TWO
TARGET static void K(line)(const float *x, float a, float b, float *y, long n) { for (long i = 0; i < n; i++) y[i] = x[i] * a + b; }
TARGET static void K(relu)(const float *x, float a, float *y, long n) { for (long i = 0; i < n; i++) y[i] = x[i] > 0 ? x[i] : x[i] * a; }
TARGET static void K(abs_)(const float *x, float *y, long n) { for (long i = 0; i < n; i++) y[i] = __builtin_fabsf(x[i]); }
TARGET static void K(root)(const float *x, float *y, long n) { for (long i = 0; i < n; i++) y[i] = __builtin_sqrtf(x[i]); }
// y[r][0..15] = bias + sum over t of a[r * as + t] * b[t * 16 + 0..15]: rows of a matrix product, of which the second factor lies in strips of 16 columns.
#define ROW(r) const float *a##r = a + r * as; v8 l##r = l, h##r = h;
#define STEP(r) { const float q = a##r[t]; const v8 s = {q, q, q, q, q, q, q, q}; l##r += s * p; h##r += s * o; }
#define DONE(r) STORE(y + r * ys, l##r); STORE(y + r * ys + 8, h##r);
TARGET static void K(strip)(const float *a, long as, const float *b, long terms, const float *bias, float *y, long ys, long rows) {
    const v8 l = bias ? LOAD(bias) : V(0), h = bias ? LOAD(bias + 8) : V(0);
    for (; rows >= 6; rows -= 6, a += 6 * as, y += 6 * ys) { ROW(0) ROW(1) ROW(2) ROW(3) ROW(4) ROW(5) for (long t = 0; t < terms; t++) { const v8 p = LOAD(b + 16 * t), o = LOAD(b + 16 * t + 8); STEP(0) STEP(1) STEP(2) STEP(3) STEP(4) STEP(5) } DONE(0) DONE(1) DONE(2) DONE(3) DONE(4) DONE(5) }
    for (; rows >= 2; rows -= 2, a += 2 * as, y += 2 * ys) { ROW(0) ROW(1) for (long t = 0; t < terms; t++) { const v8 p = LOAD(b + 16 * t), o = LOAD(b + 16 * t + 8); STEP(0) STEP(1) } DONE(0) DONE(1) }
    if (rows) { ROW(0) for (long t = 0; t < terms; t++) { const v8 p = LOAD(b + 16 * t), o = LOAD(b + 16 * t + 8); STEP(0) } DONE(0) }
}
#undef ROW
#undef STEP
#undef DONE
// e^(scale * x) / their sum, in place. Up to 7 numbers behind the last one are used as well.
TARGET static void K(soft)(float *x, float scale, long n) {
    float top = -INFINITY; for (long i = 0; i < n; i++) top = x[i] > top ? x[i] : top; if (scale < 0) { top = INFINITY; for (long i = 0; i < n; i++) top = x[i] < top ? x[i] : top; }
    for (long i = n; i & 7; i++) x[i] = -INFINITY * (scale < 0 ? -1 : 1); const v8 t = V(top), s = V(scale); v8 sum = V(0); for (long i = 0; i < n; i += 8) { const v8 e = K(exp8)((LOAD(x + i) - t) * s); STORE(x + i, e); sum += e; }
    const float all = sum[0] + sum[1] + sum[2] + sum[3] + (sum[4] + sum[5] + sum[6] + sum[7]); const v8 r = V(1.0f / all); for (long i = 0; i < n; i += 8) STORE(x + i, LOAD(x + i) * r);
}
// Pairs of numbers turned by an angle: y = x * c + (-x1, x0, -x3, x2, ...) * s
TARGET static void K(turn)(const float *x, const float *c, const float *s, float *y, long n) {
    const v8 sign = {-1, 1, -1, 1, -1, 1, -1, 1}; long i = 0; for (; i + 8 <= n; i += 8) { const v8 v = LOAD(x + i); STORE(y + i, v * LOAD(c + i) + SWAPPED(v) * sign * LOAD(s + i)); }
    for (; i + 1 < n; i += 2) { const float a = x[i], b = x[i + 1]; y[i] = a * c[i] - b * s[i]; y[i + 1] = b * c[i + 1] + a * s[i + 1]; }
}
TARGET static void K(more)(const float *x, float a, float *y, long n) { for (long i = 0; i < n; i++) y[i] += x[i] * a; }
TARGET static double K(sum)(const float *x, long n) { double all = 0; while (n > 0) { const long m = n < 4096 ? n : 4096; v8 a = V(0); long i = 0; for (; i + 8 <= m; i += 8) a += LOAD(x + i); float s = a[0] + a[1] + a[2] + a[3] + (a[4] + a[5] + a[6] + a[7]); for (; i < m; i++) s += x[i]; all += s; x += m; n -= m; } return all; }
// x * (the normal distribution's integral up to x); the integral about 1e-7 of it wrong at most (Chebyshev, after Numerical Recipes' erfcc).
TARGET static void K(gelu)(const float *x, float *y, long n) {
    for (long i = 0; i < n; i += 8) { float in[8] = {0}, out[8]; const int whole = i + 8 <= n; if (!whole) memcpy(in, x + i, (size_t) (n - i) * 4); const v8 v = whole ? LOAD(x + i) : LOAD(in), z = (v8) ((v8i) v & 0x7FFFFFFF) * 0.70710678118f, t = 1.0f / (1.0f + 0.5f * z);
        v8 p = V(0.17087277f); p = p * t - 0.82215223f; p = p * t + 1.48851587f; p = p * t - 1.13520398f; p = p * t + 0.27886807f; p = p * t - 0.18628806f; p = p * t + 0.09678418f; p = p * t + 0.37409196f; p = p * t + 1.00002368f; p = p * t - 1.26551223f;
        const v8 half = 0.5f * t * K(exp8)(p - z * z); const v8i below = v < 0.0f; const v8 r = v * (v8) ((below & (v8i) half) | (~below & (v8i) (1.0f - half))); if (whole) STORE(y + i, r); else { STORE(out, r); memcpy(y + i, out, (size_t) (n - i) * 4); } }
}
static const kernels K(all) = {K(sums), K(dot), K(sigmoid), K(expo), K(tanh_), {K(add), K(sub), K(mul), K(div), K(max), K(min)}, K(line), K(relu), K(abs_), K(root), K(gelu), K(strip), K(soft), K(more), K(turn), K(sum)};
#undef TARGET
#undef K
