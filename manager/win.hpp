// The Windows plug-ins (VST3) as the last check found them: a look into its list (runtime/lb_vst3.hpp writes it), and the way to have one checked again.
#pragma once
#include "mac.hpp"
namespace win {
using std::string; using std::wstring;
struct Plug { wstring path; string name, vendor, why; };
struct List { bool known = false; int good = 0; std::vector<Plug> bad; };
inline wstring store(const mac::Place& at) { return at.data + L"\\vst3-v1.txt"; }
inline List read(const mac::Place& at) {
	List r; const string all = engine::slurp(store(at)); r.known = !all.empty(); wstring path; std::map<string, std::pair<string, string>> names;
	for (auto& l : mac::cut(all, '\n')) { auto f = mac::cut(l); f.resize(6); if (f[0] == "file") { path = engine::wide(f[3]); names.clear(); } else if (f[0] == "class") names[f[1]] = {f[2], f[3]};
		else if (f[0] == "check") { if (f[2] == "0") r.good++; else r.bad.push_back({path, names[f[1]].first, names[f[1]].second, f[4]}); }
		else if (f[0] == "failed" && f[1].find("holds no plug-in") == string::npos) { wstring n = engine::leaf(path); if (n.size() > 5) n.resize(n.size() - 5); r.bad.push_back({path, engine::utf8(n), "", f[1]}); } }
	std::sort(r.bad.begin(), r.bad.end(), [](auto& a, auto& b) { return _stricmp(a.name.c_str(), b.name.c_str()) < 0; }); return r;
}
inline void forget(const mac::Place& at, const wstring& path) { // nothing is known of this file any more (empty: of all), so the next look checks it as a new one
	if (path.empty()) { MoveFileExW(engine::raw(store(at)).c_str(), engine::raw(store(at) + L".old").c_str(), MOVEFILE_REPLACE_EXISTING); return; }
	string r; bool skip = false; for (auto& l : mac::cut(engine::slurp(store(at)), '\n')) { if (l.empty()) continue; if (auto f = mac::cut(l); f[0] == "file") skip = f.size() > 3 && engine::lower(engine::wide(f[3])) == engine::lower(path); if (!skip) r += l + "\n"; } engine::put(store(at), r);
}
// Looks for new plug-ins and checks them (bin\lbvst3scan.exe, as at the start of Logic).
inline bool look(const mac::Place& at, std::atomic<bool>& stop, const std::function<void(int, int, const string&)>& say) {
	SetEnvironmentVariableW(L"LB_VST3_CACHE", store(at).c_str()); SetEnvironmentVariableW(L"LB_DATA_HOME", at.data.c_str()); SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE}; HANDLE r = nullptr, w = nullptr; CreatePipe(&r, &w, &sa, 0); SetHandleInformation(r, HANDLE_FLAG_INHERIT, 0); HANDLE nul = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, nullptr);
	wstring line = L"\"" + at.root + L"\\bin\\lbvst3scan.exe\" --refresh --progress"; STARTUPINFOW si{sizeof si}; si.dwFlags = STARTF_USESTDHANDLES; si.hStdOutput = w; si.hStdError = nul; PROCESS_INFORMATION pi{}; const BOOL good = CreateProcessW(nullptr, line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, at.root.c_str(), &si, &pi); CloseHandle(w); CloseHandle(nul); if (!good) { CloseHandle(r); return false; }
	string t; for (;;) { DWORD n = 0; char b[4096]; if (!PeekNamedPipe(r, nullptr, 0, nullptr, &n, nullptr)) break; if (n) { DWORD k = 0; if (!ReadFile(r, b, std::min<DWORD>(n, sizeof b), &k, nullptr)) break; t.append(b, k); size_t e; while ((e = t.find('\n')) != string::npos) { auto f = mac::cut(t.substr(0, e)); t.erase(0, e + 1); if (f.size() > 3 && f[0] == "progress") say(atoi(f[1].c_str()), atoi(f[2].c_str()), f[3]); } continue; }
		if (WaitForSingleObject(pi.hProcess, 40) == WAIT_OBJECT_0) { PeekNamedPipe(r, nullptr, 0, nullptr, &n, nullptr); if (!n) break; } if (stop) { TerminateProcess(pi.hProcess, 124); break; } }
	WaitForSingleObject(pi.hProcess, 10000); CloseHandle(pi.hThread); CloseHandle(pi.hProcess); CloseHandle(r); return !stop;
}
}
