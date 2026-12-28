/* LogicBridge CF prefix */
#pragma once
/* Darwin object layout (CFRuntimeBase = isa + 64-bit info), no Swift Foundation. */
#define DEPLOYMENT_RUNTIME_SWIFT 0
/* macOS 26 API; the _np variant exists since 10.15. */
#define posix_spawn_file_actions_addchdir posix_spawn_file_actions_addchdir_np
#include <sys/param.h>
#define __kCFAllocatorTypeID_CONST _kCFRuntimeIDCFAllocator
/* CFRunLoop.c: use the BSD backend (pipe-pair ports + kqueue, matching libdispatch's
 * __unix__ runloop handles) instead of Mach ports and mk_timer. */
#define CF_LB_TARGET_MAC 0
#define CF_LB_TARGET_BSD 1
/* Not in Darwin's libc; provided by the LogicBridge libSystem layer. */
#include <poll.h>
#include <signal.h>
struct timespec;
int pipe2(int fds[2], int flags);
int ppoll(struct pollfd *fds, nfds_t nfds, const struct timespec *timeout, const sigset_t *sigmask);
