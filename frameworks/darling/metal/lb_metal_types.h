// LogicBridge: structures the Metal layer passes to the host (keep in sync with runtime/lb_metal_host.hpp).
#pragma once
#include <stdint.h>
typedef struct {
    uint32_t address[3], mag, min, mip, anisotropy, compare;
    float lodMin, lodMax, border;
} LBMtlSamplerDesc;
typedef struct {
    uint64_t vs, ps;
    uint32_t blending, rgbOp, alphaOp, srcRGB, dstRGB, srcAlpha, dstAlpha, writeMask;
    uint32_t vsConstCount, psConstCount;
    uint32_t vsConstRegister[4], psConstRegister[4];
    LBMtlSamplerDesc vsConst[4], psConst[4];
} LBMtlPipelineDesc;
typedef struct { uint32_t w, h, format, usage, samples, mips, layers, type; } LBMtlTextureDesc;
