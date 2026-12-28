// LogicBridge: implementations of the Accelerate (vDSP, vForce, BLAS) functions that Logic Pro and its
// frameworks import and that Darling's Accelerate only had as empty stubs ("STUB: ... called", no work done).
// A stub that does nothing leaves output buffers untouched; MADSP then read garbage table indices (for
// example CHermiteTableLookUp::Process after vDSP_vfix32) and the E-Piano's tube amp crashed while a new
// software instrument track was created.
// Semantics follow Apple's reference pages (developer.apple.com/documentation/accelerate/<name>), which give the
// pseudo-code quoted in the comments. Where a page leaves something open it is marked GUESS.
// The stubs of these names are removed from vDSP.c, BLAS.c and libvMisc.c (strip_stubs.py) so that these
// definitions are the only ones.

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <limits.h>

typedef unsigned long vDSP_Length;
typedef long vDSP_Stride;
typedef struct { float *realp, *imagp; } DSPSplitComplex;
typedef struct { double *realp, *imagp; } DSPDoubleSplitComplex;
typedef struct { float real, imag; } DSPComplex;
typedef struct { double real, imag; } DSPDoubleComplex;
typedef int FFTDirection;
typedef int FFTRadix;
typedef void *FFTSetup;

#define LB_HALF_WINDOW 1
#define LB_HANN_NORM 2

// ---------------------------------------------------------------------------------------------- windows
// vDSP_hann_window: Length = (Flag & vDSP_HALF_WINDOW) ? (N+1)/2 : N; W = (Flag & vDSP_HANN_NORM) ? .8165 : .5;
// C[n] = W * (1 - cos(2*pi*n/N)).
void vDSP_hann_window(float *C, vDSP_Length N, int Flag)
{
	const vDSP_Length length = (Flag & LB_HALF_WINDOW) ? (N + 1) / 2 : N;
	const double w = (Flag & LB_HANN_NORM) ? .8165 : .5;
	for (vDSP_Length n = 0; n < length; n++) C[n] = (float) (w * (1.0 - cos(2.0 * M_PI * (double) n / (double) N)));
}
void vDSP_hann_windowD(double *C, vDSP_Length N, int Flag)
{
	const vDSP_Length length = (Flag & LB_HALF_WINDOW) ? (N + 1) / 2 : N;
	const double w = (Flag & LB_HANN_NORM) ? .8165 : .5;
	for (vDSP_Length n = 0; n < length; n++) C[n] = w * (1.0 - cos(2.0 * M_PI * (double) n / (double) N));
}
// vDSP_hamm_window: C[n] = .54 - .46 * cos(2*pi*n/N), first (N+1)/2 points with vDSP_HALF_WINDOW.
void vDSP_hamm_window(float *C, vDSP_Length N, int Flag)
{
	const vDSP_Length length = (Flag & LB_HALF_WINDOW) ? (N + 1) / 2 : N;
	for (vDSP_Length n = 0; n < length; n++) C[n] = (float) (.54 - .46 * cos(2.0 * M_PI * (double) n / (double) N));
}
// vDSP_blkman_window: C[n] = .42 - .5 * cos(2*pi*n/N) + .08 * cos(4*pi*n/N).
void vDSP_blkman_window(float *C, vDSP_Length N, int Flag)
{
	const vDSP_Length length = (Flag & LB_HALF_WINDOW) ? (N + 1) / 2 : N;
	for (vDSP_Length n = 0; n < length; n++)
	{
		const double x = 2.0 * M_PI * (double) n / (double) N;
		C[n] = (float) (.42 - .5 * cos(x) + .08 * cos(2.0 * x));
	}
}

// ---------------------------------------------------------------------------------------------- double arithmetic
void vDSP_vaddD(const double *A, vDSP_Stride IA, const double *B, vDSP_Stride IB, double *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = A[(long) n * IA] + B[(long) n * IB]; }
// vDSP_vsub(B, IB, A, IA, C, IC, N): C = A - B (as the float version in arith.c).
void vDSP_vsubD(const double *B, vDSP_Stride IB, const double *A, vDSP_Stride IA, double *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = A[(long) n * IA] - B[(long) n * IB]; }
void vDSP_vmulD(const double *A, vDSP_Stride IA, const double *B, vDSP_Stride IB, double *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = A[(long) n * IA] * B[(long) n * IB]; }
void vDSP_vsaddD(const double *A, vDSP_Stride IA, const double *B, double *C, vDSP_Stride IC, vDSP_Length N)
{ const double b = *B; for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = A[(long) n * IA] + b; }
void vDSP_vsmulD(const double *A, vDSP_Stride IA, const double *B, double *C, vDSP_Stride IC, vDSP_Length N)
{ const double b = *B; for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = A[(long) n * IA] * b; }
// vDSP_vdbcon: C = alpha * log10(A / B), alpha = 20 when F is 1, otherwise 10.
void vDSP_vdbconD(const double *A, vDSP_Stride IA, const double *B, double *C, vDSP_Stride IC, vDSP_Length N, unsigned int F)
{
	const double alpha = F == 1 ? 20.0 : 10.0, b = *B;
	for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = alpha * log10(A[(long) n * IA] / b);
}

// ---------------------------------------------------------------------------------------------- float arithmetic
// vDSP_svdiv: C = A / B (A is a scalar).
void vDSP_svdiv(const float *A, const float *B, vDSP_Stride IB, float *C, vDSP_Stride IC, vDSP_Length N)
{ const float a = *A; for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = a / B[(long) n * IB]; }
// vDSP_vasm: D = (A + B) * C.
void vDSP_vasm(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, const float *C, float *D, vDSP_Stride ID, vDSP_Length N)
{ const float c = *C; for (vDSP_Length n = 0; n < N; n++) D[(long) n * ID] = (A[(long) n * IA] + B[(long) n * IB]) * c; }
// vDSP_vsbsm: D = (A - B) * C.
void vDSP_vsbsm(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, const float *C, float *D, vDSP_Stride ID, vDSP_Length N)
{ const float c = *C; for (vDSP_Length n = 0; n < N; n++) D[(long) n * ID] = (A[(long) n * IA] - B[(long) n * IB]) * c; }
// vDSP_vsmsa: D = A * B + C (B and C scalars).
void vDSP_vsmsa(const float *A, vDSP_Stride IA, const float *B, const float *C, float *D, vDSP_Stride ID, vDSP_Length N)
{ const float b = *B, c = *C; for (vDSP_Length n = 0; n < N; n++) D[(long) n * ID] = A[(long) n * IA] * b + c; }
// vDSP_vsmsma: E = A * B + C * D (B and D scalars).
void vDSP_vsmsma(const float *A, vDSP_Stride IA, const float *B, const float *C, vDSP_Stride IC, const float *D, float *E, vDSP_Stride IE, vDSP_Length N)
{ const float b = *B, d = *D; for (vDSP_Length n = 0; n < N; n++) E[(long) n * IE] = A[(long) n * IA] * b + C[(long) n * IC] * d; }
// vDSP_vdist: C = sqrt(A^2 + B^2).
void vDSP_vdist(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, float *C, vDSP_Stride IC, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{ const float a = A[(long) n * IA], b = B[(long) n * IB]; C[(long) n * IC] = sqrtf(a * a + b * b); }
}
// vDSP_vpythg: E = sqrt((A - C)^2 + (B - D)^2).
void vDSP_vpythg(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, const float *C, vDSP_Stride IC,
	const float *D, vDSP_Stride ID, float *E, vDSP_Stride IE, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float x = A[(long) n * IA] - C[(long) n * IC], y = B[(long) n * IB] - D[(long) n * ID];
		E[(long) n * IE] = sqrtf(x * x + y * y);
	}
}
// vDSP_distancesq: C = sum (A - B)^2.
void vDSP_distancesq(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, float *C, vDSP_Length N)
{
	float sum = 0;
	for (vDSP_Length n = 0; n < N; n++) { const float d = A[(long) n * IA] - B[(long) n * IB]; sum += d * d; }
	*C = sum;
}
// vDSP_vmaxmg: C = max(|A|, |B|).
void vDSP_vmaxmg(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, float *C, vDSP_Stride IC, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{ const float a = fabsf(A[(long) n * IA]), b = fabsf(B[(long) n * IB]); C[(long) n * IC] = a > b ? a : b; }
}
// vDSP_vlim: D = A >= B ? C : -C.
void vDSP_vlim(const float *A, vDSP_Stride IA, const float *B, const float *C, float *D, vDSP_Stride ID, vDSP_Length N)
{ const float b = *B, c = *C; for (vDSP_Length n = 0; n < N; n++) D[(long) n * ID] = A[(long) n * IA] >= b ? c : -c; }
// vDSP_vthres: C = A >= B ? A : 0.
void vDSP_vthres(const float *A, vDSP_Stride IA, const float *B, float *C, vDSP_Stride IC, vDSP_Length N)
{ const float b = *B; for (vDSP_Length n = 0; n < N; n++) { const float a = A[(long) n * IA]; C[(long) n * IC] = a >= b ? a : 0.0f; } }
// vDSP_vclipc: D = clip(A, B, C); NLow counts A < B, NHigh counts A > C.
void vDSP_vclipc(const float *A, vDSP_Stride IA, const float *B, const float *C, float *D, vDSP_Stride ID, vDSP_Length N,
	vDSP_Length *NLow, vDSP_Length *NHigh)
{
	const float low = *B, high = *C;
	vDSP_Length nl = 0, nh = 0;
	for (vDSP_Length n = 0; n < N; n++)
	{
		float a = A[(long) n * IA];
		if (a < low) { a = low; nl++; }
		else if (a > high) { a = high; nh++; }
		D[(long) n * ID] = a;
	}
	*NLow = nl; *NHigh = nh;
}
// vDSP_vfrac: C = A - trunc(A).
void vDSP_vfrac(const float *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) { const float a = A[(long) n * IA]; C[(long) n * IC] = a - truncf(a); } }
// vDSP_vrampmul: O = *Start * I; *Start += *Step after each element; *Start keeps the next value.
void vDSP_vrampmul(const float *I, vDSP_Stride IS, float *Start, const float *Step, float *O, vDSP_Stride OS, vDSP_Length N)
{
	float s = *Start; const float step = *Step;
	for (vDSP_Length n = 0; n < N; n++) { O[(long) n * OS] = s * I[(long) n * IS]; s += step; }
	*Start = s;
}
// vDSP_vrampmuladd: O += *Start * I.
void vDSP_vrampmuladd(const float *I, vDSP_Stride IS, float *Start, const float *Step, float *O, vDSP_Stride OS, vDSP_Length N)
{
	float s = *Start; const float step = *Step;
	for (vDSP_Length n = 0; n < N; n++) { O[(long) n * OS] += s * I[(long) n * IS]; s += step; }
	*Start = s;
}
// vDSP_vswmax: C[n] = max(A[n .. n+WindowLength-1]); A holds N + WindowLength - 1 elements.
void vDSP_vswmax(const float *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N, vDSP_Length WindowLength)
{
	for (vDSP_Length n = 0; n < N; n++)
	{
		float m = A[(long) n * IA];
		for (vDSP_Length w = 1; w < WindowLength; w++) { const float a = A[(long) (n + w) * IA]; if (a > m) m = a; }
		C[(long) n * IC] = m;
	}
}

// ---------------------------------------------------------------------------------------------- conversions
// Truncating conversions (vfix*) and rounding ones (vfixr*, current rounding mode: to nearest). GUESS: values
// outside the integer range saturate; the pages leave them undefined.
#define LB_FIX(NAME, T, LO, HI, OP) \
void NAME(const float *A, vDSP_Stride IA, T *C, vDSP_Stride IC, vDSP_Length N) \
{ \
	for (vDSP_Length n = 0; n < N; n++) \
	{ \
		const float r = OP(A[(long) n * IA]); \
		C[(long) n * IC] = r != r ? (T) 0 : r <= (float) (LO) ? (T) (LO) : r >= (float) (HI) ? (T) (HI) : (T) r; \
	} \
}
LB_FIX(vDSP_vfix16, short, SHRT_MIN, SHRT_MAX, truncf)
LB_FIX(vDSP_vfixr16, short, SHRT_MIN, SHRT_MAX, nearbyintf)
LB_FIX(vDSP_vfix32, int, INT_MIN, INT_MAX, truncf)
LB_FIX(vDSP_vfixr32, int, INT_MIN, INT_MAX, nearbyintf)
void vDSP_vflt16(const short *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = (float) A[(long) n * IA]; }
void vDSP_vflt8(const char *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = (float) (signed char) A[(long) n * IA]; }
// Interleaved <-> split complex, double. IC counts doubles (as the float versions in convert.c).
void vDSP_ctozD(const DSPDoubleComplex *C, vDSP_Stride IC, const DSPDoubleSplitComplex *Z, vDSP_Stride IZ, vDSP_Length N)
{
	const double *src = (const double *) C;
	for (vDSP_Length n = 0; n < N; n++)
	{ Z->realp[(long) n * IZ] = src[(long) n * IC]; Z->imagp[(long) n * IZ] = src[(long) n * IC + 1]; }
}
void vDSP_ztocD(const DSPDoubleSplitComplex *Z, vDSP_Stride IZ, DSPDoubleComplex *C, vDSP_Stride IC, vDSP_Length N)
{
	double *dst = (double *) C;
	for (vDSP_Length n = 0; n < N; n++)
	{ dst[(long) n * IC] = Z->realp[(long) n * IZ]; dst[(long) n * IC + 1] = Z->imagp[(long) n * IZ]; }
}
// vDSP_polar: (x, y) pairs to (rho, theta); vDSP_rect the reverse. Strides count floats.
void vDSP_polar(const float *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float x = A[(long) n * IA], y = A[(long) n * IA + 1];
		C[(long) n * IC] = sqrtf(x * x + y * y); C[(long) n * IC + 1] = atan2f(y, x);
	}
}
void vDSP_rect(const float *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float rho = A[(long) n * IA], theta = A[(long) n * IA + 1];
		C[(long) n * IC] = rho * cosf(theta); C[(long) n * IC + 1] = rho * sinf(theta);
	}
}

// ---------------------------------------------------------------------------------------------- interpolation, tables
// vDSP_vlint: C = A[i] + alpha * (A[i+1] - A[i]), i = trunc(B), alpha = B - i.
void vDSP_vlint(const float *A, const float *B, vDSP_Stride IB, float *C, vDSP_Stride IC, vDSP_Length N, vDSP_Length M)
{
	(void) M;
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float b = B[(long) n * IB], index = truncf(b), alpha = b - index;
		const float a0 = A[(int) index], a1 = A[(int) index + 1];
		C[(long) n * IC] = a0 + alpha * (a1 - a0);
	}
}
// vDSP_vqint: b = max(trunc(B[n]), 1); a = B[n] - b;
// C[n] = (A[b-1]*(a^2-a) + A[b]*(2-2*a^2) + A[b+1]*(a^2+a)) / 2.
void vDSP_vqint(const float *A, const float *B, vDSP_Stride IB, float *C, vDSP_Stride IC, vDSP_Length N, vDSP_Length M)
{
	(void) M;
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float bn = B[(long) n * IB];
		float bt = truncf(bn); if (bt < 1.0f) bt = 1.0f;
		const int b = (int) bt; const float a = bn - bt, a2 = a * a;
		C[(long) n * IC] = (A[b - 1] * (a2 - a) + A[b] * (2.0f - 2.0f * a2) + A[b + 1] * (a2 + a)) / 2.0f;
	}
}
// vDSP_vtabi: q = S1 * A + S2 clipped to [0, M-1]; D = C[i] + (q - i) * (C[i+1] - C[i]), i = trunc(q)
// (the page's example: table [-10, 0, 100] at offsets [0, .5, 1, 1.5, 2] gives [-10, -5, 0, 50, 100]).
void vDSP_vtabi(const float *A, vDSP_Stride IA, const float *S1, const float *S2, const float *C, vDSP_Length M,
	float *D, vDSP_Stride ID, vDSP_Length N)
{
	const float s1 = *S1, s2 = *S2, top = (float) (M - 1);
	for (vDSP_Length n = 0; n < N; n++)
	{
		float q = s1 * A[(long) n * IA] + s2;
		if (!(q > 0.0f)) q = 0.0f;
		if (q > top) q = top;
		const vDSP_Length i = (vDSP_Length) q;
		D[(long) n * ID] = i + 1 >= M ? C[M - 1] : C[i] + (q - (float) i) * (C[i + 1] - C[i]);
	}
}
// vDSP_vgenp: C[n] = A[0] for n <= B[0]; A[M-1] for n > B[M-1]; otherwise linear between the breakpoints
// B[m] < n <= B[m+1] (the page's example: values [0, 100] at [0, 4] give [0, 25, 50, 75, 100]).
void vDSP_vgenp(const float *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, float *C, vDSP_Stride IC, vDSP_Length N, vDSP_Length M)
{
	vDSP_Length m = 0;
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float x = (float) n;
		if (M == 0) { C[(long) n * IC] = 0; continue; }
		if (x <= B[0]) { C[(long) n * IC] = A[0]; continue; }
		if (x > B[(long) (M - 1) * IB]) { C[(long) n * IC] = A[(long) (M - 1) * IA]; continue; }
		while (m + 1 < M && !(x <= B[(long) (m + 1) * IB])) m++;
		if (m > 0 && x <= B[(long) m * IB]) { m = 0; while (m + 1 < M && !(x <= B[(long) (m + 1) * IB])) m++; }
		const float b0 = B[(long) m * IB], b1 = B[(long) (m + 1) * IB];
		const float a0 = A[(long) m * IA], a1 = A[(long) (m + 1) * IA];
		C[(long) n * IC] = a0 + (a1 - a0) * (x - b0) / (b1 - b0);
	}
}

// ---------------------------------------------------------------------------------------------- reductions, search
// vDSP_minmgvi: smallest |A| and its offset n*IA; first occurrence wins; NaN skipped (as vDSP_minvi in extrema.c).
void vDSP_minmgvi(const float *A, vDSP_Stride IA, float *C, vDSP_Length *I, vDSP_Length N)
{
	float best = INFINITY; vDSP_Length index = 0;
	for (vDSP_Length n = 0; n < N; n++)
	{ const float a = fabsf(A[(long) n * IA]); if (a < best) { best = a; index = (vDSP_Length) ((long) n * IA); } }
	*C = best; *I = index;
}
// vDSP_nzcros: counts sign-bit changes from n = 1; stops when the B-th is found and returns its offset n*IA in C,
// otherwise C = 0. D is the number found.
void vDSP_nzcros(const float *A, vDSP_Stride IA, vDSP_Length B, vDSP_Length *C, vDSP_Length *D, vDSP_Length N)
{
	vDSP_Length count = 0, last = 0;
	for (vDSP_Length n = 1; n < N; n++)
	{
		if ((signbit(A[(long) n * IA]) != 0) != (signbit(A[(long) (n - 1) * IA]) != 0))
		{
			count++;
			if (count == B) { last = (vDSP_Length) ((long) n * IA); break; }
		}
	}
	*C = last; *D = count;
}
// vDSP_normalize: Mean and StandardDeviation (sqrt of the mean squared deviation) of A; C = (A - Mean) / StdDev
// unless C is NULL.
void vDSP_normalize(const float *A, vDSP_Stride IA, float *C, vDSP_Stride IC, float *Mean, float *StandardDeviation, vDSP_Length N)
{
	double sum = 0, sq = 0;
	for (vDSP_Length n = 0; n < N; n++) sum += A[(long) n * IA];
	const double mean = N ? sum / (double) N : 0;
	for (vDSP_Length n = 0; n < N; n++) { const double d = A[(long) n * IA] - mean; sq += d * d; }
	const double sd = N ? sqrt(sq / (double) N) : 0;
	*Mean = (float) mean; *StandardDeviation = (float) sd;
	if (C) for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = (float) ((A[(long) n * IA] - mean) / sd);
}

// ---------------------------------------------------------------------------------------------- sorting
static int lb_cmp_f_up(const void *a, const void *b) { const float x = *(const float *) a, y = *(const float *) b; return (x > y) - (x < y); }
static int lb_cmp_f_down(const void *a, const void *b) { return lb_cmp_f_up(b, a); }
static int lb_cmp_d_up(const void *a, const void *b) { const double x = *(const double *) a, y = *(const double *) b; return (x > y) - (x < y); }
static int lb_cmp_d_down(const void *a, const void *b) { return lb_cmp_d_up(b, a); }
// vDSP_vsort: in place; Order 1 ascending, -1 descending.
void vDSP_vsort(float *C, vDSP_Length N, int Order) { qsort(C, N, sizeof(float), Order < 0 ? lb_cmp_f_down : lb_cmp_f_up); }
void vDSP_vsortD(double *C, vDSP_Length N, int Order) { qsort(C, N, sizeof(double), Order < 0 ? lb_cmp_d_down : lb_cmp_d_up); }
// vDSP_vsorti: sorts the index vector I by C[I[n]]; Temporary is unused; not stable (heap sort here).
static void lb_sift(const float *C, vDSP_Length *I, vDSP_Length start, vDSP_Length end, int order)
{
	vDSP_Length root = start;
	for (;;)
	{
		vDSP_Length child = 2 * root + 1;
		if (child > end) return;
		vDSP_Length swap = root;
		const float r = C[I[swap]], c = C[I[child]];
		if (order < 0 ? c < r : c > r) swap = child;
		if (child + 1 <= end) { const float s = C[I[swap]], c1 = C[I[child + 1]]; if (order < 0 ? c1 < s : c1 > s) swap = child + 1; }
		if (swap == root) return;
		const vDSP_Length t = I[root]; I[root] = I[swap]; I[swap] = t; root = swap;
	}
}
void vDSP_vsorti(const float *C, vDSP_Length *I, vDSP_Length *Temporary, vDSP_Length N, int Order)
{
	(void) Temporary;
	if (N < 2) return;
	for (vDSP_Length start = (N - 2) / 2 + 1; start-- > 0;) lb_sift(C, I, start, N - 1, Order);
	for (vDSP_Length end = N - 1; end > 0; end--)
	{
		const vDSP_Length t = I[0]; I[0] = I[end]; I[end] = t;
		lb_sift(C, I, 0, end - 1, Order);
	}
}

// ---------------------------------------------------------------------------------------------- matrices
// vDSP_mmov: copies N rows of M elements; TA and TC are the row lengths of the source and destination matrices.
void vDSP_mmov(const float *A, float *C, vDSP_Length M, vDSP_Length N, vDSP_Length TA, vDSP_Length TC)
{ for (vDSP_Length r = 0; r < N; r++) memmove(C + r * TC, A + r * TA, M * sizeof(float)); }
void vDSP_mmovD(const double *A, double *C, vDSP_Length M, vDSP_Length N, vDSP_Length TA, vDSP_Length TC)
{ for (vDSP_Length r = 0; r < N; r++) memmove(C + r * TC, A + r * TA, M * sizeof(double)); }
// vDSP_mmul: C (M x N) = A (M x P) * B (P x N), row major, element strides IA, IB, IC.
#define LB_MMUL(NAME, T) \
void NAME(const T *A, vDSP_Stride IA, const T *B, vDSP_Stride IB, T *C, vDSP_Stride IC, vDSP_Length M, vDSP_Length N, vDSP_Length P) \
{ \
	for (vDSP_Length m = 0; m < M; m++) \
		for (vDSP_Length n = 0; n < N; n++) \
		{ \
			T sum = 0; \
			for (vDSP_Length p = 0; p < P; p++) sum += A[(long) (m * P + p) * IA] * B[(long) (p * N + n) * IB]; \
			C[(long) (m * N + n) * IC] = sum; \
		} \
}
LB_MMUL(vDSP_mmul, float)
LB_MMUL(vDSP_mmulD, double)
// vDSP_mtrans: C (M x N) is the transpose of A (N x M).
#define LB_MTRANS(NAME, T) \
void NAME(const T *A, vDSP_Stride IA, T *C, vDSP_Stride IC, vDSP_Length M, vDSP_Length N) \
{ \
	for (vDSP_Length m = 0; m < M; m++) \
		for (vDSP_Length n = 0; n < N; n++) C[(long) (m * N + n) * IC] = A[(long) (n * M + m) * IA]; \
}
LB_MTRANS(vDSP_mtrans, float)
LB_MTRANS(vDSP_mtransD, double)
// vDSP_imgfirD: C[r][c] = sum F[p][q] * A[r + p - (P-1)/2][c + q - (Q-1)/2]; a border of (P-1)/2 rows and
// (Q-1)/2 columns of C is zero.
void vDSP_imgfirD(const double *A, vDSP_Length NR, vDSP_Length NC, const double *F, double *C, vDSP_Length P, vDSP_Length Q)
{
	const vDSP_Length pr = (P - 1) / 2, qr = (Q - 1) / 2;
	for (vDSP_Length r = 0; r < NR; r++)
		for (vDSP_Length c = 0; c < NC; c++)
		{
			if (r < pr || r + pr >= NR || c < qr || c + qr >= NC) { C[r * NC + c] = 0; continue; }
			double sum = 0;
			for (vDSP_Length p = 0; p < P; p++)
				for (vDSP_Length q = 0; q < Q; q++) sum += F[p * Q + q] * A[(r + p - pr) * NC + (c + q - qr)];
			C[r * NC + c] = sum;
		}
}
// vDSP_wiener: solves the symmetric Toeplitz system (first row A) * F = C by the Levinson recursion. P gets the
// prediction error of each pass. Error is 0, or the pass (1-based) whose pivot was zero.
void vDSP_wiener(vDSP_Length L, const float *A, const float *C, float *F, float *P, int Flag, int *Error)
{
	(void) Flag;
	*Error = 0;
	if (L == 0) return;
	double *a = calloc(L, sizeof(double)), *tmp = calloc(L, sizeof(double)), *f = calloc(L, sizeof(double));
	if (!a || !tmp || !f) { free(a); free(tmp); free(f); *Error = 1; return; }
	double err = A[0];
	if (err == 0) { *Error = 1; goto done; }
	f[0] = C[0] / err; a[0] = 1.0;
	if (P) P[0] = (float) err;
	for (vDSP_Length m = 1; m < L; m++)
	{
		double k = 0;
		for (vDSP_Length i = 0; i < m; i++) k += a[i] * A[m - i];
		k = -k / err;
		for (vDSP_Length i = 0; i <= m; i++) tmp[i] = (i < m ? a[i] : 0) + k * (m - i < m ? a[m - i] : 0);
		memcpy(a, tmp, (m + 1) * sizeof(double));
		err *= 1.0 - k * k;
		if (P) P[m] = (float) err;
		if (err == 0) { *Error = (int) m + 1; goto done; }
		double g = 0;
		for (vDSP_Length i = 0; i < m; i++) g += f[i] * A[m - i];
		const double mu = (C[m] - g) / err;
		for (vDSP_Length i = 0; i <= m; i++) f[i] += mu * a[m - i];
	}
	for (vDSP_Length i = 0; i < L; i++) F[i] = (float) f[i];
done:
	free(a); free(tmp); free(f);
}

// ---------------------------------------------------------------------------------------------- split complex
#define RE(Z, I, n) (Z)->realp[(long) (n) * (I)]
#define IM(Z, I, n) (Z)->imagp[(long) (n) * (I)]
// vDSP_zrvmul: C = A * B (B real).
void vDSP_zrvmul(const DSPSplitComplex *A, vDSP_Stride IA, const float *B, vDSP_Stride IB, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) { const float b = B[(long) n * IB]; RE(C, IC, n) = RE(A, IA, n) * b; IM(C, IC, n) = IM(A, IA, n) * b; } }
void vDSP_zvabs(const DSPSplitComplex *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = hypotf(RE(A, IA, n), IM(A, IA, n)); }
void vDSP_zvadd(const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *B, vDSP_Stride IB, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) { RE(C, IC, n) = RE(A, IA, n) + RE(B, IB, n); IM(C, IC, n) = IM(A, IA, n) + IM(B, IB, n); } }
// vDSP_zvcmul: C = conj(A) * B.
void vDSP_zvcmul(const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *B, vDSP_Stride IB, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float ar = RE(A, IA, n), ai = -IM(A, IA, n), br = RE(B, IB, n), bi = IM(B, IB, n);
		RE(C, IC, n) = ar * br - ai * bi; IM(C, IC, n) = ar * bi + ai * br;
	}
}
// vDSP_zvcma: D = conj(A) * B + C.
void vDSP_zvcma(const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *B, vDSP_Stride IB, const DSPSplitComplex *C, vDSP_Stride IC,
	const DSPSplitComplex *D, vDSP_Stride ID, vDSP_Length N)
{
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float ar = RE(A, IA, n), ai = -IM(A, IA, n), br = RE(B, IB, n), bi = IM(B, IB, n);
		const float cr = RE(C, IC, n), ci = IM(C, IC, n);
		RE(D, ID, n) = ar * br - ai * bi + cr; IM(D, ID, n) = ar * bi + ai * br + ci;
	}
}
void vDSP_zvmags(const DSPSplitComplex *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) { const float r = RE(A, IA, n), i = IM(A, IA, n); C[(long) n * IC] = r * r + i * i; } }
void vDSP_zvmagsD(const DSPDoubleSplitComplex *A, vDSP_Stride IA, double *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) { const double r = RE(A, IA, n), i = IM(A, IA, n); C[(long) n * IC] = r * r + i * i; } }
void vDSP_zvphas(const DSPSplitComplex *A, vDSP_Stride IA, float *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = atan2f(IM(A, IA, n), RE(A, IA, n)); }
void vDSP_zvphasD(const DSPDoubleSplitComplex *A, vDSP_Stride IA, double *C, vDSP_Stride IC, vDSP_Length N)
{ for (vDSP_Length n = 0; n < N; n++) C[(long) n * IC] = atan2(IM(A, IA, n), RE(A, IA, n)); }
// vDSP_zvsma: D = A * B + C (B a complex scalar).
void vDSP_zvsma(const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *B, const DSPSplitComplex *C, vDSP_Stride IC,
	const DSPSplitComplex *D, vDSP_Stride ID, vDSP_Length N)
{
	const float br = B->realp[0], bi = B->imagp[0];
	for (vDSP_Length n = 0; n < N; n++)
	{
		const float ar = RE(A, IA, n), ai = IM(A, IA, n), cr = RE(C, IC, n), ci = IM(C, IC, n);
		RE(D, ID, n) = ar * br - ai * bi + cr; IM(D, ID, n) = ar * bi + ai * br + ci;
	}
}
// vDSP_zvzsml: C = A * B (B a complex scalar).
void vDSP_zvzsml(const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *B, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length N)
{
	const float br = B->realp[0], bi = B->imagp[0];
	for (vDSP_Length n = 0; n < N; n++)
	{ const float ar = RE(A, IA, n), ai = IM(A, IA, n); RE(C, IC, n) = ar * br - ai * bi; IM(C, IC, n) = ar * bi + ai * br; }
}

// ---------------------------------------------------------------------------------------------- FFT
// Single precision: the temporary-buffer (t) variants are the in-place ones without the buffer; out-of-place (op)
// variants copy the input to the output and transform there (fft.c has the in-place transforms).
extern void vDSP_fft_zip(FFTSetup, const DSPSplitComplex *, vDSP_Stride, vDSP_Length, FFTDirection);
extern void vDSP_fft_zrip(FFTSetup, const DSPSplitComplex *, vDSP_Stride, vDSP_Length, FFTDirection);
void vDSP_fft_zipt(FFTSetup S, const DSPSplitComplex *C, vDSP_Stride IC, const DSPSplitComplex *Buffer, vDSP_Length Log2N, FFTDirection D)
{ (void) Buffer; vDSP_fft_zip(S, C, IC, Log2N, D); }
void vDSP_fft_zript(FFTSetup S, const DSPSplitComplex *C, vDSP_Stride IC, const DSPSplitComplex *Buffer, vDSP_Length Log2N, FFTDirection D)
{ (void) Buffer; vDSP_fft_zrip(S, C, IC, Log2N, D); }
static void lb_copy_split(const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length count)
{
	if (A->realp == C->realp && A->imagp == C->imagp && IA == IC) return;
	for (vDSP_Length n = 0; n < count; n++) { RE(C, IC, n) = RE(A, IA, n); IM(C, IC, n) = IM(A, IA, n); }
}
void vDSP_fft_zop(FFTSetup S, const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length Log2N, FFTDirection D)
{ lb_copy_split(A, IA, C, IC, (vDSP_Length) 1 << Log2N); vDSP_fft_zip(S, C, IC, Log2N, D); }
void vDSP_fft_zopt(FFTSetup S, const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *C, vDSP_Stride IC,
	const DSPSplitComplex *Buffer, vDSP_Length Log2N, FFTDirection D)
{ (void) Buffer; vDSP_fft_zop(S, A, IA, C, IC, Log2N, D); }
void vDSP_fft_zrop(FFTSetup S, const DSPSplitComplex *A, vDSP_Stride IA, const DSPSplitComplex *C, vDSP_Stride IC, vDSP_Length Log2N, FFTDirection D)
{ if (Log2N == 0) return; lb_copy_split(A, IA, C, IC, (vDSP_Length) 1 << (Log2N - 1)); vDSP_fft_zrip(S, C, IC, Log2N, D); }

// Double precision: the same radix-2 algorithm and the same packing and scaling as fft.c's general path
// (forward zrip gives 2*X[k], DC in realp[0], Nyquist in imagp[0]; transforms are unscaled otherwise).
typedef struct { vDSP_Length log2n; double *twr, *twi; } LBFFTSetupD;
void vDSP_destroy_fftsetupD(void *setup)
{
	LBFFTSetupD *s = setup;
	if (!s) return;
	free(s->twr); free(s->twi); free(s);
}
void *vDSP_create_fftsetupD(vDSP_Length Log2n, FFTRadix Radix)
{
	if (Radix != 0 || Log2n >= 31) return NULL;
	LBFFTSetupD *s = calloc(1, sizeof(*s));
	if (!s) return NULL;
	const size_t size = (size_t) 1 << Log2n, count = size / 2 + 1;
	s->log2n = Log2n;
	s->twr = malloc(count * sizeof(double)); s->twi = malloc(count * sizeof(double));
	if (!s->twr || !s->twi) { vDSP_destroy_fftsetupD(s); return NULL; }
	for (size_t k = 0; k < count; k++)
	{ const double angle = -2.0 * M_PI * (double) k / (double) size; s->twr[k] = cos(angle); s->twi[k] = sin(angle); }
	return s;
}
static void lb_complex_fftD(const LBFFTSetupD *s, double *re, double *im, long stride, vDSP_Length log2m, int direction)
{
	const size_t m = (size_t) 1 << log2m;
	for (size_t i = 1, j = 0; i < m; i++)
	{
		size_t bit = m >> 1;
		for (; j & bit; bit >>= 1) j ^= bit;
		j ^= bit;
		if (i < j)
		{
			const long a = (long) i * stride, b = (long) j * stride;
			const double tr = re[a], ti = im[a];
			re[a] = re[b]; im[a] = im[b]; re[b] = tr; im[b] = ti;
		}
	}
	const double sign = direction > 0 ? 1.0 : -1.0;
	for (vDSP_Length stage = 1; stage <= log2m; stage++)
	{
		const size_t span = (size_t) 1 << stage, half = span / 2, step = ((size_t) 1 << s->log2n) / span;
		for (size_t start = 0; start < m; start += span)
			for (size_t k = 0; k < half; k++)
			{
				const double wr = s->twr[k * step], wi = sign * s->twi[k * step];
				const long a = (long) (start + k) * stride, b = (long) (start + k + half) * stride;
				const double tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr;
				re[b] = re[a] - tr; im[b] = im[a] - ti; re[a] += tr; im[a] += ti;
			}
	}
}
void vDSP_fft_zipD(void *setup, const DSPDoubleSplitComplex *C, vDSP_Stride IC, vDSP_Length Log2N, FFTDirection D)
{
	const LBFFTSetupD *s = setup;
	if (!s || !C || Log2N == 0 || Log2N > s->log2n) return;
	lb_complex_fftD(s, C->realp, C->imagp, (long) IC, Log2N, D);
}
void vDSP_fft_zripD(void *setup, const DSPDoubleSplitComplex *C, vDSP_Stride IC, vDSP_Length Log2N, FFTDirection D)
{
	const LBFFTSetupD *s = setup;
	if (!s || !C || Log2N == 0 || Log2N > s->log2n) return;
	double *const re = C->realp, *const im = C->imagp;
	const long st = IC;
	const size_t m = (size_t) 1 << (Log2N - 1), step = ((size_t) 1 << s->log2n) >> Log2N;
	if (D > 0)
	{
		lb_complex_fftD(s, re, im, st, Log2N - 1, 1);
		const double z0r = re[0], z0i = im[0];
		re[0] = 2.0 * (z0r + z0i); im[0] = 2.0 * (z0r - z0i);
		for (size_t k = 1; k <= m / 2; k++)
		{
			const long a = (long) k * st, b = (long) (m - k) * st;
			const double sumR = re[a] + re[b], sumI = im[a] - im[b], difR = re[a] - re[b], difI = im[a] + im[b];
			const double wr = s->twr[k * step], wi = s->twi[k * step];
			const double tr = wr * difI + wi * difR, ti = wi * difI - wr * difR;
			re[a] = sumR + tr; im[a] = sumI + ti;
			if (a != b) { re[b] = sumR - tr; im[b] = ti - sumI; }
		}
	}
	else
	{
		const double dc = re[0], nyquist = im[0];
		re[0] = dc + nyquist; im[0] = dc - nyquist;
		for (size_t k = 1; k <= m / 2; k++)
		{
			const long a = (long) k * st, b = (long) (m - k) * st;
			const double sumR = re[a] + re[b], sumI = im[a] - im[b], difR = re[a] - re[b], difI = im[a] + im[b];
			const double wr = s->twr[k * step], wi = -s->twi[k * step];
			const double tr = -(wr * difI + wi * difR), ti = wr * difR - wi * difI;
			re[a] = sumR + tr; im[a] = sumI + ti;
			if (a != b) { re[b] = sumR - tr; im[b] = ti - sumI; }
		}
		lb_complex_fftD(s, re, im, st, Log2N - 1, -1);
	}
}
void vDSP_fft_ziptD(void *S, const DSPDoubleSplitComplex *C, vDSP_Stride IC, const DSPDoubleSplitComplex *Buffer, vDSP_Length Log2N, FFTDirection D)
{ (void) Buffer; vDSP_fft_zipD(S, C, IC, Log2N, D); }
void vDSP_fft_zriptD(void *S, const DSPDoubleSplitComplex *C, vDSP_Stride IC, const DSPDoubleSplitComplex *Buffer, vDSP_Length Log2N, FFTDirection D)
{ (void) Buffer; vDSP_fft_zripD(S, C, IC, Log2N, D); }
void vDSP_fft_zopD(void *S, const DSPDoubleSplitComplex *A, vDSP_Stride IA, const DSPDoubleSplitComplex *C, vDSP_Stride IC, vDSP_Length Log2N, FFTDirection D)
{
	const vDSP_Length count = (vDSP_Length) 1 << Log2N;
	if (!(A->realp == C->realp && A->imagp == C->imagp && IA == IC))
		for (vDSP_Length n = 0; n < count; n++) { RE(C, IC, n) = RE(A, IA, n); IM(C, IC, n) = IM(A, IA, n); }
	vDSP_fft_zipD(S, C, IC, Log2N, D);
}
void vDSP_fft_zoptD(void *S, const DSPDoubleSplitComplex *A, vDSP_Stride IA, const DSPDoubleSplitComplex *C, vDSP_Stride IC,
	const DSPDoubleSplitComplex *Buffer, vDSP_Length Log2N, FFTDirection D)
{ (void) Buffer; vDSP_fft_zopD(S, A, IA, C, IC, Log2N, D); }
#undef RE
#undef IM

// ---------------------------------------------------------------------------------------------- vForce
void vvexp(double *y, const double *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = exp(x[i]); }
void vvexp2f(float *y, const float *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = exp2f(x[i]); }
void vvfloorf(float *y, const float *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = floorf(x[i]); }
// vvfmodf(z, y, x, n): z = fmodf(y, x).
void vvfmodf(float *z, const float *y, const float *x, const int *n) { for (int i = 0; i < *n; i++) z[i] = fmodf(y[i], x[i]); }
void vvlog(double *y, const double *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = log(x[i]); }
void vvlogf(float *y, const float *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = logf(x[i]); }
void vvsqrt(double *y, const double *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = sqrt(x[i]); }
void vvsqrtf(float *y, const float *x, const int *n) { for (int i = 0; i < *n; i++) y[i] = sqrtf(x[i]); }

// ---------------------------------------------------------------------------------------------- BLAS
// Reference BLAS semantics: a negative increment walks the vector from its end.
void cblas_scopy(const int N, const float *X, const int incX, float *Y, const int incY)
{
	if (N <= 0) return;
	long ix = incX < 0 ? (long) (1 - N) * incX : 0, iy = incY < 0 ? (long) (1 - N) * incY : 0;
	for (int i = 0; i < N; i++, ix += incX, iy += incY) Y[iy] = X[ix];
}
// y = alpha * op(A) * x + beta * y; Order 101 row major, 102 column major; Trans 111 none, 112/113 transposed.
void cblas_sgemv(const int Order, const int TransA, const int M, const int N, const float alpha, const float *A, const int lda,
	const float *X, const int incX, const float beta, float *Y, const int incY)
{
	if (M <= 0 || N <= 0) return;
	// Express everything as row major: a column-major A is the row-major transpose.
	const int trans = (TransA != 111) ^ (Order == 102);
	const int lenY = TransA == 111 ? M : N, lenX = TransA == 111 ? N : M;
	long iy = incY < 0 ? (long) (1 - lenY) * incY : 0;
	for (int i = 0; i < lenY; i++, iy += incY)
	{
		float sum = 0;
		long ix = incX < 0 ? (long) (1 - lenX) * incX : 0;
		for (int j = 0; j < lenX; j++, ix += incX)
		{
			// Element op(A)[i][j] of the logical matrix.
			const float a = trans ? A[(long) j * lda + i] : A[(long) i * lda + j];
			sum += a * X[ix];
		}
		Y[iy] = alpha * sum + (beta == 0 ? 0 : beta * Y[iy]);
	}
}

// ---------------------------------------------------------------------------------------------- vecLib vfp.h
// vfabsf: element-wise absolute value of a vFloat (four floats in one SSE register).
typedef float lb_vFloat __attribute__((vector_size(16)));
lb_vFloat vfabsf(lb_vFloat v)
{
	typedef unsigned int lb_vUInt __attribute__((vector_size(16)));
	union { lb_vFloat f; lb_vUInt u; } x = { v };
	x.u &= (lb_vUInt) { 0x7fffffffu, 0x7fffffffu, 0x7fffffffu, 0x7fffffffu };
	return x.f;
}
