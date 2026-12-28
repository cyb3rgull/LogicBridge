// LogicBridge: shared by lb_audiofile.c, lb_audiofile_read.c and lb_extaudiofile.c
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#define EXPORT __attribute__((visibility("default")))
typedef struct { double rate; uint32_t format, flags, bpp, fpp, bpf, channels, bits, reserved; } LBStream; // AudioStreamBasicDescription
typedef struct { int64_t start; uint32_t frames, size; } LBPacket;                                         // AudioStreamPacketDescription
typedef struct { uint32_t tag, bitmap, count; struct { uint32_t label, flags; float at[3]; } d[]; } LBLayout; // AudioChannelLayout
typedef struct { uint32_t id; int64_t at, size; uint8_t *data; int gone; } Chunk;                          // at: of its contents, -1 for a new one
typedef struct { int64_t offset; uint32_t size, frames; } Packet;
typedef struct {
    uint32_t magic; pthread_mutex_t lock; int fd, writable, made, aligned, defer, dirty, tail, mp4;
    uint32_t type; LBStream f; int64_t start, bytes, fileEnd;       // the sound: where it begins, how long it is
    Packet *packet; int64_t packets, packetRoom; uint32_t biggest;  // only where packets differ in size
    int64_t valid; int32_t priming, remainder; uint8_t *cookie; uint32_t cookieSize;
    uint32_t layout[3 + 5 * 64], layoutSize; Chunk *chunk; int chunks, room; CFMutableDictionaryRef info;
} AF;
enum { kType = 'typ?', kFormat = 'fmt?', kProperty = 'pty?', kSize = '!siz', kPermission = 'prm?', kInvalid = 'dta?', kChunk = 'chk?', kPacketOffset = 'pck?', kOperation = 0x6F703F3F, kBig = 'off?' };

static inline uint32_t be32(const void *p) { const uint8_t *b = p; return (uint32_t) b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]; }
static inline uint16_t be16(const void *p) { const uint8_t *b = p; return (uint16_t) (b[0] << 8 | b[1]); }
static inline uint64_t be64(const void *p) { return (uint64_t) be32(p) << 32 | be32((const uint8_t *) p + 4); }
static inline uint32_t le32(const void *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static inline uint16_t le16(const void *p) { uint16_t v; memcpy(&v, p, 2); return v; }
static inline uint64_t le64(const void *p) { uint64_t v; memcpy(&v, p, 8); return v; }
static inline void pb32(void *p, uint32_t v) { uint8_t *b = p; b[0] = (uint8_t) (v >> 24); b[1] = (uint8_t) (v >> 16); b[2] = (uint8_t) (v >> 8); b[3] = (uint8_t) v; }
static inline void pb16(void *p, uint32_t v) { uint8_t *b = p; b[0] = (uint8_t) (v >> 8); b[1] = (uint8_t) v; }
static inline void pb64(void *p, uint64_t v) { pb32(p, (uint32_t) (v >> 32)); pb32((uint8_t *) p + 4, (uint32_t) v); }
static inline void pl32(void *p, uint32_t v) { memcpy(p, &v, 4); }
static inline void pl16(void *p, uint32_t v) { uint16_t w = (uint16_t) v; memcpy(p, &w, 2); }
static inline void pl64(void *p, uint64_t v) { memcpy(p, &v, 8); }
static inline double bed(const void *p) { uint64_t v = be64(p); double d; memcpy(&d, &v, 8); return d; }
static inline void pbd(void *p, double d) { uint64_t v; memcpy(&v, &d, 8); pb64(p, v); }
static inline int pcm(const LBStream *f) { return f->format == 'lpcm'; }
static inline int isAIFF(const AF *a) { return a->type == 'AIFF' || a->type == 'AIFC'; }
static inline int isWave(const AF *a) { return a->type == 'WAVE' || a->type == 'RF64' || a->type == 'BW64'; }
static inline LBStream linear(double rate, uint32_t channels, uint32_t bits, uint32_t flags) {
    uint32_t b = (bits + 7) / 8 * channels; return (LBStream) {rate, 'lpcm', flags, b, 1, b, channels, bits, 0};
}
static inline uint32_t layoutSize(uint32_t descriptions) { return 12 + 20 * descriptions; }

int LBTraceFiles(void);
int LBPathOf(CFURLRef url, char *path);
int64_t LBReadAt(int fd, void *to, int64_t n, int64_t at); int64_t LBSizeOf(int fd);
Chunk *LBAddChunk(AF *a, uint32_t id, int64_t at, int64_t size);
Chunk *LBFindChunk(AF *a, uint32_t id, uint32_t index);
int LBLoadChunk(AF *a, Chunk *c);
int LBAddPacket(AF *a, int64_t offset, uint32_t size, uint32_t frames);
OSStatus LBParseFile(AF *a); // lb_audiofile_read.c
OSStatus AudioFileCreateWithURL(CFURLRef url, uint32_t type, const LBStream *f, uint32_t flags, AF **out);
OSStatus AudioFileOpenURL(CFURLRef url, int8_t permission, uint32_t hint, AF **out);
OSStatus AudioFileClose(AF *a);
OSStatus AudioFileReadPacketData(AF *a, unsigned char cache, uint32_t *bytes, LBPacket *d, int64_t from, uint32_t *n, void *to);
OSStatus AudioFileWritePackets(AF *a, unsigned char cache, uint32_t bytes, const LBPacket *d, int64_t at, uint32_t *n, const void *from);
OSStatus AudioFileGetPropertyInfo(AF *a, uint32_t id, uint32_t *size, uint32_t *writable);
OSStatus AudioFileGetProperty(AF *a, uint32_t id, uint32_t *size, void *to);
OSStatus AudioFileSetProperty(AF *a, uint32_t id, uint32_t size, const void *from);
