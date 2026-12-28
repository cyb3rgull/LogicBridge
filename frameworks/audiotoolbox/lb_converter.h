// Float32 linear PCM sample-rate conversion for the guest AudioToolbox.
// Keep the clock and FIR history across callbacks. A zero-length successful
// callback terminates input. Transient input errors leave the stream resumable.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <limits.h>
typedef struct {
    double rate;
    uint32_t format,flags,bpp,fpp,bpf,channels,bits,reserved;
} LBStream;
typedef struct { uint32_t channels,bytes; void *data; } LBBuffer;
typedef struct { uint32_t count; LBBuffer buffers[]; } LBList;
typedef OSStatus (*LBInput)(void *,uint32_t *,LBList *,void **,void *);
enum { LBPlanar=32, LBBlock=4096, LBPhases=256, LBMaxChannels=32 };
typedef struct {
    LBStream in,out;
    unsigned quality,complexity,prime,radius;
    uint64_t received,position;
    double fraction;
    uint32_t pending,index;
    int eof,trace;
    int32_t channelMap[LBMaxChannels];
    float *ring,*weights;
    LBList *input;
} LBConverter;

static int lb_format(const LBStream *f) {
    unsigned bytes=(f->flags&LBPlanar)?4:4*f->channels;
    return f->format=='lpcm' && f->rate>=1000 && f->rate<=768000 &&
        f->channels && f->channels<=LBMaxChannels && f->bits==32 &&
        (f->flags&~(LBPlanar|0x40u))==9 && f->fpp==1 && f->bpf==bytes && f->bpp==bytes;
}
static void lb_prepare(LBList *list,const LBStream *s) {
    list->count=s->flags&LBPlanar ? s->channels : 1;
    for (unsigned j=0;j<list->count;j++)
        list->buffers[j]=(LBBuffer){s->channels/list->count,0,NULL};
}
static int lb_valid(const LBList *list,const LBStream *s,uint32_t frames) {
    unsigned n=s->flags&LBPlanar ? s->channels : 1;
    if (!list || list->count!=n) return 0;
    for (unsigned i=0;i<n;i++)
        if (!list->buffers[i].data || frames>list->buffers[i].bytes/s->bpf) return 0;
    return 1;
}
static float *lb_sample(LBList *list,unsigned channel,uint32_t frame,unsigned channels) {
    if (list->count==1) return (float *)list->buffers[0].data+(size_t)frame*channels+channel;
    return (float *)list->buffers[channel].data+frame;
}
// Normalized, Blackman-windowed sinc. Widen the kernel for decimation.
// Linear interpolation between neighboring phases avoids time quantization.
static int lb_filter(LBConverter *c,unsigned quality,unsigned complexity) {
    double ratio=c->in.rate/c->out.rate;
    int linear=complexity=='line';
    unsigned width=(quality>=96?24:quality>=64?16:10)*(complexity=='bats'?2:1);
    unsigned radius=linear || ratio==1 ? 1 : (unsigned)ceil(width*fmax(1,ratio));
    if (radius>2048) return 'fmt?';
    float *weights=calloc((LBPhases+1)*2*radius,sizeof(float));
    float *ring=calloc((size_t)2*radius*c->in.channels,sizeof(float));
    if (!weights || !ring) { free(weights); free(ring); return -108; }
    double cutoff=fmin(1.0,1.0/ratio)*(1.0-1.6/width);
    for (unsigned p=0;p<=LBPhases;p++) {
        float *row=weights+p*2*radius;
        double phase=(double)p/LBPhases;
        if (radius==1) { row[0]=1-phase; row[1]=phase; continue; }
        double sum=0;
        for (int j=0;j<(int)radius*2;j++) {
            double x=j-(int)radius+1-phase;
            double a=M_PI*x/radius;
            double tap=(x==0?cutoff:sin(M_PI*cutoff*x)/(M_PI*x))*(.42+.5*cos(a)+.08*cos(2*a));
            row[j]=tap;
            sum+=tap;
        }
        for (unsigned j=0;j<2*radius;j++) row[j]/=sum;
    }
    free(c->weights); free(c->ring);
    c->quality=quality; c->complexity=complexity; c->radius=radius;
    c->weights=weights; c->ring=ring;
    return 0;
}
__attribute__((visibility("hidden"))) OSStatus LBPcmNew(const LBStream *in,const LBStream *out,LBConverter **result) {
    if (!in || !out || !result) return -50;
    *result=NULL;
    int trace=getenv("LB_TRACE_CONVERTER")!=NULL;
    if (trace) fprintf(stderr,"LB_SRC new %.1f/%u/%x -> %.1f/%u/%x\n",in->rate,in->channels,in->flags,out->rate,out->channels,out->flags);
    if (!lb_format(in) || !lb_format(out)) return 'fmt?';
    LBConverter *c=calloc(1,sizeof(*c));
    if (!c) return -108;
    c->in=*in; c->out=*out; c->trace=trace; c->prime=1;
    // AudioConverter's PCM default maps the shared channels in order and
    // fills any remaining output channels with silence.
    for (unsigned j=0;j<out->channels;j++)
        c->channelMap[j]=j<in->channels ? (int32_t)j : -1;
    c->input=calloc(1,sizeof(LBList)+in->channels*sizeof(LBBuffer));
    int status=c->input ? lb_filter(c,96,'norm') : -108;
    if (status) { free(c->input); free(c); return status; }
    *result=c;
    return 0;
}
__attribute__((visibility("hidden"))) OSStatus LBPcmDispose(LBConverter *c) {
    if (!c) return -50;
    free(c->weights); free(c->ring); free(c->input); free(c);
    return 0;
}
__attribute__((visibility("hidden"))) OSStatus LBPcmReset(LBConverter *c) {
    if (!c) return -50;
    c->received=c->position=c->pending=c->index=c->eof=0;
    c->fraction=0;
    memset(c->ring,0,2*c->radius*c->in.channels*sizeof(float));
    return 0;
}
__attribute__((visibility("hidden"))) OSStatus LBPcmGetPropertyInfo(LBConverter *c,uint32_t prop,uint32_t *size,unsigned char *writable) {
    if (!c) return -50;
    unsigned n=4,write=0;
    switch(prop) {
        case 'acid': case 'acod': n=sizeof(LBStream); break;
        case 'chmp': n=c->out.channels*sizeof(int32_t); write=1; break;
        case 'srcq': case 'srca': case 'prmm': write=1; break;
        case 'prim': n=8; break;
        case 'mibs': case 'mobs': case 'xips': case 'xops': case 'cibs': case 'cobs': break;
        default: if(c->trace) fprintf(stderr,"LB_SRC unknown property %08x\n",prop); return 'prop';
    }
    if (size) *size=n;
    if (writable) *writable=write;
    return 0;
}
__attribute__((visibility("hidden"))) OSStatus LBPcmSetProperty(LBConverter *c,uint32_t prop,uint32_t size,const void *data) {
    if (!c || !data) return -50;
    if (prop=='chmp') {
        if (size!=c->out.channels*sizeof(int32_t)) return '!siz';
        if (c->received || c->pending) return -50;
        int32_t map[LBMaxChannels];
        for (unsigned j=0;j<c->out.channels;j++) {
            memcpy(&map[j],(const char *)data+j*sizeof(int32_t),sizeof(int32_t));
            if (map[j] < -1 || map[j] >= (int32_t)c->in.channels) return -50;
        }
        for (unsigned j=0;j<c->out.channels;j++) c->channelMap[j]=map[j];
        if (c->trace) fprintf(stderr,"LB_SRC set channel map input=%u output=%u\n",c->in.channels,c->out.channels);
        return 0;
    }
    if (size!=4) return '!siz';
    uint32_t v;
    memcpy(&v,data,4);
    if (c->trace) fprintf(stderr,"LB_SRC set %08x=%08x\n",prop,v);
    if (c->received || c->pending) return -50;
    switch(prop) {
        case 'srcq': return v<=127 ? (v==c->quality?0:lb_filter(c,v,c->complexity)) : -50;
        case 'srca': return v=='norm' || v=='bats' || v=='line' ? (v==c->complexity?0:lb_filter(c,c->quality,v)) : 'prop';
        case 'prmm': if (v>2) return -50; c->prime=v; return 0;
        default: return 'prop';
    }
}
__attribute__((visibility("hidden"))) OSStatus LBPcmGetProperty(LBConverter *c,uint32_t prop,uint32_t *size,void *data) {
    if (!c || !size || !data) return -50;
    uint32_t n=0,v[2]={0};
    int status=LBPcmGetPropertyInfo(c,prop,&n,NULL);
    if (status) return status;
    if (*size<n) return '!siz';
    if (c->trace) fprintf(stderr,"LB_SRC get %08x\n",prop);
    const void *value=v;
    switch(prop) {
        case 'acid': value=&c->in; break;
        case 'acod': value=&c->out; break;
        case 'chmp': value=c->channelMap; break;
        case 'srcq': v[0]=c->quality; break;
        case 'srca': v[0]=c->complexity; break;
        case 'prmm': v[0]=c->prime; break;
        case 'prim': v[0]=v[1]=c->in.rate==c->out.rate?0:c->radius; break;
        case 'mibs': case 'xips': v[0]=c->in.bpf; break;
        case 'mobs': case 'xops': v[0]=c->out.bpf; break;
        case 'cibs': case 'cobs': {
            int input=prop=='cibs';
            const LBStream *src=input?&c->out:&c->in,*dst=input?&c->in:&c->out;
            memcpy(v,data,4);
            double bytes=ceil(v[0]/(double)src->bpf*dst->rate/src->rate)*dst->bpf;
            if (bytes>UINT32_MAX) return -50;
            v[0]=(uint32_t)bytes;
        } break;
    }
    memcpy(data,value,n); *size=n;
    return 0;
}
// Input buffers are borrowed until the next request to the input proc.
// Consume exactly the frames needed by the filter, keeping excess packets
// available even when the caller uses very small output blocks.
__attribute__((visibility("hidden"))) OSStatus LBPcmFillComplexBuffer(LBConverter *c,LBInput feed,void *user,
                                                uint32_t *packets,LBList *dest,void *descriptions) {
    (void)descriptions; // constant-sized PCM packets
    if (!c || !packets || !feed || !dest) return -50;
    unsigned requested=*packets;
    *packets=0;
    if (!lb_valid(dest,&c->out,requested)) return 'otsz';
    unsigned channels=c->in.channels, radius=c->radius,taps=radius*2;
    unsigned offset=c->prime==0 ? radius : 0;
    unsigned delay=c->prime==2 ? radius : 0;
    if (c->in.rate==c->out.rate) offset=delay=0;
    unsigned done=0;
    int status=0;
    while (done<requested) {
        uint64_t need=c->position+offset+(c->in.rate==c->out.rate?1:radius-delay+1);
        while (!c->eof && c->received<need) {
            if (!c->pending) {
                double extra=(requested-done-1)*(c->in.rate/c->out.rate);
                uint32_t n=(uint32_t)fmin(LBBlock,need-c->received+floor(extra));
                lb_prepare(c->input,&c->in);
                int err=feed(c,&n,c->input,NULL,user);
                if (err) { status=err; goto finish; }
                if (!n) { c->eof=1; break; }
                if (!lb_valid(c->input,&c->in,n)) {status='insz';goto finish;}
                c->pending=n; c->index=0;
            }
            float *slot=c->ring+(c->received%taps)*channels;
            for (unsigned k=0;k<channels;k++) slot[k]=*lb_sample(c->input,k,c->index,channels);
            c->received++; c->index++; c->pending--;
        }
        if (c->eof && c->position+offset>=c->received) break;
        double phase=c->fraction/c->out.rate*LBPhases;
        unsigned p=(unsigned)phase;
        if (p>=LBPhases) p=LBPhases-1;
        double part=phase-p;
        const float *weights=c->weights+p*taps;
        int64_t start=(int64_t)c->position+offset-delay-radius+1;
        // Clip the FIR span once per output frame. Increment the ring
        // index in the inner loop instead of dividing once per tap/channel.
        unsigned first=start<0 ? (unsigned)-start : 0;
        unsigned limit=taps;
        if (start+(int64_t)taps>(int64_t)c->received)
            limit=(unsigned)((int64_t)c->received-start);
        unsigned begin=(unsigned)((start+first)%taps);
        for (unsigned k=0;k<c->out.channels;k++) {
            double sample=0;
            const int32_t input=c->channelMap[k];
            if (input!=-1) {
                unsigned slot=begin;
                for (unsigned j=first;j<limit;j++) {
                    double tap=weights[j]+part*(weights[j+taps]-weights[j]);
                    sample+=tap*c->ring[slot*channels+(unsigned)input];
                    if (++slot==taps) slot=0;
                }
            }
            *lb_sample(dest,k,done,c->out.channels)=(float)sample;
        }
        done++;
        c->fraction+=c->in.rate;
        uint64_t step=(uint64_t)(c->fraction/c->out.rate);
        c->fraction-=step*c->out.rate;
        c->position+=step;
    }
finish:
    *packets=done;
    for (unsigned j=0;j<dest->count;j++) dest->buffers[j].bytes=done*c->out.bpf;
    if (c->trace && (status || c->position<=requested*4ull))
        fprintf(stderr,"LB_SRC fill requested=%u returned=%u status=%d\n",requested,done,status);
    return status;
}
