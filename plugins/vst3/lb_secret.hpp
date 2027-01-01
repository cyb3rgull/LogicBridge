// Licence numbers and the like in what a plug-in says in its windows ("Licence No. 1234567890 - 1234567890"): they belong neither in the list
// of plug-ins nor in a log that somebody passes on. Used by the check of the plug-ins and by the log runner.
#pragma once
#include <string>
#include <vector>
namespace lb_secret {
inline bool Digit(wchar_t c) { return c >= L'0' && c <= L'9'; }
inline bool Letter(wchar_t c) { return (c >= L'A' && c <= L'Z') || (c >= L'a' && c <= L'z') || c > 0x7F; }
inline bool Word(wchar_t c) { return Digit(c) || Letter(c) || c == L'_'; }
inline std::wstring Hide(const std::wstring& t)
{
	std::wstring l = t; bool digit = false, to = false; for (wchar_t& c : l) { if (c >= L'A' && c <= L'Z') c += 32; digit |= Digit(c); }
	static const wchar_t* const owners[] = {L"licensed to", L"registered to", L"licence holder", L"license holder", L"registered user", L"lizenziert f\u00fcr", L"lizenziert an", L"registriert f\u00fcr", L"lizenznehmer"};
	static const wchar_t* const names[] = {L"serial", L"seriennummer", L"sel nr", L"sel no", L"licens", L"licence", L"lizenz", L"activation", L"aktivierung", L"unlock", L"ilok", L"dongle", L"challenge", L"response code", L"registration", L"registrier", L"product key", L"produktschl", L"hardware id", L"hardware-id", L"machine id", L"machine-id", L"system id", L"system-id", L"computer id", L"computer-id", L"syncrosoft", L"codemeter", L"lisans", L"seri no", L"num\u00e9ro de s\u00e9rie", L"n\u00famero de serie"};
	for (const wchar_t* o : owners) to |= l.find(o) != std::wstring::npos; if (!digit && !to) return t;
	std::vector<std::pair<size_t, size_t>> near_; // what follows such a word
	for (const wchar_t* n : names) for (size_t i = 0; (i = l.find(n, i)) != std::wstring::npos; ++i) near_.push_back({i, i + 200});
	std::wstring r;
	for (size_t i = 0; i < t.size();) {
		if (to && (!i || !Word(t[i - 1]))) { bool hit = false; for (const wchar_t* o : owners) if (const size_t n = std::char_traits<wchar_t>::length(o); l.compare(i, n, o) == 0) { // the name behind it, to the end of the sentence
				size_t e = i + n; while (e < t.size() && (t[e] == L':' || t[e] == L' ')) ++e; size_t z = e; while (z < t.size() && z - e < 80 && std::wstring(L",;:|\t\r\n(\"").find(t[z]) == std::wstring::npos && !(t[z] == L'.' && (z + 1 == t.size() || t[z + 1] == L' '))) ++z;
				r += t.substr(i, e - i); if (z > e) r += L"<private>"; i = z; hit = true; break; } if (hit) continue; }
		if (!(Digit(t[i]) || Letter(t[i])) || (i && Word(t[i - 1]))) { r += t[i++]; continue; }
		struct Group { size_t size, digits; bool lowers; }; std::vector<Group> g; size_t e = i, last = i; // groups with a - between them, also with blanks around it
		for (;;) { Group x{0, 0, false}; while (e < t.size() && (Digit(t[e]) || Letter(t[e]))) { x.digits += Digit(t[e]); x.lowers |= t[e] != L'x' && !Digit(t[e]) && l[e] == t[e]; ++x.size; ++e; } if (!x.size) break; g.push_back(x); last = e;
			if (e + 1 < t.size() && t[e] == L'-') ++e; else if (e + 3 < t.size() && t.compare(e, 3, L" - ") == 0 && x.digits == x.size && Digit(t[e + 3])) e += 3; else break; }
		size_t digits = 0, size = 0; bool lowers = false, longer = true, numbers = true; for (auto& x : g) { digits += x.digits; size += x.size; lowers |= x.lowers; longer &= x.size >= 4 && x.size <= 8; numbers &= x.digits == x.size; }
		const bool whole = last == t.size() || t[last] != L'_', guid = g.size() == 5 && g[0].size == 8 && g[1].size == 4 && g[2].size == 4 && g[3].size == 4 && g[4].size == 12, date = g.size() == 3 && numbers && g[0].size == 4 && g[1].size == 2 && g[2].size == 2;
		bool close = false; for (auto& [a, z] : near_) close |= i > a && i < z;
		const bool key = whole && !guid && ((g.size() >= 3 && longer && !lowers && digits >= 3) || (g.size() >= 2 && numbers && g[0].size >= 8 && g[1].size >= 8));
		const bool told = close && whole && !date && digits >= 3 && size >= 5 && !(t[i] == L'0' && i + 1 < t.size() && l[i + 1] == L'x');
		if (key || told) r += L"<licence>"; else r += t.substr(i, last - i); i = last;
	}
	return r;
}
}
