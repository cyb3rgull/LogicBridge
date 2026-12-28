#ifndef LB_FROST_H
#define LB_FROST_H
#include <math.h>
#include <stddef.h>
#include <stdlib.h>

// Source is the toolbar's packed BGRA backing store, destination premultiplied RGBA.
// Average tiles then interpolate between their centres. The blur radius, bevel
// width and edge displacement all follow the device-space height of the control.
typedef struct { float rgb[3]; } LBFrostTile;
static inline float LBSaturate(float f) { return f < 0 ? 0 : f > 1 ? 1 : f; }

static LBFrostTile *LBFrostGrid(const unsigned char *src, size_t stride,
                                 int width, int height, int tile, int bgra, int uniform) {
    if (!src || width < 1 || height < 1 || width > 8192 || height > 8192 ||
        tile < 1 || tile > 128 || stride < (size_t)width * 4) return NULL;
    int nx = (width + tile - 1) / tile, ny = (height + tile - 1) / tile;
    LBFrostTile *grid = calloc((size_t)nx * ny, sizeof(*grid));
    if (!grid) return 0;
    for (int j = 0; j < ny; j++) for (int i = 0; i < nx; i++) {
        int x0 = i * tile, y0 = j * tile;
        int x1 = x0 + tile < width ? x0 + tile : width;
        int y1 = y0 + tile < height ? y0 + tile : height;
        // CGContext stretches a small image uniformly across the entire
        // destination. Spread the remainder across all cells so the
        // last cell does not shift the apparent boundary of a colour.
        if (uniform) {
            x0=(i*width+nx/2)/nx; x1=((i+1)*width+nx/2)/nx;
            y0=(j*height+ny/2)/ny; y1=((j+1)*height+ny/2)/ny;
        }
        unsigned sums[3] = {0};
        for (int y = y0; y < y1; y++) {
            const unsigned char *p = src + stride * y + x0 * 4;
            for (int x = x0; x < x1; x++, p += 4) {
                if (p[3] < 250) { free(grid); return 0; }
                for (int k = 0; k < 3; k++) sums[k] += p[bgra ? 2-k : k];
            }
        }
        float scale = 1.f / ((x1-x0)*(y1-y0));
        for (int k = 0; k < 3; ++k) grid[j*nx+i].rgb[k] = sums[k] * scale;
    }
    return grid;
}

static int LBFrost(const unsigned char *src, size_t stride, unsigned char *out,
                   int width, int height, int dark) {
    if (!src || !out || height < 4 || width < height || height > 256 ||
        width > 4096 || stride < (size_t)width * 4) return 0;
    int tile = height / 5;
    if (tile < 2) tile = 2;
    int nx = (width + tile - 1) / tile, ny = (height + tile - 1) / tile;
    LBFrostTile *grid = LBFrostGrid(src,stride,width,height,tile,1,0);
    if (!grid) return 0;
    float radius = height * .5f;
    for (int y = 0; y < height; y++) for (int x = 0; x < width; x++, out += 4) {
        float px = x+.5f, py = y+.5f;
        float dx = px < radius ? px-radius : px > width-radius ? px-width+radius : 0;
        float dy = py-radius;
        float dist = sqrtf(dx*dx+dy*dy);
        float inset = radius-dist;
        float alpha = LBSaturate(inset+.5f);
        if (!alpha) { out[0]=out[1]=out[2]=out[3]=0; continue; }
        float rim = LBSaturate(1.f-inset/(radius*.29f));
        float bend = .27f*rim*rim;
        float gx = (px-dx*bend)/tile-.5f, gy = (py-dy*bend)/tile-.5f;
        if (gx < 0) gx = 0;
        if (gy < 0) gy = 0;
        int i = (int)gx, j = (int)gy;
        float tx = gx-i, ty = gy-j;
        int right = i+1 < nx ? 1 : 0, down = j+1 < ny ? nx : 0;
        const LBFrostTile *a = grid+j*nx+i;
        float normal = (.42f*dx + .91f*dy)/radius;
        float shine = rim*rim*(7.f+24.f*normal*normal) +
                      LBSaturate(1.35f-inset)*(15.f+46.f*normal*normal);
        float tint = dark ? 43.f : 105.f;
        for (int k = 0; k < 3; k++) {
            float top = a->rgb[k]*(1-tx)+a[right].rgb[k]*tx;
            float bottom = a[down].rgb[k]*(1-tx)+a[down+right].rgb[k]*tx;
            float channel = (top*(1-ty)+bottom*ty)*(dark ? .68f : .54f)+tint+shine;
            out[k] = (unsigned char)((channel > 255 ? 255 : channel)*alpha+.5f);
        }
        out[3] = (unsigned char)(255*alpha+.5f);
    }
    free(grid);
    return 1;
}
#endif
