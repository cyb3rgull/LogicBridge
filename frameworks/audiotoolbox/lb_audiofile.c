// LogicBridge: AudioFile of the guest AudioToolbox: AIFF, AIFC, WAVE, RF64/BW64 and CAF read and written; more kinds are read (lb_audiofile_read.c).
//
// Everything here was a stub that answered "not implemented". Exported and bounced files had no header, and Logic took them for empty.
// The sound of a file never moves: what stands before it is written in place, all other chunks behind it when the file is flushed.
#include "lb_audiofile.h"
#include "lb_codec.h"
typedef unsigned char Bool8;

int LBTraceFiles(void) { static int t = -1; if (t < 0) t = getenv("LB_TRACE_AUDIOFILE") != NULL; return t; }
static const char *cc(uint32_t v) { static _Thread_local char t[4][5]; static _Thread_local int k; char *s = t[k++ & 3]; pb32(s, v); s[4] = 0; for (int i = 0; i < 4; i++) if (s[i] < 32 || s[i] > 126) s[i] = '?'; return s; }
// What AudioFileOpenWithCallbacks() opens has numbers from kCalled on instead of a descriptor.
typedef struct { void *user; OSStatus (*read)(void *, int64_t, uint32_t, void *, uint32_t *); int64_t (*size)(void *); int used; } Called;
enum { kCalled = 1 << 28, kCalls = 256 }; static Called sCalled[kCalls]; static pthread_mutex_t sCalledLock = PTHREAD_MUTEX_INITIALIZER;
int64_t LBReadAt(int fd, void *to, int64_t n, int64_t at) {
    int64_t done = 0;
    if (fd >= kCalled) {
        Called *c = &sCalled[fd - kCalled];
        while (done < n) { uint32_t want = n - done > (1 << 24) ? 1 << 24 : (uint32_t) (n - done), got = 0; OSStatus e = c->read(c->user, at + done, want, (char *) to + done, &got); done += got > want ? want : got; if (e || !got) break; }
        return done;
    }
    while (done < n) {
        ssize_t k = pread(fd, (char *) to + done, (size_t) (n - done > (1 << 24) ? 1 << 24 : n - done), at + done);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) break;
        done += k;
    }
    return done;
}
int64_t LBSizeOf(int fd) { struct stat s; return fd >= kCalled ? sCalled[fd - kCalled].size(sCalled[fd - kCalled].user) : fstat(fd, &s) ? -1 : s.st_size; }
static OSStatus writeAt(int fd, const void *from, int64_t n, int64_t at) {
    while (n > 0) {
        ssize_t k = pwrite(fd, from, (size_t) (n > (1 << 24) ? 1 << 24 : n), at);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return errno == ENOSPC ? -34 : -36;
        from = (const char *) from + k; at += k; n -= k;
    }
    return 0;
}

// ---- chunks
Chunk *LBAddChunk(AF *a, uint32_t id, int64_t at, int64_t size) {
    if (a->chunks == a->room) { a->room = a->room * 2 + 16; a->chunk = realloc(a->chunk, (size_t) a->room * sizeof(Chunk)); }
    Chunk *c = a->chunk + a->chunks++; *c = (Chunk) {id, at, size, NULL, 0}; return c;
}
int LBLoadChunk(AF *a, Chunk *c) {
    if (c->data) return 1;
    if (c->size < 0 || c->size > (256 << 20)) return 0;
    c->data = malloc((size_t) c->size + 1);
    if (!c->data || LBReadAt(a->fd, c->data, c->size, c->at) != c->size) { free(c->data); c->data = NULL; return 0; }
    return 1;
}
Chunk *LBFindChunk(AF *a, uint32_t id, uint32_t index) {
    for (int i = 0; i < a->chunks; i++) if (!a->chunk[i].gone && a->chunk[i].id == id && index-- == 0) return a->chunk + i;
    return NULL;
}
static int ownChunk(const AF *a, uint32_t id) { // what the file object itself keeps
    if (isAIFF(a)) return id == 'COMM' || id == 'SSND' || id == 'FVER' || id == 'FLLR' || id == 'CHAN';
    if (isWave(a)) return id == 'fmt ' || id == 'data' || id == 'fact' || id == 'ds64' || id == 'FLLR' || id == 'JUNK';
    if (a->type == 'caff') return id == 'desc' || id == 'data' || id == 'free' || id == 'pakt' || id == 'kuki' || id == 'chan';
    return 1;
}
// Whether a chunk behind the sound is written again when what follows the sound changes. In a file of someone else that is all of it: its format, layout or
// cookie may stand there. (The table of packets and free space are made anew.)
static int goesBack(const AF *a, const Chunk *c) {
    if (c->gone || (c->at >= 0 && c->at <= a->start)) return 0; if (a->made) return !ownChunk(a, c->id);
    if (c->id == 'FLLR' || c->id == 'JUNK' || c->id == 'free' || c->id == 'SSND' || c->id == 'data') return 0;
    return !(c->id == 'pakt' && a->type == 'caff' && a->packet && (!a->f.bpp || !a->f.fpp));
}
static void dropChunk(AF *a, Chunk *c) { c->gone = 1; a->tail = a->dirty = 1; }
static void setData(AF *a, Chunk *c, const void *data, int64_t size) {
    uint8_t *p = malloc((size_t) size + 1); if (size) memcpy(p, data, (size_t) size); free(c->data); c->data = p; c->size = size; a->tail = a->dirty = 1;
}
static void setChunk(AF *a, uint32_t id, const void *data, int64_t size) { // the only one with this id; no data: none
    Chunk *c = LBFindChunk(a, id, 0);
    if (c && (size == 0 || (c->at >= 0 && c->at < a->start))) { dropChunk(a, c); c = NULL; }
    if (size) setData(a, c ? c : LBAddChunk(a, id, -1, 0), data, size);
}

// ---- layouts
static const struct { uint32_t tag; uint8_t label[12]; } kLayouts[] = {
    {100u << 16 | 1, {42}}, {101u << 16 | 2, {1, 2}}, {103u << 16 | 2, {38, 39}}, {104u << 16 | 2, {204, 205}}, {105u << 16 | 2, {206, 207}}, {106u << 16 | 2, {208, 209}},
    {107u << 16 | 4, {200, 201, 202, 203}}, {108u << 16 | 4, {1, 2, 5, 6}}, {109u << 16 | 5, {1, 2, 5, 6, 3}}, {110u << 16 | 6, {1, 2, 5, 6, 3, 9}}, {111u << 16 | 8, {1, 2, 5, 6, 3, 9, 10, 11}},
    {113u << 16 | 3, {1, 2, 3}}, {114u << 16 | 3, {3, 1, 2}}, {115u << 16 | 4, {1, 2, 3, 9}}, {116u << 16 | 4, {3, 1, 2, 9}}, {117u << 16 | 5, {1, 2, 3, 5, 6}}, {118u << 16 | 5, {1, 2, 5, 6, 3}},
    {119u << 16 | 5, {1, 3, 2, 5, 6}}, {120u << 16 | 5, {3, 1, 2, 5, 6}}, {121u << 16 | 6, {1, 2, 3, 4, 5, 6}}, {122u << 16 | 6, {1, 2, 5, 6, 3, 4}}, {123u << 16 | 6, {1, 3, 2, 5, 6, 4}},
    {124u << 16 | 6, {3, 1, 2, 5, 6, 4}}, {125u << 16 | 7, {1, 2, 3, 4, 5, 6, 9}}, {126u << 16 | 8, {1, 2, 3, 4, 5, 6, 7, 8}}, {127u << 16 | 8, {3, 7, 8, 1, 2, 5, 6, 4}}, {128u << 16 | 8, {1, 2, 3, 4, 5, 6, 33, 34}},
    {131u << 16 | 3, {1, 2, 9}}, {133u << 16 | 3, {1, 2, 4}}, {134u << 16 | 4, {1, 2, 4, 9}}, {135u << 16 | 5, {1, 2, 4, 5, 6}}, {136u << 16 | 4, {1, 2, 3, 4}}, {137u << 16 | 5, {1, 2, 3, 4, 9}},
    {138u << 16 | 5, {1, 2, 5, 6, 4}}, {139u << 16 | 6, {1, 2, 5, 6, 3, 9}}, {140u << 16 | 7, {1, 2, 5, 6, 3, 33, 34}}, {141u << 16 | 6, {3, 1, 2, 5, 6, 9}}, {142u << 16 | 7, {3, 1, 2, 5, 6, 9, 4}},
    {143u << 16 | 7, {3, 1, 2, 5, 6, 33, 34}}, {144u << 16 | 8, {3, 1, 2, 5, 6, 33, 34, 9}}, {148u << 16 | 7, {1, 2, 5, 6, 3, 7, 8}}, {192u << 16 | 12, {1, 2, 3, 4, 5, 6, 33, 34, 13, 15, 52, 54}},
    {193u << 16 | 10, {1, 2, 3, 4, 5, 6, 33, 34, 49, 51}}, {194u << 16 | 8, {1, 2, 3, 4, 5, 6, 49, 51}}, {195u << 16 | 10, {1, 2, 3, 4, 5, 6, 13, 15, 52, 54}}};
enum { kLayoutCount = sizeof kLayouts / sizeof *kLayouts, kBitmapTag = 1 << 16 };
static uint32_t layoutChannels(const LBLayout *l) { return l->tag == 0 ? l->count : l->tag == kBitmapTag ? (uint32_t) __builtin_popcount(l->bitmap) : l->tag & 0xffff; }
static LBLayout *layoutForTag(uint32_t tag) { // with its descriptions
    uint32_t n = tag & 0xffff; const uint8_t *label = NULL;
    for (int i = 0; i < kLayoutCount; i++) if (kLayouts[i].tag == tag) label = kLayouts[i].label;
    if (!label && ((tag >> 16) != 147 || n == 0 || n > 1024)) return NULL; // (147: discrete channels in order)
    LBLayout *l = calloc(1, layoutSize(n + 1)); l->tag = tag; l->count = n;
    for (uint32_t i = 0; i < n; i++) l->d[i].label = label ? label[i] : 1u << 16 | i;
    return l;
}
static LBLayout *layoutForBitmap(uint32_t bitmap) {
    LBLayout *l = calloc(1, layoutSize(33)); l->bitmap = bitmap;
    for (uint32_t b = 0; b < 32; b++) if (bitmap >> b & 1) l->d[l->count++].label = b + 1;
    return l;
}
static uint32_t layoutBitmap(const LBLayout *l) { // 0 where the channels do not stand in the order of the bits
    if (l->tag == kBitmapTag) return l->bitmap;
    LBLayout *own = l->tag ? layoutForTag(l->tag) : NULL; const LBLayout *x = l->tag ? own : l; uint32_t bits = 0, last = 0;
    for (uint32_t i = 0; x && i < x->count; i++) { uint32_t k = x->d[i].label == 42 ? 3 : x->d[i].label; if (k < 1 || k > 18 || k <= last) { bits = 0; break; } last = k; bits |= 1u << (k - 1); }
    free(own); return bits;
}

// ---- packets of files whose packets differ in size
int LBAddPacket(AF *a, int64_t offset, uint32_t size, uint32_t frames) { // 0: it is not in the file, or there are more of them than bytes
    if (offset < 0 || offset > a->fileEnd - a->start || size > a->fileEnd - a->start - offset || a->packets > a->fileEnd) return 0;
    if (a->packets == a->packetRoom) {
        Packet *more = realloc(a->packet, (size_t) (a->packetRoom * 2 + 1024) * sizeof(Packet)); if (!more) return 0;
        a->packet = more; a->packetRoom = a->packetRoom * 2 + 1024;
    }
    a->packet[a->packets++] = (Packet) {offset, size, frames}; if (size > a->biggest) a->biggest = size;
    return 1;
}
static int64_t packetCount(const AF *a) { return a->packet || !a->f.bpp ? a->packets : a->bytes / a->f.bpp; }
static int64_t frameCount(const AF *a) {
    if (a->f.fpp) return packetCount(a) * a->f.fpp;
    int64_t n = 0; for (int64_t i = 0; i < a->packets; i++) n += a->packet[i].frames; return n;
}
static int64_t validFrames(const AF *a) { return a->valid > 0 ? a->valid : frameCount(a) - a->priming - a->remainder; }

// ---- the head of a new file: everything before the sound
#define HEAD 4096
static int writes(uint32_t type, const LBStream *f) { // whether such a file can hold this
    if (!f || f->channels < 1 || f->channels > 64 || !(f->rate > 0)) return 0;
    if (type == 'caff' && !pcm(f)) return 1;
    if (type == 'm4af' || type == 'mp4f') return LBCodecKind(f->format) == 'aac ' || f->format == 'alac';
    if (!pcm(f) || (f->flags & 0x20) || !f->bpf || f->bpp != f->bpf || f->bpp % f->channels) return 0;
    uint32_t width = f->bpp / f->channels, flt = f->flags & 1, sign = f->flags & 4, big = width == 1 || f->flags & 2;
    if (width != 1 && width != 2 && width != 3 && width != 4 && width != 8) return 0;
    if (type == 'caff') return 1;
    if (type == 'AIFF') return !flt && big && sign && width <= 4;
    if (type == 'AIFC') return flt ? big && width >= 4 : f->flags & 2 || width == 1 ? sign && width <= 4 : width == 2 && sign;
    return (width == 1 || !big) && (flt ? width >= 4 : width == 1 ? !sign : sign && width <= 4);
}
static int isMP4(const AF *a) { return a->type == 'm4af' || a->type == 'mp4f'; }
static void pb80(uint8_t *b, double v) { memset(b, 0, 10); if (v <= 0) return; int e; double m = frexp(v, &e); pb16(b, (uint32_t) (e + 16382)); pb64(b + 2, (uint64_t) ldexp(m, 64)); }
static uint8_t *put(uint8_t *p, uint32_t id, uint32_t size, int big) { pb32(p, id); if (big) pb32(p + 4, size); else pl32(p + 4, size); return p + 8; }
static uint32_t header(AF *a, uint8_t *h, int64_t end) { // (end: of the file) returns its length
    memset(h, 0, HEAD); uint8_t *p = h; const LBStream *f = &a->f; uint32_t n = f->channels, width = f->bpf / n; int64_t frames = f->bpf ? a->bytes / f->bpf : 0;
    if (isAIFF(a)) {
        p = put(p, 'FORM', (uint32_t) (end - 8), 1); pb32(p, a->type); p += 4;
        if (a->type == 'AIFC') { p = put(p, 'FVER', 4, 1); pb32(p, 0xA2805140); p += 4; }
        uint32_t kind = f->flags & 1 ? (width == 8 ? 'fl64' : 'fl32') : width > 1 && !(f->flags & 2) ? 'sowt' : 'NONE';
        const char *name = kind == 'fl64' ? "64-bit floating point" : kind == 'fl32' ? "32-bit floating point" : kind == 'sowt' ? "" : "not compressed";
        uint32_t text = 1 + (uint32_t) strlen(name); text += text & 1; uint32_t size = a->type == 'AIFC' ? 22 + text : 18;
        p = put(p, 'COMM', size, 1); pb16(p, n); pb32(p + 2, (uint32_t) frames); pb16(p + 6, f->bits); pb80(p + 8, f->rate);
        if (size > 18) { pb32(p + 18, kind); p[22] = (uint8_t) strlen(name); memcpy(p + 23, name, strlen(name)); }
        p += size;
        if (a->layoutSize) { p = put(p, 'CHAN', a->layoutSize, 1); for (uint32_t i = 0; i < a->layoutSize / 4; i++, p += 4) pb32(p, a->layout[i]); }
        if (a->aligned) { uint32_t gap = HEAD - (uint32_t) (p - h) - 16; put(p, 'FLLR', gap - 8, 1); p += gap; }
        p = put(p, 'SSND', (uint32_t) (a->bytes + 8), 1); return (uint32_t) (p + 8 - h);
    }
    if (isWave(a)) {
        int big = a->type != 'WAVE'; p = put(p, big ? a->type : 'RIFF', big ? 0xffffffff : (uint32_t) (end - 8), 0); pb32(p, 'WAVE'); p += 4;
        if (big) { p = put(p, 'ds64', 28, 0); pl64(p, (uint64_t) (end - 8)); pl64(p + 8, (uint64_t) a->bytes); pl64(p + 16, (uint64_t) frames); p += 28; }
        uint32_t mask = a->layoutSize ? layoutBitmap((LBLayout *) a->layout) : 0, tag = f->flags & 1 ? 3 : 1, rate = (uint32_t) (f->rate + 0.5); int ext = n > 2 || (mask && mask != 3 && mask != 4) || f->bits != width * 8;
        p = put(p, 'fmt ', ext ? 40 : 16, 0); pl16(p, ext ? 0xfffe : tag); pl16(p + 2, n); pl32(p + 4, rate); pl32(p + 8, rate * f->bpf); pl16(p + 12, f->bpf); pl16(p + 14, width * 8);
        if (ext) { static const uint8_t rest[14] = {0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71}; pl16(p + 16, 22); pl16(p + 18, f->bits); pl32(p + 20, mask); pl16(p + 24, tag); memcpy(p + 26, rest, 14); }
        p += ext ? 40 : 16;
        if (a->aligned) { uint32_t gap = HEAD - (uint32_t) (p - h) - 8; put(p, 'FLLR', gap - 8, 0); p += gap; }
        p = put(p, 'data', big ? 0xffffffff : (uint32_t) a->bytes, 0); return (uint32_t) (p - h);
    }
    if (isMP4(a)) { // the sound in one box, its description behind it (lb_m4a.c)
        p = put(p, 'ftyp', 24, 1); *(uint32_t *) (p - 8) = 0; pb32(p - 8, 32); pb32(p - 4, 'ftyp'); pb32(p, a->type == 'm4af' ? 'M4A ' : 'mp42'); pb32(p + 8, 'M4A '); pb32(p + 12, 'mp42'); pb32(p + 16, 'isom'); p += 24;
        pb32(p, 1); pb32(p + 4, 'mdat'); pb64(p + 8, (uint64_t) (a->bytes + 16)); return (uint32_t) (p + 16 - h);
    }
    pb32(p, 'caff'); pb16(p + 4, 1); p += 8;
    pb32(p, 'desc'); pb64(p + 4, 32); p += 12; pbd(p, f->rate); pb32(p + 8, f->format); pb32(p + 12, pcm(f) ? (f->flags & 1) | (f->flags & 2 ? 0 : 2) : f->flags);
    pb32(p + 16, f->bpp); pb32(p + 20, f->fpp); pb32(p + 24, n); pb32(p + 28, f->bits); p += 32;
    if (a->layoutSize) { pb32(p, 'chan'); pb64(p + 4, a->layoutSize); p += 12; for (uint32_t i = 0; i < a->layoutSize / 4; i++, p += 4) pb32(p, a->layout[i]); }
    if (a->cookieSize && a->cookieSize < 1500) { pb32(p, 'kuki'); pb64(p + 4, a->cookieSize); memcpy(p + 12, a->cookie, a->cookieSize); p += 12 + a->cookieSize; }
    if (a->aligned) { uint32_t gap = HEAD - (uint32_t) (p - h) - 16; pb32(p, 'free'); pb64(p + 4, gap - 12); p += gap; }
    pb32(p, 'data'); pb64(p + 4, (uint64_t) (a->bytes + 4)); return (uint32_t) (p + 16 - h);
}

// ---- writing out what is not sound
static OSStatus loadTail(AF *a) { // the chunks behind the sound, before anything grows over them
    for (int i = 0; i < a->chunks; i++) { Chunk *c = a->chunk + i; if (c->at > a->start && goesBack(a, c) && !LBLoadChunk(a, c)) return -108; }
    return 0;
}
static OSStatus writeChunk(AF *a, uint32_t id, const void *data, int64_t size, int64_t *end) {
    uint8_t h[12]; int caf = a->type == 'caff', n = caf ? 12 : 8; if (caf) { pb32(h, id); pb64(h + 4, (uint64_t) size); } else put(h, id, (uint32_t) size, isAIFF(a));
    OSStatus err = writeAt(a->fd, h, n, *end); if (!err && size) err = writeAt(a->fd, data, size, *end + n); *end += n + size;
    if (!caf && size & 1) { if (!err) err = writeAt(a->fd, "", 1, *end); ++*end; }
    return err;
}
static OSStatus writePacketTable(AF *a, int64_t *end) {
    uint8_t *t = malloc((size_t) (24 + a->packets * 10)), *p = t + 24; if (!t) return -108;
    pb64(t, (uint64_t) a->packets); pb64(t + 8, (uint64_t) validFrames(a)); pb32(t + 16, (uint32_t) a->priming); pb32(t + 20, (uint32_t) a->remainder);
    for (int64_t i = 0; i < a->packets; i++) for (int w = 0; w < 2; w++) {
        if (w ? a->f.fpp : a->f.bpp) continue;
        uint32_t v = w ? a->packet[i].frames : a->packet[i].size; int q = v >> 28 ? 5 : v >> 21 ? 4 : v >> 14 ? 3 : v >> 7 ? 2 : 1;
        while (q--) *p++ = (uint8_t) ((v >> 7 * q & 0x7f) | (q ? 0x80 : 0));
    }
    OSStatus err = writeChunk(a, 'pakt', t, p - t, end); free(t); return err;
}
static OSStatus sizesOnly(AF *a) { // in a head that someone else has written
    uint8_t v[8]; Chunk *c; OSStatus err = 0; uint64_t frames = a->f.bpf ? (uint64_t) (a->bytes / a->f.bpf) : 0;
    if (isAIFF(a)) {
        pb32(v, (uint32_t) (a->fileEnd - 8)); err = writeAt(a->fd, v, 4, 4);
        if (!err && a->f.bpf && (c = LBFindChunk(a, 'COMM', 0))) { pb32(v, (uint32_t) frames); err = writeAt(a->fd, v, 4, c->at + 2); }
        if (!err && (c = LBFindChunk(a, 'SSND', 0))) { pb32(v, (uint32_t) (a->start + a->bytes - c->at)); err = writeAt(a->fd, v, 4, c->at - 4); }
    } else if (a->type == 'WAVE') {
        pl32(v, (uint32_t) (a->fileEnd - 8)); err = writeAt(a->fd, v, 4, 4); if (!err && LBFindChunk(a, 'data', 0)) { pl32(v, (uint32_t) a->bytes); err = writeAt(a->fd, v, 4, a->start - 4); }
    } else if (isWave(a)) {
        uint8_t d[24]; pl64(d, (uint64_t) (a->fileEnd - 8)); pl64(d + 8, (uint64_t) a->bytes); pl64(d + 16, frames); if ((c = LBFindChunk(a, 'ds64', 0)) && c->size >= 24) err = writeAt(a->fd, d, 24, c->at);
    } else if (a->type == 'caff' && LBFindChunk(a, 'data', 0)) { pb64(v, (uint64_t) (a->bytes + 4)); err = writeAt(a->fd, v, 8, a->start - 12); }
    return err;
}
static OSStatus flushFile(AF *a) {
    if (!a->writable || (!a->dirty && !a->tail)) return 0;
    OSStatus err = 0; int64_t end = a->start + a->bytes; int caf = a->type == 'caff';
    if (!caf && !isMP4(a) && end & 1) { if (a->tail || end >= a->fileEnd) err = writeAt(a->fd, "", 1, end); end++; }
    if (a->tail && !err) {
        if ((err = loadTail(a))) return err;
        Chunk *table = caf && a->packet && (!a->f.bpp || !a->f.fpp) ? LBFindChunk(a, 'pakt', 0) : NULL; if (table) table->gone = 1; // (made anew behind the sound)
        int k = 0;
        for (int i = 0; i < a->chunks; i++) { // what was taken out before the sound becomes free space
            Chunk *c = a->chunk + i; if (!c->gone) { a->chunk[k++] = *c; continue; }
            if (c->at >= 0 && c->at < a->start) { uint8_t id[4]; pb32(id, caf ? 'free' : isWave(a) ? 'JUNK' : 'FLLR'); writeAt(a->fd, id, 4, c->at - (caf ? 12 : 8)); }
            free(c->data);
        }
        a->chunks = k;
        if (caf && a->packet && (!a->f.bpp || !a->f.fpp)) err = writePacketTable(a, &end);
        if (isMP4(a)) err = LBWriteMoov(a, validFrames(a), &end);
        for (int i = 0; i < a->chunks && !err; i++) {
            Chunk *c = a->chunk + i; if (!goesBack(a, c)) { if (c->at > a->start) c->gone = 1; continue; }
            c->at = end + (caf ? 12 : 8); err = writeChunk(a, c->id, c->data, c->size, &end);
        }
        if (!err && ftruncate(a->fd, end)) err = -36;
        a->fileEnd = end;
    }
    if (end > a->fileEnd) a->fileEnd = end;
    if (!err && a->made) { uint8_t h[HEAD]; uint32_t n = header(a, h, a->fileEnd); err = n == a->start ? writeAt(a->fd, h, n, 0) : kInvalid; }
    else if (!err) err = sizesOnly(a);
    if (!err) a->dirty = a->tail = 0;
    return err;
}

// ---- opening, making, closing
static AF *newFile(int fd) {
    AF *a = calloc(1, sizeof *a); a->magic = 'LBaf'; a->fd = fd;
    pthread_mutexattr_t r; pthread_mutexattr_init(&r); pthread_mutexattr_settype(&r, PTHREAD_MUTEX_RECURSIVE); pthread_mutex_init(&a->lock, &r); pthread_mutexattr_destroy(&r); return a;
}
static void freeFile(AF *a) {
    if (a->fd >= kCalled) sCalled[a->fd - kCalled].used = 0; else close(a->fd); for (int i = 0; i < a->chunks; i++) free(a->chunk[i].data);
    free(a->cookie); free(a->chunk); free(a->packet); if (a->info) CFRelease(a->info); pthread_mutex_destroy(&a->lock); a->magic = 0; free(a);
}
int LBPathOf(CFURLRef url, char *path) { return url && CFURLGetFileSystemRepresentation(url, true, (uint8_t *) path, 4096); }
static OSStatus openError(void) { return errno == ENOENT || errno == ENOTDIR ? -43 : errno == EACCES || errno == EPERM || errno == EROFS ? kPermission : errno == EEXIST ? -48 : errno == ENOSPC ? -34 : errno == EMFILE ? -42 : kInvalid; }
static OSStatus openPath(const char *path, int permission, AF **out) {
    *out = NULL; int fd = open(path, permission == 1 ? O_RDONLY : O_RDWR); if (fd < 0) return openError();
    struct stat s; if (fstat(fd, &s) || !S_ISREG(s.st_mode)) { close(fd); return kInvalid; }
    AF *a = newFile(fd); a->writable = permission != 1; OSStatus err = LBParseFile(a);
    if (a->type != 'AIFF' && a->type != 'AIFC' && !isWave(a) && a->type != 'caff') a->writable = 0; // (only these are changed in place: an MPEG-4 file is written once, others are read only)
    if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE open %s: %d %s %s %.0f Hz %u ch %u bit, sound at %lld, %lld bytes, %lld packets\n", path, err, cc(a->type), cc(a->f.format), a->f.rate, a->f.channels, a->f.bits, a->start, a->bytes, packetCount(a));
    if (err) { freeFile(a); return err; }
    *out = a; return 0;
}
EXPORT OSStatus AudioFileOpenWithCallbacks(void *user, void *read, void *write, void *size, void *setSize, uint32_t hint, AF **out) { // (for reading; `write` and `setSize` are not used)
    if (!out) return -50; *out = NULL; if (!read || !size) return -50; int k = 0;
    pthread_mutex_lock(&sCalledLock); while (k < kCalls && sCalled[k].used) k++; if (k < kCalls) sCalled[k].used = 1; pthread_mutex_unlock(&sCalledLock); if (k == kCalls) return -42;
    sCalled[k].user = user; *(void **) &sCalled[k].read = read; *(void **) &sCalled[k].size = size; AF *a = newFile(kCalled + k); a->writable = 0; OSStatus err = LBParseFile(a);
    if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE open by callbacks: %d %s %s %.0f Hz %u ch, %lld bytes\n", err, cc(a->type), cc(a->f.format), a->f.rate, a->f.channels, a->bytes); if (err) { freeFile(a); return err; } *out = a; return 0;
}
EXPORT OSStatus AudioFileOpenURL(CFURLRef url, int8_t permission, uint32_t hint, AF **out) {
    char path[4096]; if (!out) return -50; *out = NULL; return LBPathOf(url, path) ? openPath(path, permission, out) : -43;
}
extern int FSRefMakePath(const void *, uint8_t *, uint32_t) __attribute__((weak_import));
EXPORT OSStatus AudioFileOpen(const void *ref, int8_t permission, uint32_t hint, AF **out) {
    char path[4096]; if (!out) return -50; *out = NULL; return FSRefMakePath && !FSRefMakePath(ref, (uint8_t *) path, sizeof path) ? openPath(path, permission, out) : -43;
}
EXPORT OSStatus AudioFileCreateWithURL(CFURLRef url, uint32_t type, const LBStream *f, uint32_t flags, AF **out) {
    char path[4096]; if (!out || !f) return -50; *out = NULL; if (!LBPathOf(url, path)) return -43;
    OSStatus err = type != 'AIFF' && type != 'AIFC' && type != 'WAVE' && type != 'RF64' && type != 'BW64' && type != 'caff' && type != 'm4af' && type != 'mp4f' ? kType : writes(type, f) ? 0 : kFormat; AF *a = NULL;
    if (!err) { // (1: an existing file is erased, 2: the sound need not begin at a page)
        int fd = open(path, O_RDWR | O_CREAT | (flags & 1 ? O_TRUNC : O_EXCL), 0644);
        if (fd < 0) err = openError();
        else {
            a = newFile(fd); a->writable = a->made = a->dirty = 1; a->type = type; a->f = *f; a->f.reserved = 0; a->aligned = !(flags & 2); if (!pcm(f)) a->f.bpf = 0;
            if (!pcm(f) && (!f->bpp || !f->fpp)) a->packet = malloc(sizeof(Packet) * (size_t) (a->packetRoom = 1024));
            uint8_t h[HEAD]; a->start = a->fileEnd = header(a, h, 0); if ((err = flushFile(a))) { freeFile(a); a = NULL; }
        }
    }
    if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE create %s: %d %s %s %.0f Hz %u ch %u bit, format flags %x, flags %x\n", path, err, cc(type), cc(f->format), f->rate, f->channels, f->bits, f->flags, flags);
    *out = a; return err;
}
#define FILE_(a) if (!(a) || (a)->magic != 'LBaf') return -38; pthread_mutex_lock(&(a)->lock)
#define DONE(a, r) do { OSStatus r_ = (r); pthread_mutex_unlock(&(a)->lock); return r_; } while (0)
EXPORT OSStatus AudioFileClose(AF *a) {
    FILE_(a); if (a->packet && a->made) a->tail = 1;
    OSStatus err = flushFile(a); pthread_mutex_unlock(&a->lock);
    if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE close %s, %lld bytes: %d\n", cc(a->type), a->bytes, err);
    freeFile(a); return err;
}
EXPORT OSStatus AudioFileOptimize(AF *a) { FILE_(a); if (!a->writable) DONE(a, kPermission); a->tail = a->dirty = 1; DONE(a, flushFile(a)); }

// ---- the sound
EXPORT OSStatus AudioFileReadBytes(AF *a, Bool8 cache, int64_t from, uint32_t *n, void *to) {
    if (!n || !to) return -50; FILE_(a); int64_t want = *n; *n = 0;
    if (a->mp4) DONE(a, kOperation); if (from < 0) DONE(a, -40); if (from >= a->bytes) DONE(a, want ? -39 : 0);
    *n = (uint32_t) LBReadAt(a->fd, to, want > a->bytes - from ? a->bytes - from : want, a->start + from); DONE(a, 0);
}
static OSStatus store(AF *a, const void *from, int64_t n, int64_t at) {
    if (!a->writable) return kPermission; if (at < 0) return -40;
    if (at + n > (a->type == 'WAVE' || isAIFF(a) ? 0xffffffffll - a->start - 8 : INT64_MAX)) return kBig;
    if (at + n > a->bytes) for (int i = 0; i < a->chunks; i++) if (a->chunk[i].at > a->start || a->chunk[i].at < 0) { OSStatus e = loadTail(a); if (e) return e; a->tail = 1; break; }
    OSStatus err = writeAt(a->fd, from, n, a->start + at); if (err) return err;
    if (at + n > a->bytes) { a->bytes = at + n; a->dirty = 1; }
    if (a->start + a->bytes > a->fileEnd) a->fileEnd = a->start + a->bytes;
    return a->defer || a->tail || a->packet ? 0 : flushFile(a); // (the sizes in the head follow at once: others read the file meanwhile)
}
EXPORT OSStatus AudioFileWriteBytes(AF *a, Bool8 cache, int64_t at, uint32_t *n, const void *from) {
    if (!n || (!from && *n)) return -50; FILE_(a); if (a->mp4 || a->packet) DONE(a, kOperation); OSStatus err = store(a, from, *n, at); if (err) *n = 0; DONE(a, err);
}
EXPORT OSStatus AudioFileReadPacketData(AF *a, Bool8 cache, uint32_t *bytes, LBPacket *d, int64_t from, uint32_t *n, void *to) {
    if (!n || !bytes) return -50; FILE_(a); uint32_t room = *bytes, want = *n, done = 0, used = 0; *n = *bytes = 0; int64_t all = packetCount(a);
    if (from < 0) DONE(a, kPacketOffset); if (from >= all) DONE(a, want ? -39 : 0);
    if (!a->packet) {
        uint32_t b = a->f.bpp; if (!b) DONE(a, kFormat); if (to && want > room / b) want = room / b; if (want > all - from) want = (uint32_t) (all - from); if (!want) DONE(a, kSize);
        int64_t got = to ? LBReadAt(a->fd, to, (int64_t) want * b, a->start + from * b) : (int64_t) want * b; *n = (uint32_t) (got / b); *bytes = *n * b;
        if (d) for (uint32_t i = 0; i < *n; i++) d[i] = (LBPacket) {(int64_t) i * b, 0, b};
        DONE(a, 0);
    }
    while (done < want && from + done < all) { // packets that lie side by side are read at once
        const Packet *p = a->packet + from + done; uint32_t k = 0, sum = 0; if (p->size > room - used) break;
        while (done + k < want && from + done + k < all && p[k].size <= room - used - sum && p[k].offset == p->offset + sum) { if (d) d[done + k] = (LBPacket) {used + sum, a->f.fpp ? 0 : p[k].frames, p[k].size}; sum += p[k++].size; }
        if (to && LBReadAt(a->fd, (char *) to + used, sum, a->start + p->offset) != sum) break;
        done += k; used += sum;
    }
    *n = done; *bytes = used; DONE(a, done || !want ? 0 : kSize);
}
EXPORT OSStatus AudioFileReadPackets(AF *a, Bool8 cache, uint32_t *bytes, LBPacket *d, int64_t from, uint32_t *n, void *to) {
    if (!a || a->magic != 'LBaf') return -38; if (!n) return -50;
    uint32_t room = (a->packet ? a->biggest : a->f.bpp) * *n; OSStatus e = AudioFileReadPacketData(a, cache, &room, d, from, n, to); if (bytes) *bytes = room; return e;
}
EXPORT OSStatus AudioFileWritePackets(AF *a, Bool8 cache, uint32_t bytes, const LBPacket *d, int64_t at, uint32_t *n, const void *from) {
    if (!n || (!from && bytes)) return -50; FILE_(a); OSStatus err = 0; if (a->mp4) DONE(a, kOperation);
    if (!a->packet) {
        uint32_t b = a->f.bpp; if (!b) DONE(a, kFormat); if ((int64_t) *n * b > bytes) *n = bytes / b;
        if ((err = at < 0 ? kPacketOffset : store(a, from, (int64_t) *n * b, at * b))) *n = 0; DONE(a, err);
    }
    if (!d) DONE(a, -50); if (at != a->packets) DONE(a, kPacketOffset);
    for (uint32_t i = 0; i < *n; i++) { int64_t o = a->bytes; if ((err = store(a, (const char *) from + d[i].start, d[i].size, o))) { *n = i; break; } if (!LBAddPacket(a, o, d[i].size, d[i].frames ? d[i].frames : a->f.fpp)) { err = d[i].size ? -108 : -50; *n = i; break; } }
    DONE(a, err);
}

// ---- user data: the chunks themselves
EXPORT OSStatus AudioFileCountUserData(AF *a, uint32_t id, uint32_t *n) { if (!n) return -50; FILE_(a); *n = 0; while (LBFindChunk(a, id, *n)) ++*n; DONE(a, *n ? 0 : kChunk); }
EXPORT OSStatus AudioFileGetUserDataSize(AF *a, uint32_t id, uint32_t index, uint32_t *size) { if (!size) return -50; FILE_(a); Chunk *c = LBFindChunk(a, id, index); *size = c ? (uint32_t) c->size : 0; DONE(a, c ? 0 : kChunk); }
EXPORT OSStatus AudioFileGetUserData(AF *a, uint32_t id, uint32_t index, uint32_t *size, void *to) {
    if (!size || !to) return -50; FILE_(a); Chunk *c = LBFindChunk(a, id, index); if (!c) DONE(a, kChunk); if (*size > c->size) *size = (uint32_t) c->size;
    if (c->data) memcpy(to, c->data, *size); else if (LBReadAt(a->fd, to, *size, c->at) != *size) DONE(a, -36); DONE(a, 0);
}
static OSStatus later(AF *a) { return a->defer ? 0 : flushFile(a); }
EXPORT OSStatus AudioFileSetUserData(AF *a, uint32_t id, uint32_t index, uint32_t size, const void *data) {
    if (size && !data) return -50; FILE_(a); if (!a->writable) DONE(a, kPermission); if (ownChunk(a, id)) DONE(a, kOperation);
    Chunk *c = LBFindChunk(a, id, index); if (!c) { if (index && !LBFindChunk(a, id, index - 1)) DONE(a, kChunk); setData(a, LBAddChunk(a, id, -1, 0), data, size); DONE(a, later(a)); }
    if (c->at < 0 || c->at > a->start) { setData(a, c, data, size); DONE(a, later(a)); }
    if (c->size == size) { free(c->data); c->data = NULL; DONE(a, writeAt(a->fd, data, size, c->at)); } // (before the sound there is no room to grow)
    LBAddChunk(a, 0, c->at, c->size)->gone = 1; c = LBFindChunk(a, id, index); c->at = -1; setData(a, c, data, size); DONE(a, later(a));
}
EXPORT OSStatus AudioFileRemoveUserData(AF *a, uint32_t id, uint32_t index) {
    FILE_(a); if (!a->writable) DONE(a, kPermission); if (ownChunk(a, id)) DONE(a, kOperation); Chunk *c = LBFindChunk(a, id, index); if (!c) DONE(a, kChunk); dropChunk(a, c); DONE(a, later(a));
}

// ---- the text about a file
typedef struct { uint8_t *p; int64_t n; uint32_t count; } Text;
static void grow(Text *t, const void *b, int64_t n) { t->p = realloc(t->p, (size_t) (t->n + n + 1)); memcpy(t->p + t->n, b, (size_t) n); t->n += n; }
static void remember(CFMutableDictionaryRef d, const char *key, const void *bytes, int64_t n) {
    while (n > 0 && ((const char *) bytes)[n - 1] == 0) n--;
    CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8), s = n > 0 ? CFStringCreateWithBytes(NULL, bytes, n, kCFStringEncodingUTF8, false) : NULL; if (!s && n > 0) s = CFStringCreateWithBytes(NULL, bytes, n, kCFStringEncodingISOLatin1, false);
    if (k && s) CFDictionarySetValue(d, k, s); if (k) CFRelease(k); if (s) CFRelease(s);
}
static const struct { uint32_t id; const char *key; } kWaveInfo[] = {{'INAM', "title"}, {'IART', "artist"}, {'IPRD', "album"}, {'ICMT', "comments"}, {'ICOP', "copyright"}, {'ICRD', "year"}, {'IGNR', "genre"}, {'ITRK', "track number"}, {'ISFT', "encoding application"}, {'IENG', "composer"}},
    kAIFFInfo[] = {{'NAME', "title"}, {'AUTH', "artist"}, {'(c) ', "copyright"}, {'ANNO', "comments"}};
enum { kWaveInfos = sizeof kWaveInfo / sizeof *kWaveInfo };
static const char kDuration[] = "approximate duration in seconds";
static Chunk *listChunk(AF *a, uint32_t kind) { Chunk *c; for (uint32_t i = 0; (c = LBFindChunk(a, 'LIST', i)); i++) if (LBLoadChunk(a, c) && c->size > 4 && be32(c->data) == kind) return c; return NULL; }
static CFMutableDictionaryRef infoOf(AF *a) {
    if (a->info) return a->info;
    CFMutableDictionaryRef d = a->info = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); Chunk *c;
    if (a->type == 'caff' && (c = LBFindChunk(a, 'info', 0)) && LBLoadChunk(a, c) && c->size >= 4) {
        c->data[c->size] = 0; const char *p = (char *) c->data + 4, *e = (char *) c->data + c->size;
        for (uint32_t n = be32(c->data); n && p < e; n--) { const char *k = p; p += strlen(p) + 1; if (p >= e) break; remember(d, k, p, (int64_t) strlen(p)); p += strlen(p) + 1; }
    } else if (isWave(a) && (c = listChunk(a, 'INFO'))) for (int64_t o = 4; o + 8 <= c->size;) {
        uint32_t id = be32(c->data + o); int64_t n = le32(c->data + o + 4); if (n > c->size - o - 8) break;
        for (int k = 0; k < kWaveInfos; k++) if (kWaveInfo[k].id == id) remember(d, kWaveInfo[k].key, c->data + o + 8, n);
        o += 8 + n + (n & 1);
    } else if (isAIFF(a)) for (int k = 0; k < 4; k++) if ((c = LBFindChunk(a, kAIFFInfo[k].id, 0)) && LBLoadChunk(a, c)) remember(d, kAIFFInfo[k].key, c->data, c->size);
    if (a->f.rate > 0) { char t[40]; snprintf(t, sizeof t, "%.3f", (double) validFrames(a) / a->f.rate); remember(d, kDuration, t, (int64_t) strlen(t)); }
    return d;
}
static int utf8(CFTypeRef v, char *to, long n) {
    if (!v) return 0; if (CFGetTypeID(v) == CFStringGetTypeID()) return CFStringGetCString(v, to, n, kCFStringEncodingUTF8);
    CFStringRef s = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@"), v); int ok = s && CFStringGetCString(s, to, n, kCFStringEncodingUTF8); if (s) CFRelease(s); return ok;
}
static void cafEntry(const void *k, const void *v, void *x) {
    Text *t = x; char key[256], *val = malloc(65536);
    if (utf8(k, key, sizeof key) && strcmp(key, kDuration) && utf8(v, val, 65536)) { grow(t, key, (int64_t) strlen(key) + 1); grow(t, val, (int64_t) strlen(val) + 1); t->count++; }
    free(val);
}
static int textFor(CFDictionaryRef d, const char *key, char *to, long n) { CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8); int ok = utf8(CFDictionaryGetValue(d, k), to, n); CFRelease(k); return ok; }
static OSStatus setInfo(AF *a, CFDictionaryRef d) {
    CFMutableDictionaryRef all = infoOf(a); CFIndex n = CFDictionaryGetCount(d); const void **k = malloc(sizeof(void *) * (size_t) (2 * n + 1)), **v = k + n; Text t = {0}; char *val = malloc(65536);
    CFDictionaryGetKeysAndValues(d, k, v); for (CFIndex i = 0; i < n; i++) CFDictionarySetValue(all, k[i], v[i]); free(k);
    if (a->type == 'caff') { grow(&t, "\0\0\0\0", 4); CFDictionaryApplyFunction(all, cafEntry, &t); pb32(t.p, t.count); setChunk(a, 'info', t.p, t.count ? t.n : 0); }
    else if (isWave(a)) {
        grow(&t, "INFO", 4);
        for (int i = 0; i < kWaveInfos; i++) if (textFor(all, kWaveInfo[i].key, val, 65535)) { uint8_t h[8]; uint32_t l = (uint32_t) strlen(val) + 1; put(h, kWaveInfo[i].id, l, 0); grow(&t, h, 8); grow(&t, val, l + (l & 1)); }
        Chunk *c = listChunk(a, 'INFO');
        if (c) for (int64_t o = 4; o + 8 <= c->size;) { // what has no name here stays (ISRC, ITCH …)
            uint32_t id = be32(c->data + o); int64_t l = le32(c->data + o + 4), whole; int known = 0; if (l > c->size - o - 8) break;
            for (int i = 0; i < kWaveInfos; i++) known |= kWaveInfo[i].id == id; whole = 8 + l + (l & 1);
            if (!known) { grow(&t, c->data + o, 8 + l); if (l & 1) grow(&t, "", 1); } o += whole;
        }
        if (c) dropChunk(a, c); if (t.n > 4) setData(a, LBAddChunk(a, 'LIST', -1, 0), t.p, t.n);
    } else if (isAIFF(a)) for (int i = 0; i < 4; i++) if (textFor(all, kAIFFInfo[i].key, val, 65535)) setChunk(a, kAIFFInfo[i].id, val, (int64_t) strlen(val));
    free(val); free(t.p); return later(a);
}

// ---- markers and regions
typedef struct { double frame; CFStringRef name; int32_t id; uint8_t time[8]; uint32_t type; uint16_t reserved, channel; } Marker; // AudioFileMarker, 40 bytes
_Static_assert(sizeof(Marker) == 40, "AudioFileMarker");
static const uint8_t kNoTime[8] = {255, 255, 255, 255, 255, 255, 255, 255};
static CFStringRef cafName(AF *a, uint32_t id) {
    Chunk *c = LBFindChunk(a, 'strg', 0); if (!c || !LBLoadChunk(a, c) || c->size < 4) return NULL; uint32_t n = be32(c->data); if (4 + 12ll * n > c->size) return NULL; c->data[c->size] = 0;
    for (uint32_t i = 0; i < n; i++) if (be32(c->data + 4 + 12 * i) == id) { int64_t o = 4 + 12ll * n + (int64_t) be64(c->data + 8 + 12 * i); return o >= 4 && o < c->size ? CFStringCreateWithCString(NULL, (char *) c->data + o, kCFStringEncodingUTF8) : NULL; }
    return NULL;
}
static void unpackMarker(AF *a, const uint8_t *p, Marker *m) { // (the subframes are a number)
    *m = (Marker) {bed(p + 4), cafName(a, be32(p + 12)), (int32_t) be32(p + 12), {p[16], p[17], p[18], p[19]}, be32(p), 0, (uint16_t) be32(p + 24)}; uint32_t s = be32(p + 20); memcpy(m->time + 4, &s, 4);
}
static void packMarker(uint8_t *p, const Marker *m) { pb32(p, m->type); pbd(p + 4, m->frame); pb32(p + 12, (uint32_t) m->id); memcpy(p + 16, m->time, 4); pb32(p + 20, le32(m->time + 4)); pb32(p + 24, m->channel); }
static CFStringRef label(AF *a, uint32_t id) { // of a WAVE file's cue point
    Chunk *l = listChunk(a, 'adtl'); if (!l) return NULL; l->data[l->size] = 0;
    for (int64_t o = 4; o + 12 <= l->size;) { int64_t z = le32(l->data + o + 4); if (z > l->size - o - 8) break; if (be32(l->data + o) == 'labl' && le32(l->data + o + 8) == id && z > 4) return CFStringCreateWithCString(NULL, (char *) l->data + o + 12, kCFStringEncodingUTF8); o += 8 + z + (z & 1); }
    return NULL;
}
static uint32_t markers(AF *a, Marker *to, uint32_t room, uint32_t *smpte) { // how many there are; at most `room` are written
    uint32_t n = 0; *smpte = 0; Chunk *c = LBFindChunk(a, a->type == 'caff' ? 'mark' : isAIFF(a) ? 'MARK' : 'cue ', 0); if (!c || !LBLoadChunk(a, c)) return 0;
    if (a->type == 'caff' && c->size >= 8) { *smpte = be32(c->data); n = be32(c->data + 4); if (8 + 28ll * n > c->size) n = (uint32_t) ((c->size - 8) / 28); for (uint32_t i = 0; i < n && i < room; i++) unpackMarker(a, c->data + 8 + 28 * i, to + i); }
    else if (isAIFF(a) && c->size >= 2) {
        const uint8_t *p = c->data + 2, *e = c->data + c->size;
        for (uint32_t k = be16(c->data); k && p + 7 <= e && p + 7 + p[6] <= e; k--, n++) { if (n < room) { to[n] = (Marker) {be32(p + 2), CFStringCreateWithBytes(NULL, p + 7, p[6], kCFStringEncodingISOLatin1, false), be16(p)}; memcpy(to[n].time, kNoTime, 8); } p += 7 + p[6] + !(p[6] & 1); }
    } else if (isWave(a) && c->size >= 4) {
        n = le32(c->data); if (4 + 24ll * n > c->size) n = (uint32_t) ((c->size - 4) / 24);
        for (uint32_t i = 0; i < n && i < room; i++) { const uint8_t *p = c->data + 4 + 24 * i; to[i] = (Marker) {le32(p + 20), label(a, le32(p)), (int32_t) le32(p)}; memcpy(to[i].time, kNoTime, 8); }
    }
    return n;
}
static void cafString(Text *t, Text *s, uint32_t id, CFStringRef name) { char v[1024]; uint8_t e[12]; if (!name || !utf8(name, v, sizeof v)) return; pb32(e, id); pb64(e + 4, (uint64_t) s->n); grow(t, e, 12); grow(s, v, (int64_t) strlen(v) + 1); t->count++; }
static void cafStrings(AF *a, const Marker *m, uint32_t n) { // the names of these are put into the string chunk
    Text t = {0}, s = {0}, all = {0}; Chunk *c = LBFindChunk(a, 'strg', 0); uint8_t h[4]; uint32_t old = c && LBLoadChunk(a, c) && c->size >= 4 && 4 + 12ll * be32(c->data) <= c->size ? be32(c->data) : 0;
    for (uint32_t i = 0; i < old; i++) { uint32_t id = be32(c->data + 4 + 12 * i), j = 0; while (j < n && (uint32_t) m[j].id != id) j++; if (j == n) { CFStringRef x = cafName(a, id); cafString(&t, &s, id, x); if (x) CFRelease(x); } }
    for (uint32_t j = 0; j < n; j++) cafString(&t, &s, (uint32_t) m[j].id, m[j].name);
    pb32(h, t.count); grow(&all, h, 4); if (t.count) { grow(&all, t.p, t.n); grow(&all, s.p, s.n); } setChunk(a, 'strg', all.p, t.count ? all.n : 0); free(all.p); free(t.p); free(s.p);
}
static OSStatus setMarkers(AF *a, const uint8_t *list, uint32_t size) {
    if (size < 8) return kSize; uint32_t n = le32(list + 4); const Marker *m = (const Marker *) (list + 8); if (8 + 40ull * n > size) return kSize; Text t = {0}; uint8_t h[28] = {0}; char v[1024];
    if (a->type == 'caff') { pb32(h, le32(list)); pb32(h + 4, n); grow(&t, h, 8); for (uint32_t i = 0; i < n; i++) { packMarker(h, m + i); grow(&t, h, 28); } setChunk(a, 'mark', t.p, n ? t.n : 0); cafStrings(a, m, n); }
    else if (isAIFF(a)) {
        pb16(h, n); grow(&t, h, 2);
        for (uint32_t i = 0; i < n; i++) { v[0] = 0; if (m[i].name) CFStringGetCString(m[i].name, v, 255, kCFStringEncodingISOLatin1); uint32_t l = (uint32_t) strlen(v); pb16(h, m[i].id > 0 ? (uint32_t) m[i].id : i + 1); pb32(h + 2, (uint32_t) m[i].frame); h[6] = (uint8_t) l; grow(&t, h, 7); grow(&t, v, l + !(l & 1)); }
        setChunk(a, 'MARK', t.p, n ? t.n : 0);
    } else if (isWave(a)) {
        Text names = {0}; grow(&names, "adtl", 4); pl32(h, n); grow(&t, h, 4);
        for (uint32_t i = 0; i < n; i++) {
            uint32_t id = m[i].id > 0 ? (uint32_t) m[i].id : i + 1, at = (uint32_t) m[i].frame; memset(h, 0, 24); pl32(h, id); pl32(h + 4, at); pb32(h + 8, 'data'); pl32(h + 20, at); grow(&t, h, 24);
            if (m[i].name && utf8(m[i].name, v, sizeof v - 1)) { uint32_t l = (uint32_t) strlen(v) + 1; put(h, 'labl', 4 + l, 0); pl32(h + 8, id); grow(&names, h, 12); v[l] = 0; grow(&names, v, l + (l & 1)); }
        }
        setChunk(a, 'cue ', t.p, n ? t.n : 0); Chunk *c = listChunk(a, 'adtl'); if (c) dropChunk(a, c); if (names.n > 4) setData(a, LBAddChunk(a, 'LIST', -1, 0), names.p, names.n); free(names.p);
    } else return kProperty;
    free(t.p); return later(a);
}
// A list of regions: time type, count, then of each {id, name, flags, number of markers, markers}, 24 bytes and 40 for each marker.
static uint32_t regions(AF *a, uint8_t *to, uint32_t room) { // the size of the list; written if it fits
    Chunk *c = a->type == 'caff' ? LBFindChunk(a, 'regn', 0) : NULL; if (!c || !LBLoadChunk(a, c) || c->size < 8) return 8;
    const uint8_t *p = c->data + 8, *e = c->data + c->size, *q = p; uint32_t n = be32(c->data + 4), size = 8, k = 0;
    for (; k < n && q + 12 <= e && 28ll * be32(q + 8) <= e - q - 12; k++) { size += 24 + 40 * be32(q + 8); q += 12 + 28ll * be32(q + 8); }
    if (!to || room < size) return size;
    pl32(to, be32(c->data)); pl32(to + 4, k); to += 8;
    for (; k; k--) { uint32_t m = be32(p + 8); CFStringRef name = cafName(a, be32(p)); memset(to, 0, 24); pl32(to, be32(p)); memcpy(to + 8, &name, 8); pl32(to + 16, be32(p + 4)); pl32(to + 20, m); for (uint32_t i = 0; i < m; i++) unpackMarker(a, p + 12 + 28 * i, (Marker *) (to + 24) + i); p += 12 + 28 * m; to += 24 + 40 * m; }
    return size;
}
static OSStatus setRegions(AF *a, const uint8_t *list, uint32_t size) {
    if (a->type != 'caff') return kProperty; if (size < 8) return kSize; uint32_t n = le32(list + 4), names = 0; const uint8_t *p = list + 8, *e = list + size; Text t = {0}; uint8_t h[28]; Marker *name = calloc(1024, sizeof *name);
    pb32(h, le32(list)); pb32(h + 4, n); grow(&t, h, 8);
    for (uint32_t i = 0; i < n; i++) {
        uint32_t m; if (p + 24 > e || 40ll * (m = le32(p + 20)) > e - p - 24) { free(t.p); free(name); return kSize; }
        pb32(h, le32(p)); pb32(h + 4, le32(p + 16)); pb32(h + 8, m); grow(&t, h, 12); if (names < 1024) { name[names].id = (int32_t) le32(p); memcpy(&name[names++].name, p + 8, 8); }
        for (uint32_t j = 0; j < m; j++) { const Marker *x = (const Marker *) (p + 24) + j; packMarker(h, x); grow(&t, h, 28); if (names < 1024 && x->name) name[names++] = *x; }
        p += 24 + 40 * m;
    }
    setChunk(a, 'regn', t.p, n ? t.n : 0); cafStrings(a, name, names); free(t.p); free(name); return later(a);
}

// ---- properties
static int propertyOf(AF *a, uint32_t id, uint32_t *size, int *write) {
    uint32_t dummy; *write = 0; int w = a->writable;
    switch (id) {
        case 'ffmt': case 'optm': case 'psze': case 'pkub': case 'brat': case 'sbtd': *size = 4; return 1;
        case 'dszp': *size = 4; *write = 1; return 1;
        case 'dfmt': *size = sizeof(LBStream); *write = w; return 1;
        case 'doff': case 'edur': *size = 8; return 1;
        case 'bcnt': case 'pcnt': case 'rsrv': *size = 8; *write = w; return 1;
        case 'mgic': *size = a->cookieSize; *write = w && (a->type == 'caff' || (a->made && isMP4(a))); return a->cookieSize || *write;
        case 'cmap': *size = a->layoutSize > 32 ? a->layoutSize : 32; *write = w; return 1;
        case 'flst': *size = sizeof(LBStream) + 8; return 1;
        case 'info': *size = 8; *write = w; return 1;
        case 'pnfo': *size = 16; *write = w && !pcm(&a->f); return a->valid || a->priming || a->remainder || *write;
        case 'mkls': *size = 8 + 40 * markers(a, NULL, 0, &dummy); *write = w; return 1;
        case 'rgls': *size = regions(a, NULL, 0); *write = w; return a->type == 'caff';
        case 'pkfr': case 'frpk': case 'pkby': case 'bypk': *size = 24; return 1;
    }
    return 0;
}
static OSStatus unknown(uint32_t id) { if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE no property %s\n", cc(id)); return kProperty; }
EXPORT OSStatus AudioFileGetPropertyInfo(AF *a, uint32_t id, uint32_t *size, uint32_t *writable) {
    FILE_(a); uint32_t n; int w; if (!propertyOf(a, id, &n, &w)) DONE(a, unknown(id)); if (size) *size = n; if (writable) *writable = (uint32_t) w; DONE(a, 0);
}
EXPORT OSStatus AudioFileGetProperty(AF *a, uint32_t id, uint32_t *size, void *to) {
    if (!size || !to) return -50; FILE_(a); uint32_t n; int w; if (!propertyOf(a, id, &n, &w) || (id == 'mgic' && !n)) DONE(a, unknown(id));
    if (id == 'mkls') { if (*size < 8) DONE(a, kSize); uint32_t s, room = (*size - 8) / 40, all; memset(to, 0, *size); all = markers(a, (Marker *) ((char *) to + 8), room, &s); if (room > all) room = all; pl32(to, s); pl32((char *) to + 4, room); *size = 8 + 40 * room; DONE(a, 0); }
    if (id == 'cmap' && !a->layoutSize && *size >= 12) n = *size < n ? 12 : n;
    if (*size < n) DONE(a, kSize); *size = n; const LBStream *f = &a->f; uint32_t usual = f->channels == 1 ? 100u << 16 | 1 : f->channels == 2 ? 101u << 16 | 2 : 0;
    switch (id) {
        case 'ffmt': *(uint32_t *) to = a->type; break;
        case 'dfmt': *(LBStream *) to = *f; break;
        case 'optm': *(uint32_t *) to = 1; break;
        case 'dszp': *(uint32_t *) to = (uint32_t) a->defer; break;
        case 'psze': case 'pkub': *(uint32_t *) to = a->packet ? a->biggest : f->bpp; break;
        case 'bcnt': *(int64_t *) to = a->bytes; break;
        case 'pcnt': *(int64_t *) to = packetCount(a); break;
        case 'doff': *(int64_t *) to = a->start; break;
        case 'rsrv': *(double *) to = 0; break;
        case 'edur': *(double *) to = (double) validFrames(a) / f->rate; break;
        case 'brat': { double t = (double) frameCount(a) / f->rate; *(uint32_t *) to = pcm(f) ? (uint32_t) (f->rate * f->bpf * 8) : t > 0 ? (uint32_t) ((double) a->bytes * 8 / t) : 0; break; }
        case 'sbtd': *(int32_t *) to = pcm(f) ? (f->flags & 1 ? -(int32_t) f->bits : (int32_t) f->bits) : f->format == 'alac' && f->flags <= 4 ? (int32_t[]) {0, 16, 20, 24, 32}[f->flags] : 0; break;
        case 'mgic': memcpy(to, a->cookie, n); break;
        case 'cmap': memset(to, 0, n); if (a->layoutSize) memcpy(to, a->layout, a->layoutSize); else *(uint32_t *) to = usual ? usual : 0xffff0000u | f->channels; break;
        case 'flst': *(LBStream *) to = *f; ((uint32_t *) to)[10] = usual; ((uint32_t *) to)[11] = 0; break;
        case 'info': *(CFDictionaryRef *) to = CFDictionaryCreateCopy(NULL, infoOf(a)); break;
        case 'pnfo': ((int64_t *) to)[0] = validFrames(a); ((int32_t *) to)[2] = a->priming; ((int32_t *) to)[3] = a->remainder; break;
        case 'rgls': memset(to, 0, n); regions(a, to, n); break;
        default: { // translations: {frame, packet, frame in the packet} and {byte, packet, byte in the packet, flags}
            struct { int64_t x, packet; uint32_t in, flags; } *t = to; int64_t i = 0, sum = 0;
            if (id == 'pkfr') { if (f->fpp) t->x = t->packet * f->fpp; else { while (i < t->packet && i < a->packets) sum += a->packet[i++].frames; t->x = sum; } }
            else if (id == 'frpk') { if (f->fpp) { t->packet = t->x / f->fpp; t->in = (uint32_t) (t->x % f->fpp); } else { while (i < a->packets && sum + a->packet[i].frames <= t->x) sum += a->packet[i++].frames; t->packet = i; t->in = (uint32_t) (t->x - sum); } }
            else if (id == 'pkby') { t->x = !a->packet ? t->packet * f->bpp : t->packet >= 0 && t->packet < a->packets ? a->packet[t->packet].offset : a->bytes; t->flags = 0; }
            else { if (a->packet) { while (i + 1 < a->packets && a->packet[i + 1].offset <= t->x) i++; t->packet = i; t->in = a->packets ? (uint32_t) (t->x - a->packet[i].offset) : 0; } else if (f->bpp) { t->packet = t->x / f->bpp; t->in = (uint32_t) (t->x % f->bpp); } t->flags = 0; }
        }
    }
    DONE(a, 0);
}
static OSStatus headChanged(AF *a) { if (a->made && !a->aligned) { uint8_t h[HEAD]; a->start = header(a, h, 0); if (a->fileEnd < a->start) a->fileEnd = a->start; } a->dirty = 1; return later(a); }
EXPORT OSStatus AudioFileSetProperty(AF *a, uint32_t id, uint32_t size, const void *from) {
    if (!from) return -50; FILE_(a); uint32_t n; int w; if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFILE set %s, %u bytes\n", cc(id), size);
    if (!propertyOf(a, id, &n, &w)) DONE(a, unknown(id)); if (id == 'dszp') { if (size < 4) DONE(a, kSize); a->defer = *(const uint32_t *) from != 0; DONE(a, later(a)); }
    if (!a->writable) DONE(a, kPermission); if (!w) DONE(a, kOperation);
    int room = a->made && (a->aligned || !a->bytes || isMP4(a)); // (what stands before the sound changes only in a file of ours that has free space there)
    switch (id) {
        case 'cmap': { const LBLayout *l = from; if (size < 12 || l->count > 64 || size < layoutSize(l->count)) DONE(a, kSize); if (!room) DONE(a, kOperation);
            memset(a->layout, 0, sizeof a->layout); a->layoutSize = layoutSize(l->count); memcpy(a->layout, l, a->layoutSize); DONE(a, headChanged(a)); }
        case 'mgic': if (!room) DONE(a, kOperation); free(a->cookie); a->cookie = malloc((size_t) size + 1); memcpy(a->cookie, from, size); a->cookieSize = size; DONE(a, headChanged(a));
        case 'dfmt': if (size < sizeof(LBStream) || !writes(a->type, from)) DONE(a, kFormat); if (!room || (a->bytes && ((const LBStream *) from)->bpf != a->f.bpf)) DONE(a, kOperation); a->f = *(const LBStream *) from; DONE(a, headChanged(a));
        case 'pnfo': if (size < 16) DONE(a, kSize); a->valid = ((const int64_t *) from)[0]; a->priming = ((const int32_t *) from)[2]; a->remainder = ((const int32_t *) from)[3]; a->tail = a->dirty = 1; DONE(a, 0);
        case 'pcnt': case 'bcnt': { if (size < 8) DONE(a, kSize); int64_t k = *(const int64_t *) from * (id == 'pcnt' ? a->f.bpp : 1); if (a->packet || k < 0 || k > a->bytes) DONE(a, kOperation); OSStatus e = loadTail(a); if (e) DONE(a, e); a->bytes = k; a->tail = a->dirty = 1; DONE(a, flushFile(a)); }
        case 'rsrv': DONE(a, 0);
        case 'info': if (size < 8 || !*(const CFTypeRef *) from) DONE(a, kSize); DONE(a, setInfo(a, *(const CFDictionaryRef *) from));
        case 'mkls': DONE(a, setMarkers(a, from, size));
        case 'rgls': DONE(a, setRegions(a, from, size));
    }
    DONE(a, kProperty);
}
static const uint32_t kReadable[] = {'AIFF', 'AIFC', 'WAVE', 'RF64', 'BW64', 'caff', 'NeXT', 'MPG3', 'MPG2', 'MPG1', 'adts', 'm4af', 'mp4f', 'flac'}, kWritable[] = {'AIFF', 'AIFC', 'WAVE', 'RF64', 'BW64', 'caff', 'm4af', 'mp4f'};
EXPORT OSStatus AudioFileGetGlobalInfoSize(uint32_t id, uint32_t specifierSize, void *specifier, uint32_t *size) { if (!size) return -50; *size = id == 'afrf' ? sizeof kReadable : id == 'afwf' ? sizeof kWritable : 0; return *size ? 0 : kProperty; }
EXPORT OSStatus AudioFileGetGlobalInfo(uint32_t id, uint32_t specifierSize, void *specifier, uint32_t *size, void *to) {
    uint32_t n; if (!size || !to) return -50; OSStatus e = AudioFileGetGlobalInfoSize(id, specifierSize, specifier, &n); if (e) return e; if (*size > n) *size = n; memcpy(to, id == 'afrf' ? kReadable : kWritable, *size); return 0;
}

// ---- AudioFormat: what is known about layouts and formats
static OSStatus formatProperty(uint32_t id, uint32_t ss, const void *s, uint32_t *size, void *to) {
    const LBLayout *l = s; LBLayout *made = NULL; uint32_t v = 0;
    if (id == 'fmti') {
        if (!to) { *size = sizeof(LBStream); return 0; } if (*size < sizeof(LBStream)) return kSize; LBStream *f = to; uint32_t k = f->format;
        if (pcm(f)) { if (!f->fpp) f->fpp = 1; if (!f->bpp) f->bpp = f->bpf; if (!f->bpf) f->bpf = f->bpp; return 0; }
        if (k == 'ulaw' || k == 'alaw') { f->fpp = 1; f->bpp = f->bpf = f->channels; return 0; }
        uint32_t frames = k == 'aac ' || k == 'aacl' ? 1024 : k == 'aach' || k == 'aacp' ? 2048 : k == 'alac' || k == 'flac' ? 4096 : k == '.mp3' ? (f->rate && f->rate < 32000 ? 576 : 1152) : 0;
        if (!frames) return kFormat; if (!f->fpp) f->fpp = frames; return 0;
    }
    if (id == 'cmpl' || id == 'cmpb') {
        if (ss < 4) return -50; made = id == 'cmpl' ? layoutForTag(*(const uint32_t *) s) : layoutForBitmap(*(const uint32_t *) s); if (!made) return kFormat;
        uint32_t n = layoutSize(made->count > 1 ? made->count : 1); OSStatus e = 0; if (to && *size < n) e = kSize; else { if (to) memcpy(to, made, n); *size = n; } free(made); return e;
    }
    if (id == 'ofls') { // the formats a decoder can give for a cookie: the format that is asked with
        if (ss < sizeof(LBStream)) return kSize; if (to) { if (*size < 48) return kSize; memset(to, 0, 48); memcpy(to, s, sizeof(LBStream)); uint32_t n = ((const LBStream *) s)->channels; ((uint32_t *) to)[10] = n == 1 ? 100u << 16 | 1 : n == 2 ? 101u << 16 | 2 : 0; } *size = 48; return 0;
    }
    if (id != 'nchm' && id != 'vacl' && id != 'cmpt' && id != 'bmtg') return id == 'aecl' ? kFormat : 'prop'; // (aecl: the layouts of an encoder)
    if (ss < 12 || !l) return -50;
    if (id == 'nchm') v = layoutChannels(l);
    else if (id == 'vacl') { made = l->tag && l->tag != kBitmapTag ? layoutForTag(l->tag) : NULL; v = l->tag == 0 ? l->count > 0 : l->tag == kBitmapTag ? l->bitmap != 0 : made != NULL; free(made); }
    else if (id == 'bmtg') { if (!(v = layoutBitmap(l))) return kFormat; }
    else { v = l->tag; for (int i = 0; !v && i < kLayoutCount; i++) { uint32_t n = kLayouts[i].tag & 0xffff, k = 0; while (n == l->count && k < n && l->d[k].label == kLayouts[i].label[k]) k++; if (n == l->count && k == n) v = kLayouts[i].tag; } if (!v) return kFormat; }
    if (to) { if (*size < 4) return kSize; *(uint32_t *) to = v; } *size = 4; return 0;
}
EXPORT OSStatus AudioFormatGetProperty(uint32_t id, uint32_t ss, const void *s, uint32_t *size, void *to) {
    if (!size) return -50; OSStatus e = formatProperty(id, ss, s, size, to); if (LBTraceFiles()) fprintf(stderr, "LB_AUDIOFORMAT %s, specifier %u bytes: %d\n", cc(id), ss, e); return e;
}
EXPORT OSStatus AudioFormatGetPropertyInfo(uint32_t id, uint32_t ss, const void *s, uint32_t *size) { return AudioFormatGetProperty(id, ss, s, size, NULL); }
