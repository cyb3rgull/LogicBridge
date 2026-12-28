// LogicBridge: files dragged from Windows (Explorer, desktop, other programs) into the windows of the guest (R552).
// Every window of the guest is a drop target of Windows. What happens over it goes into a list of steps; an event (a menu command with
// the handle kDropMark) wakes the guest, which takes the steps one by one (AppKit's Win32Display.m) and says what a drop would do there:
//   lbws_drop_next(step)        1 and the next step, 0: no more. phase: 1 enters, 2 over (also while the pointer rests), 3 leaves, 4 dropped,
//                               5 ended somewhere else after it left, 6 no drag: open these files (R555)
//                               serial: the number of the drag; it keeps it when it goes from one window to the next
//   lbws_drop_paths(out, size)  the files of the drag whose phase 1 (or 6) was taken last (guest paths, one per line); answers the bytes needed
//   lbws_drop_answer(serial, operation) 0: not here, else NSDragOperation bits
// Windows wants its answer at once, so it gets the guest's latest one (a few ms old); until the first one a drag of files counts as welcome.
// The files are only ever offered to be copied: the source must not delete anything afterwards.
#pragma once
#include <ole2.h>
#include <shlobj.h>
#include <shellapi.h>
namespace lb_drop {
#define LB_SYSV __attribute__((sysv_abi))
constexpr std::uint64_t kDropMark = 0x4C4244524F50ull; // "LBDROP"
struct Step { std::uint32_t phase, window, serial, files; double x, y; }; // x, y: points on the screen, y down
struct Held { Step step; std::string paths; };
struct Shared {
	std::mutex lock; std::deque<Held> steps; std::string paths; std::atomic<std::uint32_t> serial{0}, answered{0}, operation{0};
	std::string left; // (window thread) the files of the drag
	IDropTargetHelper* helper = nullptr; bool ole = false;
};
inline Shared& D() { static Shared s; return s; }
inline bool Trace() { static const bool on = std::getenv("LB_TRACE_DROP") != nullptr || std::getenv("LB_DROP_TEST") != nullptr; return on; }
inline bool& TestHeld() { static bool held = false; return held; } // the drag of a test: its button is "held"
// Exceptions that parts of Windows raise and handle themselves are no crash of the guest.
struct InWindows { bool was; InWindows() : was(lb_vst3::OfWindows()) { lb_vst3::OfWindows() = true; } ~InWindows() { lb_vst3::OfWindows() = was; } };

inline void Tell(std::uint32_t phase, lb_winsrv::Win* w, POINT at, std::string paths = {}, std::uint32_t files = 0)
{
	lb_winsrv::Event e{};
	if (w) {
		ScreenToClient(w->hwnd, &at);
		lb_winsrv::FillMouse(e, w, 0, MAKELPARAM(static_cast<WORD>(static_cast<short>(at.x)), static_cast<WORD>(static_cast<short>(at.y))), w->hwnd);
	}
	const double s = lb_winsrv::ScreenScale(0);
	Held h{{phase, w ? w->guest_id : 0, D().serial.load(), files, e.sx / s, e.sy / s}, std::move(paths)};
	{
		std::lock_guard l(D().lock);
		if (phase == 2 && !D().steps.empty() && D().steps.back().step.phase == 2) { D().steps.back() = std::move(h); return; } // (its event is under way)
		D().steps.push_back(std::move(h));
	}
	lb_winsrv::Event wake{}; wake.type = lb_winsrv::kEvMenuCommand; wake.window = w ? w->guest_id : 0; wake.flags = kDropMark; lb_winsrv::Push(wake);
}

// The guest's window for a point over this one: a window that lets clicks through (the tag with position and length beside the pointer) passes
// a drag on to the one below it, too.
inline lb_winsrv::Win* Goal(HWND h, POINTL at)
{
	auto* w = lb_winsrv::FindHwnd(h);
	if (!w || !(w->takes & 2u)) return w;
	for (HWND next = GetWindow(h, GW_HWNDNEXT); next; next = GetWindow(next, GW_HWNDNEXT)) {
		RECT r{}; if (!IsWindowVisible(next) || !GetWindowRect(next, &r) || !PtInRect(&r, POINT{at.x, at.y})) continue;
		auto* below = lb_winsrv::FindHwnd(next); if (!below) return nullptr; // (another program's)
		if (!(below->takes & 2u)) return below;
	}
	return nullptr;
}

// The drag left a window with the button held: it may come back, or go on to the next window. Once the button is up it is over.
inline UINT_PTR& Watch() { static UINT_PTR id = 0; return id; }
inline void Unwatch() { if (Watch()) { KillTimer(nullptr, Watch()); Watch() = 0; } }
inline bool ButtonHeld() { return TestHeld() || GetAsyncKeyState(VK_LBUTTON) < 0 || GetAsyncKeyState(VK_RBUTTON) < 0; }
inline void CALLBACK WatchTimer(HWND, UINT, UINT_PTR, DWORD) { if (!ButtonHeld()) { Unwatch(); D().left.clear(); Tell(5, nullptr, {}); } }

struct Target final : IDropTarget {
	std::atomic<ULONG> refs{1}; HWND hwnd; bool files = false;
	explicit Target(HWND h) : hwnd(h) {}
	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override
	{
		if (!out) return E_POINTER;
		if (id == IID_IUnknown || id == IID_IDropTarget) { *out = static_cast<IDropTarget*>(this); AddRef(); return S_OK; }
		*out = nullptr; return E_NOINTERFACE;
	}
	ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
	ULONG STDMETHODCALLTYPE Release() override { const ULONG n = --refs; if (!n) delete this; return n; }
	static DWORD Effect(DWORD allowed)
	{
		auto& d = D();
		if (d.answered == d.serial && d.operation == 0) return DROPEFFECT_NONE;
		return allowed & DROPEFFECT_COPY ? DROPEFFECT_COPY : allowed & DROPEFFECT_LINK;
	}
	static std::string Paths(IDataObject* data, std::uint32_t& count)
	{
		std::string r; count = 0; FORMATETC f{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL}; STGMEDIUM m{};
		if (!data || FAILED(data->GetData(&f, &m))) return r;
		if (auto* drop = static_cast<HDROP>(m.hGlobal)) {
			const UINT n = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
			for (UINT i = 0; i < n; ++i) {
				std::wstring p(DragQueryFileW(drop, i, nullptr, 0) + 1, L'\0'); p.resize(DragQueryFileW(drop, i, p.data(), static_cast<UINT>(p.size())));
				if (p.rfind(L"\\\\?\\", 0) == 0 && p.size() > 5 && p[5] == L':') p.erase(0, 4);
				if (!lb_filedlg::HasGuestPath(p)) continue; // (a share without a drive letter)
				if (!r.empty()) r += '\n'; r += DarlingGuestPathFromHost(p); ++count;
			}
		}
		ReleaseStgMedium(&m); return r;
	}
	HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD, POINTL at, DWORD* effect) override
	{
		InWindows in; if (!effect) return E_POINTER;
		auto* w = Goal(hwnd, at); std::uint32_t n = 0; std::string paths = w ? Paths(data, n) : std::string();
		files = n > 0; const DWORD allowed = *effect;
		if (files) {
			auto& d = D(); const bool same = Watch() != 0 && d.left == paths; Unwatch();
			if (!same) ++d.serial;
			d.answered = 0; d.left = paths;
			Tell(1, w, {at.x, at.y}, std::move(paths), n); *effect = Effect(allowed);
		} else *effect = DROPEFFECT_NONE;
		if (Trace()) { std::fprintf(stderr, "LB_DROP enter window %u files %u drag %u effect %lu\n", w ? w->guest_id : 0, n, D().serial.load(), *effect); std::fflush(stderr); }
		if (auto* h = D().helper) { POINT p{at.x, at.y}; h->DragEnter(hwnd, data, &p, *effect); }
		return S_OK;
	}
	HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL at, DWORD* effect) override
	{
		InWindows in; if (!effect) return E_POINTER;
		auto* w = Goal(hwnd, at); const DWORD allowed = *effect;
		if (files && w) { Tell(2, w, {at.x, at.y}); *effect = Effect(allowed); } else *effect = DROPEFFECT_NONE;
		if (auto* h = D().helper) { POINT p{at.x, at.y}; h->DragOver(&p, *effect); }
		return S_OK;
	}
	HRESULT STDMETHODCALLTYPE DragLeave() override
	{
		InWindows in; auto* w = lb_winsrv::FindHwnd(hwnd);
		if (files && w) Tell(3, w, {0, 0});
		if (files) { Unwatch(); Watch() = SetTimer(nullptr, 0, 40, WatchTimer); }
		files = false; if (auto* h = D().helper) h->DragLeave();
		if (Trace()) { std::fprintf(stderr, "LB_DROP leave\n"); std::fflush(stderr); }
		return S_OK;
	}
	HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD, POINTL at, DWORD* effect) override
	{
		InWindows in; if (!effect) return E_POINTER;
		auto* w = Goal(hwnd, at); const DWORD allowed = *effect; *effect = DROPEFFECT_NONE;
		if (files && w) {
			*effect = Effect(allowed); Tell(4, w, {at.x, at.y});
			SetForegroundWindow(GetAncestor(w->hwnd, GA_ROOT)); // what Logic asks or shows next is in front
		}
		D().left.clear(); files = false; if (auto* h = D().helper) { POINT p{at.x, at.y}; h->Drop(data, &p, *effect); }
		if (Trace()) { std::fprintf(stderr, "LB_DROP drop window %u effect %lu\n", w ? w->guest_id : 0, *effect); std::fflush(stderr); }
		return S_OK;
	}
};

inline std::unordered_map<HWND, Target*>& Targets() { static std::unordered_map<HWND, Target*> t; return t; } // (window thread only)
// LB_DROP_TEST=<guest path>, for tests only: lines written to that file are played on a window's drop target, with a data object of the
// shell, as OLE does it. "enter <window title> <x> <y> <guest path>[|<path>…]", "over <x> <y>", "leave" (the button stays down), "release", "drop <x> <y>"
// (client pixels), fields separated by tabs. "menu <window title> <menu> … <item>": the item of the window's native menu bar is chosen.
inline void CALLBACK TestTimer(HWND, UINT, UINT_PTR, DWORD)
{
	static IDropTarget* target = nullptr; static IDataObject* object = nullptr; static HWND over = nullptr; static bool busy = false;
	const auto file = Utf8Path(std::getenv("LB_DROP_TEST")); if (busy) return;
	std::FILE* f = _wfopen(file.c_str(), L"rb"); if (!f) return;
	std::string text; char part[4096]; for (std::size_t n; (n = std::fread(part, 1, sizeof part, f)) > 0;) text.append(part, n);
	std::fclose(f); DeleteFileW(file.c_str()); busy = true;
	auto split = [](const std::string& s, char by) { std::vector<std::string> r; for (std::size_t at = 0;;) { const auto e = s.find(by, at); r.push_back(s.substr(at, e == std::string::npos ? e : e - at)); if (e == std::string::npos) return r; at = e + 1; } };
	for (auto line : split(text, '\n')) {
		while (!line.empty() && line.back() == '\r') line.pop_back();
		const auto a = split(line, '\t'); if (a[0].empty()) continue;
		DWORD effect = DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK; HRESULT hr = E_FAIL;
		auto point = [&](std::size_t i) { POINT p{std::atoi(a[i].c_str()), std::atoi(a[i + 1].c_str())}; ClientToScreen(over, &p); return POINTL{p.x, p.y}; };
		if (a[0] == "enter" && a.size() >= 5) {
			over = nullptr; const std::wstring title = lb_filedlg::Wide(a[1]);
			for (auto& [h, t] : Targets()) { wchar_t text[512] = L""; InternalGetWindowText(h, text, 512); if (IsWindowVisible(h) && std::wcsstr(text, title.c_str())) over = h; }
			std::vector<PIDLIST_ABSOLUTE> items;
			for (const auto& p : split(a[4], '|')) { PIDLIST_ABSOLUTE id = nullptr; if (SUCCEEDED(SHParseDisplayName(lb_filedlg::HostPath(p).c_str(), nullptr, &id, 0, nullptr))) items.push_back(id); }
			if (object) { object->Release(); object = nullptr; }
			IShellItemArray* array = nullptr;
			if (!items.empty() && SUCCEEDED(SHCreateShellItemArrayFromIDLists(static_cast<UINT>(items.size()), const_cast<LPCITEMIDLIST*>(items.data()), &array))) { array->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&object)); array->Release(); }
			for (auto id : items) CoTaskMemFree(id);
			target = over && Targets().count(over) && GetPropW(over, L"OleDropTargetInterface") ? Targets()[over] : nullptr; // (the property: RegisterDragDrop's)
			if (target && object) hr = target->DragEnter(object, MK_LBUTTON, point(2), &effect);
		} else if (a[0] == "menu" && a.size() >= 4) {
			HWND at = nullptr; const std::wstring title = lb_filedlg::Wide(a[1]);
			for (auto& [h, t] : Targets()) { wchar_t text[512] = L""; InternalGetWindowText(h, text, 512); if (IsWindowVisible(h) && std::wcsstr(text, title.c_str())) at = h; }
			HMENU menu = at ? GetMenu(at) : nullptr; int found = -1;
			for (std::size_t k = 2; k < a.size() && menu; ++k) {
				if (k > 2) SendMessageW(at, WM_INITMENUPOPUP, reinterpret_cast<WPARAM>(menu), 0);
				found = -1; const std::wstring name = lb_filedlg::Wide(a[k]);
				for (int n = GetMenuItemCount(menu), i = 0; i < n; ++i) { wchar_t text[256] = L""; GetMenuStringW(menu, i, text, 256, MF_BYPOSITION); if (std::wcsncmp(text, name.c_str(), name.size()) == 0) { found = i; break; } }
				if (found < 0) break;
				std::fprintf(stderr, "LB_DROP menu \"%s\" enabled %d\n", a[k].c_str(), !(GetMenuState(menu, static_cast<UINT>(found), MF_BYPOSITION) & (MF_GRAYED | MF_DISABLED)));
				if (k + 1 < a.size()) menu = GetSubMenu(menu, found);
			}
			if (menu && found >= 0 && !(GetMenuState(menu, static_cast<UINT>(found), MF_BYPOSITION) & (MF_GRAYED | MF_DISABLED))) { PostMessageW(at, WM_MENUCOMMAND, found, reinterpret_cast<LPARAM>(menu)); hr = S_OK; }
		} else if (a[0] == "hand" && a.size() >= 3) { // hand <title> <guest path>: as the starter does it
			HWND at = nullptr; const std::wstring title = lb_filedlg::Wide(a[1]), p = lb_filedlg::HostPath(a[2]); COPYDATASTRUCT c{0x4C424F50, static_cast<DWORD>(p.size() * 2), const_cast<wchar_t*>(p.data())};
			for (auto& [h, t] : Targets()) { wchar_t text[512] = L""; InternalGetWindowText(h, text, 512); if (IsWindowVisible(h) && std::wcsstr(text, title.c_str())) at = h; }
			hr = at && SendMessageW(at, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&c)) == TRUE ? S_OK : E_FAIL;
		} else if (a[0] == "hover" && a.size() >= 4) { // hover <title> <x> <y>: the pointer comes to a place and stays there
			HWND at = nullptr; const std::wstring title = lb_filedlg::Wide(a[1]);
			for (auto& [h, t] : Targets()) { wchar_t text[512] = L""; InternalGetWindowText(h, text, 512); if (IsWindowVisible(h) && std::wcsstr(text, title.c_str())) at = h; }
			if (at) std::thread([at, x = std::atoi(a[2].c_str()), y = std::atoi(a[3].c_str())] {
				for (int i = 12; i >= 0; --i) { PostMessageW(at, WM_MOUSEMOVE, 0, MAKELPARAM(static_cast<WORD>(x - i), static_cast<WORD>(y))); Sleep(8); }
			}).detach();
			hr = at ? S_OK : E_FAIL;
		} else if (a[0] == "twice" && a.size() >= 5) { // twice <title> <x> <y> <ms between>: a double click as Windows sends it
			HWND at = nullptr; const std::wstring title = lb_filedlg::Wide(a[1]);
			for (auto& [h, t] : Targets()) { wchar_t text[512] = L""; InternalGetWindowText(h, text, 512); if (IsWindowVisible(h) && std::wcsstr(text, title.c_str())) at = h; }
			if (at) std::thread([at, x = std::atoi(a[2].c_str()), y = std::atoi(a[3].c_str()), gap = std::atoi(a[4].c_str())] {
				const LPARAM p = MAKELPARAM(static_cast<WORD>(x), static_cast<WORD>(y)); PostMessageW(at, WM_MOUSEMOVE, 0, p); Sleep(30);
				PostMessageW(at, WM_LBUTTONDOWN, MK_LBUTTON, p); Sleep(70); PostMessageW(at, WM_LBUTTONUP, 0, p); Sleep(static_cast<DWORD>(gap));
				PostMessageW(at, WM_LBUTTONDBLCLK, MK_LBUTTON, p); Sleep(70); PostMessageW(at, WM_LBUTTONUP, 0, p);
			}).detach();
			hr = at ? S_OK : E_FAIL;
		} else if (a[0] == "slide" && a.size() >= 8) { // slide <title> <x1> <y1> <x2> <y2> <ms one way> <ways>: moves every 4 ms, by the clock
			HWND at = nullptr; const std::wstring title = lb_filedlg::Wide(a[1]);
			for (auto& [h, t] : Targets()) { wchar_t text[512] = L""; InternalGetWindowText(h, text, 512); if (IsWindowVisible(h) && std::wcsstr(text, title.c_str())) at = h; }
			int v[6]; for (int i = 0; i < 6; ++i) v[i] = std::atoi(a[static_cast<std::size_t>(i) + 2].c_str());
			if (at && v[4] > 0) std::thread([at, x1 = v[0], y1 = v[1], x2 = v[2], y2 = v[3], ms = v[4], ways = v[5]] {
				auto post = [&](UINT m, WPARAM wp, double p) { PostMessageW(at, m, wp, MAKELPARAM(static_cast<WORD>(std::lround(x1 + (x2 - x1) * p)), static_cast<WORD>(std::lround(y1 + (y2 - y1) * p)))); };
				post(WM_MOUSEMOVE, 0, 0); Sleep(30); post(WM_LBUTTONDOWN, MK_LBUTTON, 0); Sleep(60);
				std::fprintf(stderr, "LB_DROP slide begins\n"); double last = -1, p = 0;
				for (const auto t0 = lb_winsrv::NowNs();;) {
					const double t = static_cast<double>(lb_winsrv::NowNs() - t0) / 1e6 / ms; if (t >= ways) break;
					p = (1 - std::cos(t * 3.14159265358979)) / 2; if (std::abs(p - last) * (std::abs(x2 - x1) + std::abs(y2 - y1)) >= 1) { post(WM_MOUSEMOVE, MK_LBUTTON, p); last = p; }
					for (const auto until = lb_winsrv::NowNs() + 4000000; lb_winsrv::NowNs() < until;) SwitchToThread();
				}
				std::fprintf(stderr, "LB_DROP slide ends\n"); Sleep(60); post(WM_LBUTTONUP, 0, ways % 2 ? 1 : 0);
			}).detach();
			hr = at ? S_OK : E_FAIL;
		} else if (target && object && a[0] == "over" && a.size() >= 3) hr = target->DragOver(MK_LBUTTON, point(1), &effect);
		else if (target && object && a[0] == "leave") { TestHeld() = true; hr = target->DragLeave(); target = nullptr; }
		else if (a[0] == "release") { TestHeld() = false; hr = S_OK; }
		else if (target && object && a[0] == "drop" && a.size() >= 3) { hr = target->Drop(object, 0, point(1), &effect); target = nullptr; }
		std::fprintf(stderr, "LB_DROP test %s: 0x%08lx effect %lu (window %d target %d object %d)\n", a[0].c_str(), static_cast<unsigned long>(hr), effect, over != nullptr, target != nullptr, object != nullptr); std::fflush(stderr);
	}
	busy = false;
}

// On the window thread: a window of the guest was made (true) or goes away (false).
inline void Window(lb_winsrv::Win* w, bool made)
{
	auto& d = D(); InWindows in;
	if (!made) { if (d.ole) RevokeDragDrop(w->hwnd); Targets().erase(w->hwnd); return; }
	static bool once = false;
	if (!once) {
		once = true; const HRESULT hr = OleInitialize(nullptr); d.ole = SUCCEEDED(hr);
		if (!d.ole) std::fprintf(stderr, "LB_DROP not available 0x%08lx\n", static_cast<unsigned long>(hr));
		else if (FAILED(CoCreateInstance(CLSID_DragDropHelper, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&d.helper)))) d.helper = nullptr;
		if (d.ole && std::getenv("LB_DROP_TEST")) SetTimer(nullptr, 0, 30, TestTimer);
	}
	if (!d.ole) return;
	auto* t = new Target(w->hwnd); const HRESULT hr = RegisterDragDrop(w->hwnd, t); if (SUCCEEDED(hr)) Targets()[w->hwnd] = t;
	t->Release();
	if (FAILED(hr) || Trace()) { std::fprintf(stderr, "LB_DROP window %u registered 0x%08lx\n", w->guest_id, static_cast<unsigned long>(hr)); std::fflush(stderr); }
}
// "Logic Pro 13.exe" <project> while Logic runs: the path (UTF-16) comes from it.
constexpr ULONG_PTR kOpenMark = 0x4C424F50; // "LBOP"
inline bool Handed(lb_winsrv::Win* w, const COPYDATASTRUCT* c)
{
	if (!w || c->dwData != kOpenMark || !c->lpData || c->cbData < 6 || c->cbData > 65534 || c->cbData % 2) return false;
	std::wstring p(static_cast<const wchar_t*>(c->lpData), c->cbData / 2); while (!p.empty() && !p.back()) p.pop_back();
	if (!lb_filedlg::HasGuestPath(p) || GetFileAttributesW(p.c_str()) == INVALID_FILE_ATTRIBUTES) return false;
	Tell(6, w, {}, DarlingGuestPathFromHost(p), 1); std::fprintf(stderr, "LB_DROP asked to open a project\n"); std::fflush(stderr); return true;
}
inline const bool installed = (lb_winsrv::WindowMadeOrGone() = &Window, lb_winsrv::FilesHanded() = &Handed, true);

LB_SYSV inline std::uint32_t Next(Step* out)
{
	std::lock_guard l(D().lock); if (!out || D().steps.empty()) return 0;
	auto h = std::move(D().steps.front()); D().steps.pop_front();
	if (h.step.phase == 1 || h.step.phase == 6) D().paths = std::move(h.paths);
	*out = h.step; return 1;
}
LB_SYSV inline std::uint32_t Paths(char* out, std::uint32_t size)
{
	std::lock_guard l(D().lock); const auto& p = D().paths;
	if (out && size > p.size()) { std::memcpy(out, p.data(), p.size()); out[p.size()] = 0; }
	return static_cast<std::uint32_t>(p.size() + 1);
}
LB_SYSV inline void Answer(std::uint32_t serial, std::uint32_t operation) { if (serial == D().serial) { D().operation = operation; D().answered = serial; } }
inline std::uintptr_t Resolve(const char* name)
{
	while (name && *name == '_') ++name;
	if (!name || std::strncmp(name, "lbws_drop_", 10) != 0) return 0;
	name += 10;
	if (!std::strcmp(name, "next")) return reinterpret_cast<std::uintptr_t>(&Next);
	if (!std::strcmp(name, "paths")) return reinterpret_cast<std::uintptr_t>(static_cast<LB_SYSV std::uint32_t (*)(char*, std::uint32_t)>(&Paths));
	if (!std::strcmp(name, "answer")) return reinterpret_cast<std::uintptr_t>(&Answer);
	return 0;
}
#undef LB_SYSV
}
