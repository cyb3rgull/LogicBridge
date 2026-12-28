// LogicBridge: the audio devices of Windows and what tells of a change (R550; included by lb_audio.hpp, within lb_audio).
inline IMMDeviceEnumerator* Enumerator()
{
	EnsureCom();
	static IMMDeviceEnumerator* e = [] { IMMDeviceEnumerator* x = nullptr; CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&x)); return x; }();
	return e;
}
// A device by its id. None, or gone: the default one; with `exact` (a device that was chosen for a mode of its own) an error.
inline HRESULT DeviceById(std::uint32_t direction, const char* uid, IMMDevice** out, bool exact = false)
{
	*out = nullptr;
	if (uid != nullptr && *uid != 0 && Enumerator() != nullptr) {
		wchar_t id[256]; MultiByteToWideChar(CP_UTF8, 0, uid, -1, id, 256); id[255] = 0;
		DWORD state = 0;
		if (SUCCEEDED(Enumerator()->GetDevice(id, out)) && *out != nullptr) { if (SUCCEEDED((*out)->GetState(&state)) && state == DEVICE_STATE_ACTIVE) return S_OK; (*out)->Release(); *out = nullptr; }
	}
	return exact ? AUDCLNT_E_DEVICE_INVALIDATED : DefaultDevice(direction, out);
}
// The active devices of a direction, the default one first. 0: there is one with this index.
LB_SYSV inline int EndpointAt(std::uint32_t direction, std::uint32_t index, Endpoint* out)
{
	if (out == nullptr || Enumerator() == nullptr) return -1;
	std::memset(out, 0, sizeof *out);
	if (const char* test = std::getenv("LB_AUDIO_INPUT"); direction == 1 && test != nullptr && std::strcmp(test, "loop") == 0) { // (automated tests, see LoopInput: no real input is shown)
		if (index != 0) return 1;
		out->available = 1; out->channels = 2; out->rate = 48000; out->default_period = out->min_period = out->fundamental_period = out->max_period = 480;
		std::strcpy(out->name, "LogicBridge Test Loop"); std::strcpy(out->uid, "loop"); return 0;
	}
	if (const char* test = std::getenv("LB_AUDIO_INPUT"); direction == 1 && test != nullptr && std::strcmp(test, "wasapi-loop") == 0) { // (tests: what Windows itself plays on the default output, through the code that reads real inputs)
		if (index != 0) return 1;
		IMMDevice* d = nullptr; if (FAILED(DefaultDevice(0, &d)) || d == nullptr) return 1;
		const int r = Describe(d, out); d->Release(); std::strcpy(out->name, "LogicBridge Test Loop"); std::strcpy(out->uid, "wasapi-loop"); return r;
	}
	IMMDevice* first = nullptr; LPWSTR firstId = nullptr;
	if (SUCCEEDED(DefaultDevice(direction, &first)) && first != nullptr) first->GetId(&firstId);
	if (index == 0) { const int r = first != nullptr ? Describe(first, out) : 1; if (firstId) CoTaskMemFree(firstId); if (first) first->Release(); return r; }
	int answer = 1; UINT count = 0; std::uint32_t at = firstId != nullptr ? 1 : 0; IMMDeviceCollection* all = nullptr;
	if (SUCCEEDED(Enumerator()->EnumAudioEndpoints(direction == 0 ? eRender : eCapture, DEVICE_STATE_ACTIVE, &all)) && all != nullptr) {
		all->GetCount(&count);
		for (UINT i = 0; i < count; ++i) {
			IMMDevice* d = nullptr; LPWSTR id = nullptr;
			if (FAILED(all->Item(i, &d)) || d == nullptr) continue;
			d->GetId(&id);
			const bool isFirst = firstId != nullptr && id != nullptr && std::wcscmp(id, firstId) == 0;
			if (id) CoTaskMemFree(id);
			if (!isFirst && at++ == index) { answer = Describe(d, out); d->Release(); break; }
			d->Release();
		}
		all->Release();
	}
	if (firstId) CoTaskMemFree(firstId);
	if (first) first->Release();
	return answer;
}
// Waits until the devices or the default ones change (or `timeout_ms` has passed). Answers a number that is another one after each change.
struct Changes final : IMMNotificationClient {
	std::atomic<std::uint32_t> count{0}; HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override { if (id == __uuidof(IUnknown) || id == __uuidof(IMMNotificationClient)) { *out = this; return S_OK; } *out = nullptr; return E_NOINTERFACE; }
	ULONG STDMETHODCALLTYPE AddRef() override { return 2; } ULONG STDMETHODCALLTYPE Release() override { return 1; } // (it lives as long as the program)
	HRESULT Told() { ++count; SetEvent(event); return S_OK; }
	HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD) override { return Told(); }
	HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { return S_OK; }
	HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { return Told(); }
	HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow, ERole role, LPCWSTR) override { return role == eConsole ? Told() : S_OK; }
	HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR, const PROPERTYKEY key) override
	{
		static const PROPERTYKEY format = {{0xf19f064d, 0x082c, 0x4e27, {0xbc, 0x73, 0x68, 0x82, 0xa1, 0xbb, 0x8e, 0x4c}}, 0}; // PKEY_AudioEngine_DeviceFormat
		return key.pid == format.pid && IsEqualGUID(key.fmtid, format.fmtid) ? Told() : S_OK;
	}
};
inline Changes& Changed() { static Changes* changes = [] { auto* c = new Changes; if (Enumerator() != nullptr) Enumerator()->RegisterEndpointNotificationCallback(c); return c; }(); return *changes; }
LB_SYSV inline std::uint32_t WaitForChange(std::uint32_t timeout_ms)
{
	WaitForSingleObject(Changed().event, timeout_ms);
	return Changed().count.load();
}

// What brings the frames of an input. Read() hands every packet that has arrived to the follower, on the IO thread, and never waits.
struct InputSource {
	std::uint32_t channels = 0, period_frames = 0, latency_frames = 0; bool low_latency = false, converted = false; const char* kind = "";
	double slack = 0.0025, margin = 0.0015; // s: how late packets may be, beyond their period; room against that until it is known
	virtual ~InputSource() = default;
	virtual HRESULT Start() = 0;
	virtual HRESULT Read(Follower& to) = 0;
	// An input that runs in the cycle of `output` itself (one driver, one clock) hands its frames out without the follower. S_FALSE: it does not.
	// *delay: the frames from the recording of a frame to the start of its cycle; *there: these are recorded frames (else silence).
	virtual HRESULT Direct(Stream* output, float* out, std::uint32_t frames, double* delay, bool* there) { (void) output; (void) out; (void) frames; (void) delay; (void) there; return S_FALSE; }
	virtual double Expected() const { return -1; } // that delay, before the first cycle; < 0: the follower's
};
