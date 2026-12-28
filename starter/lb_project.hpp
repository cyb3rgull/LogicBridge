// LogicBridge: a Logic project is a folder. Explorer shows it with the icon of a project (R555): a hidden desktop.ini in it names the icon.
// Only where the user asked for it: the icon lies in %LOCALAPPDATA%\LogicBridge ("Logic Pro 13.exe" --integrate puts it there and tells Windows
// that a double click opens such a folder in Logic; --disintegrate takes all of it back). Used by the starter and by the runtime, which marks what
// Logic saves a few seconds later. An installed Logic Pro has a folder of its own for this (LB_DATA_HOME, set by the starter). The project itself stays as it is, also its date.
#pragma once
#include <windows.h>
#include <shlobj.h>
#include <condition_variable>
#include <map>
#include <mutex>
#include <string>
#include <thread>
namespace lb_project {
// (GetEnvironmentVariableW, not _wgetenv: the starter sets it in its own process, and the C library keeps a copy from before)
inline std::wstring Home() { if (wchar_t own[1024]; GetEnvironmentVariableW(L"LB_DATA_HOME", own, 1024) - 1 < 1023) return own; PWSTR p = nullptr; std::wstring r; if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &p)) && p) r = std::wstring(p) + L"\\LogicBridge"; CoTaskMemFree(p); return r; }
inline const std::wstring& Icon() { static const std::wstring f = Home() + L"\\LogicProjekt.ico"; return f; }
inline std::wstring List() { return Home() + L"\\projects.txt"; } // the projects that carry a mark (UTF-16, one per line)
inline bool Integrated() { return GetFileAttributesW(Icon().c_str()) != INVALID_FILE_ATTRIBUTES; }
inline bool Named(const std::wstring& p) { return p.size() > 7 && _wcsicmp(p.c_str() + p.size() - 7, L".logicx") == 0; }
inline bool Own() { return GetEnvironmentVariableW(L"LB_DATA_HOME", nullptr, 0) > 1; } // an installed Logic Pro
inline std::wstring Text() { return std::wstring(Own() ? L"\xFEFF; Logic Pro" : L"\xFEFF; LogicBridge") + L"\r\n[.ShellClassInfo]\r\nIconResource=" + Icon() + L",0\r\nInfoTip=Logic Pro-Projekt\r\n"; }
inline std::wstring Read(const std::wstring& f)
{
	std::wstring r; HANDLE h = CreateFileW(f.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, 0, nullptr);
	if (h == INVALID_HANDLE_VALUE) return r;
	wchar_t b[2048]; DWORD n = 0; if (ReadFile(h, b, sizeof b, &n, nullptr)) r.assign(b, n / 2);
	CloseHandle(h); return r;
}
// Marks the folder (or takes the mark away). Answers whether something was changed.
inline bool Mark(std::wstring p, bool on = true)
{
	while (p.size() > 3 && (p.back() == L'\\' || p.back() == L'/')) p.pop_back();
	const DWORD a = GetFileAttributesW(p.c_str()), in = GetFileAttributesW((p + L"\\Alternatives").c_str());
	if (!Named(p) || a == INVALID_FILE_ATTRIBUTES || !(a & FILE_ATTRIBUTE_DIRECTORY) || (a & FILE_ATTRIBUTE_REPARSE_POINT) || in == INVALID_FILE_ATTRIBUTES || !(in & FILE_ATTRIBUTE_DIRECTORY)) return false;
	const std::wstring f = p + L"\\desktop.ini", text = Text(); const DWORD had = GetFileAttributesW(f.c_str()); const bool there = had != INVALID_FILE_ATTRIBUTES;
	const std::wstring now = there ? Read(f) : std::wstring();
	if (there && now.rfind(L"\xFEFF; Logic", 0) != 0) return false; // (somebody else's)
	if (there && now.find(L"=" + Icon() + L",") == std::wstring::npos) { // the mark of another Logic Pro on this computer: it stays as long as that one is there
		const size_t i = now.find(L"IconResource="), e = i == std::wstring::npos ? i : now.find(L",0", i);
		if (!on || (e != std::wstring::npos && GetFileAttributesW(now.substr(i + 13, e - i - 13).c_str()) != INVALID_FILE_ATTRIBUTES)) return false;
	}
	if (on && now == text && (a & FILE_ATTRIBUTE_SYSTEM) && (had & FILE_ATTRIBUTE_HIDDEN)) return false;
	if (!on && !there) return false;
	HANDLE d = CreateFileW(p.c_str(), FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
	FILETIME made{}, used{}, changed{}; const bool times = d != INVALID_HANDLE_VALUE && GetFileTime(d, &made, &used, &changed); bool good = false;
	if (there) SetFileAttributesW(f.c_str(), FILE_ATTRIBUTE_NORMAL);
	if (on) {
		HANDLE h = CreateFileW(f.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM, nullptr); DWORD n = 0;
		if (h != INVALID_HANDLE_VALUE) { good = WriteFile(h, text.data(), DWORD(text.size() * 2), &n, nullptr) != 0; CloseHandle(h); }
		if (good) SetFileAttributesW(p.c_str(), a | FILE_ATTRIBUTE_SYSTEM); // (tells Explorer to look into desktop.ini)
	} else if ((good = DeleteFileW(f.c_str()) != 0)) SetFileAttributesW(p.c_str(), a & ~DWORD(FILE_ATTRIBUTE_SYSTEM));
	if (d != INVALID_HANDLE_VALUE) { if (times) SetFileTime(d, nullptr, nullptr, &changed); CloseHandle(d); }
	if (good && on) { // (noted, so that the mark can be taken away again wherever the project lies)
		HANDLE h = CreateFileW(List().c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr); const std::wstring line = p + L"\n"; DWORD n = 0;
		if (h != INVALID_HANDLE_VALUE) { WriteFile(h, line.data(), DWORD(line.size() * 2), &n, nullptr); CloseHandle(h); }
	}
	if (good) SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW | SHCNF_FLUSHNOWAIT, p.c_str(), nullptr);
	return good;
}
// A folder with the name of a project was made or got its name: it is marked when it has rested for some seconds.
inline void Later(std::wstring p)
{
	while (p.size() > 3 && (p.back() == L'\\' || p.back() == L'/')) p.pop_back();
	if (!Named(p) || !Integrated()) return;
	for (auto& c : p) if (c == L'/') c = L'\\';
	struct Queue { std::mutex lock; std::condition_variable news; std::map<std::wstring, ULONGLONG> due; bool runs = false; };
	static auto& q = *new Queue; std::lock_guard l(q.lock); q.due[p] = GetTickCount64() + 3000;
	if (q.runs) { q.news.notify_one(); return; }
	q.runs = true;
	std::thread([] {
		SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
		for (std::unique_lock l(q.lock);;) {
			q.news.wait_for(l, std::chrono::milliseconds(q.due.empty() ? 60000 : 500));
			for (auto it = q.due.begin(); it != q.due.end();) {
				if (GetTickCount64() < it->second) { ++it; continue; }
				const std::wstring p = it->first; it = q.due.erase(it); l.unlock(); Mark(p); l.lock(); it = q.due.begin();
			}
		}
	}).detach();
}
}
