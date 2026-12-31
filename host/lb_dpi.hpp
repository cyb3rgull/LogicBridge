#pragma once
// Win32 works in physical pixels. CGSWin32's existing wire format uses a
// single unit for global geometry. Keep it stable for the connection and
// convert at the boundary, never scaling the texture or local points twice.
#include <cmath>
namespace lb_winsrv {
inline void EnsureDpiMode() {
    static std::once_flag once;
    std::call_once(once, [] {
        auto mode = std::getenv("LB_DPI_UNAWARE") ? DPI_AWARENESS_CONTEXT_UNAWARE :
            DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2;
        if (!SetProcessDpiAwarenessContext(mode) &&
            !AreDpiAwarenessContextsEqual(GetThreadDpiAwarenessContext(), mode))
            SetThreadDpiAwarenessContext(mode);
    });
}
inline double TestScale() {
    static const double forced = [] {
        const char* text = std::getenv("LB_BACKING_SCALE");
        double s = text ? std::atof(text) : 0;
        return s >= 0.5 && s <= 4 ? s : 0.0;
    }();
    return forced;
}
inline UINT MonitorDpi(HMONITOR mon) {
    using Fn = HRESULT (WINAPI*)(HMONITOR, int, UINT*, UINT*);
    static auto query = [] {
        auto dll = LoadLibraryExW(L"shcore.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return dll ? reinterpret_cast<Fn>(GetProcAddress(dll, "GetDpiForMonitor")) : nullptr;
    }();
    UINT x=0, y=0;
    if (query && SUCCEEDED(query(mon,0,&x,&y)) && x) return x;
    x=GetDpiForSystem();
    return x ? x : USER_DEFAULT_SCREEN_DPI;
}
// GetMonitorInfoW(); in tests with LB_TEST_SCREEN=<w>x<h> as if the screen were at most that large.
inline BOOL MonitorAreas(HMONITOR h, MONITORINFO* info) {
    static const SIZE most = [] {
        int w=0, t=0; const char* text = std::getenv("LB_TEST_SCREEN");
        return text && std::sscanf(text, "%dx%d", &w, &t)==2 && w>=640 && t>=400 ? SIZE{w,t} : SIZE{};
    }();
    if (!GetMonitorInfoW(h,info)) return FALSE;
    if (most.cx) {
        const LONG bar=info->rcMonitor.bottom-info->rcWork.bottom;
        info->rcMonitor.right=(std::min)(info->rcMonitor.right,info->rcMonitor.left+most.cx);
        info->rcMonitor.bottom=(std::min)(info->rcMonitor.bottom,info->rcMonitor.top+most.cy);
        info->rcWork.right=(std::min)(info->rcWork.right,info->rcMonitor.right);
        info->rcWork.bottom=info->rcMonitor.bottom-bar;
    }
    return TRUE;
}
inline double ScaleForDpi(UINT dpi) {
    return TestScale() ? TestScale() : double(dpi)/USER_DEFAULT_SCREEN_DPI;
}
struct Display {
    HMONITOR monitor{};
    RECT bounds{}, work{};
    UINT dpi{};
    double x{}, y{}; // top-left in global points, relative to primary
    double scale() const { return ScaleForDpi(dpi); }
    double width() const { return (bounds.right-bounds.left)/scale(); }
    double height() const { return (bounds.bottom-bounds.top)/scale(); }
    double pointX(double px) const { return x+(px-bounds.left)/scale(); }
    double pointY(double py) const { return y+(py-bounds.top)/scale(); }
    LONG pixelX(double pt) const { return bounds.left+std::lround((pt-x)*scale()); }
    LONG pixelY(double pt) const { return bounds.top+std::lround((pt-y)*scale()); }
};
using Displays=std::vector<Display>;
// Join adjacent monitors along their common edge, including negative origins.
// Keep the aligned edge aligned for different pixel densities.
inline void PlaceDisplays(Displays& list) {
    for (size_t n=1;n<list.size();++n) {
        size_t best=n, parent=0;
        double distance=1e100;
        for (size_t a=0;a<n;a++) for (size_t b=n;b<list.size();b++) {
            const RECT &u=list[a].bounds, &v=list[b].bounds;
            double dx=(std::max)(u.left,v.left)-(std::min)(u.right,v.right);
            double dy=(std::max)(u.top,v.top)-(std::min)(u.bottom,v.bottom);
            double cost=(std::max)(0.,dx)+(std::max)(0.,dy);
            if (cost<distance) { best=b; parent=a; distance=cost; }
        }
        std::swap(list[n],list[best]);
        auto& d=list[n]; auto& p=list[parent];
        d.x=p.pointX(d.bounds.left); d.y=p.pointY(d.bounds.top);
        if (d.bounds.right<=p.bounds.left || d.bounds.right==p.bounds.right)
            d.x=p.pointX(d.bounds.right)-d.width();
        if (d.bounds.bottom<=p.bounds.top || d.bounds.bottom==p.bounds.bottom)
            d.y=p.pointY(d.bounds.bottom)-d.height();
    }
}
inline BOOL CALLBACK CollectDisplay(HMONITOR h,HDC,LPRECT,LPARAM data) {
    MONITORINFO info{sizeof(info)};
    static const bool alone=std::getenv("LB_TEST_SCREEN")!=nullptr; // (the main one only)
    if (MonitorAreas(h,&info) && (!alone || (info.dwFlags & MONITORINFOF_PRIMARY))) {
        auto& list=*reinterpret_cast<Displays*>(data);
        Display d{h,info.rcMonitor,info.rcWork,MonitorDpi(h)};
        if (info.dwFlags & MONITORINFOF_PRIMARY) list.insert(list.begin(),d);
        else list.push_back(d);
    }
    return TRUE;
}
inline std::atomic<unsigned> displayGeneration{1};
inline std::atomic<bool> dpiBridge{false};
inline const Displays& Desktop() {
    thread_local unsigned generation=0;
    thread_local Displays list;
    const auto now=displayGeneration.load();
    if (generation!=now) {
        EnsureDpiMode();
        Displays next;
        EnumDisplayMonitors(nullptr,nullptr,CollectDisplay,reinterpret_cast<LPARAM>(&next));
        if (next.empty()) {
            RECT r{0,0,GetSystemMetrics(SM_CXSCREEN),GetSystemMetrics(SM_CYSCREEN)};
            next.push_back({nullptr,r,r,MonitorDpi(nullptr)});
        }
        PlaceDisplays(next);
        list.swap(next);
        generation=now;
    }
    return list;
}
inline double WireScale() {
    static const double unit=Desktop().front().scale();
    return unit;
}
inline Display DisplayFor(HMONITOR h) {
    const auto& list=Desktop();
    for (auto& d:list) if (d.monitor==h) return d;
    return list.front();
}
inline Display DisplayAt(double x,double y) {
    const auto& list=Desktop();
    auto best=&list.front();
    double distance=1e100;
    for (auto& d:list) {
        double dx=(std::max)(d.x-x,x-d.x-d.width()), dy=(std::max)(d.y-y,y-d.y-d.height());
        if (x>=d.x && y>=d.y && dx<=0 && dy<=0 && x<d.x+d.width() && y<d.y+d.height()) return d;
        double cost=(std::max)(0.,dx)+(std::max)(0.,dy);
        if (cost<distance) { best=&d; distance=cost; }
    }
    return *best;
}
inline int ContentTopGap(bool menu,int crop,UINT dpi) {
    return (menu ? MulDiv(6,dpi,USER_DEFAULT_SCREEN_DPI) : 0)-crop;
}
inline RECT OuterWindowRect(RECT rc,DWORD style,bool menu,double cropPoints,UINT dpi) {
    rc.top-=ContentTopGap(menu,std::lround(cropPoints*ScaleForDpi(dpi)),dpi);
    AdjustWindowRectExForDpi(&rc,style,menu,0,dpi);
    return rc;
}
// WM_GETDPISCALEDSIZE receives a pending *outer* size. Only the guest
// content scales linearly. Rebuild the native chrome at the new density.
// A guest-initiated placement may already include the new chrome and pixels.
inline bool ScalePendingSize(SIZE& size, DWORD style, bool menu, double cropPoints,
                             UINT source, UINT target, UINT preparedDpi) {
    if (!source || !target || size.cx<=0 || size.cy<=0) return false;
    if (preparedDpi==target) return true;
    RECT before{},after{};
    if (!AdjustWindowRectExForDpi(&before,style,menu,0,source) ||
        !AdjustWindowRectExForDpi(&after,style,menu,0,target)) return false;
    auto gap=[&](UINT dpi) {
        return ContentTopGap(menu,std::lround(cropPoints*ScaleForDpi(dpi)),dpi);
    };
    LONG cw=size.cx-(before.right-before.left);
    LONG ch=size.cy-(before.bottom-before.top)-gap(source);
    if (cw<=0 || ch<=0) return false;
    double ratio=ScaleForDpi(target)/ScaleForDpi(source);
    SIZE result={std::lround(cw*ratio)+after.right-after.left,
                 std::lround(ch*ratio)+after.bottom-after.top+gap(target)};
    if (result.cx<=0 || result.cy<=0) return false;
    size=result;
    return true;
}
inline RECT ClientPixels(double x,double y,double w,double h,UINT* targetDpi=nullptr) {
    if (!dpiBridge) return {LONG(x),LONG(y),LONG(x+w),LONG(y+h)};
    const double unit=WireScale();
    auto d=DisplayAt((x+w/2)/unit,(y+h/2)/unit);
    if (targetDpi) *targetDpi=d.dpi;
    LONG left=d.pixelX(x/unit),top=d.pixelY(y/unit);
    return {left,top,left+std::lround(w*d.scale()/unit),top+std::lround(h*d.scale()/unit)};
}
}
