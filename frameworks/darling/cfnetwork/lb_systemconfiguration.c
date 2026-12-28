// LogicBridge: SystemConfiguration.framework for the guest (API subset used by CFNetwork and Logic Pro).
// There is no configd: the dynamic store is empty (no proxies, no DNS entries), key-construction functions work,
// and reachability is the host's: Windows' network connectivity hint (host export lbnet_connectivity, the same
// source as the Network framework's NWPathMonitor). A scheduled target's callback runs when the flags change
// (Windows is asked every 3 s while a target is scheduled).
#include <SystemConfiguration/SystemConfiguration.h>
#include <CoreFoundation/CFRuntime.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <dispatch/dispatch.h>
#define EXPORT __attribute__((visibility("default")))
#define K(n, v) EXPORT const CFStringRef n = CFSTR(v);
K(kSCDynamicStoreDomainState, "State:") K(kSCDynamicStoreDomainSetup, "Setup:") K(kSCCompAnyRegex, "[^/]+")
K(kSCCompNetwork, "Network") K(kSCCompGlobal, "Global")
K(kSCEntNetDNS, "DNS") K(kSCEntNetIPv4, "IPv4") K(kSCEntNetIPv6, "IPv6") K(kSCEntNetProxies, "Proxies") K(kSCEntNetPPP, "PPP") K(kSCEntNetInterface, "Interface")
K(kSCPropNetProxiesHTTPEnable, "HTTPEnable") K(kSCPropNetProxiesHTTPProxy, "HTTPProxy") K(kSCPropNetProxiesHTTPPort, "HTTPPort")
K(kSCPropNetProxiesHTTPSEnable, "HTTPSEnable") K(kSCPropNetProxiesHTTPSProxy, "HTTPSProxy") K(kSCPropNetProxiesHTTPSPort, "HTTPSPort")
K(kSCPropNetProxiesFTPEnable, "FTPEnable") K(kSCPropNetProxiesFTPProxy, "FTPProxy") K(kSCPropNetProxiesFTPPort, "FTPPort") K(kSCPropNetProxiesFTPPassive, "FTPPassive")
K(kSCPropNetProxiesSOCKSEnable, "SOCKSEnable") K(kSCPropNetProxiesSOCKSProxy, "SOCKSProxy") K(kSCPropNetProxiesSOCKSPort, "SOCKSPort")
K(kSCPropNetProxiesExceptionsList, "ExceptionsList") K(kSCPropNetProxiesExcludeSimpleHostnames, "ExcludeSimpleHostnames")
K(kSCPropNetProxiesProxyAutoConfigEnable, "ProxyAutoConfigEnable") K(kSCPropNetProxiesProxyAutoConfigURLString, "ProxyAutoConfigURLString")
K(kSCPropNetProxiesProxyAutoConfigJavaScript, "ProxyAutoConfigJavaScript") K(kSCPropNetProxiesProxyAutoDiscoveryEnable, "ProxyAutoDiscoveryEnable")
K(kSCPropNetProxiesGopherEnable, "GopherEnable") K(kSCPropNetProxiesGopherProxy, "GopherProxy") K(kSCPropNetProxiesGopherPort, "GopherPort")
K(kSCPropNetProxiesRTSPEnable, "RTSPEnable") K(kSCPropNetProxiesRTSPProxy, "RTSPProxy") K(kSCPropNetProxiesRTSPPort, "RTSPPort")
K(kSCPropNetDNSServerAddresses, "ServerAddresses") K(kSCPropNetDNSDomainName, "DomainName") K(kSCPropNetDNSSearchDomains, "SearchDomains")

typedef struct { CFRuntimeBase base; void *callout; void *info; } LBSCObject;
static CFTypeID lb_type(const char *name, CFTypeID *slot)
{
    if (*slot == 0) {
        CFRuntimeClass *cls = calloc(1, sizeof *cls); cls->className = name;
        *slot = _CFRuntimeRegisterClass(cls);
    }
    return *slot;
}
static CFTypeID g_store, g_reach, g_conn;
static void *lb_make(CFAllocatorRef a, CFTypeID t)
{
    LBSCObject *o = (LBSCObject *)_CFRuntimeCreateInstance(a, t, sizeof(LBSCObject) - sizeof(CFRuntimeBase), NULL);
    if (o) { o->callout = NULL; o->info = NULL; }
    return o;
}
EXPORT CFTypeID SCDynamicStoreGetTypeID(void) { return lb_type("SCDynamicStore", &g_store); }
EXPORT CFTypeID SCNetworkReachabilityGetTypeID(void) { return lb_type("SCNetworkReachability", &g_reach); }
EXPORT CFTypeID SCNetworkConnectionGetTypeID(void) { return lb_type("SCNetworkConnection", &g_conn); }

EXPORT SCDynamicStoreRef SCDynamicStoreCreate(CFAllocatorRef a, CFStringRef name, SCDynamicStoreCallBack cb, SCDynamicStoreContext *ctx)
{ return lb_make(a, SCDynamicStoreGetTypeID()); }
EXPORT CFPropertyListRef SCDynamicStoreCopyValue(SCDynamicStoreRef s, CFStringRef key) { return NULL; }
EXPORT CFDictionaryRef SCDynamicStoreCopyMultiple(SCDynamicStoreRef s, CFArrayRef keys, CFArrayRef patterns)
{ return CFDictionaryCreate(kCFAllocatorDefault, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); }
EXPORT CFArrayRef SCDynamicStoreCopyKeyList(SCDynamicStoreRef s, CFStringRef pattern) { return CFArrayCreate(kCFAllocatorDefault, NULL, 0, &kCFTypeArrayCallBacks); }
EXPORT Boolean SCDynamicStoreSetNotificationKeys(SCDynamicStoreRef s, CFArrayRef keys, CFArrayRef patterns) { return true; }
EXPORT CFRunLoopSourceRef SCDynamicStoreCreateRunLoopSource(CFAllocatorRef a, SCDynamicStoreRef s, CFIndex order)
{ CFRunLoopSourceContext c = {0}; return CFRunLoopSourceCreate(a, order, &c); }   /* never signalled: the store never changes */
EXPORT Boolean SCDynamicStoreSetDispatchQueue(SCDynamicStoreRef s, dispatch_queue_t q) { return true; }
EXPORT CFDictionaryRef SCDynamicStoreCopyProxies(SCDynamicStoreRef s)
{ return CFDictionaryCreate(kCFAllocatorDefault, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); }
EXPORT CFStringRef SCDynamicStoreCopyLocalHostName(SCDynamicStoreRef s)
{
    char buf[256] = "localhost"; gethostname(buf, sizeof buf); char *dot = strchr(buf, '.'); if (dot) *dot = 0;
    return CFStringCreateWithCString(kCFAllocatorDefault, buf, kCFStringEncodingUTF8);
}
EXPORT CFStringRef SCDynamicStoreCopyComputerName(SCDynamicStoreRef s, CFStringEncoding *enc)
{ if (enc) *enc = kCFStringEncodingUTF8; return SCDynamicStoreCopyLocalHostName(s); }
EXPORT CFStringRef SCDynamicStoreKeyCreateNetworkGlobalEntity(CFAllocatorRef a, CFStringRef domain, CFStringRef entity)
{ return CFStringCreateWithFormat(a, NULL, CFSTR("%@/Network/Global/%@"), domain, entity); }
EXPORT CFStringRef SCDynamicStoreKeyCreateNetworkInterfaceEntity(CFAllocatorRef a, CFStringRef domain, CFStringRef ifname, CFStringRef entity)
{ return entity ? CFStringCreateWithFormat(a, NULL, CFSTR("%@/Network/Interface/%@/%@"), domain, ifname, entity)
                : CFStringCreateWithFormat(a, NULL, CFSTR("%@/Network/Interface/%@"), domain, ifname); }
EXPORT CFStringRef SCDynamicStoreKeyCreateNetworkServiceEntity(CFAllocatorRef a, CFStringRef domain, CFStringRef serviceID, CFStringRef entity)
{ return entity ? CFStringCreateWithFormat(a, NULL, CFSTR("%@/Network/Service/%@/%@"), domain, serviceID, entity)
                : CFStringCreateWithFormat(a, NULL, CFSTR("%@/Network/Service/%@"), domain, serviceID); }
EXPORT CFStringRef SCDynamicStoreKeyCreateProxies(CFAllocatorRef a) { return SCDynamicStoreKeyCreateNetworkGlobalEntity(a, kSCDynamicStoreDomainState, kSCEntNetProxies); }

extern uint32_t lbnet_connectivity(void) __attribute__((weak_import));

/* Flags for the internet as Windows sees it. Windows gives one answer for the machine, not per host or address. */
static SCNetworkReachabilityFlags lb_reach_flags(void)
{
    uint32_t hint = lbnet_connectivity ? lbnet_connectivity() : 0;
    uint32_t level = hint & 0xff;
    if (level == 1 || level == 2) return 0;                     /* no network, or local access only */
    return kSCNetworkReachabilityFlagsReachable;                 /* internet access (or no hint: let requests decide) */
}

typedef struct {
    CFRuntimeBase base;
    void *callout; void *info;   /* LBSCObject layout */
    SCNetworkReachabilityContext context;
    CFRunLoopTimerRef timer;
    dispatch_source_t source;
    SCNetworkReachabilityFlags last;
    int haveLast;
} LBReach;

static void lb_reach_check(LBReach *r)
{
    SCNetworkReachabilityFlags flags = lb_reach_flags();
    if (r->haveLast && flags == r->last) return;
    r->haveLast = 1; r->last = flags;
    if (r->callout) ((SCNetworkReachabilityCallBack)r->callout)((SCNetworkReachabilityRef)r, flags, r->context.info);
}
static void lb_reach_timer(CFRunLoopTimerRef t, void *info) { lb_reach_check((LBReach *)info); }

static SCNetworkReachabilityRef lb_make_reach(CFAllocatorRef a)
{
    LBReach *r = (LBReach *)_CFRuntimeCreateInstance(a, SCNetworkReachabilityGetTypeID(), sizeof(LBReach) - sizeof(CFRuntimeBase), NULL);
    if (r) { memset((char *)r + sizeof(CFRuntimeBase), 0, sizeof(LBReach) - sizeof(CFRuntimeBase)); r->last = lb_reach_flags(); r->haveLast = 1; }
    return (SCNetworkReachabilityRef)r;
}

EXPORT SCNetworkReachabilityRef SCNetworkReachabilityCreateWithName(CFAllocatorRef a, const char *name) { return lb_make_reach(a); }
EXPORT SCNetworkReachabilityRef SCNetworkReachabilityCreateWithAddress(CFAllocatorRef a, const struct sockaddr *addr) { return lb_make_reach(a); }
EXPORT SCNetworkReachabilityRef SCNetworkReachabilityCreateWithAddressPair(CFAllocatorRef a, const struct sockaddr *l, const struct sockaddr *r) { return lb_make_reach(a); }
EXPORT Boolean SCNetworkReachabilityGetFlags(SCNetworkReachabilityRef t, SCNetworkReachabilityFlags *flags) { if (flags) *flags = lb_reach_flags(); return true; }
EXPORT Boolean SCNetworkReachabilitySetCallback(SCNetworkReachabilityRef t, SCNetworkReachabilityCallBack cb, SCNetworkReachabilityContext *ctx)
{
    LBReach *r = (LBReach *)t;
    if (r->context.info && r->context.release) r->context.release(r->context.info);
    memset(&r->context, 0, sizeof r->context);
    r->callout = (void *)cb;
    if (ctx) { r->context = *ctx; if (ctx->info && ctx->retain) r->context.info = (void *)ctx->retain(ctx->info); }
    return true;
}
EXPORT Boolean SCNetworkReachabilityScheduleWithRunLoop(SCNetworkReachabilityRef t, CFRunLoopRef rl, CFStringRef mode)
{
    LBReach *r = (LBReach *)t;
    if (r->timer == NULL) {
        CFRunLoopTimerContext c = {0, r, NULL, NULL, NULL};
        r->timer = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 3, 3, 0, 0, lb_reach_timer, &c);
    }
    CFRunLoopAddTimer(rl, r->timer, mode);
    return true;
}
EXPORT Boolean SCNetworkReachabilityUnscheduleFromRunLoop(SCNetworkReachabilityRef t, CFRunLoopRef rl, CFStringRef mode)
{
    LBReach *r = (LBReach *)t;
    if (r->timer) CFRunLoopRemoveTimer(rl, r->timer, mode);
    return true;
}
EXPORT Boolean SCNetworkReachabilitySetDispatchQueue(SCNetworkReachabilityRef t, dispatch_queue_t q)
{
    LBReach *r = (LBReach *)t;
    if (r->source) { dispatch_source_cancel(r->source); dispatch_release(r->source); r->source = NULL; }
    if (q == NULL) return true;
    r->source = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(r->source, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), 3 * NSEC_PER_SEC, NSEC_PER_SEC / 10);
    dispatch_set_context(r->source, r);
    dispatch_source_set_event_handler_f(r->source, (dispatch_function_t)lb_reach_check);
    dispatch_resume(r->source);
    return true;
}

EXPORT Boolean SCNetworkConnectionCopyUserPreferences(CFDictionaryRef sel, CFStringRef *serviceID, CFDictionaryRef *userOptions) { return false; }
EXPORT SCNetworkConnectionRef SCNetworkConnectionCreateWithServiceID(CFAllocatorRef a, CFStringRef sid, SCNetworkConnectionCallBack cb, SCNetworkConnectionContext *ctx) { return lb_make(a, SCNetworkConnectionGetTypeID()); }
EXPORT SCNetworkConnectionStatus SCNetworkConnectionGetStatus(SCNetworkConnectionRef c) { return kSCNetworkConnectionDisconnected; }
EXPORT Boolean SCNetworkConnectionStart(SCNetworkConnectionRef c, CFDictionaryRef opts, Boolean linger) { return false; }
EXPORT Boolean SCNetworkConnectionStop(SCNetworkConnectionRef c, Boolean force) { return true; }
EXPORT Boolean SCNetworkConnectionScheduleWithRunLoop(SCNetworkConnectionRef c, CFRunLoopRef rl, CFStringRef mode) { return true; }
EXPORT Boolean SCNetworkConnectionUnscheduleFromRunLoop(SCNetworkConnectionRef c, CFRunLoopRef rl, CFStringRef mode) { return true; }
EXPORT int SCError(void) { return 0; }
EXPORT const char *SCErrorString(int status) { return status == 0 ? "Success!" : "Failed!"; }
