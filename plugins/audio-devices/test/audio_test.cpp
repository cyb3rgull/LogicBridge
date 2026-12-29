// audio_test.exe: the host's audio layer without Logic, driven as the guest's HAL drives it (lb_coreaudio.c): one IO thread that asks for a cycle, reads its
// input and writes its output.
//   audio_test list
//   audio_test run <output uid> <input uid|-> <rate> <frames> <seconds> [load %] [spike: every 400th cycle takes so many cycles' time]
// The output is noise that is made anew in every run (without an input: silence); with a looped input every recorded frame is compared with the one that was played, at the place that the
// latencies say.
#include "lb_audio.hpp"
#include <endpointvolume.h>
#include <audiopolicy.h>
#include <random>
using namespace lb_audio;
static float Noise(std::uint64_t n, std::uint32_t c) { std::uint64_t x = (n + 1) * 0x9E3779B97F4A7C15ull ^ (c + 1) * 0xBF58476D1CE4E5B9ull; x ^= x >> 31; x *= 0x94D049BB133111EBull; x ^= x >> 29; return static_cast<float>(static_cast<std::int32_t>(x >> 41) - (1 << 22)) / static_cast<float>(1 << 23); } // (24 bits)
// LB_TEST_TONES=1, for a converted rate: tones instead of noise; what comes back is compared with the same tones at the place that the latencies say, and at places around it.
static double Tones(double n, double rate) { const double w = 2 * 3.14159265358979323846 * n / rate; return 0.2 * std::sin(w * 997) + 0.2 * std::sin(w * 5003) + 0.1 * std::sin(w * 14009); }
static void Burn(double ns) { const std::uint64_t to = NowNs() + static_cast<std::uint64_t>(ns); while (NowNs() < to) YieldProcessor(); }
int wmain(int count, wchar_t** arguments)
{
	EnsureCom(); auto text = [&](int i) { char t[256]; Utf8(arguments[i], t, sizeof t); return std::string(t); };
	const std::string what = count > 1 ? text(1) : "list";
	if (what == "list") {
		for (std::uint32_t direction = 0; direction < 2; ++direction) { DeviceInfo d; for (std::uint32_t i = 0; DeviceAt(direction, i, &d) == 0; ++i) std::printf("%s | %s | %s | %u ch %.0f Hz | rates %02x | period default %u least %u | %s\n", direction ? "in " : "out", d.endpoint.name, d.endpoint.uid, d.endpoint.channels, d.endpoint.rate, d.rates, d.endpoint.default_period, d.endpoint.min_period, d.maker); }
		std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 0);
	}
	if (what == "quiet") { // audio_test quiet: does any other program play on the default output?
		IMMDevice* d = nullptr; IAudioMeterInformation* m = nullptr; IAudioSessionManager2* sm = nullptr; float most = 0; int active = 0;
		if (SUCCEEDED(DefaultDevice(0, &d)) && SUCCEEDED(d->Activate(__uuidof(IAudioMeterInformation), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&m)))) for (int i = 0; i < 40; ++i) { float p = 0; m->GetPeakValue(&p); most = (std::max)(most, p); Sleep(50); }
		if (d && SUCCEEDED(d->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&sm)))) { IAudioSessionEnumerator* e = nullptr; int n = 0; if (SUCCEEDED(sm->GetSessionEnumerator(&e))) { e->GetCount(&n); for (int i = 0; i < n; ++i) { IAudioSessionControl* c = nullptr; AudioSessionState st; if (SUCCEEDED(e->GetSession(i, &c)) && SUCCEEDED(c->GetState(&st)) && st == AudioSessionStateActive) ++active; } } }
		std::printf("peak %.5f, active sessions %d\n", most, active); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 0);
	}
	const std::string out = text(2), in = text(3); const double rate = _wtof(arguments[4]), seconds = _wtof(arguments[6]), load = count > 7 ? _wtof(arguments[7]) / 100 : 0, spike = count > 8 ? _wtof(arguments[8]) : 0; const std::uint32_t frames = static_cast<std::uint32_t>(_wtoi(arguments[5]));
	DeviceInfo d; std::uint32_t channels = 0, inputs = 0;
	for (std::uint32_t i = 0; DeviceAt(0, i, &d) == 0; ++i) if (out == d.endpoint.uid) channels = d.endpoint.channels;
	for (std::uint32_t i = 0; DeviceAt(1, i, &d) == 0; ++i) if (in == d.endpoint.uid) inputs = d.endpoint.channels;
	if (channels == 0) { std::printf("no output %s\n", out.c_str()); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 2); }
	std::int32_t hr = 0; std::uint64_t stream = StreamOpenDevice(0, out.c_str(), rate, channels, frames, &hr);
	if (stream == 0) { std::printf("output does not open: %08x\n", static_cast<unsigned>(hr)); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 3); }
	std::uint64_t input = in == "-" ? 0 : InputOpen(in.c_str(), rate, frames, &hr); if (in != "-" && input == 0) std::printf("input does not open: %08x\n", static_cast<unsigned>(hr));
	StreamInfo info{}; StreamInfoGet(stream, &info); InputInfo ii{}; if (input) { InputInfoGet(input, &ii); if (inputs == 0) inputs = ii.channels; }
	const double expected = ii.ready ? ii.delay_frames : -1;
	ThreadRealtime(1); std::vector<float> recorded(static_cast<std::size_t>(frames) * (inputs + 1));
	double zero = 0, most = 0, least = 1e9; bool valid = false; std::uint64_t written = 0, same = 0, wrong = 0, silent = 0, timeouts = 0, reopened = 0, firstWrong = 0, base = 0; double late = 0, clockError = 0; std::uint64_t cycles = static_cast<std::uint64_t>(seconds * rate / frames); std::int64_t place = 0; std::vector<double> gaps; double before = 0;
	const bool tones = std::getenv("LB_TEST_TONES") != nullptr; std::vector<double> off(81); std::uint64_t offCount = 0;
	double lead = info.lead_frames; const double nsPerFrame = 1e9 / rate;
	for (std::uint64_t k = 0; k < cycles;) {
		float* buffer = nullptr; const std::int32_t status = RenderBegin(stream, frames, 1000, &buffer);
		if (status == 1) { if (++timeouts > 3) break; continue; }
		if (status != 0) {
			std::printf("cycle %llu: %08x, opened again\n", static_cast<unsigned long long>(k), static_cast<unsigned>(status)); StreamClose(stream); if (input) { InputClose(input); input = 0; }
			if (++reopened > 5 || (stream = StreamOpenDevice(0, out.c_str(), rate, channels, frames, &hr)) == 0) break;
			if (in != "-") input = InputOpen(in.c_str(), rate, frames, &hr); valid = false; base = written; continue;
		}
		if (in != "-" && input == 0 && k % static_cast<std::uint64_t>(rate / frames) == 0) { const double from = static_cast<double>(NowNs()); input = InputOpen(in.c_str(), rate, frames, &hr); std::printf("second %.0f: input again %08x in %.1f ms\n", k * frames / rate, static_cast<unsigned>(hr), (NowNs() - from) / 1e6); }
		const double now = static_cast<double>(NowNs()); double played = 0; std::uint64_t at = 0;
		if (before != 0) gaps.push_back(now - before); before = now;
		if (StreamClock(stream, &played, &at) == 0 && at != 0 && played > 0) {
			const double measured = static_cast<double>(at) - played * 1e9; if (!valid || std::fabs(measured - zero) > 4e6) { zero = measured; valid = true; } else { if (k > cycles / 4) clockError = (std::max)(clockError, std::fabs(measured - zero)); zero += (measured - zero) * 0.03; }
			const double ahead = static_cast<double>(written - base) - (now - zero) / nsPerFrame; if (k > cycles / 4) { most = (std::max)(most, ahead); least = (std::min)(least, ahead); }
		}
		if (input != 0) {
			const double cycleNow = valid ? zero + (static_cast<double>(written - base) - (lead > 0 ? lead : most)) * nsPerFrame : now;
			const std::int32_t r = InputRead(input, cycleNow, recorded.data()); InputInfoGet(input, &ii);
			if (r == 0) {
				// frame i of the input was recorded `delay` frames before the cycle's time, frame n of the output sounds `lead` frames after it
				place = static_cast<std::int64_t>(written) - static_cast<std::int64_t>(std::llround(ii.delay_frames + lead));
				if (tones && k > cycles / 3) for (std::uint32_t i = 0; i < frames; i += 7) for (int s = 0; s <= 80; ++s) { const double e = recorded[i * inputs] - Tones(static_cast<double>(written) + i - ii.delay_frames - lead + (s - 40) * 0.0125, rate); off[s] += e * e; if (s == 40) ++offCount; }
				for (std::uint32_t i = 0; i < frames && lead > 0 && !tones; ++i) for (std::uint32_t c = 0; c < inputs && c < channels; ++c) {
					const std::int64_t n = place + i; if (n < static_cast<std::int64_t>(base)) continue;
					if (recorded[i * inputs + c] == Noise(static_cast<std::uint64_t>(n), c)) ++same; else { if (++wrong == 1) firstWrong = k; }
				}
			} else if (r == 1) ++silent; else { std::printf("cycle %llu: input %08x\n", static_cast<unsigned long long>(k), static_cast<unsigned>(r)); InputClose(input); input = InputOpen(in.c_str(), rate, frames, &hr); }
		}
		for (std::uint32_t i = 0; i < frames; ++i) for (std::uint32_t c = 0; c < channels; ++c) buffer[i * channels + c] = in == "-" || std::getenv("LB_TEST_ZERO") != nullptr ? 0.0f : tones ? static_cast<float>(Tones(static_cast<double>(written + i), rate)) : Noise(written + i, c);
		if (load > 0) Burn(frames * nsPerFrame * load);
		if (spike > 0 && k % 400 == 399) Burn(frames * nsPerFrame * spike);
		RenderEnd(stream, frames, 0); written += frames; ++k;
	}
	StreamInfoGet(stream, &info); std::sort(gaps.begin(), gaps.end()); auto part = [&](double p) { return gaps.empty() ? 0.0 : gaps[static_cast<std::size_t>(p * static_cast<double>(gaps.size() - 1))] / 1e6; };
	std::printf("%s %.0f Hz IO %u block %u | lead %u told, %.1f..%.1f measured (%.2f ms) | dropouts %llu timeouts %llu | cycle gap ms median %.3f 99.9%% %.3f most %.3f (%.3f) | clock error %.3f ms\n", reinterpret_cast<Stream*>(stream)->mode, rate, frames, info.period_frames, info.lead_frames, least, most, (info.lead_frames ? info.lead_frames : most) * 1e3 / rate,
		static_cast<unsigned long long>(info.underruns), static_cast<unsigned long long>(timeouts), part(0.5), part(0.999), part(1), frames * 1e3 / rate, clockError / 1e6);
	if (in != "-") std::printf("   input: expected delay %.1f, delay %.1f, exact %llu wrong %llu (first in cycle %llu) silent cycles %llu, missed %llu resets %llu pace %.2f ppm, both ways %.2f ms\n", expected, ii.delay_frames, static_cast<unsigned long long>(same), static_cast<unsigned long long>(wrong), static_cast<unsigned long long>(firstWrong), static_cast<unsigned long long>(silent),
		static_cast<unsigned long long>(ii.underruns), static_cast<unsigned long long>(ii.resets), ii.pace * 1e6, (ii.delay_frames + (lead > 0 ? lead : most)) * 1e3 / rate);
	if (tones && offCount != 0) { const auto best = std::min_element(off.begin(), off.end()) - off.begin(); std::printf("   tones: %.2f frames off, difference there %.1f dB, at the told place %.1f dB\n", (best - 40) * 0.0125, 10 * std::log10(off[best] / offCount / 0.045), 10 * std::log10(off[40] / offCount / 0.045)); }
	std::fflush(stdout); if (input) InputClose(input); StreamClose(stream); std::fflush(stderr); Sleep(20); TerminateProcess(GetCurrentProcess(), 0);
}
