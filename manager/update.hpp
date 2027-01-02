// New versions: the newest release on GitHub, its setup loaded and compared with the checksum GitHub names, then started. Nothing is sent but the question itself.
#pragma once
#include "mac.hpp"
#include "../setup/version.h"
#include <winhttp.h>
#include <bcrypt.h>
#pragma comment(lib, "winhttp.lib")
namespace update {
using std::string; using std::wstring;
constexpr const wchar_t* kAsk = L"https://api.github.com/repos/cyb3rgull/LogicBridge/releases/latest"; constexpr const char *kFrom = "https://github.com/cyb3rgull/LogicBridge/releases/download/", *kName = "LogicBridge.Setup.exe"; constexpr UINT64 kMost = 1ull << 30;
enum class Fault { None, Offline, Damaged, Space, Cancelled };
struct Stop { Fault what; string detail; };
struct Found { string version, url, sum; UINT64 size = 0; };

// As much of JSON as the answer needs: the values by their paths ("assets/0/name"). Anything odd ends in nothing found.
struct Json {
	const string& t; size_t i = 0; int depth = 0; std::map<string, string> all; explicit Json(const string& text) : t(text) { value(""); space(); if (i != t.size()) bad(); }
	[[noreturn]] static void bad() { throw Stop{Fault::Offline, "not understood"}; }
	void space() { while (i < t.size() && (t[i] == ' ' || t[i] == '\n' || t[i] == '\r' || t[i] == '\t')) i++; }
	char peek() { space(); if (i >= t.size()) bad(); return t[i]; }
	string text() {
		if (peek() != '"') bad(); string r; for (i++;; i++) { if (i >= t.size()) bad(); const char c = t[i]; if (c == '"') { i++; return r; } if (c != '\\') { r += c; continue; } if (++i >= t.size()) bad();
			switch (t[i]) { case 'n': r += '\n'; break; case 'r': r += '\r'; break; case 't': r += '\t'; break; case 'b': case 'f': break; case 'u': if (i + 4 >= t.size()) bad(); i += 4; r += '?'; break; default: r += t[i]; } } }
	void value(const string& at) {
		if (++depth > 40) bad(); const char c = peek(); const string in = at.empty() ? "" : at + "/";
		if (c == '{' || c == '[') { const char end = c == '{' ? '}' : ']'; i++; if (peek() == end) i++; else for (int n = 0;; n++) { string key = std::to_string(n); if (c == '{') { key = text(); if (peek() != ':') bad(); i++; } value(in + key); const char d = peek(); i++; if (d == end) break; if (d != ',') bad(); } }
		else if (c == '"') all[at] = text(); else { const size_t a = i; while (i < t.size() && !strchr(",]} \n\r\t", t[i])) i++; if (a == i) bad(); all[at] = t.substr(a, i - a); }
		depth--; }
	string get(const string& k) const { const auto f = all.find(k); return f == all.end() ? "" : f->second; }
};
// "0.574.1" after "0.574", "0.1000" after "0.999": number by number.
inline std::vector<int> numbers(const string& v) { std::vector<int> r; for (size_t i = 0; i < v.size();) if (isdigit((unsigned char)v[i])) { int n = 0; for (; i < v.size() && isdigit((unsigned char)v[i]); i++) n = std::min(n, 99999999) * 10 + (v[i] - '0'); r.push_back(n); } else i++; while (!r.empty() && !r.back()) r.pop_back(); return r; }
inline bool newer(const string& a, const string& b) { return numbers(a) > numbers(b); }
inline string mine() { if (char v[32]; GetEnvironmentVariableA("LB_MANAGER_VERSION", v, 32) - 1u < 31u) return v; return LB_VERSION_A; } // (tests: another version than this one's)

// A build for the tests alone (update.py): another address, a wrong checksum, the setup that is being tested instead of the published one.
#ifdef UPDATE_TEST
inline wstring test(const wchar_t* n) { wchar_t v[1024]; const DWORD k = GetEnvironmentVariableW(n, v, 1024); return k && k < 1024 ? wstring(v, k) : L""; }
#else
inline wstring test(const wchar_t*) { return L""; }
#endif
struct Net { HINTERNET h = nullptr; Net(HINTERNET x) : h(x) { if (!h) throw Stop{Fault::Offline, "error " + std::to_string(GetLastError())}; } Net(const Net&) = delete; ~Net() { WinHttpCloseHandle(h); } operator HINTERNET() const { return h; } };
// Everything that `url` gives, piece by piece.
template <class F> void load(const wstring& url, const std::atomic<bool>& stop, UINT64 most, F&& take) {
	wchar_t host[256], path[2048], more[2048]; URL_COMPONENTS u{sizeof u}; u.lpszHostName = host; u.dwHostNameLength = 256; u.lpszUrlPath = path; u.dwUrlPathLength = 2048; u.lpszExtraInfo = more; u.dwExtraInfoLength = 2048; if (!WinHttpCrackUrl(url.c_str(), 0, 0, &u) || u.nScheme != INTERNET_SCHEME_HTTPS) throw Stop{Fault::Offline, "address"};
	const Net s(WinHttpOpen(L"LogicBridge-Manager", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nullptr, nullptr, 0)); WinHttpSetTimeouts(s, 8000, 8000, 15000, 20000); const Net c(WinHttpConnect(s, host, u.nPort, 0)); const Net r(WinHttpOpenRequest(c, L"GET", (wstring(path) + more).c_str(), nullptr, nullptr, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE)); // (WinHTTP follows a redirection, but never from https to http)
	auto good = [&](BOOL b) { if (stop) throw Stop{Fault::Cancelled, ""}; if (!b) throw Stop{Fault::Offline, "error " + std::to_string(GetLastError())}; };
	good(WinHttpSendRequest(r, nullptr, 0, nullptr, 0, 0, 0)); good(WinHttpReceiveResponse(r, nullptr)); DWORD code = 0, n = sizeof code; good(WinHttpQueryHeaders(r, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nullptr, &code, &n, nullptr)); if (code != 200) throw Stop{Fault::Offline, "answer " + std::to_string(code)};
	std::vector<char> b(1 << 16); for (UINT64 got = 0;;) { DWORD k = 0; good(WinHttpReadData(r, b.data(), DWORD(b.size()), &k)); if (!k) break; if ((got += k) > most) throw Stop{Fault::Damaged, "too long"}; take(b.data(), k); }
}
inline Found newest(const std::atomic<bool>& stop) {
	string t; const wstring other = test(L"LB_MANAGER_ASK"); load(other.empty() ? wstring(kAsk) : other, stop, 4 << 20, [&](const char* b, DWORD n) { t.append(b, n); }); const Json j(t); Found f; f.version = j.get("tag_name"); if (!f.version.empty() && f.version[0] == 'v') f.version.erase(0, 1);
	if (f.version.empty() || f.version.size() > 20 || f.version.find_first_not_of("0123456789.") != string::npos) Json::bad();
	for (int i = 0; i < 50; i++) { const string a = "assets/" + std::to_string(i) + "/"; if (j.get(a + "name") != kName) continue; const string url = j.get(a + "browser_download_url"), sum = j.get(a + "digest"), size = j.get(a + "size"); // (only from this project's own releases, and only with a checksum)
		if (url.rfind(kFrom, 0) == 0 && url.find("..") == string::npos && sum.size() == 71 && sum.rfind("sha256:", 0) == 0) { f.url = url; f.sum = sum.substr(7); f.size = strtoull(size.c_str(), nullptr, 10); } }
	if (!test(L"LB_MANAGER_SUM").empty()) f.sum[0] ^= 1;
	return f;
}
inline wstring folder() { wchar_t d[MAX_PATH + 1]; GetTempPathW(MAX_PATH + 1, d); return wstring(d) + L"LogicBridge-Update"; }
inline string sumOf(const wstring& file, UINT64& size) {
	size = 0; HANDLE h = CreateFileW(file.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr); if (h == INVALID_HANDLE_VALUE) return ""; BCRYPT_ALG_HANDLE a = nullptr; BCRYPT_HASH_HANDLE k = nullptr; BCryptOpenAlgorithmProvider(&a, BCRYPT_SHA256_ALGORITHM, nullptr, 0); BCryptCreateHash(a, &k, nullptr, 0, nullptr, 0, 0);
	std::vector<BYTE> b(1 << 20); DWORD n = 0; bool good = true; while ((good = ReadFile(h, b.data(), DWORD(b.size()), &n, nullptr)) && n) { BCryptHashData(k, b.data(), n, 0); size += n; } CloseHandle(h); BYTE d[32]{}; BCryptFinishHash(k, d, 32, 0); BCryptDestroyHash(k); BCryptCloseAlgorithmProvider(a, 0);
	string r; for (BYTE x : d) { char c[3]; sprintf_s(c, "%02x", x); r += c; } return good ? r : "";
}
inline bool whole(const wstring& file, const Found& f) { UINT64 size = 0; const string sum = sumOf(file, size); return size == f.size && sum == f.sum; }
// The setup of that release, whole and with the right checksum, or a Stop.
inline wstring fetch(const Found& f, engine::Progress& p) {
	const wstring dir = folder(), file = dir + L"\\" + engine::wide(kName), part = file + L".part"; if (f.url.empty() || !f.size || f.size > kMost) throw Stop{Fault::Damaged, "no setup in it"};
	p.total = f.size; if (whole(file, f)) { p.done = f.size; return file; } engine::removeTree(dir); engine::makeDirs(dir); if (engine::freeSpace(dir) < f.size + (64 << 20)) throw Stop{Fault::Space, ""};
	HANDLE h = CreateFileW(part.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr); if (h == INVALID_HANDLE_VALUE) throw Stop{Fault::Space, ""};
	try { load(engine::wide(f.url), p.stop, f.size, [&](const char* b, DWORD n) { DWORD k = 0; if (!WriteFile(h, b, n, &k, nullptr) || k != n) throw Stop{Fault::Space, ""}; p.done += n; }); } catch (...) { CloseHandle(h); engine::removeTree(dir); throw; }
	CloseHandle(h); if (!whole(part, f) || !MoveFileExW(part.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING)) { engine::removeTree(dir); throw Stop{Fault::Damaged, "checksum"}; } return file;
}
// The setup goes on by itself, as soon as this window is closed, with Logic Pro as it is installed here.
inline bool begin(wstring setup, const mac::Place& at, bool icon, bool own, bool projects) {
	if (const wstring t = test(L"LB_MANAGER_SETUP"); !t.empty()) setup = t;
	wstring line = L"\"" + setup + L"\" --update \"" + at.target + L"\" " + (icon ? L"1" : L"0") + (own ? L"1" : L"0") + (projects ? L"1" : L"0"); STARTUPINFOW si{sizeof si}; PROCESS_INFORMATION pi{};
	if (!CreateProcessW(setup.c_str(), line.data(), nullptr, nullptr, FALSE, 0, nullptr, folder().c_str(), &si, &pi)) return false; AllowSetForegroundWindow(pi.dwProcessId); CloseHandle(pi.hThread); CloseHandle(pi.hProcess); return true;
}
}
