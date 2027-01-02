// LogicBridge: the blur of a shadow (part of drawing_state.m and fast_render.m).
// ---- blurring one byte per pixel; what is outside counts as nothing ----
static void blurRows(const float *in, float *out, long w, long h, const float *kernel, long reach) { // (and turns rows into columns)
    for (long y = 0; y < h; y++) {
        const float *line = in + y * w;
        for (long x = 0; x < w; x++) {
            long from = x < reach ? -x : -reach, to = w - 1 - x < reach ? w - 1 - x : reach;
            float sum = 0;
            for (long i = from; i <= to; i++) sum += line[x + i] * kernel[i < 0 ? -i : i];
            out[x * h + y] = sum;
        }
    }
}
static void boxRows(const float *in, float *out, long w, long h, long size, long left) {
    const float part = 1.0f / (float) size;
    for (long y = 0; y < h; y++) {
        const float *line = in + y * w;
        double sum = 0;
        for (long x = 0; x < size - 1 - left && x < w; x++) sum += line[x];
        for (long x = 0; x < w; x++) {
            long enters = x + size - 1 - left, leaves = x - 1 - left;
            if (enters < w) sum += line[enters];
            if (leaves >= 0) sum -= line[leaves];
            out[x * h + y] = (float) sum * part;
        }
    }
}
static long reachOf(double deviation) { return deviation <= 0.01 ? 0 : (long) ceil(deviation * 3) + 1; }
static void blur(float *a, float *b, long w, long h, double deviation) { // a to a
    if (deviation <= 0.01) return;
    if (deviation < 4) {
        float kernel[16]; long reach = (long) ceil(deviation * 3); double sum = 0;
        for (long i = 0; i <= reach; i++) sum += (kernel[i] = (float) exp(-(double) (i * i) / (2 * deviation * deviation))) * (i ? 2 : 1);
        for (long i = 0; i <= reach; i++) kernel[i] /= (float) sum;
        blurRows(a, b, w, h, kernel, reach);
        blurRows(b, a, h, w, kernel, reach);
        return;
    }
    long size = (long) floor(deviation * 3 * sqrt(2 * M_PI) / 4 + .5); // three boxes come close to the bell
    for (int pass = 0; pass < 2; pass++) { // across, then down
        long x = pass ? h : w, y = pass ? w : h;
        float *from = a, *to = b;
        // (each box turns the picture: three of them and it is turned, the next three turn it back)
        for (int i = 0; i < 3; i++) {
            long box = (size & 1) ? size : i == 2 ? size + 1 : size, left = (size & 1) ? size / 2 : i == 0 ? size / 2 : i == 1 ? size / 2 - 1 : size / 2;
            boxRows(from, to, x, y, box, left);
            if (i < 2) { // back into its rows
                for (long r = 0; r < y; r++) for (long c = 0; c < x; c++) from[r * x + c] = to[c * y + r];
            }
        }
        float *t = a; a = b; b = t;
    }
}
