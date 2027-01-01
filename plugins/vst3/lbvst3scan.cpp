// LogicBridge: looks at one Windows plug-in file and prints its classes (see lb_vst3.hpp). A process of its own, so that a
// plug-in that crashes or hangs while it is loaded does no harm.
#include "../../r534/host/silent164/host-source-copy/outputs/LogicBridge/runtime/lb_vst3.hpp"
#include "lb_secret.hpp"
#include <commctrl.h>
#include <tlhelp32.h>
#include <fcntl.h>
#include <io.h>
#include <map>
#include <ctime>
#include <thread>

// The windows of a plug-in that is checked: messages are closed (as with Escape) and noted; any other window, and a question that stays, means that it
// wants something (a licence): exit code 98.
static void Say(const std::string& line) { static std::mutex m; std::lock_guard l(m); std::fputs(("\n" + line + "\n").c_str(), stdout); std::fflush(stdout); }
static std::string Private(const std::string& s) { return lb_vst3::Utf8(lb_secret::Hide(lb_vst3::Wide(s.c_str())).c_str()); } // (without licence numbers)
static void Answer()
{
	// (any other window: a splash, or one that says something and lets the plug-in go on. It counts as a question only when nothing has gone on behind it for 15 seconds)
	struct State { std::map<HWND, int> known; unsigned step = 0; int still = 0; } state;
	for (;; Sleep(150)) { if (const unsigned now = lb_vst3::Steps(); now != state.step) { state.step = now; state.still = 0; } else ++state.still; EnumWindows([](HWND h, LPARAM p) -> BOOL {
		auto& known = reinterpret_cast<State*>(p)->known; DWORD pid = 0; GetWindowThreadProcessId(h, &pid);
		RECT r{}; if (pid != GetCurrentProcessId() || !IsWindowVisible(h) || !GetWindowRect(h, &r) || r.right - r.left < 100 || r.bottom - r.top < 60) return TRUE;
		wchar_t cls[64] = L"", title[200] = L""; GetClassNameW(h, cls, 64); GetWindowTextW(h, title, 200); const int times = ++known[h];
		if (std::wcscmp(cls, L"#32770") != 0) { if (times >= 100 && reinterpret_cast<State*>(p)->still >= 100) { Say("asked\t" + lb_vst3::Clean(Private(lb_vst3::Utf8(title))) + " (window)"); TerminateProcess(GetCurrentProcess(), 98); } return TRUE; }
		if (times == 1) {
			std::string text = lb_vst3::Utf8(title);
			EnumChildWindows(h, [](HWND c, LPARAM t) -> BOOL { wchar_t k[32] = L"", w[600] = L""; GetClassNameW(c, k, 32); if (_wcsicmp(k, L"Static") == 0 && GetWindowTextW(c, w, 600)) *reinterpret_cast<std::string*>(t) += ": " + lb_vst3::Utf8(w); return TRUE; }, reinterpret_cast<LPARAM>(&text));
			Say("asked\t" + lb_vst3::Clean(Private(text)));
		}
		if (times == 30) TerminateProcess(GetCurrentProcess(), 98); // (it stays: a question, not a message)
		PostMessageW(h, WM_CLOSE, 0, 0);
		return TRUE;
	}, reinterpret_cast<LPARAM>(&state)); }
}
// Everything that is new since the last time, each in a process of its own (this program), several at a time. With `--window` a small
// window shows how far it is when it takes longer than a moment; closing it leaves the rest for the next start.
static std::atomic<int> sNext{0}, sDone{0}, sAll{0}, sBad{0}; static std::atomic<bool> sEnd{false};
static std::mutex sNameLock; static std::string sName;
static void CheckAll()
{
	const int n = lb_vst3::Count(); sAll = n;
	auto one = [n] {
		for (int i; !lb_vst3::Stopping() && (i = sNext++) < n; ++sDone) {
			lb_vst3::Entry e{}; lb_vst3::EntryAt(i, &e); { std::lock_guard l(sNameLock); sName = std::string(e.vendor) + ": " + e.name; }
			if (lb_vst3::Validate(i) != 0) ++sBad;
		}
	};
	std::vector<std::thread> threads; const unsigned count = std::clamp(std::thread::hardware_concurrency() / 2, 2u, 8u);
	for (unsigned k = 0; k < count; k++) threads.emplace_back(one);
	for (auto& t : threads) t.join();
	for (int i = 0; i < n && !lb_vst3::Stopping(); i++) if (lb_vst3::WorthAnother(i)) { // (once more, alone)
		lb_vst3::Entry e{}; lb_vst3::EntryAt(i, &e); { std::lock_guard l(sNameLock); sName = std::string(e.vendor) + ": " + e.name; }
		if (lb_vst3::Validate(i) == 0) --sBad;
	}
	sEnd = true;
}
static int Refresh(bool window, bool progress = false)
{
	wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH); _wputenv_s(L"LB_VST3_SCANNER", self); _wputenv_s(L"LB_VST3_CHECKING", L"1");
	const ULONGLONG begin = GetTickCount64();
	lb_vst3::Interactive() = window || progress; _wputenv_s(L"LB_VST3_PARENT", std::to_wstring(GetCurrentProcessId()).c_str());
	std::thread work(CheckAll);
	if (window) {
		SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
		const bool german = PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_GERMAN;
		INITCOMMONCONTROLSEX c{sizeof c, ICC_PROGRESS_CLASS}; InitCommonControlsEx(&c);
		HWND h = nullptr, text = nullptr, under = nullptr, bar = nullptr; HFONT font = nullptr;
		while (!sEnd) {
			MsgWaitForMultipleObjects(0, nullptr, FALSE, 50, QS_ALLINPUT);
			if (!h && GetTickCount64() - begin > 1500) {
				WNDCLASSEXW wc{sizeof wc}; wc.hInstance = GetModuleHandleW(nullptr); wc.lpszClassName = L"LogicBridgeCheck"; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
				wc.lpfnWndProc = [](HWND w, UINT m, WPARAM wp, LPARAM lp) -> LRESULT { if (m == WM_CLOSE) { lb_vst3::Stopping() = true; ShowWindow(w, SW_HIDE); return 0; } if (m == WM_CTLCOLORSTATIC) { SetBkColor(reinterpret_cast<HDC>(wp), GetSysColor(COLOR_WINDOW)); return reinterpret_cast<LRESULT>(GetSysColorBrush(COLOR_WINDOW)); } return DefWindowProcW(w, m, wp, lp); };
				RegisterClassExW(&wc);
				const double k = GetDpiForSystem() / 96.0; auto u = [k](int v) { return static_cast<int>(v * k); }; RECT r{0, 0, u(440), u(96)}; const DWORD style = WS_POPUP | WS_CAPTION | WS_SYSMENU;
				AdjustWindowRectExForDpi(&r, style, FALSE, 0, GetDpiForSystem());
				const int w = r.right - r.left, t = r.bottom - r.top;
				h = CreateWindowExW(0, L"LogicBridgeCheck", german ? L"Logic Pro: Windows-Plug-ins" : L"Logic Pro: Windows plug-ins", style, (GetSystemMetrics(SM_CXSCREEN) - w) / 2, (GetSystemMetrics(SM_CYSCREEN) - t) / 2, w, t, nullptr, nullptr, wc.hInstance, nullptr);
				font = CreateFontW(-u(12), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
				for (HWND* one : {&text, &under}) { *one = CreateWindowExW(0, L"STATIC", L"", WS_CHILD | WS_VISIBLE | SS_NOPREFIX | SS_ENDELLIPSIS, u(20), u(one == &text ? 14 : 34), u(400), u(18), h, nullptr, wc.hInstance, nullptr); SendMessageW(*one, WM_SETFONT, reinterpret_cast<WPARAM>(font), FALSE); }
				bar = CreateWindowExW(0, PROGRESS_CLASSW, L"", WS_CHILD | WS_VISIBLE, u(20), u(62), u(400), u(14), h, nullptr, wc.hInstance, nullptr);
				ShowWindow(h, SW_SHOWNA);
			}
			MSG m; while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessageW(&m); }
			if (h) {
				std::string name; { std::lock_guard l(sNameLock); name = sName; }
				const int all = sAll, done = sDone; std::wstring line = !all ? (german ? L"Neue Plug-ins werden gesucht \u2026" : L"Looking for new plug-ins \u2026")
					: (german ? L"Neue Plug-ins werden einmalig gepr\u00FCft: " : L"New plug-ins are checked once: ") + std::to_wstring(done) + (german ? L" von " : L" of ") + std::to_wstring(all);
				static std::wstring shown; if (line != shown) { shown = line; SetWindowTextW(text, line.c_str()); SetWindowTextW(under, lb_vst3::Wide(name.c_str()).c_str()); SendMessageW(bar, PBM_SETRANGE32, 0, all ? all : 1); SendMessageW(bar, PBM_SETPOS, done, 0); }
			}
		}
		if (h) DestroyWindow(h);
	}
	for (int told = -2; progress && !sEnd; Sleep(60)) { // (for a program that shows it itself)
		std::string name; { std::lock_guard l(sNameLock); name = sName; } const int all = sAll, done = sDone; if (done + (all ? 0 : -1) == told) continue;
		told = done + (all ? 0 : -1); std::fprintf(stdout, "progress\t%d\t%d\t%s\n", done, all, name.c_str()); std::fflush(stdout);
	}
	work.join();
	std::fprintf(stdout, "%d plug-ins, %d of them not usable, %llu s%s\n", sAll.load(), sBad.load(), (GetTickCount64() - begin) / 1000, lb_vst3::Stopping() ? " (stopped)" : "");
	return 0;
}
// ---- plug-ins that take long only the first time (`lbvst3scan --keep`, from the start of Logic to its end)
// Some plug-ins start a program of their own when the first of them opens (Waves: its licence server) and wait for it, four seconds and
// more; every other one opens at once. A host that has one of them open keeps that program running, so this one has: a second host beside
// Logic, on a desktop nobody looks at, with one plug-in of each such file. Which files are such is found out once: the plug-in is
// opened in a new process, and that process has started another one. (When that program
// runs already nothing is seen: so it is looked at again after the next starts of Windows, four times at most.)
static int Started() // programs this process started, and those started by them
{
	std::map<DWORD, DWORD> parent; HANDLE s = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0); PROCESSENTRY32W e{sizeof e}; int n = 0;
	for (BOOL more = Process32FirstW(s, &e); more; more = Process32NextW(s, &e)) if (_wcsicmp(e.szExeFile, L"conhost.exe") != 0) parent[e.th32ProcessID] = e.th32ParentProcessID;
	CloseHandle(s);
	for (auto& [id, up] : parent) { DWORD p = up; for (int k = 0; k < 8 && p && p != GetCurrentProcessId(); k++) { auto it = parent.find(p); p = it == parent.end() ? 0 : it->second; } if (p == GetCurrentProcessId() && id != p) ++n; }
	return n;
}
static bool Hold(const std::string& cid, bool instrument, const std::string& file, double& ms) // opens it in this process
{
	lb_vst3::Entry e{}; lb_vst3::Put(e.cid, cid); lb_vst3::Put(e.path, file); lb_vst3::Put(e.name, "plug-in"); e.instrument = instrument;
	LARGE_INTEGER a, b, f; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&a);
	auto* i = new lb_vst3::Instance(); i->entry = e; bool ok = false;
	if (!lb_vst3::Safely("open", [&] { ok = i->open(); })) ok = false;
	QueryPerformanceCounter(&b); ms = (b.QuadPart - a.QuadPart) * 1000.0 / f.QuadPart; return ok;
}
static HANDLE Beside(const std::wstring& what) // the same program again, on the desktop apart; it ends by itself with Logic
{
	wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH); std::wstring line = L"\"" + std::wstring(self) + L"\" " + what;
	static HDESK apart = CreateDesktopW(L"LogicBridgeCheck", nullptr, nullptr, 0, GENERIC_ALL, nullptr); wchar_t where[] = L"LogicBridgeCheck";
	STARTUPINFOW si{}; si.cb = sizeof si; if (apart) si.lpDesktop = where; PROCESS_INFORMATION pi{};
	if (!CreateProcessW(self, line.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) return nullptr;
	CloseHandle(pi.hThread); return pi.hProcess;
}
static int Keep()
{
	if (!_wgetenv(L"LB_VST3_PARENT")) return 2;
	HANDLE one = CreateMutexW(nullptr, FALSE, L"Local\\LogicBridge.Keep"); if (!one || WaitForSingleObject(one, 5000) == WAIT_TIMEOUT) return 0;
	wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH); _wputenv_s(L"LB_VST3_SCANNER", self);
	const wchar_t* fast = _wgetenv(L"LB_VST3_KEEP_NOW"); // (for tests: without the pauses)
	lb_vst3::Stopping() = true; // (what is new is the business of --refresh)
	auto& r = lb_vst3::Installed(); if (r.store.empty()) return 0;
	struct Seen { int ms = 0, programs = 0, times = 0; long long boot = 0; }; const long long boot = (static_cast<long long>(std::time(nullptr)) - static_cast<long long>(GetTickCount64() / 1000)) / 60 /* minutes */; std::map<std::string, Seen> known; // by the head of the file, as in the store itself
	const std::filesystem::path store = r.store.native() + L".opens";
	if (FILE* f = _wfopen(store.c_str(), L"rb")) { std::string all; char b[65536]; std::size_t n; while ((n = std::fread(b, 1, sizeof b, f)) > 0) all.append(b, n); std::fclose(f); std::string head; for (std::size_t a = 0, e; (e = all.find('\n', a)) != std::string::npos; a = e + 1) { std::string l = all.substr(a, e - a); Seen s; if (l.rfind("file\t", 0) == 0) head = l + "\n"; else if (!head.empty() && sscanf_s(l.c_str(), "opens\t%d\t%d\t%d\t%lld", &s.ms, &s.programs, &s.times, &s.boot) == 4) known[head] = s; } }
	struct Job { std::string head, path; std::wstring arguments; }; std::vector<Job> later;
	auto worth = [](const Seen& s) { return s.programs > 0 && s.ms > 1000; };
	auto keep = [](const Job& job) { std::fprintf(stderr, "kept open: %s\n", job.path.c_str()); std::fflush(stderr); if (HANDLE h = Beside(L"--hold " + job.arguments)) CloseHandle(h); };
	int held = 0; // (each one is a process of its own: the first few make the difference)
	for (auto& x : r.files) {
		std::string cid; for (auto& v : lb_vst3::Lines(x.body)) if (cid.empty() && v.size() >= 4 && v[0] == "check" && v[2] == "0") cid = v[1];
		if (cid.empty()) continue; // (nothing of it is used)
		bool instrument = false; for (auto& c : x.classes) if (c.cid == cid) instrument = c.instrument != 0;
		Job job{x.head, x.path, lb_vst3::Wide(cid.c_str()) + (instrument ? L" i \"" : L" e \"") + lb_vst3::Wide(x.path.c_str()) + L"\""};
		if (worth(known[x.head])) { if (held++ < 4) keep(job); } else if (const Seen& s = known[x.head]; s.times < 4 && std::llabs(s.boot - boot) > 2) later.push_back(job);
	}
	if (!later.empty() && !fast) Sleep(120000);
	SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS); // (and the processes it starts)
	for (auto& job : later) {
		bool started = true; unsigned long code = 1; Seen& s = known[job.head]; ++s.times; s.boot = boot;
		const std::string text = lb_vst3::RunScanner(L"--time " + job.arguments, started, 60000, code);
		for (auto& v : lb_vst3::Lines(text)) if (v.size() == 3 && v[0] == "time") { s.ms = std::atoi(v[1].c_str()); s.programs = std::atoi(v[2].c_str()); }
		if (fast || worth(s)) std::fprintf(stderr, "%s: %d ms, programs started: %d\n", job.path.c_str(), s.ms, s.programs);
		std::filesystem::path fresh = store.native() + L".new"; if (FILE* f = _wfopen(fresh.c_str(), L"wb")) { for (auto& x : r.files) if (auto it = known.find(x.head); it != known.end() && it->second.times) std::fprintf(f, "%sopens\t%d\t%d\t%d\t%lld\n", it->first.c_str(), it->second.ms, it->second.programs, it->second.times, it->second.boot); std::fclose(f); MoveFileExW(fresh.c_str(), store.c_str(), MOVEFILE_REPLACE_EXISTING); }
		if (worth(s) && held++ < 4) keep(job);
		if (!fast) Sleep(3000);
	}
	Sleep(INFINITE); return 0; // (until Logic ends: the watch of wmain)
}
int wmain(int argc, wchar_t** argv)
{
	// A check ends with the program that wanted it.
	if (const wchar_t* id = _wgetenv(L"LB_VST3_PARENT"); id && argc >= 2 && wcscmp(argv[1], L"--refresh") != 0)
		if (HANDLE parent = OpenProcess(SYNCHRONIZE, FALSE, wcstoul(id, nullptr, 10))) std::thread([parent] { WaitForSingleObject(parent, INFINITE); TerminateProcess(GetCurrentProcess(), 97); }).detach();
		else if (wcscmp(argv[1], L"--keep") == 0 || wcscmp(argv[1], L"--hold") == 0) return 97; // (whom it is for is gone already)
	SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
	_setmode(_fileno(stdout), _O_BINARY);
	OleInitialize(nullptr);
	if (argc == 5 && (wcscmp(argv[1], L"--check") == 0 || wcscmp(argv[1], L"--ask") == 0)) { // (--ask: the user answers)
		if (argv[1][2] == L'c') std::thread(Answer).detach();
		// <class> <i|e> <file>: tries the plug-in out (lb_vst3::Check)
		lb_vst3::Entry e{}; lb_vst3::Put(e.cid, lb_vst3::Utf8(argv[2])); e.instrument = argv[3][0] == L'i'; lb_vst3::Put(e.path, lb_vst3::Utf8(argv[4])); lb_vst3::Put(e.name, "plug-in");
		std::string about; const std::string wrong = lb_vst3::Check(e, &about);
		std::fputs(("\n" + about + (wrong.empty() ? "" : "wrong\t" + lb_vst3::Clean(wrong) + "\n")).c_str(), stdout); std::fflush(stdout);
		TerminateProcess(GetCurrentProcess(), wrong.empty() ? 0 : 1);
	}
	if (argc == 5 && (wcscmp(argv[1], L"--time") == 0 || wcscmp(argv[1], L"--hold") == 0)) {
		std::thread(Answer).detach(); double ms = 0; const bool ok = Hold(lb_vst3::Utf8(argv[2]), argv[3][0] == L'i', lb_vst3::Utf8(argv[4]), ms);
		if (ok) { std::fprintf(stdout, "\ntime\t%.0f\t%d\n", ms, Started()); std::fflush(stdout); }
		if (!ok || argv[1][2] == L't') TerminateProcess(GetCurrentProcess(), ok ? 0 : 1);
		MSG m; while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); } return 0;
	}
	if (argc == 2 && wcscmp(argv[1], L"--keep") == 0) return Keep();
	if (argc >= 2 && wcscmp(argv[1], L"--refresh") == 0) return Refresh(argc > 2 && wcscmp(argv[2], L"--window") == 0, argc > 2 && wcscmp(argv[2], L"--progress") == 0);
	const bool look = argc == 3 && wcscmp(argv[1], L"--look") == 0; // (--look: the user answers)
	if (argc != 2 && !look) return 2;
	if (!look) std::thread(Answer).detach();
	std::string error;
	const auto list = lb_vst3::Classes(lb_vst3::Utf8(argv[argc - 1]), error);
	std::string text = "\n";
	for (const auto& e : list) text += lb_vst3::Line(e);
	if (list.empty()) text += "failed\t" + lb_vst3::Clean(error.empty() ? "holds no plug-in for sound or notes" : error) + "\n";
	std::fwrite(text.data(), 1, text.size(), stdout); std::fflush(stdout);
	TerminateProcess(GetCurrentProcess(), 0); // (without the plug-in's exit code: some hang there)
}
