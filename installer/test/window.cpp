// The real window of the setup, used like a person would: window.exe <packages> <folder for pictures>
// A file is dropped through the same COM interface Explorer calls, buttons are pressed through mouse messages at the place where they are drawn.
// Runs on a desktop nobody sees and with LB_TEST_SHELL (see start.py): window.py starts it.
#define wWinMain ignoredMain
#include "../setup.cpp"
#undef wWinMain
#include <shlobj.h>
namespace {
using namespace ui; Window* gW; std::wstring gPack, gOut, gLog; int gBad = 0, gStep = 0, gShot = 0; ULONGLONG gSince = 0; bool gCancelled = false;
void say(const std::wstring& t) { gLog += t + L"\n"; engine::put(gOut + L"\\window.txt", engine::utf8(gLog)); }
void check(const std::wstring& t, bool good) { gBad += !good; say((good ? L"ok   " : L"BAD  ") + t); }
void shot(const wchar_t* name) { // what really stands in the window
	std::vector<UINT32> px; UINT aw = 0, ah = 0; if (!gW->rt || !gW->rt->read(px, aw, ah)) { check(L"the picture can be read", false); return; }
	// The corners: nothing brighter than the picture beside them, and the outermost pixels are only shadow.
	const UINT m = gW->rt->m, w = gW->rt->w, h = gW->rt->h, c = UINT(stage::Radius * gW->scale + 2); int bright = 0; auto at = [&](UINT x, UINT y) { return px[size_t(y) * aw + x]; };
	for (int k = 0; k < 4; k++) for (UINT y = 0; y < c + 3; y++) for (UINT x = 0; x < c + 3; x++) { const UINT ax = k & 1 ? m + w + 2 - x : m - 3 + x, ay = k & 2 ? m + h + 2 - y : m - 3 + y; const UINT32 v = at(ax, ay), ref = at(k & 1 ? m + w - 1 - c : m + c, k & 2 ? m + h - 1 - c : m + c); for (int b : {0, 8, 16}) if ((v >> b & 255) > (ref >> b & 255) + 14) bright++; }
	check(L"no bright pixels at the corners of \"" + std::wstring(name) + L"\" (" + std::to_wstring(bright) + L")", !bright && !(at(m, m) & 0xFFFFFF) && at(m, m) >> 24 < 90 && at(m + c, m + c) >> 24 == 255);
	for (UINT y = 0; y < ah; y++) for (UINT x = 0; x < aw; x++) { UINT32& v = px[size_t(y) * aw + x]; const UINT a = v >> 24; UINT32 o = 0; for (int b : {0, 8, 16}) o |= std::min(255u, (v >> b & 255) + (255 - a) * 230 / 255) << b; v = o; } // (over a light desktop)
	BITMAPINFOHEADER b{sizeof b, LONG(aw), -LONG(ah), 1, 32, BI_RGB}; const DWORD n = aw * ah * 4; BITMAPFILEHEADER f{0x4D42, DWORD(sizeof f + sizeof b + n), 0, 0, DWORD(sizeof f + sizeof b)}; std::string all((char*)&f, sizeof f); all.append((char*)&b, sizeof b); all.append((char*)px.data(), n);
	engine::put(gOut + L"\\" + std::to_wstring(gShot++) + L"-" + name + L".bmp", all);
}
bool press(int id) { for (auto& b : gW->p.buttons) if (b.id == id) { const LPARAM at = MAKELPARAM(int((b.at.left + b.at.right) / 2 * gW->scale) + gW->rim(), int((b.at.top + b.at.bottom) / 2 * gW->scale) + gW->rim()); const HWND h = gW->h; SendMessageW(h, WM_MOUSEMOVE, 0, at); SendMessageW(h, WM_LBUTTONDOWN, MK_LBUTTON, at); SendMessageW(h, WM_LBUTTONUP, 0, at); return true; } check(L"there is a button " + std::to_wstring(id), false); return false; }
Ref<IDataObject> gData; DWORD gEffect = 0;
bool drag(const std::wstring& path) { PIDLIST_ABSOLUTE i = nullptr; if (SHParseDisplayName(path.c_str(), nullptr, &i, 0, nullptr) != S_OK) return false; Ref<IShellFolder> f; PCUITEMID_CHILD c = nullptr; gData = {}; const bool good = SHBindToParent(i, IID_PPV_ARGS(&f.p), &c) == S_OK && f->GetUIObjectOf(nullptr, 1, &c, IID_IDataObject, nullptr, (void**)&gData.p) == S_OK; CoTaskMemFree(i); gEffect = DROPEFFECT_COPY; return good && static_cast<IDropTarget*>(gW)->DragEnter(gData.p, MK_LBUTTON, {500, 300}, &gEffect) == S_OK; }
void drop() { gEffect = DROPEFFECT_COPY; static_cast<IDropTarget*>(gW)->Drop(gData.p, 0, {500, 300}, &gEffect); }
void next() { gStep++; gSince = GetTickCount64(); }
void CALLBACK tick(HWND, UINT, UINT_PTR, DWORD) {
	Window& w = *gW; if (!w.h) return; const auto st = w.s.step; const ULONGLONG t = GetTickCount64() - gSince; if (t > 60000) { check(L"no answer in step " + std::to_wstring(gStep) + L", screen " + std::to_wstring(int(st)) + L" " + w.s.fault + L" " + w.s.faultText, false); ExitProcess(3); }
	switch (gStep) {
	case 0: if (t < 1500) break; shot(L"start"); check(L"starts with the place to drop, in the language of Windows", st == Step::Drop && w.s.language == systemLanguage()); drag(gPack + L"\\no app"); check(L"takes the drag of a folder", gEffect == DROPEFFECT_COPY && w.s.over); next(); break;
	case 1: if (t < 700) break; shot(L"over"); drop(); next(); break;
	case 2: if (st != Step::Wrong || t < 900) break; shot(L"wrong"); check(L"a folder without Logic Pro is refused with a word", !w.s.fault.empty()); press(Again); next(); break;
	case 3: if (st != Step::Drop || t < 500) break; check(L"back to the start", true); drag(gPack + L"\\good.dmg"); drop(); next(); break;
	case 4: if (st != Step::Ready || t < 900) break; shot(L"ready"); check(L"finds Logic Pro in the image", w.s.version == L"13.0.1" && w.s.need > 0 && w.s.space > w.s.need); press(Language); next(); break;
	case 5: if (t < 400) break; shot(L"languages"); check(L"shows the languages", w.s.list); press(Choice0 + 5); next(); break;
	case 6: if (t < 700) break; shot(L"other language"); check(L"speaks another language at once", !w.s.list && w.s.language == 5); press(Language); next(); break;
	case 7: if (t < 400) break; press(Choice0 + 0); next(); break;
	case 8: if (t < 400) break; press(Desktop); next(); break;
	case 9: if (t < 300) break; check(L"the switch for the desktop works", w.s.language == 0 && !w.s.desktop); press(Desktop); next(); break;
	case 10: if (t < 300) break; press(Install); next(); break;
	case 11: if (st == Step::Run && w.s.share > .3) { shot(L"installing"); press(Cancel); next(); } break;
	case 12: if (st != Step::Ready || t < 500) break; check(L"cancelling leads back and leaves nothing", !engine::isDir(w.choice.target) && !engine::isDir(w.choice.target + L".neu")); press(Install); next(); break;
	case 13: if (st == Step::Wrong) { check(L"installs: " + w.s.fault, false); ExitProcess(4); } if (st != Step::Done || t < 1500) break; shot(L"done"); check(L"installs", engine::isFile(w.choice.target + L"\\Logic Pro.exe") && engine::isFile(w.choice.target + L"\\" + engine::kOwn)); say(L"     " + std::to_wstring(t) + L" ms"); press(Close); next(); break;
	case 14: break;
	case 20: if (t < 1200) break; shot(L"remove"); check(L"asks before it removes", st == Step::Ask && engine::isDir(w.leaving)); press(Keep); next(); break;
	case 21: if (t < 300) break; check(L"sounds can be kept", w.s.keep); press(Keep); next(); break;
	case 22: if (t < 300) break; press(Remove); next(); break;
	case 23: if (st == Step::Wrong) { check(L"removes: " + w.s.fault, false); ExitProcess(5); } if (st != Step::Gone || t < 1200) break; shot(L"gone"); check(L"removes", !engine::isDir(w.leaving) && !engine::isDir(w.choice.data)); press(Close); next(); break;
	}
}
}
int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
	int n = 0; wchar_t** a = CommandLineToArgvW(GetCommandLineW(), &n); if (n < 3 || engine::apart().empty()) return 2; gPack = a[1]; gOut = a[2]; engine::keepApart(); SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); (void)OleInitialize(nullptr); std::wstring target;
	{ Library lib; const auto [b, size] = resource(IDR_WINDOWS); Window w; gW = &w; gSince = GetTickCount64(); SetTimer(nullptr, 0, 40, tick); const int r = w.show(L"", {b, size}); check(L"closes", r == 0 && gStep == 14); target = w.choice.target; w.p.target(nullptr); w.rt.reset(); }
	{ Window w; gW = &w; gStep = 20; gSince = GetTickCount64(); w.show(L"", {nullptr, 0}, target); check(L"closes again", gStep == 24); w.p.target(nullptr); w.rt.reset(); }
	say(gBad ? L"BAD" : L"ALL GREEN"); return gBad;
}
