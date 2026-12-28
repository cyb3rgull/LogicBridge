// Reading disk images: 7-Zip's library (7z.dll, LGPL, unchanged) through its public COM interface. Only what the installer needs.
// A .dmg holds partitions, a partition holds HFS+ or APFS: the inner file system is read as a stream of the outer image, nothing is unpacked in between.
#pragma once
#define NOMINMAX
#include <windows.h>
#include <propidl.h>
#include <algorithm>
#include <atomic>
#include <functional>
#include <memory>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>
namespace seven {
inline GUID iid(BYTE group, BYTE sub) { return {0x23170F69, 0x40C1, 0x278A, {0, 0, 0, group, 0, sub, 0, 0}}; }
inline GUID format(BYTE id) { return {0x23170F69, 0x40C1, 0x278A, {0x10, 0, 0, 1, 0x10, id, 0, 0}}; }
enum : BYTE { kApfs = 0xC3, kHfs = 0xE3, kDmg = 0xE4, k7z = 0x07 };
enum : PROPID { kPath = 3, kName = 4, kIsDir = 6, kSize = 7, kPosix = 53, kSymLink = 54, kAltStream = 63 };
struct In : IUnknown { virtual HRESULT __stdcall Read(void*, UINT32, UINT32*) = 0; };
struct InSeek : In { virtual HRESULT __stdcall Seek(INT64, UINT32, UINT64*) = 0; };
struct Out : IUnknown { virtual HRESULT __stdcall Write(const void*, UINT32, UINT32*) = 0; };
struct Extract : IUnknown {
	virtual HRESULT __stdcall SetTotal(UINT64) = 0; virtual HRESULT __stdcall SetCompleted(const UINT64*) = 0;
	virtual HRESULT __stdcall GetStream(UINT32, Out**, INT32) = 0; virtual HRESULT __stdcall PrepareOperation(INT32) = 0; virtual HRESULT __stdcall SetOperationResult(INT32) = 0;
};
struct Archive : IUnknown {
	virtual HRESULT __stdcall Open(InSeek*, const UINT64*, IUnknown*) = 0; virtual HRESULT __stdcall Close() = 0; virtual HRESULT __stdcall Count(UINT32*) = 0;
	virtual HRESULT __stdcall Property(UINT32, PROPID, PROPVARIANT*) = 0; virtual HRESULT __stdcall Take(const UINT32*, UINT32, INT32, Extract*) = 0;
	virtual HRESULT __stdcall ArchiveProperty(PROPID, PROPVARIANT*) = 0; virtual HRESULT __stdcall Properties(UINT32*) = 0;
	virtual HRESULT __stdcall PropertyInfo(UINT32, BSTR*, PROPID*, VARTYPE*) = 0; virtual HRESULT __stdcall ArchiveProperties(UINT32*) = 0;
	virtual HRESULT __stdcall ArchivePropertyInfo(UINT32, BSTR*, PROPID*, VARTYPE*) = 0;
};
struct Streams : IUnknown { virtual HRESULT __stdcall Stream(UINT32, In**) = 0; };
template <class T> struct Ref {
	T* p = nullptr; Ref() = default; explicit Ref(T* x) : p(x) {} Ref(const Ref& o) : p(o.p) { if (p) p->AddRef(); } Ref(Ref&& o) noexcept : p(o.p) { o.p = nullptr; }
	Ref& operator=(Ref o) { std::swap(p, o.p); return *this; } ~Ref() { if (p) p->Release(); } T* operator->() const { return p; } explicit operator bool() const { return p != nullptr; }
};
template <class I> struct Counted : I {
	std::atomic<ULONG> n{1}; GUID own; explicit Counted(GUID g) : own(g) {} virtual ~Counted() = default;
	ULONG __stdcall AddRef() override { return ++n; } ULONG __stdcall Release() override { const ULONG r = --n; if (!r) delete this; return r; }
	HRESULT __stdcall QueryInterface(REFIID r, void** o) override { if (r == own || r == __uuidof(IUnknown)) { *o = static_cast<I*>(this); AddRef(); return S_OK; } *o = nullptr; return E_NOINTERFACE; }
};
// A personal setup carries files at its own end (pack.py): "setup.exe*0" is the first of them, "setup.exe*1" the second. The end of the setup says where
// they lie: two places with their sizes, then the mark.
struct Within { UINT64 at = 0, size = 0; };
inline Within within(HANDLE h, UINT64 size, int which) { UINT64 b[5]{}; OVERLAPPED o{}; const UINT64 from = size - sizeof b; o.Offset = DWORD(from); o.OffsetHigh = DWORD(from >> 32); DWORD n = 0;
	if (size < sizeof b || which < 0 || which > 1 || !ReadFile(h, b, sizeof b, &n, &o) || n != sizeof b || memcmp(&b[4], "LBWITHIN", 8)) return {}; const Within w{b[2 * which], b[2 * which + 1]}; return w.at < from && w.size <= from - w.at ? w : Within{}; }
struct File : Counted<InSeek> {
	HANDLE h; UINT64 at = 0, size = 0, base = 0;
	explicit File(const std::wstring& given) : Counted(iid(3, 3)) { const size_t star = given.find(L'*'); const std::wstring path = given.substr(0, star);
		h = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr); LARGE_INTEGER s{};
		if (h == INVALID_HANDLE_VALUE || !GetFileSizeEx(h, &s)) { const DWORD e = GetLastError(); if (h != INVALID_HANDLE_VALUE) CloseHandle(h); throw std::runtime_error("open " + std::to_string(e)); } size = s.QuadPart;
		if (star != std::wstring::npos) { const Within w = within(h, size, _wtoi(given.c_str() + star + 1)); if (!w.size) { CloseHandle(h); throw std::runtime_error("nothing within"); } base = w.at; size = w.size; } }
	~File() override { CloseHandle(h); }
	HRESULT __stdcall QueryInterface(REFIID r, void** o) override { if (r == iid(3, 1)) { *o = static_cast<In*>(this); AddRef(); return S_OK; } return Counted::QueryInterface(r, o); }
	HRESULT __stdcall Read(void* b, UINT32 n, UINT32* done) override { if (at >= size) { if (done) *done = 0; return S_OK; } n = UINT32(std::min<UINT64>(n, size - at)); OVERLAPPED o{}; o.Offset = DWORD(base + at); o.OffsetHigh = DWORD((base + at) >> 32); DWORD k = 0;
		if (n && !ReadFile(h, b, n, &k, &o) && GetLastError() != ERROR_HANDLE_EOF) return HRESULT_FROM_WIN32(GetLastError()); at += k; if (done) *done = k; return S_OK; }
	HRESULT __stdcall Seek(INT64 d, UINT32 from, UINT64* now) override { const INT64 t = d + (from == 1 ? INT64(at) : from == 2 ? INT64(size) : 0); if (t < 0) return E_INVALIDARG; at = UINT64(t); if (now) *now = at; return S_OK; }
};
struct Sink : Counted<Out> { std::function<bool(const void*, UINT32)> write; explicit Sink(std::function<bool(const void*, UINT32)> f) : Counted(iid(3, 2)), write(std::move(f)) {}
	HRESULT __stdcall Write(const void* b, UINT32 n, UINT32* done) override { if (done) *done = n; return write(b, n) ? S_OK : E_ABORT; } };
struct Item { std::wstring path; UINT32 index; UINT64 size; bool dir, link; std::wstring target; };
using Create = HRESULT(__stdcall*)(const GUID*, const GUID*, void**);
inline Create& creator() { static Create f = nullptr; return f; }
inline bool load(const std::wstring& dll) { if (creator()) return true; HMODULE m = LoadLibraryExW(dll.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH); return m && (creator() = Create(GetProcAddress(m, "CreateObject"))); }
inline Ref<Archive> open(BYTE id, InSeek* stream) {
	Ref<Archive> a; const GUID f = format(id), i = iid(6, 0x60); if (!creator() || creator()(&f, &i, (void**)&a.p) != S_OK) return {};
	const UINT64 scan = 1 << 23; UINT64 now; stream->Seek(0, 0, &now); if (a->Open(stream, &scan, nullptr) != S_OK) return {}; return a;
}
// The file system that holds the wanted item. `outer` stays alive with it.
struct Volume {
	Ref<Archive> outer; Ref<InSeek> stream; Ref<Archive> files;
	std::vector<Item> list() const {
		// (the path comes with _ for : and \ in names; the name itself is as the file system has it, where HFS+ writes : as /)
		std::vector<Item> r; UINT32 n = 0; files->Count(&n); r.reserve(n); std::unordered_map<std::wstring, std::wstring> names;
		for (UINT32 i = 0; i < n; i++) {
			Item x{L"", i, 0, false, false, L""}; PROPVARIANT v; auto get = [&](PROPID p) { PropVariantInit(&v); files->Property(i, p, &v); };
			get(kAltStream); const bool other = v.vt == VT_BOOL && v.boolVal; PropVariantClear(&v); if (other) continue; // (resource forks)
			get(kPath); if (v.vt == VT_BSTR) x.path = v.bstrVal; PropVariantClear(&v);
			get(kName); if (v.vt == VT_BSTR && !x.path.empty()) { std::wstring own = v.bstrVal; const size_t cut = x.path.find_last_of(L'\\'), at = cut == std::wstring::npos ? 0 : cut + 1; bool odd = false; for (auto& c : own) { if (c == L'/') c = L':', odd = true; else if (c == L'\\') c = wchar_t(0xF05C), odd = true; } if (odd && own.size() == x.path.size() - at) names[x.path] = own; } PropVariantClear(&v);
			get(kIsDir); x.dir = v.vt == VT_BOOL && v.boolVal; PropVariantClear(&v);
			get(kSize); x.size = v.vt == VT_UI8 ? v.uhVal.QuadPart : v.vt == VT_UI4 ? v.ulVal : 0; PropVariantClear(&v);
			get(kPosix); x.link = v.vt == VT_UI4 && (v.ulVal & 0170000) == 0120000; PropVariantClear(&v);
			get(kSymLink); if (v.vt == VT_BSTR) { x.link = true; x.target = v.bstrVal; } PropVariantClear(&v);
			r.push_back(std::move(x));
		}
		if (!names.empty()) for (auto& x : r) { std::wstring p; for (size_t at = 0; at <= x.path.size();) { const size_t e = std::min(x.path.find(L'\\', at), x.path.size()); const auto i = names.find(x.path.substr(0, e)); p += (at ? L"\\" : L"") + (i == names.end() ? x.path.substr(at, e - at) : i->second); at = e + 1; } x.path = p; }
		return r;
	}
};
inline std::vector<Volume> volumes(const std::wstring& path) {
	std::vector<Volume> r; Ref<InSeek> f(new File(path));
	for (BYTE id : {kHfs, kApfs}) if (auto a = open(id, f.p)) { r.push_back({{}, f, a}); return r; } // (an image without compression)
	if (path.find(L'*') != std::wstring::npos) if (auto a = open(k7z, f.p)) { r.push_back({{}, f, a}); return r; }
	auto dmg = open(kDmg, f.p); if (!dmg) return r;
	Ref<Streams> s; const GUID g = iid(6, 0x40); if (dmg->QueryInterface(g, (void**)&s.p) != S_OK) return r;
	UINT32 n = 0; dmg->Count(&n);
	for (UINT32 i = 0; i < n; i++) {
		Ref<In> in; if (s->Stream(i, &in.p) != S_OK || !in) continue; Ref<InSeek> seek; const GUID k = iid(3, 3); if (in->QueryInterface(k, (void**)&seek.p) != S_OK) continue;
		for (BYTE id : {kHfs, kApfs}) if (auto a = open(id, seek.p)) { r.push_back({dmg, seek, a}); break; }
	}
	return r;
}
// Hands the content of the items to `begin` (which answers where it goes) one after the other.
struct Taker : Counted<Extract> {
	std::function<std::function<bool(const void*, UINT32)>(UINT32)> begin; std::function<bool(UINT32, bool)> end; UINT32 now = 0; bool any = false;
	Taker() : Counted(iid(6, 0x20)) {}
	HRESULT __stdcall QueryInterface(REFIID r, void** o) override { if (r == iid(0, 5)) { *o = static_cast<Extract*>(this); AddRef(); return S_OK; } return Counted::QueryInterface(r, o); }
	HRESULT __stdcall SetTotal(UINT64) override { return S_OK; } HRESULT __stdcall SetCompleted(const UINT64*) override { return S_OK; }
	HRESULT __stdcall GetStream(UINT32 i, Out** o, INT32 mode) override { *o = nullptr; any = false; if (mode != 0) return S_OK; auto f = begin(i); if (!f) return E_ABORT; now = i; any = true; *o = new Sink(std::move(f)); return S_OK; }
	HRESULT __stdcall PrepareOperation(INT32) override { return S_OK; }
	HRESULT __stdcall SetOperationResult(INT32 r) override { if (!any) return S_OK; any = false; return end(now, r == 0) ? S_OK : E_ABORT; }
};
}
