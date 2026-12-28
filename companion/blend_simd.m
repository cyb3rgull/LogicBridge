// LogicBridge (R559): Onyx2D's three blenders of a span, one pixel at a time there, four at a time here (SSE2). The same pixels, to the bit: where a colour of a source is
// larger than its alpha allows (the plain version carries into its neighbour then) four pixels go the plain way.
// LB_NO_SIMD_BLEND=1: off. LB_VERIFY_BLEND=1: random spans are compared at the start.
#include <dlfcn.h>
#include <emmintrin.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static inline uint32_t mul8x2(uint32_t pair, uint32_t alpha) {
    pair &= 0x00FF00FF;
    const uint32_t i = alpha * pair + 0x800080;
    return (i + ((i >> 8) & 0x00FF00FF)) >> 8 & 0x00FF00FF;
}
static inline uint32_t mix(uint32_t srb, uint32_t sag, uint32_t d, uint32_t coverage) {
    const uint32_t rest = 256 - coverage;
    sag = ((sag * coverage) >> 8) & 0x00FF00FF;
    srb = ((srb * coverage) >> 8) & 0x00FF00FF;
    const uint32_t dag = ((((d >> 8) & 0x00FF00FF) * rest) >> 8) & 0x00FF00FF, drb = (((d & 0x00FF00FF) * rest) >> 8) & 0x00FF00FF;
#define LEAST(a, b) ((a) < (b) ? (a) : (b))
    const uint32_t a = LEAST(sag + dag, 0x00FF0000) >> 16, g = LEAST((sag + dag) & 0xFFFF, 255), r = LEAST(srb + drb, 0x00FF0000) >> 16, b = LEAST((srb + drb) & 0xFFFF, 255);
    return a << 24 | r << 16 | g << 8 | b;
}
static inline uint32_t overOne(uint32_t s, uint32_t d, uint32_t coverage) {
    const uint32_t alpha = s >> 24, keep = 255 - alpha;
    if (coverage == 256) {
        if (alpha == 255) return s;
        if (alpha == 0) return d;
        return (((s >> 8) & 0x00FF00FF) + mul8x2(d >> 8, keep)) << 8 | ((s & 0x00FF00FF) + mul8x2(d, keep));
    }
    return mix((s & 0x00FF00FF) + mul8x2(d, keep), ((s >> 8) & 0x00FF00FF) + mul8x2(d >> 8, keep), d, coverage);
}
static void plainOver(const uint32_t *src, uint32_t *dst, unsigned coverage, int length) {
#pragma clang loop vectorize(disable) unroll(disable)
    for (int i = 0; i < length; i++) dst[i] = overOne(src[i], dst[i], coverage);
}
static void over(const uint32_t *src, uint32_t *dst, unsigned coverage, int length) {
    const __m128i zero = _mm_setzero_si128(), full = _mm_set1_epi16(255), half = _mm_set1_epi16(128), opaque = _mm_set1_epi32((int) 0xFF000000u);
    const __m128i some = _mm_set1_epi16((short) coverage), rest = _mm_set1_epi16((short) (256 - coverage));
    int i = 0;
    for (; i + 4 <= length; i += 4) {
        const __m128i s = _mm_loadu_si128((const __m128i *) (src + i)), alphas = _mm_and_si128(s, opaque);
        if (coverage == 256) {
            if (_mm_movemask_epi8(_mm_cmpeq_epi32(alphas, opaque)) == 0xFFFF) { _mm_storeu_si128((__m128i *) (dst + i), s); continue; }
            if (_mm_movemask_epi8(_mm_cmpeq_epi32(alphas, zero)) == 0xFFFF) continue;
        }
        const __m128i d = _mm_loadu_si128((const __m128i *) (dst + i));
        const __m128i sl = _mm_unpacklo_epi8(s, zero), sh = _mm_unpackhi_epi8(s, zero), dl = _mm_unpacklo_epi8(d, zero), dh = _mm_unpackhi_epi8(d, zero);
        const __m128i kl = _mm_sub_epi16(full, _mm_shufflehi_epi16(_mm_shufflelo_epi16(sl, 0xFF), 0xFF)), kh = _mm_sub_epi16(full, _mm_shufflehi_epi16(_mm_shufflelo_epi16(sh, 0xFF), 0xFF));
        __m128i l = _mm_add_epi16(_mm_mullo_epi16(dl, kl), half), h = _mm_add_epi16(_mm_mullo_epi16(dh, kh), half);
        l = _mm_add_epi16(_mm_srli_epi16(_mm_add_epi16(l, _mm_srli_epi16(l, 8)), 8), sl);
        h = _mm_add_epi16(_mm_srli_epi16(_mm_add_epi16(h, _mm_srli_epi16(h, 8)), 8), sh);
        if (_mm_movemask_epi8(_mm_cmpgt_epi16(_mm_or_si128(l, h), full)) != 0) { plainOver(src + i, dst + i, coverage, 4); continue; }
        if (coverage == 256) {
            const __m128i none = _mm_cmpeq_epi32(alphas, zero), made = _mm_packus_epi16(l, h);
            _mm_storeu_si128((__m128i *) (dst + i), _mm_or_si128(_mm_and_si128(none, d), _mm_andnot_si128(none, made)));
        } else {
            l = _mm_add_epi16(_mm_srli_epi16(_mm_mullo_epi16(l, some), 8), _mm_srli_epi16(_mm_mullo_epi16(dl, rest), 8));
            h = _mm_add_epi16(_mm_srli_epi16(_mm_mullo_epi16(h, some), 8), _mm_srli_epi16(_mm_mullo_epi16(dh, rest), 8));
            _mm_storeu_si128((__m128i *) (dst + i), _mm_packus_epi16(l, h));
        }
    }
    for (; i < length; i++) dst[i] = overOne(src[i], dst[i], coverage);
}
static void copySpan(const uint32_t *src, uint32_t *dst, unsigned coverage, int length) {
    if (length <= 0) return;
    if (coverage == 256) { memmove(dst, src, (size_t) length * 4); return; }
    const __m128i zero = _mm_setzero_si128(), some = _mm_set1_epi16((short) coverage), rest = _mm_set1_epi16((short) (256 - coverage));
    int i = 0;
    for (; i + 4 <= length; i += 4) {
        const __m128i s = _mm_loadu_si128((const __m128i *) (src + i)), d = _mm_loadu_si128((const __m128i *) (dst + i));
#define HALF(unpack) _mm_add_epi16(_mm_srli_epi16(_mm_mullo_epi16(unpack(s, zero), some), 8), _mm_srli_epi16(_mm_mullo_epi16(unpack(d, zero), rest), 8))
        _mm_storeu_si128((__m128i *) (dst + i), _mm_packus_epi16(HALF(_mm_unpacklo_epi8), HALF(_mm_unpackhi_epi8)));
    }
    for (; i < length; i++) dst[i] = mix(src[i] & 0x00FF00FF, (src[i] >> 8) & 0x00FF00FF, dst[i], coverage);
}
static void copySolid(uint32_t source, uint32_t *dst, unsigned coverage, int length) {
    int i = 0;
    if (coverage == 256) {
        const __m128i s = _mm_set1_epi32((int) source);
        for (; i + 4 <= length; i += 4) _mm_storeu_si128((__m128i *) (dst + i), s);
        for (; i < length; i++) dst[i] = source;
        return;
    }
    const __m128i zero = _mm_setzero_si128(), rest = _mm_set1_epi16((short) (256 - coverage));
    const __m128i s = _mm_srli_epi16(_mm_mullo_epi16(_mm_unpacklo_epi8(_mm_set1_epi32((int) source), zero), _mm_set1_epi16((short) coverage)), 8);
    for (; i + 4 <= length; i += 4) {
        const __m128i d = _mm_loadu_si128((const __m128i *) (dst + i));
        _mm_storeu_si128((__m128i *) (dst + i), _mm_packus_epi16(_mm_add_epi16(s, _mm_srli_epi16(_mm_mullo_epi16(_mm_unpacklo_epi8(d, zero), rest), 8)),
                                                               _mm_add_epi16(s, _mm_srli_epi16(_mm_mullo_epi16(_mm_unpackhi_epi8(d, zero), rest), 8))));
    }
    for (; i < length; i++) dst[i] = mix(source & 0x00FF00FF, (source >> 8) & 0x00FF00FF, dst[i], coverage);
}
static int same(const char *name, void *theirs, void *ours, int solid) {
    enum { kLength = 23 };
    uint32_t src[kLength], a[kLength], b[kLength];
    unsigned seed = 1;
    for (int round = 0; round < 20000; round++) {
        const unsigned coverage = round % 5 == 0 ? 256 : (unsigned) rand_r(&seed) % 257;
        for (int i = 0; i < kLength; i++) {
            const int kind = rand_r(&seed) % 6;
            uint32_t alpha = kind == 0 ? 0 : kind == 1 ? 255 : (uint32_t) rand_r(&seed) & 255, s = alpha << 24;
            for (int k = 0; k < 3; k++) s |= (kind == 2 && round % 3 == 0 ? (uint32_t) rand_r(&seed) & 255 : alpha ? (uint32_t) rand_r(&seed) % (alpha + 1) : 0) << (8 * k);
            src[i] = s; a[i] = b[i] = (uint32_t) rand_r(&seed) << 16 ^ (uint32_t) rand_r(&seed);
        }
        const int length = rand_r(&seed) % (kLength + 1);
        if (solid) { ((void (*)(uint32_t, uint32_t *, unsigned, int)) theirs)(src[0], a, coverage, length); ((void (*)(uint32_t, uint32_t *, unsigned, int)) ours)(src[0], b, coverage, length); }
        else { ((void (*)(const uint32_t *, uint32_t *, unsigned, int)) theirs)(src, a, coverage, length); ((void (*)(const uint32_t *, uint32_t *, unsigned, int)) ours)(src, b, coverage, length); }
        for (int i = 0; i < kLength; i++) if (a[i] != b[i]) {
            fprintf(stderr, "LB_BLEND %s differs: round %d pixel %d of %d coverage %u source %08x: %08x, here %08x\n", name, round, i, length, coverage, solid ? src[0] : src[i], a[i], b[i]);
            return 0;
        }
    }
    fprintf(stderr, "LB_BLEND %s: 20000 spans the same\n", name);
    return 1;
}
__attribute__((constructor)) static void LBInstallBlend(void) {
    if (getenv("LB_NO_SIMD_BLEND") != NULL) return;
    const struct { const char *name; void *with; int solid; } all[] = {
        {"O2argb8u_sover_by_coverage", (void *) over, 0}, {"O2argb8u_copy_by_coverage", (void *) copySpan, 0}, {"O2argb8u_copy_solid_by_coverage", (void *) copySolid, 1}};
    for (int i = 0; i < 3; i++) {
        unsigned char *at = (unsigned char *) dlsym(RTLD_DEFAULT, all[i].name);
        if (at == NULL || at[0] != 0x55) { fprintf(stderr, "LB_BLEND %s not found\n", all[i].name); continue; } // (push rbp: a plain function start)
        if (getenv("LB_VERIFY_BLEND") != NULL && !same(all[i].name, at, all[i].with, all[i].solid)) continue;
        const uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) at & ~(page - 1), to = ((uintptr_t) at + 12 + page - 1) & ~(page - 1);
        if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE | PROT_EXEC) != 0) continue;
        const uint64_t target = (uint64_t) (uintptr_t) all[i].with;
        at[0] = 0x48; at[1] = 0xb8; memcpy(at + 2, &target, 8); at[10] = 0xff; at[11] = 0xe0; // mov rax, target; jmp rax
        mprotect((void *) from, to - from, PROT_READ | PROT_EXEC);
    }
}
