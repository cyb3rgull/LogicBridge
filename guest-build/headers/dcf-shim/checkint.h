/* LogicBridge: the libc checkint.h helpers CoreFoundation uses. */
#ifndef LB_CHECKINT_H
#define LB_CHECKINT_H
#include <stdint.h>
enum { CHECKINT_NO_ERROR = 0, CHECKINT_OVERFLOW_ERROR = 1, CHECKINT_TYPE_ERROR = 2 };
static inline uint64_t check_uint64_add(uint64_t a, uint64_t b, int32_t *err) { uint64_t r; if (__builtin_add_overflow(a, b, &r)) *err |= CHECKINT_OVERFLOW_ERROR; return r; }
static inline int64_t check_int64_add(int64_t a, int64_t b, int32_t *err) { int64_t r; if (__builtin_add_overflow(a, b, &r)) *err |= CHECKINT_OVERFLOW_ERROR; return r; }
static inline uint64_t check_uint64_mul(uint64_t a, uint64_t b, int32_t *err) { uint64_t r; if (__builtin_mul_overflow(a, b, &r)) *err |= CHECKINT_OVERFLOW_ERROR; return r; }
static inline int32_t check_int32_add(int32_t a, int32_t b, int32_t *err) { int32_t r; if (__builtin_add_overflow(a, b, &r)) *err |= CHECKINT_OVERFLOW_ERROR; return r; }
static inline int32_t check_int32_mul(int32_t a, int32_t b, int32_t *err) { int32_t r; if (__builtin_mul_overflow(a, b, &r)) *err |= CHECKINT_OVERFLOW_ERROR; return r; }
#endif
