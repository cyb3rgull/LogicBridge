/*
 LogicBridge: /usr/lib/libcurl.4.dylib for the guest - the part of libcurl's easy and multi interface that Foundation's
 NSURLSession (darling-cfnetwork NSURLSessionCurl.m, NSCFURLSession.m) and other guest code use, on the host's WinHTTP
 transport (runtime/lb_net.hpp, lbnet_* functions).

 Semantics kept from libcurl:
 * Callbacks (header, write, progress) run in the thread that calls curl_multi_perform / curl_easy_perform.
 * Each header line goes to the header callback with its CRLF, the status line first and an empty line last.
 * A write callback answering CURL_WRITEFUNC_PAUSE pauses the transfer; the same data is delivered again once
   curl_easy_pause unpauses receiving. A transfer paused for receiving stops reading from the network (the host's
   queue for it fills up and its reader waits).
 * A progress callback answering non-zero aborts with CURLE_ABORTED_BY_CALLBACK.
 * curl_multi_wait waits for the transfers and for the caller's extra file descriptors (poll).
 Not supported: CURLOPT_CONNECT_ONLY with curl_easy_send/recv (raw connections; WebSocket tasks), which answer
 CURLE_UNSUPPORTED_PROTOCOL; upload callbacks (CURLOPT_READFUNCTION); FTP and other protocols.
*/
#include <curl/curl.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define EXPORT __attribute__((visibility("default")))

extern uint64_t lbnet_start_idle(const char *method, const char *url, const char *headers, const void *body, uint64_t length,
                                 uint32_t flags, uint32_t connect_ms, uint32_t total_ms, uint32_t idle_ms);
extern uint32_t lbnet_next(uint64_t id, void *buffer, uint64_t capacity, uint64_t *length, int64_t *code);
extern int lbnet_ready(uint64_t id);
extern void lbnet_wait(uint32_t ms);
extern long lbnet_verify_result(uint64_t id);
extern void lbnet_close(uint64_t id);

enum { kNone = 0, kHeaders = 1, kBody = 2, kDone = 3 };
enum { kFlagHead = 1, kFlagNoVerify = 2, kFlagDecompress = 4 };

typedef struct LBEasy {
    struct LBEasy *next;                 // in its multi handle
    struct LBMulti *multi;
    char *url, *customRequest, *acceptEncoding;
    const void *postFields;
    curl_off_t postSize;
    int post, nobody, verifyPeer, verifyHost, connectOnly, noProgress;
    long connectMs, timeoutMs, idleMs;   // idleMs: CURLOPT_LOW_SPEED_TIME, the longest silence
    struct curl_slist *headers;
    curl_write_callback writeFunction, headerFunction;
    void *writeData, *headerData;
    curl_xferinfo_callback xferFunction;
    void *xferData;
    void *privateData;
    char *errorBuffer;
    // the running transfer
    uint64_t transfer;
    int started, finished, pausedRecv, inHeaders;
    CURLcode result;
    long responseCode;
    curl_off_t contentLength, received;
    char *pending; size_t pendingLength, pendingOffset;   // a body block a paused write callback has not taken yet
    char *headerBuffer; size_t headerLength;               // header bytes not yet split into lines
    CURLMsg message;
    char *block;                         // receive buffer (kBlock bytes)
} LBEasy;

enum { kBlock = 64 * 1024 };

typedef struct LBMulti {
    LBEasy *easies;
    pthread_mutex_t lock;
} LBMulti;

static int trace(void) { static int on = -1; if (on < 0) on = getenv("LB_TRACE_NET") != NULL; return on; }

static void setError(LBEasy *e, const char *text) {
    if (e->errorBuffer != NULL) {
        strncpy(e->errorBuffer, text, CURL_ERROR_SIZE - 1);
        e->errorBuffer[CURL_ERROR_SIZE - 1] = 0;
    }
}

EXPORT CURLcode curl_global_init(long flags) { (void) flags; return CURLE_OK; }
EXPORT CURLcode curl_global_init_mem(long flags, curl_malloc_callback m, curl_free_callback f, curl_realloc_callback r, curl_strdup_callback s, curl_calloc_callback c) { (void) flags; return CURLE_OK; }
EXPORT void curl_global_cleanup(void) {}
EXPORT char *curl_version(void) { return (char *) "libcurl/8.7.1 (LogicBridge WinHTTP)"; }

EXPORT CURL *curl_easy_init(void) {
    LBEasy *e = calloc(1, sizeof *e);
    if (e == NULL) return NULL;
    e->verifyPeer = 1; e->verifyHost = 2; e->noProgress = 1;
    e->contentLength = -1; e->postSize = -1;
    return (CURL *) e;
}

static char *dup(const char *s) { return s ? strdup(s) : NULL; }

EXPORT CURLcode curl_easy_setopt(CURL *handle, CURLoption option, ...) {
    LBEasy *e = (LBEasy *) handle;
    if (e == NULL) return CURLE_BAD_FUNCTION_ARGUMENT;
    va_list ap;
    va_start(ap, option);
    CURLcode rc = CURLE_OK;
    switch ((int) option) {
    case CURLOPT_URL: free(e->url); e->url = dup(va_arg(ap, const char *)); break;
    case CURLOPT_PRIVATE: e->privateData = va_arg(ap, void *); break;
    case CURLOPT_ERRORBUFFER: e->errorBuffer = va_arg(ap, char *); if (e->errorBuffer) e->errorBuffer[0] = 0; break;
    case CURLOPT_WRITEFUNCTION: e->writeFunction = va_arg(ap, curl_write_callback); break;
    case CURLOPT_WRITEDATA: e->writeData = va_arg(ap, void *); break;
    case CURLOPT_HEADERFUNCTION: e->headerFunction = va_arg(ap, curl_write_callback); break;
    case CURLOPT_HEADERDATA: e->headerData = va_arg(ap, void *); break;
    case CURLOPT_XFERINFOFUNCTION: e->xferFunction = va_arg(ap, curl_xferinfo_callback); break;
    case CURLOPT_XFERINFODATA: e->xferData = va_arg(ap, void *); break;
    case CURLOPT_NOPROGRESS: e->noProgress = va_arg(ap, long) != 0; break;
    case CURLOPT_CUSTOMREQUEST: free(e->customRequest); e->customRequest = dup(va_arg(ap, const char *)); break;
    case CURLOPT_ACCEPT_ENCODING: free(e->acceptEncoding); e->acceptEncoding = dup(va_arg(ap, const char *)); break;
    case CURLOPT_POSTFIELDS: e->postFields = va_arg(ap, const void *); e->post = 1; e->nobody = 0; break;
    case CURLOPT_POSTFIELDSIZE: e->postSize = va_arg(ap, long); break;
    case CURLOPT_POSTFIELDSIZE_LARGE: e->postSize = va_arg(ap, curl_off_t); break;
    case CURLOPT_HTTPGET: if (va_arg(ap, long)) { e->post = 0; e->nobody = 0; e->postFields = NULL; } break;
    case CURLOPT_NOBODY: e->nobody = va_arg(ap, long) != 0; break;
    case CURLOPT_HTTPHEADER: e->headers = va_arg(ap, struct curl_slist *); break;
    case CURLOPT_SSL_VERIFYPEER: e->verifyPeer = va_arg(ap, long) != 0; break;
    case CURLOPT_SSL_VERIFYHOST: e->verifyHost = (int) va_arg(ap, long); break;
    case CURLOPT_CONNECT_ONLY: e->connectOnly = va_arg(ap, long) != 0; break;
    case CURLOPT_CONNECTTIMEOUT_MS: e->connectMs = va_arg(ap, long); break;
    case CURLOPT_CONNECTTIMEOUT: e->connectMs = va_arg(ap, long) * 1000; break;
    case CURLOPT_TIMEOUT_MS: e->timeoutMs = va_arg(ap, long); break;
    case CURLOPT_TIMEOUT: e->timeoutMs = va_arg(ap, long) * 1000; break;
    case CURLOPT_LOW_SPEED_TIME: e->idleMs = va_arg(ap, long) * 1000; break;
    // Accepted; the transport has its own handling (signals, protocols HTTP/HTTPS only, no redirects, HTTP version
    // negotiated by WinHTTP, proxy from the system settings) or the option has no effect here.
    case CURLOPT_NOSIGNAL: case CURLOPT_PROTOCOLS: case CURLOPT_FOLLOWLOCATION: case CURLOPT_SUPPRESS_CONNECT_HEADERS:
    case CURLOPT_HTTP_VERSION: case CURLOPT_HTTPPROXYTUNNEL: case CURLOPT_LOW_SPEED_LIMIT:
    case CURLOPT_VERBOSE: case CURLOPT_FAILONERROR: case CURLOPT_MAXREDIRS: case CURLOPT_TCP_KEEPALIVE:
        (void) va_arg(ap, long); break;
    case CURLOPT_MAX_RECV_SPEED_LARGE: case CURLOPT_MAX_SEND_SPEED_LARGE:
        (void) va_arg(ap, curl_off_t); break;
    case CURLOPT_USERAGENT: case CURLOPT_PROTOCOLS_STR: case CURLOPT_CAINFO: case CURLOPT_CAPATH:
        (void) va_arg(ap, const char *); break;
    default:
        rc = CURLE_UNKNOWN_OPTION;
        break;
    }
    va_end(ap);
    return rc;
}

EXPORT CURLcode curl_easy_getinfo(CURL *handle, CURLINFO info, ...) {
    LBEasy *e = (LBEasy *) handle;
    if (e == NULL) return CURLE_BAD_FUNCTION_ARGUMENT;
    va_list ap;
    va_start(ap, info);
    CURLcode rc = CURLE_OK;
    switch ((int) info) {
    case CURLINFO_PRIVATE: *va_arg(ap, void **) = e->privateData; break;
    case CURLINFO_RESPONSE_CODE: *va_arg(ap, long *) = e->responseCode; break;
    case CURLINFO_SSL_VERIFYRESULT: *va_arg(ap, long *) = e->transfer ? lbnet_verify_result(e->transfer) : 0; break;
    case CURLINFO_CONTENT_LENGTH_DOWNLOAD_T: *va_arg(ap, curl_off_t *) = e->contentLength; break;
    case CURLINFO_SIZE_DOWNLOAD_T: *va_arg(ap, curl_off_t *) = e->received; break;
    case CURLINFO_EFFECTIVE_URL: *va_arg(ap, char **) = e->url; break;
    case CURLINFO_ACTIVESOCKET: *va_arg(ap, curl_socket_t *) = CURL_SOCKET_BAD; rc = CURLE_UNSUPPORTED_PROTOCOL; break;
    default: rc = CURLE_UNKNOWN_OPTION; break;
    }
    va_end(ap);
    return rc;
}

EXPORT const char *curl_easy_strerror(CURLcode code) {
    switch (code) {
    case CURLE_OK: return "No error";
    case CURLE_UNSUPPORTED_PROTOCOL: return "Unsupported protocol";
    case CURLE_URL_MALFORMAT: return "URL using bad/illegal format or missing URL";
    case CURLE_COULDNT_RESOLVE_HOST: return "Could not resolve hostname";
    case CURLE_COULDNT_CONNECT: return "Could not connect to server";
    case CURLE_WEIRD_SERVER_REPLY: return "Weird server reply";
    case CURLE_PARTIAL_FILE: return "Transferred a partial file";
    case CURLE_WRITE_ERROR: return "Failed writing received data to disk/application";
    case CURLE_OPERATION_TIMEDOUT: return "Timeout was reached";
    case CURLE_ABORTED_BY_CALLBACK: return "Operation was aborted by an application callback";
    case CURLE_PEER_FAILED_VERIFICATION: return "SSL peer certificate or SSH remote key was not OK";
    case CURLE_RECV_ERROR: return "Failure when receiving data from the peer";
    case CURLE_OUT_OF_MEMORY: return "Out of memory";
    default: return "Error";
    }
}
EXPORT const char *curl_multi_strerror(CURLMcode code) { return code == CURLM_OK ? "No error" : "Error"; }

EXPORT struct curl_slist *curl_slist_append(struct curl_slist *list, const char *string) {
    struct curl_slist *item = malloc(sizeof *item);
    if (item == NULL) return NULL;
    item->data = strdup(string ? string : "");
    item->next = NULL;
    if (list == NULL) return item;
    struct curl_slist *last = list;
    while (last->next) last = last->next;
    last->next = item;
    return list;
}
EXPORT void curl_slist_free_all(struct curl_slist *list) {
    while (list) { struct curl_slist *next = list->next; free(list->data); free(list); list = next; }
}

static void endTransfer(LBEasy *e) {
    if (e->transfer) { lbnet_close(e->transfer); e->transfer = 0; }
    free(e->pending); e->pending = NULL; e->pendingLength = e->pendingOffset = 0;
    free(e->headerBuffer); e->headerBuffer = NULL; e->headerLength = 0;
}

static CURLcode startTransfer(LBEasy *e) {
    e->started = 1; e->finished = 0; e->result = CURLE_OK; e->responseCode = 0; e->received = 0; e->contentLength = -1;
    e->pausedRecv = 0; e->inHeaders = 1;
    if (e->connectOnly) { setError(e, "raw connections (CURLOPT_CONNECT_ONLY) are not supported"); return CURLE_UNSUPPORTED_PROTOCOL; }
    if (e->url == NULL) { setError(e, "no URL set"); return CURLE_URL_MALFORMAT; }
    if (strncasecmp(e->url, "http://", 7) != 0 && strncasecmp(e->url, "https://", 8) != 0) {
        setError(e, "only http and https are supported"); return CURLE_UNSUPPORTED_PROTOCOL;
    }
    // request headers: CRLF-separated; "Name:" alone removes a header in curl, which WinHTTP cannot do for its own
    // headers, so such lines are left out; "Name;" sends the header empty.
    size_t size = 1;
    for (struct curl_slist *h = e->headers; h; h = h->next) size += strlen(h->data) + 3;
    char *headers = calloc(size, 1);
    if (headers == NULL) return CURLE_OUT_OF_MEMORY;
    for (struct curl_slist *h = e->headers; h; h = h->next) {
        size_t n = strlen(h->data);
        if (n == 0) continue;
        if (h->data[n - 1] == ':') continue;
        if (h->data[n - 1] == ';') { strncat(headers, h->data, n - 1); strcat(headers, ":\r\n"); continue; }
        strcat(headers, h->data); strcat(headers, "\r\n");
    }
    const char *method = e->customRequest ? e->customRequest : (e->nobody ? "HEAD" : (e->post ? "POST" : "GET"));
    uint32_t flags = (e->nobody ? kFlagHead : 0) | (!e->verifyPeer ? kFlagNoVerify : 0) |
                     (e->acceptEncoding != NULL ? kFlagDecompress : 0);
    curl_off_t length = !e->post ? 0 : e->postSize >= 0 ? e->postSize
                        : (e->postFields ? (curl_off_t) strlen((const char *) e->postFields) : 0);
    e->transfer = lbnet_start_idle(method, e->url, headers, e->post ? e->postFields : NULL, (uint64_t) length, flags,
                              (uint32_t) e->connectMs, (uint32_t) (e->timeoutMs > 0xffffffffL ? 0xffffffffL : e->timeoutMs),
                              (uint32_t) (e->idleMs > 0xffffffffL ? 0xffffffffL : e->idleMs));
    free(headers);
    if (e->transfer == 0) return CURLE_OUT_OF_MEMORY;
    return CURLE_OK;
}

// Hands header bytes to the header callback, one complete line at a time.
static CURLcode deliverHeaders(LBEasy *e, const char *data, size_t length) {
    char *buffer = realloc(e->headerBuffer, e->headerLength + length);
    if (buffer == NULL) return CURLE_OUT_OF_MEMORY;
    memcpy(buffer + e->headerLength, data, length);
    e->headerBuffer = buffer; e->headerLength += length;
    size_t start = 0;
    for (size_t i = 0; i + 1 < e->headerLength; i++) {
        if (buffer[i] != '\r' || buffer[i + 1] != '\n') continue;
        size_t lineLength = i + 2 - start;
        char *line = buffer + start;
        if (strncmp(line, "HTTP/", 5) == 0) {
            const char *space = memchr(line, ' ', lineLength);
            if (space) e->responseCode = strtol(space + 1, NULL, 10);
        } else if (lineLength > 15 && strncasecmp(line, "Content-Length:", 15) == 0) {
            e->contentLength = strtoll(line + 15, NULL, 10);
        }
        if (trace()) fprintf(stderr, "LB_CURL header %.*s", (int) lineLength, line);
        if (e->headerFunction) {
            size_t taken = e->headerFunction(line, 1, lineLength, e->headerData);
            if (taken != lineLength) { setError(e, "header callback failed"); return CURLE_WRITE_ERROR; }
        }
        if (lineLength == 2) e->inHeaders = 0;
        start = i + 2;
        i++;
    }
    memmove(buffer, buffer + start, e->headerLength - start);
    e->headerLength -= start;
    return CURLE_OK;
}

static int progress(LBEasy *e) {
    if (e->noProgress || e->xferFunction == NULL) return 0;
    return e->xferFunction(e->xferData, e->contentLength > 0 ? e->contentLength : 0, e->received, 0, 0);
}

// Hands the pending body block to the write callback. 1: taken; 0: the callback paused the transfer; -1: failed.
static int deliverPending(LBEasy *e) {
    size_t length = e->pendingLength - e->pendingOffset;
    if (length == 0) return 1;
    size_t taken = e->writeFunction ? e->writeFunction(e->pending + e->pendingOffset, 1, length, e->writeData)
                                    : fwrite(e->pending + e->pendingOffset, 1, length, e->writeData ? e->writeData : stdout);
    if (taken == CURL_WRITEFUNC_PAUSE) { e->pausedRecv = 1; return 0; }
    if (taken != length) { e->result = CURLE_WRITE_ERROR; setError(e, "write callback failed"); return -1; }
    e->received += (curl_off_t) length;
    e->pendingLength = e->pendingOffset = 0;
    if (progress(e) != 0) { e->result = CURLE_ABORTED_BY_CALLBACK; setError(e, "aborted by the progress callback"); return -1; }
    return 1;
}

static void finish(LBEasy *e, CURLcode code) {
    if (trace()) fprintf(stderr, "LB_CURL finish %p code=%d response=%ld received=%lld\n", (void *) e, (int) code, e->responseCode, (long long) e->received);
    e->finished = 1;
    e->result = code;
    if (code != CURLE_OK && e->errorBuffer && e->errorBuffer[0] == 0) setError(e, curl_easy_strerror(code));
    e->message.msg = CURLMSG_DONE;
    e->message.easy_handle = (CURL *) e;
    e->message.data.result = code;
    endTransfer(e);
}

// Moves a transfer on: takes its queued events and runs the callbacks. Answers whether it did anything.
static int step(LBEasy *e) {
    if (!e->started) {
        CURLcode rc = startTransfer(e);
        if (rc != CURLE_OK) { finish(e, rc); return 1; }
    }
    if (e->finished || e->pausedRecv) return 0;
    int did = 0;
    if (e->block == NULL && (e->block = malloc(kBlock)) == NULL) { finish(e, CURLE_OUT_OF_MEMORY); return 1; }
    char *block = e->block;
    for (int round = 0; round < 64; round++) {
        if (e->pendingLength > e->pendingOffset) {
            int r = deliverPending(e);
            if (r < 0) { finish(e, e->result); return 1; }
            if (r == 0) return did;
            did = 1;
        }
        uint64_t length = 0; int64_t code = 0;
        uint32_t kind = lbnet_next(e->transfer, block, kBlock, &length, &code);
        if (kind == kNone) break;
        did = 1;
        if (kind == kHeaders) {
            CURLcode rc = deliverHeaders(e, block, (size_t) length);
            if (rc != CURLE_OK) { finish(e, rc); return 1; }
        } else if (kind == kBody) {
            char *copy = realloc(e->pending, (size_t) length);
            if (copy == NULL) { finish(e, CURLE_OUT_OF_MEMORY); return 1; }
            memcpy(copy, block, (size_t) length);
            e->pending = copy; e->pendingLength = (size_t) length; e->pendingOffset = 0;
        } else if (kind == kDone) {
            if (code == 0 && progress(e) != 0) code = CURLE_ABORTED_BY_CALLBACK;
            finish(e, (CURLcode) code);
            return 1;
        }
    }
    return did;
}

EXPORT CURLcode curl_easy_pause(CURL *handle, int bitmask) {
    LBEasy *e = (LBEasy *) handle;
    if (e == NULL) return CURLE_BAD_FUNCTION_ARGUMENT;
    e->pausedRecv = (bitmask & CURLPAUSE_RECV) != 0;
    return CURLE_OK;
}

EXPORT void curl_easy_reset(CURL *handle) {
    LBEasy *e = (LBEasy *) handle;
    if (e == NULL) return;
    endTransfer(e);
    free(e->url); free(e->customRequest); free(e->acceptEncoding); free(e->block);
    LBEasy *next = e->next; struct LBMulti *multi = e->multi;
    memset(e, 0, sizeof *e);
    e->next = next; e->multi = multi;
    e->verifyPeer = 1; e->verifyHost = 2; e->noProgress = 1; e->contentLength = -1; e->postSize = -1;
}

EXPORT void curl_easy_cleanup(CURL *handle) {
    LBEasy *e = (LBEasy *) handle;
    if (e == NULL) return;
    endTransfer(e);
    free(e->url); free(e->customRequest); free(e->acceptEncoding); free(e->block);
    free(e);
}

EXPORT CURLcode curl_easy_perform(CURL *handle) {
    LBEasy *e = (LBEasy *) handle;
    if (e == NULL) return CURLE_BAD_FUNCTION_ARGUMENT;
    e->started = 0; e->finished = 0;
    while (!e->finished) {
        if (!step(e)) lbnet_wait(50);
    }
    return e->result;
}

EXPORT CURLcode curl_easy_send(CURL *handle, const void *buffer, size_t length, size_t *sent) {
    if (sent) *sent = 0;
    return CURLE_UNSUPPORTED_PROTOCOL;
}
EXPORT CURLcode curl_easy_recv(CURL *handle, void *buffer, size_t length, size_t *received) {
    if (received) *received = 0;
    return CURLE_UNSUPPORTED_PROTOCOL;
}

EXPORT CURLM *curl_multi_init(void) {
    LBMulti *m = calloc(1, sizeof *m);
    if (m) pthread_mutex_init(&m->lock, NULL);
    return (CURLM *) m;
}

EXPORT CURLMcode curl_multi_add_handle(CURLM *multi, CURL *handle) {
    LBMulti *m = (LBMulti *) multi; LBEasy *e = (LBEasy *) handle;
    if (m == NULL || e == NULL) return CURLM_BAD_HANDLE;
    if (e->multi != NULL) return CURLM_ADDED_ALREADY;
    e->multi = m; e->started = 0; e->finished = 0; e->message.msg = CURLMSG_NONE;
    e->next = m->easies; m->easies = e;
    return CURLM_OK;
}

EXPORT CURLMcode curl_multi_remove_handle(CURLM *multi, CURL *handle) {
    LBMulti *m = (LBMulti *) multi; LBEasy *e = (LBEasy *) handle;
    if (m == NULL || e == NULL) return CURLM_BAD_HANDLE;
    for (LBEasy **p = &m->easies; *p; p = &(*p)->next) {
        if (*p == e) { *p = e->next; break; }
    }
    endTransfer(e);
    e->multi = NULL; e->next = NULL; e->started = 0; e->message.msg = CURLMSG_NONE;
    return CURLM_OK;
}

EXPORT CURLMcode curl_multi_perform(CURLM *multi, int *running) {
    LBMulti *m = (LBMulti *) multi;
    if (m == NULL) return CURLM_BAD_HANDLE;
    if (trace()) fprintf(stderr, "LB_CURL perform\n");
    int count = 0;
    for (LBEasy *e = m->easies; e; e = e->next) {
        step(e);
        if (!e->finished) count++;
    }
    if (running) *running = count;
    return CURLM_OK;
}

EXPORT CURLMsg *curl_multi_info_read(CURLM *multi, int *queued) {
    LBMulti *m = (LBMulti *) multi;
    if (queued) *queued = 0;
    if (m == NULL) return NULL;
    // A message is read once; the caller gets a copy that stays valid until its next call (as curl's does until the
    // handle is removed).
    static __thread CURLMsg copy;
    LBEasy *found = NULL;
    for (LBEasy *e = m->easies; e; e = e->next) {
        if (e->message.msg != CURLMSG_DONE) continue;
        if (found == NULL) found = e;
        else if (queued) (*queued)++;
    }
    if (found == NULL) return NULL;
    if (trace()) fprintf(stderr, "LB_CURL info_read %p\n", (void *) found);
    copy = found->message;
    found->message.msg = CURLMSG_NONE;
    return &copy;
}

// Whether a transfer can move on without waiting.
static int anyReady(LBMulti *m) {
    for (LBEasy *e = m->easies; e; e = e->next) {
        if (!e->started) return 1;
        if (e->finished || e->pausedRecv) continue;
        if (e->pendingLength > e->pendingOffset) return 1;
        if (e->transfer && lbnet_ready(e->transfer)) return 1;
    }
    return 0;
}

EXPORT CURLMcode curl_multi_wait(CURLM *multi, struct curl_waitfd extra[], unsigned int count, int timeoutMs, int *numfds) {
    LBMulti *m = (LBMulti *) multi;
    if (m == NULL) return CURLM_BAD_HANDLE;
    if (numfds) *numfds = 0;
    struct pollfd fds[64];
    unsigned int n = count < 64 ? count : 64;
    for (unsigned int i = 0; i < n; i++) {
        fds[i].fd = extra[i].fd;
        fds[i].events = (short) ((extra[i].events & CURL_WAIT_POLLIN ? POLLIN : 0) | (extra[i].events & CURL_WAIT_POLLPRI ? POLLPRI : 0) |
                                 (extra[i].events & CURL_WAIT_POLLOUT ? POLLOUT : 0));
        fds[i].revents = 0;
        extra[i].revents = 0;
    }
    // The transfers wake the host's event; the extra descriptors are polled between waits.
    int waited = 0;
    if (trace()) fprintf(stderr, "LB_CURL wait %d extra=%u\n", timeoutMs, count);
    for (;;) {
        if (anyReady(m)) { if (numfds) (*numfds)++; return CURLM_OK; }
        if (n > 0) {
            int r = poll(fds, n, 0);
            if (trace() && r != 0) fprintf(stderr, "LB_CURL poll %d\n", r);
            if (r > 0) {
                for (unsigned int i = 0; i < n; i++)
                    extra[i].revents = (short) ((fds[i].revents & POLLIN ? CURL_WAIT_POLLIN : 0) | (fds[i].revents & POLLPRI ? CURL_WAIT_POLLPRI : 0) |
                                                (fds[i].revents & POLLOUT ? CURL_WAIT_POLLOUT : 0));
                if (numfds) *numfds += r;
                return CURLM_OK;
            }
        }
        if (waited >= timeoutMs) return CURLM_OK;
        int slice = timeoutMs - waited < 5 ? timeoutMs - waited : 5;
        lbnet_wait((uint32_t) slice);
        waited += slice;
    }
}

EXPORT CURLMcode curl_multi_poll(CURLM *multi, struct curl_waitfd extra[], unsigned int count, int timeoutMs, int *numfds) {
    return curl_multi_wait(multi, extra, count, timeoutMs, numfds);
}

EXPORT CURLMcode curl_multi_cleanup(CURLM *multi) {
    LBMulti *m = (LBMulti *) multi;
    if (m == NULL) return CURLM_BAD_HANDLE;
    while (m->easies) curl_multi_remove_handle(multi, (CURL *) m->easies);
    pthread_mutex_destroy(&m->lock);
    free(m);
    return CURLM_OK;
}
