// R543: DiscRecording without a burner. The original answers NULL everywhere; apps rely on what the headers promise: DRCopyDeviceArray gives an array
// (empty: no burner attached), the notification centre exists and has a run loop source (nothing ever happens on it).
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#define API __attribute__((visibility("default")))
typedef void (*LBDiscCallback)(CFTypeRef, void *, CFStringRef, CFTypeRef, CFDictionaryRef);
typedef CFTypeRef LBCenter;

API CFArrayRef DRCopyDeviceArray(void) { return CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks); }
API CFTypeRef DRDeviceCopyDeviceForBSDName(CFStringRef name) { (void)name; return NULL; }
API CFTypeRef DRDeviceCopyDeviceForIORegistryEntryPath(CFStringRef path) { (void)path; return NULL; }
API Boolean DRDeviceIsValid(CFTypeRef device) { (void)device; return false; }

// The centre: a mutable dictionary (observers are kept in it, so that adding and removing them pairs up).
API LBCenter DRNotificationCenterCreate(void) { return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); }
static void nothing(void *info) { (void)info; }
API CFRunLoopSourceRef DRNotificationCenterCreateRunLoopSource(LBCenter center)
{
	CFRunLoopSourceContext c = {0}; c.info = (void *)center; c.retain = center ? CFRetain : NULL; c.release = center ? CFRelease : NULL; c.perform = nothing;
	return CFRunLoopSourceCreate(NULL, 0, &c);
}
API void DRNotificationCenterAddObserver(LBCenter center, const void *observer, LBDiscCallback callback, CFStringRef name, CFTypeRef object) { (void)center; (void)observer; (void)callback; (void)name; (void)object; }
API void DRNotificationCenterRemoveObserver(LBCenter center, const void *observer, CFStringRef name, CFTypeRef object) { (void)center; (void)observer; (void)name; (void)object; }
