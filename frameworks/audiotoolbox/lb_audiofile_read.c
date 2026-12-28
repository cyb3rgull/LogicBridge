// LogicBridge: AudioFile, what stands in a file: AIFF, AIFC, WAVE, RF64/BW64, CAF, Sun/NeXT, MP3, ADTS and MPEG-4.
#include "lb_audiofile.h"
#include "lb_flac.h"

static double be80(const uint8_t *b) { int e = (b[0] & 0x7f) << 8 | b[1]; uint64_t m = be64(b + 2); return m ? ldexp((double) m, e - 16383 - 63) * (b[0] & 0x80 ? -1 : 1) : 0; }
static void bigLayout(AF *a, Chunk *c) { // an AudioChannelLayout in big-endian order
    uint32_t n = be32(c->data + 8);
    if (n > 64 || layoutSize(n) > c->size) return;
    a->layoutSize = layoutSize(n);
    for (uint32_t i = 0; i < a->layoutSize / 4; i++) a->layout[i] = be32(c->data + 4 * i);
}

// ---- AIFF
static OSStatus openAIFF(AF *a, int64_t end) {
    uint8_t h[12]; LBReadAt(a->fd, h, 12, 0); a->type = be32(h + 8);
    int64_t at = 12; int known = 0;
    while (at + 8 <= end) {
        uint8_t b[8]; if (LBReadAt(a->fd, b, 8, at) != 8) break;
        uint32_t id = be32(b); int64_t size = be32(b + 4), has = size > end - at - 8 ? end - at - 8 : size;
        Chunk *c = LBAddChunk(a, id, at + 8, has);
        if (id == 'COMM') {
            uint8_t m[24] = {0}; LBReadAt(a->fd, m, size > 22 ? 22 : size, at + 8);
            uint32_t n = be16(m), bits = be16(m + 6), kind = a->type == 'AIFC' && size >= 22 ? be32(m + 18) : 'NONE'; double rate = be80(m + 8);
            uint32_t whole = bits % 8 ? 0x10 : 8; // packed, or aligned high
            if (n == 0 || n > 1024) return kInvalid;
            if (kind == 'NONE' || kind == 'twos') a->f = linear(rate, n, bits, 4 | 2 | whole);
            else if (kind == 'sowt') a->f = linear(rate, n, bits, 4 | whole);
            else if (kind == 'raw ') a->f = linear(rate, n, 8, 8);
            else if (kind == 'fl32' || kind == 'FL32') a->f = linear(rate, n, 32, 1 | 2 | 8);
            else if (kind == 'fl64' || kind == 'FL64') a->f = linear(rate, n, 64, 1 | 2 | 8);
            else if (kind == 'in24') a->f = linear(rate, n, 24, 4 | 2 | 8);
            else if (kind == 'in32') a->f = linear(rate, n, 32, 4 | 2 | 8);
            else if (kind == 'ulaw' || kind == 'ULAW') a->f = (LBStream) {rate, 'ulaw', 0, n, 1, n, n, 0, 0};
            else if (kind == 'alaw' || kind == 'ALAW') a->f = (LBStream) {rate, 'alaw', 0, n, 1, n, n, 0, 0};
            else if (kind == 'ima4') a->f = (LBStream) {rate, 'ima4', 0, 34 * n, 64, 0, n, 0, 0};
            else return kFormat;
            known = 1;
        } else if (id == 'SSND') {
            uint8_t o[4] = {0}; LBReadAt(a->fd, o, 4, at + 8);
            a->start = at + 16 + be32(o); a->bytes = has - 8 - be32(o); if (a->bytes < 0) a->bytes = 0;
        } else if (id == 'CHAN' && size >= 12 && LBLoadChunk(a, c)) bigLayout(a, c);
        at += 8 + size + (size & 1);
    }
    return known ? 0 : kInvalid;
}

// ---- WAVE, RF64, BW64
static OSStatus openWave(AF *a, int64_t end) {
    uint8_t h[12]; LBReadAt(a->fd, h, 12, 0); a->type = be32(h) == 'RIFF' ? 'WAVE' : be32(h);
    int64_t at = 12, big = -1; int known = 0;
    while (at + 8 <= end) {
        uint8_t b[8]; if (LBReadAt(a->fd, b, 8, at) != 8) break;
        uint32_t id = be32(b); int64_t size = le32(b + 4);
        if (id == 'data' && size == 0xffffffff) size = big >= 0 ? big : end - at - 8;
        int64_t has = size > end - at - 8 ? end - at - 8 : size;
        LBAddChunk(a, id, at + 8, has);
        if (id == 'ds64' && size >= 24) { uint8_t d[24]; LBReadAt(a->fd, d, 24, at + 8); big = (int64_t) le64(d + 8); }
        else if (id == 'fmt ') {
            uint8_t m[40] = {0}; LBReadAt(a->fd, m, size > 40 ? 40 : size, at + 8);
            uint32_t tag = le16(m), n = le16(m + 2), block = le16(m + 12), bits = le16(m + 14), mask = 0; double rate = le32(m + 4);
            if (n == 0 || n > 1024) return kInvalid;
            if (tag == 0xfffe && size >= 40) { mask = le32(m + 20); tag = le16(m + 24); if (le16(m + 18) && le16(m + 18) < bits) bits = le16(m + 18); }
            uint32_t width = block / n;
            if (tag == 1 && width) { a->f = linear(rate, n, width * 8, width == 1 ? 8 : 4 | (bits == width * 8 ? 8 : 0x10)); a->f.bits = bits; }
            else if (tag == 3 && width) a->f = linear(rate, n, width * 8, 1 | 8);
            else if (tag == 6 || tag == 7) a->f = (LBStream) {rate, tag == 7 ? 'ulaw' : 'alaw', 0, n, 1, n, n, 0, 0};
            else if (tag == 0x55) a->f = (LBStream) {rate, '.mp3', 0, 0, rate < 32000 ? 576 : 1152, 0, n, 0, 0};
            else if ((tag == 2 || tag == 0x11) && block > 7 * n) a->f = (LBStream) {rate, 0x6d730000 | tag, 0, block, tag == 2 ? 2 + (block - 7 * n) * 2 / n : 1 + (block - 4 * n) * 2 / n, 0, n, 0, 0};
            else return kFormat;
            if (mask && (uint32_t) __builtin_popcount(mask) == n) { memset(a->layout, 0, sizeof a->layout); a->layout[0] = 1 << 16; a->layout[1] = mask; a->layoutSize = 32; }
            known = 1;
        } else if (id == 'data') { a->start = at + 8; a->bytes = has; }
        at += 8 + size + (size & 1);
    }
    return known ? 0 : kInvalid;
}

// ---- CAF
static int64_t varint(const uint8_t **p, const uint8_t *e) {
    int64_t v = 0; while (*p < e) { uint8_t b = *(*p)++; v = v << 7 | (b & 0x7f); if (!(b & 0x80)) break; } return v;
}
static OSStatus openCAF(AF *a, int64_t end) {
    int64_t at = 8; int known = 0; a->type = 'caff';
    while (at + 12 <= end) {
        uint8_t b[12]; if (LBReadAt(a->fd, b, 12, at) != 12) break;
        uint32_t id = be32(b); int64_t size = (int64_t) be64(b + 4);
        if (size == -1 || size > end - at - 12) size = end - at - 12;
        if (size < 0) return kInvalid;
        Chunk *c = LBAddChunk(a, id, at + 12, size);
        if (id == 'desc' && size >= 32 && LBLoadChunk(a, c)) {
            const uint8_t *d = c->data; a->f = (LBStream) {bed(d), be32(d + 8), be32(d + 12), be32(d + 16), be32(d + 20), 0, be32(d + 24), be32(d + 28), 0};
            if (a->f.channels == 0 || a->f.channels > 1024) return kInvalid;
            if (pcm(&a->f)) { uint32_t k = a->f.flags; a->f.flags = (k & 1 ? 1 : 4) | (k & 2 ? 0 : 2) | (a->f.bpp / a->f.channels * 8 == a->f.bits ? 8 : 0x10); a->f.bpf = a->f.bpp; }
            known = 1;
        } else if (id == 'data') { a->start = at + 16; a->bytes = size >= 4 ? size - 4 : 0; }
        else if (id == 'chan' && size >= 12 && LBLoadChunk(a, c)) bigLayout(a, c);
        else if (id == 'kuki' && LBLoadChunk(a, c)) { a->cookie = malloc((size_t) size + 1); memcpy(a->cookie, c->data, (size_t) size); a->cookieSize = (uint32_t) size; }
        at += 12 + size;
    }
    Chunk *k = LBFindChunk(a, 'pakt', 0);
    if (known && k && k->size >= 24 && LBLoadChunk(a, k)) {
        const uint8_t *p = k->data, *e = p + k->size; int64_t n = (int64_t) be64(p), o = 0;
        a->valid = (int64_t) be64(p + 8); a->priming = (int32_t) be32(p + 16); a->remainder = (int32_t) be32(p + 20); p += 24;
        if (!a->f.bpp || !a->f.fpp) for (int64_t i = 0; i < n && p < e; i++) {
            uint32_t s = a->f.bpp ? a->f.bpp : (uint32_t) varint(&p, e), q = a->f.fpp ? a->f.fpp : (uint32_t) varint(&p, e);
            if (!LBAddPacket(a, o, s, q)) break; o += s;
        }
        if (a->packets) { // not more than the packets hold
            int64_t all = 0; if (a->f.fpp) all = a->packets * a->f.fpp; else for (int64_t i = 0; i < a->packets; i++) all += a->packet[i].frames;
            if (a->priming < 0 || a->priming > all) a->priming = 0; if (a->valid < 0 || a->valid > all - a->priming) a->valid = all - a->priming; int64_t rest = all - a->priming - a->valid; a->remainder = rest > INT32_MAX ? INT32_MAX : (int32_t) rest;
        }
    }
    return known ? 0 : kInvalid;
}

static OSStatus openAU(AF *a, int64_t end) {
    uint8_t h[24]; if (LBReadAt(a->fd, h, 24, 0) != 24) return kInvalid;
    a->type = 'NeXT'; a->start = be32(h + 4); if (a->start > end) return kInvalid;
    a->bytes = be32(h + 8) == 0xffffffff || be32(h + 8) > end - a->start ? end - a->start : be32(h + 8);
    uint32_t k = be32(h + 12), n = be32(h + 20); double r = be32(h + 16); if (n == 0 || n > 1024) return kInvalid;
    if (k == 1 || k == 27) a->f = (LBStream) {r, k == 1 ? 'ulaw' : 'alaw', 0, n, 1, n, n, 0, 0};
    else if (k >= 2 && k <= 5) a->f = linear(r, n, (k - 1) * 8, 4 | 2 | 8);
    else if (k == 6 || k == 7) a->f = linear(r, n, k == 6 ? 32 : 64, 1 | 2 | 8);
    else return kFormat;
    return 0;
}

// ---- MP3 and ADTS: every frame is a packet
typedef struct { uint32_t size, frames, channels, kind, head; double rate; } Frame;
static int mp3Frame(const uint8_t *b, Frame *f) {
    static const uint16_t kb[2][3][15] = {
        {{0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448}, {0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384}, {0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320}},
        {{0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256}, {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160}, {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160}}};
    static const uint16_t hz[3] = {44100, 48000, 32000};
    uint32_t h = be32(b), v = h >> 19 & 3, l = h >> 17 & 3, k = h >> 12 & 15, s = h >> 10 & 3, pad = h >> 9 & 1;
    if (h >> 21 != 0x7ff || v == 1 || l == 0 || k == 0 || k == 15 || s == 3) return 0;
    uint32_t layer = 4 - l, bits = kb[v == 3 ? 0 : 1][layer - 1][k]; double r = hz[s] / (v == 3 ? 1.0 : v == 2 ? 2.0 : 4.0);
    f->frames = layer == 1 ? 384 : layer == 2 || v == 3 ? 1152 : 576; f->rate = r; f->channels = (h >> 6 & 3) == 3 ? 1 : 2; f->kind = layer; f->head = 0;
    f->size = layer == 1 ? (uint32_t) (12000.0 * bits / r + pad) * 4 : (uint32_t) (f->frames / 8 * 1000.0 * bits / r) + pad;
    return f->size > 4;
}
static const uint32_t kRates[13] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};
static int adtsFrame(const uint8_t *b, Frame *f) {
    if (b[0] != 0xff || (b[1] & 0xf6) != 0xf0) return 0;
    uint32_t s = b[2] >> 2 & 15; if (s > 12) return 0;
    f->head = b[1] & 1 ? 7 : 9; f->size = (uint32_t) (b[3] & 3) << 11 | (uint32_t) b[4] << 3 | b[5] >> 5; f->rate = kRates[s];
    f->channels = (uint32_t) (b[2] & 1) << 2 | b[3] >> 6; f->kind = (b[2] >> 6) + 1u; f->frames = 1024; return f->size > f->head;
}
static void encoderDelay(AF *a, const uint8_t *m) { // of LAME's note in the first frame
    uint32_t d = (uint32_t) (m[21] << 16 | m[22] << 8 | m[23]); if (!d) return;
    a->priming = (int32_t) (d >> 12) + 529; a->remainder = (int32_t) (d & 0xfff) - 529; if (a->remainder < 0) a->remainder = 0;
}
static OSStatus openFrames(AF *a, int64_t end, int64_t at) {
    int64_t room = 1 << 20, base = 0, have = 0, begin = at, lost = 0; int kind = 0; uint8_t *buf = malloc((size_t) room);
    while (at + 9 <= end && buf) {
        if (at < base || at + 9 > base + have) { base = at; have = LBReadAt(a->fd, buf, room, at); if (have < 9) break; }
        const uint8_t *b = buf + (at - base); Frame f;
        if (kind != 2 && mp3Frame(b, &f)) {
            if (!kind) {
                uint8_t q[4]; Frame g; // the next frame confirms the first
                if (at + f.size + 4 <= end && (LBReadAt(a->fd, q, 4, at + f.size) != 4 || !mp3Frame(q, &g) || g.kind != f.kind || g.rate != f.rate)) { at++; if (++lost > 65536) break; continue; }
                kind = 1; a->type = f.kind == 1 ? 'MPG1' : f.kind == 2 ? 'MPG2' : 'MPG3';
                a->f = (LBStream) {f.rate, f.kind == 1 ? '.mp1' : f.kind == 2 ? '.mp2' : '.mp3', 0, 0, f.frames, 0, f.channels, 0, 0}; begin = at;
                uint8_t g200[200] = {0}; LBReadAt(a->fd, g200, 200, at); int v1 = (g200[1] >> 3 & 3) == 3;
                const uint8_t *t = g200 + 4 + (v1 ? (f.channels == 1 ? 17 : 32) : (f.channels == 1 ? 9 : 17));
                if (f.kind == 3 && (!memcmp(t, "Xing", 4) || !memcmp(t, "Info", 4))) { // no sound in it
                    uint32_t has = be32(t + 4); const uint8_t *m = t + 8 + (has & 1 ? 4 : 0) + (has & 2 ? 4 : 0) + (has & 4 ? 100 : 0) + (has & 8 ? 4 : 0);
                    encoderDelay(a, m); at += f.size; begin = at; continue;
                }
            }
            if (at + f.size > end) break;
            if (!LBAddPacket(a, at - begin, f.size, f.frames)) break; at += f.size;
        } else if (kind != 1 && adtsFrame(b, &f)) {
            if (!kind) { kind = 2; a->type = 'adts'; a->f = (LBStream) {f.rate, 'aac ', f.kind, 0, 1024, 0, f.channels, 0, 0}; begin = at; }
            if (at + f.size > end) break;
            if (!LBAddPacket(a, at + f.head - begin, f.size - f.head, 1024)) break; at += f.size;
        } else if (!memcmp(b, "TAG", 3) || !memcmp(b, "APETAG", 6)) break;
        else { at++; if (++lost > (kind ? 65536 : 1 << 20)) break; }
    }
    free(buf); a->start = begin; a->bytes = at - begin;
    return kind && a->packets ? 0 : kType;
}

// ---- FLAC: a frame ends where one follows that has the next number and whose bytes before it add up
static OSStatus openFLAC(AF *a, int64_t end, int64_t at) {
    uint8_t h[4], info[34]; int have = 0, last = 0; at += 4;
    while (!last) {
        if (LBReadAt(a->fd, h, 4, at) != 4) return kInvalid; int64_t n = h[1] << 16 | h[2] << 8 | h[3]; last = h[0] >> 7;
        if (!(h[0] & 0x7f) && n >= 34) { if (LBReadAt(a->fd, info, 34, at + 4) != 34) return kInvalid; have = 1; } at += 4 + n; if (at > end) return kInvalid;
    }
    if (!have || end - at > (int64_t) 2 << 30) return kInvalid;
    uint32_t rate = be32(info + 10) >> 12, ch = (info[12] >> 1 & 7) + 1, bits = ((info[12] & 1u) << 4 | info[13] >> 4) + 1, biggest = be16(info + 2); if (!rate) return kInvalid;
    a->type = 'flac'; a->f = (LBStream) {rate, 'flac', bits == 16 ? 1 : bits == 20 ? 2 : bits == 24 ? 3 : bits == 32 ? 4 : 0, 0, be16(info) == biggest ? biggest : 0, 0, ch, 0, 0}; a->start = at;
    a->valid = (int64_t) (info[13] & 15) << 32 | be32(info + 14); a->cookie = calloc(1, 38 + 64); a->cookie[3] = 34; memcpy(a->cookie + 4, info, 34); a->cookieSize = 38; a->cookie[0] = 0x80;
    int64_t n = end - at; uint8_t *b = malloc((size_t) n + 64); if (!b) return -108; n = LBReadAt(a->fd, b, n, at); LBFlacHead f, g; int counted, other;
    for (int64_t o = 0; o < n && LBFlacHeader(b + o, n - o, &f, &counted);) {
        int64_t e = o + f.head + 1, next = f.at + (counted ? 1 : f.frames);
        for (;; e++) { uint8_t *p = e < n ? memchr(b + e, 0xff, (size_t) (n - e)) : NULL; e = p ? p - b : n; if (!p || (LBFlacHeader(b + e, n - e, &g, &other) && other == counted && g.at == next && LBFlacSum(b + o, e - o - 2) == be16(b + e - 2))) break; }
        if (e >= n) { // no frame follows as it should: the end, or something broken. The next one that can be told takes over, what is missing is silent
            int64_t s = o + f.head + 1; for (;; s++) { uint8_t *p = s < n ? memchr(b + s, 0xff, (size_t) (n - s)) : NULL; s = p ? p - b : n; if (!p || (LBFlacHeader(b + s, n - s, &g, &other) && other == counted && g.at >= next && g.at - f.at <= (a->valid > 0 ? a->valid : INT64_MAX / 2) && (!g.rate || g.rate == rate) && g.channels == f.channels)) break; }
            if (s < n) {
                if (!LBAddPacket(a, o, (uint32_t) (s - o), f.frames)) break; int64_t lost = counted ? (g.at - f.at - 1) * f.frames : g.at - f.at - f.frames;
                while (lost > 0) { uint32_t most = a->f.fpp ? a->f.fpp : 4096, k = lost > most ? most : (uint32_t) lost; if (!LBAddPacket(a, s, 0, k)) { lost = -1; break; } lost -= k; } if (lost < 0) break; o = s; continue;
            }
        }
        if (!LBAddPacket(a, o, (uint32_t) (e - o), f.frames)) break; o = e;
    }
    free(b); a->bytes = n; int64_t all = 0; for (int64_t i = 0; i < a->packets; i++) all += a->packet[i].frames; if (a->valid <= 0 || a->valid > all) a->valid = all;
    a->remainder = a->f.fpp ? (int32_t) (a->packets * a->f.fpp - a->valid) : (int32_t) (all - a->valid); return a->packets ? 0 : kInvalid;
}

// ---- MPEG-4: the first sound track
typedef struct { int64_t at, end; } Box;
static int box(AF *a, Box in, uint32_t id, int index, Box *out) {
    for (int64_t at = in.at; at + 8 <= in.end;) {
        uint8_t b[16] = {0}; if (LBReadAt(a->fd, b, 16, at) < 8) return 0;
        int64_t size = be32(b), head = 8;
        if (size == 1) { size = (int64_t) be64(b + 8); head = 16; } else if (size == 0) size = in.end - at;
        if (size < head) return 0;
        if (be32(b + 4) == id && index-- == 0) { *out = (Box) {at + head, at + size > in.end ? in.end : at + size}; return 1; }
        at += size;
    }
    return 0;
}
static uint8_t *boxData(AF *a, Box in, uint32_t id, int64_t *size) { // (16 zero bytes behind it)
    Box b; *size = 0; if (!box(a, in, id, 0, &b) || b.end - b.at > (256 << 20)) return NULL;
    uint8_t *p = calloc(1, (size_t) (b.end - b.at) + 64); if (!p || LBReadAt(a->fd, p, b.end - b.at, b.at) != b.end - b.at) { free(p); return NULL; }
    *size = b.end - b.at; return p;
}
static uint32_t expandable(const uint8_t **p) { uint32_t v = 0; for (int i = 0; i < 4; i++) { uint8_t b = *(*p)++; v = v << 7 | (b & 0x7f); if (!(b & 0x80)) break; } return v; }
static void decoderConfig(AF *a, const uint8_t *p, const uint8_t *e) { // of an elementary stream descriptor
    if (p >= e || *p != 3) return;
    p++; expandable(&p); uint32_t fl = p[2]; p += 3; if (fl & 0x80) p += 2; if (fl & 0x40) p += 1 + *p; if (fl & 0x20) p += 2;
    if (p >= e || *p != 4) return;
    p++; expandable(&p); if (*p == 0x6b || *p == 0x69) { a->f.format = '.mp3'; a->f.fpp = 1152; a->f.flags = 0; } p += 13;
    if (p >= e || *p != 5) return;
    p++; expandable(&p); uint32_t object = p[0] >> 3, rate = (uint32_t) (p[0] & 7) << 1 | p[1] >> 7, ch = p[1] >> 3 & 15;
    a->f.flags = object; if (rate < 13) a->f.rate = kRates[rate]; if (ch >= 1 && ch <= 7) a->f.channels = ch == 7 ? 8 : ch;
    if (object == 5 || object == 29) { a->f.format = object == 5 ? 'aach' : 'aacp'; a->f.fpp = 2048; a->f.flags = 0; }
}
static OSStatus soundTrack(AF *a, Box moov, Box trak, Box mdia) {
    Box minf, stbl, udta, meta, ilst, item; int64_t n;
    uint8_t *md = boxData(a, mdia, 'mdhd', &n); double scale = md ? (md[0] == 1 ? be32(md + 20) : be32(md + 12)) : 0; free(md);
    if (!box(a, mdia, 'minf', 0, &minf) || !box(a, minf, 'stbl', 0, &stbl)) return kInvalid;
    uint8_t *sd = boxData(a, stbl, 'stsd', &n); if (!sd || n < 44) { free(sd); return kInvalid; }
    uint32_t codec = be32(sd + 12), version = be16(sd + 24), channels = be16(sd + 32); double rate = be32(sd + 40) >> 16;
    a->f = (LBStream) {rate > 0 ? rate : scale, codec == 'mp4a' ? 'aac ' : codec == 'fLaC' ? 'flac' : codec, codec == 'mp4a' ? 2 : 0, 0, codec == 'alac' || codec == 'fLaC' ? 4096 : 1024, 0, channels, 0, 0};
    for (int64_t o = 44 + (version == 1 ? 16 : version == 2 ? 36 : 0); o + 8 <= n;) {
        uint32_t s = be32(sd + o), id = be32(sd + o + 4); if (s < 12 || o + s > n) break;
        if (id == 'esds' || (id == 'alac' && codec == 'alac') || id == 'dfLa') {
            free(a->cookie); a->cookieSize = s - 12; a->cookie = calloc(1, s + 64); memcpy(a->cookie, sd + o + 12, s - 12); const uint8_t *c = a->cookie;
            if (id == 'alac' && s >= 36) { uint32_t b = c[5]; a->f.fpp = be32(c); a->f.flags = b == 16 ? 1 : b == 20 ? 2 : b == 24 ? 3 : b == 32 ? 4 : 0; a->f.channels = c[9]; a->f.rate = be32(c + 20); }
            if (id == 'esds') decoderConfig(a, c, c + a->cookieSize);
        }
        o += s;
    }
    free(sd); if (a->f.channels == 0 || a->f.channels > 64 || a->f.rate <= 0) return kInvalid;
    int64_t nz, nc, no, nt; int wide = 0;
    uint8_t *sz = boxData(a, stbl, 'stsz', &nz), *sc = boxData(a, stbl, 'stsc', &nc), *co = boxData(a, stbl, 'stco', &no), *ts = boxData(a, stbl, 'stts', &nt);
    if (!co) { co = boxData(a, stbl, 'co64', &no); wide = 1; }
    if (sz && sc && co && nz >= 12 && nc >= 20 && no >= 8) {
        uint32_t fixed = be32(sz + 4), count = be32(sz + 8), chunks = be32(co + 4), runs = be32(sc + 4), s = 0, run = 0;
        if (!fixed && count > (nz - 12) / 4) count = (uint32_t) ((nz - 12) / 4);
        if (chunks > (no - 8) / (wide ? 8 : 4)) chunks = (uint32_t) ((no - 8) / (wide ? 8 : 4));
        if (runs > (nc - 8) / 12) runs = (uint32_t) ((nc - 8) / 12);
        uint32_t times = ts && nt >= 8 ? be32(ts + 4) : 0, time = 0, left; if (times > (nt - 8) / 8) times = nt >= 8 ? (uint32_t) ((nt - 8) / 8) : 0;
        left = times ? be32(ts + 8) : 0;
        for (uint32_t c = 0; c < chunks && s < count; c++) {
            while (run + 1 < runs && be32(sc + 8 + 12 * (run + 1)) <= c + 1) run++;
            int64_t p = wide ? (int64_t) be64(co + 8 + 8 * (int64_t) c) : be32(co + 8 + 4 * (int64_t) c);
            for (uint32_t k = be32(sc + 12 + 12 * run); k && s < count; k--, s++) {
                uint32_t size = fixed ? fixed : be32(sz + 12 + 4 * (int64_t) s), frames = a->f.fpp;
                while (time < times && !left) { time++; left = time < times ? be32(ts + 8 + 8 * time) : 0; }
                if (time < times) { uint32_t d = be32(ts + 12 + 8 * time); frames = scale > 0 ? (uint32_t) (d * a->f.rate / scale + 0.5) : d; left--; }
                if (!LBAddPacket(a, p, size, frames)) { s = count; break; } p += size; a->bytes += size;
            }
        }
    }
    free(sz); free(sc); free(co); free(ts);
    // how much of it is to be heard: iTunes' note
    if (box(a, moov, 'udta', 0, &udta) && box(a, udta, 'meta', 0, &meta)) {
        meta.at += 4;
        if (box(a, meta, 'ilst', 0, &ilst)) for (int k = 0; box(a, ilst, '----', k, &item); k++) {
            int64_t q, w; uint8_t *d = boxData(a, item, 'data', &q), *name = boxData(a, item, 'name', &w); unsigned x, pr, re; unsigned long long v;
            if (d && name && q > 40 && !memcmp(name + 4, "iTunSMPB", 8) && sscanf((char *) d + 8, "%x %x %x %llx", &x, &pr, &re, &v) == 4) { a->priming = (int32_t) pr; a->remainder = (int32_t) re; a->valid = (int64_t) v; }
            free(d); free(name);
        }
    }
    Box edts; uint8_t *ed = !a->valid && box(a, trak, 'edts', 0, &edts) ? boxData(a, edts, 'elst', &n) : NULL; // or the list of what is to be played
    if (ed && n >= 20 && be32(ed + 4) >= 1 && scale > 0) {
        int64_t q, wide = ed[0] == 1 && n >= 28, length = wide ? (int64_t) be64(ed + 8) : be32(ed + 8), from = wide ? (int64_t) be64(ed + 16) : (int32_t) be32(ed + 12); uint8_t *mv = boxData(a, moov, 'mvhd', &q); double unit = mv && q >= 24 ? (mv[0] == 1 ? be32(mv + 20) : be32(mv + 12)) : 0; free(mv);
        int64_t all = 0; for (int64_t i = 0; i < a->packets; i++) all += a->packet[i].frames;
        if (from >= 0 && unit > 0) { a->priming = (int32_t) (from * a->f.rate / scale + 0.5); a->valid = (int64_t) (length * a->f.rate / unit + 0.5); if (a->valid > all - a->priming) a->valid = all - a->priming; if (a->valid <= 0) a->valid = a->priming = 0; else a->remainder = (int32_t) (a->packets * a->f.fpp - a->priming - a->valid); }
    }
    free(ed);
    if (!a->valid && a->packets && a->f.fpp && a->packet[a->packets - 1].frames < a->f.fpp) { a->remainder = (int32_t) (a->f.fpp - a->packet[a->packets - 1].frames); a->valid = a->packets * a->f.fpp - a->remainder; } // (a last packet that is not full)
    a->mp4 = 1; return a->packets ? 0 : kInvalid;
}
static OSStatus openMP4(AF *a, int64_t end) {
    Box all = {0, end}, moov, trak, mdia; uint8_t h[12]; LBReadAt(a->fd, h, 12, 0); a->type = be32(h + 8) == 'M4A ' || be32(h + 8) == 'M4B ' ? 'm4af' : 'mp4f';
    if (!box(a, all, 'moov', 0, &moov)) return kInvalid;
    for (int i = 0; box(a, moov, 'trak', i, &trak); i++) {
        int64_t n; if (!box(a, trak, 'mdia', 0, &mdia)) continue;
        uint8_t *hd = boxData(a, mdia, 'hdlr', &n); uint32_t kind = hd && n >= 12 ? be32(hd + 8) : 0; free(hd);
        if (kind == 'soun') return soundTrack(a, moov, trak, mdia);
    }
    return kType;
}

OSStatus LBParseFile(AF *a) {
    int64_t end = a->fileEnd = LBSizeOf(a->fd); if (end < 0) return -36;
    uint8_t h[12] = {0}; int64_t at = 0; LBReadAt(a->fd, h, 12, 0); uint32_t k = be32(h), kind = be32(h + 8); OSStatus err;
    if (k == 'FORM' && (kind == 'AIFF' || kind == 'AIFC')) err = openAIFF(a, end);
    else if ((k == 'RIFF' || k == 'RF64' || k == 'BW64') && kind == 'WAVE') err = openWave(a, end);
    else if (k == 'caff') err = openCAF(a, end);
    else if (k == '.snd') err = openAU(a, end);
    else if (be32(h + 4) == 'ftyp') err = openMP4(a, end);
    else if (end < 16) err = kInvalid;
    else {
        if (!memcmp(h, "ID3", 3)) at = 10 + ((h[6] & 0x7f) << 21 | (h[7] & 0x7f) << 14 | (h[8] & 0x7f) << 7 | (h[9] & 0x7f)) + (h[5] & 0x10 ? 10 : 0);
        uint8_t m[4] = {0}; LBReadAt(a->fd, m, 4, at); err = !memcmp(m, "fLaC", 4) ? openFLAC(a, end, at) : openFrames(a, end, at);
    }
    if (!err && !a->start && !a->mp4 && !a->packets) a->start = end; // (no sound yet)
    if (!err && (a->valid || a->priming || a->remainder)) { // what a file says about its length is not more than its packets hold
        int64_t all = 0; if (a->f.fpp) all = (a->packet || !a->f.bpp ? a->packets : a->bytes / a->f.bpp) * a->f.fpp; else for (int64_t i = 0; i < a->packets; i++) all += a->packet[i].frames;
        if (a->priming < 0 || a->priming > all) a->priming = 0; if (a->valid < 0 || a->valid > all - a->priming) a->valid = all - a->priming; if (a->remainder < 0 || a->remainder > all - a->priming - a->valid) a->remainder = (int32_t) fmin((double) (all - a->priming - a->valid), INT32_MAX);
    }
    a->fileEnd = end; return err;
}
