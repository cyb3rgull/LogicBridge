/* LogicBridge: tzfile(5) header layout (public domain tzcode). */
#ifndef LB_TZFILE_H
#define LB_TZFILE_H
#define TZDIR "/usr/share/zoneinfo"
#define TZDEFAULT "/etc/localtime"
#define TZ_MAGIC "TZif"
struct tzhead {
	char tzh_magic[4]; char tzh_version[1]; char tzh_reserved[15];
	char tzh_ttisgmtcnt[4]; char tzh_ttisstdcnt[4]; char tzh_leapcnt[4];
	char tzh_timecnt[4]; char tzh_typecnt[4]; char tzh_charcnt[4];
};
#define TZ_MAX_TIMES 1200
#define TZ_MAX_TYPES 256
#define TZ_MAX_CHARS 50
#define TZ_MAX_LEAPS 50
#endif
