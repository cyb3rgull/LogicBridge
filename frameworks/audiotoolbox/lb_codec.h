// LogicBridge: the host's codecs (r543/media/lb_media.hpp) and what the units here share about compressed formats
#pragma once
#include <stdint.h>
typedef struct { uint32_t kind, encode; double rate; uint32_t channels, bits, frames, bitrate; const uint8_t *cookie; uint32_t cookieBytes, isFloat; } LBCodecWant;
typedef struct { double rate; uint32_t channels, bits, isFloat, bitrate, cookieBytes; uint8_t cookie[512]; } LBCodecGot;
int32_t lbmf_open(const LBCodecWant *want, void **codec, LBCodecGot *got);
int32_t lbmf_put(void *codec, const void *data, uint32_t bytes, uint32_t frames); // 0 taken, 1 get first, -1 refused
int32_t lbmf_get(void *codec, void *to, uint32_t room, uint32_t *bytes);          // 0 data, 1 put more, 2 the format has changed, 3 more room, -1 failed
int32_t lbmf_format(void *codec, LBCodecGot *got);
int32_t lbmf_end(void *codec);
int32_t lbmf_reset(void *codec);
void lbmf_close(void *codec);
const uint8_t *LBPlainCookie(uint32_t kind, const uint8_t *cookie, uint32_t n, uint32_t *size);
uint32_t LBCodecKind(uint32_t format);
int LBAACConfig(const LBStream *f, uint8_t *to);
void LBWiden(const uint8_t *p, uint32_t bits, int isFloat, float *to, size_t n);
OSStatus LBWriteMoov(AF *a, int64_t valid, int64_t *end); // lb_m4a.c
