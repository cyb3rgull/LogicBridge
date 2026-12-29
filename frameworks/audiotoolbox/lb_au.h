// LogicBridge: the declarations of the Audio Unit API (version 2) that lb_audiounits.m implements. Written down from Apple's
// public documentation; names shortened where they stay in this file. Also the host's plug-in calls (runtime/lb_vst3.hpp).
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
typedef struct { OSType type, subtype, maker; UInt32 flags, mask; } Description;
typedef struct { Float64 rate; UInt32 format, flags, packetBytes, packetFrames, frameBytes, channels, bits, reserved; } Format;
typedef struct { UInt32 channels, bytes; void *data; } Buffer;
typedef struct { UInt32 count; Buffer at[1]; } Buffers;
typedef struct { Float64 sample; UInt64 host; Float64 scalar; UInt64 word; UInt8 smpte[24]; UInt32 flags, reserved; } Stamp;
_Static_assert(sizeof(Description) == 20 && sizeof(Format) == 40 && sizeof(Buffer) == 16 && sizeof(Stamp) == 64, "layout");
typedef struct Instance *Unit; typedef struct Component *ComponentRef;
typedef OSStatus (*RenderCallback)(void *ref, UInt32 *flags, const Stamp *at, UInt32 bus, UInt32 frames, Buffers *data);
typedef void (*PropertyListener)(void *ref, Unit unit, UInt32 property, UInt32 scope, UInt32 element);
typedef struct { RenderCallback proc; void *ref; } Callback;
typedef struct { Unit source; UInt32 sourceBus, bus; } Connection;
typedef struct { char name[52]; CFStringRef unitName; UInt32 clump; CFStringRef cfName; UInt32 unit; Float32 min, max, normal; UInt32 flags; } ParameterInfo;
_Static_assert(sizeof(ParameterInfo) == 104, "layout");
typedef struct { void *ref; OSStatus (*beat)(void *, Float64 *, Float64 *); OSStatus (*bar)(void *, UInt32 *, Float32 *, UInt32 *, Float64 *);
    OSStatus (*transport)(void *, Boolean *, Boolean *, Float64 *, Boolean *, Float64 *, Float64 *);
    OSStatus (*transport2)(void *, Boolean *, Boolean *, Boolean *, Float64 *, Boolean *, Float64 *, Float64 *); } HostCallbacks;
typedef struct { SInt32 number; CFStringRef name; } Preset;
typedef struct { Unit unit; UInt32 id, scope, element; } ParameterRef;
typedef struct { UInt32 type; union { ParameterRef parameter; struct { Unit unit; UInt32 id, scope, element; } property; } at; } UnitEvent;
_Static_assert(sizeof(UnitEvent) == 32, "layout");
enum { kEventValue, kEventBegin, kEventEnd, kEventProperty };
typedef struct { CFURLRef bundle; CFStringRef view[1]; } CocoaView;
typedef struct { UInt32 id; const Float32 *value; CFStringRef text; } TextFromValue;
typedef struct { UInt32 id; CFStringRef text; Float32 value; } ValueFromText;
typedef struct { UInt32 id; SInt32 length; CFStringRef name; } NameInfo;
typedef struct { SInt16 in, out; } ChannelInfo;
typedef struct { SInt64 host; UInt16 length; UInt8 data[2]; } MidiPacketHead;
typedef OSStatus (*MidiOutput)(void *ref, const Stamp *at, UInt32 output, const void *packets);
typedef struct Interface { OSStatus (*open)(void *self, Unit instance); OSStatus (*close)(void *self); void *(*lookup)(SInt16 selector); void *reserved; } Interface;
typedef Interface *(*Factory)(const Description *);

enum { // scopes, selectors, results
    kGlobal = 0, kIn = 1, kOut = 2,
    kSelInitialize = 1, kSelUninitialize, kSelPropertyInfo, kSelGetProperty, kSelSetProperty, kSelGetParameter, kSelSetParameter, kSelReset = 9, kSelAddListener, kSelRemoveListener,
    kSelRender = 14, kSelAddNotify, kSelRemoveNotify, kSelSchedule, kSelRemoveListenerRef, kSelComplex, kSelProcess, kSelProcessMultiple,
    kSelMidi = 0x101, kSelSysEx, kSelMidiList = 0x107,
    kBadProperty = -10879, kBadParameter = -10878, kBadElement = -10877, kNoConnection = -10876, kFailedInit = -10875, kTooManyFrames = -10874, kBadFormat = -10868, kNotInitialized = -10867,
    kBadScope = -10866, kReadOnly = -10865, kBadValue = -10851, kNotInUse = -10850, kIsInitialized = -10849, kNoComponent = -66753 /* kAudioComponentErr_InstanceInvalidated family */,
    kParamError = -50 };
enum { // properties
    kClassInfo = 0, kMakeConnection, kSampleRate, kParameterList, kParameterInfo, kStreamFormat = 8, kElementCount = 11, kLatency, kChannelInfos, kMaxFrames, kValueStrings = 16, kTailTime = 20, kBypass,
    kLastError, kRenderCallback, kFactoryPresets, kRenderQuality = 26, kHostCallbacks, kInPlace = 29, kElementName, kCocoaUI, kTextFromValue = 33, kIDName, kClumpName, kPresentPreset, kOffline,
    kValueFromText, kPresentationLatency = 40, kMidiOutInfo = 47, kMidiOutCallback, kAllocateBuffer = 51, kNickName = 54, kSupportsMPE = 58, kLastSampleTime = 61, kMidiProtocol = 64, kHostMidiProtocol };
enum { kFlagRelease = 1 << 4, kFlagMeter = 1 << 15, kFlagClump = 1 << 20, kFlagStrings = 1 << 21, kFlagHighRes = 1 << 23, kFlagExpert = 1 << 26, kFlagCFName = 1 << 27, kFlagReadable = 1 << 30 };
#define kFlagWritable 0x80000000u
enum { kUnitGeneric = 0, kUnitIndexed = 1, kUnitBoolean = 2, kUnitCustom = 26 };
enum { kRenderPre = 1 << 2, kRenderPost = 1 << 3, kRenderSilence = 1 << 4, kRenderPostError = 1 << 8 };

// ---- the host's side (runtime/lb_vst3.hpp)
typedef struct { char cid[33], name[128], vendor[128], version[64], categories[128], path[1024]; int32_t instrument; } V3Entry;
typedef struct { int32_t channels, type, active; char name[128]; } V3Bus;
typedef struct { uint32_t id; int32_t steps, flags, unit; double normal; char title[128], shortTitle[128], units[64], group[128]; } V3Param;
typedef struct { int32_t offset; uint8_t status, data1, data2, live; } V3Midi;
typedef struct { uint32_t id; int32_t offset; double value; } V3Change;
typedef struct { double rate, tempo, beat, barBeat, cycleStart, cycleEnd; int64_t samples, continuous; int32_t numerator, denominator, playing, recording, cycling, valid; } V3Transport;
typedef struct { int32_t frames, inBusses, outBusses, midiCount, changeCount, offline; const int32_t *inChannels, *outChannels; float **in, **out; const V3Midi *midi; const V3Change *changes;
    const V3Transport *transport; uint64_t outSilence; } V3Process;
typedef struct { int32_t kind; uint32_t id; double value; int32_t a, b; } V3Note;
enum { kNoteBegin = 1, kNoteValue, kNoteEnd, kNoteRestart, kNoteResize, kNoteMidi };
enum { kV3Automate = 1, kV3ReadOnly = 2, kV3List = 8, kV3Hidden = 16, kV3Program = 1 << 15, kV3Bypass = 1 << 16 };
#define HOST extern __attribute__((weak_import))
HOST int32_t lbv3_validate(int32_t); HOST int32_t lbv3_about(int32_t, char *, int32_t); HOST void lbv3_restart(void *); HOST int32_t lbv3_count(void); HOST int32_t lbv3_entry(int32_t, V3Entry *); HOST void *lbv3_open(int32_t); HOST void lbv3_close(void *);
HOST int32_t lbv3_bus_count(void *, int32_t type, int32_t dir); HOST int32_t lbv3_bus(void *, int32_t type, int32_t dir, int32_t index, V3Bus *);
HOST int32_t lbv3_arrange(void *, int32_t *in, int32_t ins, int32_t *out, int32_t outs); HOST int32_t lbv3_activate_bus(void *, int32_t type, int32_t dir, int32_t index, int32_t on);
HOST int32_t lbv3_activate(void *, int32_t on, double rate, int32_t frames, int32_t offline); HOST int32_t lbv3_latency(void *); HOST uint32_t lbv3_tail(void *); HOST int32_t lbv3_process(void *, V3Process *); HOST int32_t lbv3_process_midi(void *, V3Process *, V3Midi *out, int32_t room, int32_t *made);
HOST int32_t lbv3_param_count(void *); HOST int32_t lbv3_param(void *, int32_t, V3Param *); HOST int32_t lbv3_params_again(void *); HOST double lbv3_param_get(void *, uint32_t);
HOST int32_t lbv3_param_text(void *, uint32_t, double, char *, int32_t); HOST int32_t lbv3_param_parse(void *, uint32_t, const char *, double *); HOST void lbv3_param_set(void *, uint32_t, double, int32_t);
HOST int32_t lbv3_state_get(void *, void **, uint64_t *); HOST int32_t lbv3_state_set(void *, const void *, uint64_t); HOST void lbv3_free(void *); HOST int32_t lbv3_next_note(void *, V3Note *);
HOST int32_t lbv3_editor_open(void *, uint64_t window, int32_t x, int32_t y, double scale, int32_t *w, int32_t *h, int32_t *resizable); HOST void lbv3_editor_close(void *);
HOST int32_t lbv3_editor_place(void *, uint64_t window, int32_t x, int32_t y, int32_t *w, int32_t *h, int32_t visible);
