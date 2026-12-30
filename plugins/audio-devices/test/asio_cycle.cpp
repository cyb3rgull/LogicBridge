// asio_cycle.exe <driver id> <times> <ms between start and release> [halt]: configures, starts and releases an ASIO driver again and again, as an input that gives way (halt: stops and starts it only)
#include "lb_audio.hpp"
using namespace lb_audio;
int main(int n, char** a)
{
	auto* d = AsioDriver::Of(a[1]); const int times = std::atoi(a[2]); int ok = 0, refused = 0; double most = 0, all = 0; const bool halt = n > 4;
	for (int i = 0; i < times; ++i) {
		const int gap = std::atoi(a[3]) < 0 ? i % 12 : std::atoi(a[3]); HRESULT hr;
		{ std::lock_guard<std::mutex> g(d->config); hr = d->Configure(48000, 128); if (SUCCEEDED(hr)) hr = d->Begin(); }
		if (FAILED(hr)) { ++refused; if (refused == 1) std::printf("refused %08lx\n", static_cast<unsigned long>(hr)); } else ++ok;
		if (gap) Sleep(gap);
		const std::uint64_t t = NowNs(); if (halt) d->Run([d]() -> HRESULT { d->Halt(); return S_OK; }); else AsioDriver::GiveWay("other"); const double ms = (NowNs() - t) / 1e6; most = (std::max)(most, ms); all += ms;
	}
	std::printf("ok %d refused %d, release most %.1f ms, mean %.1f ms\n", ok, refused, most, all / times); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 0);
}
