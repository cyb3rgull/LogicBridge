// The LogicBridge Manager. Without words it shows its window; with --add, --list, --check, --remove, --restore it works silently (the starter, tests).
#include "window.hpp"
#include "../setup/resource.h"
#include "../setup/library.hpp"
#include <cstdio>
#include <shellapi.h>
namespace {
// Beside "Logic Pro.app" and Runtime\, whose installed.txt names the user's folders.
bool find(mac::Place& p) { wchar_t b[32768]; const DWORD n = GetModuleFileNameW(nullptr, b, 32768); std::wstring dir(b, n); dir = dir.substr(0, dir.find_last_of(L'\\')); if (const wchar_t* t = _wgetenv(L"LB_MANAGER_TARGET"); t && *t) dir = t; // (tests)
	p.target = dir; p.root = dir + L"\\Runtime"; p.data = engine::wide(engine::noted(dir, "data")); p.user = engine::wide(engine::noted(dir, "user")); return engine::isFile(dir + L"\\" + engine::kOwn) && !p.data.empty() && !p.user.empty(); }
const char* troubleName(mac::Trouble t) { const char* n[] = {"none", "no Audio Unit in it", "made for Apple's processors alone", "an installer that is a program of macOS", "can't be read", "no space", "can't be written", "cancelled", "in use"}; return n[int(t)]; }
std::string told(const mac::Package& p) { std::string s = engine::utf8(p.id) + "\t" + engine::utf8(p.file) + "\t" + p.name + "\t" + p.maker + "\t" + p.version + "\t" + p.state + "\t" + p.detail + "\n"; for (auto& u : p.units) s += "\t" + u.type + "\t" + u.name + "\t" + (u.good ? "good" : "bad") + "\t" + u.what + "\n"; return s; }
int quiet(int n, wchar_t** a) {
	mac::Place at; if (!find(at) && wcscmp(a[1], L"--pictures")) return 3; std::wstring log; std::string say; int code = 0; for (int i = 1; i + 1 < n; i++) if (!wcscmp(a[i], L"--log")) log = a[i + 1]; const std::wstring what = a[1], one = n > 2 ? a[2] : L"", two = n > 3 ? a[3] : L""; std::atomic<bool> stop{false};
	try {
		if (what == L"--add") { Library lib; engine::Progress p; const ULONGLONG t = GetTickCount64(); const auto r = mac::add(at, one, p); for (auto& q : r.packages) say += told(q), code |= !q.good(); say += "read " + std::to_string(p.done) + " of " + std::to_string(p.total) + ", " + std::to_string(GetTickCount64() - t) + " ms\n"; }
		else if (what == L"--list") { for (auto& r : mac::all(at)) { say += "# " + r.source + " " + r.when + "\n"; for (auto& q : r.packages) say += told(q); for (auto& l : r.links) say += "link " + engine::utf8(l) + "\n"; } }
		else if (what == L"--check") { const auto q = mac::again(at, one, two, stop); say = told(q); code = !q.good(); }
		else if (what == L"--remove") mac::remove(at, one, two);
		else if (what == L"--restore") say = std::to_string(mac::restore(at)) + " links made\n";
		else if (what == L"--clean") { record::Cleaner c(at); c.look(engine::wide(engine::slurp(one))); engine::put(two, c.text(engine::slurp(one))); } // (tests)
		else if (what == L"--record") { // <seconds> <folder> [marks at these seconds]: the whole way without the window (tests)
			Library lib; record::Recorder r; r.at = at; r.options.pictures = true; if (!r.start()) return 4; std::vector<int> marks; for (int i = 4; i < n && iswdigit(a[i][0]); i++) marks.push_back(_wtoi(a[i])); const int end = _wtoi(one.c_str()); size_t m = 0;
			while (r.now() < end && r.phase != record::Phase::Ended) { Sleep(100); if (m < marks.size() && r.now() >= marks[m]) r.mark("test " + std::to_string(++m)); } r.stop(); say = "marks " + std::to_string(r.marks) + ", hangs " + std::to_string(r.hangs) + "\n" + engine::utf8(r.save("A test by \xC3\xA4 hand", two)) + "\n"; }
		else if (what == L"--newest") { const auto f = update::newest(stop); say = f.version + "\n" + f.url + "\n" + f.sum + "\n" + std::to_string(f.size) + "\n" + (update::newer(f.version, update::mine()) ? "newer" : "not newer") + " than " + update::mine() + "\n"; if (one == L"--fetch") { engine::Progress p; const ULONGLONG t = GetTickCount64(); const auto file = update::fetch(f, p); say += engine::utf8(file) + "\n" + std::to_string(GetTickCount64() - t) + " ms\n"; } }
		else if (what == L"--last") { Library lib; record::Recorder r; r.at = at; say = engine::utf8(r.save("", one)) + "\n"; }
		else if (what == L"--pictures") { std::vector<int> l; for (int i = 4; i < n && iswdigit(a[i][0]); i++) l.push_back(_wtoi(a[i])); engine::makeDirs(one); for (int k : l.empty() ? std::vector<int>{0} : l) code |= !manager::pictures(one, k, float(_wtof(two.c_str()))); }
		else code = 2;
	} catch (const mac::Stop& s) { code = 10 + int(s.what); say += std::string("refused: ") + troubleName(s.what) + ": " + engine::utf8(s.detail) + "\n"; } catch (const update::Stop& f) { code = 30 + int(f.what); say += "update: " + f.detail + "\n"; } catch (const engine::Failure& f) { code = 9; say += "failed: " + engine::utf8(f.detail) + "\n"; }
	if (!log.empty()) engine::put(log, say); return code;
}
}
int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
	engine::keepApart(); SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); (void)OleInitialize(nullptr); int n = 0, r = 1; wchar_t** a = CommandLineToArgvW(GetCommandLineW(), &n);
	const bool log = n == 2 && !wcscmp(a[1], L"--protocol"); // (the window at its second page)
	if (n > 1 && a[1][0] == L'-' && !log) r = quiet(n, a);
	else {
		HANDLE single = CreateMutexW(nullptr, TRUE, L"Local\\LogicBridge.Manager"); std::vector<std::wstring> files; for (int i = 1; i < n && !log; i++) files.push_back(a[i]);
		if (GetLastError() == ERROR_ALREADY_EXISTS) { if (HWND h = FindWindowW(L"LogicBridgeManager", nullptr)) { if (IsIconic(h)) ShowWindowAsync(h, SW_RESTORE); SetForegroundWindow(h); for (auto& f : files) { COPYDATASTRUCT d{1, DWORD(f.size() * 2), f.data()}; SendMessageTimeoutW(h, WM_COPYDATA, 0, (LPARAM)&d, SMTO_ABORTIFHUNG, 2000, nullptr); } } return 0; }
		mac::Place at; if (!find(at)) { MessageBoxW(nullptr, say::kWords[say::notInstalled][systemLanguage()], L"LogicBridge Manager", MB_ICONINFORMATION); return 3; }
		try { Library lib; manager::Window w; w.s.page = log; r = w.show(at, files); w.rt = {}; w.p.target(nullptr); } catch (const engine::Failure& f) { MessageBoxW(nullptr, f.detail.c_str(), L"LogicBridge Manager", MB_ICONERROR); } CloseHandle(single);
	}
	OleUninitialize(); return r;
}
