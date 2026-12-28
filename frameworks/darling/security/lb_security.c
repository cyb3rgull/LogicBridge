// LogicBridge: Security.framework, static code validation (SecStaticCode / SecRequirement).
// Logic Pro 13 checks its bundle with SecStaticCodeCreateWithPath + SecRequirementCreateWithString("anchor apple
// generic") + SecStaticCodeCheckValidity. The check itself runs in the host (runtime/lb_security.hpp, export
// lbsec_check_static_code): code pages, special slots, CMS signature, Apple anchor and sealed resources, with Apple's
// OSStatus codes. The objects are CF objects (a code object is a CFURL, a requirement a CFString) so that CFRelease
// and CFRetain work on them as on macOS. Nothing here reports success without the host's verification.
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

typedef int32_t OSStatus;
typedef uint32_t SecCSFlags;
typedef const void *SecStaticCodeRef;
typedef const void *SecRequirementRef;

enum {
    errSecSuccess = 0,
    errSecParam = -50,
    errSecCSInvalidObjectRef = -67071,
    errSecCSObjectRequired = -67069,
    errSecCSStaticCodeNotFound = -67068,
    errSecCSReqInvalid = -67052,
};

extern int32_t lbsec_check_static_code(const char *path, const char *requirement, uint32_t flags) __attribute__((weak_import));
extern int32_t lbsec_static_code_exists(const char *path) __attribute__((weak_import));

static int pathOf(CFTypeRef code, char *buffer, size_t size) {
    if (code == NULL || CFGetTypeID(code) != CFURLGetTypeID()) return 0;
    return CFURLGetFileSystemRepresentation((CFURLRef) code, true, (UInt8 *) buffer, (CFIndex) size) ? 1 : 0;
}

OSStatus SecStaticCodeCreateWithPath(CFURLRef path, SecCSFlags flags, SecStaticCodeRef *staticCode) {
    (void) flags;
    if (staticCode == NULL) return errSecParam;
    *staticCode = NULL;
    if (path == NULL) return errSecCSObjectRequired;
    char buffer[4096];
    if (!pathOf(path, buffer, sizeof buffer)) return errSecCSStaticCodeNotFound;
    if (lbsec_static_code_exists == NULL) return errSecCSStaticCodeNotFound;
    OSStatus status = lbsec_static_code_exists(buffer);
    if (status != errSecSuccess) return status;
    *staticCode = CFURLCopyAbsoluteURL(path);
    return errSecSuccess;
}

OSStatus SecStaticCodeCreateWithPathAndAttributes(CFURLRef path, SecCSFlags flags, CFDictionaryRef attributes, SecStaticCodeRef *staticCode) {
    (void) attributes;   // architecture selection: the x86_64 slice is the one that runs here
    return SecStaticCodeCreateWithPath(path, flags, staticCode);
}

OSStatus SecRequirementCreateWithString(CFStringRef text, SecCSFlags flags, SecRequirementRef *requirement) {
    (void) flags;
    if (requirement == NULL) return errSecParam;
    *requirement = NULL;
    if (text == NULL || CFGetTypeID(text) != CFStringGetTypeID() || CFStringGetLength(text) == 0) return errSecCSReqInvalid;
    *requirement = CFStringCreateCopy(kCFAllocatorDefault, text);
    return errSecSuccess;
}

OSStatus SecRequirementCreateWithStringAndErrors(CFStringRef text, SecCSFlags flags, CFErrorRef *errors, SecRequirementRef *requirement) {
    if (errors) *errors = NULL;
    return SecRequirementCreateWithString(text, flags, requirement);
}

OSStatus SecStaticCodeCheckValidityWithErrors(SecStaticCodeRef code, SecCSFlags flags, SecRequirementRef requirement, CFErrorRef *errors) {
    if (errors) *errors = NULL;
    char path[4096];
    if (code == NULL) return errSecCSObjectRequired;
    if (!pathOf(code, path, sizeof path)) return errSecCSInvalidObjectRef;
    char req[2048] = "";
    if (requirement != NULL) {
        if (CFGetTypeID(requirement) != CFStringGetTypeID()) return errSecCSInvalidObjectRef;
        if (!CFStringGetCString((CFStringRef) requirement, req, sizeof req, kCFStringEncodingUTF8)) return errSecCSReqInvalid;
    }
    if (lbsec_check_static_code == NULL) return errSecCSStaticCodeNotFound;
    OSStatus status = lbsec_check_static_code(path, req, flags);
    if (status != errSecSuccess && errors != NULL)
        *errors = CFErrorCreate(kCFAllocatorDefault, CFSTR("NSOSStatusErrorDomain"), status, NULL);
    return status;
}

OSStatus SecStaticCodeCheckValidity(SecStaticCodeRef code, SecCSFlags flags, SecRequirementRef requirement) {
    return SecStaticCodeCheckValidityWithErrors(code, flags, requirement, NULL);
}

// ---------------------------------------------------------------- CMSDecoder
// A decoder is a CFMutableDictionary: "data" accumulates the message; FinalizeMessage lets the host decode it
// (lbsec_cms_decode: Windows CryptoAPI, signature and certificate chain) and stores "content", "signers", "status",
// "result". The returned status values are Apple's (CMSSignerStatus, OSStatus).
typedef CFMutableDictionaryRef CMSDecoderRef;
typedef const void *SecPolicyRef;
typedef const void *SecTrustRef;
typedef uint32_t CMSSignerStatus;
enum { errSecDecode = -26275, errSecAllocate = -108, kCMSSignerInvalidIndex = 5 };
extern int32_t lbsec_cms_decode(const void *message, uint64_t length, void *content, uint64_t capacity, uint64_t *contentLen,
                                int32_t *signerStatus, int32_t *certResult) __attribute__((weak_import));

static void setInt(CFMutableDictionaryRef d, CFStringRef key, int64_t value) {
    CFNumberRef n = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &value);
    CFDictionarySetValue(d, key, n); CFRelease(n);
}
static int64_t getInt(CFDictionaryRef d, CFStringRef key, int64_t fallback) {
    CFNumberRef n = (CFNumberRef) CFDictionaryGetValue(d, key);
    int64_t v = fallback;
    if (n) CFNumberGetValue(n, kCFNumberSInt64Type, &v);
    return v;
}

OSStatus CMSDecoderCreate(CMSDecoderRef *decoder) {
    if (decoder == NULL) return errSecParam;
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFMutableDataRef data = CFDataCreateMutable(kCFAllocatorDefault, 0);
    CFDictionarySetValue(d, CFSTR("data"), data); CFRelease(data);
    *decoder = d;
    return errSecSuccess;
}
OSStatus CMSDecoderUpdateMessage(CMSDecoderRef decoder, const void *msgBytes, size_t msgBytesLen) {
    if (decoder == NULL || (msgBytes == NULL && msgBytesLen)) return errSecParam;
    CFMutableDataRef data = (CFMutableDataRef) CFDictionaryGetValue(decoder, CFSTR("data"));
    if (data == NULL) return errSecParam;
    CFDataAppendBytes(data, (const UInt8 *) msgBytes, (CFIndex) msgBytesLen);
    return errSecSuccess;
}
OSStatus CMSDecoderFinalizeMessage(CMSDecoderRef decoder) {
    if (decoder == NULL) return errSecParam;
    CFDataRef data = (CFDataRef) CFDictionaryGetValue(decoder, CFSTR("data"));
    if (data == NULL || lbsec_cms_decode == NULL) return errSecDecode;
    uint64_t length = (uint64_t) CFDataGetLength(data), contentLen = 0;
    UInt8 *content = (UInt8 *) malloc(length ? length : 1);
    if (content == NULL) return errSecAllocate;
    int32_t status = 0, result = 0;
    int32_t signers = lbsec_cms_decode(CFDataGetBytePtr(data), length, content, length, &contentLen, &status, &result);
    if (signers < 0) { free(content); return errSecDecode; }
    CFDataRef c = CFDataCreate(kCFAllocatorDefault, content, (CFIndex) (contentLen < length ? contentLen : length));
    free(content);
    CFDictionarySetValue(decoder, CFSTR("content"), c); CFRelease(c);
    setInt(decoder, CFSTR("signers"), signers);
    setInt(decoder, CFSTR("status"), status);
    setInt(decoder, CFSTR("result"), result);
    return errSecSuccess;
}
OSStatus CMSDecoderGetNumSigners(CMSDecoderRef decoder, size_t *numSigners) {
    if (decoder == NULL || numSigners == NULL) return errSecParam;
    *numSigners = (size_t) getInt(decoder, CFSTR("signers"), 0);
    return errSecSuccess;
}
OSStatus CMSDecoderCopySignerStatus(CMSDecoderRef decoder, size_t signerIndex, CFTypeRef policyOrArray, Boolean evaluateSecTrust,
                                    CMSSignerStatus *signerStatusOut, SecTrustRef *secTrustOut, OSStatus *certVerifyResultCodeOut) {
    (void) policyOrArray;
    if (decoder == NULL) return errSecParam;
    if (secTrustOut) *secTrustOut = NULL;   // no SecTrust object: the evaluation result is in the status and code
    size_t n = (size_t) getInt(decoder, CFSTR("signers"), 0);
    if (signerIndex >= n) { if (signerStatusOut) *signerStatusOut = kCMSSignerInvalidIndex; return errSecParam; }
    // The host checks signer 0 (one signer in Apple's receipts and signatures).
    int64_t status = signerIndex == 0 ? getInt(decoder, CFSTR("status"), 0) : 0;
    int64_t result = getInt(decoder, CFSTR("result"), 0);
    if (!evaluateSecTrust && status == 4) { status = 1; result = 0; }   // without trust evaluation only the signature counts
    if (signerStatusOut) *signerStatusOut = (CMSSignerStatus) status;
    if (certVerifyResultCodeOut) *certVerifyResultCodeOut = (OSStatus) result;
    return errSecSuccess;
}
OSStatus CMSDecoderCopyContent(CMSDecoderRef decoder, CFDataRef *content) {
    if (decoder == NULL || content == NULL) return errSecParam;
    CFDataRef c = (CFDataRef) CFDictionaryGetValue(decoder, CFSTR("content"));
    *content = c ? (CFDataRef) CFRetain(c) : NULL;
    return errSecSuccess;
}
SecPolicyRef SecPolicyCreateBasicX509(void) { return CFStringCreateCopy(kCFAllocatorDefault, CFSTR("BasicX509")); }

// ---------------------------------------------------------------- SecAsn1 (template decoder, DER)
// The decoder of Apple's SecAsn1 interface (NSS templates): SEQUENCE/SET with field templates, SEQUENCE OF / SET OF
// (NULL-terminated arrays of pointers), primitive items as SecAsn1Item {Length, Data} (BIT STRING length in bits),
// ANY, OPTIONAL, EXPLICIT, INLINE, POINTER, SKIP, SKIP_REST. DYNAMIC, CHOICE and SAVE templates are refused
// (errSecUnimplemented). Memory comes from the coder and is freed by SecAsn1CoderRelease.
typedef struct { size_t Length; uint8_t *Data; } SecAsn1Item;
typedef struct { uint32_t kind; uint32_t offset; const void *sub; uint32_t size; } SecAsn1Template;
typedef struct LBAsn1Coder { void **blocks; size_t count, capacity; } *SecAsn1CoderRef;
enum { errSecUnimplemented = -4 };
#define A_TAG 0xffu
#define A_CONSTRUCTED 0x20u
#define A_OPTIONAL 0x100u
#define A_EXPLICIT 0x200u
#define A_ANY 0x400u
#define A_INLINE 0x800u
#define A_POINTER 0x1000u
#define A_GROUP 0x2000u
#define A_DYNAMIC 0x4000u
#define A_SKIP 0x8000u
#define A_INNER 0x10000u
#define A_SAVE 0x20000u
#define A_SKIP_REST 0x80000u
#define A_CHOICE 0x100000u

OSStatus SecAsn1CoderCreate(SecAsn1CoderRef *coder) {
    if (coder == NULL) return errSecParam;
    *coder = (SecAsn1CoderRef) calloc(1, sizeof(struct LBAsn1Coder));
    return *coder ? errSecSuccess : errSecAllocate;
}
OSStatus SecAsn1CoderRelease(SecAsn1CoderRef coder) {
    if (coder == NULL) return errSecParam;
    for (size_t i = 0; i < coder->count; ++i) free(coder->blocks[i]);
    free(coder->blocks); free(coder);
    return errSecSuccess;
}
void *SecAsn1Malloc(SecAsn1CoderRef coder, size_t len) {
    if (coder == NULL) return NULL;
    if (coder->count == coder->capacity) {
        size_t cap = coder->capacity ? coder->capacity * 2 : 64;
        void **b = (void **) realloc(coder->blocks, cap * sizeof(void *));
        if (b == NULL) return NULL;
        coder->blocks = b; coder->capacity = cap;
    }
    void *p = calloc(1, len ? len : 1);
    if (p) coder->blocks[coder->count++] = p;
    return p;
}

// One TLV (DER: single-byte tags as used by these templates, definite lengths).
static int asn1TLV(const uint8_t *p, size_t len, uint8_t *tag, size_t *header, size_t *contentLen) {
    if (len < 2) return 0;
    *tag = p[0];
    if ((p[0] & 0x1f) == 0x1f) return 0;   // multi-byte tag numbers are not used here
    size_t n = p[1], h = 2;
    if (n & 0x80) {
        size_t bytes = n & 0x7f;
        if (bytes == 0 || bytes > sizeof(size_t) || len < 2 + bytes) return 0;
        n = 0;
        for (size_t i = 0; i < bytes; ++i) n = (n << 8) | p[2 + i];
        h += bytes;
    }
    if (n > len - h) return 0;
    *header = h; *contentLen = n;
    return 1;
}
static uint8_t asn1ExpectedTag(uint32_t kind) {
    uint8_t tag = (uint8_t) (kind & A_TAG);
    if (kind & A_GROUP) return (uint8_t) (tag | A_CONSTRUCTED);
    if ((tag & 0xc0) == 0 && ((tag & 0x1f) == 0x10 || (tag & 0x1f) == 0x11)) tag |= A_CONSTRUCTED;   // SEQUENCE, SET
    return tag;
}
static long asn1DecodeOne(SecAsn1CoderRef coder, const SecAsn1Template *t, const uint8_t *p, size_t len, uint8_t *base);
static long asn1DecodeFields(SecAsn1CoderRef coder, const SecAsn1Template *t, const uint8_t *p, size_t len, uint8_t *base) {
    size_t at = 0;
    for (; t->kind != 0 || t->offset != 0 || t->sub != NULL; ++t) {
        if (t->kind & A_SKIP_REST) { at = len; break; }
        long n = asn1DecodeOne(coder, t, p + at, len - at, base);
        if (n < 0) return -1;
        at += (size_t) n;
    }
    return (long) at;
}
static int asn1Item(SecAsn1CoderRef coder, SecAsn1Item *item, const uint8_t *data, size_t n) {
    item->Data = (uint8_t *) SecAsn1Malloc(coder, n);
    if (item->Data == NULL) return 0;
    memcpy(item->Data, data, n);
    item->Length = n;
    return 1;
}
static long asn1DecodeOne(SecAsn1CoderRef coder, const SecAsn1Template *t, const uint8_t *p, size_t len, uint8_t *base) {
    uint32_t kind = t->kind;
    uint8_t *dest = base + t->offset;
    if (kind & (A_DYNAMIC | A_CHOICE | A_SAVE)) return -2;
    if (kind & A_INLINE) return asn1DecodeOne(coder, (const SecAsn1Template *) t->sub, p, len, dest);
    if (kind & A_POINTER) {
        const SecAsn1Template *sub = (const SecAsn1Template *) t->sub;
        uint8_t *mem = (uint8_t *) SecAsn1Malloc(coder, sub->size ? sub->size : sizeof(SecAsn1Item));
        if (mem == NULL) return -1;
        long n = asn1DecodeOne(coder, sub, p, len, mem);
        if (n > 0) *(uint8_t **) dest = mem;
        return n;
    }
    uint8_t tag; size_t h, n;
    if (len == 0 || !asn1TLV(p, len, &tag, &h, &n)) return (kind & A_OPTIONAL) ? 0 : -1;
    if (kind & (A_ANY | A_SKIP)) {
        if (kind & A_ANY) { if (!asn1Item(coder, (SecAsn1Item *) dest, p, h + n)) return -1; }
        return (long) (h + n);
    }
    if (tag != asn1ExpectedTag(kind)) return (kind & A_OPTIONAL) ? 0 : -1;
    const uint8_t *c = p + h;
    if (kind & A_EXPLICIT) {
        long m = asn1DecodeOne(coder, (const SecAsn1Template *) t->sub, c, n, dest);
        return m < 0 ? m : (long) (h + n);
    }
    if (kind & A_GROUP) {
        const SecAsn1Template *sub = (const SecAsn1Template *) t->sub;
        size_t count = 0, at = 0;
        while (at < n) { uint8_t et; size_t eh, en; if (!asn1TLV(c + at, n - at, &et, &eh, &en)) return -1; at += eh + en; ++count; }
        void **array = (void **) SecAsn1Malloc(coder, (count + 1) * sizeof(void *));
        if (array == NULL) return -1;
        at = 0;
        for (size_t i = 0; i < count; ++i) {
            uint8_t *elem = (uint8_t *) SecAsn1Malloc(coder, sub->size ? sub->size : sizeof(SecAsn1Item));
            if (elem == NULL) return -1;
            long m = asn1DecodeOne(coder, sub, c + at, n - at, elem);
            if (m <= 0) return -1;
            array[i] = elem; at += (size_t) m;
        }
        *(void ***) dest = array;
        return (long) (h + n);
    }
    if (tag & A_CONSTRUCTED) {
        long m = asn1DecodeFields(coder, t + 1, c, n, dest);
        return m < 0 ? m : (long) (h + n);
    }
    SecAsn1Item *item = (SecAsn1Item *) dest;
    if ((kind & A_TAG) == 0x03 && n >= 1) {   // BIT STRING: length in bits
        if (!asn1Item(coder, item, c + 1, n - 1)) return -1;
        item->Length = (n - 1) * 8 - (c[0] & 7);
    } else if (!asn1Item(coder, item, c, n)) return -1;
    return (long) (h + n);
}
OSStatus SecAsn1Decode(SecAsn1CoderRef coder, const void *src, size_t len, const SecAsn1Template *templates, void *dest) {
    if (coder == NULL || src == NULL || templates == NULL || dest == NULL) return errSecParam;
    long n = asn1DecodeOne(coder, templates, (const uint8_t *) src, len, (uint8_t *) dest);
    if (n == -2) return errSecUnimplemented;
    return n < 0 ? errSecDecode : errSecSuccess;
}
OSStatus SecAsn1DecodeData(SecAsn1CoderRef coder, const SecAsn1Item *src, const SecAsn1Template *templ, void *dest) {
    if (src == NULL) return errSecParam;
    return SecAsn1Decode(coder, src->Data, src->Length, templ, dest);
}
