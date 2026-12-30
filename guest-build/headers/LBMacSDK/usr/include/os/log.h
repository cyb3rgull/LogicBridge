/* LogicBridge: the os_log API surface the Swift `os` module needs (names and types as in Apple's SDK; written here).
 * os_log_t objects are instances of the Objective-C class OS_os_log, implemented in libswiftos (lb_os_log.m);
 * logging itself goes to the host's _os_log_impl. */
#ifndef __OS_LOG_H__
#define __OS_LOG_H__
#include <stdint.h>
#include <stdbool.h>
#ifdef __OBJC__
#include <objc/NSObject.h>
__attribute__((swift_name("OSLog")))
@interface OS_os_log : NSObject
// LogicBridge internals used by the Swift overlay (subsystem/category, enabled flag).
- (void)lb_configureSubsystem:(const char *)subsystem category:(const char *)category __attribute__((swift_name("__lbConfigure(_:_:)")));
- (void)lb_disable __attribute__((swift_name("__lbDisable()")));
@property (readonly) BOOL lb_enabled __attribute__((swift_name("__lbEnabled")));
@end
typedef OS_os_log *os_log_t;
#else
typedef struct os_log_s *os_log_t;
#endif
typedef uint8_t os_log_type_t __attribute__((swift_wrapper(struct)));
#define OS_LOG_TYPE_DEFAULT ((os_log_type_t)0x00)
#define OS_LOG_TYPE_INFO    ((os_log_type_t)0x01)
#define OS_LOG_TYPE_DEBUG   ((os_log_type_t)0x02)
#define OS_LOG_TYPE_ERROR   ((os_log_type_t)0x10)
#define OS_LOG_TYPE_FAULT   ((os_log_type_t)0x11)
#ifdef __cplusplus
extern "C" {
#endif
os_log_t os_log_create(const char *subsystem, const char *category);
bool os_log_type_enabled(os_log_t oslog, os_log_type_t type);
void _os_log_impl(void *dso, os_log_t log, os_log_type_t type, const char *format, uint8_t *buf, uint32_t size);
#ifdef __cplusplus
}
#endif
#endif
