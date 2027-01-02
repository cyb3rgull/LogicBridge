#pragma once
#ifndef LB_MENU_OPEN
#define LB_MENU_OPEN
#include <atomic>
inline std::atomic<bool> lb_menu_open{false}; // a menu is open and the guest's main thread waits for what is chosen in it
#endif
// LogicBridge: a minimal Win32 "window server" for the guest's CoreGraphics backend
// (darling-cocotron CGSConnectionWin32 / CGSWindowWin32, built from
// outputs/LogicBridge/darling/backend). Guest code calls these lbws_* functions
// (SysV ABI) through the host symbol table.
//
// * One UI thread owns every HWND and pumps their messages. Requests from guest
//   threads are synchronous (SendMessage to a message-only window).
// * Window contents arrive as top-down 32-bit BGRA (premultiplied) and are copied
//   into a per-window DIB section; WM_PAINT blits it.
// * Input is queued as lbws_event records; the guest is woken through a Mach port
//   (an empty message), then drains the queue with lbws_next_event().
// * Coordinates: physical client pixels, with CGS global geometry converted by lb_dpi.hpp.
#include <windows.h>
#include <windowsx.h>
#include <dwmapi.h>
#include <commctrl.h>
#pragma comment(lib, "dwmapi.lib")
#include <d3d11.h>
#include <dxgi1_2.h>
#include <dxgi1_3.h>
#include <d3dcompiler.h>
#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "dxgi.lib")
#pragma comment(lib, "d3dcompiler.lib")
#include <vector>
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <deque>
#include <functional>
#include <algorithm>
#include <memory>
#include <condition_variable>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include "lb_dpi.hpp"
#include "lb_backing_damage.hpp"

namespace lb_winsrv {
#define LB_SYSV __attribute__((sysv_abi))

// Event record shared with the guest backend (keep in sync with lbws.h there).
enum : std::uint32_t {
	kEvNone = 0, kEvMouseMove = 1, kEvMouseDown = 2, kEvMouseUp = 3, kEvScroll = 4, kEvKeyDown = 5,
	kEvKeyUp = 6, kEvFlags = 7, kEvFocus = 8, kEvUnfocus = 9, kEvClose = 10, kEvFrame = 11, kEvExpose = 12,
	kEvMouseExit = 13, kEvMenuOpen = 14, kEvMenuCommand = 15,   // flags: menu handle; button: item identifier
};
struct Event {
	std::uint32_t type, window;           // window: guest window id
	double x, y;                           // client position (pixels, top-left)
	double sx, sy;                         // screen position
	std::uint32_t button, clicks;          // 0 left, 1 right, 2 middle
	std::uint32_t keycode;                 // macOS virtual key code
	std::uint32_t repeat;
	std::uint64_t flags;                   // CGEventFlags
	double dx, dy;                         // wheel deltas (lines)
	std::uint16_t chars[4]; std::uint32_t nchars;
	std::uint16_t unmod[4]; std::uint32_t nunmod;
	double fx, fy, fw, fh;                 // kEvFrame: new content frame (screen)
	std::uint64_t time_ns;
};

struct Win {
	HWND hwnd = nullptr;
	std::uint32_t guest_id = 0;
    int level = 0;                         // AppKit window level; Win32 thread only
    std::uint32_t sheet_of = 0;            // guest_id of the window this one is a sheet of (it stands directly before it); Win32 thread only
	bool decorated = true;
	std::mutex pixels_lock;
	HBITMAP dib = nullptr; void* bits = nullptr; int bw = 0, bh = 0;
	bool tracking = false;
    UINT dpi = USER_DEFAULT_SCREEN_DPI;
    double cropPoints = 0;
    bool changingDpi = false;
    UINT preparedDpi = 0; // Target of a synchronous, already scaled SetWindowPos.
	HMENU menu = nullptr;                  // native menu bar (main windows)
	bool placed = false;                   // (see MaximizeInitialDocument)
	int top_gap = 0;                       // client rows between the menu bar and the guest's content (negative: rows of
	                                       // the guest's frame cut off at the top, see crop)
	int crop = 0;                          // rows at the top of the guest's window frame not shown: its own title bar,
	                                       // replaced by the Windows frame (lbws_window_set_chrome)
	bool plain = false;                    // a dialog: neither minimize nor maximize button (buttons_host.py)
	bool fixed = false;                    // not resizable: no sizing border or maximize button
	void* gpu = nullptr;                   // GpuWin (lb_gpu.hpp) once the guest composites this window on the GPU
	// A dragged edge (WM_SIZING): the size of the guest's frame it waits for (0: none), told by `sized`. told: the client area
	// (on the screen) the guest was given ahead of the window. late: the guest was too slow once; this drag goes on without waiting.
	std::atomic<int> want_w{0}, want_h{0};
	HANDLE sized = nullptr; RECT told{}; std::atomic<bool> late{false};
	// R548: a drag that goes on without waiting for the guest. show: the client area the window is about to get, for the next picture
	// (0: the one it has); shown: that of the last picture; fitted: the guest's picture is fitted to another size until its own is there.
	std::atomic<int> show_w{0}, show_h{0}, shown_w{0}, shown_h{0}; std::atomic<bool> fitted{false};
	std::atomic<std::uint32_t> takes{0};   // lbws_window_takes
	// R563: a size the program gave the window on screen. held: the guest's frame of that size, which the window waits for (0: none);
	// held_ready: it is there. The rest belongs to the window thread: the place of the window and what kMsgFrame found out about it.
	std::atomic<int> held_w{0}, held_h{0}; std::atomic<bool> held_ready{false};
	RECT held{}; UINT held_dpi = 0; int held_cw = 0, held_ch = 0;
};

struct State {
	std::once_flag once;
	HANDLE ready = nullptr;
	DWORD thread_id = 0;
	HWND msg_window = nullptr;
	std::mutex lock;
	std::unordered_map<std::uint64_t, Win*> windows;
	std::unordered_map<HWND, Win*> by_hwnd;
	std::deque<Event> queue;
	std::uint32_t wake_port = 0;
	std::atomic<bool> wake_pending{false};
	// The mouse buttons as the window thread last saw them (bit 0 left, 1 right, 2 middle), at once and independent of
	// how far the guest has read its event queue: CGEventSourceButtonState/+[NSEvent pressedMouseButtons] report the
	// hardware state on macOS, and tracking loops poll it.
	std::atomic<std::uint32_t> buttons{0};
    // Last window-routed point (wire units). The queue lock protects the pair.
    double postedPointerX = 0, postedPointerY = 0;
    HWND press_owner = nullptr; // Only accessed by the Win32 window thread.
    HWND lent_focus = nullptr;  // The same. The guest's window whose focus a window of a Windows plug-in has: for the guest it keeps it.
	std::uint64_t next_handle = 1;
	HANDLE menu_ready = nullptr;          // set by the guest when it has refreshed an opening menu
	std::atomic<bool> menu_tracking{false};
	std::atomic<std::uint32_t> stat_paints{0}, stat_presents{0}; std::atomic<std::uint64_t> stat_paint_us{0}; ULONGLONG stat_since = 0;
	std::atomic<bool> in_popup{false};    // the guest's main thread is waiting inside MenuPopup
	HBRUSH menu_back = nullptr, menu_hot = nullptr;
};
inline State& S() { static State s; return s; }

inline LRESULT CALLBACK MenuClickHook(int code, WPARAM wp, LPARAM lp);
inline void MenuHook() { static HHOOK hook = SetWindowsHookExW(WH_MSGFILTER, MenuClickHook, nullptr, GetCurrentThreadId()); (void) hook; } // window thread; it is called in menus and dialogs only
constexpr UINT kMsgMenu = WM_APP + 7, kMsgPopup = WM_APP + 8, kMsgDecorate = WM_APP + 9, kMsgChrome = WM_APP + 41;
constexpr UINT kMsgOrder = WM_APP + 42, kMsgWindowFocus = WM_APP + 43, kMsgPointerHold = WM_APP + 44, kMsgCall = WM_APP + 45, kMsgCursor = WM_APP + 46;
// A plug-in's work on this thread, asked for by another one. The answer to the message comes first: COM refuses calls to other
// programs (licence services, web views) within a message that somebody waits for. The caller waits for `done` instead.
struct PlugInCall { void (*f)(void*); void* p; HANDLE done; std::atomic<bool> taken{false}; };
inline void RunPlugIn(PlugInCall* c) { c->taken = true; ReplyMessage(0); c->f(c->p); SetEvent(c->done); }

constexpr UINT kMsgCreate = WM_APP + 1, kMsgDestroy = WM_APP + 2, kMsgFrame = WM_APP + 3,
	kMsgShow = WM_APP + 4, kMsgTitle = WM_APP + 5, kMsgInvalidate = WM_APP + 6;

inline std::uint64_t NowNs()
{
	LARGE_INTEGER c, f; QueryPerformanceCounter(&c); QueryPerformanceFrequency(&f);
	return static_cast<std::uint64_t>(static_cast<long double>(c.QuadPart) * 1e9L / f.QuadPart);
}

// Darwin wake-up: an empty Mach message to the guest's port.
inline void Wake()
{
	auto& s = S();
	if (s.wake_port == 0 || s.wake_pending.exchange(true)) return;
	darling_mach_msg_header h{};
	h.msgh_bits = 19; // MACH_MSGH_BITS(COPY_SEND, 0): Init() added the send right (the emulation cannot MAKE_SEND in a send)
	h.msgh_size = sizeof(h);
	h.msgh_remote_port = s.wake_port;
	const auto result = darling_windows_mach_msg(&h, darling_mach_send_msg | darling_mach_send_timeout, sizeof(h), 0, 0, 0, 0);
	// A wake-up that could not be queued must not stay "pending": no later event would ever send another one.
	if (result != 0) s.wake_pending = false;
	static const bool trace = std::getenv("LB_TRACE_EVENTS") != nullptr;
	if (trace) std::fprintf(stderr, "LB_EVENT wake port=%u mach_msg=0x%x\n", s.wake_port, static_cast<unsigned>(result));
}
// Only explicitly enabled, inactive local fixture desktops substitute the point
// delivered by their own window messages for the unavailable physical cursor.
inline bool UsePostedPointerPosition()
{
    static const bool enabled = [] {
        const char* value = std::getenv("LB_TEST_POSTED_POINTER");
        return value && std::strcmp(value, "1") == 0;
    }();
    if (!enabled) return false;
    HDESK desktop = GetThreadDesktop(GetCurrentThreadId());
    wchar_t name[256]{};
    BOOL active = TRUE;
    return desktop && GetUserObjectInformationW(desktop, UOI_NAME, name, sizeof(name), nullptr)
        && std::wcsncmp(name, L"LB-Test-", 8) == 0
        && GetUserObjectInformationW(desktop, UOI_IO, &active, sizeof(active), nullptr) && !active;
}

// Called with the queue lock held, so the pair and event ingress are coherent.
inline void RememberPostedPointer(const Event& e)
{
    if (e.type == kEvMouseMove || e.type == kEvMouseDown || e.type == kEvMouseUp || e.type == kEvScroll) {
        S().postedPointerX = e.sx;
        S().postedPointerY = e.sy;
    }
}

inline void Push(const Event& e)
{
    {
        std::lock_guard l(S().lock);
        RememberPostedPointer(e);
        auto& pending=S().queue;
        // A window can be created, decorated, placed and resized before
        // AppKit runs again. Replaying a superseded size makes the delegate
        // resize the document back to its initial size. Keep only the final
        // frame in each batch, never crossing an input or focus boundary.
        if (e.type==kEvFrame) {
            for (auto it=pending.end();it!=pending.begin();) {
                --it;
                if (it->type!=kEvFrame) break;
                if (it->window==e.window) { pending.erase(it); break; }
            }
        }
        pending.push_back(e);
    }
	Wake();
}

// ------------------------------------------------------------------ keyboard
// Windows virtual key -> macOS virtual key code (kVK_*), for the U.S. layout and for keys that are the same in all.
inline std::uint32_t MacKeyCodeUS(WPARAM vk)
{
	static const struct { WPARAM vk; std::uint32_t mac; } map[] = {
		{'A', 0x00}, {'S', 0x01}, {'D', 0x02}, {'F', 0x03}, {'H', 0x04}, {'G', 0x05}, {'Z', 0x06}, {'X', 0x07},
		{'C', 0x08}, {'V', 0x09}, {'B', 0x0B}, {'Q', 0x0C}, {'W', 0x0D}, {'E', 0x0E}, {'R', 0x0F}, {'Y', 0x10},
		{'T', 0x11}, {'1', 0x12}, {'2', 0x13}, {'3', 0x14}, {'4', 0x15}, {'6', 0x16}, {'5', 0x17}, {VK_OEM_PLUS, 0x18},
		{'9', 0x19}, {'7', 0x1A}, {VK_OEM_MINUS, 0x1B}, {'8', 0x1C}, {'0', 0x1D}, {VK_OEM_6, 0x1E}, {'O', 0x1F},
		{'U', 0x20}, {VK_OEM_4, 0x21}, {'I', 0x22}, {'P', 0x23}, {VK_RETURN, 0x24}, {'L', 0x25}, {'J', 0x26},
		{VK_OEM_7, 0x27}, {'K', 0x28}, {VK_OEM_1, 0x29}, {VK_OEM_5, 0x2A}, {VK_OEM_COMMA, 0x2B}, {VK_OEM_2, 0x2C},
		{'N', 0x2D}, {'M', 0x2E}, {VK_OEM_PERIOD, 0x2F}, {VK_TAB, 0x30}, {VK_SPACE, 0x31}, {VK_OEM_3, 0x32},
		{VK_BACK, 0x33}, {VK_ESCAPE, 0x35}, {VK_DECIMAL, 0x41}, {VK_MULTIPLY, 0x43}, {VK_ADD, 0x45},
		{VK_DIVIDE, 0x4B}, {VK_SUBTRACT, 0x4E}, {VK_NUMPAD0, 0x52}, {VK_NUMPAD1, 0x53}, {VK_NUMPAD2, 0x54},
		{VK_NUMPAD3, 0x55}, {VK_NUMPAD4, 0x56}, {VK_NUMPAD5, 0x57}, {VK_NUMPAD6, 0x58}, {VK_NUMPAD7, 0x59},
		{VK_NUMPAD8, 0x5B}, {VK_NUMPAD9, 0x5C}, {VK_F5, 0x60}, {VK_F6, 0x61}, {VK_F7, 0x62}, {VK_F3, 0x63},
		{VK_F8, 0x64}, {VK_F9, 0x65}, {VK_F11, 0x67}, {VK_F10, 0x6D}, {VK_F12, 0x6F}, {VK_INSERT, 0x72},
		{VK_HOME, 0x73}, {VK_PRIOR, 0x74}, {VK_DELETE, 0x75}, {VK_F4, 0x76}, {VK_END, 0x77}, {VK_F2, 0x78},
		{VK_NEXT, 0x79}, {VK_F1, 0x7A}, {VK_LEFT, 0x7B}, {VK_RIGHT, 0x7C}, {VK_DOWN, 0x7D}, {VK_UP, 0x7E},
		{VK_LSHIFT, 0x38}, {VK_RSHIFT, 0x3C}, {VK_SHIFT, 0x38}, {VK_LCONTROL, 0x37}, {VK_RCONTROL, 0x36},
		{VK_CONTROL, 0x37}, {VK_LMENU, 0x3A}, {VK_RMENU, 0x3D}, {VK_MENU, 0x3A}, {VK_LWIN, 0x3B}, {VK_RWIN, 0x3E},
		{VK_CAPITAL, 0x39},
	};
	for (const auto& m : map) if (m.vk == vk) return m.mac;
	return 0xFF;
}
// A macOS key code names the PLACE of a key, whatever the layout types there: on a German keyboard the key between T and
// U is code 16 and types Z. Windows' virtual keys of the letters, digits and signs follow the layout instead, so these go
// by way of the scan code (Logic's Musical Typing plays by place, and its key command sets name some keys by place).
struct KeyPlaces { HKL of = nullptr; std::uint32_t mac[256]{}; WPARAM vk[256]{}; };
inline KeyPlaces PlacesIn(HKL hkl)
{
	KeyPlaces k; k.of = hkl;
	static const std::uint8_t places[0x36] = { // scan code -> kVK_ANSI_*, 0xFF: none of these keys
		0xFF, 0xFF, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D, 0x1B, 0x18, 0xFF, 0xFF,
		0x0C, 0x0D, 0x0E, 0x0F, 0x11, 0x10, 0x20, 0x22, 0x1F, 0x23, 0x21, 0x1E, 0xFF, 0xFF, 0x00, 0x01,
		0x02, 0x03, 0x05, 0x04, 0x26, 0x28, 0x25, 0x29, 0x27, 0x32, 0xFF, 0x2A, 0x06, 0x07, 0x08, 0x09,
		0x0B, 0x2D, 0x2E, 0x2B, 0x2F, 0x2C};
	// The key beside the left Shift that U.S. keyboards do not have: macOS gives it the code of the U.S. key above Tab, and that one is kVK_ISO_Section then.
	const unsigned lang = static_cast<unsigned>(reinterpret_cast<std::uintptr_t>(hkl) & 0xFFFF);
	const bool iso = lang != 0x0409 && lang != 0x0411 && lang != 0x0412 && lang != 0x0804 && lang != 0x0404;
	for (unsigned vk = 0; vk < 256; ++vk) {
		k.mac[vk] = MacKeyCodeUS(vk);
		const bool typing = (vk >= '0' && vk <= '9') || (vk >= 'A' && vk <= 'Z') || (vk >= VK_OEM_1 && vk <= VK_OEM_3) || (vk >= VK_OEM_4 && vk <= VK_OEM_8) || vk == VK_OEM_102;
		if (!typing) continue;
		const UINT scan = MapVirtualKeyExW(vk, MAPVK_VK_TO_VSC, hkl);
		if (scan == 0x56) k.mac[vk] = iso ? 0x32 : 0x0A;
		else if (scan == 0x29 && iso) k.mac[vk] = 0x0A;
		else if (scan > 0 && scan < sizeof(places) && places[scan] != 0xFF) k.mac[vk] = places[scan];
	}
	for (unsigned vk = 255; vk > 0; --vk) // the first key counts
		if (vk != VK_SHIFT && vk != VK_CONTROL && vk != VK_MENU && k.mac[vk] < 256) k.vk[k.mac[vk]] = vk;
	k.vk[0xFF] = 0;
	return k;
}
inline KeyPlaces Places()
{
	const HKL hkl = GetKeyboardLayout(S().thread_id);
	static std::mutex mutex; static KeyPlaces known; static bool made = false;
	std::lock_guard lock(mutex);
	if (!made || known.of != hkl) { known = PlacesIn(hkl); made = true; }
	return known;
}
inline std::uint32_t MacKeyCode(WPARAM vk) { return vk < 256 ? Places().mac[vk] : 0xFF; }
// The characters macOS gives keys that type nothing (NSEvent.h's NS*FunctionKey, Unicode private use area) and the
// keys whose character differs from Windows (Backspace is DEL, the keypad's Enter is ETX). 0: as Windows types it.
inline std::uint16_t MacFunctionKeyChar(WPARAM vk, LPARAM lp)
{
	if (vk >= VK_F1 && vk <= VK_F24) return static_cast<std::uint16_t>(0xF704 + (vk - VK_F1));
	switch (vk) {
	case VK_UP: return 0xF700; case VK_DOWN: return 0xF701; case VK_LEFT: return 0xF702; case VK_RIGHT: return 0xF703;
	case VK_INSERT: return 0xF746; /* NSHelpFunctionKey: the Mac keyboard's Help key sits where Insert is */
	case VK_DELETE: return 0xF728; case VK_HOME: return 0xF729; case VK_END: return 0xF72B;
	case VK_PRIOR: return 0xF72C; case VK_NEXT: return 0xF72D; case VK_CLEAR: return 0xF739;
	case VK_SNAPSHOT: return 0xF72E; case VK_SCROLL: return 0xF72F; case VK_PAUSE: return 0xF730;
	case VK_BACK: return 0x7F;
	case VK_RETURN: return (lp & (1 << 24)) ? 0x03 : 0;
	default: return 0;
	}
}
// Modifier flags. Windows users press Ctrl for shortcuts, so Ctrl is Command;
// Alt is Option and the Windows key is Control.
inline std::uint64_t Flags()
{
	std::uint64_t f = 0;
	if (GetKeyState(VK_SHIFT) & 0x8000) f |= 0x00020000;   // kCGEventFlagMaskShift
	if (GetKeyState(VK_CONTROL) & 0x8000) f |= 0x00100000; // kCGEventFlagMaskCommand
	if (GetKeyState(VK_MENU) & 0x8000) f |= 0x00080000;    // kCGEventFlagMaskAlternate
	if ((GetKeyState(VK_LWIN) | GetKeyState(VK_RWIN)) & 0x8000) f |= 0x00040000; // Control
	if (GetKeyState(VK_CAPITAL) & 1) f |= 0x00010000;      // AlphaShift
	return f;
}

// Only the window thread reads/writes this private state. The queue's own
// WM_KEYDOWN/UP pairs have no scan code and do not update the OS key table.
inline BYTE postedModifierKeys[256]{};
inline bool postedModifierEligible = false;
inline bool postedAltAlone = false;
inline bool g_alt_alone = false;

// This private queue test opts into its own modifier state. The desktop guard
// is shared with the existing posted-pointer model; physical input is unchanged.
inline bool PostedModifiersRequested()
{
    static const bool enabled = [] {
        const char* mode = std::getenv("LB_TEST_POSTED_MODIFIERS");
        const char* queue = std::getenv("LB_BACKGROUND_CONTROL");
        const char* pointer = std::getenv("LB_TEST_POSTED_POINTER");
        return mode && std::strcmp(mode, "1") == 0 && queue && std::strcmp(queue, "1") == 0
            && pointer && std::strcmp(pointer, "1") == 0 && !std::getenv("LB_REAL_INPUT");
    }();
    return enabled;
}

inline bool UsePostedModifiers()
{
    const bool eligible = PostedModifiersRequested() && UsePostedPointerPosition();
    if (!eligible && postedModifierEligible) {
        std::memset(postedModifierKeys, 0, sizeof(postedModifierKeys));
        postedAltAlone = false;
        static bool reported = false;
        if (!reported) {
            reported = true;
            std::fprintf(stderr, "LB_TEST_POSTED_MODIFIERS eligibility_lost=1 private_state_cleared=1\n");
        }
    }
    postedModifierEligible = eligible;
    return eligible;
}

// Report only when a pointer message or a recognized posted key actually
// uses the private model. At most one activation and one loss per process.
inline void ReportPostedModifiersActive()
{
    static bool reported = false;
    if (!reported) {
        reported = true;
        std::fprintf(stderr, "LB_TEST_POSTED_MODIFIERS active=1\n");
    }
}

// Only the explicitly opted-in queue's exact scan-code-free pairs are
// synthetic attempts. A denied attempt must never reach native key handling.
enum class KeyModifierMode { Native, Posted, Denied };
inline KeyModifierMode ModifierModeForKey(bool down, LPARAM lp)
{
    const bool eligible = UsePostedModifiers();
    if (!PostedModifiersRequested() || static_cast<std::uint32_t>(lp) != (down ? 1u : 0xC0000001u))
        return KeyModifierMode::Native;
    if (!eligible) {
        static bool reported = false;
        if (!reported) {
            reported = true;
            std::fprintf(stderr, "LB_TEST_POSTED_MODIFIERS denied_key=1\n");
        }
        return KeyModifierMode::Denied;
    }
    ReportPostedModifiersActive();
    return KeyModifierMode::Posted;
}

inline void UpdatePostedModifierKey(WPARAM vk, bool down)
{
    switch (vk) {
    case VK_SHIFT: vk = VK_LSHIFT; break;
    case VK_CONTROL: vk = VK_LCONTROL; break;
    case VK_MENU: vk = VK_LMENU; break;
    }
    switch (vk) {
    case VK_LSHIFT: case VK_RSHIFT: case VK_LCONTROL: case VK_RCONTROL:
    case VK_LMENU: case VK_RMENU: case VK_LWIN: case VK_RWIN:
        postedModifierKeys[vk] = down ? 0x80 : 0;
        break;
    case VK_CAPITAL:
        if (down && !(postedModifierKeys[vk] & 0x80)) postedModifierKeys[vk] ^= 1;
        postedModifierKeys[vk] = (postedModifierKeys[vk] & 1) | (down ? 0x80 : 0);
        break;
    }
    postedModifierKeys[VK_SHIFT] = postedModifierKeys[VK_LSHIFT] | postedModifierKeys[VK_RSHIFT];
    postedModifierKeys[VK_CONTROL] = postedModifierKeys[VK_LCONTROL] | postedModifierKeys[VK_RCONTROL];
    postedModifierKeys[VK_MENU] = postedModifierKeys[VK_LMENU] | postedModifierKeys[VK_RMENU];
}

inline std::uint64_t PostedModifierFlags()
{
    std::uint64_t flags = 0;
    if (postedModifierKeys[VK_SHIFT] & 0x80) flags |= 0x00020000;
    if (postedModifierKeys[VK_CONTROL] & 0x80) flags |= 0x00100000;
    if (postedModifierKeys[VK_MENU] & 0x80) flags |= 0x00080000;
    if ((postedModifierKeys[VK_LWIN] | postedModifierKeys[VK_RWIN]) & 0x80) flags |= 0x00040000;
    if (postedModifierKeys[VK_CAPITAL] & 1) flags |= 0x00010000;
    return flags;
}

inline bool& AltAloneState(bool posted)
{
    return posted ? postedAltAlone : g_alt_alone;
}

// Alt pressed/released alone opens the native menu. The private queue and
// physical path keep independent pending releases across eligibility changes.
inline bool AltReleasedAlone(bool posted, WPARAM vk, bool down, LPARAM lp)
{
    bool& alone = AltAloneState(posted);
    if (vk != VK_MENU) {
        if (down) alone = false;
        return false;
    }
    if (down) {
        if (!(lp & (1 << 30))) alone = true;
        return false;
    }
    const bool releasedAlone = alone;
    alone = false;
    return releasedAlone;
}

inline std::uint64_t PointerModifierFlags(WPARAM wp, bool cancelsAlt = false)
{
    const bool posted = UsePostedModifiers();
    if (cancelsAlt) AltAloneState(posted) = false;
    if (!posted) return Flags();
    ReportPostedModifiersActive();
    // The pointer message carries Shift and Control independently of key events.
    std::uint64_t flags = PostedModifierFlags() & ~0x00120000ull;
    if (wp & MK_SHIFT) flags |= 0x00020000;
    if (wp & MK_CONTROL) flags |= 0x00100000;
    return flags;
}

inline std::uint64_t KeyModifierFlags(bool posted)
{
    return posted ? PostedModifierFlags() : Flags();
}

inline void ModifierKeyboardState(BYTE (&state)[256], bool posted)
{
    if (posted) std::memcpy(state, postedModifierKeys, sizeof(state));
    else GetKeyboardState(state);
}

// Told on the window thread when a window is there (true) and before it goes (false): lb_drop.hpp makes it a drop target of Windows.
inline void (*&WindowMadeOrGone())(Win*, bool) { static void (*f)(Win*, bool) = nullptr; return f; }
// Files another program asks to be opened (WM_COPYDATA from the starter): answers whether they were taken.
inline bool (*&FilesHanded())(Win*, const COPYDATASTRUCT*) { static bool (*f)(Win*, const COPYDATASTRUCT*) = nullptr; return f; }
inline Win* FindHwnd(HWND h) { std::lock_guard l(S().lock); auto it = S().by_hwnd.find(h); return it == S().by_hwnd.end() ? nullptr : it->second; }

// Opt-in passive trace for manual interaction. Never poll for keyboard input,
// synthesize events, force focus, query titles, or capture window contents.
inline bool ManualTrace()
{
    static const bool enabled = std::getenv("LB_MANUAL_TRACE") != nullptr;
    return enabled;
}

inline void TraceWindow(Win* w, const char* action, int detail = 0)
{
    if (!ManualTrace()) return;
    RECT rect{};
    GetWindowRect(w->hwnd, &rect);
    std::fprintf(stderr, "LB_WINDOW_PATH ns=%llu w=%u hwnd=%llu op=%s detail=%d focus=%d capture=%d held=%u rect=%ld,%ld,%ld,%ld\n",
        (unsigned long long)NowNs(), w->guest_id, (unsigned long long)(uintptr_t)w->hwnd, action, detail,
        GetFocus()==w->hwnd, GetCapture()==w->hwnd, S().buttons.load(), rect.left, rect.top,
        rect.right-rect.left, rect.bottom-rect.top);
}

// A native tracking loop can consume WM_*BUTTONUP. Stop the live
// pressed-button query on loss of ownership, without dispatching a click
// or releasing capture that now belongs to another window.
// The pointer the guest wants over its windows. Made ones are kept by their contents: an application makes the same few again and again.
inline std::atomic<HCURSOR>& GuestCursor() { static std::atomic<HCURSOR> c{LoadCursorW(nullptr, IDC_ARROW)}; return c; }
inline HCURSOR NamedCursor(const char* name)
{
	const std::string n = name ? name : "";
	auto has = [&](const char* part) { return n.find(part) != std::string::npos; };
	LPCWSTR id = IDC_ARROW;
	if (has("IBeam")) id = IDC_IBEAM;
	else if (has("crosshair")) id = IDC_CROSS;
	else if (has("pointingHand") || has("openHand")) id = IDC_HAND;
	else if (has("closedHand")) id = IDC_SIZEALL;
	else if (has("NorthWestSouthEast") || has("NorthWest") || has("SouthEast")) id = IDC_SIZENWSE;
	else if (has("NorthEastSouthWest") || has("NorthEast") || has("SouthWest")) id = IDC_SIZENESW;
	else if (has("resizeUp") || has("resizeDown")) id = IDC_SIZENS;
	else if (has("resizeLeft") || has("resizeRight")) id = IDC_SIZEWE;
	else if (has("NotAllowed")) id = IDC_NO;
	else if (has("busy")) id = IDC_APPSTARTING;
	return LoadCursorW(nullptr, id);
}
inline HCURSOR MadeCursor(const std::uint32_t* px, std::uint32_t w, std::uint32_t h, std::int32_t hx, std::int32_t hy)
{
	if (!px || w == 0 || h == 0 || w > 256 || h > 256) return nullptr;
	std::uint64_t key = 1469598103934665603ull;
	auto mix = [&](std::uint64_t v) { key = (key ^ v) * 1099511628211ull; };
	mix(w); mix(h); mix(static_cast<std::uint32_t>(hx)); mix(static_cast<std::uint32_t>(hy));
	for (std::size_t i = 0; i < static_cast<std::size_t>(w) * h; ++i) mix(px[i]);
	static std::mutex m; static std::map<std::uint64_t, HCURSOR> made; std::lock_guard l(m);
	if (auto it = made.find(key); it != made.end()) return it->second;
	if (made.size() >= 512) return nullptr;
	BITMAPV5HEADER b{}; b.bV5Size = sizeof b; b.bV5Width = static_cast<LONG>(w); b.bV5Height = -static_cast<LONG>(h); b.bV5Planes = 1; b.bV5BitCount = 32;
	b.bV5Compression = BI_BITFIELDS; b.bV5RedMask = 0xFF0000; b.bV5GreenMask = 0xFF00; b.bV5BlueMask = 0xFF; b.bV5AlphaMask = 0xFF000000;
	void* bits = nullptr; HDC screen = GetDC(nullptr); HBITMAP color = CreateDIBSection(screen, reinterpret_cast<BITMAPINFO*>(&b), DIB_RGB_COLORS, &bits, nullptr, 0); ReleaseDC(nullptr, screen);
	const std::vector<std::uint8_t> none(static_cast<std::size_t>((w + 15) / 16 * 2) * h, 0); HBITMAP mask = CreateBitmap(static_cast<int>(w), static_cast<int>(h), 1, 1, none.data());
	HCURSOR c = nullptr;
	if (color && bits && mask) {
		// (the guest's colours are multiplied with the alpha, Windows wants them plain)
		auto* out = static_cast<std::uint32_t*>(bits);
		for (std::size_t i = 0; i < static_cast<std::size_t>(w) * h; ++i) {
			const std::uint32_t p = px[i], a = p >> 24; auto plain = [&](int shift) { return a ? std::min<std::uint32_t>(255, ((p >> shift & 255) * 255 + a / 2) / a) : 0u; };
			out[i] = a << 24 | plain(16) << 16 | plain(8) << 8 | plain(0);
		}
		ICONINFO info{}; info.fIcon = FALSE; info.xHotspot = static_cast<DWORD>(std::clamp<int>(hx, 0, static_cast<int>(w) - 1)); info.yHotspot = static_cast<DWORD>(std::clamp<int>(hy, 0, static_cast<int>(h) - 1));
		info.hbmMask = mask; info.hbmColor = color; c = reinterpret_cast<HCURSOR>(CreateIconIndirect(&info));
	}
	if (color) DeleteObject(color); if (mask) DeleteObject(mask);
	if (c) made[key] = c;
	return c;
}
inline void SetPointerHold(bool on);
inline void ForgetPress(HWND h)
{
    if (S().press_owner == h) {
        SetPointerHold(false);
        S().press_owner = nullptr;
        S().buttons.store(0);
    }
}

// The pointer held in place while the mouse goes on (CGAssociateMouseAndMouseCursorPosition(false)): a value field that is
// dragged hides the pointer and reads only the motion, so the drag has no end at the edge of the screen. The pointer is put
// back after every move; the events carry the place it would have reached. Only the window thread uses this state. It ends
// with the press at the latest, so the pointer can never stay away.
struct PointerHoldState { bool on = false; POINT anchor{}; LONG dx = 0, dy = 0; };
inline PointerHoldState& HeldPointer() { static PointerHoldState s; return s; }
inline void SetPointerHold(bool on)
{
    auto& hold = HeldPointer();
    if (hold.on == on) return;
    if (on) {
        // Never touch the system pointer from a desktop that is not the one the user works on (test desktops).
        BOOL active = FALSE;
        if (!S().press_owner || !GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()), UOI_IO, &active, sizeof(active), nullptr) ||
            !active || !GetCursorPos(&hold.anchor)) return;
        hold.dx = hold.dy = 0;
        hold.on = true;
        SetCursor(nullptr);
        return;
    }
    hold.on = false;
    SetCursor(GuestCursor().load());
}
// Maps a mouse message while the pointer is held; false: the message is only the pointer coming back.
inline bool HoldPointerMessage(HWND h, UINT msg, LPARAM& lp)
{
    auto& hold = HeldPointer();
    if (hold.on && !S().press_owner) SetPointerHold(false); // never without a button held
    if (!hold.on) return true;
    if (msg == WM_CAPTURECHANGED || msg == WM_KILLFOCUS || msg == WM_CANCELMODE) { SetPointerHold(false); return true; }
    if (msg < WM_MOUSEMOVE || msg > WM_MBUTTONDBLCLK) return true;
    POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
    ClientToScreen(h, &p);
    const LONG x = p.x - hold.anchor.x, y = p.y - hold.anchor.y;
    if (msg == WM_MOUSEMOVE) {
        if (x == 0 && y == 0) return false;
        hold.dx = std::clamp<LONG>(hold.dx + x, -12000, 12000);
        hold.dy = std::clamp<LONG>(hold.dy + y, -12000, 12000);
        SetCursorPos(hold.anchor.x, hold.anchor.y);
    }
    p = {hold.anchor.x + hold.dx, hold.anchor.y + hold.dy};
    ScreenToClient(h, &p);
    lp = MAKELPARAM(static_cast<WORD>(static_cast<short>(p.x)), static_cast<WORD>(static_cast<short>(p.y)));
    return true;
}

inline void MapMouse(Event& e, Win* w)
{
    if (!dpiBridge) return;
    // The target window owns the local transform even while dragging across an edge.
    auto d=DisplayFor(MonitorFromWindow(w->hwnd,MONITOR_DEFAULTTONEAREST));
    const double s=ScaleForDpi(w->dpi), u=WireScale();
    e.sx=(d.pointX(e.sx-e.x)+e.x/s)*u;
    e.sy=(d.pointY(e.sy-e.y)+e.y/s)*u;
}
inline void FillMouse(Event& e, Win* w, WPARAM wp, LPARAM lp, HWND h, bool cancelsAlt = false)
{
	e.window = w->guest_id;
	e.x = GET_X_LPARAM(lp); e.y = GET_Y_LPARAM(lp);
	POINT p{static_cast<LONG>(e.x), static_cast<LONG>(e.y)}; ClientToScreen(h, &p);
	e.y -= w->top_gap;
	e.sx = p.x; e.sy = p.y; MapMouse(e,w); e.flags = PointerModifierFlags(wp, cancelsAlt); e.time_ns = NowNs();
}

// A decorated window keeps its title bar (and menu bar) inside the work area of its monitor: the guest asks for
// where its content goes, and a content area at the very top of the screen would put them above the screen's edge.
// A window that then does not fit is shortened; the guest learns its real frame from the frame event.
// R583: nor may its title bar be out of reach below the work area or beside it: a project saved on another screen opened there.
inline bool ClampToWorkArea(RECT& rc)
{
	MONITORINFO mi{}; mi.cbSize = sizeof(mi);
	if (!MonitorAreas(MonitorFromRect(&rc, MONITOR_DEFAULTTONEAREST), &mi)) return false;
	const RECT& work = mi.rcWork; bool changed = false;
	if (rc.top < work.top) { OffsetRect(&rc, 0, work.top - rc.top); changed = true; }
	const UINT dpi=MonitorDpi(MonitorFromRect(&rc, MONITOR_DEFAULTTONEAREST));
	{
		const LONG caption = GetSystemMetricsForDpi(SM_CYCAPTION, dpi) + GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi), hold = (std::min)(rc.right - rc.left, 4 * caption); // (hold: enough of it to take hold of)
		if (rc.top + caption > work.bottom) { OffsetRect(&rc, 0, (std::max)(work.top, work.bottom - (rc.bottom - rc.top)) - rc.top); changed = true; }
		if (rc.right < work.left + hold || rc.left > work.right - hold) {
			// (beside its screen: maybe on the next one)
			RECT title{rc.left, rc.top, rc.right, rc.top + caption}, both{}; MONITORINFO next{}; next.cbSize = sizeof next; bool there = false;
			for (const Display& d : Desktop()) if (IntersectRect(&both, &title, &d.work) && both.right - both.left >= hold) there = true;
			if (!there) { OffsetRect(&rc, (std::max)(work.left, (std::min)(rc.left, work.right - (rc.right - rc.left))) - rc.left, 0); changed = true; }
		}
	}
    const LONG border = GetSystemMetricsForDpi(SM_CYSIZEFRAME,dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER,dpi);
	if (changed && rc.bottom > work.bottom + border) rc.bottom = work.bottom + border;
	return changed;
}
// The window whose edge the user drags now (lbws_window_sizing: the guest's live resize).
inline std::atomic<std::uint64_t>& SizedByUser() { static std::atomic<std::uint64_t> h{0}; return h; }
LB_SYSV inline std::uint32_t WindowSizing(std::uint64_t handle)
{
	const std::uint64_t sized = SizedByUser().load(); if (sized == 0) return 0;
	std::lock_guard l(S().lock); auto it = S().windows.find(handle);
	return it != S().windows.end() && it->second->guest_id == sized ? 1u : 0u;
}
// What a window lets a click do: bit 0: not make it the active one (a menu, a tool tip: the window that opened it stays the active one,
// as on macOS; the plug-in's window lost the keyboard focus in the middle of the menu's tracking), bit 1: go to what is behind it.
LB_SYSV inline void WindowTakes(std::uint64_t handle, std::uint32_t flags)
{
	std::lock_guard l(S().lock); auto it = S().windows.find(handle);
	if (it != S().windows.end()) it->second->takes = flags;
}
inline bool OwnProcessInFront() { DWORD process = 0; const HWND f = GetForegroundWindow(); return f && GetWindowThreadProcessId(f, &process) && process == GetCurrentProcessId(); }
inline RECT ClientOnScreen(HWND h) { RECT rc{}; GetClientRect(h, &rc); POINT p{0, 0}; ClientToScreen(h, &p); OffsetRect(&rc, p.x, p.y); return rc; }
inline void PushFrame(Win* w, const RECT* ahead = nullptr) // ahead: the client area it is about to get
{
    if (w->changingDpi || IsIconic(w->hwnd)) return;
	if (!ahead && w->held_w != 0) return; // (it is about to get another one)
	RECT rc = ahead ? *ahead : ClientOnScreen(w->hwnd); POINT p{rc.left, rc.top}; OffsetRect(&rc, -p.x, -p.y);
	Event e{}; e.type = kEvFrame; e.window = w->guest_id; e.fx = p.x; e.fy = p.y + w->top_gap; e.fw = rc.right; e.fh = (std::max)(0L, rc.bottom - w->top_gap);
    if (dpiBridge) {
        auto d=DisplayFor(MonitorFromWindow(w->hwnd,MONITOR_DEFAULTTONEAREST));
        const double s=ScaleForDpi(w->dpi), u=WireScale();
        e.fx=d.pointX(e.fx)*u; e.fy=d.pointY(e.fy)*u;
        // The extra fields are unused by the legacy frame event.
        e.x=e.fw; e.y=e.fh;
        e.fw*=u/s; e.fh*=u/s;
        e.dx=s; e.dy=displayGeneration.load();
    }
    if (std::getenv("LB_TRACE_DPI"))
        std::fprintf(stderr,"LB_DPI frame w=%u origin=%.1f,%.1f wire=%.1fx%.1f pixels=%.0fx%.0f dpi=%u\n",
            e.window,e.fx,e.fy,e.fw,e.fh,e.x,e.y,w->dpi);
    Push(e);
}

inline bool GpuRepaint(Win* w);
inline void GpuDropWindow(Win* w);
// An edge is dragged to `to` (the window's frame): the guest gets the size first, and the window follows when the frame for it is there.
// Otherwise the window would always be ahead: a bare strip at its edges, or cut content, until the guest is done.
inline void SizeTogether(Win* w, const RECT& to)
{
	if (w->gpu == nullptr || w->changingDpi) return;
	static const DWORD patience = std::getenv("LB_SIZE_WAIT") != nullptr ? 300 : 12; // LB_SIZE_WAIT=1: as before R548 (comparison)
	if (w->late && patience == 300) return;
	static const bool off = std::getenv("LB_SIZE_AHEAD") != nullptr; if (off) return; // comparison
	RECT frame{}; GetWindowRect(w->hwnd, &frame); const RECT now = ClientOnScreen(w->hwnd);
	const RECT next{to.left + (now.left - frame.left), to.top + (now.top - frame.top), to.right - (frame.right - now.right), to.bottom - (frame.bottom - now.bottom)};
	const int cw = next.right - next.left, ch = next.bottom - next.top;
	if (cw < 1 || ch - w->top_gap < 1 || (cw == now.right - now.left && ch == now.bottom - now.top)) return;
	if (!w->sized) w->sized = CreateEventW(nullptr, TRUE, FALSE, nullptr);
	ResetEvent(w->sized);
	const HWND h = w->hwnd; const HANDLE sized = w->sized;
	auto wait = [&](DWORD most, bool own) { // 1: there; 0: not in time; -1: no longer wanted (what the guest asks this thread for meanwhile is answered)
		const std::uint64_t t0 = NowNs();
		for (;;) {
			const DWORD past = static_cast<DWORD>((NowNs() - t0) / 1000000);
			if (past >= most) return 0;
			if (MsgWaitForMultipleObjects(1, &sized, FALSE, most - past, QS_SENDMESSAGE) == WAIT_OBJECT_0) return 1;
			MSG m; PeekMessageW(&m, nullptr, 0, 0, PM_NOREMOVE | PM_QS_SENDMESSAGE);
			if (FindHwnd(h) != w) return -1;       // the guest closed it (w is gone)
			if (own && w->want_w == 0) return -1;  // it chose another size itself
		}
	};
	w->told = next;
	if (!w->late) {
		w->want_h = ch - w->top_gap; w->want_w = cw;
		PushFrame(w, &next);
		if (wait(patience, true) != 0) return;
		w->late = true;
		if (patience == 300) return;
		w->want_w = 0;
	} else PushFrame(w, &next);
	// The guest needs longer than a frame of the display: its last picture, fitted to the new size, comes together with the window.
	w->fitted = true; w->show_h = ch; w->show_w = cw;
	ResetEvent(w->sized);
	GpuRepaint(w);
	wait(50, false);
}
// LB_TEST_SIZING=<seconds>:<dw>:<dh>:<steps>:<edge>, on an isolated test desktop only: the main window's edge (WMSZ_...) is dragged by dw, dh and
// back, as Windows does it, one step after another.
constexpr UINT kMsgButtons = WM_APP + 52;
constexpr UINT kMsgHeld = WM_APP + 53; constexpr UINT_PTR kHeldTimer = 0x4C48;
// The window gets the size it was given (see Win::held_w). With the picture for it at hand, that one is shown first, already of the new
// size: the display puts both on the screen in the same step.
inline void ReleaseHeld(Win* w)
{
	if (w->held_w == 0) return;
	const HWND h = w->hwnd; const RECT to = w->held; const UINT dpi = w->held_dpi; const int cw = w->held_cw, ch = w->held_ch; const bool ready = w->held_ready;
	KillTimer(h, kHeldTimer); w->held_w = 0; w->held_h = 0; w->held_ready = false;
	if (IsZoomed(h) || IsIconic(h)) { if (w->gpu) GpuRepaint(w); PushFrame(w); return; }
	if (ready && w->gpu != nullptr) {
		if (!w->sized) w->sized = CreateEventW(nullptr, TRUE, FALSE, nullptr);
		const HANDLE sized = w->sized;
		w->show_h = ch; w->show_w = cw; ResetEvent(sized); GpuRepaint(w);
		for (const std::uint64_t t0 = NowNs();;) {
			const DWORD past = static_cast<DWORD>((NowNs() - t0) / 1000000); if (past >= 40) break;
			if (MsgWaitForMultipleObjects(1, &sized, FALSE, 40 - past, QS_SENDMESSAGE) == WAIT_OBJECT_0) break;
			MSG m; PeekMessageW(&m, nullptr, 0, 0, PM_NOREMOVE | PM_QS_SENDMESSAGE);
			if (FindHwnd(h) != w) return; // closed meanwhile
			if (w->held_w != 0) break;    // given another size meanwhile
		}
	}
	const UINT before = w->preparedDpi; w->preparedDpi = dpi;
	SetWindowPos(h, nullptr, to.left, to.top, to.right - to.left, to.bottom - to.top, SWP_NOZORDER | SWP_NOACTIVATE);
	w->preparedDpi = before;
	if (w->show_w == cw && w->show_h == ch) w->show_w = 0; // (WM_SIZE has done it, unless the window had that size)
}
constexpr UINT kMsgTestSizing = WM_APP + 47, kMsgTestMoving = WM_APP + 48;
inline void TestMoving(Win* w);
inline void TestSizing(Win* w)
{
	double sec = 0; int dw = 0, dh = 0, steps = 30, edge = WMSZ_BOTTOMRIGHT;
	if (std::sscanf(std::getenv("LB_TEST_SIZING"), "%lf:%d:%d:%d:%d", &sec, &dw, &dh, &steps, &edge) < 4 || steps < 1) return;
	RECT start{}; GetWindowRect(w->hwnd, &start); const std::uint64_t t0 = NowNs(); double longest = 0, waited = 0, placed = 0;
	SendMessageW(w->hwnd, WM_ENTERSIZEMOVE, 0, 0);
	for (int i = 1; i <= (std::getenv("LB_TEST_SIZING_STAY") ? steps : 2 * steps); ++i) {
		const double part = i <= steps ? double(i) / steps : double(2 * steps - i) / steps; const LONG x = std::lround(dw * part), y = std::lround(dh * part);
		RECT r = start; const bool left = edge == WMSZ_LEFT || edge == WMSZ_TOPLEFT || edge == WMSZ_BOTTOMLEFT, up = edge == WMSZ_TOP || edge == WMSZ_TOPLEFT || edge == WMSZ_TOPRIGHT;
		if (left) r.left -= x; else r.right += x;
		if (up) r.top -= y; else r.bottom += y;
		const std::uint64_t s0 = NowNs();
		SendMessageW(w->hwnd, WM_SIZING, edge, reinterpret_cast<LPARAM>(&r));
		const std::uint64_t s1 = NowNs(); waited += (s1 - s0) / 1e6;
		SetWindowPos(w->hwnd, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
		placed += (NowNs() - s1) / 1e6;
		longest = (std::max)(longest, (NowNs() - s0) / 1e6);
		const ULONGLONG until = GetTickCount64() + 10; MSG m;
		do { while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&m); Sleep(1); } while (GetTickCount64() < until);
	}
	SendMessageW(w->hwnd, WM_EXITSIZEMOVE, 0, 0);
	std::fprintf(stderr, "LB_SIZING %d steps in %.0f ms, longest %.0f ms, late=%d; waited %.1f, placed %.1f ms each\n", 2 * steps, (NowNs() - t0) / 1e6, longest, w->late ? 1 : 0, waited / (2 * steps), placed / (2 * steps));
}
inline LRESULT CALLBACK WndProc(HWND h, UINT msg, WPARAM wp, LPARAM lp)
{
	Win* w = FindHwnd(h);
	if (w == nullptr) return DefWindowProcW(h, msg, wp, lp);
	Event e{};
    if (ManualTrace()) {
        switch (msg) {
        case WM_SETFOCUS: TraceWindow(w, "focus"); break;
        case WM_KILLFOCUS: TraceWindow(w, "blur"); break;
        case WM_CLOSE: TraceWindow(w, "close"); break;
        case WM_ENTERSIZEMOVE: TraceWindow(w, "moveBegin"); break;
        case WM_EXITSIZEMOVE: TraceWindow(w, "moveEnd"); break;
        case WM_CANCELMODE: TraceWindow(w, "cancel"); break;
        case WM_CAPTURECHANGED: TraceWindow(w, "captureLost", lp != 0); break;
        case WM_LBUTTONUP: case WM_RBUTTONUP: case WM_MBUTTONUP:
            TraceWindow(w, "up"); break; // Before ReleaseCapture's synchronous notification.
        }
    }
    if (!HoldPointerMessage(h, msg, lp)) return 0;
	switch (msg) {
	case WM_PAINT: {
		struct PaintClock { std::uint64_t t0 = NowNs(); ~PaintClock() { S().stat_paints++; S().stat_paint_us += (NowNs() - t0) / 1000; } } paint_clock;
		// A window the GPU draws: its swap chain shows the last frame again (no GDI drawing over a flip-model chain).
		if (w->gpu != nullptr && GpuRepaint(w)) { ValidateRect(h, nullptr); return 0; }
		PAINTSTRUCT ps; HDC dc = BeginPaint(h, &ps);
		std::lock_guard l(w->pixels_lock);
		if (w->dib) {
			HDC mem = CreateCompatibleDC(dc); HGDIOBJ old = SelectObject(mem, w->dib);
			BitBlt(dc, ps.rcPaint.left, ps.rcPaint.top, ps.rcPaint.right - ps.rcPaint.left,
				ps.rcPaint.bottom - ps.rcPaint.top, mem, ps.rcPaint.left, ps.rcPaint.top - w->top_gap, SRCCOPY);
			if (w->top_gap > 0 && ps.rcPaint.top < w->top_gap && w->bits && w->bw > 8) {
				// The strip between menu bar and content continues the colour of the content's top left corner.
				const std::uint32_t px = static_cast<const std::uint32_t*>(w->bits)[8];
				HBRUSH b = CreateSolidBrush(RGB((px >> 16) & 0xFF, (px >> 8) & 0xFF, px & 0xFF));
				RECT gap{ps.rcPaint.left, 0, ps.rcPaint.right, w->top_gap}; FillRect(dc, &gap, b); DeleteObject(b);
			}
			SelectObject(mem, old); DeleteDC(mem);
		} else {
			FillRect(dc, &ps.rcPaint, static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
		}
		EndPaint(h, &ps);
		return 0;
	}
	case WM_TIMER:
		if (wp == kHeldTimer) { ReleaseHeld(w); return 0; }
		if (wp == 0x4C42) {
			KillTimer(h, wp);
			static int shots = 0;
			RECT r; GetWindowRect(h, &r);
			const int cw = r.right - r.left, ch = r.bottom - r.top;
			HDC screen = GetDC(nullptr), mem = CreateCompatibleDC(screen);
			BITMAPINFO bi{}; bi.bmiHeader.biSize = sizeof(bi.bmiHeader); bi.bmiHeader.biWidth = cw; bi.bmiHeader.biHeight = -ch;
			bi.bmiHeader.biPlanes = 1; bi.bmiHeader.biBitCount = 32; bi.bmiHeader.biCompression = BI_RGB;
			void* bits = nullptr; HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
			if (bmp && bits) {
				HGDIOBJ old_bmp = SelectObject(mem, bmp);
				PrintWindow(h, mem, 2 /* PW_RENDERFULLCONTENT */);
				SelectObject(mem, old_bmp);
				char path[MAX_PATH]; std::snprintf(path, sizeof path, "%s\\show-%u-%d.bmp", std::getenv("LB_SHOT_ON_SHOW"), w->guest_id, shots++);
				if (FILE* f = std::fopen(path, "wb")) {
					BITMAPFILEHEADER fh{}; fh.bfType = 0x4D42; fh.bfOffBits = sizeof(fh) + sizeof(bi.bmiHeader);
					fh.bfSize = fh.bfOffBits + static_cast<DWORD>(cw) * ch * 4;
					std::fwrite(&fh, sizeof fh, 1, f); std::fwrite(&bi.bmiHeader, sizeof bi.bmiHeader, 1, f);
					std::fwrite(bits, 4, static_cast<size_t>(cw) * ch, f); std::fclose(f);
					std::fprintf(stderr, "LB_SHOT_ON_SHOW %s %dx%d decorated=%d\n", path, cw, ch, w->decorated ? 1 : 0);
				}
			}
			if (bmp) DeleteObject(bmp);
			DeleteDC(mem); ReleaseDC(nullptr, screen);
			return 0;
		}
		break;
	case WM_ERASEBKGND: return 1;
	case WM_MOUSEACTIVATE:
		if ((w->takes & 1u) && (OwnProcessInFront() || UsePostedPointerPosition())) return MA_NOACTIVATE;
		break;
	case WM_NCHITTEST:
		if (w->takes & 2u) return HTTRANSPARENT;
		break;
	case WM_SETCURSOR:
		if (reinterpret_cast<HWND>(wp) == h && LOWORD(lp) == HTCLIENT) { if (!HeldPointer().on) SetCursor(GuestCursor().load()); return TRUE; }
		break;
	case kMsgCursor: { // changed while the pointer stands (or during a press)
		POINT at{}; if (!HeldPointer().on && GetCursorPos(&at) && (GetCapture() == h || WindowFromPoint(at) == h)) {
			RECT r{}; GetClientRect(h, &r); MapWindowPoints(h, nullptr, reinterpret_cast<POINT*>(&r), 2);
			if (GetCapture() == h || PtInRect(&r, at)) SetCursor(GuestCursor().load());
		}
		return 0; }
    case WM_CAPTURECHANGED:
        if (GetCapture() != h) ForgetPress(h);
        break;
    case WM_CANCELMODE:
        ForgetPress(h);
        break;
	case WM_MOUSEMOVE:
        if (S().press_owner == h && !(wp & (MK_LBUTTON | MK_RBUTTON | MK_MBUTTON))) {
            ForgetPress(h);
            if (GetCapture() == h) ReleaseCapture();
        }
		if (!w->tracking) { TRACKMOUSEEVENT t{sizeof(t), TME_LEAVE, h, 0}; TrackMouseEvent(&t); w->tracking = true; }
		e.type = kEvMouseMove; FillMouse(e, w, wp, lp, h);
		e.button = (wp & MK_LBUTTON) ? 0 : (wp & MK_RBUTTON) ? 1 : (wp & MK_MBUTTON) ? 2 : 0xFFFFFFFF;
		Push(e); return 0;
	case WM_MOUSELEAVE:
		w->tracking = false; e.type = kEvMouseExit; e.window = w->guest_id; Push(e);
		if (POINT at{}; GetCursorPos(&at) && ScreenToClient(h, &at)) { // where it went, for what is under it no more
			Event gone{}; gone.type = kEvMouseMove; FillMouse(gone, w, 0, MAKELPARAM(static_cast<WORD>(at.x), static_cast<WORD>(at.y)), h); gone.button = 0xFFFFFFFF; Push(gone);
		}
		return 0;
	case WM_LBUTTONDOWN: case WM_RBUTTONDOWN: case WM_MBUTTONDOWN:
	case WM_LBUTTONDBLCLK: case WM_RBUTTONDBLCLK: case WM_MBUTTONDBLCLK:
		// LB_TEST_ACTIVATE=1, on an isolated test desktop only: what Windows does before a real press (a posted one comes without it).
		if (static const bool like = UsePostedPointerPosition() && std::getenv("LB_TEST_ACTIVATE"); like && GetActiveWindow() != h && SendMessageW(h, WM_MOUSEACTIVATE, reinterpret_cast<WPARAM>(h), MAKELPARAM(HTCLIENT, msg)) != MA_NOACTIVATE) SetActiveWindow(h);
        if (S().press_owner != h) {
            SetCapture(h);
            S().buttons.store(0);
            S().press_owner = h;
        }
		S().buttons |= (msg == WM_LBUTTONDOWN || msg == WM_LBUTTONDBLCLK) ? 1u : (msg == WM_RBUTTONDOWN || msg == WM_RBUTTONDBLCLK) ? 2u : 4u;
		e.type = kEvMouseDown; FillMouse(e, w, wp, lp, h, true);
        TraceWindow(w, "down");
		e.button = (msg == WM_LBUTTONDOWN || msg == WM_LBUTTONDBLCLK) ? 0 : (msg == WM_RBUTTONDOWN || msg == WM_RBUTTONDBLCLK) ? 1 : 2;
		e.clicks = (msg == WM_LBUTTONDBLCLK || msg == WM_RBUTTONDBLCLK || msg == WM_MBUTTONDBLCLK) ? 2 : 1;
		Push(e); return 0;
	case WM_LBUTTONUP: case WM_RBUTTONUP: case WM_MBUTTONUP:
        if (S().press_owner == h) {
            S().buttons &= ~(msg == WM_LBUTTONUP ? 1u : msg == WM_RBUTTONUP ? 2u : 4u);
            if (!S().buttons.load()) {
                S().press_owner = nullptr;
                if (GetCapture() == h) ReleaseCapture();
            }
        }
		e.type = kEvMouseUp; FillMouse(e, w, wp, lp, h);
		e.button = msg == WM_LBUTTONUP ? 0 : msg == WM_RBUTTONUP ? 1 : 2; e.clicks = 1;
		Push(e); return 0;
	case WM_MOUSEWHEEL: case WM_MOUSEHWHEEL: {
		e.type = kEvScroll; e.window = w->guest_id;
		POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)}; e.sx = p.x; e.sy = p.y; ScreenToClient(h, &p); e.x = p.x; e.y = p.y - w->top_gap;
		MapMouse(e,w);
		const double lines = GET_WHEEL_DELTA_WPARAM(wp) / static_cast<double>(WHEEL_DELTA);
		if (msg == WM_MOUSEWHEEL) e.dy = lines; else e.dx = -lines;
		e.flags = PointerModifierFlags(wp, true); e.time_ns = NowNs();
		// test aid (LB_TEST_WHEEL_FLAGS=<hex CGEventFlags>, e.g. 20000 Shift, 80000 Option): the wheel as if these
		// modifiers were held, for automated runs (the posted test input cannot hold keys)
		static const std::uint64_t test_flags = [] { const char* v = std::getenv("LB_TEST_WHEEL_FLAGS"); return v ? std::strtoull(v, nullptr, 16) : 0ull; }();
		e.flags |= test_flags;
		Push(e); return 0;
	}
	case WM_KEYDOWN: case WM_SYSKEYDOWN: case WM_KEYUP: case WM_SYSKEYUP: {
		const bool down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
		WPARAM vk = wp;
		const KeyModifierMode modifierMode = ModifierModeForKey(down, lp);
		if (modifierMode == KeyModifierMode::Denied) return 0;
		const bool posted = modifierMode == KeyModifierMode::Posted;
		if (posted) UpdatePostedModifierKey(vk, down);
		// Alt pressed and released by itself opens the menu bar for the keyboard, as in any Windows program. Alt with
		// another key or a mouse button stays the guest's Option modifier.
		if (AltReleasedAlone(posted, vk, down, lp) && w->menu &&
            (posted ? !(S().buttons.load() & 3u) :
                (!(GetKeyState(VK_LBUTTON) & 0x8000) && !(GetKeyState(VK_RBUTTON) & 0x8000))))
            PostMessageW(h, WM_SYSCOMMAND, SC_KEYMENU, 0);
		if (vk == VK_SHIFT || vk == VK_CONTROL || vk == VK_MENU) {
			// A held modifier repeats WM_KEYDOWN (bit 30: it was down already); the modifier state did not change, and
			// macOS sends one flagsChanged per change, not per repeat.
			if (down && (lp & (1 << 30))) return 0;
			e.type = kEvFlags; e.window = w->guest_id; e.keycode = MacKeyCode(vk); e.flags = KeyModifierFlags(posted); e.time_ns = NowNs();
			Push(e); return 0;
		}
		e.type = down ? kEvKeyDown : kEvKeyUp; e.window = w->guest_id; e.keycode = MacKeyCode(vk);
		e.repeat = down && (lp & (1 << 30)) ? 1 : 0; e.flags = KeyModifierFlags(posted); e.time_ns = NowNs();
		// Scripted test messages have no scan code. Apply Command to that pair only,
		// without synthesizing system input or changing Windows' keyboard state.
		if (static_cast<std::uint32_t>(lp) == (down ? 1u : 0xC0000001u)) {
			static const auto commandVK = []() -> unsigned long {
				const char *v = std::getenv("LB_TEST_COMMAND_KEY");
				if (!v || !std::getenv("LB_GUEST_CLICKS") || std::getenv("LB_REAL_INPUT")) return 0;
				char *end = nullptr;
				auto key = std::strtoul(v, &end, 10);
				return *end == 0 && key < 256 ? key : 0;
			}();
			if (commandVK && vk == commandVK) {
				e.flags |= 0x00100000;
				if (down) std::fprintf(stderr, "LB_TEST_COMMAND_KEY vk=%lu\n", commandVK);
			}
		}
		BYTE state[256]{}; ModifierKeyboardState(state, posted);
		WCHAR buf[4]; const UINT scan = (lp >> 16) & 0xFF;
		int n = ToUnicode(static_cast<UINT>(vk), scan, state, buf, 4, 0x4 /* no keyboard state change */);
		for (int i = 0; i < n && i < 4; ++i) e.chars[i] = buf[i];
		e.nchars = n > 0 ? n : 0;
		state[VK_CONTROL] = state[VK_LCONTROL] = state[VK_RCONTROL] = 0;
		state[VK_MENU] = state[VK_LMENU] = state[VK_RMENU] = 0;
		state[VK_SHIFT] = state[VK_LSHIFT] = state[VK_RSHIFT] = 0;
		n = ToUnicode(static_cast<UINT>(vk), scan, state, buf, 4, 0x4);
		for (int i = 0; i < n && i < 4; ++i) e.unmod[i] = buf[i];
		e.nunmod = n > 0 ? n : 0;
		if (const std::uint16_t fc = MacFunctionKeyChar(vk, lp)) {
			e.chars[0] = e.unmod[0] = fc; e.nchars = e.nunmod = 1;
		}
		// The keypad's Enter has its own key code on the Mac.
		if (vk == VK_RETURN && (lp & (1 << 24))) e.keycode = 0x4C;
		// Command (Ctrl) shortcuts carry the unmodified characters, as on macOS.
		if ((e.flags & 0x00100000) && e.nunmod) { std::memcpy(e.chars, e.unmod, sizeof(e.chars)); e.nchars = e.nunmod; }
		Push(e);
		return msg == WM_SYSKEYDOWN && vk == VK_F4 ? DefWindowProcW(h, msg, wp, lp) : 0;
	}
	case WM_SETFOCUS: {
		const HWND lent = S().lent_focus; const bool back = lent == h; S().lent_focus = nullptr;
		if (lent && !back) if (Win* from = FindHwnd(lent)) { Event u{}; u.type = kEvUnfocus; u.window = from->guest_id; Push(u); } // (from the plug-in's window to another one of the guest's)
		if (back) { PostMessageW(S().msg_window, kMsgOrder, 0, 0); return 0; }
        e.type = kEvFocus; e.window = w->guest_id; Push(e);
        // Native activation has its own Z-order transaction. Reconcile only
        // when it is over, never in the middle of changing keyboard focus.
        PostMessageW(S().msg_window, kMsgOrder, 0, 0);
        return 0;
	}
	case WM_KILLFOCUS: {
		const HWND to = reinterpret_cast<HWND>(wp); DWORD process = 0;
		if (to && to != S().msg_window && !FindHwnd(to) && GetWindowThreadProcessId(to, &process) && process == GetCurrentProcessId()) { S().lent_focus = h; return 0; }
		e.type = kEvUnfocus; e.window = w->guest_id; Push(e); return 0;
	}
	case WM_ACTIVATEAPP:
		if (!wp && S().lent_focus == h) { S().lent_focus = nullptr; e.type = kEvUnfocus; e.window = w->guest_id; Push(e); }
		break;
	case WM_DESTROY: if (S().lent_focus == h) S().lent_focus = nullptr; break;
	case WM_CLOSE: e.type = kEvClose; e.window = w->guest_id; Push(e); return 0;
	case WM_COPYDATA: return FilesHanded() && lp && FilesHanded()(w, reinterpret_cast<const COPYDATASTRUCT*>(lp)) ? TRUE : FALSE;
	case kMsgHeld: if (w->held_ready) ReleaseHeld(w); return 0;
	case WM_ENTERSIZEMOVE: ReleaseHeld(w); w->late = false; w->want_w = 0; w->show_w = 0; w->told = RECT{}; SizedByUser() = 0; break;
	case WM_EXITSIZEMOVE: { // (a drag given up, or shown as an outline only, leaves the guest with a size the window did not get)
		const RECT now = ClientOnScreen(h), told = w->told; SizedByUser() = 0;
		w->late = false; w->want_w = 0; w->show_w = 0; w->told = RECT{};
		if (!IsRectEmpty(&told) && !EqualRect(&now, &told)) PushFrame(w);
		if (w->gpu != nullptr) GpuRepaint(w);
		break;
	}
	case WM_SIZING: SizedByUser() = w->guest_id; SizeTogether(w, *reinterpret_cast<RECT*>(lp)); return TRUE;
	case kMsgTestSizing: TestSizing(w); return 0;
	case kMsgTestMoving: TestMoving(w); return 0;
	case WM_MOVE: case WM_SIZE: {
		const RECT now = ClientOnScreen(h);
		w->want_w = 0; w->show_w = 0;
		if (!EqualRect(&now, &w->told) || IsRectEmpty(&now)) { w->told = RECT{}; PushFrame(w); }
		if (msg == WM_SIZE && w->gpu != nullptr && !(w->late && w->shown_w == now.right - now.left && w->shown_h == now.bottom - now.top)) GpuRepaint(w);
		return 0;
	}
    case WM_DISPLAYCHANGE: case WM_SETTINGCHANGE:
        ++displayGeneration;
        PushFrame(w);
        break;
    case WM_GETDPISCALEDSIZE: {
        if (!dpiBridge || !lp || IsIconic(h) || IsZoomed(h)) break;
        // The system uses this size to anchor the WM_DPICHANGED suggestion
        // to the pointer. Maximized windows remain managed by Windows.
        return ScalePendingSize(*reinterpret_cast<SIZE*>(lp),DWORD(GetWindowLongPtrW(h,GWL_STYLE)),
                                w->menu!=nullptr,w->cropPoints,w->dpi,UINT(wp),w->preparedDpi);
    }
    case WM_DPICHANGED: {
        const UINT dpi=LOWORD(wp);
        if (!dpi || !lp) break;
        const RECT target=*reinterpret_cast<const RECT*>(lp);
        ++displayGeneration;
        w->dpi=dpi;
        w->crop=std::lround(w->cropPoints*ScaleForDpi(dpi));
        w->top_gap=ContentTopGap(w->menu!=nullptr,w->crop,dpi);
        w->changingDpi=true;
        SetWindowPos(h,nullptr,target.left,target.top,target.right-target.left,target.bottom-target.top,
            SWP_NOZORDER|SWP_NOACTIVATE);
        w->changingDpi=false;
        PushFrame(w);
        InvalidateRect(h,nullptr,FALSE);
        return 0;
    }
    // ---- native menus ----
	case WM_ENTERMENULOOP: S().menu_tracking = true;
		MenuHook();
		 S().stat_since = GetTickCount64(); S().stat_paints = 0; S().stat_presents = 0; S().stat_paint_us = 0; break;
	case WM_EXITMENULOOP:
		S().menu_tracking = false;
		if (std::getenv("LB_TRACE_MENU"))
			std::fprintf(stderr, "LB_MENU host: tracked %llu ms; meanwhile %u window paints (%llu ms), %u presents by the guest\n",
				GetTickCount64() - S().stat_since, S().stat_paints.load(), S().stat_paint_us.load() / 1000, S().stat_presents.load());
		break;
	case WM_INITMENUPOPUP: {
		if (HIWORD(lp) == 0 && !S().in_popup.load()) {
			// The guest refreshes the menu that is about to open (validation, dynamic contents); wait briefly for it.
			ResetEvent(S().menu_ready);
			e.type = kEvMenuOpen; e.window = w->guest_id; e.flags = reinterpret_cast<std::uint64_t>(reinterpret_cast<HMENU>(wp)); Push(e);
			WaitForSingleObject(S().menu_ready, 400);
		}
		return 0;
	}
	case WM_MENUCOMMAND: {
		const UINT id = GetMenuItemID(reinterpret_cast<HMENU>(lp), static_cast<int>(wp));
		if (id != static_cast<UINT>(-1) && id != 0) { e.type = kEvMenuCommand; e.window = w->guest_id; e.button = id; e.flags = static_cast<std::uint64_t>(lp); Push(e); }
		return 0;
	}
	case 0x0091 /* WM_UAHDRAWMENU */: {
		if (!S().menu_back) break;
		struct UahMenu { HMENU hmenu; HDC hdc; DWORD flags; };
		auto* um = reinterpret_cast<UahMenu*>(lp);
		MENUBARINFO mbi{}; mbi.cbSize = sizeof(mbi);
		if (GetMenuBarInfo(h, OBJID_MENU, 0, &mbi)) {
			RECT wr; GetWindowRect(h, &wr); RECT rc = mbi.rcBar; OffsetRect(&rc, -wr.left, -wr.top); rc.bottom += 1;
			FillRect(um->hdc, &rc, S().menu_back);
		}
		return TRUE;
	}
	case 0x0092 /* WM_UAHDRAWMENUITEM */: {
		if (!S().menu_back) break;
		struct UahMenu { HMENU hmenu; HDC hdc; DWORD flags; };
		struct UahMenuItem { int position; DWORD metrics[8]; DWORD popup[5]; };
		struct UahDrawMenuItem { DRAWITEMSTRUCT dis; UahMenu um; UahMenuItem umi; };
		auto* p = reinterpret_cast<UahDrawMenuItem*>(lp);
		wchar_t text[256] = L""; MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_STRING; mii.dwTypeData = text; mii.cch = 255;
		GetMenuItemInfoW(p->um.hmenu, static_cast<UINT>(p->umi.position), TRUE, &mii);
		const bool hot = (p->dis.itemState & (ODS_HOTLIGHT | ODS_SELECTED)) != 0;
		const bool off = (p->dis.itemState & (ODS_GRAYED | ODS_DISABLED | ODS_INACTIVE)) != 0;
		FillRect(p->um.hdc, &p->dis.rcItem, hot ? S().menu_hot : S().menu_back);
		SetBkMode(p->um.hdc, TRANSPARENT); SetTextColor(p->um.hdc, (p->dis.itemState & (ODS_GRAYED | ODS_DISABLED)) ? RGB(120, 120, 120) : off ? RGB(165, 165, 165) : RGB(228, 228, 228));
		DrawTextW(p->um.hdc, text, -1, &p->dis.rcItem, DT_CENTER | DT_SINGLELINE | DT_VCENTER | ((p->dis.itemState & ODS_NOACCEL) ? DT_HIDEPREFIX : 0));
		return TRUE;
	}
	case WM_NCPAINT: case WM_NCACTIVATE: {
		const LRESULT r = DefWindowProcW(h, msg, wp, lp);
		if (w->menu && S().menu_back) {
			// The light line Windows draws under a menu bar, in the bar's colour.
			RECT cr; GetClientRect(h, &cr); MapWindowPoints(h, nullptr, reinterpret_cast<POINT*>(&cr), 2);
			RECT wr; GetWindowRect(h, &wr); OffsetRect(&cr, -wr.left, -wr.top);
			RECT line{cr.left, cr.top - 1, cr.right, cr.top};
			HDC dc = GetWindowDC(h); FillRect(dc, &line, S().menu_back); ReleaseDC(h, dc);
		}
		return r;
	}
	default: break;
	}
	return DefWindowProcW(h, msg, wp, lp);
}

// The menu bar of one window: the titles of the guest's bar over the same submenus. Windows ties a bar to one window: it destroys the bar (and all
// menus below it) with that window, and asks only one of several windows that share it to paint it.
inline bool CopyMenuBar(HMENU from, HMENU to)
{
	struct Item { std::wstring text; UINT id, state; HMENU below; bool operator==(const Item&) const = default; };
	auto read = [](HMENU m) {
		std::vector<Item> r;
		for (int n = GetMenuItemCount(m), i = 0; i < n; ++i) {
			wchar_t text[256] = L""; MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_STRING | MIIM_ID | MIIM_STATE | MIIM_SUBMENU; mii.dwTypeData = text; mii.cch = 255;
			if (GetMenuItemInfoW(m, static_cast<UINT>(i), TRUE, &mii)) r.push_back({text, mii.wID, mii.fState & ~static_cast<UINT>(MFS_HILITE), mii.hSubMenu});
		}
		return r;
	};
	auto items = read(from); if (items == read(to)) return false;
	for (int n = GetMenuItemCount(to); n > 0; --n) RemoveMenu(to, static_cast<UINT>(n - 1), MF_BYPOSITION);
	for (auto& i : items) {
		MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_STRING | MIIM_ID | MIIM_STATE | (i.below ? MIIM_SUBMENU : 0);
		mii.dwTypeData = i.text.data(); mii.wID = i.id; mii.fState = i.state; mii.hSubMenu = i.below;
		InsertMenuItemW(to, static_cast<UINT>(GetMenuItemCount(to)), TRUE, &mii);
	}
	return true;
}
// A contextual menu's entry with a submenu that can be chosen itself (lbws_menu_append flag 16). Windows gives such a click to the submenu alone, so the
// menu's messages are looked at while it is open: button pressed and let go on the same entry, or let go there after the pointer was dragged to it.
constexpr ULONG_PTR kMenuEntryChosen = 0x4C42;
struct MenuClick { HMENU root = nullptr; POINT opened{}; ULONGLONG since = 0; HMENU menu = nullptr; int item = -1; bool pressed = false; UINT chosen = 0; };
inline MenuClick menuClick; // window thread
inline bool MenuEntryAt(HMENU menu, POINT at, HMENU& in, int& item)
{
	// the submenus lie above the menus they belong to: the last one that is open first
	for (int n = GetMenuItemCount(menu), i = 0; i < n; ++i) {
		MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_STATE | MIIM_SUBMENU;
		if (GetMenuItemInfoW(menu, static_cast<UINT>(i), TRUE, &mii) && mii.hSubMenu && (mii.fState & MFS_HILITE) && MenuEntryAt(mii.hSubMenu, at, in, item)) return true;
	}
	const int hit = MenuItemFromPoint(nullptr, menu, at); if (hit < 0) return false;
	in = menu; item = hit; return true;
}
// R583: the wheel scrolls a menu that is longer than the screen (Windows menus only have their two arrows; each step is a press on one of them), and
// a menu that begins with a search field (Logic's plug-in menus) is searched by typing: the menu stays open, the guest fills it anew.
constexpr UINT kMnSelectItem = 0x1E5, kMnGetMenu = 0x1E1, kMnSizeWindow = 0x1E2, kMnCloseHierarchy = 0x1E4, kMnButtonDown = 0x1ED, kMnButtonUp = 0x1EF;
constexpr WPARAM kMnNoItem = 0xFFFFFFFF, kMnArrowDown = 0xFFFFFFFC, kMnArrowUp = 0xFFFFFFFD;
constexpr UINT kMsgMenuFilled = WM_APP + 54, kMenuSearchRow = 0xFFFE, kMenuSearchChanged = 0xFFFFFFFF;
struct MenuSearch { std::atomic<bool> on{false}; std::mutex lock; std::wstring text; HANDLE changed = nullptr, done = nullptr; bool placed = false; POINT place{}; };
inline MenuSearch menuSearch;
inline HWND MenuWindowOf(HMENU menu)
{
	struct Find { HMENU menu; HWND found; } f{menu, nullptr};
	EnumThreadWindows(GetCurrentThreadId(), [](HWND h, LPARAM lp) -> BOOL {
		auto* f = reinterpret_cast<Find*>(lp); wchar_t name[16] = L""; GetClassNameW(h, name, 16);
		if (std::wcscmp(name, L"#32768") == 0 && reinterpret_cast<HMENU>(SendMessageW(h, kMnGetMenu, 0, 0)) == f->menu) { f->found = h; return FALSE; }
		return TRUE;
	}, reinterpret_cast<LPARAM>(&f));
	return f.found;
}
inline bool IsMenuWindow(HWND h) { wchar_t name[16] = L""; return h && GetClassNameW(h, name, 16) && std::wcscmp(name, L"#32768") == 0; }
// A menu that does not fit on the screen: its handle and the height of an entry, otherwise nullptr.
inline HMENU LongMenu(HWND h, LONG& row)
{
	HMENU menu = reinterpret_cast<HMENU>(SendMessageW(h, kMnGetMenu, 0, 0)); const int n = menu ? GetMenuItemCount(menu) : 0; if (n <= 0) return nullptr;
	RECT first{}, end{}, win{}; GetWindowRect(h, &win);
	if (!GetMenuItemRect(nullptr, menu, 0, &first) || !GetMenuItemRect(nullptr, menu, static_cast<UINT>(n - 1), &end) || end.bottom - first.top <= win.bottom - win.top) return nullptr;
	row = (std::max)(1L, first.bottom - first.top); return menu;
}
inline bool MenuWheel(const MSG* m, POINT at)
{
	static int rest = 0, quick = 0; static HWND last = nullptr; static DWORD turned = 0;
	HWND h = WindowFromPoint(at); if (!IsMenuWindow(h)) return false;
	LONG row = 1; HMENU menu = LongMenu(h, row); const bool under_pointer = menu != nullptr;
	if (!menu) { // all of it is there: a long submenu that is open next to it
		struct Find { HWND found; } f{nullptr};
		EnumThreadWindows(GetCurrentThreadId(), [](HWND w, LPARAM lp) -> BOOL { LONG r; if (!IsWindowVisible(w) || !IsMenuWindow(w) || !LongMenu(w, r)) return TRUE; reinterpret_cast<Find*>(lp)->found = w; return FALSE; }, reinterpret_cast<LPARAM>(&f));
		if (!f.found) return true;
		h = f.found; menu = LongMenu(h, row);
	}
	RECT win{}; GetWindowRect(h, &win);
	const int delta = GET_WHEEL_DELTA_WPARAM(m->wParam); UINT lines = 3; SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
	static bool down = false; const bool same = last == h && down == (delta < 0);
	if (!same) rest = 0;
	quick = same && std::abs(delta) >= WHEEL_DELTA && m->time - turned < 80 ? quick + 1 : 0; turned = m->time; down = delta < 0; // (a list of hundreds: up to three times as far)
	last = h; const int page = (std::max)(1, static_cast<int>((win.bottom - win.top) / row) - 2);
	rest += delta * (lines == WHEEL_PAGESCROLL ? page : (std::min)(static_cast<int>(lines) * (1 + (std::min)(quick, 8) / 4), page));
	const int rows = rest / WHEEL_DELTA; if (rows == 0) return true;
	rest -= rows * WHEEL_DELTA;
	for (int i = std::abs(rows); i > 0; --i) SendMessageW(h, kMnButtonDown, rows < 0 ? kMnArrowDown : kMnArrowUp, 0);
	SendMessageW(h, kMnSelectItem, kMnNoItem, 0); SendMessageW(h, kMnButtonUp, kMnNoItem, 0); // the press ends, on nothing: otherwise the menu waits for the button and takes no key
	const int under = under_pointer ? MenuItemFromPoint(nullptr, menu, at) : -1; // (the entry now under the pointer)
	SendMessageW(h, kMnSelectItem, under >= 0 ? static_cast<WPARAM>(under) : kMnNoItem, 0);
	return true;
}
// A key for the search; true: Windows does not see it.
inline bool MenuSearchKey(const MSG* m, HMENU root)
{
	auto& s = menuSearch; if (!s.on.load()) return false;
	{
		std::lock_guard l(s.lock);
		if (m->message == WM_KEYDOWN && m->wParam == VK_ESCAPE && !s.text.empty()) s.text.clear(); // the first Esc empties the field
		else if (m->message == WM_CHAR && m->wParam == 8) { if (s.text.empty()) return true; if (s.text.size() > 1 && IS_LOW_SURROGATE(s.text.back())) s.text.pop_back(); s.text.pop_back(); }
		else if (m->message == WM_CHAR && m->wParam >= 0x20 && m->wParam != 0x7F && !(m->wParam == 0x20 && s.text.empty())) { if (s.text.size() < 80) s.text.push_back(static_cast<wchar_t>(m->wParam)); }
		else return false;
	}
	// Submenus close first: the guest takes their entries away.
	if (HWND h = MenuWindowOf(root)) {
		RECT rc{}; if (!s.placed && GetWindowRect(h, &rc)) { s.placed = true; s.place = {rc.left, rc.top}; }
		SendMessageW(h, kMnSelectItem, kMnNoItem, 0); SendMessageW(h, kMnCloseHierarchy, 0, 0);
	}
	SetEvent(s.changed); return true;
}
// The guest has filled the open menu anew: its size, its place on the screen, and the first hit is the chosen entry (Enter takes it).
inline void MenuFilled(HMENU root)
{
	HWND h = MenuWindowOf(root); if (!h) return;
	SendMessageW(h, kMnSizeWindow, 1, 0); InvalidateRect(h, nullptr, TRUE);
	RECT rc{}; MONITORINFO info{}; info.cbSize = sizeof info; const POINT at = menuSearch.place; // (where it opened, as far as it fits there)
	if (GetWindowRect(h, &rc) && MonitorAreas(MonitorFromPoint(at, MONITOR_DEFAULTTONEAREST), &info)) {
		const LONG x = (std::max)(info.rcWork.left, (std::min)(at.x, info.rcWork.right - (rc.right - rc.left))), y = (std::max)(info.rcMonitor.top, (std::min)(at.y, info.rcMonitor.bottom - (rc.bottom - rc.top)));
		if (x != rc.left || y != rc.top) SetWindowPos(h, nullptr, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
	}
	bool typed; { std::lock_guard l(menuSearch.lock); typed = !menuSearch.text.empty(); }
	if (!typed) return;
	for (int n = GetMenuItemCount(root), i = 0; i < n; ++i) {
		MENUITEMINFOW mii{}; mii.cbSize = sizeof mii; mii.fMask = MIIM_FTYPE | MIIM_STATE | MIIM_ID;
		if (!GetMenuItemInfoW(root, static_cast<UINT>(i), TRUE, &mii) || (mii.fType & MFT_SEPARATOR) || (mii.fState & MFS_DISABLED) || mii.wID == kMenuSearchRow) continue;
		SendMessageW(h, kMnSelectItem, static_cast<WPARAM>(i), 0); break;
	}
}
// The entry that is highlighted in the last open submenu.
inline bool MenuEntryLit(HMENU menu, HMENU& in, int& item)
{
	for (int n = GetMenuItemCount(menu), i = 0; i < n; ++i) {
		MENUITEMINFOW mii{}; mii.cbSize = sizeof mii; mii.fMask = MIIM_STATE | MIIM_SUBMENU;
		if (!GetMenuItemInfoW(menu, static_cast<UINT>(i), TRUE, &mii) || !(mii.fState & MFS_HILITE)) continue;
		if (mii.hSubMenu && MenuWindowOf(mii.hSubMenu) && MenuEntryLit(mii.hSubMenu, in, item)) return true;
		in = menu; item = i; return true;
	}
	return false;
}
inline LRESULT CALLBACK MenuClickHook(int code, WPARAM wp, LPARAM lp)
{
	auto& c = menuClick; const MSG* m = reinterpret_cast<const MSG*>(lp);
	if (code == MSGF_MENU && m && m->message == WM_MOUSEWHEEL && MenuWheel(m, m->pt)) return 1;
	if (code == MSGF_MENU && m && c.root && MenuSearchKey(m, c.root)) return 1;
	if (code == MSGF_MENU && m && c.root && m->message == WM_KEYDOWN && m->wParam == VK_RETURN) { // Enter takes such an entry as a click does
		HMENU menu = nullptr; int item = -1; MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_DATA | MIIM_ID | MIIM_SUBMENU | MIIM_STATE;
		if (MenuEntryLit(c.root, menu, item) && GetMenuItemInfoW(menu, static_cast<UINT>(item), TRUE, &mii)) {
			if (mii.wID == kMenuSearchRow) return 1;
			if (mii.hSubMenu && mii.dwItemData == kMenuEntryChosen && !(mii.fState & MFS_DISABLED)) { c.chosen = mii.wID; EndMenu(); return 1; }
		}
	}
	if (code == MSGF_MENU && c.root && m && (m->message == WM_LBUTTONDOWN || m->message == WM_LBUTTONDBLCLK || m->message == WM_LBUTTONUP)) {
		const POINT at = m->pt;
		HMENU menu = nullptr; int item = -1; const bool hit = MenuEntryAt(c.root, at, menu, item);
		if (std::getenv("LB_TRACE_MENU")) std::fprintf(stderr, "LB_MENU button %s at %ld,%ld entry %d\n", m->message == WM_LBUTTONUP ? "up" : "down", at.x, at.y, item);
		if (m->message != WM_LBUTTONUP) { c.pressed = true; c.menu = menu; c.item = item; }
		else {
			const bool same = c.pressed ? menu == c.menu && item == c.item : GetTickCount64() - c.since > 300 && (std::abs(at.x - c.opened.x) > 8 || std::abs(at.y - c.opened.y) > 8);
			c.pressed = true; c.menu = nullptr; c.item = -1;
			if (hit && menu == c.root && menuSearch.on.load() && GetMenuItemID(menu, item) == kMenuSearchRow) return 1; // (the search field stays)
			MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_DATA | MIIM_ID | MIIM_SUBMENU | MIIM_STATE;
			if (hit && same && GetMenuItemInfoW(menu, static_cast<UINT>(item), TRUE, &mii) && mii.hSubMenu && mii.dwItemData == kMenuEntryChosen && !(mii.fState & MFS_DISABLED)) {
				c.chosen = mii.wID; EndMenu(); return 1;
			}
		}
	}
	return CallNextHookEx(nullptr, code, wp, lp);
}
inline void DropMenuBar(Win* w)
{
	HMENU bar = std::exchange(w->menu, nullptr); if (!bar) return;
	SetMenu(w->hwnd, nullptr);
	for (int n = GetMenuItemCount(bar); n > 0; --n) RemoveMenu(bar, static_cast<UINT>(n - 1), MF_BYPOSITION);
	DestroyMenu(bar);
}

struct CreateReq { double x, y, w, h; std::uint32_t style, guest_id; Win* out; };
struct FrameReq { Win* w; double x, y, cw, ch; };
struct TitleReq { Win* w; std::wstring title; };

// The guest installs the menu after ordering the main document window.
// Only maximize once. A later restore, another document or a tool panel
// must not steal focus or override the user's placement.
//
// R581: a further document whose window fills the work area when it comes was maximised when its project was saved (the guest knows only its frame): it
// is a maximised one here too. Each window is looked at once.
inline bool FillsWorkArea(HWND h)
{
    RECT r{}; MONITORINFO m{sizeof m}; if (!GetWindowRect(h, &r) || !MonitorAreas(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m)) return false;
    const RECT& a = m.rcWork; return r.left <= a.left && r.top <= a.top + 1 && r.right >= a.right && r.bottom >= a.bottom - 1;
}
inline void MaximizeInitialDocument(Win* w)
{
    static bool done = false; // window thread
    if (done && !w->placed && w->menu && w->decorated && !w->fixed && !w->crop && IsWindowVisible(w->hwnd) && !GetWindow(w->hwnd, GW_OWNER) &&
        (GetWindowLongPtrW(w->hwnd, GWL_STYLE) & WS_MAXIMIZEBOX)) {
        w->placed = true; if (!std::getenv("LB_KEEP_WINDOW_SIZE") && !IsIconic(w->hwnd) && !IsZoomed(w->hwnd) && FillsWorkArea(w->hwnd)) ShowWindow(w->hwnd, SW_MAXIMIZE);
        return;
    }
    if (done || !w->menu || !w->decorated || w->fixed || w->crop ||
        !IsWindowVisible(w->hwnd) || GetWindow(w->hwnd, GW_OWNER) ||
        !(GetWindowLongPtrW(w->hwnd, GWL_STYLE) & WS_MAXIMIZEBOX)) return;
    done = w->placed = true;
    if (std::getenv("LB_KEEP_WINDOW_SIZE") || IsIconic(w->hwnd)) return;
    if (!IsZoomed(w->hwnd)) ShowWindow(w->hwnd, SW_MAXIMIZE);
    if (std::getenv("LB_TRACE_WINDOWS"))
        std::fprintf(stderr, "LB_INITIAL_DOCUMENT w=%u maximized=%d\n", w->guest_id, IsZoomed(w->hwnd) != FALSE);
}

inline DWORD StyleFor(bool decorated, bool fixed = false, bool plain = false)
{
	if (decorated && plain) return StyleFor(true, fixed) & ~(WS_MINIMIZEBOX | WS_MAXIMIZEBOX);
	// (WS_CLIPCHILDREN: the editors of Windows plug-ins are child windows)
	if (!decorated) return WS_POPUP | WS_CLIPCHILDREN;
	return WS_CLIPCHILDREN | (fixed ? (WS_OVERLAPPEDWINDOW & ~(WS_THICKFRAME | WS_MAXIMIZEBOX)) : WS_OVERLAPPEDWINDOW);
}

// The dark Windows title bar of LogicBridge's windows (see kMsgCreate).
inline void DarkTitleBar(HWND h)
{
	if (h == nullptr || std::getenv("LB_LIGHT_TITLEBAR") != nullptr) return;
	const BOOL dark = TRUE;
	DwmSetWindowAttribute(h, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof dark);
	const COLORREF caption = RGB(44, 44, 44), text = RGB(222, 222, 222);
	DwmSetWindowAttribute(h, 35 /* DWMWA_CAPTION_COLOR */, &caption, sizeof caption);
	DwmSetWindowAttribute(h, 36 /* DWMWA_TEXT_COLOR */, &text, sizeof text);
}

// The Win32 thread owns HWND lifetime and the AppKit level of each window.
// Keep the foreground app and the relative order of equal-level peers intact.
// No HWND is made globally topmost, activated or reparented here.
struct OrderReq { std::uint64_t handle; int place; std::uint32_t relative; int level; };

inline BOOL CALLBACK CollectOrderedWindows(HWND hwnd, LPARAM context)
{
    auto& windows = S().by_hwnd;
    auto it = windows.find(hwnd);
    if (it != windows.end() && IsWindowVisible(hwnd) && !IsIconic(hwnd))
        reinterpret_cast<std::vector<Win*>*>(context)->push_back(it->second);
    return TRUE;
}

inline bool PlaceAfter(HWND target, HWND preceding)
{
    if (target == preceding) return true;
    // Only use peers in this server as Z-order anchors. Never cross into
    // the global topmost band, even if a window was externally promoted.
    if (!target || !preceding || !S().by_hwnd.count(target) || !S().by_hwnd.count(preceding))
        return false;
    if ((GetWindowLongPtrW(preceding, GWL_EXSTYLE) | GetWindowLongPtrW(target, GWL_EXSTYLE)) & WS_EX_TOPMOST)
        return false;
    return SetWindowPos(target, preceding, 0, 0, 0, 0,
                        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER) != FALSE;
}

inline void OrderWindows(const OrderReq* request)
{
    Win* target = nullptr;
    if (request) {
        std::lock_guard lock(S().lock);
        auto it = S().windows.find(request->handle);
        if (it == S().windows.end()) return;
        target = it->second;
        target->level = request->level;
        if (request->place == 2) target->sheet_of = request->relative;
    }
    if (S().by_hwnd.size() < 2) return;
    std::vector<Win*> actual;
    actual.reserve(S().by_hwnd.size());
    if (!EnumWindows(CollectOrderedWindows, reinterpret_cast<LPARAM>(&actual)) || actual.size() < 2) return;

    // Plan the entire order first. Activation may have raised a normal
    // window ahead of a panel, even without an explicit order request.
    auto desired = actual;
    for (size_t i = 1; i < desired.size(); ++i) {
        size_t pos = i;
        while (pos && desired[pos-1]->level < desired[i]->level) --pos;
        if (pos != i) std::rotate(desired.begin()+pos, desired.begin()+i, desired.begin()+i+1);
    }
    if (request && request->place) {
        const bool above = request->place > 0;
        auto src = std::find(desired.begin(), desired.end(), target);
        auto ref = desired.end();
        for (auto it = desired.begin(); it != desired.end(); ++it) {
            if (request->relative ? (*it)->guest_id != request->relative : (*it)->level != target->level)
                continue;
            ref = it;
            if (above || request->relative) break;
        }
        // A missing reference must not turn into orderFront:, and a
        // relative order can never override a different AppKit level.
        if (src != desired.end() && ref != desired.end() && src != ref && (*ref)->level == target->level) {
            auto dest = above ? ref : ref+1;
            if (src < dest) std::rotate(src, src+1, dest);
            else if (dest < src) std::rotate(dest, src, src+1);
        }
    }
    // A sheet is where its window is, whatever its own level: before it. (A window that was clicked at its edge or title bar
    // had been raised over its own sheet, which was then out of sight while it still held the window.)
    for (size_t n = 0; n < actual.size(); ++n) {
        Win* sheet = actual[n];
        if (!sheet->sheet_of) continue;
        const auto src = std::find(desired.begin(), desired.end(), sheet);
        const auto parent = std::find_if(desired.begin(), desired.end(), [&](Win* w) { return w->guest_id == sheet->sheet_of; });
        if (src == desired.end() || parent == desired.end() || src == parent || src + 1 == parent) continue;
        if (src < parent) std::rotate(src, src + 1, parent);
        else std::rotate(parent, src, src + 1);
    }
    if (actual == desired) return;

    // Anchor at the desired highest peer and extend the ordered chain.
    // Moving earlier peers behind it also handles orderFront: without
    // HWND_TOP or the (possibly foreign) predecessor of our first window.
    for (size_t i = 1; i < desired.size(); ++i) {
        auto after = std::find(actual.begin(), actual.end(), desired[i-1]) + 1;
        auto src = std::find(actual.begin(), actual.end(), desired[i]);
        if (src == after) continue;
        if (!PlaceAfter((*src)->hwnd, desired[i-1]->hwnd)) return;
        if (src < after) std::rotate(src, src+1, after);
        else std::rotate(after, src, src+1);
    }
}

inline LRESULT CALLBACK ControlProc(HWND h, UINT msg, WPARAM wp, LPARAM lp)
{
	switch (msg) {
    case kMsgOrder:
        OrderWindows(reinterpret_cast<const OrderReq*>(lp));
        return 0;
    case kMsgPointerHold: SetPointerHold(wp != 0); return 0;
    case kMsgCall: RunPlugIn(reinterpret_cast<PlugInCall*>(lp)); return 0; // a plug-in's work (lb_vst3.hpp)
    case kMsgWindowFocus: {
        // GetFocus is local to this Win32 GUI thread. Resolve the opaque handle
        // here under the lifetime lock, never pass a borrowed Win* from the guest
        // thread. A queued destroy erases this handle before destroying its HWND.
        const auto handle = static_cast<std::uint64_t>(wp);
        std::uint32_t guestId = 0;
        bool focused = false, visible = false;
        {
            std::lock_guard l(S().lock);
            const auto it = S().windows.find(handle);
            if (it == S().windows.end() || !it->second->hwnd) return 0;
            const HWND hwnd = it->second->hwnd;
            guestId = it->second->guest_id;
            focused = GetFocus() == hwnd;
            // A minimized window retains WS_VISIBLE but holds no usable native
            // keyboard focus. A destroyed or invalid HWND is not visible.
            visible = IsWindowVisible(hwnd) && !IsIconic(hwnd);
        }
        const bool holds = focused && visible;
        if (ManualTrace())
            std::fprintf(stderr, "LB_NATIVE_FOCUS ns=%llu w=%u focused=%d visible=%d holds=%d\n",
                (unsigned long long)NowNs(), guestId, focused, visible, holds);
        return holds ? 1 : 0;
    }
	case kMsgCreate: {
		auto* r = reinterpret_cast<CreateReq*>(lp);
		auto* w = new Win(); w->guest_id = r->guest_id; w->decorated = (r->style & 1) != 0;
		RECT rc=ClientPixels(r->x,r->y,r->w,r->h);
        w->dpi=MonitorDpi(MonitorFromRect(&rc,MONITOR_DEFAULTTONEAREST));
		const DWORD style = StyleFor(w->decorated);
		AdjustWindowRectExForDpi(&rc, style, FALSE, 0, w->dpi);
		bool clamped = w->decorated && ClampToWorkArea(rc);
		// A new window that would reach below the work area (behind the taskbar or off the screen) is moved up
		// as far as its top allows, decorated or not.
		{
			MONITORINFO mi{}; mi.cbSize = sizeof(mi);
			if (MonitorAreas(MonitorFromRect(&rc, MONITOR_DEFAULTTONEAREST), &mi) && rc.bottom > mi.rcWork.bottom) {
				const LONG up = (std::min)(rc.bottom - mi.rcWork.bottom, (std::max)(0L, rc.top - mi.rcWork.top));
				if (up > 0) { OffsetRect(&rc, 0, -up); clamped = true; }
			}
		}
		if (std::getenv("LB_TRACE_DPI"))
			std::fprintf(stderr,"LB_DPI_REQUEST window=%u input=%.2f,%.2f %.2fx%.2f target=%u rect=%ld,%ld,%ld,%ld\n",
				w->guest_id,double(r->x),double(r->y),double(r->w),double(r->h),w->dpi,rc.left,rc.top,rc.right,rc.bottom);
		{ std::lock_guard l(S().lock); }
		w->hwnd = CreateWindowExW(0, L"LogicBridgeWindow", L"", style, rc.left, rc.top,
			rc.right - rc.left, rc.bottom - rc.top, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
		// Windows integration: a dark title bar in the grey of the in-window menu bar (AppKit's dark
		// mainMenuBarColor, 44/44/44), so that both read as one strip. The attributes are ignored by Windows
		// versions that do not know them (caption and text colour need Windows 11). LB_LIGHT_TITLEBAR=1 keeps
		// the system's default title bar.
		if (w->hwnd != nullptr && w->decorated && std::getenv("LB_LIGHT_TITLEBAR") == nullptr) {
			const BOOL dark = TRUE;
			DwmSetWindowAttribute(w->hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof dark);
			const COLORREF caption = RGB(44, 44, 44), text = RGB(222, 222, 222);
			DwmSetWindowAttribute(w->hwnd, 35 /* DWMWA_CAPTION_COLOR */, &caption, sizeof caption);
			DwmSetWindowAttribute(w->hwnd, 36 /* DWMWA_TEXT_COLOR */, &text, sizeof text);
		}
		{
			std::lock_guard l(S().lock);
			S().by_hwnd[w->hwnd] = w;
		}
		if (w->hwnd) {
            TraceWindow(w, "create");
            if (UINT actual=GetDpiForWindow(w->hwnd)) w->dpi=actual;
            if (std::getenv("LB_TRACE_DPI"))
                std::fprintf(stderr,"LB_DPI window=%u dpi=%u v2=%d bridge=%d\n",w->guest_id,w->dpi,
                    AreDpiAwarenessContextsEqual(GetWindowDpiAwarenessContext(w->hwnd),DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2),int(dpiBridge.load()));
            if (clamped) PushFrame(w);
            if (auto f = WindowMadeOrGone()) f(w, true);
        }
		r->out = w;
		return 0;
	}
	case kMsgDecorate: {
		// A window gets or loses the Windows frame; its content stays where it is on the screen.
		auto* w = reinterpret_cast<Win*>(lp);
		const bool decorated = wp != 0;
		if (w->decorated == decorated) return 0;
		ReleaseHeld(w);
		RECT cr; GetClientRect(w->hwnd, &cr); POINT p{0, 0}; ClientToScreen(w->hwnd, &p);
		w->decorated = decorated;
		const bool visible = IsWindowVisible(w->hwnd) != FALSE;
		SetWindowLongPtrW(w->hwnd, GWL_STYLE, static_cast<LONG_PTR>(StyleFor(decorated, w->fixed, w->plain) | (visible ? WS_VISIBLE : 0)));
		RECT rc{p.x, p.y, p.x + cr.right, p.y + cr.bottom};
		AdjustWindowRectExForDpi(&rc, StyleFor(decorated, w->fixed, w->plain), w->menu != nullptr, 0, w->dpi);
		SetWindowPos(w->hwnd, nullptr, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
		if (decorated) DarkTitleBar(w->hwnd);
		// Without a frame: the rounded corners and shadow of a macOS window (Windows 11; ignored elsewhere).
		const int corners = decorated ? 0 : 2 /* DWMWCP_ROUND */;
		DwmSetWindowAttribute(w->hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corners, sizeof corners);
		return 0;
	}
	case kMsgChrome: {
		// The guest's window draws its own title bar (a frame view of its own) and gets the Windows frame instead: the
		// top `crop` rows of its frame are not shown. The guest's frame keeps its place on the screen; the client area
		// shows the rest of it.
		auto* w = reinterpret_cast<Win*>(lp);
		const int crop = static_cast<int>(wp & 0xFFFF);
		const bool fixed = (wp & 0x10000) != 0;
		ReleaseHeld(w);
		RECT cr; GetClientRect(w->hwnd, &cr); POINT p{0, 0}; ClientToScreen(w->hwnd, &p);
		const LONG guest_top = p.y + w->top_gap, guest_h = (std::max)(0L, cr.bottom - w->top_gap);
		const int menu_gap = w->top_gap + w->crop;
		w->cropPoints=crop/(dpiBridge ? WireScale() : ScaleForDpi(w->dpi));
        w->crop=std::lround(w->cropPoints*ScaleForDpi(w->dpi)); w->fixed = fixed;
		w->top_gap = menu_gap - w->crop;
		const bool visible = IsWindowVisible(w->hwnd) != FALSE;
		SetWindowLongPtrW(w->hwnd, GWL_STYLE, static_cast<LONG_PTR>(StyleFor(w->decorated, fixed, w->plain) | (visible ? WS_VISIBLE : 0)));
		RECT rc{p.x, guest_top, p.x + cr.right, guest_top + guest_h};
		rc.top -= w->top_gap;
		AdjustWindowRectExForDpi(&rc, StyleFor(w->decorated, fixed, w->plain), w->menu != nullptr, 0, w->dpi);
		SetWindowPos(w->hwnd, nullptr, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
		InvalidateRect(w->hwnd, nullptr, FALSE);
		return 0;
	}
	case kMsgButtons: {
		auto* w = reinterpret_cast<Win*>(lp); const bool plain = (wp & 1) != 0;
		EnableMenuItem(GetSystemMenu(w->hwnd, FALSE), SC_CLOSE, MF_BYCOMMAND | (wp & 2 ? MF_GRAYED : MF_ENABLED));
		if (plain == w->plain) return 0;
		w->plain = plain;
		if (!w->decorated) return 0;
		SetWindowLongPtrW(w->hwnd, GWL_STYLE, static_cast<LONG_PTR>(StyleFor(true, w->fixed, plain) | (IsWindowVisible(w->hwnd) ? WS_VISIBLE : 0)));
		SetWindowPos(w->hwnd, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
		return 0;
	}
	case kMsgDestroy: {
		auto* w = reinterpret_cast<Win*>(lp);
        TraceWindow(w, "destroy");
        ForgetPress(w->hwnd);
        if (auto f = WindowMadeOrGone()) f(w, false);
		{ std::lock_guard l(S().lock); S().by_hwnd.erase(w->hwnd); }
		GpuDropWindow(w);
		DropMenuBar(w);
		DestroyWindow(w->hwnd);
		{ std::lock_guard l(w->pixels_lock); if (w->dib) DeleteObject(w->dib); }
		if (w->sized) CloseHandle(w->sized);
		delete w;
		return 0;
	}
	case kMsgFrame: {
		auto* r = reinterpret_cast<FrameReq*>(lp);
		{
			// What is queued about its frame was reported before the guest gave it this one: the reports that follow tell where it is now.
			std::lock_guard l(S().lock); auto& pending = S().queue; const std::uint64_t id = r->w->guest_id;
			for (auto it = pending.begin(); it != pending.end();) it = it->type == kEvFrame && it->window == id ? pending.erase(it) : it + 1;
		}
        // A guest position request can cross a monitor boundary. Size the
        // client and non-client areas using the same destination density.
        UINT targetDpi=r->w->dpi;
        RECT rc=ClientPixels(r->x,r->y,r->cw,r->ch,&targetDpi);
        rc=OuterWindowRect(rc,StyleFor(r->w->decorated,r->w->fixed,r->w->plain),
                           r->w->menu!=nullptr,r->w->cropPoints,targetDpi);
		bool clamped = r->w->decorated && !IsZoomed(r->w->hwnd) && ClampToWorkArea(rc);
		// Placed before it is shown (where it first appears): not below the work area (see kMsgCreate).
		if (!IsWindowVisible(r->w->hwnd)) {
			MONITORINFO mi{}; mi.cbSize = sizeof(mi);
			if (MonitorAreas(MonitorFromRect(&rc, MONITOR_DEFAULTTONEAREST), &mi) && rc.bottom > mi.rcWork.bottom) {
				const LONG up = (std::min)(rc.bottom - mi.rcWork.bottom, (std::max)(0L, rc.top - mi.rcWork.top));
				if (up > 0) { OffsetRect(&rc, 0, -up); clamped = true; }
			}
		}
		{
			Win* w = r->w;
			static const bool at_once = std::getenv("LB_SIZE_AT_ONCE") != nullptr;
			RECT now{}, inside{}; GetWindowRect(w->hwnd, &now); GetClientRect(w->hwnd, &inside);
			const int wide = rc.right - rc.left, high = rc.bottom - rc.top;
			const bool sized = wide != now.right - now.left || high != now.bottom - now.top;
			if (!at_once && sized && !clamped && w->gpu != nullptr && targetDpi == w->dpi && SizedByUser() != w->guest_id && IsWindowVisible(w->hwnd) &&
				!IsZoomed(w->hwnd) && !IsIconic(w->hwnd) && GetWindow(w->hwnd, GW_CHILD) == nullptr) {
				if (w->held_ready) { const HWND at = w->hwnd; ReleaseHeld(w); if (FindHwnd(at) != w) return 0; } // (the picture for the one before is there: it is shown)
				const int cw = inside.right + wide - (now.right - now.left), ch = inside.bottom + high - (now.bottom - now.top);
				if (cw > 0 && ch - w->top_gap > 0) {
					const bool first = w->held_w == 0;
					w->held = rc; w->held_dpi = targetDpi; w->held_cw = cw; w->held_ch = ch; w->held_h = ch - w->top_gap; w->held_w = cw;
					if (first) SetTimer(w->hwnd, kHeldTimer, 400, nullptr); // (no picture comes: then without)
					return 0;
				}
			}
			if (w->held_w != 0) { KillTimer(w->hwnd, kHeldTimer); w->held_w = 0; w->held_h = 0; w->held_ready = false; GpuRepaint(w); }
		}
        const UINT savedDpi=r->w->preparedDpi;
        r->w->preparedDpi=targetDpi;
		SetWindowPos(r->w->hwnd, nullptr, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER | SWP_NOACTIVATE);
        r->w->preparedDpi=savedDpi;
		if (clamped) PushFrame(r->w);
		return 0;
	}
	case kMsgMenu: {
		// Attach the menu bar: the client area keeps its place and size; menu bar and gap are added above it.
		auto* w = reinterpret_cast<Win*>(lp); HMENU menu = reinterpret_cast<HMENU>(wp);
		if (w->menu && menu) { if (CopyMenuBar(menu, w->menu)) DrawMenuBar(w->hwnd); return 0; }
		ReleaseHeld(w);
		if (menu) {
			HMENU bar = CreateMenu(); MENUINFO mi{}; mi.cbSize = sizeof(mi); mi.fMask = MIM_STYLE; mi.dwStyle = MNS_NOTIFYBYPOS; SetMenuInfo(bar, &mi);
			CopyMenuBar(menu, bar); menu = bar;
		}
		RECT rc; GetClientRect(w->hwnd, &rc); MapWindowPoints(w->hwnd, nullptr, reinterpret_cast<POINT*>(&rc), 2);
		rc.top += w->top_gap;
		DropMenuBar(w); w->menu = menu; if (menu) SetMenu(w->hwnd, menu);
		const UINT dpi = GetDpiForWindow(w->hwnd);
		w->top_gap = ContentTopGap(menu!=nullptr,w->crop,dpi ? dpi : w->dpi);
		rc.top -= w->top_gap;
		AdjustWindowRectExForDpi(&rc, StyleFor(w->decorated, w->fixed, w->plain), menu != nullptr, 0, w->dpi);
		const bool clamped = w->decorated && ClampToWorkArea(rc);
		SetWindowPos(w->hwnd, nullptr, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
		if (clamped) PushFrame(w);
		DrawMenuBar(w->hwnd); InvalidateRect(w->hwnd, nullptr, FALSE);
		MaximizeInitialDocument(w);
		return 0;
	}
	case kMsgPopup: {
		struct PopupReq { Win* w; HMENU menu; int x, y; UINT result; };
		auto* r = reinterpret_cast<PopupReq*>(lp);
		SetForegroundWindow(r->w->hwnd);
        // A menu can serve both the menu bar (WM_MENUCOMMAND by position)
        // and a synchronous context popup (TPM_RETURNCMD by command ID).
        // With MNS_NOTIFYBYPOS on the tracking root Windows returns zero for
        // the first item, indistinguishable from cancellation. Keep all other
        // style bits and the submenu styles intact. Restore the root before
        // handing control back to AppKit.
        MENUINFO style{};
        style.cbSize=sizeof(style);
        style.fMask=MIM_STYLE;
        if (!GetMenuInfo(r->menu,&style)) return 0;
        const bool byPosition=(style.dwStyle & MNS_NOTIFYBYPOS)!=0;
        if (byPosition) {
            style.dwStyle &= ~MNS_NOTIFYBYPOS;
            if (!SetMenuInfo(r->menu,&style)) return 0;
        }
		S().in_popup = true; lb_menu_open = true;
		menuClick = MenuClick{r->menu}; GetCursorPos(&menuClick.opened); menuClick.since = GetTickCount64();
		MenuHook();
		r->result = static_cast<UINT>(TrackPopupMenu(r->menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, r->x, r->y, 0, r->w->hwnd, nullptr));
		if (r->result == 0) r->result = menuClick.chosen;
		menuClick = MenuClick{};
        if (byPosition) {
            style.dwStyle |= MNS_NOTIFYBYPOS;
            if (!SetMenuInfo(r->menu,&style))
                std::fprintf(stderr,"LB_MENU failed to restore tracking style (%lu)\n",GetLastError());
        }
        ForgetPress(r->w->hwnd);
        S().in_popup = false; lb_menu_open = false;
		PostMessageW(r->w->hwnd, WM_NULL, 0, 0);
		if (wp == 1) SetEvent(menuSearch.done);
		return 0;
	}
	case kMsgMenuFilled: MenuFilled(reinterpret_cast<HMENU>(lp)); return 0;
	case kMsgShow: {
		auto* w = reinterpret_cast<Win*>(lp);
        TraceWindow(w, wp ? "show" : "hide", static_cast<int>(wp));
		if (!wp || !IsWindowVisible(w->hwnd)) ReleaseHeld(w);
		ShowWindow(w->hwnd, wp == 0 ? SW_HIDE : wp == 2 ? SW_SHOW : SW_SHOWNOACTIVATE);
		if (wp == 2) SetForegroundWindow(w->hwnd);
		if (wp) MaximizeInitialDocument(w);
		// LB_SHOT_ON_SHOW=<folder>: each window is captured 0.6 s after it is shown (short-lived windows such as the
		// splash panel, which scripted captures cannot time).
		if (wp != 0 && std::getenv("LB_SHOT_ON_SHOW") != nullptr) {
			const UINT_PTR t = SetTimer(w->hwnd, 0x4C42, std::getenv("LB_SHOT_DELAY_MS") ? std::atoi(std::getenv("LB_SHOT_DELAY_MS")) : 600, nullptr);
			std::fprintf(stderr, "LB_SHOT_ON_SHOW window %u shown (mode %u), capture in 0.6 s (timer %llu)\n", w->guest_id, static_cast<unsigned>(wp), static_cast<unsigned long long>(t));
		}
		return 0;
	}
	case kMsgTitle: {
		auto* r = reinterpret_cast<TitleReq*>(lp);
		SetWindowTextW(r->w->hwnd, r->title.c_str());
		return 0;
	}
	default: break;
	}
	return DefWindowProcW(h, msg, wp, lp);
}

inline void StartTestSizing()
{
	if (std::getenv("LB_TEST_MOVING")) CreateThread(nullptr, 0, [](LPVOID) -> DWORD {
		double sec = 0; std::sscanf(std::getenv("LB_TEST_MOVING"), "%lf", &sec); Sleep(static_cast<DWORD>(sec * 1000));
		HWND h = nullptr; std::uint32_t id = 0; { std::lock_guard l(S().lock); for (auto& [x, w] : S().by_hwnd) if (w->decorated && IsWindowVisible(x) && w->menu == nullptr && w->guest_id >= id) { h = x; id = w->guest_id; } }
		if (h) PostMessageW(h, kMsgTestMoving, 0, 0);
		return 0;
	}, nullptr, 0, nullptr);
	if (!std::getenv("LB_TEST_SIZING")) return;
	CreateThread(nullptr, 0, [](LPVOID) -> DWORD {
		double sec = 0; std::sscanf(std::getenv("LB_TEST_SIZING"), "%lf", &sec); Sleep(static_cast<DWORD>(sec * 1000));
		HWND h = nullptr; if (std::getenv("LB_TEST_SIZING_NEWEST")) { std::lock_guard l(S().lock); std::uint64_t last = 0; for (auto& [x, w] : S().by_hwnd) if (w->decorated && IsWindowVisible(x) && w->guest_id > last) { last = w->guest_id; h = x; } } else { std::lock_guard l(S().lock); for (auto& [x, w] : S().by_hwnd) if (w->decorated && IsWindowVisible(x) && (w->menu != nullptr) != (std::getenv("LB_TEST_SIZING_SMALL") != nullptr)) h = x; }
		if (h) PostMessageW(h, kMsgTestSizing, 0, 0);
		return 0;
	}, nullptr, 0, nullptr);
}
inline DWORD WINAPI UiThread(LPVOID)
{
	EnsureDpiMode();
    if (!std::getenv("LB_DPI_UNAWARE"))
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    SetThreadDpiHostingBehavior(DPI_HOSTING_BEHAVIOR_MIXED); // the windows of plug-ins that know no scale (lb_vst3.hpp, enlarged)
    WNDCLASSEXW wc{sizeof(wc)};
	wc.style = CS_DBLCLKS; wc.lpfnWndProc = &WndProc; wc.hInstance = GetModuleHandleW(nullptr);
	wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.lpszClassName = L"LogicBridgeWindow";
	// The executable's own icon (resource 1: the original Logic Pro icon, see scripts/make_logic_icon.ps1), at the
	// sizes Windows asks for (title bar, Alt+Tab, taskbar); the generic one only when the build had no icon.
	wc.hIcon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR));
	wc.hIconSm = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
	if (!wc.hIcon) wc.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
	lb_objc4::SeeFaults(); // R556: for the report of a crash
	RegisterClassExW(&wc);
	WNDCLASSEXW cc{sizeof(cc)}; cc.lpfnWndProc = &ControlProc; cc.hInstance = wc.hInstance; cc.lpszClassName = L"LogicBridgeControl";
	RegisterClassExW(&cc);
	S().msg_window = CreateWindowExW(0, L"LogicBridgeControl", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, wc.hInstance, nullptr);
	SetEvent(S().ready);
	if (UsePostedPointerPosition()) StartTestSizing();
	MSG m;
	while (GetMessageW(&m, nullptr, 0, 0) > 0) {
		// No TranslateMessage for the guest's windows: their characters come from ToUnicode. The windows of plug-ins want it.
		if ((m.message == WM_KEYDOWN || m.message == WM_SYSKEYDOWN) && m.hwnd != nullptr && FindHwnd(m.hwnd) == nullptr) TranslateMessage(&m);
		DispatchMessageW(&m);
	}
	return 0;
}
inline void EnsureThread()
{
	std::call_once(S().once, [] {
		S().ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
		CreateThread(nullptr, 0, &UiThread, nullptr, 0, &S().thread_id);
		WaitForSingleObject(S().ready, INFINITE);
	});
}
// LB_TEST_MOVING=<seconds>:<dx>:<dy>:<steps>, on an isolated test desktop only: the newest window without a menu is moved as its title bar
// does it, one step per 7 ms: how long a step takes, and whether somebody puts the window somewhere else meanwhile.
inline void TestMoving(Win* w)
{
	double sec = 0; int dx = 0, dy = 0, steps = 100;
	if (std::sscanf(std::getenv("LB_TEST_MOVING"), "%lf:%d:%d:%d", &sec, &dx, &dy, &steps) < 4 || steps < 1) return;
	const HWND h = w->hwnd; RECT start{}; GetWindowRect(h, &start); const std::uint64_t t0 = NowNs(); std::uint64_t last = t0; double longest = 0, gap = 0; int late = 0, moved = 0;
	SendMessageW(h, WM_ENTERSIZEMOVE, 0, 0); LONG px = start.left, py = start.top;
	for (int i = 1; i <= 2 * steps && FindHwnd(h) == w; ++i) {
		RECT now{}; GetWindowRect(h, &now); if (now.left != px || now.top != py) ++moved;
		const double part = i <= steps ? double(i) / steps : double(2 * steps - i) / steps;
		px = start.left + std::lround(dx * part); py = start.top + std::lround(dy * part);
		const std::uint64_t s0 = NowNs(); gap = (std::max)(gap, (s0 - last) / 1e6); if (s0 - last > 14000000) ++late; last = s0;
		SetWindowPos(h, nullptr, px, py, 0, 0, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE); longest = (std::max)(longest, (NowNs() - s0) / 1e6);
		const std::uint64_t until = s0 + 7000000; MSG m;
		do { while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&m); if (NowNs() < until) Sleep(1); } while (NowNs() < until);
	}
	if (FindHwnd(h) == w) SendMessageW(h, WM_EXITSIZEMOVE, 0, 0);
	std::fprintf(stderr, "LB_MOVING %d steps in %.0f ms, longest move %.1f ms, longest gap %.1f ms, later than 14 ms %d, moved by others %d\n", 2 * steps, (NowNs() - t0) / 1e6, longest, gap, late, moved);
}
inline Win* Lookup(std::uint64_t handle) { std::lock_guard l(S().lock); auto it = S().windows.find(handle); return it == S().windows.end() ? nullptr : it->second; }
#include "lb_gpu.hpp"
// For lb_vst3.hpp: a call on this thread, and the window with the guest's number (with the row its frame begins at).
inline void PlugIns(void (**run)(void (*)(void*), void*), HWND (**window)(std::uint64_t, int*))
{
	*run = [](void (*f)(void*), void* p) {
		EnsureThread();
		if (GetCurrentThreadId() == S().thread_id) { f(p); return; }
		static thread_local struct Done { HANDLE h = CreateEventW(nullptr, FALSE, FALSE, nullptr); ~Done() { CloseHandle(h); } } done;
		PlugInCall call{f, p, done.h, {false}};
		SendMessageW(S().msg_window, kMsgCall, 0, reinterpret_cast<LPARAM>(&call));
		if (!call.taken) return; // (the window thread is gone: the program ends)
		// Messages other threads send to windows of this one are answered meanwhile, as within SendMessage.
		while (MsgWaitForMultipleObjects(1, &done.h, FALSE, INFINITE, QS_SENDMESSAGE) != WAIT_OBJECT_0) { MSG m; PeekMessageW(&m, nullptr, 0, 0, PM_NOREMOVE | PM_QS_SENDMESSAGE); }
	};
	*window = [](std::uint64_t number, int* top) -> HWND {
		std::lock_guard l(S().lock);
		for (auto& [h, w] : S().by_hwnd) if (w->guest_id == number) { *top = w->top_gap; return h; }
		return nullptr;
	};
}
#include "lb_metal_host.hpp"


// ---------------------------------------------------------------- keyboard layout ('uchr' source for the guest)
// The character the key (macOS virtual key code) gives in the layer (1 Shift, 2 Caps Lock, 4 Option = AltGr) of the
// current Windows layout: the code point (Latin-1 as itself, others | 0x01000000 as X keysyms do), a dead key as
// 0x40000000 | its spacing character, 0 for none.
inline WPARAM WinVkForMacKey(std::uint32_t mac)
{
	return mac < 255 ? Places().vk[mac] : 0;
}
inline std::uint32_t KeySymbolIn(HKL hkl, std::uint32_t mac, std::uint32_t layer);
// R540: kept per layout. A table of all keys was made anew with every tool tip that names a key: 3 ms each time.
LB_SYSV inline std::uint32_t KeySymbol(std::uint32_t mac, std::uint32_t layer)
{
	if (WinVkForMacKey(mac) == 0) return 0;
	HKL hkl = GetKeyboardLayout(S().thread_id);
	static std::mutex mutex; static HKL of = nullptr; static std::unordered_map<std::uint32_t, std::uint32_t> known;
	std::lock_guard lock(mutex);
	if (of != hkl) { known.clear(); of = hkl; }
	const auto [at, fresh] = known.try_emplace(mac << 8 | (layer & 0xFF), 0);
	if (fresh) at->second = KeySymbolIn(hkl, mac, layer);
	return at->second;
}
inline std::uint32_t KeySymbolIn(HKL hkl, std::uint32_t mac, std::uint32_t layer)
{
	const WPARAM vk = WinVkForMacKey(mac);
	BYTE state[256] = {};
	if (layer & 1) state[VK_SHIFT] = state[VK_LSHIFT] = 0x80;
	if (layer & 2) state[VK_CAPITAL] = 0x01;
	if (layer & 4) state[VK_CONTROL] = state[VK_LCONTROL] = state[VK_MENU] = state[VK_RMENU] = 0x80;
	const UINT scan = MapVirtualKeyExW(static_cast<UINT>(vk), MAPVK_VK_TO_VSC, hkl);
	WCHAR buf[8] = {};
	int n = ToUnicodeEx(static_cast<UINT>(vk), scan, state, buf, 8, 0x4, hkl);
	if (n < 0) {
		// A dead key: clear the keyboard's dead-key state again (its spacing form is in buf).
		BYTE clean[256] = {}; WCHAR tmp[8];
		while (ToUnicodeEx(VK_SPACE, MapVirtualKeyExW(VK_SPACE, MAPVK_VK_TO_VSC, hkl), clean, tmp, 8, 0x4, hkl) < 0) {}
		return 0x40000000u | buf[0];
	}
	if (n == 0) return 0;
	std::uint32_t cp = buf[0];
	if (n >= 2 && cp >= 0xD800 && cp < 0xDC00) cp = 0x10000 + ((cp - 0xD800) << 10) + (buf[1] - 0xDC00);
	if (cp < 0x20 || cp == 0x7F) return 0;
	return cp < 0x100 ? cp : (0x01000000u | cp);
}
LB_SYSV inline std::uint32_t Compose(std::uint32_t base, std::uint32_t combining)
{
	if (base > 0xFFFF || combining > 0xFFFF) return 0;
	WCHAR in[2] = {static_cast<WCHAR>(base), static_cast<WCHAR>(combining)}, out[4] = {};
	const int n = NormalizeString(NormalizationC, in, 2, out, 4);
	return n == 1 ? out[0] : 0;
}
// The current layout as macOS names it: "<ID suffix>\t<localized name>", e.g. "German\tGerman" for
// com.apple.keylayout.German, "US\tU.S." for com.apple.keylayout.US. Apps choose resources by it (Logic its key
// command set "U.S..logikcs", "German.logikcs"). Windows layouts without a macOS counterpart get "US\tU.S." as macOS
// falls back to. [ASSUMPTION: names as in macOS 15 with English UI; checked against Logic's key command files.]
LB_SYSV inline void KeyboardLayoutName(char* out, std::uint32_t size)
{
	if (out == nullptr || size == 0) return;
	const auto hkl = reinterpret_cast<std::uintptr_t>(GetKeyboardLayout(S().thread_id));
	const unsigned device = static_cast<unsigned>((hkl >> 16) & 0xFFFF), lang = static_cast<unsigned>(hkl & 0xFFFF);
	static const struct { unsigned id; const char* name; } layouts[] = {
		{0x0409, "US\tU.S."}, {0x0809, "British\tBritish"}, {0x0407, "German\tGerman"}, {0x0C07, "Austrian\tAustrian"},
		{0x0807, "SwissGerman\tSwiss German"}, {0x100C, "SwissFrench\tSwiss French"}, {0x040C, "French\tFrench"},
		{0x080C, "Belgian\tBelgian"}, {0x0410, "Italian\tItalian"}, {0x040A, "Spanish-ISO\tSpanish - ISO"},
		{0x0C0A, "Spanish-ISO\tSpanish - ISO"}, {0x041D, "Swedish-Pro\tSwedish - Pro"}, {0x0406, "Danish\tDanish"},
		{0x0414, "Norwegian\tNorwegian"}, {0x040B, "Finnish\tFinnish"}, {0x0413, "Dutch\tDutch"},
		{0x0816, "Portuguese\tPortuguese"}, {0x0416, "Brazilian\tBrazilian"}, {0x0415, "Polish\tPolish"},
		{0x0405, "Czech\tCzech"}, {0x0419, "Russian\tRussian"}, {0x0411, "US\tU.S."}, {0x0804, "US\tU.S."},
	};
	const char* name = "US\tU.S.";
	for (const auto& l : layouts) if (l.id == device) { name = l.name; break; }
	if (device != lang && std::strcmp(name, "US\tU.S.") == 0)
		for (const auto& l : layouts) if (l.id == lang) { name = l.name; break; }
	std::snprintf(out, size, "%s", name);
}
// ------------------------------------------------------------------ guest API
LB_SYSV inline void Init(std::uint32_t wake_port)
{
	EnsureThread();
	// The guest created the port with a receive right only (CoreFoundation would otherwise watch a send right for
	// port death). The wake-up needs a send right to copy; it is added here, after CFMachPort looked at the port.
	const auto inserted = darling_windows_mach_port_insert_right(darling_windows_mach_task_self(), wake_port, wake_port,
		20 /* MACH_MSG_TYPE_MAKE_SEND */);
	if (inserted != 0) std::fprintf(stderr, "LB_WINSRV wake port %u: no send right (0x%x); window events will not arrive\n",
		wake_port, static_cast<unsigned>(inserted));
	S().wake_port = wake_port;
}
// The guest's pointer: 0 when there is none like that. A handle stays valid.
inline void CursorLog(const char* what, std::uint64_t cursor, const char* text) // LB_CURSOR_LOG=1: every change of the pointer, for tests
{
	static const bool on = std::getenv("LB_CURSOR_LOG") != nullptr; if (!on) return;
	static std::mutex m; static std::unordered_map<std::uint64_t, std::string> names; std::lock_guard l(m);
	if (text) { names[cursor] = text; return; }
	const auto it = names.find(cursor); std::fprintf(stderr, "LB_CURSOR_LOG %s %s\n", what, it == names.end() ? "arrow (default)" : it->second.c_str()); std::fflush(stderr);
}
LB_SYSV inline std::uint64_t CursorNamed(const char* name) { const auto c = reinterpret_cast<std::uint64_t>(NamedCursor(name)); CursorLog("", c, name); return c; }
LB_SYSV inline std::uint64_t CursorImage(const std::uint32_t* pixels, std::uint32_t w, std::uint32_t h, std::int32_t hx, std::int32_t hy) { const auto c = reinterpret_cast<std::uint64_t>(MadeCursor(pixels, w, h, hx, hy)); std::uint32_t sum = 0; for (std::uint32_t i = 0; pixels && i < w * h; ++i) sum = sum * 31 + pixels[i]; char t[80]; std::snprintf(t, sizeof t, "picture %ux%u hot %d,%d #%08x", w, h, hx, hy, sum); CursorLog("", c, t); return c; }
LB_SYSV inline void CursorSet(std::uint64_t cursor)
{
	const HCURSOR c = cursor ? reinterpret_cast<HCURSOR>(cursor) : LoadCursorW(nullptr, IDC_ARROW);
	if (GuestCursor().exchange(c) == c) return;
	CursorLog("now", cursor, nullptr);
	std::vector<HWND> all; { std::lock_guard l(S().lock); for (const auto& [h, w] : S().by_hwnd) all.push_back(h); }
	for (HWND h : all) PostMessageW(h, kMsgCursor, 0, 0);
}
LB_SYSV inline std::uint32_t ScreenCount() { return static_cast<std::uint32_t>(Desktop().size()); }
LB_SYSV inline void ScreenFrame(std::uint32_t index, double* frame, double* visible)
{
    auto& list=Desktop();
    auto d=list[index<list.size()?index:0];
    const double unit=dpiBridge ? WireScale() : d.scale();
    if (frame) { frame[0]=d.x*unit; frame[1]=d.y*unit; frame[2]=d.width()*unit; frame[3]=d.height()*unit; }
    if (visible) {
        visible[0]=d.pointX(d.work.left)*unit; visible[1]=d.pointY(d.work.top)*unit;
        visible[2]=(d.work.right-d.work.left)*unit/d.scale(); visible[3]=(d.work.bottom-d.work.top)*unit/d.scale();
    }
}
// The guest opts in only when the per-window backing methods are installed.
LB_SYSV inline unsigned DpiDisplay(unsigned index, double* data) {
    dpiBridge=true;
    const auto& list=Desktop();
    if (data && index<list.size()) {
        auto d=list[index];
        data[0]=d.x; data[1]=d.y; data[2]=d.width(); data[3]=d.height(); data[4]=d.scale();
        data[5]=d.bounds.right-d.bounds.left; data[6]=d.bounds.bottom-d.bounds.top;
        data[7]=displayGeneration.load();
    }
    return unsigned(list.size());
}
LB_SYSV inline double WindowScale(std::uint64_t handle) {
    std::lock_guard l(S().lock);
    auto it=S().windows.find(handle);
    if (it!=S().windows.end()) {
        UINT dpi=GetDpiForWindow(it->second->hwnd);
        if (dpi) return ScaleForDpi(dpi);
    }
    return Desktop().front().scale();
}
// Display timing for CVDisplayLink (LogicBridge). lbws_screen_refresh_rate: the refresh rate of the primary display in Hz
// (the desktop composition rate, which follows the primary monitor: 143.9 Hz on a 144 Hz panel), 0 when unknown.
// lbws_wait_vblank: blocks until the next vertical blank of the primary display's output, so a display link ticks in
// phase with the monitor as on macOS; returns 0, or -1 when no output can be waited on (the caller then keeps time itself).
LB_SYSV inline double ScreenRefreshRate(std::uint32_t)
{
	using DwmTiming = HRESULT (WINAPI*)(HWND, DWM_TIMING_INFO*);
	static const auto timing = [] {
		HMODULE dwm = LoadLibraryW(L"dwmapi.dll");
		return dwm ? reinterpret_cast<DwmTiming>(GetProcAddress(dwm, "DwmGetCompositionTimingInfo")) : nullptr;
	}();
	if (timing) {
		DWM_TIMING_INFO info{}; info.cbSize = sizeof info;
		if (SUCCEEDED(timing(nullptr, &info)) && info.rateRefresh.uiDenominator != 0 && info.rateRefresh.uiNumerator != 0)
			return static_cast<double>(info.rateRefresh.uiNumerator) / info.rateRefresh.uiDenominator;
	}
	DEVMODEW mode{}; mode.dmSize = sizeof mode;
	if (EnumDisplaySettingsW(nullptr, ENUM_CURRENT_SETTINGS, &mode) && mode.dmDisplayFrequency > 1)
		return static_cast<double>(mode.dmDisplayFrequency);
	return 0;
}
inline IDXGIOutput* PrimaryDxgiOutput()
{
	static IDXGIOutput* output = [] () -> IDXGIOutput* {
		using CreateFactory = HRESULT (WINAPI*)(REFIID, void**);
		HMODULE dxgi = LoadLibraryW(L"dxgi.dll");
		auto create = dxgi ? reinterpret_cast<CreateFactory>(GetProcAddress(dxgi, "CreateDXGIFactory1")) : nullptr;
		IDXGIFactory1* factory = nullptr;
		if (!create || FAILED(create(__uuidof(IDXGIFactory1), reinterpret_cast<void**>(&factory)))) return nullptr;
		IDXGIOutput* found = nullptr;
		IDXGIAdapter1* adapter = nullptr;
		for (UINT a = 0; !found && factory->EnumAdapters1(a, &adapter) != DXGI_ERROR_NOT_FOUND; ++a) {
			IDXGIOutput* out = nullptr;
			for (UINT o = 0; !found && adapter->EnumOutputs(o, &out) != DXGI_ERROR_NOT_FOUND; ++o) {
				DXGI_OUTPUT_DESC desc{};
				if (SUCCEEDED(out->GetDesc(&desc)) && desc.AttachedToDesktop &&
					desc.DesktopCoordinates.left <= 0 && desc.DesktopCoordinates.top <= 0 &&
					desc.DesktopCoordinates.right > 0 && desc.DesktopCoordinates.bottom > 0)
					found = out;
				else
					out->Release();
			}
			adapter->Release();
		}
		factory->Release();
		return found;
	}();
	return output;
}
// lbws_current_thread_id: the Windows id of the calling thread (diagnostics: LB_SAMPLE_THREAD of the profiler).
LB_SYSV inline std::uint32_t CurrentThreadId() { return GetCurrentThreadId(); }

LB_SYSV inline int WaitVblank()
{
	IDXGIOutput* output = PrimaryDxgiOutput();
	if (output == nullptr || FAILED(output->WaitForVBlank())) return -1;
	return 0;
}
LB_SYSV inline double ScreenScale(std::uint32_t index)
{
    if (!index) return WireScale();
    const auto& list=Desktop();
    return list[index<list.size()?index:0].scale();
}
LB_SYSV inline void ScreenContentArea(std::uint32_t index, double* area)
{
    const auto& list=Desktop();
    auto d=list[index<list.size()?index:0];
    RECT rc{0,0,100,100};
    AdjustWindowRectExForDpi(&rc,StyleFor(true),TRUE,0,d.dpi);
    const LONG top=-rc.top+MulDiv(6,d.dpi,USER_DEFAULT_SCREEN_DPI);
    ScreenFrame(index,nullptr,area);
    const double offset=top*(dpiBridge ? WireScale()/d.scale() : 1);
    area[1]+=offset; area[3]=(std::max)(0.,area[3]-offset);
}
LB_SYSV inline std::uint64_t WindowCreate(double x, double y, double w, double h, std::uint32_t style, std::uint32_t guest_id)
{
	EnsureThread();
	CreateReq r{x, y, w, h, style, guest_id, nullptr};
	SendMessageW(S().msg_window, kMsgCreate, 0, reinterpret_cast<LPARAM>(&r));
	if (r.out == nullptr || r.out->hwnd == nullptr) return 0;
	std::lock_guard l(S().lock);
	const std::uint64_t handle = S().next_handle++;
	S().windows[handle] = r.out;
	return handle;
}
// lbws_window_set_chrome: the window's own title bar (the top `crop` pixels of its frame) is replaced by the Windows
// frame; fixed: the window cannot be resized (no sizing border, no maximize button).
LB_SYSV inline void WindowSetChrome(std::uint64_t handle, std::uint32_t crop, std::uint32_t fixed)
{
	if (Win* w = Lookup(handle)) SendMessageW(S().msg_window, kMsgChrome, (crop & 0xFFFF) | (fixed ? 0x10000 : 0), reinterpret_cast<LPARAM>(w));
}
LB_SYSV inline void WindowSetButtons(std::uint64_t number, std::uint32_t without)
{
	Win* w = nullptr;
	{ std::lock_guard l(S().lock); for (auto& [h, each] : S().by_hwnd) if (each->guest_id == number) w = each; }
	if (w) SendMessageW(S().msg_window, kMsgButtons, without, reinterpret_cast<LPARAM>(w));
}
LB_SYSV inline void WindowSetDecorated(std::uint64_t handle, std::uint32_t decorated)
{
	if (Win* w = Lookup(handle)) SendMessageW(S().msg_window, kMsgDecorate, decorated ? 1 : 0, reinterpret_cast<LPARAM>(w));
}
LB_SYSV inline void WindowDestroy(std::uint64_t handle)
{
	Win* w = nullptr;
	{ std::lock_guard l(S().lock); auto it = S().windows.find(handle); if (it == S().windows.end()) return; w = it->second; S().windows.erase(it); }
	SendMessageW(S().msg_window, kMsgDestroy, 0, reinterpret_cast<LPARAM>(w));
}
LB_SYSV inline void WindowSetFrame(std::uint64_t handle, double x, double y, double w, double h)
{
	if (Win* win = Lookup(handle)) { FrameReq r{win, x, y, w, h}; SendMessageW(S().msg_window, kMsgFrame, 0, reinterpret_cast<LPARAM>(&r)); }
}
LB_SYSV inline void WindowShow(std::uint64_t handle, std::uint32_t mode)
{
	if (Win* win = Lookup(handle)) SendMessageW(S().msg_window, kMsgShow, mode, reinterpret_cast<LPARAM>(win));
}
// Guest queries the native focus now; its asynchronous event queue remains
// independent and is still used for FocusGained/FocusLost delivery.
LB_SYSV inline std::uint32_t WindowHasKeyboardFocus(std::uint64_t handle)
{
    {
        std::lock_guard l(S().lock);
        // This also avoids creating the UI thread for unknown/zero handles.
        if (S().windows.find(handle) == S().windows.end()) return 0;
    }
    // The control callback looks up the handle again on the owning thread.
    // Never hold the window/queue lock across SendMessage.
    return SendMessageW(S().msg_window, kMsgWindowFocus, static_cast<WPARAM>(handle), 0) != 0;
}
LB_SYSV inline void WindowOrder(std::uint64_t handle, int place, std::uint32_t relative, int level)
{
    OrderReq request{handle, place, relative, level};
    SendMessageW(S().msg_window, kMsgOrder, 0, reinterpret_cast<LPARAM>(&request));
}
LB_SYSV inline void WindowSetTitle(std::uint64_t handle, const char* utf8)
{
	Win* win = Lookup(handle);
	if (!win || !utf8) return;
	const int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
	TitleReq r{win, std::wstring(n > 0 ? n - 1 : 0, L'\0')};
	if (n > 1) MultiByteToWideChar(CP_UTF8, 0, utf8, -1, r.title.data(), n);
	SendMessageW(S().msg_window, kMsgTitle, 0, reinterpret_cast<LPARAM>(&r));
}
// Copy a top-down BGRA image into the window's DIB; (x, y, rw, rh) is the dirty rectangle.
LB_SYSV inline void WindowPresent(std::uint64_t handle, const void* bytes, std::uint32_t width, std::uint32_t height,
	std::uint32_t row_bytes, std::int32_t x, std::int32_t y, std::int32_t rw, std::int32_t rh)
{
	Win* win = Lookup(handle);
	if (!win || !bytes || width == 0 || height == 0) return;
	S().stat_presents++;
	{
		std::lock_guard l(win->pixels_lock);
		if (!win->dib || win->bw != static_cast<int>(width) || win->bh != static_cast<int>(height)) {
			if (win->dib) DeleteObject(win->dib);
			BITMAPINFO bi{}; bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
			bi.bmiHeader.biWidth = static_cast<LONG>(width); bi.bmiHeader.biHeight = -static_cast<LONG>(height);
			bi.bmiHeader.biPlanes = 1; bi.bmiHeader.biBitCount = 32; bi.bmiHeader.biCompression = BI_RGB;
			win->dib = CreateDIBSection(nullptr, &bi, DIB_RGB_COLORS, &win->bits, nullptr, 0);
			win->bw = static_cast<int>(width); win->bh = static_cast<int>(height);
			x = 0; y = 0; rw = static_cast<int>(width); rh = static_cast<int>(height);
		}
		if (!win->bits) return;
		if (rw <= 0 || rh <= 0) { x = 0; y = 0; rw = static_cast<int>(width); rh = static_cast<int>(height); }
		const int x0 = (std::max)(0, x), y0 = (std::max)(0, y);
		const int x1 = (std::min)(static_cast<int>(width), x + rw), y1 = (std::min)(static_cast<int>(height), y + rh);
		for (int row = y0; row < y1; ++row)
			std::memcpy(static_cast<std::uint8_t*>(win->bits) + static_cast<std::size_t>(row) * width * 4 + x0 * 4,
				static_cast<const std::uint8_t*>(bytes) + static_cast<std::size_t>(row) * row_bytes + x0 * 4,
				static_cast<std::size_t>(x1 - x0) * 4);
		RECT r{x0, y0 + win->top_gap, x1, y1 + win->top_gap};
		if (y0 == 0 && win->top_gap > 0) r.top = 0;
		InvalidateRect(win->hwnd, &r, FALSE);
	}
}
// ---- native menus (guest: darling/backend/Win32Display.m). A menu handle is its HMENU. ----
inline void DarkMenus()
{
	// Dark pop-up menus (Windows 10 1903 and later) through uxtheme's unnamed exports, as other dark Win32
	// programs do; without them the menus stay light. The bar itself is painted in WndProc (WM_UAH*).
	static bool done = false; if (done) return; done = true;
	if (std::getenv("LB_LIGHT_TITLEBAR") != nullptr) return;
	if (HMODULE ux = LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32)) {
		using SetMode = int (WINAPI*)(int); using Flush = void (WINAPI*)();
		if (auto set_mode = reinterpret_cast<SetMode>(GetProcAddress(ux, MAKEINTRESOURCEA(135)))) set_mode(2 /* ForceDark */);
		if (auto flush = reinterpret_cast<Flush>(GetProcAddress(ux, MAKEINTRESOURCEA(136)))) flush();
	}
	S().menu_back = CreateSolidBrush(RGB(44, 44, 44)); S().menu_hot = CreateSolidBrush(RGB(70, 70, 70));
}
LB_SYSV inline std::uint64_t MenuCreate(std::uint32_t bar)
{
	DarkMenus();
	if (!S().menu_ready) S().menu_ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
	HMENU m = bar ? CreateMenu() : CreatePopupMenu();
	MENUINFO mi{}; mi.cbSize = sizeof(mi); mi.fMask = MIM_STYLE; mi.dwStyle = MNS_NOTIFYBYPOS;
	if (std::getenv("LB_TEST_SCREEN") && !bar) { MONITORINFO i{}; i.cbSize = sizeof i; if (MonitorAreas(MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY), &i)) { mi.fMask |= MIM_MAXHEIGHT; mi.cyMax = static_cast<UINT>(i.rcMonitor.bottom - i.rcMonitor.top); } }
	SetMenuInfo(m, &mi);
	return reinterpret_cast<std::uint64_t>(m);
}
LB_SYSV inline void MenuDestroy(std::uint64_t menu) { if (menu) DestroyMenu(reinterpret_cast<HMENU>(menu)); }
LB_SYSV inline void MenuReset(std::uint64_t menu)
{
	HMENU m = reinterpret_cast<HMENU>(menu);
	for (int n = GetMenuItemCount(m); n > 0; --n) {
		MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_BITMAP; const bool read = GetMenuItemInfoW(m, static_cast<UINT>(n - 1), TRUE, &mii);
		RemoveMenu(m, static_cast<UINT>(n - 1), MF_BYPOSITION);
		if (read && reinterpret_cast<std::uintptr_t>(mii.hbmpItem) > 16) DeleteObject(mii.hbmpItem); // (small numbers are Windows' own pictures)
	}
}
// The picture of the entry appended last: premultiplied BGRA, device pixels. Windows keeps a column for it between the check mark and the title.
LB_SYSV inline void MenuImage(std::uint64_t menu, const std::uint32_t* pixels, std::uint32_t width, std::uint32_t height)
{
	HMENU m = reinterpret_cast<HMENU>(menu); const int n = GetMenuItemCount(m);
	if (n <= 0 || !pixels || width == 0 || height == 0 || width > 512 || height > 512) return;
	BITMAPINFO info{}; info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER); info.bmiHeader.biWidth = static_cast<LONG>(width); info.bmiHeader.biHeight = -static_cast<LONG>(height); info.bmiHeader.biPlanes = 1; info.bmiHeader.biBitCount = 32;
	void* bits = nullptr; HBITMAP picture = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0); if (!picture) return;
	std::memcpy(bits, pixels, static_cast<std::size_t>(width) * height * 4);
	MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii); mii.fMask = MIIM_BITMAP; mii.hbmpItem = picture;
	if (!SetMenuItemInfoW(m, static_cast<UINT>(n - 1), TRUE, &mii)) DeleteObject(picture);
}
// flags: 1 separator, 2 disabled, 4 checked, 8 has submenu
LB_SYSV inline void MenuAppend(std::uint64_t menu, std::uint32_t ident, std::uint32_t flags, const char* utf8, std::uint64_t submenu)
{
	HMENU m = reinterpret_cast<HMENU>(menu);
	if (flags & 1) { AppendMenuW(m, MF_SEPARATOR, 0, nullptr); return; }
	std::wstring title;
	if (utf8) { const int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0); title.resize(n > 0 ? n - 1 : 0); if (n > 1) MultiByteToWideChar(CP_UTF8, 0, utf8, -1, title.data(), n); }
	MENUITEMINFOW mii{}; mii.cbSize = sizeof(mii);
	mii.fMask = MIIM_STRING | MIIM_ID | MIIM_STATE | MIIM_DATA | ((flags & 8) ? MIIM_SUBMENU : 0);
	mii.dwItemData = (flags & 16) ? kMenuEntryChosen : 0;
	mii.wID = ident; mii.dwTypeData = title.data(); mii.hSubMenu = reinterpret_cast<HMENU>(submenu);
	mii.fState = ((flags & 2) ? MFS_DISABLED : MFS_ENABLED) | ((flags & 4) ? MFS_CHECKED : 0);
	InsertMenuItemW(m, static_cast<UINT>(GetMenuItemCount(m)), TRUE, &mii);
}
LB_SYSV inline void WindowSetMenu(std::uint64_t handle, std::uint64_t menu)
{
	if (Win* win = Lookup(handle)) SendMessageW(S().msg_window, kMsgMenu, static_cast<WPARAM>(menu), reinterpret_cast<LPARAM>(win));
}
// Synchronous NSMenu tracking can be nested on a guest thread. Exchange
// the anchor by value so neither side retains pointers into a caller frame.
struct MenuEventAnchor { std::uint64_t host; double x,y; };
inline thread_local MenuEventAnchor contextAnchor{};
LB_SYSV inline void MenuAnchor(MenuEventAnchor* value)
{
    if (value) std::swap(contextAnchor, *value);
}
// A menu that is searched by typing (R583): MenuSearchMode(1), then MenuPopup() answers kMenuSearchChanged for each change of the text; the guest
// reads it, fills the menu and goes on waiting with MenuPopupMore().
inline const UINT* menuSearched = nullptr; // guest thread
inline std::uint32_t MenuSearchWait()
{
	HANDLE both[2] = {menuSearch.done, menuSearch.changed};
	if (WaitForMultipleObjects(2, both, FALSE, INFINITE) == WAIT_OBJECT_0 + 1) return kMenuSearchChanged;
	menuSearch.on = false; return *menuSearched;
}
LB_SYSV inline void MenuSearchMode(std::uint32_t on)
{
	auto& s = menuSearch; std::lock_guard l(s.lock); s.text.clear(); s.placed = false;
	if (!s.changed) { s.changed = CreateEventW(nullptr, FALSE, FALSE, nullptr); s.done = CreateEventW(nullptr, FALSE, FALSE, nullptr); }
	s.on = on != 0;
}
LB_SYSV inline void MenuSearchText(char* out, std::uint32_t size)
{
	std::lock_guard l(menuSearch.lock); const auto& t = menuSearch.text; const int n = WideCharToMultiByte(CP_UTF8, 0, t.data(), static_cast<int>(t.size()), out, static_cast<int>(size) - 1, nullptr, nullptr);
	out[n > 0 ? n : 0] = 0;
}
LB_SYSV inline std::uint32_t MenuPopupMore(std::uint64_t menu) { SendMessageW(S().msg_window, kMsgMenuFilled, 0, static_cast<LPARAM>(menu)); return MenuSearchWait(); }
// Shows a context menu at a screen position and waits; answers the chosen item's identifier, 0 for none.
LB_SYSV inline std::uint32_t MenuPopup(std::uint64_t handle, std::uint64_t menu, double sx, double sy)
{
	Win* win = Lookup(handle); if (!win || !menu) return 0;
    RECT rect{};
    POINT pt{};
    const char *forced=dpiBridge ? nullptr : std::getenv("LB_BACKING_SCALE");
    const double legacy=forced ? std::atof(forced) : WireScale();
    const double scale=dpiBridge ? ScaleForDpi(win->dpi) : (legacy>=0.5 && legacy<=4 ? legacy : 1.0);
    // Invert the window-local transform, including the bottom-up AppKit
    // origin. The top gap cancels against the content height.
    if (contextAnchor.host == handle && GetClientRect(win->hwnd,&rect) &&
        std::isfinite(contextAnchor.x) && std::isfinite(contextAnchor.y) &&
        std::abs(contextAnchor.x*scale)<INT_MAX/2 && std::abs(contextAnchor.y*scale)<INT_MAX/2 &&
        ClientToScreen(win->hwnd,&pt)) {
        sx=pt.x+std::round(contextAnchor.x*scale);
        sy=pt.y+rect.bottom-std::round(contextAnchor.y*scale);
        if (std::getenv("LB_TRACE_MENU"))
            std::fprintf(stderr,"LB_MENU anchor window=%u at=%.2f,%.2f scale=%.3f screen=%.0f,%.0f\n",
                         win->guest_id,contextAnchor.x,contextAnchor.y,scale,sx,sy);
    } else if (dpiBridge) {
        auto d=DisplayAt(sx/WireScale(),sy/WireScale());
        sx=d.pixelX(sx/WireScale()); sy=d.pixelY(sy/WireScale());
    }
    struct PopupReq { Win* w; HMENU menu; int x, y; UINT result; } r{win, reinterpret_cast<HMENU>(menu), static_cast<int>(sx), static_cast<int>(sy), 0};
	if (menuSearch.on.load()) { // (the request outlives this call: it is answered with each change of the search, see MenuPopupMore)
		static PopupReq held; held = r; ResetEvent(menuSearch.changed); ResetEvent(menuSearch.done); menuSearched = &held.result;
		PostMessageW(S().msg_window, kMsgPopup, 1, reinterpret_cast<LPARAM>(&held));
		return MenuSearchWait();
	}
	SendMessageW(S().msg_window, kMsgPopup, 0, reinterpret_cast<LPARAM>(&r));
    if (std::getenv("LB_TRACE_MENU"))
        std::fprintf(stderr,"LB_MENU popup result=%u\n",r.result);
	return r.result;
}
LB_SYSV inline std::uint32_t MenuTracking() { return S().menu_tracking.load() ? 1 : 0; }
LB_SYSV inline void MenuReady() { if (S().menu_ready) SetEvent(S().menu_ready); }
LB_SYSV inline std::uint32_t NextEvent(Event* out)
{
	auto& s = S();
	{
		std::lock_guard l(s.lock);
		if (s.queue.empty()) { s.wake_pending = false; return 0; }
		*out = s.queue.front(); s.queue.pop_front();
	}
	if (out->type==kEvFrame && std::getenv("LB_TRACE_DPI"))
        std::fprintf(stderr,"LB_DPI deliver w=%u wire=%.1fx%.1f\n",out->window,out->fw,out->fh);
    if (ManualTrace() && out->time_ns && (out->type==kEvMouseDown || out->type==kEvMouseUp ||
            (out->type==kEvMouseMove && out->button!=0xFFFFFFFFu))) {
        std::fprintf(stderr, "LB_ROUTE w=%u type=%u received=%llu delivered=%llu x=%.0f y=%.0f button=%u held=%u\n",
            out->window, out->type, (unsigned long long)out->time_ns, (unsigned long long)NowNs(),
            out->x, out->y, out->button, s.buttons.load());
    }
    static const bool timing = std::getenv("LB_INPUT_TIMING") != nullptr;
	if (timing && out->time_ns && out->type >= kEvMouseMove && out->type <= kEvKeyUp)
		std::fprintf(stderr, "LB_INPUT w=%u type=%u received=%llu delivered=%llu\n",
			out->window, out->type, (unsigned long long)out->time_ns, (unsigned long long)NowNs());
	return 1;
}
LB_SYSV inline std::uint32_t MouseButtons() { return S().buttons.load(); }
LB_SYSV inline void MouseLocation(double* x, double* y) {
    if (UsePostedPointerPosition()) {
        std::lock_guard l(S().lock);
        if (x) *x = S().postedPointerX;
        if (y) *y = S().postedPointerY;
        return;
    }
    POINT p{}; GetCursorPos(&p);
    if (dpiBridge) {
        auto d=DisplayFor(MonitorFromPoint(p,MONITOR_DEFAULTTONEAREST));
        if (x) *x=d.pointX(p.x)*WireScale();
        if (y) *y=d.pointY(p.y)*WireScale();
    } else { if (x) *x=p.x; if (y) *y=p.y; } }
LB_SYSV inline void PointerHold(int on) { if (S().msg_window) SendMessageW(S().msg_window, kMsgPointerHold, on != 0, 0); }
LB_SYSV inline void Beep() { MessageBeep(MB_OK); }
LB_SYSV inline double DoubleClickInterval() { return GetDoubleClickTime() / 1000.0; }

// ---------------------------------------------------------------- system alerts (CFUserNotification)
// On macOS a separate service (UserNotificationCenter) shows CFUserNotification alerts and answers the waiting
// application. Here the alert is a Windows task dialog with the application's own header, message and button
// titles; the answer is the index of the button: 0 default, 1 alternate, 2 other, 3 none (timed out or closed).
// The dialog is system UI, like the native menus, not part of Logic's own interface.
inline std::wstring AlertWide(const char* utf8)
{
	std::wstring r;
	if (utf8 == nullptr) return r;
	const int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
	r.resize(n > 0 ? n - 1 : 0);
	if (n > 1) MultiByteToWideChar(CP_UTF8, 0, utf8, -1, r.data(), n);
	return r;
}
struct AlertTimer { ULONGLONG deadline; };
inline HRESULT CALLBACK AlertCallback(HWND hwnd, UINT note, WPARAM, LPARAM, LONG_PTR data)
{
	const auto* timer = reinterpret_cast<const AlertTimer*>(data);
	if (note == 4 /* TDN_TIMER */ && timer != nullptr && timer->deadline != 0 && GetTickCount64() >= timer->deadline)
		PostMessageW(hwnd, WM_CLOSE, 0, 0);
	if (note == 0 /* TDN_CREATED */) {
		BOOL dark = TRUE;
		DwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof dark);
		SetForegroundWindow(hwnd);
	}
	return S_OK;
}
LB_SYSV inline int UserAlert(const char* header, const char* message, const char* defaultTitle, const char* alternateTitle,
	const char* otherTitle, int level, double timeout)
{
	// The task dialog lives in version 6 of the common controls; the process has no manifest asking for it, so an
	// activation context from the manifest Windows ships in shell32 (resource 124) is used for the call.
	using TaskDialogFn = HRESULT (WINAPI*)(const TASKDIALOGCONFIG*, int*, int*, BOOL*);
	static TaskDialogFn taskDialog = nullptr;
	static HANDLE context = INVALID_HANDLE_VALUE;
	static std::once_flag once;
	std::call_once(once, [] {
		wchar_t shell[MAX_PATH] = L"";
		GetSystemDirectoryW(shell, MAX_PATH);
		std::wcscat(shell, L"\\shell32.dll");
		ACTCTXW actctx{}; actctx.cbSize = sizeof actctx;
		actctx.dwFlags = ACTCTX_FLAG_RESOURCE_NAME_VALID;
		actctx.lpSource = shell; actctx.lpResourceName = MAKEINTRESOURCEW(124);
		context = CreateActCtxW(&actctx);
		ULONG_PTR cookie = 0;
		if (context != INVALID_HANDLE_VALUE && ActivateActCtx(context, &cookie)) {
			HMODULE comctl = LoadLibraryW(L"comctl32.dll");
			if (comctl) taskDialog = reinterpret_cast<TaskDialogFn>(GetProcAddress(comctl, "TaskDialogIndirect"));
			DeactivateActCtx(0, cookie);
		}
	});
	const std::wstring wHeader = AlertWide(header), wMessage = AlertWide(message);
	std::wstring titles[3] = { AlertWide(defaultTitle && *defaultTitle ? defaultTitle : "OK"), AlertWide(alternateTitle), AlertWide(otherTitle) };
	TASKDIALOG_BUTTON buttons[3]; UINT count = 0;
	for (int k = 0; k < 3; k++)
		if (!titles[k].empty()) { buttons[count].nButtonID = 100 + k; buttons[count].pszButtonText = titles[k].c_str(); count++; }
	std::fprintf(stderr, "LB_ALERT \"%s\": %s [%s|%s|%s]\n", header ? header : "", message ? message : "",
		defaultTitle ? defaultTitle : "OK", alternateTitle ? alternateTitle : "", otherTitle ? otherTitle : "");
	std::fflush(stderr);
	if (taskDialog == nullptr) {
		// Without the task dialog: a message box, its buttons stand for default (OK) and alternate (Cancel).
		const UINT icon = level == 0 ? MB_ICONERROR : level == 2 ? MB_ICONWARNING : MB_ICONINFORMATION;
		std::wstring text = wHeader.empty() ? wMessage : wHeader + L"\n\n" + wMessage;
		const int r = MessageBoxW(nullptr, text.c_str(), L"Logic Pro", (titles[1].empty() ? MB_OK : MB_OKCANCEL) | icon | MB_TOPMOST | MB_SETFOREGROUND);
		return r == IDOK ? 0 : r == IDCANCEL ? 1 : 3;
	}
	AlertTimer timer{ timeout > 0 ? GetTickCount64() + static_cast<ULONGLONG>(timeout * 1000) : 0 };
	TASKDIALOGCONFIG config{}; config.cbSize = sizeof config;
	config.dwFlags = TDF_POSITION_RELATIVE_TO_WINDOW | TDF_CALLBACK_TIMER | TDF_SIZE_TO_CONTENT;
	config.pszWindowTitle = L"Logic Pro";
	config.pszMainInstruction = wHeader.empty() ? nullptr : wHeader.c_str();
	config.pszContent = wMessage.empty() ? nullptr : wMessage.c_str();
	config.pButtons = buttons; config.cButtons = count; config.nDefaultButton = 100;
	config.pszMainIcon = level == 0 ? TD_ERROR_ICON : level == 2 ? TD_WARNING_ICON : level == 1 ? TD_INFORMATION_ICON : nullptr;
	config.pfCallback = AlertCallback; config.lpCallbackData = reinterpret_cast<LONG_PTR>(&timer);
	int pressed = 0;
	ULONG_PTR cookie = 0;
	const bool active = context != INVALID_HANDLE_VALUE && ActivateActCtx(context, &cookie);
	const HRESULT hr = taskDialog(&config, &pressed, nullptr, nullptr);
	if (active) DeactivateActCtx(0, cookie);
	if (FAILED(hr)) return 3;
	return pressed >= 100 && pressed <= 102 ? pressed - 100 : 3;
}

inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strncmp(n, "lbws_", 5) != 0) return 0;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("lbws_init", Init), LB_E("lbws_screen_count", ScreenCount), LB_E("lbws_screen_frame", ScreenFrame),
		LB_E("lbws_dpi_display", DpiDisplay), LB_E("lbws_window_scale", WindowScale),
		LB_E("lbws_window_create", WindowCreate), LB_E("lbws_window_destroy", WindowDestroy),
		LB_E("lbws_window_set_frame", WindowSetFrame), LB_E("lbws_window_show", WindowShow),
        LB_E("lbws_window_order", WindowOrder), LB_E("lbws_window_has_keyboard_focus", WindowHasKeyboardFocus),
		LB_E("lbws_window_set_title", WindowSetTitle), LB_E("lbws_window_present", WindowPresent),
		LB_E("lbws_window_set_decorated", WindowSetDecorated), LB_E("lbws_window_set_chrome", WindowSetChrome), LB_E("lbws_window_set_buttons", WindowSetButtons), LB_E("lbws_gpu_available", GpuAvailable),
		LB_E("lbws_mtl_texture_create", MtlTextureCreate), LB_E("lbws_mtl_texture_replace", MtlTextureReplace), LB_E("lbws_mtl_shader_create", MtlShaderCreate),
		LB_E("lbws_mtl_sampler_create", MtlSamplerCreate), LB_E("lbws_mtl_pipeline_create", MtlPipelineCreate), LB_E("lbws_mtl_submit", MtlSubmit), LB_E("lbws_mtl_texture_create2", MtlTextureCreate2), LB_E("lbws_mtl_texture_replace2", MtlTextureReplace2), LB_E("lbws_mtl_texture_read", MtlTextureRead), LB_E("lbws_gpu_texture_update", GpuTextureUpdate),
		LB_E("lbws_gpu_texture_release", GpuTextureRelease), LB_E("lbws_gpu_frame", GpuFrame), LB_E("lbws_gpu_texture_changed", GpuTextureChanged),
		LB_E("lbws_next_event", NextEvent), LB_E("lbws_mouse_location", MouseLocation), LB_E("lbws_mouse_buttons", MouseButtons), LB_E("lbws_beep", Beep), LB_E("lbws_pointer_hold", PointerHold), LB_E("lbws_window_sizing", WindowSizing), LB_E("lbws_window_takes", WindowTakes), LB_E("lbws_cursor_named", CursorNamed), LB_E("lbws_cursor_image", CursorImage), LB_E("lbws_cursor_set", CursorSet),
		LB_E("lbws_double_click_interval", DoubleClickInterval),
		LB_E("lbws_menu_create", MenuCreate), LB_E("lbws_menu_destroy", MenuDestroy), LB_E("lbws_menu_reset", MenuReset),
		LB_E("lbws_menu_append", MenuAppend), LB_E("lbws_menu_image", MenuImage), LB_E("lbws_window_set_menu", WindowSetMenu), LB_E("lbws_menu_popup", MenuPopup), LB_E("lbws_menu_search", MenuSearchMode), LB_E("lbws_menu_search_text", MenuSearchText), LB_E("lbws_menu_popup_more", MenuPopupMore), LB_E("lbws_menu_anchor", MenuAnchor),
		LB_E("lbws_menu_ready", MenuReady), LB_E("lbws_screen_scale", ScreenScale), LB_E("lbws_screen_refresh_rate", ScreenRefreshRate), LB_E("lbws_wait_vblank", WaitVblank), LB_E("lbws_current_thread_id", CurrentThreadId), LB_E("lbws_menu_tracking", MenuTracking), LB_E("lbws_screen_content_area", ScreenContentArea),
		LB_E("lbws_key_symbol", KeySymbol), LB_E("lbws_user_alert", UserAlert), LB_E("lbws_compose", Compose), LB_E("lbws_keyboard_layout_name", KeyboardLayoutName),
	};
#undef LB_E
	for (const auto& e : entries)
		if (std::strcmp(n, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_winsrv
