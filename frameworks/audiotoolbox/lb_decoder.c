// LogicBridge: the sound of a compressed file for ExtAudioFile (float32, interleaved, from any frame on). AAC, MP3 and Apple Lossless are decoded by
// Windows (the host's lb_media.hpp), FLAC by lb_flac.c. Frame 0 is the first one that is to be heard, behind the encoder's priming.
#include "lb_audiofile.h"
#include "lb_codec.h"
#include "lb_flac.h"
typedef struct LBDecoder {
    AF *file; uint32_t kind, channels, bits, room; double rate; void *codec; uint8_t *data, *out; int32_t *whole; float *held; uint32_t dataRoom, outRoom;
    int64_t packet, at, valid, priming, taken, have; int ended, bad, stuck; OSStatus error; // at: the frame (with priming) held[0] is
} LBDecoder;

// ---- what a codec needs to know, out of a file's cookie
const uint8_t *LBPlainCookie(uint32_t kind, const uint8_t *c, uint32_t n, uint32_t *size) {
    *size = 0; if (!c) return NULL; const uint8_t *e = c + n;
    if (kind == 'aac ') { // the decoder's configuration in an elementary stream descriptor, or that alone
        if (n < 2) return NULL; if (*c != 3) { *size = n; return c; }
        for (int step = 0; step < 3; step++) {
            static const uint8_t tag[3] = {3, 4, 5}; if (c >= e || *c++ != tag[step]) return NULL;
            uint32_t v = 0; for (int i = 0; i < 4 && c < e; i++) { uint8_t b = *c++; v = v << 7 | (b & 0x7f); if (!(b & 0x80)) break; }
            if (step == 0) { if (e - c < 3) return NULL; uint32_t f = c[2]; c += 3 + (f & 0x80 ? 2 : 0); if (f & 0x40) { if (c >= e) return NULL; c += 1 + *c; } if (f & 0x20) c += 2; } else if (step == 1) c += 13;
            else { if (c > e || v > (size_t) (e - c)) return NULL; *size = v; return c; }
        }
        return NULL;
    }
    if (kind == 'alac') { if (n >= 36 && be32(c + 4) == 'frma') { c += 12; n -= 12; } if (n >= 36 && be32(c + 4) == 'alac') { c += 12; n -= 12; } if (n < 24) return NULL; *size = 24; return c; }
    if (kind == 'flac') { if (n >= 8 && be32(c + 4) == 'dfLa') { if (n < 12) return NULL; c += 12; n -= 12; } if (n >= 4 && !memcmp(c, "fLaC", 4)) { c += 4; n -= 4; } if (n >= 38 && !(c[0] & 0x7f) && !c[1] && !c[2] && c[3] == 34) { c += 4; n -= 4; } if (n < 34) return NULL; *size = 34; return c; }
    *size = n; return c;
}
uint32_t LBCodecKind(uint32_t format) { return format == 'aac ' || format == 'aach' || format == 'aacp' ? 'aac ' : format == '.mp3' || format == 'alac' || format == 'flac' ? format : 0; }
int LBAACConfig(const LBStream *f, uint8_t *to) { // of raw AAC without a cookie
    static const uint32_t rates[] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350}; uint32_t r = 0, object = f->flags >= 1 && f->flags <= 4 ? f->flags : 2, ch = f->channels == 8 ? 7 : f->channels;
    while (r < 13 && rates[r] != (uint32_t) f->rate) r++; if (r == 13 || ch > 7) return 0; to[0] = (uint8_t) (object << 3 | r >> 1); to[1] = (uint8_t) (r << 7 | ch << 3); return 2;
}
void LBWiden(const uint8_t *p, uint32_t bits, int isFloat, float *to, size_t n) {
    if (isFloat) memcpy(to, p, n * 4);
    else if (bits == 8) for (size_t i = 0; i < n; i++) to[i] = (float) (p[i] - 128) / 128.0f;
    else if (bits == 16) for (size_t i = 0; i < n; i++) to[i] = (float) (int16_t) le16(p + 2 * i) / 32768.0f;
    else if (bits == 24) for (size_t i = 0; i < n; i++) to[i] = (float) ((int32_t) ((uint32_t) p[3 * i + 2] << 24 | p[3 * i + 1] << 16 | p[3 * i] << 8) >> 8) / 8388608.0f;
    else for (size_t i = 0; i < n; i++) to[i] = (float) ((double) (int32_t) le32(p + 4 * i) / 2147483648.0);
}

LBDecoder *LBDecoderNew(AF *file, LBStream *format) {
    uint32_t kind = LBCodecKind(file->f.format); if (!kind) return NULL;
    LBDecoder *d = calloc(1, sizeof *d); d->file = file; d->kind = kind; d->channels = file->f.channels; d->rate = file->f.rate; d->bits = 16; d->at = -1; uint32_t n; const uint8_t *c = LBPlainCookie(kind, file->cookie, file->cookieSize, &n); uint8_t own[8];
    struct { int64_t valid; int32_t priming, remainder; } t = {0}; uint32_t k = 16; if (AudioFileGetProperty(file, 'pnfo', &k, &t)) t.valid = INT64_MAX; d->valid = t.valid; d->priming = t.priming;
    if (kind == 'flac') { if (c) { d->channels = (c[12] >> 1 & 7) + 1; d->bits = ((c[12] & 1u) << 4 | c[13] >> 4) + 1; } d->room = 65536; d->whole = malloc(sizeof(int32_t) * d->room * d->channels); }
    else {
        if (kind == 'alac' && !c) { free(d); return NULL; } if (kind == 'alac') { d->bits = c[5]; d->channels = c[9]; } if (kind == 'aac ' && !c && (n = (uint32_t) LBAACConfig(&file->f, own))) c = own;
        LBCodecWant w = {kind, 0, d->rate, d->channels, d->bits, file->f.fpp, 0, c, n, 0}; LBCodecGot g; if (lbmf_open(&w, &d->codec, &g)) { free(d); return NULL; }
        if (g.rate != d->rate && LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE decoder gives %.0f Hz for %.0f\n", g.rate, d->rate);
        d->outRoom = 1 << 18; d->out = malloc(d->outRoom); d->room = 0;
    }
    if (format) { format->channels = d->channels; } return d;
}
void LBDecoderFree(LBDecoder *d) { if (!d) return; if (d->codec) lbmf_close(d->codec); free(d->data); free(d->out); free(d->whole); free(d->held); free(d); }
static uint32_t framesOf(const AF *a, int64_t i) { return a->f.fpp ? a->f.fpp : a->packet ? a->packet[i].frames : 0; }
OSStatus LBDecoderError(const LBDecoder *d) { return d->error; } // why there is no more sound, 0: it is the end
static int fail(LBDecoder *d, OSStatus e) { if (!d->error) d->error = e; return 0; }
static int hold(LBDecoder *d, uint32_t frames) { size_t need = sizeof(float) * frames * d->channels; float *p = realloc(d->held, need ? need : 4); if (!p) return fail(d, -108); d->held = p; d->taken = 0; d->have = frames; return 1; }
static int load(LBDecoder *d, uint32_t *size) { // the next packet
    AF *a = d->file; if (d->packet >= a->packets) return 0; Packet p = a->packet[d->packet]; if (p.size > d->dataRoom || !d->data) { uint8_t *q = realloc(d->data, (size_t) p.size + 64); if (!q) return fail(d, -108); d->data = q; d->dataRoom = p.size; }
    if (LBReadAt(a->fd, d->data, p.size, a->start + p.offset) != p.size) return fail(d, -36); *size = p.size; d->packet++; return 1;
}
static int more(LBDecoder *d) { // fills held with what follows; 0 at the end
    d->at += d->have; d->have = d->taken = 0;
    if (d->kind == 'flac') {
        uint32_t size, bits; if (!load(d, &size)) return 0; int n = LBFlacDecode(d->data, size, d->bits, d->channels, d->whole, d->room, &bits); uint32_t want = framesOf(d->file, d->packet - 1); if (want > d->room) want = d->room;
        if (n < 0) { n = (int) want; if (!hold(d, want)) return 0; memset(d->held, 0, sizeof(float) * want * d->channels); return n > 0; } // (a broken frame is silent)
        if (!hold(d, (uint32_t) n)) return 0; double k = 1 / ldexp(1, (int) bits - 1); for (size_t i = 0; i < (size_t) n * d->channels; i++) d->held[i] = (float) (d->whole[i] * k); return 1;
    }
    for (int turns = 0;;) {
        uint32_t bytes; int r = lbmf_get(d->codec, d->out, d->outRoom, &bytes); if (r == 3) { uint8_t *q = realloc(d->out, (size_t) bytes + 4096); if (!q) return fail(d, -108); d->out = q; d->outRoom = bytes + 4096; continue; } if (r == 2) { if (++turns > 16) return fail(d, kFormat); continue; } if (r < 0) return fail(d, kFormat);
        LBCodecGot g; lbmf_format(d->codec, &g);
        if (r == 0) {
            uint32_t w = g.bits / 8 * g.channels, n = w ? bytes / w : 0; if (!n) continue; if (!hold(d, n)) return 0;
            if (g.channels == d->channels) LBWiden(d->out, g.bits, (int) g.isFloat, d->held, (size_t) n * g.channels);
            else { float *x = malloc(sizeof(float) * n * g.channels); LBWiden(d->out, g.bits, (int) g.isFloat, x, (size_t) n * g.channels); for (uint32_t i = 0; i < n; i++) for (uint32_t c = 0; c < d->channels; c++) d->held[i * d->channels + c] = x[i * g.channels + (c < g.channels ? c : g.channels - 1)]; free(x); }
            return 1;
        }
        if (d->ended) return 0; uint32_t size; if (!load(d, &size)) { if (d->error == -108) return 0; d->ended = 1; lbmf_end(d->codec); continue; }
        while ((r = lbmf_put(d->codec, d->data, size, framesOf(d->file, d->packet - 1))) == 1) { d->packet--; break; } // (it wants to give first)
        if (r == 1 && ++d->stuck > 64) return fail(d, kFormat); if (!r) d->stuck = 0;
        if (r < 0) { if (d->bad++ > 64) return fail(d, kFormat); }
    }
}
enum { kMP3Lost = 528 }; // samples the decoder of Windows leaves out at a start: its own delay
static void begin(LBDecoder *d, int64_t frame) { // so that `frame` (with priming) comes out right
    AF *a = d->file; int64_t p = 0, at = 0, back = d->kind == 'aac ' ? 3 : d->kind == '.mp3' ? 12 : 0;
    if (a->f.fpp) { p = frame / a->f.fpp; if (p > a->packets) p = a->packets; p = p > back ? p - back : 0; at = p * a->f.fpp; }
    else { while (p < a->packets && at + framesOf(a, p) <= frame) at += framesOf(a, p++); }
    if (d->codec && (d->at >= 0 || d->ended)) lbmf_reset(d->codec); d->ended = d->bad = d->stuck = 0; d->error = 0; d->packet = p; d->have = d->taken = 0; d->at = at + (d->kind == '.mp3' ? kMP3Lost : 0);
}
int64_t LBDecoderRead(LBDecoder *d, int64_t frame, float *to, int64_t frames) {
    if (frame >= d->valid || frames <= 0) return 0; if (frames > d->valid - frame) frames = d->valid - frame;
    int64_t want = frame + d->priming, done = 0; uint32_t ch = d->channels;
    if (d->at < 0 || want < d->at + d->taken || want > d->at + d->have + 65536) begin(d, want);
    while (done < frames) {
        int64_t skip = want + done - d->at; if (skip < 0) { int64_t k = -skip < frames - done ? -skip : frames - done; memset(to + done * ch, 0, sizeof(float) * (size_t) (k * ch)); done += k; continue; }
        if (skip >= d->have) { if (!more(d)) break; continue; }
        int64_t k = d->have - skip < frames - done ? d->have - skip : frames - done; memcpy(to + done * ch, d->held + skip * ch, sizeof(float) * (size_t) (k * ch)); done += k; d->taken = skip + k;
    }
    return done;
}
