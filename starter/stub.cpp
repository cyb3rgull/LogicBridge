// Stands in for LogicBridge.exe (writes what it was given, a picture of the starter's splash, starts bin\LogicPro.exe) and for LogicPro.exe (a splash window, then a titled one).
#define NOMINMAX
#include <windows.h>
#include <cstdio>
#include <string>
using std::wstring;
static HBITMAP gBmp; static bool gBig;
static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_PAINT) { PAINTSTRUCT p; HDC dc = BeginPaint(h, &p); if (!gBig) { HDC s = CreateCompatibleDC(dc); SelectObject(s, gBmp); BitBlt(dc, 0, 0, 678, 378, s, 0, 0, SRCCOPY); DeleteDC(s); } EndPaint(h, &p); return 0; }
    return DefWindowProcW(h, m, w, l);
}
static void shot(HWND h, const wchar_t* path) {
    RECT r; GetWindowRect(h, &r); int w = r.right - r.left, k = r.bottom - r.top; HDC s = GetDC(0), d = CreateCompatibleDC(s); BITMAPINFO b{}; b.bmiHeader = {40, w, -k, 1, 32, 0}; void* q; HBITMAP m = CreateDIBSection(s, &b, 0, &q, 0, 0); SelectObject(d, m); PrintWindow(h, d, 2); GdiFlush();
    BITMAPFILEHEADER f{0x4D42, DWORD(54 + w * k * 4), 0, 0, 54}; FILE* o = _wfopen(path, L"wb"); fwrite(&f, 14, 1, o); fwrite(&b.bmiHeader, 40, 1, o); fwrite(q, 4, w * k, o); fclose(o); fprintf(stderr, "starter's splash %d,%d %dx%d\n", r.left, r.top, w, k);
}
int wmain(int argc, wchar_t** argv) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); wchar_t me[1000]; GetModuleFileNameW(0, me, 1000); wstring p = me, dir = p.substr(0, p.rfind(L'\\'));
    if (p.find(L"LogicBridge.exe") != wstring::npos) {
        for (int i = 0; i < argc; i++) wprintf(L"ARG %ls\n", argv[i]); wchar_t cwd[1000]; GetCurrentDirectoryW(1000, cwd); wprintf(L"CWD %ls\n", cwd);
        for (wchar_t* e = GetEnvironmentStringsW(); *e; e += wcslen(e) + 1) wprintf(L"ENV %ls\n", e); fflush(stdout);
        if (HWND h = FindWindowW(L"LogicBridgeStart", 0)) shot(h, (dir + L"\\starter.bmp").c_str());
        STARTUPINFOW si{sizeof si}; PROCESS_INFORMATION pi; wstring c = L"\"" + dir + L"\\bin\\LogicPro.exe\""; if (!CreateProcessW(0, c.data(), 0, 0, 0, 0, 0, 0, &si, &pi)) return 5;
        for (int i = 0; i < 80; i++) { Sleep(50); HWND s = FindWindowW(L"LogicBridgeStart", 0), t = FindWindowW(L"LogicBridgeWindow", 0); static int last = -1; int now = (s ? 1 : 0) | (t && IsWindowVisible(t) ? 2 : 0); if (now != last) { fprintf(stderr, "%d ms starter %d theirs %d\n", i * 50, now & 1, now >> 1); last = now; } }
        WaitForSingleObject(pi.hProcess, INFINITE); DWORD code; GetExitCodeProcess(pi.hProcess, &code); return int(code);
    }
    fprintf(stderr, "guest error output\n"); Sleep(1500);
    gBmp = (HBITMAP)LoadImageW(0, (dir + L"\\..\\stub_splash.bmp").c_str(), IMAGE_BITMAP, 0, 0, LR_LOADFROMFILE); WNDCLASSW c{}; c.lpfnWndProc = proc; c.lpszClassName = L"LogicBridgeWindow"; c.hInstance = GetModuleHandleW(0); RegisterClassW(&c);
    HWND h = CreateWindowW(c.lpszClassName, L"", WS_POPUP | WS_VISIBLE, 500, 300, 678, 378, 0, 0, c.hInstance, 0); UpdateWindow(h);
    auto pump = [](DWORD ms) { DWORD t = GetTickCount(); MSG m; while (GetTickCount() - t < ms) { while (PeekMessageW(&m, 0, 0, 0, 1)) DispatchMessageW(&m); Sleep(10); } };
    pump(1500); DestroyWindow(h); gBig = true; h = CreateWindowW(c.lpszClassName, L"Session - Tracks", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 0, 0, 1500, 900, 0, 0, c.hInstance, 0); pump(1500); return 0;
}
