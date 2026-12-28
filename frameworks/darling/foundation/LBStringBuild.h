// Declarations for the SDK subset used by the archived Foundation.
// The implementations are supplied by libdispatch and libicucore.
#pragma once
#import <dispatch/dispatch.h>
typedef dispatch_once_t __CFOnceToken;
#define CF_ONCE_BEGIN(once) dispatch_once(&(once), ^{
#define CF_ONCE_END(once) })
#define CF_PRIVATE __attribute__((visibility("hidden")))

typedef struct UCharsetDetector UCharsetDetector;
typedef struct UCharsetMatch UCharsetMatch;
typedef int UErrorCode;
#define U_ZERO_ERROR 0
UCharsetDetector *ucsdet_open(UErrorCode *);
void ucsdet_close(UCharsetDetector *);
void ucsdet_setText(UCharsetDetector *, const char *, int32_t, UErrorCode *);
const UCharsetMatch *ucsdet_detect(UCharsetDetector *, UErrorCode *);
const char *ucsdet_getName(const UCharsetMatch *, UErrorCode *);
int8_t ucsdet_enableInputFilter(UCharsetDetector *, int8_t);
