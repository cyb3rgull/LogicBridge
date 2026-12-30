#pragma once
/* LogicBridge: the IOSurface types only (no IOKit) */
#include <CoreFoundation/CoreFoundation.h>
typedef struct CF_BRIDGED_TYPE(id) __IOSurface *IOSurfaceRef;
typedef uint32_t IOSurfaceID;
