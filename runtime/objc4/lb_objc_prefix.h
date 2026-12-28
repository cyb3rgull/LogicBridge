/* LogicBridge: force-included when building Apple objc4 for x86_64-apple-macos
   with zig's (older, public) macOS SDK headers. Only bridges SDK-version gaps;
   it changes no runtime behaviour. */
#pragma once
#define __STDC_WANT_LIB_EXT1__ 1
#include <TargetConditionals.h>
#include <Availability.h>
#include <AvailabilityMacros.h>
#include <os/availability.h>
#undef API_AVAILABLE
#define API_AVAILABLE(...)
#undef API_UNAVAILABLE
#define API_UNAVAILABLE(...)
#undef API_DEPRECATED
#define API_DEPRECATED(...)
#undef API_DEPRECATED_WITH_REPLACEMENT
#define API_DEPRECATED_WITH_REPLACEMENT(...)
#undef SPI_AVAILABLE
#define SPI_AVAILABLE(...)
#ifndef TARGET_OS_EXCLAVEKIT
#define TARGET_OS_EXCLAVEKIT 0
#endif
#ifndef TARGET_OS_EXCLAVECORE
#define TARGET_OS_EXCLAVECORE 0
#endif
#ifndef TARGET_OS_VISION
#define TARGET_OS_VISION 0
#endif
#ifndef TARGET_OS_DRIVERKIT
#define TARGET_OS_DRIVERKIT 0
#endif
#ifndef TARGET_OS_BRIDGE
#define TARGET_OS_BRIDGE 0
#endif
/* Availability annotations are irrelevant for this build. */
#undef __API_AVAILABLE
#define __API_AVAILABLE(...)
#undef __API_DEPRECATED
#define __API_DEPRECATED(...)
#undef __API_DEPRECATED_WITH_REPLACEMENT
#define __API_DEPRECATED_WITH_REPLACEMENT(...)
#undef __API_UNAVAILABLE
#define __API_UNAVAILABLE(...)
#undef __SPI_AVAILABLE
#define __SPI_AVAILABLE(...)
#ifndef __BRIDGEOS_AVAILABLE
#define __BRIDGEOS_AVAILABLE(...)
#endif
#ifndef __BRIDGEOS_DEPRECATED
#define __BRIDGEOS_DEPRECATED(...)
#endif
#ifndef __BRIDGEOS_UNAVAILABLE
#define __BRIDGEOS_UNAVAILABLE
#endif
#ifndef __DRIVERKIT_UNAVAILABLE
#define __DRIVERKIT_UNAVAILABLE
#endif
#ifndef __XROS_UNAVAILABLE
#define __XROS_UNAVAILABLE
#endif
/* x86-64 has no pointer authentication: every ptrauth qualifier is empty. */
#define __ptrauth_objc_method_list_imp
#define __ptrauth_objc_method_list_pointer
#define __ptrauth_objc_isa_pointer
#define __ptrauth_objc_isa_uintptr
#define __ptrauth_objc_super_pointer
#define __ptrauth_objc_class_ro
#define __ptrauth_objc_sel
#define __ptrauth_cxx_vtable_pointer
#define __ptrauth_swift_value_witness_function_pointer(...)
#ifdef __cplusplus
extern "C" {
#endif
#include <stddef.h>
int memset_s(void *s, size_t smax, int c, size_t n);
#ifdef __cplusplus
}
#endif
#include <ptrauth.h>
#ifndef ptrauth_function_pointer_type_discriminator
#define ptrauth_function_pointer_type_discriminator(type) 0
#endif
#ifndef ptrauth_type_discriminator
#define ptrauth_type_discriminator(type) 0
#endif
#ifndef ptrauth_key_method_list_pointer
#define ptrauth_key_method_list_pointer ptrauth_key_process_dependent_data
#endif
#ifndef __ptrauth_restricted_intptr
#define __ptrauth_restricted_intptr(...)
#endif
#ifndef ptrauth_string_discriminator
#define ptrauth_string_discriminator(s) 0
#endif
#include <mach-o/dyld_priv.h>
/* Version sets used with dyld_program_sdk_at_least(); the LogicBridge dyld
   layer answers those queries for a modern SDK. */
#ifndef dyld_fall_2020_os_versions
#define dyld_fall_2020_os_versions ((dyld_build_version_t){ 0xffffffff, 0x07e40901 })
#endif
#ifndef dyld_platform_version_macOS_10_13
#define dyld_platform_version_macOS_10_13 ((dyld_build_version_t){ 1, 0x000a0d00 })
#endif
#define LB_DYLD_VERSION(platform, version) ((dyld_build_version_t){ (platform), (version) })
#ifndef dyld_fall_2018_os_versions
#define dyld_fall_2018_os_versions LB_DYLD_VERSION(0xffffffff, 0x07e20901)
#endif
#define dyld_platform_version_macOS_10_11 LB_DYLD_VERSION(1, 0x000a0b00)
#define dyld_platform_version_macOS_10_12 LB_DYLD_VERSION(1, 0x000a0c00)
#define dyld_platform_version_iOS_10_0 LB_DYLD_VERSION(2, 0x000a0000)
#define dyld_platform_version_tvOS_10_0 LB_DYLD_VERSION(3, 0x000a0000)
#define dyld_platform_version_watchOS_3_0 LB_DYLD_VERSION(4, 0x00030000)
#define dyld_platform_version_bridgeOS_2_0 LB_DYLD_VERSION(5, 0x00020000)
/* libmalloc "malloc with options" (macOS 15 SDK); provided by the LogicBridge
   libSystem layer. */
#include <malloc/malloc.h>
typedef unsigned long long malloc_zone_malloc_options_t;
#define MALLOC_ZONE_MALLOC_OPTION_NONE 0ull
#define MALLOC_ZONE_MALLOC_OPTION_CLEAR 1ull
#define MALLOC_ZONE_MALLOC_OPTION_CANONICAL_TAG 2ull
#define MALLOC_ZONE_MALLOC_DEFAULT_ALIGN (sizeof(void *))
#ifdef __cplusplus
extern "C"
#endif
void *malloc_zone_malloc_with_options(malloc_zone_t *zone, size_t align, size_t size, malloc_zone_malloc_options_t options);
