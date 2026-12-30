/* LogicBridge: build prefix for the Darling frameworks. The zig macOS headers predate
 * some platform names (bridgeos, macCatalyst, visionos) used by newer SDK headers;
 * availability annotations do not change generated code, so they expand to nothing. */
#include <Availability.h>
#include <AvailabilityMacros.h>
#include <os/availability.h>
#undef API_AVAILABLE
#undef API_UNAVAILABLE
#undef API_DEPRECATED
#undef API_DEPRECATED_WITH_REPLACEMENT
#undef API_UNAVAILABLE_BEGIN
#undef API_UNAVAILABLE_END
#undef API_AVAILABLE_BEGIN
#undef API_AVAILABLE_END
#undef __API_AVAILABLE
#undef __API_UNAVAILABLE
#undef __API_DEPRECATED_MSG
#undef __API_DEPRECATED_REP
#undef SPI_AVAILABLE
#define API_AVAILABLE(...)
#define API_UNAVAILABLE(...)
#define API_DEPRECATED(...)
#define API_DEPRECATED_WITH_REPLACEMENT(...)
#define API_UNAVAILABLE_BEGIN(...)
#define API_UNAVAILABLE_END
#define API_AVAILABLE_BEGIN(...)
#define API_AVAILABLE_END
#define __API_AVAILABLE(...)
#define __API_UNAVAILABLE(...)
#define __API_DEPRECATED_MSG(...)
#define __API_DEPRECATED_REP(...)
#define SPI_AVAILABLE(...)
/* objc4 removed these with garbage collection / old forwarding. */
typedef void *marg_list;
#include <math.h>
