/* LogicBridge: Darwin's direct TSD slots, mapped onto ordinary pthread keys. */
#ifndef LB_TSD_PRIVATE_H
#define LB_TSD_PRIVATE_H
#include <pthread.h>
#define __PTK_FRAMEWORK_OBJC_KEY5 45
#define __PTK_FRAMEWORK_COREFOUNDATION_KEY1 61
#define __PTK_FRAMEWORK_COREFOUNDATION_KEY2 62
#define __PTK_FRAMEWORK_COREFOUNDATION_KEY3 63
#define __PTK_FRAMEWORK_COREFOUNDATION_KEY4 64
#define __PTK_FRAMEWORK_COREFOUNDATION_KEY5 65
#define __PTK_FRAMEWORK_FOUNDATION_KEY1 70
#define __PTK_FRAMEWORK_FOUNDATION_KEY2 71
#define __PTK_FRAMEWORK_FOUNDATION_KEY3 72
#define __PTK_FRAMEWORK_FOUNDATION_KEY4 73
#define __PTK_FRAMEWORK_FOUNDATION_KEY5 74
pthread_key_t lb_tsd_direct_key(unsigned long slot);
static inline void *_pthread_getspecific_direct(unsigned long slot) { return pthread_getspecific(lb_tsd_direct_key(slot)); }
static inline int _pthread_setspecific_direct(unsigned long slot, const void *v) { return pthread_setspecific(lb_tsd_direct_key(slot), v); }
static inline int pthread_key_init_np(int slot, void (*dtor)(void *)) { (void)slot; (void)dtor; return 0; }
#endif
