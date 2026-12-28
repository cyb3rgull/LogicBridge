// The setup program. Without words it shows its window; with --install it works silently (tests, and people who like it).
#include "ui.hpp"
#include <cstdio>
#include <shellapi.h>
namespace {
std::pair<const void*, UINT64> resource(int id) { HRSRC r = FindResourceW(nullptr, MAKEINTRESOURCEW(id), RT_RCDATA); return r ? std::pair<const void*, UINT64>{LockResource(LoadResource(nullptr, r)), SizeofResource(nullptr, r)} : std::pair<const void*, UINT64>{nullptr, 0}; }
struct Library { // the reader of images, for as long as the setup runs
	std::wstring dir;
	static void sweep(const std::wstring& temp) { // (one that was ended by force could not clean up after itself)
		WIN32_FIND_DATAW f; const HANDLE h = FindFirstFileW((temp + L"lbsetup-*").c_str(), &f); if (h == INVALID_HANDLE_VALUE) return;
		do { const std::wstring id = std::wstring(f.cFileName).substr(8); if (id.empty() || id.find_first_not_of(L"0123456789") != std::wstring::npos || !(f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || (f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) continue;
			if (const HANDLE p = OpenProcess(SYNCHRONIZE, FALSE, wcstoul(id.c_str(), nullptr, 10))) { CloseHandle(p); continue; } if (GetLastError() == ERROR_ACCESS_DENIED) continue;
			const std::wstring old = temp + f.cFileName; DeleteFileW((old + L"\\7z.dll").c_str()); RemoveDirectoryW(old.c_str()); } while (FindNextFileW(h, &f));
		FindClose(h); }
	Library() { wchar_t t[MAX_PATH]; GetTempPathW(MAX_PATH, t); sweep(t); dir = std::wstring(t) + L"lbsetup-" + std::to_wstring(GetCurrentProcessId()); CreateDirectoryW(dir.c_str(), nullptr); const auto [b, n] = resource(IDR_SEVEN); engine::put(dir + L"\\7z.dll", std::string((const char*)b, size_t(n))); if (!seven::load(dir + L"\\7z.dll")) throw engine::Failure{engine::Fault::Read, L"7z.dll"}; }
	~Library() { FreeLibrary(GetModuleHandleW((dir + L"\\7z.dll").c_str())); engine::removeTree(dir); }
};
const wchar_t* faultName(engine::Fault f) { const wchar_t* n[] = {L"none", L"not Logic", L"damaged", L"version", L"space", L"cancelled", L"in use", L"write", L"read", L"too deep"}; return n[int(f)]; }
}
int quiet(int n, wchar_t** a) {
	engine::Choice c = engine::standard(); std::wstring source, log, remove; bool only = false, keep = false; int stopAt = -1; c.language = L"de";
	for (int i = 1; i < n; i++) { const std::wstring w = a[i]; auto next = [&] { return i + 1 < n ? std::wstring(a[++i]) : L""; };
		if (w == L"--install") source = next(); else if (w == L"--identify") source = next(), only = true; else if (w == L"--uninstall") remove = next(); else if (w == L"--target") c.target = next(); else if (w == L"--data") c.data = next(); else if (w == L"--music") c.music = next(); else if (w == L"--language") c.language = next(); else if (w == L"--keep") keep = true; else if (w == L"--no-shell") c.shell = false; else if (w == L"--picture") { const std::wstring to = next(); const int l = _wtoi(next().c_str()); return ui::pictures(to, l, 1.25f) ? 0 : 1; } else if (w == L"--log") log = next(); else if (w == L"--stop-at") stopAt = _wtoi(next().c_str()); }
	std::string say; int code = 0; char b[512];
	try {
		if (!remove.empty()) { engine::uninstall(remove, c.shell, keep); say = "removed\n"; }
		else {
			Library lib; LARGE_INTEGER hz, x, y; QueryPerformanceFrequency(&hz); QueryPerformanceCounter(&x); if (source == L"carried") source = engine::carried(0); auto s = engine::identify(source); QueryPerformanceCounter(&y);
			snprintf(b, sizeof b, "found %s %s (%s), image %d, %zu entries, %llu bytes, %.2f s\n", engine::utf8(s.path).c_str(), engine::utf8(s.version).c_str(), engine::utf8(s.build).c_str(), s.image, s.entries.size(), s.bytes, double(y.QuadPart - x.QuadPart) / hz.QuadPart); say += b;
			if (!only) { const auto [d, size] = resource(IDR_WINDOWS); engine::Progress p; std::thread stopper; std::atomic<bool> over{false}; if (stopAt >= 0) stopper = std::thread([&] { while (!over && p.share() * 100 < stopAt) Sleep(1); p.stop = true; }); struct Join { std::thread& t; std::atomic<bool>& o; ~Join() { o = true; if (t.joinable()) t.join(); } } join{stopper, over};
				const auto r = engine::install(s, {d, size}, c, p); snprintf(b, sizeof b, "installed %zu files, %zu links, %zu checked; copy %.2f, check %.2f, windows %.2f, all %.2f s; shaders %d icons %d\n", r.files, r.links, r.checked, r.copy, r.check, r.windows, r.all, r.shaders, r.icons); say += b; }
		}
	} catch (const engine::Failure& f) { code = 10 + int(f.what); say += "refused: " + engine::utf8(faultName(f.what)) + ": " + engine::utf8(f.detail) + "\n"; } catch (const std::exception& e) { code = 9; say += std::string("error: ") + e.what() + "\n"; }
	if (!log.empty()) engine::put(log, say); return code;
}
int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
	engine::keepApart(); SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); (void)OleInitialize(nullptr); int n = 0, r = 1; wchar_t** a = CommandLineToArgvW(GetCommandLineW(), &n);
#ifdef UNINSTALL
	// Runs from a copy outside the folder it takes away; the copy goes as the last one.
	wchar_t self[32768]; GetModuleFileNameW(nullptr, self, 32768); const std::wstring me = self, dir = me.substr(0, me.find_last_of(L'\\')); wchar_t t[MAX_PATH]; GetTempPathW(MAX_PATH, t);
	if (n < 3 || wcscmp(a[1], L"--from")) { const std::wstring to = std::wstring(t) + L"lpremove-" + std::to_wstring(GetCurrentProcessId()); CreateDirectoryW(to.c_str(), nullptr); std::wstring line = L"\"" + to + L"\\Logic Pro.exe\" --from \"" + dir.substr(0, dir.find_last_of(L'\\')) + L"\""; if (n > 1 && !wcscmp(a[1], L"--quiet")) line += L" --uninstall \"" + dir.substr(0, dir.find_last_of(L'\\')) + L"\"" + (n > 2 && !wcscmp(a[2], L"--keep") ? L" --keep" : L""); STARTUPINFOW si{sizeof si}; PROCESS_INFORMATION pi{}; if (!CopyFileW(self, (to + L"\\Logic Pro.exe").c_str(), FALSE) || !CreateProcessW(nullptr, line.data(), nullptr, nullptr, FALSE, 0, nullptr, to.c_str(), &si, &pi)) return 1; AllowSetForegroundWindow(pi.dwProcessId); return 0; }
	if (n > 3) { r = quiet(n - 2, a + 2); } else { ui::Window w; r = w.show(L"", {nullptr, 0}, a[2]); w.rt = {}; w.p.target(nullptr); }
	SetCurrentDirectoryW(t); if (dir.find(L"lpremove-") != std::wstring::npos) { std::wstring line = L"cmd.exe /d /c for /l %i in (1,1,30) do @(del /q \"" + me + L"\" 2>nul & if exist \"" + me + L"\" (ping -n 2 127.0.0.1 >nul) else (rd \"" + dir + L"\" 2>nul))"; STARTUPINFOW si{sizeof si}; PROCESS_INFORMATION pi{}; CreateProcessW(nullptr, line.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, t, &si, &pi); }
	OleUninitialize(); return r;
#endif
	if (n > 1 && a[1][0] == L'-') r = quiet(n, a);
	else { // (a file dropped on the program itself comes as its argument)
		HANDLE one = CreateMutexW(nullptr, TRUE, L"Local\\LogicBridge.Setup"); if (GetLastError() == ERROR_ALREADY_EXISTS) { if (HWND h = FindWindowW(L"LogicBridgeSetup", nullptr)) SetForegroundWindow(h); return 0; }
		try { Library lib; const auto [b, size] = resource(IDR_WINDOWS); ui::Window w; r = w.show(n > 1 ? std::wstring(a[1]) : engine::carried(0), {b, size}); w.rt = {}; w.p.target(nullptr); } catch (const engine::Failure& f) { MessageBoxW(nullptr, f.detail.c_str(), L"LogicBridge", MB_ICONERROR); } CloseHandle(one); }
	OleUninitialize(); return r;
}
