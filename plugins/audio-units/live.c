#include "unit.h"
typedef struct {double rate; U format,flags,bpp,fpp,bpf,channels,bits,reserved;} Stream;
extern void *AudioComponentFindNext(void *,const Desc *);
extern int AudioComponentInstanceNew(void *,void **);
extern int AudioUnitSetProperty(void *,U,U,U,const void *,U);
extern int AudioUnitInitialize(void *);
extern int AudioOutputUnitStart(void *);
extern int AudioOutputUnitStop(void *);
extern int AudioUnitUninitialize(void *);
extern int AudioComponentInstanceDispose(void *);
extern int usleep(U);
typedef struct {
    AudioComponentPlugInInterface *unit;
    Render process;
    U64 frames, blocks;
} Chain;
static float triangle(U64 offset){
    int phase=offset&127;
    return (phase<64 ? phase-32 : 96-phase)*0x1p-21f;
}
static int input(void *ctx,U *flags,const Time *time,U bus,U n,Buffers *io){
    Chain *state=ctx;
    if(!flags||bus||!(time->flags&1)||time->sample!=(double)state->frames)return -50;
    for(U i=0;i<n;++i)io->data[2*i]=io->data[2*i+1]=triangle(state->frames+i);
    return 0;
}
static int output(void *ctx,U *flags,const Time *t,U bus,U n,Buffers *io){
    Chain *state=ctx;
    int err=state->process(state->unit,flags,t,bus,n,io);
    if(err)return err;
    for(U i=0;i<n;++i){
        float expected=triangle(state->frames+i)*0.5f;
        if(io->data[2*i]!=expected||io->data[2*i+1]!=expected)return -50;
    }
    state->frames+=n;state->blocks++;
    return 0;
}
int main(int argc,char **argv){
    Desc fx={0x61756678,0x6c62676e,0x4c427267,0,0};
    AudioComponentPlugInInterface *u=LBGainFactory(&fx);
    if(!u||u->Open(u,&fx))return 1;
    Chain chain={u,(Render)u->Lookup(RenderSelect),0,0};
    Callback source={input,&chain}, sink={output,&chain};
    if(!chain.process||((SetProperty)u->Lookup(SetProp))(u,23,1,0,&source,sizeof source)||
        ((Life)u->Lookup(Init))(u)||((SetParameter)u->Lookup(SetParam))(u,0,0,0,0.5f,0))return 2;
    Desc device={0x61756f75,0x64656620,0x6170706c,0,0};
    Stream fmt={48000,0x6c70636d,9,8,1,8,2,32,0};
    void *comp=AudioComponentFindNext(0,&device),*out=0;
    if(!comp||AudioComponentInstanceNew(comp,&out))return 3;
    if(AudioUnitSetProperty(out,8,1,0,&fmt,sizeof fmt)||AudioUnitSetProperty(out,23,1,0,&sink,sizeof sink))return 4;
    if(AudioUnitInitialize(out)||AudioOutputUnitStart(out))return 5;
    int passes=(argc==2 && argv[1][0]==115)?50:1;
    for(int i=0;i<passes;++i)if(usleep(300000))return 9;
    if(AudioOutputUnitStop(out)||AudioUnitUninitialize(out)||AudioComponentInstanceDispose(out))return 6;
    if(((Life)u->Lookup(Uninit))(u)||u->Close(u))return 7;
    return chain.frames>=4800u*passes && chain.blocks>=5u*passes ? 74:8;
}
