#pragma once
#ifndef LB_MENU_OPEN
#define LB_MENU_OPEN
#include <atomic>
inline std::atomic<bool> lb_menu_open{false}; // a menu is open and the guest's main thread waits for what is chosen in it
#endif
// LogicBridge: more of Darwin's libSystem for guest images (guest-objc4 mode): what AppKit, CoreGraphics,
// HIToolbox and Logic 12 import and the host did not resolve yet (tests/ui-libsystem-imports.txt,
// tests/logic-libsystem-imports.txt; reports/resolve-probe.txt). All entry points are SysV (guest) ABI.
//
// Honesty rules kept here: what cannot be done on Windows reports the error Darwin would report for an
// unsupported operation (ENOTSUP/ENOSYS/KERN_FAILURE); nothing claims a result it did not produce. Pure
// scheduling hints (thread policies, workgroups) are accepted without effect, as Darwin itself may do.
#include <windows.h>
#include <intrin.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <xmmintrin.h>
#include <avrt.h>
#include <atomic>
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <mutex>
#include <vector>
#include <unordered_map>
#include <algorithm>
#include <random>
#include <string>

#include "lb_nn_gpu.hpp"

namespace lb_extra {
#define LB_SYSV __attribute__((sysv_abi))
// R566: a neural network on the graphics card. open: the model, or null with the reason; run: 0, or -1 (then the caller calculates itself)
LB_SYSV inline void* NnGpuOpen(const lbgpu_model* m, char* why, std::size_t room)
{
	try {
		auto* x = new lbgpu::Model(*m);
		std::snprintf(why, room, "%s, %zu calculations, %llu MB", lbgpu::Device::get().name.c_str(), x->steps(), static_cast<unsigned long long>((x->bytes() + x->more_bytes) >> 20));
		return x;
	} catch (const lbgpu::Failure& f) { std::snprintf(why, room, "%s", f.why.c_str()); }
	catch (const std::exception& e) { std::snprintf(why, room, "%s", e.what()); }
	return nullptr;
}
LB_SYSV inline int NnGpuRun(void* x, const float* const* in, float* const* out)
{
	try { static_cast<lbgpu::Model*>(x)->run(in, out); return 0; }
	catch (const lbgpu::Failure& f) { std::fprintf(stderr, "LB_COREML graphics card: %s\n", f.why.c_str()); }
	catch (const std::exception& e) { std::fprintf(stderr, "LB_COREML graphics card: %s\n", e.what()); }
	return -1;
}
LB_SYSV inline void NnGpuClose(void* x) { delete static_cast<lbgpu::Model*>(x); }
using kr_t = int;
inline void SetErrno(int value) { *darling_windows_errno() = value; }
constexpr int kENOENT = 2, kESRCH = 3, kEINVAL = 22, kERANGE = 34, kENOTSUP = 45, kENOSYS = 78;

// ---------------------------------------------------------------- libm
// Accelerate guest supplement. Alpha is the last byte for both RGBA and BGRA.
struct ImageBuffer {
	std::uint8_t* data;
	std::size_t height, width, rowBytes;
};
LB_SYSV inline std::int64_t UnpremultiplyRGBA8888(const ImageBuffer* src, const ImageBuffer* dst, std::uint32_t flags)
{
	if (!src || !dst || !src->data || !dst->data) return -21772;
	if (flags & ~16u) return -21775; // kvImageDoNotTile
	if (src->height != dst->height || src->width != dst->width) return -21774;
	if (src->width == 0 || src->height == 0) return 0;
	if (src->width > SIZE_MAX / 4) return -21773;
	const auto bytes = 4 * src->width;
	for (auto* buf : {src, dst}) {
		if (buf->rowBytes < bytes || buf->height - 1 > (SIZE_MAX - bytes) / buf->rowBytes) return -21773;
	}
	if (src->data == dst->data && src->rowBytes != dst->rowBytes) return -21773;
	for (std::size_t y = 0; y < src->height; ++y) {
		const auto* s = src->data + y * src->rowBytes;
		auto* d = dst->data + y * dst->rowBytes;
		for (std::size_t x = 0; x < bytes; x += 4) {
			const unsigned a = s[x + 3];
			if (a == 255) {
				if (s != d) std::memcpy(d + x, s + x, 4);
				continue;
			}
			for (unsigned k = 0; k < 3; ++k) {
				const unsigned v = (std::min)(a, unsigned(s[x + k]));
				d[x + k] = a ? static_cast<std::uint8_t>((v * 255 + a / 2) / a) : 0;
			}
			d[x + 3] = static_cast<std::uint8_t>(a);
		}
	}
	return 0;
}

LB_SYSV inline double Acos(double x) { return std::acos(x); }
LB_SYSV inline double Acosh(double x) { return std::acosh(x); }
LB_SYSV inline double Cosh(double x) { return std::cosh(x); }
LB_SYSV inline double Sinh(double x) { return std::sinh(x); }
LB_SYSV inline double Tanh(double x) { return std::tanh(x); }
LB_SYSV inline double Log1p(double x) { return std::log1p(x); }
LB_SYSV inline double Logb(double x) { return std::logb(x); }
LB_SYSV inline double Hypot(double x, double y) { return std::hypot(x, y); }
LB_SYSV inline double Ldexp(double x, int e) { return std::ldexp(x, e); }
LB_SYSV inline double Frexp(double x, int* e) { return std::frexp(x, e); }
LB_SYSV inline float Acosf(float x) { return std::acos(x); }
LB_SYSV inline float Acoshf(float x) { return std::acosh(x); }
LB_SYSV inline float Asinf(float x) { return std::asin(x); }
LB_SYSV inline float Atanf(float x) { return std::atan(x); }
LB_SYSV inline float Atan2f(float y, float x) { return std::atan2(y, x); }
LB_SYSV inline float Coshf(float x) { return std::cosh(x); }
LB_SYSV inline float Sinhf(float x) { return std::sinh(x); }
LB_SYSV inline float Logbf(float x) { return std::logb(x); }
LB_SYSV inline float Ceilf(float x) { return std::ceil(x); }
LB_SYSV inline float Roundf(float x) { return std::round(x); }
LB_SYSV inline float Powf(float x, float y) { return std::pow(x, y); }
LB_SYSV inline float Hypotf(float x, float y) { return std::hypot(x, y); }
// LogicBridge: float rounding functions Accelerate (vDSP_vfrac, vDSP_vfixr32, vvfloorf) and DSP code import.
LB_SYSV inline float Truncf(float x) { return std::trunc(x); }
LB_SYSV inline float Floorf(float x) { return std::floor(x); }
LB_SYSV inline float Nearbyintf(float x) { return std::nearbyint(x); }
LB_SYSV inline double Nearbyint(double x) { return std::nearbyint(x); }
LB_SYSV inline float Rintf(float x) { return std::rint(x); }
LB_SYSV inline float Fabsf(float x) { return std::fabs(x); }
LB_SYSV inline float Cbrtf(float x) { return std::cbrt(x); }
LB_SYSV inline double Rint(double x) { return std::rint(x); }
LB_SYSV inline float Copysignf(float x, float y) { return std::copysign(x, y); }
LB_SYSV inline float Modff(float x, float* i) { return std::modf(x, i); }
LB_SYSV inline float Scalbnf(float x, int e) { return std::scalbn(x, e); }
LB_SYSV inline int Ilogbf(float x) { return std::ilogb(x); }
LB_SYSV inline float Fdimf(float x, float y) { return std::fdim(x, y); }
// Darwin lrint[f] and llrint[f] both have a signed 64-bit result.
LB_SYSV inline long long Llrintf(float x) { return std::llrint(x); }
LB_SYSV inline long long Llrint(double x) { return std::llrint(x); }
LB_SYSV inline float Asinhf(float x) { return std::asinh(x); }
LB_SYSV inline float Atanhf(float x) { return std::atanh(x); }
LB_SYSV inline float Erff(float x) { return std::erf(x); }
LB_SYSV inline float Erfcf(float x) { return std::erfc(x); }
LB_SYSV inline float Tgammaf(float x) { return std::tgamma(x); }
LB_SYSV inline float Lgammaf(float x) { return std::lgamma(x); }
LB_SYSV inline float Expm1f(float x) { return std::expm1(x); }
LB_SYSV inline float Log1pf(float x) { return std::log1p(x); }
LB_SYSV inline float Ldexpf(float x, int e) { return std::ldexp(x, e); }
LB_SYSV inline float Frexpf(float x, int* e) { return std::frexp(x, e); }
LB_SYSV inline long long Lroundf(float x) { return std::llround(x); }
LB_SYSV inline float Exp10f(float x) { return std::pow(10.0f, x); }
LB_SYSV inline double Cospi(double x) { return std::cos(x * 3.14159265358979323846); }
struct Sincosf { float s, c; };
LB_SYSV inline Sincosf SincosfStret(float x) { return {std::sin(x), std::cos(x)}; }
struct SincosD { double s, c; };
LB_SYSV inline SincosD SincospiStret(double x) { const double a = x * 3.14159265358979323846; return {std::sin(a), std::cos(a)}; }
LB_SYSV inline int Isinfd(double x) { return std::isinf(x) ? 1 : 0; }
LB_SYSV inline int Isinff(float x) { return std::isinf(x) ? 1 : 0; }
LB_SYSV inline int Isnand(double x) { return std::isnan(x) ? 1 : 0; }
LB_SYSV inline double Powidf2(double a, int b)
{
	const bool recip = b < 0; double r = 1;
	for (;;) { if (b & 1) r *= a; b /= 2; if (b == 0) break; a *= a; }
	return recip ? 1 / r : r;
}
LB_SYSV inline float Powisf2(float a, int b) { return static_cast<float>(Powidf2(a, b)); }
struct ComplexD { double re, im; };
struct ComplexF { float re, im; };
LB_SYSV inline ComplexD Muldc3(double a, double b, double c, double d) { const auto r = std::complex<double>(a, b) * std::complex<double>(c, d); return {r.real(), r.imag()}; }
LB_SYSV inline ComplexD Divdc3(double a, double b, double c, double d) { const auto r = std::complex<double>(a, b) / std::complex<double>(c, d); return {r.real(), r.imag()}; }
LB_SYSV inline ComplexF Mulsc3(float a, float b, float c, float d) { const auto r = std::complex<float>(a, b) * std::complex<float>(c, d); return {r.real(), r.imag()}; }
LB_SYSV inline ComplexF Divsc3(float a, float b, float c, float d) { const auto r = std::complex<float>(a, b) / std::complex<float>(c, d); return {r.real(), r.imag()}; }

// Darwin fenv_t: x87 control and status words, MXCSR, 8 reserved bytes.
struct DarwinFenv { std::uint16_t control, status; std::uint32_t mxcsr; char reserved[8]; };
inline DarwinFenv g_fe_dfl_disable_denorms{0x037F, 0, 0x1F80 | 0x8040, {}};
LB_SYSV inline int Fesetenv(const DarwinFenv* env)
{
	if (env == nullptr) return -1;
	_mm_setcsr(env->mxcsr);
	return 0;
}

// ---------------------------------------------------------------- strings
LB_SYSV inline int Bcmp(const void* a, const void* b, std::size_t n) { return std::memcmp(a, b, n) != 0; }
LB_SYSV inline char* Stpcpy(char* d, const char* s) { const std::size_t n = std::strlen(s); std::memcpy(d, s, n + 1); return d + n; }
LB_SYSV inline int Strcoll(const char* a, const char* b) { return std::strcmp(a, b); }
[[noreturn]] inline void ChkFail(const char* what) { std::fprintf(stderr, "LB_CHK_FAIL %s: buffer overflow detected\n", what); std::fflush(stderr); std::abort(); }
LB_SYSV inline void* MemsetChk(void* d, int c, std::size_t n, std::size_t size) { if (n > size) ChkFail("memset"); return std::memset(d, c, n); }
LB_SYSV inline char* StrncpyChk(char* d, const char* s, std::size_t n, std::size_t size) { if (n > size) ChkFail("strncpy"); return std::strncpy(d, s, n); }
LB_SYSV inline char* StrcatChk(char* d, const char* s, std::size_t size) { if (std::strlen(d) + std::strlen(s) + 1 > size) ChkFail("strcat"); return std::strcat(d, s); }
LB_SYSV inline char* StrncatChk(char* d, const char* s, std::size_t n, std::size_t size)
{
	std::size_t add = 0; while (add < n && s[add]) ++add;
	if (std::strlen(d) + add + 1 > size) ChkFail("strncat");
	return std::strncat(d, s, n);
}
// Darwin's wchar_t is 32 bits; Windows' is 16. These work on the guest's 32-bit units.
using wc32 = std::uint32_t;
LB_SYSV inline wc32* Wcschr(const wc32* s, wc32 c) { for (;; ++s) { if (*s == c) return const_cast<wc32*>(s); if (*s == 0) return nullptr; } }
LB_SYSV inline wc32* Wcscat(wc32* d, const wc32* s) { wc32* p = d; while (*p) ++p; while ((*p++ = *s++) != 0) {} return d; }
LB_SYSV inline int Wcsncmp(const wc32* a, const wc32* b, std::size_t n)
{
	for (std::size_t i = 0; i < n; ++i) { if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1; if (a[i] == 0) return 0; }
	return 0;
}
LB_SYSV inline wc32* Wcsncpy(wc32* d, const wc32* s, std::size_t n)
{
	std::size_t i = 0; for (; i < n && s[i]; ++i) d[i] = s[i]; for (; i < n; ++i) d[i] = 0; return d;
}
LB_SYSV inline wc32* Wmemset(wc32* d, wc32 c, std::size_t n) { for (std::size_t i = 0; i < n; ++i) d[i] = c; return d; }
LB_SYSV inline double Atof(const char* s) { return std::strtod(s, nullptr); }
LB_SYSV inline long long Strtonum(const char* s, long long lo, long long hi, const char** err)
{
	if (err) *err = nullptr;
	if (lo > hi) { if (err) *err = "invalid"; SetErrno(kEINVAL); return 0; }
	char* end = nullptr; errno = 0;
	const long long v = std::strtoll(s, &end, 10);
	if (s == end || *end != 0) { if (err) *err = "invalid"; SetErrno(kEINVAL); return 0; }
	if (v < lo || errno == ERANGE && v == LLONG_MIN) { if (err) *err = "too small"; SetErrno(kERANGE); return 0; }
	if (v > hi || errno == ERANGE && v == LLONG_MAX) { if (err) *err = "too large"; SetErrno(kERANGE); return 0; }
	return v;
}
LB_SYSV inline int UuidParse(const char* in, unsigned char* uu)
{
	if (in == nullptr || std::strlen(in) != 36) return -1;
	int j = 0;
	for (int i = 0; i < 36; ++i) {
		if (i == 8 || i == 13 || i == 18 || i == 23) { if (in[i] != '-') return -1; continue; }
		auto hex = [](char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; };
		const int hi = hex(in[i]), lo = hex(in[i + 1]);
		if (hi < 0 || lo < 0) return -1;
		uu[j++] = static_cast<unsigned char>(hi << 4 | lo); ++i;
	}
	return 0;
}

// qsort_r: Darwin's argument order (thunk before the comparator, thunk first in its call).
using QsortRCompar = int (LB_SYSV*)(void*, const void*, const void*);
LB_SYSV inline void QsortR(void* base, std::size_t n, std::size_t size, void* thunk, QsortRCompar compar)
{
	struct Ctx { QsortRCompar f; void* thunk; } ctx{compar, thunk};
	qsort_s(base, n, size, [](void* c, const void* a, const void* b) {
		auto* x = static_cast<Ctx*>(c); return x->f(x->thunk, a, b); }, &ctx);
}

// ---------------------------------------------------------------- time
using DarwinTm = lb_cf::DarwinTm;
inline char g_utc[] = "UTC";
inline void ToDarwin(const struct tm& h, DarwinTm* d, long long gmtoff, char* zone)
{
	d->tm_sec = h.tm_sec; d->tm_min = h.tm_min; d->tm_hour = h.tm_hour; d->tm_mday = h.tm_mday; d->tm_mon = h.tm_mon;
	d->tm_year = h.tm_year; d->tm_wday = h.tm_wday; d->tm_yday = h.tm_yday; d->tm_isdst = h.tm_isdst;
	d->tm_gmtoff = gmtoff; d->tm_zone = zone;
}
inline struct tm ToHost(const DarwinTm* d)
{
	struct tm h{};
	h.tm_sec = d->tm_sec; h.tm_min = d->tm_min; h.tm_hour = d->tm_hour; h.tm_mday = d->tm_mday; h.tm_mon = d->tm_mon;
	h.tm_year = d->tm_year; h.tm_wday = d->tm_wday; h.tm_yday = d->tm_yday; h.tm_isdst = d->tm_isdst;
	return h;
}
LB_SYSV inline DarwinTm* GmtimeR(const long long* t, DarwinTm* out)
{
	if (t == nullptr || out == nullptr) return nullptr;
	struct tm h{}; const __time64_t v = *t;
	if (_gmtime64_s(&h, &v) != 0) { SetErrno(kEINVAL); return nullptr; }
	ToDarwin(h, out, 0, g_utc);
	return out;
}
LB_SYSV inline DarwinTm* Gmtime(const long long* t) { static thread_local DarwinTm tm{}; return GmtimeR(t, &tm); }
LB_SYSV inline long long Mktime(DarwinTm* d)
{
	if (d == nullptr) return -1;
	struct tm h = ToHost(d);
	const __time64_t r = _mktime64(&h);
	if (r == -1) return -1;
	lb_cf::LocaltimeR(reinterpret_cast<const long long*>(&r), d);
	return r;
}
LB_SYSV inline long long Timegm(DarwinTm* d)
{
	if (d == nullptr) return -1;
	struct tm h = ToHost(d);
	const __time64_t r = _mkgmtime64(&h);
	if (r == -1) return -1;
	ToDarwin(h, d, 0, g_utc);
	return r;
}
LB_SYSV inline char* Asctime(const DarwinTm* d)
{
	static thread_local char buffer[32];
	if (d == nullptr) return nullptr;
	struct tm h = ToHost(d);
	return asctime_s(buffer, sizeof buffer, &h) == 0 ? buffer : nullptr;
}
LB_SYSV inline char* Ctime(const long long* t) { DarwinTm d{}; return lb_cf::LocaltimeR(t, &d) ? Asctime(&d) : nullptr; }
LB_SYSV inline double Difftime(long long a, long long b) { return static_cast<double>(a - b); }
// Darwin's clock(): CLOCKS_PER_SEC is 1000000; the process' CPU time.
LB_SYSV inline unsigned long Clock()
{
	FILETIME c, e, k, u;
	if (!GetProcessTimes(GetCurrentProcess(), &c, &e, &k, &u)) return static_cast<unsigned long>(-1);
	const auto t = (ULARGE_INTEGER{{k.dwLowDateTime, k.dwHighDateTime}}.QuadPart + ULARGE_INTEGER{{u.dwLowDateTime, u.dwHighDateTime}}.QuadPart);
	return static_cast<unsigned long>(t / 10);
}
struct DarwinTimespec { long long tv_sec; long tv_nsec; };
LB_SYSV inline int TimespecGet(DarwinTimespec* ts, int base)
{
	if (ts == nullptr || base != 1 /* TIME_UTC */) return 0;
	struct _timespec64 h{};
	if (_timespec64_get(&h, TIME_UTC) == 0) return 0;
	ts->tv_sec = h.tv_sec; ts->tv_nsec = h.tv_nsec;
	return 1;
}

// ---------------------------------------------------------------- random
inline std::mutex& RandMutex() { static std::mutex m; return m; }
inline std::uint64_t g_rand48 = 0x1234ABCD330Eull;
LB_SYSV inline double Drand48()
{
	std::lock_guard l(RandMutex());
	g_rand48 = (0x5DEECE66Dull * g_rand48 + 0xB) & ((1ull << 48) - 1);
	return static_cast<double>(g_rand48) / static_cast<double>(1ull << 48);
}
LB_SYSV inline void Srand48(long seed) { std::lock_guard l(RandMutex()); g_rand48 = (static_cast<std::uint64_t>(static_cast<std::uint32_t>(seed)) << 16) | 0x330E; }
LB_SYSV inline void Srand(unsigned seed) { lb_darwin::RandSeed(seed); }
LB_SYSV inline void Sranddev() { std::random_device d; lb_darwin::RandSeed(d()); }
LB_SYSV inline void Arc4randomStir() {}
// initstate/setstate: random() here has one generator; the caller's state buffer is only handed back.
inline char* g_random_state = nullptr;
LB_SYSV inline char* Initstate(unsigned seed, char* state, std::size_t)
{
	std::lock_guard l(RandMutex());
	char* previous = g_random_state; g_random_state = state; lb_darwin::Srandom(seed);
	static char initial[8]; return previous ? previous : initial;
}
LB_SYSV inline char* Setstate(char* state)
{
	std::lock_guard l(RandMutex());
	char* previous = g_random_state; g_random_state = state;
	static char initial[8]; return previous ? previous : initial;
}

// ---------------------------------------------------------------- processes and threads
LB_SYSV inline int ProcPidpath(int pid, char* buffer, std::uint32_t size)
{
	if (buffer == nullptr || size == 0) { SetErrno(kEINVAL); return 0; }
	if (pid != static_cast<int>(GetCurrentProcessId())) { SetErrno(kESRCH); return 0; }
	std::uint32_t n = size;
	if (darling_windows_NSGetExecutablePath(buffer, &n) != 0) { SetErrno(kERANGE); return 0; }
	return static_cast<int>(std::strlen(buffer));
}
LB_SYSV inline int ProcName(int pid, char* buffer, std::uint32_t size)
{
	char path[1024]; std::uint32_t n = sizeof path;
	if (buffer == nullptr || size == 0) { SetErrno(kEINVAL); return 0; }
	if (pid != static_cast<int>(GetCurrentProcessId()) || darling_windows_NSGetExecutablePath(path, &n) != 0) { SetErrno(kESRCH); return 0; }
	const char* slash = std::strrchr(path, '/');
	const char* name = slash ? slash + 1 : path;
	std::snprintf(buffer, size, "%s", name);
	return static_cast<int>(std::strlen(buffer));
}
LB_SYSV inline int ProcPidinfo(int, int, std::uint64_t, void*, int) { SetErrno(kENOTSUP); return 0; }
LB_SYSV inline int ProcListallpids(int* buffer, int size)
{
	if (buffer == nullptr || size < static_cast<int>(sizeof(int))) return 1;
	buffer[0] = static_cast<int>(GetCurrentProcessId());
	return 1;
}
inline int CpuCount() { SYSTEM_INFO si; GetSystemInfo(&si); return static_cast<int>(si.dwNumberOfProcessors); }
LB_SYSV inline int PthreadKill(void*, int sig) { return sig == 0 ? 0 : kENOTSUP; }
LB_SYSV inline void* PthreadFromMachThreadNp(std::uint32_t) { return nullptr; }
LB_SYSV inline void* PthreadIntrospectionHookInstall(void*) { return nullptr; }
LB_SYSV inline int PthreadQosMaxParallelism(int, std::uint64_t) { return CpuCount(); }
LB_SYSV inline int PthreadTimeConstraintMaxParallelism(std::uint64_t) { return CpuCount(); }
LB_SYSV inline kr_t ThreadPolicy(std::uint32_t, int, void*, std::uint32_t, int) { return 0; }
LB_SYSV inline int Killpg(int, int) { SetErrno(kENOSYS); return -1; }
LB_SYSV inline void* Signal(int, void*) { return nullptr; /* SIG_DFL: no signal delivery on this platform */ }
LB_SYSV inline int System(const char*) { SetErrno(kENOSYS); return -1; }
LB_SYSV inline int Csops(int, unsigned, void*, std::size_t) { SetErrno(kENOSYS); return -1; }
LB_SYSV inline int Sysctlnametomib(const char*, int*, std::size_t*) { SetErrno(kENOENT); return -1; }

// os_workgroup: a thread that joins a workgroup declares itself a real-time worker of an audio device (Logic's engine
// threads join the device's workgroup). Windows' counterpart is the Multimedia Class Scheduler: the thread enters the
// "Pro Audio" task at high priority while it is a member (the device's IO thread itself runs at critical priority, see
// lb_audio.hpp). The interval calls (deadlines per cycle) have no Windows counterpart and are accepted without effect.
struct WorkgroupMembership { HANDLE task = nullptr; int depth = 0; };
inline WorkgroupMembership& WorkgroupThread() { thread_local WorkgroupMembership m; return m; }
LB_SYSV inline int WorkgroupJoin(void*, void*)
{
	WorkgroupMembership& m = WorkgroupThread();
	if (m.depth++ == 0) {
		DWORD index = 0;
		m.task = AvSetMmThreadCharacteristicsW(L"Pro Audio", &index);
		if (m.task != nullptr) AvSetMmThreadPriority(m.task, AVRT_PRIORITY_HIGH);
		else if (GetLastError() != 1552 /* ERROR_THREAD_ALREADY_IN_TASK: the IO thread itself */)
			SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
		if (std::getenv("LB_TRACE_HAL") != nullptr)
			std::fprintf(stderr, "LB_WORKGROUP thread %lu joined: mmcss=%d\n", GetCurrentThreadId(), m.task != nullptr ? 1 : 0);
	}
	return 0;
}
LB_SYSV inline void WorkgroupLeave(void*, void*)
{
	WorkgroupMembership& m = WorkgroupThread();
	if (m.depth > 0 && --m.depth == 0 && m.task != nullptr) { AvRevertMmThreadCharacteristics(m.task); m.task = nullptr; }
}
LB_SYSV inline void WorkgroupCancel(void*) {}
LB_SYSV inline int WorkgroupIntervalStart(void*, std::uint64_t, std::uint64_t, void*) { return 0; }
LB_SYSV inline int WorkgroupIntervalUpdate(void*, std::uint64_t, void*) { return 0; }
LB_SYSV inline int WorkgroupIntervalFinish(void*, void*) { return 0; }
LB_SYSV inline int WorkgroupMaxParallelThreads(void*, void*) { return CpuCount(); }
LB_SYSV inline int SignpostEnabled(void*) { return 0; }
LB_SYSV inline void SignpostEmit(void*, std::uint64_t, int, const char*, const char*, void*, std::uint32_t) {}
LB_SYSV inline void NospinLock(std::uint32_t* lock)
{
	auto* a = reinterpret_cast<std::atomic<std::uint32_t>*>(lock);
	for (unsigned spins = 0;; ++spins) {
		std::uint32_t expected = 0;
		if (a->compare_exchange_weak(expected, 1, std::memory_order_acquire)) return;
		if (spins > 64) SwitchToThread(); else _mm_pause();
	}
}
LB_SYSV inline void NospinUnlock(std::uint32_t* lock) { reinterpret_cast<std::atomic<std::uint32_t>*>(lock)->store(0, std::memory_order_release); }
[[noreturn]] LB_SYSV inline void AssertRtn(const char* func, const char* file, int line, const char* expr)
{
	std::fprintf(stderr, "Assertion failed: (%s), function %s, file %s, line %d.\n", expr ? expr : "", func ? func : "?", file ? file : "?", line);
	std::fflush(stderr);
	std::abort();
}
// __builtin_available: the guest is told it runs on macOS 15.6.
struct AvailabilityEntry { std::uint32_t platform, version; };
LB_SYSV inline bool AvailabilityVersionCheck(std::uint32_t count, const AvailabilityEntry* versions)
{
	for (std::uint32_t i = 0; i < count; ++i)
		if (versions[i].platform == 1 /* macOS */) return versions[i].version <= 0x000F0600u;
	return false;
}
// __atomic_load / __atomic_store for sizes without a lock-free instruction.
inline std::mutex& AtomicMutex() { static std::mutex m; return m; }
LB_SYSV inline void AtomicLoad(std::size_t size, const void* src, void* dst, int) { std::lock_guard l(AtomicMutex()); std::memcpy(dst, src, size); }
LB_SYSV inline void AtomicStore(std::size_t size, void* dst, const void* src, int) { std::lock_guard l(AtomicMutex()); std::memcpy(dst, src, size); }

// ---------------------------------------------------------------- Mach: semaphores, clocks, host
// Mach semaphores with their real semantics, which Logic's audio engine relies on for its worker threads:
// semaphore_signal makes one unit available (or hands it to a waiter), semaphore_signal_all wakes every thread that is
// waiting at that moment and leaves the count alone, a wait takes a unit or blocks. (The first version mapped them to
// Windows semaphores, where "signal all" could wake only one waiter - the engine's workers then missed every cycle and
// Logic reported "Audio engine overloaded".) Built on SRW locks and condition variables: no kernel object per wait, and
// wake-ups go straight to the waiting threads. A semaphore_t is an index into a table of type-stable entries, so that a
// lookup takes no lock (this is on the real-time path) and a stale name is an error, not a crash.
struct MachSem {
	SRWLOCK lock = SRWLOCK_INIT;
	CONDITION_VARIABLE cv = CONDITION_VARIABLE_INIT;
	int count = 0;                  // units available
	int waiting = 0;                // threads blocked in a wait
	std::uint64_t wakeAll = 0;      // generation of semaphore_signal_all
	std::uint64_t generation = 0;   // of this entry: a destroyed semaphore wakes its waiters with KERN_TERMINATED
	std::atomic<bool> live{false};
};
constexpr std::uint32_t kMachSemBase = 0x5E000000u, kMachSemSlots = 16384;
inline std::atomic<MachSem*>* MachSemTable() { static std::atomic<MachSem*> table[kMachSemSlots]; return table; }
inline std::mutex& SemMutex() { static std::mutex m; return m; }
inline std::vector<std::uint32_t>& MachSemFree() { static std::vector<std::uint32_t> v; return v; }
inline MachSem* SemLookup(std::uint32_t name)
{
	const std::uint32_t index = name - kMachSemBase;
	if (index == 0 || index >= kMachSemSlots) return nullptr;
	MachSem* s = MachSemTable()[index].load(std::memory_order_acquire);
	return s != nullptr && s->live.load(std::memory_order_acquire) ? s : nullptr;
}
LB_SYSV inline kr_t SemaphoreCreate(std::uint32_t, std::uint32_t* sem, int, int value)
{
	static std::uint32_t next = 1;
	if (sem == nullptr || value < 0) return 4;
	std::lock_guard l(SemMutex());
	std::uint32_t index = 0;
	if (!MachSemFree().empty()) { index = MachSemFree().back(); MachSemFree().pop_back(); }
	else if (next < kMachSemSlots) index = next++;
	else return 6; // KERN_RESOURCE_SHORTAGE
	MachSem* s = MachSemTable()[index].load();
	if (s == nullptr) { s = new MachSem(); MachSemTable()[index].store(s, std::memory_order_release); }
	AcquireSRWLockExclusive(&s->lock);
	s->count = value; s->waiting = 0;
	ReleaseSRWLockExclusive(&s->lock);
	s->live.store(true, std::memory_order_release);
	*sem = kMachSemBase + index;
	return 0;
}
LB_SYSV inline kr_t SemaphoreDestroy(std::uint32_t, std::uint32_t sem)
{
	MachSem* s = SemLookup(sem); if (!s) return 15; // KERN_INVALID_NAME
	s->live.store(false, std::memory_order_release);
	AcquireSRWLockExclusive(&s->lock);
	s->generation++;
	ReleaseSRWLockExclusive(&s->lock);
	WakeAllConditionVariable(&s->cv);
	std::lock_guard l(SemMutex());
	MachSemFree().push_back(sem - kMachSemBase);
	return 0;
}
LB_SYSV inline kr_t SemaphoreSignal(std::uint32_t sem)
{
	MachSem* s = SemLookup(sem); if (!s) return 15;
	AcquireSRWLockExclusive(&s->lock);
	s->count++;
	ReleaseSRWLockExclusive(&s->lock);
	WakeConditionVariable(&s->cv);
	return 0;
}
LB_SYSV inline kr_t SemaphoreSignalAll(std::uint32_t sem)
{
	MachSem* s = SemLookup(sem); if (!s) return 15;
	AcquireSRWLockExclusive(&s->lock);
	const bool any = s->waiting > 0;
	if (any) s->wakeAll++;
	ReleaseSRWLockExclusive(&s->lock);
	if (any) WakeAllConditionVariable(&s->cv);
	return 0;
}
// The wait of both forms; timeoutNs < 0 waits without limit.
inline kr_t MachSemWait(std::uint32_t sem, std::int64_t timeoutNs)
{
	MachSem* s = SemLookup(sem); if (!s) return 15;
	LARGE_INTEGER f, start; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&start);
	AcquireSRWLockExclusive(&s->lock);
	if (s->count > 0) { s->count--; ReleaseSRWLockExclusive(&s->lock); return 0; }
	const std::uint64_t wakeAll = s->wakeAll, generation = s->generation;
	s->waiting++;
	kr_t result = 0;
	for (;;) {
		DWORD ms = INFINITE;
		if (timeoutNs >= 0) {
			LARGE_INTEGER now; QueryPerformanceCounter(&now);
			const std::int64_t elapsedNs = (now.QuadPart - start.QuadPart) * 1000000000ll / f.QuadPart;
			if (elapsedNs >= timeoutNs) { result = 49; break; } // KERN_OPERATION_TIMED_OUT
			ms = static_cast<DWORD>((timeoutNs - elapsedNs + 999999) / 1000000);
		}
		SleepConditionVariableSRW(&s->cv, &s->lock, ms, 0);
		if (s->generation != generation) { result = 37; break; }   // KERN_TERMINATED: destroyed while waiting
		if (s->wakeAll != wakeAll) break;                             // woken by semaphore_signal_all
		if (s->count > 0) { s->count--; break; }
	}
	s->waiting--;
	ReleaseSRWLockExclusive(&s->lock);
	return result;
}
LB_SYSV inline kr_t SemaphoreWait(std::uint32_t sem) { return MachSemWait(sem, -1); }
struct MachTimespec { std::uint32_t tv_sec; std::int32_t tv_nsec; };
LB_SYSV inline kr_t SemaphoreTimedwait(std::uint32_t sem, MachTimespec ts)
{
	return MachSemWait(sem, static_cast<std::int64_t>(ts.tv_sec) * 1000000000ll + (ts.tv_nsec > 0 ? ts.tv_nsec : 0));
}
LB_SYSV inline std::uint64_t MachApproximateTime() { return darling_windows_mach_absolute_time(); }
extern "C" void darling_windows_precise_sleep_ns(std::uint64_t nanoseconds);
// Blocks until the absolute time (mach_absolute_time units) with the precision of darling_windows_precise_sleep_ns; it
// does not spin for the whole wait (a 1 kHz real-time thread would otherwise occupy a processor).
LB_SYSV inline kr_t MachWaitUntil(std::uint64_t deadline)
{
	darling_mach_timebase_info tb{}; darling_windows_mach_timebase_info(&tb);
	const std::uint64_t now = darling_windows_mach_absolute_time();
	if (now >= deadline) return 0;
	darling_windows_precise_sleep_ns((deadline - now) * (tb.denom ? tb.numer : 1) / (tb.denom ? tb.denom : 1));
	return 0;
}
LB_SYSV inline kr_t HostGetClockService(std::uint32_t, int id, std::uint32_t* clock)
{
	if (clock == nullptr || id < 0 || id > 2) return 4;
	*clock = 0x7C000000u + static_cast<std::uint32_t>(id);
	return 0;
}
LB_SYSV inline kr_t ClockGetTime(std::uint32_t clock, MachTimespec* ts)
{
	if (ts == nullptr) return 4;
	if (clock == 0x7C000001u) { // CALENDAR_CLOCK
		struct _timespec64 h{}; _timespec64_get(&h, TIME_UTC);
		ts->tv_sec = static_cast<std::uint32_t>(h.tv_sec); ts->tv_nsec = h.tv_nsec;
		return 0;
	}
	if (clock != 0x7C000000u && clock != 0x7C000002u) return 4;
	LARGE_INTEGER c, f; QueryPerformanceCounter(&c); QueryPerformanceFrequency(&f);
	ts->tv_sec = static_cast<std::uint32_t>(c.QuadPart / f.QuadPart);
	ts->tv_nsec = static_cast<std::int32_t>((c.QuadPart % f.QuadPart) * 1000000000LL / f.QuadPart);
	return 0;
}
LB_SYSV inline kr_t HostInfo(std::uint32_t, int flavor, int* info, std::uint32_t* count)
{
	if (flavor != 1 /* HOST_BASIC_INFO */ || info == nullptr || count == nullptr || *count < 12) return 4;
	MEMORYSTATUSEX ms{sizeof ms}; GlobalMemoryStatusEx(&ms);
	const int cpus = CpuCount();
	info[0] = cpus; info[1] = cpus;                                       // max_cpus, avail_cpus
	info[2] = static_cast<int>((std::min)(ms.ullTotalPhys, 0x80000000ull)); // memory_size (natural_t, capped)
	info[3] = 0x01000007; info[4] = 8; info[5] = 0;                       // CPU_TYPE_X86_64, CPU_SUBTYPE_X86_64_H, threadtype
	info[6] = cpus; info[7] = cpus; info[8] = cpus; info[9] = cpus;       // physical/logical cpu (max)
	std::memcpy(info + 10, &ms.ullTotalPhys, 8);                          // max_mem
	*count = 12;
	return 0;
}
LB_SYSV inline kr_t KernFailure() { return 5; }
// host_statistics / host_statistics64 (mach/host_info.h, mach/vm_statistics.h) from the Windows memory and CPU counters.
// Logic's ECHardwareUtilities_HasEnoughMemoryFor computes free memory as (free + inactive + purgeable) pages from
// HOST_VM_INFO; with host_statistics failing it saw 0 bytes and Space Designer refused to load its impulse responses
// (reported as OSStatus -108, memFullErr). Windows' available physical memory (free + standby) is reported as free.
inline void LbVmPageCounts(std::uint32_t& free_pages, std::uint32_t& active_pages)
{
	MEMORYSTATUSEX ms{sizeof ms}; GlobalMemoryStatusEx(&ms);
	const std::uint64_t page = 4096;
	const auto clamp = [](std::uint64_t v) { return static_cast<std::uint32_t>((std::min)(v, 0xffffffffull)); };
	free_pages = clamp(ms.ullAvailPhys / page);
	active_pages = clamp((ms.ullTotalPhys - ms.ullAvailPhys) / page);
}
LB_SYSV inline kr_t HostStatistics(std::uint32_t, int flavor, int* info, std::uint32_t* count)
{
	if (info == nullptr || count == nullptr) return 4; // KERN_INVALID_ARGUMENT
	if (flavor == 2 /* HOST_VM_INFO */) {
		if (*count < 15) return 4;
		std::memset(info, 0, 15 * sizeof(int));
		std::uint32_t free_pages, active_pages; LbVmPageCounts(free_pages, active_pages);
		info[0] = static_cast<int>(free_pages); info[1] = static_cast<int>(active_pages);
		*count = 15;
		return 0;
	}
	if (flavor == 3 /* HOST_CPU_LOAD_INFO: user, system, idle, nice ticks (100 Hz) */) {
		if (*count < 4) return 4;
		FILETIME idle{}, kernel{}, user{};
		if (!GetSystemTimes(&idle, &kernel, &user)) return 5;
		const auto ticks = [](const FILETIME& t) { return (static_cast<std::uint64_t>(t.dwHighDateTime) << 32 | t.dwLowDateTime) / 100000; };
		const std::uint64_t i = ticks(idle), k = ticks(kernel), u = ticks(user); // kernel time includes idle time
		info[0] = static_cast<int>(u); info[1] = static_cast<int>(k > i ? k - i : 0); info[2] = static_cast<int>(i); info[3] = 0;
		*count = 4;
		return 0;
	}
	if (flavor == 1 /* HOST_LOAD_INFO: avenrun[3], mach_factor[3], scaled by LOAD_SCALE 1000 */) {
		if (*count < 6) return 4;
		std::memset(info, 0, 6 * sizeof(int));
		*count = 6;
		return 0;
	}
	return 4;
}
LB_SYSV inline kr_t HostStatistics64(std::uint32_t host, int flavor, int* info, std::uint32_t* count)
{
	if (flavor != 4 /* HOST_VM_INFO64 */) return HostStatistics(host, flavor, info, count);
	if (info == nullptr || count == nullptr || *count < 38) return 4;
	std::memset(info, 0, 38 * sizeof(int));
	std::uint32_t free_pages, active_pages; LbVmPageCounts(free_pages, active_pages);
	info[0] = static_cast<int>(free_pages); info[1] = static_cast<int>(active_pages); // free_count, active_count
	*count = 38;
	return 0;
}
LB_SYSV inline kr_t VmProtect(std::uint32_t, std::uint64_t address, std::uint64_t size, int, int prot)
{
	DWORD p = PAGE_NOACCESS;
	if (prot & 4) p = (prot & 2) ? PAGE_EXECUTE_READWRITE : PAGE_EXECUTE_READ;
	else if (prot & 2) p = PAGE_READWRITE;
	else if (prot & 1) p = PAGE_READONLY;
	DWORD old = 0;
	return VirtualProtect(reinterpret_cast<void*>(address), size, p, &old) ? 0 : 2 /* KERN_PROTECTION_FAILURE */;
}

// ---------------------------------------------------------------- logging, network, files
LB_SYSV inline void* AslOpen(const char*, const char*, std::uint32_t) { static int client; return &client; }
LB_SYSV inline void AslClose(void*) {}
LB_SYSV inline void* AslNew(std::uint32_t) { return std::calloc(1, 16); }
LB_SYSV inline void AslFree(void* m) { std::free(m); }
LB_SYSV inline int AslSet(void*, const char*, const char*) { return 0; }
LB_SYSV inline int AslSend(void*, void*) { return 0; }
LB_SYSV inline void Openlog(const char*, int, int) {}
LB_SYSV inline void Closelog() {}
LB_SYSV inline int Setlogmask(int mask) { return 0xFF; }
LB_SYSV inline int Getifaddrs(void** list) { if (list) *list = nullptr; return 0; }
LB_SYSV inline void Freeifaddrs(void*) {}
LB_SYSV inline unsigned IfNametoindex(const char*) { return 0; }
LB_SYSV inline char* IfIndextoname(unsigned, char*) { SetErrno(6 /* ENXIO */); return nullptr; }
LB_SYSV inline const char* GaiStrerror(int code) { return "name resolution failed"; }
LB_SYSV inline int NotSupportedInt() { SetErrno(kENOTSUP); return -1; }
LB_SYSV inline int NotImplementedInt() { SetErrno(kENOSYS); return -1; }
LB_SYSV inline void* SemOpen(const char*, int) { SetErrno(kENOSYS); return reinterpret_cast<void*>(-1); /* SEM_FAILED */ }
LB_SYSV inline void Perror(const char* s)
{
	const int e = *darling_windows_errno();
	if (s && *s) std::fprintf(stderr, "%s: errno %d\n", s, e); else std::fprintf(stderr, "errno %d\n", e);
}
LB_SYSV inline int Fgetc(FILE* f) { return f ? std::fgetc(f) : -1; }
LB_SYSV inline long Ftell(FILE* f) { return f ? static_cast<long>(_ftelli64(f)) : -1; }
LB_SYSV inline int Setvbuf(FILE* f, char* buf, int mode, std::size_t size)
{
	// Darwin: _IOFBF 0, _IOLBF 1, _IONBF 2; the CRT: _IOFBF 0, _IOLBF 0x40, _IONBF 4.
	const int m = mode == 2 ? _IONBF : mode == 1 ? _IOLBF : _IOFBF;
	return f ? std::setvbuf(f, buf, m, size ? size : 512) : -1;
}
LB_SYSV inline int Fgetpos(FILE* f, long long* pos) { if (!f || !pos) return -1; *pos = _ftelli64(f); return *pos < 0 ? -1 : 0; }
LB_SYSV inline int Fsetpos(FILE* f, const long long* pos) { return (f && pos) ? _fseeki64(f, *pos, SEEK_SET) : -1; }

// struct lconv of Darwin (the "C" locale).
struct DarwinLconv {
	const char *decimal_point, *thousands_sep, *grouping, *int_curr_symbol, *currency_symbol, *mon_decimal_point,
		*mon_thousands_sep, *mon_grouping, *positive_sign, *negative_sign;
	char int_frac_digits, frac_digits, p_cs_precedes, p_sep_by_space, n_cs_precedes, n_sep_by_space, p_sign_posn,
		n_sign_posn, int_p_cs_precedes, int_n_cs_precedes, int_p_sep_by_space, int_n_sep_by_space, int_p_sign_posn,
		int_n_sign_posn;
};
LB_SYSV inline DarwinLconv* Localeconv()
{
	static DarwinLconv c{".", "", "", "", "", "", "", "", "", "", 127, 127, 127, 127, 127, 127, 127, 127, 127, 127, 127, 127, 127, 127};
	return &c;
}

// ---------------------------------------------------------------- OSAtomic (the ones not in lb_cf / lb_darwin)
LB_SYSV inline std::int32_t OSAtomicAdd32(std::int32_t v, volatile std::int32_t* p) { return _InterlockedExchangeAdd(reinterpret_cast<volatile long*>(p), v) + v; }
LB_SYSV inline std::int64_t OSAtomicIncrement64(volatile std::int64_t* p) { return _InterlockedIncrement64(reinterpret_cast<volatile long long*>(p)); }
LB_SYSV inline std::int64_t OSAtomicDecrement64(volatile std::int64_t* p) { return _InterlockedDecrement64(reinterpret_cast<volatile long long*>(p)); }
LB_SYSV inline std::int32_t OSAtomicOr32(std::uint32_t v, volatile std::uint32_t* p) { return static_cast<std::int32_t>(_InterlockedOr(reinterpret_cast<volatile long*>(p), static_cast<long>(v)) | v); }
LB_SYSV inline std::int32_t OSAtomicAnd32(std::uint32_t v, volatile std::uint32_t* p) { return static_cast<std::int32_t>(_InterlockedAnd(reinterpret_cast<volatile long*>(p), static_cast<long>(v)) & v); }
LB_SYSV inline std::int32_t OSAtomicXor32(std::uint32_t v, volatile std::uint32_t* p) { return static_cast<std::int32_t>(_InterlockedXor(reinterpret_cast<volatile long*>(p), static_cast<long>(v)) ^ v); }
LB_SYSV inline std::int32_t OSAtomicOr32Orig(std::uint32_t v, volatile std::uint32_t* p) { return static_cast<std::int32_t>(_InterlockedOr(reinterpret_cast<volatile long*>(p), static_cast<long>(v))); }
LB_SYSV inline std::int32_t OSAtomicAnd32Orig(std::uint32_t v, volatile std::uint32_t* p) { return static_cast<std::int32_t>(_InterlockedAnd(reinterpret_cast<volatile long*>(p), static_cast<long>(v))); }
// Bit n counts from the most significant bit of the byte at p + n / 8 (Darwin's order).
LB_SYSV inline bool OSAtomicTestAndSet(std::uint32_t n, volatile void* p)
{
	auto* byte = static_cast<volatile char*>(p) + (n >> 3);
	const char mask = static_cast<char>(0x80 >> (n & 7));
	return (_InterlockedOr8(byte, mask) & mask) != 0;
}
LB_SYSV inline bool OSAtomicTestAndClear(std::uint32_t n, volatile void* p)
{
	auto* byte = static_cast<volatile char*>(p) + (n >> 3);
	const char mask = static_cast<char>(0x80 >> (n & 7));
	return (_InterlockedAnd8(byte, static_cast<char>(~mask)) & mask) != 0;
}
// OSQueueHead { void* opaque1; long opaque2; } (LIFO) and OSFifoQueueHead { void* opaque1, *opaque2; int opaque3; }:
// the links live at `offset` in each element. One process-wide lock keeps them consistent.
inline std::mutex& QueueMutex() { static std::mutex m; return m; }
LB_SYSV inline void OSAtomicEnqueue(void** head, void* item, std::size_t offset)
{
	std::lock_guard l(QueueMutex());
	*reinterpret_cast<void**>(static_cast<char*>(item) + offset) = *head; *head = item;
}
LB_SYSV inline void* OSAtomicDequeue(void** head, std::size_t offset)
{
	std::lock_guard l(QueueMutex());
	void* item = *head; if (item) *head = *reinterpret_cast<void**>(static_cast<char*>(item) + offset);
	return item;
}
LB_SYSV inline void OSAtomicFifoEnqueue(void** q, void* item, std::size_t offset)
{
	std::lock_guard l(QueueMutex());
	*reinterpret_cast<void**>(static_cast<char*>(item) + offset) = nullptr;
	if (q[1]) *reinterpret_cast<void**>(static_cast<char*>(q[1]) + offset) = item; else q[0] = item;
	q[1] = item;
}
LB_SYSV inline void* OSAtomicFifoDequeue(void** q, std::size_t offset)
{
	std::lock_guard l(QueueMutex());
	void* item = q[0]; if (!item) return nullptr;
	q[0] = *reinterpret_cast<void**>(static_cast<char*>(item) + offset);
	if (!q[0]) q[1] = nullptr;
	return item;
}

// ---------------------------------------------------------------- debugging: hang dumps
// LB_HANG_DUMP=<seconds>[,<seconds>...]: at each time the main thread is suspended for a moment and its guest stack
// is printed (LB_HANG ...), to see where it waits when the application stops responding. Diagnostics only.
inline DWORD g_main_thread_id = GetCurrentThreadId();
inline DWORD WINAPI HangDumpThread(LPVOID)
{
	const char* spec = std::getenv("LB_HANG_DUMP");
	double elapsed = 0;
	for (const char* p = spec; p != nullptr && *p; ) {
		const double at = std::atof(p);
		if (at > elapsed) { Sleep(static_cast<DWORD>((at - elapsed) * 1000)); elapsed = at; }
		HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, g_main_thread_id);
		if (thread != nullptr && SuspendThread(thread) != static_cast<DWORD>(-1)) {
			CONTEXT ctx{}; ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
			if (GetThreadContext(thread, &ctx)) {
				MEMORY_BASIC_INFORMATION mbi{};
				std::uintptr_t high = 0;
				if (VirtualQuery(reinterpret_cast<void*>(ctx.Rsp), &mbi, sizeof mbi))
					high = reinterpret_cast<std::uintptr_t>(mbi.BaseAddress) + mbi.RegionSize;
				std::fprintf(stderr, "LB_HANG main thread at %.0f s: rip=%llx rsp=%llx\n", at,
					static_cast<unsigned long long>(ctx.Rip), static_cast<unsigned long long>(ctx.Rsp));
				std::fflush(stderr);
				lb_objc4::g_dump_stack_high = high;
				lb_objc4::DumpGuestStack(reinterpret_cast<const std::uint64_t*>(ctx.Rsp), 4096, ctx.Rip);
				// Host frames too: stack words that point into a host module (module+offset; wintosh.exe has symbols in
				// its .pdb), the first 24, to see what host call a guest waits in.
				{
					const auto* sp = reinterpret_cast<const std::uint64_t*>(ctx.Rsp);
					int shown = 0;
					for (int k = -1; k < 2048 && shown < 24; ++k) {
						const std::uint64_t v = k < 0 ? ctx.Rip : sp[k];
						if (high != 0 && reinterpret_cast<std::uintptr_t>(sp + k + 1) > high) break;
						HMODULE m = nullptr;
						if (v < 0x10000 || !GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
							reinterpret_cast<LPCWSTR>(v), &m) || m == nullptr) continue;
						char name[MAX_PATH] = "";
						GetModuleFileNameA(m, name, MAX_PATH);
						const char* base = std::strrchr(name, '\\'); base = base ? base + 1 : name;
						std::fprintf(stderr, "LB_HOST_FRAME[%d]=%s+0x%llx\n", k, base, static_cast<unsigned long long>(v - reinterpret_cast<std::uint64_t>(m)));
						++shown;
					}
				}
				lb_objc4::g_dump_stack_high = 0;
			}
			ResumeThread(thread);
		}
		if (thread != nullptr) CloseHandle(thread);
		p = std::strpbrk(p, ",;");
		if (p) p++;
	}
	return 0;
}


// LB_HANG_ALL=<seconds>[;<seconds>...]: at each time EVERY thread of the process is suspended together and its rip
// plus the code addresses on its stack are written straight to the stderr handle (WriteFile, wsprintfA: no CRT lock, no
// heap), so a deadlock on the CRT/heap/stdio locks can still be seen. Guest addresses use an image snapshot taken while
// the process was still healthy (refreshed every second). Diagnostics only.
struct HangRange { std::uintptr_t begin, end; std::uint64_t text_vm; char name[48]; };
inline HangRange g_hang_ranges[600]; inline int g_hang_range_count = 0;
inline void HangRaw(const char* text)
{
	DWORD written = 0;
	WriteFile(GetStdHandle(STD_ERROR_HANDLE), text, static_cast<DWORD>(std::strlen(text)), &written, nullptr);
}
inline void HangSnapshotRanges()
{
	int n = 0;
	for (const auto& image : lb_objc4::Images()) {
		if (n >= 560) break;
		const auto view = lb_objc4::View(image.header);
		if (!view.valid) continue;
		const auto base = reinterpret_cast<std::uintptr_t>(image.header);
		const char* id = lb_objc4::HeaderIdName(image.header);
		const char* name = id ? id : "<main>"; if (const char* sl = std::strrchr(name, '/')) name = sl + 1;
		HangRange& r = g_hang_ranges[n++];
		r.begin = base; r.end = base + (view.text_size != 0 ? view.text_size : view.end_vm - view.text_vm); r.text_vm = view.text_vm;
		lstrcpynA(r.name, name, sizeof r.name);
	}
	HMODULE mods[40]; DWORD needed = 0;
	if (K32EnumProcessModules(GetCurrentProcess(), mods, sizeof mods, &needed))
		for (DWORD k = 0; k < needed / sizeof(HMODULE) && k < 40 && n < 600; ++k) {
			MODULEINFO mi{};
			if (!K32GetModuleInformation(GetCurrentProcess(), mods[k], &mi, sizeof mi)) continue;
			HangRange& r = g_hang_ranges[n++];
			r.begin = reinterpret_cast<std::uintptr_t>(mi.lpBaseOfDll); r.end = r.begin + mi.SizeOfImage; r.text_vm = 0;
			char full[MAX_PATH] = ""; K32GetModuleBaseNameA(GetCurrentProcess(), mods[k], full, MAX_PATH);
			lstrcpynA(r.name, full, sizeof r.name);
		}
	g_hang_range_count = n;
}
inline const HangRange* HangFind(std::uint64_t v)
{
	for (int k = 0; k < g_hang_range_count; ++k) if (v >= g_hang_ranges[k].begin && v < g_hang_ranges[k].end) return &g_hang_ranges[k];
	return nullptr;
}
inline void HangAllNow(int at);
inline DWORD WINAPI HangAllThread(LPVOID)
{
	char spec[256] = ""; GetEnvironmentVariableA("LB_HANG_ALL", spec, sizeof spec);
	ULONGLONG start = GetTickCount64();
	for (const char* p = spec; *p; ) {
		const double at = std::atof(p);
		while (GetTickCount64() - start + 1000 < static_cast<ULONGLONG>(at * 1000)) { HangSnapshotRanges(); Sleep(1000); }
		while (GetTickCount64() - start < static_cast<ULONGLONG>(at * 1000)) Sleep(50);
		HangAllNow(static_cast<int>(at));
		p = std::strpbrk(p, ",;"); if (p) p++; else break;
	}
	return 0;
}
inline void HangAllNow(int at)
{
	{
		DWORD ids[256]; HANDLE hs[256]; int count = 0;
		HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
		THREADENTRY32 te{}; te.dwSize = sizeof te;
		if (snap != INVALID_HANDLE_VALUE && Thread32First(snap, &te)) do {
			if (te.th32OwnerProcessID != GetCurrentProcessId() || te.th32ThreadID == GetCurrentThreadId() || count >= 256) continue;
			HANDLE h = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, te.th32ThreadID);
			if (h == nullptr) continue;
			if (SuspendThread(h) == static_cast<DWORD>(-1)) { CloseHandle(h); continue; }
			ids[count] = te.th32ThreadID; hs[count++] = h;
		} while (Thread32Next(snap, &te));
		if (snap != INVALID_HANDLE_VALUE) CloseHandle(snap);
		char line[512];
		if (std::getenv("LB_HANG_IMAGES") != nullptr)
			for (int k = 0; k < g_hang_range_count; ++k) {
				wsprintfA(line, "LB_HANGALL image %I64X-%I64X %s\n", static_cast<unsigned long long>(g_hang_ranges[k].begin),
					static_cast<unsigned long long>(g_hang_ranges[k].end), g_hang_ranges[k].name); HangRaw(line);
			}
		wsprintfA(line, "LB_HANGALL at %d s: %d threads (main %lu)\n", static_cast<int>(at), count, g_main_thread_id); HangRaw(line);
		for (int t = 0; t < count; ++t) {
			CONTEXT ctx{}; ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
			if (!GetThreadContext(hs[t], &ctx)) continue;
			MEMORY_BASIC_INFORMATION mbi{}; std::uintptr_t high = 0;
			if (VirtualQuery(reinterpret_cast<void*>(ctx.Rsp), &mbi, sizeof mbi)) high = reinterpret_cast<std::uintptr_t>(mbi.BaseAddress) + mbi.RegionSize;
			wsprintfA(line, "LB_HANGALL thread %lu rip=%I64X rsp=%I64X\n", ids[t], ctx.Rip, ctx.Rsp); HangRaw(line);
			const auto* sp = reinterpret_cast<const std::uint64_t*>(ctx.Rsp);
			int shown = 0;
			for (int k = -1; k < 65536 && shown < (ids[t] == g_main_thread_id ? 400 : 28); ++k) {
				if (k >= 0 && high != 0 && reinterpret_cast<std::uintptr_t>(sp + k + 1) > high) break;
				const std::uint64_t v = k < 0 ? ctx.Rip : sp[k];
				const HangRange* r = HangFind(v);
				if (r == nullptr) continue;
				wsprintfA(line, "LB_HANGALL   [%d] %s+0x%I64X\n", k, r->name, v - r->begin + r->text_vm); HangRaw(line);
				++shown;
			}
		}
		for (int t = 0; t < count; ++t) { ResumeThread(hs[t]); CloseHandle(hs[t]); }
	}
}
// From a breakpoint: another thread looks, so that the one that waits here is seen too.
inline void HangAllFromHere()
{
	HangSnapshotRanges();
	const HANDLE done = CreateThread(nullptr, 0, [](LPVOID) -> DWORD { HangAllNow(-1); return 0; }, nullptr, 0, nullptr);
	if (done) { WaitForSingleObject(done, 5000); CloseHandle(done); }
}

// LogicBridge R579: on request of the LogicBridge Manager, through an event of this user's session.
inline DWORD WINAPI StacksOnRequest(LPVOID)
{
	wchar_t name[64]; wsprintfW(name, L"Local\\LogicBridge.Stacks.%lu", GetCurrentProcessId());
	const HANDLE asked = CreateEventW(nullptr, FALSE, FALSE, name);
	if (asked == nullptr) return 0;
	for (int n = 1; WaitForSingleObject(asked, INFINITE) == WAIT_OBJECT_0; ++n) {
		// (the list of images is behind a lock that the thread in trouble may hold: then the last list is used)
		if (const HANDLE list = CreateThread(nullptr, 0, [](LPVOID) -> DWORD { HangSnapshotRanges(); return 0; }, nullptr, 0, nullptr)) { WaitForSingleObject(list, 1500); CloseHandle(list); }
		HangRaw("LB_STACKS on request\n"); HangAllNow(n); Sleep(1000);
	}
	return 0;
}

// LB_SAMPLE_MAIN=<from s>:<to s>[:<interval ms>]: a sampling profiler of the main thread. Every interval (default 1 ms, minimum 0.05 ms)
// the main thread is suspended, its rip and the first 24 code addresses on its stack are kept (no heap use while it
// is suspended), and it runs on. At the end the leaf addresses and the addresses on the stacks (each counted once per
// sample) are printed as image+offset with their counts, most frequent first (LB_SAMPLE_LEAF / LB_SAMPLE_STACK).
// Stack addresses are found by scanning, so some are stale; the leaf counts are exact. Diagnostics only.
// lbsys_sample_thread(id): the guest names the thread the profiler samples (diagnostics; LB_SAMPLE_DISPLAYLINK).
inline std::atomic<DWORD> g_sample_thread_request{0};
LB_SYSV inline void SampleThreadRequest(std::uint32_t id) { DWORD none = 0; g_sample_thread_request.compare_exchange_strong(none, id); }
constexpr int kSampleMax = 30000, kSampleDepth = 40;
inline std::uint64_t g_samples[kSampleMax][kSampleDepth + 1];
inline DWORD WINAPI SampleMainThread(LPVOID)
{
	char spec[128] = ""; GetEnvironmentVariableA("LB_SAMPLE_MAIN", spec, sizeof spec);
	double from = std::atof(spec), to = from + 2; double interval = 1.0;
	if (const char* c = std::strchr(spec, ':')) { to = std::atof(c + 1); if (const char* d = std::strchr(c + 1, ':')) {
		const double ms = std::atof(d + 1);
		if (ms > 0 && ms <= 60000) interval = (std::max)(0.05, ms);
	} }
	const ULONGLONG start = GetTickCount64();
	while (GetTickCount64() - start + 1000 < static_cast<ULONGLONG>(from * 1000)) { HangSnapshotRanges(); Sleep(1000); }
	HangSnapshotRanges();
	while (GetTickCount64() - start < static_cast<ULONGLONG>(from * 1000)) Sleep(5);
	// The thread to sample: LB_SAMPLE_THREAD=<id>, else the one that used the most CPU time in the first 300 ms
	// (the guest's main thread is not necessarily the process's first thread).
	DWORD target = 0;
	if (const char* want = std::getenv("LB_SAMPLE_THREAD")) target = static_cast<DWORD>(std::atoi(want));
	if (target == 0 && std::getenv("LB_SAMPLE_DISPLAYLINK")) {
		for (int i = 0; i < 200 && g_sample_thread_request.load() == 0; ++i) Sleep(50);
		target = g_sample_thread_request.load();
		char line[96]; wsprintfA(line, "LB_SAMPLE thread %lu (named by the guest)\n", target); HangRaw(line);
	}
	if (target == 0) {
		struct T { DWORD id; HANDLE h; ULONGLONG cpu; };
		std::vector<T> threads;
		HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
		THREADENTRY32 te{}; te.dwSize = sizeof te;
		auto cpu = [](HANDLE th) { FILETIME a, b, k, u; if (!GetThreadTimes(th, &a, &b, &k, &u)) return 0ull;
			return (static_cast<ULONGLONG>(k.dwHighDateTime) << 32 | k.dwLowDateTime) + (static_cast<ULONGLONG>(u.dwHighDateTime) << 32 | u.dwLowDateTime); };
		if (snap != INVALID_HANDLE_VALUE && Thread32First(snap, &te)) do {
			if (te.th32OwnerProcessID != GetCurrentProcessId() || te.th32ThreadID == GetCurrentThreadId()) continue;
			if (HANDLE th = OpenThread(THREAD_QUERY_INFORMATION, FALSE, te.th32ThreadID)) threads.push_back({te.th32ThreadID, th, cpu(th)});
		} while (Thread32Next(snap, &te));
		if (snap != INVALID_HANDLE_VALUE) CloseHandle(snap);
		// The guest's main thread has done the most work by then (the whole start of the application).
		// LB_SAMPLE_BUSIEST=1: instead the thread other than the main thread that uses the most CPU during one second.
		const bool busiest = std::getenv("LB_SAMPLE_BUSIEST") != nullptr;
		if (busiest) Sleep(1000);
		ULONGLONG best = 0;
		for (auto& t : threads) {
			const ULONGLONG used = busiest ? cpu(t.h) - t.cpu : t.cpu;
			if (!(busiest && t.id == g_main_thread_id) && used > best) { best = used; target = t.id; }
			CloseHandle(t.h);
		}
		char line[128]; wsprintfA(line, "LB_SAMPLE thread %lu (%I64u ms ms CPU in all; main %lu)\n", target, best / 10000, g_main_thread_id); HangRaw(line);
	}
	HANDLE h = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, target);
	if (h == nullptr) return 0;
	LARGE_INTEGER freq; QueryPerformanceFrequency(&freq);
	int n = 0;
	while (GetTickCount64() - start < static_cast<ULONGLONG>(to * 1000) && n < kSampleMax) {
		if (SuspendThread(h) != static_cast<DWORD>(-1)) {
			CONTEXT ctx{}; ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
			if (GetThreadContext(h, &ctx)) {
				std::uint64_t* out = g_samples[n];
				std::memset(out, 0, sizeof(g_samples[0]));
				out[0] = ctx.Rip;
				MEMORY_BASIC_INFORMATION mbi{}; std::uintptr_t high = 0;
				if (VirtualQuery(reinterpret_cast<void*>(ctx.Rsp), &mbi, sizeof mbi)) high = reinterpret_cast<std::uintptr_t>(mbi.BaseAddress) + mbi.RegionSize;
				const auto* sp = reinterpret_cast<const std::uint64_t*>(ctx.Rsp);
				int got = 1;
				// LB_SAMPLE_FP=1: the frame-pointer chain (rbp) instead of a scan of the stack: exact callers of
				// code built with frame pointers (the guest's), read with ReadProcessMemory so a bad pointer is harmless.
				static const bool framePointers = std::getenv("LB_SAMPLE_FP") != nullptr;
				if (framePointers) {
					std::uint64_t fp = ctx.Rbp;
					for (int d = 0; d < 64 && got <= kSampleDepth && fp != 0 && (fp & 7) == 0; ++d) {
						std::uint64_t frame[2] = {0, 0}; SIZE_T read = 0;
						if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(fp), frame, sizeof frame, &read) || read != sizeof frame) break;
						if (frame[1] == 0) break;
						if (HangFind(frame[1]) != nullptr) out[got++] = frame[1];
						if (frame[0] <= fp) break;
						fp = frame[0];
					}
					++n; ResumeThread(h); goto sampled;
				}
				// LB_SAMPLE_GUEST=1: only the guest's code (Mach-O images) on the stack, so waits show their guest caller.
				static const bool guestOnly = std::getenv("LB_SAMPLE_GUEST") != nullptr;
				for (int k = 0; k < 16384 && got <= kSampleDepth; ++k) {
					if (high != 0 && reinterpret_cast<std::uintptr_t>(sp + k + 1) > high) break;
					const HangRange* r = HangFind(sp[k]);
					if (r != nullptr && (!guestOnly || r->text_vm != 0)) out[got++] = sp[k];
				}
				++n;
			}
			ResumeThread(h);
		}
		sampled:
		// A busy wait (the default timer resolution is 15.6 ms); diagnostics only.
		LARGE_INTEGER t0, t1; QueryPerformanceCounter(&t0);
		do { SwitchToThread(); QueryPerformanceCounter(&t1); } while ((t1.QuadPart - t0.QuadPart) * 1000 < freq.QuadPart * interval);
	}
	CloseHandle(h);
	// Counted after the sampling, with the heap free to use.
	std::unordered_map<std::uint64_t, int> leaf, stack;
	for (int i = 0; i < n; ++i) {
		leaf[g_samples[i][0]]++;
		std::uint64_t seen[kSampleDepth + 1]; int ns = 0;
		for (int k = 0; k <= kSampleDepth && g_samples[i][k]; ++k) {
			bool dup = false; for (int j = 0; j < ns; ++j) if (seen[j] == g_samples[i][k]) dup = true;
			if (dup) continue; seen[ns++] = g_samples[i][k]; stack[g_samples[i][k]]++;
		}
	}
	auto print = [&](const char* tag, std::unordered_map<std::uint64_t, int>& m, int top) {
		std::vector<std::pair<int, std::uint64_t>> v; for (auto& [a, c] : m) v.push_back({c, a});
		std::sort(v.rbegin(), v.rend());
		char line[256];
		for (int i = 0; i < top && i < static_cast<int>(v.size()); ++i) {
			const HangRange* r = HangFind(v[i].second);
			if (r) wsprintfA(line, "%s %d %s+0x%I64X\n", tag, v[i].first, r->name, v[i].second - r->begin + r->text_vm);
			else wsprintfA(line, "%s %d ?%I64X\n", tag, v[i].first, v[i].second);
			HangRaw(line);
		}
	};
	char line[128]; wsprintfA(line, "LB_SAMPLE %d samples of the main thread\n", n); HangRaw(line);
	print("LB_SAMPLE_LEAF", leaf, 60);
	print("LB_SAMPLE_STACK", stack, 200);
	// LB_SAMPLE_FOCUS=<image name>: the stacks of up to 40 samples whose leaf is in that image (who calls it).
	if (const char* focus = std::getenv("LB_SAMPLE_FOCUS")) {
		int shown = 0;
		static const int focusMax = std::getenv("LB_SAMPLE_FOCUS_MAX") ? std::atoi(std::getenv("LB_SAMPLE_FOCUS_MAX")) : 40;
		for (int i = 0; i < n && shown < focusMax; ++i) {
			const HangRange* r0 = HangFind(g_samples[i][0]);
			if (!r0 || (std::strcmp(focus, "*") != 0 && !std::strstr(r0->name, focus))) continue;
			++shown;
			std::string text = "LB_SAMPLE_FOCUS";
			for (int k = 0; k <= kSampleDepth && g_samples[i][k]; ++k) {
				const HangRange* r = HangFind(g_samples[i][k]);
				char part[96];
				if (r) wsprintfA(part, " %s+0x%I64X", r->name, g_samples[i][k] - r->begin + r->text_vm); else wsprintfA(part, " ?");
				text += part;
			}
			text += "\n"; HangRaw(text.c_str());
		}
	}
	return 0;
}


// ---------------------------------------------------------------- slow moments of a real session
// lb_slow_watch(busy, ms): the calling thread keeps in *busy a number that is not 0 while it works on something (another one each time) and 0 while it
// waits. Work that takes longer than ms is looked at from then on, every 5 ms, until it is done; then LB_SLOW <ms> and up to 60 of the stacks (as the
// profiler prints them: LB_SAMPLE_FOCUS @<microseconds> <image>+<offset>...) go into the log, of the first 40 such moments. While the thread is held only
// its registers and its stack are copied: no lock is taken and nothing is allocated, whatever it was in the middle of.
struct SlowWatch { const volatile std::uint64_t* busy; std::uint32_t limit; DWORD thread; };
inline DWORD WINAPI SlowWatchThread(LPVOID given)
{
	const SlowWatch w = *static_cast<SlowWatch*>(given);
	constexpr int kStack = 96 * 1024, kMost = 600, kDepth = 64;
	auto* copy = static_cast<char*>(VirtualAlloc(nullptr, kStack, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
	auto* pcs = static_cast<std::uint64_t (*)[kDepth + 1]>(VirtualAlloc(nullptr, sizeof(std::uint64_t) * kMost * (kDepth + 1), MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
	HANDLE h = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, w.thread);
	if (copy == nullptr || pcs == nullptr || h == nullptr) return 0;
	LARGE_INTEGER freq; QueryPerformanceFrequency(&freq);
	const auto us = [&] { LARGE_INTEGER t; QueryPerformanceCounter(&t); return static_cast<std::uint64_t>(static_cast<double>(t.QuadPart) * 1e6 / static_cast<double>(freq.QuadPart)); };
	const auto guest = [](const HangRange* r) { return r != nullptr && r->text_vm != 0; };
	Sleep(15000); // (the start of the application is long and known)
	std::uint64_t seen = 0, since = 0, ranges = 0;
	for (int shown = 0; shown < 40;) {
		Sleep(20);
		const std::uint64_t now = *w.busy;
		if (now == 0 || now != seen || lb_menu_open.load()) { seen = now; since = us(); continue; }
		if (us() - since < w.limit * 1000ull) continue;
		if (ranges == 0 || us() - ranges > 30000000) { HangSnapshotRanges(); ranges = us(); }
		int n = 0;
		while (*w.busy == seen && us() - since < 20000000) {
			if (n < kMost && SuspendThread(h) != static_cast<DWORD>(-1)) {
				CONTEXT ctx{}; ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER; std::size_t held = 0;
				MEMORY_BASIC_INFORMATION mbi{};
				if (GetThreadContext(h, &ctx) && VirtualQuery(reinterpret_cast<void*>(ctx.Rsp), &mbi, sizeof mbi)) {
					held = (std::min)(static_cast<std::size_t>(kStack), static_cast<std::size_t>(reinterpret_cast<std::uintptr_t>(mbi.BaseAddress) + mbi.RegionSize - ctx.Rsp));
					SIZE_T read = 0; if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(ctx.Rsp), copy, held, &read)) held = 0;
				}
				ResumeThread(h);
				if (held != 0) {
					const auto word = [&](std::uint64_t at) { return *reinterpret_cast<const std::uint64_t*>(copy + (at - ctx.Rsp)); };
					const std::uint64_t end = ctx.Rsp + held; std::uint64_t* out = pcs[n]; std::memset(out, 0, sizeof(pcs[0]));
					out[0] = us(); out[1] = ctx.Rip; int got = 2; std::uint64_t fp = ctx.Rbp;
					if (!guest(HangFind(ctx.Rip))) { // (the host or Windows: its return addresses as far as the stack shows them, then the guest's frame that called)
						fp = 0;
						for (std::uint64_t at = ctx.Rsp & ~7ull; at + 16 <= end; at += 8) {
							if (at < ctx.Rsp) continue;
							const std::uint64_t v = word(at); const HangRange* r = HangFind(v);
							if (guest(r) ) { if (got < kDepth) out[got++] = v; }
							else if (r != nullptr && got < 8) out[got++] = v;
							if (v > at && v + 16 <= end && (v & 15) == 0 && guest(HangFind(word(at + 8)))) { fp = at; break; }
							if (got > 12) break;
						}
					}
					for (int d = 0; d < 200 && got <= kDepth && fp >= ctx.Rsp && fp + 16 <= end && (fp & 7) == 0; ++d) {
						const std::uint64_t up = word(fp), back = word(fp + 8);
						if (HangFind(back) != nullptr) out[got++] = back;
						if (up <= fp) break;
						fp = up;
					}
					++n;
				}
			}
			Sleep(n < 200 ? 4 : 20);
		}
		char line[160]; wsprintfA(line, "LB_SLOW %u ms at %I64u: %d stacks\n", static_cast<unsigned>((us() - since) / 1000), since / 1000, n); HangRaw(line); ++shown;
		const int step = n > 60 ? (n + 59) / 60 : 1;
		for (int i = 0; i < n; i += step) {
			std::string text = "LB_SAMPLE_FOCUS"; char part[128]; wsprintfA(part, " @%I64u", pcs[i][0]); text += part;
			for (int k = 1; k <= kDepth && pcs[i][k]; ++k) {
				const HangRange* r = HangFind(pcs[i][k]);
				if (r) wsprintfA(part, " %s+0x%I64X", r->name, pcs[i][k] - r->begin + r->text_vm); else wsprintfA(part, " ?");
				text += part;
			}
			text += "\n"; HangRaw(text.c_str());
		}
		seen = 0;
	}
	return 0;
}
struct NoteText { std::wstring title, body; };
inline DWORD WINAPI NoteThread(LPVOID p)
{
	const std::unique_ptr<NoteText> note(static_cast<NoteText*>(p));
	wchar_t desktop[64] = L""; DWORD need = 0;
	GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()), UOI_NAME, desktop, sizeof desktop, &need);
	std::fprintf(stderr, "LB_USER_NOTE shown=%d\n", _wcsicmp(desktop, L"Default") == 0);
	if (_wcsicmp(desktop, L"Default") != 0) return 0;
	struct Data { DWORD size; HWND window; UINT id, flags, message; HICON icon; WCHAR tip[128]; DWORD state, state_mask; WCHAR info[256]; UINT version; WCHAR title[64]; DWORD info_flags; GUID guid; HICON balloon; };
	using Notify = BOOL (WINAPI*)(DWORD, Data*);
	const HMODULE shell = LoadLibraryW(L"shell32.dll");
	const Notify notify = shell ? reinterpret_cast<Notify>(GetProcAddress(shell, "Shell_NotifyIconW")) : nullptr;
	const HWND window = CreateWindowExW(0, L"STATIC", L"Logic Pro", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, GetModuleHandleW(nullptr), nullptr);
	if (notify == nullptr || window == nullptr) return 0;
	static std::atomic<UINT> next{100};
	Data d{}; d.size = sizeof d; d.window = window; d.id = next++; d.flags = 2 /* icon */ | 4 /* tip */ | 0x10 /* info */;
	d.icon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
	d.balloon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), 0));
	d.info_flags = d.balloon ? (4 /* own picture */ | 0x20 /* large */) : 0;
	wcscpy_s(d.tip, L"Logic Pro"); wcsncpy_s(d.title, note->title.c_str(), _TRUNCATE); wcsncpy_s(d.info, note->body.empty() ? L" " : note->body.c_str(), _TRUNCATE);
	if (notify(0 /* add */, &d)) {
		const ULONGLONG end = GetTickCount64() + 12000;
		for (ULONGLONG now; (now = GetTickCount64()) < end;) {
			MsgWaitForMultipleObjects(0, nullptr, FALSE, static_cast<DWORD>(end - now), QS_ALLINPUT);
			for (MSG m; PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE);) DispatchMessageW(&m);
		}
		notify(2 /* delete */, &d);
	}
	DestroyWindow(window); if (d.icon) DestroyIcon(d.icon); if (d.balloon) DestroyIcon(d.balloon);
	return 0;
}
LB_SYSV inline void UserNote(const char* title, const char* body)
{
	const auto wide = [](const char* s) { const int n = s ? MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0) : 0; std::wstring w(n > 0 ? n - 1 : 0, L'\0'); if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s, -1, w.data(), n); return w; };
	auto* note = new NoteText{wide(title), wide(body)};
	if (const HANDLE t = CreateThread(nullptr, 0, NoteThread, note, 0, nullptr)) CloseHandle(t); else delete note;
}
LB_SYSV inline void SlowWatchStart(const std::uint64_t* busy, std::uint32_t ms)
{
	static SlowWatch w; static std::atomic<bool> once{false};
	if (busy == nullptr || ms == 0 || once.exchange(true)) return;
	w = {busy, ms, GetCurrentThreadId()};
	if (HANDLE h = CreateThread(nullptr, 0, SlowWatchThread, &w, 0, nullptr)) CloseHandle(h);
}

// ---------------------------------------------------------------- debugging: a code breakpoint
// LB_BREAK="<image file name>+0x<offset>": when guest code reaches that instruction, its registers, the 64 bytes at
// each register that points to readable memory and malloc_size() of those are printed (LB_BREAK_HIT), at most
// LB_BREAK_COUNT times (default 3); then it runs on. Armed as soon as the image is loaded (polled twice a second).
// Diagnostics only: int3 patched into the guest's code, put back for one single step after each hit.
LB_SYSV inline void DebugWatch(void* addr, int len);
inline std::atomic<std::uintptr_t> g_break_addr{0};
inline std::atomic<int> g_break_left{3};
inline std::uint8_t g_break_orig = 0;
inline void BreakPatch(bool arm)
{
	auto* code = reinterpret_cast<std::uint8_t*>(g_break_addr.load());
	DWORD old = 0;
	if (!VirtualProtect(code, 1, PAGE_EXECUTE_READWRITE, &old)) return;
	*code = arm ? 0xCC : g_break_orig;
	VirtualProtect(code, 1, old, &old);
	FlushInstructionCache(GetCurrentProcess(), code, 1);
}
inline LONG CALLBACK BreakHandler(EXCEPTION_POINTERS* info)
{
	const auto code = info->ExceptionRecord->ExceptionCode;
	auto* c = info->ContextRecord;
	static thread_local bool stepping = false;
	// Windows reports an int3 at its own address (the context's Rip is already moved back)
	if (code == EXCEPTION_BREAKPOINT && g_break_addr != 0 &&
		(c->Rip == g_break_addr || c->Rip == g_break_addr + 1)) {
		c->Rip = g_break_addr;
		const struct { const char* n; DWORD64 v; } regs[] = {
			{"rax", c->Rax}, {"rbx", c->Rbx}, {"rcx", c->Rcx}, {"rdx", c->Rdx}, {"rsi", c->Rsi}, {"rdi", c->Rdi}, {"rbp", c->Rbp},
			{"rsp", c->Rsp}, {"r8", c->R8}, {"r9", c->R9}, {"r10", c->R10}, {"r11", c->R11}, {"r12", c->R12}, {"r13", c->R13},
			{"r14", c->R14}, {"r15", c->R15}};
		// LB_BREAK_IF="<reg>=<hex>[;<reg>=<hex>]": a hit counts only when the registers have those values
		if (const char* cond = std::getenv("LB_BREAK_IF")) {
			bool match = true;
			for (const char* q = cond; q && *q && match; ) {
				const char* eq = std::strchr(q, '='); if (!eq) break;
				const std::string reg(q, eq);
				const auto want = std::strtoull(eq + 1, nullptr, 16);
				for (const auto& r : regs) if (reg == r.n && r.v != want) match = false;
				q = std::strchr(eq, ';'); if (q) ++q;
			}
			if (!match) { BreakPatch(false); c->EFlags |= 0x100; stepping = true; return EXCEPTION_CONTINUE_EXECUTION; }
		}
		std::fprintf(stderr, "LB_BREAK_HIT at %llx thread %lu\n", static_cast<unsigned long long>(c->Rip), GetCurrentThreadId());
		for (const auto& r : regs) {
			std::fprintf(stderr, "LB_BREAK_REG %s=%llx", r.n, static_cast<unsigned long long>(r.v));
			MEMORY_BASIC_INFORMATION mbi{};
			const auto* p = reinterpret_cast<const std::uint8_t*>(r.v);
			if (r.v > 0x10000 && VirtualQuery(p, &mbi, sizeof mbi) && mbi.State == MEM_COMMIT && (mbi.Protect & (PAGE_NOACCESS | PAGE_GUARD)) == 0 &&
				p + 64 <= static_cast<const std::uint8_t*>(mbi.BaseAddress) + mbi.RegionSize) {
				for (const auto& im : lb_objc4::Images())
					if (reinterpret_cast<std::uintptr_t>(im.header) == r.v) std::fprintf(stderr, " image=%s", im.path ? im.path : "?");
				std::fprintf(stderr, " msize=%zu mem=", lb_objc4::MallocSize(p));
				for (int k = 0; k < 64; ++k) std::fprintf(stderr, "%02x%s", p[k], (k % 8) == 7 ? " " : "");
			}
			std::fprintf(stderr, "\n");
		}
		{
			double x[4]; std::memcpy(&x[0], &c->Xmm0, 8); std::memcpy(&x[1], &c->Xmm1, 8); std::memcpy(&x[2], &c->Xmm2, 8); std::memcpy(&x[3], &c->Xmm3, 8);
			std::fprintf(stderr, "LB_BREAK_XMM x0=%.17g x1=%.17g x2=%.17g x3=%.17g\n", x[0], x[1], x[2], x[3]);
		}
		lb_objc4::DumpFault(*c, lb_objc4::FaultRanges()); // (with the async callers, as the report of a crash has them)
		lb_objc4::DumpGuestStack(reinterpret_cast<const std::uint64_t*>(c->Rsp), 512, c->Rip);
		// LB_BREAK_SET="r13=<hex>": the register gets that value, to see what the report of a crash says
		if (const char* set = std::getenv("LB_BREAK_SET")) if (std::strncmp(set, "r13=", 4) == 0) c->R13 = std::strtoull(set + 4, nullptr, 16);
		// LB_BREAK_WATCH="<reg>+0x<off>:<len>": a write watch (lb_debug_watch) on that address from here on
		if (const char* w = std::getenv("LB_BREAK_WATCH")) {
			const char* plus = std::strchr(w, '+'); const char* colon = std::strchr(w, ':');
			if (plus != nullptr) {
				const std::string reg(w, plus);
				for (const auto& r : regs)
					if (reg == r.n) {
						void* at = reinterpret_cast<void*>(r.v + std::strtoull(plus + 1, nullptr, 16));
						std::fprintf(stderr, "LB_BREAK_WATCH %p\n", at);
						DebugWatch(at, colon ? std::atoi(colon + 1) : 8);
					}
			}
		}
		std::fflush(stderr);
		if (std::getenv("LB_BREAK_ALL") != nullptr) HangAllFromHere();
		BreakPatch(false);
		if (g_break_left.fetch_sub(1) > 1) { c->EFlags |= 0x100; stepping = true; }
		return EXCEPTION_CONTINUE_EXECUTION;
	}
	if (code == EXCEPTION_SINGLE_STEP && stepping) {
		stepping = false;
		BreakPatch(true);
		return EXCEPTION_CONTINUE_EXECUTION;
	}
	return EXCEPTION_CONTINUE_SEARCH;
}
inline DWORD WINAPI BreakArmThread(LPVOID)
{
	const char* spec = std::getenv("LB_BREAK");
	const char* plus = spec ? std::strchr(spec, '+') : nullptr;
	if (plus == nullptr) return 0;
	const std::string image(spec, plus);
	const auto offset = std::strtoull(plus + 1, nullptr, 16);
	if (const char* n = std::getenv("LB_BREAK_COUNT")) g_break_left = std::atoi(n);
	for (int tries = 0; tries < 600; ++tries) {
		for (const auto& im : lb_objc4::Images()) {
			const char* name = im.path ? std::strrchr(im.path, '/') : nullptr;
			name = name ? name + 1 : im.path;
			if (name == nullptr) continue;
			std::string spaced(image); for (auto& ch : spaced) if (ch == '_') ch = ' '; // "Logic_Pro" for "Logic Pro"
			if (image != name && spaced != name) continue;
			g_break_addr = reinterpret_cast<std::uintptr_t>(im.header) + offset;
			g_break_orig = *reinterpret_cast<const std::uint8_t*>(g_break_addr.load());
			AddVectoredExceptionHandler(1, &BreakHandler);
			BreakPatch(true);
			std::fprintf(stderr, "LB_BREAK armed %s+0x%llx at %llx\n", image.c_str(), static_cast<unsigned long long>(offset),
				static_cast<unsigned long long>(g_break_addr.load()));
			return 0;
		}
		Sleep(500);
	}
	return 0;
}
// Called once, from main(). (R581: these were started by constructors of the program. A thread that starts while others of them have still to run meets a mutex
// that is made anew under its hands, and the program then waited for ever, before its first window. With two such threads about 3 of 100 starts hung or crashed.)
inline void StartWatchers()
{
	const auto start = [](LPTHREAD_START_ROUTINE f, SIZE_T size = 0, DWORD flags = 0) { if (const HANDLE h = CreateThread(nullptr, size, f, nullptr, flags, nullptr)) CloseHandle(h); };
	start(StacksOnRequest, 1 << 16, STACK_SIZE_PARAM_IS_A_RESERVATION);
	if (std::getenv("LB_HANG_DUMP")) start(HangDumpThread);
	if (std::getenv("LB_HANG_ALL")) start(HangAllThread);
	if (std::getenv("LB_SAMPLE_MAIN")) start(SampleMainThread);
	if (std::getenv("LB_BREAK")) start(BreakArmThread);
}

// ---------------------------------------------------------------- debugging: a data watchpoint
// lb_debug_watch(address, length): hardware breakpoint (DR0, write) on every thread of the process, re-applied to new
// threads by a watcher; each write is reported with the writer's guest stack (LB_WATCH_HIT). Diagnostics only.
inline std::atomic<std::uintptr_t> g_watch_addr{0};
inline std::atomic<int> g_watch_len{8};
inline LONG CALLBACK WatchHandler(EXCEPTION_POINTERS* info)
{
	if (info->ExceptionRecord->ExceptionCode != EXCEPTION_SINGLE_STEP || (info->ContextRecord->Dr6 & 1) == 0)
		return EXCEPTION_CONTINUE_SEARCH;
	auto* c = info->ContextRecord;
	std::fprintf(stderr, "LB_WATCH_HIT addr=%p value=%016llx thread=%lu rip=%llx\n", reinterpret_cast<void*>(g_watch_addr.load()),
		static_cast<unsigned long long>(*reinterpret_cast<volatile std::uint64_t*>(g_watch_addr.load())), GetCurrentThreadId(),
		static_cast<unsigned long long>(c->Rip));
	lb_objc4::DumpGuestStack(reinterpret_cast<const std::uint64_t*>(c->Rsp), 256, c->Rip);
	std::fflush(stderr);
	c->Dr6 = 0;
	return EXCEPTION_CONTINUE_EXECUTION;
}
LB_SYSV inline void DebugWatch(void* addr, int len);
// LB_WATCH_ALLOC (see darling_windows_malloc): the watch on the newest block of the size
extern "C" inline void lb_watch_alloc_hook(void* address, std::size_t bytes)
{
	static const char* spec = std::getenv("LB_WATCH_ALLOC");
	if (spec == nullptr || address == nullptr) return;
	static const std::size_t size = std::strtoull(spec, nullptr, 10);
	if (bytes != size) return;
	// LB_WATCH_ALLOC_NTH=n: only the n-th block of the size (counted from 1) gets the watch, and keeps it
	static const int nth = std::getenv("LB_WATCH_ALLOC_NTH") ? std::atoi(std::getenv("LB_WATCH_ALLOC_NTH")) : 0;
	static std::atomic<int> seen{0};
	const int index = ++seen;
	if (nth > 0 && index != nth) return;
	const char* c1 = std::strchr(spec, ':');
	const std::size_t offset = c1 ? std::strtoull(c1 + 1, nullptr, 16) : 0;
	const char* c2 = c1 ? std::strchr(c1 + 1, ':') : nullptr;
	const int length = c2 ? std::atoi(c2 + 1) : 8;
	std::fprintf(stderr, "LB_WATCH_ALLOC block %p (%zu bytes)\n", address, bytes);
	{
		std::uint64_t here = 0;
		lb_objc4::DumpGuestStack(&here, 160, 0);
	}
	DebugWatch(static_cast<char*>(address) + offset, length);
}
inline void WatchApplyAll()
{
	const std::uintptr_t addr = g_watch_addr.load();
	const int len = g_watch_len.load();
	const DWORD self = GetCurrentThreadId(), pid = GetCurrentProcessId();
	HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
	if (snap == INVALID_HANDLE_VALUE) return;
	THREADENTRY32 te{sizeof te};
	for (BOOL ok = Thread32First(snap, &te); ok; ok = Thread32Next(snap, &te)) {
		if (te.th32OwnerProcessID != pid || te.th32ThreadID == self) continue;
		HANDLE t = OpenThread(THREAD_GET_CONTEXT | THREAD_SET_CONTEXT | THREAD_SUSPEND_RESUME, FALSE, te.th32ThreadID);
		if (!t) continue;
		if (SuspendThread(t) != static_cast<DWORD>(-1)) {
			CONTEXT ctx{}; ctx.ContextFlags = CONTEXT_DEBUG_REGISTERS;
			if (GetThreadContext(t, &ctx) && ctx.Dr0 != addr) {
				ctx.Dr0 = addr;
				const DWORD64 lenBits = len == 8 ? 2 : len == 4 ? 3 : len == 2 ? 1 : 0;
				ctx.Dr7 = (ctx.Dr7 & ~0xF0003ull) | 1 | (1ull << 16) | (lenBits << 18); // L0, RW0 = write, LEN0
				SetThreadContext(t, &ctx);
			}
			ResumeThread(t);
		}
		CloseHandle(t);
	}
	CloseHandle(snap);
}
LB_SYSV inline void DebugWatch(void* addr, int len)
{
	if (addr == nullptr) return;
	static std::once_flag once;
	g_watch_addr = reinterpret_cast<std::uintptr_t>(addr); g_watch_len = len;
	std::fprintf(stderr, "LB_WATCH_SET addr=%p len=%d value=%016llx\n", addr, len, static_cast<unsigned long long>(*static_cast<std::uint64_t*>(addr)));
	std::call_once(once, [] {
		AddVectoredExceptionHandler(1, &WatchHandler);
		CreateThread(nullptr, 0, [](LPVOID) -> DWORD { for (;;) { WatchApplyAll(); Sleep(20); } }, nullptr, 0, nullptr);
	});
	WatchApplyAll();
}

// ---------------------------------------------------------------- files, temp names, multibyte, regex
LB_SYSV inline int Mkostemp(char* tmpl, int) { return darling_windows_mkstemp(tmpl); }
LB_SYSV inline char* Mktemp(char* tmpl)
{
	if (tmpl == nullptr) return nullptr;
	static const char chars[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
	std::random_device d;
	for (char* p = tmpl + std::strlen(tmpl); p > tmpl && p[-1] == 'X'; --p) p[-1] = chars[d() % 62];
	return tmpl;
}
// mkpath_np as in Libc: create the path itself; only when a component is missing (ENOENT) create the parent first,
// recursively. Existing ancestors are never touched, so the virtual "/Volumes" root is not created. Returns 0 when it
// created the directory, EEXIST when it already was a directory, otherwise the errno (ENOTDIR for a file there).
inline int MkpathRecursive(const std::string& path, unsigned mode)
{
	if (darling_windows_mkdir(path.c_str(), static_cast<int>(mode)) == 0) return 0;
	int err = *darling_windows_errno();
	if (err == 17 /* EEXIST */) {
		darling_darwin_stat st{};
		if (darling_windows_stat(path.c_str(), &st) == 0 && (st.st_mode & 0xF000) != 0x4000) return 20; // ENOTDIR
		return 17;
	}
	if (err != kENOENT) return err;
	std::size_t end = path.find_last_not_of('/');
	if (end == std::string::npos) return err;
	const std::size_t slash = path.find_last_of('/', end);
	if (slash == std::string::npos || slash == 0) return err;
	const int parent = MkpathRecursive(path.substr(0, slash), mode | 0300);
	if (parent != 0 && parent != 17) return parent;
	if (darling_windows_mkdir(path.c_str(), static_cast<int>(mode)) == 0) return 0;
	err = *darling_windows_errno();
	return err;
}
LB_SYSV inline int MkpathNp(const char* path, unsigned mode)
{
	if (path == nullptr || *path == 0) { SetErrno(kENOENT); return kENOENT; }
	const int r = MkpathRecursive(path, mode);
	if (r != 0) SetErrno(r);
	return r;
}
LB_SYSV inline FILE* Tmpfile() { FILE* f = nullptr; return tmpfile_s(&f) == 0 ? f : nullptr; }
LB_SYSV inline FILE* Fdopen(int, const char*) { SetErrno(kENOSYS); return nullptr; }
LB_SYSV inline FILE* Freopen(const char*, const char*, FILE*) { SetErrno(kENOSYS); return nullptr; }
LB_SYSV inline int SemClose(void*) { SetErrno(kENOSYS); return -1; }
LB_SYSV inline int SemUnlink(const char*) { SetErrno(kENOSYS); return -1; }
LB_SYSV inline int Pause() { for (;;) Sleep(INFINITE); }
// UTF-8 (the only locale encoding here); Darwin's wchar_t is a 32-bit code point.
inline int Utf8Decode(const unsigned char* s, std::size_t n, std::uint32_t* out)
{
	if (n == 0) return -2;
	const unsigned c = s[0];
	int len = c < 0x80 ? 1 : (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : -1;
	if (len < 0) return -1;
	if (static_cast<std::size_t>(len) > n) return -2;
	std::uint32_t v = len == 1 ? c : c & (0x7F >> len);
	for (int k = 1; k < len; ++k) { if ((s[k] & 0xC0) != 0x80) return -1; v = v << 6 | (s[k] & 0x3F); }
	if (out) *out = v;
	return len;
}
LB_SYSV inline int Mblen(const char* s, std::size_t n)
{
	if (s == nullptr) return 0;
	if (*s == 0) return 0;
	const int r = Utf8Decode(reinterpret_cast<const unsigned char*>(s), n, nullptr);
	if (r < 0) { SetErrno(92); return -1; }
	return r;
}
LB_SYSV inline std::size_t Mbrtowc(std::uint32_t* pwc, const char* s, std::size_t n, void*)
{
	if (s == nullptr) return 0;
	std::uint32_t v = 0;
	const int r = Utf8Decode(reinterpret_cast<const unsigned char*>(s), n, &v);
	if (r == -2) return static_cast<std::size_t>(-2);
	if (r < 0) { SetErrno(92); return static_cast<std::size_t>(-1); }
	if (pwc) *pwc = v;
	return v == 0 ? 0 : static_cast<std::size_t>(r);
}
// POSIX regex is not built in yet: regcomp reports REG_ENOSYS so callers take their fallback.
LB_SYSV inline int Regcomp(void*, const char*, int) { return 17; /* REG_ENOSYS */ }
LB_SYSV inline int Regexec(const void*, const char*, std::size_t, void*, int) { return 1; /* REG_NOMATCH */ }
LB_SYSV inline void Regfree(void*) {}
LB_SYSV inline std::size_t Regerror(int, const void*, char* buf, std::size_t size)
{
	static const char msg[] = "regular expressions are not available";
	if (buf && size) std::snprintf(buf, size, "%s", msg);
	return sizeof msg;
}
// simd_double3x3 (columns of simd_double3, 32 bytes each) inverse; returned through the hidden pointer.
struct Double3x3 { double c[3][4]; };
LB_SYSV inline Double3x3 InvertD3(Double3x3 m)
{
	const auto& a = m.c;
	const double det = a[0][0] * (a[1][1] * a[2][2] - a[2][1] * a[1][2]) - a[1][0] * (a[0][1] * a[2][2] - a[2][1] * a[0][2]) +
		a[2][0] * (a[0][1] * a[1][2] - a[1][1] * a[0][2]);
	Double3x3 r{};
	const double d = 1.0 / det;
	r.c[0][0] = (a[1][1] * a[2][2] - a[2][1] * a[1][2]) * d; r.c[1][0] = -(a[1][0] * a[2][2] - a[2][0] * a[1][2]) * d; r.c[2][0] = (a[1][0] * a[2][1] - a[2][0] * a[1][1]) * d;
	r.c[0][1] = -(a[0][1] * a[2][2] - a[2][1] * a[0][2]) * d; r.c[1][1] = (a[0][0] * a[2][2] - a[2][0] * a[0][2]) * d; r.c[2][1] = -(a[0][0] * a[2][1] - a[2][0] * a[0][1]) * d;
	r.c[0][2] = (a[0][1] * a[1][2] - a[1][1] * a[0][2]) * d; r.c[1][2] = -(a[0][0] * a[1][2] - a[1][0] * a[0][2]) * d; r.c[2][2] = (a[0][0] * a[1][1] - a[1][0] * a[0][1]) * d;
	return r;
}
// simd_float4x4 (four simd_float4 columns, 64 bytes: passed and returned in memory like Double3x3) inverse, as
// simd_inverse calls it (__invert_f4); computed in double through the cofactor expansion. A singular matrix gives
// infinities/NaNs, as simd's division by a zero determinant does.
struct Float4x4 { float c[4][4]; };
static_assert(sizeof(Float4x4) == 64);
LB_SYSV inline Float4x4 InvertF4(Float4x4 m)
{
	double a[16];
	for (int col = 0; col < 4; ++col) for (int row = 0; row < 4; ++row) a[col * 4 + row] = m.c[col][row];
	double inv[16];
	inv[0] = a[5]*a[10]*a[15] - a[5]*a[11]*a[14] - a[9]*a[6]*a[15] + a[9]*a[7]*a[14] + a[13]*a[6]*a[11] - a[13]*a[7]*a[10];
	inv[4] = -a[4]*a[10]*a[15] + a[4]*a[11]*a[14] + a[8]*a[6]*a[15] - a[8]*a[7]*a[14] - a[12]*a[6]*a[11] + a[12]*a[7]*a[10];
	inv[8] = a[4]*a[9]*a[15] - a[4]*a[11]*a[13] - a[8]*a[5]*a[15] + a[8]*a[7]*a[13] + a[12]*a[5]*a[11] - a[12]*a[7]*a[9];
	inv[12] = -a[4]*a[9]*a[14] + a[4]*a[10]*a[13] + a[8]*a[5]*a[14] - a[8]*a[6]*a[13] - a[12]*a[5]*a[10] + a[12]*a[6]*a[9];
	inv[1] = -a[1]*a[10]*a[15] + a[1]*a[11]*a[14] + a[9]*a[2]*a[15] - a[9]*a[3]*a[14] - a[13]*a[2]*a[11] + a[13]*a[3]*a[10];
	inv[5] = a[0]*a[10]*a[15] - a[0]*a[11]*a[14] - a[8]*a[2]*a[15] + a[8]*a[3]*a[14] + a[12]*a[2]*a[11] - a[12]*a[3]*a[10];
	inv[9] = -a[0]*a[9]*a[15] + a[0]*a[11]*a[13] + a[8]*a[1]*a[15] - a[8]*a[3]*a[13] - a[12]*a[1]*a[11] + a[12]*a[3]*a[9];
	inv[13] = a[0]*a[9]*a[14] - a[0]*a[10]*a[13] - a[8]*a[1]*a[14] + a[8]*a[2]*a[13] + a[12]*a[1]*a[10] - a[12]*a[2]*a[9];
	inv[2] = a[1]*a[6]*a[15] - a[1]*a[7]*a[14] - a[5]*a[2]*a[15] + a[5]*a[3]*a[14] + a[13]*a[2]*a[7] - a[13]*a[3]*a[6];
	inv[6] = -a[0]*a[6]*a[15] + a[0]*a[7]*a[14] + a[4]*a[2]*a[15] - a[4]*a[3]*a[14] - a[12]*a[2]*a[7] + a[12]*a[3]*a[6];
	inv[10] = a[0]*a[5]*a[15] - a[0]*a[7]*a[13] - a[4]*a[1]*a[15] + a[4]*a[3]*a[13] + a[12]*a[1]*a[7] - a[12]*a[3]*a[5];
	inv[14] = -a[0]*a[5]*a[14] + a[0]*a[6]*a[13] + a[4]*a[1]*a[14] - a[4]*a[2]*a[13] - a[12]*a[1]*a[6] + a[12]*a[2]*a[5];
	inv[3] = -a[1]*a[6]*a[11] + a[1]*a[7]*a[10] + a[5]*a[2]*a[11] - a[5]*a[3]*a[10] - a[9]*a[2]*a[7] + a[9]*a[3]*a[6];
	inv[7] = a[0]*a[6]*a[11] - a[0]*a[7]*a[10] - a[4]*a[2]*a[11] + a[4]*a[3]*a[10] + a[8]*a[2]*a[7] - a[8]*a[3]*a[6];
	inv[11] = -a[0]*a[5]*a[11] + a[0]*a[7]*a[9] + a[4]*a[1]*a[11] - a[4]*a[3]*a[9] - a[8]*a[1]*a[7] + a[8]*a[3]*a[5];
	inv[15] = a[0]*a[5]*a[10] - a[0]*a[6]*a[9] - a[4]*a[1]*a[10] + a[4]*a[2]*a[9] + a[8]*a[1]*a[6] - a[8]*a[2]*a[5];
	const double det = a[0]*inv[0] + a[1]*inv[4] + a[2]*inv[8] + a[3]*inv[12];
	Float4x4 r{};
	for (int i = 0; i < 16; ++i) r.c[i / 4][i % 4] = static_cast<float>(inv[i] / det);
	return r;
}
// simd's matrix_identity_float4x4 (a data symbol of libSystem).
alignas(16) inline const Float4x4 MatrixIdentityFloat4x4 = {{{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {0, 0, 0, 1}}};
LB_SYSV inline double Expm1(double x) { return std::expm1(x); }
extern "C" void lb_libc_atanl();

// Foundation's garbage-collection-era allocators: plain malloc memory without a collector.
LB_SYSV inline void* NSAllocateCollectable(std::size_t size, std::size_t) { return darling_windows_calloc(1, size); }
LB_SYSV inline void* NSReallocateCollectable(void* p, std::size_t size, std::size_t) { return darling_windows_realloc(p, size); }

// Foundation names that darling-foundation does not define.
struct NSRectD { double x, y, w, h; };
LB_SYSV inline NSRectD NSIntegralRectWithOptions(NSRectD r, std::uint64_t)
{
	if (r.w <= 0 || r.h <= 0) return {0, 0, 0, 0};
	const double x0 = std::floor(r.x), y0 = std::floor(r.y), x1 = std::ceil(r.x + r.w), y1 = std::ceil(r.y + r.h);
	return {x0, y0, x1 - x0, y1 - y0};
}
inline float g_NSURLSessionTaskPriorityDefault = 0.5f;
LB_SYSV inline void* NSAEDescriptorByConverting(void*, void*, void*) { return nullptr; }

// ---------------------------------------------------------------- data
inline unsigned char g_in6addr_any[16] = {};
inline std::uint32_t g_kIOMasterPortDefault = 0;
inline std::uintptr_t g_vm_page_mask = 0xFFF;
alignas(32) inline double g_matrix_identity_double3x3[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};

extern "C" void lb_chkstk_darwin();
extern "C" void lb_darwin_setjmp();
extern "C" void lb_darwin_longjmp();

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("OSAtomicAdd32", OSAtomicAdd32), LB_E("OSAtomicAdd32Barrier", OSAtomicAdd32),
		LB_E("OSAtomicIncrement64", OSAtomicIncrement64), LB_E("OSAtomicIncrement64Barrier", OSAtomicIncrement64),
		LB_E("OSAtomicDecrement64", OSAtomicDecrement64), LB_E("OSAtomicDecrement64Barrier", OSAtomicDecrement64),
		LB_E("OSAtomicOr32", OSAtomicOr32), LB_E("OSAtomicOr32Barrier", OSAtomicOr32),
		LB_E("OSAtomicAnd32", OSAtomicAnd32), LB_E("OSAtomicAnd32Barrier", OSAtomicAnd32),
		LB_E("OSAtomicXor32", OSAtomicXor32), LB_E("OSAtomicXor32Barrier", OSAtomicXor32),
		LB_E("OSAtomicOr32Orig", OSAtomicOr32Orig), LB_E("OSAtomicOr32OrigBarrier", OSAtomicOr32Orig),
		LB_E("OSAtomicAnd32Orig", OSAtomicAnd32Orig), LB_E("OSAtomicAnd32OrigBarrier", OSAtomicAnd32Orig),
		LB_E("OSAtomicTestAndSet", OSAtomicTestAndSet), LB_E("OSAtomicTestAndSetBarrier", OSAtomicTestAndSet),
		LB_E("OSAtomicTestAndClear", OSAtomicTestAndClear), LB_E("OSAtomicTestAndClearBarrier", OSAtomicTestAndClear),
		LB_E("OSAtomicEnqueue", OSAtomicEnqueue), LB_E("OSAtomicDequeue", OSAtomicDequeue),
		LB_E("OSAtomicFifoEnqueue", OSAtomicFifoEnqueue), LB_E("OSAtomicFifoDequeue", OSAtomicFifoDequeue),
		LB_E("lb_user_note", UserNote), LB_E("lb_slow_watch", SlowWatchStart), LB_E("lb_nn_gpu_open", NnGpuOpen), LB_E("lb_nn_gpu_run", NnGpuRun), LB_E("lb_nn_gpu_close", NnGpuClose), LB_E("lb_debug_watch", DebugWatch), LB_E("NSIntegralRectWithOptions", NSIntegralRectWithOptions), LB_E("NSURLSessionTaskPriorityDefault", g_NSURLSessionTaskPriorityDefault), LB_E("NSAEDescriptorByConvertingObjectOfTypeInSuite", NSAEDescriptorByConverting), LB_E("NSAllocateCollectable", NSAllocateCollectable), LB_E("NSReallocateCollectable", NSReallocateCollectable),
		LB_E("mkostemp", Mkostemp), LB_E("mktemp", Mktemp), LB_E("mkpath_np", MkpathNp), LB_E("tmpfile", Tmpfile),
		LB_E("fdopen", Fdopen), LB_E("freopen", Freopen), LB_E("sem_close", SemClose), LB_E("sem_unlink", SemUnlink),
		LB_E("pause", Pause), LB_E("mblen", Mblen), LB_E("mbrtowc", Mbrtowc), LB_E("regcomp", Regcomp),
		LB_E("regexec", Regexec), LB_E("regfree", Regfree), LB_E("regerror", Regerror), LB_E("invert_d3", InvertD3), LB_E("invert_f4", InvertF4), LB_E("matrix_identity_float4x4", MatrixIdentityFloat4x4), LB_E("expm1", Expm1),
		LB_E("atanl", lb_libc_atanl),
		LB_E("acos", Acos), LB_E("acosh", Acosh), LB_E("cosh", Cosh), LB_E("sinh", Sinh), LB_E("tanh", Tanh),
		LB_E("log1p", Log1p), LB_E("logb", Logb), LB_E("hypot", Hypot), LB_E("ldexp", Ldexp), LB_E("frexp", Frexp),
		LB_E("acosf", Acosf), LB_E("acoshf", Acoshf), LB_E("asinf", Asinf), LB_E("atanf", Atanf), LB_E("atan2f", Atan2f),
		LB_E("coshf", Coshf), LB_E("sinhf", Sinhf), LB_E("logbf", Logbf), LB_E("ceilf", Ceilf), LB_E("roundf", Roundf),
		LB_E("vImageUnpremultiplyData_RGBA8888", UnpremultiplyRGBA8888),
		LB_E("powf", Powf), LB_E("hypotf", Hypotf), LB_E("truncf", Truncf), LB_E("floorf", Floorf),
		LB_E("nearbyintf", Nearbyintf), LB_E("nearbyint", Nearbyint), LB_E("rintf", Rintf), LB_E("fabsf", Fabsf), LB_E("cbrtf", Cbrtf),
		LB_E("rint", Rint), LB_E("copysignf", Copysignf), LB_E("modff", Modff), LB_E("scalbnf", Scalbnf), LB_E("ilogbf", Ilogbf),
		LB_E("fdimf", Fdimf), LB_E("llrintf", Llrintf), LB_E("llrint", Llrint), LB_E("lrint", Llrint), LB_E("asinhf", Asinhf),
		LB_E("atanhf", Atanhf), LB_E("erff", Erff), LB_E("erfcf", Erfcf), LB_E("tgammaf", Tgammaf), LB_E("lgammaf", Lgammaf),
		LB_E("expm1f", Expm1f), LB_E("log1pf", Log1pf), LB_E("ldexpf", Ldexpf), LB_E("frexpf", Frexpf),
		LB_E("lrintf", Llrintf), LB_E("lroundf", Lroundf), LB_E("llroundf", Lroundf),
		LB_E("exp10f", Exp10f), LB_E("cospi", Cospi), LB_E("sincosf_stret", SincosfStret),
		LB_E("sincospi_stret", SincospiStret), LB_E("isinfd", Isinfd), LB_E("isinff", Isinff), LB_E("isnand", Isnand),
		LB_E("powidf2", Powidf2), LB_E("powisf2", Powisf2), LB_E("muldc3", Muldc3), LB_E("divdc3", Divdc3),
		LB_E("mulsc3", Mulsc3), LB_E("divsc3", Divsc3), LB_E("fesetenv", Fesetenv),
		LB_E("FE_DFL_DISABLE_SSE_DENORMS_ENV", g_fe_dfl_disable_denorms),
		LB_E("bcmp", Bcmp), LB_E("stpcpy", Stpcpy), LB_E("strcoll", Strcoll), LB_E("memset_chk", MemsetChk),
		LB_E("strncpy_chk", StrncpyChk), LB_E("strcat_chk", StrcatChk), LB_E("strncat_chk", StrncatChk),
		LB_E("wcschr", Wcschr), LB_E("wcscat", Wcscat), LB_E("wcsncmp", Wcsncmp), LB_E("wcsncpy", Wcsncpy),
		LB_E("wmemset", Wmemset), LB_E("atof", Atof), LB_E("strtonum", Strtonum), LB_E("uuid_parse", UuidParse),
		LB_E("qsort_r", QsortR),
		LB_E("gmtime_r", GmtimeR), LB_E("gmtime", Gmtime), LB_E("mktime", Mktime), LB_E("timegm", Timegm),
		LB_E("asctime", Asctime), LB_E("ctime", Ctime), LB_E("difftime", Difftime), LB_E("clock", Clock),
		LB_E("timespec_get", TimespecGet),
		LB_E("drand48", Drand48), LB_E("srand48", Srand48), LB_E("srand", Srand), LB_E("sranddev", Sranddev),
		LB_E("arc4random_stir", Arc4randomStir), LB_E("initstate", Initstate), LB_E("setstate", Setstate),
		LB_E("proc_pidpath", ProcPidpath), LB_E("proc_name", ProcName), LB_E("proc_pidinfo", ProcPidinfo),
		LB_E("proc_listallpids", ProcListallpids), LB_E("pthread_kill", PthreadKill),
		LB_E("pthread_from_mach_thread_np", PthreadFromMachThreadNp),
		LB_E("pthread_introspection_hook_install", PthreadIntrospectionHookInstall),
		LB_E("pthread_qos_max_parallelism", PthreadQosMaxParallelism),
		LB_E("pthread_time_constraint_max_parallelism", PthreadTimeConstraintMaxParallelism),
		LB_E("thread_policy", ThreadPolicy), LB_E("killpg", Killpg), LB_E("signal", Signal), LB_E("system", System),
		LB_E("csops", Csops), LB_E("sysctlnametomib", Sysctlnametomib),
		LB_E("os_workgroup_join", WorkgroupJoin), LB_E("os_workgroup_leave", WorkgroupLeave),
		LB_E("os_workgroup_cancel", WorkgroupCancel), LB_E("os_workgroup_interval_start", WorkgroupIntervalStart),
		LB_E("os_workgroup_interval_update", WorkgroupIntervalUpdate),
		LB_E("os_workgroup_interval_finish", WorkgroupIntervalFinish),
		LB_E("os_workgroup_max_parallel_threads", WorkgroupMaxParallelThreads),
		LB_E("os_signpost_enabled", SignpostEnabled), LB_E("os_signpost_emit_with_name_impl", SignpostEmit),
		LB_E("os_nospin_lock_lock", NospinLock), LB_E("os_nospin_lock_unlock", NospinUnlock),
		LB_E("assert_rtn", AssertRtn), LB_E("availability_version_check", AvailabilityVersionCheck),
		LB_E("atomic_load", AtomicLoad), LB_E("atomic_store", AtomicStore),
		LB_E("chkstk_darwin", lb_chkstk_darwin),
		LB_E("setjmp", lb_darwin_setjmp), LB_E("sigsetjmp", lb_darwin_setjmp),
		LB_E("longjmp", lb_darwin_longjmp), LB_E("siglongjmp", lb_darwin_longjmp),
		LB_E("semaphore_create", SemaphoreCreate), LB_E("semaphore_destroy", SemaphoreDestroy),
		LB_E("semaphore_signal", SemaphoreSignal), LB_E("semaphore_signal_all", SemaphoreSignalAll),
		LB_E("semaphore_wait", SemaphoreWait), LB_E("semaphore_timedwait", SemaphoreTimedwait),
		LB_E("mach_approximate_time", MachApproximateTime), LB_E("mach_wait_until", MachWaitUntil),
		LB_E("host_get_clock_service", HostGetClockService), LB_E("clock_get_time", ClockGetTime),
		LB_E("host_info", HostInfo), LB_E("host_statistics", HostStatistics), LB_E("host_statistics64", HostStatistics64), LB_E("lbsys_sample_thread", SampleThreadRequest), LB_E("vm_protect", VmProtect),
		LB_E("asl_open", AslOpen), LB_E("asl_close", AslClose), LB_E("asl_new", AslNew), LB_E("asl_free", AslFree),
		LB_E("asl_set", AslSet), LB_E("asl_send", AslSend), LB_E("openlog", Openlog), LB_E("closelog", Closelog),
		LB_E("setlogmask", Setlogmask), LB_E("getifaddrs", Getifaddrs), LB_E("freeifaddrs", Freeifaddrs),
		LB_E("if_nametoindex", IfNametoindex), LB_E("if_indextoname", IfIndextoname), LB_E("gai_strerror", GaiStrerror),
		LB_E("chflags", NotSupportedInt), LB_E("clonefile", NotSupportedInt), LB_E("removexattr", NotSupportedInt),
		LB_E("fsgetpath", NotSupportedInt), LB_E("searchfs", NotSupportedInt), LB_E("getattrlistbulk", lb_darwin::GetAttrListBulk),
		LB_E("kevent64", NotImplementedInt), LB_E("utime", NotImplementedInt),
		LB_E("sem_open", SemOpen),
		LB_E("perror", Perror), LB_E("fgetc", Fgetc), LB_E("getc", Fgetc), LB_E("ftell", Ftell), LB_E("setvbuf", Setvbuf),
		LB_E("fgetpos", Fgetpos), LB_E("fsetpos", Fsetpos), LB_E("localeconv", Localeconv),
		LB_E("in6addr_any", g_in6addr_any), LB_E("kIOMasterPortDefault", g_kIOMasterPortDefault),
		LB_E("vm_page_mask", g_vm_page_mask), LB_E("matrix_identity_double3x3", g_matrix_identity_double3x3),
	};
#undef LB_E
	for (const auto& e : entries)
		if (std::strcmp(n, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_extra
