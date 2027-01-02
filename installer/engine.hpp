// The installer's work, without a window: finds Logic Pro in what the user gives (disk image, app, folder), checks that it is complete, installs it with
// the Windows part, and takes everything back when something fails. Nothing the user gave is changed.
#pragma once
#include "seven.hpp"
#include <bcrypt.h>
#include <wincrypt.h>
#include <shlobj.h>
#include <winioctl.h>
#include <algorithm>
#include <array>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <set>
#include <thread>
#include <unordered_map>
namespace engine {
namespace fs = std::filesystem;
using std::string; using std::wstring;
enum class Fault { None, NotLogic, Damaged, Version, Space, Cancelled, InUse, Write, Read, Deep, Links };
struct Failure { Fault what; wstring detail; };

inline wstring wide(const string& s) { const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0); wstring r(n, 0); MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), r.data(), n); return r; }
inline string utf8(const wstring& s) { const int n = WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr); string r(n, 0); WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), r.data(), n, nullptr, nullptr); return r; }
// Any length, and names that Windows would shorten (Logic has folders that end in a space).
inline wstring raw(wstring p) { std::replace(p.begin(), p.end(), L'/', L'\\'); if (p.rfind(L"\\\\?\\", 0) == 0) return p; if (p.rfind(L"\\\\", 0) == 0) return L"\\\\?\\UNC" + p.substr(1); return L"\\\\?\\" + p; }
inline bool isDir(const wstring& p) { const DWORD a = GetFileAttributesW(raw(p).c_str()); return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY); }
inline bool isFile(const wstring& p) { const DWORD a = GetFileAttributesW(raw(p).c_str()); return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY); }
inline void makeDirs(const wstring& p) { if (p.size() < 4 || isDir(p)) return; makeDirs(p.substr(0, p.find_last_of(L'\\'))); if (!CreateDirectoryW(raw(p).c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) throw Failure{Fault::Write, p}; }
inline wstring normal(const wstring& s) { if (std::all_of(s.begin(), s.end(), [](wchar_t c) { return c < 0xC0; })) return s; int n = NormalizeString(NormalizationC, s.data(), int(s.size()), nullptr, 0); wstring r(std::max(n, 0), 0); n = NormalizeString(NormalizationC, s.data(), int(s.size()), r.data(), n); if (n <= 0) return s; r.resize(n); return r; }
// A name of macOS as Windows can keep it: the runtime reads U+F000 + c as c (runtime/lb_pathchars.hpp).
inline wstring stored(const wstring& name) { wstring r = normal(name); for (auto& c : r) if (wcschr(L":*?\"<>|\\", c) && c) c = wchar_t(0xF000 + c); return r; }
inline wstring lower(wstring s) { CharLowerBuffW(s.data(), DWORD(s.size())); return s; }

// ---------------------------------------------------------------- what the files say
struct Sha { BCRYPT_ALG_HANDLE a = nullptr; BCRYPT_HASH_HANDLE h = nullptr; Sha() { BCryptOpenAlgorithmProvider(&a, BCRYPT_SHA256_ALGORITHM, nullptr, BCRYPT_HASH_REUSABLE_FLAG); BCryptCreateHash(a, &h, nullptr, 0, nullptr, 0, BCRYPT_HASH_REUSABLE_FLAG); }
	~Sha() { BCryptDestroyHash(h); BCryptCloseAlgorithmProvider(a, 0); } void add(const void* b, size_t n) { BCryptHashData(h, (PUCHAR)b, ULONG(n), 0); } std::array<BYTE, 32> done() { std::array<BYTE, 32> r; BCryptFinishHash(h, r.data(), 32, 0); return r; } };
using Digest = std::array<BYTE, 32>;
inline string slurp(const wstring& p) { HANDLE h = CreateFileW(raw(p).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr); if (h == INVALID_HANDLE_VALUE) return ""; LARGE_INTEGER s{}; GetFileSizeEx(h, &s); string r; if (s.QuadPart < (1ll << 30)) { r.resize(size_t(s.QuadPart)); DWORD n = 0; if (!ReadFile(h, r.data(), DWORD(r.size()), &n, nullptr) || n != r.size()) r.clear(); } CloseHandle(h); return r; }
// The text values at the top of a property list, in either of Apple's two forms.
inline std::map<string, string> plist(const string& b) {
	std::map<string, string> r;
	if (b.rfind("bplist00", 0) == 0 && b.size() > 40) {
		const BYTE* d = (const BYTE*)b.data(); const size_t n = b.size(); auto num = [&](size_t at, int w) { UINT64 v = 0; if (at + w > n) throw Failure{Fault::Damaged, L"Info.plist"}; for (int i = 0; i < w; i++) v = v << 8 | d[at + i]; return v; };
		const int ow = d[n - 26], rw = d[n - 25]; const UINT64 count = num(n - 24, 8), top = num(n - 16, 8), table = num(n - 8, 8); if (ow < 1 || ow > 8 || rw < 1 || rw > 8 || top >= count) return r;
		auto where = [&](UINT64 o) { if (o >= count) throw Failure{Fault::Damaged, L"Info.plist"}; return size_t(num(size_t(table + o * ow), ow)); };
		auto length = [&](size_t& at) { UINT64 l = num(at, 1) & 15; at++; if (l == 15) { const int w = 1 << (num(at, 1) & 15); if (w > 8) return UINT64(0); l = num(at + 1, w); at += 1 + w; } return l; };
		auto text = [&](UINT64 o) -> string { size_t at = where(o); const BYTE kind = BYTE(num(at, 1) >> 4); const UINT64 l = kind == 5 || kind == 6 ? length(at) : 0; if (kind == 5 && at + l <= n) return b.substr(at, size_t(l)); if (kind == 6 && at + l * 2 <= n) { wstring w; for (UINT64 i = 0; i < l; i++) w += wchar_t(num(size_t(at + i * 2), 2)); return utf8(w); } return ""; };
		size_t at = where(top); if ((num(at, 1) >> 4) != 13) return r; const UINT64 l = length(at); if (l > 100000) return r;
		for (UINT64 i = 0; i < l; i++) { const string k = text(num(size_t(at + i * rw), rw)), v = text(num(size_t(at + (l + i) * rw), rw)); if (!v.empty()) r[k] = v; }
		return r;
	}
	for (size_t at = 0; (at = b.find("<key>", at)) != string::npos;) { const size_t e = b.find("</key>", at); if (e == string::npos) break; const string k = b.substr(at + 5, e - at - 5); at = e + 6; const size_t v = b.find_first_not_of(" \r\n\t", at); if (v != string::npos && b.compare(v, 8, "<string>") == 0) { const size_t x = b.find("</string>", v); if (x != string::npos && !r.count(k)) r[k] = b.substr(v + 8, x - v - 8); } }
	return r;
}
// The list of files that every bundle brings along (_CodeSignature/CodeResources, "files2"): used to see that nothing is missing or broken.
struct Listed { string name, link; Digest sum{}; bool hashed = false, optional = false; };
inline string unescape(string s) { for (auto [f, t] : {std::pair<const char*, const char*>{"&lt;", "<"}, {"&gt;", ">"}, {"&quot;", "\""}, {"&apos;", "'"}, {"&amp;", "&"}}) for (size_t i = 0; (i = s.find(f, i)) != string::npos; i++) s.replace(i, strlen(f), t); return s; }
inline std::vector<Listed> listed(const string& b) {
	std::vector<Listed> r; size_t at = b.find("<key>files2</key>"); if (at == string::npos) return r; at = b.find("<dict>", at); if (at == string::npos) return r; at += 6; int depth = 1; Listed now; string key;
	while (depth > 0) {
		const size_t open = b.find('<', at), end = open == string::npos ? open : b.find('>', open); if (end == string::npos) break; const string tag = b.substr(open + 1, end - open - 1); at = end + 1;
		if (tag == "dict") { if (++depth == 2) { now = {}; now.name = key; } }
		else if (tag == "/dict") { if (--depth == 1) r.push_back(now); }
		else if (tag == "dict/") { }
		else if (tag == "key") { const size_t e = b.find("</key>", at); if (e == string::npos) break; key = unescape(b.substr(at, e - at)); at = e + 6; }
		else if (tag == "true/" && depth == 2 && key == "optional") now.optional = true;
		else if (tag == "string") { const size_t e = b.find("</string>", at); if (e == string::npos) break; if (depth == 2 && key == "symlink") now.link = unescape(b.substr(at, e - at)); at = e + 9; }
		else if (tag == "data") { const size_t e = b.find("</data>", at); if (e == string::npos) break; if (key == "hash2") { DWORD n = 32; now.hashed = CryptStringToBinaryA(b.data() + at, DWORD(e - at), CRYPT_STRING_BASE64, now.sum.data(), &n, nullptr, nullptr) && n == 32; } at = e + 7; }
	}
	return r;
}

// ---------------------------------------------------------------- the source
struct Entry { wstring to; wstring from; UINT32 index = 0; int volume = -1; UINT64 size = 0; bool dir = false, link = false; string target; };
struct Source { wstring given, name, version, build; std::vector<Entry> entries; UINT64 bytes = 0; bool image = false; wstring path; std::vector<seven::Volume> volumes; };
constexpr const wchar_t* kMain = L"Contents\\MacOS\\Logic Pro";

inline string targetOf(const wstring& link, DWORD tag) { // where a link of a folder leads, relative and with /
	HANDLE h = CreateFileW(raw(link).c_str(), 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr); if (h == INVALID_HANDLE_VALUE) return "";
	std::vector<BYTE> b(MAXIMUM_REPARSE_DATA_BUFFER_SIZE); DWORD n = 0; const BOOL good = DeviceIoControl(h, FSCTL_GET_REPARSE_POINT, nullptr, 0, b.data(), DWORD(b.size()), &n, nullptr); CloseHandle(h); if (!good) return "";
	const bool sym = tag == IO_REPARSE_TAG_SYMLINK; const WORD* w = (const WORD*)(b.data() + 8); const BYTE* names = b.data() + (sym ? 20 : 16); wstring t((const wchar_t*)(names + w[0]), w[1] / 2); if (t.rfind(L"\\??\\", 0) == 0) t = t.substr(4);
	if (t.size() > 1 && t[1] == L':') { // absolute: seen from the link
		const wstring base = link.substr(0, link.find_last_of(L'\\')); std::error_code ec; t = fs::path(t).lexically_relative(base).wstring(); if (t.empty()) return ""; }
	std::replace(t.begin(), t.end(), L'\\', L'/'); return utf8(t);
}
// A stick that Windows can read too (exFAT) has no links and no names with : or ?. macOS writes a link there as a small text file ("XSym") and such
// characters as private ones of its own.
inline string stickLink(const wstring& file) { const string b = slurp(file); if (b.rfind("XSym\n", 0) != 0 || b.size() < 43 || b[9] != '\n' || b[42] != '\n') return ""; const int n = atoi(b.substr(5, 4).c_str()); return n > 0 && b.size() >= size_t(43 + n) ? b.substr(43, n) : ""; }
inline wstring fromStick(wstring name) { static const wchar_t to[] = L"\"*:<>?\\| ."; for (auto& c : name) if (c >= 0xF020 && c <= 0xF029) c = to[c - 0xF020]; return name; }
inline void collect(const wstring& base, const wstring& rel, std::vector<Entry>& out, UINT64& bytes, int depth) {
	if (depth > 60) throw Failure{Fault::Read, rel}; WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileExW((raw(base) + L"\\" + rel + (rel.empty() ? L"*" : L"\\*")).c_str(), FindExInfoBasic, &f, FindExSearchNameMatch, nullptr, FIND_FIRST_EX_LARGE_FETCH); if (h == INVALID_HANDLE_VALUE) throw Failure{Fault::Read, base + L"\\" + rel};
	std::vector<wstring> dirs;
	do {
		const wstring name = f.cFileName; if (name == L"." || name == L".." || name == L".DS_Store" || name.rfind(L"._", 0) == 0) continue; Entry e; e.to = rel.empty() ? name : rel + L"\\" + name; e.from = base + L"\\" + e.to;
		e.size = UINT64(f.nFileSizeHigh) << 32 | f.nFileSizeLow; e.dir = f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY;
		if ((f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) && (f.dwReserved0 == IO_REPARSE_TAG_SYMLINK || f.dwReserved0 == IO_REPARSE_TAG_MOUNT_POINT)) { e.link = true; e.target = targetOf(e.from, f.dwReserved0); if (e.target.empty()) { FindClose(h); throw Failure{Fault::Read, e.from}; } }
		else if (e.dir) dirs.push_back(e.to); else if (e.size == 1067 && !(e.target = stickLink(e.from)).empty()) e.link = true; else bytes += e.size;
		out.push_back(std::move(e));
	} while (FindNextFileW(h, &f));
	const DWORD last = GetLastError(); FindClose(h); if (last != ERROR_NO_MORE_FILES) throw Failure{Fault::Read, rel};
	for (auto& d : dirs) collect(base, d, out, bytes, depth + 1);
}
inline void walk(const wstring& base, std::vector<Entry>& out, UINT64& bytes) {
	collect(base, L"", out, bytes, 0); bool ours = false, stick = false; // (F022 is a quote in our way of writing and a colon in that of macOS)
	for (auto& e : out) for (wchar_t c : e.to) { ours |= c == 0xF03A || c == 0xF03F || c == 0xF05C || c == 0xF07C; stick |= c >= 0xF020 && c <= 0xF029; }
	for (auto& e : out) { wstring to; for (size_t at = 0; at <= e.to.size();) { const size_t end = std::min(e.to.find(L'\\', at), e.to.size()); const wstring part = e.to.substr(at, end - at); to += (at ? L"\\" : L"") + stored(stick && !ours ? fromStick(part) : part); at = end + 1; } e.to = to; }
}
// In a Logic Pro that this setup has installed, a link to a file is a second name of it (makeLinks): an update makes it one again, no second copy. The deepest name is the file itself.
inline void secondNames(Source& s) {
	std::map<std::pair<DWORD, UINT64>, std::vector<Entry*>> same; for (auto& e : s.entries) { if (e.dir || e.link) continue; HANDLE h = CreateFileW(raw(s.path + L"\\" + e.to).c_str(), 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, 0, nullptr); if (h == INVALID_HANDLE_VALUE) continue; BY_HANDLE_FILE_INFORMATION i{}; if (GetFileInformationByHandle(h, &i) && i.nNumberOfLinks > 1) same[{i.dwVolumeSerialNumber, UINT64(i.nFileIndexHigh) << 32 | i.nFileIndexLow}].push_back(&e); CloseHandle(h); }
	for (auto& [id, names] : same) { Entry* own = *std::max_element(names.begin(), names.end(), [](auto* a, auto* b) { return a->to.size() < b->to.size(); }); wstring to = own->to; std::replace(to.begin(), to.end(), L'\\', L'/'); for (auto* e : names) if (e != own) { string up; for (wchar_t c : e->to) if (c == L'\\') up += "../"; e->link = true; e->target = up + utf8(to); s.bytes -= e->size; e->size = 0; } }
}
inline wstring leaf(wstring p) { while (p.size() > 3 && p.back() == L'\\') p.pop_back(); const size_t i = p.find_last_of(L'\\'); return i == wstring::npos ? p : p.substr(i + 1); }
// The first app of this kind below a folder, nearest first. Links are not followed.
inline wstring findApp(const wstring& top, std::vector<wstring>* images) {
	if (isFile(top + L"\\" + kMain)) return top; std::vector<std::pair<wstring, int>> todo{{top, 0}}; const ULONGLONG until = GetTickCount64() + 20000;
	for (size_t i = 0; i < todo.size() && GetTickCount64() < until; i++) {
		const auto [dir, depth] = todo[i]; WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileExW((raw(dir) + L"\\*").c_str(), FindExInfoBasic, &f, FindExSearchNameMatch, nullptr, FIND_FIRST_EX_LARGE_FETCH); if (h == INVALID_HANDLE_VALUE) continue; wstring hit;
		do {
			const wstring name = f.cFileName, p = dir + L"\\" + name; if (name == L"." || name == L"..") continue;
			if (!(f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) { if (images && lower(name).ends_with(L".dmg")) images->push_back(p); continue; }
			if (f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) continue; if (isFile(p + L"\\" + kMain)) { hit = p; break; }
			if (depth < 5 && !lower(name).ends_with(L".app")) todo.push_back({p, depth + 1});
		} while (FindNextFileW(h, &f));
		FindClose(h); if (!hit.empty()) return hit;
	}
	return L"";
}
inline string itemText(const seven::Volume& v, UINT32 index) { string r; auto* t = new seven::Taker; t->begin = [&](UINT32) { return [&](const void* b, UINT32 n) { r.append((const char*)b, n); return r.size() < (1u << 27); }; }; t->end = [](UINT32, bool good) { return good; }; const bool fine = v.files->Take(&index, 1, 0, t) == S_OK; t->Release(); return fine ? r : ""; }

inline void describe(Source& s, const string& info) {
	const auto p = plist(info); auto get = [&](const char* k) { auto i = p.find(k); return i == p.end() ? string() : i->second; };
	if (get("CFBundleIdentifier") != "com.apple.logic10") throw Failure{Fault::NotLogic, s.name}; s.version = wide(get("CFBundleShortVersionString")); s.build = wide(get("CFBundleVersion"));
	if (s.version != L"13.0" && s.version.rfind(L"13.0.", 0) != 0) throw Failure{Fault::Version, s.version};
}
inline bool fromImage(Source& s, const wstring& path) {
	std::vector<seven::Volume> vols; try { vols = seven::volumes(raw(path)); } catch (const std::exception&) { throw Failure{Fault::Read, path}; }
	for (size_t n = 0; n < vols.size(); n++) {
		auto items = vols[n].list(); const wstring tail = wstring(L"\\") + kMain; wstring root; for (auto& i : items) if (!i.dir && i.path.ends_with(tail) && (root.empty() || i.path.size() < root.size() + tail.size())) root = i.path.substr(0, i.path.size() - tail.size()); if (root.empty()) continue;
		string info; for (auto& i : items) {
			if (i.path.size() <= root.size() + 1 || i.path.compare(0, root.size(), root) || i.path[root.size()] != L'\\') continue; Entry e; const wstring rel = i.path.substr(root.size() + 1); if (leaf(rel) == L".DS_Store") continue;
			for (size_t at = 0; at <= rel.size();) { const size_t end = std::min(rel.find(L'\\', at), rel.size()); const wstring part = rel.substr(at, end - at); if (part.empty() || part == L"." || part == L"..") throw Failure{Fault::Damaged, rel}; e.to += (at ? L"\\" : L"") + stored(part); at = end + 1; }
			e.index = i.index; e.volume = int(n); e.dir = i.dir; e.link = i.link; e.size = i.link ? 0 : i.size; if (i.link) e.target = i.target.empty() ? itemText(vols[n], i.index) : utf8(i.target); if (!i.dir) s.bytes += e.size; if (e.to == L"Contents\\Info.plist") info = itemText(vols[n], i.index); s.entries.push_back(std::move(e));
		}
		s.volumes = std::move(vols); s.image = true; s.path = path; describe(s, info); return true;
	}
	return false;
}
// What a personal setup carries at its end: 0 the user's Logic Pro, 1 more for the Windows part (their fonts). Empty when there is nothing.
inline wstring carried(int which) { wchar_t b[32768]; const DWORD n = GetModuleFileNameW(nullptr, b, 32768); const wstring me = wstring(b, n) + L"*" + std::to_wstring(which); try { seven::Ref<seven::InSeek> f(new seven::File(raw(me))); return me; } catch (const std::exception&) { return L""; } }
// What was given: throws a Failure when there is no Logic Pro that fits.
inline Source identify(const wstring& given) {
	Source s; s.given = given; s.name = leaf(given); wstring path = given; while (path.size() > 3 && (path.back() == L'\\' || path.back() == L'/')) path.pop_back(); std::replace(path.begin(), path.end(), L'/', L'\\');
	if (path.find(L'*') != wstring::npos) { s.name = L"Logic Pro"; if (!fromImage(s, path)) throw Failure{Fault::Read, s.name}; return s; } // (this setup carries it)
	if (isFile(path)) { if (!fromImage(s, path)) throw Failure{Fault::NotLogic, s.name}; return s; }
	if (!isDir(path)) throw Failure{Fault::Read, given}; std::vector<wstring> images; const wstring app = findApp(path, &images);
	if (!app.empty()) { s.path = app; describe(s, slurp(app + L"\\Contents\\Info.plist")); walk(app, s.entries, s.bytes); if (isFile(app.substr(0, app.find_last_of(L'\\') + 1) + L"Runtime\\installed.txt")) secondNames(s); return s; } // (lost links: restoreLinks)
	for (size_t i = 0; i < images.size() && i < 8; i++) if (fromImage(s, images[i])) return s;
	throw Failure{Fault::NotLogic, s.name};
}

// ---------------------------------------------------------------- writing
struct Progress { std::atomic<bool> stop{false}; std::atomic<UINT64> done{0}; UINT64 total = 1; std::atomic<int> phase{0}; double share() const { return std::min(1.0, double(done) / double(total)); } };
struct Written { std::mutex lock; std::unordered_map<wstring, Digest> sums; std::map<wstring, wstring> links; };
inline void removeTree(const wstring& p, Progress* say = nullptr) { // links are taken away, never followed
	WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((raw(p) + L"\\*").c_str(), &f); if (h != INVALID_HANDLE_VALUE) { do { const wstring n = f.cFileName; if (n == L"." || n == L"..") continue; const wstring c = p + L"\\" + n; if (say) say->done++; if (f.dwFileAttributes & FILE_ATTRIBUTE_READONLY) SetFileAttributesW(raw(c).c_str(), FILE_ATTRIBUTE_NORMAL);
		if (!(f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) DeleteFileW(raw(c).c_str()); else if (f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) RemoveDirectoryW(raw(c).c_str()); else removeTree(c, say); } while (FindNextFileW(h, &f)); FindClose(h); }
	RemoveDirectoryW(raw(p).c_str());
}
inline void junction(const wstring& at, const wstring& target) {
	makeDirs(at); HANDLE h = CreateFileW(raw(at).c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr); if (h == INVALID_HANDLE_VALUE) throw Failure{Fault::Write, at};
	const wstring sub = L"\\??\\" + target; const WORD a = WORD(sub.size() * 2), b = WORD(target.size() * 2); std::vector<BYTE> d(16 + a + 2 + b + 2); *(DWORD*)d.data() = IO_REPARSE_TAG_MOUNT_POINT; *(WORD*)&d[4] = WORD(d.size() - 8); WORD* w = (WORD*)&d[8]; w[0] = 0; w[1] = a; w[2] = WORD(a + 2); w[3] = b; memcpy(&d[16], sub.data(), a); memcpy(&d[16 + a + 2], target.data(), b);
	DWORD n = 0; const BOOL good = DeviceIoControl(h, FSCTL_SET_REPARSE_POINT, d.data(), DWORD(d.size()), nullptr, 0, &n, nullptr); CloseHandle(h); if (!good) throw Failure{Fault::Write, at};
}
struct Target { HANDLE h = INVALID_HANDLE_VALUE; explicit Target(const wstring& p) { h = CreateFileW(raw(p).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr); if (h == INVALID_HANDLE_VALUE) throw Failure{GetLastError() == ERROR_DISK_FULL ? Fault::Space : Fault::Write, p}; } Target(const Target&) = delete; ~Target() { CloseHandle(h); }
	bool write(const void* b, DWORD n) { DWORD k = 0; return WriteFile(h, b, n, &k, nullptr) && k == n; } };
// All files of the source, by several threads, each with its own look into the image.
inline void copyFiles(const Source& s, const wstring& to, Progress& p, Written& out) {
	for (auto& e : s.entries) if (e.dir && !e.link) makeDirs(to + L"\\" + e.to);
	std::vector<const Entry*> files; for (auto& e : s.entries) if (!e.dir && !e.link) files.push_back(&e); std::sort(files.begin(), files.end(), [&](auto a, auto b) { return s.image ? a->index < b->index : a->to < b->to; });
	const unsigned n = std::clamp(std::thread::hardware_concurrency() / 2, 2u, 8u); std::atomic<size_t> next{0}; std::atomic<bool> bad{false}; Failure first{Fault::None, L""}; std::mutex one; auto failed = [&](const Failure& f) { std::lock_guard l(one); if (!bad.exchange(true)) first = f; };
	auto keep = [&](const wstring& name, Sha& sha) { const Digest d = sha.done(); std::lock_guard l(out.lock); out.sums[name] = d; };
	std::vector<std::thread> crew; for (unsigned t = 0; t < n; t++) crew.emplace_back([&] { try {
		Sha sha; std::vector<BYTE> buffer(1 << 20); std::vector<seven::Volume> own; if (s.image) { own = seven::volumes(raw(s.path)); if (own.size() != s.volumes.size()) throw Failure{Fault::Read, s.path}; }
		while (!bad && !p.stop) {
			if (!s.image) { const size_t i = next++; if (i >= files.size()) break; const Entry& e = *files[i]; HANDLE h = CreateFileW(raw(e.from).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr); if (h == INVALID_HANDLE_VALUE) throw Failure{Fault::Read, e.from};
				struct Close { HANDLE h; ~Close() { CloseHandle(h); } } close{h}; Target o(to + L"\\" + e.to); for (DWORD k = 0;;) { if (!ReadFile(h, buffer.data(), DWORD(buffer.size()), &k, nullptr)) throw Failure{Fault::Read, e.from}; if (!k) break; sha.add(buffer.data(), k); if (!o.write(buffer.data(), k)) throw Failure{GetLastError() == ERROR_DISK_FULL ? Fault::Space : Fault::Write, e.to}; p.done += k; if (p.stop) return; } keep(e.to, sha); continue; }
			const size_t from = next.fetch_add(200); if (from >= files.size()) break; const size_t end = std::min(from + 200, files.size()); // (neighbours lie next to each other in the image)
			for (int v = 0; v < int(own.size()); v++) { std::vector<UINT32> index; std::map<UINT32, const Entry*> which; for (size_t i = from; i < end; i++) if (files[i]->volume == v) { index.push_back(files[i]->index); which[files[i]->index] = files[i]; } if (index.empty()) continue;
				std::unique_ptr<Target> o; Failure fault{Fault::None, L""}; UINT64 size = 0; size_t got = 0; auto* t = new seven::Taker;
				t->begin = [&](UINT32 i) -> std::function<bool(const void*, UINT32)> { try { o = std::make_unique<Target>(to + L"\\" + which.at(i)->to); } catch (const Failure& f) { fault = f; return {}; } size = 0; return [&](const void* b, UINT32 k) { sha.add(b, k); size += k; p.done += k; if (!o->write(b, k)) { fault = {GetLastError() == ERROR_DISK_FULL ? Fault::Space : Fault::Write, L""}; return false; } return !p.stop && !bad; }; };
				t->end = [&](UINT32 i, bool good) { const Entry& e = *which.at(i); o.reset(); if (!good || size != e.size) { fault = {Fault::Damaged, e.to}; return false; } keep(e.to, sha); got++; return true; };
				const HRESULT r = own[v].files->Take(index.data(), UINT32(index.size()), 0, t); o.reset(); t->Release(); if (p.stop) return; if (fault.what != Fault::None) throw fault; if (r != S_OK || got != index.size()) throw Failure{Fault::Read, s.path}; }
		} } catch (const Failure& f) { failed(f); } catch (const std::exception& e) { failed({Fault::Read, wide(e.what())}); } });
	for (auto& t : crew) t.join(); if (p.stop) throw Failure{Fault::Cancelled, L""}; if (bad) throw first;
}
// Links: a folder becomes a junction (it names the place where the app will lie in the end), a file a second name of the same file.
inline void restoreLinks(Source& s) {
	std::map<wstring, std::set<wstring>> inside; std::set<wstring> there; for (auto& e : s.entries) { there.insert(lower(e.to)); const size_t v = e.to.find(L".framework\\Versions\\A\\"); if (v != wstring::npos && e.to.find(L'\\', v + 22) == wstring::npos) inside[e.to.substr(0, v + 10)].insert(e.to.substr(v + 22)); }
	auto add = [&](const wstring& at, const string& target) { if (there.count(lower(at))) return; Entry e; e.to = at; e.dir = e.link = true; e.target = target; s.entries.push_back(e); };
	for (auto& [f, names] : inside) { add(f + L"\\Versions\\Current", "A"); for (auto& n : names) if (n != L"_CodeSignature") add(f + L"\\" + n, "Versions/Current/" + utf8(n)); }
}
// The lists name the links as well: what got lost on the way is made again.
inline wstring storedPath(const string& name) { const wstring n = wide(name); wstring r; for (size_t at = 0; at <= n.size();) { const size_t e = std::min(n.find(L'/', at), n.size()); r += (at ? L"\\" : L"") + stored(n.substr(at, e - at)); at = e + 1; } return r; }
inline void listedLinks(Source& s, const wstring& app, const Written& w) {
	const wstring mark = L"_CodeSignature\\CodeResources"; std::set<wstring> there; for (auto& e : s.entries) there.insert(lower(e.to));
	for (auto& [name, sum] : w.sums) if (name.ends_with(mark)) for (auto& l : listed(slurp(app + L"\\" + name))) if (!l.link.empty()) { Entry e; e.to = name.substr(0, name.size() - mark.size()) + storedPath(l.name); e.link = true; e.target = l.link; if (there.insert(lower(e.to)).second) s.entries.push_back(e); }
}
inline void makeLinks(const Source& s, const wstring& now, const wstring& later, Written& out, bool lax = false) {
	std::map<wstring, string> links; for (auto& e : s.entries) if (e.link) links[lower(e.to)] = e.target;
	auto resolve = [&](const wstring& at, const string& target) { // the real place, below the app
		wstring where = at.substr(0, at.find_last_of(L'\\') == wstring::npos ? 0 : at.find_last_of(L'\\')); wstring rest = wide(target); int turns = 0; if (rest.empty() || rest[0] == L'/') throw Failure{Fault::Damaged, at};
		while (!rest.empty()) { const size_t e = std::min(rest.find(L'/'), rest.size()); const wstring part = stored(rest.substr(0, e)); rest = e < rest.size() ? rest.substr(e + 1) : L""; if (part.empty() || part == L".") continue; if (part == L"..") { if (where.empty()) throw Failure{Fault::Damaged, at}; const size_t i = where.find_last_of(L'\\'); where = i == wstring::npos ? L"" : where.substr(0, i); continue; }
			const wstring next = where.empty() ? part : where + L"\\" + part; if (auto l = links.find(lower(next)); l != links.end()) { if (++turns > 40) throw Failure{Fault::Damaged, at}; rest = wide(l->second) + (rest.empty() ? L"" : L"/" + rest); continue; } where = next; }
		return where; };
	for (auto& e : s.entries) if (e.link) try { const wstring real = resolve(e.to, e.target), at = now + L"\\" + e.to; out.links[e.to] = real; const size_t up = at.find_last_of(L'\\'); makeDirs(at.substr(0, up));
		if (isDir(now + L"\\" + real)) junction(at, later + L"\\" + real); else if (isFile(now + L"\\" + real)) { if (!CreateHardLinkW(raw(at).c_str(), raw(now + L"\\" + real).c_str(), nullptr) && !CopyFileW(raw(now + L"\\" + real).c_str(), raw(at).c_str(), TRUE)) throw Failure{Fault::Write, e.to}; } else throw Failure{Fault::Damaged, e.to}; } catch (const Failure&) { if (!lax) throw; } // (lax: a link that leads nowhere is left out)
}
// Nothing missing, nothing broken: every file that the bundles list is there with the content they name.
inline size_t compare(const wstring& app, const Written& w) {
	size_t checked = 0; const wstring mark = L"_CodeSignature\\CodeResources"; std::unordered_map<wstring, const Digest*> have; for (auto& [n, d] : w.sums) have[lower(n)] = &d;
	for (auto& [name, sum] : w.sums) { if (!name.ends_with(mark)) continue; const wstring base = name.substr(0, name.size() - mark.size());
		for (auto& l : listed(slurp(app + L"\\" + name))) { const wstring rel = storedPath(l.name);
			if (l.hashed) { const auto i = have.find(lower(base + rel)); if (i == have.end()) { if (l.optional || w.links.count(base + rel) || isFile(app + L"\\" + base + rel)) continue; throw Failure{Fault::Damaged, base + rel}; } if (*i->second != l.sum) throw Failure{Fault::Damaged, base + rel}; checked++; }
			else if (!l.optional && GetFileAttributesW(raw(app + L"\\" + base + rel).c_str()) == INVALID_FILE_ATTRIBUTES) throw Failure{Fault::Damaged, base + rel}; } }
	const string head = slurp(app + L"\\" + kMain); bool intel = false; const BYTE* b = (const BYTE*)head.data(); auto be = [&](size_t i) { return UINT32(b[i]) << 24 | b[i + 1] << 16 | b[i + 2] << 8 | b[i + 3]; };
	if (head.size() > 4096) { if (be(0) == 0xCAFEBABE) for (UINT32 i = 0; i < std::min(be(4), 8u); i++) intel |= be(8 + 20 * i) == 0x01000007; else intel = be(0) == 0xCFFAEDFE && be(4) == 0x07000001; } if (!intel) throw Failure{Fault::Damaged, kMain}; return checked;
}
}
