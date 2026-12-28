/*
 LogicBridge: the Win32 backend of darling-cocotron's CoreGraphics (CoreGraphics.framework/Resources/Backends/Win32.backend).
 The window system is the host's lb_winsrv (outputs/LogicBridge/runtime/lb_winsrv.hpp): one Win32 window per
 toplevel, the window contents presented as BGRA pixels, input queued by the host and read here after the host
 wakes this process through a Mach port.

 Spaces: Win32 screen pixels are CoreGraphics' global space (origin at the main display's top-left corner, y
 down) at a backing scale of 1. Toplevel frames from the UI layer are in Cocoa's space (y up, origin at the main
 display's bottom-left corner).

 This file is GPL-3.0 like the darling-cocotron sources it builds on.
*/
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreGraphics/CoreGraphicsPrivate.h>
#import <CoreGraphics/CGSConnection.h>
#import <CoreGraphics/CGSWindow.h>
#import <CoreGraphics/CGSScreen.h>
#import <CoreGraphics/CGEventSource.h>
#import <CoreGraphics/CGSNativeConnection.h>
#import <CoreGraphics/CGSKeyboardLayout.h>
#import "DarlingUnicodeKeyLayout.h"
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <string.h>
#include <math.h>

// Native menus (AppKit backend, Win32Display.m): menu about to open (14) / item chosen (15), from the host.
void (*LBHostMenuEventHandler)(uint32_t type, uint64_t menu, uint32_t ident) = NULL;

// ---- the host window server (resolved from the host by the loader) ----
typedef struct {
	uint32_t type, window;
	double x, y, sx, sy;
	uint32_t button, clicks, keycode, repeat;
	uint64_t flags;
	double dx, dy;
	uint16_t chars[4]; uint32_t nchars;
	uint16_t unmod[4]; uint32_t nunmod;
	double fx, fy, fw, fh;
	uint64_t time_ns;
} lbws_event;
enum { kLbwsNone, kLbwsMouseMove, kLbwsMouseDown, kLbwsMouseUp, kLbwsScroll, kLbwsKeyDown, kLbwsKeyUp, kLbwsFlags,
	kLbwsFocus, kLbwsUnfocus, kLbwsClose, kLbwsFrame, kLbwsExpose, kLbwsMouseExit };
extern void lbws_init(uint32_t wake_port) __attribute__((weak_import));
extern uint32_t lbws_mouse_buttons(void) __attribute__((weak_import));
extern double lbws_double_click_interval(void) __attribute__((weak_import));
extern uint32_t lbws_screen_count(void);
extern void lbws_screen_frame(uint32_t index, double *frame, double *visible);
extern void lbws_screen_content_area(uint32_t index, double *area) __attribute__((weak_import));
extern uint64_t lbws_window_create(double x, double y, double w, double h, uint32_t style, uint32_t guest_id);
extern void lbws_window_destroy(uint64_t handle);
extern void lbws_window_set_frame(uint64_t handle, double x, double y, double w, double h);
extern void lbws_window_show(uint64_t handle, uint32_t mode);
extern void lbws_window_set_title(uint64_t handle, const char *utf8);
extern void lbws_window_set_decorated(uint64_t handle, uint32_t decorated) __attribute__((weak_import));
extern void lbws_window_set_chrome(uint64_t handle, uint32_t crop, uint32_t fixed) __attribute__((weak_import));
extern void lbws_window_present(uint64_t handle, const void *bytes, uint32_t width, uint32_t height, uint32_t rowBytes,
	int32_t x, int32_t y, int32_t w, int32_t h);
extern uint32_t lbws_next_event(lbws_event *out);
extern void lbws_mouse_location(double *x, double *y);
extern uint32_t lbws_key_symbol(uint32_t mac, uint32_t layer);
extern uint32_t lbws_compose(uint32_t base, uint32_t combining);
extern void lbws_keyboard_layout_name(char *out, uint32_t size);

// The 'uchr' layout of the current Windows keyboard layout, built by darling-cocotron's generator from
// what Windows types for each key and modifier layer.
static uint32_t win32Keysym(void *context, int carbonKey, unsigned layer)
{
	uint32_t s = lbws_key_symbol((uint32_t) carbonKey, layer);
	if (s & 0x40000000u) {
		uint32_t spacing = s & 0xFFFF;
		for (size_t i = 0; i < sizeof DarlingDeadKeys / sizeof DarlingDeadKeys[0]; i++)
			if (DarlingDeadKeys[i].spacing == spacing || (spacing == 0x5E && DarlingDeadKeys[i].keysym == 0xfe52) ||
			    (spacing == 0x7E && DarlingDeadKeys[i].keysym == 0xfe53) || (spacing == 0x27 && DarlingDeadKeys[i].keysym == 0xfe51) ||
			    (spacing == 0x22 && DarlingDeadKeys[i].keysym == 0xfe57))
				return DarlingDeadKeys[i].keysym;
		return 0;
	}
	return s;
}
static uint32_t win32Codepoint(void *context, uint32_t keysym)
{
	if ((keysym & 0xFF000000u) == 0x01000000u) return keysym & 0xFFFFFF;
	return keysym >= 0x20 && keysym < 0x100 ? keysym : 0;
}
static uint32_t win32Compose(void *context, uint32_t base, uint32_t combining) { return lbws_compose(base, combining); }

extern double lbws_screen_scale(uint32_t index) __attribute__((weak_import));
extern double lbws_screen_refresh_rate(uint32_t index) __attribute__((weak_import));

// Pixels per point: the backing scale factor of the screen and of every window. The host works in pixels; frames,
// sizes and mouse positions cross this file divided or multiplied by it. By default it is the scale Windows is set
// to (1.25 at 125 %); LB_BACKING_SCALE=<number> sets another one (1 = one point per pixel, 2 = the Retina layout).
double LBBackingScale(void)
{
	static double scale = 0;
	if (scale == 0) {
		const char *forced = getenv("LB_BACKING_SCALE");
		double value = forced != NULL ? atof(forced) : (lbws_screen_scale != NULL ? lbws_screen_scale(0) : 1.0);
		scale = (value >= 0.5 && value <= 4) ? value : 1.0;
	}
	return scale;
}

// The height of the primary screen in points.
static double primaryHeight(void)
{
	double frame[4] = {0, 0, 0, 0};
	lbws_screen_frame(0, frame, NULL);
	return frame[3] / LBBackingScale();
}

// AppKit (NSDisplay.m): the part of the main display that window content can use, in display coordinates (y down).
// On Windows a window's title bar and menu bar are drawn by the system above the content the guest asks for, so
// this is the work area less that strip - the counterpart of a Mac screen's area below the menu bar.
bool LBDisplayContentArea(CGRect *area)
{
	if (lbws_screen_content_area == NULL || getenv("LB_INWINDOW_MENU") != NULL)
		return false;
	double a[4] = {0, 0, 0, 0};
	lbws_screen_content_area(0, a);
	if (a[2] <= 0 || a[3] <= 0)
		return false;
	double s = LBBackingScale();
	*area = CGRectMake(a[0] / s, a[1] / s, a[2] / s, a[3] / s);
	return true;
}

@class CGSConnectionWin32;

@interface CGSWindowWin32 : CGSWindow {
	uint64_t _handle;
	NSString *_title;
	CGRect _screenRect; // the client area in screen pixels (y down)
	BOOL _shown;
	BOOL _focused;
	BOOL _unmanaged;
}
- (instancetype) initToplevelWithAttributes: (const CGSToplevelAttributes *) attributes
                                 connection: (CGSConnection *) connection
                                   windowID: (CGSWindowID) windowID;
- (void) hostEvent: (const lbws_event *) event;
@end

@interface CGSConnectionWin32 : CGSConnection {
	CFMachPortRef _wakePort;
	CFRunLoopSourceRef _wakeSource;
	uint32_t _buttons;
	CGPoint _lastLocation;
	CFAbsoluteTime _lastClickTime;
	int _clickCount;
	uint64_t _flags;
@private
	CGSWindowID _pressWindow[3];
	CGPoint _lastPressLocation;
	CGSWindowID _lastPressWindow;
	CGMouseButton _lastPressButton;
	int _pressCount[3];
	int64_t _pressNumber[3];
	int64_t _nextPressNumber;
}
@end

// ---------------------------------------------------------------- window

@implementation CGSWindowWin32

// A frame in points (y up) to the client area in screen pixels (y down), whole pixels.
static CGRect screenRectForFrame(CGRect frame)
{
	double ph = primaryHeight(), s = LBBackingScale();
	return CGRectMake(round(frame.origin.x * s), round((ph - frame.origin.y - frame.size.height) * s),
		fmax(round(frame.size.width * s), 1), fmax(round(frame.size.height * s), 1));
}

static CGRect frameForScreenRect(CGRect rect)
{
	double ph = primaryHeight(), s = LBBackingScale();
	return CGRectMake(rect.origin.x / s, ph - (rect.origin.y + rect.size.height) / s, rect.size.width / s, rect.size.height / s);
}

- (CGFloat) toplevelBackingScaleFactor
{
	return LBBackingScale();
}

// The backing store has the size of the client area in pixels.
- (CGSize) toplevelDeviceSizeForSize: (CGSize) size
{
	double s = LBBackingScale();
	if (fabs(size.width * s - _screenRect.size.width) < 1 && fabs(size.height * s - _screenRect.size.height) < 1)
		return _screenRect.size;
	return CGSizeMake(fmax(round(size.width * s), 1), fmax(round(size.height * s), 1));
}

- (CGRect) toplevelDeviceRectForFrame: (CGRect) frame
{
	return screenRectForFrame(frame);
}

- (CGRect) toplevelDeviceRectForRect: (CGRect) rect
{
	double s = LBBackingScale();
	return CGRectMake(rect.origin.x * s, rect.origin.y * s, rect.size.width * s, rect.size.height * s);
}

- (instancetype) initToplevelWithAttributes: (const CGSToplevelAttributes *) attributes
                                 connection: (CGSConnection *) connection
                                   windowID: (CGSWindowID) windowID
{
	self = [super initWithRegion: NULL connection: connection windowID: windowID];
	if (self == nil)
		return nil;
	_unmanaged = attributes->unmanaged;
	_screenRect = screenRectForFrame(attributes->frame);
	_handle = lbws_window_create(_screenRect.origin.x, _screenRect.origin.y, _screenRect.size.width,
		_screenRect.size.height, _unmanaged ? 0 : 1, (uint32_t) windowID);
	if (_handle == 0) {
		NSLog(@"CoreGraphics Win32 backend: the host could not create window %d", (int) windowID);
		[self release];
		return nil;
	}
	return self;
}

- (void) dealloc
{
	if (_handle != 0)
		lbws_window_destroy(_handle);
	[_title release];
	[super dealloc];
}

- (void) invalidate
{
	if (_handle != 0) {
		lbws_window_destroy(_handle);
		_handle = 0;
	}
	[super invalidate];
}

// LogicBridge: whether Windows draws its frame (title bar, buttons) around the window.
- (void) lbSetDecorated: (BOOL) decorated
{
	if (_handle != 0 && lbws_window_set_decorated != NULL)
		lbws_window_set_decorated(_handle, decorated ? 1 : 0);
}

// LogicBridge: the window draws its own title bar in the top `points` of its frame; Windows' frame replaces it (those
// rows are not shown). fixed: the window cannot be resized.
- (void) lbSetChromeCrop: (CGFloat) points fixed: (BOOL) fixed
{
	if (_handle != 0 && lbws_window_set_chrome != NULL)
		lbws_window_set_chrome(_handle, (uint32_t) lround(fmax(points, 0) * LBBackingScale()), fixed ? 1 : 0);
}

- (void *) nativeWindow
{
	return (void *) (uintptr_t) _handle;
}

- (CGError) orderWindow: (CGSWindowOrderingMode) place relativeTo: (CGSWindow *) window
{
	if (_handle == 0)
		return kCGErrorInvalidConnection;
	if (place == kCGSOrderOut) {
		lbws_window_show(_handle, 0);
		_shown = NO;
		return kCGSErrorSuccess;
	}
	if (!_shown) {
		CGSToplevelEvent ev = {.kind = kCGSToplevelEventWillShow, .rect = CGRectNull};
		[self postToplevelEvent: &ev];
	}
	// Unmanaged windows (menus, pop-ups) never take the focus from the window they belong to.
	lbws_window_show(_handle, _unmanaged ? 1 : 2);
	_shown = YES;
	return kCGSErrorSuccess;
}

- (CGError) moveTo: (const CGPoint *) point
{
	_screenRect.origin = *point;
	lbws_window_set_frame(_handle, _screenRect.origin.x, _screenRect.origin.y, _screenRect.size.width, _screenRect.size.height);
	return kCGSErrorSuccess;
}

- (CGError) setRegion: (CGSRegionRef) region
{
	return kCGErrorNotImplemented;
}

- (CGError) getRect: (CGRect *) outRect
{
	if (outRect == NULL)
		return kCGErrorIllegalArgument;
	*outRect = _screenRect;
	return kCGSErrorSuccess;
}

- (CGError) setProperty: (CFStringRef) key value: (CFTypeRef) value
{
	if (key == NULL || CFStringCompare(key, kCGSWindowTitle, 0) != kCFCompareEqualTo)
		return kCGErrorNotImplemented;
	if (value != NULL && CFGetTypeID(value) != CFStringGetTypeID())
		return kCGErrorTypeCheck;
	[_title release];
	_title = [(NSString *) value copy];
	const char *utf8 = [_title UTF8String];
	lbws_window_set_title(_handle, utf8 != NULL ? utf8 : "");
	return kCGSErrorSuccess;
}

- (CGError) getProperty: (CFStringRef) key value: (CFTypeRef *) value
{
	if (value == NULL)
		return kCGErrorIllegalArgument;
	if (key != NULL && CFStringCompare(key, kCGSWindowTitle, 0) == kCFCompareEqualTo) {
		*value = _title != nil ? CFRetain((CFTypeRef) _title) : NULL;
		return kCGSErrorSuccess;
	}
	return kCGErrorNotImplemented;
}

- (CGError) recreateToplevelWithAttributes: (const CGSToplevelAttributes *) attributes
{
	// One kind of Win32 window serves every attribute set; only the frame matters.
	return [self setToplevelFrame: attributes->frame];
}

- (CGError) setToplevelFrame: (CGRect) frame
{
	_screenRect = screenRectForFrame(frame);
	lbws_window_set_frame(_handle, _screenRect.origin.x, _screenRect.origin.y, _screenRect.size.width, _screenRect.size.height);
	return kCGSErrorSuccess;
}

- (CGError) setToplevelMinimumSize: (CGSize) minimum maximumSize: (CGSize) maximum
{
	return kCGSErrorSuccess;
}

- (CGRect) toplevelFrame
{
	return frameForScreenRect(_screenRect);
}

- (CGError) requestToplevelKeyboardFocus
{
	if (_shown && !_unmanaged)
		lbws_window_show(_handle, 2);
	return kCGSErrorSuccess;
}

- (BOOL) toplevelHoldsKeyboardFocus
{
	return _focused;
}

- (BOOL) presentBackingBytes: (const void *) bytes
                       width: (size_t) width
                      height: (size_t) height
                 bytesPerRow: (size_t) rowBytes
                      damage: (CGRect) damage
                      opaque: (BOOL) opaque
                       owner: (id) owner
{
	if (_handle == 0 || bytes == NULL || width == 0 || height == 0 || rowBytes < width * 4)
		return NO;
	CGRect part = CGRectIntersection(CGRectIntegral(damage), CGRectMake(0, 0, width, height));
	if (CGRectIsNull(part))
		return YES;
	// The surface's pixels are 32-bit little-endian, alpha first and premultiplied: BGRA in memory, as a
	// 32-bit top-down DIB has them.
	lbws_window_present(_handle, bytes, (uint32_t) width, (uint32_t) height, (uint32_t) rowBytes,
		(int32_t) part.origin.x, (int32_t) part.origin.y, (int32_t) part.size.width, (int32_t) part.size.height);
	return YES;
}

- (void) hostEvent: (const lbws_event *) e
{
	switch (e->type) {
	case kLbwsClose: {
		CGSToplevelEvent ev = {.kind = kCGSToplevelEventCloseRequested, .rect = CGRectNull};
		[self postToplevelEvent: &ev];
		_CGSPostWindowEvent(kCGSWindowEventCloseRequested, self.windowId, CGRectNull);
		break;
	}
	case kLbwsFocus:
	case kLbwsUnfocus: {
		_focused = e->type == kLbwsFocus;
		CGSToplevelEvent ev = {.kind = _focused ? kCGSToplevelEventFocusGained : kCGSToplevelEventFocusLost,
			.rect = CGRectNull};
		[self postToplevelEvent: &ev];
		_CGSPostWindowEvent(_focused ? kCGSWindowEventActivated : kCGSWindowEventDeactivated, self.windowId, CGRectNull);
		break;
	}
	case kLbwsFrame: {
		if (e->fw <= 0 || e->fh <= 0)
			break; // minimized
		CGRect rect = CGRectMake(e->fx, e->fy, e->fw, e->fh);
		if (CGRectEqualToRect(rect, _screenRect))
			break;
		BOOL resized = rect.size.width != _screenRect.size.width || rect.size.height != _screenRect.size.height;
		_screenRect = rect;
		CGSToplevelEvent ev = {.kind = kCGSToplevelEventFrameChanged, .rect = frameForScreenRect(rect), .resized = resized};
		[self postToplevelEvent: &ev];
		break;
	}
	default:
		break;
	}
}
@end

// ---------------------------------------------------------------- connection

static void wakeCallback(CFMachPortRef port, void *msg, CFIndex size, void *info)
{
	[(CGSConnectionWin32 *) info processPendingEvents];
}

@implementation CGSConnectionWin32

+ (BOOL) isAvailable
{
	return lbws_init != NULL;
}

- (instancetype) initWithConnectionID: (CGSConnectionID) connId
{
	self = [super initWithConnectionID: connId];
	if (self == nil)
		return nil;
	CFMachPortContext context = {.version = 0, .info = self};
	Boolean shouldFree = false;
	// A receive right only: with a send right CoreFoundation also watches the port for death with a
	// DISPATCH_SOURCE_TYPE_MACH_SEND source, which this platform's libdispatch has no Mach support for.
	// The host, in this task, sends with MAKE_SEND.
	mach_port_t port = MACH_PORT_NULL;
	if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port) == KERN_SUCCESS)
		_wakePort = CFMachPortCreateWithPort(kCFAllocatorDefault, port, wakeCallback, &context, &shouldFree);
	if (_wakePort == NULL) {
		NSLog(@"CoreGraphics Win32 backend: no Mach port for the window server's wake-ups");
		[self release];
		return nil;
	}
	_wakeSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _wakePort, 0);
	CFRunLoopAddSource(CFRunLoopGetMain(), _wakeSource, kCFRunLoopCommonModes);
	lbws_init((uint32_t) CFMachPortGetPort(_wakePort));
	return self;
}

- (void) dealloc
{
	if (_wakeSource != NULL) {
		CFRunLoopSourceInvalidate(_wakeSource);
		CFRelease(_wakeSource);
	}
	if (_wakePort != NULL) {
		CFMachPortInvalidate(_wakePort);
		CFRelease(_wakePort);
	}
	[super dealloc];
}

- (void *) nativeDisplay
{
	return NULL;
}

- (NSArray<CGSScreen *> *) buildScreens
{
	double frame[4], visible[4];
	lbws_screen_frame(0, frame, visible);
	CGSScreen *screen = [[CGSScreen new] autorelease];
	screen.displayID = 1;
	double scale = LBBackingScale();
	screen.bounds = CGRectMake(0, 0, frame[2] / scale, frame[3] / scale);
	screen.backingScale = scale;
	screen.nativeFrame = screen.bounds;
	screen.hasNativeFrame = YES;
	screen.name = @"Windows Display";
	screen.modes = [NSArray arrayWithObject: [NSDictionary dictionaryWithObjectsAndKeys:
		[NSNumber numberWithUnsignedInt: (unsigned) (frame[2] / scale)], @"Width",
		[NSNumber numberWithUnsignedInt: (unsigned) (frame[3] / scale)], @"Height",
		[NSNumber numberWithInt: 32], @"Depth",
		[NSNumber numberWithInt: (int) frame[2]], @"PixelWidth",
		[NSNumber numberWithInt: (int) frame[3]], @"PixelHeight",
		[NSNumber numberWithDouble: lbws_screen_refresh_rate != NULL ? lbws_screen_refresh_rate(0) : 0.0], @"RefreshRate",
		nil]];
	screen.currentMode = 0;
	return [NSArray arrayWithObject: screen];
}

- (CGSKeyboardLayout *) createKeyboardLayout
{
	DarlingKeyLayoutSource source = {.context = NULL, .keysym = win32Keysym, .codepoint = win32Codepoint, .compose = win32Compose};
	uint32_t length = 0;
	UCKeyboardLayout *data = DarlingCreateUnicodeKeyLayout(&source, &length);
	if (data == NULL)
		return nil;
	CGSKeyboardLayout *layout = [CGSKeyboardLayout new];
	[layout setLayout: data length: length];
	free(data);
	char name[128] = "";
	lbws_keyboard_layout_name(name, sizeof name);
	// "<ID suffix>\t<localized name>" (runtime/lb_winsrv.hpp): com.apple.keylayout.<ID suffix>
	NSArray *parts = [[NSString stringWithUTF8String: name] componentsSeparatedByString: @"\t"];
	layout.name = [parts objectAtIndex: 0];
	layout.fullName = [parts count] > 1 ? [parts objectAtIndex: 1] : layout.name;
	return layout;
}

- (CGPoint) mouseLocation
{
	double x = 0, y = 0;
	lbws_mouse_location(&x, &y);
	return CGPointMake(x / LBBackingScale(), y / LBBackingScale());
}

- (uint64_t) modifierFlags
{
	return _flags;
}

- (uint64_t) hardwareModifierFlags
{
	return _flags;
}

- (BOOL) reportsLiveMouseButtons
{
	return lbws_mouse_buttons != NULL;
}

- (BOOL) isMouseButtonDown: (CGMouseButton) button
{
	// The hardware state, as macOS reports it, not the state of the events read so far
	if (lbws_mouse_buttons != NULL && button < 3)
		return (lbws_mouse_buttons() & (1u << button)) != 0;
	return (_buttons & (1u << button)) != 0;
}

- (CGSWindow *) newToplevelWindowWithAttributes: (const CGSToplevelAttributes *) attributes
{
	CGSWindowID windowID = [self _allocateWindowID];
	CGSWindowWin32 *window = [[CGSWindowWin32 alloc] initToplevelWithAttributes: attributes
		connection: self
		windowID: windowID];
	if (window == nil)
		return nil;
	@synchronized (_windows) {
		[_windows setObject: window forKey: [NSNumber numberWithInt: windowID]];
	}
	[window release];
	return window;
}

- (CGSWindow *) newWindow: (CGSRegionRef) region
{
	// Region windows (CGSNewWindow) are toplevels of the size of the region's bounds.
	CGRect bounds = CGRectMake(0, 0, 1, 1);
	if (region != NULL)
		CGSRegionToRect(region, &bounds);
	CGSToplevelAttributes attributes = {.frame = bounds, .unmanaged = true};
	attributes.frame.origin.y = primaryHeight() - bounds.origin.y - bounds.size.height;
	return [self newToplevelWindowWithAttributes: &attributes];
}

+ (int) nativeConnectionKind
{
	return CGSNativeConnectionKindNone;
}

- (void) _postMouse: (const lbws_event *) e window: (CGSWindowID) windowID
{
	CGPoint location = CGPointMake(e->sx / LBBackingScale(), e->sy / LBBackingScale());
	CGEventType type;
	CGMouseButton button = e->button <= 2 ? (CGMouseButton) e->button : kCGMouseButtonLeft;
	int64_t clickState = -1;

	if (e->type == kLbwsMouseDown) {
		_buttons |= 1u << button;
		_pressWindow[button] = windowID;
		type = button == 0 ? kCGEventLeftMouseDown : button == 1 ? kCGEventRightMouseDown : kCGEventOtherMouseDown;
		// Use the original arrival time. A busy run loop can drain several
		// different presses together, often just after a move to a new control.
		CFAbsoluteTime now = (e->time_ns ? e->time_ns : mach_absolute_time()) / 1e9;
		double interval = lbws_double_click_interval ? lbws_double_click_interval() : 0.5;
		BOOL sameTarget = _lastPressWindow == windowID && _lastPressButton == button;
		BOOL nearby = hypot(location.x - _lastPressLocation.x, location.y - _lastPressLocation.y) < 4;
		BOOL recent = now >= _lastClickTime && now - _lastClickTime <= interval;
		if (sameTarget && _clickCount > 0 && _clickCount < INT32_MAX &&
		    (e->clicks >= 2 || (recent && nearby)))
			_clickCount++;
		else
			_clickCount = e->clicks >= 2 ? 2 : 1;
		_lastClickTime = now;
		_lastPressWindow = windowID;
		_lastPressLocation = location;
		_lastPressButton = button;
		_pressNumber[button] = ++_nextPressNumber;
		clickState = _pressCount[button] = _clickCount;
	} else if (e->type == kLbwsMouseUp) {
		_buttons &= ~(1u << button);
		type = button == 0 ? kCGEventLeftMouseUp : button == 1 ? kCGEventRightMouseUp : kCGEventOtherMouseUp;
		clickState = _pressCount[button];
	} else {
		// A popup or another native window can consume the release. Use
        // the button snapshot on this move, not the current hardware state:
        // the queue may already contain the end of a perfectly valid drag.
        // SetCapture keeps a real drag on its originating HWND outside its
        // bounds. Do not carry tracking to an unrelated window or button.
        if (e->button > kCGMouseButtonCenter)
            _buttons = 0;
        else {
            for (unsigned i = 0; i < 3; ++i)
                if (_pressWindow[i] != windowID)
                    _buttons &= ~(1u << i);
        }
        if (_buttons & (1u << button))
            type = button == 0 ? kCGEventLeftMouseDragged :
                   button == 1 ? kCGEventRightMouseDragged : kCGEventOtherMouseDragged;
        else
            type = kCGEventMouseMoved;
	}

	double dx = location.x - _lastLocation.x, dy = location.y - _lastLocation.y;
	_lastLocation = location;

	CGEventRef event = CGEventCreateMouseEvent(NULL, type, location, button);
	if (event == NULL)
		return;
	CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, button);
	// The mouse event number, as the window server sets it: each press starts a new number, and the drags and the
	// release that follow carry the number of their press (programs check it in their tracking loops: Logic's
	// MAToolKit controls stop tracking when the current event's number is no longer the press's).
	// Concurrent buttons have independent press/release pairs.
	int64_t number = type == kCGEventMouseMoved ? _nextPressNumber : _pressNumber[button];
	CGEventSetIntegerValueField(event, kCGMouseEventNumber, number);
	if (clickState >= 0)
		CGEventSetIntegerValueField(event, kCGMouseEventClickState, clickState);
	if (type == kCGEventMouseMoved || type == kCGEventLeftMouseDragged || type == kCGEventRightMouseDragged ||
	    type == kCGEventOtherMouseDragged) {
		CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, (int64_t) lround(dx));
		CGEventSetIntegerValueField(event, kCGMouseEventDeltaY, (int64_t) lround(dy));
		[self accumulateMouseDeltaX: dx y: dy];
	}
	CGEventSetFlags(event, (CGEventFlags) e->flags);
	if (windowID != 0) {
		CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
		CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
	}
	if (e->time_ns) CGEventSetTimestamp(event, e->time_ns);
	_CGSEventStreamPost(event);
}

- (void) _postScroll: (const lbws_event *) e window: (CGSWindowID) windowID
{
	// High-resolution wheels and touchpads send parts of a notch (a delta below 120). The exact amount goes into the
	// fixed-point deltas AppKit reads (NSEvent deltaX/Y, scrollingDeltaX/Y), as macOS does for an accelerated wheel;
	// the integer line deltas carry what has added up to whole lines, so no part of a notch is lost.
	static double restX, restY;
	restX += e->dx; restY += e->dy;
	int32_t linesX = (int32_t) trunc(restX), linesY = (int32_t) trunc(restY);
	restX -= linesX; restY -= linesY;
	CGEventRef event = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitLine, 2, linesY, linesX, 0);
	if (event == NULL)
		return;
	CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1, e->dy);
	CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2, e->dx);
	CGEventSetLocation(event, CGPointMake(e->sx / LBBackingScale(), e->sy / LBBackingScale()));
	CGEventSetFlags(event, (CGEventFlags) e->flags);
	if (windowID != 0) {
		CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
		CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
	}
	if (e->time_ns) CGEventSetTimestamp(event, e->time_ns);
	_CGSEventStreamPost(event);
}

- (void) _postKey: (const lbws_event *) e
{
	if (e->keycode == 0xFF && e->nchars == 0)
		return;
	CGKeyCode code = e->keycode == 0xFF ? 0 : (CGKeyCode) e->keycode;
	CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, e->type == kLbwsKeyDown);
	if (event == NULL)
		return;
	if (e->type == kLbwsFlags)
		CGEventSetType(event, kCGEventFlagsChanged);
	CGEventSetFlags(event, (CGEventFlags) e->flags);
	CGEventSetLocation(event, _lastLocation);
	if (e->type != kLbwsFlags) {
		if (e->nchars > 0)
			CGEventKeyboardSetUnicodeString(event, e->nchars, e->chars);
		if (e->repeat)
			CGEventSetIntegerValueField(event, kCGKeyboardEventAutorepeat, 1);
	}
	if (e->time_ns) CGEventSetTimestamp(event, e->time_ns);
	_CGSEventStreamPost(event);
}

- (void) processPendingEvents
{
	lbws_event e;
	static int trace = -1;
	if (trace < 0) trace = getenv("LB_TRACE_EVENTS") != NULL;
	while (lbws_next_event(&e)) {
		CGSWindowWin32 *window = (CGSWindowWin32 *) [self windowForId: (CGSWindowID) e.window];
		if (trace && e.type != kLbwsMouseMove)
			fprintf(stderr, "LB_EVENT host t=%.3f type=%u window=%u known=%d at=%g,%g screen=%g,%g button=%u delta=%g,%g lag=%.1fms\n", fmod(CFAbsoluteTimeGetCurrent(), 1000.0), e.type, (unsigned) e.window,
				window != nil, (double) e.x, (double) e.y, (double) e.sx, (double) e.sy, e.button, (double) e.dx, (double) e.dy,
				e.time_ns ? (double) (mach_absolute_time() - e.time_ns) / 1e6 : -1.0);
		switch (e.type) {
		case kLbwsMouseMove:
		case kLbwsMouseDown:
		case kLbwsMouseUp:
			[self _postMouse: &e window: e.window];
			break;
		case kLbwsScroll:
			[self _postScroll: &e window: e.window];
			break;
		case kLbwsKeyDown:
		case kLbwsKeyUp:
		case kLbwsFlags:
			_flags = e.flags;
			[self _postKey: &e];
			break;
		case 14: // kEvMenuOpen
		case 15: // kEvMenuCommand
			if (LBHostMenuEventHandler != NULL)
				LBHostMenuEventHandler(e.type, e.flags, e.button);
			break;
		default:
			if ([window isKindOfClass: [CGSWindowWin32 class]])
				[window hostEvent: &e];
			break;
		}
	}
}
@end

// ---- CoreGraphics names Logic 12 refers to that this CoreGraphics did not define (LogicBridge) ----
// Fonts and paths are Onyx2D objects here, not CF types: these IDs belong to no CF type, so no object matches them.
CFTypeID CGFontGetTypeID(void) { return (CFTypeID) 0x7FFF0101; }
CFTypeID CGPathGetTypeID(void) { return (CFTypeID) 0x7FFF0102; }
// Symbolic hot keys (the system-wide shortcuts of macOS: Spotlight, Mission Control, ...). Windows has no such table,
// so the list is empty. Signature as Logic 12 calls it (private SPI, read from the call site at Logic+0x9a9893):
// CGError CGSGetSymbolicHotKeyRepresentationList(int kind, size_t entrySize, uint32_t capacity, void *entries, uint32_t *count)
CGError CGSGetSymbolicHotKeyRepresentationList(int kind, size_t entrySize, uint32_t capacity, void *entries, uint32_t *count)
{
	if (count != NULL)
		*count = 0;
	return kCGErrorSuccess;
}

