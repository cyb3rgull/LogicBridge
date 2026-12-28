#include "unit.h"
static int pull(void *p,U *flags,const Time *time,U bus,U n,Buffers *io){
    U *calls=p;
    if(!flags||bus||time->sample!=(double)*calls*128)return -999;
    for(U i=0;i<2*n;i++)io->data[i]=(float)((int)i-128)/256;
    ++*calls;
    return 0;
}
int main(void){
    Desc desc={0x61756678,0x6c62676e,0x4c427267,0,0};
    AudioComponentPlugInInterface *u=LBGainFactory(&desc);
    if(!u||u->reserved||!u->Lookup||u->Lookup(99)||u->Open(u,&desc))return 1;
    Life init=(Life)u->Lookup(Init), uninit=(Life)u->Lookup(Uninit);
    SetProperty property=(SetProperty)u->Lookup(SetProp);
    SetParameter set=(SetParameter)u->Lookup(SetParam);
    GetParameter get=(GetParameter)u->Lookup(GetParam);
    Render render=(Render)u->Lookup(RenderSelect);
    if(!init||!uninit||!property||!set||!get||!render)return 2;
    U flags=0,calls=0;
    float data[256];
    Buffers io={1,0,2,sizeof data,data};
    Time t={.flags=1};
    Callback input={pull,&calls};
    if(!render(u,&flags,&t,0,128,&io)||!init(u))return 3;
    if(property(u,23,1,0,&input,sizeof input)||init(u))return 4;
    if(!set(u,1,0,0,1,0)||!set(u,0,0,0,3,0))return 5;
    for(U k=0;k<8;++k){
        float gain=(float)k/4, value=-1;
        t.sample=k*128;
        if(set(u,0,0,0,gain,0)||get(u,0,0,0,&value)||value!=gain)return 6;
        if(render(u,&flags,&t,0,128,&io)||calls!=k+1)return 7;
        for(U i=0;i<256;i++)if(data[i]!=((int)i-128)*gain/256)return 8;
    }
    if(render(u,&flags,&t,0,128,&io)!=-999)return 9;
    if(uninit(u)||u->Close(u))return 10;
    return 73;
}
