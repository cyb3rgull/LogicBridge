/* LogicBridge: Apple System Log is not available; CFLog falls back to stderr. */
#ifndef LB_ASL_H
#define LB_ASL_H
#include <stdio.h>
typedef void *aslclient; typedef void *aslmsg;
#define ASL_OPT_NO_DELAY 2
#define ASL_OPT_STDERR 1
#define ASL_TYPE_MSG 0
#define ASL_KEY_LEVEL "Level"
#define ASL_KEY_MSG "Message"
#define ASL_KEY_FACILITY "Facility"
#define ASL_KEY_SENDER "Sender"
#define ASL_LEVEL_EMERG 0
#define ASL_LEVEL_ALERT 1
#define ASL_LEVEL_CRIT 2
#define ASL_LEVEL_ERR 3
#define ASL_LEVEL_INFO 6
#define ASL_LEVEL_DEBUG 7
#define ASL_LEVEL_WARNING 4
#define ASL_LEVEL_NOTICE 5
static inline aslclient asl_open(const char *i, const char *f, unsigned o) { (void)i; (void)f; (void)o; return (aslclient)1; }
static inline void asl_close(aslclient c) { (void)c; }
static inline aslmsg asl_new(int t) { (void)t; return (aslmsg)1; }
static inline int asl_set(aslmsg m, const char *k, const char *v) { (void)m; (void)k; (void)v; return 0; }
static inline int asl_send(aslclient c, aslmsg m) { (void)c; (void)m; return 0; }
static inline void asl_free(aslmsg m) { (void)m; }
static inline int asl_add_log_file(aslclient c, int fd) { (void)c; (void)fd; return 0; }
#endif
