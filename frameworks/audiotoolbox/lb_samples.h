// LogicBridge: samples of any linear format, to and from double (lb_samples.c); shared by ExtAudioFile and AudioConverter
#pragma once
#include "lb_audiofile.h"
typedef struct { uint32_t channels, bytes; void *data; } LBBuffer;
typedef struct { uint32_t count; LBBuffer buffers[]; } LBList;
int LBLinearFormat(const LBStream *f);                                                     // one that is known here
void LBUnpack(const LBStream *f, const uint8_t *p, size_t step, double *to, size_t stride, uint32_t n); // one channel
void LBPack(const LBStream *f, uint8_t *p, size_t step, const double *from, size_t stride, uint32_t n);
int LBListFits(const LBStream *f, const LBList *l);
int LBListHolds(const LBStream *f, const LBList *l, uint32_t frames);
void LBListToWide(const LBStream *f, const LBList *l, uint32_t from, double *to, uint32_t n); // interleaved
void LBWideToList(const LBStream *f, LBList *l, uint32_t at, const double *from, uint32_t n);
void LBRemap(const double *from, uint32_t a, double *to, uint32_t b, uint32_t n);
