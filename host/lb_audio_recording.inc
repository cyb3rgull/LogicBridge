// LogicBridge: recording, the calls of the guest (R550; included by lb_audio.hpp, within lb_audio).
// LB_AUDIO_INPUT=loop (automated tests): the input is a cable from the output. What the client plays arrives in packets of 10 ms with the time at which it
// plays, so a recording of it has to lie exactly over its original. No microphone is opened.
struct LoopInput final : InputSource {
	static LoopInput*& Current() { static LoopInput* one = nullptr; return one; }
	std::vector<float> kept; std::uint64_t written = 0, read = 0; double rate = 0; Stream* from = nullptr; double zero = 0; // (IO thread only)
	LoopInput() { kind = "test-loop"; Current() = this; }
	~LoopInput() override { if (Current() == this) Current() = nullptr; }
	HRESULT Open(double r) { rate = r; channels = 2; period_frames = static_cast<std::uint32_t>(r / 100); kept.assign(static_cast<std::size_t>(r) * 4, 0.0f); return S_OK; }
	HRESULT Start() override { return S_OK; }
	void Tap(Stream* s, const float* data, std::uint32_t frames, bool silent)
	{
		if (from != s) { from = s; written = s->frames; read = written; zero = 0; }
		const std::size_t size = kept.size() / 2;
		for (std::uint32_t i = 0; i < frames; ++i, ++written) for (std::uint32_t c = 0; c < 2; ++c) kept[(written % size) * 2 + c] = silent || data == nullptr ? 0.0f : data[i * s->channels + (c < s->channels ? c : 0)];
	}
	HRESULT Read(Follower& to) override;
};
struct Input { std::unique_ptr<InputSource> source; std::unique_ptr<Follower> follower; std::uint32_t frames = 0; double rate = 0; std::uint64_t cycles = 0, missed = 0; bool stats = false, direct = false; double delay = 0, ratio = 1; float peak = 0; std::string key; };
struct InputInfo { std::uint32_t channels, period_frames, latency_frames, low_latency, converted, ready; double delay_frames, pace; std::uint64_t cycles, underruns, resets; };
inline std::uint32_t ExclusiveChannels(const char* uid); // (lb_audio_catalog.inc)
// What an input needed beyond its promise, for its next start (in this process): the client asks for the latency at the start, and only then.
struct InputNeeds { std::mutex lock; std::map<std::string, double> delays; static InputNeeds& All() { static InputNeeds* n = new InputNeeds; return *n; } };
LB_SYSV inline std::uint64_t InputOpen(const char* uid, double rate, std::uint32_t frames, std::int32_t* status)
{
	EnsureCom();
	auto in = std::make_unique<Input>(); HRESULT hr = E_FAIL;
	const char* test = std::getenv("LB_AUDIO_INPUT"); const Backend kind = BackendOf(uid); const std::uint32_t known = kind == Backend::Exclusive ? ExclusiveChannels(uid) : 0;
	if (test != nullptr && std::strcmp(test, "loop") == 0 && kind == Backend::Shared) { auto s = std::make_unique<LoopInput>(); hr = s->Open(rate); in->source = std::move(s); }
	else if (kind == Backend::Shared) { auto s = std::make_unique<SharedInput>(); hr = s->Open(uid, rate, frames); in->source = std::move(s); }
	else for (double own : RatesFor(rate)) { // (a device that does not know the client's rate, see lb_audio_convert.inc)
		in->source.reset(); in->ratio = own / rate;
		if (kind == Backend::Exclusive) { auto s = std::make_unique<ExclusiveInput>(); hr = s->Open(uid, own, known, frames); in->source = std::move(s); }
		else { auto s = std::make_unique<AsioInput>(); hr = s->Open(uid, own, frames); in->source = std::move(s); }
		if (hr != AUDCLNT_E_UNSUPPORTED_FORMAT) break;
	}
	if (SUCCEEDED(hr)) {
		const auto& s = *in->source;
		in->follower = std::make_unique<Follower>(rate * in->ratio, s.channels, frames, s.margin, in->ratio); double least = frames * in->ratio + in->follower->Taps() / 2 + s.period_frames + s.latency_frames + rate * in->ratio * s.slack;
		in->key = std::string(uid != nullptr ? uid : "") + "|" + in->source->kind + "|" + std::to_string(rate) + "|" + std::to_string(frames);
		{ auto& needs = InputNeeds::All(); std::lock_guard<std::mutex> g(needs.lock); const auto it = needs.delays.find(in->key); if (it != needs.delays.end()) least = (std::max)(least, it->second); }
		in->follower->Least(least);
		in->frames = frames; in->rate = rate; in->stats = std::getenv("LB_AUDIO_STATS") != nullptr; hr = in->source->Start();
	}
	if (status) *status = static_cast<std::int32_t>(hr);
	static std::atomic<HRESULT> told{S_OK}; if (told.exchange(hr) != hr || SUCCEEDED(hr)) // (a device that cannot be opened is tried again every second)
	std::fprintf(stderr, "LB_WASAPI input rate=%.0f io_frames=%u -> hr=%08lx mode=%s channels=%u period=%u latency=%u\n", rate, frames, static_cast<unsigned long>(hr), in->source->kind, in->source->channels, in->source->period_frames, in->source->latency_frames);
	return SUCCEEDED(hr) ? reinterpret_cast<std::uint64_t>(in.release()) : 0;
}
// The input's frames for the cycle at `now` (ns on the clock of the output). 0: recorded sound, 1: silence (it starts, or came too late); else an HRESULT.
LB_SYSV inline std::int32_t InputRead(std::uint64_t handle, double now, float* out)
{
	auto* in = reinterpret_cast<Input*>(handle); if (in == nullptr || out == nullptr) return static_cast<std::int32_t>(E_POINTER);
	bool there = false; HRESULT hr = in->ratio != 1 ? S_FALSE : in->source->Direct(Stream::Current(), out, in->frames, &in->delay, &there);
	in->direct = hr == S_OK;
	if (hr == S_FALSE) hr = in->source->Read(*in->follower);
	if (FAILED(hr)) { std::memset(out, 0, static_cast<std::size_t>(in->frames) * in->source->channels * 4); return static_cast<std::int32_t>(hr); }
	if (!in->direct) there = in->follower->Pull(now, out);
	else if (!there && in->cycles > 4) ++in->missed;
	++in->cycles;
	if (in->stats && there) {
		for (std::size_t i = 0, n = static_cast<std::size_t>(in->frames) * in->source->channels; i < n; ++i) in->peak = (std::max)(in->peak, std::fabs(out[i]));
		if (in->cycles % 1000 == 0) { std::fprintf(stderr, "LB_WASAPI input cycle=%llu delay=%.2f peak=%.6f pace=%.2f ppm%s underruns=%llu resets=%llu\n", static_cast<unsigned long long>(in->cycles), in->direct ? in->delay : in->follower->Delay(), in->peak, in->follower->Pace() * 1e6,
			in->direct ? " direct" : in->follower->Engaged() ? " resampled" : "", static_cast<unsigned long long>(in->follower->Underruns() + in->missed), static_cast<unsigned long long>(in->follower->Resets())); in->peak = 0; }
	}
	return there ? 0 : 1;
}
LB_SYSV inline void InputInfoGet(std::uint64_t handle, InputInfo* out)
{
	auto* in = reinterpret_cast<Input*>(handle); if (in == nullptr || out == nullptr) return;
	const auto& s = *in->source; const auto& f = *in->follower; const double expected = in->ratio != 1 ? -1 : s.Expected(); const bool direct = in->direct || (in->cycles == 0 && expected >= 0);
	*out = InputInfo{s.channels, static_cast<std::uint32_t>(s.period_frames / in->ratio + 0.5), static_cast<std::uint32_t>(s.latency_frames / in->ratio + 0.5), s.low_latency, s.converted || in->ratio != 1, direct || f.Ready(), in->direct ? in->delay : direct ? expected : f.Delay(), !direct && f.Engaged() ? f.Pace() : 0, in->cycles, f.Underruns() + in->missed, f.Resets()};
}
LB_SYSV inline void InputClose(std::uint64_t handle)
{
	auto* in = reinterpret_cast<Input*>(handle); if (in == nullptr) return;
	std::fprintf(stderr, "LB_WASAPI input close cycles=%llu frames=%llu underruns=%llu resets=%llu pace=%.2f ppm\n", static_cast<unsigned long long>(in->cycles), static_cast<unsigned long long>(in->follower->Written()),
		static_cast<unsigned long long>(in->follower->Underruns()), static_cast<unsigned long long>(in->follower->Resets()), in->follower->Pace() * 1e6);
	if (in->follower->Grown()) { auto& needs = InputNeeds::All(); std::lock_guard<std::mutex> g(needs.lock); needs.delays[in->key] = (std::min)(in->follower->Delay() * in->ratio, in->rate * in->ratio * 0.06 + in->frames * in->ratio); }
	delete in;
}
inline HRESULT LoopInput::Read(Follower& to)
{
	double played = 0; std::uint64_t at = 0;
	if (from == nullptr || StreamClock(reinterpret_cast<std::uint64_t>(from), &played, &at) != 0 || at == 0 || played <= 0) return S_OK;
	const double measured = static_cast<double>(at) - played * 1e9; zero = zero == 0 || std::fabs(measured - zero) > 4e6 ? measured : zero + (measured - zero) * 0.03;
	LARGE_INTEGER now, hz; QueryPerformanceCounter(&now); QueryPerformanceFrequency(&hz);
	const double nowNs = static_cast<double>(now.QuadPart) * 1e9 / static_cast<double>(hz.QuadPart); const std::size_t size = kept.size() / 2;
	while (read + period_frames <= written && zero + static_cast<double>(read + period_frames) * 1e9 / rate <= nowNs) {
		std::vector<float> packet(static_cast<std::size_t>(period_frames) * 2);
		for (std::uint32_t i = 0; i < period_frames; ++i) for (int c = 0; c < 2; ++c) packet[i * 2 + c] = kept[((read + i) % size) * 2 + c];
		to.Push(packet.data(), period_frames, zero + static_cast<double>(read) * 1e9 / rate); read += period_frames;
	}
	return S_OK;
}
