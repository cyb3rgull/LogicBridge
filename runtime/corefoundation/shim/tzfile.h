/* LogicBridge: Darwin <tzfile.h> (public-domain tz code layout). */
#pragma once
#define TZDIR "/usr/share/zoneinfo"
#define TZDEFAULT "/etc/localtime"
#define TZ_MAGIC "TZif"
struct tzhead {
	char tzh_magic[4];
	char tzh_version[1];
	char tzh_reserved[15];
	char tzh_ttisgmtcnt[4];
	char tzh_ttisstdcnt[4];
	char tzh_leapcnt[4];
	char tzh_timecnt[4];
	char tzh_typecnt[4];
	char tzh_charcnt[4];
};
