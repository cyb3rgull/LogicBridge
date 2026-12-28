#pragma once
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <avrt.h>
#include <stdint.h>
#include <cstring>
#include <cstdio>
#pragma comment(lib,"ole32.lib")
#pragma comment(lib,"avrt.lib")

// Single control thread, single default output, interleaved Float32 stereo.
namespace lbca {
#define LB_SYSV __attribute__((sysv_abi))
struct Desc { unsigned type,sub,vendor,flags,mask; };
struct Stream { double rate; unsigned format,flags,bpp,fpp,bpf,channels,bits,reserved; };
struct Time { double sample; uint64_t host; double rate; uint64_t clock; char smpte[24]; unsigned flags,reserved; };
struct Buffers { unsigned count,pad,channels,size; void *data; };
using Proc = int (LB_SYSV *)(void*,unsigned*,const Time*,unsigned,unsigned,Buffers*);
struct Render { Proc proc; void *context; };
static_assert(sizeof(Stream)==40 && sizeof(Time)==64 && sizeof(Buffers)==24);
struct Unit {
    Render callback{};
    Stream stream{};
    bool allocated=false,initialized=false;
    HANDLE stop=nullptr,ready=nullptr,thread=nullptr;
    HRESULT result=E_FAIL;
    uint64_t frames=0,calls=0,nonzero=0;
    struct Stats {
        long long hz=0,total=0,max=0;
        unsigned noPadding=0,overBudget=0,buffer=0;
        bool mmcss=false;
    } stats;
};
static Unit unit;
static char component;
static LB_SYSV void *find(void *previous,const Desc *d){
    if(previous||!d||(d->type && d->type!=0x61756f75)||
       d->sub!=0x64656620||(d->vendor && d->vendor!=0x6170706c)||d->mask)return nullptr;
    return &component;
}
static LB_SYSV int create(void *c,void **out){
    if(c!=&component||!out||unit.allocated)return -50;
    unit=Unit{}; unit.allocated=true; *out=&unit; return 0;
}
static bool valid(void *p){return p==&unit && unit.allocated;}
static LB_SYSV int set(void *p,unsigned id,unsigned scope,unsigned element,const void *value,unsigned size){
    if(!valid(p)||!value||element)return -50;
    if(unit.initialized)return -10849;
    if(id==23 && scope==1 && size==sizeof(Render)){
        unit.callback=*static_cast<const Render*>(value);
        return unit.callback.proc?0:-50;
    }
    if(id==8 && scope==1 && size==sizeof(Stream)){
        auto s=*static_cast<const Stream*>(value);
        if(s.format!=0x6c70636d||s.flags!=9||s.channels!=2||s.bpp!=8||s.bpf!=8||
           s.fpp!=1||s.bits!=32||!(s.rate==44100||s.rate==48000||s.rate==96000))return -10868;
        unit.stream=s; return 0;
    }
    return -10879;
}
static LB_SYSV int init(void *p){
    if(!valid(p)||!unit.callback.proc||!unit.stream.rate)return -50;
    unit.initialized=true; return 0;
}
template<class T> struct Ref {
    T *p=nullptr;
    ~Ref(){if(p)p->Release();}
    T *operator->() const{return p;}
    void **out(){return reinterpret_cast<void **>(&p);}
};
struct Wake {
    HANDLE h=CreateEventW(nullptr,FALSE,FALSE,nullptr);
    ~Wake(){if(h)CloseHandle(h);}
};
struct Priority {
    DWORD id=0;
    HANDLE h=AvSetMmThreadCharacteristicsW(L"Pro Audio",&id);
    ~Priority(){if(h)AvRevertMmThreadCharacteristics(h);}
};
#define LB_CHECK(call) do { HRESULT status=(call); if(FAILED(status))return status; }while(false)
static HRESULT fill(IAudioRenderClient *out,UINT32 n){
    BYTE *data=nullptr;
    LB_CHECK(out->GetBuffer(n,&data));
    Buffers buffers{1,0,2,n*8,data};
    Time t{}; t.sample=double(unit.frames); t.flags=1;
    unsigned flags=0;
    auto cb=unit.callback;
    LARGE_INTEGER before{},after{};
    QueryPerformanceCounter(&before);
    int err=cb.proc(cb.context,&flags,&t,0,n,&buffers);
    QueryPerformanceCounter(&after);
    const auto ticks=after.QuadPart-before.QuadPart;
    auto& stats=unit.stats;
    stats.total+=ticks;
    if(ticks>stats.max)stats.max=ticks;
    if(ticks*unit.stream.rate>double(n)*stats.hz)++stats.overBudget;
    if(err||buffers.data!=data||buffers.size!=n*8||buffers.channels!=2||buffers.count!=1){
        out->ReleaseBuffer(n,AUDCLNT_BUFFERFLAGS_SILENT); return E_FAIL;
    }
    bool silent=(flags&16)!=0;
    bool signal=false;
    if(!silent){
        auto samples=reinterpret_cast<float*>(data);
        for(unsigned i=0;i<n*2;++i)if(samples[i]!=0){signal=true;break;}
    }
    LB_CHECK(out->ReleaseBuffer(n,silent?AUDCLNT_BUFFERFLAGS_SILENT:0));
    ++unit.calls; unit.frames+=n; unit.nonzero+=signal;
    return S_OK;
}
static HRESULT pump(){
    Ref<IMMDeviceEnumerator> e;
    Ref<IMMDevice> device;
    Ref<IAudioClient> c;
    Ref<IAudioRenderClient> out;
    Wake event;
    if(!event.h)return E_FAIL;
    LB_CHECK(CoCreateInstance(__uuidof(MMDeviceEnumerator),nullptr,CLSCTX_ALL,__uuidof(IMMDeviceEnumerator),e.out()));
    LB_CHECK(e->GetDefaultAudioEndpoint(eRender,eMultimedia,&device.p));
    LB_CHECK(device->Activate(__uuidof(IAudioClient),CLSCTX_ALL,nullptr,c.out()));
    DWORD rate=static_cast<DWORD>(unit.stream.rate);
    WAVEFORMATEX f{WAVE_FORMAT_IEEE_FLOAT,2,rate,rate*8,8,32,0};
    LB_CHECK(c->Initialize(AUDCLNT_SHAREMODE_SHARED,AUDCLNT_STREAMFLAGS_EVENTCALLBACK,0,0,&f,nullptr));
    LB_CHECK(c->SetEventHandle(event.h));
    UINT32 size;
    LB_CHECK(c->GetBufferSize(&size));
    LB_CHECK(c->GetService(__uuidof(IAudioRenderClient),out.out()));
    Priority priority;
    LARGE_INTEGER hz{};
    if(!QueryPerformanceFrequency(&hz))return E_FAIL;
    unit.stats={};
    unit.stats.hz=hz.QuadPart; unit.stats.buffer=size; unit.stats.mmcss=priority.h!=nullptr;
    LB_CHECK(fill(out.p,size));
    LB_CHECK(c->Start());
    unit.result=S_OK;
    SetEvent(unit.ready);
    HANDLE waits[]={unit.stop,event.h};
    for(;;){
        DWORD w=WaitForMultipleObjects(2,waits,FALSE,2000);
        if(w==WAIT_OBJECT_0)return c->Stop();
        if(w!=WAIT_OBJECT_0+1)return E_FAIL;
        UINT32 padding;
        LB_CHECK(c->GetCurrentPadding(&padding));
        if(padding>size)return E_FAIL;
        if(!padding)++unit.stats.noPadding;
        if(size>padding)LB_CHECK(fill(out.p,size-padding));
    }
}
#undef LB_CHECK
static DWORD WINAPI worker(void*){
    HRESULT hr=CoInitializeEx(nullptr,COINIT_MULTITHREADED);
    if(SUCCEEDED(hr)){hr=pump(); CoUninitialize();}
    return static_cast<DWORD>(hr);
}
static void cleanup(){
    for(HANDLE *h:{&unit.thread,&unit.ready,&unit.stop}){
        if(*h)CloseHandle(*h);
        *h=nullptr;
    }
}
static LB_SYSV int stop(void *p){
    if(!valid(p)||!unit.thread||GetThreadId(unit.thread)==GetCurrentThreadId())return -50;
    SetEvent(unit.stop);
    if(WaitForSingleObject(unit.thread,5000)!=WAIT_OBJECT_0)return -10875;
    DWORD status=E_FAIL;
    GetExitCodeThread(unit.thread,&status);
    cleanup();
    std::fprintf(stderr,"LB_WASAPI hr=%08lx calls=%llu frames=%llu signal_buffers=%llu\n",
        status,unit.calls,unit.frames,unit.nonzero);
    const auto& s=unit.stats;
    if(s.hz && unit.calls)
        std::fprintf(stderr,"LB_CALLBACK mmcss=%d buffer=%u zero_padding=%u over_block_duration=%u mean_us=%.3f max_us=%.3f\n",
            int(s.mmcss),s.buffer,s.noPadding,s.overBudget,1.0e6*s.total/(s.hz*double(unit.calls)),1.0e6*s.max/s.hz);
    return FAILED(static_cast<HRESULT>(status))?-10875:0;
}
static LB_SYSV int start(void *p){
    if(!valid(p)||!unit.initialized||unit.thread)return -10867;
    unit.frames=unit.calls=unit.nonzero=0;
    unit.result=E_FAIL;
    unit.stop=CreateEventW(nullptr,TRUE,FALSE,nullptr);
    unit.ready=CreateEventW(nullptr,TRUE,FALSE,nullptr);
    if(unit.stop&&unit.ready)unit.thread=CreateThread(nullptr,0,worker,nullptr,0,nullptr);
    if(!unit.thread){cleanup();return -10875;}
    HANDLE waits[]={unit.ready,unit.thread};
    if(WaitForMultipleObjects(2,waits,FALSE,5000)!=WAIT_OBJECT_0){stop(p);return -10875;}
    return 0;
}
static LB_SYSV int uninit(void *p){
    if(!valid(p)||unit.thread)return -50;
    unit.initialized=false; return 0;
}
static LB_SYSV int dispose(void *p){
    if(!valid(p)||unit.thread)return -50;
    unit=Unit{};return 0;
}
#undef LB_SYSV
}
static uintptr_t lbAudio(const char* name){
    if(!name)return 0;
    if(*name=='_')++name;
#define LB_AUDIO(symbol,func) if(!std::strcmp(name,#symbol))return reinterpret_cast<uintptr_t>(&lbca::func)
    LB_AUDIO(AudioComponentFindNext,find);
    LB_AUDIO(AudioComponentInstanceNew,create);
    LB_AUDIO(AudioUnitSetProperty,set);
    LB_AUDIO(AudioUnitInitialize,init);
    LB_AUDIO(AudioOutputUnitStart,start);
    LB_AUDIO(AudioOutputUnitStop,stop);
    LB_AUDIO(AudioUnitUninitialize,uninit);
    LB_AUDIO(AudioComponentInstanceDispose,dispose);
#undef LB_AUDIO
    return 0;
}
