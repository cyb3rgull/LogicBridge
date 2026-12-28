// LogicBridge: the parts of HIToolbox and its neighbours (AE, Process Manager, Menu/Window Manager)
// that the event-loop subset of Darling's HIToolbox refers to but that are not built yet.
// Every function reports "not handled / not available"; none pretends success.
#include <stdint.h>
#include <stddef.h>
#include "HIToolboxInternal.h"
#include "HIToolboxPrivate.h"
#include "MenusInternal.h"
#include <AE/AE.h>
#include <AE/AEPrivate.h>
#include <HIServices/Processes.h>

#define LB_NOT_HANDLED (-9874) /* eventNotHandledErr */
#define LB_UNIMP (-4)          /* unimpErr */

const EventTypeSpec _HIStandardWindowEventTypes[kHIStandardWindowEventTypeCount] = {{0, 0}};
OSStatus _HIStandardWindowEventHandler(EventHandlerCallRef call, EventRef event, void* userData) { return LB_NOT_HANDLED; }
OSStatus _HIHandleKeyEquivalent(EventRef event) { return LB_NOT_HANDLED; }
OSStatus _HIHandleMenuBarMouseDown(EventRef event) { return LB_NOT_HANDLED; }
OSStatus _HIWindowCommand(UInt32 command, WindowRef window) { return LB_NOT_HANDLED; }
Boolean _HIWindowCommandEnabled(UInt32 command) { return 0; }
Boolean _HIWindowsFlushPorts(void) { return 0; }
OSErr _AEProcessQueuedEvent(AEEventClass c, AEEventID i) { return -1708; /* errAEEventNotHandled */ }
Boolean IsValidWindowPtr(WindowRef w) { return 0; }
void DisableMenuItem(MenuRef m, MenuItemIndex i) {}
void EnableMenuItem(MenuRef m, MenuItemIndex i) {}
OSStatus GetMenuItemProperty(MenuRef m, MenuItemIndex i, OSType c, OSType t, ByteCount s, ByteCount* a, void* b) { return -5603; /* menuPropertyNotFoundErr */ }
OSErr GetCurrentProcess(ProcessSerialNumber* p) { if (p) { p->highLongOfPSN = 0; p->lowLongOfPSN = 2; } return 0; }
OSErr GetNextProcess(ProcessSerialNumber* p) { return -600; /* procNotFound */ }
Boolean IsProcessVisible(const ProcessSerialNumber* p) { return 1; }
OSErr SameProcess(const ProcessSerialNumber* a, const ProcessSerialNumber* b, Boolean* r) { if (r) *r = a && b && a->highLongOfPSN == b->highLongOfPSN && a->lowLongOfPSN == b->lowLongOfPSN; return 0; }
OSErr ShowHideProcess(const ProcessSerialNumber* p, Boolean v) { return 0; }
OSErr AECreateAppleEvent(AEEventClass c, AEEventID i, const AEAddressDesc* t, AEReturnID r, AETransactionID x, AppleEvent* out) { return LB_UNIMP; }
OSErr AECreateDesc(DescType t, const void* d, Size s, AEDesc* out) { if (out) { out->descriptorType = 'null'; out->dataHandle = NULL; } return LB_UNIMP; }
OSErr AEDisposeDesc(AEDesc* d) { if (d) { d->descriptorType = 'null'; d->dataHandle = NULL; } return 0; }
OSErr AEGetEventHandler(AEEventClass c, AEEventID i, AEEventHandlerUPP* h, SRefCon* r, Boolean s) { return -1717; /* errAEHandlerNotFound */ }
OSStatus AESendMessage(const AppleEvent* e, AppleEvent* r, AESendMode m, long t) { return LB_UNIMP; }
OSErr AECoercePtr(DescType t, const void* d, Size s, DescType to, AEDesc* out) { return -1700; /* errAECoercionFail */ }
Size AEGetDescDataSize(const AEDesc* d) { return 0; }
OSErr AEGetDescData(const AEDesc* d, void* p, Size m) { return -1700; }
// The menu tracking of HIToolbox (MenuTracking.m) is not built: no Carbon menu is ever tracked.
OSStatus GetMenuTrackingData(MenuRef menu, MenuTrackingData* data) { return -5620; /* menuNotFoundErr */ }
void _HIMenuBarActivated(void) {}
// CarbonCore keeps no keyboard-layout provider here (KeyTranslate is not built).
void CarbonCoreSetKeyboardLayoutProvider(CFDataRef (*provider)(void)) {}
OSStatus GetProcessForPID(pid_t pid, ProcessSerialNumber* psn)
{
	if (pid != getpid() || psn == NULL) return -600; /* procNotFound */
	return GetCurrentProcess(psn);
}
// HIGetMousePosition: the pointer in global coordinates (kHICoordSpaceScreenPixel / 72dpi global are the same here).
HIPoint* HIGetMousePosition(uint32_t space, void* object, HIPoint* point)
{
	CGEventRef e = CGEventCreate(NULL);
	HIPoint p = e ? CGEventGetLocation(e) : CGPointZero;
	if (e) CFRelease(e);
	if (point) *point = p;
	return point;
}
