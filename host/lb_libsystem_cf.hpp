// LogicBridge: libSystem functions required by CoreFoundation as a guest library
// (swift-corelibs-foundation CoreFoundation, built as x86_64 Mach-O; see
// outputs/LogicBridge/corefoundation). Wintosh never needed stdio streams,
// directory enumeration, struct passwd or the locale-taking *_l functions, so
// they are implemented here with Darwin layouts and SysV entry points.
// Included by platform/darling_windows_stdio.cpp after lb_libsystem_blocks.hpp.
// Active only in guest mode (LOGICBRIDGE_GUEST_OBJC).
#pragma once

#if defined(_WIN32) && (defined(__x86_64__) || defined(_M_X64))
#include <windows.h>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <mutex>
#include <string>
#include <vector>

// Defined at the end of darling_windows_stdio.cpp (needs its path translation).
#include "lb_pathchars.hpp"
extern "C" bool lb_cf_translate_path(const char* path, wchar_t* out, std::size_t capacity);

#define LB_CF_SYSV __attribute__((sysv_abi))
extern "C" LB_CF_SYSV int lb_cf_vsprintf_chk(char* s, int flag, std::size_t slen, const char* fmt, void* ap);
extern "C" LB_CF_SYSV int lb_cf_vsnprintf_chk(char* s, std::size_t maxlen, int flag, std::size_t slen, const char* fmt, void* ap);
extern "C" void lb_cf_snprintf_chk();
extern "C" LB_CF_SYSV int lb_cf_vsnprintf_l(char* s, std::size_t n, void* locale, const char* fmt, void* ap);
extern "C" LB_CF_SYSV int lb_cf_vfprintf_l(FILE* stream, void* locale, const char* fmt, void* ap);
extern "C" LB_CF_SYSV int lb_cf_vsscanf(const char* str, const char* fmt, void* ap);
extern "C" void lb_cf_sprintf_chk();   // lb_sysv_varargs_x64.S
extern "C" void lb_cf_snprintf_l();
extern "C" void lb_cf_fprintf_l();
extern "C" void lb_cf_sscanf();
extern "C" void lb_cf_fscanf();
extern "C" LB_CF_SYSV int lb_cf_vfscanf(FILE*, const char*, void*);

namespace { extern darling::windows_host::DarwinSyscalls global_syscalls; }
namespace lb_cf {
#define LB_SYSV __attribute__((sysv_abi))

inline void SetErrno(int value) { *darling_windows_errno() = value; }

// ---------------------------------------------------------------- crt_externs
inline int g_argc = 0;
inline std::uint64_t g_main_pthread = 0;
__attribute__((sysv_abi)) inline std::uint64_t PthreadMainThreadNp() { return g_main_pthread; }
inline char** g_argv = nullptr;
inline std::vector<std::string>& ArgStorage() { static std::vector<std::string> v; return v; }
inline void SetArguments(const std::vector<std::string>& arguments)
{
	auto& store = ArgStorage();
	store = arguments;
	static std::vector<char*> pointers;
	pointers.clear();
	for (auto& a : store) pointers.push_back(a.data());
	pointers.push_back(nullptr);
	lb_dispatch::g_main_thread_id = GetCurrentThreadId(); // called right before the guest entry
	if (std::getenv("LB_TRACE_HOST_THROW") != nullptr) AddVectoredExceptionHandler(1, [](EXCEPTION_POINTERS* e) -> LONG { // LogicBridge diagnostic: every C++ exception of the host, with the way there
		const auto* r = e->ExceptionRecord;
		if (r->ExceptionCode != 0xE06D7363 || r->NumberParameters < 4 || r->ExceptionInformation[2] == 0) return EXCEPTION_CONTINUE_SEARCH;
		const auto base = r->ExceptionInformation[3]; const auto at = [base](std::int32_t rva) { return reinterpret_cast<const std::int32_t*>(base + std::uint32_t(rva)); };
		const auto* types = at(reinterpret_cast<const std::int32_t*>(r->ExceptionInformation[2])[3]); const char* name = reinterpret_cast<const char*>(at(at(types[1])[1])) + 16;
		std::fprintf(stderr, "LB_HOST_THROW %s \"%s\"", name, std::strstr(name, "@std@@") ? reinterpret_cast<const std::exception*>(r->ExceptionInformation[1])->what() : "");
		void* frames[40]; const int n = CaptureStackBackTrace(0, 40, frames, nullptr);
		for (int i = 0; i < n; ++i) std::fprintf(stderr, " < +0x%llx", static_cast<unsigned long long>(reinterpret_cast<std::uintptr_t>(frames[i]) - reinterpret_cast<std::uintptr_t>(GetModuleHandleW(nullptr))));
		std::fprintf(stderr, "\n"); std::fflush(stderr);
		return EXCEPTION_CONTINUE_SEARCH;
	});
	{
		// R540: Windows 11 runs a program whose windows are covered on its efficiency cores and gives it coarse timers. A project that plays
		// behind another window needs the full speed, and so does the thread that draws.
		struct { ULONG version, control, state; } process{1, 1u | 4u /* speed, timer resolution */, 0}, thread{1, 1u, 0};
		const auto setProcess = [&] { return SetProcessInformation(GetCurrentProcess(), static_cast<PROCESS_INFORMATION_CLASS>(4) /* ProcessPowerThrottling */, &process, sizeof process); };
		if (!setProcess()) { process.control = 1u; setProcess(); } // (older Windows: the speed alone)
		SetThreadInformation(GetCurrentThread(), static_cast<THREAD_INFORMATION_CLASS>(3) /* ThreadPowerThrottling */, &thread, sizeof thread);
	}
	g_main_pthread = darling_windows_pthread_self();
	g_argc = static_cast<int>(store.size());
	g_argv = pointers.data();
}
LB_SYSV inline int* NSGetArgc() { return &g_argc; }
LB_SYSV inline char*** NSGetArgv() { return &g_argv; }

// ---------------------------------------------------------------- mach-o arch
struct NXArchInfo { const char* name; std::int32_t cputype; std::int32_t cpusubtype; int byteorder; const char* description; };
struct FatArch { std::int32_t cputype; std::int32_t cpusubtype; std::uint32_t offset; std::uint32_t size; std::uint32_t align; };
LB_SYSV inline const NXArchInfo* NXGetLocalArchInfo()
{
	static const NXArchInfo info{"x86_64", 0x01000007, 3, 1 /* NX_LittleEndian */, "Intel x86-64"};
	return &info;
}
LB_SYSV inline const FatArch* NXFindBestFatArch(std::int32_t cputype, std::int32_t, const FatArch* archs, std::uint32_t count)
{
	for (std::uint32_t i = 0; i < count; ++i)
		if (archs[i].cputype == cputype) return &archs[i];
	return nullptr;
}

// ---------------------------------------------------------------- OSAtomic
LB_SYSV inline std::int64_t OSAtomicAdd64(std::int64_t amount, volatile std::int64_t* value)
{
	return InterlockedAdd64(reinterpret_cast<volatile LONG64*>(value), amount);
}
LB_SYSV inline bool OSAtomicCAS32(std::int32_t old_value, std::int32_t new_value, volatile std::int32_t* value)
{
	return InterlockedCompareExchange(reinterpret_cast<volatile LONG*>(value), new_value, old_value) == old_value;
}
LB_SYSV inline bool OSAtomicCASPtr(void* old_value, void* new_value, void* volatile* value)
{
	return InterlockedCompareExchangePointer(value, new_value, old_value) == old_value;
}
LB_SYSV inline void OSMemoryBarrier() { MemoryBarrier(); }

// ---------------------------------------------------------------- os_unfair_lock
// Owner word: 0 = unlocked, otherwise thread id * 2, plus 1 while nobody waits (as Darwin's "no waiters" bit); waiters use
// WaitOnAddress. An unlock wakes only when the bit is gone, so an uncontended pair is two atomic operations.
LB_SYSV inline void UnfairLock(std::uint32_t* lock)
{
	auto word = std::atomic_ref<std::uint32_t>(*lock);
	const std::uint32_t self = (GetCurrentThreadId() << 1) | 1;
	std::uint32_t expected = 0;
	if (word.compare_exchange_strong(expected, self, std::memory_order_acquire, std::memory_order_relaxed)) return;
	if ((expected | 1) == self) { std::fprintf(stderr, "LB_OS_UNFAIR_LOCK recursive lock\n"); std::abort(); }
	for (int spin = 0; spin < 64; ++spin) {
		expected = 0;
		if (word.load(std::memory_order_relaxed) == 0 &&
			word.compare_exchange_strong(expected, self, std::memory_order_acquire, std::memory_order_relaxed)) return;
		YieldProcessor();
	}
	for (;;) {
		// Taken without the bit: the thread that wakes up does not know whether others still sleep.
		expected = 0;
		if (word.compare_exchange_strong(expected, self & ~1u, std::memory_order_acquire, std::memory_order_relaxed)) return;
		std::uint32_t waited = expected & ~1u;
		if (expected == waited || word.compare_exchange_strong(expected, waited, std::memory_order_relaxed))
			WaitOnAddress(lock, &waited, sizeof(waited), INFINITE);
	}
}
LB_SYSV inline bool UnfairTrylock(std::uint32_t* lock)
{
	std::uint32_t expected = 0;
	return std::atomic_ref<std::uint32_t>(*lock).compare_exchange_strong(expected,
		(GetCurrentThreadId() << 1) | 1, std::memory_order_acquire);
}
LB_SYSV inline void UnfairUnlock(std::uint32_t* lock)
{
	if ((std::atomic_ref<std::uint32_t>(*lock).exchange(0, std::memory_order_release) & 1) == 0) WakeByAddressSingle(lock);
}
LB_SYSV inline void UnfairAssertOwner(const std::uint32_t*) {}

// ---------------------------------------------------------------- libc helpers
LB_SYSV inline int CheckFdSetOverflow(int fd, const void*, int unlimited) { return fd >= 0 && (unlimited || fd < 1024); }
LB_SYSV inline double Exp10(double x) { return std::pow(10.0, x); }
LB_SYSV inline double Ceil(double x) { return std::ceil(x); }
LB_SYSV inline double Floor(double x) { return std::floor(x); }
LB_SYSV inline double Fmod(double x, double y) { return std::fmod(x, y); }
LB_SYSV inline double Modf(double x, double* ip) { return std::modf(x, ip); }
LB_SYSV inline double Scalbn(double x, int n) { return std::scalbn(x, n); }
LB_SYSV inline long long Atol(const char* s) { return s ? std::strtoll(s, nullptr, 10) : 0; }
LB_SYSV inline int Flsl(long long v)
{
	if (v == 0) return 0;
	unsigned long index = 0;
	_BitScanReverse64(&index, static_cast<unsigned long long>(v));
	return static_cast<int>(index) + 1;
}
LB_SYSV inline int Tolower(int c) { return (c >= 'A' && c <= 'Z') ? c + 32 : c; }
LB_SYSV inline int Toupper(int c) { return (c >= 'a' && c <= 'z') ? c - 32 : c; }

// Darwin _CTYPE_* bits for __maskrune (ASCII; other code points: none).
inline unsigned long RuneType(int c)
{
	enum : unsigned long { A = 0x100, C = 0x200, D = 0x400, G = 0x800, L = 0x1000, P = 0x2000, S = 0x4000,
		U = 0x8000, X = 0x10000, B = 0x20000, R = 0x40000 };
	if (c < 0 || c > 127) return 0;
	unsigned long t = 0;
	if (c < 32 || c == 127) t |= C;
	if (c == ' ' || (c >= 9 && c <= 13)) t |= S;
	if (c == ' ' || c == '\t') t |= B;
	if (c >= '0' && c <= '9') t |= D | X | G | R;
	if ((c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) t |= X;
	if (c >= 'a' && c <= 'z') t |= L | A | G | R;
	if (c >= 'A' && c <= 'Z') t |= U | A | G | R;
	if (c > 32 && c < 127 && !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) t |= P | G | R;
	if (c == ' ') t |= R;
	return t;
}
LB_SYSV inline unsigned long Maskrune(int c, unsigned long mask) { return RuneType(c) & mask; }

// Set by the host once the guest stack dumper is available (as for deferred symbols).
inline void (*g_chk_dump_guest_stack)(const std::uint64_t* sp, std::size_t words, std::uintptr_t pc) = nullptr;
[[noreturn]] inline void ChkFail(const char* what)
{
	std::fprintf(stderr, "LB_FORTIFY %s buffer overflow detected\n", what);
	if (g_chk_dump_guest_stack != nullptr)
		g_chk_dump_guest_stack(static_cast<const std::uint64_t*>(__builtin_frame_address(0)), 512, 0);
	std::fflush(stderr);
	std::abort();
}
LB_SYSV inline void* MemcpyChk(void* d, const void* s, std::size_t n, std::size_t dlen) { if (n > dlen) ChkFail("memcpy"); return std::memcpy(d, s, n); }
LB_SYSV inline void* MemmoveChk(void* d, const void* s, std::size_t n, std::size_t dlen) { if (n > dlen) ChkFail("memmove"); return std::memmove(d, s, n); }
LB_SYSV inline std::size_t StrlcatChk(char* d, const char* s, std::size_t n, std::size_t dlen)
{
	if (n > dlen) ChkFail("strlcat");
	const std::size_t dl = strnlen(d, n), sl = std::strlen(s);
	if (dl == n) return n + sl;
	const std::size_t copy = sl < n - dl - 1 ? sl : n - dl - 1;
	std::memcpy(d + dl, s, copy);
	d[dl + copy] = 0;
	return dl + sl;
}

using CompareFn = LB_SYSV int (*)(const void*, const void*);
LB_SYSV inline void* Bsearch(const void* key, const void* base, std::size_t count, std::size_t size, CompareFn compare)
{
	const auto* lo = static_cast<const char*>(base);
	while (count > 0) {
		const char* mid = lo + (count / 2) * size;
		const int r = compare(key, mid);
		if (r == 0) return const_cast<char*>(mid);
		if (r > 0) { lo = mid + size; count = count - count / 2 - 1; }
		else count /= 2;
	}
	return nullptr;
}

// stdio: guest FILE* are host CRT FILE* (see darling_windows_stdoutp).
LB_SYSV inline std::size_t Fwrite(const void* p, std::size_t size, std::size_t n, FILE* f) { return f ? std::fwrite(p, size, n, f) : 0; }
LB_SYSV inline int Fflush(FILE* f) { return std::fflush(f); }

// locale-taking variants: the C locale is the only one guests get here.
LB_SYSV inline int StrncasecmpL(const char* a, const char* b, std::size_t n, void*) { return _strnicmp(a, b, n); }
LB_SYSV inline double StrtodL(const char* s, char** end, void*) { return std::strtod(s, end); }
LB_SYSV inline long long StrtolL(const char* s, char** end, int base, void*) { return std::strtoll(s, end, base); }
LB_SYSV inline unsigned long long StrtoulL(const char* s, char** end, int base, void*) { return std::strtoull(s, end, base); }

// ---------------------------------------------------------------- time
struct DarwinTm { int tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst; long long tm_gmtoff; char* tm_zone; };
LB_SYSV inline long long Time(long long* out) { const long long t = _time64(nullptr); if (out) *out = t; return t; }
LB_SYSV inline void Tzset() { _tzset(); }
LB_SYSV inline DarwinTm* LocaltimeR(const long long* t, DarwinTm* out)
{
	if (t == nullptr || out == nullptr) return nullptr;
	struct tm host{};
	const __time64_t value = *t;
	if (_localtime64_s(&host, &value) != 0) return nullptr;
	out->tm_sec = host.tm_sec; out->tm_min = host.tm_min; out->tm_hour = host.tm_hour;
	out->tm_mday = host.tm_mday; out->tm_mon = host.tm_mon; out->tm_year = host.tm_year;
	out->tm_wday = host.tm_wday; out->tm_yday = host.tm_yday; out->tm_isdst = host.tm_isdst;
	long bias = 0; _get_timezone(&bias);
	long dst = 0; if (host.tm_isdst > 0) _get_dstbias(&dst);
	out->tm_gmtoff = -(static_cast<long long>(bias) + dst);
	static char zone[2][16] = {"STD", "DST"};
	out->tm_zone = zone[host.tm_isdst > 0 ? 1 : 0];
	return out;
}

// ---------------------------------------------------------------- users
struct DarwinPasswd { char* pw_name; char* pw_passwd; std::uint32_t pw_uid; std::uint32_t pw_gid; long long pw_change;
	char* pw_class; char* pw_gecos; char* pw_dir; char* pw_shell; long long pw_expire; };
inline DarwinPasswd* CurrentPasswd()
{
	static DarwinPasswd pw{};
	static std::string name, dir;
	static std::once_flag once;
	std::call_once(once, [] {
		const char* user = darling_windows_getenv("USER");
		char buffer[256]; DWORD size = sizeof(buffer);
		name = (user && *user) ? user : (GetUserNameA(buffer, &size) ? buffer : "user");
		const char* home = darling_windows_getenv("HOME");
		dir = (home && *home) ? home : ("/Users/" + name);
		static char empty[] = "", shell[] = "/bin/zsh", star[] = "*";
		pw.pw_name = name.data(); pw.pw_passwd = star; pw.pw_uid = darling_windows_getuid() > 0 ? static_cast<std::uint32_t>(darling_windows_getuid()) : 501u; pw.pw_gid = 20;
		pw.pw_class = empty; pw.pw_gecos = name.data(); pw.pw_dir = dir.data(); pw.pw_shell = shell;
	});
	return &pw;
}
LB_SYSV inline DarwinPasswd* Getpwuid(std::uint32_t uid) { auto* p = CurrentPasswd(); return uid == p->pw_uid || uid == 0 || uid == 501 ? p : nullptr; }
LB_SYSV inline DarwinPasswd* Getpwnam(const char* n) { auto* p = CurrentPasswd(); return n && std::strcmp(n, p->pw_name) == 0 ? p : nullptr; }
LB_SYSV inline int GetpwuidR(std::uint32_t uid, DarwinPasswd* out, char* buffer, std::size_t size, DarwinPasswd** result)
{
	*result = nullptr;
	DarwinPasswd* p = Getpwuid(uid);
	if (p == nullptr) return 0;
	const char* fields[] = {p->pw_name, p->pw_passwd, p->pw_class, p->pw_gecos, p->pw_dir, p->pw_shell};
	std::size_t need = 0;
	for (auto* f : fields) need += std::strlen(f) + 1;
	if (need > size) return 34; // ERANGE
	*out = *p;
	char* cursor = buffer;
	char** targets[] = {&out->pw_name, &out->pw_passwd, &out->pw_class, &out->pw_gecos, &out->pw_dir, &out->pw_shell};
	for (int i = 0; i < 6; ++i) { const std::size_t l = std::strlen(fields[i]) + 1; std::memcpy(cursor, fields[i], l); *targets[i] = cursor; cursor += l; }
	*result = out;
	return 0;
}
LB_SYSV inline int PthreadGetugidNp(std::uint32_t* uid, std::uint32_t* gid) { if (uid) *uid = 501; if (gid) *gid = 20; return 0; }
LB_SYSV inline int Gethostuuid(unsigned char* uuid, const void*)
{
	char name[MAX_COMPUTERNAME_LENGTH + 1] = {}; DWORD size = sizeof(name);
	GetComputerNameA(name, &size);
	std::uint64_t h1 = 1469598103934665603ull, h2 = 0x9e3779b97f4a7c15ull;
	for (DWORD i = 0; i < size; ++i) { h1 = (h1 ^ static_cast<unsigned char>(name[i])) * 1099511628211ull; h2 = (h2 ^ h1) * 0x100000001b3ull; }
	std::memcpy(uuid, &h1, 8); std::memcpy(uuid + 8, &h2, 8);
	return 0;
}

// ---------------------------------------------------------------- directories
struct DarwinDirent64 { std::uint64_t d_ino; std::uint64_t d_seekoff; std::uint16_t d_reclen; std::uint16_t d_namlen; std::uint8_t d_type; char d_name[1024]; };
struct Dir { HANDLE find = INVALID_HANDLE_VALUE; bool first = true; bool done = false; WIN32_FIND_DATAW data{}; DarwinDirent64 entry{}; std::uint64_t index = 0;
	// fdopendir takes ownership only after validation. Enumerate the same
	// kernel handle so renames cannot redirect the directory stream.
	int fd = -1;
	HANDLE directory = INVALID_HANDLE_VALUE;
	std::vector<std::uint64_t> batch;
	DWORD next = 0;
	bool restart = false;  // R540: rewinddir
	std::wstring pattern;
	std::wstring drives;   // R565: /Volumes holds the drives of Windows, by their letters
	std::size_t drive = 0;
};
// The letters of the drives that can be read now.
inline std::wstring WindowsDrives()
{
	std::wstring letters;
	DWORD before = 0; SetThreadErrorMode(SEM_FAILCRITICALERRORS, &before); // (no "insert a disk")
	const DWORD drives = GetLogicalDrives();
	for (int i = 0; i < 26; ++i) {
		if (!(drives >> i & 1)) continue;
		const wchar_t root[] = {static_cast<wchar_t>(L'A' + i), L':', L'\\', 0};
		const UINT kind = GetDriveTypeW(root);
		if (kind != DRIVE_FIXED && kind != DRIVE_REMOVABLE && kind != DRIVE_REMOTE && kind != DRIVE_CDROM) continue;
		if (kind != DRIVE_REMOTE && !GetVolumeInformationW(root, nullptr, 0, nullptr, nullptr, nullptr, nullptr, 0)) continue; // no medium
		letters += root[0];
	}
	SetThreadErrorMode(before, nullptr);
	return letters;
}
inline bool IsVolumesFolder(const BY_HANDLE_FILE_INFORMATION& info)
{
	static const BY_HANDLE_FILE_INFORMATION volumes = [] {
		BY_HANDLE_FILE_INFORMATION found{};
		wchar_t native[32768];
		if (!lb_cf_translate_path("/Volumes", native, 32760)) return found;
		const HANDLE folder = CreateFileW(native, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
		if (folder != INVALID_HANDLE_VALUE) { GetFileInformationByHandle(folder, &found); CloseHandle(folder); }
		return found;
	}();
	return (volumes.nFileIndexLow || volumes.nFileIndexHigh) && volumes.dwVolumeSerialNumber == info.dwVolumeSerialNumber &&
		volumes.nFileIndexLow == info.nFileIndexLow && volumes.nFileIndexHigh == info.nFileIndexHigh;
}
LB_SYSV inline Dir* Fdopendir(int fd)
{
	HANDLE handle;
	try { handle = global_syscalls.MappingHandle(fd); }
	catch (...) { SetErrno(9); return nullptr; }
	BY_HANDLE_FILE_INFORMATION info{};
	if (!GetFileInformationByHandle(handle,&info)) { SetErrno(9); return nullptr; }
	if (!(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) { SetErrno(20); return nullptr; }
	Dir *dir = new (std::nothrow) Dir();
	if (!dir) { SetErrno(12); return nullptr; }
	try { dir->batch.resize(2048); }
	catch (...) { delete dir; SetErrno(12); return nullptr; }
	dir->fd = fd;
	dir->directory = handle;
	if (IsVolumesFolder(info)) dir->drives = WindowsDrives();
	if (std::getenv("LB_TRACE_DIR")) std::fprintf(stderr,"LB_DIR fdopendir fd=%d\n",fd);
	return dir;
}
LB_SYSV inline Dir* Opendir(const char* path)
{
	wchar_t native[32768];
	if (path == nullptr || !lb_cf_translate_path(path, native, 32760)) { SetErrno(2); return nullptr; }
	std::wstring pattern = native;
	if (!pattern.empty() && pattern.back() != L'\\' && pattern.back() != L'/') pattern += L'\\';
	pattern += L'*';
	auto* dir = new Dir();
	dir->find = FindFirstFileW(pattern.c_str(), &dir->data);
	if (dir->find == INVALID_HANDLE_VALUE) {
		const DWORD e = GetLastError();
		delete dir;
		SetErrno(e == ERROR_ACCESS_DENIED ? 13 : (e == ERROR_DIRECTORY ? 20 : 2));
		return nullptr;
	}
	dir->pattern = std::move(pattern);
	std::string_view name(path);
	while (name.size() > 1 && name.back() == '/') name.remove_suffix(1);
	if (name == "/Volumes") dir->drives = WindowsDrives();
	return dir;
}
// R540: from the start again, with what the directory holds now
LB_SYSV inline void Rewinddir(Dir* dir)
{
	if (dir == nullptr) return;
	dir->index = 0; dir->done = false; dir->drive = 0;
	if (dir->fd >= 0) { dir->next = 0; dir->restart = true; return; }
	if (dir->find != INVALID_HANDLE_VALUE) FindClose(dir->find);
	dir->find = FindFirstFileW(dir->pattern.c_str(), &dir->data);
	dir->first = true; dir->done = dir->find == INVALID_HANDLE_VALUE;
}
LB_SYSV inline DarwinDirent64* Readdir(Dir* dir)
{
	if (dir == nullptr) return nullptr;
	auto& e = dir->entry;
	if (dir->drive < dir->drives.size()) {
		e.d_name[0] = static_cast<char>(dir->drives[dir->drive++]); e.d_name[1] = 0;
		e.d_namlen = 1; e.d_ino = ++dir->index; e.d_seekoff = dir->index; e.d_reclen = sizeof(DarwinDirent64); e.d_type = 4 /* DT_DIR */;
		return &e;
	}
	if (dir->done) return nullptr;
	std::wstring name;
	DWORD attributes;
	if (dir->fd >= 0) {
		if (!dir->next && !GetFileInformationByHandleEx(dir->directory,std::exchange(dir->restart,false) ? FileIdBothDirectoryRestartInfo : FileIdBothDirectoryInfo,
				dir->batch.data(),static_cast<DWORD>(dir->batch.size()*sizeof(std::uint64_t)))) {
			const auto error = GetLastError();
			dir->done = true;
			if (error != ERROR_NO_MORE_FILES) SetErrno(error == ERROR_ACCESS_DENIED ? 13 : 5);
			return nullptr;
		}
		auto* item = reinterpret_cast<const FILE_ID_BOTH_DIR_INFO*>(
			reinterpret_cast<const char*>(dir->batch.data())+dir->next);
		name.assign(item->FileName,item->FileNameLength/sizeof(wchar_t));
		attributes = item->FileAttributes;
		dir->next = item->NextEntryOffset ? dir->next+item->NextEntryOffset : 0;
	} else {
		if (!dir->first && !FindNextFileW(dir->find, &dir->data)) { dir->done = true; return nullptr; }
		dir->first = false;
		name = dir->data.cFileName;
		attributes = dir->data.dwFileAttributes;
	}
	lb_pathchars::ToGuest(name);
	const int n = WideCharToMultiByte(CP_UTF8, 0, name.c_str(), -1, e.d_name, sizeof(e.d_name), nullptr, nullptr);
	e.d_namlen = static_cast<std::uint16_t>(n > 0 ? n - 1 : 0);
	e.d_ino = ++dir->index;
	e.d_seekoff = dir->index;
	e.d_reclen = sizeof(DarwinDirent64);
	e.d_type = (attributes & FILE_ATTRIBUTE_DIRECTORY) ? 4 /* DT_DIR */ :
		((attributes & FILE_ATTRIBUTE_REPARSE_POINT) ? 10 /* DT_LNK */ : 8 /* DT_REG */);
	return &e;
}
LB_SYSV inline int ReaddirR(Dir* dir, DarwinDirent64* entry, DarwinDirent64** result)
{
	DarwinDirent64* e = Readdir(dir);
	if (e == nullptr) { *result = nullptr; return 0; }
	*entry = *e; *result = entry;
	return 0;
}
LB_SYSV inline int Closedir(Dir* dir)
{
	if (dir == nullptr) { SetErrno(9); return -1; }
	if (dir->find != INVALID_HANDLE_VALUE) FindClose(dir->find);
	const int fd = dir->fd;
	delete dir;
	return fd >= 0 ? darling_windows_close(fd) : 0;
}

// ---------------------------------------------------------------- misc
LB_SYSV inline int Chown(const char*, std::uint32_t, std::uint32_t) { return 0; }
LB_SYSV inline std::size_t MallocGoodSize(std::size_t n) { return n <= 16 ? 16 : (n + 15) & ~static_cast<std::size_t>(15); }
LB_SYSV inline int Zero() { return 0; }
LB_SYSV inline int One() { return 1; }
LB_SYSV inline unsigned QosClassMain() { return 0x21; /* QOS_CLASS_USER_INTERACTIVE */ }
LB_SYSV inline int VmPurgableControl(std::uint32_t, std::uintptr_t, int, int* state) { if (state) *state = 0; return 0; }
// Standard directories (NSSearchPathForDirectoriesInDomains, sysdir_*): the table of macOS's Libc
// (NSSystemDirectories), enumerated user, local, network, system. A user path starts with "~" (PATH_HOME), which
// Foundation replaces with the home directory. The state is opaque to callers: directory in bits 0-7, domain mask in
// bits 8-23, index of the next path plus one in bits 24-31. Both entry points used to report no directories at all,
// so Logic's folders ("~/Music/Audio Music Apps", Application Support, Caches) came out relative to the working
// directory.
struct SearchPathEntry { unsigned directory; unsigned domain; const char* path; };
inline const SearchPathEntry kSearchPaths[] = {
	{1, 1, "~/Applications"}, {1, 2, "/Applications"}, {1, 4, "/Network/Applications"}, {1, 8, "/System/Applications"},
	{2, 1, "~/Applications/Demos"}, {2, 2, "/Applications/Demos"}, {2, 4, "/Network/Applications/Demos"},
	{3, 2, "/Developer/Applications"}, {3, 4, "/Network/Developer/Applications"},
	{4, 1, "~/Applications/Utilities"}, {4, 2, "/Applications/Utilities"}, {4, 4, "/Network/Applications/Utilities"}, {4, 8, "/System/Applications/Utilities"},
	{5, 1, "~/Library"}, {5, 2, "/Library"}, {5, 4, "/Network/Library"}, {5, 8, "/System/Library"},
	{6, 2, "/Developer"}, {6, 4, "/Network/Developer"},
	{7, 2, "/Users"}, {7, 4, "/Network/Users"},
	{8, 1, "~/Library/Documentation"}, {8, 2, "/Library/Documentation"}, {8, 4, "/Network/Library/Documentation"}, {8, 8, "/System/Library/Documentation"},
	{9, 1, "~/Documents"},
	{10, 8, "/System/Library/CoreServices"},
	{11, 1, "~/Library/Autosave Information"},
	{12, 1, "~/Desktop"},
	{13, 1, "~/Library/Caches"}, {13, 2, "/Library/Caches"}, {13, 8, "/System/Library/Caches"},
	{14, 1, "~/Library/Application Support"}, {14, 2, "/Library/Application Support"}, {14, 4, "/Network/Library/Application Support"},
	{15, 1, "~/Downloads"},
	{16, 1, "~/Library/Input Methods"}, {16, 2, "/Library/Input Methods"}, {16, 4, "/Network/Library/Input Methods"}, {16, 8, "/System/Library/Input Methods"},
	{17, 1, "~/Movies"}, {18, 1, "~/Music"}, {19, 1, "~/Pictures"},
	{20, 2, "/Library/Printers/PPDs"}, {20, 4, "/Network/Library/Printers/PPDs"}, {20, 8, "/System/Library/Printers/PPDs"},
	{21, 1, "~/Public"},
	{22, 1, "~/Library/PreferencePanes"}, {22, 2, "/Library/PreferencePanes"}, {22, 8, "/System/Library/PreferencePanes"},
};
// The paths of a directory in enumeration order: by domain (user, local, network, system), and for the "all"
// directories (100 applications, 101 libraries) the member directories within each domain.
inline unsigned SearchPathCollect(unsigned directory, unsigned mask, const char** out, unsigned capacity)
{
	static const unsigned allApplications[] = {1, 4, 3, 2}, allLibraries[] = {5, 6};
	const unsigned* members = &directory; unsigned memberCount = 1;
	if (directory == 100) { members = allApplications; memberCount = 4; }
	if (directory == 101) { members = allLibraries; memberCount = 2; }
	unsigned count = 0;
	for (unsigned domain = 1; domain <= 8; domain <<= 1) {
		if ((mask & domain) == 0) continue;
		for (unsigned m = 0; m < memberCount; m++)
			for (const auto& e : kSearchPaths)
				if (e.directory == members[m] && e.domain == domain && count < capacity) out[count++] = e.path;
	}
	return count;
}
LB_SYSV inline unsigned SysdirStart(unsigned long directory, unsigned long mask)
{
	if (directory > 0xff) return 0;
	return static_cast<unsigned>(directory & 0xff) | static_cast<unsigned>((mask & 0xffff) << 8) | (1u << 24);
}
LB_SYSV inline unsigned SysdirNext(unsigned state, char* path)
{
	if (state == 0 || path == nullptr) return 0;
	const unsigned directory = state & 0xff, mask = (state >> 8) & 0xffff, next = (state >> 24) - 1;
	const char* paths[64];
	const unsigned count = SearchPathCollect(directory, mask, paths, 64);
	if (next >= count || next >= 0xfe) return 0;
	std::strcpy(path, paths[next]);
	return (state & 0x00ffffffu) | ((next + 2) << 24);
}

// posix_spawn_file_actions_t is a pointer-sized handle; actions are not recorded.
LB_SYSV inline int SpawnActionsInit(void** actions) { if (actions) *actions = nullptr; return 0; }
LB_SYSV inline int SpawnActionsAny() { return 0; }

LB_SYSV inline int Pipe2(int fds[2], int flags)
{
	const int r = darling_windows_pipe2(fds, flags);
	if (lb_dispatch::Trace()) std::fprintf(stderr, "LB_PIPE2 flags=0x%x r=%d fds=%d,%d\n", flags, r, r == 0 ? fds[0] : -1, r == 0 ? fds[1] : -1);
	return r;
}
struct DarwinTimespec { long long tv_sec; long long tv_nsec; };
LB_SYSV inline int Ppoll(darling::windows_host::darling_pollfd* fds, unsigned nfds, const DarwinTimespec* timeout, const void*)
{
	int ms = -1;
	if (timeout != nullptr) {
		const long long total = timeout->tv_sec * 1000 + (timeout->tv_nsec + 999999) / 1000000;
		ms = total > 0x7fffffff ? 0x7fffffff : static_cast<int>(total);
	}
	return darling_windows_poll(fds, nfds, ms);
}
LB_SYSV inline long long RecvSend(int, void*, std::size_t, int) { SetErrno(45 /* ENOTSUP */); return -1; }

// ---------------------------------------------------------------- mach-o getsect
struct Seg64 { std::uint32_t cmd, cmdsize; char segname[16]; std::uint64_t vmaddr, vmsize, fileoff, filesize;
	std::int32_t maxprot, initprot; std::uint32_t nsects, flags; };
struct Sect64 { char sectname[16]; char segname[16]; std::uint64_t addr, size; std::uint32_t offset, align, reloff, nreloc, flags, r1, r2, r3; };
inline const Seg64* FindSegment(const void* mh, const char* segname)
{
	if (mh == nullptr || segname == nullptr) return nullptr;
	const auto* base = static_cast<const std::uint8_t*>(mh);
	std::uint32_t ncmds = 0; std::memcpy(&ncmds, base + 16, 4);
	const std::uint8_t* cmd = base + 32;
	for (std::uint32_t i = 0; i < ncmds; ++i) {
		std::uint32_t type = 0, size = 0; std::memcpy(&type, cmd, 4); std::memcpy(&size, cmd + 4, 4);
		if (type == 0x19 /* LC_SEGMENT_64 */) {
			const auto* seg = reinterpret_cast<const Seg64*>(cmd);
			if (std::strncmp(seg->segname, segname, 16) == 0) return seg;
		}
		if (size == 0) break;
		cmd += size;
	}
	return nullptr;
}
// Section records are returned unslid, as Darwin does.
LB_SYSV inline const Sect64* GetSectByNameFromHeader64(const void* mh, const char* segname, const char* sectname)
{
	const Seg64* seg = FindSegment(mh, segname);
	if (seg == nullptr || sectname == nullptr) return nullptr;
	const auto* sect = reinterpret_cast<const Sect64*>(seg + 1);
	for (std::uint32_t i = 0; i < seg->nsects; ++i)
		if (std::strncmp(sect[i].sectname, sectname, 16) == 0) return &sect[i];
	return nullptr;
}
LB_SYSV inline const Seg64* GetSegByName(const char* segname)
{
	return FindSegment(darling_windows_dyld_image_count() > 0 ? darling_windows_dyld_get_image_header(0) : nullptr, segname);
}

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("NSGetArgc", NSGetArgc), LB_E("NSGetArgv", NSGetArgv),
		LB_E("NXGetLocalArchInfo", NXGetLocalArchInfo), LB_E("NXFindBestFatArch", NXFindBestFatArch),
		LB_E("OSAtomicAdd64", OSAtomicAdd64), LB_E("OSAtomicAdd64Barrier", OSAtomicAdd64),
		LB_E("OSAtomicCompareAndSwap32Barrier", OSAtomicCAS32), LB_E("OSAtomicCompareAndSwap32", OSAtomicCAS32),
		LB_E("OSAtomicCompareAndSwapPtrBarrier", OSAtomicCASPtr), LB_E("OSAtomicCompareAndSwapPtr", OSAtomicCASPtr),
		LB_E("OSMemoryBarrier", OSMemoryBarrier),
		LB_E("os_unfair_lock_lock", UnfairLock), LB_E("os_unfair_lock_trylock", UnfairTrylock),
		LB_E("os_unfair_lock_unlock", UnfairUnlock), LB_E("os_unfair_lock_assert_owner", UnfairAssertOwner),
		LB_E("os_unfair_lock_assert_not_owner", UnfairAssertOwner),
		LB_E("darwin_check_fd_set_overflow", CheckFdSetOverflow),
		LB_E("exp10", Exp10), LB_E("ceil", Ceil), LB_E("floor", Floor), LB_E("fmod", Fmod), LB_E("modf", Modf),
		LB_E("scalbn", Scalbn), LB_E("atol", Atol), LB_E("flsl", Flsl), LB_E("tolower", Tolower), LB_E("toupper", Toupper),
		LB_E("maskrune", Maskrune), LB_E("memcpy_chk", MemcpyChk), LB_E("memmove_chk", MemmoveChk),
		LB_E("strlcat_chk", StrlcatChk), LB_E("bsearch", Bsearch), LB_E("fwrite", Fwrite), LB_E("fflush", Fflush),
		LB_E("strncasecmp_l", StrncasecmpL), LB_E("strtod_l", StrtodL), LB_E("strtol_l", StrtolL),
		LB_E("strtoll_l", StrtolL), LB_E("strtoul_l", StrtoulL), LB_E("strtoull_l", StrtoulL),
		LB_E("time", Time), LB_E("tzset", Tzset), LB_E("localtime_r", LocaltimeR),
		LB_E("getpwuid", Getpwuid), LB_E("getpwnam", Getpwnam), LB_E("getpwuid_r", GetpwuidR),
		LB_E("pthread_getugid_np", PthreadGetugidNp), LB_E("gethostuuid", Gethostuuid),
		LB_E("opendir$INODE64", Opendir), LB_E("opendir", Opendir), LB_E("readdir$INODE64", Readdir),
		LB_E("readdir", Readdir), LB_E("readdir_r$INODE64", ReaddirR), LB_E("closedir", Closedir),
		LB_E("chown", Chown), LB_E("malloc_good_size", MallocGoodSize),
		LB_E("malloc_zone_malloc", lb_objc4::ZoneMalloc), LB_E("malloc_zone_calloc", lb_objc4::ZoneCalloc),
		LB_E("malloc_zone_realloc", lb_objc4::ZoneRealloc), LB_E("malloc_zone_free", lb_objc4::ZoneFree),
		LB_E("pthread_atfork", Zero), LB_E("pthread_attr_set_qos_class_np", Zero), LB_E("pthread_is_threaded_np", One),
		LB_E("qos_class_main", QosClassMain), LB_E("vm_purgable_control", VmPurgableControl),
		LB_E("sysdir_start_search_path_enumeration", SysdirStart), LB_E("sysdir_get_next_search_path_enumeration", SysdirNext), LB_E("NSStartSearchPathEnumeration", SysdirStart), LB_E("NSGetNextSearchPathEnumeration", SysdirNext),
		LB_E("posix_spawn_file_actions_init", SpawnActionsInit), LB_E("posix_spawn_file_actions_destroy", SpawnActionsAny),
		LB_E("posix_spawn_file_actions_addclose", SpawnActionsAny), LB_E("posix_spawn_file_actions_adddup2", SpawnActionsAny),
		LB_E("posix_spawn_file_actions_addchdir_np", SpawnActionsAny),
		LB_E("pipe2", Pipe2), LB_E("ppoll", Ppoll), LB_E("recv", RecvSend), LB_E("send", RecvSend),
		LB_E("sprintf_chk", lb_cf_sprintf_chk), LB_E("snprintf_l", lb_cf_snprintf_l),
		LB_E("fprintf_l", lb_cf_fprintf_l), LB_E("sscanf", lb_cf_sscanf),
		LB_E("fscanf", lb_cf_fscanf), LB_E("vfscanf", lb_cf_vfscanf),
		LB_E("vsnprintf_l", lb_cf_vsnprintf_l),
		LB_E("getsectbynamefromheader_64", GetSectByNameFromHeader64), LB_E("getsegbyname", GetSegByName), LB_E("vsscanf", lb_cf_vsscanf),
	};
#undef LB_E
	for (const auto& entry : entries)
		if (std::strcmp(n, entry.name) == 0) return entry.address;
	if (std::strcmp(n, "select$1050") == 0 || std::strcmp(n, "select$DARWIN_EXTSN") == 0) return darling_windows_host_symbol("_select");
	if (std::strcmp(n, "pthread_main_thread_np") == 0) return reinterpret_cast<std::uintptr_t>(&PthreadMainThreadNp);
	if (std::strcmp(n, "snprintf_chk") == 0) return reinterpret_cast<std::uintptr_t>(&lb_cf_snprintf_chk);
	return 0;
}

#undef LB_SYSV
} // namespace lb_cf

extern "C" LB_CF_SYSV int lb_cf_vsnprintf_chk(char* s, std::size_t maxlen, int, std::size_t slen, const char* fmt, void* ap)
{
	if (maxlen > slen) lb_cf::ChkFail("snprintf");
	const std::string text = lb_abi::Format(fmt, static_cast<lb_abi::SysvVaList*>(ap));
	if (maxlen > 0) {
		const std::size_t n = text.size() < maxlen - 1 ? text.size() : maxlen - 1;
		std::memcpy(s, text.data(), n);
		s[n] = 0;
	}
	return static_cast<int>(text.size());
}
extern "C" LB_CF_SYSV int lb_cf_vsprintf_chk(char* s, int, std::size_t slen, const char* fmt, void* ap)
{
	const std::string text = lb_abi::Format(fmt, static_cast<lb_abi::SysvVaList*>(ap));
	if (text.size() + 1 > slen) lb_cf::ChkFail("sprintf");
	std::memcpy(s, text.c_str(), text.size() + 1);
	return static_cast<int>(text.size());
}
extern "C" LB_CF_SYSV int lb_cf_vsnprintf_l(char* s, std::size_t n, void*, const char* fmt, void* ap)
{
	const std::string text = lb_abi::Format(fmt, static_cast<lb_abi::SysvVaList*>(ap));
	if (n > 0) { const std::size_t c = text.size() < n - 1 ? text.size() : n - 1; std::memcpy(s, text.data(), c); s[c] = 0; }
	return static_cast<int>(text.size());
}
extern "C" LB_CF_SYSV int lb_cf_vfprintf_l(FILE* stream, void*, const char* fmt, void* ap)
{
	if (stream == nullptr) return -1;
	const std::string text = lb_abi::Format(fmt, static_cast<lb_abi::SysvVaList*>(ap));
	return std::fwrite(text.data(), 1, text.size(), stream) == text.size() ? static_cast<int>(text.size()) : -1;
}
// scanf conversions take pointers in the SysV GP registers and overflow area.
// Both input sources use the same format translation and assignment list.
namespace lb_cf {
template<class Input, class Scan>
inline int ScanInput(Input in, const char* fmt, void* ap, Scan scan)
{
	auto invalid = [] { *darling_windows_errno() = 22; return EOF; };
	if (!in || !fmt || !ap) return invalid();
	auto va = lb_abi::CopyVa(ap);
	void* p[24] = {};
	unsigned count = 0;
	std::string host;
	for (const char* c = fmt; *c; ++c) {
		host += *c;
		if (*c != '%') continue;
		++c;
		if (*c == '%') { host += '%'; continue; }
		const bool skip = *c == '*';
		if (skip) host += *c++;
		while (*c >= '0' && *c <= '9') host += *c++;
		if (*c == 'l' || *c == 'h') {
			const char length = *c++;
			host += length;
			if (*c == length) host += *c++;
			else if (length == 'l' && *c && std::strchr("diouxXn", *c)) host += 'l'; // LP64
		} else if (*c && std::strchr("jztL", *c)) {
			host += *c++;
		}
		if (!*c) return invalid();
		host += *c;
		if (*c == '[') {
			++c;
			if (*c == '^') host += *c++;
			if (*c == ']') host += *c++;
			while (*c && *c != ']') host += *c++;
			if (!*c) return invalid();
			host += ']';
		}
		if (skip) continue;
		if (count >= sizeof(p) / sizeof(*p)) return invalid();
		if (va.gp_offset < 48) {
			std::memcpy(&p[count], va.reg_save + va.gp_offset, 8);
			va.gp_offset += 8;
		} else {
			std::memcpy(&p[count], va.overflow, 8);
			va.overflow += 8;
		}
		++count;
	}
	return scan(in, host.c_str(), p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], p[9], p[10], p[11],
		p[12], p[13], p[14], p[15], p[16], p[17], p[18], p[19], p[20], p[21], p[22], p[23]);
}
}
extern "C" LB_CF_SYSV int lb_cf_vsscanf(const char* str, const char* fmt, void* ap)
{
	return lb_cf::ScanInput(str, fmt, ap, std::sscanf);
}
extern "C" LB_CF_SYSV int lb_cf_vfscanf(FILE* stream, const char* fmt, void* ap)
{
	return lb_cf::ScanInput(stream, fmt, ap, std::fscanf);
}
#else
namespace lb_cf { inline std::uintptr_t Resolve(const char*) { return 0; } }
#endif
