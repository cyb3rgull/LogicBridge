// LogicBridge test plug-ins (VST 3, built with MSVC): "LB Test Gain" (effect: gain, mode with 3 steps, a meter as output parameter) and
// "LB Test Synth" (sines, pitch bend through IMidiMapping). Component and controller are separate objects for the gain (connected, state
// handed over) and one object for the synth. The editor is a plain window with one slider.
#define NOMINMAX
#include <windows.h>
#include <windowsx.h>
#include <atomic>
#include <cmath>
#include <cstdio>
#include "../lb_vst3_abi.hpp"
using namespace lbv3;
static HINSTANCE gInstance;
static const Id kGain(0x4C425465, 0x73744761, 0x696E0000, 0x00000001), kGainController(0x4C425465, 0x73744761, 0x696E0000, 0x00000002), kSynth(0x4C425465, 0x73745379, 0x6E746800, 0x00000001);
static void put(char16* to, const wchar_t* s) { int i = 0; for (; s[i] && i < 127; i++) to[i] = s[i]; to[i] = 0; }

struct Editor : IPlugView {
	std::atomic<uint32> refs{1}; IEditController* c; IComponentHandler* h; ParamID id; IPlugFrame* frame = nullptr; HWND window = nullptr; float scale = 1; int w = 400, ht = 200; bool dragging = false;
	Editor(IEditController* c_, IComponentHandler* h_, ParamID i) : c(c_), h(h_), id(i) { c->addRef(); if (h) h->addRef(); }
	struct Scale : IPlugViewContentScaleSupport { Editor* e; tresult queryInterface(const char* i, void** o) override { return e->queryInterface(i, o); } uint32 addRef() override { return e->addRef(); } uint32 release() override { return e->release(); }
		tresult setContentScaleFactor(float f) override { e->scale = f; return kOk; } } scaling;
	tresult queryInterface(const char* i, void** o) override
	{
		if (FUnknown::iid.is(i) || iid.is(i)) *o = this; else if (IPlugViewContentScaleSupport::iid.is(i)) { scaling.e = this; *o = &scaling; } else { *o = nullptr; return kNoInterface; }
		addRef(); return kOk;
	}
	uint32 addRef() override { return ++refs; }
	uint32 release() override { uint32 n = --refs; if (!n) { c->release(); if (h) h->release(); delete this; } return n; }
	tresult isPlatformTypeSupported(const char* t) override { return strcmp(t, "HWND") == 0 ? kOk : kFalse; }
	// Tests: a file cmd.txt beside the plug-in with lines "<message> <x> <y>" or "<message> <key> <lp>", posted to this window.
	void play(HWND x)
	{
		wchar_t f[MAX_PATH]; GetModuleFileNameW(gInstance, f, MAX_PATH); *wcsrchr(f, L'\\') = 0; wcscat_s(f, L"\\cmd.txt");
		FILE* in = nullptr; if (_wfopen_s(&in, f, L"r") || !in) return;
		unsigned m; int a, b; while (fscanf_s(in, "%u %d %d", &m, &a, &b) == 3) { if (m >= WM_MOUSEFIRST && m <= WM_MOUSELAST) PostMessageW(x, m, 0, MAKELPARAM(a, b)); else PostMessageW(x, m, a, b); }
		fclose(in); DeleteFileW(f);
	}
	static LRESULT CALLBACK proc(HWND x, UINT m, WPARAM wp, LPARAM lp)
	{
		auto* e = reinterpret_cast<Editor*>(GetWindowLongPtrW(x, GWLP_USERDATA));
		if (m == WM_CREATE) { SetWindowLongPtrW(x, GWLP_USERDATA, (LONG_PTR) ((CREATESTRUCTW*) lp)->lpCreateParams); SetTimer(x, 1, 50, nullptr); return 0; }
		if (!e) return DefWindowProcW(x, m, wp, lp);
		RECT r; GetClientRect(x, &r);
		auto set = [&](int px) { double v = (std::max)(0.0, (std::min)(1.0, (px - 20.0) / (r.right - 40.0))); e->c->setParamNormalized(e->id, v); if (e->h) e->h->performEdit(e->id, v); InvalidateRect(x, nullptr, FALSE); };
		switch (m) {
		case WM_TIMER: InvalidateRect(x, nullptr, FALSE); if (wp == 1) e->play(x); return 0;
		case WM_SETFOCUS: case WM_KILLFOCUS: fprintf(stderr, "LB_TESTPLUG %s\n", m == WM_SETFOCUS ? "focus" : "blur"); return 0;
		case WM_KEYDOWN: case WM_KEYUP: fprintf(stderr, "LB_TESTPLUG key %d %s\n", (int) wp, m == WM_KEYDOWN ? "down" : "up"); if (wp == VK_SPACE) PostMessageW(GetParent(x), m, wp, lp); return 0; // (as JUCE does with keys it has no use for)
		case WM_LBUTTONDOWN: SetCapture(x); SetFocus(x); e->dragging = true; if (e->h) e->h->beginEdit(e->id); set(GET_X_LPARAM(lp)); return 0;
		case WM_MOUSEMOVE: if (e->dragging) set(GET_X_LPARAM(lp)); return 0;
		case WM_LBUTTONUP: if (e->dragging) { e->dragging = false; ReleaseCapture(); if (e->h) e->h->endEdit(e->id); } return 0;
		case WM_RBUTTONDOWN: { ViewRect s{0, 0, e->w == (int) (400 * e->scale) ? (int) (520 * e->scale) : (int) (400 * e->scale), (int) (200 * e->scale)}; if (e->frame) e->frame->resizeView(e, &s); return 0; }
		case WM_CHAR: { wchar_t t[64]; swprintf(t, 64, L"LBTEST char %d\n", (int) wp); OutputDebugStringW(t); fprintf(stderr, "LB_TESTPLUG char %d\n", (int) wp); return 0; }
		case WM_PAINT: {
			PAINTSTRUCT ps; HDC dc = BeginPaint(x, &ps);
			HBRUSH back = CreateSolidBrush(RGB(30, 60, 90)), bar = CreateSolidBrush(RGB(240, 180, 40)); FillRect(dc, &r, back);
			double v = e->c->getParamNormalized(e->id); RECT b{20, r.bottom / 2 - 15, (LONG) (20 + v * (r.right - 40)), r.bottom / 2 + 15}; FillRect(dc, &b, bar);
			SetBkMode(dc, TRANSPARENT); SetTextColor(dc, RGB(255, 255, 255)); wchar_t t[128]; swprintf(t, 128, L"LogicBridge test plug-in  %.3f  scale %.2f", v, e->scale); TextOutW(dc, 20, 20, t, (int) wcslen(t));
			DeleteObject(back); DeleteObject(bar); EndPaint(x, &ps); return 0; }
		}
		return DefWindowProcW(x, m, wp, lp);
	}
	tresult attached(void* parent, const char*) override
	{
		static ATOM cls = [] { WNDCLASSEXW c{sizeof c}; c.lpfnWndProc = proc; c.hInstance = gInstance; c.lpszClassName = L"LBTestPlugin"; c.hCursor = LoadCursorW(nullptr, IDC_HAND); return RegisterClassExW(&c); }(); (void) cls;
		window = CreateWindowExW(0, L"LBTestPlugin", L"", WS_CHILD | WS_VISIBLE, 0, 0, w, ht, (HWND) parent, nullptr, gInstance, this);
		return window ? kOk : kFalse;
	}
	tresult removed() override { DestroyWindow(window); window = nullptr; return kOk; }
	tresult onWheel(float) override { return kFalse; } tresult onKeyDown(char16, int16, int16) override { return kFalse; } tresult onKeyUp(char16, int16, int16) override { return kFalse; }
	tresult getSize(ViewRect* s) override { if (!window) { w = (int) (400 * scale); ht = (int) (200 * scale); } *s = {0, 0, w, ht}; return kOk; }
	tresult onSize(ViewRect* s) override { w = s->right - s->left; ht = s->bottom - s->top; if (window) MoveWindow(window, 0, 0, w, ht, TRUE); return kOk; }
	tresult onFocus(TBool) override { return kOk; } tresult setFrame(IPlugFrame* f) override { frame = f; return kOk; }
	tresult canResize() override { return kOk; }
	tresult checkSizeConstraint(ViewRect* r) override { if (r->right - r->left < 200) r->right = r->left + 200; if (r->bottom - r->top < 100) r->bottom = r->top + 100; return kOk; }
};
// What copy protection does: exceptions it handles itself, in the program's thread and in one of its own.
static int handled() { int n = 0; __try { *(volatile int*) 8 = 1; } __except (1) { ++n; } __try { __debugbreak(); } __except (1) { ++n; } __try { RaiseException(0xC000001D, 0, 0, nullptr); } __except (1) { ++n; } return n; }
static DWORD WINAPI handledThread(void* p) { *(int*) p = handled(); return 0; }
static void protection() { int a = handled(), b = 0; HANDLE t = CreateThread(nullptr, 0, handledThread, &b, 0, nullptr); WaitForSingleObject(t, 5000); CloseHandle(t); fprintf(stderr, "LB_TESTPLUG exceptions handled %d and %d\n", a, b); }
struct Values { std::atomic<double> gain{0.5}, mode{0}, meter{0}; };
static tresult save(IBStream* s, double a, double b) { double v[2] = {a, b}; int32 n; return s->write(v, 16, &n); }
static bool load(IBStream* s, double* v) { int32 n = 0; return s->read(v, 16, &n) == kOk && n == 16; }

struct Controller : IEditController, IConnectionPoint, IMidiMapping {
	std::atomic<uint32> refs{1}; Values v; IComponentHandler* handler = nullptr; bool synth; int messages = 0;
	Controller(bool s) : synth(s) {}
	virtual ~Controller() = default;
	tresult queryInterface(const char* i, void** o) override
	{
		if (FUnknown::iid.is(i) || IPluginBase::iid.is(i) || IEditController::iid.is(i)) *o = static_cast<IEditController*>(this); else if (IConnectionPoint::iid.is(i) && !synth) *o = static_cast<IConnectionPoint*>(this);
		else if (IMidiMapping::iid.is(i) && synth) *o = static_cast<IMidiMapping*>(this); else { *o = nullptr; return kNoInterface; }
		addRef(); return kOk;
	}
	uint32 addRef() override { return ++refs; } uint32 release() override { uint32 n = --refs; if (!n) delete this; return n; }
	tresult initialize(FUnknown*) override { return kOk; } tresult terminate() override { return kOk; }
	tresult setComponentState(IBStream* s) override { double x[2]; if (!load(s, x)) return kFalse; v.gain = x[0]; v.mode = x[1]; return kOk; }
	tresult setState(IBStream*) override { return kOk; } tresult getState(IBStream*) override { return kOk; }
	int32 getParameterCount() override { return 3; }
	tresult getParameterInfo(int32 i, ParameterInfo& p) override
	{
		if (i < 0 || i > 2) return kInvalidArgument;
		p = ParameterInfo{}; p.id = 100 + i;
		if (i == 0) { put(p.title, synth ? L"Volume" : L"Gain"); put(p.units, L"dB"); p.defaultNormalizedValue = 0.5; p.flags = kCanAutomate; }
		if (i == 1) { put(p.title, synth ? L"Bend" : L"Mode"); p.stepCount = synth ? 0 : 2; p.defaultNormalizedValue = synth ? 0.5 : 0; p.flags = kCanAutomate | (synth ? 0 : kIsList); }
		if (i == 2) { put(p.title, L"Meter"); p.flags = kIsReadOnly; }
		return kOk;
	}
	tresult getParamStringByValue(ParamID id, double x, char16* s) override
	{
		wchar_t t[64];
		if (id == 100) swprintf(t, 64, L"%.1f", 40 * x - 20); else if (id == 101 && !synth) { static const wchar_t* n[] = {L"Normal", L"Invert", L"Mute"}; wcscpy_s(t, n[(std::min)(2, (int) (x * 3))]); } else swprintf(t, 64, L"%.2f", x);
		put(s, t); return kOk;
	}
	tresult getParamValueByString(ParamID id, char16* s, double& x) override { double d = _wtof((wchar_t*) s); x = id == 100 ? (d + 20) / 40 : d; return kOk; }
	double normalizedParamToPlain(ParamID id, double x) override { return id == 100 ? 40 * x - 20 : x; } double plainParamToNormalized(ParamID id, double x) override { return id == 100 ? (x + 20) / 40 : x; }
	std::atomic<double>& at(ParamID id) { return id == 100 ? v.gain : id == 101 ? v.mode : v.meter; }
	double getParamNormalized(ParamID id) override { return at(id); } tresult setParamNormalized(ParamID id, double x) override { at(id) = x; return kOk; }
	tresult setComponentHandler(IComponentHandler* h) override { if (h) h->addRef(); if (handler) handler->release(); handler = h; return kOk; }
	IPlugView* createView(const char* n) override { return strcmp(n, "editor") ? nullptr : new Editor(this, handler, 100); }
	tresult connect(IConnectionPoint*) override { return kOk; } tresult disconnect(IConnectionPoint*) override { return kOk; }
	tresult notify(IMessage* m) override { if (strcmp(m->getMessageID(), "hello") == 0) { int64 x = 0; m->getAttributes()->getInt("n", x); messages += (int) x; } return kOk; }
	tresult getMidiControllerAssignment(int32 bus, int16, int16 k, ParamID& id) override { if (bus || k != kPitchBend) return kFalse; id = 101; return kOk; }
};

struct Component : IComponent, IAudioProcessor, IConnectionPoint {
	std::atomic<uint32> refs{1}; bool synth; Values v; double rate = 44100; FUnknown* host = nullptr; IConnectionPoint* other = nullptr; SpeakerArrangement in = 3, out = 3; bool active = false;
	Controller* own = nullptr; struct Voice { int note = -1; double phase = 0, level = 0; bool on = false; } voices[16];
	Component(bool s) : synth(s) { if (s) { own = new Controller(true); v.mode = own->v.mode = 0.5; } }
	virtual ~Component() { if (own) own->release(); if (host) host->release(); }
	tresult queryInterface(const char* i, void** o) override
	{
		if (FUnknown::iid.is(i) || IPluginBase::iid.is(i) || IComponent::iid.is(i)) *o = static_cast<IComponent*>(this); else if (IAudioProcessor::iid.is(i)) *o = static_cast<IAudioProcessor*>(this);
		else if (IConnectionPoint::iid.is(i) && !synth) *o = static_cast<IConnectionPoint*>(this); else if (own && (IEditController::iid.is(i) || IMidiMapping::iid.is(i))) return own->queryInterface(i, o); else { *o = nullptr; return kNoInterface; }
		addRef(); return kOk;
	}
	uint32 addRef() override { return ++refs; } uint32 release() override { uint32 n = --refs; if (!n) delete this; return n; }
	tresult initialize(FUnknown* h) override { host = h; h->addRef(); protection(); return kOk; } tresult terminate() override { if (host) { host->release(); host = nullptr; } return kOk; }
	tresult getControllerClassId(char* c) override { if (synth) return kNotImplemented; memcpy(c, kGainController.bytes, 16); return kOk; }
	tresult setIoMode(int32) override { return kNotImplemented; }
	int32 getBusCount(int32 t, int32 d) override { return t == kAudio ? (d == kInput && synth ? 0 : 1) : (d == kInput && synth ? 1 : 0); }
	static int count(SpeakerArrangement a) { int n = 0; for (; a; a &= a - 1) n++; return n; }
	tresult getBusInfo(int32 t, int32 d, int32 i, BusInfo& b) override { if (i || !getBusCount(t, d)) return kInvalidArgument; b = {t, d, t == kEvent ? 16 : count(d ? out : in), {}, kMain, 1}; put(b.name, t == kEvent ? L"Notes" : d ? L"Out" : L"In"); return kOk; }
	tresult getRoutingInfo(RoutingInfo&, RoutingInfo&) override { return kNotImplemented; } tresult activateBus(int32, int32, int32, TBool) override { return kOk; }
	tresult setActive(TBool a) override
	{
		active = a;
		if (a && other && host) { IHostApplication* app; if (host->queryInterface(IHostApplication::iid, (void**) &app) == kOk) { IMessage* m = nullptr; char c[16], i[16]; memcpy(c, IMessage::iid.bytes, 16); memcpy(i, c, 16);
			if (app->createInstance(c, i, (void**) &m) == kOk && m) { m->setMessageID("hello"); m->getAttributes()->setInt("n", 1); other->notify(m); m->release(); } app->release(); } }
		return kOk;
	}
	tresult setState(IBStream* s) override { double x[2]; if (!load(s, x)) return kFalse; v.gain = x[0]; v.mode = x[1]; return kOk; } tresult getState(IBStream* s) override { return save(s, v.gain, v.mode); }
	tresult setBusArrangements(SpeakerArrangement* i, int32 ni, SpeakerArrangement* o, int32 no) override { if (no != 1 || ni != (synth ? 0 : 1) || (count(o[0]) != 1 && count(o[0]) != 2) || (ni && i[0] != o[0])) return kFalse; out = o[0]; if (ni) in = i[0]; return kOk; }
	tresult getBusArrangement(int32 d, int32 i, SpeakerArrangement& a) override { if (i) return kInvalidArgument; a = d ? out : in; return kOk; }
	tresult canProcessSampleSize(int32 s) override { return s == 0 ? kOk : kFalse; } uint32 getLatencySamples() override { return synth ? 0 : 7; }
	tresult setupProcessing(ProcessSetup& s) override { rate = s.sampleRate; return kOk; } tresult setProcessing(TBool) override { return kNotImplemented; } uint32 getTailSamples() override { return 0; }
	tresult process(ProcessData& d) override
	{
		if (!active) return kFalse;
		if (std::fabs(v.mode - 0.777) < 1e-5) *(volatile int*) 16 = 1; // (a crash)
		if (d.inputParameterChanges) for (int32 i = 0; i < d.inputParameterChanges->getParameterCount(); i++) { auto* q = d.inputParameterChanges->getParameterData(i); int32 o; double x; if (q->getPointCount() && q->getPoint(q->getPointCount() - 1, o, x) == kOk) (q->getParameterId() == 100 ? v.gain : v.mode) = x; }
		if (d.numSamples == 0 || d.numOutputs == 0) return kOk;
		const double g = std::pow(10.0, (40 * v.gain - 20) / 20); float peak = 0; AudioBusBuffers& o = d.outputs[0];
		if (synth) {
			for (int c = 0; c < o.numChannels; c++) memset(o.channels[c], 0, d.numSamples * sizeof(float));
			int32 next = 0, n = d.inputEvents ? d.inputEvents->getEventCount() : 0;
			for (int32 s = 0; s < d.numSamples; s++) {
				Event e; while (next < n && d.inputEvents->getEvent(next, e) == kOk && e.sampleOffset <= s) { ++next;
					if (e.type == kNoteOn) { for (auto& x : voices) if (!x.on && x.level < 1e-4) { x = {e.noteOn.pitch, 0, e.noteOn.velocity, true}; break; } } else if (e.type == kNoteOff) for (auto& x : voices) if (x.note == e.noteOff.pitch) x.on = false; }
				double sum = 0; for (auto& x : voices) if (x.level > 1e-4) { sum += 0.2 * x.level * std::sin(x.phase); x.phase += 6.283185307179586 * 440 * std::pow(2.0, (x.note - 69 + (v.mode - 0.5) * 4) / 12) / rate; if (!x.on) x.level *= 0.999; }
				for (int c = 0; c < o.numChannels; c++) o.channels[c][s] = (float) (sum * g);
				peak = (std::max)(peak, (float) std::fabs(sum * g));
			}
		} else {
			const int mode = (std::min)(2, (int) (v.mode * 3)); const double f = mode == 2 ? 0 : mode == 1 ? -g : g;
			for (int c = 0; c < o.numChannels; c++) for (int32 s = 0; s < d.numSamples; s++) { o.channels[c][s] = (float) (f * d.inputs[0].channels[c][s]); peak = (std::max)(peak, std::fabs(o.channels[c][s])); }
		}
		// Once every 200 blocks with something to hear: what went through (for the tests in the real program).
		{ static thread_local int blocks = 0; static thread_local float most = 0; most = (std::max)(most, peak); if (++blocks % 200 == 0) { if (most > 0) fprintf(stderr, "LB_TESTPLUG %s blocks %d of %d, %d channels, gain %.3f, peak %.4f, tempo %.1f at %.2f\n", synth ? "synth" : "gain", blocks, (int) d.numSamples, (int) o.numChannels, v.gain.load(), most, d.processContext ? d.processContext->tempo : 0, d.processContext ? d.processContext->projectTimeMusic : 0); most = 0; } }
		o.silenceFlags = peak == 0 ? (1ull << o.numChannels) - 1 : 0;
		if (d.outputParameterChanges) { int32 i; ParamID id = 102; if (auto* q = d.outputParameterChanges->addParameterData(id, i)) q->addPoint(0, (std::min)(1.0f, peak), i); }
		return kOk;
	}
	tresult connect(IConnectionPoint* o) override { other = o; return kOk; } tresult disconnect(IConnectionPoint*) override { other = nullptr; return kOk; } tresult notify(IMessage*) override { return kOk; }
};

struct Factory : IPluginFactory2 {
	tresult queryInterface(const char* i, void** o) override { if (FUnknown::iid.is(i) || IPluginFactory::iid.is(i) || IPluginFactory2::iid.is(i)) { *o = this; return kOk; } *o = nullptr; return kNoInterface; }
	uint32 addRef() override { return 1; } uint32 release() override { return 1; }
	tresult getFactoryInfo(PFactoryInfo* f) override { *f = {"LogicBridge", "", "", 0}; return kOk; } int32 countClasses() override { return 3; }
	tresult getClassInfo2(int32 i, PClassInfo2* c) override
	{
		if (i < 0 || i > 2) return kInvalidArgument;
		*c = PClassInfo2{}; memcpy(c->cid, i == 0 ? kGain.bytes : i == 1 ? kGainController.bytes : kSynth.bytes, 16); c->cardinality = 0x7FFFFFFF;
		strcpy_s(c->category, i == 1 ? "Component Controller Class" : "Audio Module Class"); strcpy_s(c->name, i == 0 ? "LB Test Gain" : i == 1 ? "LB Test Gain Controller" : "LB Test Synth");
		strcpy_s(c->subCategories, i == 2 ? "Instrument|Synth" : "Fx|Tools"); strcpy_s(c->version, "1.2.3"); strcpy_s(c->sdkVersion, "VST 3.7"); return kOk;
	}
	tresult getClassInfo(int32 i, PClassInfo* c) override { PClassInfo2 t; tresult r = getClassInfo2(i, &t); if (r == kOk) memcpy(c, &t, sizeof *c); return r; }
	tresult createInstance(const char* cid, const char* id, void** o) override
	{
		*o = nullptr; FUnknown* u = kGain.is(cid) ? static_cast<IComponent*>(new Component(false)) : kSynth.is(cid) ? static_cast<IComponent*>(new Component(true)) : kGainController.is(cid) ? static_cast<FUnknown*>(static_cast<IEditController*>(new Controller(false))) : nullptr;
		if (!u) return kInvalidArgument;
		tresult r = u->queryInterface(id, o); u->release(); return r;
	}
};
extern "C" __declspec(dllexport) IPluginFactory* __stdcall GetPluginFactory() { static Factory f; return &f; }
extern "C" __declspec(dllexport) bool InitDll() { return true; }
extern "C" __declspec(dllexport) bool ExitDll() { return true; }
BOOL WINAPI DllMain(HINSTANCE h, DWORD, LPVOID) { gInstance = h; return TRUE; }
