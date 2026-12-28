#pragma once
// LogicBridge ABI layer for host functions exported to Mach-O guests.
//
// Guest code (Darwin x86-64) calls every import with the System V AMD64
// calling convention. Many Wintosh host exports are ordinary Windows x64
// functions. This file makes them correct callees:
//
//  * lb_abi_guest_callable(): at bind time, a host export compiled with the
//    Windows ABI is routed through a generated SysV->Win64 thunk (integer and
//    pointer arguments: rdi,rsi,rdx,rcx,r8,r9 + 4 stack slots -> rcx,rdx,r8,r9
//    + stack, 32-byte shadow space, 16-byte alignment). Exact for fixed
//    integer/pointer signatures, which is what the thunked set contains.
//  * printf family: a SysV va_list formatter (vsnprintf, vasprintf, vfprintf)
//    plus assembly entries for the variadic forms (lb_sysv_varargs_x64.S).
//  * callbacks: pthread_create / pthread_once / pthread_key_create invoke the
//    guest routine with the SysV ABI.
#include <windows.h>
#include <array>
#include <atomic>
#include <cmath>
#include <utility>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>

#if defined(__clang__) && defined(__x86_64__)
#define LB_ABI_SYSV __attribute__((sysv_abi))

// Defined at the end of darling_windows_stdio.cpp from lb_ms_abi_exports.inc.
extern "C" bool lb_abi_is_ms_export(std::uintptr_t address);

namespace lb_abi {

// ------------------------------------------------------------ thunks
inline std::mutex& ThunkMutex() { static std::mutex m; return m; }
inline std::unordered_map<std::uintptr_t, std::uintptr_t>& ThunkCache()
{
	static std::unordered_map<std::uintptr_t, std::uintptr_t> cache;
	return cache;
}

inline std::uintptr_t MakeSysvToWin64Thunk(std::uintptr_t target)
{
	static unsigned char* page = nullptr;
	static std::size_t used = 0;
	constexpr std::size_t kPage = 64 * 1024, kStub = 96;
	std::lock_guard lock(ThunkMutex());
	auto& cache = ThunkCache();
	if (auto it = cache.find(target); it != cache.end()) return it->second;
	if (page == nullptr || used + kStub > kPage) {
		page = static_cast<unsigned char*>(VirtualAlloc(nullptr, kPage, MEM_COMMIT | MEM_RESERVE,
			PAGE_EXECUTE_READWRITE));
		if (page == nullptr) return target;
		used = 0;
	}
	unsigned char* p = page + used;
	const unsigned char code[] = {
		0x48, 0x83, 0xEC, 0x58,                   // sub rsp, 0x58
		0x4C, 0x89, 0x44, 0x24, 0x20,             // mov [rsp+0x20], r8   ; arg5
		0x4C, 0x89, 0x4C, 0x24, 0x28,             // mov [rsp+0x28], r9   ; arg6
		0x48, 0x8B, 0x44, 0x24, 0x60,             // mov rax, [rsp+0x60]  ; arg7
		0x48, 0x89, 0x44, 0x24, 0x30,             // mov [rsp+0x30], rax
		0x48, 0x8B, 0x44, 0x24, 0x68,             // mov rax, [rsp+0x68]  ; arg8
		0x48, 0x89, 0x44, 0x24, 0x38,             // mov [rsp+0x38], rax
		0x48, 0x8B, 0x44, 0x24, 0x70,             // mov rax, [rsp+0x70]  ; arg9
		0x48, 0x89, 0x44, 0x24, 0x40,             // mov [rsp+0x40], rax
		0x48, 0x8B, 0x44, 0x24, 0x78,             // mov rax, [rsp+0x78]  ; arg10
		0x48, 0x89, 0x44, 0x24, 0x48,             // mov [rsp+0x48], rax
		0x49, 0x89, 0xC9,                         // mov r9, rcx          ; arg4
		0x49, 0x89, 0xD0,                         // mov r8, rdx          ; arg3
		0x48, 0x89, 0xF2,                         // mov rdx, rsi         ; arg2
		0x48, 0x89, 0xF9,                         // mov rcx, rdi         ; arg1
		0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0,       // mov rax, imm64 target
		0xFF, 0xD0,                               // call rax
		0x48, 0x83, 0xC4, 0x58,                   // add rsp, 0x58
		0xC3,                                     // ret
	};
	static_assert(sizeof(code) <= kStub);
	std::memcpy(p, code, sizeof(code));
	std::memcpy(p + (sizeof(code) - 15), &target, sizeof(target)); // imm64 of mov rax (call 2 + add 4 + ret 1 follow)
	used += kStub;
	FlushInstructionCache(GetCurrentProcess(), p, sizeof(code));
	const auto thunk = reinterpret_cast<std::uintptr_t>(p);
	cache[target] = thunk;
	return thunk;
}

// ------------------------------------------------------------ SysV va_list
struct SysvVaList { std::uint32_t gp_offset, fp_offset; unsigned char* overflow; unsigned char* reg_save; };

inline std::uint64_t VaInt(SysvVaList* ap)
{
	std::uint64_t v;
	if (ap->gp_offset < 48) { std::memcpy(&v, ap->reg_save + ap->gp_offset, 8); ap->gp_offset += 8; }
	else { std::memcpy(&v, ap->overflow, 8); ap->overflow += 8; }
	return v;
}
inline double VaDouble(SysvVaList* ap)
{
	double v;
	if (ap->fp_offset < 176) { std::memcpy(&v, ap->reg_save + ap->fp_offset, 8); ap->fp_offset += 16; }
	else { std::memcpy(&v, ap->overflow, 8); ap->overflow += 8; }
	return v;
}
// x87 80-bit long double (always passed in memory, 16-byte aligned).
inline double VaLongDouble(SysvVaList* ap)
{
	auto addr = (reinterpret_cast<std::uintptr_t>(ap->overflow) + 15) & ~std::uintptr_t(15);
	const unsigned char* b = reinterpret_cast<const unsigned char*>(addr);
	ap->overflow = reinterpret_cast<unsigned char*>(addr + 16);
	std::uint64_t mantissa; std::uint16_t se;
	std::memcpy(&mantissa, b, 8); std::memcpy(&se, b + 8, 2);
	const int exponent = se & 0x7fff;
	const bool negative = (se & 0x8000) != 0;
	if (exponent == 0 && mantissa == 0) return negative ? -0.0 : 0.0;
	if (exponent == 0x7fff) return (mantissa << 1) ? NAN : (negative ? -INFINITY : INFINITY);
	const double value = std::ldexp(static_cast<double>(mantissa), exponent - 16383 - 63);
	return negative ? -value : value;
}

// Darwin printf semantics on top of the CRT, one conversion at a time.
inline std::string Format(const char* fmt, SysvVaList* ap)
{
	std::string out;
	if (fmt == nullptr) return out;
	char spec[64], piece[512];
	for (const char* p = fmt; *p;) {
		if (*p != '%') { out += *p++; continue; }
		const char* start = p++;
		if (*p == '%') { out += '%'; ++p; continue; }
		std::string flags, width, precision;
		while (*p && std::strchr("-+ #0'", *p)) { if (*p != '\'') flags += *p; ++p; }
		if (*p == '*') { int w = static_cast<int>(VaInt(ap)); if (w < 0) { flags += '-'; w = -w; } width = std::to_string(w); ++p; }
		else while (*p >= '0' && *p <= '9') width += *p++;
		bool has_precision = false;
		if (*p == '.') {
			has_precision = true; ++p;
			if (*p == '*') { int pr = static_cast<int>(VaInt(ap)); if (pr >= 0) precision = std::to_string(pr); else has_precision = false; ++p; }
			else while (*p >= '0' && *p <= '9') precision += *p++;
			if (has_precision && precision.empty()) precision = "0";
		}
		int length = 0; // 1 hh, 2 h, 3 l, 4 ll/q/j, 5 z/t, 6 L
		if (*p == 'h') { length = 2; if (*++p == 'h') { length = 1; ++p; } }
		else if (*p == 'l') { length = 3; if (*++p == 'l') { length = 4; ++p; } }
		else if (*p == 'q' || *p == 'j') { length = 4; ++p; }
		else if (*p == 'z' || *p == 't') { length = 5; ++p; }
		else if (*p == 'L') { length = 6; ++p; }
		const char conv = *p ? *p++ : '\0';
		const std::string prefix = "%" + flags + width + (has_precision ? "." + precision : "");
		int n = 0;
		switch (conv) {
		case 'd': case 'i': {
			std::int64_t v = static_cast<std::int64_t>(VaInt(ap));
			if (length == 1) v = static_cast<signed char>(v); else if (length == 2) v = static_cast<short>(v);
			else if (length == 0) v = static_cast<int>(v);
			std::snprintf(spec, sizeof(spec), "%slld", prefix.c_str());
			n = std::snprintf(piece, sizeof(piece), spec, static_cast<long long>(v)); break;
		}
		case 'u': case 'o': case 'x': case 'X': {
			std::uint64_t v = VaInt(ap);
			if (length == 1) v = static_cast<unsigned char>(v); else if (length == 2) v = static_cast<unsigned short>(v);
			else if (length == 0) v = static_cast<unsigned>(v);
			std::snprintf(spec, sizeof(spec), "%sll%c", prefix.c_str(), conv);
			n = std::snprintf(piece, sizeof(piece), spec, static_cast<unsigned long long>(v)); break;
		}
		case 'c': {
			std::snprintf(spec, sizeof(spec), "%sc", prefix.c_str());
			n = std::snprintf(piece, sizeof(piece), spec, static_cast<int>(VaInt(ap))); break;
		}
		case 's': {
			const char* s = reinterpret_cast<const char*>(VaInt(ap));
			if (s == nullptr) s = "(null)";
			std::snprintf(spec, sizeof(spec), "%ss", prefix.c_str());
			const int need = std::snprintf(nullptr, 0, spec, s);
			if (need >= 0 && static_cast<std::size_t>(need) >= sizeof(piece)) {
				std::string big(static_cast<std::size_t>(need) + 1, '\0');
				std::snprintf(big.data(), big.size(), spec, s);
				out.append(big.data(), static_cast<std::size_t>(need));
				continue;
			}
			n = std::snprintf(piece, sizeof(piece), spec, s); break;
		}
		case 'p': {
			std::snprintf(spec, sizeof(spec), "%s#llx", ("%" + flags + width).c_str());
			n = std::snprintf(piece, sizeof(piece), spec, static_cast<unsigned long long>(VaInt(ap))); break;
		}
		case 'f': case 'F': case 'e': case 'E': case 'g': case 'G': case 'a': case 'A': {
			const double v = length == 6 ? VaLongDouble(ap) : VaDouble(ap);
			std::snprintf(spec, sizeof(spec), "%s%c", prefix.c_str(), conv);
			n = std::snprintf(piece, sizeof(piece), spec, v); break;
		}
		case 'n': {
			void* target = reinterpret_cast<void*>(VaInt(ap));
			if (target) {
				if (length == 4 || length == 3 || length == 5) *static_cast<long long*>(target) = static_cast<long long>(out.size());
				else *static_cast<int*>(target) = static_cast<int>(out.size());
			}
			continue;
		}
		default: out.append(start, static_cast<std::size_t>(p - start)); continue;
		}
		if (n > 0) out.append(piece, static_cast<std::size_t>((std::min)(n, static_cast<int>(sizeof(piece)) - 1)));
	}
	return out;
}

inline int CopyOut(const std::string& s, char* buffer, std::size_t size)
{
	if (buffer != nullptr && size > 0) {
		const std::size_t n = (std::min)(s.size(), size - 1);
		std::memcpy(buffer, s.data(), n);
		buffer[n] = '\0';
	}
	return static_cast<int>(s.size());
}

inline SysvVaList CopyVa(void* ap) { SysvVaList copy; std::memcpy(&copy, ap, sizeof(copy)); return copy; }

} // namespace lb_abi

// ---- SysV entry points (also called from lb_sysv_varargs_x64.S) -------------
extern "C" LB_ABI_SYSV int lb_abi_vsnprintf(char* buffer, std::size_t size, const char* fmt, void* ap)
{
	auto copy = lb_abi::CopyVa(ap);
	return lb_abi::CopyOut(lb_abi::Format(fmt, &copy), buffer, size);
}
extern "C" LB_ABI_SYSV int lb_abi_vsprintf(char* buffer, const char* fmt, void* ap)
{
	auto copy = lb_abi::CopyVa(ap);
	const auto s = lb_abi::Format(fmt, &copy);
	if (buffer) { std::memcpy(buffer, s.data(), s.size()); buffer[s.size()] = '\0'; }
	return static_cast<int>(s.size());
}
extern "C" LB_ABI_SYSV int lb_abi_vasprintf(char** out, const char* fmt, void* ap)
{
	if (out == nullptr) return -1;
	auto copy = lb_abi::CopyVa(ap);
	const auto s = lb_abi::Format(fmt, &copy);
	// Darwin free() is HeapFree on the process heap.
	char* p = static_cast<char*>(HeapAlloc(GetProcessHeap(), 0, s.size() + 1));
	if (p == nullptr) { *out = nullptr; return -1; }
	std::memcpy(p, s.data(), s.size()); p[s.size()] = '\0';
	*out = p;
	return static_cast<int>(s.size());
}
extern "C" LB_ABI_SYSV int lb_abi_vfprintf(FILE* stream, const char* fmt, void* ap)
{
	if (stream == nullptr) return -1;
	auto copy = lb_abi::CopyVa(ap);
	const auto s = lb_abi::Format(fmt, &copy);
	return std::fwrite(s.data(), 1, s.size(), stream) == s.size() ? static_cast<int>(s.size()) : -1;
}
extern "C" LB_ABI_SYSV int lb_abi_vdprintf(int fd, const char* fmt, void* ap)
{
	auto copy = lb_abi::CopyVa(ap);
	const auto s = lb_abi::Format(fmt, &copy);
	return darling_windows_write(fd, s.data(), s.size()); // SysV host export (stdio.h)
}
// printf/vprintf: the same formatting as the other members of the family (Wintosh's own printf knew only a few
// conversions and stopped at the first other one, such as %zu or a field width).
extern "C" LB_ABI_SYSV int lb_abi_vprintf(const char* fmt, void* ap)
{
	auto copy = lb_abi::CopyVa(ap);
	const auto s = lb_abi::Format(fmt, &copy);
	const bool ok = std::fwrite(s.data(), 1, s.size(), stdout) == s.size();
	std::fflush(stdout);
	return ok ? static_cast<int>(s.size()) : -1;
}
// Variadic forms: implemented in lb_sysv_varargs_x64.S on top of the above.
extern "C" std::uintptr_t lb_abi_printf();
extern "C" std::uintptr_t lb_abi_snprintf();
extern "C" std::uintptr_t lb_abi_sprintf();
extern "C" std::uintptr_t lb_abi_asprintf();
extern "C" std::uintptr_t lb_abi_fprintf();
extern "C" std::uintptr_t lb_abi_dprintf();

extern "C" void lb_tlv_get_addr(); // lb_sysv_varargs_x64.S

// ---- callbacks ----------------------------------------------------------------
namespace lb_abi {
typedef LB_ABI_SYSV void* SysvStart(void*);
struct StartContext { SysvStart* start; void* argument; };
inline void* HostStart(void* raw)
{
	StartContext ctx = *static_cast<StartContext*>(raw);
	delete static_cast<StartContext*>(raw);
	return ctx.start(ctx.argument);
}

typedef LB_ABI_SYSV void SysvInit();
inline std::mutex& OnceMutex() { static std::mutex m; return m; }
thread_local SysvInit* t_once_routine = nullptr;
inline void HostOnce() { if (t_once_routine) t_once_routine(); }

typedef LB_ABI_SYSV void SysvDestructor(void*);
constexpr int kMaxKeyDestructors = 256;
inline SysvDestructor* g_key_destructors[kMaxKeyDestructors] = {};
template <int N> void HostKeyDestructor(void* value) { if (g_key_destructors[N]) g_key_destructors[N](value); }
template <int... I> constexpr auto MakeDestructorTable(std::integer_sequence<int, I...>)
{
	return std::array<void (*)(void*), sizeof...(I)>{&HostKeyDestructor<I>...};
}
inline const auto kHostKeyDestructors = MakeDestructorTable(std::make_integer_sequence<int, kMaxKeyDestructors>{});
inline std::atomic<int> g_next_destructor{0};
} // namespace lb_abi

// darling_windows_pthread_create/_once/_key_create: Windows-ABI host functions
// declared in darling_windows_stdio.h (included before this header).

extern "C" LB_ABI_SYSV int lb_abi_pthread_create(std::uint64_t* thread, const void* attr,
	lb_abi::SysvStart* start, void* argument)
{
	if (start == nullptr) return 22;
	auto* ctx = new lb_abi::StartContext{start, argument};
	const int r = darling_windows_pthread_create(thread, attr, &lb_abi::HostStart, ctx);
	if (r != 0) delete ctx;
	return r;
}
extern "C" LB_ABI_SYSV int lb_abi_pthread_once(void* once, lb_abi::SysvInit* routine)
{
	// Darwin pthread_once_t is { long __sig = 0x30B1BCBA; char __opaque[8]; }:
	// the state lives in __opaque (0 = not run, 1 = running, 2 = done). Wintosh's
	// own pthread_once reads the first word as a pointer, which Darwin's static
	// PTHREAD_ONCE_INIT turns into a wild pointer.
	if (once == nullptr || routine == nullptr) return 22;
	auto* state = reinterpret_cast<std::atomic<std::int64_t>*>(static_cast<char*>(once) + 8);
	std::int64_t current = state->load(std::memory_order_acquire);
	if (current == 2) return 0;
	std::int64_t expected = 0;
	if (state->compare_exchange_strong(expected, 1, std::memory_order_acq_rel)) {
		routine();
		state->store(2, std::memory_order_release);
		WakeByAddressAll(state);
		return 0;
	}
	while ((current = state->load(std::memory_order_acquire)) != 2)
		WaitOnAddress(state, &current, sizeof(current), INFINITE);
	return 0;
}
extern "C" LB_ABI_SYSV int lb_abi_pthread_key_create(std::uint64_t* key, lb_abi::SysvDestructor* destructor)
{
	if (destructor == nullptr) return darling_windows_pthread_key_create(key, nullptr);
	const int slot = lb_abi::g_next_destructor.fetch_add(1);
	if (slot >= lb_abi::kMaxKeyDestructors) {
		std::fprintf(stderr, "LB_ABI_KEY_DESTRUCTORS_EXHAUSTED\n");
		std::fflush(stderr);
		return 35; // EAGAIN
	}
	lb_abi::g_key_destructors[slot] = destructor;
	return darling_windows_pthread_key_create(key, lb_abi::kHostKeyDestructors[slot]);
}

namespace lb_abi {
// Overrides for exports whose host implementation cannot be thunked generically.
inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	struct Entry { const char* name; std::uintptr_t address; };
	static const Entry entries[] = {
		{"vsnprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_vsnprintf)},
		{"vsprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_vsprintf)},
		{"vasprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_vasprintf)},
		{"vfprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_vfprintf)},
		{"vprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_vprintf)},
		{"printf", reinterpret_cast<std::uintptr_t>(&lb_abi_printf)},
		{"vdprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_vdprintf)},
		{"snprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_snprintf)},
		{"sprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_sprintf)},
		{"asprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_asprintf)},
		{"fprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_fprintf)},
		{"dprintf", reinterpret_cast<std::uintptr_t>(&lb_abi_dprintf)},
		{"pthread_create", reinterpret_cast<std::uintptr_t>(&lb_abi_pthread_create)},
		{"pthread_once", reinterpret_cast<std::uintptr_t>(&lb_abi_pthread_once)},
		{"pthread_key_create", reinterpret_cast<std::uintptr_t>(&lb_abi_pthread_key_create)},
		// TLV descriptor thunk: Apple's register-preserving tlv_get_addr contract.
		{"tlv_bootstrap", reinterpret_cast<std::uintptr_t>(&lb_tlv_get_addr)},
	};
	for (const auto& entry : entries)
		if (std::strcmp(n, entry.name) == 0) return entry.address;
	return 0;
}
} // namespace lb_abi

// Bind-time adapter used by the bootstrap and the dynamic loader.
extern "C" std::uintptr_t lb_abi_guest_callable(std::uintptr_t address)
{
	if (address == 0 || !lb_abi_is_ms_export(address)) return address;
	return lb_abi::MakeSysvToWin64Thunk(address);
}

#undef LB_ABI_SYSV
#endif
