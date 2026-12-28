// LogicBridge: IOKit functions Logic Pro imports beyond those in liblbuicompat (re-exported by this framework).
// The I/O Registry holds only the primary network interface (en0); other lookups find nothing. System-power notifications can be registered (a real notification
// port with a run-loop source), but nothing posts them yet -- LIMITATION: Windows sleep/wake (WM_POWERBROADCAST) is
// not forwarded. Power assertions are refused (kIOReturnUnsupported); no power sources are reported.
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#define EXPORT __attribute__((visibility("default")))
typedef uint32_t mach_port_t_, io_object_t, io_connect_t, io_registry_entry_t; typedef int kern_return_t_; typedef int IOReturn;
enum { kIOReturnSuccess = 0, kIOReturnNoDevice = (int)0xe00002c0, kIOReturnUnsupported = (int)0xe00002c7, kIOReturnBadArgument = (int)0xe00002c2 };
typedef struct LBNotificationPort { CFRunLoopSourceRef source; } *IONotificationPortRef;

EXPORT const mach_port_t_ kIOMainPortDefault = 0;
EXPORT const mach_port_t_ kIOMasterPortDefault = 0;
EXPORT kern_return_t_ IOMainPort(mach_port_t_ bootstrap, mach_port_t_ *port) { if (port) *port = 0; return 0; }
EXPORT kern_return_t_ IOMasterPort(mach_port_t_ bootstrap, mach_port_t_ *port) { if (port) *port = 0; return 0; }

EXPORT IONotificationPortRef IONotificationPortCreate(mach_port_t_ mainPort)
{
    IONotificationPortRef p = calloc(1, sizeof *p); if (!p) return NULL;
    CFRunLoopSourceContext ctx = {0};
    p->source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx);   /* never signalled */
    return p;
}
EXPORT CFRunLoopSourceRef IONotificationPortGetRunLoopSource(IONotificationPortRef p) { return p ? p->source : NULL; }
EXPORT void IONotificationPortDestroy(IONotificationPortRef p) { if (p) { if (p->source) CFRelease(p->source); free(p); } }
EXPORT io_connect_t IORegisterForSystemPower(void *refcon, IONotificationPortRef *port, void *callback, io_object_t *notifier)
{
    IONotificationPortRef p = IONotificationPortCreate(0);
    if (!p) return 0;
    if (port) *port = p;
    if (notifier) *notifier = 1;
    return 1; /* root power domain connection */
}
EXPORT IOReturn IODeregisterForSystemPower(io_object_t *notifier) { if (notifier) *notifier = 0; return kIOReturnSuccess; }
EXPORT IOReturn IOAllowPowerChange(io_connect_t kernelPort, intptr_t notificationID) { return kIOReturnSuccess; }
EXPORT IOReturn IOCancelPowerChange(io_connect_t kernelPort, intptr_t notificationID) { return kIOReturnSuccess; }
EXPORT IOReturn IOServiceClose(io_connect_t c) { return kIOReturnSuccess; }

EXPORT IOReturn IOPMAssertionCreateWithName(CFStringRef type, uint32_t level, CFStringRef name, uint32_t *assertionID)
{ if (assertionID) *assertionID = 0; return kIOReturnUnsupported; }
EXPORT IOReturn IOPMAssertionRelease(uint32_t assertionID) { return assertionID ? kIOReturnSuccess : kIOReturnBadArgument; }

EXPORT CFTypeRef IOPSCopyPowerSourcesInfo(void) { return CFArrayCreate(kCFAllocatorDefault, NULL, 0, &kCFTypeArrayCallBacks); }
EXPORT CFArrayRef IOPSCopyPowerSourcesList(CFTypeRef blob) { return CFArrayCreate(kCFAllocatorDefault, NULL, 0, &kCFTypeArrayCallBacks); }
EXPORT CFDictionaryRef IOPSGetPowerSourceDescription(CFTypeRef blob, CFTypeRef ps) { return NULL; }

// The I/O Registry knows the primary network interface en0 only (see liblbuicompat: IOServiceGetMatchingServices).
EXPORT CFMutableDictionaryRef IOBSDNameMatching(mach_port_t_ mainPort, uint32_t options, const char *bsdName)
{
    if (bsdName == NULL) return NULL;
    CFMutableDictionaryRef m = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, bsdName, kCFStringEncodingUTF8);
    if (name) { CFDictionarySetValue(m, CFSTR("BSD Name"), name); CFRelease(name); }
    return m;
}
EXPORT kern_return_t_ IORegistryEntryGetParentEntry(io_registry_entry_t entry, const char *plane, io_registry_entry_t *parent)
{
    // en0's interface object (0x1001) sits on its controller (0x1002) in the IOService plane.
    if (parent == NULL) return kIOReturnBadArgument;
    if (entry == 0x1001 && plane != NULL && strcmp(plane, "IOService") == 0) { *parent = 0x1002; return kIOReturnSuccess; }
    *parent = 0; return kIOReturnNoDevice;
}

// ---- IOHIDManager: a valid CF object that matches no devices (HID devices are not bridged from Windows yet).
// The manager is represented by a CFMutableDictionary (callers only retain/release it and pass it back here).
typedef CFTypeRef IOHIDManagerRef, IOHIDDeviceRef, IOHIDElementRef, IOHIDValueRef;
EXPORT IOHIDManagerRef IOHIDManagerCreate(CFAllocatorRef a, uint32_t options)
{ return CFDictionaryCreateMutable(a, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); }
EXPORT void IOHIDManagerSetDeviceMatching(IOHIDManagerRef m, CFDictionaryRef matching) {}
EXPORT void IOHIDManagerSetDeviceMatchingMultiple(IOHIDManagerRef m, CFArrayRef multiple) {}
EXPORT void IOHIDManagerRegisterDeviceMatchingCallback(IOHIDManagerRef m, void *cb, void *ctx) {}
EXPORT void IOHIDManagerRegisterDeviceRemovalCallback(IOHIDManagerRef m, void *cb, void *ctx) {}
EXPORT void IOHIDManagerRegisterInputValueCallback(IOHIDManagerRef m, void *cb, void *ctx) {}
EXPORT void IOHIDManagerScheduleWithRunLoop(IOHIDManagerRef m, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT void IOHIDManagerUnscheduleFromRunLoop(IOHIDManagerRef m, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT IOReturn IOHIDManagerOpen(IOHIDManagerRef m, uint32_t options) { return kIOReturnSuccess; }
EXPORT IOReturn IOHIDManagerClose(IOHIDManagerRef m, uint32_t options) { return kIOReturnSuccess; }
EXPORT CFSetRef IOHIDManagerCopyDevices(IOHIDManagerRef m) { return NULL; }   /* no devices */
// Device/element/value accessors: there are no devices, so these are only reachable with NULL.
EXPORT Boolean IOHIDDeviceConformsTo(IOHIDDeviceRef d, uint32_t page, uint32_t usage) { return false; }
EXPORT CFArrayRef IOHIDDeviceCopyMatchingElements(IOHIDDeviceRef d, CFDictionaryRef matching, uint32_t options) { return NULL; }
EXPORT CFTypeRef IOHIDDeviceGetProperty(IOHIDDeviceRef d, CFStringRef key) { return NULL; }
EXPORT void IOHIDDeviceRegisterInputValueCallback(IOHIDDeviceRef d, void *cb, void *ctx) {}
EXPORT void IOHIDDeviceScheduleWithRunLoop(IOHIDDeviceRef d, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT void IOHIDDeviceUnscheduleFromRunLoop(IOHIDDeviceRef d, CFRunLoopRef rl, CFStringRef mode) {}
EXPORT CFIndex IOHIDElementGetLogicalMax(IOHIDElementRef e) { return 0; }
EXPORT CFIndex IOHIDElementGetLogicalMin(IOHIDElementRef e) { return 0; }
EXPORT uint32_t IOHIDElementGetUsage(IOHIDElementRef e) { return 0; }
EXPORT uint32_t IOHIDElementGetUsagePage(IOHIDElementRef e) { return 0; }
EXPORT IOHIDElementRef IOHIDValueGetElement(IOHIDValueRef v) { return NULL; }
EXPORT CFIndex IOHIDValueGetIntegerValue(IOHIDValueRef v) { return 0; }
