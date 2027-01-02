// From the found Logic Pro to an installed program. Everything is prepared in a folder beside the target and takes its name at the end; a failure or a
// cancel leaves nothing behind. What belongs to the user (projects, sounds, settings) lies apart and stays when the program is removed.
#pragma once
#include "engine.hpp"
#include <shobjidl.h>
#include <propkey.h>
namespace engine {
struct Choice { wstring target, data, music, language; bool desktop = true, projects = true, shell = true, manager = true; /* (an update: whether its icon is still wanted) */ };
constexpr const wchar_t* kRemove = L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Logic Pro";
constexpr const wchar_t* kOwn = L"Runtime\\installed.txt"; // the mark of a folder that this program made

inline wstring apart() { wchar_t b[1024]; const DWORD n = GetEnvironmentVariableW(L"LB_TEST_SHELL", b, 1024); return n && n < 1024 ? wstring(b) : L""; } // tests: another place for Windows' folders and registry (keepApart)
inline void keepApart() { if (apart().empty()) return; HKEY k = nullptr; if (RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\LogicBridge-Test", 0, nullptr, 0, KEY_ALL_ACCESS, nullptr, &k, nullptr) || RegOverridePredefKey(HKEY_CURRENT_USER, k)) ExitProcess(8); RegCloseKey(k); }
inline wstring known(const KNOWNFOLDERID& id) {
	if (const wstring a = apart(); !a.empty()) { for (auto& [k, n] : {std::pair<const KNOWNFOLDERID*, const wchar_t*>{&FOLDERID_LocalAppData, L"Local"}, {&FOLDERID_Music, L"Music"}, {&FOLDERID_Desktop, L"Desktop"}, {&FOLDERID_Documents, L"Documents"}, {&FOLDERID_Downloads, L"Downloads"}, {&FOLDERID_Pictures, L"Pictures"}, {&FOLDERID_Videos, L"Videos"}, {&FOLDERID_Programs, L"Programs"}}) if (*k == id) { makeDirs(a + L"\\" + n); return a + L"\\" + n; } ExitProcess(8); }
	 PWSTR p = nullptr; wstring r; if (SUCCEEDED(SHGetKnownFolderPath(id, KF_FLAG_CREATE, nullptr, &p)) && p) r = p; CoTaskMemFree(p); return r; }
inline Choice standard() { Choice c; c.target = known(FOLDERID_LocalAppData) + L"\\Programs\\Logic Pro"; c.data = known(FOLDERID_LocalAppData) + L"\\Logic Pro"; c.music = known(FOLDERID_Music) + L"\\Logic"; return c; }
inline UINT64 freeSpace(wstring p) { while (!isDir(p) && p.size() > 3) { const size_t i = p.find_last_of(L'\\'); p = i < 3 ? p.substr(0, 3) : p.substr(0, i); } ULARGE_INTEGER f{}; return GetDiskFreeSpaceExW(p.c_str(), &f, nullptr, nullptr) ? f.QuadPart : 0; }
// Logic's folders lead to each other: that needs links of folders, which a stick (FAT, exFAT) and a network drive do not have. Asked before anything is copied.
inline bool canLink(const wstring& p) { if (p.rfind(L"\\\\", 0) == 0) return false; const wstring top = p.substr(0, 3); DWORD flags = 0; if (GetDriveTypeW(top.c_str()) == DRIVE_REMOTE) return false; return !GetVolumeInformationW(top.c_str(), nullptr, 0, nullptr, nullptr, &flags, nullptr, 0) || (flags & FILE_SUPPORTS_REPARSE_POINTS); }
inline wstring userName() { wchar_t b[257]; DWORD n = 257; wstring r; if (GetUserNameW(b, &n)) for (const wchar_t* c = b; *c; c++) if (*c < 128 && (isalnum(*c) || ((*c == L'_' || *c == L'-' || *c == L'.') && !r.empty()))) r += wchar_t(towlower(*c)); return r.empty() ? L"user" : r; }
inline void put(const wstring& p, const string& text) { makeDirs(p.substr(0, p.find_last_of(L'\\'))); HANDLE h = CreateFileW(raw(p).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr); DWORD n = 0; const bool good = h != INVALID_HANDLE_VALUE && WriteFile(h, text.data(), DWORD(text.size()), &n, nullptr); if (h != INVALID_HANDLE_VALUE) CloseHandle(h); if (!good) throw Failure{Fault::Write, p}; }
// The icon is named as a file of its own, not as the program: Windows keeps the picture of a program it has seen once, and an installation over an older one went on showing that.
inline wstring iconOf(const wstring& exe) { const wstring own = exe.substr(0, exe.find_last_of(L'\\')) + L"\\Runtime\\icons\\app.ico"; return isFile(own) ? own : exe; }
inline bool shortcut(const wstring& at, const wstring& exe, const wchar_t* about = L"Logic Pro", const wstring& icon = L"") {
	IShellLinkW* l = nullptr; if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&l)))) return false; l->SetPath(exe.c_str()); l->SetWorkingDirectory(exe.substr(0, exe.find_last_of(L'\\')).c_str()); l->SetDescription(about); l->SetIconLocation((icon.empty() ? iconOf(exe) : icon).c_str(), 0);
	IPersistFile* f = nullptr; bool good = SUCCEEDED(l->QueryInterface(IID_PPV_ARGS(&f))) && SUCCEEDED(f->Save(at.c_str(), TRUE)); if (f) f->Release(); l->Release(); return good;
}
inline wstring leadsTo(const wstring& lnk) { // the program a shortcut opens
	IShellLinkW* l = nullptr; IPersistFile* f = nullptr; wchar_t b[1024] = L""; if (!isFile(lnk) || FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&l)))) return L"";
	if (SUCCEEDED(l->QueryInterface(IID_PPV_ARGS(&f)))) { if (SUCCEEDED(f->Load(lnk.c_str(), STGM_READ))) l->GetPath(b, 1024, nullptr, SLGP_RAWPATH); f->Release(); } l->Release(); return b;
}
constexpr const wchar_t* kLinks[] = {L"\\Logic Pro.lnk", L"\\Logic Pro 13.lnk", L"\\Logic Pro (2).lnk"};
inline void offer(const wstring& dir, const wstring& exe) { for (const wchar_t* n : kLinks) { const wstring to = leadsTo(dir + n); if (isFile(dir + n) && lower(to) != lower(exe) && (to.empty() || isFile(to))) continue; shortcut(dir + n, exe); return; } } // (a shortcut of something else stays)
constexpr const wchar_t* kManager = L"\\LogicBridge Manager.exe"; constexpr const wchar_t* kManagerLink = L"\\LogicBridge Manager.lnk"; // (quellen/manager)
inline void offerManager(const wstring& dir, const wstring& target) { if (const wstring exe = target + kManager; isFile(exe)) shortcut(dir + kManagerLink, exe, L"LogicBridge Manager", exe); }
inline void withdrawManager(const wstring& dir, const wstring& target) { if (lower(leadsTo(dir + kManagerLink)) == lower(target + kManager)) DeleteFileW((dir + kManagerLink).c_str()); }
inline void withdraw(const wstring& dir, const wstring& exe) { for (const wchar_t* n : kLinks) if (lower(leadsTo(dir + n)) == lower(exe)) DeleteFileW((dir + n).c_str()); }
inline int run(wstring line, const wstring& cwd, DWORD wait) { STARTUPINFOW si{sizeof si}; PROCESS_INFORMATION pi{}; if (!CreateProcessW(nullptr, line.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, cwd.c_str(), &si, &pi)) return -1; DWORD code = 1; if (WaitForSingleObject(pi.hProcess, wait) == WAIT_TIMEOUT) TerminateProcess(pi.hProcess, 124); WaitForSingleObject(pi.hProcess, 5000); GetExitCodeProcess(pi.hProcess, &code); CloseHandle(pi.hThread); CloseHandle(pi.hProcess); return int(code); }
// A helper that prints "done total": its share is passed on. A cancel ends it.
inline int runTool(wstring line, const wstring& cwd, const wstring& log, std::atomic<bool>& stop, const std::function<void(double)>& share) {
	SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE}; HANDLE r = nullptr, w = nullptr; CreatePipe(&r, &w, &sa, 0); SetHandleInformation(r, HANDLE_FLAG_INHERIT, 0); HANDLE e = CreateFileW(raw(log).c_str(), GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, 0, nullptr);
	STARTUPINFOW si{sizeof si}; si.dwFlags = STARTF_USESTDHANDLES; si.hStdOutput = w; si.hStdError = e; PROCESS_INFORMATION pi{}; const BOOL good = CreateProcessW(nullptr, line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, cwd.c_str(), &si, &pi); CloseHandle(w); CloseHandle(e); if (!good) { CloseHandle(r); return -1; }
	string text; const ULONGLONG until = GetTickCount64() + 900000;
	for (;;) { DWORD n = 0; char b[512]; if (!PeekNamedPipe(r, nullptr, 0, nullptr, &n, nullptr)) break; if (n) { DWORD k = 0; if (!ReadFile(r, b, std::min<DWORD>(n, sizeof b), &k, nullptr)) break; text.append(b, k); const size_t end = text.rfind('\n'); if (end != string::npos && end) { const size_t from = text.rfind('\n', end - 1); int a = 0, of = 0; if (sscanf_s(text.c_str() + (from == string::npos ? 0 : from + 1), "%d %d", &a, &of) == 2 && of) share(double(a) / of); } continue; }
		if (WaitForSingleObject(pi.hProcess, 30) == WAIT_OBJECT_0) { PeekNamedPipe(r, nullptr, 0, nullptr, &n, nullptr); if (!n) break; } if (stop || GetTickCount64() > until) { TerminateProcess(pi.hProcess, 124); break; } }
	WaitForSingleObject(pi.hProcess, 10000); DWORD code = 1; GetExitCodeProcess(pi.hProcess, &code); CloseHandle(pi.hThread); CloseHandle(pi.hProcess); CloseHandle(r); return int(code);
}
// The programs get the icon of the user's own Logic Pro (this setup brings none of Apple's pictures).
inline bool giveIcon(const wstring& exe, const wstring& ico) {
	const string b = slurp(ico); if (b.size() < 22 || !isFile(exe)) return false; const WORD n = *(const WORD*)&b[4]; if (b.size() < 6 + 16u * n) return false; HANDLE u = BeginUpdateResourceW(exe.c_str(), FALSE); if (!u) return false; string group = b.substr(0, 6); bool good = true; const WORD lang = MAKELANGID(LANG_ENGLISH, SUBLANG_ENGLISH_US);
	for (WORD i = 0; i < n; i++) { const char* e = &b[6 + 16 * i]; const DWORD size = *(const DWORD*)(e + 8), at = *(const DWORD*)(e + 12); if (at + size > b.size()) { good = false; break; } const WORD id = WORD(i + 1); good &= UpdateResourceW(u, RT_ICON, MAKEINTRESOURCEW(id), lang, (void*)&b[at], size) != 0; group.append(e, 12); group.append((const char*)&id, 2); }
	good &= UpdateResourceW(u, RT_GROUP_ICON, MAKEINTRESOURCEW(1), lang, group.data(), DWORD(group.size())) != 0; return EndUpdateResourceW(u, !good) && good;
}
struct Memory : seven::Counted<seven::InSeek> { // the Windows part, inside this program
	const BYTE* b; UINT64 n, at = 0; Memory(const void* p, UINT64 size) : Counted(seven::iid(3, 3)), b((const BYTE*)p), n(size) {}
	HRESULT __stdcall QueryInterface(REFIID r, void** o) override { if (r == seven::iid(3, 1)) { *o = static_cast<seven::In*>(this); AddRef(); return S_OK; } return Counted::QueryInterface(r, o); }
	HRESULT __stdcall Read(void* d, UINT32 k, UINT32* done) override { const UINT32 c = UINT32(std::min<UINT64>(k, at < n ? n - at : 0)); memcpy(d, b + at, c); at += c; if (done) *done = c; return S_OK; }
	HRESULT __stdcall Seek(INT64 d, UINT32 from, UINT64* now) override { const INT64 t = d + (from == 1 ? INT64(at) : from == 2 ? INT64(n) : 0); if (t < 0) return E_INVALIDARG; at = UINT64(t); if (now) *now = at; return S_OK; }
};
struct Bundle { const void* data; UINT64 size; }; // a .7z
struct Contents { std::vector<seven::Item> items; UINT64 bytes = 0; };
inline seven::Volume openBundle(const Bundle& b) { seven::Ref<seven::InSeek> m(new Memory(b.data, b.size)); auto a = seven::open(0x07, m.p); if (!a) throw Failure{Fault::Read, L"setup"}; return {{}, m, a}; }
inline Contents contents(const Bundle& b) { Contents c; c.items = openBundle(b).list(); for (auto& i : c.items) c.bytes += i.size; return c; }
inline void unpack(const seven::Volume& v, const wstring& to, Progress& p) {
	const auto items = v.list(); std::map<UINT32, wstring> which; std::vector<UINT32> index; for (auto& i : items) { if (i.path.find(L"..") != wstring::npos) throw Failure{Fault::Read, i.path}; if (i.dir) makeDirs(to + L"\\" + i.path); else { which[i.index] = i.path; index.push_back(i.index); const size_t up = i.path.find_last_of(L'\\'); makeDirs(up == wstring::npos ? to : to + L"\\" + i.path.substr(0, up)); } }
	std::sort(index.begin(), index.end()); std::unique_ptr<Target> o; Failure fault{Fault::None, L""}; size_t got = 0; auto* t = new seven::Taker;
	t->begin = [&](UINT32 i) -> std::function<bool(const void*, UINT32)> { try { o = std::make_unique<Target>(to + L"\\" + which.at(i)); } catch (const Failure& f) { fault = f; return {}; } return [&](const void* d, UINT32 k) { p.done += k; if (!o->write(d, k)) { fault = {GetLastError() == ERROR_DISK_FULL ? Fault::Space : Fault::Write, L""}; return false; } return !p.stop.load(); }; };
	t->end = [&](UINT32, bool good) { o.reset(); got++; return good; };
	const HRESULT r = v.files->Take(index.data(), UINT32(index.size()), 0, t); o.reset(); t->Release(); if (p.stop) throw Failure{Fault::Cancelled, L""}; if (fault.what != Fault::None) throw fault; if (r != S_OK || got != index.size()) throw Failure{Fault::Read, L"setup"};
}
inline std::vector<seven::Volume> alsoCarried() { const wstring w = carried(1); if (w.empty()) return {}; auto v = seven::volumes(raw(w)); if (v.empty()) throw Failure{Fault::Read, L"setup"}; return v; }
inline UINT64 carriedBytes() { UINT64 n = 0; for (auto& v : alsoCarried()) for (auto& i : v.list()) n += i.size; return n; }
// The second thing a personal setup carries: files that take the place of those of the Windows part, and a list of those that go (remove.txt).
inline void addCarried(const seven::Volume& v, const wstring& root, Progress& p) {
	for (auto& i : v.list()) { if (i.path.find(L"..") != wstring::npos) throw Failure{Fault::Read, i.path}; if (!i.dir) DeleteFileW(raw(root + L"\\" + i.path).c_str()); }
	unpack(v, root, p); const string gone = slurp(root + L"\\remove.txt"); DeleteFileW(raw(root + L"\\remove.txt").c_str());
	for (size_t at = 0; at < gone.size();) { const size_t e = std::min(gone.find('\n', at), gone.size()); const string l = gone.substr(at, e - at); at = e + 1; if (!l.empty() && l.find("..") == string::npos) DeleteFileW(raw(root + L"\\" + wide(l)).c_str()); }
}
inline void closeManager(const wstring& target) { // an open manager of this folder closes by itself, unless it records
	for (HWND h = nullptr; (h = FindWindowExW(nullptr, h, L"LogicBridgeManager", nullptr));) { DWORD pid = 0, n = 32768; GetWindowThreadProcessId(h, &pid); HANDLE p = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, pid); if (!p) continue; wstring b(n, 0); const bool ours = QueryFullProcessImageNameW(p, 0, b.data(), &n) && lower(b.substr(0, n)) == lower(target + kManager); if (ours) { PostMessageW(h, WM_CLOSE, 0, 0); WaitForSingleObject(p, 6000); } CloseHandle(p); if (ours) h = nullptr; if (ours) break; }
}
inline bool opened(const wstring& target, std::initializer_list<const wchar_t*> names) { // one of these programs is open: its file cannot be opened for writing
	for (const wchar_t* n : names) { if (!isFile(target + n)) continue; HANDLE h = CreateFileW(raw(target + n).c_str(), GENERIC_WRITE, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr); if (h == INVALID_HANDLE_VALUE && GetLastError() == ERROR_SHARING_VIOLATION) return true; if (h != INVALID_HANDLE_VALUE) CloseHandle(h); } return false; }
inline bool logicOpen(const wstring& target) { return opened(target, {L"\\Logic Pro.exe", L"\\Runtime\\bin\\LogicPro.exe"}); }
inline bool running(const wstring& target) { closeManager(target); return logicOpen(target) || opened(target, {kManager}); } // (for the setup and the removal)
inline void setValue(const wstring& key, const wchar_t* name, const wstring& v) { RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), name, REG_SZ, v.c_str(), DWORD(v.size() * 2 + 2)); }
inline void setValue(const wstring& key, const wchar_t* name, DWORD v) { RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), name, REG_DWORD, &v, 4); }
inline wstring readValue(const wstring& key, const wchar_t* name) { wchar_t b[2048]; DWORD n = sizeof b; return RegGetValueW(HKEY_CURRENT_USER, key.c_str(), name, RRF_RT_REG_SZ, nullptr, b, &n) == ERROR_SUCCESS ? wstring(b) : L""; }

constexpr const wchar_t* kData = L"\\.logicpro"; // the mark of a data folder that this program made: only such a one is ever deleted
inline void claim(const wstring& data) { if (isDir(data)) { if (isFile(data + kData)) return; WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((raw(data) + L"\\*").c_str(), &f); bool any = false; if (h != INVALID_HANDLE_VALUE) { do any |= wcscmp(f.cFileName, L".") && wcscmp(f.cFileName, L".."); while (FindNextFileW(h, &f)); FindClose(h); } if (any) throw Failure{Fault::Write, data}; } put(data + kData, "Logic Pro\n"); SetFileAttributesW(raw(data + kData).c_str(), FILE_ATTRIBUTE_HIDDEN); }
inline void joined(const wstring& at, const wstring& target) { const DWORD a = GetFileAttributesW(raw(at).c_str()); if (a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_REPARSE_POINT) && !RemoveDirectoryW(raw(at).c_str())) return; junction(at, target); } // (a folder with something in it stays one)
constexpr const wchar_t* kFonts = L"\\prefix-objc4\\Library\\Fonts";
inline void keepFonts(const wstring& from, const wstring& to) { // fonts that the user added by hand stay when a newer version is installed over this one (the program's own begin with LB)
	WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((raw(from) + L"\\*").c_str(), &f); if (h == INVALID_HANDLE_VALUE) return;
	do { const wstring n = f.cFileName, l = lower(n); if (!(f.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) && !n.starts_with(L"LB") && (l.ends_with(L".otf") || l.ends_with(L".ttf") || l.ends_with(L".ttc"))) CopyFileW(raw(from + L"\\" + n).c_str(), raw(to + L"\\" + n).c_str(), TRUE); } while (FindNextFileW(h, &f)); FindClose(h);
}
struct Report { size_t files = 0, links = 0, checked = 0; double copy = 0, check = 0, windows = 0, all = 0; bool shaders = false, icons = false; };
inline Report install(Source& s, const Bundle& windows, const Choice& c, Progress& p) {
	Report r; LARGE_INTEGER hz, t0, t1; QueryPerformanceFrequency(&hz); QueryPerformanceCounter(&t0); const auto began = t0; auto lap = [&] { QueryPerformanceCounter(&t1); const double d = double(t1.QuadPart - t0.QuadPart) / hz.QuadPart; t0 = t1; return d; };
	const wstring part = c.target + L".neu", old = c.target + L".alt"; const bool there = isDir(c.target);
	if (there && !isFile(c.target + L"\\" + kOwn)) { WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((raw(c.target) + L"\\*").c_str(), &f); bool any = false; if (h != INVALID_HANDLE_VALUE) { do any |= wcscmp(f.cFileName, L".") && wcscmp(f.cFileName, L".."); while (FindNextFileW(h, &f)); FindClose(h); } if (any) throw Failure{Fault::Write, c.target}; } // (somebody else's folder)
	if (there && running(c.target)) throw Failure{Fault::InUse, L""};
	if (c.target.size() > 90) throw Failure{Fault::Deep, c.target}; // (the runtime reaches 164 characters deep, and its loader opens nothing beyond 260)
	if (!canLink(c.target) || !canLink(c.data)) throw Failure{Fault::Links, c.target};
	std::vector<seven::Volume> more; if (s.path.find(L'*') != wstring::npos) more = alsoCarried(); const UINT64 moreBytes = more.empty() ? 0 : carriedBytes();
	const Contents mine = contents(windows); const UINT64 bytes = s.bytes + mine.bytes + moreBytes, extra = bytes / 12; p.total = std::max<UINT64>(1, bytes + extra); // (the share of the helper is a guess, its progress is real)
	 if (freeSpace(c.target) < (s.bytes + mine.bytes + moreBytes) / 100 * 108) throw Failure{Fault::Space, L""};
	removeTree(part); bool moved = false;
	try {
		makeDirs(part); p.phase = 0; Written w; restoreLinks(s); const wstring app = part + L"\\Logic Pro.app"; copyFiles(s, app, p, w); listedLinks(s, app, w); makeLinks(s, app, c.target + L"\\Logic Pro.app", w); r.files = w.sums.size(); r.links = w.links.size(); r.copy = lap();
		p.phase = 1; r.checked = compare(app, w); r.check = lap(); if (p.stop) throw Failure{Fault::Cancelled, L""};
		p.phase = 2; unpack(openBundle(windows), part, p); const wstring root = part + L"\\Runtime", later = c.target + L"\\Runtime"; if (!more.empty()) addCarried(more[0], root, p);
		{ const string links = slurp(root + L"\\links.txt"); for (size_t at = 0; at < links.size();) { const size_t e = std::min(links.find('\n', at), links.size()); const string l = links.substr(at, e - at); at = e + 1; const size_t tab = l.find('\t'); if (tab == string::npos) continue; junction(root + L"\\" + wide(l.substr(0, tab)), later + L"\\" + wide(l.substr(tab + 1))); } }
		if (there) keepFonts(c.target + L"\\Runtime" + kFonts, root + kFonts);
		// Shaders and icons are made from the user's own Logic: neither lies in this program.
		const wstring tool = root + L"\\tools", logs = c.data + L"\\Logs"; claim(c.data); makeDirs(logs);
		if (isFile(tool + L"\\python.exe")) { const UINT64 before = p.done; const int code = runTool(L"\"" + tool + L"\\python.exe\" -I -B \"" + tool + L"\\prepare.py\" \"" + app + L"\" \"" + root + L"\"", tool, logs + L"\\setup.txt", p.stop, [&](double d) { p.done = before + UINT64(d * extra); }); const int bad = code < 0 || code > 7 ? 7 : code; r.shaders = !(bad & 1); r.icons = !(bad & 4); if (p.stop) throw Failure{Fault::Cancelled, L""}; removeTree(tool); }
		for (const wchar_t* e : {L"\\Logic Pro.exe", L"\\Runtime\\bin\\LogicPro.exe", L"\\Runtime\\Uninstall.exe"}) if (r.icons) giveIcon(part + e, root + L"\\icons\\app.ico");
		if (p.stop) throw Failure{Fault::Cancelled, L""}; p.phase = 3;
		const wstring user = userName(), home = c.data + L"\\Users\\" + user; for (const wchar_t* d : {L"tmp", L"Library\\Preferences", L"Library\\Caches", L"Library\\Application Support", L"Music\\Audio Music Apps"}) makeDirs(home + L"\\" + d); makeDirs(c.music); joined(home + L"\\Music\\Logic", c.music);
		for (auto [name, id] : {std::pair<const wchar_t*, const KNOWNFOLDERID*>{L"Desktop", &FOLDERID_Desktop}, {L"Documents", &FOLDERID_Documents}, {L"Downloads", &FOLDERID_Downloads}, {L"Pictures", &FOLDERID_Pictures}, {L"Movies", &FOLDERID_Videos}}) if (const wstring w = c.shell ? known(*id) : L""; !w.empty()) joined(home + L"\\" + name, w); else makeDirs(home + L"\\" + name);
		joined(root + L"\\prefix-objc4\\Users", c.data + L"\\Users");
		put(part + L"\\" + kOwn, "user=" + utf8(user) + "\ndata=" + utf8(c.data) + "\nmusic=" + utf8(c.music) + "\nlanguage=" + utf8(c.language) + "\nversion=" + utf8(s.version) + "\nfiles=" + std::to_string(s.entries.size() + mine.items.size()) + "\nshell=" + (c.shell ? "1" : "0") + "\n");
		if (there) { removeTree(old); if (!MoveFileExW(raw(c.target).c_str(), raw(old).c_str(), 0)) throw Failure{Fault::InUse, L""}; moved = true; }
		for (int i = 0;; i++) { if (MoveFileExW(raw(part).c_str(), raw(c.target).c_str(), 0)) break; if (i > 40) throw Failure{Fault::Write, c.target}; Sleep(100); } // (a virus scanner may hold a new file for a moment)
	} catch (...) { removeTree(part); if (moved) MoveFileExW(raw(old).c_str(), raw(c.target).c_str(), 0); throw; }
	const wstring exe = c.target + L"\\Logic Pro.exe";
	if (c.shell) {
		offer(known(FOLDERID_Programs), exe); if (c.desktop) offer(known(FOLDERID_Desktop), exe); offerManager(known(FOLDERID_Programs), c.target); if (c.manager && (c.desktop || isFile(known(FOLDERID_Desktop) + kManagerLink))) offerManager(known(FOLDERID_Desktop), c.target);
		setValue(kRemove, L"DisplayName", L"Logic Pro"); setValue(kRemove, L"DisplayVersion", s.version); setValue(kRemove, L"DisplayIcon", iconOf(exe) + L",0"); setValue(kRemove, L"InstallLocation", c.target); setValue(kRemove, L"UninstallString", L"\"" + c.target + L"\\Runtime\\Uninstall.exe\""); setValue(kRemove, L"QuietUninstallString", L"\"" + c.target + L"\\Runtime\\Uninstall.exe\" --quiet"); setValue(kRemove, L"NoModify", 1); setValue(kRemove, L"NoRepair", 1); setValue(kRemove, L"EstimatedSize", DWORD(p.total / 1024));
		if (c.projects) run(L"\"" + exe + L"\" --integrate", c.target, 120000);
		SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW, exe.c_str(), nullptr); SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST | SHCNF_FLUSHNOWAIT, nullptr, nullptr); // (Explorer draws its icons again)
	}
	if (isDir(c.data + L"\\mac-plugins") && isFile(c.target + kManager)) run(L"\"" + c.target + kManager + L"\" --restore", c.target, 60000); // (macOS plug-ins reach into the program's folder, which is new)
	if (moved || isFile(old + L"\\" + kOwn)) removeTree(old); p.done = p.total; r.windows = lap(); r.all = double(t0.QuadPart - began.QuadPart) / hz.QuadPart; return r;
}
inline string noted(const wstring& target, const string& key) { const string t = "\n" + slurp(target + L"\\" + kOwn); const size_t i = t.find("\n" + key + "="); return i == string::npos ? "" : t.substr(i + key.size() + 2, t.find('\n', i + 1) - i - key.size() - 2); }
// Projects that lie among the program's own data go to the user's projects before that data is deleted.
inline void rescue(const wstring& dir, const wstring& music) {
	WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((raw(dir) + L"\\*").c_str(), &f); if (h == INVALID_HANDLE_VALUE) return; std::vector<std::pair<wstring, bool>> all;
	do { const wstring n = f.cFileName; if (n != L"." && n != L".." && !(f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) all.push_back({n, (f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0}); } while (FindNextFileW(h, &f)); FindClose(h);
	for (auto& [n, folder] : all) { const wstring l = lower(n), p = dir + L"\\" + n; const bool project = l.ends_with(L".logicx") || l.ends_with(L".logic") || l.ends_with(L".band"); if (!project) { if (folder) rescue(p, music); continue; }
		makeDirs(music); const size_t dot = n.find_last_of(L'.'); wstring to = music + L"\\" + n; for (int i = 2; GetFileAttributesW(raw(to).c_str()) != INVALID_FILE_ATTRIBUTES; i++) to = music + L"\\" + n.substr(0, dot) + L" " + std::to_wstring(i) + n.substr(dot);
		if (!MoveFileExW(raw(p).c_str(), raw(to).c_str(), 0)) { std::error_code ec; fs::copy(raw(p), raw(to), fs::copy_options::recursive, ec); if (ec) throw Failure{Fault::Write, to}; } }
}
// Takes the program away with all its traces. Projects stay in any case, sounds and settings when they are wanted. Only folders with our mark are touched.
inline void uninstall(const wstring& target, bool shell, bool keep, Progress* p = nullptr) {
	if (!isFile(target + L"\\" + kOwn)) throw Failure{Fault::NotLogic, target}; if (running(target)) throw Failure{Fault::InUse, L""}; Progress none; if (!p) p = &none; p->total = std::max(1, atoi(noted(target, "files").c_str())); const wstring data = wide(noted(target, "data")), music = wide(noted(target, "music"));
	if (!keep && isFile(data + kData)) rescue(data + L"\\Users", music); // (first: it may fail, and then nothing is lost)
	if (shell) { run(L"\"" + target + L"\\Logic Pro.exe\" --disintegrate", target, 300000); for (const wstring& d : {known(FOLDERID_Programs), known(FOLDERID_Desktop)}) withdraw(d, target + L"\\Logic Pro.exe"), withdrawManager(d, target); if (lower(readValue(kRemove, L"InstallLocation")) == lower(target)) RegDeleteTreeW(HKEY_CURRENT_USER, kRemove); }
	const wstring gone = target + L".alt"; removeTree(gone); if (!MoveFileExW(raw(target).c_str(), raw(gone).c_str(), 0)) throw Failure{Fault::InUse, L""}; removeTree(gone, p);
	if (!keep && isFile(data + kData)) removeTree(data, p); else if (!data.empty()) removeTree(data + L"\\Logs");
}
}
