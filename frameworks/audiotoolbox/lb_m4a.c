// LogicBridge: the description behind the sound of an M4A file that is written here (ISO base media file format; iTunes' notes as in files of macOS).
#include "lb_audiofile.h"
#include "lb_codec.h"
typedef struct { uint8_t *p; size_t n, room; } Out;
static uint8_t *more(Out *o, size_t n) { if (o->n + n > o->room) { o->room = (o->n + n) * 2 + 1024; o->p = realloc(o->p, o->room); } uint8_t *q = o->p + o->n; memset(q, 0, n); o->n += n; return q; }
static void u32(Out *o, uint32_t v) { pb32(more(o, 4), v); }
static void u16(Out *o, uint32_t v) { pb16(more(o, 2), v); }
static void u64(Out *o, uint64_t v) { pb64(more(o, 8), v); }
static void raw(Out *o, const void *b, size_t n) { memcpy(more(o, n), b, n); }
static size_t open_(Out *o, uint32_t id) { size_t at = o->n; u32(o, 0); u32(o, id); return at; }
static size_t full(Out *o, uint32_t id, uint32_t flags) { size_t at = open_(o, id); u32(o, flags); return at; }
static void shut(Out *o, size_t at) { pb32(o->p + at, (uint32_t) (o->n - at)); }
static void matrix(Out *o) { static const uint32_t m[9] = {0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000}; for (int i = 0; i < 9; i++) u32(o, m[i]); }
static void entry(Out *o, const AF *a) { // how the packets are coded
    int alac = a->f.format == 'alac'; size_t at = open_(o, alac ? 'alac' : 'mp4a'); uint32_t n; const uint8_t *c = LBPlainCookie(alac ? 'alac' : 'aac ', a->cookie, a->cookieSize, &n); uint8_t own[8];
    u32(o, 0); u32(o, 1); u32(o, 0); u32(o, 0); u16(o, a->f.channels); u16(o, alac && c ? c[5] : 16); u32(o, 0); u32(o, a->f.rate < 65536 ? (uint32_t) a->f.rate << 16 : 0);
    if (alac) { size_t b = full(o, 'alac', 0); if (c) raw(o, c, n); shut(o, b); }
    else {
        if (!c && (n = (uint32_t) LBAACConfig(&a->f, own))) c = own; if (n > 100) n = 100; double t = (double) (a->packets * a->f.fpp) / a->f.rate; uint32_t mean = t > 0 ? (uint32_t) ((double) a->bytes * 8 / t) : 0; size_t b = full(o, 'esds', 0); uint8_t *p = more(o, 23 + n + 3);
        *p++ = 3; *p++ = (uint8_t) (21 + n + 3); p += 2; *p++ = 0; *p++ = 4; *p++ = (uint8_t) (13 + 2 + n); *p++ = 0x40; *p++ = 0x15; *p++ = 0; pb16(p, 0x1800); p += 2; pb32(p, mean); pb32(p + 4, mean); p += 8; *p++ = 5; *p++ = (uint8_t) n; if (n) memcpy(p, c, n); p += n; *p++ = 6; *p++ = 1; *p = 2; shut(o, b);
    }
    shut(o, at);
}
static void note(Out *o, uint32_t id, const char *text) { size_t at = open_(o, id), d = open_(o, 'data'); u32(o, 1); u32(o, 0); raw(o, text, strlen(text)); shut(o, d); shut(o, at); }
OSStatus LBWriteMoov(AF *a, int64_t valid, int64_t *end) {
    Out o = {0}; uint32_t scale = (uint32_t) (a->f.rate + 0.5), fpp = a->f.fpp, each = fpp ? scale / 2 / fpp : 1; if (each < 1) each = 1; int64_t all = 0, n = a->packets, chunks = (n + each - 1) / each; 
    all = n * fpp; if (valid > all - a->priming) valid = all - a->priming; if (valid < 0) valid = 0;
    if (all > 0xffffffffll) { free(o.p); return kBig; }
    size_t moov = open_(&o, 'moov'), b = full(&o, 'mvhd', 0), trak, mdia, minf, stbl, x; u32(&o, 0); u32(&o, 0); u32(&o, scale); u32(&o, (uint32_t) valid); u32(&o, 0x10000); u16(&o, 0x100); more(&o, 10); matrix(&o); more(&o, 24); u32(&o, 2); shut(&o, b);
    trak = open_(&o, 'trak'); b = full(&o, 'tkhd', 7); u32(&o, 0); u32(&o, 0); u32(&o, 1); u32(&o, 0); u32(&o, (uint32_t) valid); more(&o, 8); u32(&o, 0); u16(&o, 0x100); u16(&o, 0); matrix(&o); more(&o, 8); shut(&o, b);
    if (a->priming || valid < all) { x = open_(&o, 'edts'); b = full(&o, 'elst', 0); u32(&o, 1); u32(&o, (uint32_t) valid); u32(&o, (uint32_t) a->priming); u32(&o, 0x10000); shut(&o, b); shut(&o, x); }
    mdia = open_(&o, 'mdia'); b = full(&o, 'mdhd', 0); u32(&o, 0); u32(&o, 0); u32(&o, scale); u32(&o, (uint32_t) all); u32(&o, 0x55c40000); shut(&o, b); b = full(&o, 'hdlr', 0); u32(&o, 0); u32(&o, 'soun'); more(&o, 13); shut(&o, b);
    minf = open_(&o, 'minf'); b = full(&o, 'smhd', 0); u32(&o, 0); shut(&o, b); x = open_(&o, 'dinf'); b = full(&o, 'dref', 0); u32(&o, 1); shut(&o, full(&o, 'url ', 1)); { size_t u = o.n - 12; pb32(o.p + u, 12); } shut(&o, b); shut(&o, x);
    stbl = open_(&o, 'stbl'); b = full(&o, 'stsd', 0); u32(&o, 1); entry(&o, a); shut(&o, b);
    b = full(&o, 'stts', 0); u32(&o, n ? 1 : 0); if (n) { u32(&o, (uint32_t) n); u32(&o, fpp); } shut(&o, b);
    uint32_t rest = (uint32_t) (n % each); b = full(&o, 'stsc', 0); u32(&o, !n ? 0 : rest && n > each ? 2 : 1); if (n) { u32(&o, 1); u32(&o, n > each ? each : (uint32_t) n); u32(&o, 1); if (rest && n > each) { u32(&o, (uint32_t) chunks); u32(&o, rest); u32(&o, 1); } } shut(&o, b);
    b = full(&o, 'stsz', 0); u32(&o, 0); u32(&o, (uint32_t) n); for (int64_t i = 0; i < n; i++) u32(&o, a->packet[i].size); shut(&o, b);
    int wide = a->start + a->bytes > 0xffffffffll; b = full(&o, wide ? 'co64' : 'stco', 0); u32(&o, (uint32_t) chunks); for (int64_t i = 0; i < n; i += each) { if (wide) u64(&o, (uint64_t) (a->start + a->packet[i].offset)); else u32(&o, (uint32_t) (a->start + a->packet[i].offset)); } shut(&o, b); shut(&o, stbl); shut(&o, minf); shut(&o, mdia); shut(&o, trak);
    x = open_(&o, 'udta'); size_t meta = full(&o, 'meta', 0); b = full(&o, 'hdlr', 0); u32(&o, 0); u32(&o, 'mdir'); u32(&o, 'appl'); more(&o, 9); shut(&o, b); size_t list = open_(&o, 'ilst');
    static const struct { uint32_t id; const char *key; } kNotes[] = {{0xa96e616d, "title"}, {0xa9415254, "artist"}, {0xa9616c62, "album"}, {0xa9636d74, "comments"}, {0xa9646179, "year"}, {0xa967656e, "genre"}, {0xa9777274, "composer"}, {0xa9746f6f, "encoding application"}, {'cprt', "copyright"}};
    if (a->info) for (size_t i = 0; i < sizeof kNotes / sizeof *kNotes; i++) { CFStringRef k = CFStringCreateWithCString(NULL, kNotes[i].key, kCFStringEncodingUTF8); CFTypeRef v = CFDictionaryGetValue(a->info, k); char t[4096]; if (v && CFGetTypeID(v) == CFStringGetTypeID() && CFStringGetCString(v, t, sizeof t, kCFStringEncodingUTF8) && *t) note(&o, kNotes[i].id, t); CFRelease(k); }
    if (a->priming || valid < all) { char t[160]; snprintf(t, sizeof t, " 00000000 %08X %08X %016llX 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000", (uint32_t) a->priming, (uint32_t) (n * fpp - a->priming - valid), (unsigned long long) valid); size_t f = open_(&o, '----'), m = full(&o, 'mean', 0); raw(&o, "com.apple.iTunes", 16); shut(&o, m); m = full(&o, 'name', 0); raw(&o, "iTunSMPB", 8); shut(&o, m); m = open_(&o, 'data'); u32(&o, 1); u32(&o, 0); raw(&o, t, strlen(t)); shut(&o, m); shut(&o, f); }
    shut(&o, list); shut(&o, meta); shut(&o, x); shut(&o, moov); ssize_t k = 0; size_t done = 0; while (done < o.n && (k = pwrite(a->fd, o.p + done, o.n - done, *end + (int64_t) done)) > 0) done += (size_t) k; *end += (int64_t) o.n; OSStatus e = done == o.n ? 0 : errno == ENOSPC ? -34 : -36; free(o.p); return e;
}
