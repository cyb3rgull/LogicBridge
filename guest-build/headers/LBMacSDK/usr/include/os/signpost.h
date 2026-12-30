/* LogicBridge: os_signpost declarations the Swift `os` module needs (Apple's names). */
#ifndef __OS_SIGNPOST_H__
#define __OS_SIGNPOST_H__
#include <os/log.h>
typedef uint64_t os_signpost_id_t;
typedef uint8_t os_signpost_type_t __attribute__((swift_wrapper(struct)));
#define OS_SIGNPOST_EVENT          ((os_signpost_type_t)0x00)
#define OS_SIGNPOST_INTERVAL_BEGIN ((os_signpost_type_t)0x01)
#define OS_SIGNPOST_INTERVAL_END   ((os_signpost_type_t)0x02)
#define OS_SIGNPOST_ID_NULL      ((os_signpost_id_t)0)
#define OS_SIGNPOST_ID_INVALID   ((os_signpost_id_t)~0)
#define OS_SIGNPOST_ID_EXCLUSIVE ((os_signpost_id_t)0xEEEEB0B5B2B2EEEE)
#ifdef __cplusplus
extern "C" {
#endif
bool os_signpost_enabled(os_log_t log);
os_signpost_id_t os_signpost_id_generate(os_log_t log);
#ifdef __cplusplus
}
#endif
#endif
