// LogicBridge: libcurl API surface used by darling-cfnetwork's NSURLSession, without a transport.
// Every transfer completes with CURLE_COULDNT_CONNECT, so NSURLSession tasks fail with a connection error
// (what an offline Mac reports) instead of pretending to load anything. To be replaced by a real transport.
#include <curl/curl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct lb_easy { void *priv; struct lb_multi *multi; int reported; struct lb_easy *next; };
struct lb_multi { struct lb_easy *head; struct lb_easy *msgq[64]; int nmsg; CURLMsg cur; };

CURLcode curl_global_init(long flags) { return CURLE_OK; }
CURL *curl_easy_init(void) { return calloc(1, sizeof(struct lb_easy)); }
void curl_easy_cleanup(CURL *h) { free(h); }
#undef curl_easy_setopt
CURLcode curl_easy_setopt(CURL *h, CURLoption opt, ...)
{
    struct lb_easy *e = h; va_list ap; va_start(ap, opt);
    if (e && opt == CURLOPT_PRIVATE) e->priv = va_arg(ap, void *);
    va_end(ap);
    return e ? CURLE_OK : CURLE_BAD_FUNCTION_ARGUMENT;
}
#undef curl_easy_getinfo
CURLcode curl_easy_getinfo(CURL *h, CURLINFO info, ...)
{
    struct lb_easy *e = h; va_list ap; va_start(ap, info); void *out = va_arg(ap, void *); va_end(ap);
    if (!e || !out) return CURLE_BAD_FUNCTION_ARGUMENT;
    switch (info & CURLINFO_TYPEMASK) {
    case CURLINFO_STRING: *(char **)out = (info == CURLINFO_PRIVATE) ? (char *)e->priv : NULL; break;
    case CURLINFO_LONG: *(long *)out = 0; break;
    case CURLINFO_DOUBLE: *(double *)out = 0; break;
    case CURLINFO_OFF_T: *(curl_off_t *)out = 0; break;
    case CURLINFO_SOCKET: *(curl_socket_t *)out = CURL_SOCKET_BAD; break;
    default: *(void **)out = NULL; break;
    }
    return CURLE_OK;
}
CURLcode curl_easy_pause(CURL *h, int bitmask) { return CURLE_OK; }
CURLcode curl_easy_send(CURL *h, const void *buf, size_t len, size_t *n) { if (n) *n = 0; return CURLE_COULDNT_CONNECT; }
CURLcode curl_easy_recv(CURL *h, void *buf, size_t len, size_t *n) { if (n) *n = 0; return CURLE_COULDNT_CONNECT; }
const char *curl_easy_strerror(CURLcode c) { return c == CURLE_OK ? "No error" : (c == CURLE_COULDNT_CONNECT ? "Couldn't connect to server (LogicBridge: no network transport)" : "curl error"); }

CURLM *curl_multi_init(void) { return calloc(1, sizeof(struct lb_multi)); }
CURLMcode curl_multi_cleanup(CURLM *m) { free(m); return CURLM_OK; }
CURLMcode curl_multi_add_handle(CURLM *mh, CURL *h)
{
    struct lb_multi *m = mh; struct lb_easy *e = h;
    if (!m || !e) return CURLM_BAD_HANDLE;
    e->multi = m; e->reported = 0; e->next = m->head; m->head = e;
    return CURLM_OK;
}
CURLMcode curl_multi_remove_handle(CURLM *mh, CURL *h)
{
    struct lb_multi *m = mh; if (!m) return CURLM_BAD_HANDLE;
    for (struct lb_easy **p = &m->head; *p; p = &(*p)->next) if (*p == h) { *p = (*p)->next; break; }
    for (int i = 0; i < m->nmsg; i++) if (m->msgq[i] == h) { memmove(&m->msgq[i], &m->msgq[i + 1], (m->nmsg - i - 1) * sizeof(m->msgq[0])); m->nmsg--; i--; }
    return CURLM_OK;
}
CURLMcode curl_multi_perform(CURLM *mh, int *running)
{
    struct lb_multi *m = mh; if (!m) return CURLM_BAD_HANDLE;
    for (struct lb_easy *e = m->head; e; e = e->next)
        if (!e->reported && m->nmsg < 64) { e->reported = 1; m->msgq[m->nmsg++] = e; }
    if (running) *running = 0;
    return CURLM_OK;
}
CURLMsg *curl_multi_info_read(CURLM *mh, int *left)
{
    struct lb_multi *m = mh; if (!m || m->nmsg == 0) { if (left) *left = 0; return NULL; }
    struct lb_easy *e = m->msgq[0];
    memmove(&m->msgq[0], &m->msgq[1], (m->nmsg - 1) * sizeof(m->msgq[0])); m->nmsg--;
    m->cur.msg = CURLMSG_DONE; m->cur.easy_handle = e; m->cur.data.result = CURLE_COULDNT_CONNECT;
    if (left) *left = m->nmsg;
    return &m->cur;
}
CURLMcode curl_multi_wait(CURLM *mh, struct curl_waitfd extra[], unsigned int n, int timeout_ms, int *numfds)
{
    struct lb_multi *m = mh; if (numfds) *numfds = 0;
    int pending = 0; if (m) for (struct lb_easy *e = m->head; e; e = e->next) if (!e->reported) pending = 1;
    if (!pending && timeout_ms > 0) usleep((timeout_ms > 100 ? 100 : timeout_ms) * 1000);
    return CURLM_OK;
}
struct curl_slist *curl_slist_append(struct curl_slist *list, const char *s)
{
    struct curl_slist *n = malloc(sizeof *n); if (!n) return NULL;
    n->data = strdup(s ? s : ""); n->next = NULL;
    if (!list) return n;
    struct curl_slist *t = list; while (t->next) t = t->next; t->next = n; return list;
}
void curl_slist_free_all(struct curl_slist *l) { while (l) { struct curl_slist *n = l->next; free(l->data); free(l); l = n; } }
