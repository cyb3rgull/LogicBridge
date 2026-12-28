// Opaque pixels already composited in the current Onyx2D bitmap. Never
// capture the desktop, a different window or an earlier frame.
#include <stddef.h>
#include <stdio.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include "../darling/appkit-compat/lb_frost.h"

typedef struct { double x, y, w, h; } Rect;
typedef struct { double a,b,c,d,tx,ty; } Transform;
extern Rect CGContextConvertRectToDeviceSpace(void *, Rect);
extern Transform CGContextGetCTM(void *);
extern void *CGBitmapContextGetData(void *);
extern size_t CGBitmapContextGetWidth(void *), CGBitmapContextGetHeight(void *);
extern size_t CGBitmapContextGetBytesPerRow(void *), CGBitmapContextGetBitsPerPixel(void *);
extern unsigned CGBitmapContextGetBitmapInfo(void *);
extern void *CGColorSpaceCreateDeviceRGB(void);
extern void CGColorSpaceRelease(void *);
extern void *CGBitmapContextCreate(void *,size_t,size_t,size_t,size_t,void *,unsigned);
extern void *CGBitmapContextCreateImage(void *);
extern void CGContextRelease(void *);
extern void CGImageRelease(void *);
extern void CGContextDrawImage(void *,Rect,void *);
extern void CGContextSaveGState(void *), CGContextRestoreGState(void *);
extern void CGContextSetAlpha(void *,double);
#define SEND(o,s) ((id(*)(id,SEL))objc_msgSend)((id)(o),sel_registerName(s))

__attribute__((visibility("hidden")))
int LBMaterialFill(double x, double y, double w, double h, double tint, double strength, double opacity, double blurPoints) {
    id gc=SEND(objc_getClass("NSGraphicsContext"),"currentContext");
    void *ctx=(void *)SEND(gc,"graphicsPort");
    if (!ctx || !((signed char (*)(id,SEL,Class))objc_msgSend)((id)ctx,
            sel_registerName("isKindOfClass:"),objc_getClass("O2BitmapContext"))) return 0;
    Transform transform=CGContextGetCTM(ctx);
    if (transform.b!=0 || transform.c!=0 || transform.a<=0 || transform.d==0) return 0;
    Rect dest={x,y,w,h}, r=CGContextConvertRectToDeviceSpace(ctx,dest);
    if (!(w>0 && h>0 && r.w>=2 && r.h>=2 && r.w<=8192 && r.h<=8192 &&
          r.x>=0 && r.y>=0 && r.x+r.w<=CGBitmapContextGetWidth(ctx) &&
          r.y+r.h<=CGBitmapContextGetHeight(ctx) &&
          CGBitmapContextGetBitsPerPixel(ctx)==32 && opacity>0)) return 0;
    unsigned info=CGBitmapContextGetBitmapInfo(ctx);
    if (info!=0x2002 && info!=0x4001) return 0;
    size_t stride=CGBitmapContextGetBytesPerRow(ctx);
    unsigned char *src=CGBitmapContextGetData(ctx);
    int left=(int)r.x, top=(int)r.y, width=(int)r.w, height=(int)r.h;
    if (!src || stride<4u*(left+width)) return 0;
    int tile=(int)fmin(64,fmax(2,round((blurPoints>0 ? blurPoints : 5+strength*7)*r.w/w)));
    int nx=(width+tile-1)/tile, ny=(height+tile-1)/tile;
    LBFrostTile *grid=LBFrostGrid(src+stride*top+4*left,stride,width,height,tile,info==0x2002,1);
    if (!grid) return 0;
    void *space=CGColorSpaceCreateDeviceRGB();
    void *bmp=space ? CGBitmapContextCreate(NULL,nx,ny,8,nx*4,space,0x4001) : NULL;
    if (space) CGColorSpaceRelease(space);
    unsigned char *dst=bmp ? CGBitmapContextGetData(bmp) : NULL;
    if (!dst) { free(grid); if (bmp) CGContextRelease(bmp); return 0; }
    size_t row=CGBitmapContextGetBytesPerRow(bmp);
    // Filter the small tile grid. The context interpolates the result under
    // the caller's shape clip and applies its current compositing transform.
    for (int j=0;j<ny;j++) for(int i=0;i<nx;i++) {
        unsigned char *out=dst+row*(transform.d>0 ? j : ny-1-j)+4*i;
        const LBFrostTile *a=grid+j*nx+i;
        for(int k=0;k<3;k++) {
            double channel=(4*a->rgb[k]+a[i ? -1:0].rgb[k]+a[i+1<nx ? 1:0].rgb[k]
                            +a[j ? -nx:0].rgb[k]+a[j+1<ny ? nx:0].rgb[k])/8;
            out[k]=(unsigned char)(channel*(1-strength)+255*tint*strength+0.5);
        }
        out[3]=255;
    }
    free(grid);
    void *cg=CGBitmapContextCreateImage(bmp);
    CGContextRelease(bmp);
    if (!cg) return 0;
    CGContextSaveGState(ctx);
    CGContextSetAlpha(ctx, opacity);
    CGContextDrawImage(ctx,dest,cg);
    CGContextRestoreGState(ctx);
    CGImageRelease(cg);
    if (getenv("LB_TRACE_GLASS"))
        fprintf(stderr,"LB_GLASS SwiftUI material %dx%d grid=%dx%d\n",width,height,nx,ny);
    return 1;
}
