// mic_test.exe <uid> <rate> <frames> <seconds> [raw]: opens an input as the guest does and serves it on a steady clock; no sound is kept or written.
// raw: the packets of the device themselves (frames, position, time against the first packet, flags).
#include "lb_audio.hpp"
using namespace lb_audio;
int main(int argc, char** argv)
{
	if (argc < 5) return 2;
	EnsureCom(); ThreadRealtime(1); const double rate = std::atof(argv[2]); const std::uint32_t frames = static_cast<std::uint32_t>(std::atoi(argv[3])); const double seconds = std::atof(argv[4]);
	std::int32_t hr = 0; const std::uint64_t h = InputOpen(argv[1], rate, frames, &hr);
	std::printf("open %08x\n", static_cast<unsigned>(hr)); if (h == 0) { std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 1); }
	auto* in = reinterpret_cast<Input*>(h); std::vector<float> out(static_cast<std::size_t>(frames) * in->source->channels + 64);
	if (argc > 5) {
		auto* s = static_cast<SharedInput*>(in->source.get()); IAudioCaptureClient* c = std::strncmp(argv[1], "WASAPI-EX", 9) == 0 ? static_cast<ExclusiveInput*>(in->source.get())->capture : s->capture;
		std::uint64_t written = 0; double first = 0, last = 0; const std::uint64_t begin = NowNs(); int shown = 0; double most = 0;
		while (NowNs() - begin < seconds * 1e9) {
			BYTE* d = nullptr; UINT32 n = 0; DWORD flags = 0; UINT64 pos = 0, qpc = 0; const HRESULT r = c->GetBuffer(&d, &n, &flags, &pos, &qpc);
			if (r == AUDCLNT_S_BUFFER_EMPTY) { Sleep(1); continue; } if (FAILED(r)) { std::printf("read %08lx\n", static_cast<unsigned long>(r)); break; }
			const double at = qpc * 100.0; if (first == 0) first = at; const double off = (at - first) / 1e6 - written * 1e3 / rate;
			if (shown < 60 || std::fabs(off - last) > 3) { if (++shown < 200) std::printf("%8.1f ms: %u frames, position %llu, stamp %+.3f ms against the count, age %.2f ms, flags %lx\n", (NowNs() - begin) / 1e6, n, static_cast<unsigned long long>(pos), off, (NowNs() - at) / 1e6, flags); }
			last = off; most = (std::max)(most, std::fabs(off)); written += n; c->ReleaseBuffer(n);
		}
		std::printf("frames %llu in %.2f s, farthest stamp %.2f ms\n", static_cast<unsigned long long>(written), (NowNs() - begin) / 1e9, most);
	} else {
		const std::uint64_t begin = NowNs(), cycles = static_cast<std::uint64_t>(seconds * rate / frames); std::uint64_t silent = 0; float peak = 0; std::uint64_t before = 0; double told = 0, worst = -1e9, late = 0; const Follower& f = *in->follower;
		for (std::uint64_t k = 0; k < cycles; ++k) {
			const double due = static_cast<double>(begin) + static_cast<double>(k * frames) * 1e9 / rate; while (static_cast<double>(NowNs()) < due) Sleep(0);
			late = (std::max)(late, (static_cast<double>(NowNs()) - due) / 1e6);
			const std::int32_t r = InputRead(h, due, out.data());
			if (f.Underruns() != before || f.Delay() != told) std::printf("%9.1f ms: underruns %llu delay %.2f, cycle late by %.2f ms at most\n", k * frames * 1000.0 / rate, (unsigned long long) f.Underruns(), f.Delay(), late); before = f.Underruns(); told = f.Delay();
			worst = (std::max)(worst, f.Behind(due)); if (k % static_cast<std::uint64_t>(rate / frames) == 0) { std::printf("%6.0f s behind %.1f frames\n", k * frames / rate, worst); worst = -1e9; late = 0; } if (r < 0) { std::printf("read %08x\n", static_cast<unsigned>(r)); break; } if (r == 1) ++silent; else for (std::size_t i = 0; i < static_cast<std::size_t>(frames) * in->source->channels; ++i) peak = (std::max)(peak, std::fabs(out[i]));
		}
		InputInfo info{}; InputInfoGet(h, &info);
		std::printf("channels %u period %u latency %u delay %.1f | cycles %llu silent %llu underruns %llu resets %llu pace %.1f ppm peak %.5f\n", info.channels, info.period_frames, info.latency_frames, info.delay_frames, static_cast<unsigned long long>(info.cycles), static_cast<unsigned long long>(silent), static_cast<unsigned long long>(info.underruns), static_cast<unsigned long long>(info.resets), info.pace * 1e6, peak);
	}
	std::fflush(stdout); InputClose(h); TerminateProcess(GetCurrentProcess(), 0);
}
