// LogicBridge: WASAPI in shared mode, output and input (included by lb_audio.hpp, within lb_audio).
//
// When the client's sample rate and channel count are the engine's mix format, the stream is opened with IAudioClient3 at the period closest to the
// requested IO size (low-latency shared mode). Otherwise the classic shared stream with Windows' own rate conversion is used
// (AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM); that path costs latency and says so. The client writes straight into the device buffer (no intermediate copy, no
// extra queue).
//
// When a cycle begins: the engine takes one period at a time, and says so with the event. The cycles do not follow it in bursts, they are spread evenly over the period
// (the client's notes are then heard as evenly as they were played): one begins as soon as what is queued falls below what the engine will have taken by now if it took it bit by bit,
// plus one cycle (the time the client has for it) and a margin for the wake-up. So a sound waits one engine period, one cycle and the margin, and the IO size may be smaller than
// the engine's period: it is the client's choice between less latency and more room, as with every other device. (From a period on, a cycle begins when one period is still queued.)
struct SharedOutput final : Stream {
	HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, 0x00000002 /* high resolution */, TIMER_ALL_ACCESS);
	double pull = 0, pull_seen = 0;           // when the engine took its last period (NowNs, filtered; as it was seen)
	UINT64 written = 0, taken = 0;            // frames
	bool Took(UINT32 padding) // notes a period the engine has taken since the last look
	{
		const UINT64 now_taken = written - (std::min)(static_cast<UINT64>(padding), written); if (now_taken == taken) return false;
		const double now = static_cast<double>(NowNs()), period = static_cast<double>(now_taken - taken) * 1e9 / rate, expected = pull + period, off = now - expected;
		// (a wake-up is late, never early: what comes earlier than thought moves the time at once, what comes later only slowly)
		pull = pull == 0 || std::fabs(off) > 20e6 ? now : off < 0 ? now : expected + off * 0.02; taken = now_taken; pull_seen = now; return true;
	}
	double Margin() const { return rate * (converted ? 0.0025 : 0.0015); }
	IAudioClient* client = nullptr;
	IAudioRenderClient* render = nullptr;
	IAudioClock* clock = nullptr;            // the stream's position at a QPC instant
	UINT64 clock_hz = 0;
	HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
	~SharedOutput() override
	{
		if (client != nullptr && started) client->Stop();
		if (render != nullptr) render->Release();
		if (clock != nullptr) clock->Release();
		if (client != nullptr) client->Release();
		CloseHandle(event); if (timer) CloseHandle(timer);
	}
	HRESULT Open(const char* uid, double r, std::uint32_t ch, std::uint32_t frames)
	{
		rate = r; channels = ch; io_frames = frames; mode = "shared";
		static const GUID ieeeFloat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
		IMMDevice* device = nullptr; WAVEFORMATEX* mix = nullptr; IAudioClient3* client3 = nullptr;
		HRESULT hr = DeviceById(0, uid, &device);
		if (FAILED(hr)) return hr;
		if (SUCCEEDED(device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client3))) && client3 != nullptr) {
			hr = client3->GetMixFormat(&mix);
			UINT32 def = 0, fund = 0, mn = 0, mx = 0;
			if (SUCCEEDED(hr) && mix->nSamplesPerSec == static_cast<DWORD>(rate) && mix->nChannels == channels &&
			    SUCCEEDED(client3->GetSharedModeEnginePeriod(mix, &def, &fund, &mn, &mx)) && fund > 0) {
				// the engine period closest to (and not above) the IO size; above the largest period the default is used
				const UINT32 period = frames > mx ? def : (frames < mn ? mn : frames - (frames - mn) % fund);
				if (SUCCEEDED(client3->InitializeSharedAudioStream(AUDCLNT_STREAMFLAGS_EVENTCALLBACK, period, mix, nullptr))) {
					UINT32 size = 0;
					if (SUCCEEDED(client3->GetBufferSize(&size)) && size >= frames) {
						client = client3; client3 = nullptr; low_latency = true; period_frames = period; buffer_frames = size; mode = "shared-low-latency";
					}
				}
			}
			if (client3 != nullptr) client3->Release();
		}
		if (client == nullptr) do {
			if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client)))) break;
			if (mix == nullptr && FAILED(hr = client->GetMixFormat(&mix))) break;
			WAVEFORMATEXTENSIBLE format{};
			format.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
			format.Format.nChannels = static_cast<WORD>(channels);
			format.Format.nSamplesPerSec = static_cast<DWORD>(rate);
			format.Format.wBitsPerSample = 32;
			format.Format.nBlockAlign = static_cast<WORD>(channels * 4);
			format.Format.nAvgBytesPerSec = format.Format.nSamplesPerSec * format.Format.nBlockAlign;
			format.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
			format.Samples.wValidBitsPerSample = 32;
			format.dwChannelMask = channels == 1 ? 0x4 : channels == 2 ? 0x3 : channels == 4 ? 0x33 : channels == 6 ? 0x3F : channels == 8 ? 0x63F : 0;
			format.SubFormat = ieeeFloat;
			converted = mix->nSamplesPerSec != static_cast<DWORD>(rate) || mix->nChannels != channels;
			if (converted) mode = "shared-converted";
			DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK;
			if (converted) flags |= AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
			REFERENCE_TIME defaultPeriod = 0, minimumPeriod = 0;
			client->GetDevicePeriod(&defaultPeriod, &minimumPeriod);
			period_frames = static_cast<UINT32>(defaultPeriod * rate / 10000000.0 + 0.5);
			// room for one device period plus one IO cycle (the engine may round this up)
			const REFERENCE_TIME duration = static_cast<REFERENCE_TIME>(10000000.0 * (2 * period_frames + 2 * frames) / rate + 0.5);
			if (FAILED(hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, duration, 0, &format.Format, nullptr))) break;
			if (FAILED(hr = client->GetBufferSize(&buffer_frames))) break;
			if (buffer_frames < frames) hr = AUDCLNT_E_BUFFER_SIZE_ERROR;
		} while (false);
		// The guest writes interleaved float32: with the engine's own format it has to be that.
		else if (!(mix && mix->wBitsPerSample == 32 && mix->nBlockAlign == channels * 4 && (mix->wFormatTag == WAVE_FORMAT_IEEE_FLOAT || (mix->wFormatTag == WAVE_FORMAT_EXTENSIBLE && mix->cbSize >= 22 &&
		           IsEqualGUID(reinterpret_cast<WAVEFORMATEXTENSIBLE*>(mix)->SubFormat, ieeeFloat))))) hr = AUDCLNT_E_UNSUPPORTED_FORMAT;
		else hr = S_OK;
		if (mix != nullptr) CoTaskMemFree(mix);
		device->Release();
		if (FAILED(hr) || FAILED(hr = client->SetEventHandle(event)) || FAILED(hr = client->GetService(__uuidof(IAudioRenderClient), reinterpret_cast<void**>(&render)))) return hr;
		if (SUCCEEDED(client->GetService(__uuidof(IAudioClock), reinterpret_cast<void**>(&clock))) && (FAILED(clock->GetFrequency(&clock_hz)) || clock_hz == 0)) { clock->Release(); clock = nullptr; }
		REFERENCE_TIME latency = 0;
		if (SUCCEEDED(client->GetStreamLatency(&latency))) latency_frames = static_cast<UINT32>(latency * rate / 10000000.0 + 0.5);
		return S_OK;
	}
	HRESULT Begin(std::uint32_t count, DWORD timeout, float** buffer) override
	{
		for (;;) {
			UINT32 padding = 0;
			const HRESULT hr = client->GetCurrentPadding(&padding);
			if (FAILED(hr)) return hr;
			if (!started) { if (buffer_frames - padding >= count) break; if (FAILED(client->Start())) return E_FAIL; started = true; continue; }
			const UINT64 before = taken; const bool took = Took(padding);
			// less than a period lay there when the engine took one: it ran dry (the first cycles after the start do not count)
			if (took && taken == written && before != 0 && padding == 0 && cycles > 2 && count < period_frames) ++underruns;
			const double gone = pull == 0 ? 0 : (static_cast<double>(NowNs()) - pull) * rate / 1e9, room = count >= period_frames ? static_cast<double>(period_frames) - padding : gone + count + Margin() - padding; // frames until the next cycle is due: -room
			const bool fits = buffer_frames - padding >= count;
			if (fits && room >= 0) { if (padding == 0 && count >= period_frames && cycles > 2) ++underruns; break; }
			++waits;
			DWORD woke;
			if (fits && timer && count < period_frames) {
				LARGE_INTEGER due; due.QuadPart = -static_cast<LONGLONG>((std::max)(1.0, -room * 1e7 / rate)); // (100 ns)
				SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE);
				HANDLE both[2] = {event, timer}; woke = WaitForMultipleObjects(2, both, FALSE, timeout);
			} else woke = WaitForSingleObject(event, timeout);
			if (woke == WAIT_TIMEOUT) return S_FALSE;
		}
		return render->GetBuffer(count, reinterpret_cast<BYTE**>(buffer));
	}
	HRESULT End(std::uint32_t count, bool silent) override
	{
		HRESULT hr = render->ReleaseBuffer(count, silent || kMute ? AUDCLNT_BUFFERFLAGS_SILENT : 0);
		if (SUCCEEDED(hr)) written += count;
		if (SUCCEEDED(hr) && !started && (count >= period_frames || buffer_frames - written < count || written > period_frames + count + Margin())) { hr = client->Start(); started = SUCCEEDED(hr); }
		return hr;
	}
	bool Clock(double* played, std::uint64_t* host, HRESULT* status) override
	{
		if (clock == nullptr) return false;
		UINT64 position = 0, qpc = 0;   // qpc: in 100 ns units
		if (FAILED(*status = clock->GetPosition(&position, &qpc))) return false;
		*played = static_cast<double>(position) / static_cast<double>(clock_hz); *host = qpc * 100;
		return true;
	}
};
struct SharedInput final : InputSource { // WASAPI, shared mode
	IAudioClient* client = nullptr; IAudioCaptureClient* capture = nullptr; HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
	~SharedInput() override { if (client) client->Stop(); if (capture) capture->Release(); if (client) client->Release(); CloseHandle(event); }
	HRESULT Open(const char* uid, double rate, std::uint32_t frames)
	{
		IMMDevice* device = nullptr; WAVEFORMATEX* mix = nullptr; IAudioClient3* client3 = nullptr;
		const bool loop = uid != nullptr && std::strcmp(uid, "wasapi-loop") == 0;
		HRESULT hr = loop ? DefaultDevice(0, &device) : DeviceById(1, uid, &device);
		if (FAILED(hr)) return hr;
		kind = "shared";
		if (!loop && SUCCEEDED(device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client3))) && client3 != nullptr) {
			UINT32 def = 0, fund = 0, mn = 0, mx = 0;
			if (SUCCEEDED(client3->GetMixFormat(&mix)) && mix->nSamplesPerSec == static_cast<DWORD>(rate) && SUCCEEDED(client3->GetSharedModeEnginePeriod(mix, &def, &fund, &mn, &mx)) && fund > 0) {
				const UINT32 period = frames > mx ? def : (frames < mn ? mn : frames - (frames - mn) % fund);
				if (SUCCEEDED(client3->InitializeSharedAudioStream(AUDCLNT_STREAMFLAGS_EVENTCALLBACK, period, mix, nullptr))) { client = client3; client3 = nullptr; low_latency = true; period_frames = period; channels = mix->nChannels; kind = "shared-low-latency"; }
			}
			if (client3 != nullptr) client3->Release();
		}
		if (client == nullptr) do {
			if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client)))) break;
			if (mix == nullptr && FAILED(hr = client->GetMixFormat(&mix))) break;
			channels = mix->nChannels; converted = mix->nSamplesPerSec != static_cast<DWORD>(rate);
			WAVEFORMATEXTENSIBLE format{};
			format.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE; format.Format.nChannels = static_cast<WORD>(channels); format.Format.nSamplesPerSec = static_cast<DWORD>(rate); format.Format.wBitsPerSample = 32;
			format.Format.nBlockAlign = static_cast<WORD>(channels * 4); format.Format.nAvgBytesPerSec = format.Format.nSamplesPerSec * format.Format.nBlockAlign; format.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
			format.Samples.wValidBitsPerSample = 32; format.dwChannelMask = mix->wFormatTag == WAVE_FORMAT_EXTENSIBLE ? reinterpret_cast<WAVEFORMATEXTENSIBLE*>(mix)->dwChannelMask : channels == 1 ? 0x4 : channels == 2 ? 0x3 : 0;
			static const GUID ieeeFloat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}}; format.SubFormat = ieeeFloat;
			REFERENCE_TIME defaultPeriod = 0, minimumPeriod = 0; client->GetDevicePeriod(&defaultPeriod, &minimumPeriod);
			period_frames = static_cast<UINT32>(defaultPeriod * rate / 1e7 + 0.5); if (converted) kind = "shared-converted";
			hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK | (loop ? AUDCLNT_STREAMFLAGS_LOOPBACK : 0) | (converted ? AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY : 0), 2000000, 0, &format.Format, nullptr);
		} while (false);
		if (mix != nullptr) CoTaskMemFree(mix);
		device->Release();
		if (FAILED(hr) || client == nullptr) return FAILED(hr) ? hr : E_FAIL;
		if (FAILED(hr = client->SetEventHandle(event))) return hr;
		REFERENCE_TIME latency = 0; if (SUCCEEDED(client->GetStreamLatency(&latency))) latency_frames = static_cast<UINT32>(latency * rate / 1e7 + 0.5);
		return client->GetService(__uuidof(IAudioCaptureClient), reinterpret_cast<void**>(&capture));
	}
	HRESULT Start() override { return client->Start(); }
	HRESULT Read(Follower& to) override
	{
		for (;;) {
			BYTE* data = nullptr; UINT32 frames = 0; DWORD flags = 0; UINT64 position = 0, qpc = 0;
			const HRESULT hr = capture->GetBuffer(&data, &frames, &flags, &position, &qpc);
			if (hr == AUDCLNT_S_BUFFER_EMPTY) return S_OK;
			if (FAILED(hr)) return hr;
			to.Push(flags & AUDCLNT_BUFFERFLAGS_SILENT ? nullptr : reinterpret_cast<const float*>(data), frames, flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR ? 0.0 : static_cast<double>(qpc) * 100.0);
			capture->ReleaseBuffer(frames);
		}
	}
};
