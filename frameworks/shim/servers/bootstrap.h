/* LogicBridge: launchd bootstrap is not part of the guest; lookups report unknown service. */
#ifndef LB_SERVERS_BOOTSTRAP_H
#define LB_SERVERS_BOOTSTRAP_H
#include <mach/mach.h>
typedef char name_t[128];
#define BOOTSTRAP_SUCCESS 0
#define BOOTSTRAP_NOT_PRIVILEGED 1100
#define BOOTSTRAP_NAME_IN_USE 1101
#define BOOTSTRAP_UNKNOWN_SERVICE 1102
#define BOOTSTRAP_PER_PID_SERVICE 1
#define BOOTSTRAP_PRIVILEGED_SERVER 2
#define BOOTSTRAP_FORCE_LOCAL 4
#define BOOTSTRAP_SPECIFIC_INSTANCE 8
#define BOOTSTRAP_STRICT_CHECKIN 16
#define BOOTSTRAP_STRICT_LOOKUP 32
extern mach_port_t bootstrap_port;
static inline kern_return_t bootstrap_check_in(mach_port_t bp, const char *n, mach_port_t *p) { (void)bp; (void)n; (void)p; return BOOTSTRAP_UNKNOWN_SERVICE; }
static inline kern_return_t bootstrap_look_up(mach_port_t bp, const char *n, mach_port_t *p) { (void)bp; (void)n; (void)p; return BOOTSTRAP_UNKNOWN_SERVICE; }
static inline kern_return_t bootstrap_register(mach_port_t bp, const char *n, mach_port_t p) { (void)bp; (void)n; (void)p; return BOOTSTRAP_UNKNOWN_SERVICE; }
static inline kern_return_t bootstrap_register2(mach_port_t bp, const char *n, mach_port_t p, uint64_t f) { (void)bp; (void)n; (void)p; (void)f; return BOOTSTRAP_UNKNOWN_SERVICE; }
static inline kern_return_t bootstrap_look_up2(mach_port_t bp, const char *n, mach_port_t *p, pid_t pid, uint64_t f) { (void)bp; (void)n; (void)p; (void)pid; (void)f; return BOOTSTRAP_UNKNOWN_SERVICE; }
static inline const char *bootstrap_strerror(kern_return_t r) { (void)r; return "service not available"; }
#endif
