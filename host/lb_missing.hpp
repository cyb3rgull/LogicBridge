#pragma once
// LogicBridge R540: functions Logic's frameworks import that nothing supplied. Such a call ended the program ("DEFERRED_SYMBOL_CALLED"): the
// Vintage EQs with their circuits (LAPACK), the content browser's recursive locks. Found with LB_DEFERRED_ALL=1. SysV (guest) ABI.
#include "lb_lapack.hpp"
#include <memory>
#define LB_SYSV __attribute__((sysv_abi))
// ---- 80-bit numbers (SysV: argument on the stack, result in st(0); the x87 unit of a Windows thread rounds to 53 bits unless told otherwise)
extern "C" { void lb_missing_frexpl(); void lb_missing_ldexpl(); void lb_missing_log1pl(); void lb_missing_expm1l(); }
__asm__(R"(
.intel_syntax noprefix
.text
.macro LB_M87_ENTER name
.globl \name
.p2align 4
\name:
    sub rsp, 24
    fnstcw word ptr [rsp]
    mov word ptr [rsp+2], 0x37F
    fldcw word ptr [rsp+2]
    movzx eax, word ptr [rsp+40]
    and eax, 0x7FFF
.endm
.macro LB_M87_LEAVE
    fldcw word ptr [rsp]
    add rsp, 24
    ret
.endm
LB_M87_ENTER lb_missing_frexpl
    fld tbyte ptr [rsp+32]
    mov dword ptr [rdi], 0
    cmp eax, 0x7FFF
    je 1f
    cmp qword ptr [rsp+32], 0
    je 1f
    fxtract
    fxch st(1)
    fistp dword ptr [rsp+8]
    mov eax, dword ptr [rsp+8]
    inc eax
    mov dword ptr [rdi], eax
    mov dword ptr [rsp+8], 0x3F000000
    fmul dword ptr [rsp+8]
1:
LB_M87_LEAVE
LB_M87_ENTER lb_missing_ldexpl
    mov dword ptr [rsp+8], edi
    fild dword ptr [rsp+8]
    fld tbyte ptr [rsp+32]
    fscale
    fstp st(1)
LB_M87_LEAVE
LB_M87_ENTER lb_missing_log1pl
    fldln2
    fld tbyte ptr [rsp+32]
    cmp eax, 0x3FFD
    jb 1f
    fld1
    faddp st(1), st
    fyl2x
    jmp 2f
1:
    fyl2xp1
2:
LB_M87_LEAVE
LB_M87_ENTER lb_missing_expm1l
    fld tbyte ptr [rsp+32]
    cmp eax, 0x7FFF
    jne 1f
    test byte ptr [rsp+41], 0x80
    jz 2f
    mov rax, qword ptr [rsp+32]
    shl rax, 1
    jnz 2f
    fstp st(0)
    fld1
    fchs
    jmp 2f
1:
    fldl2e
    fmulp st(1), st
    fld st(0)
    frndint
    fxch st(1)
    fsub st, st(1)
    f2xm1
    fscale
    fld1
    fstp tbyte ptr [rsp+8]
    fxch st(1)
    fld tbyte ptr [rsp+8]
    fscale
    fstp st(1)
    fld1
    fsubp st(1), st
    faddp st(1), st
2:
LB_M87_LEAVE
.att_syntax prefix
)");
namespace lb_missing {
// ---- what libc++ hashes pointers and strings with (Google's CityHash64, as in its headers of before)
inline std::uint64_t Word(const char* p) { std::uint64_t v; std::memcpy(&v, p, 8); return v; }
inline std::uint32_t Half(const char* p) { std::uint32_t v; std::memcpy(&v, p, 4); return v; }
inline std::uint64_t Turn(std::uint64_t v, int by) { return by == 0 ? v : v >> by | v << (64 - by); }
inline std::uint64_t Mix(std::uint64_t v) { return v ^ v >> 47; }
constexpr std::uint64_t kCity0 = 0xc3a5c85c97cb3127ull, kCity1 = 0xb492b66fbe98f273ull, kCity2 = 0x9ae16a3b2f90404full, kCity3 = 0xc949c7dec4ecb8d1ull;
inline std::uint64_t Hash16(std::uint64_t u, std::uint64_t v)
{
	constexpr std::uint64_t mul = 0x9ddfea08eb382d69ull; const std::uint64_t a = Mix((u ^ v) * mul); return Mix((v ^ a) * mul) * mul;
}
struct Two { std::uint64_t a, b; };
inline Two Weak32(const char* s, std::uint64_t a, std::uint64_t b)
{
	const std::uint64_t w = Word(s), x = Word(s + 8), y = Word(s + 16), z = Word(s + 24);
	a += w; b = Turn(b + a + z, 21); const std::uint64_t c = a; a += x; a += y; b += Turn(a, 44); return {a + z, b + c};
}
LB_SYSV inline std::uint64_t HashMemory(const void* data, std::size_t n)
{
	const char* s = static_cast<const char*>(data);
	if (n <= 16) {
		if (n > 8) { const std::uint64_t a = Word(s), b = Word(s + n - 8); return Hash16(a, Turn(b + n, int(n))) ^ b; }
		if (n >= 4) return Hash16(n + (std::uint64_t(Half(s)) << 3), Half(s + n - 4));
		if (n > 0) {
			const std::uint32_t y = std::uint8_t(s[0]) + (std::uint32_t(std::uint8_t(s[n >> 1])) << 8), z = std::uint32_t(n) + (std::uint32_t(std::uint8_t(s[n - 1])) << 2);
			return Mix(y * kCity2 ^ z * kCity3) * kCity2;
		}
		return kCity2;
	}
	if (n <= 32) {
		const std::uint64_t a = Word(s) * kCity1, b = Word(s + 8), c = Word(s + n - 8) * kCity2, d = Word(s + n - 16) * kCity0;
		return Hash16(Turn(a - b, 43) + Turn(c, 30) + d, a + Turn(b ^ kCity3, 20) - c + n);
	}
	std::uint64_t x = Word(s + n - (n < 64 ? 16 : 40)), y = Word(s + n - 16) + Word(s + (n < 64 ? 0 : n - 56)), z = Hash16(Word(s + (n < 64 ? 8 : n - 48)) + n, Word(s + n - 24));
	Two v = Weak32(s + (n < 64 ? 0 : n - 64), n, z), w = Weak32(s + n - 32, y + kCity1, x);
	x = x * kCity1 + Word(s);
	for (std::size_t left = (n - 1) & ~std::size_t(63), at = 0; left > 0; left -= 64, at += 64) {
		const char* q = s + at;
		x = Turn(x + y + v.a + Word(q + 8), 37) * kCity1; y = Turn(y + v.b + Word(q + 48), 42) * kCity1;
		x ^= w.b; y += v.a + Word(q + 40); z = Turn(z + w.a, 33) * kCity1;
		v = Weak32(q, v.b * kCity1, x + w.a); w = Weak32(q + 32, z + w.b, y + Word(q + 16)); std::swap(z, x);
	}
	return Hash16(Hash16(v.a, w.a) + Mix(y) * kCity1 + z, Hash16(v.b, w.b) + x);
}
LB_SYSV inline std::size_t PthreadGetStacksizeNp(void*) { ULONG_PTR low = 0, high = 0; GetCurrentThreadStackLimits(&low, &high); return high - low; } // (as pthread_get_stackaddr_np)
// ---- extended attributes: no file has any here
LB_SYSV inline long long XattrNone() { *darling_windows_errno() = 93 /* ENOATTR */; return -1; }
LB_SYSV inline int XattrNotSupported() { *darling_windows_errno() = 45 /* ENOTSUP */; return -1; }
// ---- services Windows does not have; the callers take these answers
LB_SYSV inline std::int32_t AuthorizationCreate(const void*, const void*, std::uint32_t, void** out) { if (out) *out = nullptr; return -60005 /* errAuthorizationDenied */; }
LB_SYSV inline std::int32_t AuthorizationCopyRights(void*, const void*, const void*, std::uint32_t, void** out) { if (out) *out = nullptr; return -60005; }
LB_SYSV inline std::int32_t AuthorizationExecute(void*, const char*, std::uint32_t, char* const*, void** pipe) { if (pipe) *pipe = nullptr; return -60031 /* errAuthorizationToolExecuteFailure */; }
LB_SYSV inline std::int32_t AuthorizationFree(void*) { return 0; }
LB_SYSV inline void* DynamicStoreCreate(const void*, const void*, void*, void*) { return nullptr; }
struct ServerBlock { void* isa; int flags, reserved; void (LB_SYSV* invoke)(void*, void*, void*); };
LB_SYSV inline void LocateCachingServer(void*, void*, void*, ServerBlock* done, double) { if (done) done->invoke(done, nullptr, nullptr); } // (there is none in this network that it could ask)
using lb_extra::ImageBuffer;
using I = lb_lapack::I; using Z = lb_lapack::Z;
// ---- LAPACK
LB_SYSV inline void Dgetrf(const I* m, const I* n, double* a, const I* lda, I* ipiv, I* info) { *info = lb_lapack::Getrf(*m, *n, a, *lda, ipiv); }
LB_SYSV inline void Dgetrs(const char* t, const I* n, const I* nrhs, const double* a, const I* lda, const I* ipiv, double* b, const I* ldb, I* info)
{
	const char c = *t & ~32; *info = c != 'N' && c != 'T' && c != 'C' ? -1 : lb_lapack::Getrs(c != 'N', *n, *nrhs, a, *lda, ipiv, b, *ldb);
}
LB_SYSV inline void Dgetri(const I* n, double* a, const I* lda, const I* ipiv, double* work, const I* lwork, I* info) { *info = lb_lapack::Getri(*n, a, *lda, ipiv, work, *lwork); }
template <class T> I Solve(I n, I nrhs, T* a, I lda, I* ipiv, T* b, I ldb)
{
	if (n < 0) return -1;
	if (nrhs < 0) return -2;
	if (lda < (std::max<I>)(1, n)) return -4;
	if (ldb < (std::max<I>)(1, n)) return -7;
	const I info = lb_lapack::Getrf(n, n, a, lda, ipiv);
	return info != 0 ? info : lb_lapack::Getrs(false, n, nrhs, a, lda, ipiv, b, ldb);
}
LB_SYSV inline void Dgesv(const I* n, const I* nrhs, double* a, const I* lda, I* ipiv, double* b, const I* ldb, I* info) { *info = Solve(*n, *nrhs, a, *lda, ipiv, b, *ldb); }
// Single precision with refinement is the faster way there; the solution in double precision is what it falls back to, and says so with iter -1.
LB_SYSV inline void Zcgesv(const I* n, const I* nrhs, Z* a, const I* lda, I* ipiv, const Z* b, const I* ldb, Z* x, const I* ldx, Z*, void*, double*, I* iter, I* info)
{
	*iter = -1;
	if (*n >= 0 && *nrhs >= 0 && *ldx < (std::max<I>)(1, *n)) { *info = -9; return; }
	if (*n > 0 && *ldb >= *n) for (I k = 0; k < *nrhs; ++k) std::copy(b + k * *ldb, b + k * *ldb + *n, x + k * *ldx);
	*info = *n >= 0 && *nrhs >= 0 && *ldb < (std::max<I>)(1, *n) ? -7 : Solve(*n, *nrhs, a, *lda, ipiv, x, *ldx);
}
LB_SYSV inline void Dsysv(const char* uplo, const I* n, const I* nrhs, double* a, const I* lda, I* ipiv, double* b, const I* ldb, double* work, const I* lwork, I* info)
{
	const char c = *uplo & ~32; const I least = (std::max<I>)(1, *n);
	*info = c != 'U' && c != 'L' ? -1 : *n < 0 ? -2 : *nrhs < 0 ? -3 : *lda < least ? -5 : *ldb < least ? -8 : *lwork < 1 && *lwork != -1 ? -10 : 0;
	if (*info != 0) return;
	work[0] = 1;
	if (*lwork == -1) return;
	*info = lb_lapack::Sytf2(c == 'U', *n, a, *lda, ipiv);
	if (*info == 0) lb_lapack::Sytrs(c == 'U', *n, *nrhs, a, *lda, ipiv, b, *ldb);
}
LB_SYSV inline void Dgesvd(const char* ju, const char* jv, const I* m, const I* n, double* a, const I* lda, double* s, double* u, const I* ldu, double* vt, const I* ldvt, double* work, const I* lwork, I* info)
{
	*info = lb_lapack::Gesvd(*ju, *jv, *m, *n, a, *lda, s, u, *ldu, vt, *ldvt, work, *lwork);
}
LB_SYSV inline void Dgeev(const char* jl, const char* jr, const I* n, double* a, const I* lda, double* wr, double* wi, double* vl, const I* ldvl, double* vr, const I* ldvr, double* work, const I* lwork, I* info)
{
	*info = lb_lapack::Geev(*jl, *jr, *n, a, *lda, wr, wi, vl, *ldvl, vr, *ldvr, work, *lwork);
}
LB_SYSV inline void CblasDgemv(int order, int trans, I m, I n, double alpha, const double* a, I lda, const double* x, I incx, double beta, double* y, I incy)
{
	const bool byRows = order == 101, turned = (trans != 111) != byRows; // turned: with the matrix by columns
	if (byRows) std::swap(m, n);
	const I nx = turned ? m : n, ny = turned ? n : m;
	if (m <= 0 || n <= 0) return;
	if (incx < 0) x -= (nx - 1) * incx;
	if (incy < 0) y -= (ny - 1) * incy;
	for (I i = 0; i < ny; ++i) y[i * incy] = beta == 0 ? 0 : beta * y[i * incy];
	if (alpha == 0) return;
	for (I j = 0; j < n; ++j) {
		const double* c = a + j * lda;
		if (turned) { double t = 0; for (I i = 0; i < m; ++i) t += c[i] * x[i * incx]; y[j * incy] += alpha * t; }
		else { const double t = alpha * x[j * incx]; for (I i = 0; i < m; ++i) y[i * incy] += c[i] * t; }
	}
}
// ---- vImage
enum : std::int64_t { kLarger = -21766, kKernel = -21767, kEdge = -21768, kOffsetX = -21769, kOffsetY = -21770, kMemory = -21771, kNull = -21772, kParameter = -21773, kSizes = -21774, kFlag = -21775 };
LB_SYSV inline std::int64_t VerticalReflect(const ImageBuffer* src, const ImageBuffer* dst, std::uint32_t flags)
{
	if (!src || !dst || !src->data || !dst->data) return kNull;
	if (flags & ~(16u | 128u)) return kFlag;
	if (flags & 128) return 0;
	if (dst->height > src->height || dst->width > src->width) return kLarger;
	const std::size_t bytes = 4 * dst->width, rows = dst->height;
	if (src->data == dst->data) for (std::size_t y = 0; y < rows / 2; ++y) std::swap_ranges(dst->data + y * dst->rowBytes, dst->data + y * dst->rowBytes + bytes, dst->data + (rows - 1 - y) * dst->rowBytes);
	else for (std::size_t y = 0; y < rows; ++y) std::memcpy(dst->data + (rows - 1 - y) * dst->rowBytes, src->data + y * src->rowBytes, bytes);
	return 0;
}
LB_SYSV inline std::int64_t Histogram(const ImageBuffer* src, std::uint64_t** histogram, std::uint32_t flags)
{
	if (!src || !histogram || !src->data) return kNull;
	if (flags & ~16u) return kFlag;
	for (int k = 0; k < 4; ++k) { if (!histogram[k]) return kNull; std::fill(histogram[k], histogram[k] + 256, 0ull); }
	for (std::size_t y = 0; y < src->height; ++y) { const auto* s = src->data + y * src->rowBytes; for (std::size_t x = 0; x < src->width; ++x, s += 4) for (int k = 0; k < 4; ++k) ++histogram[k][s[k]]; }
	return 0;
}
// One line through a tent of 2r-1 samples (r, falling by one to each side). `at` gives the samples from -r to count + r.
template <class In, class Out> void Tent(const In* at, Out* out, std::int64_t count, std::int64_t r, std::ptrdiff_t step)
{
	std::uint64_t sum = 0, next = 0, last = 0;
	for (std::int64_t i = -(r - 1); i <= r - 1; ++i) sum += std::uint64_t(r - std::llabs(i)) * at[i];
	for (std::int64_t i = 1; i <= r; ++i) next += at[i];
	for (std::int64_t i = -(r - 1); i <= 0; ++i) last += at[i];
	for (std::int64_t x = 0;; ++x) {
		out[x * step] = static_cast<Out>(sum);
		if (x + 1 >= count) return;
		sum += next - last;
		next += std::uint64_t(at[x + 1 + r]) - at[x + 1];
		last += std::uint64_t(at[x + 1]) - at[x + 1 - r];
	}
}
LB_SYSV inline std::int64_t TentConvolve(const ImageBuffer* src, const ImageBuffer* dst, void*, std::size_t offX, std::size_t offY, std::uint32_t kh, std::uint32_t kw, const std::uint8_t* background, std::uint32_t flags)
{
	if (flags & ~(1u | 2u | 4u | 8u | 16u | 64u | 128u)) return kFlag;
	if (flags & 128) return 0; // (needs no memory of the caller)
	if (!src || !dst || !src->data || !dst->data) return kNull;
	if (!(kh & 1) || !(kw & 1)) return kKernel;
	const int edges = bool(flags & 2) + bool(flags & 4) + bool(flags & 8) + bool(flags & 64);
	if (edges != 1) return kEdge;
	if ((flags & 4) && !background) return kNull;
	if (offX > src->width) return kOffsetX;
	if (offY > src->height) return kOffsetY;
	if (offX + dst->width > src->width || offY + dst->height > src->height) return kLarger;
	const std::int64_t w = std::int64_t(dst->width), h = std::int64_t(dst->height), rw = (kw + 1) / 2, rh = (kh + 1) / 2, sw = std::int64_t(src->width), sh = std::int64_t(src->height);
	if (w == 0 || h == 0) return 0;
	const std::int64_t rows = h + 2 * rh + 1;
	std::vector<std::uint32_t> mid, line, column; std::vector<std::uint64_t> sums, coverX, coverY; std::vector<std::uint8_t> out;
	try {
		mid.resize(std::size_t(rows * w)); line.resize(std::size_t(w + 2 * rw + 2)); column.resize(std::size_t(rows)); sums.resize(std::size_t(h)); out.resize(std::size_t(w * h * 4));
		if (flags & 64) { // the kernel counts only where it lies on the picture
			std::vector<std::uint32_t> one(std::size_t((std::max)(w + 2 * rw, h + 2 * rh) + 2));
			coverX.resize(std::size_t(w)); coverY.resize(std::size_t(h));
			for (std::int64_t i = 0; i < w + 2 * rw + 1; ++i) { const auto x = std::int64_t(offX) + i - rw; one[std::size_t(i)] = x >= 0 && x < sw; } Tent(one.data() + rw, coverX.data(), w, rw, 1);
			for (std::int64_t i = 0; i < h + 2 * rh + 1; ++i) { const auto y = std::int64_t(offY) + i - rh; one[std::size_t(i)] = y >= 0 && y < sh; } Tent(one.data() + rh, coverY.data(), h, rh, 1);
		}
	} catch (...) { return kMemory; }
	const std::uint64_t whole = std::uint64_t(rw * rw) * std::uint64_t(rh * rh);
	for (int c = 0; c < 4; ++c) {
		const auto given = flags & 4 ? background[c] : 0;
		for (std::int64_t i = 0; i < rows; ++i) {
			std::int64_t y = std::int64_t(offY) + i - rh; const bool outside = y < 0 || y >= sh;
			if (outside && (flags & (4 | 64))) { std::fill(line.begin(), line.end(), given); }
			else {
				y = std::clamp<std::int64_t>(y, 0, sh - 1); const auto* s = src->data + std::size_t(y) * src->rowBytes + c;
				for (std::int64_t k = 0; k < w + 2 * rw + 1; ++k) { const auto x = std::int64_t(offX) + k - rw; line[std::size_t(k)] = x >= 0 && x < sw ? s[4 * x] : flags & (4 | 64) ? given : s[4 * std::clamp<std::int64_t>(x, 0, sw - 1)]; }
			}
			Tent(line.data() + rw, mid.data() + i * w, w, rw, 1);
		}
		for (std::int64_t x = 0; x < w; ++x) {
			for (std::int64_t i = 0; i < rows; ++i) column[std::size_t(i)] = mid[std::size_t(i * w + x)];
			Tent(column.data() + rh, sums.data(), h, rh, 1);
			for (std::int64_t y = 0; y < h; ++y) {
				const std::uint64_t of = flags & 64 ? coverX[std::size_t(x)] * coverY[std::size_t(y)] : whole;
				out[std::size_t((y * w + x) * 4 + c)] = static_cast<std::uint8_t>((sums[std::size_t(y)] + of / 2) / of);
			}
		}
	}
	for (std::int64_t y = 0; y < h; ++y) {
		auto* d = dst->data + std::size_t(y) * dst->rowBytes; const auto* o = out.data() + y * w * 4; const auto* s = src->data + (offY + std::size_t(y)) * src->rowBytes + 4 * offX;
		for (std::int64_t x = 0; x < w; ++x) {
			std::uint8_t p[4]; std::memcpy(p, o + 4 * x, 4);
			const auto sx = std::int64_t(offX) + x, sy = std::int64_t(offY) + y;
			if ((flags & 2) && (sx < rw - 1 || sx + rw > sw || sy < rh - 1 || sy + rh > sh)) std::memcpy(p, s + 4 * x, 4); // the edge as it was
			if (flags & 1) p[0] = d[4 * x];
			std::memcpy(d + 4 * x, p, 4);
		}
	}
	return 0;
}
// ---- mathematics
#define LB_M1(name, fn) LB_SYSV inline double name(double x) { return fn(x); }
LB_M1(Asinh, std::asinh) LB_M1(Atanh, std::atanh) LB_M1(Cbrt, std::cbrt) LB_M1(Erf, std::erf) LB_M1(Erfc, std::erfc) LB_M1(Tgamma, std::tgamma)
LB_M1(J0, ::_j0) LB_M1(J1, ::_j1) LB_M1(Y0, ::_y0) LB_M1(Y1, ::_y1)
#undef LB_M1
LB_SYSV inline double Jn(int n, double x) { return ::_jn(n, x); }
LB_SYSV inline double Yn(int n, double x) { return ::_yn(n, x); }
LB_SYSV inline double Fdim(double x, double y) { return std::fdim(x, y); }
LB_SYSV inline double Nextafter(double x, double y) { return std::nextafter(x, y); }
LB_SYSV inline float Nextafterf(float x, float y) { return std::nextafterf(x, y); }
LB_SYSV inline double Remquo(double x, double y, int* q) { return std::remquo(x, y, q); }
LB_SYSV inline float Remquof(float x, float y, int* q) { return std::remquof(x, y, q); }
template <class T> int GammaSign(T x) { return x < 0 && x != std::floor(x) && std::fmod(std::floor(x), T(2)) != 0 ? -1 : (std::signbit(x) && x == 0 ? -1 : 1); }
LB_SYSV inline double LgammaR(double x, int* sign) { *sign = GammaSign(x); return std::lgamma(x); }
LB_SYSV inline float LgammafR(float x, int* sign) { *sign = GammaSign(x); return std::lgammaf(x); }
LB_SYSV inline float Nanf(const char*) { return std::numeric_limits<float>::quiet_NaN(); }
// ---- locks a thread may take again: { os_unfair_lock, count }
struct RecursiveLock { std::uint32_t lock, count; };
inline bool Mine(RecursiveLock* l) { return (std::atomic_ref<std::uint32_t>(l->lock).load(std::memory_order_relaxed) | 1) == ((GetCurrentThreadId() << 1) | 1); }
LB_SYSV inline void RecursiveLockLock(RecursiveLock* l, std::uint32_t) { if (Mine(l)) { ++l->count; return; } lb_cf::UnfairLock(&l->lock); }
LB_SYSV inline bool RecursiveLockTry(RecursiveLock* l) { if (Mine(l)) { ++l->count; return true; } return lb_cf::UnfairTrylock(&l->lock); }
LB_SYSV inline void RecursiveLockUnlock(RecursiveLock* l) { if (l->count > 0) { --l->count; return; } lb_cf::UnfairUnlock(&l->lock); }
LB_SYSV inline void Srandomdev() { lb_extra::Sranddev(); }

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("dgetrf$NEWLAPACK$ILP64", Dgetrf), LB_E("dgetrs$NEWLAPACK$ILP64", Dgetrs), LB_E("dgetri$NEWLAPACK$ILP64", Dgetri), LB_E("dgesv$NEWLAPACK$ILP64", Dgesv),
		LB_E("zcgesv$NEWLAPACK$ILP64", Zcgesv), LB_E("dsysv$NEWLAPACK$ILP64", Dsysv), LB_E("dgesvd$NEWLAPACK$ILP64", Dgesvd), LB_E("dgeev$NEWLAPACK$ILP64", Dgeev),
		LB_E("cblas_dgemv$NEWLAPACK$ILP64", CblasDgemv),
		LB_E("vImageVerticalReflect_ARGB8888", VerticalReflect), LB_E("vImageHistogramCalculation_ARGB8888", Histogram), LB_E("vImageTentConvolve_ARGB8888", TentConvolve),
		LB_E("asinh", Asinh), LB_E("atanh", Atanh), LB_E("cbrt", Cbrt), LB_E("erf", Erf), LB_E("erfc", Erfc), LB_E("tgamma", Tgamma), LB_E("j0", J0), LB_E("j1", J1),
		LB_E("jn", Jn), LB_E("y0", Y0), LB_E("y1", Y1), LB_E("yn", Yn), LB_E("fdim", Fdim), LB_E("nextafter", Nextafter), LB_E("nextafterf", Nextafterf),
		LB_E("remquo", Remquo), LB_E("remquof", Remquof), LB_E("lgamma_r", LgammaR), LB_E("lgammaf_r", LgammafR), LB_E("nanf", Nanf),
		LB_E("os_unfair_recursive_lock_lock_with_options", RecursiveLockLock), LB_E("os_unfair_recursive_lock_trylock", RecursiveLockTry),
		LB_E("os_unfair_recursive_lock_unlock", RecursiveLockUnlock), LB_E("srandomdev", Srandomdev),
		LB_E("rewinddir$INODE64", lb_cf::Rewinddir), LB_E("rewinddir", lb_cf::Rewinddir), LB_E("vsscanf_l", lb_libc_vsscanf_l),
		LB_E("ZNSt3__113__hash_memoryEPKvm", HashMemory), LB_E("pthread_get_stacksize_np", PthreadGetStacksizeNp),
		LB_E("frexpl", lb_missing_frexpl), LB_E("ldexpl", lb_missing_ldexpl), LB_E("log1pl", lb_missing_log1pl), LB_E("expm1l", lb_missing_expm1l),
		LB_E("Z8getxattrPKcS0_Pvmji", XattrNone), LB_E("Z8setxattrPKcS0_PKvmji", XattrNotSupported), LB_E("Z11removexattrPKcS0_i", XattrNone),
		LB_E("AuthorizationCreate", AuthorizationCreate), LB_E("AuthorizationCopyRights", AuthorizationCopyRights), LB_E("AuthorizationExecuteWithPrivileges", AuthorizationExecute),
		LB_E("AuthorizationFree", AuthorizationFree), LB_E("AuthorizationFreeItemSet", AuthorizationFree), LB_E("SCDynamicStoreCreate", DynamicStoreCreate),
		LB_E("ACSLocateCachingServer", LocateCachingServer),
	};
#undef LB_E
	static const std::unordered_map<std::string_view, std::uintptr_t> table = [] { std::unordered_map<std::string_view, std::uintptr_t> t; for (const auto& e : entries) t.emplace(e.name, e.address); return t; }();
	const auto it = table.find(n);
	return it == table.end() ? 0 : it->second;
}
} // namespace lb_missing
#undef LB_SYSV
