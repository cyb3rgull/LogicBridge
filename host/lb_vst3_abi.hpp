#pragma once
// LogicBridge: the part of the VST 3 binary interface that a host needs, written down from its public documentation
// (steinbergmedia.github.io/vst3_doc). No SDK code. COM-like on Windows: every interface is a pointer to a table of functions,
// starting with queryInterface, addRef and release; interface identifiers are in GUID byte order.
// VST is a trademark of Steinberg Media Technologies GmbH.
#include <cstdint>
#include <cstring>

namespace lbv3 {
using int8 = std::int8_t; using int16 = std::int16_t; using int32 = std::int32_t; using int64 = std::int64_t;
using uint8 = std::uint8_t; using uint16 = std::uint16_t; using uint32 = std::uint32_t; using uint64 = std::uint64_t;
using tresult = int32; using TBool = uint8; using ParamID = uint32; using ParamValue = double; using char16 = char16_t;
using String128 = char16[128]; using TUID = char[16]; using SpeakerArrangement = uint64;

constexpr tresult kOk = 0, kFalse = 1, kNoInterface = static_cast<int32>(0x80004002L), kInvalidArgument = static_cast<int32>(0x80070057L),
	kNotImplemented = static_cast<int32>(0x80004001L), kInternalError = static_cast<int32>(0x80004005L);

struct Id {
	TUID bytes;
	constexpr Id(uint32 a, uint32 b, uint32 c, uint32 d) : bytes{
		char(a), char(a >> 8), char(a >> 16), char(a >> 24), char(b >> 16), char(b >> 24), char(b), char(b >> 8),
		char(c >> 24), char(c >> 16), char(c >> 8), char(c), char(d >> 24), char(d >> 16), char(d >> 8), char(d)} {}
	operator const char*() const { return bytes; }
	bool is(const char* other) const { return std::memcmp(bytes, other, 16) == 0; }
};

#define LBV3_ID(a, b, c, d) static constexpr Id iid{a, b, c, d}
struct FUnknown {
	LBV3_ID(0x00000000, 0x00000000, 0xC0000000, 0x00000046);
	virtual tresult queryInterface(const char* id, void** object) = 0;
	virtual uint32 addRef() = 0;
	virtual uint32 release() = 0;
};

// ---- factory
struct PFactoryInfo { char vendor[64], url[256], email[128]; int32 flags; };
struct PClassInfo { TUID cid; int32 cardinality; char category[32], name[64]; };
struct PClassInfo2 { TUID cid; int32 cardinality; char category[32], name[64]; uint32 classFlags; char subCategories[128], vendor[64], version[64], sdkVersion[64]; };
struct PClassInfoW { TUID cid; int32 cardinality; char category[32]; char16 name[64]; uint32 classFlags; char subCategories[128]; char16 vendor[64], version[64], sdkVersion[64]; };
static_assert(sizeof(PFactoryInfo) == 452 && sizeof(PClassInfo) == 116 && sizeof(PClassInfo2) == 440 && sizeof(PClassInfoW) == 696);
struct IPluginFactory : FUnknown {
	LBV3_ID(0x7A4D811C, 0x52114A1F, 0xAED9D2EE, 0x0B43BF9F);
	virtual tresult getFactoryInfo(PFactoryInfo* info) = 0;
	virtual int32 countClasses() = 0;
	virtual tresult getClassInfo(int32 index, PClassInfo* info) = 0;
	virtual tresult createInstance(const char* cid, const char* id, void** object) = 0;
};
struct IPluginFactory2 : IPluginFactory {
	LBV3_ID(0x0007B650, 0xF24B4C0B, 0xA464EDB9, 0xF00B2ABB);
	virtual tresult getClassInfo2(int32 index, PClassInfo2* info) = 0;
};
struct IPluginFactory3 : IPluginFactory2 {
	LBV3_ID(0x4555A2AB, 0xC1234E57, 0x9B122910, 0x36878931);
	virtual tresult getClassInfoUnicode(int32 index, PClassInfoW* info) = 0;
	virtual tresult setHostContext(FUnknown* context) = 0;
};

struct IBStream : FUnknown {
	LBV3_ID(0xC3BF6EA2, 0x30994752, 0x9B6BF990, 0x1EE33E9B);
	virtual tresult read(void* buffer, int32 count, int32* done) = 0;
	virtual tresult write(void* buffer, int32 count, int32* done) = 0;
	virtual tresult seek(int64 position, int32 mode, int64* result) = 0;
	virtual tresult tell(int64* position) = 0;
};
struct IPluginBase : FUnknown {
	LBV3_ID(0x22888DDB, 0x156E45AE, 0x8358B348, 0x08190625);
	virtual tresult initialize(FUnknown* context) = 0;
	virtual tresult terminate() = 0;
};

// ---- component
enum : int32 { kAudio = 0, kEvent = 1, kInput = 0, kOutput = 1, kMain = 0, kAux = 1 };
struct BusInfo { int32 mediaType, direction, channelCount; String128 name; int32 busType; uint32 flags; };
struct RoutingInfo { int32 mediaType, busIndex, channel; };
struct IComponent : IPluginBase {
	LBV3_ID(0xE831FF31, 0xF2D54301, 0x928EBBEE, 0x25697802);
	virtual tresult getControllerClassId(char* cid) = 0;
	virtual tresult setIoMode(int32 mode) = 0;
	virtual int32 getBusCount(int32 type, int32 direction) = 0;
	virtual tresult getBusInfo(int32 type, int32 direction, int32 index, BusInfo& info) = 0;
	virtual tresult getRoutingInfo(RoutingInfo& in, RoutingInfo& out) = 0;
	virtual tresult activateBus(int32 type, int32 direction, int32 index, TBool state) = 0;
	virtual tresult setActive(TBool state) = 0;
	virtual tresult setState(IBStream* state) = 0;
	virtual tresult getState(IBStream* state) = 0;
};

// ---- processing
struct ProcessSetup { int32 processMode, symbolicSampleSize, maxSamplesPerBlock; double sampleRate; };
struct AudioBusBuffers { int32 numChannels; uint64 silenceFlags; float** channels; };
struct IParamValueQueue : FUnknown {
	LBV3_ID(0x01263A18, 0xED074F6F, 0x98C9D356, 0x4686F9BA);
	virtual ParamID getParameterId() = 0;
	virtual int32 getPointCount() = 0;
	virtual tresult getPoint(int32 index, int32& offset, ParamValue& value) = 0;
	virtual tresult addPoint(int32 offset, ParamValue value, int32& index) = 0;
};
struct IParameterChanges : FUnknown {
	LBV3_ID(0xA4779663, 0x0BB64A56, 0xB44384A8, 0x466FEB9D);
	virtual int32 getParameterCount() = 0;
	virtual IParamValueQueue* getParameterData(int32 index) = 0;
	virtual IParamValueQueue* addParameterData(const ParamID& id, int32& index) = 0;
};
struct Event {
	int32 busIndex, sampleOffset; double ppqPosition; uint16 flags, type;
	union {
		struct { int16 channel, pitch; float tuning, velocity; int32 length, noteId; } noteOn;
		struct { int16 channel, pitch; float velocity; int32 noteId; float tuning; } noteOff;
		struct { uint32 size, type; const uint8* bytes; } data;
		struct { int16 channel, pitch; float pressure; int32 noteId; } polyPressure;
		struct { uint8 controlNumber; int8 channel, value, value2; } midiOut;
		uint64 room[3];
	};
};
static_assert(sizeof(Event) == 48);
enum : uint16 { kNoteOn = 0, kNoteOff = 1, kData = 2, kPolyPressure = 3, kMidiOut = 65535, kLive = 1 };
struct IEventList : FUnknown {
	LBV3_ID(0x3A2C4214, 0x346349FE, 0xB2C4F397, 0xB9695A44);
	virtual int32 getEventCount() = 0;
	virtual tresult getEvent(int32 index, Event& event) = 0;
	virtual tresult addEvent(Event& event) = 0;
};
struct ProcessContext {
	uint32 state; double sampleRate; int64 projectTimeSamples, systemTime, continuousTimeSamples;
	double projectTimeMusic, barPositionMusic, cycleStartMusic, cycleEndMusic, tempo; int32 timeSigNumerator, timeSigDenominator;
	struct { uint8 keyNote, rootNote; int16 chordMask; } chord;
	int32 smpteOffsetSubframes; struct { uint32 framesPerSecond, flags; } frameRate; int32 samplesToNextClock;
};
enum : uint32 { kPlaying = 1 << 1, kCycleActive = 1 << 2, kRecording = 1 << 3, kSystemTimeValid = 1 << 8, kProjectTimeMusicValid = 1 << 9, kTempoValid = 1 << 10,
	kBarPositionValid = 1 << 11, kCycleValid = 1 << 12, kTimeSigValid = 1 << 13, kContTimeValid = 1 << 17 };
struct ProcessData {
	int32 processMode, symbolicSampleSize, numSamples, numInputs, numOutputs; AudioBusBuffers *inputs, *outputs;
	IParameterChanges *inputParameterChanges, *outputParameterChanges; IEventList *inputEvents, *outputEvents; ProcessContext* processContext;
};
struct IAudioProcessor : FUnknown {
	LBV3_ID(0x42043F99, 0xB7DA453C, 0xA569E79D, 0x9AAEC33D);
	virtual tresult setBusArrangements(SpeakerArrangement* inputs, int32 numIns, SpeakerArrangement* outputs, int32 numOuts) = 0;
	virtual tresult getBusArrangement(int32 direction, int32 index, SpeakerArrangement& arrangement) = 0;
	virtual tresult canProcessSampleSize(int32 size) = 0;
	virtual uint32 getLatencySamples() = 0;
	virtual tresult setupProcessing(ProcessSetup& setup) = 0;
	virtual tresult setProcessing(TBool state) = 0;
	virtual tresult process(ProcessData& data) = 0;
	virtual uint32 getTailSamples() = 0;
};

// ---- controller
struct ParameterInfo { ParamID id; String128 title, shortTitle, units; int32 stepCount; ParamValue defaultNormalizedValue; int32 unitId, flags; };
static_assert(sizeof(ParameterInfo) == 792 && sizeof(BusInfo) == 276 && sizeof(ProcessSetup) == 24 && sizeof(AudioBusBuffers) == 24 && sizeof(ProcessData) == 80);
enum : int32 { kCanAutomate = 1, kIsReadOnly = 2, kIsWrapAround = 4, kIsList = 8, kIsHidden = 16, kIsProgramChange = 1 << 15, kIsBypass = 1 << 16 };
enum : int32 { kReloadComponent = 1, kIoChanged = 2, kParamValuesChanged = 4, kLatencyChanged = 8, kParamTitlesChanged = 16 };
struct IPlugView;
struct IComponentHandler : FUnknown {
	LBV3_ID(0x93A0BEA3, 0x0BD045DB, 0x8E890B0C, 0xC1E46AC6);
	virtual tresult beginEdit(ParamID id) = 0;
	virtual tresult performEdit(ParamID id, ParamValue value) = 0;
	virtual tresult endEdit(ParamID id) = 0;
	virtual tresult restartComponent(int32 flags) = 0;
};
struct IComponentHandler2 : FUnknown {
	LBV3_ID(0xF040B4B3, 0xA36045EC, 0xABCDC045, 0xB4D5A2CC);
	virtual tresult setDirty(TBool state) = 0;
	virtual tresult requestOpenEditor(const char* name) = 0;
	virtual tresult startGroupEdit() = 0;
	virtual tresult finishGroupEdit() = 0;
};
struct IEditController : IPluginBase {
	LBV3_ID(0xDCD7BBE3, 0x7742448D, 0xA874AACC, 0x979C759E);
	virtual tresult setComponentState(IBStream* state) = 0;
	virtual tresult setState(IBStream* state) = 0;
	virtual tresult getState(IBStream* state) = 0;
	virtual int32 getParameterCount() = 0;
	virtual tresult getParameterInfo(int32 index, ParameterInfo& info) = 0;
	virtual tresult getParamStringByValue(ParamID id, ParamValue value, char16* string) = 0;
	virtual tresult getParamValueByString(ParamID id, char16* string, ParamValue& value) = 0;
	virtual ParamValue normalizedParamToPlain(ParamID id, ParamValue value) = 0;
	virtual ParamValue plainParamToNormalized(ParamID id, ParamValue value) = 0;
	virtual ParamValue getParamNormalized(ParamID id) = 0;
	virtual tresult setParamNormalized(ParamID id, ParamValue value) = 0;
	virtual tresult setComponentHandler(IComponentHandler* handler) = 0;
	virtual IPlugView* createView(const char* name) = 0;
};
struct IMidiMapping : FUnknown {
	LBV3_ID(0xDF0FF9F7, 0x49B74669, 0xB63AB732, 0x7ADBF5E5);
	virtual tresult getMidiControllerAssignment(int32 bus, int16 channel, int16 controller, ParamID& id) = 0;
};
enum : int16 { kAfterTouch = 128, kPitchBend = 129, kControllerCount = 130 };
struct UnitInfo { int32 id, parentUnitId; String128 name; int32 programListId; };
struct ProgramListInfo { int32 id; String128 name; int32 programCount; };
struct IUnitInfo : FUnknown {
	LBV3_ID(0x3D4BD6B5, 0x913A4FD2, 0xA886E768, 0xA5EB92C1);
	virtual int32 getUnitCount() = 0;
	virtual tresult getUnitInfo(int32 index, UnitInfo& info) = 0;
	virtual int32 getProgramListCount() = 0;
	virtual tresult getProgramListInfo(int32 index, ProgramListInfo& info) = 0;
	virtual tresult getProgramName(int32 list, int32 index, char16* name) = 0;
	virtual tresult getProgramInfo(int32 list, int32 index, const char* attribute, char16* value) = 0;
	virtual tresult hasProgramPitchNames(int32 list, int32 index) = 0;
	virtual tresult getProgramPitchName(int32 list, int32 index, int16 pitch, char16* name) = 0;
	virtual int32 getSelectedUnit() = 0;
	virtual tresult selectUnit(int32 unit) = 0;
	virtual tresult getUnitByBus(int32 type, int32 direction, int32 bus, int32 channel, int32& unit) = 0;
	virtual tresult setUnitProgramData(int32 listOrUnit, int32 index, IBStream* data) = 0;
};

// ---- host and messages
struct IAttributeList : FUnknown {
	LBV3_ID(0x1E5F0AEB, 0xCC7F4533, 0xA2544011, 0x38AD5EE4);
	virtual tresult setInt(const char* id, int64 value) = 0;
	virtual tresult getInt(const char* id, int64& value) = 0;
	virtual tresult setFloat(const char* id, double value) = 0;
	virtual tresult getFloat(const char* id, double& value) = 0;
	virtual tresult setString(const char* id, const char16* string) = 0;
	virtual tresult getString(const char* id, char16* string, uint32 bytes) = 0;
	virtual tresult setBinary(const char* id, const void* data, uint32 bytes) = 0;
	virtual tresult getBinary(const char* id, const void*& data, uint32& bytes) = 0;
};
struct IMessage : FUnknown {
	LBV3_ID(0x936F033B, 0xC6C047DB, 0xBB0882F8, 0x13C1E613);
	virtual const char* getMessageID() = 0;
	virtual void setMessageID(const char* id) = 0;
	virtual IAttributeList* getAttributes() = 0;
};
struct IConnectionPoint : FUnknown {
	LBV3_ID(0x70A4156F, 0x6E6E4026, 0x989148BF, 0xAA60D8D1);
	virtual tresult connect(IConnectionPoint* other) = 0;
	virtual tresult disconnect(IConnectionPoint* other) = 0;
	virtual tresult notify(IMessage* message) = 0;
};
struct IHostApplication : FUnknown {
	LBV3_ID(0x58E595CC, 0xDB2D4969, 0x8B6AAF8C, 0x36A664E5);
	virtual tresult getName(char16* name) = 0;
	virtual tresult createInstance(char* cid, char* id, void** object) = 0;
};

// ---- editor
struct ViewRect { int32 left, top, right, bottom; };
struct IPlugFrame : FUnknown {
	LBV3_ID(0x367FAF01, 0xAFA94693, 0x8D4DA2A0, 0xED0882A3);
	virtual tresult resizeView(IPlugView* view, ViewRect* size) = 0;
};
struct IPlugView : FUnknown {
	LBV3_ID(0x5BC32507, 0xD06049EA, 0xA6151B52, 0x2B755B29);
	virtual tresult isPlatformTypeSupported(const char* type) = 0;
	virtual tresult attached(void* parent, const char* type) = 0;
	virtual tresult removed() = 0;
	virtual tresult onWheel(float distance) = 0;
	virtual tresult onKeyDown(char16 key, int16 code, int16 modifiers) = 0;
	virtual tresult onKeyUp(char16 key, int16 code, int16 modifiers) = 0;
	virtual tresult getSize(ViewRect* size) = 0;
	virtual tresult onSize(ViewRect* size) = 0;
	virtual tresult onFocus(TBool state) = 0;
	virtual tresult setFrame(IPlugFrame* frame) = 0;
	virtual tresult canResize() = 0;
	virtual tresult checkSizeConstraint(ViewRect* rect) = 0;
};
struct IPlugInterfaceSupport : FUnknown {
	LBV3_ID(0x4FB58B9E, 0x9EAA4E0F, 0xAB361C1C, 0xCCB56FEA);
	virtual tresult isPlugInterfaceSupported(const char* id) = 0;
};
struct IPlugViewContentScaleSupport : FUnknown {
	LBV3_ID(0x65ED9690, 0x8AC44525, 0x8AADEF7A, 0x72EA703F);
	virtual tresult setContentScaleFactor(float factor) = 0;
};
#undef LBV3_ID
} // namespace lbv3
