// LogicBridge: ExtAudioFile of the guest AudioToolbox: files read and written as linear PCM of any kind, with another sample rate or number of channels
// where the client asks for one. Compressed files are read through LBDecoder (lb_decoder.c).
#include "lb_audiofile.h"
#include "lb_codec.h"
#include "lb_samples.h"
typedef struct LBConverter LBConverter;
typedef OSStatus (*LBInput)(LBConverter *, uint32_t *, LBList *, LBPacket **, void *);
OSStatus AudioConverterNew(const LBStream *in, const LBStream *out, LBConverter **result);
OSStatus AudioConverterDispose(LBConverter *c);
OSStatus AudioConverterReset(LBConverter *c);
OSStatus AudioConverterGetProperty(LBConverter *c, uint32_t id, uint32_t *size, void *to);
OSStatus AudioConverterGetPropertyInfo(LBConverter *c, uint32_t id, uint32_t *size, unsigned char *writable);
OSStatus AudioFormatGetProperty(uint32_t id, uint32_t n, const void *s, uint32_t *size, void *to);
OSStatus AudioConverterFillComplexBuffer(LBConverter *c, LBInput feed, void *user, uint32_t *n, LBList *out, LBPacket *d);
typedef struct LBDecoder LBDecoder; // the sound of a compressed file as float32, interleaved; NULL where it cannot be decoded
LBDecoder *LBDecoderNew(AF *file, LBStream *format);
int64_t LBDecoderRead(LBDecoder *d, int64_t frame, float *to, int64_t frames);
void LBDecoderFree(LBDecoder *d);
OSStatus LBDecoderError(const LBDecoder *d);

enum { kExtProperty = -66561, kExtSize = -66562, kExtNotPCM = -66563, kExtOrder = -66565, kExtFormat = -66566, kExtSeek = -66568, kBlock = 4096, kNeedMore = 'more' };
typedef struct {
    uint32_t magic; pthread_mutex_t lock; AF *file; int own, writing, last; OSStatus failed;
    LBStream f, client; int64_t at, position;     // the next frame of the file; the client's position
    LBConverter *converter; LBDecoder *decoder;
    double *wide; float *rate, *spare; uint32_t room; // work buffers
    uint32_t held, taken; uint8_t *bytes; size_t bytesRoom;
} XF;
#define FILE_(x) if (!(x) || (x)->magic != 'LBxf') return -50; pthread_mutex_lock(&(x)->lock)
#define DONE(x, r) do { OSStatus r_ = (r); pthread_mutex_unlock(&(x)->lock); return r_; } while (0)

// ---- making
static LBStream floats(double rate, uint32_t channels) { return linear(rate, channels, 32, 9); }
static void work(XF *x) {
    uint32_t n = x->f.channels > x->client.channels ? x->f.channels : x->client.channels; if (n <= x->room) return; x->room = n;
    x->wide = realloc(x->wide, 2 * sizeof(double) * kBlock * n); x->rate = realloc(x->rate, sizeof(float) * kBlock * n); x->spare = realloc(x->spare, sizeof(float) * kBlock * n);
}
static XF *newFile(AF *file, int own, int writing) {
    XF *x = calloc(1, sizeof *x); x->magic = 'LBxf'; pthread_mutex_init(&x->lock, NULL); x->file = file; x->own = own; x->writing = writing; x->f = file->f; x->client = x->f; work(x); return x;
}
EXPORT OSStatus ExtAudioFileOpenURL(CFURLRef url, XF **out) {
    if (!out) return -50; *out = NULL; AF *file; OSStatus e = AudioFileOpenURL(url, 1, 0, &file); if (!e) *out = newFile(file, 1, 0); return e;
}
EXPORT OSStatus ExtAudioFileWrapAudioFileID(AF *file, unsigned char writing, XF **out) { if (!out || !file || file->magic != 'LBaf') return -50; *out = newFile(file, 0, writing); return 0; }
EXPORT OSStatus ExtAudioFileCreateWithURL(CFURLRef url, uint32_t type, const LBStream *f, const LBLayout *layout, uint32_t flags, XF **out) {
    if (!out || !f) return -50; *out = NULL; LBStream own = *f; if (!LBLinearFormat(f)) { // compressed: what the format leaves open
        uint32_t n = sizeof own; if (own.format != 'aac ' && own.format != 'alac') return kFormat; own.bpp = own.bpf = own.bits = 0; if (AudioFormatGetProperty('fmti', 0, NULL, &n, &own)) return kFormat; if (own.format == 'aac ' && !own.flags) own.flags = 2; }
    AF *file; OSStatus e = AudioFileCreateWithURL(url, type, &own, flags, &file); if (e) return e;
    if (layout) AudioFileSetProperty(file, 'cmap', layoutSize(layout->count), layout);
    *out = newFile(file, 1, 1); return 0;
}

// ---- reading
static uint32_t readWide(XF *x, double *to, uint32_t n) { // frames of the file, interleaved, with the client's number of channels
    uint32_t a = x->f.channels, b = x->client.channels; double *raw = a == b ? to : x->wide + (size_t) kBlock * x->room; uint32_t got;
    if (x->decoder) { int64_t k = LBDecoderRead(x->decoder, x->at, x->spare, n); got = k > 0 ? (uint32_t) k : 0; if (got < n && !x->failed) x->failed = LBDecoderError(x->decoder); for (size_t i = 0; i < (size_t) got * a; i++) raw[i] = x->spare[i]; }
    else {
        size_t need = (size_t) n * x->f.bpf; if (need > x->bytesRoom) x->bytes = realloc(x->bytes, x->bytesRoom = need);
        uint32_t bytes = (uint32_t) need; got = n; OSStatus e = AudioFileReadPacketData(x->file, 0, &bytes, NULL, x->at, &got, x->bytes); if (e) { got = 0; if (e != -39 && !x->failed) x->failed = e; }
        uint32_t w = x->f.bpf / a; for (uint32_t c = 0; c < a; c++) LBUnpack(&x->f, x->bytes + c * w, x->f.bpf, raw + c, a, got);
    }
    x->at += got; if (a != b) LBRemap(raw, a, to, b, got); return got;
}
static OSStatus feedFile(LBConverter *c, uint32_t *n, LBList *l, LBPacket **d, void *user) {
    XF *x = user; uint32_t k = *n > kBlock ? kBlock : *n, ch = x->client.channels; k = readWide(x, x->wide, k); for (size_t i = 0; i < (size_t) k * ch; i++) x->rate[i] = (float) x->wide[i];
    *n = k; l->count = 1; l->buffers[0] = (LBBuffer) {ch, k * ch * 4, x->rate}; return k ? 0 : x->failed; // (no more: 0 at the end)
}
EXPORT OSStatus ExtAudioFileRead(XF *x, uint32_t *n, LBList *out) {
    if (!n || !out) return -50; FILE_(x); if (x->writing) DONE(x, kOperation); if (!LBLinearFormat(&x->client)) DONE(x, kExtNotPCM); if (!LBListFits(&x->client, out)) DONE(x, -50);
    if (!x->decoder && pcm(&x->f) && !LBLinearFormat(&x->f)) DONE(x, kExtFormat);
    if (!x->decoder && x->f.format != 'lpcm' && x->f.format != 'ulaw' && x->f.format != 'alaw') DONE(x, kExtFormat);
    uint32_t want = *n, done = 0, ch = x->client.channels; OSStatus e = 0; for (uint32_t i = 0; i < out->count; i++) if (out->buffers[i].data && out->buffers[i].bytes / x->client.bpf < want) want = out->buffers[i].bytes / x->client.bpf;
    double *mix = x->converter ? malloc(sizeof(double) * kBlock * ch) : NULL; float *flat = x->converter ? malloc(sizeof(float) * kBlock * ch) : NULL;
    while (done < want) {
        uint32_t k = want - done > kBlock ? kBlock : want - done;
        if (x->converter) {
            struct { uint32_t count; LBBuffer b; } l = {1, {ch, k * ch * 4, flat}}; e = AudioConverterFillComplexBuffer(x->converter, feedFile, x, &k, (LBList *) &l, NULL);
            for (size_t i = 0; i < (size_t) k * ch; i++) mix[i] = flat[i]; if (k) LBWideToList(&x->client, out, done, mix, k);
        } else if ((k = readWide(x, x->wide, k))) LBWideToList(&x->client, out, done, x->wide, k);
        done += k; if (!k && !e) e = x->failed; if (e || !k) break; // (what came before an error is given first, the error with the next call)
    }
    free(mix); free(flat); x->position += done; *n = done; for (uint32_t i = 0; i < out->count; i++) out->buffers[i].bytes = done * x->client.bpf; DONE(x, done ? 0 : e);
}
EXPORT OSStatus ExtAudioFileSeek(XF *x, int64_t frame) { // (in frames of the file)
    FILE_(x); if (x->writing) DONE(x, kOperation); if (frame < 0) DONE(x, kExtSeek); x->at = frame; x->failed = 0; x->position = (int64_t) ((double) frame * x->client.rate / x->f.rate + 0.5); if (x->converter) AudioConverterReset(x->converter); DONE(x, 0);
}
EXPORT OSStatus ExtAudioFileTell(XF *x, int64_t *frame) {
    if (!frame) return -50; FILE_(x); *frame = x->writing ? x->at : (int64_t) ((double) x->position * x->f.rate / x->client.rate + 0.5); DONE(x, 0);
}

// ---- writing
static OSStatus putWide(XF *x, const double *from, uint32_t channels, uint32_t n) {
    uint32_t b = x->f.channels, w = x->f.bpf / b; double *out = (double *) from; double *own = NULL; if (channels != b) { out = own = malloc(sizeof(double) * n * b); LBRemap(from, channels, out, b, n); }
    size_t need = (size_t) n * x->f.bpf; if (need > x->bytesRoom) x->bytes = realloc(x->bytes, x->bytesRoom = need); for (uint32_t c = 0; c < b; c++) LBPack(&x->f, x->bytes + c * w, x->f.bpf, out + c, b, n);
    free(own); uint32_t k = n; OSStatus e = AudioFileWritePackets(x->file, 0, (uint32_t) need, NULL, x->at, &k, x->bytes); x->at += k; return e;
}
static OSStatus feedClient(LBConverter *c, uint32_t *n, LBList *l, LBPacket **d, void *user) {
    XF *x = user; uint32_t left = x->held - x->taken, ch = x->client.channels; l->count = 1; l->buffers[0] = (LBBuffer) {ch, 0, x->rate}; if (!left) { *n = 0; return x->last ? 0 : kNeedMore; }
    if (*n > left) *n = left; l->buffers[0] = (LBBuffer) {ch, *n * ch * 4, x->rate + (size_t) x->taken * ch}; x->taken += *n; return 0;
}
static OSStatus drainPackets(XF *x) { // of a compressed file
    enum { kPackets = 16 }; uint32_t size = 0, k = 4; if (AudioConverterGetProperty(x->converter, 'xops', &k, &size)) return kExtFormat; uint8_t *b = malloc((size_t) size * kPackets); LBPacket d[kPackets]; OSStatus e;
    for (;;) {
        uint32_t n = kPackets; struct { uint32_t count; LBBuffer b; } l = {1, {x->f.channels, size * kPackets, b}}; e = AudioConverterFillComplexBuffer(x->converter, feedClient, x, &n, (LBList *) &l, d);
        if (n) { OSStatus w = AudioFileWritePackets(x->file, 0, l.b.bytes, d, x->at, &n, b); x->at += n; if (w) { e = w; break; } } if (e == kNeedMore) { e = 0; break; } if (e || !n) break;
    }
    free(b); return e;
}
static OSStatus finishPackets(XF *x) { // the cookie, and how much of it is to be heard
    uint32_t n = 0; if (!AudioConverterGetPropertyInfo(x->converter, 'cmgc', &n, NULL) && n) { uint8_t *c = malloc(n); OSStatus e = AudioConverterGetProperty(x->converter, 'cmgc', &n, c); if (!e) e = AudioFileSetProperty(x->file, 'mgic', n, c); free(c); if (e) return e; } else if (x->f.format == 'alac') return kFormat; // (nobody could read it)
    uint32_t p[2] = {0}; n = 8; AudioConverterGetProperty(x->converter, 'prim', &n, p); int64_t all = x->at * x->f.fpp, valid = (int64_t) ((double) x->position * x->f.rate / x->client.rate + 0.5); if (valid > all - p[0]) valid = all - p[0];
    struct { int64_t valid; int32_t priming, remainder; } t = {valid, (int32_t) p[0], (int32_t) (all - p[0] - valid)}; return AudioFileSetProperty(x->file, 'pnfo', 16, &t);
}
static OSStatus drain(XF *x) { // what the converter can give now
    if (!pcm(&x->f)) return drainPackets(x);
    uint32_t ch = x->client.channels; float *flat = malloc(sizeof(float) * kBlock * ch); double *mix = malloc(sizeof(double) * kBlock * ch); OSStatus e = 0;
    for (;;) {
        uint32_t k = kBlock; struct { uint32_t count; LBBuffer b; } l = {1, {ch, k * ch * 4, flat}}; e = AudioConverterFillComplexBuffer(x->converter, feedClient, x, &k, (LBList *) &l, NULL);
        for (size_t i = 0; i < (size_t) k * ch; i++) mix[i] = flat[i]; if (k) { OSStatus w = putWide(x, mix, ch, k); if (w) { e = w; break; } }
        if (e == kNeedMore) { e = 0; break; } if (e || !k) break;
    }
    free(flat); free(mix); return e;
}
EXPORT OSStatus ExtAudioFileWrite(XF *x, uint32_t n, const LBList *in) {
    FILE_(x); if (!x->writing) DONE(x, kPermission); if (!n || !in) DONE(x, 0); if (!LBLinearFormat(&x->client)) DONE(x, kExtNotPCM); if (!LBListFits(&x->client, in)) DONE(x, -50); OSStatus e = 0;
    for (uint32_t done = 0; done < n && !e;) {
        uint32_t k = n - done > kBlock ? kBlock : n - done, ch = x->client.channels; LBListToWide(&x->client, in, done, x->wide, k); done += k;
        if (!x->converter) { e = putWide(x, x->wide, ch, k); continue; }
        for (size_t i = 0; i < (size_t) k * ch; i++) x->rate[i] = (float) x->wide[i]; x->held = k; x->taken = 0; e = drain(x);
    }
    x->position += n; DONE(x, e);
}
EXPORT OSStatus ExtAudioFileWriteAsync(XF *x, uint32_t n, const LBList *in) { return ExtAudioFileWrite(x, n, in); }
EXPORT OSStatus ExtAudioFileDispose(XF *x) {
    FILE_(x); OSStatus e = 0; if (x->writing && x->converter && x->position) { x->held = x->taken = 0; x->last = 1; e = drain(x); if (!pcm(&x->f)) { OSStatus k = finishPackets(x); if (!e) e = k; } }
    if (x->converter) AudioConverterDispose(x->converter); if (x->decoder) LBDecoderFree(x->decoder); if (x->own) { OSStatus c = AudioFileClose(x->file); if (!e) e = c; }
    pthread_mutex_unlock(&x->lock); pthread_mutex_destroy(&x->lock); free(x->wide); free(x->rate); free(x->spare); free(x->bytes); x->magic = 0; free(x); return e;
}

// ---- properties
static OSStatus setClient(XF *x, const LBStream *f) {
    if (!LBLinearFormat(f)) return kExtNotPCM; if (!pcm(&x->f) && x->f.format != 'ulaw' && x->f.format != 'alaw' && !x->decoder && !x->writing) { if (!(x->decoder = LBDecoderNew(x->file, &x->f))) return kFormat; }
    if (x->converter) { AudioConverterDispose(x->converter); x->converter = NULL; }
    x->client = *f; work(x);
    if (x->writing && LBCodecKind(x->f.format)) { LBStream in = floats(f->rate, f->channels); return AudioConverterNew(&in, &x->f, &x->converter); }
    if (f->rate == x->f.rate) return 0;
    LBStream in = floats(x->writing ? f->rate : x->f.rate, f->channels), out = floats(x->writing ? x->f.rate : f->rate, f->channels); return AudioConverterNew(&in, &out, &x->converter); // (at the client's number of channels)
}
static uint32_t extSize(XF *x, uint32_t id, uint32_t *write) {
    uint32_t n = 0, w = 0; if (write) *write = 0;
    switch (id) {
        case 'cfmt': if (write) *write = 1; return sizeof(LBStream);
        case 'ffmt': return sizeof(LBStream);
        case 'fclo': case 'cclo': if (AudioFileGetPropertyInfo(x->file, 'cmap', &n, &w)) return 0; if (write) *write = 1; return n;
        case 'afil': case 'acnv': case '#frm': return 8;
        case 'fmps': case 'cmps': return 4;
        case 'iobs': case 'cman': if (write) *write = 1; return 4;
        case 'iobf': case 'accf': if (write) *write = 1; return 8;
        case 'xpti': return AudioFileGetPropertyInfo(x->file, 'pnfo', &n, &w) ? 0 : 16;
    }
    return 0;
}
EXPORT OSStatus ExtAudioFileGetPropertyInfo(XF *x, uint32_t id, uint32_t *size, unsigned char *writable) { FILE_(x); uint32_t w, n = extSize(x, id, &w); if (!n) DONE(x, kExtProperty); if (size) *size = n; if (writable) *writable = (unsigned char) w; DONE(x, 0); }
EXPORT OSStatus ExtAudioFileGetProperty(XF *x, uint32_t id, uint32_t *size, void *to) {
    if (!size || !to) return -50; FILE_(x); uint32_t n = extSize(x, id, NULL); if (!n) DONE(x, kExtProperty); if (id == 'fclo' || id == 'cclo') DONE(x, AudioFileGetProperty(x->file, 'cmap', size, to)); if (*size < n) DONE(x, kExtSize); *size = n;
    switch (id) {
        case 'ffmt': *(LBStream *) to = x->file->f; break;
        case 'cfmt': *(LBStream *) to = x->client; break;
        case 'afil': *(AF **) to = x->file; break;
        case 'acnv': *(LBConverter **) to = x->converter; break;
        case '#frm': { int64_t v[2]; uint32_t k = 16; if (!pcm(&x->f) && !AudioFileGetProperty(x->file, 'pnfo', &k, v)) *(int64_t *) to = v[0]; else { k = 8; AudioFileGetProperty(x->file, 'pcnt', &k, v); *(int64_t *) to = v[0] * (x->file->f.fpp ? x->file->f.fpp : 1); } break; }
        case 'fmps': n = 4; AudioFileGetProperty(x->file, 'pkub', &n, to); break;
        case 'cmps': *(uint32_t *) to = x->client.bpp; break;
        case 'iobs': *(uint32_t *) to = kBlock * x->client.bpf; break;
        case 'xpti': n = 16; DONE(x, AudioFileGetProperty(x->file, 'pnfo', &n, to));
        default: memset(to, 0, n);
    }
    DONE(x, 0);
}
EXPORT OSStatus ExtAudioFileSetProperty(XF *x, uint32_t id, uint32_t size, const void *from) {
    if (!from) return -50; FILE_(x); if (LBTraceFiles()) { char t[5] = {0}; pb32(t, id); fprintf(stderr, "LB_EXTAUDIOFILE set %s, %u bytes\n", t, size); }
    switch (id) {
        case 'cfmt': if (size < sizeof(LBStream)) DONE(x, kExtSize); { OSStatus e = setClient(x, from); if (LBTraceFiles()) { const LBStream *f = from; fprintf(stderr, "LB_EXTAUDIOFILE client %.0f Hz %u ch %u bit flags %x: %d\n", f->rate, f->channels, f->bits, f->flags, e); } DONE(x, e); }
        case 'fclo': DONE(x, x->writing ? AudioFileSetProperty(x->file, 'cmap', size, from) : kPermission);
        case 'cclo': case 'accf': case 'iobs': case 'iobf': case 'cman': DONE(x, 0); // (the client's layout is taken as the file's order)
        case 'xpti': DONE(x, AudioFileSetProperty(x->file, 'pnfo', size, from));
    }
    DONE(x, kExtProperty);
}
