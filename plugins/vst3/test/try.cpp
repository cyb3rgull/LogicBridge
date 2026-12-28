// try.exe <name> <folder> <show seconds> [parameter=value ...]: an installed plug-in through lb_vst3.hpp, as the guest calls it.
// Writes in.f32 and out0.f32 (as it opens), out1.f32 (with the parameters set), 48 kHz stereo float, 10 s; lists the parameters. With
// show seconds > 0 the editor is open in a window of its own meanwhile and shot.bmp is what that window shows (no other window).
#include "../lb_vst3.hpp"
using namespace lb_vst3;
static DWORD uiThread; static HWND control, parentWindow; static bool gShow;
struct Call { void (*f)(void*); void* p; };
static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) { if (m == WM_APP) { auto* c = (Call*) l; c->f(c->p); return 0; } return DefWindowProcW(h, m, w, l); }
static DWORD WINAPI ui(void* ready)
{
	SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); SetThreadDpiHostingBehavior(DPI_HOSTING_BEHAVIOR_MIXED);
	WNDCLASSEXW c{sizeof c}; c.lpfnWndProc = proc; c.lpszClassName = L"T"; RegisterClassExW(&c);
	control = CreateWindowExW(0, L"T", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr);
	if (gShow) parentWindow = CreateWindowExW(WS_EX_NOACTIVATE, L"T", L"LogicBridge: Plug-in-Test", WS_CAPTION | WS_CLIPCHILDREN, 80, 80, 1000, 700, nullptr, nullptr, nullptr, nullptr);
	SetEvent((HANDLE) ready); MSG m; while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); } return 0;
}
static void shot(HWND h, const std::string& file)
{
	RECT r; GetWindowRect(h, &r); const int w = r.right - r.left, ht = r.bottom - r.top;
	HDC screen = GetDC(nullptr), dc = CreateCompatibleDC(screen); BITMAPINFO bi{}; bi.bmiHeader = {sizeof(BITMAPINFOHEADER), w, -ht, 1, 32, BI_RGB}; void* bits = nullptr; HBITMAP b = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0); SelectObject(dc, b);
	PrintWindow(h, dc, 2 /* PW_RENDERFULLCONTENT */); GdiFlush();
	BITMAPFILEHEADER f{}; f.bfType = 0x4D42; f.bfOffBits = sizeof f + sizeof bi.bmiHeader; f.bfSize = f.bfOffBits + w * ht * 4;
	if (FILE* o = _wfopen(Wide(file.c_str()).c_str(), L"wb")) { fwrite(&f, sizeof f, 1, o); fwrite(&bi.bmiHeader, sizeof bi.bmiHeader, 1, o); fwrite(bits, 4, w * ht, o); fclose(o); }
	DeleteDC(dc); DeleteObject(b); ReleaseDC(nullptr, screen);
}
static std::vector<float> run(Instance* g, const std::vector<float>& in, int from, int frames, bool paced)
{
	static std::vector<float> out; out.assign(frames * 2, 0); static std::int64_t clock = 0;
	std::vector<float> a(512), b(512), c(512), d(512); float *ins[2] = {a.data(), b.data()}, *outs[2] = {c.data(), d.data()}; std::int32_t two = 2;
	LARGE_INTEGER q, f; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&q);
	for (int at = 0; at + 512 <= frames; at += 512) {
		for (int k = 0; k < 512; k++) { a[k] = in[2 * (from + at + k)]; b[k] = in[2 * (from + at + k) + 1]; }
		Transport t{}; t.rate = 48000; t.tempo = 120; t.samples = clock; t.beat = clock / 24000.0; t.playing = 1; t.numerator = t.denominator = 4; clock += 512;
		Process p{}; p.frames = 512; p.in_busses = p.out_busses = 1; p.in_channels = p.out_channels = &two; p.in = ins; p.out = outs; p.transport = &t;
		if (Run(g, &p) != 0) { std::printf("process failed at %d\n", at); break; }
		for (int k = 0; k < 512; k++) { out[2 * (at + k)] = c[k]; out[2 * (at + k) + 1] = d[k]; }
		if (paced) for (;;) { LARGE_INTEGER n; QueryPerformanceCounter(&n); if ((n.QuadPart - q.QuadPart) * 48000.0 / f.QuadPart >= at) break; Sleep(1); }
	}
	return out;
}
static void save(const std::string& file, const std::vector<float>& v) { if (FILE* o = _wfopen(Wide(file.c_str()).c_str(), L"wb")) { fwrite(v.data(), 4, v.size(), o); fclose(o); } }
int main(int argc, char** argv)
{
	SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); // (threads of the plug-in start with it, as in the host)

	if (argc < 4) return 2;
	SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); const std::string to = argv[2]; const int seconds = std::atoi(argv[3]); gShow = seconds > 0;
	HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr); CreateThread(nullptr, 0, ui, ready, 0, &uiThread); WaitForSingleObject(ready, INFINITE);
	Runner() = [](void (*f)(void*), void* p) { if (GetCurrentThreadId() == uiThread) { f(p); return; } Call c{f, p}; SendMessageW(control, WM_APP, 0, (LPARAM) &c); };
	ParentWindow() = [](std::uint64_t, int* top) { *top = 0; return parentWindow; };
	int which = -1; Entry e; for (int i = 0, n = Count(); i < n; i++) { EntryAt(i, &e); if (!strcmp(e.name, argv[1])) which = i; } if (which < 0) { std::printf("not installed\n"); return 1; }
	Instance* g = Open(which); if (!g) { std::printf("does not open\n"); return 1; }
	std::int32_t in[1] = {2}, out[1] = {2}; std::printf("arrange %d (%d in, %d out)\n", Arrange(g, in, 1, out, 1), in[0], out[0]);
	std::printf("activate %d latency %d\n", Activate(g, 1, 48000, 512, 0), Latency(g));
	for (int k = 0; k < ParamCount(g); k++) { Param p; ParamAt(g, k, &p); char t[128] = ""; const double v = ParamGet(g, p.id); ParamText(g, p.id, v, t, 128); std::printf("param %u \"%s\" %s steps %d now %.4f = %s\n", p.id, p.title, p.units, p.steps, v, t); }
	// pink noise with two strong resonances and a slow tremolo: something an equaliser has work with
	const int frames = 480000; std::vector<float> x(2 * (frames + 48000)); unsigned seed = 7; double s[2][3] = {};
	for (int k = 0; k < frames + 48000; k++) for (int c = 0; c < 2; c++) { seed = seed * 1664525 + 1013904223; double w = (seed >> 8) / 8388608.0 - 1; s[c][0] = 0.99765 * s[c][0] + w * 0.0990460; s[c][1] = 0.963 * s[c][1] + w * 0.2965164; s[c][2] = 0.57 * s[c][2] + w * 1.0526913;
		const double t = k / 48000.0, env = 0.7 + 0.3 * std::sin(6.283 * 2 * t); x[2 * k + c] = (float) (0.05 * (s[c][0] + s[c][1] + s[c][2] + w * 0.1848) * env + 0.12 * std::sin(6.283185 * 320 * t) + 0.10 * std::sin(6.283185 * 3100 * t)); }
	if (gShow) { std::int32_t w = 0, h = 0, r = 0; const char* forced = std::getenv("LB_TRY_SCALE"); const double scale = forced ? std::atof(forced) : GetDpiForWindow(parentWindow) / 96.0; const int o = EditorOpen(g, 1, 0, 0, scale, &w, &h, &r); std::printf("editor %d %dx%d resizable %d scale %.2f\n", o, w, h, r, scale);
		RunOnUi([&] { RECT a{0, 0, w, h}; AdjustWindowRectExForDpi(&a, WS_CAPTION, FALSE, 0, GetDpiForWindow(parentWindow)); SetWindowPos(parentWindow, nullptr, 0, 0, a.right - a.left, a.bottom - a.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE); ShowWindow(parentWindow, SW_SHOWNOACTIVATE); }); }
	run(g, x, 0, 48128, false); save(to + "\\in.f32", std::vector<float>(x.begin() + 96000, x.end())); save(to + "\\out0.f32", run(g, x, 48000, frames - 512, false));
	for (int a = 4; a < argc; a++) { char name[128]; double v; if (sscanf_s(argv[a], "%127[^=]=%lf", name, 128u, &v) != 2) continue; for (int k = 0; k < ParamCount(g); k++) { Param p; ParamAt(g, k, &p); if (!strcmp(p.title, name)) { ParamSet(g, p.id, v, 0); char t[128] = ""; ParamText(g, p.id, v, t, 128); std::printf("set \"%s\" to %.3f = %s\n", name, v, t); } } }
	run(g, x, 0, 48128, false); save(to + "\\out1.f32", run(g, x, 48000, frames - 512, false));
	if (gShow) { run(g, x, 0, seconds * 48000 < frames ? seconds * 48000 : frames, true); std::printf("latency now %d\n", Latency(g)); Note n; while (NextNote(g, &n)) if (n.kind == kNoteResize || n.kind == kNoteRestart) std::printf("note %d: %d %d\n", n.kind, n.a, n.b);
		RunOnUi([&] { ViewRect v{}; if (g->view) g->view->getSize(&v); std::printf("getSize now %dx%d\n", v.right - v.left, v.bottom - v.top); EnumChildWindows(parentWindow, [](HWND h, LPARAM) -> BOOL { RECT r; GetWindowRect(h, &r); wchar_t c[64]; GetClassNameW(h, c, 64); std::printf("  child %ls %ldx%ld at %ld,%ld dpi %u awareness %d\n", c, r.right - r.left, r.bottom - r.top, r.left, r.top, GetDpiForWindow(h), GetAwarenessFromDpiAwarenessContext(GetWindowDpiAwarenessContext(h))); return TRUE; }, 0); });
		RunOnUi([&] { shot(parentWindow, to + "\\shot.bmp"); }); EditorClose(g); }
	Close(g); std::printf("done\n"); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), 0);
}
