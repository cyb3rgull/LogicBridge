#pragma once
typedef unsigned U;
typedef unsigned long long U64;
typedef struct {U type,sub,vendor,flags,mask;} Desc;
typedef struct {double sample; U64 host; double rate; U64 clock; char smpte[24]; U flags,reserved;} Time;
typedef struct {U count,pad,channels,size; float *data;} Buffers;
typedef int (*Render)(void*,U*,const Time*,U,U,Buffers*);
typedef struct {Render proc; void *context;} Callback;
typedef int (*Method)(void *,...);
typedef int (*Life)(void *);
typedef int (*SetProperty)(void*,U,U,U,const void*,U);
typedef int (*SetParameter)(void*,U,U,U,float,U);
typedef int (*GetParameter)(void*,U,U,U,float*);
typedef struct {
    int (*Open)(void *,void *);
    Life Close;
    Method (*Lookup)(short);
    void *reserved;
} AudioComponentPlugInInterface;
_Static_assert(sizeof(AudioComponentPlugInInterface)==32 && sizeof(Time)==64 && sizeof(Buffers)==24,"x64");
enum {Init=1,Uninit=2,SetProp=5,GetParam=6,SetParam=7,RenderSelect=14};
extern AudioComponentPlugInInterface *LBGainFactory(const Desc *);
