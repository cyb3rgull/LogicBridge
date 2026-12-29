#pragma once
// LogicBridge: host audio device layer for the guest's CoreAudio HAL (outputs/LogicBridge/darling/audio/lb_coreaudio.c).
// Guest code calls these lbau_* functions (SysV ABI) through the host symbol table, as with lbws_* (lb_winsrv.hpp).
//
// The guest owns the real-time IO thread (a guest pthread, so guest thread-local state is valid in the IOProc). It asks for the buffer of the next IO
// cycle with lbau_render_begin(), lets the client write into it and hands it back with lbau_render_end(). In the same cycle it reads its input with
// lbau_input_read(). What stands behind these calls is chosen by the id of the device alone (R558); neither the guest nor Logic knows the difference:
//
//   WASAPI:<endpoint>      SharedOutput, SharedInput        lb_audio_shared.inc     the Windows engine mixes, every program can play
//   WASAPI-EX:<endpoint>   ExclusiveOutput, ExclusiveInput  lb_audio_exclusive.inc  the device itself, in its own format, for this program alone
//   ASIO:<class id>        AsioOutput, AsioInput            lb_audio_asio.inc       the driver of the interface's maker; input and output in one cycle
//
// An output is a Stream (below); one that is fed in whole blocks of the device derives from BlockOutput (lb_audio_block.inc). An input is an InputSource
// (lb_audio_devices.inc), read through the Follower (lb_audio_input.hpp) or, where it is driven by the same clock as the output, directly.
// Which devices there are, in which modes, and what they can do: lb_audio_catalog.inc.
//
// lbau_thread_realtime() puts the calling thread into MMCSS "Pro Audio" at critical priority.
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <avrt.h>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <vector>
#include "lb_audio_input.hpp"
#include "lb_audio_format.hpp"
#include "lb_audio_deliver.hpp"
#include "lb_audio_asio_abi.hpp"

namespace lb_audio {
#define LB_SYSV __attribute__((sysv_abi))

// Shared with the guest (keep in sync with lb_coreaudio.c).
struct Endpoint {
	std::uint32_t available, channels;
	double rate;                                   // the engine's mix format
	std::uint32_t default_period, min_period, fundamental_period, max_period; // frames at `rate` (IAudioClient3), 0 if unknown
	char name[128];                                // UTF-8 friendly name
	char uid[160];                                 // UTF-8 device id, see above
};
struct StreamInfo {
	std::uint32_t buffer_frames, period_frames, latency_frames, low_latency, converted;
	std::uint32_t lead_frames;                     // from the start of a cycle to the sound of its first frame, at most; 0: not known, to be measured
	std::uint64_t frames, cycles, waits, underruns, signal_cycles;
	float peak; std::uint32_t max_cycle_us;
};

// One stream to a device, whatever its kind. It is used by one thread, the guest's IO thread.
struct Stream {
	UINT32 buffer_frames = 0, period_frames = 0, channels = 0, latency_frames = 0, lead_frames = 0, io_frames = 0;
	double rate = 0;
	double scale = 1, shift = 0;                   // the client's frames per frame of the device, where the rate is converted, and the frames that takes
	bool started = false, low_latency = false, converted = false, stats = false;
	const char* mode = "";
	std::string device;                            // its id, with the kind
	float* current = nullptr;                      // the cycle between Begin and End
	Tap tap;
	LARGE_INTEGER begin{}, hz{};
	std::uint64_t frames = 0, cycles = 0, waits = 0, signal_cycles = 0;
	std::atomic<std::uint64_t> underruns{0};
	float peak = 0; std::uint32_t max_cycle_us = 0;
	float window_peak = 0; std::uint64_t window_signal = 0;
	std::uint32_t window_cycle_us = 0;

	virtual ~Stream() = default;
	std::uint32_t InClientFrames(std::uint32_t own) const { return static_cast<std::uint32_t>(own * scale + 0.5); }
	std::uint32_t Lead() const { return lead_frames == 0 ? 0 : static_cast<std::uint32_t>(lead_frames * scale + shift + 0.5); }
	// Waits until the next cycle is due and answers the buffer for it (interleaved float). S_FALSE: not within `timeout`; an error: the device is gone.
	virtual HRESULT Begin(std::uint32_t frames, DWORD timeout, float** buffer) = 0;
	virtual HRESULT End(std::uint32_t frames, bool silent) = 0;
	// The device had played *played seconds of the stream at the host time *host (QPC, ns). False: not known (yet).
	virtual bool Clock(double* played, std::uint64_t* host, HRESULT* status) = 0;
	static Stream*& Current() { thread_local Stream* one = nullptr; return one; } // the one whose cycle runs on this thread
};
inline std::uint64_t NowNs() { static const double unit = [] { LARGE_INTEGER hz; QueryPerformanceFrequency(&hz); return 1e9 / static_cast<double>(hz.QuadPart); }(); LARGE_INTEGER t; QueryPerformanceCounter(&t); return static_cast<std::uint64_t>(static_cast<double>(t.QuadPart) * unit); }

enum class Backend : std::uint32_t { Shared, Exclusive, Asio };
// Takes the kind of a device id off; an id without one is a shared WASAPI endpoint (the ids before R558).
inline Backend BackendOf(const char*& uid)
{
	if (uid == nullptr) return Backend::Shared;
	auto is = [&](const char* kind) { const std::size_t n = std::strlen(kind); if (std::strncmp(uid, kind, n) != 0) return false; uid += n; return true; };
	if (is("WASAPI-EX:")) return Backend::Exclusive;
	if (is("ASIO:")) return Backend::Asio;
	is("WASAPI:"); return Backend::Shared;
}

inline void EnsureCom()
{
	thread_local bool done = false;
	if (!done) { CoInitializeEx(nullptr, COINIT_MULTITHREADED); done = true; }
}

inline HRESULT DefaultDevice(std::uint32_t direction, IMMDevice** out)
{
	EnsureCom();
	IMMDeviceEnumerator* e = nullptr;
	HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&e));
	if (FAILED(hr)) return hr;
	hr = e->GetDefaultAudioEndpoint(direction == 0 ? eRender : eCapture, eConsole, out);
	e->Release();
	return hr;
}

inline void Utf8(const wchar_t* w, char* out, int size)
{
	out[0] = 0;
	if (w != nullptr) WideCharToMultiByte(CP_UTF8, 0, w, -1, out, size, nullptr, nullptr);
	out[size - 1] = 0;
}

inline int Describe(IMMDevice* device, Endpoint* out)
{
	LPWSTR id = nullptr;
	if (SUCCEEDED(device->GetId(&id)) && id != nullptr) { Utf8(id, out->uid, sizeof out->uid); CoTaskMemFree(id); }
	IPropertyStore* store = nullptr;
	if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, &store)) && store != nullptr) {
		static const PROPERTYKEY friendlyName = {{0xa45c254e, 0xdf1c, 0x4efd, {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}}, 14};
		PROPVARIANT value; PropVariantInit(&value);
		if (SUCCEEDED(store->GetValue(friendlyName, &value)) && value.vt == VT_LPWSTR) Utf8(value.pwszVal, out->name, sizeof out->name);
		PropVariantClear(&value);
		store->Release();
	}
	IAudioClient3* client = nullptr;
	IAudioClient* base = nullptr;
	HRESULT hr = device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client));
	if (SUCCEEDED(hr)) base = client;
	else hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&base));
	if (SUCCEEDED(hr) && base != nullptr) {
		WAVEFORMATEX* mix = nullptr;
		if (SUCCEEDED(base->GetMixFormat(&mix)) && mix != nullptr) {
			out->available = 1; out->channels = mix->nChannels; out->rate = mix->nSamplesPerSec;
			UINT32 def = 0, fund = 0, mn = 0, mx = 0;
			if (client != nullptr && SUCCEEDED(client->GetSharedModeEnginePeriod(mix, &def, &fund, &mn, &mx))) {
				out->default_period = def; out->fundamental_period = fund; out->min_period = mn; out->max_period = mx;
			} else {
				REFERENCE_TIME defaultPeriod = 0, minimumPeriod = 0;
				if (SUCCEEDED(base->GetDevicePeriod(&defaultPeriod, &minimumPeriod)))
					out->default_period = out->min_period = out->max_period = static_cast<std::uint32_t>(defaultPeriod * out->rate / 10000000.0 + 0.5);
			}
			CoTaskMemFree(mix);
		}
		base->Release();
	}
	return out->available ? 0 : 1;
}
LB_SYSV inline int DefaultEndpoint(std::uint32_t direction, Endpoint* out)
{
	if (out == nullptr) return -1;
	std::memset(out, 0, sizeof *out);
	IMMDevice* device = nullptr;
	if (FAILED(DefaultDevice(direction, &device)) || device == nullptr) return 1;
	const int answer = Describe(device, out);
	device->Release();
	return answer;
}
// MMCSS "Pro Audio" at critical priority for the calling thread (on != 0), or back to normal.
LB_SYSV inline int ThreadRealtime(std::uint32_t on)
{
	thread_local HANDLE task = nullptr;
	if (on && task == nullptr) {
		DWORD index = 0;
		task = AvSetMmThreadCharacteristicsW(L"Pro Audio", &index);
		if (task != nullptr) AvSetMmThreadPriority(task, AVRT_PRIORITY_CRITICAL);
		else SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
		return task != nullptr ? 1 : 0;
	}
	if (!on && task != nullptr) { AvRevertMmThreadCharacteristics(task); task = nullptr; }
	return 1;
}
LB_SYSV inline std::int32_t StreamClock(std::uint64_t handle, double* played, std::uint64_t* host_ns);

// The device on which the client plays, with its kind ("": on none).
class Playing {
public:
	static std::string Now() { std::lock_guard<std::mutex> g(Lock()); return Id(); }
	static void Begins(const std::string& id) { std::lock_guard<std::mutex> g(Lock()); Id() = id; }
	static void Ends(const std::string& id) { std::lock_guard<std::mutex> g(Lock()); if (Id() == id) Id().clear(); }
private:
	static std::mutex& Lock() { static std::mutex lock; return lock; }
	static std::string& Id() { static std::string id; return id; }
};

#include "lb_audio_devices.inc"
#include "lb_audio_convert.inc"
#include "lb_audio_block.inc"
#include "lb_audio_shared.inc"
#include "lb_audio_exclusive.inc"
#include "lb_audio_asio.inc"
#include "lb_audio_recording.inc"
#include "lb_audio_catalog.inc"

// Opens an output in the client's rate, or in the nearest one that the device has.
template <class Output> HRESULT OpenBlocks(std::unique_ptr<Stream>& stream, const char* uid, double rate, std::uint32_t channels, std::uint32_t frames)
{
	HRESULT hr = E_FAIL;
	for (double own : RatesFor(rate)) {
		stream.reset(); auto o = std::make_unique<Output>();
		if (own != rate) { o->change = std::make_unique<RateChange>(rate, own, channels, frames); o->clientRate = rate; o->converted = true; }
		hr = o->Open(uid, own, channels, own == rate ? frames : RateChange::Most(frames, rate, own));
		if (SUCCEEDED(hr) && own != rate) std::fprintf(stderr, "LB_WASAPI the device has no %.0f Hz: converted to %.0f Hz\n", rate, own);
		stream = std::move(o); if (hr != AUDCLNT_E_UNSUPPORTED_FORMAT) break;
	}
	return hr;
}
LB_SYSV inline std::uint64_t StreamOpenDevice(std::uint32_t direction, const char* uid, double rate, std::uint32_t channels, std::uint32_t frames, std::int32_t* status)
{
	EnsureCom();
	HRESULT hr = E_NOTIMPL; std::unique_ptr<Stream> s;
	if (direction == 0 && rate > 0 && channels != 0 && frames != 0) {
		const std::string device = uid != nullptr ? uid : "WASAPI:"; const Backend kind = BackendOf(uid);
		if (!Tap::Allowed()) hr = E_ACCESSDENIED;
		else for (int again = 0; again < 8; ++again) {
		switch (kind) {
		case Backend::Shared: { auto o = std::make_unique<SharedOutput>(); hr = o->Open(uid, rate, channels, frames); s = std::move(o); break; }
		case Backend::Exclusive: hr = OpenBlocks<ExclusiveOutput>(s, uid, rate, channels, frames); break;
		case Backend::Asio: hr = OpenBlocks<AsioOutput>(s, uid, rate, channels, frames); break;
		}
		if (hr != AUDCLNT_E_DEVICE_IN_USE || kind == Backend::Asio || !(again > 0 || AsioDriver::GiveWay(device))) break;
		s.reset(); Sleep(30); // (the chip was with the driver of our own input: it is free in a moment)
		}
		if (s) s->device = device;
		if (SUCCEEDED(hr) && !s->tap.Open(rate, channels, (std::max)(s->buffer_frames, frames))) hr = E_ACCESSDENIED;
		if (s) { s->stats = std::getenv("LB_AUDIO_STATS") != nullptr; QueryPerformanceFrequency(&s->hz); }
	}
	if (status != nullptr) *status = static_cast<std::int32_t>(hr);
	std::fprintf(stderr, "LB_WASAPI open direction=%u rate=%.0f channels=%u io_frames=%u -> hr=%08lx mode=%s\n", direction, rate, channels, frames, static_cast<unsigned long>(hr), s ? s->mode : "none");
	if (FAILED(hr)) return 0;
	Playing::Begins(s->device);
	std::fprintf(stderr, "LB_WASAPI stream buffer=%u period=%u stream_latency=%u lead=%u frames\n", s->InClientFrames(s->buffer_frames), s->InClientFrames(s->period_frames), s->InClientFrames(s->latency_frames), s->Lead());
	return reinterpret_cast<std::uint64_t>(s.release());
}
LB_SYSV inline std::uint64_t StreamOpen(std::uint32_t direction, double rate, std::uint32_t channels, std::uint32_t frames, std::int32_t* status)
{
	return StreamOpenDevice(direction, nullptr, rate, channels, frames, status);
}

// Blocks until the next IO cycle of `frames` is due, then answers the buffer for it. 0: ok. 1: timed out. Otherwise an HRESULT (the device went away, ...).
LB_SYSV inline std::int32_t RenderBegin(std::uint64_t handle, std::uint32_t frames, std::uint32_t timeout_ms, float** buffer)
{
	Stream* s = reinterpret_cast<Stream*>(handle);
	if (s == nullptr || buffer == nullptr) return static_cast<std::int32_t>(E_POINTER);
	const HRESULT hr = s->Begin(frames, timeout_ms, &s->current);
	if (hr != S_OK) return hr == S_FALSE ? 1 : static_cast<std::int32_t>(FAILED(hr) ? hr : E_FAIL);
	*buffer = s->current; Stream::Current() = s;
	if (s->stats) QueryPerformanceCounter(&s->begin);
	return 0;
}
LB_SYSV inline std::int32_t RenderEnd(std::uint64_t handle, std::uint32_t frames, std::uint32_t silent)
{
	Stream* s = reinterpret_cast<Stream*>(handle);
	if (s == nullptr) return static_cast<std::int32_t>(E_POINTER);
	if (s->stats && s->current != nullptr) {
		// measurement only (LB_AUDIO_STATS): the level of what the client wrote and how long the cycle took
		LARGE_INTEGER end; QueryPerformanceCounter(&end);
		std::uint32_t us = static_cast<std::uint32_t>((end.QuadPart - s->begin.QuadPart) * 1000000 / s->hz.QuadPart);
		if (us > s->max_cycle_us) s->max_cycle_us = us;
		if (us > s->window_cycle_us) s->window_cycle_us = us;
		float peak = 0;
		if (!silent) for (std::uint32_t i = 0; i < frames * s->channels; ++i) { float v = s->current[i] < 0 ? -s->current[i] : s->current[i]; if (v > peak) peak = v; }
		if (peak > 0) ++s->signal_cycles;
		if (peak > s->peak) s->peak = peak;
		// the first cycle that carries signal, and a line every 500 cycles with signal since the last line: the proof
		// that the client's own audio reached the device buffer (measurement only)
		if (peak > s->window_peak) s->window_peak = peak;
		if (peak > 0) ++s->window_signal;
		if ((peak > 0 && s->signal_cycles == 1) || (s->cycles % 500 == 499 && s->window_signal > 0)) {
			std::fprintf(stderr, "LB_WASAPI signal cycle=%llu cycles_with_signal=%llu peak=%.6f (%.1f dBFS) qpc_ns=%llu empty_total=%llu window_max_us=%u\n", static_cast<unsigned long long>(s->cycles),
				static_cast<unsigned long long>(s->window_signal), s->window_peak, 20.0 * std::log10(s->window_peak > 0 ? s->window_peak : 1e-9),
				static_cast<unsigned long long>(end.QuadPart * (1e9 / s->hz.QuadPart)), static_cast<unsigned long long>(s->underruns.load()), s->window_cycle_us);
			s->window_cycle_us = 0;
			s->window_signal = 0; s->window_peak = 0;
		}
	}
	// here the client has finished writing the cycle
	s->tap.Record(s->current, frames, silent != 0);
	if (LoopInput::Current() != nullptr) LoopInput::Current()->Tap(s, s->current, frames, silent != 0);
	const HRESULT hr = s->End(frames, silent != 0);
	s->current = nullptr; Stream::Current() = nullptr;
	if (FAILED(hr)) return static_cast<std::int32_t>(hr);
	s->frames += frames; ++s->cycles;
	return 0;
}

// Where the stream is: *played = seconds of the stream the device has played (its position, in the stream's own
// rate) at the host time *host_ns (mach_absolute_time: QPC nanoseconds). 0: ok; otherwise an HRESULT, or 1 when the
// stream has no clock. A HAL derives the host time of each sample from this, as the macOS HAL does from the device's
// time stamps.
LB_SYSV inline std::int32_t StreamClock(std::uint64_t handle, double* played, std::uint64_t* host_ns)
{
	Stream* s = reinterpret_cast<Stream*>(handle);
	if (s == nullptr || played == nullptr || host_ns == nullptr) return static_cast<std::int32_t>(E_POINTER);
	HRESULT hr = S_OK;
	if (s->Clock(played, host_ns, &hr)) { *played -= s->shift / (s->rate * s->scale); return 0; }
	return FAILED(hr) ? static_cast<std::int32_t>(hr) : 1;
}

LB_SYSV inline void StreamInfoGet(std::uint64_t handle, StreamInfo* out)
{
	Stream* s = reinterpret_cast<Stream*>(handle);
	if (s == nullptr || out == nullptr) return;
	*out = StreamInfo{s->InClientFrames(s->buffer_frames), s->InClientFrames(s->period_frames), s->InClientFrames(s->latency_frames), s->low_latency, s->converted, s->Lead(),
	                  s->frames, s->cycles, s->waits, s->underruns.load(), s->signal_cycles, s->peak, s->max_cycle_us};
}

LB_SYSV inline void StreamClose(std::uint64_t handle)
{
	Stream* s = reinterpret_cast<Stream*>(handle);
	if (s == nullptr) return;
	std::fprintf(stderr, "LB_WASAPI close frames=%llu cycles=%llu waits=%llu underruns=%llu", static_cast<unsigned long long>(s->frames), static_cast<unsigned long long>(s->cycles), static_cast<unsigned long long>(s->waits), static_cast<unsigned long long>(s->underruns.load()));
	if (s->stats) std::fprintf(stderr, " signal_cycles=%llu peak=%.6f max_cycle_us=%u", static_cast<unsigned long long>(s->signal_cycles), s->peak, s->max_cycle_us);
	std::fprintf(stderr, " mode=%s\n", s->mode);
	if (Stream::Current() == s) Stream::Current() = nullptr;
	Playing::Ends(s->device); delete s;
}

inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strncmp(n, "lbau_", 5) != 0) return 0;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("lbau_default_endpoint", DefaultEndpoint), LB_E("lbau_stream_open", StreamOpen),
		LB_E("lbau_render_begin", RenderBegin), LB_E("lbau_render_end", RenderEnd),
		LB_E("lbau_stream_info", StreamInfoGet), LB_E("lbau_stream_clock", StreamClock), LB_E("lbau_stream_close", StreamClose),
		LB_E("lbau_thread_realtime", ThreadRealtime),
		LB_E("lbau_endpoint_at", EndpointAt), LB_E("lbau_stream_open_device", StreamOpenDevice), LB_E("lbau_wait_change", WaitForChange),
		LB_E("lbau_input_open", InputOpen), LB_E("lbau_input_read", InputRead), LB_E("lbau_input_info", InputInfoGet), LB_E("lbau_input_close", InputClose),
		LB_E("lbau_device_at", DeviceAt),
	};
#undef LB_E
	for (const auto& e : entries)
		if (std::strcmp(n, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_audio
