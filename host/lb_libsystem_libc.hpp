// LogicBridge: Darwin libc pieces required by libc++ (full LLVM libc++ guest
// dylib) and ICU in guest mode. Darwin differs from the Windows CRT in ways
// that matter for a binary interface, so these are implemented explicitly:
//   * wchar_t is 4 bytes (UTF-32) on Darwin, 2 bytes on Windows;
//   * `long` is 64-bit; `long double` is the 80-bit x87 type returned in st(0);
//   * locale_t / the *_l functions, struct lconv, nl_langinfo, catopen;
//   * stdio streams are host CRT FILE* (as darling_windows_stdoutp), but
//     fopen/remove/realpath take guest paths and translate them.
// Only the C/UTF-8 locale exists here. Included after lb_libsystem_cf.hpp.
#pragma once

#if defined(_WIN32) && (defined(__x86_64__) || defined(_M_X64))
#include <windows.h>
#include <cerrno>
#include <climits>
#include <cmath>
#include <limits>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string>

#define LB_LIBC_SYSV __attribute__((sysv_abi))
extern "C" LB_LIBC_SYSV int lb_libc_vasprintf_l(char** out, void* locale, const char* fmt, void* ap);
extern "C" LB_LIBC_SYSV int lb_libc_vsscanf_l(const char* str, void* locale, const char* fmt, void* ap);
extern "C" LB_LIBC_SYSV int lb_libc_vswprintf(char32_t* out, std::size_t n, const char32_t* fmt, void* ap);
extern "C" LB_LIBC_SYSV double lb_libc_strtod_for_ld(const char* s, char** end);
extern "C" LB_LIBC_SYSV double lb_libc_wcstod_for_ld(const char32_t* s, char32_t** end);
extern "C" void lb_libc_asprintf_l(); // lb_sysv_varargs_x64.S
extern "C" void lb_libc_sscanf_l();
extern "C" void lb_libc_swprintf();
extern "C" void lb_libc_strtold();     // x87 long double adapters
extern "C" void lb_libc_wcstold();
// x87 long double math (lb_sysv_varargs_x64.S): operands on the stack, result in st(0).
extern "C" void lb_libc_floorl(); extern "C" void lb_libc_ceill(); extern "C" void lb_libc_truncl();
extern "C" void lb_libc_rintl(); extern "C" void lb_libc_roundl(); extern "C" void lb_libc_fmodl();
extern "C" void lb_libc_remainderl(); extern "C" void lb_libc_sinl(); extern "C" void lb_libc_cosl();
extern "C" void lb_libc_logl(); extern "C" void lb_libc_log2l(); extern "C" void lb_libc_log10l();
extern "C" void lb_libc_exp2l(); extern "C" void lb_libc_expl(); extern "C" void lb_libc_fmal();

extern "C" int darling_windows_clock_gettime(int clock_id, darling_timespec* result);

namespace lb_libc {
#define LB_SYSV __attribute__((sysv_abi))
using wchar32 = char32_t;

inline void SetErrno(int value) { *darling_windows_errno() = value; }

// Darwin x86_64 uses LP64. The Windows CRT's long is only 32 bits.
// The 64-bit CRT variants preserve the sign and range for both Darwin
// families. Keep the host CRT's errno separate from the guest thread's.
template<class T, class Parse>
inline T ParseLong(const char* input, char** end, int base, Parse parse)
{
	if (!input || base < 0 || base == 1 || base > 36) {
		if (end) *end = const_cast<char*>(input);
		SetErrno(22);
		return 0;
	}
	const int previous = errno;
	errno = 0;
	const T value = parse(input, end, base);
	const int error = errno;
	errno = previous;
	if (error == ERANGE) SetErrno(34);
	else if (error == EINVAL) SetErrno(22);
	return value;
}
LB_SYSV inline long long Strtol64(const char* input, char** end, int base)
{
	return ParseLong<long long>(input, end, base, std::strtoll);
}
LB_SYSV inline unsigned long long Strtoul64(const char* input, char** end, int base)
{
	return ParseLong<unsigned long long>(input, end, base, std::strtoull);
}

// ---------------------------------------------------------------- 128-bit
LB_SYSV inline __int128 Divti3(__int128 a, __int128 b)
{
	if (b == 0) return 0;
	const bool neg = (a < 0) != (b < 0);
	unsigned __int128 ua = a < 0 ? static_cast<unsigned __int128>(-(a + 1)) + 1 : static_cast<unsigned __int128>(a);
	unsigned __int128 ub = b < 0 ? static_cast<unsigned __int128>(-(b + 1)) + 1 : static_cast<unsigned __int128>(b);
	const unsigned __int128 q = lb_dispatch::Udivti3(ua, ub);
	return neg ? -static_cast<__int128>(q) : static_cast<__int128>(q);
}

LB_SYSV inline unsigned __int128 Umodti3(unsigned __int128 a, unsigned __int128 b)
{
	return b == 0 ? 0 : a - lb_dispatch::Udivti3(a, b) * b;
}
LB_SYSV inline __int128 Modti3(__int128 a, __int128 b)
{
	if (b == 0) return 0;
	unsigned __int128 ua = a < 0 ? static_cast<unsigned __int128>(-(a + 1)) + 1 : static_cast<unsigned __int128>(a);
	unsigned __int128 ub = b < 0 ? static_cast<unsigned __int128>(-(b + 1)) + 1 : static_cast<unsigned __int128>(b);
	const unsigned __int128 r = ua - lb_dispatch::Udivti3(ua, ub) * ub;
	return a < 0 ? -static_cast<__int128>(r) : static_cast<__int128>(r); // sign follows the dividend
}

// ---------------------------------------------------------------- math
struct SinCos { double s, c; };
LB_SYSV inline SinCos SincosStret(double x) { return {std::sin(x), std::cos(x)}; }
LB_SYSV inline double Asin(double x) { return std::asin(x); }
LB_SYSV inline double Atan(double x) { return std::atan(x); }
LB_SYSV inline double Atan2(double y, double x) { return std::atan2(y, x); }
LB_SYSV inline double Log(double x) { return std::log(x); }
LB_SYSV inline double Pow(double x, double y) { return std::pow(x, y); }
LB_SYSV inline double Round(double x) { return std::round(x); }
LB_SYSV inline double Sin(double x) { return std::sin(x); }
LB_SYSV inline double Tan(double x) { return std::tan(x); }
LB_SYSV inline float Expf(float x) { return std::exp(x); }
LB_SYSV inline float Tanhf(float x) { return std::tanh(x); }
struct DivT { int quot, rem; };
LB_SYSV inline DivT Div(int a, int b) { return {a / b, a % b}; }

// ---------------------------------------------------------------- locale
// locale_t: any non-null token; LC_GLOBAL_LOCALE is (locale_t)-1.
inline char g_c_locale_token;
inline int g_mb_cur_max = 1;
LB_SYSV inline void* Newlocale(int, const char*, void*) { return &g_c_locale_token; }
LB_SYSV inline void Freelocale(void*) {}
LB_SYSV inline const char* Setlocale(int, const char* locale)
{
	static char c[] = "C";
	if (locale == nullptr || locale[0] == 0 || std::strcmp(locale, "C") == 0 || std::strcmp(locale, "POSIX") == 0) return c;
	return nullptr; // other locales are not available
}
LB_SYSV inline int MbCurMaxL(void*) { return 1; }
LB_SYSV inline int TolowerL(int c, void*) { return lb_cf::Tolower(c); }
LB_SYSV inline int ToupperL(int c, void*) { return lb_cf::Toupper(c); }
LB_SYSV inline unsigned long MaskruneL(int c, unsigned long mask, void*) { return lb_cf::RuneType(c) & mask; }

struct DarwinLconv {
	char* decimal_point; char* thousands_sep; char* grouping; char* int_curr_symbol; char* currency_symbol;
	char* mon_decimal_point; char* mon_thousands_sep; char* mon_grouping; char* positive_sign; char* negative_sign;
	char int_frac_digits, frac_digits, p_cs_precedes, p_sep_by_space, n_cs_precedes, n_sep_by_space, p_sign_posn, n_sign_posn;
	char int_p_cs_precedes, int_n_cs_precedes, int_p_sep_by_space, int_n_sep_by_space, int_p_sign_posn, int_n_sign_posn;
};
LB_SYSV inline DarwinLconv* LocaleconvL(void*)
{
	static char dot[] = ".", empty[] = "";
	static DarwinLconv c{dot, empty, empty, empty, empty, empty, empty, empty, empty, empty,
		CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX,
		CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX, CHAR_MAX};
	return &c;
}
// nl_langinfo items (Darwin <langinfo.h>): CODESET 0, D_T_FMT 1, D_FMT 2, T_FMT 3, T_FMT_AMPM 4, AM_STR 5, PM_STR 6,
// DAY_1.. 7-13, ABDAY_1.. 14-20, MON_1.. 21-32, ABMON_1.. 33-44, ERA 45 ..., RADIXCHAR 50, THOUSEP 51, YESEXPR 52, NOEXPR 53, CRNCYSTR 56
LB_SYSV inline const char* NlLanginfo(int item)
{
	static const char* const days[] = {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
	static const char* const abdays[] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
	static const char* const months[] = {"January", "February", "March", "April", "May", "June", "July", "August",
		"September", "October", "November", "December"};
	static const char* const abmonths[] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
	switch (item) {
	case 0: return "UTF-8";
	case 1: return "%a %b %e %H:%M:%S %Y";
	case 2: return "%m/%d/%y";
	case 3: return "%H:%M:%S";
	case 4: return "%I:%M:%S %p";
	case 5: return "AM";
	case 6: return "PM";
	case 50: return ".";
	case 51: return "";
	case 52: return "^[yY]";
	case 53: return "^[nN]";
	default: break;
	}
	if (item >= 7 && item <= 13) return days[item - 7];
	if (item >= 14 && item <= 20) return abdays[item - 14];
	if (item >= 21 && item <= 32) return months[item - 21];
	if (item >= 33 && item <= 44) return abmonths[item - 33];
	return "";
}
LB_SYSV inline void* Catopen(const char*, int) { SetErrno(2); return reinterpret_cast<void*>(-1); }
LB_SYSV inline const char* Catgets(void*, int, int, const char* fallback) { return fallback; }
LB_SYSV inline int Catclose(void*) { return 0; }

LB_SYSV inline int StrcollL(const char* a, const char* b, void*) { return std::strcmp(a, b); }
LB_SYSV inline std::size_t StrxfrmL(char* d, const char* s, std::size_t n, void*)
{
	const std::size_t l = std::strlen(s);
	if (n > 0) { const std::size_t c = l < n - 1 ? l : n - 1; std::memcpy(d, s, c); d[c] = 0; }
	return l;
}
LB_SYSV inline float StrtofL(const char* s, char** end, void*) { return std::strtof(s, end); }
LB_SYSV inline std::size_t StrftimeL(char* out, std::size_t max, const char* fmt, const lb_cf::DarwinTm* t, void*)
{
	if (t == nullptr) return 0;
	struct tm host{};
	host.tm_sec = t->tm_sec; host.tm_min = t->tm_min; host.tm_hour = t->tm_hour; host.tm_mday = t->tm_mday;
	host.tm_mon = t->tm_mon; host.tm_year = t->tm_year; host.tm_wday = t->tm_wday; host.tm_yday = t->tm_yday;
	host.tm_isdst = t->tm_isdst;
	return std::strftime(out, max, fmt, &host);
}

// ---------------------------------------------------------------- UTF-8 <-> UTF-32 (Darwin wchar_t)
inline int EncodeUtf8(wchar32 c, char* out)
{
	if (c < 0x80) { out[0] = static_cast<char>(c); return 1; }
	if (c < 0x800) { out[0] = static_cast<char>(0xC0 | (c >> 6)); out[1] = static_cast<char>(0x80 | (c & 0x3F)); return 2; }
	if (c >= 0xD800 && c <= 0xDFFF) return -1;
	if (c < 0x10000) { out[0] = static_cast<char>(0xE0 | (c >> 12)); out[1] = static_cast<char>(0x80 | ((c >> 6) & 0x3F));
		out[2] = static_cast<char>(0x80 | (c & 0x3F)); return 3; }
	if (c < 0x110000) { out[0] = static_cast<char>(0xF0 | (c >> 18)); out[1] = static_cast<char>(0x80 | ((c >> 12) & 0x3F));
		out[2] = static_cast<char>(0x80 | ((c >> 6) & 0x3F)); out[3] = static_cast<char>(0x80 | (c & 0x3F)); return 4; }
	return -1;
}
// Returns bytes consumed (>0), 0 for NUL, -1 invalid, -2 incomplete.
inline long DecodeUtf8(const char* s, std::size_t n, wchar32* out)
{
	if (n == 0) return -2;
	const auto b0 = static_cast<unsigned char>(s[0]);
	if (b0 < 0x80) { *out = b0; return b0 == 0 ? 0 : 1; }
	int len = (b0 & 0xE0) == 0xC0 ? 2 : (b0 & 0xF0) == 0xE0 ? 3 : (b0 & 0xF8) == 0xF0 ? 4 : 0;
	if (len == 0) return -1;
	if (n < static_cast<std::size_t>(len)) return -2;
	wchar32 c = b0 & (0x7F >> len);
	for (int i = 1; i < len; ++i) {
		const auto b = static_cast<unsigned char>(s[i]);
		if ((b & 0xC0) != 0x80) return -1;
		c = (c << 6) | (b & 0x3F);
	}
	*out = c;
	return len;
}
// mbstate_t is opaque (128 bytes on Darwin); conversions here are stateless.
LB_SYSV inline std::size_t MbrtowcL(wchar32* pwc, const char* s, std::size_t n, void*, void*)
{
	if (s == nullptr) return 0;
	wchar32 c = 0;
	const long r = DecodeUtf8(s, n, &c);
	if (r == -1) { SetErrno(92 /* EILSEQ */); return static_cast<std::size_t>(-1); }
	if (r == -2) return static_cast<std::size_t>(-2);
	if (pwc) *pwc = c;
	return static_cast<std::size_t>(r);
}
LB_SYSV inline std::size_t MbrlenL(const char* s, std::size_t n, void* ps, void* loc) { return MbrtowcL(nullptr, s, n, ps, loc); }
LB_SYSV inline int MbtowcL(wchar32* pwc, const char* s, std::size_t n, void* loc)
{
	if (s == nullptr) return 0;
	const std::size_t r = MbrtowcL(pwc, s, n, nullptr, loc);
	return r == static_cast<std::size_t>(-1) || r == static_cast<std::size_t>(-2) ? -1 : static_cast<int>(r);
}
LB_SYSV inline std::size_t WcrtombL(char* s, wchar32 wc, void*, void*)
{
	char tmp[4];
	if (s == nullptr) return 1;
	const int n = EncodeUtf8(wc, tmp);
	if (n < 0) { SetErrno(92); return static_cast<std::size_t>(-1); }
	std::memcpy(s, tmp, n);
	return static_cast<std::size_t>(n);
}
LB_SYSV inline int WctobL(wchar32 c, void*) { return c < 0x80 ? static_cast<int>(c) : -1; }
LB_SYSV inline wchar32 BtowcL(int c, void*) { return (c >= 0 && c < 0x80) ? static_cast<wchar32>(c) : static_cast<wchar32>(0xFFFFFFFF); }
// mbsnrtowcs(dst, &src, nms, len, ps)
LB_SYSV inline std::size_t MbsnrtowcsL(wchar32* dst, const char** src, std::size_t nms, std::size_t len, void*, void*)
{
	const char* s = *src;
	std::size_t count = 0, used = 0;
	while (used < nms && (dst == nullptr || count < len)) {
		wchar32 c = 0;
		const long r = DecodeUtf8(s + used, nms - used, &c);
		if (r == -1) { *src = s + used; SetErrno(92); return static_cast<std::size_t>(-1); }
		if (r == -2) break;
		if (r == 0) { if (dst) { dst[count] = 0; *src = nullptr; } return count; }
		if (dst) dst[count] = c;
		used += static_cast<std::size_t>(r); ++count;
	}
	if (dst) *src = s + used;
	return count;
}
LB_SYSV inline std::size_t MbsrtowcsL(wchar32* dst, const char** src, std::size_t len, void* ps, void* loc)
{
	return MbsnrtowcsL(dst, src, std::strlen(*src) + 1, len, ps, loc);
}
LB_SYSV inline std::size_t Mbstowcs(wchar32* dst, const char* src, std::size_t len)
{
	return MbsrtowcsL(dst, &src, len, nullptr, nullptr);
}
// wcsnrtombs(dst, &src, nwc, len, ps)
LB_SYSV inline std::size_t WcsnrtombsL(char* dst, const wchar32** src, std::size_t nwc, std::size_t len, void*, void*)
{
	const wchar32* s = *src;
	std::size_t bytes = 0;
	for (std::size_t i = 0; i < nwc; ++i) {
		char tmp[4];
		if (s[i] == 0) { if (dst) { if (bytes < len) dst[bytes] = 0; *src = nullptr; } return bytes; }
		const int n = EncodeUtf8(s[i], tmp);
		if (n < 0) { if (dst) *src = s + i; SetErrno(92); return static_cast<std::size_t>(-1); }
		if (dst) {
			if (bytes + n > len) { *src = s + i; return bytes; }
			std::memcpy(dst + bytes, tmp, n);
		}
		bytes += static_cast<std::size_t>(n);
	}
	if (dst) *src = s + nwc;
	return bytes;
}
LB_SYSV inline std::size_t Wcslen(const wchar32* s) { std::size_t n = 0; while (s[n]) ++n; return n; }
LB_SYSV inline std::size_t Wcstombs(char* dst, const wchar32* src, std::size_t len)
{
	return WcsnrtombsL(dst, &src, Wcslen(src) + 1, len, nullptr, nullptr);
}
LB_SYSV inline const wchar32* Wmemchr(const wchar32* s, wchar32 c, std::size_t n) { for (std::size_t i = 0; i < n; ++i) if (s[i] == c) return s + i; return nullptr; }
LB_SYSV inline int Wmemcmp(const wchar32* a, const wchar32* b, std::size_t n)
{
	for (std::size_t i = 0; i < n; ++i) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
	return 0;
}
LB_SYSV inline int WcscollL(const wchar32* a, const wchar32* b, void*)
{
	for (;; ++a, ++b) { if (*a != *b) return *a < *b ? -1 : 1; if (*a == 0) return 0; }
}
LB_SYSV inline std::size_t WcsxfrmL(wchar32* d, const wchar32* s, std::size_t n, void*)
{
	const std::size_t l = Wcslen(s);
	if (n > 0) { const std::size_t c = l < n - 1 ? l : n - 1; std::memcpy(d, s, c * 4); d[c] = 0; }
	return l;
}
// wcsto*: numbers are ASCII; narrow, convert, map the end pointer back.
inline std::string NarrowNumber(const wchar32* s)
{
	std::string out;
	for (; *s && *s < 0x80; ++s) out += static_cast<char>(*s);
	return out;
}
template <typename T, typename F>
inline T WideConvert(const wchar32* s, wchar32** end, F convert)
{
	const std::string n = NarrowNumber(s);
	char* e = nullptr;
	const T v = convert(n.c_str(), &e);
	if (end) *end = const_cast<wchar32*>(s + (e - n.c_str()));
	return v;
}
LB_SYSV inline double Wcstod(const wchar32* s, wchar32** e) { return WideConvert<double>(s, e, [](const char* p, char** q) { return std::strtod(p, q); }); }
LB_SYSV inline float Wcstof(const wchar32* s, wchar32** e) { return WideConvert<float>(s, e, [](const char* p, char** q) { return std::strtof(p, q); }); }
LB_SYSV inline long long Wcstol(const wchar32* s, wchar32** e, int base) { return WideConvert<long long>(s, e, [base](const char* p, char** q) { return std::strtoll(p, q, base); }); }
LB_SYSV inline unsigned long long Wcstoul(const wchar32* s, wchar32** e, int base) { return WideConvert<unsigned long long>(s, e, [base](const char* p, char** q) { return std::strtoull(p, q, base); }); }

// ---------------------------------------------------------------- stdio (host CRT FILE*)
inline std::wstring Native(const char* path)
{
	wchar_t buffer[32768];
	if (path == nullptr || !lb_cf_translate_path(path, buffer, 32760)) return {};
	return buffer;
}
// ---------------------------------------------------------------- copyfile(3), fcopyfile(3), removefile(3)
// NSFileManager's copyItemAtPath: and Logic's content handling copy through copyfile; removeItemAtPath: and
// removefile(3) remove whole trees. Done with the host's file API on the translated paths. COPYFILE_CLONE falls back to
// a copy (ACL, STAT, XATTR, DATA, EXCL, NOFOLLOW_SRC) as on file systems without clones; COPYFILE_CLONE_FORCE fails with ENOTSUP (NTFS has no clones). ACLs and
// extended attributes are not copied. [ASSUMPTION: COPYFILE_DATA without COPYFILE_STAT also keeps the times, as
// CopyFileExW does; to be checked against macOS.]
inline int WinErrToDarwin(DWORD e)
{
	switch (e) {
	case ERROR_FILE_EXISTS: case ERROR_ALREADY_EXISTS: return 17;
	case ERROR_FILE_NOT_FOUND: case ERROR_PATH_NOT_FOUND: case ERROR_INVALID_NAME: return 2;
	case ERROR_ACCESS_DENIED: case ERROR_SHARING_VIOLATION: case ERROR_LOCK_VIOLATION: return 13;
	case ERROR_DISK_FULL: case ERROR_HANDLE_DISK_FULL: return 28;
	case ERROR_DIR_NOT_EMPTY: return 66;
	default: return 5;
	}
}
enum : unsigned {
	kCopyStat = 1u << 1, kCopyData = 1u << 3, kCopyRecursive = 1u << 15, kCopyExcl = 1u << 17, kCopyNoFollowSrc = 1u << 18,
	kCopyMove = 1u << 20, kCopyUnlink = 1u << 21, kCopyClone = 1u << 24, kCopyCloneForce = 1u << 25,
};
// copyfile_state_t: the callback gets (what, stage, state, from, to, context) and answers 0 continue, 1 skip, 2 quit.
typedef LB_SYSV int (*CopyCallback)(int what, int stage, void* state, const char* from, const char* to, void* context);
struct CopyState { int from_fd, to_fd; char* from; char* to; CopyCallback callback; void* context; std::int64_t copied; };
enum : int { kCopyWhatFile = 1, kCopyWhatDir = 2, kCopyWhatDirCleanup = 3, kCopyWhatData = 4, kCopyStart = 1, kCopyFinish = 2, kCopyErr = 3, kCopyProgress = 4 };
struct CopyJob { CopyState* state; const char* from; const char* to; bool quit; };
inline DWORD CALLBACK CopyStep(LARGE_INTEGER, LARGE_INTEGER done, LARGE_INTEGER, LARGE_INTEGER, DWORD, DWORD reason, HANDLE, HANDLE, LPVOID p)
{
	CopyJob& j = *static_cast<CopyJob*>(p);
	j.state->copied = done.QuadPart;
	if (reason != CALLBACK_CHUNK_FINISHED || j.state->callback == nullptr) return PROGRESS_CONTINUE;
	if (j.state->callback(kCopyWhatData, kCopyProgress, j.state, j.from, j.to, j.state->context) != 2) return PROGRESS_CONTINUE;
	j.quit = true; return PROGRESS_CANCEL;
}
// (COPYFILE_RECURSIVE only: who is told about every file and directory. 0 go on, 1 leave it out, -1 stop)
inline int CopyTell(CopyState* state, int what, int stage, const std::string& from, const std::string& to)
{
	if (state == nullptr || state->callback == nullptr) return 0;
	const int answer = state->callback(what, stage, state, from.c_str(), to.c_str(), state->context);
	return answer == 2 ? -1 : answer;
}
inline std::string CopyName(const std::wstring& name)
{
	std::string out(static_cast<std::size_t>(WideCharToMultiByte(CP_UTF8, 0, name.data(), static_cast<int>(name.size()), nullptr, 0, nullptr, nullptr)), 0);
	WideCharToMultiByte(CP_UTF8, 0, name.data(), static_cast<int>(name.size()), out.data(), static_cast<int>(out.size()), nullptr, nullptr);
	return out;
}
inline HANDLE CopyOpen(const std::wstring& path, DWORD access, bool link = false) { return CreateFileW(path.c_str(), access, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | (link ? FILE_FLAG_OPEN_REPARSE_POINT : 0), nullptr); }
inline bool SameFile(const std::wstring& a, const std::wstring& b, bool link = false, bool both = false) // link: `a` itself, not what it leads to; both: `b` too
{
	HANDLE x = CopyOpen(a, 0, link), y = CopyOpen(b, 0, both); BY_HANDLE_FILE_INFORMATION i{}, j{};
	const bool same = x != INVALID_HANDLE_VALUE && y != INVALID_HANDLE_VALUE && GetFileInformationByHandle(x, &i) && GetFileInformationByHandle(y, &j) &&
		i.dwVolumeSerialNumber == j.dwVolumeSerialNumber && i.nFileIndexHigh == j.nFileIndexHigh && i.nFileIndexLow == j.nFileIndexLow;
	if (x != INVALID_HANDLE_VALUE) CloseHandle(x);
	if (y != INVALID_HANDLE_VALUE) CloseHandle(y);
	return same;
}
inline int CopyStat(const std::wstring& src, const std::wstring& dst)
{
	WIN32_FILE_ATTRIBUTE_DATA a{};
	if (!GetFileAttributesExW(src.c_str(), GetFileExInfoStandard, &a)) return WinErrToDarwin(GetLastError());
	const DWORD was = GetFileAttributesW(dst.c_str());
	if (was == INVALID_FILE_ATTRIBUTES) return WinErrToDarwin(GetLastError());
	if ((was & FILE_ATTRIBUTE_READONLY) != 0) SetFileAttributesW(dst.c_str(), was & ~FILE_ATTRIBUTE_READONLY);
	HANDLE h = CopyOpen(dst, FILE_WRITE_ATTRIBUTES);
	if (h == INVALID_HANDLE_VALUE) return WinErrToDarwin(GetLastError());
	const BOOL done = SetFileTime(h, &a.ftCreationTime, &a.ftLastAccessTime, &a.ftLastWriteTime);
	const int result = done ? 0 : WinErrToDarwin(GetLastError());
	CloseHandle(h);
	constexpr DWORD kept = FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN;
	SetFileAttributesW(dst.c_str(), (was & ~kept) | (a.dwFileAttributes & kept));
	return result;
}
inline int CopyNative(const std::wstring& src, const std::wstring& dst, unsigned flags, bool top, CopyState* state, const std::string& from, const std::string& to)
{
	const DWORD attributes = GetFileAttributesW(src.c_str());
	if (attributes == INVALID_FILE_ATTRIBUTES) return WinErrToDarwin(GetLastError());
	const bool link = (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 && (flags & kCopyNoFollowSrc) != 0;
	if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 && !link) {
		if (!CreateDirectoryW(dst.c_str(), nullptr)) {
			const DWORD e = GetLastError();
			const DWORD existing = GetFileAttributesW(dst.c_str());
			if (e != ERROR_ALREADY_EXISTS || existing == INVALID_FILE_ATTRIBUTES || (existing & FILE_ATTRIBUTE_DIRECTORY) == 0 ||
				(top && (flags & kCopyExcl) != 0)) return e == ERROR_ALREADY_EXISTS ? 17 : WinErrToDarwin(e);
		}
		if ((flags & kCopyRecursive) == 0) return 0;
		WIN32_FIND_DATAW entry{};
		HANDLE find = FindFirstFileW((src + L"\\*").c_str(), &entry);
		if (find == INVALID_HANDLE_VALUE) return 0;
		int result = 0;
		do {
			const std::wstring name = entry.cFileName;
			if (name == L"." || name == L"..") continue;
			const std::string below = "/" + CopyName(name), f = from + below, t = to + below;
			const bool dir = (entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 && ((entry.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0 || (flags & kCopyNoFollowSrc) == 0);
			const int what = dir ? kCopyWhatDir : kCopyWhatFile, answer = CopyTell(state, what, kCopyStart, f, t);
			if (answer < 0) { result = 89 /* ECANCELED */; break; }
			if (answer > 0) continue;
			result = CopyNative(src + L"\\" + name, dst + L"\\" + name, flags, false, state, f, t);
			if (result == 0 && CopyTell(state, dir ? kCopyWhatDirCleanup : what, kCopyFinish, f, t) < 0) result = 89;
			else if (result != 0 && result != 89) { // (an error: 0 from the callback goes on with the next one)
				if (state != nullptr && state->callback != nullptr) { SetErrno(result); result = CopyTell(state, what, kCopyErr, f, t) < 0 ? result : 0; }
			}
		} while (result == 0 && FindNextFileW(find, &entry));
		FindClose(find);
		return result;
	}
	if ((flags & (kCopyData | kCopyStat)) == 0) return 0;
	if ((flags & kCopyData) == 0 && !link) return CopyStat(src, dst); // the times and attributes alone: the bytes stay
	if ((flags & kCopyUnlink) != 0) { // the file that is there goes when the new one is complete
		const std::wstring part = dst + L".lbcopy-" + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(GetCurrentThreadId());
		const int result = CopyNative(src, part, (flags & ~kCopyUnlink) | kCopyExcl, false, state, from, to);
		if (result != 0) { if (result != 17) DeleteFileW(part.c_str()); return result; }
		if (MoveFileExW(part.c_str(), dst.c_str(), MOVEFILE_REPLACE_EXISTING)) return 0;
		const int failed = WinErrToDarwin(GetLastError()); DeleteFileW(part.c_str()); return failed;
	}
	DWORD copy_flags = (flags & kCopyExcl) != 0 ? COPY_FILE_FAIL_IF_EXISTS : 0;
	if (link) copy_flags |= COPY_FILE_COPY_SYMLINK;
	CopyJob job{state, from.c_str(), to.c_str(), false};
	if (!CopyFileExW(src.c_str(), dst.c_str(), state != nullptr ? CopyStep : nullptr, &job, nullptr, copy_flags)) {
		const DWORD e = GetLastError();
		return job.quit ? 89 : WinErrToDarwin(e);
	}
	return 0;
}
inline int RemoveNativeTree(const std::wstring& path, bool keep_top)
{
	const DWORD attributes = GetFileAttributesW(path.c_str());
	if (attributes == INVALID_FILE_ATTRIBUTES) return WinErrToDarwin(GetLastError());
	if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 && (attributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
		WIN32_FIND_DATAW entry{};
		HANDLE find = FindFirstFileW((path + L"\\*").c_str(), &entry);
		if (find != INVALID_HANDLE_VALUE) {
			int result = 0;
			do {
				const std::wstring name = entry.cFileName;
				if (name == L"." || name == L"..") continue;
				result = RemoveNativeTree(path + L"\\" + name, false);
			} while (result == 0 && FindNextFileW(find, &entry));
			FindClose(find);
			if (result != 0) return result;
		}
		if (keep_top) return 0;
		return RemoveDirectoryW(path.c_str()) ? 0 : WinErrToDarwin(GetLastError());
	}
	if ((attributes & FILE_ATTRIBUTE_READONLY) != 0) SetFileAttributesW(path.c_str(), attributes & ~FILE_ATTRIBUTE_READONLY);
	const BOOL removed = (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ? RemoveDirectoryW(path.c_str()) : DeleteFileW(path.c_str());
	return removed ? 0 : WinErrToDarwin(GetLastError());
}
LB_SYSV inline int Copyfile(const char* from, const char* to, void* s, unsigned flags)
{
	CopyState* state = static_cast<CopyState*>(s);
	char* old_from = nullptr; char* old_to = nullptr;
	if (from == nullptr || to == nullptr) { SetErrno(22); return -1; }
	if ((flags & kCopyClone) != 0) flags |= kCopyStat | kCopyData | kCopyExcl | kCopyNoFollowSrc;
	if (state != nullptr) {
		char* f = _strdup(from); char* t = _strdup(to);
		old_from = state->from; old_to = state->to; state->from = f; state->to = t; state->copied = 0; // (`from` and `to` may be the state's own)
	}
	const auto fail = [&](int e) { std::free(old_from); std::free(old_to); SetErrno(e); return -1; };
	if ((flags & kCopyCloneForce) != 0) return fail(45 /* ENOTSUP */);
	const std::wstring src = Native(from), dst = Native(to);
	if (src.empty() || dst.empty()) return fail(2);
	// (a tree is copied only: with MOVE or UNLINK it is refused, as on macOS)
	if ((flags & kCopyRecursive) != 0 && (flags & (kCopyMove | kCopyUnlink)) != 0) return fail(22);
	const bool link = (flags & kCopyNoFollowSrc) != 0, self = SameFile(src, dst, link) || (link && SameFile(src, dst, true, true));
	int result = self ? ((flags & kCopyExcl) != 0 ? 17 : 0) : CopyNative(src, dst, flags, true, state, from, to);
	// What was moved goes only when its bytes have been copied; of a directory only an empty one.
	if (result == 0 && (flags & kCopyMove) != 0 && (flags & kCopyData) != 0 && !self) {
		const DWORD a = GetFileAttributesW(src.c_str());
		if (a != INVALID_FILE_ATTRIBUTES && (a & (FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY)) == FILE_ATTRIBUTE_READONLY) SetFileAttributesW(src.c_str(), a & ~FILE_ATTRIBUTE_READONLY);
		if (a != INVALID_FILE_ATTRIBUTES && ((a & FILE_ATTRIBUTE_DIRECTORY) != 0 ? RemoveDirectoryW(src.c_str()) : DeleteFileW(src.c_str())) == 0) result = WinErrToDarwin(GetLastError());
	}
	if (result != 0) return fail(result);
	std::free(old_from); std::free(old_to);
	return 0;
}
LB_SYSV inline int Fcopyfile(int from, int to, void* s, unsigned flags)
{
	CopyState* state = static_cast<CopyState*>(s);
	if (state != nullptr) { state->from_fd = from; state->to_fd = to; state->copied = 0; }
	if ((flags & kCopyCloneForce) != 0) { SetErrno(45); return -1; }
	if ((flags & kCopyData) == 0) return 0;
	char buffer[65536];
	for (;;) {
		const int n = darling_windows_read(from, buffer, sizeof(buffer));
		if (n < 0) return -1;
		if (n == 0) return 0;
		for (int done = 0; done < n;) {
			const int w = darling_windows_write(to, buffer + done, static_cast<std::size_t>(n - done));
			if (w <= 0) return -1;
			done += w;
		}
		if (state == nullptr) continue;
		state->copied += n;
		if (state->callback != nullptr && state->callback(kCopyWhatData, kCopyProgress, state, state->from, state->to, state->context) == 2) { SetErrno(89); return -1; }
	}
}
// removefile(3): REMOVEFILE_RECURSIVE (1) removes the tree, REMOVEFILE_KEEP_PARENT (2) keeps the top directory; the
// secure-delete flags only overwrite before removing and are not needed for correctness.
LB_SYSV inline int Removefile(const char* path, void*, unsigned flags)
{
	if (path == nullptr) { SetErrno(22); return -1; }
	const std::wstring native = Native(path);
	if (native.empty()) { SetErrno(2); return -1; }
	int result;
	if ((flags & 1u) != 0) result = RemoveNativeTree(native, (flags & 2u) != 0);
	else {
		const DWORD attributes = GetFileAttributesW(native.c_str());
		if (attributes == INVALID_FILE_ATTRIBUTES) result = WinErrToDarwin(GetLastError());
		else result = ((attributes & FILE_ATTRIBUTE_DIRECTORY) ? RemoveDirectoryW(native.c_str()) : DeleteFileW(native.c_str()))
			? 0 : WinErrToDarwin(GetLastError());
	}
	if (result != 0) { SetErrno(result); return -1; }
	return 0;
}
// ---------------------------------------------------------------- CommonCrypto one-shot digests (libSystem)
// CC_MD5/CC_SHA1/CC_SHA256(data, len, md) -> md, through Windows' BCryptHash with its pseudo algorithm handles
// (Windows 10+), loaded at first use. NULL (and no digest) if the host cannot hash.
inline unsigned char* CcDigest(std::uintptr_t algorithm, const void* data, std::uint32_t length, unsigned char* md, unsigned size)
{
	using Hash = LONG (WINAPI*)(void*, unsigned char*, ULONG, unsigned char*, ULONG, unsigned char*, ULONG);
	static const Hash hash = [] { HMODULE m = LoadLibraryW(L"bcrypt.dll"); return m ? reinterpret_cast<Hash>(GetProcAddress(m, "BCryptHash")) : nullptr; }();
	if (hash == nullptr || md == nullptr) return nullptr;
	static const unsigned char empty = 0;
	const LONG status = hash(reinterpret_cast<void*>(algorithm), nullptr, 0,
		const_cast<unsigned char*>(data ? static_cast<const unsigned char*>(data) : &empty), length, md, size);
	return status >= 0 ? md : nullptr;
}
LB_SYSV inline unsigned char* CcMd5(const void* d, std::uint32_t n, unsigned char* md) { return CcDigest(0x21, d, n, md, 16); }
LB_SYSV inline unsigned char* CcSha1(const void* d, std::uint32_t n, unsigned char* md) { return CcDigest(0x31, d, n, md, 20); }
LB_SYSV inline unsigned char* CcSha256(const void* d, std::uint32_t n, unsigned char* md) { return CcDigest(0x41, d, n, md, 32); }
// ---------------------------------------------------------------- CommonCrypto streaming SHA-256 / SHA-512 (libSystem)
// CC_SHA256_Init/Update/Final and CC_SHA512(_Init/_Update/_Final), as Logic 13 uses them. The state lives in the caller's
// CC_SHA256_CTX (104 bytes: count[2], hash[8], wbuf[16] of 32-bit words) / CC_SHA512_CTX (208 bytes, 64-bit words), so a
// context may be copied or dropped without cleanup like on macOS. FIPS 180-4.
struct CcSha256Ctx { std::uint32_t count[2]; std::uint32_t hash[8]; std::uint32_t wbuf[16]; };
struct CcSha512Ctx { std::uint64_t count[2]; std::uint64_t hash[8]; std::uint64_t wbuf[16]; };
static_assert(sizeof(CcSha256Ctx) == 104 && sizeof(CcSha512Ctx) == 208);
inline std::uint32_t CcRor32(std::uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }
inline std::uint64_t CcRor64(std::uint64_t x, int n) { return (x >> n) | (x << (64 - n)); }
inline void CcSha256Block(std::uint32_t* h, const unsigned char* p)
{
	static const std::uint32_t k[64] = {
		0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,
		0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
		0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,
		0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
		0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,
		0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};
	std::uint32_t w[64];
	for (int i = 0; i < 16; ++i) w[i] = (std::uint32_t(p[4*i]) << 24) | (std::uint32_t(p[4*i+1]) << 16) | (std::uint32_t(p[4*i+2]) << 8) | p[4*i+3];
	for (int i = 16; i < 64; ++i) {
		const std::uint32_t s0 = CcRor32(w[i-15], 7) ^ CcRor32(w[i-15], 18) ^ (w[i-15] >> 3);
		const std::uint32_t s1 = CcRor32(w[i-2], 17) ^ CcRor32(w[i-2], 19) ^ (w[i-2] >> 10);
		w[i] = w[i-16] + s0 + w[i-7] + s1;
	}
	std::uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
	for (int i = 0; i < 64; ++i) {
		const std::uint32_t t1 = hh + (CcRor32(e, 6) ^ CcRor32(e, 11) ^ CcRor32(e, 25)) + ((e & f) ^ (~e & g)) + k[i] + w[i];
		const std::uint32_t t2 = (CcRor32(a, 2) ^ CcRor32(a, 13) ^ CcRor32(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		hh = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
	}
	h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
}
inline void CcSha512Block(std::uint64_t* h, const unsigned char* p)
{
	static const std::uint64_t k[80] = {
		0x428a2f98d728ae22ull,0x7137449123ef65cdull,0xb5c0fbcfec4d3b2full,0xe9b5dba58189dbbcull,0x3956c25bf348b538ull,0x59f111f1b605d019ull,
		0x923f82a4af194f9bull,0xab1c5ed5da6d8118ull,0xd807aa98a3030242ull,0x12835b0145706fbeull,0x243185be4ee4b28cull,0x550c7dc3d5ffb4e2ull,
		0x72be5d74f27b896full,0x80deb1fe3b1696b1ull,0x9bdc06a725c71235ull,0xc19bf174cf692694ull,0xe49b69c19ef14ad2ull,0xefbe4786384f25e3ull,
		0x0fc19dc68b8cd5b5ull,0x240ca1cc77ac9c65ull,0x2de92c6f592b0275ull,0x4a7484aa6ea6e483ull,0x5cb0a9dcbd41fbd4ull,0x76f988da831153b5ull,
		0x983e5152ee66dfabull,0xa831c66d2db43210ull,0xb00327c898fb213full,0xbf597fc7beef0ee4ull,0xc6e00bf33da88fc2ull,0xd5a79147930aa725ull,
		0x06ca6351e003826full,0x142929670a0e6e70ull,0x27b70a8546d22ffcull,0x2e1b21385c26c926ull,0x4d2c6dfc5ac42aedull,0x53380d139d95b3dfull,
		0x650a73548baf63deull,0x766a0abb3c77b2a8ull,0x81c2c92e47edaee6ull,0x92722c851482353bull,0xa2bfe8a14cf10364ull,0xa81a664bbc423001ull,
		0xc24b8b70d0f89791ull,0xc76c51a30654be30ull,0xd192e819d6ef5218ull,0xd69906245565a910ull,0xf40e35855771202aull,0x106aa07032bbd1b8ull,
		0x19a4c116b8d2d0c8ull,0x1e376c085141ab53ull,0x2748774cdf8eeb99ull,0x34b0bcb5e19b48a8ull,0x391c0cb3c5c95a63ull,0x4ed8aa4ae3418acbull,
		0x5b9cca4f7763e373ull,0x682e6ff3d6b2b8a3ull,0x748f82ee5defb2fcull,0x78a5636f43172f60ull,0x84c87814a1f0ab72ull,0x8cc702081a6439ecull,
		0x90befffa23631e28ull,0xa4506cebde82bde9ull,0xbef9a3f7b2c67915ull,0xc67178f2e372532bull,0xca273eceea26619cull,0xd186b8c721c0c207ull,
		0xeada7dd6cde0eb1eull,0xf57d4f7fee6ed178ull,0x06f067aa72176fbaull,0x0a637dc5a2c898a6ull,0x113f9804bef90daeull,0x1b710b35131c471bull,
		0x28db77f523047d84ull,0x32caab7b40c72493ull,0x3c9ebe0a15c9bebcull,0x431d67c49c100d4cull,0x4cc5d4becb3e42b6ull,0x597f299cfc657e2aull,
		0x5fcb6fab3ad6faecull,0x6c44198c4a475817ull};
	std::uint64_t w[80];
	for (int i = 0; i < 16; ++i) { std::uint64_t v = 0; for (int j = 0; j < 8; ++j) v = (v << 8) | p[8*i+j]; w[i] = v; }
	for (int i = 16; i < 80; ++i) {
		const std::uint64_t s0 = CcRor64(w[i-15], 1) ^ CcRor64(w[i-15], 8) ^ (w[i-15] >> 7);
		const std::uint64_t s1 = CcRor64(w[i-2], 19) ^ CcRor64(w[i-2], 61) ^ (w[i-2] >> 6);
		w[i] = w[i-16] + s0 + w[i-7] + s1;
	}
	std::uint64_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
	for (int i = 0; i < 80; ++i) {
		const std::uint64_t t1 = hh + (CcRor64(e, 14) ^ CcRor64(e, 18) ^ CcRor64(e, 41)) + ((e & f) ^ (~e & g)) + k[i] + w[i];
		const std::uint64_t t2 = (CcRor64(a, 28) ^ CcRor64(a, 34) ^ CcRor64(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
		hh = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
	}
	h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
}
// count[0]/count[1]: total length in bytes (low/high word); the pending bytes are count[0] % block in wbuf.
LB_SYSV inline int CcSha256Init(CcSha256Ctx* c)
{
	static const std::uint32_t iv[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
	if (c == nullptr) return 0;
	std::memset(c, 0, sizeof *c); std::memcpy(c->hash, iv, sizeof iv); return 1;
}
LB_SYSV inline int CcSha256Update(CcSha256Ctx* c, const void* data, std::uint32_t len)
{
	if (c == nullptr) return 0;
	const auto* p = static_cast<const unsigned char*>(data);
	auto* buf = reinterpret_cast<unsigned char*>(c->wbuf);
	while (len > 0) {
		const std::uint32_t used = c->count[0] % 64, take = (std::min)(len, 64u - used);
		std::memcpy(buf + used, p, take);
		const std::uint32_t before = c->count[0]; c->count[0] += take; if (c->count[0] < before) ++c->count[1];
		p += take; len -= take;
		if (used + take == 64) CcSha256Block(c->hash, buf);
	}
	return 1;
}
LB_SYSV inline int CcSha256Final(unsigned char* md, CcSha256Ctx* c)
{
	if (c == nullptr) return 0;
	const std::uint64_t bits = ((std::uint64_t(c->count[1]) << 32) | c->count[0]) * 8;
	static const unsigned char pad[64] = {0x80};
	const std::uint32_t used = c->count[0] % 64;
	CcSha256Update(c, pad, used < 56 ? 56 - used : 120 - used);
	unsigned char lenbe[8]; for (int i = 0; i < 8; ++i) lenbe[i] = static_cast<unsigned char>(bits >> (56 - 8 * i));
	CcSha256Update(c, lenbe, 8);
	if (md) for (int i = 0; i < 8; ++i) for (int j = 0; j < 4; ++j) md[4*i+j] = static_cast<unsigned char>(c->hash[i] >> (24 - 8 * j));
	std::memset(c, 0, sizeof *c);
	return 1;
}
LB_SYSV inline int CcSha512Init(CcSha512Ctx* c)
{
	static const std::uint64_t iv[8] = {0x6a09e667f3bcc908ull,0xbb67ae8584caa73bull,0x3c6ef372fe94f82bull,0xa54ff53a5f1d36f1ull,
		0x510e527fade682d1ull,0x9b05688c2b3e6c1full,0x1f83d9abfb41bd6bull,0x5be0cd19137e2179ull};
	if (c == nullptr) return 0;
	std::memset(c, 0, sizeof *c); std::memcpy(c->hash, iv, sizeof iv); return 1;
}
LB_SYSV inline int CcSha512Update(CcSha512Ctx* c, const void* data, std::uint32_t len)
{
	if (c == nullptr) return 0;
	const auto* p = static_cast<const unsigned char*>(data);
	auto* buf = reinterpret_cast<unsigned char*>(c->wbuf);
	while (len > 0) {
		const std::uint32_t used = static_cast<std::uint32_t>(c->count[0] % 128), take = (std::min)(len, 128u - used);
		std::memcpy(buf + used, p, take);
		const std::uint64_t before = c->count[0]; c->count[0] += take; if (c->count[0] < before) ++c->count[1];
		p += take; len -= take;
		if (used + take == 128) CcSha512Block(c->hash, buf);
	}
	return 1;
}
LB_SYSV inline int CcSha512Final(unsigned char* md, CcSha512Ctx* c)
{
	if (c == nullptr) return 0;
	const unsigned __int128 bits = ((static_cast<unsigned __int128>(c->count[1]) << 64) | c->count[0]) * 8;
	static const unsigned char pad[128] = {0x80};
	const std::uint32_t used = static_cast<std::uint32_t>(c->count[0] % 128);
	CcSha512Update(c, pad, used < 112 ? 112 - used : 240 - used);
	unsigned char lenbe[16]; for (int i = 0; i < 16; ++i) lenbe[i] = static_cast<unsigned char>(bits >> (120 - 8 * i));
	CcSha512Update(c, lenbe, 16);
	if (md) for (int i = 0; i < 8; ++i) for (int j = 0; j < 8; ++j) md[8*i+j] = static_cast<unsigned char>(c->hash[i] >> (56 - 8 * j));
	std::memset(c, 0, sizeof *c);
	return 1;
}
LB_SYSV inline unsigned char* CcSha512(const void* d, std::uint32_t n, unsigned char* md)
{
	CcSha512Ctx c; CcSha512Init(&c); CcSha512Update(&c, d, n); CcSha512Final(md, &c); return md;
}
LB_SYSV inline FILE* Fopen(const char* path, const char* mode)
{
	static const char* filter = std::getenv("LB_TRACE_FOPEN");
	const bool trace = filter && path && std::strstr(path, filter);
	const std::wstring native = Native(path);
	if (native.empty() || mode == nullptr) {
		if (trace) std::fprintf(stderr, "LB_FOPEN unmapped path=%s\n", path);
		SetErrno(2);
		return nullptr;
	}
	// Darwin has one byte-stream mode. Passing both 't' and 'b' to the
	// Windows CRT invokes the invalid-parameter handler before fopen returns.
	if (!*mode || !std::strchr("rwa", *mode)) { SetErrno(22); return nullptr; }
	bool update = false, exclusive = false;
	for (const char* c = mode + 1; *c; ++c) {
		switch (*c) {
		case 'b': case 't': case 'e': break;
		case '+': update = true; break;
		case 'x':
			if (*mode != 'w') { SetErrno(22); return nullptr; }
			exclusive = true;
			break;
		default: SetErrno(22); return nullptr;
		}
	}
	wchar_t m[5] = {static_cast<wchar_t>(*mode), L'b'};
	unsigned pos = 2;
	if (update) m[pos++] = L'+';
	if (exclusive) m[pos++] = L'x';
	FILE* f = _wfopen(native.c_str(), m);
	if (trace) {
		const int saved = errno;
		std::fprintf(stderr, "LB_FOPEN mode=%s crt_error=%d path=%s\n", mode, f ? 0 : saved, path);
		errno = saved;
	}
	if (f == nullptr) SetErrno(errno == ENOENT ? 2 : errno == EACCES ? 13 : errno == EEXIST ? 17 : 5);
	return f;
}
LB_SYSV inline int Fclose(FILE* f) { return f ? std::fclose(f) : -1; }
LB_SYSV inline int Feof(FILE* f) { return f ? std::feof(f) : 0; }
LB_SYSV inline char* Fgets(char* s, int n, FILE* f) { return f ? std::fgets(s, n, f) : nullptr; }
LB_SYSV inline std::size_t Fread(void* p, std::size_t size, std::size_t n, FILE* f) { return f ? std::fread(p, size, n, f) : 0; }
LB_SYSV inline void Rewind(FILE* f) { if (f) std::rewind(f); }
LB_SYSV inline int Fseek(FILE* f, long long off, int whence) { return f ? _fseeki64(f, off, whence) : -1; }
LB_SYSV inline long long Ftello(FILE* f) { return f ? _ftelli64(f) : -1; }
LB_SYSV inline int Getc(FILE* f) { return f ? std::fgetc(f) : -1; }
LB_SYSV inline int Ungetc(int c, FILE* f) { return f ? std::ungetc(c, f) : -1; }
LB_SYSV inline void Setbuf(FILE* f, char* buf) { if (f) std::setvbuf(f, buf, buf ? _IOFBF : _IONBF, BUFSIZ); }
// Wide stream I/O: UTF-8 encoded bytes on the narrow stream.
LB_SYSV inline wchar32 Getwc(FILE* f)
{
	if (!f) return static_cast<wchar32>(-1);
	char buf[4]; int n = 0;
	for (;;) {
		const int c = std::fgetc(f);
		if (c == EOF) return static_cast<wchar32>(-1);
		buf[n++] = static_cast<char>(c);
		wchar32 w = 0;
		const long r = DecodeUtf8(buf, n, &w);
		if (r >= 0) return w;
		if (r == -1 || n == 4) return static_cast<wchar32>(-1);
	}
}
LB_SYSV inline wchar32 Ungetwc(wchar32 c, FILE* f)
{
	char buf[4]; const int n = EncodeUtf8(c, buf);
	if (!f || n != 1) return static_cast<wchar32>(-1); // only single-byte pushback is supported by the CRT
	return std::ungetc(buf[0], f) == EOF ? static_cast<wchar32>(-1) : c;
}
LB_SYSV inline wchar32 Fputwc(wchar32 c, FILE* f)
{
	char buf[4]; const int n = EncodeUtf8(c, buf);
	if (!f || n < 0) return static_cast<wchar32>(-1);
	return std::fwrite(buf, 1, n, f) == static_cast<std::size_t>(n) ? c : static_cast<wchar32>(-1);
}
LB_SYSV inline int Remove(const char* path)
{
	const std::wstring native = Native(path);
	if (native.empty()) { SetErrno(2); return -1; }
	if (DeleteFileW(native.c_str()) || RemoveDirectoryW(native.c_str())) return 0;
	SetErrno(GetLastError() == ERROR_ACCESS_DENIED ? 13 : 2);
	return -1;
}
// realpath: resolve "." / ".." lexically (Darwin form), require existence.
LB_SYSV inline char* Realpath(const char* path, char* resolved)
{
	if (path == nullptr) { SetErrno(22); return nullptr; }
	const std::wstring native = Native(path);
	if (native.empty() || GetFileAttributesW(native.c_str()) == INVALID_FILE_ATTRIBUTES) { SetErrno(2); return nullptr; }
	std::string in = path;
	if (in.empty() || in[0] != '/') {
		char cwd[1024] = "/";
		using GetcwdFn = char* (*)(char*, std::size_t);
		if (auto fn = reinterpret_cast<GetcwdFn>(darling_windows_host_symbol("_getcwd"))) fn(cwd, sizeof(cwd));
		in = std::string(cwd) + "/" + in;
	}
	std::string out;
	std::size_t i = 0;
	while (i < in.size()) {
		while (i < in.size() && in[i] == '/') ++i;
		std::size_t j = in.find('/', i); if (j == std::string::npos) j = in.size();
		const std::string part = in.substr(i, j - i);
		if (part == "..") { const auto k = out.rfind('/'); out = k == std::string::npos ? "" : out.substr(0, k); }
		else if (!part.empty() && part != ".") out += "/" + part;
		i = j;
	}
	if (out.empty()) out = "/";
	if (out.size() >= 1024) { SetErrno(63 /* ENAMETOOLONG */); return nullptr; }
	char* dst = resolved ? resolved : static_cast<char*>(lb_objc4::ZoneMalloc(nullptr, 1024));
	std::memcpy(dst, out.c_str(), out.size() + 1);
	return dst;
}
struct DarwinStatvfs { unsigned long long f_bsize, f_frsize; unsigned f_blocks, f_bfree, f_bavail, f_files, f_ffree, f_favail;
	unsigned long long f_fsid, f_flag, f_namemax; };
LB_SYSV inline int Statvfs(const char* path, DarwinStatvfs* out)
{
	const std::wstring native = Native(path);
	ULARGE_INTEGER avail{}, total{}, free{};
	if (native.empty() || out == nullptr || !GetDiskFreeSpaceExW(native.c_str(), &avail, &total, &free)) { SetErrno(2); return -1; }
	std::memset(out, 0, sizeof(*out));
	out->f_bsize = out->f_frsize = 4096;
	auto clamp = [](unsigned long long v) { return static_cast<unsigned>(v > 0xffffffffull ? 0xffffffffull : v); };
	out->f_blocks = clamp(total.QuadPart / 4096); out->f_bfree = clamp(free.QuadPart / 4096); out->f_bavail = clamp(avail.QuadPart / 4096);
	out->f_namemax = 255;
	return 0;
}
// statfs/fstatfs (Darwin struct statfs with 64-bit inodes, 2168 bytes). The values come from the Windows volume:
// sizes from GetDiskFreeSpaceExW, the file system name from GetVolumeInformationW in lower case ("ntfs"). SQLite opens
// no database without fstatfs (it picks its locking style from the file system name). For fstatfs the descriptor's
// own volume is not known here, so the volume of the current directory is reported. [ASSUMPTION: guest files of one
// process lie on one volume; true for LogicBridge's prefix and sandbox home.]
struct DarwinStatfs64 {
	std::uint32_t f_bsize; std::int32_t f_iosize; std::uint64_t f_blocks, f_bfree, f_bavail, f_files, f_ffree;
	std::int32_t f_fsid[2]; std::uint32_t f_owner, f_type, f_flags, f_fssubtype;
	char f_fstypename[16]; char f_mntonname[1024]; char f_mntfromname[1024]; std::uint32_t f_flags_ext; std::uint32_t f_reserved[7];
};
static_assert(sizeof(DarwinStatfs64) == 2168, "Darwin struct statfs (INODE64) is 2168 bytes");
inline int FillStatfs(const std::wstring& native, DarwinStatfs64* out)
{
	if (out == nullptr) { SetErrno(14 /* EFAULT */); return -1; }
	// GetDiskFreeSpaceExW wants a directory: ask for the volume the path lies on (the file itself may not exist yet,
	// as when SQLite creates a database).
	wchar_t volume[MAX_PATH] = L"";
	if (!native.empty() && !GetVolumePathNameW(native.c_str(), volume, MAX_PATH)) { SetErrno(2); return -1; }
	ULARGE_INTEGER avail{}, total{}, freeBytes{};
	if (!GetDiskFreeSpaceExW(native.empty() ? nullptr : volume, &avail, &total, &freeBytes)) { SetErrno(2); return -1; }
	std::memset(out, 0, sizeof(*out));
	out->f_bsize = 4096; out->f_iosize = 1 << 20;
	out->f_blocks = total.QuadPart / 4096; out->f_bfree = freeBytes.QuadPart / 4096; out->f_bavail = avail.QuadPart / 4096;
	out->f_files = 0xffffffffull; out->f_ffree = 0xffffffffull;
	out->f_flags = 0x00001000 /* MNT_LOCAL */;
	wchar_t root[MAX_PATH] = L"", fsName[32] = L"";
	DWORD serial = 0;
	if (!native.empty() && GetVolumePathNameW(native.c_str(), root, MAX_PATH) &&
	    GetVolumeInformationW(root, nullptr, 0, &serial, nullptr, nullptr, fsName, 32)) {
		out->f_fsid[0] = static_cast<std::int32_t>(serial);
	} else if (native.empty() && GetVolumeInformationW(nullptr, nullptr, 0, &serial, nullptr, nullptr, fsName, 32)) {
		out->f_fsid[0] = static_cast<std::int32_t>(serial);
	}
	for (int i = 0; i < 15 && fsName[i]; i++) out->f_fstypename[i] = static_cast<char>(fsName[i] < 128 ? std::tolower(fsName[i]) : '?');
	if (out->f_fstypename[0] == 0) std::strcpy(out->f_fstypename, "ntfs");
	std::strcpy(out->f_mntonname, "/");
	std::strcpy(out->f_mntfromname, "/dev/disk0s1");
	return 0;
}
LB_SYSV inline int Statfs64(const char* path, DarwinStatfs64* out)
{
	const std::wstring native = Native(path);
	if (native.empty()) { SetErrno(2); return -1; }
	return FillStatfs(native, out);
}
LB_SYSV inline int Fstatfs64(int fd, DarwinStatfs64* out)
{
	if (fd < 0) { SetErrno(9 /* EBADF */); return -1; }
	return FillStatfs(std::wstring(), out);
}
// *at() variants and copyfile: libc++ <filesystem> paths not supported yet.
LB_SYSV inline int Unsupported() { SetErrno(45 /* ENOTSUP */); return -1; }
// *at() file calls: Wintosh implements them (darling_windows_*at, host ABI); AT_FDCWD is -2 as on Darwin.
// openat is variadic; the mode arrives in the fourth integer register like a fixed argument.
LB_SYSV inline int Openat(int dirfd, const char* path, int flags, int mode) { return darling_windows_openat(dirfd, path, flags, mode); }
// rand_r (reentrant LCG, the FreeBSD/Darwin algorithm), nan and the classification helper <math.h> expands to.
LB_SYSV inline int RandR(unsigned* seed)
{
	if (seed == nullptr) return 0;
	long hi = static_cast<long>(*seed % 0x7ffffffeu) + 1, lo = 0, x = hi;
	hi = x / 127773; lo = x % 127773;
	x = 16807 * lo - 2836 * hi;
	if (x < 0) x += 0x7fffffff;
	*seed = static_cast<unsigned>(--x);
	return static_cast<int>(x);
}
LB_SYSV inline double Nan(const char*) { return std::numeric_limits<double>::quiet_NaN(); }
// Darwin FP_* classes: NAN 1, INFINITE 2, ZERO 3, NORMAL 4, SUBNORMAL 5.
LB_SYSV inline int FpClassifyD(double v)
{
	switch (std::fpclassify(v)) {
	case FP_NAN: return 1;
	case FP_INFINITE: return 2;
	case FP_ZERO: return 3;
	case FP_SUBNORMAL: return 5;
	default: return 4;
	}
}
LB_SYSV inline int Unlinkat(int dirfd, const char* path, int flags) { return darling_windows_unlinkat(dirfd, path, flags); }
LB_SYSV inline void* UnsupportedPtr() { SetErrno(45); return nullptr; }
LB_SYSV inline void* CopyfileStateAlloc()
{
	CopyState* s = static_cast<CopyState*>(std::calloc(1, sizeof(CopyState)));
	if (s != nullptr) s->from_fd = s->to_fd = -2;
	return s;
}
LB_SYSV inline int CopyfileStateFree(void* p)
{
	CopyState* s = static_cast<CopyState*>(p);
	if (s != nullptr) { std::free(s->from); std::free(s->to); std::free(s); }
	return 0;
}
LB_SYSV inline int CopyfileStateGet(void* p, unsigned what, void* out)
{
	CopyState* s = static_cast<CopyState*>(p);
	if (s == nullptr || out == nullptr) { SetErrno(14 /* EFAULT */); return -1; }
	switch (what) {
	case 1: *static_cast<int*>(out) = s->from_fd; return 0;
	case 2: *static_cast<char**>(out) = s->from; return 0;
	case 3: *static_cast<int*>(out) = s->to_fd; return 0;
	case 4: *static_cast<char**>(out) = s->to; return 0;
	case 6: *static_cast<CopyCallback*>(out) = s->callback; return 0;
	case 7: *static_cast<void**>(out) = s->context; return 0;
	case 8: *static_cast<std::int64_t*>(out) = s->copied; return 0;
	case 9: *static_cast<char**>(out) = nullptr; return 0;
	case 10: *static_cast<bool*>(out) = false; return 0; // COPYFILE_STATE_WAS_CLONED: always a copy
	default: SetErrno(22); return -1;
	}
}
LB_SYSV inline int CopyfileStateSet(void* p, unsigned what, const void* in)
{
	CopyState* s = static_cast<CopyState*>(p);
	if (s == nullptr || (in == nullptr && what != 6 && what != 7)) { SetErrno(14); return -1; }
	switch (what) { // (the callback and its context are passed as such, everything else by its address)
	case 1: s->from_fd = *static_cast<const int*>(in); return 0;
	case 2: std::free(s->from); s->from = _strdup(static_cast<const char*>(in)); return 0;
	case 3: s->to_fd = *static_cast<const int*>(in); return 0;
	case 4: std::free(s->to); s->to = _strdup(static_cast<const char*>(in)); return 0;
	case 6: s->callback = reinterpret_cast<CopyCallback>(const_cast<void*>(in)); return 0;
	case 7: s->context = const_cast<void*>(in); return 0;
	default: SetErrno(22); return -1;
	}
}
LB_SYSV inline void MemsetPattern16(void* b, const void* pattern, std::size_t len)
{
	auto* d = static_cast<unsigned char*>(b);
	const auto* p = static_cast<const unsigned char*>(pattern);
	for (std::size_t i = 0; i < len; ++i) d[i] = p[i & 15];
}

// ---------------------------------------------------------------- libswiftCore needs
LB_SYSV inline double Cos(double x) { return std::cos(x); }
LB_SYSV inline float Cosf(float x) { return std::cos(x); }
LB_SYSV inline float Sinf(float x) { return std::sin(x); }
LB_SYSV inline float Tanf(float x) { return std::tan(x); }
LB_SYSV inline double Exp(double x) { return std::exp(x); }
LB_SYSV inline double Exp2(double x) { return std::exp2(x); }
LB_SYSV inline float Exp2f(float x) { return std::exp2(x); }
LB_SYSV inline double Fma(double a, double b, double c) { return std::fma(a, b, c); }
LB_SYSV inline float Fmaf(float a, float b, float c) { return std::fma(a, b, c); }
LB_SYSV inline float Fmodf(float a, float b) { return std::fmod(a, b); }
LB_SYSV inline double Log10(double x) { return std::log10(x); }
LB_SYSV inline float Log10f(float x) { return std::log10(x); }
LB_SYSV inline double Log2(double x) { return std::log2(x); }
LB_SYSV inline float Log2f(float x) { return std::log2(x); }
LB_SYSV inline float Logf(float x) { return std::log(x); }
LB_SYSV inline double Remainder(double a, double b) { return std::remainder(a, b); }
LB_SYSV inline float Remainderf(float a, float b) { return std::remainder(a, b); }
LB_SYSV inline double Sqrt(double x) { return std::sqrt(x); }
LB_SYSV inline float Sqrtf(float x) { return std::sqrt(x); }
LB_SYSV inline float Fmaxf(float a, float b) { return std::fmax(a, b); }
LB_SYSV inline float Fminf(float a, float b) { return std::fmin(a, b); }
LB_SYSV inline void Flockfile(FILE* f) { if (f) _lock_file(f); }
LB_SYSV inline void Funlockfile(FILE* f) { if (f) _unlock_file(f); }
LB_SYSV inline int Fputc(int c, FILE* f) { return f ? std::fputc(c, f) : -1; }
LB_SYSV inline int Fputs(const char* s, FILE* f) { return f && s ? std::fputs(s, f) : -1; }
// getline: the buffer belongs to the guest allocator (guest code frees it).
LB_SYSV inline long long Getline(char** line, std::size_t* cap, FILE* f)
{
	if (line == nullptr || cap == nullptr || f == nullptr) { SetErrno(22 /* EINVAL */); return -1; }
	std::size_t len = 0;
	for (;;) {
		const int c = std::fgetc(f);
		if (c == EOF) { if (len == 0) return -1; break; }
		if (*line == nullptr || len + 2 > *cap) {
			const std::size_t want = (*cap < 64 ? 128 : *cap * 2);
			auto* grown = static_cast<char*>(lb_objc4::ZoneRealloc(nullptr, *line, want));
			if (grown == nullptr) { SetErrno(12 /* ENOMEM */); return -1; }
			*line = grown; *cap = want;
		}
		(*line)[len++] = static_cast<char>(c);
		if (c == '\n') break;
	}
	(*line)[len] = 0;
	return static_cast<long long>(len);
}
// getsectiondata: slid section address of a loaded image.
LB_SYSV inline void* Getsectiondata(const void* mh, const char* segname, const char* sectname, unsigned long long* size)
{
	const lb_cf::Sect64* sect = lb_cf::GetSectByNameFromHeader64(mh, segname, sectname);
	const lb_cf::Seg64* text = lb_cf::FindSegment(mh, "__TEXT");
	if (sect == nullptr || text == nullptr) { if (size) *size = 0; return nullptr; }
	if (size) *size = sect->size;
	const auto slide = reinterpret_cast<std::uintptr_t>(mh) - static_cast<std::uintptr_t>(text->vmaddr);
	return reinterpret_cast<void*>(static_cast<std::uintptr_t>(sect->addr) + slide);
}
// _dyld_find_unwind_sections (dyld's API for libunwind): the image that contains the address and its
// __TEXT,__eh_frame and __TEXT,__unwind_info sections, slid. False when no loaded Mach-O image contains it (a host
// frame), which ends the unwind there.
struct DyldUnwindSections {
	const void* mh; const void* dwarf_section; std::uintptr_t dwarf_section_length;
	const void* compact_unwind_section; std::uintptr_t compact_unwind_section_length;
};
LB_SYSV inline bool DyldFindUnwindSections(void* address, DyldUnwindSections* info)
{
	if (info == nullptr) return false;
	const auto images = lb_objc4::Images();
	const auto* image = lb_objc4::ImageContaining(images, address);
	if (image == nullptr) return false;
	unsigned long long dwarf_size = 0, compact_size = 0;
	void* dwarf = Getsectiondata(image->header, "__TEXT", "__eh_frame", &dwarf_size);
	void* compact = Getsectiondata(image->header, "__TEXT", "__unwind_info", &compact_size);
	if (dwarf == nullptr && compact == nullptr) return false;
	info->mh = image->header;
	info->dwarf_section = dwarf; info->dwarf_section_length = static_cast<std::uintptr_t>(dwarf_size);
	info->compact_unwind_section = compact; info->compact_unwind_section_length = static_cast<std::uintptr_t>(compact_size);
	return true;
}
LB_SYSV inline void* MallocZoneFromPtr(const void*) { return lb_objc4::DefaultZone(); }
// The guest system identifies itself as macOS 15.6 (Logic Pro 12 needs macOS 15+).
struct OsSystemVersion { std::uint32_t major, minor, patch; };
LB_SYSV inline int OsSystemVersionGetCurrentVersion(OsSystemVersion* v)
{
	if (v == nullptr) return 22;
	v->major = 15; v->minor = 6; v->patch = 0;
	return 0;
}
// C11 Annex K memset_s: never optimized away; EINVAL/ERANGE like Darwin.
LB_SYSV inline int MemsetS(void* s, std::size_t smax, int c, std::size_t n)
{
	if (s == nullptr) return 22;
	const bool too_big = n > smax;
	volatile unsigned char* p = static_cast<volatile unsigned char*>(s);
	for (std::size_t i = 0, e = too_big ? smax : n; i < e; ++i) p[i] = static_cast<unsigned char>(c);
	return too_big ? 84 /* EOVERFLOW */ : 0;
}
// QoS of the calling thread: guests run at QOS_CLASS_DEFAULT (0x15) for now.
LB_SYSV inline unsigned QosClassSelf() { return 0x15; }
// clock_gettime_nsec_np: 0 with errno set on an unknown clock, like Darwin.
LB_SYSV inline std::uint64_t ClockGettimeNsecNp(int clock_id)
{
	darling_timespec ts{};
	if (darling_windows_clock_gettime(clock_id, &ts) != 0) return 0;
	return static_cast<std::uint64_t>(ts.tv_sec) * 1000000000ull + static_cast<std::uint64_t>(ts.tv_nsec);
}
// No dyld shared cache, hence no objc constants living in it.
LB_SYSV inline bool DyldIsObjcConstant(int, const void*) { return false; }

// Data symbols.
inline long g_timezone_value = 0;
inline char* g_tzname_value[2] = {const_cast<char*>("UTC"), const_cast<char*>("UTC")};

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strcmp(n, "mb_cur_max") == 0) return reinterpret_cast<std::uintptr_t>(&g_mb_cur_max);
	if (std::strcmp(n, "timezone") == 0) {
		long bias = 0; _get_timezone(&bias); g_timezone_value = bias;
		return reinterpret_cast<std::uintptr_t>(&g_timezone_value);
	}
	if (std::strcmp(n, "tzname") == 0) return reinterpret_cast<std::uintptr_t>(g_tzname_value);
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("divti3", Divti3), LB_E("modti3", Modti3), LB_E("umodti3", Umodti3), LB_E("sincos_stret", SincosStret), LB_E("asin", Asin), LB_E("atan", Atan),
		LB_E("atan2", Atan2), LB_E("log", Log), LB_E("pow", Pow), LB_E("round", Round), LB_E("sin", Sin),
		LB_E("tan", Tan), LB_E("expf", Expf), LB_E("tanhf", Tanhf), LB_E("div", Div),
		LB_E("newlocale", Newlocale), LB_E("freelocale", Freelocale), LB_E("setlocale", Setlocale),
		LB_E("mb_cur_max_l", MbCurMaxL), LB_E("tolower_l", TolowerL), LB_E("toupper_l", ToupperL),
		LB_E("maskrune_l", MaskruneL), LB_E("localeconv_l", LocaleconvL), LB_E("nl_langinfo", NlLanginfo),
		LB_E("catopen", Catopen), LB_E("catgets", Catgets), LB_E("catclose", Catclose),
		LB_E("strcoll_l", StrcollL), LB_E("strxfrm_l", StrxfrmL), LB_E("strtof_l", StrtofL), LB_E("strftime_l", StrftimeL),
		LB_E("mbrtowc_l", MbrtowcL), LB_E("mbrlen_l", MbrlenL), LB_E("mbtowc_l", MbtowcL), LB_E("wcrtomb_l", WcrtombL),
		LB_E("wctob_l", WctobL), LB_E("btowc_l", BtowcL), LB_E("mbsnrtowcs_l", MbsnrtowcsL), LB_E("mbsrtowcs_l", MbsrtowcsL),
		LB_E("mbstowcs", Mbstowcs), LB_E("wcsnrtombs_l", WcsnrtombsL), LB_E("wcstombs", Wcstombs), LB_E("wcslen", Wcslen),
		LB_E("wmemchr", Wmemchr), LB_E("wmemcmp", Wmemcmp), LB_E("wcscoll_l", WcscollL), LB_E("wcsxfrm_l", WcsxfrmL),
		LB_E("wcstod", Wcstod), LB_E("wcstof", Wcstof), LB_E("wcstol", Wcstol), LB_E("wcstoll", Wcstol),
		LB_E("wcstoul", Wcstoul), LB_E("wcstoull", Wcstoul),
		LB_E("fopen", Fopen), LB_E("fclose", Fclose), LB_E("feof", Feof), LB_E("fgets", Fgets), LB_E("fread", Fread),
		LB_E("rewind", Rewind), LB_E("fseek", Fseek), LB_E("fseeko", Fseek), LB_E("ftello", Ftello), LB_E("getc", Getc),
		LB_E("ungetc", Ungetc), LB_E("setbuf", Setbuf), LB_E("getwc", Getwc), LB_E("ungetwc", Ungetwc), LB_E("fputwc", Fputwc),
		LB_E("remove", Remove), LB_E("realpath$DARWIN_EXTSN", Realpath), LB_E("realpath", Realpath), LB_E("statvfs", Statvfs), LB_E("statfs$INODE64", Statfs64), LB_E("fstatfs$INODE64", Fstatfs64), LB_E("statfs", Statfs64), LB_E("fstatfs", Fstatfs64),
		LB_E("rand_r", RandR), LB_E("nan", Nan), LB_E("fpclassifyd", FpClassifyD),
		LB_E("openat", Openat), LB_E("unlinkat", Unlinkat), LB_E("fchmodat", Unsupported), LB_E("fcopyfile", Fcopyfile), LB_E("copyfile", Copyfile), LB_E("CC_MD5", CcMd5), LB_E("CC_SHA1", CcSha1), LB_E("CC_SHA256", CcSha256), LB_E("CC_SHA256_Init", CcSha256Init), LB_E("CC_SHA256_Update", CcSha256Update), LB_E("CC_SHA256_Final", CcSha256Final), LB_E("CC_SHA512", CcSha512), LB_E("CC_SHA512_Init", CcSha512Init), LB_E("CC_SHA512_Update", CcSha512Update), LB_E("CC_SHA512_Final", CcSha512Final), LB_E("removefile", Removefile),
		LB_E("fdopendir$INODE64", lb_cf::Fdopendir), LB_E("copyfile_state_alloc", CopyfileStateAlloc),
		LB_E("copyfile_state_get", CopyfileStateGet), LB_E("copyfile_state_set", CopyfileStateSet),
		LB_E("copyfile_state_free", CopyfileStateFree), LB_E("memset_pattern16", MemsetPattern16),
		LB_E("asprintf_l", lb_libc_asprintf_l), LB_E("sscanf_l", lb_libc_sscanf_l), LB_E("swprintf", lb_libc_swprintf),
		LB_E("strtol", Strtol64), LB_E("strtoll", Strtol64), LB_E("strtoimax", Strtol64),
		LB_E("strtoul", Strtoul64), LB_E("strtoull", Strtoul64), LB_E("strtoumax", Strtoul64),
		LB_E("strtold_l", lb_libc_strtold), LB_E("strtold", lb_libc_strtold), LB_E("wcstold", lb_libc_wcstold),
		LB_E("cos", Cos), LB_E("cosf", Cosf), LB_E("sinf", Sinf), LB_E("tanf", Tanf), LB_E("exp", Exp), LB_E("exp2", Exp2),
		LB_E("exp2f", Exp2f), LB_E("fma", Fma), LB_E("fmaf", Fmaf), LB_E("fmodf", Fmodf), LB_E("log10", Log10),
		LB_E("log10f", Log10f), LB_E("log2", Log2), LB_E("log2f", Log2f), LB_E("logf", Logf), LB_E("remainder", Remainder),
		LB_E("remainderf", Remainderf), LB_E("sqrt", Sqrt), LB_E("sqrtf", Sqrtf), LB_E("fmaxf", Fmaxf), LB_E("fminf", Fminf),
		LB_E("flockfile", Flockfile), LB_E("funlockfile", Funlockfile), LB_E("fputc", Fputc), LB_E("putc", Fputc),
		LB_E("fputs", Fputs), LB_E("getline", Getline), LB_E("getsectiondata", Getsectiondata), LB_E("_dyld_find_unwind_sections", DyldFindUnwindSections),
		LB_E("malloc_zone_from_ptr", MallocZoneFromPtr), LB_E("os_system_version_get_current_version", OsSystemVersionGetCurrentVersion),
		LB_E("dyld_is_objc_constant", DyldIsObjcConstant), LB_E("memset_s", MemsetS), LB_E("clock_gettime_nsec_np", ClockGettimeNsecNp), LB_E("qos_class_self", QosClassSelf),
		LB_E("floorl", lb_libc_floorl), LB_E("ceill", lb_libc_ceill), LB_E("truncl", lb_libc_truncl),
		LB_E("rintl", lb_libc_rintl), LB_E("nearbyintl", lb_libc_rintl), LB_E("roundl", lb_libc_roundl),
		LB_E("fmodl", lb_libc_fmodl), LB_E("remainderl", lb_libc_remainderl), LB_E("sinl", lb_libc_sinl),
		LB_E("cosl", lb_libc_cosl), LB_E("logl", lb_libc_logl), LB_E("log2l", lb_libc_log2l), LB_E("log10l", lb_libc_log10l),
		LB_E("exp2l", lb_libc_exp2l), LB_E("expl", lb_libc_expl), LB_E("fmal", lb_libc_fmal),
	};
#undef LB_E
	for (const auto& entry : entries)
		if (std::strcmp(n, entry.name) == 0) return entry.address;
	return 0;
}

#undef LB_SYSV
} // namespace lb_libc

extern "C" LB_LIBC_SYSV int lb_libc_vasprintf_l(char** out, void*, const char* fmt, void* ap)
{
	const std::string text = lb_abi::Format(fmt, static_cast<lb_abi::SysvVaList*>(ap));
	auto* p = static_cast<char*>(lb_objc4::ZoneMalloc(nullptr, text.size() + 1));
	if (p == nullptr) { if (out) *out = nullptr; return -1; }
	std::memcpy(p, text.c_str(), text.size() + 1);
	*out = p;
	return static_cast<int>(text.size());
}
extern "C" LB_LIBC_SYSV int lb_libc_vsscanf_l(const char* str, void*, const char* fmt, void* ap)
{
	return lb_cf_vsscanf(str, fmt, ap);
}
// swprintf with a wide (UTF-32) format: libc++ formats numbers this way; the
// format and output are ASCII in practice. %ls arguments are not supported.
extern "C" LB_LIBC_SYSV int lb_libc_vswprintf(char32_t* out, std::size_t n, const char32_t* fmt, void* ap)
{
	std::string narrow;
	for (const char32_t* c = fmt; *c; ++c) narrow += *c < 0x80 ? static_cast<char>(*c) : '?';
	const std::string text = lb_abi::Format(narrow.c_str(), static_cast<lb_abi::SysvVaList*>(ap));
	if (n == 0) return -1;
	if (text.size() >= n) { for (std::size_t i = 0; i + 1 < n; ++i) out[i] = static_cast<unsigned char>(text[i]); out[n - 1] = 0; return -1; }
	for (std::size_t i = 0; i < text.size(); ++i) out[i] = static_cast<unsigned char>(text[i]);
	out[text.size()] = 0;
	return static_cast<int>(text.size());
}
extern "C" LB_LIBC_SYSV double lb_libc_strtod_for_ld(const char* s, char** end) { return std::strtod(s, end); }
extern "C" LB_LIBC_SYSV double lb_libc_wcstod_for_ld(const char32_t* s, char32_t** end) { return lb_libc::Wcstod(s, end); }
#else
namespace lb_libc { inline std::uintptr_t Resolve(const char*) { return 0; } }
#endif
