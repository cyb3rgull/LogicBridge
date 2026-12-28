/* LogicBridge: no os_trace on the guest. */
#ifndef LB_OS_TRACE_H
#define LB_OS_TRACE_H
#define os_trace(...) do {} while (0)
#define os_trace_debug(...) do {} while (0)
#define os_trace_error(...) do {} while (0)
#define os_trace_fault(...) do {} while (0)
#endif
