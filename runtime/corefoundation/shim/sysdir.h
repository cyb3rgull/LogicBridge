/* LogicBridge: Darwin <sysdir.h> declarations (implemented by the libSystem layer). */
#pragma once
#include <stdint.h>
typedef unsigned int sysdir_search_path_enumeration_state;
typedef unsigned long sysdir_search_path_directory_t;
typedef unsigned long sysdir_search_path_domain_mask_t;
#define PATH_MAX_SYSDIR 1024
sysdir_search_path_enumeration_state sysdir_start_search_path_enumeration(sysdir_search_path_directory_t dir, sysdir_search_path_domain_mask_t domainMask);
sysdir_search_path_enumeration_state sysdir_get_next_search_path_enumeration(sysdir_search_path_enumeration_state state, char *path);
