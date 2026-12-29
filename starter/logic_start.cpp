// "Logic Pro 13.exe": starts Logic without a console window and shows its splash at once.
//
// What start_user_test.ps1 and test_new13.ps1 did step by step in a console happens here in the background, side by side where the
// steps do not depend on each other: the check for new Windows plug-ins (bin/lbvst3scan.exe) and the new session's project copy
// (scripts/launch_instruments.py). Then LogicBridge.exe starts the runtime as before, its log goes to work/user-tests/<session>.
// The splash shown until Logic's own one is there is a picture of Logic's own one, taken on this computer at the last start
// (reports/splash.bmp). At the first start there is none, and the new plug-ins are checked, which takes minutes: a small window tells how far that is
// and stays until Logic's own splash comes. Both name what is being done meanwhile.
//
//   "Logic Pro 13.exe" [<project.logicx>]   the project itself is opened (as with File > Open), in the running Logic if there is one
//   "Logic Pro 13.exe" --integrate          projects look like files in Explorer and open with a double click (R555); --disintegrate: as before
#define NOMINMAX
#include <windows.h>
#include <windowsx.h>
#include <bcrypt.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <tlhelp32.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>
#include <vector>
#include "lb_project.hpp"
#pragma comment(lib, "version.lib")
namespace fs = std::filesystem;
using std::string; using std::wstring;

static fs::path gRoot, gWork, gDir;      // the runtime's folder, work, this session's log folder
// Installed by the setup (quellen/setup): this program lies beside "Logic Pro.app" and Runtime\, whose installed.txt names the user's folders. Else: the
// folder of the development, <project>/work/<runtime>.
static struct { bool on = false; fs::path data, music; string user, language; } gSetup;
static HWND gSplash;                     // the picture shown until Logic's own splash is up
static const wchar_t* splashName() { return gSetup.on ? L"LogicProStart" : L"LogicBridgeStart"; }
static CRITICAL_SECTION gLock; static wstring gStatus;
static bool gFirst = false; static wstring gName; static int gDone = 0, gAll = 0; // the first start: a plug-in's name and how far the check is
constexpr UINT kStatus = WM_APP + 1, kGone = WM_APP + 2, kFail = WM_APP + 3;

static wstring wide(const string& s) { const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0); wstring r(n, 0); MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), r.data(), n); return r; }
static string utf8(const wstring& s) { const int n = WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr); string r(n, 0); WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), r.data(), n, nullptr, nullptr); return r; }
static wstring lower(wstring s) { CharLowerBuffW(s.data(), DWORD(s.size())); return s; }
static void status(const wchar_t* text) { EnterCriticalSection(&gLock); gStatus = text; LeaveCriticalSection(&gLock); if (gSplash) PostMessageW(gSplash, kStatus, 0, 0); }

// ------------------------------------------------------------------------------------------------ pictures
struct Picture {
    int w = 0, h = 0; std::vector<DWORD> px; // top down, 0x00RRGGBB
    bool load(const fs::path& file) {
        std::ifstream f(file, std::ios::binary); BITMAPFILEHEADER a{}; BITMAPINFOHEADER b{};
        if (!f.read((char*)&a, sizeof a) || !f.read((char*)&b, sizeof b) || a.bfType != 0x4D42 || b.biBitCount != 32 || b.biWidth <= 0 || b.biHeight >= 0 || b.biWidth > 8000 || b.biHeight < -8000) return false;
        w = b.biWidth; h = -b.biHeight; px.resize(size_t(w) * h); f.seekg(a.bfOffBits); return bool(f.read((char*)px.data(), std::streamsize(px.size() * 4)));
    }
    bool save(const fs::path& file) const {
        const fs::path part = file.wstring() + L".new"; { std::ofstream f(part, std::ios::binary); BITMAPFILEHEADER a{}; BITMAPINFOHEADER b{};
        b.biSize = sizeof b; b.biWidth = w; b.biHeight = -h; b.biPlanes = 1; b.biBitCount = 32; a.bfType = 0x4D42; a.bfOffBits = sizeof a + sizeof b; a.bfSize = DWORD(a.bfOffBits + px.size() * 4);
        f.write((const char*)&a, sizeof a); f.write((const char*)&b, sizeof b); f.write((const char*)px.data(), std::streamsize(px.size() * 4)); if (!f) return false; }
        return MoveFileExW(part.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING) != 0;
    }
};
// What a window shows (rendered by itself, so nothing that lies above it gets into the picture).
static bool grab(HWND window, Picture& out) {
    RECT r{}; if (!GetWindowRect(window, &r)) return false;
    const int w = r.right - r.left, h = r.bottom - r.top; if (w < 50 || h < 50 || w > 8000 || h > 8000) return false;
    HDC screen = GetDC(nullptr), dc = CreateCompatibleDC(screen); BITMAPINFO bi{}; bi.bmiHeader = {sizeof(BITMAPINFOHEADER), w, -h, 1, 32, BI_RGB};
    void* bits = nullptr; HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0); bool good = false;
    if (bmp) { HGDIOBJ old = SelectObject(dc, bmp); good = PrintWindow(window, dc, 2 /* PW_RENDERFULLCONTENT */) != 0; GdiFlush(); SelectObject(dc, old);
        if (good) { out.w = w; out.h = h; out.px.assign((DWORD*)bits, (DWORD*)bits + size_t(w) * h); for (DWORD& p : out.px) p &= 0xFFFFFF; } DeleteObject(bmp); }
    DeleteDC(dc); ReleaseDC(nullptr, screen); return good;
}
// The layout's proportions (542 x 302 points).
static bool shaped(const Picture& p) { return p.w >= 271 && std::abs(p.h * 542.0 / p.w - 302) < 6; }
// Logic's splash with all it shows: the picture on the left and text on the right.
static bool complete(const Picture& p) {
    if (!shaped(p)) return false;
    const DWORD ground = p.px[size_t(p.h / 2) * p.w + 6]; auto marked = [&](double x0, double y0, double x1, double y1) { int n = 0;
        for (int y = int(p.h * y0); y < int(p.h * y1); y++) for (int x = int(p.w * x0); x < int(p.w * x1); x++) { const DWORD c = p.px[size_t(y) * p.w + x]; n += abs(int(c >> 8 & 255) - int(ground >> 8 & 255)) > 40; } return n; };
    return marked(.1, .2, .36, .62) > p.w * p.h / 60 && marked(.46, .3, .8, .45) > 60 && marked(.46, .68, .98, .9) > 200;
}
static Picture gPicture; static double gScale = 1; // pixels per point of the layout
static bool gApple = false; // (Apple's own faces are there)
static HFONT font(double points, int weight) {
    return CreateFontW(-int(points * gScale + .5), 0, 0, 0, weight, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, 0, points > 20 ? (gApple ? L"SF Pro Display" : L"Segoe UI") : (gApple && !gFirst ? L"SF Pro Text" : L"Segoe UI"));
}
static void write(HDC dc, const wstring& text, double x, double y, double w, double h, double points, int weight, COLORREF color, UINT how = DT_SINGLELINE | DT_VCENTER) {
    HFONT f = font(points, weight); HGDIOBJ old = SelectObject(dc, f); SetTextColor(dc, color); SetBkMode(dc, TRANSPARENT);
    RECT r{int(x * gScale + .5), int(y * gScale + .5), int((x + w) * gScale + .5), int((y + h) * gScale + .5)};
    DrawTextW(dc, text.c_str(), int(text.size()), &r, how | DT_NOPREFIX | DT_END_ELLIPSIS); SelectObject(dc, old); DeleteObject(f);
}
// The window is a picture with its own transparency: corners as round as those Windows 11 gives Logic's own splash, and a soft shadow
// in a margin around it. (Windows does not round every window without a frame when it is asked to.)
constexpr double FirstW = 472, FirstH = 120; // the window of the first start, in points
static int margin() { return int(28 * gScale + .5); }
static void show(HWND window) {
    const int m = margin(); RECT all{}; GetWindowRect(window, &all); const int aw = all.right - all.left, ah = all.bottom - all.top; RECT r{0, 0, aw - 2 * m, ah - 2 * m};
    HDC target = GetDC(nullptr), dc = CreateCompatibleDC(target); BITMAPINFO bi{}; bi.bmiHeader = {sizeof(BITMAPINFOHEADER), r.right, -r.bottom, 1, 32, BI_RGB};
    void* bits = nullptr; HBITMAP bmp = CreateDIBSection(target, &bi, DIB_RGB_COLORS, &bits, nullptr, 0); if (!bmp) { DeleteDC(dc); ReleaseDC(nullptr, target); return; }
    HGDIOBJ old = SelectObject(dc, bmp); COLORREF ground = RGB(50, 50, 50);
    if (gPicture.w == r.right && gPicture.h == r.bottom) {
        memcpy(bits, gPicture.px.data(), gPicture.px.size() * 4); const DWORD c = gPicture.px[size_t(194 * gScale) * gPicture.w + size_t(236 * gScale)]; ground = RGB(c >> 16 & 255, c >> 8 & 255, c & 255);
        RECT line{int(244 * gScale), int(186 * gScale), int(538 * gScale), int(203 * gScale)}; HBRUSH b = CreateSolidBrush(ground); FillRect(dc, &line, b); DeleteObject(b);
    } else {
        auto fill = [&](double x, double y, double w, double h, COLORREF c) { const RECT a{int(x * gScale + .5), int(y * gScale + .5), int((x + w) * gScale + .5), int((y + h) * gScale + .5)}; HBRUSH b = CreateSolidBrush(c); FillRect(dc, &a, b); DeleteObject(b); };
        fill(0, 0, FirstW, FirstH, RGB(32, 32, 32)); const int side = int(64 * gScale + .5);
        if (HICON icon = (HICON)LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON, 256, 256, 0)) { DrawIconEx(dc, int(24 * gScale + .5), int(28 * gScale + .5), icon, side, side, 0, nullptr, DI_NORMAL); DestroyIcon(icon); }
        EnterCriticalSection(&gLock); const wstring text = gStatus, name = gName; const int done = gDone, all = gAll; LeaveCriticalSection(&gLock);
        write(dc, L"Logic Pro", 108, 20, 340, 22, 16, FW_SEMIBOLD, RGB(255, 255, 255)); write(dc, text, 108, 45, 340, 18, 12, FW_NORMAL, RGB(208, 208, 208)); write(dc, name, 108, 63, 340, 18, 12, FW_NORMAL, RGB(150, 150, 150));
        fill(108, 92, 340, 4, RGB(62, 62, 62)); const double at = GetTickCount64() % 1600 / 1600.0 * 440 - 100; // (nothing to count: a piece that runs along)
        if (all > 0) fill(108, 92, 340.0 * done / all, 4, RGB(10, 132, 255)); else fill(108 + std::max(at, 0.0), 92, std::min(at + 100, 340.0) - std::max(at, 0.0), 4, RGB(10, 132, 255));
    }
    if (!gFirst) { EnterCriticalSection(&gLock); const wstring text = gStatus; LeaveCriticalSection(&gLock); write(dc, text, 252, 186, 284, 16, 11, FW_NORMAL, RGB(152, 152, 157)); }
    GdiFlush(); SelectObject(dc, old);
    BITMAPINFO bo{}; bo.bmiHeader = {sizeof(BITMAPINFOHEADER), aw, -ah, 1, 32, BI_RGB}; void* outer = nullptr;
    if (HBITMAP whole = CreateDIBSection(target, &bo, DIB_RGB_COLORS, &outer, nullptr, 0)) {
        const double radius = 8 * gScale, hw = r.right / 2.0, hh = r.bottom / 2.0, drop = 6 * gScale; DWORD* o = (DWORD*)outer; const DWORD* in = (const DWORD*)bits;
        auto outside = [&](double x, double y, double round) { const double dx = std::max(std::abs(x) - hw + round, 0.0), dy = std::max(std::abs(y) - hh + round, 0.0); // distance to the rounded edge
            return std::sqrt(dx * dx + dy * dy) - round + std::min(std::max(std::abs(x) - hw + round, std::abs(y) - hh + round), 0.0); };
        for (int y = 0; y < ah; y++) for (int x = 0; x < aw; x++) {
            const double px = x + .5 - aw / 2.0, py = y + .5 - ah / 2.0, cover = std::clamp(.5 - outside(px, py, radius), 0.0, 1.0);
            const double t = std::clamp((m - drop - std::max(outside(px, py - drop, radius * 2), 0.0)) / (m - drop), 0.0, 1.0), shade = .3 * t * t * t * (1 - cover);
            const DWORD c = cover > 0 ? in[size_t(std::clamp(y - m, 0, int(r.bottom) - 1)) * r.right + std::clamp(x - m, 0, int(r.right) - 1)] : 0; auto part = [&](int s) { return DWORD((c >> s & 255) * cover + .5) << s; };
            o[size_t(y) * aw + x] = DWORD((cover + shade) * 255 + .5) << 24 | part(16) | part(8) | part(0);
        }
        old = SelectObject(dc, whole); POINT from{}; SIZE size{aw, ah}; BLENDFUNCTION how{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
        UpdateLayeredWindow(window, target, nullptr, &size, dc, &from, 0, &how, ULW_ALPHA);
        if (const wchar_t* dump = _wgetenv(L"LB_START_PICTURE")) { Picture p; p.w = aw; p.h = ah; p.px.assign(o, o + size_t(aw) * ah); p.save(dump); } // (test aid)
        SelectObject(dc, old); DeleteObject(whole);
    }
    DeleteObject(bmp); DeleteDC(dc); ReleaseDC(nullptr, target);
}
static LRESULT CALLBACK splashProc(HWND h, UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_TIMER: case kStatus: show(h); return 0;
    case kGone: DestroyWindow(h); return 0;
    case WM_CLOSE: ShowWindow(h, SW_HIDE); return 0; // (Alt+F4: out of the way; Logic goes on starting)
    case WM_DESTROY: gSplash = nullptr; PostQuitMessage(0); return 0;
    case WM_NCHITTEST: return HTCAPTION;
    }
    return DefWindowProcW(h, m, w, l);
}
// The words of the first start: 0 looking for plug-ins, 1 checking them (%d of %d), 2 starting. In the language chosen in the setup, else that of Windows.
static wstring firstWords(int which, int done = 0, int all = 0) {
    static const wchar_t* words[][4] = {
        {L"en", L"Looking for Windows plug-ins…", L"Checking Windows plug-ins once: %d of %d", L"Starting Logic Pro…"},
        {L"de", L"Windows-Plug-ins werden gesucht …", L"Windows-Plug-ins werden einmalig geprüft: %d von %d", L"Logic Pro wird gestartet …"},
        {L"es", L"Buscando plug-ins de Windows…", L"Comprobando los plug-ins de Windows una sola vez: %d de %d", L"Iniciando Logic Pro…"},
        {L"fr", L"Recherche des plug-ins Windows…", L"Vérification unique des plug-ins Windows : %d sur %d", L"Démarrage de Logic Pro…"},
        {L"it", L"Ricerca dei plug-in Windows…", L"Verifica una tantum dei plug-in Windows: %d di %d", L"Avvio di Logic Pro…"},
        {L"ja", L"Windowsプラグインを検索中…", L"Windowsプラグインを確認中（初回のみ）: %d/%d", L"Logic Proを起動中…"},
        {L"ko", L"Windows 플러그인을 찾는 중…", L"Windows 플러그인을 한 번 확인하는 중: %d/%d", L"Logic Pro 시작 중…"},
        {L"pt", L"Procurando plug-ins do Windows…", L"Verificando os plug-ins do Windows uma única vez: %d de %d", L"Iniciando o Logic Pro…"},
        {L"zh-Hans", L"正在查找 Windows 插件…", L"正在检查 Windows 插件（仅一次）：%d/%d", L"正在启动 Logic Pro…"},
        {L"zh-Hant", L"正在尋找 Windows 外掛模組…", L"正在檢查 Windows 外掛模組（僅一次）：%d/%d", L"正在啟動 Logic Pro…"}};
    wstring want = wide(gSetup.language); std::replace(want.begin(), want.end(), L'_', L'-'); if (want == L"zh-CN") want = L"zh-Hans"; if (want == L"zh-TW") want = L"zh-Hant";
    if (want.empty()) { const LANGID id = GetUserDefaultUILanguage(); wchar_t n[16] = L""; GetLocaleInfoW(id, LOCALE_SISO639LANGNAME, n, 16); want = n; if (want == L"zh") want = SUBLANGID(id) == SUBLANG_CHINESE_SIMPLIFIED || SUBLANGID(id) == SUBLANG_CHINESE_SINGAPORE ? L"zh-Hans" : L"zh-Hant"; }
    const wchar_t** line = words[0]; for (auto& w : words) if (want == w[0]) line = w;
    wchar_t t[200]; swprintf_s(t, line[which + 1], done, all); return t;
}
static void showSplash() {
    const fs::path fonts = gRoot / L"prefix-objc4/Library/Fonts";
    for (const wchar_t* n : {L"SF-Pro-Text-Regular.otf", L"SF-Pro-Display-Bold.otf"}) gApple = AddFontResourceExW((fonts / n).c_str(), FR_PRIVATE, nullptr) > 0;
    POINT at{}; GetCursorPos(&at); // Logic opens on the main screen
    HMONITOR screen = MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY); MONITORINFO mi{sizeof mi}; GetMonitorInfoW(screen, &mi); UINT dpi = GetDpiForSystem();
    RECT place{}; bool have = gPicture.load(gRoot / L"reports/splash.bmp") && shaped(gPicture); std::ifstream f(gRoot / L"reports/splash.txt"); UINT then = 0;
    if (have && f >> place.left >> place.top >> then && then == dpi && place.left >= mi.rcMonitor.left && place.top >= mi.rcMonitor.top && place.left + gPicture.w <= mi.rcMonitor.right && place.top + gPicture.h <= mi.rcMonitor.bottom) gScale = gPicture.w / 542.0;
    else { gFirst = true; gPicture = {}; gScale = dpi / 96.0; const int w = int(FirstW * gScale + .5), h = int(FirstH * gScale + .5); place.left = (mi.rcMonitor.left + mi.rcMonitor.right - w) / 2; place.top = (mi.rcMonitor.top + mi.rcMonitor.bottom - h) / 2; gStatus = firstWords(2); }
    const int w = gFirst ? int(FirstW * gScale + .5) : gPicture.w, h = gFirst ? int(FirstH * gScale + .5) : gPicture.h;
    WNDCLASSEXW c{sizeof c}; c.lpfnWndProc = splashProc; c.hInstance = GetModuleHandleW(nullptr); c.lpszClassName = splashName(); c.hCursor = LoadCursorW(nullptr, IDC_ARROW); c.hIcon = LoadIconW(c.hInstance, MAKEINTRESOURCEW(1)); RegisterClassExW(&c);
    const int m = margin(); gSplash = CreateWindowExW(WS_EX_APPWINDOW | WS_EX_LAYERED, c.lpszClassName, L"Logic Pro", WS_POPUP, place.left - m, place.top - m, w + 2 * m, h + 2 * m, nullptr, nullptr, c.hInstance, nullptr);
    show(gSplash); ShowWindow(gSplash, SW_SHOWNORMAL); if (gFirst) SetTimer(gSplash, 1, 40, nullptr);
}

// ------------------------------------------------------------------------------------------------ processes and windows
static HANDLE file(const fs::path& path) { SECURITY_ATTRIBUTES s{sizeof s, nullptr, TRUE}; return CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ, &s, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr); }
struct Child { HANDLE process = nullptr; DWORD pid = 0; DWORD error = 0; };
// A program without a window of its own console; its output goes to files (only these handles are inherited).
static Child run(const wstring& command, const fs::path& cwd, const fs::path& out, const fs::path& err, wchar_t* environment = nullptr) {
    Child child; HANDLE o = file(out), e = file(err), in = CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr);
    if (o == INVALID_HANDLE_VALUE || e == INVALID_HANDLE_VALUE) { child.error = GetLastError(); if (o != INVALID_HANDLE_VALUE) CloseHandle(o); if (e != INVALID_HANDLE_VALUE) CloseHandle(e); return child; }
    SetHandleInformation(in, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    STARTUPINFOEXW si{}; si.StartupInfo.cb = sizeof si; si.StartupInfo.dwFlags = STARTF_USESTDHANDLES; si.StartupInfo.hStdInput = in; si.StartupInfo.hStdOutput = o; si.StartupInfo.hStdError = e;
    SIZE_T size = 0; InitializeProcThreadAttributeList(nullptr, 1, 0, &size); std::vector<char> list(size); si.lpAttributeList = (LPPROC_THREAD_ATTRIBUTE_LIST)list.data(); HANDLE inherited[3] = {in, o, e};
    InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &size); UpdateProcThreadAttribute(si.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited, sizeof inherited, nullptr, nullptr);
    PROCESS_INFORMATION pi{}; wstring line = command;
    if (CreateProcessW(nullptr, line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT, environment, cwd.c_str(), &si.StartupInfo, &pi)) { child.process = pi.hProcess; child.pid = pi.dwProcessId; CloseHandle(pi.hThread); }
    else child.error = GetLastError();
    DeleteProcThreadAttributeList(si.lpAttributeList); CloseHandle(o); CloseHandle(e); CloseHandle(in); return child;
}
static std::vector<DWORD> runtimes() { // every LogicPro.exe that runs our windows (until R550: wintosh.exe), whoever started it
    std::vector<DWORD> r; HANDLE s = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0); PROCESSENTRY32W e{sizeof e};
    for (BOOL more = Process32FirstW(s, &e); more; more = Process32NextW(s, &e)) if (!_wcsicmp(e.szExeFile, L"LogicPro.exe") || !_wcsicmp(e.szExeFile, L"wintosh.exe")) {
        if (gSetup.on) { // installed: only the one of this folder (a developer's version may run beside it)
            wchar_t p[32768]; DWORD n = 32768; HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, e.th32ProcessID); const bool good = h && QueryFullProcessImageNameW(h, 0, p, &n); if (h) CloseHandle(h);
            if (good && _wcsicmp(p, (gRoot / L"bin" / L"LogicPro.exe").c_str())) continue; }
        r.push_back(e.th32ProcessID); }
    CloseHandle(s); return r;
}
struct Search { std::vector<DWORD> pids; bool titled; HWND found = nullptr; long area = 0; };
static BOOL CALLBACK each(HWND h, LPARAM l) {
    auto* s = (Search*)l; DWORD pid = 0; GetWindowThreadProcessId(h, &pid); wchar_t c[64] = L"";
    if (!IsWindowVisible(h) || std::find(s->pids.begin(), s->pids.end(), pid) == s->pids.end() || !GetClassNameW(h, c, 64) || wcscmp(c, L"LogicBridgeWindow")) return TRUE;
    RECT r{}; GetWindowRect(h, &r); const long area = (r.right - r.left) * (r.bottom - r.top);
    if ((!s->titled || GetWindowTextLengthW(h) || IsIconic(h)) && area > s->area) { s->found = h; s->area = area; }
    return TRUE;
}
static HWND window(const std::vector<DWORD>& pids, bool titled) { Search s{pids, titled}; EnumWindows(each, (LPARAM)&s); return s.found; }
static string digest(const fs::path& path) {
    std::ifstream f(path, std::ios::binary); if (!f) return "missing"; BCRYPT_ALG_HANDLE a = nullptr; BCRYPT_HASH_HANDLE h = nullptr; BCryptOpenAlgorithmProvider(&a, BCRYPT_SHA256_ALGORITHM, nullptr, 0); BCryptCreateHash(a, &h, nullptr, 0, nullptr, 0, 0);
    std::vector<char> b(1 << 20); while (f.read(b.data(), b.size()), f.gcount() > 0) BCryptHashData(h, (PUCHAR)b.data(), ULONG(f.gcount()), 0);
    UCHAR d[32]; BCryptFinishHash(h, d, 32, 0); BCryptDestroyHash(h); BCryptCloseAlgorithmProvider(a, 0); string r; char t[3]; for (UCHAR x : d) { sprintf_s(t, "%02X", x); r += t; } return r;
}
static string now() { SYSTEMTIME t; GetLocalTime(&t); char b[64]; sprintf_s(b, "%04d-%02d-%02dT%02d:%02d:%02d.%03d", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, t.wMilliseconds); return b; }
static string json(const string& s) { string r = "\""; for (char c : s) { if (c == '"' || c == '\\') r += '\\'; r += c; } return r + "\""; }
static std::vector<string> lines(const fs::path& path) { std::ifstream f(path, std::ios::binary); std::vector<string> r; for (string l; std::getline(f, l);) { while (!l.empty() && (l.back() == '\r' || l.back() == ' ')) l.pop_back(); if (!l.empty()) r.push_back(l); } return r; }

// ------------------------------------------------------------------------------------------------ projects in Explorer (R555)
// A verb for folders that applies, also as the default one, to those named *.logicx only: other folders open as ever.
static const wchar_t* verb() { return gSetup.on ? L"Software\\Classes\\Directory\\shell\\Logic Pro" : L"Software\\Classes\\Directory\\shell\\LogicBridge"; }
static wstring openWords() { // (as the other entries of Explorer: in the language of Windows)
    const LANGID id = GetUserDefaultUILanguage(); switch (PRIMARYLANGID(id)) { case LANG_GERMAN: return L"In Logic Pro öffnen"; case LANG_SPANISH: return L"Abrir en Logic Pro"; case LANG_FRENCH: return L"Ouvrir dans Logic Pro"; case LANG_ITALIAN: return L"Apri in Logic Pro"; case LANG_JAPANESE: return L"Logic Proで開く"; case LANG_KOREAN: return L"Logic Pro에서 열기"; case LANG_PORTUGUESE: return L"Abrir no Logic Pro";
    case LANG_CHINESE: return SUBLANGID(id) == SUBLANG_CHINESE_SIMPLIFIED || SUBLANGID(id) == SUBLANG_CHINESE_SINGAPORE ? L"在 Logic Pro 中打开" : L"在 Logic Pro 中打開"; } return L"Open in Logic Pro";
}
static bool german() { return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_GERMAN; }
static bool value(const wstring& key, const wchar_t* name, const wstring& text) { return RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), name, REG_SZ, text.c_str(), DWORD(text.size() * 2 + 2)) == ERROR_SUCCESS; }
static bool registered(const wstring& self) {
    const wstring k = verb(), which = L"System.FileName:~>\".logicx\""; bool good = value(k, nullptr, openWords());
    for (const auto& [n, t] : std::vector<std::pair<const wchar_t*, wstring>>{{L"Icon", self + L",0"}, {L"AppliesTo", which}, {L"DefaultAppliesTo", which}, {L"MultiSelectModel", L"Single"}}) good = value(k, n, t) && good;
    return value(k + L"\\command", nullptr, L"\"" + self + L"\" \"%1\"") && good;
}
static std::vector<fs::path> places() {
    std::vector<fs::path> r; if (const wchar_t* apart = _wgetenv(L"LB_TEST_SHELL"); apart && *apart) { for (const wchar_t* n : {L"Desktop", L"Documents", L"Music", L"Downloads", L"Videos"}) r.push_back(fs::path(apart) / n); return r; } // (tests of the setup)
    for (const KNOWNFOLDERID* id : {&FOLDERID_Desktop, &FOLDERID_Documents, &FOLDERID_Music, &FOLDERID_Downloads, &FOLDERID_Videos}) {
        PWSTR p = nullptr; if (SUCCEEDED(SHGetKnownFolderPath(*id, 0, nullptr, &p)) && p) r.push_back(p); CoTaskMemFree(p); }
    return r;
}
// The projects in the user's folders and those of the sessions; the folder this runtime was built in holds test data and is left out.
static int markAll(bool on) {
    const fs::path own = gSetup.on ? gRoot.parent_path() : gRoot.parent_path().parent_path(); int n = 0; const ULONGLONG until = GetTickCount64() + (on ? 60000 : 300000); std::vector<std::pair<fs::path, int>> todo; std::error_code ec;
    for (const auto& p : places()) todo.push_back({p, 0});
    for (const auto& u : fs::directory_iterator(gRoot / L"prefix-objc4/Users", ec)) { fs::path m = u.path() / L"Music/Logic"; m.make_preferred(); if (fs::is_directory(m, ec)) todo.push_back({m, 5}); }
    while (!todo.empty() && GetTickCount64() < until) {
        const auto [dir, depth] = todo.back(); todo.pop_back(); WIN32_FIND_DATAW f{};
        HANDLE h = FindFirstFileExW((dir / L"*").c_str(), FindExInfoBasic, &f, FindExSearchLimitToDirectories, nullptr, FIND_FIRST_EX_LARGE_FETCH); if (h == INVALID_HANDLE_VALUE) continue;
        do {
            const wstring name = f.cFileName; const fs::path p = dir / name;
            if (!(f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || name[0] == L'.' || (f.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE | 0x00400000 /* RECALL_ON_DATA_ACCESS */))) continue;
            if (lb_project::Named(p.native())) n += lb_project::Mark(p.native(), on);
            else if (depth < 7 && name != L"node_modules" && _wcsicmp(p.c_str(), own.c_str())) todo.push_back({p, depth + 1});
        } while (FindNextFileW(h, &f));
        FindClose(h);
    }
    return n;
}
static int integrate(const wstring& self, bool on) {
    std::error_code ec; const fs::path icon = lb_project::Icon(); int n = 0;
    if (on) {
        fs::create_directories(icon.parent_path(), ec); fs::copy_file(gSetup.on ? gRoot / L"icons/project.ico" : gRoot / L"reports/LogicProjekt.ico", icon, fs::copy_options::overwrite_existing, ec);
        if (!lb_project::Integrated() || !registered(self)) return -1;
        n = markAll(true);
    } else {
        RegDeleteTreeW(HKEY_CURRENT_USER, verb()); n = markAll(false);
        { std::ifstream f(lb_project::List(), std::ios::binary); const string b((std::istreambuf_iterator<char>(f)), {}); wstring all((const wchar_t*)b.data(), b.size() / 2); for (size_t at = 0; at < all.size();) { const size_t e = std::min(all.find(L'\n', at), all.size()); n += lb_project::Mark(all.substr(at, e - at), false); at = e + 1; } }
        fs::remove(lb_project::List(), ec); fs::remove(icon, ec); if (!gSetup.on) fs::remove(icon.parent_path(), ec);
    }
    SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr); return n;
}
// The running Logic opens it (host: lb_drop.hpp).
static bool handOver(HWND window, const wstring& project) {
    COPYDATASTRUCT c{0x4C424F50, DWORD(project.size() * 2), (void*)project.data()}; DWORD_PTR taken = 0;
    return SendMessageTimeoutW(window, WM_COPYDATA, 0, (LPARAM)&c, SMTO_ABORTIFHUNG, 8000, &taken) && taken == 1;
}
static wstring guestPath(const wstring& path) { // as the runtime names it
    wstring p = path, root = (gRoot / L"prefix-objc4").wstring(); std::replace(p.begin(), p.end(), L'\\', L'/'); std::replace(root.begin(), root.end(), L'\\', L'/');
    if (p.size() > root.size() && !_wcsnicmp(p.c_str(), root.c_str(), root.size()) && p[root.size()] == L'/') return p.substr(root.size());
    return wstring(L"/Volumes/") + wchar_t(towupper(p[0])) + p.substr(2);
}

static const wchar_t* say(const wchar_t* de, const wchar_t* en) { return german() ? de : en; }
static wstring gError; static bool gCrash = false; // (the message; Logic itself broke down, so its log is of use)
static int fail(const wstring& text) { gError = text; if (gSplash) SendMessageW(gSplash, kGone, 0, 0); return 1; }
static bool plain(const string& s) { return !s.empty() && s[0] != '.' && s[0] != '-' && std::all_of(s.begin(), s.end(), [](unsigned char c) { return isalnum(c) || c == '_' || c == '.' || c == '-'; }); }

// Installed: the runtime with Logic in it, without the developer's launcher (launcher.cpp, whose "guest" does the same and can also press keys and take pictures).
static Child guest(const fs::path& app, const wstring& argument, const fs::path& cwd) {
    const fs::path c = app / L"Contents", prefix = gRoot / L"prefix-objc4"; std::error_code ec; wstring insert;
    // (the app's own frameworks belong to the launch, also those it loads later: see launcher.cpp)
    for (const auto& e : fs::directory_iterator(c / L"Frameworks", ec)) if (e.path().extension() == L".framework") if (const fs::path b = e.path() / L"Versions" / L"A" / e.path().stem(); fs::is_regular_file(b, ec)) insert += b.wstring() + L";";
    insert += (prefix / L"System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices").wstring();
    SetEnvironmentVariableW(L"LB_INSERT_LIBRARIES", insert.c_str()); SetEnvironmentVariableW(L"LOGICBRIDGE_GUEST_OBJC", L"1"); SetEnvironmentVariableW(L"LOGICBRIDGE_LOG_UNIMPLEMENTED", L"1"); SetEnvironmentVariableW(L"DARLING_APPKIT_SCROLL_WHEEL_ACCEL", L"0");
    wstring line = L"\"" + (gRoot / L"bin" / L"LogicPro.exe").wstring() + L"\""; for (const wstring& a : {wstring(L"--tolerate-missing"), wstring(L"--prefix"), prefix.wstring(), wstring(L"--arch"), wstring(L"x86_64"), wstring(L"--rpath"), (c / L"Frameworks").wstring(), (c / L"MacOS" / L"Logic Pro").wstring()}) line += L" \"" + a + L"\"";
    if (!argument.empty()) line += L" \"" + argument + L"\"";
    const Child r = run(line, cwd, gDir / L"session.out", gDir / L"session.err");
    if (r.process) { static HANDLE job = CreateJobObjectW(nullptr, nullptr); JOBOBJECT_EXTENDED_LIMIT_INFORMATION l{}; l.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK; if (job && SetInformationJobObject(job, JobObjectExtendedLimitInformation, &l, sizeof l)) AssignProcessToJobObject(job, r.process); } // (Logic ends with this program; what it starts, plug-in checks and plug-ins' own helpers, is not held)
    return r;
}
static void firstStatus(const wstring& text, const wstring& name, int done, int all) { EnterCriticalSection(&gLock); gStatus = text; gName = name; gDone = done; gAll = all; LeaveCriticalSection(&gLock); }
// The steps of the start, beside the splash; ends with Logic. Returns the exit code of the start.
// Microsoft's C++ runtime is no part of Windows: a freshly set up computer has none, and an old program may have left an old one. The setup brings one along
// (Runtime\vc, with the program because that needs no administrator). It lies beside LogicPro.exe, where Windows looks first, only while Windows has none
// that is at least as new: Windows plug-ins are loaded into the same process and may need the newer one.
static ULONGLONG versionOf(const fs::path& file) {
    DWORD none = 0; const DWORD n = GetFileVersionInfoSizeW(file.c_str(), &none); if (!n) return 0;
    std::vector<BYTE> b(n); VS_FIXEDFILEINFO* v = nullptr; UINT size = 0; if (!GetFileVersionInfoW(file.c_str(), 0, n, b.data()) || !VerQueryValueW(b.data(), L"\\", (void**)&v, &size) || !v) return 0;
    return ULONGLONG(v->dwFileVersionMS) << 32 | v->dwFileVersionLS;
}
static bool cppRuntime() {
    std::error_code ec; std::vector<fs::path> ours; for (const auto& e : fs::directory_iterator(gRoot / L"vc", ec)) if (lower(e.path().extension().wstring()) == L".dll") ours.push_back(e.path());
    if (ours.empty()) return true; // (the version of the development)
    wchar_t dir[MAX_PATH]; GetSystemDirectoryW(dir, MAX_PATH); const wchar_t* test = _wgetenv(L"LB_TEST_NO_CPP_RUNTIME"); bool windows = !(test && *test);
    for (const fs::path& f : ours) windows = windows && versionOf(fs::path(dir) / f.filename()) >= versionOf(f);
    for (const fs::path& f : ours) {
        const fs::path at = gRoot / L"bin" / f.filename();
        if (windows) { fs::remove(at, ec); continue; }
        if (versionOf(at) != versionOf(f) && !CopyFileW(f.c_str(), at.c_str(), FALSE)) return false;
    }
    return true;
}

// Audio Units made for macOS that the LogicBridge Manager installed (quellen/manager/mac.hpp: <data>\mac-plugins\<id>\plugin.txt) and found to work belong
// to the launch. Where their links are gone (the program was installed anew), the manager lays them again.
static void macPlugins(const fs::path& home) {
    std::error_code ec; const fs::path units = home / L"Library/Audio/Plug-Ins/Components" /* (the way on which Logic itself will come, LB_DATA_HOME: the loader goes by names) */; wstring images; bool missing = false;
    for (int again = 0; again < 2; again++) {
        images.clear(); missing = false;
        for (const auto& e : fs::directory_iterator(gSetup.data / L"mac-plugins", ec)) for (const string& l : lines(e.path() / L"plugin.txt")) {
            std::vector<string> f; for (size_t i = 0;;) { const size_t t = l.find('\t', i); f.push_back(l.substr(i, t - i)); if (t == string::npos) break; i = t + 1; }
            if (f[0] == "link" && f.size() > 1) { const wstring to = wide(f[1]); if (!fs::exists(fs::symlink_status((lower(to).rfind(L"users\\", 0) ? gRoot / L"prefix-objc4" : gSetup.data) / to, ec))) missing = true; }
            if (f[0] != "package" || f.size() < 7 || f[6] != "good") continue;
            fs::path image = units / wide(f[1]) / L"Contents/MacOS" / wide(f[2]); image.make_preferred(); if (fs::is_regular_file(image, ec)) images += image.wstring() + L";"; else missing = true;
        }
        const fs::path manager = gRoot.parent_path() / L"LogicBridge Manager.exe"; if (!missing || again || !fs::is_regular_file(manager, ec)) break;
        const Child c = run(L"\"" + manager.wstring() + L"\" --restore", gRoot, gDir / L"manager.out", gDir / L"manager.err"); if (!c.process) break; WaitForSingleObject(c.process, 60000); CloseHandle(c.process);
    }
    if (const wchar_t* more = _wgetenv(L"LB_AU_IMAGES"); more && *more) images += more; // (tests)
    if (!images.empty()) SetEnvironmentVariableW(L"LB_AU_IMAGES", images.c_str());
}

static int work(const wstring& project) {
    // A session that is just ending is waited for; one that is running comes to the front.
    for (int i = 0; ; i++) {
        const auto pids = runtimes(); if (pids.empty()) break;
        if (HWND h = window(pids, true)) {
            if (IsIconic(h)) ShowWindowAsync(h, SW_RESTORE);
            SetForegroundWindow(h); if (gSplash) SendMessageW(gSplash, kGone, 0, 0);
            std::error_code ignored; fs::remove(gDir, ignored); // (nothing was logged)
            if (!project.empty() && !handOver(h, project)) MessageBoxW(nullptr, say(L"Logic läuft bereits. Bitte das Projekt dort öffnen.", L"Logic is already running. Please open the project there."), L"Logic Pro", MB_ICONINFORMATION);
            return 0;
        }
        if (i == 0) status(L"Waiting for the last session to end…");
        if (i > 150) return fail(say(L"Eine frühere Logic-Sitzung ist noch nicht beendet. Bitte einen Moment warten und dann noch einmal starten.", L"An earlier Logic session has not ended yet. Please wait a moment and start again."));
        Sleep(200);
    }
    fs::path app = gSetup.on ? gRoot.parent_path() / L"Logic Pro.app" : gWork.parent_path() / L"input/app-13-new/Logic Pro.app"; app.make_preferred(); const fs::path logic = app / L"Contents/MacOS/Logic Pro"; std::error_code ec;
    if (!fs::is_regular_file(logic, ec)) return fail(say(L"Logic fehlt:\n", L"Logic is missing:\n") + logic.wstring());
    if (!cppRuntime()) return fail(say(L"Die C++-Laufzeit konnte nicht eingerichtet werden. Bitte Logic Pro noch einmal installieren.", L"The C++ runtime could not be set up. Please install Logic Pro again."));
    status(project.empty() ? L"Preparing a new project…" : L"Preparing the project…");
    const fs::path scan = gRoot / L"bin/lbvst3scan.exe"; Child check;
    if (fs::is_regular_file(scan, ec)) check = run(L"\"" + scan.wstring() + (gFirst ? L"\" --refresh --progress" : L"\" --refresh --window"), gRoot, gDir / L"vst3.out", gDir / L"vst3.err");
    // Which audio devices there are, exclusive WASAPI and ASIO, is asked beside Logic as long as it runs (it reads the answers from a file).
    const fs::path audio = gRoot / L"bin/lbaudioscan.exe";
    if (fs::is_regular_file(audio, ec)) { const Child watch = run(L"\"" + audio.wstring() + L"\" watch " + std::to_wstring(GetCurrentProcessId()), gRoot, gDir / L"audio.out", gDir / L"audio.err"); if (watch.process) CloseHandle(watch.process); }
    DWORD code = 1; wstring user, copy; fs::path home, music;
    if (gSetup.on) { user = wide(gSetup.user); home = gSetup.data / L"Users" / user; music = gSetup.music; fs::create_directories(music, ec); }
    else {
    wstring command = L"python.exe -B \"" + (gRoot / L"scripts/launch_instruments.py").wstring() + L"\" NativePresets";
    SetEnvironmentVariableW(L"PYTHONIOENCODING", L"utf-8"); SetEnvironmentVariableW(L"PYTHONUTF8", L"1");
    Child prepare = run(command, gRoot, gDir / L"prepare.out", gDir / L"prepare.err");
    if (!prepare.process) return fail(L"Python wurde nicht gefunden (Fehler " + std::to_wstring(prepare.error) + L").");
    // (a big project takes its time to copy: the limit is for a step that hangs)
    if (WaitForSingleObject(prepare.process, 600000) == WAIT_TIMEOUT) { TerminateProcess(prepare.process, 1); CloseHandle(prepare.process); return fail(L"Das Projekt konnte nicht vorbereitet werden: Der Vorgang hängt seit zehn Minuten.\n\n" + (gDir / L"prepare.err").wstring()); }
    GetExitCodeProcess(prepare.process, &code); CloseHandle(prepare.process);
    const auto said = lines(gDir / L"prepare.out");
    if (code || said.size() < 2 || !plain(said[said.size() - 2]) || !plain(said.back())) { const auto e = lines(gDir / L"prepare.err"); return fail(L"Das Projekt konnte nicht vorbereitet werden.\n" + (e.empty() ? wstring() : wide(e.back())) + L"\n\n" + (gDir / L"prepare.err").wstring()); }
    user = wide(said[said.size() - 2]); copy = wide(said.back()); home = gRoot / L"prefix-objc4/Users" / user; home.make_preferred(); music = home / L"Music/Logic";
    if (!fs::is_directory(home / L"Music/Logic" / copy, ec)) return fail(L"Die Projektkopie fehlt:\n" + (home / L"Music/Logic" / copy).wstring());
    }
    const wstring guestHome = L"/Users/" + user;
    // A project of the user is opened itself, not a copy; the new one prepared for this session is not needed then.
    if (!project.empty()) { status(L"Opening the project…"); if (!copy.empty()) fs::remove_all(home / L"Music/Logic" / copy, ec); }
    if (check.process && gFirst) { firstStatus(firstWords(0), L"", 0, 0);
        while (WaitForSingleObject(check.process, 120) == WAIT_TIMEOUT) if (const auto said = lines(gDir / L"vst3.out"); !said.empty()) { // (progress <done> <all> <name>)
            const string& l = said.back(); int done = 0, all = 0, n = 0; if (sscanf_s(l.c_str(), "progress\t%d\t%d\t%n", &done, &all, &n) == 2 && n) firstStatus(all ? firstWords(1, done, all) : firstWords(0), wide(l.substr(n)), done, all); } }
    if (check.process) { if (WaitForSingleObject(check.process, 700) == WAIT_TIMEOUT) { status(L"Checking new Windows plug-ins…"); WaitForSingleObject(check.process, 3600000); } CloseHandle(check.process);
        // A second host beside Logic holds the plug-ins open that would start a program of their own first (Waves); it ends with this process.
        SetEnvironmentVariableW(L"LB_VST3_PARENT", std::to_wstring(GetCurrentProcessId()).c_str());
        const Child keeper = run(L"\"" + scan.wstring() + L"\" --keep", gRoot, gDir / L"keep.out", gDir / L"keep.err"); if (keeper.process) CloseHandle(keeper.process); }
    for (const wchar_t* d : {L"tmp", L"Library/Application Support", L"Library/Preferences", L"Library/Caches", L"Library/Logs", L"Library/Containers", L"Library/Audio/Plug-Ins/Components", L"Music/Logic Pro Library.bundle/Application Support", L"Documents", L"Desktop", L"Downloads", L"Movies", L"Pictures", L"Public", L"Applications"}) fs::create_directories(home / d, ec);
    if (const fs::path own = home / L"Library/Preferences/com.apple.logic10.plist"; gSetup.on && !gSetup.language.empty() && !fs::exists(own, ec)) // (the language chosen in the setup; later it is changed in Logic's settings)
        std::ofstream(own, std::ios::binary) << "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>AppleLanguages</key><array><string>" << gSetup.language << "</string></array></dict></plist>";
    const fs::path global = home / L"Library/Preferences/.GlobalPreferences.plist";
    if (!fs::exists(global, ec)) std::ofstream(global, std::ios::binary) << "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>AppleInterfaceStyle</key><string>Dark</string></dict></plist>";
    if (gFirst) firstStatus(firstWords(2), L"", 0, 0); else status(L"Loading Logic Pro…");
    for (const wchar_t* n : {L"LB_GUEST_CLICKS", L"LB_INSERT_LIBRARIES", L"PYTHONIOENCODING", L"PYTHONUTF8"}) SetEnvironmentVariableW(n, nullptr);
    SetEnvironmentVariableW(L"HOME", guestHome.c_str()); SetEnvironmentVariableW(L"TMPDIR", (guestHome + L"/tmp/").c_str()); SetEnvironmentVariableW(L"LB_GUEST_SECONDS", L"0");
    const wstring song = !project.empty() ? guestPath(project) : gSetup.on ? wstring() /* (Logic itself makes a new one) */ : guestHome + L"/Music/Logic/" + copy; SetEnvironmentVariableW(L"LB_GUEST_ARGS", song.empty() ? nullptr : song.c_str()); SetEnvironmentVariableW(L"LB_AUDIO_STATS", L"1");
    if (gSetup.on) macPlugins(home);
    Child bridge = gSetup.on ? guest(app, song, home / L"tmp") : run(L"\"" + (gRoot / L"LogicBridge.exe").wstring() + L"\" guest \"" + app.wstring() + L"\"", gRoot, gDir / L"session.out", gDir / L"session.err");
    if (!bridge.process) return fail(say(L"Logic konnte nicht gestartet werden (Fehler ", L"Logic could not be started (error ") + std::to_wstring(bridge.error) + L").");
    std::thread record([=] {
        const fs::path fw = gRoot / L"prefix-objc4/System/Library/Frameworks"; std::ofstream f(gDir / L"session.json", std::ios::binary);
        f << "{\n \"started\": " << json(now()) << ",\n \"project\": " << json(utf8(!project.empty() ? project : copy.empty() ? wstring() : (home / L"Music/Logic" / copy).wstring())) << ",\n \"log\": " << json(utf8((gDir / L"session.err").wstring())); if (std::vector<wchar_t> units(32767); GetEnvironmentVariableW(L"LB_AU_IMAGES", units.data(), 32767)) f << ",\n \"mac_plugins\": " << json(utf8(units.data()));
        for (const auto& [n, p] : std::vector<std::pair<const char*, fs::path>>{{"swiftui", fw / L"SwiftUI.framework/SwiftUI"}, {"foundation", fw / L"Foundation.framework/Foundation"}, {"renderer", gRoot / L"prefix-objc4/usr/lib/liblbappkitcompat.dylib"}, {"coregraphics", fw / L"CoreGraphics.framework/CoreGraphics"}, {"appkit", fw / L"AppKit.framework/AppKit"}, {"host", gRoot / L"bin/LogicPro.exe"}}) f << ",\n \"" << n << "\": \"" << digest(p) << "\"";
        f << "\n}\n";
    });
    // Until Logic's own splash (or, without one, any window of it) shows its contents.
    HWND theirs = nullptr; bool shown = false, kept = false; const ULONGLONG start = GetTickCount64(); ULONGLONG seen = 0; Picture last;
    while (WaitForSingleObject(bridge.process, 25) == WAIT_TIMEOUT) {
        const auto pids = runtimes(); if (pids.empty()) continue;
        if (!shown) for (DWORD p : pids) AllowSetForegroundWindow(p);
        theirs = window(pids, false); if (!theirs) { if (shown) break; continue; }
        if (!seen) seen = GetTickCount64();
        Picture p; const bool titled = GetWindowTextLengthW(theirs) != 0, good = !titled && grab(theirs, p) && complete(p);
        if (!shown && (good || titled || GetTickCount64() - seen > 1500)) { shown = true; if (gSplash) SendMessageW(gSplash, kGone, 0, 0); }
        if (good && !kept) { // the picture for the next start
            RECT r{}; GetWindowRect(theirs, &r); if (p.save(gRoot / L"reports/splash.bmp")) { std::ofstream(gRoot / L"reports/splash.txt") << r.left << ' ' << r.top << ' ' << GetDpiForSystem() << '\n'; kept = true; } }
        if (titled || (kept && shown)) break;
    }
    if (gSplash) SendMessageW(gSplash, kGone, 0, 0);
    // The first titled window comes to the front (the program that was started, this one, may do that).
    for (const ULONGLONG until = GetTickCount64() + 120000; GetTickCount64() < until && WaitForSingleObject(bridge.process, 100) == WAIT_TIMEOUT;) {
        const auto pids = runtimes(); HWND h = window(pids, true); RECT r{}; if (!h || !GetWindowRect(h, &r) || r.right - r.left < 700) continue;
        DWORD front = 0; GetWindowThreadProcessId(GetForegroundWindow(), &front); if (front == GetCurrentProcessId() || !front) SetForegroundWindow(h);
        break;
    }
    WaitForSingleObject(bridge.process, INFINITE); GetExitCodeProcess(bridge.process, &code); CloseHandle(bridge.process); record.join();
    std::ofstream(gDir / L"session.exit", std::ios::binary) << now() << " exit=" << code << "\n";
    // (1 and -1: ended by the Task Manager)
    gCrash = code && code != 1 && code != DWORD(-1);
    if (shown && code && code != 1 && code != DWORD(-1)) return fail(say(L"Logic wurde unerwartet beendet (Code ", L"Logic ended unexpectedly (code ") + std::to_wstring(code) + say(L").\n\nProtokoll:\n", L").\n\nLog:\n") + (gDir / L"session.err").wstring());
    if (!shown && code) return fail(say(L"Logic ist beim Start stehen geblieben (Code ", L"Logic stopped while starting (code ") + std::to_wstring(code) + L", " + std::to_wstring((GetTickCount64() - start) / 1000) + say(L" s).\n\nProtokoll:\n", L" s).\n\nLog:\n") + (gDir / L"session.err").wstring());
    return int(code);
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    InitializeCriticalSection(&gLock); wchar_t self[32768]; GetModuleFileNameW(nullptr, self, 32768); gRoot = fs::path(self).parent_path();
    int argc = 0; wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc); wstring project; std::error_code ec;
    if (fs::is_regular_file(gRoot / L"Runtime/installed.txt", ec)) {
        gRoot /= L"Runtime"; gRoot.make_preferred(); gSetup.on = true;
        for (const string& l : lines(gRoot / L"installed.txt")) { const size_t e = l.find('='); if (e == string::npos) continue; const string k = l.substr(0, e), v = l.substr(e + 1); if (k == "user") gSetup.user = v; else if (k == "data") gSetup.data = wide(v); else if (k == "music") gSetup.music = wide(v); else if (k == "language") gSetup.language = v; }
        if (const wchar_t* apart = _wgetenv(L"LB_TEST_SHELL"); apart && *apart) { HKEY k = nullptr; if (RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\LogicBridge-Test", 0, nullptr, 0, KEY_ALL_ACCESS, nullptr, &k, nullptr) || RegOverridePredefKey(HKEY_CURRENT_USER, k)) return 8; } // (tests of the setup)
        SetEnvironmentVariableW(L"LB_DATA_HOME", gSetup.data.c_str()); SetEnvironmentVariableW(L"LB_VST3_CACHE", (gSetup.data / L"vst3-v1.txt").c_str()); SetEnvironmentVariableW(L"LB_AUDIO_CACHE", (gSetup.data / L"audio-v1.txt").c_str()); SetEnvironmentVariableW(L"LB_METAL_CACHE", guestPath((gRoot / L"metal").wstring()).c_str());
        SetCurrentProcessExplicitAppUserModelID(L"Logic Pro");
    }
    if (argc == 2 && (!wcscmp(argv[1], L"--integrate") || !wcscmp(argv[1], L"--disintegrate"))) { // answers how many projects changed (0 to 250), 255: not possible
        CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED); const int n = integrate(self, !wcscmp(argv[1], L"--integrate")); return n < 0 ? 255 : std::min(n, 250); }
    for (int i = 1; i < argc; i++) if (wstring(argv[i]) != L"-Project") { project = fs::absolute(argv[i], ec).wstring(); while (!project.empty() && (project.back() == L'\\' || project.back() == L'/')) project.pop_back(); }
    if (!project.empty() && (lower(fs::path(project).extension().wstring()) != L".logicx" || !fs::is_directory(project, ec))) { MessageBoxW(nullptr, (say(L"Kein Logic-Projekt:\n", L"Not a Logic project:\n") + project).c_str(), L"Logic Pro", MB_ICONWARNING); return 2; }
    gWork = gRoot.parent_path(); // <project>/work/<runtime>
    if (!project.empty() && (project.size() < 3 || project[1] != L':')) { MessageBoxW(nullptr, say(L"Dieser Netzwerkordner hat keinen Laufwerksbuchstaben. Bitte im Explorer als Netzlaufwerk verbinden.", L"This network folder has no drive letter. Please connect it as a network drive in Explorer."), L"Logic Pro", MB_ICONINFORMATION); return 2; }
    if (gSetup.on ? !plain(gSetup.user) || gSetup.data.empty() || !fs::is_regular_file(gRoot / L"bin/LogicPro.exe", ec) : !fs::is_regular_file(gRoot / L"LogicBridge.exe", ec) || !fs::is_directory(gWork / L"user-tests", ec)) { MessageBoxW(nullptr, gSetup.on ? say(L"Die Installation ist beschädigt. Bitte Logic Pro noch einmal installieren.", L"The installation is damaged. Please install Logic Pro again.") : L"Dieses Programm gehört in den Ordner der LogicBridge-Laufzeit.", L"Logic Pro", MB_ICONERROR); return 2; }
    // Two double clicks are one start.
    HANDLE one = CreateSemaphoreW(nullptr, 1, 1, gSetup.on ? (L"Local\\LogicPro.Start." + std::to_wstring(std::hash<wstring>{}(lower(gRoot.wstring())))).c_str() : L"Local\\LogicBridge.StartOnce"); bool later = false; // (taken here, given back by whichever thread is done)
    if (WaitForSingleObject(one, 0) == WAIT_TIMEOUT) {
        if (HWND h = window(runtimes(), true)) {
            if (IsIconic(h)) ShowWindowAsync(h, SW_RESTORE); SetForegroundWindow(h);
            if (!project.empty() && !handOver(h, project)) MessageBoxW(nullptr, say(L"Logic läuft bereits. Bitte das Projekt dort öffnen.", L"Logic is already running. Please open the project there."), L"Logic Pro", MB_ICONINFORMATION | MB_SETFOREGROUND);
            return 0;
        }
        if (FindWindowW(splashName(), nullptr) || window(runtimes(), false)) return 0; // (it is starting: a splash is there)
        later = true; // the last session is ending, without a window any more: this start goes on after it
    }
    SYSTEMTIME t; GetLocalTime(&t); wchar_t name[64]; UCHAR random[4];  BCryptGenRandom(nullptr, random, 4, BCRYPT_USE_SYSTEM_PREFERRED_RNG); swprintf_s(name, L"%04d%02d%02d-%02d%02d%02d-%02x%02x%02x%02x", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, random[0], random[1], random[2], random[3]);
    if (gSetup.on) { // the logs of the last twenty sessions are kept
        std::vector<fs::path> old; for (const auto& e : fs::directory_iterator(gSetup.data / L"Logs", ec)) if (const wstring n = e.path().filename().wstring(); e.is_directory(ec) && n.size() == 24 && n[8] == L'-' && n[15] == L'-') old.push_back(e.path());
        std::sort(old.begin(), old.end()); for (size_t i = 0; i + 19 < old.size(); i++) fs::remove_all(old[i], ec); }
    fs::create_directories(gRoot / L"reports", ec);
    gDir = (gSetup.on ? gSetup.data / L"Logs" : gWork / L"user-tests") / name; fs::create_directories(gDir, ec); gStatus = later ? L"Waiting for the last session to end…" : L"Starting…";
    // Projects that came from elsewhere since the last start get their icon, too.
    if (lb_project::Integrated()) std::thread([] { SetThreadPriority(GetCurrentThread(), THREAD_MODE_BACKGROUND_BEGIN); markAll(true); }).detach();
    showSplash(); int result = 0; std::thread worker([&] {
        bool mine = !later; std::error_code ignored;
        for (int i = 0; !mine && i < 225; i++) {
            mine = WaitForSingleObject(one, 200) == WAIT_OBJECT_0;
            if (!mine && window(runtimes(), true)) { fs::remove(gDir, ignored); if (gSplash) PostMessageW(gSplash, kGone, 0, 0); return; } // (it was starting, not ending)
        }
        if (!mine) result = fail(say(L"Eine frühere Logic-Sitzung ist noch nicht beendet. Bitte einen Moment warten und dann noch einmal starten.", L"An earlier Logic session has not ended yet. Please wait a moment and start again."));
        else { result = work(project); ReleaseSemaphore(one, 1, nullptr); } if (gSplash) PostMessageW(gSplash, kGone, 0, 0); });
    MSG m; while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); }
    // (the loop ends with the splash; the start's own work goes on until Logic has ended)
    worker.join();
    if (const fs::path manager = gRoot.parent_path() / L"LogicBridge Manager.exe"; !gError.empty() && gCrash && gSetup.on && fs::is_regular_file(manager, ec)) { // (the manager has the log; while it records, it says so itself)
        if (!FindWindowW(L"LogicBridgeManager", nullptr) && MessageBoxW(nullptr, say(L"Logic wurde unerwartet beendet.\n\nSoll der LogicBridge Manager das Protokoll dieser Sitzung sichern? Damit lässt sich der Fehler finden.", L"Logic ended unexpectedly.\n\nShall the LogicBridge Manager save the log of this session? It helps to find the fault."), L"Logic Pro", MB_ICONERROR | MB_YESNO) == IDYES) ShellExecuteW(nullptr, nullptr, manager.c_str(), L"--protocol", nullptr, SW_SHOWNORMAL);
    } else if (!gError.empty()) MessageBoxW(nullptr, gError.c_str(), L"Logic Pro", MB_ICONERROR);
    return result;
}
