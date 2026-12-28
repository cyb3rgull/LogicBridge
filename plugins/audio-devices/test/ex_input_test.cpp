// ex_input_test.exe: recording in exclusive mode (lb_audio_exclusive.inc) against a device that is made here, because no capture device is active on the PC this was built on.
// The device hands out numbered noise in blocks of its period, as the documentation of IAudioClient says: polled or with events, picky about formats and block sizes.
// Every frame that is read has to be the one that was recorded `delay` frames before the cycle's time.
#include "lb_audio.hpp"
using namespace lb_audio;
static std::int32_t Noise(std::uint64_t n, std::uint32_t c) { std::uint64_t x = (n + 1) * 0x9E3779B97F4A7C15ull ^ (c + 1) * 0xBF58476D1CE4E5B9ull; x ^= x >> 31; x *= 0x94D049BB133111EBull; x ^= x >> 29; return static_cast<std::int32_t>(x >> 41) - (1 << 22); } // (24 bits)
struct Plan { const char* name; double rate; WORD bits; std::uint32_t least; bool polled; std::uint32_t aligned; double latencyMs; } plan;
template <class T> struct Com : T { ULONG STDMETHODCALLTYPE AddRef() override { return 2; } ULONG STDMETHODCALLTYPE Release() override { return 1; } HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void** out) override { *out = nullptr; return E_NOINTERFACE; } };
struct Device final : Com<IMMDevice> {
	struct Capture final : Com<IAudioCaptureClient> {
		Device* d = nullptr; std::vector<BYTE> data;
		HRESULT STDMETHODCALLTYPE GetBuffer(BYTE** out, UINT32* frames, DWORD* flags, UINT64* position, UINT64* qpc) override
		{
			const std::uint64_t there = d->Recorded(); *frames = 0; if (d->read + d->block > there) return AUDCLNT_S_BUFFER_EMPTY;
			if (there - d->read > d->size) { ++d->lost; d->read = there - d->size; }
			data.resize(static_cast<std::size_t>(d->block) * 2 * plan.bits / 8);
			for (std::uint32_t i = 0; i < d->block * 2; ++i) { const std::int32_t v = Noise(d->read + i / 2, i & 1); if (plan.bits == 24) { data[i * 3] = static_cast<BYTE>(v); data[i * 3 + 1] = static_cast<BYTE>(v >> 8); data[i * 3 + 2] = static_cast<BYTE>(v >> 16); } else { const std::int32_t w = static_cast<std::int32_t>(static_cast<std::uint32_t>(v) << 8); std::memcpy(&data[i * 4], &w, 4); } }
			*out = data.data(); *frames = d->block; *flags = 0; *position = d->read; *qpc = static_cast<UINT64>((static_cast<double>(d->zero) + static_cast<double>(d->read) * 1e9 / plan.rate) / 100); return S_OK;
		}
		HRESULT STDMETHODCALLTYPE ReleaseBuffer(UINT32 frames) override { d->read += frames; return S_OK; }
		HRESULT STDMETHODCALLTYPE GetNextPacketSize(UINT32*) override { return E_NOTIMPL; }
	} capture;
	struct Client final : Com<IAudioClient> {
		Device* d = nullptr;
		HRESULT STDMETHODCALLTYPE Initialize(AUDCLNT_SHAREMODE, DWORD flags, REFERENCE_TIME whole, REFERENCE_TIME period, const WAVEFORMATEX* f, LPCGUID) override
		{
			const bool events = (flags & AUDCLNT_STREAMFLAGS_EVENTCALLBACK) != 0; const std::uint32_t p = static_cast<std::uint32_t>(std::llround(period * plan.rate / 1e7));
			if (!events && !plan.polled) return AUDCLNT_E_EVENTHANDLE_NOT_SET; if (events && whole != period) return AUDCLNT_E_BUFDURATION_PERIOD_NOT_EQUAL; if (p < plan.least) return AUDCLNT_E_INVALID_DEVICE_PERIOD;
			if (events && p % plan.aligned != 0) { d->size = (p / plan.aligned + 1) * plan.aligned; return AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED; }
			d->block = p; d->size = events ? p * 2 : static_cast<std::uint32_t>(std::llround(whole * plan.rate / 1e7)); d->events = events; (void) f; return S_OK;
		}
		HRESULT STDMETHODCALLTYPE GetBufferSize(UINT32* n) override { *n = d->events ? d->block : d->size; return S_OK; }
		HRESULT STDMETHODCALLTYPE GetStreamLatency(REFERENCE_TIME* t) override { *t = static_cast<REFERENCE_TIME>(plan.latencyMs * 1e4); return S_OK; }
		HRESULT STDMETHODCALLTYPE GetCurrentPadding(UINT32* n) override { *n = 0; return S_OK; }
		HRESULT STDMETHODCALLTYPE IsFormatSupported(AUDCLNT_SHAREMODE, const WAVEFORMATEX* f, WAVEFORMATEX**) override { return f->nSamplesPerSec == plan.rate && f->nChannels == 2 && f->wBitsPerSample == plan.bits && f->wFormatTag == WAVE_FORMAT_EXTENSIBLE && reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(f)->SubFormat.Data1 == 1 ? S_OK : AUDCLNT_E_UNSUPPORTED_FORMAT; }
		HRESULT STDMETHODCALLTYPE GetMixFormat(WAVEFORMATEX** out) override { auto* f = static_cast<WAVEFORMATEX*>(CoTaskMemAlloc(sizeof(WAVEFORMATEX))); *f = {WAVE_FORMAT_IEEE_FLOAT, 2, 48000, 384000, 8, 32, 0}; *out = f; return S_OK; }
		HRESULT STDMETHODCALLTYPE GetDevicePeriod(REFERENCE_TIME* usual, REFERENCE_TIME* least) override { *usual = 100000; *least = static_cast<REFERENCE_TIME>(std::ceil(plan.least * 1e7 / plan.rate)); return S_OK; }
		HRESULT STDMETHODCALLTYPE Start() override { d->zero = NowNs(); return S_OK; }
		HRESULT STDMETHODCALLTYPE Stop() override { return S_OK; } HRESULT STDMETHODCALLTYPE Reset() override { return S_OK; }
		HRESULT STDMETHODCALLTYPE SetEventHandle(HANDLE) override { return S_OK; }
		HRESULT STDMETHODCALLTYPE GetService(REFIID, void** out) override { *out = &d->capture; return S_OK; }
	} client;
	std::uint32_t block = 0, size = 0; std::uint64_t read = 0, zero = 0, lost = 0; bool events = false;
	Device() { capture.d = client.d = this; }
	std::uint64_t Recorded() const { return static_cast<std::uint64_t>(static_cast<double>(NowNs() - zero) * plan.rate / 1e9) / block * block; } // (whole blocks)
	HRESULT STDMETHODCALLTYPE Activate(REFIID, DWORD, PROPVARIANT*, void** out) override { *out = &client; return S_OK; }
	HRESULT STDMETHODCALLTYPE OpenPropertyStore(DWORD, IPropertyStore**) override { return E_NOTIMPL; } HRESULT STDMETHODCALLTYPE GetId(LPWSTR*) override { return E_NOTIMPL; } HRESULT STDMETHODCALLTYPE GetState(DWORD*) override { return E_NOTIMPL; }
};
static int Run(const Plan& p, std::uint32_t frames, double jitterMs)
{
	plan = p; Device d; ExclusiveInput in; HRESULT hr = in.Initialize(&d, p.rate, 0, frames); if (FAILED(hr)) { std::printf("%s IO %u: does not open %08lx\n", p.name, frames, static_cast<unsigned long>(hr)); return 1; }
	REFERENCE_TIME latency = 0; in.client->GetStreamLatency(&latency); in.latency_frames = static_cast<UINT32>(latency * p.rate / 1e7 + 0.5); in.client->GetService(__uuidof(IAudioCaptureClient), reinterpret_cast<void**>(&in.capture));
	Follower to(p.rate, in.channels, frames, in.margin); to.Least(frames + to.Taps() / 2 + in.period_frames + in.latency_frames + p.rate * in.slack); in.Start();
	std::vector<float> out(static_cast<std::size_t>(frames) * 2); std::uint64_t same = 0, wrong = 0, silent = 0; const std::uint64_t begin = NowNs(), cycles = static_cast<std::uint64_t>(3 * p.rate / frames); const double least = to.Delay();
	for (std::uint64_t k = 0; k < cycles; ++k) {
		const double due = static_cast<double>(begin) + static_cast<double>(k * frames) * 1e9 / p.rate, wake = due + (k * 7919 % 100) * 1e4 * jitterMs;
		while (static_cast<double>(NowNs()) < wake) YieldProcessor();
		if (FAILED(in.Read(to))) return 1;
		if (!to.Pull(due, out.data())) { ++silent; continue; }
		const std::int64_t n = std::llround((due - static_cast<double>(d.zero)) * p.rate / 1e9 - to.Delay()); // the frame that was recorded that long before
		int off = 99; for (int o = 0; o < 9 && off == 99; ++o) { const int s = o & 1 ? -(o + 1) / 2 : o / 2; if (n + s >= 0 && out[0] == static_cast<float>(Noise(static_cast<std::uint64_t>(n + s), 0) / 8388608.0)) off = s; }
		if (off == 99) { wrong += frames; continue; }
		for (std::uint32_t i = 0; i < frames * 2; ++i) if (out[i] == static_cast<float>(Noise(static_cast<std::uint64_t>(n + off) + i / 2, i & 1) / 8388608.0)) ++same; else ++wrong;
		if (off < -1 || off > 1) ++wrong;
	}
	const bool good = wrong == 0 && same > 0 && d.lost == 0 && to.Underruns() == 0 && to.Resets() == 0;
	std::printf("%s: %s IO %u period %u %s | delay %.1f frames = %.2f ms (promised %.0f) | exact %llu wrong %llu silent cycles %llu lost %llu underruns %llu resets %llu\n", good ? "ok" : "WRONG", p.name, frames, in.period_frames, d.events ? "events" : "polled", to.Delay(), to.Delay() * 1e3 / p.rate, least,
		static_cast<unsigned long long>(same), static_cast<unsigned long long>(wrong), static_cast<unsigned long long>(silent), static_cast<unsigned long long>(d.lost), static_cast<unsigned long long>(to.Underruns()), static_cast<unsigned long long>(to.Resets()));
	in.client = nullptr; in.capture = nullptr; return good ? 0 : 1;
}
int main()
{
	EnsureCom(); ThreadRealtime(1); int bad = 0;
	const Plan plans[] = {{"24 bit polled 3 ms", 48000, 24, 144, true, 1, 0}, {"32 bit polled 3 ms", 44100, 32, 133, true, 1, 1}, {"24 bit events in steps of 64", 44100, 24, 128, false, 64, 0}, {"32 bit events in steps of 48", 48000, 32, 144, false, 48, 2}, {"24 bit polled 10 ms", 44100, 24, 441, true, 1, 0}};
	for (const auto& p : plans) for (std::uint32_t frames : {64u, 128u, 256u, 1024u}) bad += Run(p, frames, frames <= 128 ? 0.3 : 0.5);
	std::printf("%d wrong\n", bad); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), static_cast<UINT>(bad));
}
