// LogicBridge: FLAC (see lb_flac.h). Everything read is checked against the packet's end: files come from anywhere.
#include "lb_flac.h"
#include <stdlib.h>
#include <string.h>
typedef struct { const uint8_t *p; int64_t n, at; int bad; } Bits; // at: in bits
static uint32_t get(Bits *b, unsigned k) { // up to 32
    uint64_t v = 0; if (!k) return 0; if (b->at + k > b->n * 8) { b->bad = 1; return 0; }
    int64_t o = b->at >> 3; unsigned skip = (unsigned) (b->at & 7), need = (skip + k + 7) / 8; for (unsigned i = 0; i < need; i++) v = v << 8 | b->p[o + i];
    b->at += k; v >>= need * 8 - skip - k; return (uint32_t) (k == 32 ? v & 0xffffffff : v & ((1ull << k) - 1));
}
static int64_t sget(Bits *b, unsigned k) { // signed, up to 33
    if (!k) return 0; if (k <= 32) { uint32_t v = get(b, k); return k == 32 ? (int32_t) v : (int64_t) ((int32_t) (v << (32 - k)) >> (32 - k)); }
    int64_t hi = get(b, 1) ? -1 : 0; return hi * (1ll << 32) + get(b, 32);
}
static uint32_t zeros(Bits *b) {
    uint32_t n = 0; for (;;) {
        if (b->at >= b->n * 8) { b->bad = 1; return 0; } uint8_t v = (uint8_t) (b->p[b->at >> 3] << (b->at & 7)); unsigned left = 8 - (unsigned) (b->at & 7);
        if (v) { unsigned z = (unsigned) __builtin_clz((uint32_t) v << 24); b->at += z + 1; return n + z; } n += left; b->at += left;
    }
}
static uint8_t sum8(const uint8_t *p, int64_t n) { uint8_t c = 0; while (n--) { c ^= *p++; for (int i = 0; i < 8; i++) c = (uint8_t) (c << 1 ^ (c & 0x80 ? 7 : 0)); } return c; }
uint32_t LBFlacSum(const uint8_t *p, int64_t n) {
    static uint16_t t[256]; static int made; if (!made) { for (int i = 0; i < 256; i++) { uint16_t c = (uint16_t) (i << 8); for (int k = 0; k < 8; k++) c = (uint16_t) (c << 1 ^ (c & 0x8000 ? 0x8005 : 0)); t[i] = c; } __sync_synchronize(); made = 1; }
    uint16_t c = 0; while (n--) c = (uint16_t) (c << 8 ^ t[c >> 8 ^ *p++]); return c;
}
int LBFlacHeader(const uint8_t *p, int64_t n, LBFlacHead *h, int *counted) {
    if (n < 6 || p[0] != 0xff || (p[1] & 0xfe) != 0xf8) return 0;
    unsigned size = p[2] >> 4, rate = p[2] & 15, ch = p[3] >> 4, bits = p[3] >> 1 & 7; if (!size || rate == 15 || ch > 10 || bits == 3 || p[3] & 1) return 0;
    if (counted) *counted = !(p[1] & 1); int64_t o = 4, v; unsigned lead = p[4], more = lead < 0x80 ? 0 : lead < 0xc0 ? 9 : lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : lead < 0xf8 ? 3 : lead < 0xfc ? 4 : lead < 0xfe ? 5 : lead == 0xfe ? 6 : 9;
    if (more == 9 || n < 4 + 1 + more + 5) return 0; v = more ? lead & (0x3f >> more) : lead; for (o++; more; more--, o++) { if ((p[o] & 0xc0) != 0x80) return 0; v = v << 6 | (p[o] & 0x3f); }
    static const uint32_t rates[] = {0, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000}; static const uint8_t widths[] = {0, 8, 12, 0, 16, 20, 24, 32};
    h->at = v; h->frames = size == 1 ? 192 : size < 6 ? 576u << (size - 2) : size == 6 ? p[o] + 1u : size == 7 ? (uint32_t) (p[o] << 8 | p[o + 1]) + 1 : 256u << (size - 8); o += size == 6 ? 1 : size == 7 ? 2 : 0;
    h->rate = rate < 12 ? rates[rate] : rate == 12 ? p[o] * 1000u : (uint32_t) (p[o] << 8 | p[o + 1]) * (rate == 14 ? 10 : 1); o += rate == 12 ? 1 : rate > 12 ? 2 : 0;
    h->channels = ch < 8 ? ch + 1 : 2; h->mode = ch < 8 ? 0 : ch - 7; h->bits = widths[bits]; h->head = (uint32_t) o + 1; return o < n && sum8(p, o) == p[o];
}
static int residual(Bits *b, int64_t *x, uint32_t n, uint32_t order) {
    uint32_t kind = get(b, 2), parts = 1u << get(b, 4), wide = kind ? 5 : 4, i = order; if (kind > 1 || n % parts || n / parts < order) return 0;
    for (uint32_t p = 0; p < parts; p++) {
        uint32_t k = get(b, wide), end = n / parts * (p + 1); if (b->bad) return 0;
        if (k == (kind ? 31 : 15)) { uint32_t w = get(b, 5); for (; i < end; i++) x[i] = sget(b, w); }
        else for (; i < end; i++) { uint32_t q = zeros(b); if (b->bad) return 0; uint64_t u = (uint64_t) q << k | get(b, k); x[i] = (int64_t) (u >> 1) ^ -(int64_t) (u & 1); }
        if (b->bad) return 0;
    }
    return 1;
}
static int subframe(Bits *b, int64_t *x, uint32_t n, uint32_t bits) {
    if (get(b, 1)) return 0; uint32_t kind = get(b, 6), waste = 0; if (get(b, 1)) waste = zeros(b) + 1; if (b->bad || waste >= bits) return 0; bits -= waste;
    if (kind == 0) { int64_t v = sget(b, bits); for (uint32_t i = 0; i < n; i++) x[i] = v; }
    else if (kind == 1) for (uint32_t i = 0; i < n; i++) x[i] = sget(b, bits);
    else if (kind >= 8 && kind <= 12) {
        uint32_t o = kind - 8; if (o > n) return 0; for (uint32_t i = 0; i < o; i++) x[i] = sget(b, bits); if (!residual(b, x, n, o)) return 0;
        for (uint32_t i = o; i < n; i++) x[i] += o == 0 ? 0 : o == 1 ? x[i - 1] : o == 2 ? 2 * x[i - 1] - x[i - 2] : o == 3 ? 3 * x[i - 1] - 3 * x[i - 2] + x[i - 3] : 4 * x[i - 1] - 6 * x[i - 2] + 4 * x[i - 3] - x[i - 4];
    } else if (kind >= 32) {
        uint32_t o = kind - 31; if (o > n) return 0; for (uint32_t i = 0; i < o; i++) x[i] = sget(b, bits); uint32_t w = get(b, 4) + 1; int64_t shift = sget(b, 5), c[32]; if (w == 16 || shift < 0) return 0;
        for (uint32_t i = 0; i < o; i++) c[i] = sget(b, w); if (!residual(b, x, n, o)) return 0;
        for (uint32_t i = o; i < n; i++) { uint64_t s = 0; for (uint32_t k = 0; k < o; k++) s += (uint64_t) c[k] * (uint64_t) x[i - 1 - k]; x[i] = (int64_t) ((uint64_t) x[i] + (uint64_t) ((int64_t) s >> shift)); }
    } else return 0;
    if (waste) for (uint32_t i = 0; i < n; i++) x[i] = (int64_t) ((uint64_t) x[i] << waste); return !b->bad;
}
int LBFlacDecode(const uint8_t *p, int64_t n, uint32_t streamBits, uint32_t streamChannels, int32_t *to, uint32_t room, uint32_t *width) {
    LBFlacHead h; if (!LBFlacHeader(p, n, &h, NULL) || h.frames > room || h.channels != streamChannels) return -1;
    uint32_t bits = h.bits ? h.bits : streamBits; if (bits < 4 || bits > 32) return -1; int64_t *x = malloc(sizeof(int64_t) * h.frames * h.channels); if (!x) return -1;
    Bits b = {p, n, h.head * 8ll, 0}; int ok = 1; for (uint32_t c = 0; c < h.channels && ok; c++) ok = subframe(&b, x + (size_t) c * h.frames, h.frames, bits + ((h.mode == 1 && c == 1) || (h.mode == 2 && c == 0) || (h.mode == 3 && c == 1)));
    int64_t *l = x, *r = x + h.frames; if (ok && h.mode) for (uint32_t i = 0; i < h.frames; i++) {
        if (h.mode == 1) r[i] = l[i] - r[i]; else if (h.mode == 2) l[i] += r[i]; else { int64_t m = (int64_t) ((uint64_t) l[i] << 1) | (r[i] & 1), s = r[i]; l[i] = (m + s) >> 1; r[i] = (m - s) >> 1; }
    }
    if (ok) for (uint32_t c = 0; c < h.channels; c++) for (uint32_t i = 0; i < h.frames; i++) to[(size_t) i * h.channels + c] = (int32_t) x[(size_t) c * h.frames + i];
    free(x); if (width) *width = bits; return ok ? (int) h.frames : -1;
}
