// LogicBridge: file names with characters that Windows does not allow in a name (macOS allows all but '/' and NUL).
// Logic's bundle has presets such as "Ducking 1:4 Note Long.pst". On the Windows side such a character c is stored as
// U+F000+c, the private-use mapping that Cygwin and the Windows Subsystem for Linux use for the same purpose, so a name
// keeps one meaning in both directions: guest paths are mapped on the way to Windows, and names that Windows returns
// (directory listings, resolved paths) are mapped back before the guest sees them.
#pragma once
#include <string>
#ifdef _WIN32
#include <windows.h>
#endif
#include <cwctype>
namespace lb_pathchars {
// '\\' is an ordinary character in a Darwin name (Logic's Echo presets are named "1\\16 T Repeat.pst").
inline bool Special(wchar_t c) { return c == L':' || c == L'*' || c == L'?' || c == L'"' || c == L'<' || c == L'>' || c == L'|' || c == L'\\'; }
// Services for Macintosh stores reserved characters in private-use slots.
// U+F022 collides with our existing encoding of quotes. Do not interpret
// it as a slash or turn any name into a new path component.
inline wchar_t Sfm(wchar_t c)
{
	switch (c) {
	case L'"': return 0xF020;
	case L'*': return 0xF021;
	case L'<': return 0xF023;
	case L'>': return 0xF024;
	case L'?': return 0xF025;
	case L'\\': return 0xF026;
	case L'|': return 0xF027;
	default: return 0;
	}
}

#ifdef _WIN32
// Check only existing names in the same root Utf8Path will use.
// The normal encoding is always preferred, including on creation.
inline bool GuestFileExists(const std::wstring& path)
{
	std::wstring host;
	if (path.size()>11 && path.compare(0,9,L"/Volumes/")==0 && path[10]==L'/' &&
		((path[9]>=L'A' && path[9]<=L'Z') || (path[9]>=L'a' && path[9]<=L'z'))) {
		host = path.substr(9, 1) + L":" + path.substr(10);
	} else {
		DWORD n = GetEnvironmentVariableW(L"WINTOSH_GUEST_PREFIX", nullptr, 0);
		if (!n || n > 32768) { SetLastError(ERROR_INVALID_NAME); return false; }
		host.resize(n);
		DWORD len = GetEnvironmentVariableW(L"WINTOSH_GUEST_PREFIX", host.data(), n);
		if (!len || len >= n) { SetLastError(ERROR_INVALID_NAME); return false; }
		host.resize(len);
		if (host.back() == L'\\' || host.back() == L'/') host.pop_back();
		host += path;
	}
	for (auto& ch : host) if (ch == L'/') ch = L'\\';
	if (host.size() >= 240 && host[1] == L':' && host.find(L"\\..\\") == std::wstring::npos &&
		host.find(L"\\.\\") == std::wstring::npos) host = L"\\\\?\\" + host;
	return GetFileAttributesW(host.c_str()) != INVALID_FILE_ATTRIBUTES;
}
inline std::wstring Spelled(const std::wstring& w, NORM_FORM form)
{
	const int n = NormalizeString(form, w.data(), static_cast<int>(w.size()), nullptr, 0);
	if (n <= 0) return w;
	std::wstring out(static_cast<std::size_t>(n), L'\0');
	const int k = NormalizeString(form, w.data(), static_cast<int>(w.size()), out.data(), n);
	if (k <= 0) return w;
	out.resize(static_cast<std::size_t>(k));
	return out;
}
inline bool HostExists(std::wstring path)
{
	for (auto& c : path) if (c == L'/') c = L'\\';
	if (path.size() > 2 && path[1] == L':' && path[2] == L'\\' && path.find(L"\\..") == std::wstring::npos && path.find(L"\\.\\") == std::wstring::npos && path.find(L"\\\\") == std::wstring::npos)
		path.insert(0, L"\\\\?\\");
	return GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}
// The same name may be written with composed letters or with letters and accents apart. Windows keeps them as different names. Takes a path of
// Windows; the part before `from` (the folder it is in) stays as it is. Every name: as asked for, else composed, else apart, else (new) composed.
inline void Respell(std::wstring& w, std::size_t from)
{
	bool plain = true;
	for (std::size_t i = from; i < w.size(); ++i) if (w[i] >= 0xC0 && !(w[i] >= 0xF000 && w[i] < 0xF100)) { plain = false; break; }
	if (plain) return;
	const DWORD saved = GetLastError();
	const std::wstring tail = w.substr(from);
	if (Spelled(tail, NormalizationC) != Spelled(tail, NormalizationD) && !HostExists(w)) {
		std::wstring done = w.substr(0, from);
		for (std::size_t at = from; at < w.size();) {
			std::size_t end = w.find_first_of(L"\\/", at + 1);
			if (end == std::wstring::npos) end = w.size();
			const std::wstring part = w.substr(at, end - at), c = Spelled(part, NormalizationC), a = Spelled(part, NormalizationD);
			if (c == a || HostExists(done + part)) done += part;
			else done += HostExists(done + c) || !HostExists(done + a) ? c : a;
			at = end;
		}
		w = done;
	}
	SetLastError(saved);
}
#endif
// Guest -> host, for a Darwin path (absolute or relative). A Windows path ("C:\...", "C:/...") passes unchanged.
inline void ToHost(std::wstring& w)
{
	if (w.size() >= 2 && w[1] == L':' && ((w[0] >= L'A' && w[0] <= L'Z') || (w[0] >= L'a' && w[0] <= L'z'))) return;
	if (w.rfind(L"\\\\", 0) == 0) return;
#ifdef _WIN32
	if (!w.empty() && w[0]==L'/' && w.find_first_of(L"\"*<>?\\|",1)!=std::wstring::npos) {
		std::wstring alternate=w;
		for (auto& c:alternate) {
			if (auto code=Sfm(c)) c=code;
			else if (Special(c)) c=static_cast<wchar_t>(0xF000+c);
		}
		for (auto& c:w) if (Special(c)) c=static_cast<wchar_t>(0xF000+c);
		DWORD saved=GetLastError();
		if (!GuestFileExists(w)) {
			DWORD error=GetLastError();
			if ((error==ERROR_FILE_NOT_FOUND || error==ERROR_PATH_NOT_FOUND) && GuestFileExists(alternate))
				w.swap(alternate);
		}
		SetLastError(saved);
		return;
	}
#endif
	for (auto& c : w) if (Special(c)) c = static_cast<wchar_t>(0xF000 + c);
}
// Host -> guest, for a name or a path that Windows returned.
inline void ToGuest(std::wstring& w)
{
	for (auto& c : w) {
		if (c > 0xF000 && c < 0xF080 && Special(static_cast<wchar_t>(c - 0xF000)))
			c = static_cast<wchar_t>(c - 0xF000);
		else if (c >= 0xF020 && c <= 0xF027)
			for (wchar_t raw : L"\"*<>?\\|") if (raw && Sfm(raw)==c) { c=raw; break; }
	}
}
// A path component that Windows reserves for a device (CON, PRN, AUX, NUL, COM1-9, LPT1-9, also with an extension,
// e.g. Logic's UniversalPatches/Audio/Aux) names a device in the plain Win32 form; in the "\\?\" form it is an ordinary
// file or folder name. True when the path has such a component, so the caller hands it to Windows as "\\?\...".
inline bool HasReservedComponent(const std::wstring& path)
{
	std::size_t start = 0;
	while (start <= path.size()) {
		std::size_t end = path.find_first_of(L"\\/", start);
		if (end == std::wstring::npos) end = path.size();
		std::wstring stem = path.substr(start, end - start);
		const std::size_t dot = stem.find(L'.');
		if (dot != std::wstring::npos) stem.resize(dot);
		while (!stem.empty() && stem.back() == L' ') stem.pop_back();
		for (auto& c : stem) c = static_cast<wchar_t>(towupper(c));
		if (stem == L"CON" || stem == L"PRN" || stem == L"AUX" || stem == L"NUL" ||
			(stem.size() == 4 && (stem.compare(0, 3, L"COM") == 0 || stem.compare(0, 3, L"LPT") == 0) && stem[3] >= L'1' && stem[3] <= L'9'))
			return true;
		start = end + 1;
	}
	return false;
}
}

