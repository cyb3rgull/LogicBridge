// lbaudioscan.exe: asks what the audio drivers can do, for LogicBridge (lb_audio_catalog.inc). A process of its own, so that a driver that hangs or crashes
// takes nothing with it.
//   lbaudioscan exclusive        every Windows device in exclusive mode
//   lbaudioscan asio <class id>  one ASIO driver
//   lbaudioscan all              both, written into the file that LogicBridge reads
//   lbaudioscan watch <pid>      the same, again whenever a device comes or goes, until that process ends (run by the starter)
#include "lb_audio.hpp"
int wmain(int count, wchar_t** arguments)
{
	using namespace lb_audio; EnsureCom(); const std::wstring what = count > 1 ? arguments[1] : L"";
	SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
	std::string text;
	if (what == L"exclusive") text = AskEveryExclusive();
	else if (what == L"asio" && count > 2) { char id[64]; Utf8(arguments[2], id, sizeof id); text = Line(id, AskAsio(id)); }
	else if (what == L"all" || (what == L"watch" && count > 2)) {
		wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH); _wputenv_s(L"LB_AUDIO_SCANNER", self); auto& c = Catalog::One();
		if (what == L"watch") c.Watch(static_cast<DWORD>(_wtoi(arguments[2]))); else c.Ask();
		if (what == L"all") if (FILE* f = _wfopen(Catalog::Path().c_str(), L"rb")) { char part[4096]; for (std::size_t n; (n = std::fread(part, 1, sizeof part, f)) > 0;) text.append(part, n); std::fclose(f); }
	} else { std::fprintf(stderr, "lbaudioscan exclusive | asio <class id> | all | watch <pid>\n"); return 2; }
	std::fwrite(text.data(), 1, text.size(), stdout); std::fflush(stdout);
	TerminateProcess(GetCurrentProcess(), 0); // (nothing of a driver runs at the end)
	return 0;
}
