#include "unit.h"
typedef struct {
    AudioComponentPlugInInterface methods;
    void *instance;
    Callback input;
    float gain;
    int initialized;
} Gain;
static int openUnit(void *p,void *instance){
    Gain *g=p;
    if(!instance||g->instance)return -50;
    g->instance=instance; g->gain=1;
    return 0;
}
static int closeUnit(void *p){
    Gain *g=p;
    if(!g->instance||g->initialized)return -50;
    g->instance=0;g->input=(Callback){0};return 0;
}
static int init(void *p){
    Gain *g=p;
    if(!g->instance||!g->input.proc)return -10875;
    g->initialized=1;return 0;
}
static int uninit(void *p){
    Gain *g=p;
    if(!g->initialized)return -10867;
    g->initialized=0;return 0;
}
static int setProp(void *p,U id,U scope,U bus,const void *value,U size){
    Gain *g=p;
    if(!g->instance||g->initialized||id!=23||scope!=1||bus)return -10879;
    if(!value||size!=sizeof(Callback))return -50;
    g->input=*(const Callback*)value;
    return 0;
}
static int setGain(void *p,U id,U scope,U bus,float value,U offset){
    Gain *g=p;
    if(!g->instance||id||scope||bus||offset||!(value>=0&&value<=2))return -10878;
    g->gain=value;return 0;
}
static int getGain(void *p,U id,U scope,U bus,float *out){
    Gain *g=p;
    if(!g->instance||id||scope||bus||!out)return -10878;
    *out=g->gain;return 0;
}
static int render(void *p,U *flags,const Time *t,U bus,U n,Buffers *io){
    Gain *g=p;
    if(!g->initialized)return -10867;
    if(bus||!n||n>4096||!t||!io||io->count!=1||io->channels!=2||io->size<n*8||!io->data)return -50;
    int status=g->input.proc(g->input.context,flags,t,0,n,io);
    if(status)return status;
    if(!io->data||io->size<n*8||io->channels!=2||io->count!=1)return -50;
    for(U i=0;i<2*n;i++)io->data[i]*=g->gain;
    return 0;
}
static Method lookup(short selector){
    switch(selector){
        case Init:return (Method)init;
        case Uninit:return (Method)uninit;
        case SetProp:return (Method)setProp;
        case SetParam:return (Method)setGain;
        case GetParam:return (Method)getGain;
        case RenderSelect:return (Method)render;
        default:return 0;
    }
}
AudioComponentPlugInInterface *LBGainFactory(const Desc *d){
    static Gain unit;
    if(unit.instance||!d||d->type!=0x61756678||d->sub!=0x6c62676e||d->vendor!=0x4c427267)return 0;
    unit.methods=(AudioComponentPlugInInterface){openUnit,closeUnit,lookup,0};
    return &unit.methods;
}
