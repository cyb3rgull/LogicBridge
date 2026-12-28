#pragma once
/* LogicBridge: prototypes of libmacho's section lookup (provided by the
   LogicBridge libSystem layer at run time). */
#include <stdint.h>
#include <mach-o/loader.h>
#ifdef __cplusplus
extern "C" {
#endif
extern uint8_t *getsegmentdata(const struct mach_header_64 *mhp, const char *segname, unsigned long *size);
extern uint8_t *getsectiondata(const struct mach_header_64 *mhp, const char *segname, const char *sectname, unsigned long *size);
extern char *getsectdatafromheader_64(const struct mach_header_64 *mhp, const char *segname, const char *sectname, uint64_t *size);
extern const struct section_64 *getsectbynamefromheader_64(const struct mach_header_64 *mhp, const char *segname, const char *sectname);
#ifdef __cplusplus
}
#endif

#include <mach-o/loader.h>
extern const struct segment_command_64 *getsegbyname(const char *segname);
