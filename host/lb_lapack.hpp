// The LAPACK routines Logic's DSP framework calls (R540), with LAPACK's own meaning of all arguments: 64-bit integers, by reference,
// matrices by columns, pivots counted from 1. Unblocked: the matrices are circuits of some dozen nodes and filter designs.
#pragma once
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstring>
#include <vector>
namespace lb_lapack {
using I = std::int64_t; // __LAPACK_int with ILP64
using Z = std::complex<double>;
inline double Size(double x) { return std::fabs(x); }
inline double Size(const Z& x) { return std::fabs(x.real()) + std::fabs(x.imag()); } // (izamax's measure)
inline Z Mul(const Z& a, const Z& b) { return {a.real() * b.real() - a.imag() * b.imag(), a.real() * b.imag() + a.imag() * b.real()}; }
inline double Mul(double a, double b) { return a * b; }
inline Z Div(const Z& a, const Z& b)
{
	if (std::fabs(b.real()) >= std::fabs(b.imag())) { const double r = b.imag() / b.real(), d = b.real() + b.imag() * r; return {(a.real() + a.imag() * r) / d, (a.imag() - a.real() * r) / d}; }
	const double r = b.real() / b.imag(), d = b.real() * r + b.imag(); return {(a.real() * r + a.imag()) / d, (a.imag() * r - a.real()) / d};
}
inline double Div(double a, double b) { return a / b; }

template <class T> I Getrf(I m, I n, T* a, I lda, I* ipiv)
{
	if (m < 0) return -1;
	if (n < 0) return -2; if (lda < std::max<I>(1, m)) return -4;
	I info = 0;
	for (I j = 0; j < std::min(m, n); ++j) {
		T* c = a + j * lda; I p = j; double most = Size(c[j]);
		for (I i = j + 1; i < m; ++i) if (Size(c[i]) > most) { most = Size(c[i]); p = i; }
		ipiv[j] = p + 1;
		if (c[p] != T(0)) {
			if (p != j) for (I k = 0; k < n; ++k) std::swap(a[j + k * lda], a[p + k * lda]);
			for (I i = j + 1; i < m; ++i) c[i] = Div(c[i], c[j]);
		} else if (info == 0) info = j + 1;
		for (I k = j + 1; k < n; ++k) { T* d = a + k * lda; const T f = d[j]; if (f != T(0)) for (I i = j + 1; i < m; ++i) d[i] -= Mul(c[i], f); }
	}
	return info;
}
template <class T> I Getrs(bool transposed, I n, I nrhs, const T* a, I lda, const I* ipiv, T* b, I ldb)
{
	if (n < 0) return -2;
	if (nrhs < 0) return -3; if (lda < std::max<I>(1, n)) return -5; if (ldb < std::max<I>(1, n)) return -8;
	for (I k = 0; k < nrhs; ++k) {
		T* x = b + k * ldb;
		if (!transposed) {
			for (I i = 0; i < n; ++i) if (ipiv[i] - 1 != i) std::swap(x[i], x[ipiv[i] - 1]);
			for (I j = 0; j < n; ++j) if (x[j] != T(0)) for (I i = j + 1; i < n; ++i) x[i] -= Mul(x[j], a[i + j * lda]);
			for (I j = n - 1; j >= 0; --j) if (x[j] != T(0)) { x[j] = Div(x[j], a[j + j * lda]); for (I i = 0; i < j; ++i) x[i] -= Mul(x[j], a[i + j * lda]); }
		} else {
			for (I j = 0; j < n; ++j) { T t = x[j]; for (I i = 0; i < j; ++i) t -= Mul(a[i + j * lda], x[i]); x[j] = Div(t, a[j + j * lda]); }
			for (I j = n - 1; j >= 0; --j) { T t = x[j]; for (I i = j + 1; i < n; ++i) t -= Mul(a[i + j * lda], x[i]); x[j] = t; }
			for (I i = n - 1; i >= 0; --i) if (ipiv[i] - 1 != i) std::swap(x[i], x[ipiv[i] - 1]);
		}
	}
	return 0;
}
inline I Getri(I n, double* a, I lda, const I* ipiv, double* work, I lwork)
{
	if (n < 0) return -1;
	if (lda < std::max<I>(1, n)) return -3;
	if (lwork == -1) { work[0] = double(std::max<I>(1, n)); return 0; }
	if (lwork < std::max<I>(1, n)) return -6;
	for (I j = 0; j < n; ++j) if (a[j + j * lda] == 0) return j + 1;
	for (I j = 0; j < n; ++j) { // the inverse of U in its place
		a[j + j * lda] = 1 / a[j + j * lda]; const double d = -a[j + j * lda];
		for (I k = 0; k < j; ++k) { const double t = a[k + j * lda]; for (I i = 0; i < k; ++i) a[i + j * lda] += t * a[i + k * lda]; a[k + j * lda] = t * a[k + k * lda]; }
		for (I i = 0; i < j; ++i) a[i + j * lda] *= d;
	}
	for (I j = n - 1; j >= 0; --j) { // inv(A) * L = inv(U)
		for (I i = j + 1; i < n; ++i) { work[i] = a[i + j * lda]; a[i + j * lda] = 0; }
		for (I k = j + 1; k < n; ++k) for (I i = 0; i < n; ++i) a[i + j * lda] -= a[i + k * lda] * work[k];
	}
	for (I j = n - 2; j >= 0; --j) if (ipiv[j] - 1 != j) for (I i = 0; i < n; ++i) std::swap(a[i + j * lda], a[i + (ipiv[j] - 1) * lda]);
	work[0] = double(std::max<I>(1, n));
	return 0;
}
// Symmetric, indefinite: Bunch and Kaufman's pivoting (dsytf2), then the solution (dsytrs). `at` addresses the stored triangle.
inline I Sytf2(bool upper, I n, double* a, I lda, I* ipiv)
{
	const double alpha = (1 + std::sqrt(17.0)) / 8; I info = 0;
	const auto A = [&](I i, I j) -> double& { return a[i + j * lda]; };
	if (upper) {
		for (I k = n - 1; k >= 0;) {
			I step = 1, kp = k, imax = 0; double colmax = 0; const double absakk = std::fabs(A(k, k));
			for (I i = 0; i < k; ++i) if (std::fabs(A(i, k)) > colmax) { colmax = std::fabs(A(i, k)); imax = i; }
			if (std::max(absakk, colmax) == 0 || std::isnan(absakk)) { if (info == 0) info = k + 1; }
			else {
				if (absakk < alpha * colmax) {
					double rowmax = 0;
					for (I j = imax + 1; j <= k; ++j) rowmax = std::max(rowmax, std::fabs(A(imax, j)));
					for (I j = 0; j < imax; ++j) rowmax = std::max(rowmax, std::fabs(A(j, imax)));
					if (absakk >= alpha * colmax * (colmax / rowmax)) kp = k;
					else if (std::fabs(A(imax, imax)) >= alpha * rowmax) kp = imax;
					else { kp = imax; step = 2; }
				}
				const I kk = k - step + 1;
				if (kp != kk) {
					for (I i = 0; i < kp; ++i) std::swap(A(i, kk), A(i, kp));
					for (I i = kp + 1; i < kk; ++i) std::swap(A(i, kk), A(kp, i));
					std::swap(A(kk, kk), A(kp, kp));
					if (step == 2) std::swap(A(k - 1, k), A(kp, k));
				}
				if (step == 1) {
					const double r = 1 / A(k, k);
					for (I j = 0; j < k; ++j) { const double t = -r * A(j, k); for (I i = 0; i <= j; ++i) A(i, j) += A(i, k) * t; }
					for (I i = 0; i < k; ++i) A(i, k) *= r;
				} else if (k > 1) {
					double d12 = A(k - 1, k); const double d22 = A(k - 1, k - 1) / d12, d11 = A(k, k) / d12, t = 1 / (d11 * d22 - 1); d12 = t / d12;
					for (I j = k - 2; j >= 0; --j) {
						const double wkm1 = d12 * (d11 * A(j, k - 1) - A(j, k)), wk = d12 * (d22 * A(j, k) - A(j, k - 1));
						for (I i = j; i >= 0; --i) A(i, j) -= A(i, k) * wk + A(i, k - 1) * wkm1;
						A(j, k) = wk; A(j, k - 1) = wkm1;
					}
				}
			}
			if (step == 1) ipiv[k] = kp + 1; else ipiv[k] = ipiv[k - 1] = -(kp + 1);
			k -= step;
		}
	} else {
		for (I k = 0; k < n;) {
			I step = 1, kp = k, imax = 0; double colmax = 0; const double absakk = std::fabs(A(k, k));
			for (I i = k + 1; i < n; ++i) if (std::fabs(A(i, k)) > colmax) { colmax = std::fabs(A(i, k)); imax = i; }
			if (std::max(absakk, colmax) == 0 || std::isnan(absakk)) { if (info == 0) info = k + 1; }
			else {
				if (absakk < alpha * colmax) {
					double rowmax = 0;
					for (I j = k; j < imax; ++j) rowmax = std::max(rowmax, std::fabs(A(imax, j)));
					for (I j = imax + 1; j < n; ++j) rowmax = std::max(rowmax, std::fabs(A(j, imax)));
					if (absakk >= alpha * colmax * (colmax / rowmax)) kp = k;
					else if (std::fabs(A(imax, imax)) >= alpha * rowmax) kp = imax;
					else { kp = imax; step = 2; }
				}
				const I kk = k + step - 1;
				if (kp != kk) {
					for (I i = kp + 1; i < n; ++i) std::swap(A(i, kk), A(i, kp));
					for (I i = kk + 1; i < kp; ++i) std::swap(A(i, kk), A(kp, i));
					std::swap(A(kk, kk), A(kp, kp));
					if (step == 2) std::swap(A(k + 1, k), A(kp, k));
				}
				if (step == 1) {
					const double r = 1 / A(k, k);
					for (I j = k + 1; j < n; ++j) { const double t = -r * A(j, k); for (I i = j; i < n; ++i) A(i, j) += A(i, k) * t; }
					for (I i = k + 1; i < n; ++i) A(i, k) *= r;
				} else if (k < n - 2) {
					double d21 = A(k + 1, k); const double d11 = A(k + 1, k + 1) / d21, d22 = A(k, k) / d21, t = 1 / (d11 * d22 - 1); d21 = t / d21;
					for (I j = k + 2; j < n; ++j) {
						const double wk = d21 * (d11 * A(j, k) - A(j, k + 1)), wkp1 = d21 * (d22 * A(j, k + 1) - A(j, k));
						for (I i = j; i < n; ++i) A(i, j) -= A(i, k) * wk + A(i, k + 1) * wkp1;
						A(j, k) = wk; A(j, k + 1) = wkp1;
					}
				}
			}
			if (step == 1) ipiv[k] = kp + 1; else ipiv[k] = ipiv[k + 1] = -(kp + 1);
			k += step;
		}
	}
	return info;
}
inline void Sytrs(bool upper, I n, I nrhs, const double* a, I lda, const I* ipiv, double* b, I ldb)
{
	const auto A = [&](I i, I j) { return a[i + j * lda]; };
	for (I c = 0; c < nrhs; ++c) {
		double* x = b + c * ldb;
		if (upper) {
			for (I k = n - 1; k >= 0;) {
				if (ipiv[k] > 0) {
					const I kp = ipiv[k] - 1; if (kp != k) std::swap(x[k], x[kp]);
					for (I i = 0; i < k; ++i) x[i] -= A(i, k) * x[k];
					x[k] /= A(k, k); --k;
				} else {
					const I kp = -ipiv[k] - 1; if (kp != k - 1) std::swap(x[k - 1], x[kp]);
					for (I i = 0; i < k - 1; ++i) x[i] -= A(i, k) * x[k] + A(i, k - 1) * x[k - 1];
					const double o = A(k - 1, k), p = A(k - 1, k - 1) / o, q = A(k, k) / o, d = p * q - 1, u = x[k - 1] / o, v = x[k] / o;
					x[k - 1] = (q * u - v) / d; x[k] = (p * v - u) / d; k -= 2;
				}
			}
			for (I k = 0; k < n;) {
				if (ipiv[k] > 0) { for (I i = 0; i < k; ++i) x[k] -= A(i, k) * x[i]; const I kp = ipiv[k] - 1; if (kp != k) std::swap(x[k], x[kp]); ++k; }
				else { for (I i = 0; i < k; ++i) { x[k] -= A(i, k) * x[i]; x[k + 1] -= A(i, k + 1) * x[i]; } const I kp = -ipiv[k] - 1; if (kp != k) std::swap(x[k], x[kp]); k += 2; }
			}
		} else {
			for (I k = 0; k < n;) {
				if (ipiv[k] > 0) {
					const I kp = ipiv[k] - 1; if (kp != k) std::swap(x[k], x[kp]);
					for (I i = k + 1; i < n; ++i) x[i] -= A(i, k) * x[k];
					x[k] /= A(k, k); ++k;
				} else {
					const I kp = -ipiv[k] - 1; if (kp != k + 1) std::swap(x[k + 1], x[kp]);
					for (I i = k + 2; i < n; ++i) x[i] -= A(i, k) * x[k] + A(i, k + 1) * x[k + 1];
					const double o = A(k + 1, k), p = A(k, k) / o, q = A(k + 1, k + 1) / o, d = p * q - 1, u = x[k] / o, v = x[k + 1] / o;
					x[k] = (q * u - v) / d; x[k + 1] = (p * v - u) / d; k += 2;
				}
			}
			for (I k = n - 1; k >= 0;) {
				if (ipiv[k] > 0) { for (I i = k + 1; i < n; ++i) x[k] -= A(i, k) * x[i]; const I kp = ipiv[k] - 1; if (kp != k) std::swap(x[k], x[kp]); --k; }
				else { for (I i = k + 1; i < n; ++i) { x[k] -= A(i, k) * x[i]; x[k - 1] -= A(i, k - 1) * x[i]; } const I kp = -ipiv[k] - 1; if (kp != k) std::swap(x[k], x[kp]); k -= 2; }
			}
		}
	}
}
// Singular values by rotations of the columns (Jacobi): A = U diag(s) V'. m >= n here; Gesvd transposes otherwise.
inline I Jacobi(I m, I n, std::vector<double>& u, std::vector<double>& v, std::vector<double>& s)
{
	v.assign(size_t(n * n), 0); for (I i = 0; i < n; ++i) v[size_t(i + i * n)] = 1;
	double norm = 0; for (double x : u) norm = std::hypot(norm, x);
	const double nothing = double(m) * DBL_EPSILON * norm; // (columns this short are what rounding left: they count as null)
	bool turned = true; int sweep = 0;
	for (; turned && sweep < 60; ++sweep) {
		turned = false;
		for (I p = 0; p < n - 1; ++p) for (I q = p + 1; q < n; ++q) {
			double *x = &u[size_t(p * m)], *y = &u[size_t(q * m)], a = 0, b = 0, c = 0;
			for (I i = 0; i < m; ++i) { a += x[i] * x[i]; b += y[i] * y[i]; c += x[i] * y[i]; }
			if (c == 0 || std::sqrt(std::min(a, b)) <= nothing || std::fabs(c) <= double(m) * DBL_EPSILON * std::sqrt(a) * std::sqrt(b)) continue;
			turned = true;
			const double z = (b - a) / (2 * c), t = (z >= 0 ? 1 : -1) / (std::fabs(z) + std::hypot(1.0, z)), co = 1 / std::sqrt(1 + t * t), si = co * t;
			for (I i = 0; i < m; ++i) { const double k = x[i]; x[i] = co * k - si * y[i]; y[i] = si * k + co * y[i]; }
			double *g = &v[size_t(p * n)], *h = &v[size_t(q * n)];
			for (I i = 0; i < n; ++i) { const double k = g[i]; g[i] = co * k - si * h[i]; h[i] = si * k + co * h[i]; }
		}
	}
	s.assign(size_t(n), 0);
	for (I j = 0; j < n; ++j) { double a = 0; for (I i = 0; i < m; ++i) a = std::hypot(a, u[size_t(i + j * m)]); s[size_t(j)] = a; }
	std::vector<I> order(static_cast<size_t>(n)); for (I j = 0; j < n; ++j) order[size_t(j)] = j;
	std::stable_sort(order.begin(), order.end(), [&](I a, I b) { return s[size_t(a)] > s[size_t(b)]; });
	std::vector<double> u2(u.size()), v2(v.size()), s2(s.size());
	for (I j = 0; j < n; ++j) {
		const I k = order[size_t(j)]; s2[size_t(j)] = s[size_t(k)];
		for (I i = 0; i < m; ++i) u2[size_t(i + j * m)] = s[size_t(k)] > nothing ? u[size_t(i + k * m)] / s[size_t(k)] : 0;
		for (I i = 0; i < n; ++i) v2[size_t(i + j * n)] = v[size_t(i + k * n)];
	}
	u.swap(u2); v.swap(v2); s.swap(s2);
	return turned ? 1 : 0;
}
// `q` holds `have` columns of length m, some of them null: fills up to `want` orthonormal ones
inline void Complete(std::vector<double>& q, I m, I have, I want)
{
	q.resize(size_t(m * want), 0);
	const auto length = [&](I j) { double a = 0; for (I i = 0; i < m; ++i) a += q[size_t(i + j * m)] * q[size_t(i + j * m)]; return std::sqrt(a); };
	std::vector<char> good(static_cast<size_t>(want)); for (I j = 0; j < have; ++j) good[size_t(j)] = length(j) > 0.5;
	for (I j = 0, e = 0; j < want; ++j) {
		if (good[size_t(j)]) continue;
		for (; e < m; ++e) {
			double* x = &q[size_t(j * m)]; std::fill(x, x + m, 0.0); x[e] = 1;
			for (int twice = 0; twice < 2; ++twice) for (I k = 0; k < want; ++k) if (good[size_t(k)]) { double d = 0; for (I i = 0; i < m; ++i) d += x[i] * q[size_t(i + k * m)]; for (I i = 0; i < m; ++i) x[i] -= d * q[size_t(i + k * m)]; }
			const double l = length(j); if (l < 1e-3) continue; // (this unit vector lies in what is there already)
			for (I i = 0; i < m; ++i) x[i] /= l;
			good[size_t(j)] = 1; ++e; break;
		}
	}
}
inline I Gesvd(char jobu, char jobvt, I m, I n, double* a, I lda, double* s, double* u, I ldu, double* vt, I ldvt, double* work, I lwork)
{
	const auto up = [](char c) { return char(c >= 'a' && c <= 'z' ? c - 32 : c); }; jobu = up(jobu); jobvt = up(jobvt);
	if (!std::strchr("ASON", jobu) || jobu == 0) return -1; if (!std::strchr("ASON", jobvt) || jobvt == 0 || (jobu == 'O' && jobvt == 'O')) return -2;
	if (m < 0) return -3;
	if (n < 0) return -4; if (lda < std::max<I>(1, m)) return -6;
	const I k = std::min(m, n), least = std::max<I>({1, 3 * k + std::max(m, n), 5 * k});
	if (ldu < 1 || ((jobu == 'A' || jobu == 'S') && ldu < m)) return -9; if (ldvt < 1 || (jobvt == 'A' && ldvt < n) || (jobvt == 'S' && ldvt < k)) return -11;
	if (lwork == -1) { work[0] = double(least); return 0; } if (lwork < least) return -13;
	work[0] = double(least); if (k == 0) return 0;
	const bool flip = m < n; const I M = flip ? n : m, N = k;
	std::vector<double> x(size_t(M * N)), v, sv;
	for (I j = 0; j < N; ++j) for (I i = 0; i < M; ++i) x[size_t(i + j * M)] = flip ? a[j + i * lda] : a[i + j * lda];
	const I info = Jacobi(M, N, x, v, sv); std::copy(sv.begin(), sv.end(), s);
	std::vector<double>&left = flip ? v : x, &right = flip ? x : v; // left: m x k, right: n x k
	const I wantU = jobu == 'A' ? m : jobu == 'N' ? 0 : k, wantV = jobvt == 'A' ? n : jobvt == 'N' ? 0 : k;
	Complete(left, m, k, std::max(k, wantU)); Complete(right, n, k, std::max(k, wantV));
	double* U = jobu == 'O' ? a : u; const I LU = jobu == 'O' ? lda : ldu; double* V = jobvt == 'O' ? a : vt; const I LV = jobvt == 'O' ? lda : ldvt;
	for (I j = 0; j < wantU; ++j) for (I i = 0; i < m; ++i) U[i + j * LU] = left[size_t(i + j * m)];
	for (I j = 0; j < wantV; ++j) for (I i = 0; i < n; ++i) V[j + i * LV] = right[size_t(i + j * n)];
	return info;
}
// Eigenvalues and vectors of a general matrix: to Hessenberg form by reflections, then the shifted QR iteration (EISPACK orthes, hqr2).
// `H` becomes the triangular form with blocks for the pairs, `V` what led there. false: not converged.
inline bool Schur(I n, std::vector<double>& h, std::vector<double>& v, double* d, double* e)
{
	const auto H = [&](I i, I j) -> double& { return h[size_t(i + j * n)]; }; const auto V = [&](I i, I j) -> double& { return v[size_t(i + j * n)]; };
	std::vector<double> ort(static_cast<size_t>(n));
	const I low = 0, high = n - 1;
	for (I m = low + 1; m <= high - 1; ++m) {
		double scale = 0; for (I i = m; i <= high; ++i) scale += std::fabs(H(i, m - 1));
		if (scale == 0) continue;
		double hh = 0; for (I i = high; i >= m; --i) { ort[size_t(i)] = H(i, m - 1) / scale; hh += ort[size_t(i)] * ort[size_t(i)]; }
		double g = std::sqrt(hh); if (ort[size_t(m)] > 0) g = -g; hh -= ort[size_t(m)] * g; ort[size_t(m)] -= g;
		for (I j = m; j < n; ++j) { double f = 0; for (I i = high; i >= m; --i) f += ort[size_t(i)] * H(i, j); f /= hh; for (I i = m; i <= high; ++i) H(i, j) -= f * ort[size_t(i)]; }
		for (I i = 0; i <= high; ++i) { double f = 0; for (I j = high; j >= m; --j) f += ort[size_t(j)] * H(i, j); f /= hh; for (I j = m; j <= high; ++j) H(i, j) -= f * ort[size_t(j)]; }
		ort[size_t(m)] *= scale; H(m, m - 1) = scale * g;
	}
	for (I i = 0; i < n; ++i) for (I j = 0; j < n; ++j) V(i, j) = i == j ? 1 : 0;
	for (I m = high - 1; m >= low + 1; --m) {
		if (H(m, m - 1) == 0) continue;
		for (I i = m + 1; i <= high; ++i) ort[size_t(i)] = H(i, m - 1);
		for (I j = m; j <= high; ++j) { double g = 0; for (I i = m; i <= high; ++i) g += ort[size_t(i)] * V(i, j); g = (g / ort[size_t(m)]) / H(m, m - 1); for (I i = m; i <= high; ++i) V(i, j) += g * ort[size_t(i)]; }
	}
	const I nn = n; I en = nn - 1; const double eps = DBL_EPSILON; double exshift = 0, p = 0, q = 0, r = 0, s = 0, z = 0, w, x, y, norm = 0;
	for (I i = 0; i < nn; ++i) for (I j = std::max<I>(i - 1, 0); j < nn; ++j) norm += std::fabs(H(i, j));
	int iter = 0;
	while (en >= low) {
		I l = en;
		while (l > low) { s = std::fabs(H(l - 1, l - 1)) + std::fabs(H(l, l)); if (s == 0) s = norm; if (std::fabs(H(l, l - 1)) < eps * s) break; --l; }
		if (l == en) { H(en, en) += exshift; d[en] = H(en, en); e[en] = 0; --en; iter = 0; }
		else if (l == en - 1) {
			w = H(en, en - 1) * H(en - 1, en); p = (H(en - 1, en - 1) - H(en, en)) / 2; q = p * p + w; z = std::sqrt(std::fabs(q));
			H(en, en) += exshift; H(en - 1, en - 1) += exshift; x = H(en, en);
			if (q >= 0) {
				z = p >= 0 ? p + z : p - z; d[en - 1] = x + z; d[en] = z != 0 ? x - w / z : d[en - 1]; e[en - 1] = e[en] = 0;
				x = H(en, en - 1); s = std::fabs(x) + std::fabs(z); p = x / s; q = z / s; r = std::sqrt(p * p + q * q); p /= r; q /= r;
				for (I j = en - 1; j < nn; ++j) { z = H(en - 1, j); H(en - 1, j) = q * z + p * H(en, j); H(en, j) = q * H(en, j) - p * z; }
				for (I i = 0; i <= en; ++i) { z = H(i, en - 1); H(i, en - 1) = q * z + p * H(i, en); H(i, en) = q * H(i, en) - p * z; }
				for (I i = low; i <= high; ++i) { z = V(i, en - 1); V(i, en - 1) = q * z + p * V(i, en); V(i, en) = q * V(i, en) - p * z; }
			} else { d[en - 1] = d[en] = x + p; e[en - 1] = z; e[en] = -z; }
			en -= 2; iter = 0;
		} else {
			x = H(en, en); y = 0; w = 0;
			if (l < en) { y = H(en - 1, en - 1); w = H(en, en - 1) * H(en - 1, en); }
			if (iter == 10) { exshift += x; for (I i = low; i <= en; ++i) H(i, i) -= x; s = std::fabs(H(en, en - 1)) + std::fabs(H(en - 1, en - 2)); x = y = 0.75 * s; w = -0.4375 * s * s; }
			if (iter == 30) { s = (y - x) / 2; s = s * s + w; if (s > 0) { s = std::sqrt(s); if (y < x) s = -s; s = x - w / ((y - x) / 2 + s); for (I i = low; i <= en; ++i) H(i, i) -= s; exshift += s; x = y = w = 0.964; } }
			if (++iter > 300) return false;
			I m = en - 2;
			while (m >= l) {
				z = H(m, m); r = x - z; s = y - z; p = (r * s - w) / H(m + 1, m) + H(m, m + 1); q = H(m + 1, m + 1) - z - r - s; r = H(m + 2, m + 1);
				s = std::fabs(p) + std::fabs(q) + std::fabs(r); p /= s; q /= s; r /= s; if (m == l) break;
				if (std::fabs(H(m, m - 1)) * (std::fabs(q) + std::fabs(r)) < eps * (std::fabs(p) * (std::fabs(H(m - 1, m - 1)) + std::fabs(z) + std::fabs(H(m + 1, m + 1))))) break;
				--m;
			}
			for (I i = m + 2; i <= en; ++i) { H(i, i - 2) = 0; if (i > m + 2) H(i, i - 3) = 0; }
			for (I k = m; k <= en - 1; ++k) {
				const bool last = k == en - 1;
				if (k != m) { p = H(k, k - 1); q = H(k + 1, k - 1); r = last ? 0 : H(k + 2, k - 1); x = std::fabs(p) + std::fabs(q) + std::fabs(r); if (x != 0) { p /= x; q /= x; r /= x; } }
				if (x == 0) break;
				s = std::sqrt(p * p + q * q + r * r); if (p < 0) s = -s;
				if (s != 0) {
					if (k != m) H(k, k - 1) = -s * x; else if (l != m) H(k, k - 1) = -H(k, k - 1);
					p += s; x = p / s; y = q / s; z = r / s; q /= p; r /= p;
					for (I j = k; j < nn; ++j) { p = H(k, j) + q * H(k + 1, j); if (!last) { p += r * H(k + 2, j); H(k + 2, j) -= p * z; } H(k, j) -= p * x; H(k + 1, j) -= p * y; }
					for (I i = 0; i <= std::min(en, k + 3); ++i) { p = x * H(i, k) + y * H(i, k + 1); if (!last) { p += z * H(i, k + 2); H(i, k + 2) -= p * r; } H(i, k) -= p; H(i, k + 1) -= p * q; }
					for (I i = low; i <= high; ++i) { p = x * V(i, k) + y * V(i, k + 1); if (!last) { p += z * V(i, k + 2); V(i, k + 2) -= p * r; } V(i, k) -= p; V(i, k + 1) -= p * q; }
				}
			}
		}
	}
	return true;
}
// The vectors of the triangular form `H` times `V`, in `V`: a complex pair as real and imaginary column.
inline void Vectors(I n, std::vector<double>& h, std::vector<double>& v, const double* d, const double* e)
{
	const auto H = [&](I i, I j) -> double& { return h[size_t(i + j * n)]; }; const auto V = [&](I i, I j) -> double& { return v[size_t(i + j * n)]; };
	const I nn = n, low = 0, high = n - 1; I en; const double eps = DBL_EPSILON; double p = 0, q = 0, r = 0, s = 0, z = 0, t, w, x, y, norm = 0;
	for (I i = 0; i < nn; ++i) for (I j = std::max<I>(i - 1, 0); j < nn; ++j) norm += std::fabs(H(i, j));
	if (norm == 0) return;
	for (en = nn - 1; en >= 0; --en) { // back substitution: the vectors of the triangular form
		p = d[en]; q = e[en];
		if (q == 0) {
			I l = en; H(en, en) = 1;
			for (I i = en - 1; i >= 0; --i) {
				w = H(i, i) - p; r = 0; for (I j = l; j <= en; ++j) r += H(i, j) * H(j, en);
				if (e[i] < 0) { z = w; s = r; continue; }
				l = i;
				if (e[i] == 0) { H(i, en) = w != 0 ? -r / w : -r / (eps * norm); }
				else { x = H(i, i + 1); y = H(i + 1, i); q = (d[i] - p) * (d[i] - p) + e[i] * e[i]; t = (x * s - z * r) / q; H(i, en) = t; H(i + 1, en) = std::fabs(x) > std::fabs(z) ? (-r - w * t) / x : (-s - y * t) / z; }
				t = std::fabs(H(i, en)); if (eps * t * t > 1) for (I j = i; j <= en; ++j) H(j, en) /= t;
			}
		} else if (q < 0) {
			I l = en - 1;
			if (std::fabs(H(en, en - 1)) > std::fabs(H(en - 1, en))) { H(en - 1, en - 1) = q / H(en, en - 1); H(en - 1, en) = -(H(en, en) - p) / H(en, en - 1); }
			else { const Z c = Div(Z(0, -H(en - 1, en)), Z(H(en - 1, en - 1) - p, q)); H(en - 1, en - 1) = c.real(); H(en - 1, en) = c.imag(); }
			H(en, en - 1) = 0; H(en, en) = 1;
			for (I i = en - 2; i >= 0; --i) {
				double ra = 0, sa = 0; for (I j = l; j <= en; ++j) { ra += H(i, j) * H(j, en - 1); sa += H(i, j) * H(j, en); }
				w = H(i, i) - p;
				if (e[i] < 0) { z = w; r = ra; s = sa; continue; }
				l = i;
				if (e[i] == 0) { const Z c = Div(Z(-ra, -sa), Z(w, q)); H(i, en - 1) = c.real(); H(i, en) = c.imag(); }
				else {
					x = H(i, i + 1); y = H(i + 1, i); double vr = (d[i] - p) * (d[i] - p) + e[i] * e[i] - q * q; const double vi = (d[i] - p) * 2 * q;
					if (vr == 0 && vi == 0) vr = eps * norm * (std::fabs(w) + std::fabs(q) + std::fabs(x) + std::fabs(y) + std::fabs(z));
					const Z c = Div(Z(x * r - z * ra + q * sa, x * s - z * sa - q * ra), Z(vr, vi)); H(i, en - 1) = c.real(); H(i, en) = c.imag();
					if (std::fabs(x) > std::fabs(z) + std::fabs(q)) { H(i + 1, en - 1) = (-ra - w * H(i, en - 1) + q * H(i, en)) / x; H(i + 1, en) = (-sa - w * H(i, en) - q * H(i, en - 1)) / x; }
					else { const Z g = Div(Z(-r - y * H(i, en - 1), -s - y * H(i, en)), Z(z, q)); H(i + 1, en - 1) = g.real(); H(i + 1, en) = g.imag(); }
				}
				t = std::max(std::fabs(H(i, en - 1)), std::fabs(H(i, en))); if (eps * t * t > 1) for (I j = i; j <= en; ++j) { H(j, en - 1) /= t; H(j, en) /= t; }
			}
		}
	}
	for (I j = nn - 1; j >= low; --j) for (I i = low; i <= high; ++i) { z = 0; for (I k = low; k <= std::min(j, high); ++k) z += V(i, k) * H(k, j); V(i, j) = z; }
}
// dgeev's form of the vectors: length 1, of a complex one the largest component real
inline void Unit(I n, double* v, I ldv, const double* wi)
{
	for (I j = 0; j < n; ++j) {
		double* x = v + j * ldv;
		if (wi[j] == 0) { double l = 0; for (I i = 0; i < n; ++i) l = std::hypot(l, x[i]); if (l > 0) for (I i = 0; i < n; ++i) x[i] /= l; continue; }
		double *y = x + ldv, l = 0, most = -1; I at = 0;
		for (I i = 0; i < n; ++i) { const double a = std::hypot(x[i], y[i]); l = std::hypot(l, a); if (a > most) { most = a; at = i; } }
		if (l > 0) { const double c = x[at] / most, s = y[at] / most; for (I i = 0; i < n; ++i) { const double a = x[i] / l, b = y[i] / l; x[i] = c * a + s * b; y[i] = c * b - s * a; } y[at] = 0; }
		++j;
	}
}
inline I Geev(char jobvl, char jobvr, I n, double* a, I lda, double* wr, double* wi, double* vl, I ldvl, double* vr, I ldvr, double* work, I lwork)
{
	const bool left = jobvl == 'V' || jobvl == 'v', right = jobvr == 'V' || jobvr == 'v';
	if (n < 0) return -3;
	if (lda < std::max<I>(1, n)) return -5; if (ldvl < 1 || (left && ldvl < n)) return -9; if (ldvr < 1 || (right && ldvr < n)) return -11;
	const I least = std::max<I>(1, (left || right ? 4 : 3) * n);
	if (lwork == -1) { work[0] = double(least); return 0; } if (lwork < least) return -13;
	work[0] = double(least); if (n == 0) return 0;
	std::vector<double> h(size_t(n * n)), v(size_t(n * n));
	for (I j = 0; j < n; ++j) for (I i = 0; i < n; ++i) h[size_t(i + j * n)] = a[i + j * lda];
	if (!Schur(n, h, v, wr, wi)) return n;
	std::vector<double> h0, v0; if (left) { h0 = h; v0 = v; }
	if (right) Vectors(n, h, v, wr, wi);
	if (right) { for (I j = 0; j < n; ++j) for (I i = 0; i < n; ++i) vr[i + j * ldvr] = v[size_t(i + j * n)]; Unit(n, vr, ldvr, wi); }
	if (left) { // u' A = w u': the vectors of the transposed form, which is triangular the other way round, so turned over; a pair's conjugated
		std::vector<double> r(static_cast<size_t>(n)), q(static_cast<size_t>(n));
		for (I j = 0; j < n; ++j) for (I i = 0; i < n; ++i) { h[size_t(i + j * n)] = h0[size_t(n - 1 - j + (n - 1 - i) * n)]; v[size_t(i + j * n)] = v0[size_t(i + (n - 1 - j) * n)]; }
		for (I j = 0; j < n; ++j) { r[size_t(j)] = wr[n - 1 - j]; q[size_t(j)] = -wi[n - 1 - j]; }
		Vectors(n, h, v, r.data(), q.data());
		for (I j = 0; j < n; ++j) {
			const I k = n - 1 - j; // (of a pair j, j + 1 the vectors stand in k - 1, k)
			if (wi[j] == 0) for (I i = 0; i < n; ++i) vl[i + j * ldvl] = v[size_t(i + k * n)];
			else { for (I i = 0; i < n; ++i) { vl[i + j * ldvl] = v[size_t(i + (k - 1) * n)]; vl[i + (j + 1) * ldvl] = -v[size_t(i + k * n)]; } ++j; }
		}
		Unit(n, vl, ldvl, wi);
	}
	return 0;
}
} // namespace lb_lapack
