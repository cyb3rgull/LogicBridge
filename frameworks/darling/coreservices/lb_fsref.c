// LogicBridge: FSRef <-> path registry for Darling's CarbonCore FileManager (see file_handle.h).
#include <darling/emulation/linux_premigration/ext/file_handle.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define LB_FSREF_MAGIC 0x5246424cu /* 'LBFR' */
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static char** g_paths; static uint64_t g_count, g_cap;

static uint64_t intern(const char* path)
{
	pthread_mutex_lock(&g_lock);
	for (uint64_t i = 0; i < g_count; i++)
		if (strcmp(g_paths[i], path) == 0) { pthread_mutex_unlock(&g_lock); return i + 1; }
	if (g_count == g_cap) {
		uint64_t cap = g_cap ? g_cap * 2 : 256;
		char** grown = realloc(g_paths, cap * sizeof(char*));
		if (!grown) { pthread_mutex_unlock(&g_lock); return 0; }
		g_paths = grown; g_cap = cap;
	}
	char* copy = strdup(path);
	if (!copy) { pthread_mutex_unlock(&g_lock); return 0; }
	g_paths[g_count++] = copy;
	uint64_t id = g_count;
	pthread_mutex_unlock(&g_lock);
	return id;
}

int sys_name_to_handle(const char* path, RefData* ref, int follow)
{
	char resolved[PATH_MAX];
	struct stat st;
	if (!path || !ref) return EINVAL;
	if (follow) {
		if (!realpath(path, resolved)) return errno ? errno : ENOENT;
	} else {
		if (lstat(path, &st) != 0) return errno ? errno : ENOENT;
		if (strlen(path) >= sizeof(resolved)) return ENAMETOOLONG;
		strcpy(resolved, path);
	}
	if (stat(resolved, &st) != 0 && follow) return errno ? errno : ENOENT;
	uint64_t id = intern(resolved);
	if (!id) return ENOMEM;
	memset(ref, 0, sizeof(*ref));
	ref->magic = LB_FSREF_MAGIC; ref->id = id;
	return 0;
}

int sys_handle_to_name(const RefData* ref, char* name)
{
	if (!ref || !name || ref->magic != LB_FSREF_MAGIC || ref->id == 0) return EINVAL;
	pthread_mutex_lock(&g_lock);
	int rc = EINVAL;
	if (ref->id <= g_count) { strcpy(name, g_paths[ref->id - 1]); rc = 0; }
	pthread_mutex_unlock(&g_lock);
	return rc;
}
