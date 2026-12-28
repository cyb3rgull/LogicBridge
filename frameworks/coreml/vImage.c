// LogicBridge R528 supplement for Accelerate (vImage): the ARGB8888 operations Logic 13 imports that this Accelerate
// build lacks. Semantics follow vImage's documentation: tent (triangle) convolution with the documented edge modes,
// vertical reflection, and per-channel 256-bin histograms. Pixels are four interleaved 8-bit channels.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned long vImagePixelCount;
typedef long vImage_Error;
typedef uint32_t vImage_Flags;
typedef struct { void *data; vImagePixelCount height; vImagePixelCount width; size_t rowBytes; } vImage_Buffer;
enum { kvImageNoError = 0, kvImageRoiLargerThanInputBuffer = -21766, kvImageInvalidKernelSize = -21767,
       kvImageInvalidEdgeStyle = -21768, kvImageMemoryAllocationError = -21771, kvImageNullPointerArgument = -21772,
       kvImageInvalidParameter = -21773, kvImageBufferSizeMismatch = -21774 };
enum { kvImageLeaveAlphaUnchanged = 1, kvImageCopyInPlace = 2, kvImageBackgroundColorFill = 4, kvImageEdgeExtend = 8,
       kvImageDoNotTile = 16, kvImageHighQualityResampling = 32, kvImageTruncateKernel = 64, kvImageGetTempBufferSize = 128 };

static inline const uint8_t *pixel(const vImage_Buffer *b, long x, long y) {
    return (const uint8_t *) b->data + (size_t) y * b->rowBytes + (size_t) x * 4;
}

// One separable pass of a tent kernel of odd size k along x (horizontal) or y; edge handling per flags.
static void tentPass(const float *in, float *out, long w, long h, long k, int horizontal, int mode,
                     const float bg[4]) {
    long r = k / 2;
    for (long y = 0; y < h; ++y)
        for (long x = 0; x < w; ++x) {
            float acc[4] = {0, 0, 0, 0}, wsum = 0;
            for (long i = -r; i <= r; ++i) {
                float weight = (float) (r + 1 - (i < 0 ? -i : i));
                long sx = horizontal ? x + i : x, sy = horizontal ? y : y + i;
                const float *p;
                float tmp[4];
                if (sx < 0 || sy < 0 || sx >= w || sy >= h) {
                    if (mode == kvImageTruncateKernel) continue;
                    if (mode == kvImageEdgeExtend) {
                        if (sx < 0) sx = 0; if (sy < 0) sy = 0; if (sx >= w) sx = w - 1; if (sy >= h) sy = h - 1;
                        p = in + ((size_t) sy * w + sx) * 4;
                    } else if (mode == kvImageBackgroundColorFill) {
                        memcpy(tmp, bg, sizeof tmp); p = tmp;
                    } else { // copy in place: edge pixels keep their source value below
                        if (sx < 0) sx = 0; if (sy < 0) sy = 0; if (sx >= w) sx = w - 1; if (sy >= h) sy = h - 1;
                        p = in + ((size_t) sy * w + sx) * 4;
                    }
                } else p = in + ((size_t) sy * w + sx) * 4;
                for (int c = 0; c < 4; ++c) acc[c] += weight * p[c];
                wsum += weight;
            }
            float *o = out + ((size_t) y * w + x) * 4;
            for (int c = 0; c < 4; ++c) o[c] = wsum > 0 ? acc[c] / wsum : 0;
        }
}

vImage_Error vImageTentConvolve_ARGB8888(const vImage_Buffer *src, const vImage_Buffer *dest, void *tempBuffer,
                                         vImagePixelCount srcOffsetToROI_X, vImagePixelCount srcOffsetToROI_Y,
                                         uint32_t kernel_height, uint32_t kernel_width, const uint8_t *backgroundColor,
                                         vImage_Flags flags) {
    (void) tempBuffer;
    if (flags & kvImageGetTempBufferSize) return 0;   // this implementation needs no caller temp buffer
    if (src == NULL || dest == NULL || src->data == NULL || dest->data == NULL) return kvImageNullPointerArgument;
    if (!(kernel_height & 1) || !(kernel_width & 1)) return kvImageInvalidKernelSize;
    int modes = flags & (kvImageCopyInPlace | kvImageBackgroundColorFill | kvImageEdgeExtend | kvImageTruncateKernel);
    if (modes != kvImageCopyInPlace && modes != kvImageBackgroundColorFill && modes != kvImageEdgeExtend &&
        modes != kvImageTruncateKernel) return kvImageInvalidEdgeStyle;
    if (modes == kvImageBackgroundColorFill && backgroundColor == NULL) return kvImageNullPointerArgument;
    long sw = (long) src->width, sh = (long) src->height, dw = (long) dest->width, dh = (long) dest->height;
    if ((long) srcOffsetToROI_X + dw > sw || (long) srcOffsetToROI_Y + dh > sh) return kvImageRoiLargerThanInputBuffer;
    float *a = malloc((size_t) sw * sh * 4 * sizeof(float)), *b = malloc((size_t) sw * sh * 4 * sizeof(float));
    if (a == NULL || b == NULL) { free(a); free(b); return kvImageMemoryAllocationError; }
    for (long y = 0; y < sh; ++y)
        for (long x = 0; x < sw; ++x)
            for (int c = 0; c < 4; ++c) a[((size_t) y * sw + x) * 4 + c] = pixel(src, x, y)[c];
    float bg[4] = {0, 0, 0, 0};
    if (backgroundColor) for (int c = 0; c < 4; ++c) bg[c] = backgroundColor[c];
    tentPass(a, b, sw, sh, kernel_width, 1, modes, bg);
    tentPass(b, a, sw, sh, kernel_height, 0, modes, bg);
    long rw = kernel_width / 2, rh = kernel_height / 2;
    for (long y = 0; y < dh; ++y) {
        uint8_t *row = (uint8_t *) dest->data + (size_t) y * dest->rowBytes;
        for (long x = 0; x < dw; ++x) {
            long sx = x + (long) srcOffsetToROI_X, sy = y + (long) srcOffsetToROI_Y;
            int edge = sx < rw || sy < rh || sx >= sw - rw || sy >= sh - rh;
            for (int c = 0; c < 4; ++c) {
                // ARGB8888: channel 0 is alpha; kvImageLeaveAlphaUnchanged copies it from the source
                int keep = (modes == kvImageCopyInPlace && edge) || (c == 0 && (flags & kvImageLeaveAlphaUnchanged));
                float v = keep ? pixel(src, sx, sy)[c] : a[((size_t) sy * sw + sx) * 4 + c];
                long q = (long) (v + 0.5f);
                row[x * 4 + c] = (uint8_t) (q < 0 ? 0 : q > 255 ? 255 : q);
            }
        }
    }
    free(a); free(b);
    return kvImageNoError;
}

vImage_Error vImageVerticalReflect_ARGB8888(const vImage_Buffer *src, const vImage_Buffer *dest, vImage_Flags flags) {
    (void) flags;
    if (src == NULL || dest == NULL || src->data == NULL || dest->data == NULL) return kvImageNullPointerArgument;
    if (src->width != dest->width || src->height != dest->height) return kvImageBufferSizeMismatch;
    size_t rowLength = (size_t) src->width * 4;
    long h = (long) src->height;
    uint8_t *tmp = malloc(rowLength ? rowLength : 1);
    if (tmp == NULL) return kvImageMemoryAllocationError;
    for (long y = 0; y < (h + 1) / 2; ++y) {   // works in place too
        uint8_t *top = (uint8_t *) src->data + (size_t) y * src->rowBytes;
        uint8_t *bottom = (uint8_t *) src->data + (size_t) (h - 1 - y) * src->rowBytes;
        uint8_t *dtop = (uint8_t *) dest->data + (size_t) y * dest->rowBytes;
        uint8_t *dbottom = (uint8_t *) dest->data + (size_t) (h - 1 - y) * dest->rowBytes;
        memcpy(tmp, top, rowLength);
        memmove(dtop, bottom, rowLength);
        memcpy(dbottom, tmp, rowLength);
    }
    free(tmp);
    return kvImageNoError;
}

vImage_Error vImageHistogramCalculation_ARGB8888(const vImage_Buffer *src, vImagePixelCount *histogram[4],
                                                 vImage_Flags flags) {
    (void) flags;
    if (src == NULL || src->data == NULL || histogram == NULL) return kvImageNullPointerArgument;
    for (int c = 0; c < 4; ++c) {
        if (histogram[c] == NULL) return kvImageNullPointerArgument;
        memset(histogram[c], 0, 256 * sizeof(vImagePixelCount));
    }
    for (vImagePixelCount y = 0; y < src->height; ++y)
        for (vImagePixelCount x = 0; x < src->width; ++x) {
            const uint8_t *p = pixel(src, (long) x, (long) y);
            for (int c = 0; c < 4; ++c) histogram[c][p[c]]++;
        }
    return kvImageNoError;
}
