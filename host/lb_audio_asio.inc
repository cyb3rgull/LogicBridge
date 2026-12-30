// LogicBridge: ASIO, the drivers of the makers of audio interfaces, output and input (R558; included by lb_audio.hpp, within lb_audio).
//
// A driver has two halves of a buffer and calls bufferSwitch() on a thread of its own when one half is to be filled and the input of the other cycle is there.
// The guest's IOProc has to run on the guest's own thread: the callback wakes it and waits until the block is written, so that for the driver everything has
// happened within its call. Input and output of one driver belong to one cycle; the input is handed over in the cycle in which it arrives.
//
// ASIO wants everything but the callbacks on one thread with a message loop (AsioDriver::Run). A driver may ask for a restart (another buffer size was chosen in
// its control panel): the streams then answer with an error, the guest closes and opens them, and the driver is loaded again.
//
// The driver of a sound chip and Windows may want the same chip (its driver can be the only input of a PC without a microphone). Beside an output that runs through Windows such a
// driver refuses (it says that it runs at 0 Hz), or it takes the chip and the output falls silent. What plays has precedence: the input is left out then, records silence, and is
// asked for again only now and then (AsioInput::Open, GiveWay). With the driver chosen for the output as well both run.
struct AsioOutput;
struct AsioDriver {
	static constexpr int kSlots = 8;
	std::string id; int slot = 0;                       // the callbacks carry no context: each driver has functions of its own
	lb_asio::Driver* asio = nullptr; HMODULE library = nullptr; HANDLE mark = nullptr; bool noSpeaker = false;
	lb_asio::Long inputs = 0, outputs = 0, block = 0, inLatency = 0, outLatency = 0;
	std::vector<lb_asio::Buffer> buffers; std::vector<Sample> formats; lb_asio::Callbacks calls{};
	double rate = 0; std::uint32_t io = 0; bool tellReady = false, created = false, running = false; int users = 0;
	std::vector<DWORD> before; DWORD stopWait = 1000, closeWait = 2000; // the driver's threads before start(); how long its other threads are waited for (Ended)
	std::atomic<std::uint32_t> generation{0}; std::atomic<double> expected{-1}; // expected: what the delay of an input in the cycles of the open output is
	std::atomic<bool> reset{false}; std::atomic<std::uint32_t> resyncs{0};
	std::mutex config;                                  // opening and closing
	std::string foe, refused; ULONGLONG again = 0, pause = 0; // the output that cannot run beside this driver; the one beside which it did not start, and when it is asked again
	// the cycle
	std::atomic<AsioOutput*> output{nullptr}; std::atomic<int> inside{0};
	HANDLE ask = CreateEventW(nullptr, FALSE, FALSE, nullptr), done = CreateEventW(nullptr, FALSE, FALSE, nullptr);
	std::atomic<bool> waiting{false}; lb_asio::Long half = 0; std::uint64_t askedAt = 0, askedInput = 0; // (written before `ask` is set)
	std::vector<float> scratch;
	// the input: every block, by its number in frames, and when it came
	FrameRing recorded; std::atomic<std::uint64_t> arrived{0}; static constexpr std::size_t kTimes = 1024; std::unique_ptr<std::atomic<std::uint64_t>[]> times{new std::atomic<std::uint64_t>[kTimes]{}}; std::atomic<int> listeners{0};
	// the control thread
	HANDLE thread = nullptr, work = CreateEventW(nullptr, FALSE, FALSE, nullptr); std::mutex queue; std::vector<std::function<void()>> jobs; HWND window = nullptr;

	static std::vector<AsioDriver*>& All() { static std::vector<AsioDriver*> all; return all; } // (a driver's object stays; its driver is released when nobody uses it)
	static std::mutex& Lock() { static std::mutex lock; return lock; }
	static std::wstring Mark(const std::string& id) { return L"LogicBridge.Asio." + std::wstring(id.begin(), id.end()); } // (there while a program has the driver open)
	static AsioDriver* Of(const char* id)
	{
		auto& all = All(); std::lock_guard<std::mutex> g(Lock());
		for (auto* d : all) if (d->id == id) return d;
		if (all.size() >= kSlots) return nullptr;
		auto* d = new AsioDriver; d->id = id; d->slot = static_cast<int>(all.size()); Slot(d->slot) = d; all.push_back(d);
		return d;
	}
	static AsioDriver*& Slot(int i) { static AsioDriver* slots[kSlots]{}; return slots[i]; }

	// ---- the control thread
	static DWORD WINAPI Control(void* context)
	{
		auto* d = static_cast<AsioDriver*>(context); CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
		d->window = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"LogicBridge ASIO", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr); // (never shown; drivers want one)
		for (;;) {
			const DWORD r = MsgWaitForMultipleObjects(1, &d->work, FALSE, 3000, QS_ALLINPUT);
			for (MSG m; PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE);) { TranslateMessage(&m); DispatchMessageW(&m); }
			std::vector<std::function<void()>> now; { std::lock_guard<std::mutex> g(d->queue); now.swap(d->jobs); }
			for (auto& j : now) j();
			if (r == WAIT_TIMEOUT && d->asio != nullptr && d->config.try_lock()) { if (d->users == 0) d->Unload(); d->config.unlock(); } // (others may want it)
		}
	}
	template <class F> HRESULT Run(F f, DWORD limit = 20000)
	{
		struct Job { F f; HRESULT hr = E_FAIL; HANDLE end = CreateEventW(nullptr, TRUE, FALSE, nullptr); Job(F g) : f(std::move(g)) {} ~Job() { CloseHandle(end); } };
		auto job = std::make_shared<Job>(std::move(f));
		{ std::lock_guard<std::mutex> g(queue); if (thread == nullptr) thread = CreateThread(nullptr, 0, &Control, this, 0, nullptr); jobs.push_back([job] { job->hr = job->f(); SetEvent(job->end); }); }
		SetEvent(work);
		return WaitForSingleObject(job->end, limit) == WAIT_OBJECT_0 ? job->hr : HRESULT_FROM_WIN32(ERROR_TIMEOUT);
	}
	HRESULT Say(const char* what, lb_asio::Long code)
	{
		char text[256]{}; if (asio != nullptr) asio->getErrorMessage(text); text[255] = 0;
		std::fprintf(stderr, "LB_ASIO %s: %s answered %ld \"%s\"\n", id.c_str(), what, code, text);
		return code == lb_asio::kNotPresent ? AUDCLNT_E_DEVICE_INVALIDATED : code == lb_asio::kNoClock || code == lb_asio::kInvalidMode ? AUDCLNT_E_UNSUPPORTED_FORMAT : E_FAIL;
	}
	HRESULT Load() // (control thread)
	{
		CLSID clsid{}; wchar_t text[64]{}; MultiByteToWideChar(CP_UTF8, 0, id.c_str(), -1, text, 63);
		HRESULT hr = CLSIDFromString(text, &clsid); if (FAILED(hr)) return hr;
		const wchar_t* test = _wgetenv(L"LB_ASIO_TEST"); // (automated tests: a driver that is not installed; its file stands for this class id)
		if (test != nullptr && id == "{4C420000-5445-5354-4153-494F44524956}") {
			noSpeaker = true; using Get = HRESULT(STDAPICALLTYPE*)(REFCLSID, REFIID, void**); IClassFactory* factory = nullptr;
			std::wstring file(test); std::replace(file.begin(), file.end(), L'/', L'\\'); library = LoadLibraryW(file.c_str()); auto get = library ? reinterpret_cast<Get>(GetProcAddress(library, "DllGetClassObject")) : nullptr;
			if (get == nullptr || FAILED(hr = get(clsid, IID_IClassFactory, reinterpret_cast<void**>(&factory)))) return get == nullptr ? REGDB_E_CLASSNOTREG : hr;
			hr = factory->CreateInstance(nullptr, clsid, reinterpret_cast<void**>(&asio)); factory->Release();
		} else hr = CoCreateInstance(clsid, nullptr, CLSCTX_INPROC_SERVER, clsid, reinterpret_cast<void**>(&asio)); // (an ASIO driver's interface has the id of its class)
		if (FAILED(hr) || asio == nullptr) { std::fprintf(stderr, "LB_ASIO %s cannot be loaded: %08lx\n", id.c_str(), static_cast<unsigned long>(hr)); asio = nullptr; return FAILED(hr) ? hr : E_FAIL; }
		if (asio->init(window) != 1) { Say("init", lb_asio::kNotPresent); asio->Release(); asio = nullptr; return AUDCLNT_E_DEVICE_INVALIDATED; }
		mark = CreateMutexW(nullptr, FALSE, Mark(id).c_str()); return S_OK;
	}
	// The threads that run in the driver's file (or were made by the C runtime, which it may use for that).
	std::vector<DWORD> Threads() const
	{
		using Next = LONG(NTAPI*)(HANDLE, HANDLE, ACCESS_MASK, ULONG, ULONG, HANDLE*); using Query = LONG(NTAPI*)(HANDLE, int, void*, ULONG, ULONG*); const HMODULE nt = GetModuleHandleW(L"ntdll.dll");
		static const auto next = reinterpret_cast<Next>(GetProcAddress(nt, "NtGetNextThread")); static const auto query = reinterpret_cast<Query>(GetProcAddress(nt, "NtQueryInformationThread")); // (a snapshot of all processes takes 25 ms)
		const auto file = [](const void* at) { HMODULE m = nullptr; GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, static_cast<const wchar_t*>(at), &m); return m; };
		const HMODULE own = file(*reinterpret_cast<void* const*>(asio)), ucrt = GetModuleHandleW(L"ucrtbase.dll"), msvcrt = GetModuleHandleW(L"msvcrt.dll"); std::vector<DWORD> found;
		if (next == nullptr || query == nullptr || own == nullptr) return found;
		HANDLE h = nullptr;
		for (HANDLE after = nullptr; next(GetCurrentProcess(), h, THREAD_QUERY_INFORMATION, 0, 0, &after) >= 0; after = nullptr) {
			if (h != nullptr) CloseHandle(h);
			h = after; void* start = nullptr; const bool told = query(h, 9 /* its start address */, &start, sizeof start, nullptr) >= 0;
			if (const HMODULE m = told && start != nullptr ? file(start) : nullptr; m != nullptr && (m == own || m == ucrt || m == msvcrt)) found.push_back(GetThreadId(h));
		}
		if (h != nullptr) CloseHandle(h);
		return found;
	}
	// Waits until the threads that came with start() have ended. A driver's stop() may only tell its thread to end, and neither disposeBuffers() nor Release() has to wait for it either: a thread
	// that had not even begun went on with the freed driver. Some drivers keep their thread until disposeBuffers() or Release(), which end it themselves: that is waited for once and then known.
	bool Ended(DWORD limit)
	{
		const ULONGLONG until = GetTickCount64() + limit;
		for (const DWORD id : Threads()) {
			if (std::find(before.begin(), before.end(), id) != before.end()) continue;
			const HANDLE h = OpenThread(SYNCHRONIZE, FALSE, id); if (h == nullptr) continue;
			DWORD r; do { const ULONGLONG now = GetTickCount64(); r = MsgWaitForMultipleObjects(1, &h, FALSE, now < until ? static_cast<DWORD>(until - now) : 0, QS_SENDMESSAGE); if (r == WAIT_OBJECT_0 + 1) { MSG m; PeekMessageW(&m, nullptr, 0, 0, PM_NOREMOVE | PM_QS_SENDMESSAGE); } } while (r == WAIT_OBJECT_0 + 1);
			CloseHandle(h); if (r != WAIT_OBJECT_0) return false;
		}
		return true;
	}
	void Halt() // (control thread)
	{
		bool ended = true;
		if (running) { asio->stop(); running = false; ended = Ended(stopWait); if (!ended) stopWait = 20; }
		if (created) { asio->disposeBuffers(); created = false; if (!ended && !Ended(closeWait)) closeWait = 0; }
	}
	void Unload() { if (asio == nullptr) return; Halt(); asio->Release(); asio = nullptr; if (mark != nullptr) CloseHandle(mark); mark = nullptr; std::fprintf(stderr, "LB_ASIO %s released\n", id.c_str()); } // (control thread)

	// ---- what the driver offers
	struct Sizes { lb_asio::Long least = 0, most = 0, preferred = 0, step = 0; };
	static bool Allowed(const Sizes& s, lb_asio::Long n)
	{
		if (n < s.least || n > s.most || n <= 0) return false;
		if (n == s.preferred || n == s.least) return true;
		if (s.step == -1) { for (lb_asio::Long k = s.least > 0 ? s.least : 1; k <= s.most; k *= 2) if (k == n) return true; return false; }
		return s.step > 0 && (n - s.least) % s.step == 0;
	}
	// The block for an IO size: the same size; else the smallest one of whole IO cycles; else a longer one; else (computed ahead) the longest there is.
	static lb_asio::Long Choose(const Sizes& s, lb_asio::Long frames)
	{
		if (Allowed(s, frames)) return frames;
		for (lb_asio::Long n = frames * 2; n <= s.most; n += frames) if (Allowed(s, n)) return n;
		for (lb_asio::Long n = frames + 1; n <= s.most; ++n) if (Allowed(s, n)) return n;
		for (lb_asio::Long n = frames; n >= s.least && n > 0; --n) if (frames % n == 0 && Allowed(s, n)) return n;
		return s.preferred;
	}
	static Sample FormatOf(lb_asio::Long type)
	{
		switch (type) {
		case lb_asio::kInt16: return Sample::Int16; case lb_asio::kInt24: return Sample::Int24; case lb_asio::kInt32: return Sample::Int32;
		case lb_asio::kFloat32: return Sample::Float32; case lb_asio::kFloat64: return Sample::Float64;
		case lb_asio::kInt32Low16: return Sample::Int32Low16; case lb_asio::kInt32Low18: return Sample::Int32Low18; case lb_asio::kInt32Low20: return Sample::Int32Low20; case lb_asio::kInt32Low24: return Sample::Int32Low24;
		default: return Sample::None;
		}
	}
	static constexpr lb_asio::Long kMostChannels = 64;

	// Ready to run with this rate and IO size; nothing happens where it is already.
	HRESULT Configure(double r, std::uint32_t frames)
	{
		if (created && !reset.load() && r == rate && frames == io) return S_OK;
		return Run([this, r, frames]() -> HRESULT {
			if (reset.exchange(false)) Unload();
			if (asio == nullptr) { const HRESULT hr = Load(); if (FAILED(hr)) return hr; }
			Halt(); ++generation;
			lb_asio::Long e; Sizes sizes; double now = 0;
			if ((e = asio->getChannels(&inputs, &outputs)) != 0) return Say("getChannels", e);
			inputs = (std::min)(inputs, kMostChannels); outputs = (std::min)(outputs, kMostChannels);
			// (one maker's driver says no to every rate, also to the one it runs at)
			lb_asio::Long told = asio->getSampleRate(&now); bool there = told == 0 && now == r;
			if ((e = asio->canSampleRate(r)) != 0 && e != lb_asio::kSuccess && !there) {
				for (const double other : {r, 48000.0, 44100.0}) if (told != 0 || now <= 0) { asio->setSampleRate(other); told = asio->getSampleRate(&now); there = told == 0 && now == r; } // (it does not know its rate yet)
				if (told != 0 || now <= 0) { std::fprintf(stderr, "LB_ASIO %s has no sample rate: its device is in use\n", id.c_str()); return AUDCLNT_E_DEVICE_IN_USE; }
				if (!there) { std::fprintf(stderr, "LB_ASIO %s runs at %.0f Hz (%ld)\n", id.c_str(), now, told); return Say("canSampleRate", e), AUDCLNT_E_UNSUPPORTED_FORMAT; }
			}
			if (!there) if ((e = asio->setSampleRate(r)) != 0 && e != lb_asio::kSuccess) return Say("setSampleRate", e), AUDCLNT_E_UNSUPPORTED_FORMAT;
			if ((e = asio->getBufferSize(&sizes.least, &sizes.most, &sizes.preferred, &sizes.step)) != 0) return Say("getBufferSize", e);
			calls = CallsOf(slot); lb_asio::Long want = Choose(sizes, static_cast<lb_asio::Long>(frames));
			for (;;) {
				buffers.assign(static_cast<std::size_t>(inputs + outputs), {});
				for (lb_asio::Long i = 0; i < inputs + outputs; ++i) buffers[i] = {i < inputs ? 1 : 0, i < inputs ? i : i - inputs, {nullptr, nullptr}};
				e = asio->createBuffers(buffers.data(), inputs + outputs, want, &calls);
				if (e == 0) break;
				Say("createBuffers", e); if (want == sizes.preferred) return E_FAIL;
				want = sizes.preferred; // (some drivers name a range and take only what their control panel says)
			}
			created = true; block = want; rate = r; io = frames; formats.clear();
			for (const auto& b : buffers) { lb_asio::Channel c{}; c.channel = b.channel; c.isInput = b.isInput; const Sample f = asio->getChannelInfo(&c) == 0 ? FormatOf(c.type) : Sample::None; formats.push_back(f); if (f == Sample::None) std::fprintf(stderr, "LB_ASIO channel %ld has an unknown format %ld\n", b.channel, c.type); }
			if (asio->getLatencies(&inLatency, &outLatency) != 0) inLatency = outLatency = block;
			tellReady = asio->outputReady() == 0;
			recorded.Shape(static_cast<std::size_t>((std::max)(r, 8.0 * frames)), static_cast<std::uint32_t>((std::max)(inputs, 1L))); arrived = 0; scratch.assign(static_cast<std::size_t>(block) * (outputs + 1), 0.0f);
			char name[128]{}; asio->getDriverName(name); name[127] = 0;
			std::fprintf(stderr, "LB_ASIO \"%s\" version %ld: %ld in, %ld out, %s, sizes %ld..%ld step %ld preferred %ld -> block %ld for an IO size of %u, latency in %ld out %ld, %.0f Hz%s\n", name, asio->getDriverVersion(), inputs, outputs, SampleName(formats.empty() ? Sample::None : formats.back()),
				sizes.least, sizes.most, sizes.step, sizes.preferred, block, frames, inLatency, outLatency, r, tellReady ? ", outputReady" : "");
			reset = false; // (some ask for a restart because the rate was set just now)
			return S_OK;
		});
	}
	HRESULT Begin() { return running ? S_OK : Run([this]() -> HRESULT { if (!created) return E_FAIL; if (running) return S_OK; for (std::size_t i = inputs; i < buffers.size(); ++i) for (void* h : buffers[i].halves) if (h) std::memset(h, 0, static_cast<std::size_t>(block) * SampleBytes(formats[i])); before = Threads(); const lb_asio::Long e = asio->start(); if (e != 0) return Say("start", e); running = true; return S_OK; }); }
	// The output `device` cannot be opened because its device is in use: a driver that runs for an input alone is released. True: there was one.
	static bool GiveWay(const std::string& device)
	{
		std::vector<AsioDriver*> all; { auto& drivers = All(); std::lock_guard<std::mutex> g(Lock()); all = drivers; }
		bool gave = false;
		for (auto* d : all) {
			std::lock_guard<std::mutex> g(d->config); if (d->asio == nullptr || d->output.load() != nullptr) continue;
			std::fprintf(stderr, "LB_ASIO %s has the device that the output needs: the input gives way\n", d->id.c_str());
			d->foe = device; d->Run([d]() -> HRESULT { d->Unload(); ++d->generation; return S_OK; }); gave = true;
		}
		return gave;
	}
	void Leave() { std::lock_guard<std::mutex> g(config); if (--users == 0) Run([this]() -> HRESULT { if (asio != nullptr) Halt(); return S_OK; }); }

	// ---- the driver's thread
	void Silence(lb_asio::Long h) { for (std::size_t i = inputs; i < buffers.size(); ++i) if (buffers[i].halves[h]) std::memset(buffers[i].halves[h], 0, static_cast<std::size_t>(block) * SampleBytes(formats[i])); }
	void Write(lb_asio::Long h, const float* data, std::uint32_t channels)
	{
		if (kMute && !noSpeaker) { Silence(h); return; } // (the test driver has no speaker)
		for (lb_asio::Long c = 0; c < outputs; ++c) if (void* to = buffers[inputs + c].halves[h]) PutSamples(formats[inputs + c], to, 1, data + c, channels, static_cast<std::size_t>(block));
	}
	void Switch(lb_asio::Long h);
	template <int N> struct Static {
		static void Switch(lb_asio::Long h, lb_asio::Long) { if (Slot(N)) Slot(N)->Switch(h); }
		static lb_asio::Time* SwitchInfo(lb_asio::Time*, lb_asio::Long h, lb_asio::Long) { if (Slot(N)) Slot(N)->Switch(h); return nullptr; }
		static void Rate(lb_asio::Rate r) { if (Slot(N)) Slot(N)->RateChanged(r); }
		static lb_asio::Long Message(lb_asio::Long selector, lb_asio::Long value, void*, double*) { return Slot(N) ? Slot(N)->Message(selector, value) : 0; }
	};
	template <int N> static lb_asio::Callbacks Calls() { return {&Static<N>::Switch, &Static<N>::Rate, &Static<N>::Message, &Static<N>::SwitchInfo}; }
	static lb_asio::Callbacks CallsOf(int i) { static const lb_asio::Callbacks all[kSlots] = {Calls<0>(), Calls<1>(), Calls<2>(), Calls<3>(), Calls<4>(), Calls<5>(), Calls<6>(), Calls<7>()}; return all[i]; }
	void Restart(const char* why) { std::fprintf(stderr, "LB_ASIO %s: the driver asks for a restart (%s)\n", id.c_str(), why); reset = true; SetEvent(ask); Wake(); }
	void Wake();
	void RateChanged(double r) { if (created && r > 0 && std::fabs(r - rate) > 1) Restart("its sample rate was changed"); }
	lb_asio::Long Message(lb_asio::Long selector, lb_asio::Long value)
	{
		switch (selector) {
		case lb_asio::kSelectorSupported: return value == lb_asio::kEngineVersion || value == lb_asio::kResetRequest || value == lb_asio::kResyncRequest || value == lb_asio::kLatenciesChanged || value == lb_asio::kOverload;
		case lb_asio::kEngineVersion: return 2;
		case lb_asio::kResetRequest: Restart("reset request"); return 1;
		case lb_asio::kResyncRequest: ++resyncs; return 1;
		case lb_asio::kLatenciesChanged: return 1; // (read again with the next start)
		case lb_asio::kOverload: return 1;
		default: return 0;
		}
	}
};

struct AsioOutput final : BlockOutput {
	AsioDriver* driver = nullptr; bool heard = false; std::uint64_t given = 0, askedAt = 0, askedInput = 0;
	std::atomic<std::uint64_t> origin{~0ull}, stampTime{0}, stampTaken{0}; std::atomic<std::uint32_t> stamp{0}; // ahead: the input frame that belongs to output frame 0; when the last block was asked for
	~AsioOutput() override
	{
		if (driver == nullptr) return;
		driver->output = nullptr; SetEvent(driver->done); while (driver->inside.load() != 0) Sleep(0);
		ResetEvent(driver->done); ResetEvent(driver->ask); driver->expected = -1; driver->Leave();
	}
	HRESULT Open(const char* id, double r, std::uint32_t ch, std::uint32_t frames)
	{
		rate = r; channels = ch; io_frames = frames; mode = "asio"; low_latency = true;
		AsioDriver* d = AsioDriver::Of(id); if (d == nullptr) return E_OUTOFMEMORY;
		std::lock_guard<std::mutex> g(d->config);
		if (d->output.load() != nullptr) return AUDCLNT_E_DEVICE_IN_USE;
		const HRESULT hr = d->Configure(rate, change ? change->frames : frames); if (FAILED(hr)) return hr;
		if (static_cast<std::uint32_t>(d->outputs) != channels) return AUDCLNT_E_UNSUPPORTED_FORMAT;
		driver = d; ++d->users; period_frames = buffer_frames = static_cast<UINT32>(d->block); latency_frames = static_cast<UINT32>(d->outLatency);
		Shape(); lead_frames = Lead(latency_frames); d->expected = Total() - lead_frames;
		return S_OK;
	}
	HRESULT StartDevice() override { std::lock_guard<std::mutex> g(driver->config); ResetEvent(driver->ask); driver->output = this; return driver->Begin(); }
	HRESULT Wait(DWORD timeout) override
	{
		if (WaitForSingleObject(driver->ask, timeout) != WAIT_OBJECT_0) return driver->reset.load() ? AUDCLNT_E_DEVICE_INVALIDATED : S_FALSE;
		if (driver->reset.load()) return AUDCLNT_E_DEVICE_INVALIDATED;
		askedAt = driver->askedAt; askedInput = driver->askedInput; return S_OK;
	}
	HRESULT Give(const float* block) override
	{
		++given;
		if (!driver->waiting.exchange(false)) { if (heard) ++underruns; return S_OK; } // too late: that time has passed in silence, and the next block plays when it would have
		heard = true; driver->Write(driver->half, block, channels); SetEvent(driver->done); return S_OK;
	}
	bool Clock(double* played, std::uint64_t* host, HRESULT*) override
	{
		if (!ahead) { if (askedAt == 0) return false; *played = (static_cast<double>(given * period_frames) - latency_frames) / rate; *host = askedAt; return true; }
		std::uint32_t before; std::uint64_t at, blocks;
		do { before = stamp.load(); at = stampTime.load(); blocks = stampTaken.load(); } while ((before & 1) != 0 || before != stamp.load());
		if (at == 0) return false;
		*played = (static_cast<double>(blocks) - latency_frames) / rate; *host = at; return true;
	}
	// The input frames that belong to the cycle that runs. The frames from their recording to the sound of the cycle are always the same number.
	std::uint32_t Late() const { return ahead ? queue + io_frames : period_frames % io_frames == 0 ? 0 : io_frames; }
	double Total() const { return static_cast<double>(driver->inLatency) + driver->outLatency + Late(); }
	bool Input(std::uint32_t frames, std::int64_t* first) const
	{
		if (!ahead) *first = static_cast<std::int64_t>(askedInput) - period_frames + have - Late();
		else { const std::uint64_t from = origin.load(); if (from == ~0ull) return false; *first = static_cast<std::int64_t>(from + in.load() + slipped.load()) - Late(); }
		return *first >= 0 && static_cast<std::uint64_t>(*first) + frames <= driver->arrived.load();
	}
};
inline void AsioDriver::Wake() { ++inside; if (AsioOutput* o = output.load(); o != nullptr && o->ahead) { o->broken = AUDCLNT_E_DEVICE_INVALIDATED; SetEvent(o->room); } --inside; }
inline void AsioDriver::Switch(lb_asio::Long h)
{
	const std::uint64_t now = NowNs();
	++inside;
	const std::uint64_t from = arrived.load();
	for (lb_asio::Long c = 0; c < inputs; ++c) if (const void* data = buffers[c].halves[h]) recorded.WriteChannel(from, static_cast<std::uint32_t>(c), formats[c], data, static_cast<std::size_t>(block));
	times[(from / block) % kTimes] = now; arrived = from + block;
	AsioOutput* o = output.load();
	if (o == nullptr) Silence(h);
	else if (o->ahead) {
		if (o->origin.load() == ~0ull) o->origin = from;
		++o->stamp; o->stampTaken = o->taken.load(); o->stampTime = now; ++o->stamp;
		if (o->Take(scratch.data())) Write(h, scratch.data(), o->channels); else Silence(h);
		SetEvent(o->room);
	} else {
		half = h; askedAt = now; askedInput = from + block; waiting = true; SetEvent(ask);
		const DWORD limit = static_cast<DWORD>(block * 1000.0 / rate) + 1; // (one block of time: after that the driver itself is late)
		if (WaitForSingleObject(done, limit) != WAIT_OBJECT_0) { if (waiting.exchange(false)) Silence(h); else WaitForSingleObject(done, 100); }
		else if (waiting.exchange(false)) Silence(h); // (the output was closed)
	}
	--inside;
	if (tellReady) asio->outputReady();
}

struct AsioInput final : InputSource {
	AsioDriver* driver = nullptr; std::uint32_t generation = 0; std::uint64_t read = 0; double rate = 0; std::vector<float> packet; bool begun = false;
	AsioInput() { slack = 0.001; margin = 0.0005; low_latency = true; kind = "asio"; }
	~AsioInput() override { if (driver != nullptr) driver->Leave(); }
	HRESULT Open(const char* uid, double r, std::uint32_t frames)
	{
		std::string id(uid); if (const auto at = id.find(":in"); at != std::string::npos) id.resize(at); // (the input side of the driver, a device of its own for the guest)
		AsioDriver* d = AsioDriver::Of(id.c_str()); if (d == nullptr) return E_OUTOFMEMORY;
		std::lock_guard<std::mutex> g(d->config);
		const std::string beside = Playing::Now(); const bool other = !beside.empty() && beside != "ASIO:" + id;
		if (other && (d->foe == beside || (d->refused == beside && GetTickCount64() < d->again))) return AUDCLNT_E_DEVICE_IN_USE;
		const HRESULT hr = d->Configure(r, frames);
		if (hr == AUDCLNT_E_DEVICE_IN_USE && other) { d->pause = d->refused == beside ? (std::min)(d->pause * 2, 64000ull) : 2000; d->refused = beside; d->again = GetTickCount64() + d->pause; }
		if (FAILED(hr)) return hr;
		d->refused.clear();
		if (d->inputs == 0) return AUDCLNT_E_UNSUPPORTED_FORMAT;
		driver = d; ++d->users; generation = d->generation; rate = r; channels = static_cast<std::uint32_t>(d->inputs); period_frames = static_cast<std::uint32_t>(d->block); latency_frames = static_cast<std::uint32_t>(d->inLatency);
		packet.resize(static_cast<std::size_t>(period_frames) * channels); return S_OK;
	}
	HRESULT Start() override { std::lock_guard<std::mutex> g(driver->config); return driver->Begin(); }
	double Expected() const override { return driver->expected.load(); }
	bool Gone() const { return driver->reset.load() || driver->generation != generation; }
	HRESULT Read(Follower& to) override // driven by the clock of another output
	{
		if (Gone()) return AUDCLNT_E_DEVICE_INVALIDATED;
		const std::uint64_t there = driver->arrived.load();
		if (!begun || there - read > static_cast<std::uint64_t>(rate / 2)) { begun = true; read = there; }
		for (; read + period_frames <= there; read += period_frames) {
			driver->recorded.Read(read, packet.data(), period_frames);
			to.Push(packet.data(), period_frames, static_cast<double>(driver->times[(read / period_frames) % AsioDriver::kTimes].load()) - latency_frames * 1e9 / rate);
		}
		return S_OK;
	}
	HRESULT Direct(Stream* output, float* out, std::uint32_t frames, double* delay, bool* there) override
	{
		auto* o = output != nullptr && std::strcmp(output->mode, "asio") == 0 ? static_cast<AsioOutput*>(output) : nullptr;
		if (o == nullptr || o->driver != driver) return S_FALSE;
		if (Gone()) return AUDCLNT_E_DEVICE_INVALIDATED;
		std::int64_t first = 0; *there = o->Input(frames, &first); *delay = o->Total() - o->lead_frames;
		if (*there) driver->recorded.Read(static_cast<std::uint64_t>(first), out, frames); else std::memset(out, 0, static_cast<std::size_t>(frames) * channels * 4);
		begun = false; return S_OK;
	}
};
