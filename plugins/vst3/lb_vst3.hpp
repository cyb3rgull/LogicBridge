#pragma once
// LogicBridge: Windows plug-ins (VST 3) for the guest's Audio Unit host (darling/audio/lb_audiounits.m). Guest code calls the
// lbv3_* functions (SysV ABI) through the host symbol table.
//
// * What is installed is found by a program of its own (lbvst3scan.exe, one process per file: a plug-in that hangs or crashes
//   while it is looked at takes nothing with it); results are kept with size and date of the file.
// * VST 3 wants everything but the processing on one thread with a message loop: the window thread (lb_winsrv.hpp), where the
//   editor's window lives as well. Calls from the guest wait for it (RunOnUi); it never waits for the guest. What a plug-in tells
//   its host (a knob was turned, the latency changed) is queued and fetched with lbv3_next_note.
// * lbv3_process runs on the guest's audio thread.
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shell32.lib")
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <deque>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>
#include <xmmintrin.h>
#include "lb_vst3_abi.hpp"

namespace lb_vst3 {
using namespace lbv3;
using lbv3::IConnectionPoint; // (COM has one as well)
#define LB_SYSV __attribute__((sysv_abi))

// ---- shared with the guest (keep in sync with lb_vst3.h there)
struct Entry { char cid[33], name[128], vendor[128], version[64], categories[128], path[1024]; std::int32_t instrument; };
struct Bus { std::int32_t channels, type, active; char name[128]; };
struct Param { std::uint32_t id; std::int32_t steps, flags, unit; double normal; char title[128], short_title[128], units[64], group[128]; };
struct MidiEvent { std::int32_t offset; std::uint8_t status, data1, data2, live; };                 // channel messages
struct Change { std::uint32_t id; std::int32_t offset; double value; };
struct Transport { double rate, tempo, beat, bar_beat, cycle_start, cycle_end; std::int64_t samples, continuous; std::int32_t numerator, denominator, playing, recording, cycling, valid; };
struct Process {
	std::int32_t frames, in_busses, out_busses, midi_count, change_count, offline;
	const std::int32_t *in_channels, *out_channels;   // channels of each bus
	float **in, **out;                                 // all channels, bus after bus
	const MidiEvent* midi; const Change* changes; const Transport* transport;
	std::uint64_t out_silence;                         // result: a bit for each output bus that is silent
};
enum : std::int32_t { kNoteBegin = 1, kNoteValue = 2, kNoteEnd = 3, kNoteRestart = 4, kNoteResize = 5, kNoteMidi = 6 };
struct Note { std::int32_t kind; std::uint32_t id; double value; std::int32_t a, b; };

// ---- helpers
inline std::string Utf8(const wchar_t* w, int length = -1)
{
	int n = WideCharToMultiByte(CP_UTF8, 0, w, length, nullptr, 0, nullptr, nullptr);
	std::string s(n > 0 ? n : 0, 0);
	if (n > 0) WideCharToMultiByte(CP_UTF8, 0, w, length, s.data(), n, nullptr, nullptr);
	while (!s.empty() && s.back() == 0) s.pop_back();
	return s;
}
inline std::wstring Wide(const char* s)
{
	int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
	std::wstring w(n > 0 ? n - 1 : 0, 0);
	if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s, -1, w.data(), n);
	return w;
}
template<std::size_t N> void Put(char (&out)[N], const std::string& s)
{
	std::size_t n = (std::min)(s.size(), N - 1);
	while (n > 0 && n < s.size() && (s[n] & 0xC0) == 0x80) --n; // not in the middle of a character
	std::memcpy(out, s.data(), n); out[n] = 0;
}
inline std::string Text(const char16* s, std::size_t room) { std::size_t n = 0; while (n < room && s[n]) ++n; return Utf8(reinterpret_cast<const wchar_t*>(s), static_cast<int>(n)); }
inline bool Trace() { static const bool on = std::getenv("LB_TRACE_VST3") != nullptr; return on; }

// The window thread runs a function; set by the window server (or by a test).
inline void (*&Runner())(void (*)(void*), void*) { static void (*run)(void (*)(void*), void*) = nullptr; return run; }
inline std::atomic<const char*>& Doing() { static std::atomic<const char*> what{nullptr}; return what; } // the call into a plug-in that was made last
inline std::atomic<const char*>& Whose() { static std::atomic<const char*> name{nullptr}; return name; } // the plug-in it was made into (its entry stays for good)
template<class F> void RunOnUi(F&& f)
{
	auto call = [](void* p) {
		static bool ole = false;
		if (!ole) { ole = true; OleInitialize(nullptr); }
		(*static_cast<std::remove_reference_t<F>*>(p))();
	};
	// (what takes long goes into the log, as the slow turns of the main thread do: whether it was a plug-in, or the wait for the window thread)
	const ULONGLONG asked = GetTickCount64(); ULONGLONG begun = asked;
	auto timed = [&] { begun = GetTickCount64(); f(); };
	auto call2 = [](void* p) { static bool ole = false; if (!ole) { ole = true; OleInitialize(nullptr); } (*static_cast<decltype(timed)*>(p))(); };
	(void) call;
	if (auto run = Runner()) run(call2, &timed); else call2(&timed);
	const ULONGLONG done = GetTickCount64();
	if (done - asked >= 100) std::fprintf(stderr, "LB_VST3 slow: %s of %s took %llu ms, after a wait of %llu ms for the window thread\n", Doing().load() ? Doing().load() : "a call", Whose().load() ? Whose().load() : "?", done - begun, begun - asked);
}
// The parts of a longer call, for the same log: LB_VST3 part <name>: <what> <ms>, from 30 ms on.
inline std::atomic<unsigned>& Steps() { static std::atomic<unsigned> n{0}; return n; }
struct Parts { ULONGLONG at = GetTickCount64(); void next(const char* what) { ++Steps(); const ULONGLONG now = GetTickCount64(); if (now - at >= 30) std::fprintf(stderr, "LB_VST3 part %s: %s %llu ms\n", Whose().load() ? Whose().load() : "?", what, now - at); at = now; } };
// A plug-in that crashes in a call of ours: the call fails, the plug-in is not used again.
inline int Report(const char* what, unsigned long code)
{
	std::fprintf(stderr, "LB_VST3 exception 0x%08lX in %s: the plug-in is switched off\n", code, what); std::fflush(stderr);
	return EXCEPTION_EXECUTE_HANDLER;
}
inline int& Inside() { static thread_local int depth = 0; return depth; } // this thread is in a call into a plug-in
inline bool Guarded(const char* what, void (*f)(void*), void* p)
{
	const int before = Inside(); Inside() = before + 1; bool good = true;
	__try { f(p); } __except (Report(what, GetExceptionCode())) { good = false; }
	Inside() = before;
	return good;
}
// The runner's first exception handler takes every machine exception for a crash of the guest and ends the program. Plug-ins raise some
// that they handle themselves (copy protection does all the time), and Guarded() above handles others. So one handler before the
// runner's gives an exception of a plug-in a code the runner lets pass, and one right after it gives the exception its own code back;
// what nobody handles then ends in Unhandled(). A plug-in's exception: raised in a call into a plug-in, or with a module that is
// neither this program nor part of Windows on the stack.
inline bool Foreign(void* pc)
{
	void* base = nullptr;
	if (!RtlPcToFileHeader(pc, &base) || base == nullptr || base == GetModuleHandleW(nullptr)) return false;
	static SRWLOCK lock = SRWLOCK_INIT; static struct { void* base; bool foreign; } seen[256]; static int count = 0;
	AcquireSRWLockShared(&lock); for (int i = 0; i < count; i++) if (seen[i].base == base) { const bool f = seen[i].foreign; ReleaseSRWLockShared(&lock); return f; } ReleaseSRWLockShared(&lock);
	wchar_t file[MAX_PATH] = L"", windows[MAX_PATH] = L"";
	GetModuleFileNameW(static_cast<HMODULE>(base), file, MAX_PATH); const UINT n = GetSystemWindowsDirectoryW(windows, MAX_PATH);
	const bool foreign = file[0] && _wcsnicmp(file, windows, n) != 0;
	AcquireSRWLockExclusive(&lock); if (count < 256) seen[count++] = {base, foreign}; ReleaseSRWLockExclusive(&lock);
	return foreign;
}
inline bool& OfWindows() { static thread_local bool is = false; return is; } // this thread runs a dialog of Windows
inline bool FromPlugIn(const CONTEXT* at) // or from Windows alone: neither this program nor the guest is on the stack
{
	if (Inside() > 0 || OfWindows()) return true;
	CONTEXT c = *at; bool own = false; const HMODULE program = GetModuleHandleW(nullptr);
	for (int i = 0; i < 48 && c.Rip; i++) {
		if (Foreign(reinterpret_cast<void*>(c.Rip))) return true;
		if (void* in = nullptr; !RtlPcToFileHeader(reinterpret_cast<void*>(c.Rip), &in) || in == program) own = true;
		DWORD64 base = 0; PRUNTIME_FUNCTION f = RtlLookupFunctionEntry(c.Rip, &base, nullptr);
		if (f) { void* data = nullptr; DWORD64 frame = 0; RtlVirtualUnwind(UNW_FLAG_NHANDLER, base, c.Rip, f, &c, &data, &frame, nullptr); }
		else { MEMORY_BASIC_INFORMATION m; if (i > 0 || !VirtualQuery(reinterpret_cast<void*>(c.Rsp), &m, sizeof m) || m.State != MEM_COMMIT || (m.Protect & (PAGE_NOACCESS | PAGE_GUARD))) return false; c.Rip = *reinterpret_cast<DWORD64*>(c.Rsp); c.Rsp += 8; }
	}
	return !own && c.Rip == 0;
}
inline DWORD& Hidden() { static thread_local DWORD code = 0; return code; }
constexpr DWORD kPasses = 0x40010006; // (informational: the runner looks away)
inline bool& Looking() { static thread_local bool now = false; return now; }
inline bool FromPlugInSafely(const CONTEXT* at) // (a damaged stack may not be walked to its end)
{
	bool is = false; Looking() = true;
	__try { is = FromPlugIn(at); } __except (EXCEPTION_EXECUTE_HANDLER) { is = true; }
	Looking() = false; return is;
}
inline LONG CALLBACK Before(EXCEPTION_POINTERS* e)
{
	const DWORD code = e->ExceptionRecord->ExceptionCode;
	Hidden() = 0;
	if (code == 0xE06D7363 || (code & 0xC0000000) == 0x40000000 || code == STATUS_STACK_OVERFLOW || (!Looking() && !FromPlugInSafely(e->ContextRecord))) return EXCEPTION_CONTINUE_SEARCH;
	Hidden() = code; e->ExceptionRecord->ExceptionCode = kPasses;
	return EXCEPTION_CONTINUE_SEARCH;
}
inline LONG CALLBACK After(EXCEPTION_POINTERS* e)
{
	if (Hidden() && e->ExceptionRecord->ExceptionCode == kPasses) e->ExceptionRecord->ExceptionCode = std::exchange(Hidden(), 0);
	return EXCEPTION_CONTINUE_SEARCH;
}
inline LONG WINAPI Unhandled(EXCEPTION_POINTERS* e)
{
	CONTEXT c = *e->ContextRecord;
	std::fprintf(stderr, "LB_VST3 a plug-in crashed on a thread of its own: 0x%08lX\n", e->ExceptionRecord->ExceptionCode);
	for (int i = 0; i < 24 && c.Rip; i++) {
		void* base = nullptr; wchar_t file[MAX_PATH] = L"?"; if (RtlPcToFileHeader(reinterpret_cast<void*>(c.Rip), &base) && base) GetModuleFileNameW(static_cast<HMODULE>(base), file, MAX_PATH);
		std::fprintf(stderr, "LB_VST3   #%d %ls+0x%llx\n", i, wcsrchr(file, L'\\') ? wcsrchr(file, L'\\') + 1 : file, static_cast<unsigned long long>(c.Rip - reinterpret_cast<DWORD64>(base)));
		DWORD64 at = 0; PRUNTIME_FUNCTION f = RtlLookupFunctionEntry(c.Rip, &at, nullptr); if (!f) break;
		void* data = nullptr; DWORD64 frame = 0; RtlVirtualUnwind(UNW_FLAG_NHANDLER, at, c.Rip, f, &c, &data, &frame, nullptr);
	}
	std::fflush(stderr);
	TerminateProcess(GetCurrentProcess(), 139); return EXCEPTION_EXECUTE_HANDLER; // (ExitProcess waits for the plug-ins' DLLs)
}
inline void Handlers() // before the first plug-in is loaded, so that a plug-in's own handlers come after After() (or before Before())
{
	static std::once_flag once;
	std::call_once(once, [] { AddVectoredExceptionHandler(1, &Before); AddVectoredExceptionHandler(0, &After); SetUnhandledExceptionFilter(&Unhandled); });
}
template<class F> bool Safely(const char* what, F&& f) { if (std::strcmp(what, "process") != 0 && std::strcmp(what, "setProcessing") != 0) Doing() = what; return Guarded(what, [](void* p) { (*static_cast<std::remove_reference_t<F>*>(p))(); }, &f); }

template<class T> struct Ref {
	T* p = nullptr;
	Ref() = default; Ref(const Ref&) = delete; Ref& operator=(const Ref&) = delete;
	~Ref() { reset(); }
	void reset(T* n = nullptr) { T* old = p; p = n; if (old) old->release(); }
	T* operator->() const { return p; }
	explicit operator bool() const { return p != nullptr; }
	bool from(FUnknown* u) { reset(); void* o = nullptr; if (u && u->queryInterface(T::iid, &o) == kOk) p = static_cast<T*>(o); return p != nullptr; }
};
template<class... I> struct Object : I... { // reference counted, answers for its interfaces
	std::atomic<uint32> refs{1};
	virtual ~Object() = default;
	uint32 addRef() override { return ++refs; }
	uint32 release() override { uint32 n = --refs; if (n == 0) delete this; return n; }
	tresult queryInterface(const char* id, void** out) override
	{
		if (!out) return kInvalidArgument;
		*out = nullptr;
		((I::iid.is(id) ? (void)(*out = static_cast<I*>(this)) : (void)0), ...);
		if (*out == nullptr && FUnknown::iid.is(id)) *out = first();
		if (*out == nullptr) return kNoInterface;
		addRef();
		return kOk;
	}
private:
	template<class A, class... B> A* pick() { return static_cast<A*>(this); }
	void* first() { return pick<I...>(); }
};

struct MemoryStream : Object<IBStream> {
	std::vector<char> bytes; std::size_t at = 0;
	tresult read(void* to, int32 n, int32* done) override
	{
		if (n < 0) return kInvalidArgument;
		std::size_t k = (std::min)(static_cast<std::size_t>(n), bytes.size() - (std::min)(at, bytes.size()));
		std::memcpy(to, bytes.data() + at, k); at += k;
		if (done) *done = static_cast<int32>(k);
		return kOk;
	}
	tresult write(void* from, int32 n, int32* done) override
	{
		if (n < 0) return kInvalidArgument;
		if (at + n > bytes.size()) bytes.resize(at + n);
		std::memcpy(bytes.data() + at, from, n); at += n;
		if (done) *done = n;
		return kOk;
	}
	tresult seek(int64 p, int32 mode, int64* result) override
	{
		int64 to = mode == 0 ? p : mode == 1 ? static_cast<int64>(at) + p : static_cast<int64>(bytes.size()) + p;
		if (to < 0) return kInvalidArgument;
		at = static_cast<std::size_t>(to);
		if (at > bytes.size()) bytes.resize(at);
		if (result) *result = to;
		return kOk;
	}
	tresult tell(int64* p) override { if (!p) return kInvalidArgument; *p = static_cast<int64>(at); return kOk; }
};

struct Attributes : Object<IAttributeList> {
	struct Value { int kind = 0; int64 i = 0; double f = 0; std::u16string s; std::vector<char> b; };
	std::map<std::string, Value> values;
	Value* find(const char* id, int kind) { auto it = values.find(id ? id : ""); return it != values.end() && it->second.kind == kind ? &it->second : nullptr; }
	tresult setInt(const char* id, int64 v) override { Value x; x.kind = 1; x.i = v; values[id] = x; return kOk; }
	tresult getInt(const char* id, int64& v) override { auto* x = find(id, 1); if (!x) return kFalse; v = x->i; return kOk; }
	tresult setFloat(const char* id, double v) override { Value x; x.kind = 2; x.f = v; values[id] = x; return kOk; }
	tresult getFloat(const char* id, double& v) override { auto* x = find(id, 2); if (!x) return kFalse; v = x->f; return kOk; }
	tresult setString(const char* id, const char16* v) override { Value x; x.kind = 3; x.s = v ? v : u""; values[id] = x; return kOk; }
	tresult getString(const char* id, char16* out, uint32 bytes) override
	{
		auto* x = find(id, 3); if (!x || bytes < 2) return kFalse;
		std::size_t n = (std::min)(x->s.size(), static_cast<std::size_t>(bytes / 2 - 1));
		std::memcpy(out, x->s.data(), n * 2); out[n] = 0; return kOk;
	}
	tresult setBinary(const char* id, const void* data, uint32 n) override { Value x; x.kind = 4; x.b.assign(static_cast<const char*>(data), static_cast<const char*>(data) + n); values[id] = std::move(x); return kOk; }
	tresult getBinary(const char* id, const void*& data, uint32& n) override { auto* x = find(id, 4); if (!x) return kFalse; data = x->b.data(); n = static_cast<uint32>(x->b.size()); return kOk; }
};
struct Message : Object<IMessage> {
	std::string id; Attributes* list = new Attributes();
	~Message() override { list->release(); }
	const char* getMessageID() override { return id.c_str(); }
	void setMessageID(const char* s) override { id = s ? s : ""; }
	IAttributeList* getAttributes() override { return list; }
};
struct HostApplication : Object<IHostApplication, IPlugInterfaceSupport> {
	tresult isPlugInterfaceSupported(const char* id) override
	{
		for (const Id* one : {&IComponent::iid, &IAudioProcessor::iid, &IEditController::iid, &IComponentHandler::iid, &IComponentHandler2::iid, &IConnectionPoint::iid, &IMessage::iid, &IAttributeList::iid,
			&IUnitInfo::iid, &IMidiMapping::iid, &IPlugView::iid, &IPlugFrame::iid, &IPlugViewContentScaleSupport::iid, &IHostApplication::iid, &IParameterChanges::iid, &IEventList::iid}) if (one->is(id)) return kOk;
		return kFalse;
	}
	tresult getName(char16* name) override { static const char16 n[] = u"Logic Pro"; std::memcpy(name, n, sizeof n); return kOk; }
	tresult createInstance(char* cid, char* id, void** out) override
	{
		*out = nullptr;
		if (IMessage::iid.is(cid) && IMessage::iid.is(id)) { *out = static_cast<IMessage*>(new Message()); return kOk; }
		if (IAttributeList::iid.is(cid) && IAttributeList::iid.is(id)) { *out = static_cast<IAttributeList*>(new Attributes()); return kOk; }
		return kNoInterface;
	}
};
inline IHostApplication* Host() { static IHostApplication* h = new HostApplication(); return h; }

// ---- modules
struct Module { HMODULE dll = nullptr; Ref<IPluginFactory> factory; std::string error; };
inline std::string Hex(const char* cid) { char s[33]; for (int i = 0; i < 16; i++) std::snprintf(s + 2 * i, 3, "%02X", static_cast<unsigned char>(cid[i])); return s; }
inline bool Unhex(const char* s, char* cid) { for (int i = 0; i < 16; i++) { unsigned v; if (std::sscanf(s + 2 * i, "%2x", &v) != 1) return false; cid[i] = static_cast<char>(v); } return true; }
// Loaded once and kept: many plug-ins do not stand being unloaded. (Window thread, or the scanner.)
inline Module& Load(const std::string& path)
{
	static std::map<std::string, std::unique_ptr<Module>> all;
	auto& slot = all[path];
	if (slot) return *slot;
	slot = std::make_unique<Module>();
	Module& m = *slot;
	Handlers();
	const std::wstring file = Wide(path.c_str());
	m.dll = LoadLibraryExW(file.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
	if (!m.dll) { m.error = "LoadLibrary error " + std::to_string(GetLastError()); return m; }
	if (auto init = reinterpret_cast<bool (*)()>(reinterpret_cast<void*>(GetProcAddress(m.dll, "InitDll")))) if (!init()) { m.error = "InitDll failed"; return m; }
	auto get = reinterpret_cast<IPluginFactory* (__stdcall *)()>(reinterpret_cast<void*>(GetProcAddress(m.dll, "GetPluginFactory")));
	if (!get) { m.error = "no GetPluginFactory"; return m; }
	m.factory.p = get();
	if (!m.factory) { m.error = "no factory"; return m; }
	Ref<IPluginFactory3> third;
	if (third.from(m.factory.p)) third->setHostContext(Host());
	return m;
}
inline std::vector<Entry> Classes(const std::string& path, std::string& error)
{
	std::vector<Entry> list;
	Module& m = Load(path);
	if (!m.factory) { error = m.error; return list; }
	PFactoryInfo about{}; m.factory->getFactoryInfo(&about);
	Ref<IPluginFactory2> second; second.from(m.factory.p);
	Ref<IPluginFactory3> third; third.from(m.factory.p);
	auto text = [](const char* s, std::size_t room) { return std::string(s, strnlen(s, room)); };
	for (int32 i = 0, n = m.factory->countClasses(); i < n; i++) {
		PClassInfo one{}; PClassInfo2 two{}; PClassInfoW wide{};
		if (m.factory->getClassInfo(i, &one) != kOk || text(one.category, 32) != "Audio Module Class") continue;
		Entry e{};
		Put(e.cid, Hex(one.cid)); Put(e.name, text(one.name, 64)); Put(e.vendor, text(about.vendor, 64)); Put(e.path, path);
		if (second && second->getClassInfo2(i, &two) == kOk) {
			Put(e.categories, text(two.subCategories, 128)); Put(e.version, text(two.version, 64));
			if (two.vendor[0]) Put(e.vendor, text(two.vendor, 64));
		}
		if (third && third->getClassInfoUnicode(i, &wide) == kOk && wide.name[0]) {
			Put(e.name, Text(wide.name, 64)); Put(e.categories, text(wide.subCategories, 128)); Put(e.version, Text(wide.version, 64));
			if (wide.vendor[0]) Put(e.vendor, Text(wide.vendor, 64));
		}
		e.instrument = std::strstr(e.categories, "Instrument") != nullptr;
		if (!e.vendor[0]) Put(e.vendor, "Unknown");
		if (e.name[0]) list.push_back(e);
	}
	return list;
}

// ---- what is installed
inline std::string Clean(std::string s) { for (char& c : s) if (c == '\t' || c == '\n' || c == '\r') c = ' '; return s; }
inline std::string Line(const Entry& e) { return "class\t" + Clean(e.cid) + "\t" + Clean(e.name) + "\t" + Clean(e.vendor) + "\t" + Clean(e.version) + "\t" + Clean(e.categories) + "\n"; }
inline std::vector<std::string> Split(const std::string& s) { std::vector<std::string> v(1); for (char c : s) if (c == '\t') v.emplace_back(); else v.back() += c; return v; }
inline std::vector<std::filesystem::path> Files()
{
	namespace fs = std::filesystem;
	std::vector<fs::path> roots, found;
	auto known = [&](const KNOWNFOLDERID& id, const wchar_t* below) {
		PWSTR p = nullptr;
		if (SUCCEEDED(SHGetKnownFolderPath(id, 0, nullptr, &p)) && p) roots.push_back(fs::path(p) / below);
		CoTaskMemFree(p);
	};
	if (const wchar_t* only = _wgetenv(L"LB_VST3_PATH")) { // (for tests: these folders instead of the usual ones)
		std::wstring s(only); std::size_t a = 0;
		while (a <= s.size()) { std::size_t b = s.find(L';', a); if (b == std::wstring::npos) b = s.size(); if (b > a) roots.push_back(s.substr(a, b - a)); a = b + 1; }
	} else {
		known(FOLDERID_UserProgramFilesCommon, L"VST3");
		known(FOLDERID_ProgramFilesCommon, L"VST3");
	}
	std::function<void(const fs::path&, int)> walk = [&](const fs::path& dir, int depth) {
		std::error_code error;
		for (fs::directory_iterator it(dir, fs::directory_options::skip_permission_denied, error), end; !error && it != end; it.increment(error)) {
			std::error_code e;
			const bool folder = it->is_directory(e);
			if (_wcsicmp(it->path().extension().c_str(), L".vst3") == 0) {
				if (!folder) found.push_back(it->path());
				else for (const wchar_t* arch : {L"x86_64-win", L"arm64ec-win"}) { // (a package: the program is inside)
					fs::path inside = it->path() / L"Contents" / arch / it->path().filename();
					if (std::wcscmp(arch, L"x86_64-win") == 0 && fs::exists(inside, e)) { found.push_back(inside); break; }
				}
			} else if (folder && depth < 6) walk(it->path(), depth + 1);
		}
	};
	std::set<std::wstring> seen;
	for (auto& r : roots) walk(r, 0);
	std::vector<fs::path> once;
	for (auto& f : found) { f.make_preferred(); if (seen.insert(f.native()).second) once.push_back(f); }
	std::sort(once.begin(), once.end());
	return once;
}
inline bool& Interactive() { static bool on = false; return on; } // the user waits for it (lbvst3scan --refresh --window)
inline std::atomic<bool>& Stopping() { static std::atomic<bool> now{false}; return now; } // and no longer
inline std::mutex& User() { static std::mutex m; return m; } // one question at a time
inline std::string RunScanner(const std::wstring& arguments, bool& started, unsigned long wait, unsigned long& code, bool seen = false) // its output; code: its exit code, 99 when it took too long; seen: on the user's desktop
{
	wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH);
	const wchar_t* other = _wgetenv(L"LB_VST3_SCANNER");
	const std::filesystem::path tool = other ? std::filesystem::path(other) : std::filesystem::path(self).parent_path() / L"lbvst3scan.exe";
	SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE};
	HANDLE out = nullptr, in = nullptr;
	if (!CreatePipe(&out, &in, &sa, 1 << 20)) return "";
	SetHandleInformation(out, HANDLE_FLAG_INHERIT, 0);
	STARTUPINFOW si{}; si.cb = sizeof si; si.dwFlags = STARTF_USESTDHANDLES; si.hStdOutput = in;
	HANDLE nowhere = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, nullptr); si.hStdError = nowhere;
	// Plug-ins put up windows when something is missing. They come on a desktop nobody looks at; the scanner answers them (Answer).
	static HDESK apart = CreateDesktopW(L"LogicBridgeCheck", nullptr, nullptr, 0, GENERIC_ALL, nullptr); wchar_t where[] = L"LogicBridgeCheck";
	if (apart && !seen) si.lpDesktop = where;
	PROCESS_INFORMATION pi{};
	std::wstring line = L"\"" + tool.native() + L"\" " + arguments;
	const BOOL ok = CreateProcessW(tool.c_str(), line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
	CloseHandle(in); CloseHandle(nowhere);
	std::string text;
	started = ok != FALSE;
	if (ok) {
		const bool ended = WaitForSingleObject(pi.hProcess, wait) == WAIT_OBJECT_0;
		if (!ended) { TerminateProcess(pi.hProcess, 99); WaitForSingleObject(pi.hProcess, 2000); }
		DWORD ready = 0;
		while (PeekNamedPipe(out, nullptr, 0, nullptr, &ready, nullptr) && ready) { char b[4096]; DWORD n = 0; if (!ReadFile(out, b, sizeof b, &n, nullptr) || !n) break; text.append(b, n); }
		GetExitCodeProcess(pi.hProcess, &code);
		CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
	} else std::fprintf(stderr, "LB_VST3 the scanner did not start (error %lu)\n", GetLastError());
	CloseHandle(out);
	return ok ? text : "";
}
// What was found is kept in a file: "file <size> <time> <path>", then the classes ("class ...") with the results of their checks
// ("check <class> <code> <times> <why>", and "info <class> <layouts> <inputs> <outputs>" of those that passed), or "failed <why> <times>".
// A file that crashed or took too long is looked at again in the next two sessions, one that failed in every session (a licence may be
// there by now). `lbvst3scan --refresh` does all of it before the program starts; the program
// itself starts the scanner for what is new. Where it may start no process, what is new waits: nothing unknown is loaded into it.
struct Found { std::string head, path, body; std::vector<Entry> classes; };
struct Registry { std::map<std::string, std::string> rest; /* known, not looked at yet in this session */ std::once_flag once; std::vector<Found> files; std::vector<Entry> list; std::filesystem::path store; std::mutex lock; };
inline std::vector<std::vector<std::string>> Lines(const std::string& body)
{
	std::vector<std::vector<std::string>> all;
	for (std::size_t a = 0, b; a < body.size(); a = b + 1) { b = body.find('\n', a); if (b == std::string::npos) b = body.size(); std::string l = body.substr(a, b - a); if (!l.empty() && l.back() == '\r') l.pop_back(); all.push_back(Split(l)); }
	return all;
}
inline std::string Only(const std::string& text, std::initializer_list<const char*> kinds) // the lines that begin so (plug-ins print, too)
{
	std::string out;
	for (std::size_t a = 0, b; a < text.size(); a = b + 1) { b = text.find('\n', a); if (b == std::string::npos) break; for (const char* k : kinds) if (text.compare(a, std::strlen(k), k) == 0) out += text.substr(a, b - a + 1); }
	return out;
}
inline void Save(const Registry& r)
{
	namespace fs = std::filesystem;
	if (r.store.empty()) return;
	std::error_code e; fs::create_directories(r.store.parent_path(), e);
	fs::path fresh = r.store; fresh += L"." + std::to_wstring(GetCurrentProcessId());
	if (FILE* f = _wfopen(fresh.c_str(), L"wb")) { for (auto& x : r.files) { std::fwrite(x.head.data(), 1, x.head.size(), f); std::fwrite(x.body.data(), 1, x.body.size(), f); } for (auto& [head, body] : r.rest) { std::fwrite(head.data(), 1, head.size(), f); std::fwrite(body.data(), 1, body.size(), f); } std::fclose(f); MoveFileExW(fresh.c_str(), r.store.c_str(), MOVEFILE_REPLACE_EXISTING); }
}
inline Registry& Installed()
{
	static Registry r;
	std::call_once(r.once, [&r = r] {
		namespace fs = std::filesystem;
		if (const wchar_t* other = _wgetenv(L"LB_VST3_CACHE")) r.store = other;
		else { PWSTR p = nullptr; if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &p)) && p) r.store = fs::path(p) / L"LogicBridge" / L"vst3-v1.txt"; CoTaskMemFree(p); }
		std::map<std::string, std::string> known;
		if (FILE* f = r.store.empty() ? nullptr : _wfopen(r.store.c_str(), L"rb")) {
			std::string all; char b[65536]; std::size_t n;
			while ((n = std::fread(b, 1, sizeof b, f)) > 0) all.append(b, n);
			std::fclose(f);
			std::string head; std::size_t a = 0;
			while (a < all.size()) { std::size_t e = all.find('\n', a); if (e == std::string::npos) break; std::string l = all.substr(a, e - a + 1); a = e + 1; if (l.rfind("file\t", 0) == 0) { head = l; known[head]; } else if (!head.empty()) known[head] += l; }
		}
		bool changed = false; std::size_t used = 0; r.rest = known;
		for (const fs::path& file : Files()) {
			std::error_code e;
			Found x; x.path = Utf8(file.c_str());
			x.head = "file\t" + std::to_string(fs::file_size(file, e)) + "\t" + std::to_string(fs::last_write_time(file, e).time_since_epoch().count()) + "\t" + x.path + "\n";
			auto it = known.find(x.head); r.rest.erase(x.head);
			int tries = 0;
			if (it != known.end() && it->second.rfind("failed\t", 0) == 0) tries = std::atoi(Split(it->second).back().c_str());
			const bool grave = tries && (it->second.rfind("failed\tcrashed", 0) == 0 || it->second.rfind("failed\ttimeout", 0) == 0);
			if (it != known.end() && (tries == 0 || (grave && tries >= 3))) { x.body = it->second; ++used; }
			else {
				const ULONGLONG t = GetTickCount64();
				bool started = !Stopping(); unsigned long code = 0;
				if (started) x.body = Only(RunScanner(L"\"" + file.native() + L"\"", started, 120000, code), {"class\t", "failed\t"});
				if (started && (code == 98 || code == 99) && tries == 0 && Interactive() && !Stopping()) x.body = Only(RunScanner(L"--look \"" + file.native() + L"\"", started, 300000, code, true), {"class\t", "failed\t"});
				if (started && code != 0) x.body = code == 98 ? "failed\twants an answer\n" : code == 99 ? "failed\ttimeout\n" : "failed\tcrashed\n";
				if (!started) { std::fprintf(stderr, "LB_VST3 not looked at yet: %s\n", x.path.c_str()); if (it != known.end()) { x.body = it->second; ++used; r.files.push_back(std::move(x)); } continue; }
				if (x.body.empty()) x.body = "failed\tcrashed\n";
				if (x.body.rfind("failed\t", 0) == 0) x.body = x.body.substr(0, x.body.find('\n')) + "\t" + std::to_string(tries + 1) + "\n";
				changed = true;
				std::fprintf(stderr, "LB_VST3 scanned %s in %llu ms: %s", x.path.c_str(), GetTickCount64() - t, x.body.substr(0, x.body.find('\n') + 1).c_str());
			}
			for (auto& v : Lines(x.body)) {
				if (v.size() < 6 || v[0] != "class") continue;
				Entry c{}; Put(c.cid, v[1]); Put(c.name, v[2]); Put(c.vendor, v[3]); Put(c.version, v[4]); Put(c.categories, v[5]); Put(c.path, x.path);
				c.instrument = v[5].find("Instrument") != std::string::npos;
				x.classes.push_back(c); r.list.push_back(c);
			}
			const bool fresh = it == known.end() || it->second != x.body;
			r.files.push_back(std::move(x)); if (fresh) Save(r); // (what is found is kept, whatever comes next)
		}
		r.rest.clear();
		if (changed || used != known.size()) Save(r);
	});
	return r;
}

// ---- one plug-in in use
struct ParamQueue final : IParamValueQueue { // (in a block that lives as long as its instance: not counted)
	ParamID id = 0; int32 count = 0; struct { int32 offset; double value; } points[32];
	tresult queryInterface(const char* i, void** o) override { if (iid.is(i) || FUnknown::iid.is(i)) { *o = this; return kOk; } *o = nullptr; return kNoInterface; }
	uint32 addRef() override { return 1; } uint32 release() override { return 1; }
	ParamID getParameterId() override { return id; }
	int32 getPointCount() override { return count; }
	tresult getPoint(int32 i, int32& offset, double& value) override { if (i < 0 || i >= count) return kInvalidArgument; offset = points[i].offset; value = points[i].value; return kOk; }
	tresult addPoint(int32 offset, double value, int32& index) override
	{
		if (count && points[count - 1].offset >= offset) { index = count - 1; points[index].value = value; return kOk; } // (they come in order; the last one at an offset counts)
		if (count == 32) { points[31] = {offset, value}; index = 31; return kOk; }
		index = count++; points[index] = {offset, value}; return kOk;
	}
};
struct ParamChanges final : IParameterChanges {
	enum { kRoom = 1024 };
	std::unique_ptr<ParamQueue[]> queues{new ParamQueue[kRoom]}; int32 count = 0;
	tresult queryInterface(const char* i, void** o) override { if (iid.is(i) || FUnknown::iid.is(i)) { *o = this; return kOk; } *o = nullptr; return kNoInterface; }
	uint32 addRef() override { return 1; } uint32 release() override { return 1; }
	int32 getParameterCount() override { return count; }
	IParamValueQueue* getParameterData(int32 i) override { return i >= 0 && i < count ? &queues[i] : nullptr; }
	IParamValueQueue* addParameterData(const ParamID& id, int32& index) override
	{
		for (int32 i = 0; i < count; i++) if (queues[i].id == id) { index = i; return &queues[i]; }
		if (count == kRoom) { index = -1; return nullptr; }
		index = count++; queues[index].id = id; queues[index].count = 0; return &queues[index];
	}
	bool add(ParamID id, int32 offset, double value) { int32 i; auto* q = addParameterData(id, i); if (q) q->addPoint(offset, value, i); return q != nullptr; }
};
struct EventList final : IEventList {
	enum { kRoom = 1024 };
	std::unique_ptr<Event[]> events{new Event[kRoom]}; int32 count = 0;
	tresult queryInterface(const char* i, void** o) override { if (iid.is(i) || FUnknown::iid.is(i)) { *o = this; return kOk; } *o = nullptr; return kNoInterface; }
	uint32 addRef() override { return 1; } uint32 release() override { return 1; }
	int32 getEventCount() override { return count; }
	tresult getEvent(int32 i, Event& e) override { if (i < 0 || i >= count) return kInvalidArgument; e = events[i]; return kOk; }
	tresult addEvent(Event& e) override { if (count == kRoom) return kFalse; events[count++] = e; return kOk; }
};
// Values on their way from one thread to one other, without a lock.
template<int Size> struct Ring {
	Change items[Size]; std::atomic<unsigned> in{0}, out{0};
	bool push(const Change& c) { unsigned i = in.load(std::memory_order_relaxed); if (i - out.load(std::memory_order_acquire) >= Size) return false; items[i % Size] = c; in.store(i + 1, std::memory_order_release); return true; }
	bool pop(Change& c) { unsigned o = out.load(std::memory_order_relaxed); if (o == in.load(std::memory_order_acquire)) return false; c = items[o % Size]; out.store(o + 1, std::memory_order_release); return true; }
};

struct Dpi { // the calling thread's view of sizes for a while
	DPI_AWARENESS_CONTEXT before; explicit Dpi(DPI_AWARENESS_CONTEXT c) : before(SetThreadDpiAwarenessContext(c)) {} ~Dpi() { SetThreadDpiAwarenessContext(before); } Dpi(const Dpi&) = delete;
};
inline DPI_AWARENESS_CONTEXT DpiPixels() { return DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2; }
inline std::string Code(tresult r) { char t[16]; std::snprintf(t, sizeof t, r < 0 ? "%08X" : "%d", static_cast<unsigned>(r)); return t; }
inline SpeakerArrangement Speakers(int channels);
struct Instance final : Object<IComponentHandler, IComponentHandler2, IPlugFrame> {
	Entry entry{};
	Ref<IComponent> component; Ref<IAudioProcessor> processor; Ref<IEditController> controller; bool ownController = false;
	Ref<IConnectionPoint> componentPoint, controllerPoint;
	bool dead = false, active = false, processing = false; std::string why;
	double rate = 44100; int32 maxFrames = 0;
	std::vector<ParamID> midiParams; // for each of 16 channels the parameter of each controller, or ~0
	std::vector<Param> params;
	// audio thread; whoever has `turn` may use the processor (the audio thread never waits for it)
	std::mutex turn; std::atomic<bool> restart{false};
	ParamChanges inChanges, outChanges; EventList inEvents, outEvents; std::vector<AudioBusBuffers> inBusses, outBusses; ProcessContext context{};
	std::atomic<ULONGLONG> lastProcess{0};
	std::mutex pendingLock; std::vector<Change> pending; std::atomic<bool> hasPending{false}; // for the processor, from any thread
	Ring<4096> fromProcessor;                                                       // for the controller, from the audio thread
	std::mutex wantedLock; std::unordered_map<ParamID, double> wanted;               // for the controller, from any thread
	std::mutex notesLock; std::deque<Note> notes;
	// window thread
	Ref<IPlugView> view; HWND frame = nullptr; bool resizing = false;
	// 0: the view takes the scale it is told (IPlugViewContentScaleSupport), or there is none. Otherwise the view knows nothing of it and may
	// draw for whatever Windows tells it (one draws for the screen, into a window for 100 %). Its windows are then made for 96 dpi and
	// Windows enlarges them by this factor, as it does for a program that knows nothing of high resolutions. Sizes of the view times this are pixels.
	double enlarged = 0;
	std::int64_t mute = 0; // frames in a row for which sound went in and zeros came out; -1: it was said (audio thread)
	int pixels(int n) const { return enlarged > 0 ? static_cast<int>(std::lround(n * enlarged)) : n; }
	int units(int n) const { return enlarged > 0 ? static_cast<int>(std::lround(n / enlarged)) : n; }

	void note(int32 kind, ParamID id = 0, double value = 0, int32 a = 0, int32 b = 0)
	{
		std::lock_guard l(notesLock);
		if (kind == kNoteValue) for (auto it = notes.rbegin(); it != notes.rend(); ++it) { if (it->id == id && it->kind == kNoteValue) { it->value = value; return; } if (it->id == id) break; }
		if (kind == kNoteResize || kind == kNoteRestart) for (Note& n : notes) if (n.kind == kind) { if (kind == kNoteRestart) n.a |= a; else { n.a = a; n.b = b; } return; }
		if (notes.size() < 65536) notes.push_back({kind, id, value, a, b});
	}
	void toProcessor(ParamID id, int32 offset, double value)
	{
		std::lock_guard l(pendingLock);
		for (Change& c : pending) if (c.id == id) { c.value = value; return; }
		pending.push_back({id, offset, value}); hasPending = true;
	}
	// IComponentHandler: the editor (or the plug-in by itself) changes a value.
	tresult beginEdit(ParamID id) override { note(kNoteBegin, id); return kOk; }
	tresult performEdit(ParamID id, double value) override { toProcessor(id, 0, value); note(kNoteValue, id, value); return kOk; }
	tresult endEdit(ParamID id) override { note(kNoteEnd, id); return kOk; }
	tresult restartComponent(int32 flags) override { note(kNoteRestart, 0, 0, flags); return kOk; }
	tresult setDirty(TBool) override { return kOk; }
	tresult requestOpenEditor(const char*) override { return kNotImplemented; }
	tresult startGroupEdit() override { return kOk; }
	tresult finishGroupEdit() override { return kOk; }
	// IPlugFrame
	tresult resizeView(IPlugView* v, ViewRect* r) override
	{
		if (!r || !view || v != view.p) return kInvalidArgument;
		const int w = r->right - r->left, h = r->bottom - r->top;
		if (resizing || !frame) return kFalse;
		resizing = true;
		{ Dpi d(DpiPixels()); SetWindowPos(frame, nullptr, 0, 0, pixels(w), pixels(h), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE); }
		ViewRect now{0, 0, w, h}; v->onSize(&now);
		resizing = false;
		note(kNoteResize, 0, 0, pixels(w), pixels(h));
		return kOk;
	}

	~Instance() override = default;
	bool open() { const bool good = opened(); if (!good) std::fprintf(stderr, "LB_VST3 %s: %s\n", entry.name, why.c_str()); return good; }
	bool opened()
	{
		Parts part; Module& m = Load(entry.path); part.next("the file");
		char cid[16];
		if (!m.factory || !Unhex(entry.cid, cid)) { why = m.error.empty() ? "no factory" : m.error; return false; }
		void* o = nullptr;
		if (const tresult r = m.factory->createInstance(cid, IComponent::iid, &o); r != kOk || !o) { why = "no component (" + Code(r) + ")"; return false; }
		component.p = static_cast<IComponent*>(o); part.next("createInstance");
		if (const tresult r = component->initialize(Host()); r != kOk) { why = "initialize failed (" + Code(r) + ")"; return false; }
		part.next("initialize");
		if (!processor.from(component.p)) { why = "no processor"; return false; }
		if (!controller.from(component.p)) {
			char id[16];
			if (component->getControllerClassId(id) == kOk && m.factory->createInstance(id, IEditController::iid, &o) == kOk && o) {
				controller.p = static_cast<IEditController*>(o); ownController = true;
				if (controller->initialize(Host()) != kOk) controller.reset();
			}
		}
		if (controller) {
			part.next("the controller"); controller->setComponentHandler(static_cast<IComponentHandler*>(this));
			if (ownController && componentPoint.from(component.p) && controllerPoint.from(controller.p)) { componentPoint->connect(controllerPoint.p); controllerPoint->connect(componentPoint.p); }
			MemoryStream state;
			if (component->getState(&state) == kOk) { state.at = 0; controller->setComponentState(&state); }
			part.next("its first state"); readParams(); part.next("its parameters");
		}
		for (int32 type : {kAudio, kEvent}) for (int32 dir : {kInput, kOutput}) for (int32 i = 0, n = component->getBusCount(type, dir); i < n; i++) component->activateBus(type, dir, i, i == 0);
		part.next("its busses"); return true;
	}
	// One turn of silence. (Only while nothing else uses the processor.)
	bool turnOf(int32 frames, double at)
	{
		std::vector<int> n[2]; int all = 0; for (int d = 0; d < 2; d++) for (int32 k = 0, c = component->getBusCount(kAudio, d); k < c; k++) { BusInfo b{}; component->getBusInfo(kAudio, d, k, b); n[d].push_back(b.channelCount); all += b.channelCount; }
		std::vector<float> data(static_cast<std::size_t>(all) * frames + 1); std::vector<float*> to; for (int c = 0; c < all; c++) to.push_back(data.data() + static_cast<std::size_t>(c) * frames); to.push_back(nullptr);
		std::vector<AudioBusBuffers> a, b; float** next = to.data(); for (int c : n[0]) { a.push_back({c, 0, next}); next += c; } for (int c : n[1]) { b.push_back({c, 0, next}); next += c; }
		inChanges.count = outChanges.count = inEvents.count = outEvents.count = 0; ProcessContext c{}; c.sampleRate = at; c.tempo = 120; c.state = kTempoValid;
		ProcessData d{0, 0, frames, static_cast<int32>(a.size()), static_cast<int32>(b.size()), a.data(), b.data(), &inChanges, &outChanges, &inEvents, &outEvents, &c};
		return processor->process(d) == kOk;
	}
	// Switches it on. An answer other than "ok" is a refusal only when it does not work either: some answer that they have not implemented it, some say no and work.
	bool start(int32 mode, double at, int32 frames)
	{
		ProcessSetup s{mode, 0, frames, at}; tresult one = processor->setupProcessing(s), two = component->setActive(1);
		if (two != kOk && two != kNotImplemented) { component->setActive(0); one = processor->setupProcessing(s); two = component->setActive(1); } // (from off once more)
		active = true; processor->setProcessing(1); // (many answer kNotImplemented)
		if (one == kOk && two == kOk) return true;
		why = "setupProcessing " + Code(one) + ", setActive " + Code(two);
		if (turnOf((std::min)(frames, 256), at)) return true;
		stop(); return false;
	}
	void stop() { processor->setProcessing(0); component->setActive(0); active = false; }
	void readParams()
	{
		params.clear();
		std::map<int32, std::string> units;
		Ref<IUnitInfo> info; if (info.from(controller.p)) for (int32 i = 0, n = info->getUnitCount(); i < n; i++) { UnitInfo u{}; if (info->getUnitInfo(i, u) == kOk && u.id != 0) units[u.id] = Text(u.name, 128); }
		for (int32 i = 0, n = controller->getParameterCount(); i < n; i++) {
			ParameterInfo p{}; if (controller->getParameterInfo(i, p) != kOk) continue;
			Param q{}; q.id = p.id; q.steps = p.stepCount; q.flags = p.flags; q.unit = p.unitId; q.normal = p.defaultNormalizedValue;
			Put(q.title, Text(p.title, 128)); Put(q.short_title, Text(p.shortTitle, 128)); Put(q.units, Text(p.units, 128));
			auto it = units.find(p.unitId); if (it != units.end()) Put(q.group, it->second);
			params.push_back(q);
		}
		std::vector<ParamID> wheels(16 * kControllerCount, ~0u);
		Ref<IMidiMapping> map;
		if (map.from(controller.p)) for (int16 c = 0; c < 16; c++) for (int16 k = 0; k < kControllerCount; k++) { ParamID id; if (map->getMidiControllerAssignment(0, c, k, id) == kOk) wheels[c * kControllerCount + k] = id; }
		{ std::lock_guard t(turn); midiParams.swap(wheels); }
	}
	void close()
	{
		closeEditor();
		std::lock_guard t(turn);
		if (controller) controller->setComponentHandler(nullptr);
		if (processing) processor->setProcessing(0);
		if (active) component->setActive(0);
		processing = active = false;
		if (componentPoint && controllerPoint) { componentPoint->disconnect(controllerPoint.p); controllerPoint->disconnect(componentPoint.p); }
		componentPoint.reset(); controllerPoint.reset();
		if (controller && ownController) controller->terminate();
		controller.reset(); processor.reset();
		if (component) component->terminate();
		component.reset();
	}
	void closeEditor(bool going = false) // going: the frame is being destroyed with the window it is in
	{
		if (view) { if (frame) view->removed(); view->setFrame(nullptr); view.reset(); }
		if (HWND h = std::exchange(frame, nullptr); h && !going) DestroyWindow(h);
	}
	void pump() // window thread, 30 times a second: values for the controller
	{
		if (!controller || dead) return;
		std::unordered_map<ParamID, double> now;
		{ std::lock_guard l(wantedLock); now.swap(wanted); }
		Change c; while (fromProcessor.pop(c)) now[c.id] = c.value;
		if (!now.empty() && !Safely("setParamNormalized", [&] { for (auto& [id, value] : now) controller->setParamNormalized(id, value); })) dead = true;
	}
};
inline SpeakerArrangement Speakers(int channels)
{
	switch (channels) { case 0: return 0; case 1: return 1ull << 19; case 2: return 3; case 4: return 0x33; case 6: return 0x3F; case 8: return 0x63F; default: return (1ull << channels) - 1; }
}
inline int Channels(SpeakerArrangement a) { int n = 0; while (a) { a &= a - 1; ++n; } return n; }
// What auval looks for: the plug-in opens, says what it has, runs at the usual rates without rubbish in its output, gives its state and
// takes it back, and goes. Returns "" or what was wrong. (In a process of its own, see RunScanner.)
// Whether anything comes out within a second of noise, in the layout the plug-in has now (main input and output; other busses get silence).
inline bool Sounds(Instance* i, const std::vector<int> (&channels)[2])
{
	++Steps(); if (!i->start(0, 48000, 1024)) return false;
	int all = 0; for (auto& side : channels) for (int n : side) all += n;
	std::vector<std::vector<float>> data(all, std::vector<float>(1024)); std::vector<float*> at; for (auto& v : data) at.push_back(v.data());
	std::vector<AudioBusBuffers> a, b; float** next = at.data(); for (int n : channels[0]) { a.push_back({n, 0, next}); next += n; } for (int n : channels[1]) { b.push_back({n, 0, next}); next += n; }
	bool heard = false; unsigned seed = 1;
	for (int turn = 0; turn < 47 && !heard; turn++) {
		for (int c = 0; c < all; c++) for (float& x : data[c]) { seed = seed * 1103515245 + 12345; x = c < channels[0][0] ? static_cast<float>((seed >> 16 & 0x7FFF) / 32768.0 - 0.5) * 0.5f : 0; }
		i->inEvents.count = i->outEvents.count = i->inChanges.count = i->outChanges.count = 0;
		ProcessContext c{}; c.sampleRate = 48000; c.tempo = 120; c.state = kTempoValid | kPlaying; c.projectTimeSamples = turn * 1024;
		ProcessData d{0, 0, 1024, static_cast<int32>(a.size()), static_cast<int32>(b.size()), a.data(), b.data(), &i->inChanges, &i->outChanges, &i->inEvents, &i->outEvents, &c};
		if (i->processor->process(d) != kOk) break;
		for (int k = 0; k < channels[1][0]; k++) for (float x : std::vector<float>(b[0].channels[k], b[0].channels[k] + 1024)) if (x != 0) heard = true;
	}
	i->stop();
	return heard;
}
inline std::string Check(const Entry& entry, std::string* about = nullptr)
{
	auto* i = new Instance(); i->entry = entry;
	std::string wrong;
	if (!i->open()) return "does not open: " + i->why;
	{ // The layouts of the main busses, as lb_plug.m asks for them, and the channels of every bus.
		const int n[2] = {i->component->getBusCount(kAudio, kInput), i->component->getBusCount(kAudio, kOutput)}; std::vector<SpeakerArrangement> first[2];
		std::string side[2], layouts;
		for (int d = 0; d < 2; d++) for (int k = 0; k < n[d]; k++) { BusInfo b{}; i->component->getBusInfo(kAudio, d, k, b); SpeakerArrangement a = 0; if (i->processor->getBusArrangement(d, k, a) != kOk || !a) a = Speakers(b.channelCount); first[d].push_back(a); side[d] += (k ? "," : "") + std::to_string(b.channelCount); }
		auto counts = [&](int in, int out) { std::array<std::vector<int>, 2> r; for (int d = 0; d < 2; d++) for (auto s : first[d]) r[d].push_back(Channels(s)); if (n[0]) r[0][0] = in; r[1][0] = out; return r; };
		auto sounds = [&](int in, int out) { auto r = counts(in, out); const std::vector<int> channels[2] = {r[0], r[1]}; return Sounds(i, channels); };
		auto anew = [&] { i->close(); i = new Instance(); i->entry = entry; return i->open(); };
		const bool loud = !entry.instrument && n[0] && n[1] && n[0] <= 32 && n[1] <= 32 && sounds(Channels(first[0][0]), Channels(first[1][0])); bool stereo = false; std::string quiet; // (one that is silent as it opens can not be asked this way)
		if (loud && !anew()) return "does not open twice";
		if (n[1] && n[0] <= 32 && n[1] <= 32) for (auto t : {std::pair{1, 1}, {1, 2}, {2, 2}, {2, 1}, {6, 6}, {8, 8}}) {
			if (!n[0] && t.first != t.second) continue;
			auto a = first[0], b = first[1]; if (n[0]) a[0] = Speakers(t.first); b[0] = Speakers(t.second);
			i->processor->setBusArrangements(a.data(), n[0], b.data(), n[1]); SpeakerArrangement x = 0, y = 0;
			const bool in = !n[0] || (i->processor->getBusArrangement(kInput, 0, x) == kOk && Channels(x) == t.first);
			if (in && i->processor->getBusArrangement(kOutput, 0, y) == kOk && Channels(y) == t.second) {
				if (loud && !sounds(t.first, t.second)) { // (and it may stay silent in every other layout from now on)
					if (t.first == 1 && t.second <= 2) quiet += (quiet.empty() ? "" : ",") + std::to_string(t.first) + ":" + std::to_string(t.second) + "s";
					if (!anew()) return "does not open twice"; continue;
				}
				if (t.first == 2 && t.second == 2) stereo = true;
				layouts += (layouts.empty() ? "" : ",") + std::to_string(n[0] ? t.first : 0) + ":" + std::to_string(t.second);
			}
		}
		if (stereo && !quiet.empty()) layouts = quiet + "," + layouts;
		if (n[1]) i->processor->setBusArrangements(first[0].data(), n[0], first[1].data(), n[1]);
		if (n[1]) { const std::string own = std::to_string(n[0] ? Channels(first[0][0]) : 0) + ":" + std::to_string(Channels(first[1][0])); if (("," + layouts + ",").find("," + own + ",") == std::string::npos) layouts += (layouts.empty() ? "" : ",") + own; }
		if (about) *about = std::string("info\t") + entry.cid + "\t" + layouts + "\t" + side[0] + "\t" + side[1] + "\t2" + (n[0] + n[1] == 0 ? "\tmidi" : "") + "\n";
	}
	const int ins = i->component->getBusCount(kAudio, kInput), outs = i->component->getBusCount(kAudio, kOutput);
	std::vector<int> in, out; int channels[2] = {0, 0};
	for (int side = 0; side < 2; side++) for (int k = 0; k < (side ? outs : ins); k++) { BusInfo b{}; i->component->getBusInfo(kAudio, side, k, b); (side ? out : in).push_back(b.channelCount); channels[side] += b.channelCount; }
	const bool midi = outs == 0 && ins == 0;
	if (midi && i->component->getBusCount(kEvent, kOutput) == 0) wrong = "neither sound nor notes come out of it";
	else if (outs == 0 && !midi) wrong = "no output";
	else if (i->processor->canProcessSampleSize(0) == kFalse) wrong = "no 32 bit samples";
	std::string refused; int worked = 0; // (one rate is enough: which one the project has is seen when it is used)
	if (wrong.empty()) for (double rate : {44100.0, 48000.0, 96000.0}) {
		std::string wrong; // (at this rate)
		++Steps(); i->why.clear();
		if (!i->start(0, rate, 1024)) { refused += (refused.empty() ? "does not start at " : ", ") + std::to_string(static_cast<int>(rate)) + " (" + i->why + ")"; continue; }
		const bool doubtful = !i->why.empty(); bool heard = false;
		for (int frames : {512, 1024, 64, 1, 137}) {
			std::vector<std::vector<float>> data(channels[0] + channels[1], std::vector<float>(1024)); std::vector<float*> at;
			unsigned seed = 1; for (int c = 0; c < channels[0]; c++) for (float& x : data[c]) { seed = seed * 1103515245 + 12345; x = static_cast<float>((seed >> 16 & 0x7FFF) / 32768.0 - 0.5) * 0.5f; }
			for (auto& v : data) at.push_back(v.data());
			std::vector<AudioBusBuffers> a, b; float** next = at.data();
			for (int n : in) { a.push_back({n, 0, next}); next += n; } for (int n : out) { b.push_back({n, 0, next}); next += n; }
			i->inEvents.count = i->outEvents.count = i->inChanges.count = i->outChanges.count = 0;
			++Steps();
			if ((entry.instrument || midi) && frames >= 512) { Event e{}; e.type = frames == 512 ? kNoteOn : kNoteOff; e.noteOn.pitch = 60; if (frames == 512) { e.noteOn.velocity = 0.8f; e.noteOn.noteId = -1; } else { e.noteOff.velocity = 0; e.noteOff.noteId = -1; } i->inEvents.addEvent(e); }
			ProcessContext c{}; c.sampleRate = rate; c.tempo = 120; c.state = kTempoValid;
			ProcessData d{0, 0, frames, ins, outs, a.data(), b.data(), &i->inChanges, &i->outChanges, &i->inEvents, &i->outEvents, &c};
			if (i->processor->process(d) != kOk) { wrong = "process fails"; break; }
			for (int k = channels[0]; k < channels[0] + channels[1]; k++) for (int f = 0; f < frames; f++) if (!std::isfinite(data[k][f])) wrong = "output is not a number"; else if (data[k][f] != 0) heard = true;
		}
		i->stop();
		if (wrong.empty() && doubtful && !midi && !entry.instrument && !heard) wrong = i->why + ", and only silence"; // (it said no, and nothing comes)
		if (wrong.empty()) ++worked; else refused += (refused.empty() ? "" : ", ") + std::to_string(static_cast<int>(rate)) + ": " + wrong;
	}
	if (wrong.empty() && !worked) wrong = refused; else if (about && !refused.empty() && wrong.empty()) *about += "limits\t" + Clean(refused) + "\n";
	if (wrong.empty()) { MemoryStream m; if (i->component->getState(&m) == kOk) { m.at = 0; if (i->component->setState(&m) != kOk) std::fprintf(stderr, "LB_VST3 %s does not take its own state back\n", entry.name); } }
	i->close();
	return wrong;
}
struct Living { std::mutex lock; std::vector<Instance*> all; };
inline Living& L() { static Living l; return l; }
inline void CALLBACK Pump(HWND, UINT, UINT_PTR, DWORD)
{
	std::vector<Instance*> all; { std::lock_guard l(L().lock); all = L().all; } // (they are opened and closed on this thread)
	for (Instance* i : all) i->pump();
}

// ---- the guest's calls
// 0: passed, 1: failed, 2: took too long, 3: crashed, -1: not checked yet, and no process for it could be started.
inline std::int32_t Tried(std::int32_t index, bool* known) // known: only what the last check said
{
	auto& l = Installed().list;
	if (index < 0 || index >= static_cast<std::int32_t>(l.size())) return 1;
	Registry& r = Installed(); const Entry e = l[index];
	if (known) *known = false;
	std::unique_lock one(r.lock);
	Found* file = nullptr; for (auto& x : r.files) if (x.path == e.path) file = &x;
	std::int32_t before = -1; int times = 0; bool about = false, wasAsked = false;
	if (file) for (auto& v : Lines(file->body)) if (v.size() >= 4 && v[1] == e.cid) { if (v[0] == "check") { before = std::atoi(v[2].c_str()); times = std::atoi(v[3].c_str()); wasAsked = v.size() >= 6 && v[5] == "asked"; } else if (v[0] == "info") about = v.size() >= 6 || (v.size() >= 4 && v[3].find(',') == std::string::npos); } // (with more than one input it is asked again: whether every layout gives sound)
	if (known) { *known = before >= 0; return before; }
	if ((before == 0 && about) || (before > 1 && times >= 3)) return before;
	one.unlock();
	bool started = true; unsigned long code = 1;
	std::string text = RunScanner(L"--check " + Wide(e.cid) + (e.instrument ? L" i" : L" e") + L" \"" + Wide(e.path) + L"\"", started, 120000, code);
	if (!started) { if (before < 0) std::fprintf(stderr, "LB_VST3 not checked yet: %s\n", e.name); return before; }
	if ((code == 98 || code == 99) && !wasAsked && (code == 98 || times == 0) && Interactive()) { // (a licence to be entered, perhaps: one try the user can see, one after the other, once for each file)
		std::lock_guard l(User()); static std::set<std::string> asked;
		if (!Stopping()) {
			const bool first = asked.insert(e.path).second; wasAsked = true;
			if (first) std::fprintf(stderr, "LB_VST3 %s wants something from the user\n", e.name);
			text = RunScanner((first ? L"--ask " : L"--check ") + Wide(e.cid) + (e.instrument ? L" i" : L" e") + L" \"" + Wide(e.path) + L"\"", started, first ? 300000 : 120000, code, first);
		}
	}
	const std::int32_t result = code == 0 ? 0 : code == 99 ? 2 : code == 1 || code == 98 ? 1 : 3;
	std::string why; for (auto& v : Lines(text)) if (v.size() >= 2 && (v[0] == "wrong" || v[0] == "asked" || v[0] == "limits")) why += (why.empty() ? "" : "; ") + Clean(v[1].substr(0, 300));
	std::fprintf(stderr, "LB_VST3 checked %s: %s%s\n", e.name, result == 0 ? "good" : result == 1 ? "failed" : result == 2 ? "took too long" : "crashed", why.empty() ? "" : (": " + why).c_str());
	one.lock();
	if (file) {
		std::string body; const std::string mine[2] = {std::string("check\t") + e.cid + "\t", std::string("info\t") + e.cid + "\t"};
		for (std::size_t a = 0; a < file->body.size();) { std::size_t b = file->body.find('\n', a); b = b == std::string::npos ? file->body.size() : b + 1; if (file->body.compare(a, mine[0].size(), mine[0]) != 0 && file->body.compare(a, mine[1].size(), mine[1]) != 0) body += file->body.substr(a, b - a); a = b; }
		file->body = body + mine[0] + std::to_string(result) + "\t" + std::to_string(times + 1) + "\t" + why + (wasAsked ? "\tasked" : "") + "\n" + (result == 0 ? Only(text, {mine[1].c_str()}) : "");
		Save(r);
	}
	return result;
}
// The first check of all of them runs several at a time; one that failed there may have been in the way of another (a licence service, a file of its maker's).
inline bool WorthAnother(std::int32_t index)
{
	Registry& r = Installed(); std::lock_guard one(r.lock); if (index < 0 || index >= static_cast<std::int32_t>(r.list.size())) return false;
	for (auto& x : r.files) if (x.path == r.list[index].path) for (auto& v : Lines(x.body)) if (v.size() >= 4 && v[0] == "check" && v[1] == r.list[index].cid) return (v[2] == "1" || v[2] == "3") && v[3] == "1" && !(v.size() >= 6 && v[5] == "asked");
	return false;
}
LB_SYSV inline std::int32_t Validate(std::int32_t index) { return Tried(index, nullptr); }
// The "info" line of a plug-in that passed: "<layouts in:out,...>\t<channels of the inputs>\t<of the outputs>".
LB_SYSV inline std::int32_t About(std::int32_t index, char* out, std::int32_t room)
{
	auto& l = Installed().list; Registry& r = Installed();
	if (index < 0 || index >= static_cast<std::int32_t>(l.size()) || room == 0) return -1;
	std::lock_guard one(r.lock); const std::string mine = std::string("info\t") + l[index].cid + "\t";
	for (auto& x : r.files) if (x.path == l[index].path) {
		std::size_t a = x.body.rfind(mine, 0) == 0 ? 0 : x.body.find("\n" + mine); if (a == std::string::npos) return -1;
		if (a || x.body[0] == '\n') ++a; a += mine.size(); const std::string t = x.body.substr(a, x.body.find('\n', a) - a);
		if (room < 0) return 1; // (only whether there is one)
		if (t.size() >= static_cast<std::size_t>(room)) return -1;
		std::memcpy(out, t.c_str(), t.size() + 1); return 0;
	}
	return -1;
}
// A plug-in that was never checked is not offered: the program would remember it as one that failed. The start script checks what is new
// before the program starts (`lbvst3scan --refresh`).
inline void HideUnchecked()
{
	static std::once_flag once;
	std::call_once(once, [] {
		if (_wgetenv(L"LB_VST3_CHECKING")) return;
		auto& l = Installed().list; std::vector<Entry> good;
		for (std::int32_t i = 0; i < static_cast<std::int32_t>(l.size()); i++) { bool known = false; Tried(i, &known); if (known) good.push_back(l[i]); }
		l.swap(good);
	});
}
LB_SYSV inline std::int32_t Count() { HideUnchecked(); return static_cast<std::int32_t>(Installed().list.size()); }
LB_SYSV inline std::int32_t EntryAt(std::int32_t i, Entry* out) { auto& l = Installed().list; if (i < 0 || i >= static_cast<std::int32_t>(l.size())) return -1; *out = l[i]; return 0; }
inline const char* Known(const char* name) { static std::mutex lock; static std::set<std::string> all; std::lock_guard l(lock); return all.insert(name).first->c_str(); } // (window thread)
LB_SYSV inline Instance* Open(std::int32_t index)
{
	auto& l = Installed().list;
	if (index < 0 || index >= static_cast<std::int32_t>(l.size())) return nullptr;
	auto* i = new Instance(); i->entry = l[index];
	bool ok = false;
	RunOnUi([&] {
		static UINT_PTR timer = 0;
		if (!timer) timer = SetTimer(nullptr, 0, 33, &Pump);
		Whose() = Known(i->entry.name);
		if (!Safely("open", [&] { ok = i->open(); })) ok = false;
		else if (!ok) Safely("close", [&] { i->close(); });
		if (ok) { std::lock_guard l(L().lock); L().all.push_back(i); }
	});
	if (!ok) return nullptr; // (left as it is: whatever half of it exists may still be known to the plug-in)
	return i;
}
LB_SYSV inline void Close(Instance* i)
{
	if (!i) return;
	RunOnUi([&] {
		{ std::lock_guard l(L().lock); auto& a = L().all; a.erase(std::remove(a.begin(), a.end(), i), a.end()); }
		if (i->dead && i->frame) ShowWindow(i->frame, SW_HIDE); // (nothing of it is called any more)
		if (i->dead || !Safely("close", [&] { i->close(); })) return;
		i->release();
	});
}
#define LBV3_UI(what, fallback, ...) do { if (!i || i->dead) return fallback; RunOnUi([&] { Whose() = Known(i->entry.name); if (!Safely(what, [&] __VA_ARGS__)) i->dead = true; }); if (i->dead) return fallback; } while (0)
LB_SYSV inline std::int32_t BusCount(Instance* i, std::int32_t type, std::int32_t dir) { std::int32_t n = 0; LBV3_UI("getBusCount", 0, { n = i->component->getBusCount(type, dir); }); return n; }
LB_SYSV inline std::int32_t BusAt(Instance* i, std::int32_t type, std::int32_t dir, std::int32_t index, Bus* out)
{
	std::int32_t r = -1;
	LBV3_UI("getBusInfo", -1, { BusInfo b{}; if (i->component->getBusInfo(type, dir, index, b) == kOk) { *out = Bus{}; out->channels = b.channelCount; out->type = b.busType; out->active = (b.flags & 1) != 0; Put(out->name, Text(b.name, 128)); r = 0; } });
	return r;
}
// Channels of every bus in and out; 0 when the plug-in took them, 1 when it chose others (written back).
LB_SYSV inline std::int32_t Arrange(Instance* i, std::int32_t* in, std::int32_t ins, std::int32_t* out, std::int32_t outs)
{
	std::int32_t r = -1;
	LBV3_UI("setBusArrangements", -1, {
		if (i->active) return;
		std::vector<SpeakerArrangement> a; std::vector<SpeakerArrangement> b;
		for (int k = 0; k < ins; k++) a.push_back(Speakers(in[k]));
		for (int k = 0; k < outs; k++) b.push_back(Speakers(out[k]));
		const tresult took = i->processor->setBusArrangements(a.data(), ins, b.data(), outs);
		if (Trace()) { std::fprintf(stderr, "LB_VST3 %s: arrangement", i->entry.name); for (auto x : a) std::fprintf(stderr, " in %d", Channels(x)); for (auto x : b) std::fprintf(stderr, " out %d", Channels(x)); std::fprintf(stderr, " -> %d\n", static_cast<int>(took)); }
		r = 0;
		for (int side = 0; side < 2; side++) for (int k = 0; k < (side ? outs : ins); k++) {
			SpeakerArrangement s = 0; std::int32_t& want = side ? out[k] : in[k];
			if (i->processor->getBusArrangement(side ? kOutput : kInput, k, s) == kOk && Channels(s) != want) { want = Channels(s); r = 1; }
		}
	});
	return r;
}
LB_SYSV inline std::int32_t ActivateBus(Instance* i, std::int32_t type, std::int32_t dir, std::int32_t index, std::int32_t on) { std::int32_t r = -1; LBV3_UI("activateBus", -1, { r = i->component->activateBus(type, dir, index, on != 0) == kOk ? 0 : -1; }); return r; }
LB_SYSV inline std::int32_t Activate(Instance* i, std::int32_t on, double rate, std::int32_t frames, std::int32_t offline)
{
	std::int32_t r = -1;
	LBV3_UI("setActive", -1, {
		std::lock_guard t(i->turn); i->restart = false; i->mute = 0;
		if (Trace()) std::fprintf(stderr, "LB_VST3 %s: %s, %.0f Hz, %d frames, offline %d, was %s\n", i->entry.name, on ? "on" : "off", rate, frames, offline, i->active ? "on" : "off");
		if (!on) { if (i->processing) i->processor->setProcessing(0); if (i->active) i->component->setActive(0); i->processing = i->active = false; r = 0; return; }
		if (i->active) { i->processor->setProcessing(0); i->component->setActive(0); }
		i->rate = rate; i->maxFrames = frames; i->why.clear();
		const bool good = i->start(offline ? 2 : 0, rate, frames);
		if (!i->why.empty()) std::fprintf(stderr, "LB_VST3 %s at %.0f Hz: %s%s\n", i->entry.name, rate, i->why.c_str(), good ? ", and works" : "");
		if (!good) { i->processing = false; return; }
		i->processing = true;
		if (Trace()) std::fprintf(stderr, "LB_VST3 %s: latency %u frames, tail %u\n", i->entry.name, i->processor->getLatencySamples(), i->processor->getTailSamples());
		r = 0;
	});
	return r;
}
// From any thread: what sounds on is forgotten at the next turn (setProcessing belongs to the audio thread as well).
LB_SYSV inline void Restart(Instance* i) { if (i) i->restart = true; }
LB_SYSV inline std::int32_t Latency(Instance* i) { std::int32_t n = 0; LBV3_UI("getLatencySamples", 0, { n = static_cast<std::int32_t>(i->processor->getLatencySamples()); }); return n; }
LB_SYSV inline std::uint32_t Tail(Instance* i) { std::uint32_t n = 0; LBV3_UI("getTailSamples", 0, { n = i->processor->getTailSamples(); }); return n; }

inline void Note1(Instance* i, const MidiEvent& m)
{
	const int kind = m.status & 0xF0, channel = m.status & 15;
	Event e{}; e.sampleOffset = m.offset; e.flags = m.live ? kLive : 0;
	auto controller = [&](int k, double value) { if (i->midiParams.empty()) return; const ParamID id = i->midiParams[channel * kControllerCount + k]; if (id != ~0u) { i->inChanges.add(id, m.offset, value); i->fromProcessor.push({id, 0, value}); } };
	if (kind == 0x90 && m.data2 > 0) { e.type = kNoteOn; e.noteOn.channel = static_cast<int16>(channel); e.noteOn.pitch = m.data1; e.noteOn.velocity = m.data2 / 127.0f; e.noteOn.noteId = -1; i->inEvents.addEvent(e); }
	else if (kind == 0x80 || kind == 0x90) { e.type = kNoteOff; e.noteOff.channel = static_cast<int16>(channel); e.noteOff.pitch = m.data1; e.noteOff.velocity = m.data2 / 127.0f; e.noteOff.noteId = -1; i->inEvents.addEvent(e); }
	else if (kind == 0xA0) { e.type = kPolyPressure; e.polyPressure.channel = static_cast<int16>(channel); e.polyPressure.pitch = m.data1; e.polyPressure.pressure = m.data2 / 127.0f; e.polyPressure.noteId = -1; i->inEvents.addEvent(e); }
	else if (kind == 0xB0) controller(m.data1 & 127, m.data2 / 127.0);
	else if (kind == 0xD0) controller(kAfterTouch, m.data1 / 127.0);
	else if (kind == 0xE0) controller(kPitchBend, (m.data1 | m.data2 << 7) / 16383.0);
}
// out: what a MIDI effect plays, for the same turn, in the order of time; what it has no use for (wheels, controllers, pressure) goes through it.
inline std::int32_t RunWith(Instance* i, Process* p, MidiEvent* out, std::int32_t room, std::int32_t* made);
LB_SYSV inline std::int32_t Run(Instance* i, Process* p) { return RunWith(i, p, nullptr, 0, nullptr); }
LB_SYSV inline std::int32_t RunMidi(Instance* i, Process* p, MidiEvent* out, std::int32_t room, std::int32_t* made) { *made = 0; return RunWith(i, p, out, room, made); }
inline std::int32_t RunWith(Instance* i, Process* p, MidiEvent* out, std::int32_t room, std::int32_t* made)
{
	if (!i || i->dead) return -1;
	std::unique_lock turn(i->turn, std::try_to_lock);
	if (!turn || !i->processing || p->frames < 0 || p->frames > i->maxFrames) return -1;
	if (i->restart.exchange(false) && !Safely("setProcessing", [&] { i->processor->setProcessing(0); i->processor->setProcessing(1); })) { i->dead = true; return -1; }
	i->lastProcess = GetTickCount64();
	i->inChanges.count = i->outChanges.count = i->inEvents.count = i->outEvents.count = 0;
	if (i->hasPending) if (std::unique_lock l(i->pendingLock, std::try_to_lock); l) { std::size_t n = 0; while (n < i->pending.size() && i->inChanges.add(i->pending[n].id, 0, i->pending[n].value)) ++n; i->pending.erase(i->pending.begin(), i->pending.begin() + n); i->hasPending = !i->pending.empty(); }
	for (int k = 0; k < p->change_count; k++) i->inChanges.add(p->changes[k].id, p->changes[k].offset, p->changes[k].value);
	for (int k = 0; k < p->midi_count; k++) Note1(i, p->midi[k]);
	auto give = [&](int32 offset, int status, int a, int b) { if (*made < room) out[(*made)++] = {std::clamp(offset, 0, (std::max)(0, p->frames - 1)), static_cast<std::uint8_t>(status), static_cast<std::uint8_t>(a & 127), static_cast<std::uint8_t>(b & 127), 0}; };
	if (out) for (int k = 0; k < p->midi_count; k++) {
		const MidiEvent& m = p->midi[k]; const int kind = m.status & 0xF0, which = kind == 0xB0 ? m.data1 & 127 : kind == 0xD0 ? kAfterTouch : kind == 0xE0 ? kPitchBend : -1;
		if (kind == 0xC0 || (which >= 0 && (i->midiParams.empty() || i->midiParams[(m.status & 15) * kControllerCount + which] == ~0u))) give(m.offset, m.status, m.data1, m.data2);
	}
	i->inBusses.resize(p->in_busses); i->outBusses.resize(p->out_busses);
	float **at = p->in;
	for (int k = 0; k < p->in_busses; k++) { i->inBusses[k] = {p->in_channels[k], 0, at}; at += p->in_channels[k]; }
	at = p->out;
	for (int k = 0; k < p->out_busses; k++) { i->outBusses[k] = {p->out_channels[k], 0, at}; at += p->out_channels[k]; }
	ProcessContext& c = i->context; c = ProcessContext{};
	c.sampleRate = i->rate;
	if (const Transport* t = p->transport) {
		c.state = (t->playing ? kPlaying : 0) | (t->recording ? kRecording : 0) | (t->cycling ? kCycleActive : 0) | kContTimeValid;
		if (t->valid) c.state |= kTempoValid | kProjectTimeMusicValid | kBarPositionValid | kTimeSigValid | kCycleValid;
		c.projectTimeSamples = t->samples; c.continuousTimeSamples = t->continuous; c.projectTimeMusic = t->beat; c.barPositionMusic = t->bar_beat;
		c.cycleStartMusic = t->cycle_start; c.cycleEndMusic = t->cycle_end; c.tempo = t->tempo; c.timeSigNumerator = t->numerator; c.timeSigDenominator = t->denominator;
	}
	ProcessData d{}; d.processMode = p->offline ? 2 : 0; d.numSamples = p->frames; d.numInputs = p->in_busses; d.numOutputs = p->out_busses;
	d.inputs = p->in_busses ? i->inBusses.data() : nullptr; d.outputs = p->out_busses ? i->outBusses.data() : nullptr; d.inputParameterChanges = &i->inChanges; d.outputParameterChanges = &i->outChanges;
	d.inputEvents = &i->inEvents; d.outputEvents = &i->outEvents; d.processContext = &c;
	tresult r = kInternalError;
	const unsigned csr = _mm_getcsr(); // (plug-ins switch denormals off and forget it)
	if (!Safely("process", [&] { r = i->processor->process(d); })) i->dead = true;
	_mm_setcsr(csr);
	if (r != kOk) { if (!i->mute++) std::fprintf(stderr, "LB_VST3 %s: process answers %d\n", i->entry.name, static_cast<int>(r)); return -1; }
	if (!i->entry.instrument && i->mute >= 0 && p->in_busses && p->out_busses && p->in_channels[0] && p->out_channels[0]) { // sound goes in and only zeros come out, for two seconds: said once
		float loud = 0; for (int f = 0; f < p->frames; f += 8) loud = (std::max)(loud, std::fabs(p->in[0][f]));
		bool zero = loud > 0.003f; for (int c = 0; zero && c < p->out_channels[0]; c++) for (int f = 0; f < p->frames; f++) if (p->out[c][f] != 0) { zero = false; break; }
		if (loud > 0.003f) { if (!zero) i->mute = 0; else if ((i->mute += p->frames) > 2 * i->rate) { std::fprintf(stderr, "LB_VST3 %s: only silence comes out (input up to %.3f, %d of %d frames, %.0f Hz, busses %d/%d, silence flags %llx)\n", i->entry.name, loud, p->frames, i->maxFrames, i->rate, p->in_busses, p->out_busses, static_cast<unsigned long long>(i->outBusses[0].silenceFlags)); i->mute = -1; } }
	}
	p->out_silence = 0;
	for (int k = 0; k < p->out_busses && k < 64; k++) {
		const std::uint64_t all = p->out_channels[k] >= 64 ? ~0ull : (1ull << p->out_channels[k]) - 1;
		if (all && (i->outBusses[k].silenceFlags & all) == all) p->out_silence |= 1ull << k;
	}
	for (int32 k = 0; k < i->outChanges.count; k++) { const ParamQueue& q = i->outChanges.queues[k]; if (q.count) i->fromProcessor.push({q.id, 0, q.points[q.count - 1].value}); }
	for (int32 k = 0; k < i->outEvents.count; k++) {
		const Event& e = i->outEvents.events[k];
		int status = -1, a = 0, b = 0;
		if (e.type == kNoteOn) { status = 0x90 | (e.noteOn.channel & 15); a = e.noteOn.pitch & 127; b = (std::max)(1, static_cast<int>(e.noteOn.velocity * 127 + 0.5f)); }
		else if (e.type == kNoteOff) { status = 0x80 | (e.noteOff.channel & 15); a = e.noteOff.pitch & 127; b = static_cast<int>(e.noteOff.velocity * 127 + 0.5f); }
		else if (e.type == kPolyPressure) { status = 0xA0 | (e.polyPressure.channel & 15); a = e.polyPressure.pitch & 127; b = static_cast<int>(e.polyPressure.pressure * 127 + 0.5f); }
		else if (e.type == kMidiOut) { const int n = e.midiOut.controlNumber, c = e.midiOut.channel & 15, x = e.midiOut.value & 127, y = e.midiOut.value2 & 127; // 128 pressure, 129 wheel, 130 program, 131 pressure of a key
			if (n < 128) { status = 0xB0 | c; a = n; b = x; } else if (n == 128) { status = 0xD0 | c; a = x; } else if (n == 129) { status = 0xE0 | c; a = x; b = y; } else if (n == 130) { status = 0xC0 | c; a = x; } else if (n == 131) { status = 0xA0 | c; a = x; b = y; } }
		if (out) { if (status >= 0) give(e.sampleOffset, status, a, b); }
		else if (status >= 0) i->note(kNoteMidi, static_cast<ParamID>(status | a << 8 | (b & 127) << 16), 0, e.sampleOffset);
	}
	if (out) std::stable_sort(out, out + *made, [](const MidiEvent& a, const MidiEvent& b) { return a.offset < b.offset; });
	return 0;
}

LB_SYSV inline std::int32_t ParamCount(Instance* i) { return i && !i->dead ? static_cast<std::int32_t>(i->params.size()) : 0; }
LB_SYSV inline std::int32_t ParamAt(Instance* i, std::int32_t k, Param* out) { if (!i || k < 0 || k >= static_cast<std::int32_t>(i->params.size())) return -1; *out = i->params[k]; return 0; }
LB_SYSV inline std::int32_t ParamsAgain(Instance* i) { LBV3_UI("getParameterInfo", -1, { if (i->controller) i->readParams(); }); return 0; }
LB_SYSV inline double ParamGet(Instance* i, std::uint32_t id) { double v = 0; LBV3_UI("getParamNormalized", 0, { if (i->controller) v = i->controller->getParamNormalized(id); }); return v; }
LB_SYSV inline std::int32_t ParamText(Instance* i, std::uint32_t id, double value, char* out, std::int32_t room)
{
	std::int32_t r = -1; std::string s;
	LBV3_UI("getParamStringByValue", -1, { char16 t[128] = {}; if (i->controller && i->controller->getParamStringByValue(id, value, t) == kOk) { s = Text(t, 128); r = 0; } });
	if (r == 0 && room > 0) { std::size_t n = (std::min)(s.size(), static_cast<std::size_t>(room - 1)); std::memcpy(out, s.data(), n); out[n] = 0; }
	return r;
}
LB_SYSV inline std::int32_t ParamParse(Instance* i, std::uint32_t id, const char* text, double* value)
{
	std::int32_t r = -1; std::wstring w = Wide(text);
	LBV3_UI("getParamValueByString", -1, { if (i->controller && i->controller->getParamValueByString(id, reinterpret_cast<char16*>(w.data()), *value) == kOk) r = 0; });
	return r;
}
// From any thread; processor and controller get it at their next turn. `silent`: the processor has it already (with the block).
LB_SYSV inline void ParamSet(Instance* i, std::uint32_t id, double value, std::int32_t silent)
{
	if (!i || i->dead) return;
	if (!silent) i->toProcessor(id, 0, value);
	std::lock_guard l(i->wantedLock); i->wanted[id] = value;
}
// State: "LBV3", version, size of the component's part, that, then the controller's part. The caller frees with lbv3_free.
LB_SYSV inline std::int32_t StateGet(Instance* i, void** bytes, std::uint64_t* size)
{
	std::int32_t r = -1; *bytes = nullptr; *size = 0;
	LBV3_UI("getState", -1, {
		if (i->hasPending && i->processing && GetTickCount64() - i->lastProcess > 500) { Process p{}; p.offline = 0; Run(i, &p); } // (nothing plays: values set meanwhile belong to the state)
		MemoryStream a, b;
		if (i->component->getState(&a) != kOk) return;
		if (i->controller) i->controller->getState(&b);
		std::uint32_t head[4] = {0x3356424C, 1, static_cast<std::uint32_t>(a.bytes.size()), static_cast<std::uint32_t>(b.bytes.size())};
		char* m = static_cast<char*>(std::malloc(sizeof head + a.bytes.size() + b.bytes.size()));
		if (!m) return;
		std::memcpy(m, head, sizeof head); std::memcpy(m + sizeof head, a.bytes.data(), a.bytes.size()); std::memcpy(m + sizeof head + a.bytes.size(), b.bytes.data(), b.bytes.size());
		*bytes = m; *size = sizeof head + a.bytes.size() + b.bytes.size(); r = 0;
	});
	return r;
}
LB_SYSV inline void Free(void* p) { std::free(p); }
LB_SYSV inline std::int32_t StateSet(Instance* i, const void* bytes, std::uint64_t size)
{
	std::uint32_t head[4];
	if (size < sizeof head) return -1;
	std::memcpy(head, bytes, sizeof head);
	if (head[0] != 0x3356424C || head[1] != 1 || sizeof head + static_cast<std::uint64_t>(head[2]) + head[3] > size) return -1;
	const char* at = static_cast<const char*>(bytes) + sizeof head;
	std::int32_t r = -1;
	LBV3_UI("setState", -1, {
		{ std::lock_guard l(i->pendingLock); i->pending.clear(); i->hasPending = false; }
		{ std::lock_guard l(i->wantedLock); i->wanted.clear(); }
		MemoryStream a, b; a.bytes.assign(at, at + head[2]); b.bytes.assign(at + head[2], at + head[2] + head[3]);
		if (i->component->setState(&a) == kOk) r = 0;
		if (i->controller) { a.at = 0; i->controller->setComponentState(&a); if (!b.bytes.empty()) i->controller->setState(&b); }
	});
	return r;
}
LB_SYSV inline std::int32_t NextNote(Instance* i, Note* out)
{
	if (!i) return 0;
	std::lock_guard l(i->notesLock);
	if (i->notes.empty()) return 0;
	*out = i->notes.front(); i->notes.pop_front();
	return 1;
}

// ---- the editor: a child of the guest's window. Sizes in pixels.
inline LRESULT CALLBACK FrameProc(HWND h, UINT msg, WPARAM wp, LPARAM lp)
{
	if (msg == WM_ERASEBKGND) { RECT r; GetClientRect(h, &r); FillRect(reinterpret_cast<HDC>(wp), &r, static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH))); return 1; }
	// Keys the editor has no use for come here (most plug-ins hand them to the parent window): Logic's, the space bar for one.
	if (msg >= WM_KEYFIRST && msg <= WM_KEYLAST) { if (msg == WM_KEYDOWN || msg == WM_KEYUP || msg == WM_SYSKEYDOWN || msg == WM_SYSKEYUP) PostMessageW(GetAncestor(h, GA_ROOT), msg, wp, lp); return 0; }
	if (msg == WM_NCCREATE) SetWindowLongPtrW(h, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
	if (msg == WM_DESTROY) // with the guest's window: the plug-in hears it while its own windows still are
		if (auto* i = reinterpret_cast<Instance*>(GetWindowLongPtrW(h, GWLP_USERDATA)); i && i->frame == h && !i->dead) Safely("the end of the editor", [&] { i->closeEditor(true); });
	return DefWindowProcW(h, msg, wp, lp);
}
inline HWND (*&ParentWindow())(std::uint64_t, int*) { static HWND (*f)(std::uint64_t, int*) = nullptr; return f; } // the window of a guest handle and the first row of its content
// Windows does not enlarge what OpenGL draws in a process that knows high resolutions (the driver goes by the process, whatever the
// window and the thread say): such an editor (seen with one) was seen at its own size in a corner of a frame that was larger. It is shown at its
// own size, without enlargement. Which plug-ins these are is known once their window exists. Window thread only.
inline bool DrawsWithGl(HWND frame)
{
	bool found = false;
	EnumChildWindows(frame, [](HWND h, LPARAM p) -> BOOL { if (HDC dc = GetDC(h)) { if (GetPixelFormat(dc) != 0) *reinterpret_cast<bool*>(p) = true; ReleaseDC(h, dc); } return *reinterpret_cast<bool*>(p) ? FALSE : TRUE; }, reinterpret_cast<LPARAM>(&found));
	return found;
}
inline std::set<std::string>& DrawnWithGl() { static std::set<std::string> s; return s; }
// The editor's object is made (or the one waiting is used); it has no window yet.
inline bool MakeView(Instance* i, double scale, ViewRect& s)
{
	if (!i->view) {
		if (!i->controller) return false;
		i->view.p = i->controller->createView("editor");
		if (!i->view) return false;
		if (i->view->isPlatformTypeSupported("HWND") != kOk) { i->view.reset(); return false; }
	}
	Ref<IPlugViewContentScaleSupport> scaled; const bool can = scaled.from(i->view.p);
	if (can) scaled->setContentScaleFactor(static_cast<float>(scale));
	i->enlarged = can || scale <= 1.001 || DrawnWithGl().count(i->entry.cid) ? 0 : scale;
	if (i->view->getSize(&s) != kOk || s.right <= s.left || s.bottom <= s.top) s = {0, 0, 400, 300};
	return true;
}
LB_SYSV inline std::int32_t EditorSize(Instance* i, double scale, std::int32_t* width, std::int32_t* height, std::int32_t* resizable)
{
	std::int32_t r = -1;
	LBV3_UI("the editor's object", -1, { Dpi d(DpiPixels()); ViewRect s{}; if (!i->frame && !MakeView(i, scale, s)) return; if (i->frame) { RECT now; GetClientRect(i->frame, &now); s = {0, 0, now.right, now.bottom}; }
		if (i->frame) { *width = s.right; *height = s.bottom; } else { *width = i->pixels(s.right - s.left); *height = i->pixels(s.bottom - s.top); } *resizable = i->view->canResize() == kOk; r = 0; });
	return r;
}
LB_SYSV inline std::int32_t EditorOpen(Instance* i, std::uint64_t window, std::int32_t x, std::int32_t y, double scale, std::int32_t* width, std::int32_t* height, std::int32_t* resizable)
{
	std::int32_t r = -1;
	LBV3_UI("the editor", -1, {
		int top = 0; HWND parent = ParentWindow() ? ParentWindow()(window, &top) : nullptr;
		if (!parent || !i->controller) return;
		if (i->frame) i->closeEditor();
		static ATOM cls = [] { WNDCLASSEXW wc{sizeof wc}; wc.lpfnWndProc = &FrameProc; wc.hInstance = GetModuleHandleW(nullptr); wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.lpszClassName = L"LogicBridgePlugIn"; wc.style = CS_DBLCLKS; return RegisterClassExW(&wc); }();
		(void)cls;
		ViewRect s{}; if (!MakeView(i, scale, s)) { r = 1; return; }
		i->view->setFrame(static_cast<IPlugFrame*>(i));
		for (;;) {
			Dpi d(i->enlarged > 0 ? DPI_AWARENESS_CONTEXT_UNAWARE : DpiPixels()); // (the windows the view makes get what the thread has)
			i->frame = CreateWindowExW(0, L"LogicBridgePlugIn", L"", WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS, 0, 0, s.right - s.left, s.bottom - s.top, parent, nullptr, GetModuleHandleW(nullptr), i);
			if (!i->frame) { i->closeEditor(); return; }
			{ Dpi p(DpiPixels()); SetWindowPos(i->frame, nullptr, x, y + top, i->pixels(s.right - s.left), i->pixels(s.bottom - s.top), SWP_NOZORDER | SWP_NOACTIVATE); }
			if (i->view->attached(i->frame, "HWND") != kOk) { i->closeEditor(); return; }
			if (i->view->getSize(&s) != kOk || s.right <= s.left || s.bottom <= s.top) s = {0, 0, 400, 300};
			if (i->enlarged <= 0 || !DrawsWithGl(i->frame)) break;
			DrawnWithGl().insert(i->entry.cid); i->closeEditor(); // once more, not enlarged
			Dpi p(DpiPixels());
			if (!MakeView(i, scale, s)) { r = 1; return; }
			i->view->setFrame(static_cast<IPlugFrame*>(i));
		}
		Dpi d(DpiPixels());
		SetWindowPos(i->frame, nullptr, 0, 0, i->pixels(s.right - s.left), i->pixels(s.bottom - s.top), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
		if (Trace()) std::fprintf(stderr, "LB_VST3 editor %ldx%ld%s\n", s.right - s.left, s.bottom - s.top, i->enlarged > 0 ? ", enlarged by Windows" : DrawnWithGl().count(i->entry.cid) ? ", OpenGL, at its own size" : "");
		ShowWindow(i->frame, SW_SHOWNA);
		RECT now; GetClientRect(i->frame, &now); *width = now.right; *height = now.bottom; *resizable = i->view->canResize() == kOk;
		r = 0;
	});
	return r;
}
LB_SYSV inline void EditorClose(Instance* i) { if (i && i->dead) RunOnUi([&] { if (i->frame) ShowWindow(i->frame, SW_HIDE); }); LBV3_UI("the editor's end", , {
	if (i->frame && i->enlarged > 0 && DrawsWithGl(i->frame)) DrawnWithGl().insert(i->entry.cid); // (began with OpenGL only once it was seen: right from the next time)
	i->closeEditor(); }); }
// A new place, or (with a size) a new size: the plug-in may correct it.
LB_SYSV inline std::int32_t EditorPlace(Instance* i, std::uint64_t window, std::int32_t x, std::int32_t y, std::int32_t* width, std::int32_t* height, std::int32_t visible)
{
	std::int32_t r = -1;
	LBV3_UI("the editor's size", -1, {
		int top = 0; HWND parent = ParentWindow() ? ParentWindow()(window, &top) : nullptr;
		if (!i->frame || !parent) return;
		if (GetParent(i->frame) != parent) SetParent(i->frame, parent);
		Dpi d(DpiPixels());
		RECT now; GetClientRect(i->frame, &now);
		ViewRect want{0, 0, i->units(*width), i->units(*height)};
		if (*width > 0 && *height > 0 && (now.right != *width || now.bottom != *height) && i->view && i->view->canResize() == kOk) {
			i->view->checkSizeConstraint(&want);
			SetWindowPos(i->frame, nullptr, x, y + top, i->pixels(want.right - want.left), i->pixels(want.bottom - want.top), SWP_NOZORDER | SWP_NOACTIVATE);
			i->resizing = true; i->view->onSize(&want); i->resizing = false;
		} else SetWindowPos(i->frame, nullptr, x, y + top, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
		if ((IsWindowVisible(i->frame) != FALSE) != (visible != 0)) ShowWindow(i->frame, visible ? SW_SHOWNA : SW_HIDE);
		GetClientRect(i->frame, &now); *width = now.right; *height = now.bottom; r = 0;
	});
	return r;
}
#undef LBV3_UI

inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	while (*name == '_') ++name;
	if (std::strncmp(name, "lbv3_", 5) != 0) return 0;
	struct Item { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Item items[] = {
		LB_E("lbv3_count", Count), LB_E("lbv3_entry", EntryAt), LB_E("lbv3_validate", Validate), LB_E("lbv3_about", About), LB_E("lbv3_restart", Restart), LB_E("lbv3_open", Open), LB_E("lbv3_close", Close), LB_E("lbv3_bus_count", BusCount), LB_E("lbv3_bus", BusAt),
		LB_E("lbv3_arrange", Arrange), LB_E("lbv3_activate_bus", ActivateBus), LB_E("lbv3_activate", Activate), LB_E("lbv3_latency", Latency), LB_E("lbv3_tail", Tail), LB_E("lbv3_process", Run), LB_E("lbv3_process_midi", RunMidi),
		LB_E("lbv3_param_count", ParamCount), LB_E("lbv3_param", ParamAt), LB_E("lbv3_params_again", ParamsAgain), LB_E("lbv3_param_get", ParamGet), LB_E("lbv3_param_text", ParamText),
		LB_E("lbv3_param_parse", ParamParse), LB_E("lbv3_param_set", ParamSet), LB_E("lbv3_state_get", StateGet), LB_E("lbv3_state_set", StateSet), LB_E("lbv3_free", Free),
		LB_E("lbv3_next_note", NextNote), LB_E("lbv3_editor_size", EditorSize), LB_E("lbv3_editor_open", EditorOpen), LB_E("lbv3_editor_close", EditorClose), LB_E("lbv3_editor_place", EditorPlace),
	};
#undef LB_E
	for (const auto& e : items) if (std::strcmp(name, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_vst3
