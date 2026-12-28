// LogicBridge: FLAC. The frame's header (for finding frames in a file) and the frame itself (format of the Free Lossless Audio Codec, RFC 9639).
#pragma once
#include <stdint.h>
typedef struct { uint32_t frames, rate, channels, mode, bits, head; int64_t at; } LBFlacHead; // mode: 0 as they are, 1 left/side, 2 side/right, 3 mid/side; rate, bits 0: as the stream says; at: of the first sample (or the number of the frame when counted)
int LBFlacHeader(const uint8_t *p, int64_t n, LBFlacHead *h, int *counted);                      // 1: a header with the right sum
uint32_t LBFlacSum(const uint8_t *p, int64_t n);                                                 // CRC-16 of a frame without its last two bytes
int LBFlacDecode(const uint8_t *p, int64_t n, uint32_t streamBits, uint32_t streamChannels, int32_t *to, uint32_t room, uint32_t *bits); // interleaved; frames, or -1
