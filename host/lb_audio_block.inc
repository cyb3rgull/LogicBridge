// LogicBridge: an output that a device takes in whole blocks of its own size (exclusive WASAPI, ASIO; included by lb_audio.hpp, within lb_audio).
//
// In step (the block is as long as an IO cycle or longer): when the device asks for a block, the guest's cycles for it are computed at once and the block
// is handed over. Nothing is queued: the sound of a cycle begins one block plus the device's own latency later, the least there can be.
// Where a block is several cycles long they need not all be computed at once: with `spread` each one begins when its share of the block's time has come (a
// little earlier, for a late wake-up), as if the device's blocks were as short as the IO cycles. That takes up to a block off the delay.
// Ahead (the device's block is shorter than an IO cycle, or a little longer than one or two): the guest has one whole IO cycle time to compute the next one while the device takes its blocks from
// the one before, on a thread of its own.
// All frames in here are the device's. Where the client has another rate (`change`), each of its cycles is converted first and is one frame longer or shorter in turn.
// Then blocks and cycles never fit, and the stream always runs ahead.
struct BlockOutput : Stream {
	virtual HRESULT StartDevice() = 0;
	virtual HRESULT Wait(DWORD timeout) = 0;          // in step: until the device asks for the next block; S_FALSE: not within `timeout`
	virtual HRESULT Give(const float* block) = 0;     // in step: the block it asked for
	bool ahead = false, asked = false, spread = false; std::uint64_t askedNs = 0; HANDLE timer = nullptr; std::uint32_t reserve = 0, early = 0; // reserve: the most by which a cycle begins ahead of its place in the block; early: against a late wake-up
	std::vector<float> held; std::uint32_t have = 0;  // in step: the frames of the next block so far
	std::unique_ptr<RateChange> change; double clientRate = 0; std::uint32_t queue = 0; // ahead: a cycle begins when no more than `queue` frames wait
	FrameRing ring; std::atomic<std::uint64_t> in{0}, taken{0}, slipped{0}; HANDLE room = CreateEventW(nullptr, FALSE, FALSE, nullptr); std::atomic<HRESULT> broken{S_OK};
	~BlockOutput() override { CloseHandle(room); if (timer != nullptr) CloseHandle(timer); }

	// Once the device's block (period_frames) is known.
	void Shape()
	{
		// (a driver with one fixed size, 528 say, and cycles of 512: now and then a block would need two cycles, twice the work in the same time)
		const double cycles = static_cast<double>(period_frames) / io_frames;
		ahead = change || cycles < 1 || cycles / std::ceil(cycles) < 0.66; queue = io_frames + (change ? period_frames : MostHeld()); // (so much that every cycle has a whole cycle time to be computed in, however blocks and cycles fall)
		if (ahead) ring.Shape(static_cast<std::size_t>(queue) * 2 + period_frames, channels);
		reserve = MostHeld();
		if (spread && !ahead && reserve != 0 && io_frames >= rate * 0.002) { // (a timer is not exact enough for shorter cycles)
			timer = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
			if (timer != nullptr) reserve = (std::min)(reserve, static_cast<std::uint32_t>(rate * 0.001) + (period_frames % io_frames != 0 ? io_frames : 0)), early = static_cast<std::uint32_t>(rate * 0.001);
		}
		if (change) { scale = clientRate / rate; shift = change->half; }
		held.assign(static_cast<std::size_t>(period_frames + io_frames) * channels, 0.0f);
	}
	// The most that can lie in front of a cycle within the block it belongs to.
	std::uint32_t MostHeld() const { std::uint32_t a = period_frames, b = io_frames; while (b != 0) { const std::uint32_t t = a % b; a = b; b = t; } return period_frames - a; }
	// How far a cycle begins ahead of its sound, given the time from the device's asking to the sound of the block it asked for.
	std::uint32_t Lead(std::uint32_t device) const { return ahead ? queue + period_frames + device : reserve + device; }

	HRESULT Begin(std::uint32_t count, DWORD timeout, float** buffer) final
	{
		if (count != (change ? change->frames : io_frames)) return E_INVALIDARG;
		if (ahead) {
			if (!started && in.load() > queue) { const HRESULT hr = StartDevice(); if (FAILED(hr)) return hr; started = true; }
			while (SUCCEEDED(broken.load()) && in.load() - taken.load() > queue) { ++waits; if (WaitForSingleObject(room, timeout) != WAIT_OBJECT_0) return FAILED(broken.load()) ? broken.load() : S_FALSE; }
			if (FAILED(broken.load())) return broken.load();
			*buffer = change ? change->Input() : held.data(); return S_OK;
		}
		if (!asked) {
			if (!started) { const HRESULT hr = StartDevice(); if (FAILED(hr)) return hr; started = true; }
			++waits; const HRESULT hr = Wait(timeout); if (hr != S_OK) return hr;
			asked = true; askedNs = NowNs();
		} else if (timer != nullptr) {
			// each cycle that this block still needs gets the time of a cycle, the last one until the block ends
			const double cycles = std::ceil(static_cast<double>(period_frames - have) / io_frames);
			const double left = (static_cast<double>(period_frames) - cycles * io_frames - early) * 1e9 / rate - (static_cast<double>(NowNs()) - static_cast<double>(askedNs)); LARGE_INTEGER due; due.QuadPart = -static_cast<LONGLONG>(left / 100);
			if (left > 20000 && SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE)) WaitForSingleObject(timer, 100);
		}
		*buffer = &held[static_cast<std::size_t>(have) * channels]; return S_OK;
	}
	HRESULT End(std::uint32_t count, bool silent) final
	{
		if (silent) std::memset(current, 0, static_cast<std::size_t>(count) * channels * 4);
		if (ahead) { if (change) count = change->Run(); ring.Write(in.load(), change ? change->made.data() : current, count); in += count; return broken.load(); }
		have += count; if (have < period_frames) return S_OK;
		asked = false; const HRESULT hr = Give(held.data());
		have -= period_frames; std::memmove(held.data(), &held[static_cast<std::size_t>(period_frames) * channels], static_cast<std::size_t>(have) * channels * 4);
		return hr;
	}
	// ahead, on the device's thread: its next block. False: the guest was too slow, the block is silence and everything after it is heard that much later.
	bool Take(float* block)
	{
		const std::uint64_t at = taken.load(); bool there = in.load() - at >= period_frames;
		if (there) { ring.Read(at, block, period_frames); taken = at + period_frames; }
		else { std::memset(block, 0, static_cast<std::size_t>(period_frames) * channels * 4); slipped += period_frames; ++underruns; }
		return there;
	}
};
