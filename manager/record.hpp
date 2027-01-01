// The log runner: watches Logic while the user makes a fault happen again, and puts all that helps to find it into one zip on the desktop. Nothing is sent;
// names, paths, addresses and the names of projects are taken out before anything is written (Cleaner).
#pragma once
#include "win.hpp"
#include "../plugins/vst3/lb_secret.hpp"
#include "../setup/version.h"
#include <dxgi1_6.h>
#include <psapi.h>
#include <shellscalingapi.h>
#include <tlhelp32.h>
#include <wincodec.h>
#define SECURITY_WIN32
#include <security.h>
#pragma comment(lib, "secur32.lib")
#pragma comment(lib, "shcore.lib")
namespace record {
using engine::isDir; using engine::isFile; using engine::lower; using engine::slurp; using engine::utf8; using engine::wide;
using std::string; using std::wstring;
template <class T> using Ref = seven::Ref<T>;

// ---------------------------------------------------------------- a zip, written by 7-Zip's library
struct Item { wstring name; string data; };
struct OutStream : seven::Out { virtual HRESULT __stdcall Seek(INT64, UINT32, UINT64*) = 0; virtual HRESULT __stdcall SetSize(UINT64) = 0; };
struct Update : IUnknown {
	virtual HRESULT __stdcall SetTotal(UINT64) = 0; virtual HRESULT __stdcall SetCompleted(const UINT64*) = 0; virtual HRESULT __stdcall Info(UINT32, INT32*, INT32*, UINT32*) = 0;
	virtual HRESULT __stdcall Property(UINT32, PROPID, PROPVARIANT*) = 0; virtual HRESULT __stdcall Stream(UINT32, seven::In**) = 0; virtual HRESULT __stdcall Result(INT32) = 0;
};
struct Packer : IUnknown { virtual HRESULT __stdcall UpdateItems(seven::Out*, UINT32, Update*) = 0; virtual HRESULT __stdcall TimeType(UINT32*) = 0; };
struct ToFile : seven::Counted<OutStream> {
	HANDLE h; explicit ToFile(const wstring& p) : Counted(seven::iid(3, 4)) { h = CreateFileW(engine::raw(p).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr); } ~ToFile() override { if (h != INVALID_HANDLE_VALUE) CloseHandle(h); }
	HRESULT __stdcall QueryInterface(REFIID r, void** o) override { if (r == seven::iid(3, 2)) { *o = static_cast<seven::Out*>(this); AddRef(); return S_OK; } return Counted::QueryInterface(r, o); }
	HRESULT __stdcall Write(const void* b, UINT32 n, UINT32* done) override { DWORD k = 0; const BOOL good = WriteFile(h, b, n, &k, nullptr); if (done) *done = k; return good ? S_OK : HRESULT_FROM_WIN32(GetLastError()); }
	HRESULT __stdcall Seek(INT64 d, UINT32 from, UINT64* now) override { LARGE_INTEGER to, at; to.QuadPart = d; if (!SetFilePointerEx(h, to, &at, from)) return HRESULT_FROM_WIN32(GetLastError()); if (now) *now = at.QuadPart; return S_OK; }
	HRESULT __stdcall SetSize(UINT64 n) override { LARGE_INTEGER at, zero{}, to; to.QuadPart = LONGLONG(n); return SetFilePointerEx(h, zero, &at, FILE_CURRENT) && SetFilePointerEx(h, to, nullptr, FILE_BEGIN) && SetEndOfFile(h) && SetFilePointerEx(h, at, nullptr, FILE_BEGIN) ? S_OK : E_FAIL; }
};
struct FromItems : seven::Counted<Update> {
	const std::vector<Item>& items; FILETIME now; explicit FromItems(const std::vector<Item>& i) : Counted(seven::iid(4, 0x80)), items(i) { GetSystemTimeAsFileTime(&now); }
	HRESULT __stdcall SetTotal(UINT64) override { return S_OK; } HRESULT __stdcall SetCompleted(const UINT64*) override { return S_OK; } HRESULT __stdcall Result(INT32) override { return S_OK; }
	HRESULT __stdcall Info(UINT32, INT32* data, INT32* props, UINT32* index) override { if (data) *data = 1; if (props) *props = 1; if (index) *index = UINT32(-1); return S_OK; }
	HRESULT __stdcall Property(UINT32 i, PROPID p, PROPVARIANT* v) override { PropVariantInit(v); if (p == seven::kPath) { v->vt = VT_BSTR; v->bstrVal = SysAllocString(items[i].name.c_str()); } else if (p == seven::kIsDir || p == 21) { v->vt = VT_BOOL; v->boolVal = VARIANT_FALSE; } else if (p == seven::kSize) { v->vt = VT_UI8; v->uhVal.QuadPart = items[i].data.size(); } else if (p == 9) { v->vt = VT_UI4; v->ulVal = FILE_ATTRIBUTE_ARCHIVE; } else if (p == 12) { v->vt = VT_FILETIME; v->filetime = now; } return S_OK; }
	HRESULT __stdcall Stream(UINT32 i, seven::In** o) override { *o = new engine::Memory(items[i].data.data(), items[i].data.size()); return S_OK; }
};
inline bool zip(const wstring& to, const std::vector<Item>& items) {
	Ref<Packer> a; const GUID f = seven::format(1), i = seven::iid(6, 0xA0); if (!seven::creator() || seven::creator()(&f, &i, (void**)&a.p) != S_OK) return false; auto* o = new ToFile(to); auto* u = new FromItems(items); const bool good = o->h != INVALID_HANDLE_VALUE && a->UpdateItems(o, UINT32(items.size()), u) == S_OK; u->Release(); o->Release(); if (!good) DeleteFileW(engine::raw(to).c_str()); return good;
}

// ---------------------------------------------------------------- what is private
inline bool letter(wchar_t c) { return iswalnum(c) || c == L'_'; }
struct Cleaner {
	struct Known { wstring from, label; }; std::vector<Known> folders; std::vector<std::pair<wstring, wstring>> names; // (all in small letters, folders with /)
	static wstring flat(wstring p) { p = lower(p); std::replace(p.begin(), p.end(), L'\\', L'/'); if (p.rfind(L"/volumes/", 0) == 0 && p.size() > 10 && p[10] == L'/') p = wstring(1, p[9]) + L":" + p.substr(10); while (p.size() > 3 && p.back() == L'/') p.pop_back(); return p; }
	void name(const wstring& n, const wchar_t* label) { const wstring l = lower(n); if (l.size() < 3) return; for (const wchar_t* common : {L"user", L"admin", L"administrator", L"audio", L"music", L"logic", L"logic pro", L"studio", L"windows", L"desktop", L"home", L"microsoft", L"default", L"public", L"shared", L"local", L"computer", L"laptop", L"main", L"test", L"error", L"untitled", L"ohne namen"}) if (l == common) return; for (auto& [k, v] : names) if (k == l) return; names.push_back({l, label}); }
	void project(const wstring& n) { name(n, L"<project>"); }
	explicit Cleaner(const mac::Place& at) {
		folders.push_back({flat(at.target), L"<program>"}); folders.push_back({flat(at.data), L"<data>"}); wchar_t b[1024]; DWORD n = 1024;
		for (const wchar_t* v : {L"ProgramFiles", L"ProgramFiles(x86)", L"ProgramW6432", L"ProgramData", L"SystemRoot"}) if (GetEnvironmentVariableW(v, b, 1024)) { wstring label = b; folders.push_back({flat(b), label}); }
		std::sort(folders.begin(), folders.end(), [](auto& a, auto& b) { return a.from.size() > b.from.size(); });
		auto whole = [&](const wstring& s, const wchar_t* label) { name(s, label); const size_t all = std::min(s.find(L'@'), s.size()) /* (of an address the part before the @) */; for (size_t i = 0; i < all;) { const size_t e = std::min(s.find_first_of(L" .-_@\\,", i), s.size()); if (e - i > 2) name(s.substr(i, e - i), label); i = e + 1; } }; // (also each part of a name)
		n = 1024; if (GetUserNameW(b, &n)) whole(b, L"<name>"); name(at.user, L"<name>"); wstring profile; if (GetEnvironmentVariableW(L"USERPROFILE", b, 1024)) name(engine::leaf(b), L"<name>");
		for (auto f : {NameDisplay, NameUserPrincipal}) { ULONG k = 1024; if (GetUserNameExW(f, b, &k)) whole(b, L"<name>"); }
		for (auto [key, value] : {std::pair<const wchar_t*, const wchar_t*>{L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", L"RegisteredOwner"}, {L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", L"RegisteredOrganization"}}) { DWORD k = sizeof b; if (RegGetValueW(HKEY_LOCAL_MACHINE, key, value, RRF_RT_REG_SZ, nullptr, b, &k) == ERROR_SUCCESS) whole(b, L"<name>"); }
		for (auto f : {ComputerNameNetBIOS, ComputerNamePhysicalDnsHostname, ComputerNamePhysicalDnsFullyQualified, ComputerNamePhysicalDnsDomain}) { n = 1024; if (GetComputerNameExW(f, b, &n)) name(b, L"<computer>"); }
		for (const wchar_t* v : {L"USERDOMAIN", L"LOGONSERVER"}) if (GetEnvironmentVariableW(v, b, 1024)) { wstring s = b; while (!s.empty() && s[0] == L'\\') s.erase(0, 1); name(s, L"<computer>"); }
	}
	void projects(const wstring& music, int depth = 0) { WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((engine::raw(music) + L"\\*").c_str(), &f); if (h == INVALID_HANDLE_VALUE) return; do { const wstring n = f.cFileName, l = lower(n); if (n == L"." || n == L"..") continue; if (l.ends_with(L".logicx")) project(n.substr(0, n.size() - 7)); else if ((f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) && depth < 3) { project(n); projects(music + L"\\" + n, depth + 1); } } while (FindNextFileW(h, &f)); FindClose(h); }
	void look(const wstring& t) { // names of projects in a log
		const wstring l = lower(t); for (size_t at = 0; (at = l.find(L".logicx", at)) != wstring::npos; at += 7) { size_t from = at; while (from && !wcschr(L"/\\\"\t\n\r:<>|", l[from - 1]) && at - from < 120) from--; if (at > from) project(unpercent(t.substr(from, at - from))); } }
	static wstring unpercent(const wstring& s) { if (s.find(L'%') == wstring::npos) return s; string r; const string u = utf8(s); for (size_t i = 0; i < u.size(); i++) if (u[i] == '%' && i + 2 < u.size() && isxdigit(BYTE(u[i + 1])) && isxdigit(BYTE(u[i + 2]))) { r += char(strtol(u.substr(i + 1, 2).c_str(), nullptr, 16)); i += 2; } else r += u[i]; return wide(r); }
	// Where a path begins at i: how long its start is ("C:\", "/Volumes/D/", "/Users/", "\\server\"), 0: none.
	static size_t root(const wstring& t, const wstring& f, size_t i) {
		if (i && (letter(f[i - 1]) || f[i - 1] == L'/')) { if (!(f.compare(i, 9, L"/volumes/") == 0 && i >= 2 && f[i - 1] == L'/' && f[i - 2] == L'/')) return 0; }
		if (i + 2 < f.size() && f[i] >= L'a' && f[i] <= L'z' && f[i + 1] == L':' && f[i + 2] == L'/') return 3;
		if (f.compare(i, 9, L"/volumes/") == 0) return 9; if (f.compare(i, 7, L"/users/") == 0) return 7; if (f.compare(i, 2, L"~/") == 0) return 2;
		if (t.compare(i, 2, L"\\\\") == 0 && i + 2 < f.size() && iswalnum(f[i + 2]) && (!i || f[i - 1] != L':')) return 2; return 0;
	}
	static size_t end(const wstring& t, const wstring& f, size_t i) { // of a path that may hold blanks: a quote, a tab, " key=", " (" or the end of the line
		for (size_t k = i; k < t.size(); k++) { const wchar_t c = t[k]; if (wcschr(L"\"\t<>|;*\r", c) && c) return k; if (c == L' ') { size_t e = k + 1; while (e < t.size() && ((f[e] >= L'a' && f[e] <= L'z') || f[e] == L'_')) e++; if (e > k + 1 && e < t.size() && f[e] == L'=') return k; if (k + 1 < t.size() && (t[k + 1] == L'(' || t[k + 1] == L'[')) return k; } if (c == L':' && k + 1 < t.size() && t[k + 1] == L' ') return k; } return t.size(); }
	static wstring rest(const wstring& t, const wstring& f, size_t from, size_t to) { // what is left of a private path: the kind of file, and the name if it is a program or a plug-in
		for (const wchar_t* kind : {L".vst3", L".component", L".dll", L".exe", L".bundle", L".dylib", L".framework"}) { const size_t e = f.rfind(kind, to); const size_t n = wcslen(kind); if (e == wstring::npos || e < from || e + n > to || (e + n < to && letter(f[e + n]))) continue; const size_t s = f.rfind(L'/', e); return L"<folder>/" + t.substr(s == wstring::npos || s + 1 < from ? from : s + 1, e + n - (s == wstring::npos || s + 1 < from ? from : s + 1)); }
		if (f.find(L".logicx", from) < to) return L"<private>.logicx"; const size_t s = f.rfind(L'/', to ? to - 1 : 0), d = f.rfind(L'.', to ? to - 1 : 0); if (d != wstring::npos && d > from && (s == wstring::npos || d > s) && to - d <= 11 && std::all_of(f.begin() + d + 1, f.begin() + to, [](wchar_t c) { return c < 128 && iswalnum(c); })) return L"<private>" + t.substr(d, to - d); return L"<private>"; }
	wstring paths(const wstring& t) const {
		wstring f = lower(t), r; std::replace(f.begin(), f.end(), L'\\', L'/'); if (f.size() != t.size()) return t; size_t at = 0;
		for (size_t i = 0; i < t.size();) {
			size_t start = i; if (f.compare(i, 4, L"//?/") == 0 || f.compare(i, 4, L"/??/") == 0) start = i + 4; size_t n = start > i ? (start + 2 < f.size() && f[start + 1] == L':' ? 3 : 0) : root(t, f, i); if (!n) { i++; continue; }
			r += t.substr(at, i - at); size_t k = start; wstring norm; if (f.compare(k, 9, L"/volumes/") == 0 && k + 10 < f.size() && f[k + 10] == L'/') norm = wstring(1, f[k + 9]) + L":", k += 10; const wstring all = norm + f.substr(k); const size_t shift = k - norm.size(); // (position in `all` + shift = position in t)
			const Known* in = nullptr; for (auto& x : folders) if (!x.from.empty() && all.compare(0, x.from.size(), x.from) == 0 && (all.size() == x.from.size() || !letter(all[x.from.size()]))) { in = &x; break; }
			size_t from; bool open = false; // (open: nothing private so far)
			if (in) { r += in->label; from = in->from.size() + shift; open = true; } else if (all.size() > 9 && all[1] == L':' && all.compare(2, 7, L"/users/") == 0) from = 2 + shift; else if (all.compare(0, 7, L"/users/") == 0) from = shift; else from = wstring::npos;
			if (from != wstring::npos && f.compare(from, 7, L"/users/") == 0) { // somebody's folder: only what programs keep there is of interest
				size_t e = from + 7; while (e < f.size() && !wcschr(L"/\"\t<>|;:\r", f[e])) e++; const wstring who = f.substr(from + 7, e - from - 7); if (e >= f.size() || f[e] != L'/') { // (the folder itself, or a word after it)
					const size_t blank = who.find(L' '); e = blank == wstring::npos ? e : from + 7 + blank; r += who == L"shared" ? L"/Users/Shared" : L"<home>"; at = i = e; continue; }
				r += who == L"shared" || who == L"public" ? t.substr(from, e - from) : L"<home>"; const wstring next = f.substr(e, 12); if (next.rfind(L"/library/", 0) == 0 || next.rfind(L"/appdata/", 0) == 0 || next.rfind(L"/tmp/", 0) == 0 || who == L"shared") { at = i = e; continue; }
				const size_t stop = end(t, f, e); r += t[e]; r += rest(t, f, e + 1, stop); at = i = stop; continue; }
			if (open) { at = i = from; continue; }
			const size_t stop = end(t, f, start + n); r += rest(t, f, start + n, stop); at = i = stop;
		}
		return r + t.substr(at);
	}
	wstring words(const wstring& t) const {
		const wstring l = lower(t); if (l.size() != t.size()) return t; std::vector<std::pair<size_t, std::pair<size_t, const wstring*>>> hits;
		for (auto& [n, label] : names) for (size_t i = 0; (i = l.find(n, i)) != wstring::npos; i++) { size_t e = i + n.size(); if (i && letter(l[i - 1])) continue; if (e < l.size() && l[e] == L's' && (e + 1 == l.size() || !letter(l[e + 1]))) e++; if (e < l.size() && letter(l[e])) continue; hits.push_back({i, {e, &label}}); }
		if (hits.empty()) return t; std::sort(hits.begin(), hits.end(), [](auto& a, auto& b) { return a.first != b.first ? a.first < b.first : a.second.first > b.second.first; }); wstring r; size_t at = 0; for (auto& [i, h] : hits) { if (i < at) continue; r += t.substr(at, i - at) + *h.second; at = h.first; } return r + t.substr(at);
	}
	static wstring numbers(const wstring& t) { // mail, addresses of networks and cards, accounts, what follows a ? in an address of the web
		wstring r; for (size_t i = 0; i < t.size();) {
			const bool edge = !i || !letter(t[i - 1]);
			if (t[i] == L'@' && i && i + 1 < t.size() && (letter(t[i - 1])) && letter(t[i + 1])) { size_t e = i + 1; bool dot = false; while (e < t.size() && (letter(t[e]) || t[e] == L'-' || (t[e] == L'.' && e + 1 < t.size() && letter(t[e + 1])))) dot |= t[e] == L'.', e++; if (dot) { size_t b = r.size(); while (b && (letter(r[b - 1]) || wcschr(L".-+%", r[b - 1]))) b--; r = r.substr(0, b) + L"<mail>"; i = e; continue; } }
			if (edge && t.compare(i, 4, L"S-1-") == 0) { size_t e = i + 4; int d = 0; while (e < t.size() && (iswdigit(t[e]) || t[e] == L'-')) d += t[e] == L'-', e++; if (d > 3) { r += L"<account>"; i = e; continue; } }
			if (edge && iswdigit(t[i]) && (!i || t[i - 1] != L'.')) { size_t e = i; int part = 0, v = 0, digits = 0; bool good = true; while (e < t.size()) { if (iswdigit(t[e])) { v = v * 10 + (t[e] - L'0'); if (++digits > 3) { good = false; break; } } else if (t[e] == L'.' && digits && part < 3 && e + 1 < t.size() && iswdigit(t[e + 1])) { good &= v < 256; part++; v = digits = 0; } else break; e++; }
				if (good && part == 3 && v < 256 && (e >= t.size() || !letter(t[e])) && t.compare(i, 4, L"127.") && t.compare(i, 7, L"0.0.0.0")) { r += L"<address>"; i = e; continue; } }
			if (edge && iswxdigit(t[i])) { size_t e = i; int pairs = 0; while (e + 1 < t.size() && iswxdigit(t[e]) && iswxdigit(t[e + 1])) { pairs++; e += 2; if (pairs < 6 && e < t.size() && (t[e] == L':' || t[e] == L'-')) e++; else break; } if (pairs == 6 && e - i == 17 && (e == t.size() || !letter(t[e]))) { r += L"<address>"; i = e; continue; } }
			if (t.compare(i, 3, L"://") == 0) { size_t e = i; while (e < t.size() && !iswspace(t[e]) && !wcschr(L"?\"<>)", t[e])) e++; r += t.substr(i, e - i); if (e < t.size() && t[e] == L'?') { r += L"?<private>"; while (e < t.size() && !iswspace(t[e]) && !wcschr(L"\"<>)", t[e])) e++; } i = e; continue; }
			r += t[i++]; }
		return r;
	}
	string line(const string& s) const { if (s.empty()) return s; wstring t = wide(s); if (t.find(L":\\\\") != wstring::npos) for (size_t i = 0; (i = t.find(L"\\\\", i)) != wstring::npos; i++) t.erase(i, 1); // (written as JSON)
		 return utf8(lb_secret::Hide(numbers(words(paths(t))))); }
	string text(const string& s) const { string r; r.reserve(s.size()); for (size_t at = 0; at < s.size();) { const size_t e = std::min(s.find('\n', at), s.size()); r += line(s.substr(at, e - at)); if (e < s.size()) r += '\n'; at = e + 1; } return r; }
};

// ---------------------------------------------------------------- the computer
inline wstring value(const wchar_t* key, const wchar_t* name) { wchar_t b[1024]; DWORD n = sizeof b; if (RegGetValueW(HKEY_LOCAL_MACHINE, key, name, RRF_RT_REG_SZ, nullptr, b, &n) == ERROR_SUCCESS) return b; DWORD v = 0; n = 4; return RegGetValueW(HKEY_LOCAL_MACHINE, key, name, RRF_RT_REG_DWORD, nullptr, &v, &n) == ERROR_SUCCESS ? std::to_wstring(v) : L""; }
inline string computer() {
	const wchar_t* nt = L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"; string r = "Windows: " + utf8(value(nt, L"ProductName") + L" " + value(nt, L"DisplayVersion") + L", build " + value(nt, L"CurrentBuild") + L"." + value(nt, L"UBR")) + "\n"; wchar_t b[256]; if (GetUserDefaultLocaleName(b, 256)) r += "Language: " + utf8(b) + "\n";
	SYSTEM_INFO s; GetNativeSystemInfo(&s); r += "Processor: " + utf8(value(L"HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0", L"ProcessorNameString")) + ", " + std::to_string(s.dwNumberOfProcessors) + " threads" + (s.wProcessorArchitecture == PROCESSOR_ARCHITECTURE_ARM64 ? " (ARM)" : "") + "\n";
	MEMORYSTATUSEX m{sizeof m}; if (GlobalMemoryStatusEx(&m)) { char c[128]; snprintf(c, sizeof c, "Memory: %.1f GB, %.1f GB free\n", m.ullTotalPhys / 1073741824.0, m.ullAvailPhys / 1073741824.0); r += c; }
	Ref<IDXGIFactory1> f; if (CreateDXGIFactory1(IID_PPV_ARGS(&f.p)) == S_OK) for (UINT i = 0;; i++) { Ref<IDXGIAdapter1> a; if (f->EnumAdapters1(i, &a.p) != S_OK) break; DXGI_ADAPTER_DESC1 d; a->GetDesc1(&d); LARGE_INTEGER v{}; a->CheckInterfaceSupport(__uuidof(IDXGIDevice), &v); char c[128]; snprintf(c, sizeof c, ", %llu MB, driver %d.%d.%d.%d\n", UINT64(d.DedicatedVideoMemory >> 20), HIWORD(v.HighPart), LOWORD(v.HighPart), HIWORD(v.LowPart), LOWORD(v.LowPart)); if (!(d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) r += "Graphics: " + utf8(d.Description) + c; }
	EnumDisplayMonitors(nullptr, nullptr, [](HMONITOR h, HDC, LPRECT, LPARAM p) -> BOOL { MONITORINFOEXW i; i.cbSize = sizeof i; GetMonitorInfoW(h, &i); DEVMODEW d{}; d.dmSize = sizeof d; EnumDisplaySettingsW(i.szDevice, ENUM_CURRENT_SETTINGS, &d); UINT x = 96, y; GetDpiForMonitor(h, MDT_EFFECTIVE_DPI, &x, &y); *(string*)p += "Display: " + std::to_string(d.dmPelsWidth) + " x " + std::to_string(d.dmPelsHeight) + " at " + std::to_string(d.dmDisplayFrequency) + " Hz, " + std::to_string(x * 100 / 96) + " %" + (i.dwFlags & MONITORINFOF_PRIMARY ? ", main" : "") + "\n"; return TRUE; }, LPARAM(&r));
	HKEY k; if (!RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\ASIO", 0, KEY_READ, &k)) { DWORD n = 256; for (DWORD i = 0; RegEnumKeyExW(k, i, b, &n, nullptr, nullptr, nullptr, nullptr) == ERROR_SUCCESS; i++, n = 256) r += "ASIO driver: " + utf8(b) + "\n"; RegCloseKey(k); } return r;
}
inline string plugins(const mac::Place& at) {
	const auto w = win::read(at); string r = "Windows plug-ins: " + (w.known ? std::to_string(w.good) + " usable, " + std::to_string(w.bad.size()) + " not" : string("not looked for yet")) + "\n"; for (auto& b : w.bad) r += "  " + utf8(engine::leaf(b.path)) + ": " + b.name + ", " + b.vendor + ": " + b.why + "\n";
	for (auto& x : mac::all(at)) for (auto& p : x.packages) r += "macOS plug-in: " + p.name + " " + p.version + " (" + p.maker + "): " + p.state + (p.detail.empty() ? "" : ", " + p.detail) + "\n"; return r;
}

// ---------------------------------------------------------------- the recording
struct Event { double at; string what; UINT64 err, out; };
struct Options { bool pictures = false; };
enum class Phase { Idle, Starting, Running, Ended, Saving };
inline DWORD logicProcess(const mac::Place& at, FILETIME* since = nullptr) { // (the one with the most memory: the check of a macOS plug-in runs in the same program)
	const wstring exe = lower(at.root + L"\\bin\\LogicPro.exe"); DWORD best = 0; SIZE_T most = 0; HANDLE s = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0); PROCESSENTRY32W e{sizeof e}; if (s == INVALID_HANDLE_VALUE) return 0;
	for (BOOL m = Process32FirstW(s, &e); m; m = Process32NextW(s, &e)) { if (_wcsicmp(e.szExeFile, L"LogicPro.exe")) continue; HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, e.th32ProcessID); if (!h) continue; wchar_t b[2048]; DWORD n = 2048; PROCESS_MEMORY_COUNTERS c{sizeof c}; if (QueryFullProcessImageNameW(h, 0, b, &n) && lower(b) == exe && GetProcessMemoryInfo(h, &c, sizeof c) && c.WorkingSetSize >= most) { best = e.th32ProcessID; most = c.WorkingSetSize; if (since) { FILETIME x, y, z; GetProcessTimes(h, since, &x, &y, &z); } } CloseHandle(h); }
	CloseHandle(s); return best;
}
inline HWND mainWindow(DWORD pid) { struct Look { DWORD pid; HWND h; LONG64 most; } l{pid, nullptr, 0}; EnumWindows([](HWND h, LPARAM p) -> BOOL { auto& l = *(Look*)p; DWORD o = 0; GetWindowThreadProcessId(h, &o); RECT r; if (o == l.pid && IsWindowVisible(h) && GetWindowRect(h, &r)) { const LONG64 a = LONG64(r.right - r.left) * (r.bottom - r.top); if (a > l.most) l.most = a, l.h = h; } return TRUE; }, LPARAM(&l)); return l.h; }
inline std::vector<wstring> sessions(const mac::Place& at) { std::vector<wstring> r; for (auto& n : mac::below(at.data + L"\\Logs", true)) if (n.size() == 24 && n[8] == L'-' && n[15] == L'-') r.push_back(at.data + L"\\Logs\\" + n); return r; }
inline UINT64 sizeOf(const wstring& p) { WIN32_FILE_ATTRIBUTE_DATA d; return GetFileAttributesExW(engine::raw(p).c_str(), GetFileExInfoStandard, &d) ? UINT64(d.nFileSizeHigh) << 32 | d.nFileSizeLow : 0; }
inline string clock(double s) { char b[32]; snprintf(b, sizeof b, "%02d:%02d:%04.1f", int(s) / 3600, int(s) / 60 % 60, std::fmod(s, 60.0)); return b; }
inline string readPart(const wstring& p, UINT64 from, UINT64 n) { HANDLE h = CreateFileW(engine::raw(p).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, 0, nullptr); if (h == INVALID_HANDLE_VALUE) return ""; LARGE_INTEGER to; to.QuadPart = LONGLONG(from); string r; if (SetFilePointerEx(h, to, nullptr, FILE_BEGIN)) { r.resize(size_t(n)); size_t got = 0; DWORD k = 0; while (got < r.size() && ReadFile(h, r.data() + got, DWORD(std::min<size_t>(r.size() - got, 1 << 26)), &k, nullptr) && k) got += k; r.resize(got); } CloseHandle(h); return r; }
inline string picture(HWND w) { // what the window shows, as PNG
	RECT r{}; if (!w || !GetWindowRect(w, &r)) return ""; const int cx = r.right - r.left, cy = r.bottom - r.top; if (cx < 10 || cy < 10) return ""; HDC s = GetDC(nullptr), dc = CreateCompatibleDC(s); BITMAPINFO bi{}; bi.bmiHeader = {sizeof(BITMAPINFOHEADER), cx, -cy, 1, 32, BI_RGB}; void* bits = nullptr; HBITMAP bmp = CreateDIBSection(s, &bi, DIB_RGB_COLORS, &bits, nullptr, 0); string out;
	if (bmp) { HGDIOBJ old = SelectObject(dc, bmp); PrintWindow(w, dc, 2); GdiFlush(); Ref<IWICImagingFactory> f; Ref<IStream> m; Ref<IWICBitmapEncoder> e; Ref<IWICBitmapFrameEncode> fr; WICPixelFormatGUID k = GUID_WICPixelFormat32bppBGR;
		if (CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&f.p)) == S_OK && CreateStreamOnHGlobal(nullptr, TRUE, &m.p) == S_OK && f->CreateEncoder(GUID_ContainerFormatPng, nullptr, &e.p) == S_OK && e->Initialize(m.p, WICBitmapEncoderNoCache) == S_OK && e->CreateNewFrame(&fr.p, nullptr) == S_OK && fr->Initialize(nullptr) == S_OK && fr->SetSize(cx, cy) == S_OK) {
			Ref<IWICBitmap> src; Ref<IWICFormatConverter> c; if (f->CreateBitmapFromMemory(cx, cy, GUID_WICPixelFormat32bppBGR, cx * 4, cx * cy * 4, (BYTE*)bits, &src.p) == S_OK && fr->SetPixelFormat(&k) == S_OK && fr->WriteSource(src.p, nullptr) == S_OK && fr->Commit() == S_OK && e->Commit() == S_OK) { STATSTG st{}; m->Stat(&st, STATFLAG_NONAME); LARGE_INTEGER z{}; m->Seek(z, STREAM_SEEK_SET, nullptr); out.resize(size_t(st.cbSize.QuadPart)); ULONG n = 0; m->Read(out.data(), ULONG(out.size()), &n); out.resize(n); } }
		SelectObject(dc, old); DeleteObject(bmp); } DeleteDC(dc); ReleaseDC(nullptr, s); return out;
}
struct Recorder {
	mac::Place at; Options options; std::atomic<Phase> phase{Phase::Idle}; std::atomic<bool> stopping{false}; std::atomic<int> marks{0}, hangs{0}; std::atomic<bool> answers{true}; std::atomic<double> cpu{0}, memory{0}; std::atomic<int> seconds{0};
	std::mutex lock; std::vector<Event> events; std::vector<Item> shots; std::vector<string> samples; wstring session, before; LARGE_INTEGER began{}, hz{}; DWORD pid = 0; bool attached = false; string when; std::thread watcher; HANDLE process = nullptr;
	double now() const { LARGE_INTEGER n; QueryPerformanceCounter(&n); return double(n.QuadPart - began.QuadPart) / hz.QuadPart; }
	void note(const string& what) { std::lock_guard l(lock); events.push_back({now(), what, session.empty() ? 0 : sizeOf(session + L"\\session.err"), session.empty() ? 0 : sizeOf(session + L"\\session.out")}); }
	bool stacks() { if (!pid) return false; HANDLE e = OpenEventW(EVENT_MODIFY_STATE, FALSE, (L"Local\\LogicBridge.Stacks." + std::to_wstring(pid)).c_str()); if (!e) return false; const BOOL good = SetEvent(e); CloseHandle(e); return good; }
	// Starts Logic with more words in its log, or joins the one that runs already.
	bool start(const wstring& project = L"") {
		if (watcher.joinable()) watcher.join(); if (process) CloseHandle(process), process = nullptr; events.clear(); shots.clear(); samples.clear(); marks = hangs = 0; stopping = false; answers = true; session.clear(); QueryPerformanceFrequency(&hz); QueryPerformanceCounter(&began); SYSTEMTIME t; GetLocalTime(&t); char b[64]; snprintf(b, sizeof b, "%04d-%02d-%02d %02d:%02d", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute); when = b;
		pid = logicProcess(at); attached = pid != 0; const auto old = sessions(at); before = old.empty() ? L"" : old.back(); phase = attached ? Phase::Running : Phase::Starting; if (attached) session = before; note(attached ? "the recording begins, Logic was running already" : "the recording begins, Logic is started");
		if (!attached) { for (const wchar_t* n : {L"LB_TRACE_AU", L"LB_TRACE_NET", L"LB_TRACE_DLOPEN"}) SetEnvironmentVariableW(n, L"1"); wstring line = L"\"" + at.target + L"\\Logic Pro.exe\"" + (project.empty() ? L"" : L" \"" + project + L"\""); STARTUPINFOW si{sizeof si}; PROCESS_INFORMATION pi{}; const BOOL good = CreateProcessW(nullptr, line.data(), nullptr, nullptr, FALSE, 0, nullptr, at.target.c_str(), &si, &pi); for (const wchar_t* n : {L"LB_TRACE_AU", L"LB_TRACE_NET", L"LB_TRACE_DLOPEN"}) SetEnvironmentVariableW(n, nullptr); if (!good) { phase = Phase::Idle; return false; } CloseHandle(pi.hThread); starter = pi.hProcess; AllowSetForegroundWindow(pi.dwProcessId); }
		watcher = std::thread([this] { (void)CoInitializeEx(nullptr, COINIT_MULTITHREADED); watch(); }); return true;
	}
	HANDLE starter = nullptr;
	void watch() {
		HWND window = nullptr; double hung = -1, lastSample = -10; bool told = false; ULONGLONG lastCpu = 0; double lastAt = 0; SYSTEM_INFO si; GetSystemInfo(&si);
		while (!stopping) {
			Sleep(250); seconds = int(now());
			if (!pid) { pid = logicProcess(at); if (pid) { if (auto s = sessions(at); !s.empty() && s.back() != before) { std::lock_guard l(lock); session = s.back(); } note("Logic's process is there"); phase = Phase::Running; } else if (starter && WaitForSingleObject(starter, 0) == WAIT_OBJECT_0) { if (auto s = sessions(at); !s.empty() && s.back() != before) { std::lock_guard l(lock); session = s.back(); } note("the start ended without Logic"); break; } else continue; }
			if (!process) process = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid); if (!process) break;
			if (WaitForSingleObject(process, 0) == WAIT_OBJECT_0) { DWORD c = 0; GetExitCodeProcess(process, &c); char b[96]; snprintf(b, sizeof b, "LOGIC HAS ENDED, code %d (0x%X)", int(c), unsigned(c)); if (starter) WaitForSingleObject(starter, 4000); else Sleep(1500); note(b); break; }
			if (!IsWindow(window) || !IsWindowVisible(window)) window = mainWindow(pid); DWORD_PTR r; const bool good = !window || SendMessageTimeoutW(window, WM_NULL, 0, 0, SMTO_ABORTIFHUNG | SMTO_BLOCK, 400, &r) || GetLastError() == ERROR_INVALID_WINDOW_HANDLE; const double t = now();
			if (good) { if (hung >= 0 && told) { char b[96]; snprintf(b, sizeof b, "Logic answers again, after %.1f s", t - hung); note(b); } hung = -1; told = false; answers = true; } else { if (hung < 0) hung = t - .4; if (t - hung > 2.5 && !told) { told = true; answers = false; hangs++; note(stacks() ? "LOGIC DOES NOT ANSWER; where its threads are is in the log" : "LOGIC DOES NOT ANSWER"); } }
			if (t - lastSample >= 2) { FILETIME a, b, k, u; PROCESS_MEMORY_COUNTERS_EX m{sizeof m}; if (GetProcessTimes(process, &a, &b, &k, &u) && GetProcessMemoryInfo(process, (PROCESS_MEMORY_COUNTERS*)&m, sizeof m)) { const ULONGLONG c = (ULONGLONG(k.dwHighDateTime) << 32 | k.dwLowDateTime) + (ULONGLONG(u.dwHighDateTime) << 32 | u.dwLowDateTime); if (lastCpu) cpu = double(c - lastCpu) / 1e7 / (t - lastAt) / si.dwNumberOfProcessors * 100; lastCpu = c; lastAt = t; memory = double(m.PrivateUsage) / 1048576; DWORD h = 0; GetProcessHandleCount(process, &h); char s[160]; snprintf(s, sizeof s, "%s  cpu %5.1f %%  memory %6.0f MB  handles %5u  %s", clock(t).c_str(), double(cpu), double(memory), unsigned(h), good ? "" : "no answer"); std::lock_guard l(lock); samples.push_back(s); events.push_back({t, "", sizeOf(session + L"\\session.err"), sizeOf(session + L"\\session.out")}); } lastSample = t; }
		}
		if (starter) { CloseHandle(starter); starter = nullptr; } if (!stopping) phase = Phase::Ended;
	}
	void mark(const string& text = "") { const int n = ++marks; note("MARK " + std::to_string(n) + (text.empty() ? "" : ": " + text) + (stacks() ? "; where the threads are is in the log" : "")); if (options.pictures) if (string p = picture(mainWindow(pid)); !p.empty()) { std::lock_guard l(lock); shots.push_back({L"picture-" + std::to_wstring(n) + L".png", std::move(p)}); } }
	void stop() { if (phase == Phase::Running || phase == Phase::Starting) { note("the recording is stopped"); stopping = true; } if (watcher.joinable()) watcher.join(); if (phase != Phase::Idle) phase = Phase::Ended; }
	~Recorder() { stopping = true; if (watcher.joinable()) watcher.join(); if (process) CloseHandle(process); }
	// The log with the times of the recording between its lines, long ones without their middle.
	string log(const Cleaner& c, const wchar_t* name, UINT64 Event::*size) const {
		const wstring p = session + L"\\" + name; const UINT64 all = sizeOf(p), head = 4 << 20, tail = 28 << 20; string r; UINT64 at = 0; auto part = [&](UINT64 to) { to = std::min(to, all); if (to <= at) return; r += c.text(readPart(p, at, to - at)); at = to; }; auto line = [&] { if (!r.empty() && r.back() != '\n') r += '\n'; };
		const UINT64 from = all > head + tail ? all - tail : 0; if (from) { part(head); line(); r += "=== " + std::to_string(from - head) + " bytes left out ===\n"; at = from; }
		double last = -100; for (auto& e : events) { const UINT64 to = e.*size; if (to < at && !e.what.empty()) { line(); r += "=== " + clock(e.at) + " " + c.line(e.what) + " ===\n"; continue; } if (to < at) continue; if (e.what.empty() && (e.at - last < 10 || to == at)) continue; string rest; part(to); line(); r += e.what.empty() ? "--- " + clock(e.at) + " ---\n" : "=== " + clock(e.at) + " " + c.line(e.what) + " ===\n"; last = e.at; } part(all); return r;
	}
	// Writes the zip; answers its path, empty when that fails. Without a recording: the last session's log.
	wstring save(const string& story, const wstring& folder) {
		const Phase was = phase; phase = Phase::Saving; if (session.empty()) if (auto s = sessions(at); !s.empty() && was == Phase::Idle) session = s.back(); std::lock_guard l(lock); Cleaner c(at); c.projects(wide(engine::noted(at.target, "music")));
		if (!session.empty()) { c.look(wide(slurp(session + L"\\session.json"))); const UINT64 n = sizeOf(session + L"\\session.err"); c.look(wide(readPart(session + L"\\session.err", 0, std::min<UINT64>(n, 32 << 20)))); }
		std::vector<Item> out; string r = "LogicBridge " LB_VERSION_A " log\n"; r += when.empty() ? "The last session, not recorded\n" : "Recorded " + when + ", " + clock(double(seconds)) + (attached ? ", Logic was running already" : "") + "\n"; r += "Logic Pro " + engine::noted(at.target, "version") + ", language " + engine::noted(at.target, "language") + "\nNames, folders, addresses and the names of projects are taken out.\n\n# What happened\n" + (story.empty() ? "(nothing written)" : c.text(story)) + "\n\n# In the recording\n";
		for (auto& e : events) if (!e.what.empty()) r += clock(e.at) + "  " + c.line(e.what) + "\n"; r += "\n# Computer\n" + c.text(computer()) + "\n# Plug-ins\n" + c.text(plugins(at)) + "\n"; if (!samples.empty()) { r += "# Load\n"; for (auto& s : samples) r += s + "\n"; }
		out.push_back({L"report.txt", r}); if (!session.empty()) { out.push_back({L"session.err.txt", log(c, L"session.err", &Event::err)}); out.push_back({L"session.out.txt", log(c, L"session.out", &Event::out)}); for (const wchar_t* n : {L"session.exit", L"session.json", L"vst3.out", L"vst3.err", L"keep.out", L"keep.err", L"audio.out", L"audio.err"}) if (const string t = readPart(session + L"\\" + n, 0, std::min<UINT64>(sizeOf(session + L"\\" + n), 8 << 20)); !t.empty()) out.push_back({wstring(n) + L".txt", c.text(t)}); }
		for (const wchar_t* n : {L"audio-v1.txt", L"vst3-v1.txt"}) if (const string t = slurp(at.data + L"\\" + n); !t.empty()) out.push_back({n, c.text(t)}); for (auto& s : shots) out.push_back(s);
		SYSTEMTIME t; GetLocalTime(&t); wchar_t name[96]; swprintf_s(name, L"LogicBridge-Log %04d-%02d-%02d %02d.%02d", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute); wstring to = folder + L"\\" + name + L".zip"; for (int i = 2; isFile(to); i++) to = folder + L"\\" + name + L" (" + std::to_wstring(i) + L").zip"; const bool good = zip(to, out); report = r; if (good) { phase = Phase::Idle; session.clear(); events.clear(); samples.clear(); shots.clear(); when.clear(); } else phase = was; return good ? to : L"";
	}
	string report;
};
}
