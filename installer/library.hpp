// The reader of images (7z.dll) that a program carries with it: laid out for as long as the program runs.
#pragma once
#include "install.hpp"
#include "resource.h"
namespace {
std::pair<const void*, UINT64> resource(int id) { HRSRC r = FindResourceW(nullptr, MAKEINTRESOURCEW(id), RT_RCDATA); return r ? std::pair<const void*, UINT64>{LockResource(LoadResource(nullptr, r)), SizeofResource(nullptr, r)} : std::pair<const void*, UINT64>{nullptr, 0}; }
struct Library { // the reader of images, for as long as the setup runs
	std::wstring dir;
	static void sweep(const std::wstring& temp) { // (one that was ended by force could not clean up after itself)
		WIN32_FIND_DATAW f; const HANDLE h = FindFirstFileW((temp + L"lbsetup-*").c_str(), &f); if (h == INVALID_HANDLE_VALUE) return;
		do { const std::wstring id = std::wstring(f.cFileName).substr(8); if (id.empty() || id.find_first_not_of(L"0123456789") != std::wstring::npos || !(f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || (f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) continue;
			if (const HANDLE p = OpenProcess(SYNCHRONIZE, FALSE, wcstoul(id.c_str(), nullptr, 10))) { CloseHandle(p); continue; } if (GetLastError() == ERROR_ACCESS_DENIED) continue;
			const std::wstring old = temp + f.cFileName; DeleteFileW((old + L"\\7z.dll").c_str()); RemoveDirectoryW(old.c_str()); } while (FindNextFileW(h, &f));
		FindClose(h); }
	Library() { wchar_t t[MAX_PATH]; GetTempPathW(MAX_PATH, t); sweep(t); dir = std::wstring(t) + L"lbsetup-" + std::to_wstring(GetCurrentProcessId()); CreateDirectoryW(dir.c_str(), nullptr); const auto [b, n] = resource(IDR_SEVEN); engine::put(dir + L"\\7z.dll", std::string((const char*)b, size_t(n))); if (!seven::load(dir + L"\\7z.dll")) throw engine::Failure{engine::Fault::Read, L"7z.dll"}; }
	~Library() { FreeLibrary(GetModuleHandleW((dir + L"\\7z.dll").c_str())); engine::removeTree(dir); }
};
}
