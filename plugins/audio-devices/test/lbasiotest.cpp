// lbasiotest.dll: an ASIO driver without a device, for the tests of LogicBridge. It keeps time like an interface and is wired from its outputs to its inputs:
// what an output plays is recorded by the input of the same number at that instant. Nothing sounds.
// LB_ASIO_TEST_OPTS="size=64:2048:256:-1;type=18;in=2;out=2;extra=37:21;rates=15;early=0;reset=0;ready=1;ppm=0;lazy=0;keep=0" (least:most:preferred:step; more latency
// LB_ASIO_TEST_GRAB=<endpoint id>: the driver takes this device of Windows for itself, as the driver of a sound chip does; busy=1: it says that it runs at 0 Hz and refuses every rate.
// (extra: of the input and the output than one block; early: calls bufferSwitch within start(); reset: asks for a restart after so many blocks)
// lazy=40: stop() only tells the thread to end, nothing waits for it, and the thread takes so many ms until it does its first work (the driver of a sound chip is like that);
// keep=1: the thread lives until the driver is released. (A released driver's memory is overwritten.)
#include "lb_audio_asio_abi.hpp"
#include "lb_audio_format.hpp"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <avrt.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
using namespace lb_asio; using lb_audio::Sample;
static const CLSID kId = {0x4C420000, 0x5445, 0x5354, {0x41, 0x53, 0x49, 0x4F, 0x44, 0x52, 0x49, 0x56}};
static double Option(const char* name, int part, double otherwise)
{
	const char* all = std::getenv("LB_ASIO_TEST_OPTS"); if (all == nullptr) return otherwise;
	const char* at = std::strstr(all, name); if (at == nullptr) return otherwise; at += std::strlen(name) + 1;
	for (; part > 0; --part) { while (*at != 0 && *at != ':' && *at != ';') ++at; if (*at != ':') return otherwise; ++at; }
	return std::atof(at);
}
static double Now() { LARGE_INTEGER t, f; QueryPerformanceCounter(&t); QueryPerformanceFrequency(&f); return static_cast<double>(t.QuadPart) * 1e9 / static_cast<double>(f.QuadPart); }
class Test final : public Driver {
	std::atomic<ULONG> refs{1}; Long inputs = 0, outputs = 0, size = 0, type = 18, inMore = 0, outMore = 0; double rate = 48000; std::vector<void*> halves[2]; Callbacks* calls = nullptr;
	std::vector<float> wire; std::size_t length = 0; HANDLE thread = nullptr; std::atomic<bool> running{false}; std::uint64_t blocks = 0; std::atomic<int> ready{0}; static inline int resets = 0; std::atomic<bool> ending{false};
	void Join() { if (thread) { WaitForSingleObject(thread, INFINITE); CloseHandle(thread); thread = nullptr; } }
	IAudioClient* grabbed = nullptr;
	void Grab()
	{
		const wchar_t* id = _wgetenv(L"LB_ASIO_TEST_GRAB"); if (id == nullptr || grabbed != nullptr) return;
		IMMDeviceEnumerator* e = nullptr; IMMDevice* d = nullptr; WAVEFORMATEX f{WAVE_FORMAT_PCM, 2, 48000, 192000, 4, 16, 0}; REFERENCE_TIME normal = 0, least = 0; HRESULT hr;
		if (SUCCEEDED(hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&e))) && SUCCEEDED(hr = e->GetDevice(id, &d)) && SUCCEEDED(hr = d->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&grabbed)))) {
			grabbed->GetDevicePeriod(&normal, &least); hr = grabbed->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, 0, normal, normal, &f, nullptr); if (SUCCEEDED(hr)) hr = grabbed->Start();
			if (FAILED(hr)) { grabbed->Release(); grabbed = nullptr; }
		}
		std::fprintf(stderr, "TEST the driver takes the device: %08lx\n", static_cast<unsigned long>(hr)); if (d) d->Release(); if (e) e->Release();
	}
	void Free() { if (grabbed) { grabbed->Stop(); grabbed->Release(); grabbed = nullptr; std::fprintf(stderr, "TEST the driver frees the device\n"); } }
	bool Busy() const { return Option("busy", 0, 0) != 0; }
	Sample Format() const { return type == kInt16 ? Sample::Int16 : type == kInt24 ? Sample::Int24 : type == kFloat32 ? Sample::Float32 : type == kFloat64 ? Sample::Float64 : type == kInt32Low24 ? Sample::Int32Low24 : Sample::Int32; }
	Long InLatency() const { return size + inMore; } Long OutLatency() const { return size + outMore; }
	void Block()
	{
		const int half = static_cast<int>(blocks & 1); const std::uint64_t first = blocks * size; const Long delay = InLatency() + OutLatency(); std::vector<float> one(size);
		for (Long c = 0; c < inputs; ++c) { // what the wire carried when these frames were recorded
			for (Long i = 0; i < size; ++i) { const std::int64_t from = static_cast<std::int64_t>(first) + i - delay; one[i] = from < 0 || c >= outputs ? 0.0f : wire[(static_cast<std::size_t>(from) % length) * outputs + c]; }
			lb_audio::PutSamples(Format(), halves[half][c], 1, one.data(), 1, size);
		}
		calls->bufferSwitch(half, 1);
		for (Long c = 0; c < outputs; ++c) { lb_audio::GetSamples(Format(), halves[half][inputs + c], 1, one.data(), 1, size); for (Long i = 0; i < size; ++i) wire[(static_cast<std::size_t>(first + i) % length) * outputs + c] = one[i]; }
		++blocks;
	}
	static DWORD WINAPI Clockwork(void* p)
	{
		auto* t = static_cast<Test*>(p); DWORD task = 0; if (const double lazy = Option("lazy", 0, 0); lazy > 0) { Sleep(static_cast<DWORD>(lazy)); t->calls->message(kSelectorSupported, kOverload, nullptr, nullptr); } AvSetMmThreadCharacteristicsW(L"Pro Audio", &task);
		HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS); const double begin = Now(), step = t->size * 1e9 / (t->rate * (1 + Option("ppm", 0, 0) * 1e-6)); const std::uint64_t early = t->blocks, after = static_cast<std::uint64_t>(Option("reset", 0, 0));
		while (t->running.load()) {
			const double due = begin + static_cast<double>(t->blocks - early + 1) * step; double left = due - Now();
			if (left > 600000 && timer) { LARGE_INTEGER d; d.QuadPart = -static_cast<LONGLONG>((left - 500000) / 100); SetWaitableTimer(timer, &d, 0, nullptr, nullptr, FALSE); WaitForSingleObject(timer, 1000); }
			while (Now() < due) YieldProcessor();
			if (!t->running.load()) break;
			t->Block();
			if (after != 0 && t->blocks == after && resets++ == 0) t->calls->message(kResetRequest, 0, nullptr, nullptr);
		}
		CloseHandle(timer); while (Option("keep", 0, 0) != 0 && !t->ending.load()) Sleep(1); return 0;
	}
public:
	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override { if (id == IID_IUnknown || id == kId) { *out = this; AddRef(); return S_OK; } *out = nullptr; return E_NOINTERFACE; }
	ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
	ULONG STDMETHODCALLTYPE Release() override { const ULONG n = --refs; if (n == 0) { ending = true; disposeBuffers(); if (Option("lazy", 0, 0) == 0) Join(); Free(); this->~Test(); std::memset(static_cast<void*>(this), 0x61, sizeof(Test)); } return n; }
	Long init(void*) override { type = static_cast<Long>(Option("type", 0, 18)); inputs = static_cast<Long>(Option("in", 0, 2)); outputs = static_cast<Long>(Option("out", 0, 2)); inMore = static_cast<Long>(Option("extra", 0, 37)); outMore = static_cast<Long>(Option("extra", 1, 21)); return 1; }
	void getDriverName(char* name) override { std::strcpy(name, "LogicBridge Test ASIO"); }
	Long getDriverVersion() override { return 1; }
	void getErrorMessage(char* text) override { std::strcpy(text, "test driver"); }
	Long start() override
	{
		if (size == 0) return kNotPresent; blocks = 0; length = static_cast<std::size_t>(rate); wire.assign(length * (outputs + 1), 0.0f); running = true;
		for (int i = 0; i < static_cast<int>(Option("early", 0, 0)); ++i) Block();
		thread = CreateThread(nullptr, 0, &Clockwork, this, 0, nullptr); return 0;
	}
	Long stop() override { running = false; if (Option("lazy", 0, 0) == 0 && Option("keep", 0, 0) == 0) Join(); return 0; }
	Long getChannels(Long* in, Long* out) override { *in = inputs; *out = outputs; return 0; }
	Long getLatencies(Long* in, Long* out) override { *in = InLatency(); *out = OutLatency(); return 0; }
	Long getBufferSize(Long* least, Long* most, Long* preferred, Long* step) override { *least = static_cast<Long>(Option("size", 0, 32)); *most = static_cast<Long>(Option("size", 1, 2048)); *preferred = static_cast<Long>(Option("size", 2, 256)); *step = static_cast<Long>(Option("size", 3, -1)); return 0; }
	Long canSampleRate(Rate r) override { if (Busy()) { std::fprintf(stderr, "TEST asked for %.0f Hz\n", r); return kNotPresent; } static const double all[] = {44100, 48000, 88200, 96000, 176400, 192000}; for (int i = 0; i < 6; ++i) if (r == all[i] && (static_cast<int>(Option("rates", 0, 15)) >> i & 1)) return 0; return kNoClock; }
	Long getSampleRate(Rate* r) override { *r = Busy() ? 0 : rate; return 0; }
	Long setSampleRate(Rate r) override { if (canSampleRate(r) != 0) return kNoClock; rate = r; return 0; }
	Long getClockSources(Clock*, Long* n) override { *n = 0; return 0; }
	Long setClockSource(Long) override { return 0; }
	Long getSamplePosition(Wide*, Wide*) override { return kNotPresent; }
	Long getChannelInfo(Channel* c) override { c->isActive = size != 0; c->group = 0; c->type = type; std::snprintf(c->name, 32, "%s %ld", c->isInput ? "In" : "Out", c->channel + 1); return 0; }
	Long createBuffers(Buffer* b, Long count, Long frames, Callbacks* c) override
	{
		Long least, most, preferred, step; getBufferSize(&least, &most, &preferred, &step); if (frames < least || frames > most || count != inputs + outputs) return kInvalidMode;
		disposeBuffers(); Grab(); size = frames; calls = c; for (auto& h : halves) h.clear();
		for (Long i = 0; i < count; ++i) for (int h = 0; h < 2; ++h) { b[i].halves[h] = std::calloc(static_cast<std::size_t>(frames), 8); halves[h].push_back(b[i].halves[h]); }
		return 0;
	}
	Long disposeBuffers() override { stop(); for (auto& h : halves) { for (void* p : h) std::free(p); h.clear(); } size = 0; return 0; }
	Long controlPanel() override { return kNotPresent; }
	Long future(Long, void*) override { return kInvalidParameter; }
	Long outputReady() override { ++ready; return Option("ready", 0, 1) != 0 ? 0 : kNotPresent; }
};
struct Factory final : IClassFactory {
	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override { if (id == IID_IUnknown || id == IID_IClassFactory) { *out = this; return S_OK; } *out = nullptr; return E_NOINTERFACE; }
	ULONG STDMETHODCALLTYPE AddRef() override { return 2; } ULONG STDMETHODCALLTYPE Release() override { return 1; }
	HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown*, REFIID, void** out) override { *out = static_cast<Driver*>(new Test); return S_OK; }
	HRESULT STDMETHODCALLTYPE LockServer(BOOL) override { return S_OK; }
};
extern "C" HRESULT STDAPICALLTYPE DllGetClassObject(REFCLSID id, REFIID, void** out) { static Factory f; if (id != kId) return CLASS_E_CLASSNOTAVAILABLE; *out = &f; return S_OK; }
