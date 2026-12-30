/* LogicBridge: launchd's vproc client API; no launchd, so nothing is managed. */
#ifndef LB_VPROC_H
#define LB_VPROC_H
#include <stdint.h>
#include <stddef.h>
typedef void *vproc_t; typedef void *vproc_err_t; typedef void *vproc_transaction_t;
typedef enum { VPROC_GSK_IS_MANAGED = 1, VPROC_GSK_TRANSACTIONS_ENABLED = 2 } vproc_gsk_t;
static inline vproc_err_t vproc_swap_integer(vproc_t vp, vproc_gsk_t k, int64_t *in, int64_t *out) { (void)vp; (void)k; (void)in; if (out) *out = 0; return NULL; }
static inline vproc_transaction_t vproc_transaction_begin(vproc_t vp) { (void)vp; return NULL; }
static inline void vproc_transaction_end(vproc_t vp, vproc_transaction_t t) { (void)vp; (void)t; }
static inline void _vproc_transaction_begin(void) {}
static inline void _vproc_transaction_end(void) {}
static inline void _vproc_transactions_enable(void) {}
static inline size_t _vproc_transaction_count(void) { return 0; }
static inline void _vproc_transaction_try_exit(int s) { (void)s; }
static inline size_t _vproc_standby_count(void) { return 0; }
#endif
