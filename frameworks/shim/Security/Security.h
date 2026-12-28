/* LogicBridge: the Security types Foundation's public headers mention. The real
 * Security framework is not part of the guest stack (yet). */
#ifndef LB_SECURITY_SHIM_H
#define LB_SECURITY_SHIM_H
#include <CoreFoundation/CoreFoundation.h>
typedef struct CF_BRIDGED_TYPE(id) __SecTrust *SecTrustRef;
typedef struct CF_BRIDGED_TYPE(id) __SecIdentity *SecIdentityRef;
typedef struct CF_BRIDGED_TYPE(id) __SecCertificate *SecCertificateRef;
typedef struct CF_BRIDGED_TYPE(id) __SecKey *SecKeyRef;
typedef struct CF_BRIDGED_TYPE(id) __SecAccessControl *SecAccessControlRef;
typedef struct CF_BRIDGED_TYPE(id) __SecCode *SecCodeRef;
typedef struct CF_BRIDGED_TYPE(id) __SecTask *SecTaskRef;
#endif
