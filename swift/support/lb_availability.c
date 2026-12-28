/* LogicBridge: compiler-rt availability builtins for guest images linked with zig
 * (zig's compiler_rt does not carry the Darwin os_version_check part).
 * The guest system reports itself as macOS LB_MACOS_MAJOR.LB_MACOS_MINOR. */
#include <stdint.h>
#ifndef LB_MACOS_MAJOR
#define LB_MACOS_MAJOR 15
#define LB_MACOS_MINOR 6
#define LB_MACOS_SUBMINOR 0
#endif
#define PLATFORM_MACOS 1
#define PLATFORM_MACCATALYST 6

static int lb_at_least(uint32_t major, uint32_t minor, uint32_t subminor) {
  if (major != LB_MACOS_MAJOR) return major < LB_MACOS_MAJOR;
  if (minor != LB_MACOS_MINOR) return minor < LB_MACOS_MINOR;
  return subminor <= LB_MACOS_SUBMINOR;
}

int32_t __isOSVersionAtLeast(int32_t major, int32_t minor, int32_t subminor) {
  return lb_at_least((uint32_t)major, (uint32_t)minor, (uint32_t)subminor);
}

int32_t __isPlatformVersionAtLeast(uint32_t platform, uint32_t major, uint32_t minor, uint32_t subminor) {
  return platform == PLATFORM_MACOS ? lb_at_least(major, minor, subminor) : 0;
}

int32_t __isPlatformOrVariantPlatformVersionAtLeast(uint32_t platform, uint32_t major, uint32_t minor,
    uint32_t subminor, uint32_t variant_platform, uint32_t variant_major, uint32_t variant_minor,
    uint32_t variant_subminor) {
  (void)variant_major; (void)variant_minor; (void)variant_subminor; (void)variant_platform;
  return __isPlatformVersionAtLeast(platform, major, minor, subminor);
}
