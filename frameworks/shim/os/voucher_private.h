/* LogicBridge: vouchers (importance donation) do not exist on the guest. */
#ifndef LB_VOUCHER_PRIVATE_H
#define LB_VOUCHER_PRIVATE_H
#include <mach/mach.h>
typedef void *voucher_t;
static inline voucher_t voucher_copy(void) { return 0; }
static inline voucher_t voucher_adopt(voucher_t v) { (void)v; return 0; }
#endif
