// RGBA compositing for the SwiftUI renderer. Same guest C/ObjC ABI as
// tests/template_pixels.c. Keep the two renders local: a per-draw clip
// would accumulate alpha incorrectly where opaque children overlap.
#include <objc/runtime.h>
#include <objc/message.h>
#include <stdint.h>
#include <stdlib.h>
#include <math.h>
typedef struct { double x,y,w,h; } Rect;
typedef struct { double a,b,c,d,tx,ty; } Transform;
extern Transform CGContextGetCTM(void *);
extern void *CGColorSpaceCreateDeviceRGB(void);
extern void CGColorSpaceRelease(void *);
extern void *CGBitmapContextCreate(void *,size_t,size_t,size_t,size_t,void *,unsigned);
extern void *CGBitmapContextGetData(void *);
extern void *CGBitmapContextCreateImage(void *);
extern void CGContextClearRect(void *,Rect);
extern void CGContextScaleCTM(void *,double,double);
extern void CGContextDrawImage(void *,Rect,void *);
extern void CGContextRelease(void *);
extern void CGImageRelease(void *);
#define S(x) sel_registerName(x)
#define MSG(R,...) ((R(*)(id,SEL,##__VA_ARGS__))objc_msgSend)
#define LOCAL __attribute__((visibility("hidden")))
typedef struct {
    id graphics, contexts[2];
    void *destination, *bitmaps[2];
    Rect rect;
    size_t count;
} MaskState;
static void dispose(MaskState *m) {
    for (unsigned i=0;i<2;++i) {
        if (m->contexts[i]) MSG(void)(m->contexts[i],S("release"));
        if (m->bitmaps[i]) CGContextRelease(m->bitmaps[i]);
    }
    free(m);
}
LOCAL MaskState *LBMaskBegin(double w, double h) {
    id graphics=(id)objc_getClass("NSGraphicsContext");
    id current=MSG(id)(graphics,S("currentContext"));
    if (!current) return NULL;
    void *destination=MSG(void *)(current,S("graphicsPort"));
    if (!destination) return NULL;
    Transform t=CGContextGetCTM(destination);
    double pw=ceil(w*sqrt(t.a*t.a+t.b*t.b)), ph=ceil(h*sqrt(t.c*t.c+t.d*t.d));
    // Bound a pair of temporary surfaces, permitting a full 8K image.
    if (!(pw>=1 && ph>=1 && pw*ph<=33554432.0)) return NULL;
    size_t width=(size_t)pw,height=(size_t)ph;
    MaskState *m=calloc(1,sizeof *m);
    if (!m) return NULL;
    m->graphics=graphics; m->destination=destination;
    m->rect=(Rect){0,0,w,h}; m->count=width*height;
    void *space=CGColorSpaceCreateDeviceRGB();
    if (!space) { dispose(m); return NULL; }
    for (int i=0;i<2;++i) {
        // Big-endian premultiplied-last memory order RGBA, alpha at byte 3.
        void *b=m->bitmaps[i]=CGBitmapContextCreate(NULL,width,height,8,width*4,space,0x4001);
        if (!b || !CGBitmapContextGetData(b)) break;
        CGContextClearRect(b,(Rect){0,0,pw,ph});
        CGContextScaleCTM(b,pw/w,ph/h);
        id obj=MSG(id)(graphics,S("alloc"));
        m->contexts[i]=MSG(id,void *,signed char)(obj,S("initWithGraphicsPort:flipped:"),b,1);
        if (!m->contexts[i]) break;
    }
    CGColorSpaceRelease(space);
    if (!m->contexts[1]) { dispose(m); return NULL; }
    MSG(void)(graphics,S("saveGraphicsState"));
    MSG(void,id)(graphics,S("setCurrentContext:"),m->contexts[0]);
    return m;
}
LOCAL void LBMaskContent(MaskState *m) {
    MSG(void,id)(m->graphics,S("setCurrentContext:"),m->contexts[1]);
}
LOCAL void LBMaskEnd(MaskState *m) {
    MSG(void)(m->graphics,S("restoreGraphicsState"));
    const uint8_t *mask=CGBitmapContextGetData(m->bitmaps[0]);
    uint8_t *content=CGBitmapContextGetData(m->bitmaps[1]);
    for (size_t offset=0;offset<m->count*4;offset+=4) {
        unsigned a=mask[offset+3];
        for (size_t j=0;j<4;++j)
            content[offset+j]=(uint8_t)((content[offset+j]*a+127)/255);
    }
    // Both CG bitmaps start in the ordinary bottom-up user space. Drawing
    // their CGImage back through the original CTM preserves local y and clips.
    void *image=CGBitmapContextCreateImage(m->bitmaps[1]);
    if (image) {
        CGContextDrawImage(m->destination,m->rect,image);
        CGImageRelease(image);
    }
    dispose(m);
}
