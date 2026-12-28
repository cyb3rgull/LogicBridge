// LogicBridge: what CoreMedia tells about the samples in a sample buffer (sizes, times, packets, the sound as an AudioBufferList), and sample buffers made of sound.
// The original (CoreMedia.lbbase) creates and frees them; these functions are stubs there. `struct SB` is its object.
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#define EXPORT __attribute__((visibility("default")))
typedef struct { int64_t value; int32_t timescale; uint32_t flags; int64_t epoch; } Time; typedef struct { Time duration, pts, dts; } Timing;
typedef struct Block Block; typedef const struct Format *FormatRef; typedef struct { double rate; uint32_t format, flags, bpp, fpp, bpf, channels, bits, reserved; } Stream;
typedef struct { int64_t start; uint32_t frames, size; } Packet; typedef struct { uint32_t channels, bytes; void *data; } Buffer; typedef struct { uint32_t count; Buffer b[]; } List;
struct SB { char object[16]; Block *data; void *image; FormatRef format; long samples; Timing *time; long times; size_t *size; long sizes; void *attachments; char ready; };
typedef struct SB SB; _Static_assert(__builtin_offsetof(SB, data) == 0x10 && __builtin_offsetof(SB, format) == 0x20 && __builtin_offsetof(SB, time) == 0x30 && __builtin_offsetof(SB, sizes) == 0x48 && __builtin_offsetof(SB, ready) == 0x58, "the original's object");
extern OSStatus CMSampleBufferCreate(CFAllocatorRef, Block *, Boolean, void *, void *, FormatRef, CFIndex, CFIndex, const Timing *, CFIndex, const size_t *, SB **), CMBlockBufferCreateWithMemoryBlock(CFAllocatorRef, void *, size_t, CFAllocatorRef, const void *, size_t, size_t, uint32_t, Block **);
extern OSStatus CMBlockBufferCopyDataBytes(Block *, size_t, size_t, void *), CMBlockBufferGetDataPointer(Block *, size_t, size_t *, size_t *, char **), CMBlockBufferAssureBlockMemory(Block *); extern size_t CMBlockBufferGetDataLength(Block *);
extern const Stream *CMAudioFormatDescriptionGetStreamBasicDescription(FormatRef); extern Time CMTimeMultiply(Time, int32_t), CMTimeAdd(Time, Time), CMTimeMake(int64_t, int32_t); extern const Time kCMTimeInvalid;
extern void CMSetAttachment(CFTypeRef, CFStringRef, CFTypeRef, uint32_t); extern CFTypeRef CMGetAttachment(CFTypeRef, CFStringRef, uint32_t *); extern void CMPropagateAttachments(CFTypeRef, CFTypeRef);
enum { kNoMemory = -12730, kMissing = -12731, kHasData = -12732, kNotReady = -12733, kRange = -12734, kNoSizes = -12735, kNoTimes = -12736, kSmall = -12737, kMedia = -12741, kFormat = -12743 };

static size_t sizeOf(const SB *b, long i) { return b->sizes == 1 ? b->size[0] : i < b->sizes ? b->size[i] : 0; }
static Timing timeOf(const SB *b, long i) { Timing t = b->time[b->times == 1 ? 0 : i]; if (b->times == 1 && i) { Time d = CMTimeMultiply(t.duration, (int32_t) i); t.pts = CMTimeAdd(t.pts, d); if (t.dts.flags & 1) t.dts = CMTimeAdd(t.dts, d); } return t; }
EXPORT Boolean CMSampleBufferIsValid(SB *b) { return b != NULL; }
EXPORT OSStatus CMSampleBufferSetDataReady(SB *b) { if (!b) return kMissing; b->ready = 1; return 0; }
EXPORT size_t CMSampleBufferGetSampleSize(SB *b, CFIndex i) { return b && i >= 0 && i < b->samples ? sizeOf(b, i) : 0; }
EXPORT size_t CMSampleBufferGetTotalSampleSize(SB *b) { size_t all = 0; if (b && b->sizes == 1) return b->size[0] * (size_t) b->samples; for (long i = 0; b && i < b->sizes; i++) all += b->size[i]; return all; }
EXPORT OSStatus CMSampleBufferGetSampleSizeArray(SB *b, CFIndex room, size_t *to, CFIndex *needed) {
    if (!b) return kMissing; if (needed) *needed = b->sizes; if (!b->sizes) return kNoSizes; if (!to) return 0; if (room < b->sizes) return kSmall; memcpy(to, b->size, sizeof(size_t) * (size_t) b->sizes); return 0;
}
EXPORT OSStatus CMSampleBufferGetSampleTimingInfo(SB *b, CFIndex i, Timing *to) { if (!b || !to) return kMissing; if (!b->times) return kNoTimes; if (i < 0 || i >= b->samples) return kRange; *to = timeOf(b, i); return 0; }
EXPORT OSStatus CMSampleBufferGetSampleTimingInfoArray(SB *b, CFIndex room, Timing *to, CFIndex *needed) {
    if (!b) return kMissing; if (needed) *needed = b->times; if (!b->times) return kNoTimes; if (!to) return 0; if (room < b->times) return kSmall; memcpy(to, b->time, sizeof(Timing) * (size_t) b->times); return 0;
}

// ---- sound
static const Stream *streamOf(const SB *b) { return b && b->format ? CMAudioFormatDescriptionGetStreamBasicDescription(b->format) : NULL; }
static Packet *packetsOf(const SB *b, OSStatus *e) { // the caller frees
    const Stream *s = streamOf(b); *e = !b ? kMissing : !s ? kMedia : !b->sizes ? kNoSizes : !s->fpp && !b->times ? kNoTimes : 0; if (*e || b->samples <= 0) return NULL; Packet *p = calloc((size_t) b->samples, sizeof *p); if (!p) { *e = kNoMemory; return NULL; }
    for (long i = 0, at = 0; i < b->samples; i++) { Time d = s->fpp ? (Time) {0} : timeOf(b, i).duration; p[i] = (Packet) {at, d.timescale > 0 ? (uint32_t) ((double) d.value * s->rate / d.timescale + 0.5) : 0, (uint32_t) sizeOf(b, i)}; at += (long) p[i].size; } return p;
}
static int constant(const Stream *s) { return s && s->bpp && s->fpp; } // (nothing to describe: every packet is alike)
EXPORT OSStatus CMSampleBufferGetAudioStreamPacketDescriptions(SB *b, size_t room, Packet *to, size_t *needed) {
    if (needed) *needed = 0; if (constant(streamOf(b))) return 0; OSStatus e; Packet *p = packetsOf(b, &e); size_t n = p ? sizeof(Packet) * (size_t) b->samples : 0; if (needed) *needed = n; if (!e && to) { if (room < n) e = kSmall; else if (n) memcpy(to, p, n); } free(p); return e;
}
EXPORT OSStatus CMSampleBufferGetAudioStreamPacketDescriptionsPtr(SB *b, const Packet **to, size_t *size) { // (they live as long as the buffer)
    if (to) *to = NULL; if (size) *size = 0; if (constant(streamOf(b))) return 0; CFStringRef key = CFSTR("LBPacketDescriptions"); CFDataRef d = b ? CMGetAttachment(b, key, NULL) : NULL;
    if (!d) { OSStatus e; Packet *p = packetsOf(b, &e); if (e || !p) return e; CFDataRef made = CFDataCreate(NULL, (const UInt8 *) p, (CFIndex) sizeof(Packet) * b->samples); free(p); if (!made) return kNoMemory; CMSetAttachment(b, key, made, 0); CFRelease(made); d = CMGetAttachment(b, key, NULL); if (!d) return kNoMemory; }
    if (to) *to = (const Packet *) CFDataGetBytePtr(d); if (size) *size = (size_t) CFDataGetLength(d); return 0;
}
static uint32_t planes(const Stream *s) { return s->format == 'lpcm' && s->flags & 32 ? s->channels : 1; }
EXPORT OSStatus CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(SB *b, size_t *needed, List *to, size_t room, CFAllocatorRef a1, CFAllocatorRef a2, uint32_t flags, Block **keep) {
    if (keep) *keep = NULL; const Stream *s = streamOf(b); if (!b) return kMissing; if (!s) return kMedia; uint32_t n = planes(s); size_t want = sizeof(List) + n * sizeof(Buffer); if (needed) *needed = want; if (!to) return 0; if (room < want) return kSmall; if (!keep) return kMissing; if (!b->data) return kNotReady;
    size_t all = CMBlockBufferGetDataLength(b->data), here = 0; char *p = NULL; Block *k = b->data; if (CMBlockBufferGetDataPointer(k, 0, &here, NULL, &p)) p = NULL;
    if (!p || here < all || ((uintptr_t) p & 15 && flags & 1)) { // in one piece, and where vectors want it
        k = NULL; OSStatus e = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, all ? all : 1, NULL, NULL, 0, all ? all : 1, 1, &k); if (e || !k) return e ? e : kNoMemory; if ((e = CMBlockBufferGetDataPointer(k, 0, NULL, NULL, &p)) || (all && (e = CMBlockBufferCopyDataBytes(b->data, 0, all, p)))) { CFRelease(k); return e; }
    } else CFRetain(k);
    to->count = n; for (uint32_t i = 0; i < n; i++) to->b[i] = (Buffer) {n > 1 ? 1 : s->channels, (uint32_t) (all / n), p + all / n * i}; *keep = k; return 0;
}
EXPORT OSStatus CMSampleBufferCopyPCMDataIntoAudioBufferList(SB *b, int32_t from, int32_t frames, List *to) {
    const Stream *s = streamOf(b); if (!b || !to) return kMissing; if (!s || s->format != 'lpcm' || !s->bpf) return kMedia; if (!b->data) return kNotReady; if (from < 0 || frames < 0 || (long) from + frames > b->samples) return kRange; uint32_t n = planes(s); if (to->count != n) return kSmall; size_t all = CMBlockBufferGetDataLength(b->data) / n, bytes = (size_t) frames * s->bpf;
    for (uint32_t i = 0; i < n; i++) { if (to->b[i].bytes < bytes || !to->b[i].data) return kSmall; OSStatus e = bytes ? CMBlockBufferCopyDataBytes(b->data, all * i + (size_t) from * s->bpf, bytes, to->b[i].data) : 0; if (e) return e; to->b[i].bytes = (uint32_t) bytes; } return 0;
}
EXPORT OSStatus CMAudioSampleBufferCreateWithPacketDescriptions(CFAllocatorRef a, Block *data, Boolean ready, void *make, void *user, FormatRef f, CFIndex n, Time pts, const Packet *d, SB **to) {
    if (!to || !f || n <= 0) return kMissing; *to = NULL; const Stream *s = CMAudioFormatDescriptionGetStreamBasicDescription(f); if (!s || !(s->rate > 0)) return kFormat; if (!d && !s->bpp) return kMissing; int32_t scale = (int32_t) (s->rate + 0.5); Timing one = {CMTimeMake(s->fpp ? s->fpp : 1, scale), pts, kCMTimeInvalid};
    if (!d) { size_t z = (size_t) s->bpp * (s->format == 'lpcm' && s->flags & 32 ? s->channels : 1); return CMSampleBufferCreate(a, data, ready, make, user, f, n, 1, &one, 1, &z, to); }
    size_t *z = malloc(sizeof(size_t) * (size_t) n); Timing *t = s->fpp ? NULL : malloc(sizeof(Timing) * (size_t) n); if (!z || (!s->fpp && !t)) { free(z); free(t); return kNoMemory; }
    for (CFIndex i = 0; i < n; i++) { z[i] = d[i].size; if (t) { t[i] = (Timing) {CMTimeMake(d[i].frames, scale), pts, kCMTimeInvalid}; pts = CMTimeAdd(pts, t[i].duration); } }
    OSStatus e = CMSampleBufferCreate(a, data, ready, make, user, f, n, t ? n : 1, t ? t : &one, n, z, to); free(z); free(t); return e;
}
EXPORT OSStatus CMAudioSampleBufferCreateReadyWithPacketDescriptions(CFAllocatorRef a, Block *data, FormatRef f, CFIndex n, Time pts, const Packet *d, SB **to) { if (!data) return kMissing; return CMAudioSampleBufferCreateWithPacketDescriptions(a, data, 1, NULL, NULL, f, n, pts, d, to); }
EXPORT OSStatus CMSampleBufferSetDataBuffer(SB *b, Block *d) { if (!b || !d) return kMissing; if (b->data) return kHasData; b->data = (Block *) CFRetain(d); return 0; }
EXPORT OSStatus CMSampleBufferSetDataBufferFromAudioBufferList(SB *b, CFAllocatorRef a1, CFAllocatorRef a2, uint32_t flags, const List *from) {
    if (!b || !from) return kMissing; if (b->data) return kHasData; if (!streamOf(b)) return kMedia; size_t all = 0; for (uint32_t i = 0; i < from->count; i++) all += from->b[i].bytes; if (!all) return kMissing; Block *k = NULL; char *p = NULL; OSStatus e = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, all, NULL, NULL, 0, all, 1, &k); if (e || !k) return e ? e : kNoMemory;
    if (!(e = CMBlockBufferGetDataPointer(k, 0, NULL, NULL, &p))) { for (uint32_t i = 0; i < from->count; i++) { memcpy(p, from->b[i].data, from->b[i].bytes); p += from->b[i].bytes; } b->data = k; return 0; } CFRelease(k); return e;
}

// ---- copies (they share the data)
EXPORT OSStatus CMSampleBufferCreateCopyWithNewTiming(CFAllocatorRef a, SB *b, CFIndex n, const Timing *t, SB **to) { if (!b || !to) return kMissing; OSStatus e = CMSampleBufferCreate(a, b->data, b->ready, NULL, NULL, b->format, b->samples, n, t, b->sizes, b->size, to); if (!e) CMPropagateAttachments(b, *to); return e; }
EXPORT OSStatus CMSampleBufferCreateCopy(CFAllocatorRef a, SB *b, SB **to) { return b ? CMSampleBufferCreateCopyWithNewTiming(a, b, b->times, b->time, to) : kMissing; }

// ---- times (flags: 1 valid, 2 rounded, 4 +infinity, 8 -infinity, 16 indefinite)
EXPORT Time CMTimeMultiplyByFloat64(Time t, double by) {
    if (!(t.flags & 1)) return kCMTimeInvalid; Time r = t; if (t.flags & 16 || isnan(by)) return (Time) {0, 0, 17, 0};
    if (t.flags & 12) { if (by == 0) return (Time) {0, 0, 17, 0}; if (by < 0) r.flags ^= 12; return r; } if (isinf(by)) return t.value ? (Time) {0, 0, (t.value < 0) == (by < 0) ? 5 : 9, 0} : (Time) {0, 0, 17, 0};
    double v = (double) t.value * by; int32_t scale = t.timescale > 0 ? t.timescale : 1; // (a finer scale where the result does not fit the one at hand)
    while (v != rint(v) && scale < 0x20000000 && fabs(v) < 0x1p60) { v *= 2; scale *= 2; } while (fabs(v) >= 0x1p62 && scale > 1) { v /= 2; scale /= 2; }
    if (fabs(v) >= 0x1p62) return (Time) {0, 0, v > 0 ? 5 : 9, 0}; r.value = (int64_t) rint(v); r.timescale = scale; if ((double) r.value != v) r.flags |= 2; return r;
}
EXPORT CFStringRef CMTimeCopyDescription(CFAllocatorRef a, Time t) {
    if (!(t.flags & 1)) return CFStringCreateCopy(a, CFSTR("{INVALID}")); if (t.flags & 16) return CFStringCreateCopy(a, CFSTR("{INDEFINITE}")); if (t.flags & 12) return CFStringCreateCopy(a, t.flags & 4 ? CFSTR("{+INFINITY}") : CFSTR("{-INFINITY}"));
    return CFStringCreateWithFormat(a, NULL, CFSTR("{%lld/%d = %.3f%s}"), (long long) t.value, t.timescale, t.timescale ? (double) t.value / t.timescale : 0, t.flags & 2 ? ", rounded" : "");
}
typedef struct { Time start, duration; } Range;
EXPORT CFStringRef CMTimeRangeCopyDescription(CFAllocatorRef a, Range r) {
    CFStringRef s = CMTimeCopyDescription(a, r.start), d = CMTimeCopyDescription(a, r.duration), all = s && d ? CFStringCreateWithFormat(a, NULL, CFSTR("{%@, %@}"), s, d) : NULL; if (s) CFRelease(s); if (d) CFRelease(d); return all;
}
