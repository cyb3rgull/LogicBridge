/* LogicBridge: stand-in for Darling's Linux file-handle helpers (name_to_handle_at/open_by_handle_at), which
 * CarbonCore uses to encode an FSRef. Here an FSRef carries a magic and the id of an interned absolute path
 * (lb_fsref.c); the reference stays valid for the life of the process, as FSRefs do. */
#ifndef LB_FILE_HANDLE_H
#define LB_FILE_HANDLE_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct RefData {
	uint32_t magic;      /* 'LBFR' */
	uint32_t mount_id;   /* kept for source compatibility (fseventsd.m); always 0 */
	uint64_t id;         /* index into the path table, 1-based */
	uint8_t reserved[64];
} RefData;
int sys_name_to_handle(const char* path, RefData* ref, int follow);
int sys_handle_to_name(const RefData* ref, char* name);
#ifdef __cplusplus
}
#endif
#endif
