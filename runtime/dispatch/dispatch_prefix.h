/* LogicBridge prefix for swift-corelibs-libdispatch as x86_64 Mach-O guest.
 * Mach is disabled (HAVE_MACH 0); the libSystem shim provides kqueue. */
#pragma once
#include <os/availability.h>
#undef API_AVAILABLE
#undef API_DEPRECATED
#undef API_DEPRECATED_WITH_REPLACEMENT
#undef API_UNAVAILABLE
#define API_AVAILABLE(...)
#define API_DEPRECATED(...)
#define API_DEPRECATED_WITH_REPLACEMENT(...)
#define API_UNAVAILABLE(...)
/* commpage does not exist; firehose tracepoints read this flag. */
#ifndef _COMM_PAGE_ATM_DIAGNOSTIC_CONFIG
#define _COMM_PAGE_ATM_DIAGNOSTIC_CONFIG 0
#endif
/* No Mach, vouchers or firehose under Windows (Linux-like configuration). */
#define DISPATCH_MACH_SPI 0
#define OS_VOUCHER_CREATION_SPI 0
#define OS_VOUCHER_ACTIVITY_SPI 0
#define OS_FIREHOSE_SPI 0
/* libsystem_kernel SPI, provided by the LogicBridge libSystem shim. */
#include <stdint.h>
struct timespec;
int mach_get_times(uint64_t *absolute_time, uint64_t *continuous_time, struct timespec *tp);
/* Inside libdispatch's own sources the Apple-only paths (Mach ports, direct
 * TSD via %gs, commpage) are disabled; public headers keep TARGET_OS_MAC. */
#include <TargetConditionals.h>
#define DISPATCH_LB_TARGET_MAC 0
#include <mach/mach_time.h>
/* Darwin lacks sem_timedwait; the libSystem shim implements it. */
#include <semaphore.h>
int sem_timedwait(sem_t *, const struct timespec *);
#include <mach/mach_init.h>
#include <mach/vm_map.h>
