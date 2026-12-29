// Plug-ins made for macOS: takes them out of what their makers hand out (disk image, package, zip, folder), keeps them apart from the program, tries each one
// in a process of its own and gives Logic only those that work. The scripts of a package are never run; nothing is written outside the user's own folder of Logic.
//
//   <data>\mac-plugins\<id>\files\Library\Audio\Plug-Ins\Components\X.component   what the package brought, by its place on a Mac
//   <data>\mac-plugins\<id>\plugin.txt                                            what it is, how the check went, what else is linked (the starter reads it)
//   <data>\Users\<user>\Library\Audio\Plug-Ins\Components\X.component             a link to the first: only this makes it a plug-in of Logic
#pragma once
#include "../setup/install.hpp"
namespace mac {
using engine::Digest; using engine::Entry; using engine::Failure; using engine::Progress; using engine::Source; using engine::Target;
using engine::isDir; using engine::isFile; using engine::leaf; using engine::lower; using engine::makeDirs; using engine::raw; using engine::slurp; using engine::stored; using engine::utf8; using engine::wide;
using std::string; using std::wstring;
enum class Trouble { None, Nothing /* no Audio Unit in it */, Apple /* made for Apple's processors alone */, Program /* an installer that is a program of macOS */, Read, Space, Write, Cancelled, InUse };
struct Stop { Trouble what; wstring detail; };
struct Place { wstring target, root, data, user; wstring home() const { return data + L"\\Users\\" + user; } wstring shelf() const { return data + L"\\mac-plugins"; } wstring units() const { return home() + L"\\Library\\Audio\\Plug-Ins\\Components"; } wstring prefix() const { return root + L"\\prefix-objc4"; } };
constexpr const wchar_t* kComponents = L"Library\\Audio\\Plug-Ins\\Components\\";
struct Unit { string type, name, what; bool good = false; };
struct Package { wstring id, file, source; string when, name, maker, version, state /* good, or why not */, detail; wstring program; std::vector<Unit> units; bool good() const { return state == "good"; } };

// ---------------------------------------------------------------- what is wanted of a package
inline std::vector<wstring> parts(const wstring& p) { std::vector<wstring> r; for (size_t at = 0; at <= p.size();) { const size_t e = std::min(p.find_first_of(L"\\/", at), p.size()); if (e > at) { wstring one = p.substr(at, e - at); if (one != L".") r.push_back(stored(one)); } at = e + 1; } return r; }
inline wstring joined(const std::vector<wstring>& v, size_t from = 0) { wstring r; for (size_t i = from; i < v.size(); i++) r += (i > from ? L"\\" : L"") + v[i]; return r; }
// Where a file goes, by its place on a Mac; empty: not needed here (other kinds of plug-ins, programs, services).
inline wstring wanted(const wstring& path, bool package) {
	const auto v = parts(path); for (auto& p : v) if (p == L".." || p.rfind(L"._", 0) == 0 || p == L".DS_Store" || p == L"__MACOSX") return L"";
	for (size_t i = 0; i < v.size(); i++) if (const wstring l = lower(v[i]); l.size() > 10 && l.ends_with(L".component")) return kComponents + joined(v, i);
	if (!package || v.size() < 3) return L""; const wstring all = joined(v), l = lower(all);
	for (const wchar_t* no : {L"library\\application support\\avid\\", L"library\\audio\\plug-ins\\", L"library\\application support\\apple\\"}) if (l.rfind(no, 0) == 0) return L"";
	for (const wchar_t* yes : {L"library\\application support\\", L"library\\audio\\", L"library\\frameworks\\", L"users\\shared\\"}) if (l.rfind(yes, 0) == 0) return all;
	return L"";
}
// Takes files as they come and puts them where they belong below `root`.
struct Shelf {
	wstring root; Progress& p; std::vector<Entry> links; size_t files = 0, components = 0; bool programs = false; std::unique_ptr<Target> now; Shelf(const wstring& r, Progress& q) : root(r), p(q) {}
	void look(const wstring& path) { if (lower(path).find(L".app\\contents\\macos\\") != wstring::npos) programs = true; }
	bool begin(const wstring& path, bool package) { look(path); const wstring to = wanted(path, package); if (to.empty()) return false; const wstring at = root + L"\\" + to; makeDirs(at.substr(0, at.find_last_of(L'\\'))); DeleteFileW(raw(at).c_str()); now = std::make_unique<Target>(at); files++; if (to.rfind(kComponents, 0) == 0) components++; return true; }
	void data(const void* b, size_t n) { p.done += n; if (p.stop) throw Stop{Trouble::Cancelled, L""}; if (now && !now->write(b, DWORD(n))) throw Stop{GetLastError() == ERROR_DISK_FULL ? Trouble::Space : Trouble::Write, L""}; }
	void end() { now.reset(); }
	void link(const wstring& path, const string& target, bool package) { const wstring to = wanted(path, package); if (to.empty() || target.empty() || target[0] == '/') return; Entry e; e.to = to; e.link = true; e.target = target; links.push_back(e); }
};
// Items of an archive one after the other; what `begin` refuses is passed over.
inline void take(const seven::Volume& v, std::vector<UINT32> index, const std::function<bool(UINT32)>& begin, const std::function<void(const void*, size_t)>& data, const std::function<void()>& end) {
	if (index.empty()) return; std::sort(index.begin(), index.end()); std::exception_ptr bad; size_t got = 0; bool open = false, whole = true; auto* t = new seven::Taker;
	t->begin = [&](UINT32 i) -> std::function<bool(const void*, UINT32)> { try { open = begin(i); } catch (...) { bad = std::current_exception(); return {}; } return [&](const void* b, UINT32 n) { try { if (open) data(b, n); return true; } catch (...) { bad = std::current_exception(); return false; } }; };
	t->end = [&](UINT32, bool good) { got++; whole &= good; try { if (open) end(); return true; } catch (...) { bad = std::current_exception(); return false; } };
	const HRESULT r = v.files->Take(index.data(), UINT32(index.size()), 0, t); t->Release(); if (bad) std::rethrow_exception(bad); if (r != S_OK || got != index.size() || !whole) throw Stop{Trouble::Read, L""};
}

// ---------------------------------------------------------------- the content of a package: cpio, packed with gzip, bzip2 or in blocks of xz (pbzx)
struct Cpio {
	Shelf& to; wstring base; string head; enum { Head, Name, Data, Link, Gap, Over } at = Head; UINT64 left = 0, size = 0, gap = 0; size_t need = 76; bool newer = false, open = false; UINT32 mode = 0; wstring path; string text;
	Cpio(Shelf& s, const wstring& b) : to(s), base(b) {}
	static UINT64 number(const string& s, size_t from, size_t n, int base) { UINT64 v = 0; for (size_t i = from; i < from + n; i++) { const char c = s[i]; const int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : 99; if (d >= base) throw Stop{Trouble::Read, L"cpio"}; v = v * base + d; } return v; }
	void feed(const void* b, size_t n) {
		const char* c = (const char*)b;
		while (n || (at != Head && at != Name && !left)) {
			if (at == Over) return;
			if (at == Head || at == Name) {
				const size_t k = std::min(n, need - head.size()); head.append(c, k); c += k; n -= k;
				if (at == Head && head.size() >= 6 && !newer && need == 76) { if (!head.compare(0, 6, "070701") || !head.compare(0, 6, "070702")) { newer = true; need = 110; } else if (head.compare(0, 6, "070707")) throw Stop{Trouble::Read, L"cpio"}; }
				if (head.size() < need) { if (!n) return; continue; }
				if (at == Head) { mode = UINT32(newer ? number(head, 14, 8, 16) : number(head, 18, 6, 8)); const size_t name = size_t(newer ? number(head, 94, 8, 16) : number(head, 59, 6, 8)); size = newer ? number(head, 54, 8, 16) : number(head, 65, 11, 8); if (!name || name > 8192) throw Stop{Trouble::Read, L"cpio"}; need += name; if (newer) need = (need + 3) & ~size_t(3); at = Name; continue; }
				string name = head.substr(newer ? 110 : 76); name = name.c_str(); if (name == "TRAILER!!!") { at = Over; return; }
				path = base + L"\\" + wide(name); gap = newer ? (4 - size % 4) % 4 : 0; left = size; text.clear(); const UINT32 kind = mode & 0170000;
				if (kind == 0120000) at = Link; else { at = Data; open = kind == 0100000 && to.begin(path, true); } continue;
			}
			const size_t k = size_t(std::min<UINT64>(n, left)); if (at == Data) { if (open && k) to.data(c, k); else to.p.done += k; } else if (at == Link) text.append(c, k); c += k; n -= k; left -= k;
			if (left) return; if (at == Data && open) to.end(), open = false; if (at == Link) to.link(path, text, true);
			if (at != Gap && gap) { at = Gap; left = gap; gap = 0; continue; } at = Head; head.clear(); need = 76; newer = false;
		}
	}
	bool whole() const { return at == Over; }
};
struct Blocks { // pbzx: blocks that are packed with xz or lie there as they are
	std::function<void(const void*, size_t)> out; string held; size_t need = 12; bool first = true, body = false; UINT64 plain = 0;
	void block() { if (held.compare(0, 6, string("\xFD" "7zXZ\0", 6))) { out(held.data(), held.size()); return; }
		seven::Ref<seven::InSeek> m(new engine::Memory(held.data(), held.size())); auto a = seven::open(0x0C, m.p); if (!a) throw Stop{Trouble::Read, L"xz"}; take({{}, m, a}, {0}, [](UINT32) { return true; }, out, [] {}); }
	void feed(const char* c, size_t n) { while (n) { const size_t k = std::min(n, need - held.size()); held.append(c, k); c += k; n -= k; if (held.size() < need) return;
		if (first) { if (held.compare(0, 4, "pbzx")) throw Stop{Trouble::Read, L"pbzx"}; first = false; need = 16; } else if (!body) { UINT64 size = 0; for (int i = 8; i < 16; i++) size = size << 8 | BYTE(held[i]); if (!size || size > (1ull << 30)) throw Stop{Trouble::Read, L"pbzx"}; need = size_t(size); body = true; } else { block(); body = false; need = 16; } held.clear(); } }
};
struct Scratch { wstring dir; int n = 0; explicit Scratch(const wstring& d) : dir(d) { makeDirs(d); } ~Scratch() { engine::removeTree(dir); } wstring next() { return dir + L"\\" + std::to_wstring(++n); } };
inline string attribute(const string& xml, const char* name) { const string k = string(" ") + name + "=\""; const size_t i = xml.find(k); if (i == string::npos) return ""; const size_t e = xml.find('"', i + k.size()); return e == string::npos ? "" : engine::unescape(xml.substr(i + k.size(), e - i - k.size())); }
inline void payload(const wstring& file, const wstring& base, Shelf& to) {
	string head; { HANDLE h = CreateFileW(raw(file).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr); if (h == INVALID_HANDLE_VALUE) throw Stop{Trouble::Read, file}; head.resize(6); DWORD n = 0; ReadFile(h, head.data(), 6, &n, nullptr); head.resize(n); CloseHandle(h); } if (head.empty()) return;
	Cpio cpio(to, base); auto feed = [&](const void* b, size_t n) { cpio.feed(b, n); }; const int kind = !head.compare(0, 2, "\x1f\x8b") ? 0xEF : !head.compare(0, 3, "BZh") ? 0x02 : !head.compare(0, 5, "\xFD" "7zXZ") ? 0x0C : 0;
	if (kind) { seven::Ref<seven::InSeek> f(new seven::File(raw(file))); auto a = seven::open(BYTE(kind), f.p); if (!a) throw Stop{Trouble::Read, L"payload"}; take({{}, f, a}, {0}, [](UINT32) { return true; }, feed, [] {}); }
	else { const bool blocks = !head.compare(0, 4, "pbzx"); Blocks b{feed}; HANDLE h = CreateFileW(raw(file).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr); struct Close { HANDLE h; ~Close() { CloseHandle(h); } } close{h}; std::vector<char> c(1 << 20); for (DWORD n = 0; ReadFile(h, c.data(), DWORD(c.size()), &n, nullptr) && n;) { if (blocks) b.feed(c.data(), n); else feed(c.data(), n); } }
	if (!cpio.whole()) throw Stop{Trouble::Read, L"payload"};
}
inline bool foreign(const wstring& name) { const wstring l = lower(leaf(name)); return l.find(L"uninstall") != wstring::npos || l.find(L"deinstall") != wstring::npos; }
inline bool isPackage(const wstring& name) { const wstring l = lower(name); return l.ends_with(L".pkg") || l.ends_with(L".mpkg"); }
inline void fromPackage(const wstring& file, Shelf& to, Scratch& s) { // a flat package: xar with one or more parts, each with PackageInfo and Payload
	seven::Ref<seven::InSeek> f(new seven::File(raw(file))); auto a = seven::open(0xE1, f.p); if (!a) throw Stop{Trouble::Read, leaf(file)}; const seven::Volume v{{}, f, a}; const auto items = v.list();
	std::map<wstring, string> info; for (auto& i : items) if (leaf(i.path) == L"PackageInfo") info[i.path.substr(0, i.path.size() - 11)] = engine::itemText(v, i.index);
	for (auto& [dir, xml] : info) to.p.total += strtoull(attribute(xml, "installKBytes").c_str(), nullptr, 10) * 1024;
	for (auto& [dir, xml] : info) for (auto& i : items) if (i.path == dir + L"Payload" && i.size) {
		const wstring part = s.next(); { std::unique_ptr<Target> o; take(v, {i.index}, [&](UINT32) { o = std::make_unique<Target>(part); return true; }, [&](const void* b, size_t n) { if (to.p.stop) throw Stop{Trouble::Cancelled, L""}; if (!o->write(b, DWORD(n))) throw Stop{Trouble::Space, L""}; }, [&] { o.reset(); }); }
		wstring base = wide(attribute(xml, "install-location")); std::replace(base.begin(), base.end(), L'/', L'\\'); payload(part, base, to); DeleteFileW(raw(part).c_str()); }
	if (info.empty()) throw Stop{Trouble::Read, leaf(file)};
}
inline void fromAny(const wstring& given, Shelf& to, Scratch& s, int depth);
// A package of the old kind is a folder: X.pkg\Contents\Archive.pax.gz. Answers "X.pkg\".
inline wstring oldKind(const wstring& path) { static const wstring end = L"\\contents\\archive.pax.gz"; const wstring l = lower(path); if (!l.ends_with(end)) return L""; const wstring dir = path.substr(0, path.size() - end.size()); return isPackage(dir) && !foreign(dir) ? dir + L"\\" : L""; }
// Disk images and zips: plug-ins that lie there as they are, and packages.
inline void fromVolume(const seven::Volume& v, Shelf& to, Scratch& s, int depth) {
	const auto items = v.list(); std::map<UINT32, const seven::Item*> which; std::vector<UINT32> plain, packs; std::vector<wstring> old;
	for (auto& i : items) if (const wstring o = oldKind(i.path); !o.empty()) old.push_back(o);
	for (auto& i : items) { which[i.index] = &i; to.look(i.path); if (i.dir) continue; const wstring l = lower(i.path); if (l.find(L"__macosx\\") != wstring::npos || leaf(i.path).rfind(L"._", 0) == 0) continue;
		if (i.link) { const string t = i.target.empty() ? engine::itemText(v, i.index) : utf8(i.target); to.link(i.path, t, false); continue; }
		if (!wanted(i.path, false).empty()) { plain.push_back(i.index); to.p.total += i.size; continue; }
		if (depth < 3 && (isPackage(l) || l.ends_with(L".dmg") || l.ends_with(L".zip")) && !foreign(i.path)) packs.push_back(i.index), to.p.total += i.size; }
	take(v, plain, [&](UINT32 i) { return to.begin(which.at(i)->path, false); }, [&](const void* b, size_t n) { to.data(b, n); }, [&] { to.end(); });
	for (UINT32 i : packs) { const wstring at = s.next() + L"-" + stored(leaf(which.at(i)->path)); { std::unique_ptr<Target> o; take(v, {i}, [&](UINT32) { o = std::make_unique<Target>(at); return true; }, [&](const void* b, size_t n) { to.p.done += n; if (to.p.stop) throw Stop{Trouble::Cancelled, L""}; if (!o->write(b, DWORD(n))) throw Stop{Trouble::Space, L""}; }, [&] { o.reset(); }); } fromAny(at, to, s, depth + 1); DeleteFileW(raw(at).c_str()); }
	for (auto& dir : old) for (auto& i : items) if (i.path == dir + L"Contents\\Archive.pax.gz") { const wstring part = s.next(); { std::unique_ptr<Target> o; take(v, {i.index}, [&](UINT32) { o = std::make_unique<Target>(part); return true; }, [&](const void* b, size_t n) { if (!o->write(b, DWORD(n))) throw Stop{Trouble::Space, L""}; }, [&] { o.reset(); }); }
		string where; for (auto& k : items) if (k.path == dir + L"Contents\\Info.plist") { const auto p = engine::plist(engine::itemText(v, k.index)); if (auto w = p.find("IFPkgFlagDefaultLocation"); w != p.end()) where = w->second; } payload(part, wide(where), to); DeleteFileW(raw(part).c_str()); }
}
inline void fromAny(const wstring& given, Shelf& to, Scratch& s, int depth) {
	const wstring l = lower(given);
	if (isFile(given)) {
		if (isPackage(l)) return fromPackage(given, to, s);
		if (l.ends_with(L".zip")) { seven::Ref<seven::InSeek> f(new seven::File(raw(given))); auto a = seven::open(0x01, f.p); if (!a) throw Stop{Trouble::Read, leaf(given)}; return fromVolume({{}, f, a}, to, s, depth); }
		std::vector<seven::Volume> v; try { v = seven::volumes(raw(given)); } catch (const std::exception&) {} if (v.empty()) throw Stop{Trouble::Read, leaf(given)}; for (auto& one : v) fromVolume(one, to, s, depth); return;
	}
	if (!isDir(given)) throw Stop{Trouble::Read, leaf(given)};
	std::vector<Entry> all; UINT64 bytes = 0; engine::walk(given, all, bytes); const wstring own = leaf(given); std::vector<wstring> packs;
	for (auto& e : all) { const wstring path = own + L"\\" + e.to; to.look(path); if (e.link) { to.link(path, e.target, false); continue; } if (e.dir) continue;
		if (const wstring o = oldKind(path); !o.empty()) { const wstring dir = e.from.substr(0, e.from.size() - 15); const auto i = engine::plist(slurp(dir + L"\\Info.plist")); const auto w = i.find("IFPkgFlagDefaultLocation"); payload(e.from, w == i.end() ? L"" : wide(w->second), to); continue; }
		if (wanted(path, false).empty()) { const wstring n = lower(e.to); if (depth < 2 && (isPackage(n) || n.ends_with(L".dmg") || n.ends_with(L".zip")) && !foreign(e.to)) packs.push_back(e.from); continue; }
		to.p.total += e.size; HANDLE h = CreateFileW(raw(e.from).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr); if (h == INVALID_HANDLE_VALUE) throw Stop{Trouble::Read, e.to}; struct Close { HANDLE h; ~Close() { CloseHandle(h); } } close{h};
		if (to.begin(path, false)) { std::vector<char> c(1 << 20); for (DWORD n = 0; ReadFile(h, c.data(), DWORD(c.size()), &n, nullptr) && n;) to.data(c.data(), n); to.end(); } }
	for (auto& p : packs) fromAny(p, to, s, depth + 1);
}

// ---------------------------------------------------------------- the list
inline std::vector<string> cut(const string& l, char by = '\t') { std::vector<string> r; for (size_t at = 0; at <= l.size();) { const size_t e = std::min(l.find(by, at), l.size()); r.push_back(l.substr(at, e - at)); at = e + 1; } return r; }
inline string clean(string s) { for (char& c : s) if (c == '\t' || c == '\n' || c == '\r') c = ' '; return s; }
struct Record { wstring id; string source, when; std::vector<Package> packages; std::vector<wstring> links; };
inline Record read(const Place& at, const wstring& id) {
	Record r; r.id = id; for (auto& l : cut(slurp(at.shelf() + L"\\" + id + L"\\plugin.txt"), '\n')) { auto f = cut(l); f.resize(9); if (f[0] == "source") r.source = f[1]; else if (f[0] == "when") r.when = f[1]; else if (f[0] == "link") r.links.push_back(wide(f[1]));
		else if (f[0] == "package") { Package p; p.id = id; p.file = wide(f[1]); p.program = wide(f[2]); p.name = f[3]; p.maker = f[4]; p.version = f[5]; p.state = f[6]; p.detail = f[7]; r.packages.push_back(p); }
		else if (f[0] == "unit" && !r.packages.empty()) r.packages.back().units.push_back({f[1], f[2], f[4], f[3] == "good"}); }
	for (auto& p : r.packages) p.source = wide(r.source), p.when = r.when; return r;
}
inline void write(const Place& at, const Record& r) {
	string t = "source\t" + clean(r.source) + "\nwhen\t" + r.when + "\n"; for (auto& p : r.packages) { t += "package\t" + utf8(p.file) + "\t" + utf8(p.program) + "\t" + clean(p.name) + "\t" + clean(p.maker) + "\t" + p.version + "\t" + p.state + "\t" + clean(p.detail) + "\n"; for (auto& u : p.units) t += "unit\t" + u.type + "\t" + clean(u.name) + "\t" + (u.good ? "good" : "bad") + "\t" + clean(u.what) + "\n"; }
	for (auto& l : r.links) t += "link\t" + utf8(l) + "\n"; engine::put(at.shelf() + L"\\" + r.id + L"\\plugin.txt", t);
}
inline std::vector<wstring> below(const wstring& dir, bool folders) { std::vector<wstring> r; WIN32_FIND_DATAW f{}; HANDLE h = FindFirstFileW((raw(dir) + L"\\*").c_str(), &f); if (h == INVALID_HANDLE_VALUE) return r; do { const wstring n = f.cFileName; if (n != L"." && n != L".." && (!folders || (f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY))) r.push_back(n); } while (FindNextFileW(h, &f)); FindClose(h); std::sort(r.begin(), r.end()); return r; }
inline std::vector<Record> all(const Place& at) { std::vector<Record> r; for (auto& n : below(at.shelf(), true)) if (isFile(at.shelf() + L"\\" + n + L"\\plugin.txt")) r.push_back(read(at, n)); return r; }
inline bool isLink(const wstring& p) { const DWORD a = GetFileAttributesW(raw(p).c_str()); return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_REPARSE_POINT); }
inline bool there(const wstring& p) { return GetFileAttributesW(raw(p).c_str()) != INVALID_FILE_ATTRIBUTES; }

// ---------------------------------------------------------------- links
inline wstring hostOf(const Place& at, const wstring& rel) { return lower(rel).rfind(L"users\\", 0) == 0 ? at.data + L"\\" + rel : at.prefix() + L"\\" + rel; } // (Users is a link into the user's data)
// What comes along with a plug-in is linked at the highest place that Logic's own folders do not have; says what was linked.
inline void lay(const Place& at, const wstring& files, const wstring& rel, std::vector<wstring>& links) {
	const wstring from = files + (rel.empty() ? L"" : L"\\" + rel); for (auto& n : below(from, false)) { const wstring r = rel.empty() ? n : rel + L"\\" + n; if (lower(r) == L"library\\audio\\plug-ins") continue; const wstring host = hostOf(at, r), own = from + L"\\" + n;
		if (isDir(own)) { if (r.find(L'\\') == wstring::npos || lower(r) == L"library\\audio" || lower(r) == L"library\\application support" || lower(r) == L"library\\frameworks" || lower(r) == L"users\\shared") { makeDirs(host); lay(at, files, r, links); continue; }
			if (isLink(host) && !isDir(host)) RemoveDirectoryW(raw(host).c_str()); // (leads nowhere any more)
			if (!there(host)) { engine::junction(host, own); links.push_back(r); } else lay(at, files, r, links); }
		else if (!there(host)) { makeDirs(host.substr(0, host.find_last_of(L'\\'))); if (CreateHardLinkW(raw(host).c_str(), raw(own).c_str(), nullptr) || CopyFileW(raw(own).c_str(), raw(host).c_str(), TRUE)) links.push_back(r); } }
}
inline void unlink(const wstring& p) { if (isLink(p)) RemoveDirectoryW(raw(p).c_str()); else if (isFile(p)) DeleteFileW(raw(p).c_str()); }
inline void show(const Place& at, const Package& p, bool on) { const wstring to = at.units() + L"\\" + p.file; if (isLink(to)) RemoveDirectoryW(raw(to).c_str()); if (on && !there(to)) { makeDirs(at.units()); engine::junction(to, at.shelf() + L"\\" + p.id + L"\\files\\" + kComponents + p.file); } }
// After a newer LogicBridge was installed over this one its folders are new: the links are made again.
inline int restore(const Place& at) { int n = 0; for (auto& r : all(at)) { Record now = r; now.links.clear(); for (auto& l : r.links) if (const wstring h = hostOf(at, l); there(h)) now.links.push_back(l); const size_t had = now.links.size(); lay(at, at.shelf() + L"\\" + r.id + L"\\files", L"", now.links); if (now.links.size() != had) { n += int(now.links.size() - had); write(at, now); } for (auto& p : r.packages) if (p.good() != isLink(at.units() + L"\\" + p.file)) { show(at, p, p.good()); n++; } } return n; }

// ---------------------------------------------------------------- the check
inline bool forIntel(const wstring& file, bool& program) { // (program: it is one of macOS at all)
	string b(4096, 0); HANDLE h = CreateFileW(raw(file).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr); DWORD n = 0; if (h != INVALID_HANDLE_VALUE) { ReadFile(h, b.data(), 4096, &n, nullptr); CloseHandle(h); } program = false; if (n < 32) return false; auto be = [&](size_t i) { return UINT32(BYTE(b[i])) << 24 | BYTE(b[i + 1]) << 16 | BYTE(b[i + 2]) << 8 | BYTE(b[i + 3]); };
	if (be(0) == 0xCFFAEDFE) { program = true; return be(4) == 0x07000001; } if (be(0) != 0xCAFEBABE && be(0) != 0xCAFEBABF) return false; program = true; const size_t step = be(0) == 0xCAFEBABF ? 32 : 20; for (UINT32 i = 0; i < be(4) && 8 + (i + 1) * step <= n; i++) if (be(8 + i * step) == 0x01000007) return true; return false;
}
inline bool guarded(const wstring& component) { // copy protection that needs its maker's own service: such a plug-in can't work here, and nothing is done about it
	const wstring dir = component + L"\\Contents\\MacOS"; for (auto& n : below(dir, false)) { const string b = slurp(dir + L"\\" + n); for (const char* mark : {"com.paceap", "PACEAntiPiracy", "iLok License Manager"}) if (b.find(mark) != string::npos) return true; } return false; }
inline wstring guestOf(const wstring& host) { wstring r = L"/Volumes/" + host.substr(0, 1) + host.substr(2); std::replace(r.begin(), r.end(), L'\\', L'/'); return r; }
// Tries the plug-in as Logic would use it (bin\aucheck), on a desktop nobody sees, without sound. Fills in the state.
inline void check(const Place& at, Package& p, std::atomic<bool>& stop, const std::function<void(const string&)>& say = {}) {
	p.units.clear(); p.state = "unknown"; p.detail.clear(); const wstring own = at.shelf() + L"\\" + p.id + L"\\files\\" + kComponents + p.file; const auto info = engine::plist(slurp(own + L"\\Contents\\Info.plist")); auto get = [&](const char* k) { auto i = info.find(k); return i == info.end() ? string() : i->second; };
	p.program = wide(get("CFBundleExecutable")); if (p.program.find_first_of(L"\\/;") != wstring::npos) p.program.clear(); p.name = get("CFBundleName"); if (p.name.empty()) p.name = utf8(p.file.substr(0, p.file.size() - 10)); p.version = get("CFBundleShortVersionString"); if (p.version.empty()) p.version = get("CFBundleVersion"); p.maker.clear();
	bool program = false; const bool intel = !p.program.empty() && forIntel(own + L"\\Contents\\MacOS\\" + p.program, program); if (!program) { p.state = "damaged"; return; } if (!intel) { p.state = "apple"; return; }
	show(at, p, true); const wstring home = at.home(), component = at.units() + L"\\" + p.file, logs = at.data + L"\\Logs\\mac-check"; makeDirs(logs); makeDirs(home + L"\\tmp"); const wstring outFile = logs + L"\\" + p.file + L".txt", errFile = logs + L"\\" + p.file + L".err";
	SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE}; auto file = [&](const wstring& f) { return CreateFileW(raw(f).c_str(), GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, 0, nullptr); }; HANDLE o = file(outFile), e = file(errFile);
	std::map<wstring, wstring> env; { wchar_t* all = GetEnvironmentStringsW(); for (wchar_t* c = all; *c; c += wcslen(c) + 1) if (wchar_t* q = wcschr(c + 1, L'=')) env[wstring(c, q)] = q + 1; FreeEnvironmentStringsW(all); }
	const wstring own_[][2] = {{L"LB_DATA_HOME", at.data}, {L"LB_AU_IMAGES", component + L"\\Contents\\MacOS\\" + p.program}, {L"LOGICBRIDGE_GUEST_OBJC", L"1"}, {L"HOME", L"/Users/" + at.user}, {L"TMPDIR", L"/Users/" + at.user + L"/tmp/"}, {L"LB_NO_VST3", L"1"}, {L"LB_INSERT_LIBRARIES", at.prefix() + L"\\System\\Library\\Frameworks\\CoreServices.framework\\Frameworks\\LaunchServices.framework\\LaunchServices"}};
	for (auto& [k, v] : own_) env[k] = v; wstring block; for (auto& [k, v] : env) block += k + L"=" + v + L'\0'; block += L'\0';
	const wstring desk = L"LogicBridgeCheck"; HDESK d = CreateDesktopW(desk.c_str(), nullptr, nullptr, 0, GENERIC_ALL, nullptr); STARTUPINFOW si{sizeof si}; si.lpDesktop = (wchar_t*)desk.c_str(); si.dwFlags = STARTF_USESTDHANDLES; si.hStdOutput = o; si.hStdError = e; PROCESS_INFORMATION pi{};
	wstring line = L"\"" + at.root + L"\\bin\\LogicPro.exe\" --tolerate-missing --prefix \"" + at.prefix() + L"\" --arch x86_64 \"" + at.root + L"\\bin\\aucheck\" \"/Users/" + at.user + L"/Library/Audio/Plug-Ins/Components/" + p.file + L"\"";
	const BOOL good = d && CreateProcessW(nullptr, line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED, block.data(), at.target.c_str(), &si, &pi); if (o != INVALID_HANDLE_VALUE) CloseHandle(o); if (e != INVALID_HANDLE_VALUE) CloseHandle(e);
	if (!good) { if (d) CloseDesktop(d); show(at, p, false); p.detail = "the check does not start"; return; }
	HANDLE job = CreateJobObjectW(nullptr, nullptr); JOBOBJECT_EXTENDED_LIMIT_INFORMATION lim{}; lim.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE; SetInformationJobObject(job, JobObjectExtendedLimitInformation, &lim, sizeof lim); AssignProcessToJobObject(job, pi.hProcess); ResumeThread(pi.hThread);
	bool hung = false; size_t seen = 0; ULONGLONG last = GetTickCount64(); while (WaitForSingleObject(pi.hProcess, 100) == WAIT_TIMEOUT) { HANDLE h = CreateFileW(raw(outFile).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr); string t; if (h != INVALID_HANDLE_VALUE) { t.resize(1 << 20); DWORD n = 0; ReadFile(h, t.data(), DWORD(t.size()), &n, nullptr); t.resize(n); CloseHandle(h); }
		if (t.size() != seen) { seen = t.size(); last = GetTickCount64(); if (say) for (auto& l : cut(t, '\n')) if (auto f = cut(l); f.size() > 7 && f[0] == "LBAU" && f[1] == "unit") say(f[7]); } if (stop || GetTickCount64() - last > 90000) { hung = !stop; TerminateProcess(pi.hProcess, 124); WaitForSingleObject(pi.hProcess, 5000); break; } }
	DWORD code = 1; GetExitCodeProcess(pi.hProcess, &code); CloseHandle(pi.hThread); CloseHandle(pi.hProcess); CloseHandle(job); CloseDesktop(d); if (stop) { show(at, p, false); throw Stop{Trouble::Cancelled, L""}; }
	std::map<int, Unit> units; string step, why; int now = -1; bool ended = false;
	for (auto& l : cut(slurp(outFile), '\n')) { if (!l.empty() && l.back() == '\r') l.pop_back(); auto f = cut(l); if (f[0] != "LBAU") continue; f.resize(8); const int n = atoi(f[2].c_str()); if (f[1] == "unit") { units[n] = {f[3], f[7], "", false}; now = n; } else if (f[1] == "step") step = f[3]; else if (f[1] == "good") units[n].good = true, units[n].what = f[3] + " " + f[4]; else if (f[1] == "bad") { if (n < 0) why = f[3]; else units[n].what = f[3]; } else if (f[1] == "end") ended = true; }
	if (!ended && now >= 0 && !units[now].good && units[now].what.empty()) units[now].what = (hung ? "hangs: " : "crash: ") + step; int fine = 0; for (auto& [n, u] : units) { fine += u.good; if (!u.good && why.empty()) why = u.what; const size_t c = u.name.find(": "); if (p.maker.empty() && c != string::npos) p.maker = u.name.substr(0, c); if (c != string::npos) u.name = u.name.substr(c + 2); p.units.push_back(u); }
	if (p.units.size() == 1 && !p.units[0].name.empty()) p.name = p.units[0].name; p.detail = why;
	if (fine) p.state = "good"; else if (guarded(own)) p.state = "guarded"; else if (units.empty() && why.find("names no Audio Unit") != string::npos) p.state = "old"; else if (hung) p.state = "hangs"; else if (!ended) p.state = "crash", p.detail += " (" + std::to_string(int(code)) + ")"; else p.state = "refuses";
	show(at, p, p.good()); if (p.good()) DeleteFileW(raw(errFile).c_str());
}

// ---------------------------------------------------------------- adding and taking away
inline bool logicRuns(const Place& at) { return engine::logicOpen(at.target); }
inline void remove(const Place& at, const wstring& id, const wstring& file) { // the rest of what the package brought goes with its last plug-in
	Record r = read(at, id); const wstring dir = at.shelf() + L"\\" + id; std::vector<Package> stay; for (auto& p : r.packages) { if (lower(p.file) != lower(file)) { stay.push_back(p); continue; } const wstring own = dir + L"\\files\\" + kComponents + p.file, gone = dir + L"\\gone"; show(at, p, false); if (isDir(own) && !MoveFileExW(raw(own).c_str(), raw(gone).c_str(), 0)) { show(at, p, p.good()); throw Stop{Trouble::InUse, L""}; } engine::removeTree(gone); }
	r.packages = stay; if (!stay.empty()) { write(at, r); return; } for (auto& l : r.links) unlink(hostOf(at, l)); engine::removeTree(dir);
}
inline string today() { SYSTEMTIME t; GetLocalTime(&t); char b[32]; snprintf(b, sizeof b, "%04d-%02d-%02d", t.wYear, t.wMonth, t.wDay); return b; }
struct Added { std::vector<Package> packages; bool apple = false; };
// phase 0: reading, 1: checking (say names what), 2: over
inline Added add(const Place& at, const wstring& given, Progress& p, const std::function<void(const string&)>& say = {}) {
	Added r; wstring path = given; while (path.size() > 3 && (path.back() == L'\\' || path.back() == L'/')) path.pop_back(); std::replace(path.begin(), path.end(), L'/', L'\\'); const wstring part = at.shelf() + L"\\.neu-" + std::to_wstring(GetCurrentProcessId()); engine::removeTree(part); struct Clear { wstring d; ~Clear() { engine::removeTree(d); } } clear{part};
	try {
		p.phase = 0; Shelf shelf(part + L"\\files", p); { Scratch s(part + L"\\tmp"); fromAny(path, shelf, s, 0); }
		const wstring files = part + L"\\files", dir = files + L"\\" + wstring(kComponents, wcslen(kComponents) - 1); std::vector<wstring> found; for (auto& n : below(dir, true)) { bool program = false; const auto info = engine::plist(slurp(dir + L"\\" + n + L"\\Contents\\Info.plist")); const auto x = info.find("CFBundleExecutable"); if (x != info.end() && !forIntel(dir + L"\\" + n + L"\\Contents\\MacOS\\" + wide(x->second), program) && program) { r.apple = true; engine::removeTree(dir + L"\\" + n); continue; } found.push_back(n); }
		if (found.empty()) throw Stop{r.apple ? Trouble::Apple : shelf.programs ? Trouble::Program : Trouble::Nothing, leaf(path)};
		string base; for (wchar_t c : lower(found[0].substr(0, found[0].size() - 10))) if (c < 128 && isalnum(c)) base += char(c); if (base.empty()) base = "plugin"; if (base.size() > 24) base.resize(24);
		for (auto& old : all(at)) for (auto& q : old.packages) for (auto& n : found) if (lower(q.file) == lower(n)) remove(at, old.id, q.file); // (a newer one takes the place of the older)
		wstring id = wide(base); for (int i = 2; there(at.shelf() + L"\\" + id); i++) id = wide(base) + L"-" + std::to_wstring(i);
		if (!shelf.links.empty()) { Source s; for (auto& l : shelf.links) { bool gone = false; for (wstring up = l.to; !up.empty();) { if (lower(up).rfind(lower(kComponents), 0) == 0 && !there(files + L"\\" + up.substr(0, up.find(L'\\', wcslen(kComponents))))) gone = true; break; } if (!gone && !there(files + L"\\" + l.to)) s.entries.push_back(l); } engine::Written w; engine::makeLinks(s, files, at.shelf() + L"\\" + id + L"\\files", w, true); }
		makeDirs(at.shelf()); for (int i = 0;; i++) { if (MoveFileExW(raw(files).c_str(), raw(part + L"\\ready").c_str(), 0)) break; if (i > 40) throw Stop{Trouble::Write, L""}; Sleep(100); } makeDirs(at.shelf() + L"\\" + id); if (!MoveFileExW(raw(part + L"\\ready").c_str(), raw(at.shelf() + L"\\" + id + L"\\files").c_str(), 0)) throw Stop{Trouble::Write, L""};
		Record rec; rec.id = id; rec.source = utf8(leaf(path)); rec.when = today(); for (auto& n : found) { Package q; q.id = id; q.file = n; q.state = "unknown"; rec.packages.push_back(q); }
		try { lay(at, at.shelf() + L"\\" + id + L"\\files", L"", rec.links); write(at, rec); p.phase = 1; for (auto& q : rec.packages) { if (say) say(utf8(q.file.substr(0, q.file.size() - 10))); check(at, q, p.stop, say); write(at, rec); } }
		catch (...) { write(at, rec); for (auto& q : rec.packages) try { remove(at, id, q.file); } catch (...) {} throw; }
		r.packages = rec.packages; p.phase = 2; p.done = p.total; return r;
	} catch (const Failure& f) { throw Stop{f.what == engine::Fault::Space ? Trouble::Space : f.what == engine::Fault::Write ? Trouble::Write : Trouble::Read, f.detail}; } catch (const std::exception&) { throw Stop{Trouble::Read, leaf(path)}; }
}
inline Package again(const Place& at, const wstring& id, const wstring& file, std::atomic<bool>& stop) { Record r = read(at, id); for (auto& p : r.packages) if (lower(p.file) == lower(file)) { check(at, p, stop); write(at, r); return p; } throw Stop{Trouble::Read, file}; }
}
