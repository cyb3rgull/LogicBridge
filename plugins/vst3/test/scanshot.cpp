// LogicBridge: looks at one Windows plug-in file and prints its classes (see lb_vst3.hpp). A process of its own, so that a
// plug-in that crashes or hangs while it is loaded does no harm.
#include "../lb_vst3.hpp"
#include <commctrl.h>
#include <fcntl.h>
#include <io.h>
#include <map>
#include <thread>

// The windows of a plug-in that is checked: messages are closed (as with Escape) and noted; any other window, and a question that stays, means that it
// wants something (a licence): exit code 98.
static void Say(const std::string& line) { static std::mutex m; std::lock_guard l(m); std::fputs(("\n" + line + "\n").c_str(), stdout); std::fflush(stdout); }
static void Answer()
{
	struct State { std::map<HWND, int> known; } state;
	for (;; Sleep(150)) EnumWindows([](HWND h, LPARAM p) -> BOOL {
		auto& known = reinterpret_cast<State*>(p)->known; DWORD pid = 0; GetWindowThreadProcessId(h, &pid);
		RECT r{}; if (pid != GetCurrentProcessId() || !IsWindowVisible(h) || !GetWindowRect(h, &r) || r.right - r.left < 100 || r.bottom - r.top < 60) return TRUE;
		wchar_t cls[64] = L"", title[200] = L""; GetClassNameW(h, cls, 64); GetWindowTextW(h, title, 200); const int times = ++known[h];
		if (std::wcscmp(cls, L"#32770") != 0) { if (times == 30) { Say("asked\t" + lb_vst3::Clean(lb_vst3::Utf8(title)) + " (window)"); TerminateProcess(GetCurrentProcess(), 98); } return TRUE; }
		if (times == 1) {
			std::string text = lb_vst3::Utf8(title);
			EnumChildWindows(h, [](HWND c, LPARAM t) -> BOOL { wchar_t k[32] = L"", w[600] = L""; GetClassNameW(c, k, 32); if (_wcsicmp(k, L"Static") == 0 && GetWindowTextW(c, w, 600)) *reinterpret_cast<std::string*>(t) += ": " + lb_vst3::Utf8(w); return TRUE; }, reinterpret_cast<LPARAM>(&text));
			Say("asked\t" + lb_vst3::Clean(text));
		}
		if (times == 30) TerminateProcess(GetCurrentProcess(), 98); // (it stays: a question, not a message)
		PostMessageW(h, WM_CLOSE, 0, 0);
		return TRUE;
	}, reinterpret_cast<LPARAM>(&state));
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
	sEnd = true;
}
static int Refresh(bool window)
{
	wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH); _wputenv_s(L"LB_VST3_SCANNER", self); _wputenv_s(L"LB_VST3_CHECKING", L"1");
	const ULONGLONG begin = GetTickCount64();
	lb_vst3::Interactive() = window; _wputenv_s(L"LB_VST3_PARENT", std::to_wstring(GetCurrentProcessId()).c_str());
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
				if (all && done > 12) { UpdateWindow(h); static bool once = false; if (!once) { once = true; RECT r; GetWindowRect(h, &r); const int w = r.right - r.left, t = r.bottom - r.top; HDC sc = GetDC(nullptr), dc = CreateCompatibleDC(sc); BITMAPINFO bi{}; bi.bmiHeader = {sizeof(BITMAPINFOHEADER), w, -t, 1, 32, BI_RGB}; void* bits = nullptr; HBITMAP b = CreateDIBSection(sc, &bi, DIB_RGB_COLORS, &bits, nullptr, 0); SelectObject(dc, b); PrintWindow(h, dc, 2); GdiFlush(); BITMAPFILEHEADER f{}; f.bfType = 0x4D42; f.bfOffBits = sizeof f + sizeof bi.bmiHeader; f.bfSize = f.bfOffBits + w * t * 4; if (FILE* o = fopen("window.bmp", "wb")) { fwrite(&f, sizeof f, 1, o); fwrite(&bi.bmiHeader, sizeof bi.bmiHeader, 1, o); fwrite(bits, 4, w * t, o); fclose(o); } PostMessageW(h, WM_CLOSE, 0, 0); } }
			}
		}
		if (h) DestroyWindow(h);
	}
	work.join();
	std::fprintf(stdout, "%d plug-ins, %d of them not usable, %llu s%s\n", sAll.load(), sBad.load(), (GetTickCount64() - begin) / 1000, lb_vst3::Stopping() ? " (stopped)" : "");
	return 0;
}
int wmain(int argc, wchar_t** argv)
{
	// A check ends with the program that wanted it.
	if (const wchar_t* id = _wgetenv(L"LB_VST3_PARENT"); id && argc >= 2 && wcscmp(argv[1], L"--refresh") != 0)
		if (HANDLE parent = OpenProcess(SYNCHRONIZE, FALSE, wcstoul(id, nullptr, 10))) std::thread([parent] { WaitForSingleObject(parent, INFINITE); TerminateProcess(GetCurrentProcess(), 97); }).detach();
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
	if (argc >= 2 && wcscmp(argv[1], L"--refresh") == 0) return Refresh(argc > 2 && wcscmp(argv[2], L"--window") == 0);
	const bool look = argc == 3 && wcscmp(argv[1], L"--look") == 0; // (--look: the user answers)
	if (argc != 2 && !look) return 2;
	if (!look) std::thread(Answer).detach();
	std::string error;
	const auto list = lb_vst3::Classes(lb_vst3::Utf8(argv[argc - 1]), error);
	std::string text = "\n";
	for (const auto& e : list) text += lb_vst3::Line(e);
	if (list.empty()) text += "failed\t" + lb_vst3::Clean(error.empty() ? "no audio class" : error) + "\n";
	std::fwrite(text.data(), 1, text.size(), stdout); std::fflush(stdout);
	TerminateProcess(GetCurrentProcess(), 0); // (without the plug-in's exit code: some hang there)
}
