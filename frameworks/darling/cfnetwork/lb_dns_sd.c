// LogicBridge: DNS Service Discovery client API (dns_sd.h) for CFNetServices. There is no mDNSResponder to talk to:
// every operation that needs the daemon returns kDNSServiceErr_ServiceNotRunning, as libsystem_dnssd does when the
// daemon is down. TXT record helpers are plain data manipulation and are implemented.
#include <dns_sd.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#define NORUN kDNSServiceErr_ServiceNotRunning
DNSServiceErrorType DNSServiceBrowse(DNSServiceRef *s, DNSServiceFlags f, uint32_t i, const char *t, const char *d, DNSServiceBrowseReply cb, void *c) { if (s) *s = NULL; return NORUN; }
DNSServiceErrorType DNSServiceResolve(DNSServiceRef *s, DNSServiceFlags f, uint32_t i, const char *n, const char *t, const char *d, DNSServiceResolveReply cb, void *c) { if (s) *s = NULL; return NORUN; }
DNSServiceErrorType DNSServiceRegister(DNSServiceRef *s, DNSServiceFlags f, uint32_t i, const char *n, const char *t, const char *d, const char *h, uint16_t port, uint16_t tl, const void *tx, DNSServiceRegisterReply cb, void *c) { if (s) *s = NULL; return NORUN; }
DNSServiceErrorType DNSServiceQueryRecord(DNSServiceRef *s, DNSServiceFlags f, uint32_t i, const char *n, uint16_t rt, uint16_t rc, DNSServiceQueryRecordReply cb, void *c) { if (s) *s = NULL; return NORUN; }
DNSServiceErrorType DNSServiceEnumerateDomains(DNSServiceRef *s, DNSServiceFlags f, uint32_t i, DNSServiceDomainEnumReply cb, void *c) { if (s) *s = NULL; return NORUN; }
DNSServiceErrorType DNSServiceAddRecord(DNSServiceRef s, DNSRecordRef *r, DNSServiceFlags f, uint16_t rt, uint16_t rl, const void *rd, uint32_t ttl) { if (r) *r = NULL; return NORUN; }
DNSServiceErrorType DNSServiceUpdateRecord(DNSServiceRef s, DNSRecordRef r, DNSServiceFlags f, uint16_t rl, const void *rd, uint32_t ttl) { return NORUN; }
DNSServiceErrorType DNSServiceRemoveRecord(DNSServiceRef s, DNSRecordRef r, DNSServiceFlags f) { return NORUN; }
DNSServiceErrorType DNSServiceProcessResult(DNSServiceRef s) { return NORUN; }
dnssd_sock_t DNSServiceRefSockFD(DNSServiceRef s) { return -1; }
void DNSServiceRefDeallocate(DNSServiceRef s) {}
DNSServiceErrorType DNSServiceConstructFullName(char *const fullName, const char *service, const char *regtype, const char *domain)
{
    if (!fullName || !regtype || !domain) return kDNSServiceErr_BadParam;
    snprintf(fullName, kDNSServiceMaxDomainName, "%s%s%s%s%s%s", service ? service : "", service && *service ? "." : "",
             regtype, regtype[strlen(regtype) - 1] == '.' ? "" : ".", domain, domain[strlen(domain) - 1] == '.' ? "" : ".");
    return kDNSServiceErr_NoError;
}

typedef struct { uint8_t *buf; uint16_t len, cap; int owned; } LBTxt;
#define TX(r) ((LBTxt *)(r))
void TXTRecordCreate(TXTRecordRef *r, uint16_t n, void *buffer) { LBTxt *t = TX(r); t->buf = buffer; t->len = 0; t->cap = buffer ? n : 0; t->owned = 0; }
void TXTRecordDeallocate(TXTRecordRef *r) { LBTxt *t = TX(r); if (t->owned) free(t->buf); t->buf = NULL; }
DNSServiceErrorType TXTRecordSetValue(TXTRecordRef *r, const char *key, uint8_t vs, const void *value)
{
    LBTxt *t = TX(r); size_t kl = strlen(key), item = kl + (value ? 1 + vs : 0);
    if (kl == 0 || item > 255 || strchr(key, '=')) return kDNSServiceErr_Invalid;
    if ((size_t)t->len + 1 + item > t->cap) {
        size_t ncap = t->len + 1 + item + 64; uint8_t *nb = malloc(ncap); if (!nb) return kDNSServiceErr_NoMemory;
        if (t->len) memcpy(nb, t->buf, t->len);
        if (t->owned) free(t->buf);
        t->buf = nb; t->cap = (uint16_t)ncap; t->owned = 1;
    }
    uint8_t *p = t->buf + t->len; *p++ = (uint8_t)item; memcpy(p, key, kl); p += kl;
    if (value) { *p++ = '='; memcpy(p, value, vs); }
    t->len += 1 + item;
    return kDNSServiceErr_NoError;
}
uint16_t TXTRecordGetLength(const TXTRecordRef *r) { return TX(r)->len; }
const void *TXTRecordGetBytesPtr(const TXTRecordRef *r) { return TX(r)->buf; }
uint16_t TXTRecordGetCount(uint16_t len, const void *txt)
{ const uint8_t *p = txt, *e = p + len; uint16_t n = 0; while (p < e) { p += 1 + p[0]; n++; } return p > e ? 0 : n; }
DNSServiceErrorType TXTRecordGetItemAtIndex(uint16_t len, const void *txt, uint16_t idx, uint16_t keyBufLen, char *key, uint8_t *valueLen, const void **value)
{
    const uint8_t *p = txt, *e = p + len; uint16_t n = 0;
    while (p < e && n < idx) { p += 1 + p[0]; n++; }
    if (p >= e || p + 1 + p[0] > e) return kDNSServiceErr_Invalid;
    const uint8_t *item = p + 1, *end = item + p[0], *eq = memchr(item, '=', p[0]);
    size_t kl = eq ? (size_t)(eq - item) : p[0];
    if (kl >= keyBufLen) return kDNSServiceErr_NoMemory;
    memcpy(key, item, kl); key[kl] = 0;
    if (eq) { *value = eq + 1; *valueLen = (uint8_t)(end - eq - 1); } else { *value = NULL; *valueLen = 0; }
    return kDNSServiceErr_NoError;
}
