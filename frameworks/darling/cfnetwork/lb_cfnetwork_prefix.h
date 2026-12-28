/* LogicBridge prefix for building darling-cfnetwork against the guest CoreFoundation. */
#ifndef LB_CFNETWORK_PREFIX_H
#define LB_CFNETWORK_PREFIX_H
#ifndef CF_PRIVATE
#define CF_PRIVATE extern __attribute__((visibility("hidden")))
#endif
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include "CFOnce.h" /* darling-corefoundation: __CFOnceToken, CF_ONCE_BEGIN/END */
#endif
