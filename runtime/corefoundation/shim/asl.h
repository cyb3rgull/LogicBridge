/* LogicBridge: Apple System Log is not available; CFLog falls back to stderr. */
#pragma once
typedef struct __lb_aslclient *aslclient;
typedef struct __lb_aslmsg *aslmsg;
#define ASL_OPT_NO_DELAY 0x00000002
#define ASL_TYPE_MSG 0
#define ASL_KEY_LEVEL "Level"
#define ASL_KEY_MSG "Message"
static inline aslclient asl_open(const char *i, const char *f, unsigned o) { (void)i; (void)f; (void)o; return 0; }
static inline aslmsg asl_new(unsigned t) { (void)t; return 0; }
static inline int asl_set(aslmsg m, const char *k, const char *v) { (void)m; (void)k; (void)v; return 0; }
static inline int asl_send(aslclient c, aslmsg m) { (void)c; (void)m; return 0; }
static inline void asl_free(aslmsg m) { (void)m; }
static inline void asl_close(aslclient c) { (void)c; }
#define ASL_LEVEL_EMERG 0
#define ASL_LEVEL_ALERT 1
#define ASL_LEVEL_CRIT 2
#define ASL_LEVEL_ERR 3
#define ASL_LEVEL_WARNING 4
#define ASL_LEVEL_NOTICE 5
#define ASL_LEVEL_INFO 6
#define ASL_LEVEL_DEBUG 7
