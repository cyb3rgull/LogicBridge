/* LogicBridge: the os_log C macros (os_log, os_log_info/debug/error/fault, os_log_with_type) for building
 * darling-foundation against the project SDK, whose <os/log.h> only declares what the Swift os module needs.
 * Same expansion as Apple's header: format the arguments with the compiler builtin, hand them to _os_log_impl. */
#include <os/log.h>
#ifndef os_log_with_type
extern void *__dso_handle;
#define os_log_with_type(log, type, format, ...) __extension__({ \
    os_log_t _lb_log = (log); os_log_type_t _lb_type = (type); \
    if (os_log_type_enabled(_lb_log, _lb_type)) { \
        __attribute__((uninitialized, aligned(16))) uint8_t _lb_buf[__builtin_os_log_format_buffer_size(format, ##__VA_ARGS__)]; \
        _os_log_impl(&__dso_handle, _lb_log, _lb_type, format, (uint8_t *) __builtin_os_log_format(_lb_buf, format, ##__VA_ARGS__), \
                     (uint32_t) sizeof(_lb_buf)); \
    } })
#define os_log(log, format, ...)       os_log_with_type(log, OS_LOG_TYPE_DEFAULT, format, ##__VA_ARGS__)
#define os_log_info(log, format, ...)  os_log_with_type(log, OS_LOG_TYPE_INFO, format, ##__VA_ARGS__)
#define os_log_debug(log, format, ...) os_log_with_type(log, OS_LOG_TYPE_DEBUG, format, ##__VA_ARGS__)
#define os_log_error(log, format, ...) os_log_with_type(log, OS_LOG_TYPE_ERROR, format, ##__VA_ARGS__)
#define os_log_fault(log, format, ...) os_log_with_type(log, OS_LOG_TYPE_FAULT, format, ##__VA_ARGS__)
#endif
