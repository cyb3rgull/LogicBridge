// Checks lb_vst3.hpp against the test plug-ins, called as the guest calls it (SysV). Runs on the background desktop.
#include "../lb_vst3.hpp"
using namespace lb_vst3;
static int bad, checks;
#define CHECK(c) do { ++checks; if (!(c)) { ++bad; std::printf("FAIL line %d: %s\n", __LINE__, #c); } } while (0)
static DWORD uiThread; static HWND control, parentWindow;
struct Call { void (*f)(void*); void* p; };
static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) { if (m == WM_APP) { auto* c = (Call*) l; c->f(c->p); return 0; } return DefWindowProcW(h, m, w, l); }
static DWORD WINAPI ui(void* ready)
{
	SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); SetThreadDpiHostingBehavior(DPI_HOSTING_BEHAVIOR_MIXED);
	WNDCLASSEXW c{sizeof c}; c.lpfnWndProc = proc; c.lpszClassName = L"T"; RegisterClassExW(&c);
	control = CreateWindowExW(0, L"T", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr);
	parentWindow = CreateWindowExW(0, L"T", L"plug-in", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN | WS_VISIBLE, 50, 50, 900, 600, nullptr, nullptr, nullptr, nullptr);
	SetEvent((HANDLE) ready); MSG m; while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); } return 0;
}
static bool wait(Instance* i, int kind, Note& n, int ms = 1000) { for (int t = 0; t < ms; t += 10) { while (NextNote(i, &n)) if (n.kind == kind) return true; Sleep(10); } return false; }
int main()
{
	SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
	HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr); CreateThread(nullptr, 0, ui, ready, 0, &uiThread); WaitForSingleObject(ready, INFINITE);
	Runner() = [](void (*f)(void*), void* p) { if (GetCurrentThreadId() == uiThread) { f(p); return; } Call c{f, p}; SendMessageW(control, WM_APP, 0, (LPARAM) &c); };
	ParentWindow() = [](std::uint64_t, int* top) { *top = 30; return parentWindow; };
	const ULONGLONG t0 = GetTickCount64(); const int n = Count(); std::printf("scan %llu ms, %d classes\n", GetTickCount64() - t0, n);
	int gain = -1, synth = -1; Entry e;
	for (int i = 0; i < n; i++) { EntryAt(i, &e); std::printf("  %s | %s | %s | %s | %d | %s\n", e.cid, e.vendor, e.name, e.version, e.instrument, e.categories); if (!strcmp(e.name, "LB Test Gain")) gain = i; if (!strcmp(e.name, "LB Test Synth")) synth = i; }
	CHECK(n == 2 && gain >= 0 && synth >= 0); if (gain < 0 || synth < 0) return 1;
	EntryAt(synth, &e); CHECK(e.instrument == 1 && !strcmp(e.vendor, "LogicBridge") && !strcmp(e.version, "1.2.3"));
	CHECK(Validate(gain) == 0 && Validate(synth) == 0);
	Instance* g = Open(gain); CHECK(g != nullptr); Instance* s = Open(synth); CHECK(s != nullptr); if (!g || !s) return 1;
	CHECK(BusCount(g, 0, 0) == 1 && BusCount(g, 0, 1) == 1 && BusCount(s, 0, 0) == 0 && BusCount(s, 1, 0) == 1);
	Bus b; CHECK(BusAt(g, 0, 1, 0, &b) == 0 && b.channels == 2 && !strcmp(b.name, "Out"));
	std::int32_t in = 1, out = 1; CHECK(Arrange(g, &in, 1, &out, 1) == 0 && in == 1 && out == 1); in = 6; out = 6; CHECK(Arrange(g, &in, 1, &out, 1) == 1 && in == 1); in = out = 2; CHECK(Arrange(g, &in, 1, &out, 1) == 0 && out == 2);
	CHECK(ParamCount(g) == 3 && ParamCount(s) == 3); Param p; CHECK(ParamAt(g, 1, &p) == 0 && p.steps == 2 && !strcmp(p.title, "Mode")); char t[64]; CHECK(ParamText(g, 100, 0.5, t, 64) == 0 && !strcmp(t, "0.0")); CHECK(ParamText(g, 101, 1.0, t, 64) == 0 && !strcmp(t, "Mute"));
	double v; CHECK(ParamParse(g, 100, "10", &v) == 0 && std::fabs(v - 0.75) < 1e-9);
	CHECK(Activate(g, 1, 48000, 512, 0) == 0 && Activate(s, 1, 48000, 512, 0) == 0); CHECK(Latency(g) == 7);
	static float a[2][512], o[2][512]; for (int i = 0; i < 512; i++) { a[0][i] = std::sin(i * 0.1f); a[1][i] = -a[0][i]; }
	float *ip[2] = {a[0], a[1]}, *op[2] = {o[0], o[1]}; std::int32_t two = 2; Process pr{}; pr.frames = 512; pr.in_busses = pr.out_busses = 1; pr.in_channels = pr.out_channels = &two; pr.in = ip; pr.out = op;
	CHECK(Run(g, &pr) == 0 && std::fabs(o[0][100] - a[0][100]) < 1e-5 && o[1][7] == -o[0][7]);
	ParamSet(g, 100, 1.0, 0); CHECK(Run(g, &pr) == 0 && std::fabs(o[0][100] - 10 * a[0][100]) < 1e-3); Sleep(80); CHECK(std::fabs(ParamGet(g, 100) - 1.0) < 1e-12 && ParamGet(g, 102) > 0.9);
	Change c{101, 0, 1.0}; pr.changes = &c; pr.change_count = 1; CHECK(Run(g, &pr) == 0 && o[0][100] == 0 && pr.out_silence == 1); pr.change_count = 0;
	void* st; std::uint64_t size; CHECK(StateGet(g, &st, &size) == 0 && size > 16); c.value = 0; pr.change_count = 1; Run(g, &pr); pr.change_count = 0; CHECK(o[0][100] != 0); CHECK(StateSet(g, st, size) == 0); Run(g, &pr); CHECK(o[0][100] == 0); CHECK(ParamGet(g, 101) == 1.0); CHECK(StateSet(g, st, 8) == -1); Free(st);
	MidiEvent on{100, 0x90, 69, 127, 0}; pr.in_busses = 0; pr.midi = &on; pr.midi_count = 1; CHECK(Run(s, &pr) == 0 && o[0][99] == 0 && std::fabs(o[0][200]) > 1e-3); pr.midi_count = 0;
	int cross = 0; for (int k = 0; k < 94; k++) { Run(s, &pr); for (int i = 1; i < 512; i++) cross += o[0][i - 1] < 0 && o[0][i] >= 0; } std::printf("A4: %d crossings in 1.003 s\n", cross); CHECK(std::abs(cross - 441) <= 3);
	MidiEvent bend{0, 0xE0, 127, 127, 0}; pr.midi = &bend; pr.midi_count = 1; Run(s, &pr); pr.midi_count = 0; cross = 0; for (int k = 0; k < 94; k++) { Run(s, &pr); for (int i = 1; i < 512; i++) cross += o[0][i - 1] < 0 && o[0][i] >= 0; } std::printf("bent: %d\n", cross); CHECK(std::abs(cross - 495) <= 4);
	pr.frames = 1024; CHECK(Run(s, &pr) == -1); pr.frames = 512;
	std::int32_t w = 0, h = 0, r = 0; Note q; CHECK(EditorOpen(g, 1, 10, 20, 1.5, &w, &h, &r) == 0 && w == 600 && h == 300 && r == 1);
	HWND frame = FindWindowExW(parentWindow, nullptr, L"LogicBridgePlugIn", nullptr), inner = FindWindowExW(frame, nullptr, L"LBTestPlugin", nullptr); CHECK(frame && inner); RECT at; GetWindowRect(frame, &at); MapWindowPoints(nullptr, parentWindow, (POINT*) &at, 2); CHECK(at.left == 10 && at.top == 50);
	while (NextNote(g, &q)) {} SendMessageW(inner, WM_LBUTTONDOWN, 0, MAKELPARAM(300, 150)); SendMessageW(inner, WM_MOUSEMOVE, 0, MAKELPARAM(400, 150)); SendMessageW(inner, WM_LBUTTONUP, 0, MAKELPARAM(400, 150));
	CHECK(NextNote(g, &q) && q.kind == kNoteBegin && q.id == 100); CHECK(NextNote(g, &q) && q.kind == kNoteValue && std::fabs(q.value - 380.0 / 560) < 1e-6); CHECK(NextNote(g, &q) && q.kind == kNoteEnd); CHECK(!NextNote(g, &q));
	SendMessageW(inner, WM_RBUTTONDOWN, 0, 0); CHECK(wait(g, kNoteResize, q) && q.a == 780 && q.b == 300);
	w = 50; h = 50; CHECK(EditorPlace(g, 1, 5, 5, &w, &h, 1) == 0 && w == 200 && h == 100); CHECK(IsWindowVisible(frame)); w = h = 0; CHECK(EditorPlace(g, 1, 5, 5, &w, &h, 0) == 0 && !IsWindowVisible(frame) && w == 200);
	EditorClose(g); CHECK(!IsWindow(frame)); CHECK(EditorOpen(g, 1, 0, 0, 1, &w, &h, &r) == 0); Close(g); Close(s); CHECK(L().all.empty());
	CHECK(FindWindowExW(parentWindow, nullptr, L"LogicBridgePlugIn", nullptr) == nullptr);
	CHECK(Resolve("_lbv3_process") != 0 && Resolve("_lbv3_nothing") == 0);
	std::printf("checks %d failures %d\n", checks, bad); std::fflush(stdout); TerminateProcess(GetCurrentProcess(), bad ? 1 : 100);
}
