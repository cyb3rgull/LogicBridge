// LogicBridge: AudioConverter. Float32 to float32 is lb_converter.h's (LBPcm…: rate, channels, its clock). Around it: linear PCM of any kind on either
// side, and the compressed formats (lb_codec.h, lb_flac.h): packets in, sound out, or sound in, packets out.
#include "lb_audiofile.h"
#include "lb_codec.h"
#include "lb_flac.h"
#include "lb_samples.h"
typedef struct LBPcm LBPcm; typedef struct AC AC;
typedef OSStatus (*Feed)(AC *, uint32_t *, LBList *, LBPacket **, void *); typedef OSStatus (*PcmFeed)(LBPcm *, uint32_t *, LBList *, LBPacket **, void *);
OSStatus LBPcmNew(const LBStream *, const LBStream *, LBPcm **); OSStatus LBPcmDispose(LBPcm *); OSStatus LBPcmReset(LBPcm *); OSStatus LBPcmGetPropertyInfo(LBPcm *, uint32_t, uint32_t *, unsigned char *);
OSStatus LBPcmSetProperty(LBPcm *, uint32_t, uint32_t, const void *); OSStatus LBPcmGetProperty(LBPcm *, uint32_t, uint32_t *, void *); OSStatus LBPcmFillComplexBuffer(LBPcm *, PcmFeed, void *, uint32_t *, LBList *, void *);
enum { kPriming = 2112 }; // frames of silence before what AAC packets hold: as many as Core Audio's encoder has, which players take for granted
enum { kACFormat = 'fmt?', kACProperty = 'prop', kACSize = '!siz', kACInput = 'insz', kACOutput = 'otsz', kACInternal = 'what', kFrames = 4096 };
struct AC {
    uint32_t magic; LBStream in, out; LBPcm *pcm;          // pcm alone where both sides are float32
    int simple, trace, eof, drained; uint32_t decode, encode; // the codec's kind
    void *codec; uint8_t *cookie; uint32_t cookieSize, bitrate, quality, strategy, depth; int32_t prime[2];
    Feed feed; void *user; OSStatus status;
    uint8_t *raw; uint32_t rawRoom, given, givenAt; LBPacket *desc; LBList *list; uint8_t *hold; uint32_t holdRoom, held; // compressed input: a feed's packets
    float *sound; uint32_t soundRoom, soundHave, soundAt; double *wide; uint32_t wideRoom; int32_t *whole;                 // decoded or converted input, interleaved
    uint8_t *packet; uint32_t packetRoom, packetSize; int packetFull; uint64_t fed; double firstRate;                       // compressed output
};
static int isPCM(const LBStream *f) { return LBLinearFormat(f); }
static LBStream floats(double rate, uint32_t channels) { return linear(rate, channels, 32, 9); }
static int plainFloat(const LBStream *f) { unsigned b = f->flags & 0x20 ? 4 : 4 * f->channels; return pcm(f) && f->channels <= 32 && f->bits == 32 && (f->flags & ~0x60u) == 9 && f->fpp == 1 && f->bpf == b && f->bpp == b; }
static uint32_t packetFrames(const LBStream *f) { return f->fpp ? f->fpp : f->format == 'alac' || f->format == 'flac' ? 4096 : f->format == '.mp3' ? 1152 : 1024; }
static const uint32_t kAACRates[] = {96000, 128000, 160000, 192000};

OSStatus AudioConverterDispose(AC *c);
EXPORT OSStatus AudioConverterNew(const LBStream *in, const LBStream *out, AC **result) {
    if (!in || !out || !result) return -50; *result = NULL; int trace = getenv("LB_TRACE_CONVERTER") != NULL; char a[5] = {0}, b[5] = {0}; pb32(a, in->format); pb32(b, out->format);
    if (trace) fprintf(stderr, "LB_CONVERTER %s %.0f Hz %u ch %u bit %x -> %s %.0f Hz %u ch %u bit %x, %u frames\n", a, in->rate, in->channels, in->bits, in->flags, b, out->rate, out->channels, out->bits, out->flags, out->fpp);
    AC *c = calloc(1, sizeof *c); if (!c) return -108; c->magic = 'LBac'; c->in = *in; c->out = *out; c->trace = trace; c->quality = 96; OSStatus e = 0;
    if (plainFloat(in) && plainFloat(out)) { c->simple = 1; e = LBPcmNew(in, out, &c->pcm); }
    else {
        if (!isPCM(in) && !(c->decode = LBCodecKind(in->format))) e = kACFormat; if (!isPCM(out) && !(c->encode = LBCodecKind(out->format))) e = kACFormat;
        if (c->encode == '.mp3' || c->encode == 'flac') e = kACFormat; // (macOS has no encoder for MP3 either)
        if (!e && (!in->channels || in->channels > 32 || !(in->rate > 0))) e = kACFormat; if (!c->out.channels) c->out.channels = in->channels; if (!(c->out.rate > 0)) c->out.rate = in->rate; if (c->out.channels > 32) e = kACFormat;
        if (c->encode) {
            c->out.fpp = packetFrames(&c->out); if (c->encode == 'aac ' && c->out.rate != 44100 && c->out.rate != 48000) e = kACFormat; if (c->encode == 'aac ' && c->out.channels > 2 && c->out.channels != 6) e = kACFormat;
            c->depth = c->encode == 'alac' ? (c->out.flags == 1 ? 16 : c->out.flags == 2 ? 20 : c->out.flags == 4 ? 32 : c->out.flags == 3 ? 24 : isPCM(in) && in->bits <= 16 && !(in->flags & 1) ? 16 : 24) : 16; if (c->encode == 'alac' && !c->out.flags) c->out.flags = c->depth == 16 ? 1 : 3;
        }
        if (c->decode) c->in.fpp = packetFrames(&c->in);
        if (!e && (c->in.rate != c->out.rate || c->in.channels != c->out.channels)) { LBStream f = floats(c->in.rate, c->in.channels), g = floats(c->out.rate, c->out.channels); e = LBPcmNew(&f, &g, &c->pcm); }
    }
    if (e) { if (trace) fprintf(stderr, "LB_CONVERTER refused %d\n", e); AudioConverterDispose(c); return e; } *result = c; return 0;
}
EXPORT OSStatus AudioConverterNewSpecific(const LBStream *in, const LBStream *out, uint32_t n, const void *classes, AC **result) { return AudioConverterNew(in, out, result); }
EXPORT OSStatus AudioConverterDispose(AC *c) {
    if (!c || c->magic != 'LBac') return -50; if (c->pcm) LBPcmDispose(c->pcm); if (c->codec) lbmf_close(c->codec);
    free(c->cookie); free(c->raw); free(c->list); free(c->hold); free(c->sound); free(c->wide); free(c->whole); free(c->packet); c->magic = 0; free(c); return 0;
}
EXPORT OSStatus AudioConverterReset(AC *c) {
    if (!c || c->magic != 'LBac') return -50; if (c->pcm) LBPcmReset(c->pcm); if (c->codec) { lbmf_close(c->codec); c->codec = NULL; }
    c->eof = c->drained = 0; c->given = c->givenAt = c->soundHave = c->soundAt = c->held = 0; c->packetFull = 0; c->fed = 0; c->status = 0; return 0;
}

// ---- input: the caller's packets as float32, interleaved, with the input's channels
static int room(void **p, uint32_t *have, uint32_t want) { if (*have >= want && *p) return 1; void *q = realloc(*p, want ? want : 1); if (!q) return 0; *p = q; *have = want; return 1; }
static OSStatus openDecoder(AC *c) {
    uint32_t n; const uint8_t *k = LBPlainCookie(c->decode, c->cookie, c->cookieSize, &n); uint8_t own[8]; uint32_t bits = c->in.bits ? c->in.bits : 16, ch = c->in.channels;
    if (c->decode == 'aac ' && !k && (n = (uint32_t) LBAACConfig(&c->in, own))) k = own; if (c->decode == 'alac') { if (!k) return kACInternal; bits = k[5]; }
    LBCodecWant w = {c->decode, 0, c->in.rate, ch, bits, c->in.fpp, 0, k, n, 0}; LBCodecGot g; if (lbmf_open(&w, &c->codec, &g)) { c->codec = NULL; return kACFormat; } return 0;
}
static OSStatus ask(AC *c, uint32_t packets) { // the caller for more
    if (c->eof) return 0; uint32_t n = c->in.flags & 0x20 && pcm(&c->in) ? c->in.channels : 1; if (!c->list) c->list = calloc(1, sizeof(LBList) + n * sizeof(LBBuffer));
    c->list->count = n; for (uint32_t i = 0; i < n; i++) c->list->buffers[i] = (LBBuffer) {n == 1 ? c->in.channels : 1, 0, NULL}; uint32_t k = packets; c->desc = NULL;
    OSStatus e = c->feed(c, &k, c->list, c->decode ? &c->desc : NULL, c->user); c->given = k; c->givenAt = 0; if (e) { if (!k) return e; c->status = e; } else if (!k) c->eof = 1; return 0;
}
static OSStatus decodeMore(AC *c) { // fills sound; soundHave 0: the end
    uint32_t ch = c->in.channels; c->soundHave = c->soundAt = 0; int stuck = 0, turns = 0;
    for (;;) {
        if (c->decode != 'flac') {
            if (!c->codec) { OSStatus e = openDecoder(c); if (e) return e; if (c->decode == '.mp3') { if (!room((void **) &c->sound, &c->soundRoom, 528 * ch * 4)) return -108; memset(c->sound, 0, 528 * ch * 4); c->soundHave = 528; return 0; } } // (its decoder leaves out its own delay)
            if (!room((void **) &c->hold, &c->holdRoom, 1 << 18)) return -108; uint32_t bytes = 0; int r = lbmf_get(c->codec, c->hold, c->holdRoom, &bytes);
            if (r == 3) { if (!room((void **) &c->hold, &c->holdRoom, bytes + 4096)) return -108; continue; } if (r == 2) { if (++turns > 16) return kACInternal; continue; } if (r < 0) return kACInternal;
            if (r == 0) {
                LBCodecGot g; lbmf_format(c->codec, &g); uint32_t w = g.bits / 8 * g.channels, n = w ? bytes / w : 0; if (!n) continue; if (!room((void **) &c->sound, &c->soundRoom, n * (ch > g.channels ? ch : g.channels) * 4)) return -108;
                LBWiden(c->hold, g.bits, (int) g.isFloat, c->sound, (size_t) n * g.channels);
                if (g.channels != ch) { if (g.channels > ch) for (uint32_t i = 0; i < n; i++) for (uint32_t k = 0; k < ch; k++) c->sound[i * ch + k] = c->sound[i * g.channels + k]; else for (uint32_t i = n; i--;) for (uint32_t k = ch; k--;) c->sound[i * ch + k] = c->sound[i * g.channels + (k < g.channels ? k : g.channels - 1)]; }
                c->soundHave = n; return 0;
            }
        }
        if (c->givenAt >= c->given) { if (c->status) { OSStatus e = c->status; c->status = 0; return e; } if (c->eof) { if (c->decode == 'flac' || c->drained) return 0; c->drained = 1; lbmf_end(c->codec); continue; } OSStatus e = ask(c, 1); if (e) return e; continue; }
        const LBBuffer *b = c->list->buffers; uint32_t i = c->givenAt; int64_t at = c->desc ? c->desc[i].start : (int64_t) i * c->in.bpp; uint32_t size = c->desc ? c->desc[i].size : c->in.bpp ? c->in.bpp : c->given == 1 ? b->bytes : 0; if (!b->data || at < 0 || at + size > b->bytes || !size) { if (!size) { c->givenAt++; continue; } return kACInput; }
        const uint8_t *p = (const uint8_t *) b->data + at;
        if (c->decode == 'flac') {
            uint32_t n, bits = c->in.bits ? c->in.bits : (uint32_t[]) {16, 16, 20, 24, 32}[c->in.flags <= 4 ? c->in.flags : 0], width; const uint8_t *k = LBPlainCookie('flac', c->cookie, c->cookieSize, &n); if (k) bits = ((k[12] & 1u) << 4 | k[13] >> 4) + 1; if (!c->whole && !(c->whole = malloc((size_t) 65536 * ch * 4))) return -108;
            int f = LBFlacDecode(p, size, bits, ch, c->whole, 65536, &width); c->givenAt++; if (f < 0) return kACInternal; if (!room((void **) &c->sound, &c->soundRoom, (uint32_t) f * ch * 4)) return -108; double q = 1 / ldexp(1, (int) width - 1); for (size_t x = 0; x < (size_t) f * ch; x++) c->sound[x] = (float) (c->whole[x] * q); c->soundHave = (uint32_t) f; if (f) return 0; continue;
        }
        int r = lbmf_put(c->codec, p, size, c->desc && c->desc[i].frames ? c->desc[i].frames : c->in.fpp); if (r == 0) { c->givenAt++; stuck = 0; } else if (r < 0) { c->givenAt++; if (++stuck > 32) return kACInternal; } else if (++stuck > 64) return kACInternal;
    }
}
static OSStatus soundMore(AC *c, uint32_t want) { // the next of the input as float32
    if (c->decode) return decodeMore(c); uint32_t ch = c->in.channels; c->soundHave = c->soundAt = 0;
    if (c->givenAt >= c->given) { if (c->status) { OSStatus e = c->status; c->status = 0; return e; } if (c->eof) return 0; OSStatus e = ask(c, want < kFrames ? want ? want : 1 : kFrames); if (e) return e; if (!c->given) return 0; if (!LBListHolds(&c->in, c->list, c->given)) return kACInput; }
    uint32_t n = c->given - c->givenAt; if (n > kFrames) n = kFrames; if (!room((void **) &c->sound, &c->soundRoom, kFrames * ch * 4) || !room((void **) &c->wide, &c->wideRoom, kFrames * (ch > c->out.channels ? ch : c->out.channels) * 8)) return -108;
    LBListToWide(&c->in, c->list, c->givenAt, c->wide, n); for (size_t i = 0; i < (size_t) n * ch; i++) c->sound[i] = (float) c->wide[i]; c->givenAt += n; c->soundHave = n; return 0;
}
static OSStatus feedPcm(LBPcm *p, uint32_t *n, LBList *l, LBPacket **d, void *user) {
    AC *c = user; uint32_t ch = c->in.channels; if (c->soundAt >= c->soundHave) { OSStatus e = soundMore(c, *n); if (e) { *n = 0; return e; } } uint32_t k = c->soundHave - c->soundAt; if (k > *n) k = *n;
    l->count = 1; l->buffers[0] = (LBBuffer) {ch, k * ch * 4, c->sound + (size_t) c->soundAt * ch}; c->soundAt += k; *n = k; return 0;
}
static OSStatus pull(AC *c, float *to, uint32_t *n) { // sound at the output's rate and channels
    uint32_t want = *n, done = 0, ch = c->out.channels; OSStatus e = 0;
    if (c->pcm) { struct { uint32_t count; LBBuffer b; } l = {1, {ch, want * ch * 4, to}}; return LBPcmFillComplexBuffer(c->pcm, feedPcm, c, n, (LBList *) &l, NULL); }
    while (done < want) {
        if (c->soundAt >= c->soundHave) { if ((e = soundMore(c, want - done)) || !c->soundHave) break; } uint32_t k = c->soundHave - c->soundAt; if (k > want - done) k = want - done;
        memcpy(to + (size_t) done * ch, c->sound + (size_t) c->soundAt * ch, (size_t) k * ch * 4); c->soundAt += k; done += k;
    }
    *n = done; return e;
}

// ---- output
static OSStatus openEncoder(AC *c) {
    LBCodecWant w = {c->encode, 1, c->out.rate, c->out.channels, c->depth, c->out.fpp, c->bitrate ? c->bitrate : 128000u * (c->out.channels > 2 ? 3 : 1), NULL, 0, 0}; LBCodecGot g; if (lbmf_open(&w, &c->codec, &g)) { c->codec = NULL; return kACFormat; }
    free(c->cookie); c->cookie = NULL; c->cookieSize = 0;
    if (c->encode == 'aac ') {
        uint32_t k = g.cookieBytes; if (!k) { LBStream f = c->out; f.flags = 2; k = (uint32_t) LBAACConfig(&f, g.cookie); } if (k > 64) k = 64; c->bitrate = g.bitrate; uint8_t *p = c->cookie = calloc(1, 39 + 64); // an elementary stream descriptor, as Core Audio's
        *p++ = 3; *p++ = 0x80; *p++ = 0x80; *p++ = 0x80; *p++ = (uint8_t) (32 + k); *p++ = 0; *p++ = 0; *p++ = 0; *p++ = 4; *p++ = 0x80; *p++ = 0x80; *p++ = 0x80; *p++ = (uint8_t) (18 + k); *p++ = 0x40; *p++ = 0x14; *p++ = 0; *p++ = 0x18; *p++ = 0; pb32(p, g.bitrate); pb32(p + 4, g.bitrate); p += 8;
        *p++ = 5; *p++ = 0x80; *p++ = 0x80; *p++ = 0x80; *p++ = (uint8_t) k; memcpy(p, g.cookie, k); p += k; *p++ = 6; *p++ = 0x80; *p++ = 0x80; *p++ = 0x80; *p++ = 1; *p++ = 2; c->cookieSize = (uint32_t) (p - c->cookie);
    } else { uint8_t *p = c->cookie = calloc(1, 32); pb32(p, c->out.fpp); p[5] = (uint8_t) c->depth; p[6] = 40; p[7] = 10; p[8] = 14; p[9] = (uint8_t) c->out.channels; pb16(p + 10, 255); pb32(p + 20, (uint32_t) c->out.rate); c->cookieSize = 24; }
    return 0;
}
static uint32_t biggestPacket(const AC *c) { return c->encode == 'aac ' ? 768 * c->out.channels : c->encode ? c->out.fpp * c->out.channels * ((c->depth + 7) / 8) + 64 : c->out.bpp; }
static OSStatus nextPacket(AC *c) { // fills packet; packetFull 0: the end, or not enough input
    uint32_t ch = c->out.channels, w = c->depth == 16 ? 2 : c->depth == 32 ? 4 : 3, frame = ch * w; OSStatus e; if (!c->codec && (e = openEncoder(c))) return e; if (!room((void **) &c->packet, &c->packetRoom, 1 << 16)) return -108;
    for (int stuck = 0; stuck < 1000; stuck++) {
        int r = lbmf_get(c->codec, c->packet, c->packetRoom, &c->packetSize); if (r == 3) { if (!room((void **) &c->packet, &c->packetRoom, c->packetSize + 4096)) return -108; continue; } if (r == 2) continue; if (r < 0) return kACInternal;
        if (r == 0) { c->packetFull = 1; return 0; } if (c->drained) return 0;
        if (!room((void **) &c->hold, &c->holdRoom, c->out.fpp * frame)) return -108; if (c->encode == 'aac ' && c->fed + c->held < kPriming) { uint32_t k = kPriming - (uint32_t) c->fed - c->held; if (k > c->out.fpp - c->held) k = c->out.fpp - c->held; memset(c->hold + (size_t) c->held * frame, 0, (size_t) k * frame); c->held += k; }
        float *f = malloc((size_t) c->out.fpp * ch * 4); uint32_t n = c->out.fpp - c->held; e = pull(c, f, &n); // held: frames that wait, already packed
        double k = ldexp(1, (int) (w * 8 - 1)), step = c->depth == 20 ? 16 : 1; for (size_t i = 0; i < (size_t) n * ch; i++) { double x = floor(f[i] * k / step + 0.5) * step; int32_t v = x >= k ? (int32_t) (k - step) : x < -k ? (int32_t) -k : x == x ? (int32_t) x : 0; memcpy(c->hold + ((size_t) c->held * ch + i) * w, &v, w); }
        free(f); c->held += n; if (e) return e; if (c->held < c->out.fpp && !c->eof) continue;
        if (c->held) { c->fed += c->held; while ((r = lbmf_put(c->codec, c->hold, c->held * frame, c->held)) == 1) { if (c->packetFull) break; int q = lbmf_get(c->codec, c->packet, c->packetRoom, &c->packetSize); if (q == 0) { c->packetFull = 1; continue; } if (q == 1) break; } if (r) return kACInternal; c->held = 0; }
        if (c->eof && c->soundAt >= c->soundHave) { c->drained = 1; lbmf_end(c->codec); } if (c->packetFull) return 0;
    }
    return kACInternal;
}
EXPORT OSStatus AudioConverterFillComplexBuffer(AC *c, Feed feed, void *user, uint32_t *n, LBList *out, LBPacket *d) {
    if (!c || c->magic != 'LBac' || !n || !out || !feed) return -50; c->feed = feed; c->user = user; if (c->simple) return LBPcmFillComplexBuffer(c->pcm, (PcmFeed) feed, user, n, out, d); // (it is told the inner converter: nobody asks it anything there)
    uint32_t want = *n, asked = *n, done = 0, ch = c->out.channels; OSStatus e = 0; *n = 0;
    if (c->encode) {
        uint8_t *to = out->buffers[0].data; uint32_t space = out->buffers[0].bytes, used = 0; if (!to) return -50;
        while (done < want) {
            if (!c->packetFull && ((e = nextPacket(c)) || !c->packetFull)) break; if (c->packetSize > space - used) { if (!done) e = kACOutput; break; }
            memcpy(to + used, c->packet, c->packetSize); if (d) d[done] = (LBPacket) {used, 0, c->packetSize}; used += c->packetSize; c->packetFull = 0; done++;
        }
        out->buffers[0].bytes = used; *n = done; return done ? 0 : e;
    }
    if (!LBListFits(&c->out, out)) return -50; for (uint32_t i = 0; i < out->count; i++) if (out->buffers[i].bytes / c->out.bpf < want) want = out->buffers[i].bytes / c->out.bpf; if (!want && asked) return kACOutput;
    float *f = malloc((size_t) kFrames * ch * 4); double *x = malloc((size_t) kFrames * ch * 8);
    while (done < want && !e) {
        uint32_t k = want - done > kFrames ? kFrames : want - done;
        if (!c->pcm && !c->decode) { // every bit of the input stays
            if (c->givenAt >= c->given) { if (c->status) { e = c->status; c->status = 0; break; } if (c->eof || (e = ask(c, k)) || !c->given) break; if (!LBListHolds(&c->in, c->list, c->given)) { e = kACInput; break; } }
            if (k > c->given - c->givenAt) k = c->given - c->givenAt; LBListToWide(&c->in, c->list, c->givenAt, x, k); c->givenAt += k;
        } else { e = pull(c, f, &k); for (size_t i = 0; i < (size_t) k * ch; i++) x[i] = f[i]; if (!k) break; }
        LBWideToList(&c->out, out, done, x, k); done += k;
    }
    free(f); free(x); for (uint32_t i = 0; i < out->count; i++) out->buffers[i].bytes = done * c->out.bpf; *n = done; return e;
}
typedef struct { const LBList *in; uint32_t frames, taken; const LBStream *f; } Whole;
static OSStatus feedWhole(AC *c, uint32_t *n, LBList *l, LBPacket **d, void *user) {
    Whole *w = user; uint32_t k = w->frames - w->taken; if (k > *n) k = *n; for (uint32_t i = 0; i < l->count && i < w->in->count; i++) l->buffers[i] = (LBBuffer) {w->in->buffers[i].channels, k * w->f->bpf, (uint8_t *) w->in->buffers[i].data + (size_t) w->taken * w->f->bpf}; w->taken += k; *n = k; return 0;
}
EXPORT OSStatus AudioConverterConvertComplexBuffer(AC *c, uint32_t frames, const LBList *in, LBList *out) {
    if (!c || c->magic != 'LBac' || !in || !out || c->decode || c->encode || c->in.rate != c->out.rate) return -50; Whole w = {in, frames, 0, &c->in}; uint32_t n = frames; OSStatus e = AudioConverterFillComplexBuffer(c, feedWhole, &w, &n, out, NULL); c->eof = 0; if (c->pcm) LBPcmReset(c->pcm); return e;
}
EXPORT OSStatus AudioConverterConvertBuffer(AC *c, uint32_t bytes, const void *from, uint32_t *size, void *to) {
    if (!c || c->magic != 'LBac' || !from || !size || !to || c->decode || c->encode) return -50; if ((c->in.flags | c->out.flags) & 0x20 && c->in.channels + c->out.channels > 2) return -50;
    struct { uint32_t count; LBBuffer b; } i = {1, {c->in.channels, bytes, (void *) from}}, o = {1, {c->out.channels, *size, to}}; Whole w = {(LBList *) &i, bytes / c->in.bpf, 0, &c->in}; uint32_t n = *size / c->out.bpf; OSStatus e = AudioConverterFillComplexBuffer(c, feedWhole, &w, &n, (LBList *) &o, NULL); c->eof = 0; if (c->pcm) LBPcmReset(c->pcm); *size = o.b.bytes; return e;
}

// ---- properties
EXPORT OSStatus AudioConverterGetPropertyInfo(AC *c, uint32_t id, uint32_t *size, unsigned char *writable) {
    if (!c || c->magic != 'LBac') return -50; if (c->simple) return LBPcmGetPropertyInfo(c->pcm, id, size, writable); uint32_t n = 4, w = 0;
    switch (id) {
        case 'acid': case 'acod': n = sizeof(LBStream); break;
        case 'dmgc': if (!c->decode) return kACProperty; n = c->cookieSize; w = 1; break;
        case 'cmgc': if (!c->encode) return kACProperty; if (!c->codec) { OSStatus e = openEncoder(c); if (e) return e; } n = c->cookieSize; break;
        case 'brat': case 'acbf': case 'vbrq': case 'cdqu': if (!c->encode) return kACProperty; w = 1; break;
        case 'aebr': case 'vebr': if (c->encode != 'aac ') return kACProperty; n = sizeof kAACRates / 4 * 16; break;
        case 'prim': n = 8; w = 1; break; case 'srcq': case 'srca': case 'prmm': w = 1; break; case 'chmp': if (!c->pcm) return kACProperty; n = c->out.channels * 4; w = 1; break;
        case 'mibs': case 'mobs': case 'xips': case 'xops': case 'cibs': case 'cobs': case 'pbdp': break;
        case 'icl ': case 'ocl ': if (!c->decode && !c->encode) return kACProperty; n = 12; break;
        default: if (c->trace) { char t[5] = {0}; pb32(t, id); fprintf(stderr, "LB_CONVERTER no property %s\n", t); } return kACProperty;
    }
    if (size) *size = n; if (writable) *writable = (unsigned char) w; return 0;
}
EXPORT OSStatus AudioConverterGetProperty(AC *c, uint32_t id, uint32_t *size, void *to) {
    if (!c || c->magic != 'LBac' || !size || !to) return -50; if (c->simple) return LBPcmGetProperty(c->pcm, id, size, to); uint32_t n; OSStatus e = AudioConverterGetPropertyInfo(c, id, &n, NULL); if (e) return e; if (*size < n) return kACSize; uint32_t v = 0;
    switch (id) {
        case 'acid': memcpy(to, &c->in, n); break; case 'acod': memcpy(to, &c->out, n); break;
        case 'dmgc': case 'cmgc': if (n) memcpy(to, c->cookie, n); break;
        case 'aebr': case 'vebr': for (uint32_t i = 0; i < n / 16; i++) ((double *) to)[2 * i] = ((double *) to)[2 * i + 1] = kAACRates[i]; break;
        case 'prim': if (c->encode == 'aac ') { ((uint32_t *) to)[0] = kPriming; uint64_t all = c->fed > kPriming ? c->fed : kPriming, r = all % c->out.fpp; ((uint32_t *) to)[1] = r ? (uint32_t) (c->out.fpp - r) : 0; } else if (c->encode == 'alac') { ((uint32_t *) to)[0] = 0; uint64_t r = c->fed % c->out.fpp; ((uint32_t *) to)[1] = r ? (uint32_t) (c->out.fpp - r) : 0; } else memcpy(to, c->prime, 8); break;
        case 'icl ': case 'ocl ': { uint32_t ch = id == 'icl ' ? c->in.channels : c->out.channels; memset(to, 0, 12); *(uint32_t *) to = ch == 1 ? 100u << 16 | 1 : ch == 2 ? 101u << 16 | 2 : ch == 6 ? 124u << 16 | 6 : 147u << 16 | ch; break; }
        case 'chmp': return LBPcmGetProperty(c->pcm, id, size, to);
        case 'mibs': v = c->decode ? 1 : c->in.bpf; break; case 'mobs': v = c->encode ? 1 : c->out.bpf; break; case 'xips': v = c->decode ? 8192 : c->in.bpf; break; case 'xops': v = biggestPacket(c); break;
        case 'cibs': { uint32_t o; memcpy(&o, to, 4); double f = c->encode ? ceil(o / (double) biggestPacket(c)) * c->out.fpp : o / (double) c->out.bpf; f = ceil(f * c->in.rate / c->out.rate); v = c->decode ? (uint32_t) (ceil(f / c->in.fpp) * 2048) : (uint32_t) f * c->in.bpf; break; }
        case 'cobs': { uint32_t o; memcpy(&o, to, 4); double f = c->decode ? ceil(o / 64.0) * c->in.fpp : o / (double) c->in.bpf; f = ceil(f * c->out.rate / c->in.rate); v = c->encode ? (uint32_t) (ceil(f / c->out.fpp) + 2) * biggestPacket(c) : (uint32_t) f * c->out.bpf; break; }
        case 'brat': v = c->bitrate ? c->bitrate : 128000; break; case 'acbf': v = c->strategy; break; case 'srcq': case 'cdqu': case 'vbrq': v = c->quality; break; case 'srca': v = 'norm'; break; case 'prmm': v = 1; break; case 'pbdp': v = c->encode ? c->depth : c->decode ? 32 : c->in.bits; break;
    }
    switch (id) { case 'mibs': case 'mobs': case 'xips': case 'xops': case 'cibs': case 'cobs': case 'brat': case 'acbf': case 'srcq': case 'cdqu': case 'vbrq': case 'srca': case 'prmm': case 'pbdp': memcpy(to, &v, 4); } *size = n; return 0;
}
EXPORT OSStatus AudioConverterSetProperty(AC *c, uint32_t id, uint32_t size, const void *from) {
    if (!c || c->magic != 'LBac' || !from) return -50; if (c->trace) { char t[5] = {0}; pb32(t, id); fprintf(stderr, "LB_CONVERTER set %s, %u bytes %x\n", t, size, size >= 4 ? le32(from) : 0); } if (c->simple) return LBPcmSetProperty(c->pcm, id, size, from); uint32_t v = size >= 4 ? le32(from) : 0;
    switch (id) {
        case 'dmgc': if (!c->decode) return kACProperty; free(c->cookie); c->cookie = malloc((size_t) size + 1); memcpy(c->cookie, from, size); c->cookieSize = size; return 0;
        case 'brat': if (c->encode != 'aac ' || size < 4) return kACProperty; c->bitrate = v; if (c->codec && !c->fed) { lbmf_close(c->codec); c->codec = NULL; } return 0;
        case 'acbf': c->strategy = v; return c->encode ? 0 : kACProperty; case 'cdqu': case 'vbrq': return c->encode ? 0 : kACProperty;
        case 'srcq': case 'srca': case 'prmm': c->quality = id == 'srcq' ? v : c->quality; if (c->pcm) LBPcmSetProperty(c->pcm, id, size, from); return 0; // (without a change of rate there is nothing to choose)
        case 'chmp': return c->pcm ? LBPcmSetProperty(c->pcm, id, size, from) : kACProperty; case 'prim': if (size < 8) return kACSize; memcpy(c->prime, from, 8); return 0; case 'icl ': case 'ocl ': case 'pbdp': return 0;
    }
    return kACProperty;
}
