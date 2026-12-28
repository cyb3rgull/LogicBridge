// LogicBridge: WASAPI in exclusive mode, output and input (R558; included by lb_audio.hpp, within lb_audio).
//
// The stream goes past the Windows engine straight to the driver, in the device's own format and with no conversion of the rate: what is played and recorded is
// what the client wrote and the converter delivered, and the engine's own delay is gone. Meanwhile no other program can use the device.
struct ExclusiveFormat { WAVEFORMATEXTENSIBLE wave{}; Sample sample = Sample::None; };
// The first of the device's formats that it takes for this rate, most bits first.
inline bool FindExclusive(IAudioClient* client, double rate, std::uint32_t channels, DWORD mask, ExclusiveFormat& out, HRESULT* why = nullptr)
{
	struct Kind { Sample sample; WORD bits, valid; bool isFloat; };
	static const Kind kinds[] = {{Sample::Int32, 32, 32, false}, {Sample::Float32, 32, 32, true}, {Sample::Int32, 32, 24, false}, {Sample::Int24, 24, 24, false}, {Sample::Int16, 16, 16, false}};
	for (const Kind& k : kinds) for (int plain = 0; plain < 2; ++plain) { // (older drivers know some formats only by the old description)
		if (plain && (channels > 2 || k.valid != k.bits)) continue;
		WAVEFORMATEXTENSIBLE f{};
		f.Format.wFormatTag = plain ? static_cast<WORD>(k.isFloat ? WAVE_FORMAT_IEEE_FLOAT : WAVE_FORMAT_PCM) : static_cast<WORD>(WAVE_FORMAT_EXTENSIBLE);
		f.Format.nChannels = static_cast<WORD>(channels); f.Format.nSamplesPerSec = static_cast<DWORD>(rate); f.Format.wBitsPerSample = k.bits;
		f.Format.nBlockAlign = static_cast<WORD>(channels * k.bits / 8); f.Format.nAvgBytesPerSec = f.Format.nSamplesPerSec * f.Format.nBlockAlign;
		f.Format.cbSize = plain ? 0 : sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
		f.Samples.wValidBitsPerSample = k.valid; f.dwChannelMask = mask;
		f.SubFormat = {static_cast<unsigned long>(k.isFloat ? 3 : 1), 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
		const HRESULT hr = client->IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, &f.Format, nullptr); if (why != nullptr) *why = hr;
		if (hr == S_OK) { out.wave = f; out.sample = k.sample; return true; }
	}
	return false;
}
inline DWORD MaskOf(IAudioClient* client, std::uint32_t channels) // the speakers, as Windows has them for the device
{
	WAVEFORMATEX* mix = nullptr; DWORD mask = channels == 1 ? 0x4 : channels == 2 ? 0x3 : 0;
	if (SUCCEEDED(client->GetMixFormat(&mix)) && mix != nullptr) { if (mix->nChannels == channels && mix->wFormatTag == WAVE_FORMAT_EXTENSIBLE) mask = reinterpret_cast<WAVEFORMATEXTENSIBLE*>(mix)->dwChannelMask; CoTaskMemFree(mix); }
	return mask;
}
inline REFERENCE_TIME PeriodOf(double frames, double rate) { return static_cast<REFERENCE_TIME>(std::llround(1e7 * frames / rate)); }

struct ExclusiveOutput final : BlockOutput {
	IAudioClient* client = nullptr; IAudioRenderClient* render = nullptr; IAudioClock* clock = nullptr; UINT64 clock_hz = 0;
	HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr); ExclusiveFormat format; DWORD mask = 0;
	HANDLE pump = nullptr; std::atomic<bool> ending{false}; bool first = true; std::uint64_t put = 0; double nearest = 1e18; int over = 0, skipped = 0;
	~ExclusiveOutput() override
	{
		ending = true;
		if (pump != nullptr) { SetEvent(event); WaitForSingleObject(pump, INFINITE); CloseHandle(pump); }
		if (client != nullptr && started) client->Stop();
		if (render != nullptr) render->Release();
		if (clock != nullptr) clock->Release();
		if (client != nullptr) client->Release();
		CloseHandle(event);
	}
	HRESULT Open(const char* uid, double r, std::uint32_t ch, std::uint32_t frames)
	{
		rate = r; channels = ch; io_frames = frames; mode = "exclusive"; low_latency = true; spread = true;
		IMMDevice* device = nullptr; HRESULT hr = DeviceById(0, uid, &device, true);
		if (FAILED(hr)) return hr;
		hr = Initialize(device); device->Release();
		if (FAILED(hr) || FAILED(hr = client->SetEventHandle(event)) || FAILED(hr = client->GetService(__uuidof(IAudioRenderClient), reinterpret_cast<void**>(&render)))) return hr;
		if (SUCCEEDED(client->GetService(__uuidof(IAudioClock), reinterpret_cast<void**>(&clock))) && (FAILED(clock->GetFrequency(&clock_hz)) || clock_hz == 0)) { clock->Release(); clock = nullptr; }
		REFERENCE_TIME latency = 0; if (SUCCEEDED(client->GetStreamLatency(&latency))) latency_frames = static_cast<UINT32>(latency * rate / 1e7 + 0.5);
		Shape(); lead_frames = Lead(period_frames); // (the block it asks for is heard after the one that plays)
		std::fprintf(stderr, "LB_WASAPI exclusive output: %s, %u valid bits, block %u frames%s\n", SampleName(format.sample), format.wave.Samples.wValidBitsPerSample, period_frames, ahead ? ", computed ahead" : "");
		return S_OK;
	}
	HRESULT Initialize(IMMDevice* device)
	{
		REFERENCE_TIME usual = 0, least = 0; HRESULT hr = E_FAIL; double want = 0; bool plain = false;
		for (int attempt = 0; attempt < 5; ++attempt) {
			if (client != nullptr) { client->Release(); client = nullptr; }
			if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client)))) return hr;
			if (attempt == 0) {
				mask = MaskOf(client, channels);
				if (!FindExclusive(client, rate, channels, mask, format)) return AUDCLNT_E_UNSUPPORTED_FORMAT;
				if (FAILED(hr = client->GetDevicePeriod(&usual, &least))) return hr;
				const std::uint32_t atLeast = static_cast<std::uint32_t>(std::ceil(least * rate / 1e7 - 0.01));
				want = change ? atLeast : io_frames >= atLeast ? io_frames : (atLeast + io_frames - 1) / io_frames * io_frames; // whole IO cycles: every block takes the same time to compute
			}
			const REFERENCE_TIME period = (std::max)(PeriodOf(want, rate), least);
			hr = client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, period, period, &format.wave.Format, nullptr);
			if (hr == AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED) { UINT32 aligned = 0; if (FAILED(hr = client->GetBufferSize(&aligned))) return hr; want = aligned == static_cast<UINT32>(want) ? aligned + 1 : aligned; continue; }
			if (FAILED(hr) && hr != AUDCLNT_E_DEVICE_IN_USE && hr != AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED && hr != AUDCLNT_E_DEVICE_INVALIDATED && !plain) { plain = true; want = usual * rate / 1e7; continue; } // the period it likes best
			break;
		}
		if (FAILED(hr)) return hr;
		if (FAILED(hr = client->GetBufferSize(&buffer_frames))) return hr;
		period_frames = buffer_frames; return S_OK;
	}
	HRESULT Put(const float* block)
	{
		BYTE* data = nullptr; const HRESULT hr = render->GetBuffer(period_frames, &data);
		if (FAILED(hr)) return hr;
		if (block != nullptr && !kMute) PutSamples(format.sample, data, 1, block, 1, static_cast<std::size_t>(period_frames) * channels);
		++put; return render->ReleaseBuffer(period_frames, block == nullptr || kMute ? AUDCLNT_BUFFERFLAGS_SILENT : 0);
	}
	HRESULT StartDevice() override
	{
		const HRESULT hr = Put(nullptr); if (FAILED(hr)) return hr; // the device begins with a block of silence
		if (ahead && (pump = CreateThread(nullptr, 0, &Pump, this, 0, nullptr)) == nullptr) return E_FAIL;
		return client->Start();
	}
	HRESULT Wait(DWORD timeout) override
	{
		while (WaitForSingleObject(event, timeout) == WAIT_OBJECT_0) if (!TooFar()) return S_OK;
		UINT32 padding = 0; const HRESULT hr = client->GetCurrentPadding(&padding); // (a device that is gone asks for nothing any more)
		return FAILED(hr) ? hr : S_FALSE;
	}
	// A block that came too late can leave the stream one block further ahead of the sound than before. Then one request is left unanswered.
	bool TooFar()
	{
		UINT64 position = 0, qpc = 0; if (clock == nullptr || skipped > 8 || FAILED(clock->GetPosition(&position, &qpc))) return false;
		const double before = static_cast<double>(put * period_frames) - static_cast<double>(position) * rate / static_cast<double>(clock_hz) - (static_cast<double>(NowNs()) - qpc * 100.0) * rate / 1e9;
		nearest = (std::min)(nearest, before); over = before > nearest + period_frames * 0.6 ? over + 1 : 0;
		if (over < 3) return false;
		over = 0; ++skipped; return true;
	}
	HRESULT Give(const float* block) override
	{
		// The device has asked again already: this block comes too late and plays one block after its time. That second request is not answered at once, or
		// everything from here on would lie one block further ahead, and be heard that much later.
		if (WaitForSingleObject(event, 0) == WAIT_OBJECT_0 && !first) ++underruns;
		first = false; return Put(block);
	}
	static DWORD WINAPI Pump(void* context)
	{
		auto* s = static_cast<ExclusiveOutput*>(context); EnsureCom(); ThreadRealtime(1);
		std::vector<float> block(static_cast<std::size_t>(s->period_frames) * s->channels);
		while (!s->ending.load()) {
			HRESULT hr = s->Wait(500); if (s->ending.load()) break;
			if (hr == S_OK) hr = s->Put(s->Take(block.data()) ? block.data() : nullptr);
			if (FAILED(hr)) { s->broken = hr; SetEvent(s->room); break; }
			SetEvent(s->room);
		}
		ThreadRealtime(0); return 0;
	}
	bool Clock(double* played, std::uint64_t* host, HRESULT* status) override
	{
		if (clock == nullptr) return false;
		UINT64 position = 0, qpc = 0; if (FAILED(*status = clock->GetPosition(&position, &qpc))) return false;
		*played = static_cast<double>(position) / static_cast<double>(clock_hz) - period_frames / rate; // (the first block was not the client's; what the device repeats is not counted)
		*host = qpc * 100; return true;
	}
};

// The input is asked in every cycle of the output, whatever the device's own period is: what the device has recorded until then is read at once.
struct ExclusiveInput final : InputSource {
	IAudioClient* client = nullptr; IAudioCaptureClient* capture = nullptr; HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr); ExclusiveFormat format; std::vector<float> packet;
	ExclusiveInput() { slack = 0.003; margin = 0.0005; low_latency = true; kind = "exclusive"; }
	~ExclusiveInput() override { if (client) client->Stop(); if (capture) capture->Release(); if (client) client->Release(); CloseHandle(event); }
	HRESULT Open(const char* uid, double rate, std::uint32_t ch, std::uint32_t frames)
	{
		IMMDevice* device = nullptr; HRESULT hr = DeviceById(1, uid, &device, true);
		if (FAILED(hr)) return hr;
		hr = Initialize(device, rate, ch, frames); device->Release();
		if (FAILED(hr)) return hr;
		REFERENCE_TIME latency = 0; if (SUCCEEDED(client->GetStreamLatency(&latency))) latency_frames = static_cast<UINT32>(latency * rate / 1e7 + 0.5);
		return client->GetService(__uuidof(IAudioCaptureClient), reinterpret_cast<void**>(&capture));
	}
	HRESULT Initialize(IMMDevice* device, double rate, std::uint32_t ch, std::uint32_t frames)
	{
		// First without events: a buffer of several periods, so that nothing is lost where a cycle is longer than the device's period. Drivers that do not have
		// that get one block of at least a cycle, twice.
		REFERENCE_TIME usual = 0, least = 0; HRESULT hr = E_FAIL; double want = 0;
		for (int attempt = 0; attempt < 6; ++attempt) {
			if (client != nullptr) { client->Release(); client = nullptr; }
			if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client)))) return hr;
			if (attempt == 0) {
				// The channels the guest was told of (the catalog's); else the number of the Windows engine, which often is not one of the device's own: many microphones
				// record one channel, and Windows makes two of it.
				std::uint32_t usual_channels = 2; WAVEFORMATEX* mix = nullptr; if (SUCCEEDED(client->GetMixFormat(&mix)) && mix != nullptr) { usual_channels = mix->nChannels; CoTaskMemFree(mix); }
				bool found = false;
				for (const std::uint32_t n : {usual_channels, 2u, 1u, 4u, 6u, 8u}) { channels = ch != 0 ? ch : n; if ((found = FindExclusive(client, rate, channels, MaskOf(client, channels), format)) || ch != 0) break; }
				if (!found) return AUDCLNT_E_UNSUPPORTED_FORMAT;
				if (FAILED(hr = client->GetDevicePeriod(&usual, &least))) return hr;
			}
			if (attempt < 2) {
				const REFERENCE_TIME period = attempt == 0 ? least : usual, whole = (std::max)(period * 4, PeriodOf(frames * 4.0, rate));
				hr = client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, 0, whole, period, &format.wave.Format, nullptr);
				if (SUCCEEDED(hr)) { period_frames = static_cast<std::uint32_t>(period * rate / 1e7 + 0.5); break; }
				if (hr == AUDCLNT_E_DEVICE_IN_USE || hr == AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED || hr == AUDCLNT_E_DEVICE_INVALIDATED) return hr;
				want = (std::max)(static_cast<double>(frames), std::ceil(least * rate / 1e7 - 0.01)); continue;
			}
			const REFERENCE_TIME period = (std::max)(PeriodOf(want, rate), least);
			hr = client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, period, period, &format.wave.Format, nullptr);
			if (hr == AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED) { UINT32 aligned = 0; if (FAILED(hr = client->GetBufferSize(&aligned))) return hr; want = aligned == static_cast<UINT32>(want) ? aligned + 1 : aligned; continue; }
			if (FAILED(hr)) { want = (std::max)(static_cast<double>(frames), usual * rate / 1e7); continue; }
			UINT32 size = 0; if (FAILED(hr = client->GetBufferSize(&size)) || FAILED(hr = client->SetEventHandle(event))) return hr;
			period_frames = size; break;
		}
		if (SUCCEEDED(hr)) std::fprintf(stderr, "LB_WASAPI exclusive input: %s, %u valid bits\n", SampleName(format.sample), format.wave.Samples.wValidBitsPerSample);
		return hr;
	}
	HRESULT Start() override { return client->Start(); }
	// Everything that is there is read at once. Many drivers put the time of the reading on a packet instead of the time of its first frame. Then what was read ended
	// between now and one period ago, and the time is counted back from there: else a frame would seem younger the more packets had piled up.
	// `next`: the device's number of the next frame. Frames it had to drop (nobody read in time) stay as silence, so that what follows lies where it was recorded.
	std::uint64_t next = 0; bool begun = false;
	HRESULT Read(Follower& to) override
	{
		const double entered = static_cast<double>(NowNs()); std::size_t kept = 0; bool now = false;
		for (;;) {
			BYTE* data = nullptr; UINT32 frames = 0; DWORD flags = 0; UINT64 position = 0, qpc = 0;
			const HRESULT hr = capture->GetBuffer(&data, &frames, &flags, &position, &qpc);
			if (FAILED(hr)) return hr;
			if (hr == AUDCLNT_S_BUFFER_EMPTY || frames == 0) { if (hr != AUDCLNT_S_BUFFER_EMPTY) capture->ReleaseBuffer(0); break; }
			const std::uint64_t gap = begun && position > next && position - next < 48000 ? position - next : 0; begun = true; next = position + frames;
			const double at = flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR ? 0.0 : static_cast<double>(qpc) * 100.0;
			if (kept == 0) now = at > entered - 1e5;
			const std::size_t n = static_cast<std::size_t>(frames) * channels, before = kept + static_cast<std::size_t>(now ? gap * channels : 0); if (packet.size() < before + n) packet.resize(before + n);
			std::fill(packet.begin() + kept, packet.begin() + before, 0.0f);
			if (flags & AUDCLNT_BUFFERFLAGS_SILENT) std::fill(packet.begin() + before, packet.begin() + before + n, 0.0f); else GetSamples(format.sample, data, 1, packet.data() + before, 1, n);
			capture->ReleaseBuffer(frames);
			if (now) { kept = before + n; continue; }
			if (gap != 0) to.Push(nullptr, static_cast<std::uint32_t>(gap), 0.0);
			to.Push(packet.data(), frames, at);
		}
		if (kept != 0) { const std::uint32_t frames = static_cast<std::uint32_t>(kept / channels); to.Push(packet.data(), frames, entered - (frames + period_frames * 0.5) * 1e9 / format.wave.Format.nSamplesPerSec); }
		return S_OK;
	}
};
