// LogicBridge: see lb_samples.h
#include "lb_samples.h"
// ---- samples of any linear format
static double scaleOf(const LBStream *f, uint32_t width) {
    if (f->flags & 1) return 1; uint32_t fraction = f->flags >> 7 & 0x3f; if (fraction) return ldexp(1, (int) fraction);
    return ldexp(1, (int) ((f->flags & 0x10 || f->bits > width * 8 || !f->bits ? width * 8 : f->bits) - 1)); // (aligned high: the whole container)
}
static double ulaw(uint8_t u) { u = (uint8_t) ~u; int t = ((u & 15) << 3) + 0x84; t <<= (u & 0x70) >> 4; return (u & 0x80 ? 0x84 - t : t - 0x84) / 32768.0; }
static double alaw(uint8_t a) { a ^= 0x55; int t = (a & 15) << 4, s = (a & 0x70) >> 4; t += s == 0 ? 8 : 0x108; if (s > 1) t <<= s - 1; return (a & 0x80 ? t : -t) / 32768.0; }
void LBUnpack(const LBStream *f, const uint8_t *p, size_t step, double *to, size_t stride, uint32_t n) {
    uint32_t w = f->flags & 0x20 ? f->bpf : f->bpf / f->channels, big = f->flags & 2; double k = 1 / scaleOf(f, w);
    if (f->format == 'ulaw' || f->format == 'alaw') { for (; n--; p += step, to += stride) *to = f->format == 'ulaw' ? ulaw(*p) : alaw(*p); return; }
    for (; n--; p += step, to += stride) switch (w) {
        case 1: *to = f->flags & 4 ? (int8_t) *p * k : (*p - 128) / 128.0; break;
        case 2: *to = (int16_t) (big ? be16(p) : le16(p)) * k; break;
        case 3: *to = (big ? (int32_t) ((uint32_t) p[0] << 24 | p[1] << 16 | p[2] << 8) : (int32_t) ((uint32_t) p[2] << 24 | p[1] << 16 | p[0] << 8)) / 256 * k; break;
        case 4: { uint32_t v = big ? be32(p) : le32(p); if (f->flags & 1) { float x; memcpy(&x, &v, 4); *to = x; } else *to = (int32_t) v * k; break; }
        default: { uint64_t v = big ? be64(p) : le64(p); memcpy(to, &v, 8); }
    }
}
void LBPack(const LBStream *f, uint8_t *p, size_t step, const double *from, size_t stride, uint32_t n) {
    uint32_t w = f->flags & 0x20 ? f->bpf : f->bpf / f->channels, big = f->flags & 2; double k = scaleOf(f, w), top = f->flags >> 7 & 0x3f && !(f->flags & 1) ? ldexp(1, (int) w * 8 - 1) - 1 : k - 1;
    for (; n--; p += step, from += stride) {
        if (f->flags & 1) {
            if (w == 4) { float x = (float) *from; uint32_t v; memcpy(&v, &x, 4); if (big) pb32(p, v); else pl32(p, v); } else { uint64_t v; memcpy(&v, from, 8); if (big) pb64(p, v); else pl64(p, v); }
            continue;
        }
        if (w == 1 && !(f->flags & 4)) { double x = floor(*from * 128 + 128.5); *p = (uint8_t) (x < 0 ? 0 : x > 255 ? 255 : x); continue; }
        double x = floor(*from * k + 0.5); int32_t v = x >= top ? (int32_t) top : x <= -top - 1 ? (int32_t) (-top - 1) : x == x ? (int32_t) x : 0;
        if (w == 1) *p = (uint8_t) v; else if (w == 2) { if (big) pb16(p, (uint32_t) v); else pl16(p, (uint32_t) v); }
        else if (w == 3) { uint32_t u = (uint32_t) v; p[big ? 0 : 2] = (uint8_t) (u >> 16); p[1] = (uint8_t) (u >> 8); p[big ? 2 : 0] = (uint8_t) u; }
        else if (big) pb32(p, (uint32_t) v); else pl32(p, (uint32_t) v);
    }
}
int LBLinearFormat(const LBStream *f) {
    if (!pcm(f) || !f->channels || f->channels > 64 || !f->bpf || !(f->rate > 0)) return 0;
    uint32_t w = f->flags & 0x20 ? f->bpf : f->bpf / f->channels; return (f->flags & 0x20 || f->bpf % f->channels == 0) && (f->flags & 1 ? w == 4 || w == 8 : w >= 1 && w <= 4);
}
int LBListFits(const LBStream *f, const LBList *l) { return l && l->count == (f->flags & 0x20 ? f->channels : 1); }
void LBListToWide(const LBStream *f, const LBList *l, uint32_t from, double *to, uint32_t n) { // interleaved
    uint32_t planar = f->flags & 0x20, w = planar ? f->bpf : f->bpf / f->channels;
    for (uint32_t c = 0; c < f->channels; c++) LBUnpack(f, (const uint8_t *) l->buffers[planar ? c : 0].data + (size_t) from * f->bpf + (planar ? 0 : c * w), f->bpf, to + c, f->channels, n);
}
void LBWideToList(const LBStream *f, LBList *l, uint32_t at, const double *from, uint32_t n) {
    uint32_t planar = f->flags & 0x20, w = planar ? f->bpf : f->bpf / f->channels;
    for (uint32_t c = 0; c < f->channels; c++) { uint8_t *p = l->buffers[planar ? c : 0].data; if (p) LBPack(f, p + (size_t) at * f->bpf + (planar ? 0 : c * w), f->bpf, from + c, f->channels, n); }
}
void LBRemap(const double *from, uint32_t a, double *to, uint32_t b, uint32_t n) { // one channel goes to all; otherwise in order, the rest is silent
    for (uint32_t i = 0; i < n; i++, from += a, to += b) for (uint32_t c = 0; c < b; c++) to[c] = c < a ? from[c] : a == 1 && c < 2 ? from[0] : 0;
}

int LBListHolds(const LBStream *f, const LBList *l, uint32_t frames) {
    if (!LBListFits(f, l)) return 0; for (uint32_t i = 0; i < l->count; i++) if (!l->buffers[i].data || l->buffers[i].bytes / f->bpf < frames) return 0; return 1;
}
