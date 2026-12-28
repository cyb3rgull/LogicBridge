// LogicBridge: replacement for swift/stdlib/public/Observation/Sources/Observation/ThreadLocal.cpp, which uses the
// Swift runtime's internal threading headers. Same contract: one per-thread pointer for the current
// observation transaction, swiftcall, hidden.
#include <pthread.h>
static pthread_key_t lb_key;
static pthread_once_t lb_once = PTHREAD_ONCE_INIT;
static void lb_make_key(void) { pthread_key_create(&lb_key, 0); }
__attribute__((swiftcall, visibility("hidden"))) void* _swift_observation_tls_get(void)
{ pthread_once(&lb_once, lb_make_key); return pthread_getspecific(lb_key); }
__attribute__((swiftcall, visibility("hidden"))) void _swift_observation_tls_set(void* value)
{ pthread_once(&lb_once, lb_make_key); pthread_setspecific(lb_key, value); }
