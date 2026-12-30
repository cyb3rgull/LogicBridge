#pragma once
/* LogicBridge: no sandbox; sandbox_check reports "not denied" (0) so objc4
   logs to stderr instead of asl. */
#include <sys/types.h>
enum sandbox_filter_type { SANDBOX_FILTER_NONE, SANDBOX_FILTER_PATH };
static inline int sandbox_check(pid_t pid, const char *op, int type, ...) { (void)pid; (void)op; (void)type; return 0; }
