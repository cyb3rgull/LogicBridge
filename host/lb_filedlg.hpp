// LogicBridge: the file dialog of Windows for NSOpenPanel and NSSavePanel (R549).
// It runs on a thread of its own, so a slow drive holds up neither the guest nor its windows. The guest (companion/file_panels.m) asks for
// events and tells what it thinks of them:
//   lbws_filedlg_open(request)            lines "key=value" (UTF-8; paths are the guest's); answers a handle, 0: not possible here
//   lbws_filedlg_event(handle, out, size) 0 nothing, 1 selection, 2 folder, 3 wants to end with these paths (answer with lbws_filedlg_tell
//                                         "accept=1" or "accept=0"), 4 ended with OK, 5 cancelled, 6 failed, 7 is so wide (pixels); out: paths, one per line
//   lbws_filedlg_tell(handle, "key=value") accept, name, extension, dock (number of a window of the guest that stays below the dialog)
//   lbws_filedlg_close(handle)
#pragma once
#include <shobjidl.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <shellapi.h>
#include <commoncontrols.h>
#include <functional>
#include <thread>
#pragma comment(lib, "shlwapi.lib")
#pragma comment(lib, "normaliz.lib")
namespace lb_filedlg {
#define LB_SYSV __attribute__((sysv_abi))
constexpr UINT kTell = WM_APP + 1;
inline std::wstring Wide(const std::string& s)
{
	const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
	std::wstring r(static_cast<std::size_t>(n > 0 ? n : 0), L'\0');
	if (n > 0) MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), r.data(), n);
	return r;
}
// The guest may spell a name with its accents apart (so + the two dots); files of Windows have them in one character.
inline std::wstring Name(const std::string& s)
{
	const std::wstring w = Wide(s); int n = w.empty() ? 0 : NormalizeString(NormalizationC, w.data(), static_cast<int>(w.size()), nullptr, 0);
	if (n <= 0) return w;
	std::wstring r(static_cast<std::size_t>(n), L'\0'); n = NormalizeString(NormalizationC, w.data(), static_cast<int>(w.size()), r.data(), n);
	if (n <= 0) return w;
	r.resize(static_cast<std::size_t>(n)); return r;
}
inline bool German() { return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_GERMAN; }
inline std::wstring HostPath(const std::string& guest)
{
	std::wstring p = Utf8Path(guest.c_str()).native();
	if (p.rfind(L"\\\\?\\UNC\\", 0) == 0) p = L"\\\\" + p.substr(8); else if (p.rfind(L"\\\\?\\", 0) == 0) p.erase(0, 4); // (the shell does not take that form)
	for (auto& c : p) if (c == L'/') c = L'\\';
	while (p.size() > 3 && p.back() == L'\\') p.pop_back();
	return p;
}
// A share without a drive letter has no path for the guest.
inline bool HasGuestPath(const std::wstring& host) { return host.size() > 2 && host[1] == L':'; }
struct Dialog final : IFileDialogEvents, IFileDialogControlEvents {
	std::atomic<ULONG> refs{1};
	std::mutex lock; std::deque<std::pair<int, std::string>> events; // the guest reads them
	HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr), done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
	std::map<std::string, std::string> ask; std::vector<std::wstring> packages; std::vector<std::pair<std::wstring, std::wstring>> places;
	std::wstring types, extension;
	bool save = false, folders = false, files = true, many = false, asked = false, placed = false; // asked: the guest is thinking about "accept"
	bool agreed = false, direct = false, replaces = false; // agreed: the guest took it; direct: a folder that Windows would enter; replaces: the user has said yes to that
	int told = 0;
	HWND owner = nullptr, hwnd = nullptr, tell = nullptr, dock = nullptr; WNDPROC old = nullptr;
	IFileDialog* dialog = nullptr; std::string chosen, folder;

	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override
	{
		if (id == __uuidof(IUnknown) || id == __uuidof(IFileDialogEvents)) *out = static_cast<IFileDialogEvents*>(this);
		else if (id == __uuidof(IFileDialogControlEvents)) *out = static_cast<IFileDialogControlEvents*>(this);
		else { *out = nullptr; return E_NOINTERFACE; }
		AddRef(); return S_OK;
	}
	ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
	ULONG STDMETHODCALLTYPE Release() override { const ULONG n = --refs; if (n == 0) delete this; return n; }
	~Dialog() { CloseHandle(ready); CloseHandle(done); }
	std::string Get(const char* key) const { auto it = ask.find(key); return it == ask.end() ? std::string() : it->second; }
	bool Is(const char* key) const { return Get(key) == "1"; }
	void Push(int type, std::string text = {})
	{
		std::lock_guard l(lock);
		if (!events.empty() && events.back().first == type && type <= 2) events.back().second = std::move(text); // (only the last counts)
		else events.emplace_back(type, std::move(text));
	}
	static std::wstring PathOf(IShellItem* item)
	{
		PWSTR p = nullptr; std::wstring r;
		if (item && SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &p)) && p) { r = p; CoTaskMemFree(p); }
		return r;
	}
	bool Package(const std::wstring& path) const
	{
		const DWORD a = GetFileAttributesW(path.c_str());
		if (a == INVALID_FILE_ATTRIBUTES || !(a & FILE_ATTRIBUTE_DIRECTORY)) return false;
		const wchar_t* e = PathFindExtensionW(path.c_str());
		return *e && std::any_of(packages.begin(), packages.end(), [&](const std::wstring& p) { return _wcsicmp(p.c_str(), e + 1) == 0; });
	}
	std::vector<std::wstring> Selected(bool onlyFiles)
	{
		std::vector<std::wstring> r;
		if (save) {
			PWSTR name = nullptr; IShellItem* at = nullptr;
			if (SUCCEEDED(dialog->GetFileName(&name)) && name && *name && SUCCEEDED(dialog->GetFolder(&at))) { const auto f = PathOf(at); if (!f.empty()) r.push_back(f + (f.back() == L'\\' ? L"" : L"\\") + name); }
			if (name) CoTaskMemFree(name); if (at) at->Release();
			return r;
		}
		IFileOpenDialog* open = nullptr; IShellItemArray* items = nullptr;
		if (SUCCEEDED(dialog->QueryInterface(IID_PPV_ARGS(&open)))) {
			if (SUCCEEDED(open->GetSelectedItems(&items)) && items) {
				DWORD n = 0; items->GetCount(&n);
				for (DWORD i = 0; i < n; ++i) { IShellItem* it = nullptr; if (SUCCEEDED(items->GetItemAt(i, &it))) { auto p = PathOf(it); if (!p.empty()) r.push_back(std::move(p)); it->Release(); } }
				items->Release();
			}
			open->Release();
		}
		if (onlyFiles) std::erase_if(r, [&](const std::wstring& p) { const DWORD a = GetFileAttributesW(p.c_str()); return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY) && !Package(p) && !folders; });
		return r;
	}
	static std::string Lines(const std::vector<std::wstring>& paths)
	{
		std::string r;
		for (const auto& p : paths) if (HasGuestPath(p)) { if (!r.empty()) r += '\n'; r += DarlingGuestPathFromHost(p); }
		return r;
	}
	void Say(const std::wstring& text) { MessageBoxW(hwnd ? hwnd : owner, text.c_str(), L"Logic Pro", MB_OK | MB_ICONINFORMATION); }
	// The guest is asked; the dialog ends when it agrees ("accept=1").
	HRESULT Propose(const std::vector<std::wstring>& paths, bool enters = false)
	{
		direct = enters;
		if (std::getenv("LB_FILEDLG_TEST")) { for (const auto& p : paths) std::fprintf(stderr, "LB_FILEDLG path %s package %d enters %d asked %d\n", DarlingGuestPathFromHost(p).c_str(), Package(p), enters, asked); std::fflush(stderr); }
		if (asked || paths.empty()) return S_FALSE;
		for (const auto& p : paths) if (!HasGuestPath(p)) {
			Say(German() ? L"Dieser Netzwerkordner hat keinen Laufwerksbuchstaben. Bitte im Explorer als Netzlaufwerk verbinden und dort auswählen."
			             : L"This network folder has no drive letter. Please connect it as a network drive in Explorer and choose it there.");
			return S_FALSE;
		}
		if (save && Package(paths[0])) { // (a project is a folder: Windows does not ask about these)
			const std::wstring name = PathFindFileNameW(paths[0].c_str());
			const std::wstring text = German() ? name + L" ist bereits vorhanden.\nMöchten Sie sie ersetzen?" : name + L" already exists.\nDo you want to replace it?";
			if (MessageBoxW(hwnd, text.c_str(), Name(Get("title")).c_str(), MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2) != IDYES) return S_FALSE;
		}
		asked = true; chosen = Lines(paths);
		std::fprintf(stderr, "LB_FILEDLG chosen %zu\n", paths.size()); std::fflush(stderr);
		Push(3, chosen);
		return S_FALSE;
	}
	HRESULT STDMETHODCALLTYPE OnFileOk(IFileDialog*) override
	{
		if (agreed) return S_OK;
		std::vector<std::wstring> r;
		IFileOpenDialog* open = nullptr; IShellItemArray* items = nullptr; IShellItem* one = nullptr;
		if (!save && SUCCEEDED(dialog->QueryInterface(IID_PPV_ARGS(&open)))) {
			if (SUCCEEDED(open->GetResults(&items)) && items) {
				DWORD n = 0; items->GetCount(&n);
				for (DWORD i = 0; i < n; ++i) { IShellItem* it = nullptr; if (SUCCEEDED(items->GetItemAt(i, &it))) { auto p = PathOf(it); if (!p.empty()) r.push_back(std::move(p)); it->Release(); } }
				items->Release();
			}
			open->Release();
		}
		if (r.empty() && SUCCEEDED(dialog->GetResult(&one)) && one) { auto p = PathOf(one); if (!p.empty()) r.push_back(std::move(p)); one->Release(); }
		return Propose(r);
	}
	// A document that is a folder (a project) is chosen, not entered.
	HRESULT STDMETHODCALLTYPE OnFolderChanging(IFileDialog*, IShellItem* to) override
	{
		const auto path = PathOf(to);
		if (!placed || path.empty() || (folders && !files) || !Package(path)) return S_OK;
		Propose({path}, true);
		return E_ABORT;
	}
	HRESULT STDMETHODCALLTYPE OnFolderChange(IFileDialog*) override
	{
		IShellItem* at = nullptr;
		if (SUCCEEDED(dialog->GetFolder(&at)) && at) { const auto p = PathOf(at); if (HasGuestPath(p)) Push(2, folder = DarlingGuestPathFromHost(p)); at->Release(); }
		return S_OK;
	}
	HRESULT STDMETHODCALLTYPE OnSelectionChange(IFileDialog*) override { agreed = replaces = false; Push(1, Lines(Selected(true))); return S_OK; }
	HRESULT STDMETHODCALLTYPE OnShareViolation(IFileDialog*, IShellItem*, FDE_SHAREVIOLATION_RESPONSE*) override { return S_OK; }
	HRESULT STDMETHODCALLTYPE OnTypeChange(IFileDialog*) override { return S_OK; }
	HRESULT STDMETHODCALLTYPE OnOverwrite(IFileDialog*, IShellItem*, FDE_OVERWRITE_RESPONSE* answer) override
	{	// (asked once: before the guest was, or when the button is pressed for it)
		std::fprintf(stderr, "LB_FILEDLG replaces agreed %d before %d\n", agreed, replaces); std::fflush(stderr);
		if (agreed && replaces && answer) *answer = FDEOR_ACCEPT;
		replaces = true; return S_OK;
	}
	HRESULT STDMETHODCALLTYPE OnItemSelected(IFileDialogCustomize*, DWORD, DWORD) override { return S_OK; }
	HRESULT STDMETHODCALLTYPE OnButtonClicked(IFileDialogCustomize*, DWORD) override // "use this folder"
	{
		auto r = Selected(false);
		if (r.empty()) { IShellItem* at = nullptr; if (SUCCEEDED(dialog->GetFolder(&at)) && at) { auto p = PathOf(at); if (!p.empty()) r.push_back(std::move(p)); at->Release(); } }
		Propose(r, true); return S_OK;
	}
	HRESULT STDMETHODCALLTYPE OnCheckButtonToggled(IFileDialogCustomize*, DWORD, BOOL) override { return S_OK; }
	HRESULT STDMETHODCALLTYPE OnControlActivating(IFileDialogCustomize*, DWORD) override { return S_OK; }

	// The options of the application (the panel's accessory view) are a window of the guest that stays below the dialog.
	void Follow()
	{
		if (!dock || !hwnd || !IsWindow(dock)) return;
		RECT d{}, seen{}, o{}; GetWindowRect(hwnd, &d); GetWindowRect(dock, &o);
		if (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &seen, sizeof seen))) seen = d;
		if (std::abs(seen.bottom - d.bottom) > 40 || std::abs(seen.left - d.left) > 40) { // (not told yet where the dialog is now, or on a desktop that is not shown)
			const UINT dpi = GetDpiForWindow(hwnd); const int edge = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi) - 1;
			seen = {d.left + edge, d.top, d.right - edge, d.bottom - edge};
		}
		const int x = seen.left + ((seen.right - seen.left) - (o.right - o.left)) / 2, y = seen.bottom;
		if (const int w = seen.right - seen.left; w != told) { told = w; Push(7, std::to_string(w)); } // (the options become as wide)
		if (o.left != x || o.top != y) SetWindowPos(dock, hwnd, x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
	}
	// Dialog and options together in the middle of the owner's screen.
	void Center()
	{
		MONITORINFO mi{}; mi.cbSize = sizeof mi;
		if (!hwnd || !GetMonitorInfoW(MonitorFromWindow(owner ? owner : hwnd, MONITOR_DEFAULTTONEAREST), &mi)) return;
		RECT d{}, o{}, at = mi.rcWork; GetWindowRect(hwnd, &d); if (dock) GetWindowRect(dock, &o);
		if (owner && IsWindowVisible(owner) && !IsIconic(owner)) GetWindowRect(owner, &at); // (over the project, on whichever part of the screen it is)
		const int room = mi.rcWork.bottom - mi.rcWork.top, below = o.bottom - o.top;
		int high = d.bottom - d.top; if (high + below > room) high = (std::max)(300, room - below);
		const int y = mi.rcWork.top + (std::max)(0, (room - high - below) / 2);
		const int wide = d.right - d.left, x = (std::max)(mi.rcWork.left, (std::min)(mi.rcWork.right - wide, (at.left + at.right - wide) / 2));
		SetWindowPos(hwnd, nullptr, x, y, wide, high, SWP_NOZORDER | SWP_NOACTIVATE);
		Follow();
	}
	static Dialog*& Of(HWND h) { static thread_local std::pair<HWND, Dialog*> one; one.first = h; return one.second; } // (one dialog per thread)
	static LRESULT CALLBACK DialogProc(HWND h, UINT m, WPARAM wp, LPARAM lp)
	{
		Dialog* d = Of(h); const WNDPROC old = d->old;
		if (m == WM_NCDESTROY) { SetWindowLongPtrW(h, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(old)); d->hwnd = nullptr; }
		const LRESULT r = CallWindowProcW(old, h, m, wp, lp);
		if (m == WM_WINDOWPOSCHANGED) d->Follow();
		return r;
	}
	void Press(int id) { PostMessageW(hwnd, WM_COMMAND, MAKEWPARAM(id, BN_CLICKED), reinterpret_cast<LPARAM>(GetDlgItem(hwnd, id))); }
	void Tell(const std::string& line)
	{
		const std::size_t at = line.find('='); const std::string key = line.substr(0, at), value = at == std::string::npos ? "" : line.substr(at + 1);
		if (key == "accept") { asked = false; std::fprintf(stderr, "LB_FILEDLG %s\n", value == "1" ? "taken" : "not taken"); std::fflush(stderr);
			// Pressed again, the button ends the dialog, and Windows remembers the folder. A document that is a folder would be entered: there the
			// dialog is cancelled, and what was chosen counts. (IFileDialog::Close does nothing from here.)
			if (value == "1" && hwnd) { agreed = true; Press(direct ? IDCANCEL : IDOK); }
		}
		else if (key == "cancel") { if (hwnd) Press(IDCANCEL); else dialog->Close(HRESULT_FROM_WIN32(ERROR_CANCELLED)); }
		else if (key == "name") dialog->SetFileName(Name(value).c_str());
		else if (key == "folder") Go(HostPath(value), true);
		else if (key == "answer") { // (test aid: a question over the dialog)
			struct Box { HWND dialog, found; } b{hwnd, nullptr};
			EnumThreadWindows(GetCurrentThreadId(), [](HWND w, LPARAM p) -> BOOL { auto* o = reinterpret_cast<Box*>(p); wchar_t c[32]; GetClassNameW(w, c, 32); if (w != o->dialog && IsWindowVisible(w) && !wcscmp(c, L"#32770")) { o->found = w; return FALSE; } return TRUE; }, reinterpret_cast<LPARAM>(&b));
			const int id = value == "yes" ? IDYES : value == "no" ? IDNO : IDOK;
			if (b.found) { PostMessageW(b.found, WM_COMMAND, id, 0); PostMessageW(b.found, WM_USER + 102 /* TDM_CLICK_BUTTON */, id, 0); }
			std::fprintf(stderr, "LB_FILEDLG question %d\n", b.found != nullptr); std::fflush(stderr);
		} else if (key == "press" && hwnd) Press(value == "cancel" ? IDCANCEL : IDOK); // (test aid)
		else if (key == "extension") {
			extension = Wide(value); dialog->SetDefaultExtension(extension.c_str());
			PWSTR name = nullptr;
			if (save && SUCCEEDED(dialog->GetFileName(&name)) && name && *name) {
				std::wstring n = name; const wchar_t* e = PathFindExtensionW(n.c_str()); // (an ending that is none stays: "Mix 1.2")
				static const wchar_t* known[] = {L".aif", L".aiff", L".wav", L".caf", L".mp3", L".m4a", L".mid", L".midi", L".aac", L".flac", L".logicx"};
				if (std::any_of(std::begin(known), std::end(known), [&](const wchar_t* k) { return _wcsicmp(k, e) == 0; })) { n.resize(e - n.c_str()); n += L"." + extension; if (n != name) dialog->SetFileName(n.c_str()); }
			}
			if (name) CoTaskMemFree(name);
		} else if (key == "dock") {
			int top = 0; const std::uint64_t number = std::strtoull(value.c_str(), nullptr, 10);
			{ std::lock_guard l(lb_winsrv::S().lock); for (auto& [h, w] : lb_winsrv::S().by_hwnd) if (w->guest_id == number) dock = h; }
			if (number == 0) dock = nullptr; else if (placed) Center();
			(void)top;
		} else if (key == "size") Follow(); // (the options have another size)
	}
	static LRESULT CALLBACK TellProc(HWND h, UINT m, WPARAM wp, LPARAM lp)
	{
		auto* d = reinterpret_cast<Dialog*>(GetWindowLongPtrW(h, GWLP_USERDATA));
		if (m == kTell) { std::unique_ptr<std::string> line(reinterpret_cast<std::string*>(lp)); if (d) { d->Tell(*line); if (d->dock) SetTimer(h, 3, 50, nullptr); } return 0; }
		if (m == WM_TIMER && wp == 3) { if (d && d->dock && d->hwnd) d->Follow(); else KillTimer(h, 3); return 0; }
		if (m == WM_TIMER && d && wp == 2) { // test aid: the lines of this file are told to the dialog, then it is gone
			const auto file = Utf8Path(std::getenv("LB_FILEDLG_TEST")); std::vector<std::string> lines;
			if (std::FILE* f = _wfopen(file.c_str(), L"rb")) {
				std::string text; char part[4096]; for (std::size_t n; (n = std::fread(part, 1, sizeof part, f)) > 0;) text.append(part, n);
				std::fclose(f); DeleteFileW(file.c_str());
				for (std::size_t at = 0; at < text.size();) { std::size_t e = text.find('\n', at); if (e == std::string::npos) e = text.size(); lines.push_back(text.substr(at, e - at)); at = e + 1; }
			}
			for (const auto& l : lines) if (!l.empty()) { std::fprintf(stderr, "LB_FILEDLG test %s\n", l.c_str()); std::fflush(stderr); if (auto* k = reinterpret_cast<Dialog*>(GetWindowLongPtrW(h, GWLP_USERDATA))) k->Tell(l); }
			return 0;
		}
		if (m == WM_TIMER && d) { // until the dialog is there
			IOleWindow* w = nullptr; HWND found = nullptr;
			if (SUCCEEDED(d->dialog->QueryInterface(IID_PPV_ARGS(&w)))) { w->GetWindow(&found); w->Release(); }
			if (!found || !IsWindowVisible(found)) return 0;
			KillTimer(h, 1); d->hwnd = found; Of(found) = d;
			d->old = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(found, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(&DialogProc)));
			d->placed = true; d->Center(); SetForegroundWindow(found);
			std::fprintf(stderr, "LB_FILEDLG up %s%s\n", d->save ? "save" : d->files ? "open" : "folder", d->many ? " many" : ""); std::fflush(stderr);
			if (std::getenv("LB_FILEDLG_TEST")) SetTimer(h, 2, 50, nullptr);
			return 0;
		}
		return DefWindowProcW(h, m, wp, lp);
	}
	bool Go(const std::wstring& path, bool now)
	{
		IShellItem* item = nullptr; bool ok = false;
		if (!path.empty() && SUCCEEDED(SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&item))) && item) { ok = SUCCEEDED(now ? dialog->SetFolder(item) : dialog->SetDefaultFolder(item)); item->Release(); }
		return ok;
	}
	HRESULT Prepare()
	{
		static const GUID opens = {0x5a1f7c02, 0x6d0e, 0x4a4b, {0x9b, 0x31, 0x4c, 0x6f, 0x67, 0x69, 0x63, 0x01}}, saves = {0x5a1f7c02, 0x6d0e, 0x4a4b, {0x9b, 0x31, 0x4c, 0x6f, 0x67, 0x69, 0x63, 0x02}};
		HRESULT hr = CoCreateInstance(save ? CLSID_FileSaveDialog : CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
		if (FAILED(hr)) return hr;
		dialog->SetClientGuid(save ? saves : opens); // (Windows remembers size and last folder for each)
		DWORD options = 0; dialog->GetOptions(&options);
		options |= FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST;
		if (save) options |= FOS_OVERWRITEPROMPT | FOS_NOREADONLYRETURN; else options |= FOS_FILEMUSTEXIST;
		if (!save && folders && !files) options |= FOS_PICKFOLDERS;
		if (!save && many) options |= FOS_ALLOWMULTISELECT;
		dialog->SetOptions(options);
		const std::wstring title = Name(Get("title")), button = Wide(Get("button")), name = Name(Get("name")), label = Wide(Get("label"));
		if (!title.empty()) dialog->SetTitle(title.c_str());
		if (!button.empty()) dialog->SetOkButtonLabel(button.c_str());
		if (!label.empty()) dialog->SetFileNameLabel(label.c_str());
		const std::wstring what = Wide(Get("kind"));
		const std::wstring supported = what.empty() ? (German() ? L"Unterstützte Dateien" : L"Supported files") : what, all = German() ? L"Alle Dateien" : L"All files";
		if (!(options & FOS_PICKFOLDERS)) {
			std::vector<COMDLG_FILTERSPEC> spec;
			if (!types.empty()) spec.push_back({supported.c_str(), types.c_str()});
			if (types.empty() || !save || Is("other")) spec.push_back({all.c_str(), L"*.*"});
			dialog->SetFileTypes(static_cast<UINT>(spec.size()), spec.data()); dialog->SetFileTypeIndex(1);
		}
		if (!extension.empty()) dialog->SetDefaultExtension(extension.c_str());
		if (!name.empty()) dialog->SetFileName(name.c_str());
		for (const auto& [shown, path] : places) {
			IShellItem* item = nullptr;
			if (SUCCEEDED(SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&item)))) { dialog->AddPlace(item, FDAP_TOP); item->Release(); }
		}
		const std::string at = Get("folder"), usual = Get("usual");
		if (at.empty() || !Go(HostPath(at), true)) { if (!usual.empty()) Go(HostPath(usual), false); }
		if (!save && folders && files) {
			IFileDialogCustomize* more = nullptr;
			if (SUCCEEDED(dialog->QueryInterface(IID_PPV_ARGS(&more)))) { more->AddPushButton(1, German() ? L"Ordner verwenden" : L"Use folder"); more->Release(); }
		}
		return S_OK;
	}
	void Run()
	{
		lb_vst3::OfWindows() = true;
		const HRESULT com = OleInitialize(nullptr);
		SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
		// Common controls 6, as in UserAlert (lb_winsrv.hpp): the process has no manifest that asks for them.
		wchar_t shell[MAX_PATH] = L""; GetSystemDirectoryW(shell, MAX_PATH); std::wcscat(shell, L"\\shell32.dll");
		ACTCTXW act{}; act.cbSize = sizeof act; act.dwFlags = ACTCTX_FLAG_RESOURCE_NAME_VALID; act.lpSource = shell; act.lpResourceName = MAKEINTRESOURCEW(124);
		const HANDLE context = CreateActCtxW(&act); ULONG_PTR cookie = 0;
		const bool active = context != INVALID_HANDLE_VALUE && ActivateActCtx(context, &cookie);
		WNDCLASSW c{}; c.lpfnWndProc = TellProc; c.hInstance = GetModuleHandleW(nullptr); c.lpszClassName = L"LogicBridgeFileDialog"; RegisterClassW(&c);
		tell = CreateWindowExW(0, c.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, c.hInstance, nullptr);
		if (tell) SetWindowLongPtrW(tell, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
		HRESULT hr = tell ? Prepare() : E_FAIL; DWORD advise = 0;
		if (SUCCEEDED(hr)) { dialog->Advise(this, &advise); SetTimer(tell, 1, 15, nullptr); }
		SetEvent(ready);
		if (SUCCEEDED(hr)) {
			hr = dialog->Show(owner);
			dialog->Unadvise(advise);
			std::fprintf(stderr, "LB_FILEDLG ended 0x%08lx\n", static_cast<unsigned long>(hr)); std::fflush(stderr);
			if (hr == S_OK || (agreed && direct)) Push(4, chosen); else if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) Push(5); else Push(6);
		} else { std::fprintf(stderr, "LB_FILEDLG failed 0x%08lx\n", static_cast<unsigned long>(hr)); std::fflush(stderr); Push(6); }
		if (dialog) { dialog->Release(); dialog = nullptr; }
		const HWND t = tell;
		if (t) {
			SetWindowLongPtrW(t, GWLP_USERDATA, 0);
			for (MSG m; PeekMessageW(&m, t, kTell, kTell, PM_REMOVE);) delete reinterpret_cast<std::string*>(m.lParam);
			DestroyWindow(t);
		}
		if (active) DeactivateActCtx(0, cookie);
		if (context != INVALID_HANDLE_VALUE) ReleaseActCtx(context);
		if (SUCCEEDED(com)) OleUninitialize();
		SetEvent(done);
		Release();
	}
};
LB_SYSV inline std::uint64_t Open(const char* request)
{
	lb_vst3::Handlers();
	auto* d = new Dialog;
	std::string text = request ? request : "";
	for (std::size_t at = 0; at < text.size();) {
		std::size_t end = text.find('\n', at); if (end == std::string::npos) end = text.size();
		const std::string line = text.substr(at, end - at); at = end + 1;
		const std::size_t eq = line.find('='); if (eq == std::string::npos) continue;
		const std::string key = line.substr(0, eq), value = line.substr(eq + 1);
		if (key == "package") d->packages.push_back(Wide(value));
		else if (key == "place") { const std::size_t bar = value.find('|'); if (bar != std::string::npos) d->places.emplace_back(Name(value.substr(0, bar)), HostPath(value.substr(bar + 1))); }
		else if (key == "type") { if (!d->types.empty()) d->types += L";"; d->types += L"*." + Wide(value); }
		else d->ask[key] = value;
	}
	d->save = d->Is("save"); d->folders = d->Is("folders"); d->files = d->save || d->Is("files"); d->many = d->Is("many"); d->extension = Wide(d->Get("extension"));
	const std::uint64_t number = std::strtoull(d->Get("owner").c_str(), nullptr, 10);
	{ std::lock_guard l(lb_winsrv::S().lock); for (auto& [h, w] : lb_winsrv::S().by_hwnd) if (w->guest_id == number && IsWindowVisible(h)) d->owner = h; }
	d->AddRef(); // (the thread's)
	const HANDLE t = CreateThread(nullptr, 1 << 20, [](void* p) -> DWORD { static_cast<Dialog*>(p)->Run(); return 0; }, d, 0, nullptr);
	if (!t) { d->Release(); d->Release(); return 0; }
	CloseHandle(t);
	return reinterpret_cast<std::uint64_t>(d);
}
LB_SYSV inline std::int32_t Event(std::uint64_t handle, char* out, std::uint32_t size)
{
	auto* d = reinterpret_cast<Dialog*>(handle); if (!d) return 6;
	std::lock_guard l(d->lock);
	if (d->events.empty()) return 0;
	const auto e = std::move(d->events.front()); d->events.pop_front();
	std::size_t n = e.second.size();
	if (size) { // (whole lines only)
		if (n >= size) { n = e.second.rfind('\n', size - 1); if (n == std::string::npos) n = 0; std::fprintf(stderr, "LB_FILEDLG more was chosen than fits\n"); }
		std::memcpy(out, e.second.data(), n); out[n] = 0;
	}
	return e.first;
}
LB_SYSV inline void Tell(std::uint64_t handle, const char* line)
{
	auto* d = reinterpret_cast<Dialog*>(handle); if (!d || !line) return;
	WaitForSingleObject(d->ready, 5000);
	auto* s = new std::string(line);
	if (WaitForSingleObject(d->done, 0) == WAIT_OBJECT_0 || !PostMessageW(d->tell, kTell, 0, reinterpret_cast<LPARAM>(s))) delete s;
}
LB_SYSV inline void Close(std::uint64_t handle)
{
	auto* d = reinterpret_cast<Dialog*>(handle); if (!d) return;
	if (WaitForSingleObject(d->done, 0) != WAIT_OBJECT_0) Tell(handle, "cancel=1");
	d->Release();
}
// ---- the shell. It is asked on a thread of its own: Explorer may take a second to come up.
inline std::vector<std::wstring> ShellPaths(const char* lines)
{
	std::vector<std::wstring> r; std::string all = lines ? lines : "";
	for (std::size_t at = 0; at < all.size();) { auto end = all.find('\n', at); if (end == std::string::npos) end = all.size(); if (end > at) r.push_back(HostPath(all.substr(at, end - at))); at = end + 1; }
	return r;
}
inline bool ShellTest(const char* what, const std::wstring& value)
{
	if (!std::getenv("LB_SHELL_TEST")) return false;
	std::string n(value.size() * 3 + 1, 0); n.resize(static_cast<std::size_t>(WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()), n.data(), static_cast<int>(n.size()), nullptr, nullptr)));
	std::fprintf(stderr, "LB_SHELL %s %s\n", what, n.c_str()); std::fflush(stderr); return true;
}
inline void OnShellThread(std::function<void()> work)
{
	std::thread([work = std::move(work)] { const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE); work(); if (SUCCEEDED(com)) CoUninitialize(); }).detach();
}
inline bool SelectInFolder(const std::vector<std::wstring>& paths)
{
	std::map<std::wstring, std::vector<std::wstring>> folders;
	for (const auto& p : paths) { if (GetFileAttributesW(p.c_str()) == INVALID_FILE_ATTRIBUTES) continue; folders[p.substr(0, p.find_last_of(L'\\') + 1)].push_back(p); }
	if (folders.empty()) return false;
	for (const auto& [folder, files] : folders) if (ShellTest("show", files.front())) return true;
	OnShellThread([folders] {
		for (const auto& [folder, files] : folders) {
			PIDLIST_ABSOLUTE at = ILCreateFromPathW(folder.c_str()); if (!at) continue;
			std::vector<PIDLIST_ABSOLUTE> ids; std::vector<PCUITEMID_CHILD> children;
			for (const auto& f : files) if (auto* id = ILCreateFromPathW(f.c_str())) { ids.push_back(id); children.push_back(ILFindLastID(id)); }
			SHOpenFolderAndSelectItems(at, static_cast<UINT>(children.size()), children.data(), 0);
			for (auto* id : ids) ILFree(id);
			ILFree(at);
		}
	});
	return true;
}
LB_SYSV inline std::int32_t ShellShow(const char* lines) { return SelectInFolder(ShellPaths(lines)); }
// A web page, a mail, a settings page, or a file or folder that is there. A program is shown, not started.
LB_SYSV inline std::int32_t ShellOpen(const char* what)
{
	const std::string v = what ? what : ""; std::wstring target; const auto colon = v.find(':');
	const std::string scheme = colon != std::string::npos && colon > 1 ? v.substr(0, colon) : "";
	if (!scheme.empty()) {
		if (_stricmp(scheme.c_str(), "http") && _stricmp(scheme.c_str(), "https") && _stricmp(scheme.c_str(), "mailto") && _stricmp(scheme.c_str(), "ms-settings")) return 0;
		target = Wide(v);
	} else {
		target = HostPath(v); const DWORD a = GetFileAttributesW(target.c_str()); if (a == INVALID_FILE_ATTRIBUTES) return 0;
		if (!(a & FILE_ATTRIBUTE_DIRECTORY) && AssocIsDangerous(PathFindExtensionW(target.c_str()))) return SelectInFolder({target});
	}
	if (ShellTest("open", target)) return 1;
	OnShellThread([target] { SHELLEXECUTEINFOW e{sizeof e}; e.fMask = SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI; e.lpFile = target.c_str(); e.nShow = SW_SHOWNORMAL;
		if (!ShellExecuteExW(&e)) std::fprintf(stderr, "LB_SHELL could not open: %lu\n", GetLastError()); });
	return 1;
}
// The icon Windows shows for a file, a folder or an ending (".wav"): size x size pixels, blue first, multiplied by their alpha.
LB_SYSV inline std::int32_t ShellIcon(const char* what, std::uint32_t size, std::uint32_t* pixels)
{
	if (!what || !pixels || size < 8 || size > 256) return 0;
	const bool ending = *what == '.' || !std::strcmp(what, "/"); const std::wstring name = !std::strcmp(what, "/") ? L"folder" : ending ? Wide(what) : HostPath(what); std::int32_t done = 0;
	std::thread([&] {
		const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
		SHFILEINFOW info{}; HICON icon = nullptr; IImageList* list = nullptr;
		if (SHGetFileInfoW(name.c_str(), ending ? (*what == '/' ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL) : 0, &info, sizeof info, SHGFI_SYSICONINDEX | (ending ? SHGFI_USEFILEATTRIBUTES : 0u))
			&& SUCCEEDED(SHGetImageList(size <= 16 ? SHIL_SMALL : size <= 32 ? SHIL_LARGE : size <= 48 ? SHIL_EXTRALARGE : SHIL_JUMBO, IID_PPV_ARGS(&list)))) { list->GetIcon(info.iIcon, ILD_TRANSPARENT, &icon); list->Release(); }
		if (icon) {
			BITMAPINFO b{}; b.bmiHeader = {sizeof b.bmiHeader, static_cast<LONG>(size), -static_cast<LONG>(size), 1, 32, BI_RGB}; void* bits = nullptr;
			HDC dc = CreateCompatibleDC(nullptr); HBITMAP map = CreateDIBSection(dc, &b, DIB_RGB_COLORS, &bits, nullptr, 0);
			if (map && bits) {
				HGDIOBJ old = SelectObject(dc, map); std::memset(bits, 0, size * size * 4ull);
				if (DrawIconEx(dc, 0, 0, icon, static_cast<int>(size), static_cast<int>(size), 0, nullptr, DI_NORMAL)) { GdiFlush(); std::memcpy(pixels, bits, size * size * 4ull); done = 1; }
				SelectObject(dc, old);
			}
			if (map) DeleteObject(map);
			DeleteDC(dc); DestroyIcon(icon);
		}
		if (SUCCEEDED(com)) CoUninitialize();
	}).join();
	return done;
}
// Into the recycle bin, never past it.
LB_SYSV inline std::int32_t ShellTrash(const char* lines)
{
	std::wstring list; for (const auto& p : ShellPaths(lines)) { if (GetFileAttributesW(p.c_str()) == INVALID_FILE_ATTRIBUTES) return 0; if (ShellTest("trash", p)) return 1; list += p; list += L'\0'; }
	if (list.empty()) return 0;
	list += L'\0'; SHFILEOPSTRUCTW op{}; op.wFunc = FO_DELETE; op.pFrom = list.c_str(); op.fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI | FOF_WANTNUKEWARNING;
	return SHFileOperationW(&op) == 0 && !op.fAnyOperationsAborted;
}
inline std::uintptr_t Resolve(const char* name)
{
	while (name && *name == '_') ++name;
	if (name && !std::strcmp(name, "lbws_shell_open")) return reinterpret_cast<std::uintptr_t>(&ShellOpen);
	if (name && !std::strcmp(name, "lbws_shell_show")) return reinterpret_cast<std::uintptr_t>(&ShellShow);
	if (name && !std::strcmp(name, "lbws_shell_icon")) return reinterpret_cast<std::uintptr_t>(&ShellIcon);
	if (name && !std::strcmp(name, "lbws_shell_trash")) return reinterpret_cast<std::uintptr_t>(&ShellTrash);
	if (!name || std::strncmp(name, "lbws_filedlg_", 13) != 0) return 0;
	name += 13;
	if (!std::strcmp(name, "open")) return reinterpret_cast<std::uintptr_t>(&Open);
	if (!std::strcmp(name, "event")) return reinterpret_cast<std::uintptr_t>(&Event);
	if (!std::strcmp(name, "tell")) return reinterpret_cast<std::uintptr_t>(&Tell);
	if (!std::strcmp(name, "close")) return reinterpret_cast<std::uintptr_t>(&Close);
	return 0;
}
#undef LB_SYSV
}
