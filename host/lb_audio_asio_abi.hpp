#pragma once
// LogicBridge: the binary interface of ASIO drivers, as far as a host needs it (R558). Written from the interface's public description: names, numbers and the
// order of the functions; no part of the ASIO SDK is in here. ASIO is a trademark of Steinberg Media Technologies GmbH.
#include <windows.h>
#include <unknwn.h>
namespace lb_asio {
using Long = long; // 32 bits
using Rate = double;
enum : Long { kOk = 0, kSuccess = 0x3f4847a0, kNotPresent = -1000, kHardwareMalfunction = -999, kInvalidParameter = -998, kInvalidMode = -997, kNotAdvancing = -996, kNoClock = -995, kNoMemory = -994 };
enum : Long { kSelectorSupported = 1, kEngineVersion = 2, kResetRequest = 3, kBufferSizeChange = 4, kResyncRequest = 5, kLatenciesChanged = 6, kSupportsTimeInfo = 7, kSupportsTimeCode = 8, kOverload = 15 };
enum : Long { // sample types: the big endian ones (0..15) and DSD (32 and up) are not taken
	kInt16 = 16, kInt24 = 17, kInt32 = 18, kFloat32 = 19, kFloat64 = 20, kInt32Low16 = 24, kInt32Low18 = 25, kInt32Low20 = 26, kInt32Low24 = 27
};
#pragma pack(push, 4)
struct Wide { unsigned long high, low; }; // a 64 bit number, its upper half first
struct Buffer { Long isInput, channel; void* halves[2]; };
struct Channel { Long channel, isInput, isActive, group, type; char name[32]; };
struct Clock { Long index, channel, group, isCurrent; char name[32]; };
struct Time { // what bufferSwitchTimeInfo gets
	Long reserved[4];
	struct { double speed; Wide system, position; Rate rate; unsigned long flags; char reserved[12]; } info;
	struct { double speed; Wide samples; unsigned long flags; char reserved[64]; } code;
};
struct Callbacks {
	void (*bufferSwitch)(Long half, Long direct);
	void (*rateChanged)(Rate rate);
	Long (*message)(Long selector, Long value, void* text, double* number);
	Time* (*bufferSwitchTimeInfo)(Time* time, Long half, Long direct);
};
#pragma pack(pop)
struct Driver : IUnknown {
	virtual Long init(void* window) = 0;       // 1: it is there
	virtual void getDriverName(char* name) = 0;
	virtual Long getDriverVersion() = 0;
	virtual void getErrorMessage(char* text) = 0;
	virtual Long start() = 0;
	virtual Long stop() = 0;
	virtual Long getChannels(Long* inputs, Long* outputs) = 0;
	virtual Long getLatencies(Long* input, Long* output) = 0;
	virtual Long getBufferSize(Long* least, Long* most, Long* preferred, Long* step) = 0;
	virtual Long canSampleRate(Rate rate) = 0;
	virtual Long getSampleRate(Rate* rate) = 0;
	virtual Long setSampleRate(Rate rate) = 0;
	virtual Long getClockSources(Clock* clocks, Long* count) = 0;
	virtual Long setClockSource(Long index) = 0;
	virtual Long getSamplePosition(Wide* position, Wide* time) = 0;
	virtual Long getChannelInfo(Channel* channel) = 0;
	virtual Long createBuffers(Buffer* buffers, Long count, Long size, Callbacks* callbacks) = 0;
	virtual Long disposeBuffers() = 0;
	virtual Long controlPanel() = 0;
	virtual Long future(Long selector, void* data) = 0;
	virtual Long outputReady() = 0;
};
}
