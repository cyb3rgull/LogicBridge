// LogicBridge: ApplicationServices functions Logic imports that no re-exported framework provides.
// Process Manager: there is no other process to bring to front or kill from here -> procNotFound.
// Printing (PM*): no print system is attached -> kPMNotImplemented; callers get an honest error.
#include <stdint.h>
#include <string.h>
#define EXPORT __attribute__((visibility("default")))
typedef int32_t OSStatus;
enum { procNotFound = -600, kPMNotImplemented = -30097 };
typedef struct { double top, left, bottom, right; } PMRect;
EXPORT OSStatus SetFrontProcess(const void* psn) { return procNotFound; }
EXPORT OSStatus KillProcess(const void* psn) { return procNotFound; }
EXPORT OSStatus PMSessionError(void* session) { return kPMNotImplemented; }
EXPORT OSStatus PMSessionValidatePrintSettings(void* s, void* ps, uint8_t* changed) { if (changed) *changed = 0; return kPMNotImplemented; }
EXPORT OSStatus PMGetAdjustedPageRect(void* pf, PMRect* r) { if (r) memset(r, 0, sizeof *r); return kPMNotImplemented; }
EXPORT OSStatus PMGetAdjustedPaperRect(void* pf, PMRect* r) { if (r) memset(r, 0, sizeof *r); return kPMNotImplemented; }
EXPORT OSStatus PMPageFormatCreateDataRepresentation(void* pf, void** data, uint32_t fmt) { if (data) *data = 0; return kPMNotImplemented; }
EXPORT OSStatus PMPageFormatCreateWithDataRepresentation(void* data, void** pf) { if (pf) *pf = 0; return kPMNotImplemented; }
EXPORT OSStatus PMPrinterGetIndexedPrinterResolution(void* p, uint32_t i, void* res) { return kPMNotImplemented; }
EXPORT OSStatus PMPrinterGetOutputResolution(void* p, void* ps, void* res) { return kPMNotImplemented; }
EXPORT OSStatus PMPrinterGetPrinterResolutionCount(void* p, uint32_t* c) { if (c) *c = 0; return kPMNotImplemented; }
EXPORT OSStatus PMPrinterSetOutputResolution(void* p, void* ps, const void* res) { return kPMNotImplemented; }
