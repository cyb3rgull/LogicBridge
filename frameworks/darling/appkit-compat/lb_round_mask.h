// Recognition shared with the stand-alone path probe. Input is a CGPath
// in the local coordinates of a mask with the same frame as the host.
#pragma once
#include <math.h>

typedef struct {
    double w,h,r;
    CGPoint start,last;
    unsigned corners;
    int started,closed,invalid;
} LBRoundMask;

static int LBMaskNear(double a,double b) { return fabs(a-b) < .02; }
static int LBEdgeSegment(const LBRoundMask *s, CGPoint a, CGPoint b) {
    return (LBMaskNear(a.x,b.x) && (LBMaskNear(a.x,0) || LBMaskNear(a.x,s->w))) ||
           (LBMaskNear(a.y,b.y) && (LBMaskNear(a.y,0) || LBMaskNear(a.y,s->h)));
}
static void LBMaskSegment(void *info,const LBPathElement *element) {
    LBRoundMask *s = info;
    if (s->invalid || s->closed) { s->invalid = 1; return; }
    const CGPoint *p = element->points;
    if (!s->started) {
        if (element->type != 0) { s->invalid = 1; return; }
        s->start = s->last = p[0];
        s->started = 1;
        return;
    }
    if (element->type == 4 || element->type == 1) {
        CGPoint next = element->type == 4 ? s->start : p[0];
        if (!LBEdgeSegment(s,s->last,next)) s->invalid = 1;
        s->last = next;
        s->closed = element->type == 4;
        return;
    }
    if (element->type != 3) { s->invalid = 1; return; }
    CGPoint a=s->last, b=p[2];
    double r=fabs(a.x-b.x);
    if (!(r > 0 && 2*r <= s->w+.02 && 2*r <= s->h+.02) ||
        !LBMaskNear(r,fabs(a.y-b.y)) || (s->corners && !LBMaskNear(r,s->r))) {
        s->invalid = 1; return;
    }
    // A quarter circle has cubic tangent handles of 4*(sqrt(2)-1)/3.
    const double k=.5522847498307936;
    for (unsigned i=0; i<4; ++i) {
        double x = i&1 ? s->w : 0, y = i&2 ? s->h : 0;
        CGPoint u = {x, y+(i&2 ? -r:r)}, v = {x+(i&1 ? -r:r), y};
        if (!LBMaskNear(a.x,u.x)) { CGPoint tmp=u; u=v; v=tmp; }
        if (!LBMaskNear(a.x,u.x) || !LBMaskNear(a.y,u.y) ||
            !LBMaskNear(b.x,v.x) || !LBMaskNear(b.y,v.y)) continue;
        if ((s->corners & (1u<<i)) ||
            !LBMaskNear(p[0].x,a.x+k*(x-a.x)) || !LBMaskNear(p[0].y,a.y+k*(y-a.y)) ||
            !LBMaskNear(p[1].x,b.x+k*(x-b.x)) || !LBMaskNear(p[1].y,b.y+k*(y-b.y))) break;
        s->corners |= 1u<<i; s->r=r; s->last=b;
        return;
    }
    s->invalid = 1;
}
static double LBMaskRadius(const LBRoundMask *s) {
    return s->closed && !s->invalid && s->corners == 15 ? s->r : 0;
}
