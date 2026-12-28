#pragma once
#include <windows.h>
#include <initializer_list>

namespace lb_file {
// The build SDK predates FileStatBasicByNameInfo. Keep the existing handle
// path on older Windows, on reparse points, or if any query fails.
struct BasicInfo {
    LARGE_INTEGER id, creation, access, write, change, allocation, size;
    DWORD attributes, tag, links, deviceType, deviceCharacteristics, reserved;
    LARGE_INTEGER volume;
    BYTE fullId[16];
};
static_assert(sizeof(BasicInfo) == 104);
using Query = BOOL (WINAPI*)(LPCWSTR, int, void*, ULONG);
inline Query queryFunction() {
    static const Query fn = []() -> Query {
        for (auto name : {L"kernel32.dll", L"kernelbase.dll"}) {
            auto module = GetModuleHandleW(name);
            if (module) {
                auto p = GetProcAddress(module, "GetFileInformationByName");
                if (p) return reinterpret_cast<Query>(p);
            }
        }
        return nullptr;
    }();
    return fn;
}
inline bool query(const wchar_t* path, BY_HANDLE_FILE_INFORMATION& dst) {
    auto fn = queryFunction();
    BasicInfo info{};
    constexpr int statBasicByName = 3;
    if (!fn || !fn(path, statBasicByName, &info, sizeof info) ||
        (info.attributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) ||
        !info.links || !info.id.QuadPart) return false;
    dst.dwFileAttributes = info.attributes;
    dst.ftCreationTime = {info.creation.LowPart, static_cast<DWORD>(info.creation.HighPart)};
    dst.ftLastAccessTime = {info.access.LowPart, static_cast<DWORD>(info.access.HighPart)};
    dst.ftLastWriteTime = {info.write.LowPart, static_cast<DWORD>(info.write.HighPart)};
    dst.dwVolumeSerialNumber = info.volume.LowPart;
    dst.nFileSizeHigh = info.size.HighPart;
    dst.nFileSizeLow = info.size.LowPart;
    dst.nNumberOfLinks = info.links;
    dst.nFileIndexHigh = info.id.HighPart;
    dst.nFileIndexLow = info.id.LowPart;
    return true;
}
} // namespace lb_file
