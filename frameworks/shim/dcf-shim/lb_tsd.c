/* LogicBridge: backing store for <pthread/tsd_private.h> direct slots. */
#include <pthread.h>
static pthread_key_t lb_keys[128];
static pthread_once_t lb_once[128];
static unsigned long lb_pending;
static void lb_make(void) { pthread_key_create(&lb_keys[lb_pending], 0); }
static pthread_mutex_t lb_lock = PTHREAD_MUTEX_INITIALIZER;
pthread_key_t lb_tsd_direct_key(unsigned long slot) {
	slot &= 127;
	static volatile int ready[128];
	if (!ready[slot]) {
		pthread_mutex_lock(&lb_lock);
		if (!ready[slot]) { pthread_key_create(&lb_keys[slot], 0); __sync_synchronize(); ready[slot] = 1; }
		pthread_mutex_unlock(&lb_lock);
	}
	(void)lb_once; (void)lb_pending; (void)lb_make;
	return lb_keys[slot];
}

/* LogicBridge: Darling links CoreFoundation with -init ___CFInitialize; zig's
 * linker has no -init, so the initializer runs as the first constructor. */
extern void __CFInitialize(void);
__attribute__((constructor(100))) static void lb_cf_initialize(void) { __CFInitialize(); }
