/*
 * This file is part of the Darling Windows port.
 *
 * Copyright (C) 2026 Darling Windows port contributors
 *
 * Licensed under the GNU General Public License, version 3.
 */

#include <atomic>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include "darling_windows_bootstrap.h"
#include "darling_windows_corefoundation.h"
#include "darling_windows_abi_bridge.h"

#include "darling_windows_dyld.h"
#include "darling_windows_errno.h"
#include "darling_windows_macho.h"
#include "darling_windows_objc.h"
#include "darling_windows_stdio.h"
#include "darling_windows_tlv.h"

#include <algorithm>
extern void lbSetProcessArguments(const std::vector<std::string>&);
#include "../../../../outputs/LogicBridge/runtime/deferred.hpp"
#include "../../../../outputs/LogicBridge/runtime/hooks.hpp"
#include "../../../../outputs/LogicBridge/runtime/lb_libsystem_objc.hpp"
void lb_cf_set_arguments(const std::vector<std::string>& arguments);
extern "C" std::uintptr_t lb_abi_guest_callable(std::uintptr_t address);
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <system_error>
#include <utility>
#include <vector>

namespace darling::windows_host {

namespace {

bool BootstrapTraceEnabled()
{
	static const bool enabled =
		LB_ENV_ONCE("LOGICBRIDGE_TRACE_BOOTSTRAP") != nullptr;
	return enabled;
}

void BootstrapTrace(const char* format, ...)
{
	if (!BootstrapTraceEnabled())
		return;
	std::va_list arguments;
	va_start(arguments, format);
	std::fputs("BOOTSTRAP_TRACE=", stderr);
	std::vfprintf(stderr, format, arguments);
	std::fputc('\n', stderr);
	va_end(arguments);
	std::fflush(stderr);
}

DWORD ProtectionForMachOSegment(std::int32_t protection)
{
	const bool readable = (protection & 1) != 0;
	const bool writable = (protection & 2) != 0;
	const bool executable = (protection & 4) != 0;
	if (writable && executable)
		return PAGE_EXECUTE_READWRITE;
	if (writable)
		return PAGE_READWRITE;
	if (executable && readable)
		return PAGE_EXECUTE_READ;
	if (executable)
		return PAGE_EXECUTE;
	if (readable)
		return PAGE_READONLY;
	return PAGE_NOACCESS;
}

struct WritableSection final {
	void* address = nullptr;
	std::size_t bytes = 0;
	DWORD restore_protection = PAGE_NOACCESS;
};

std::uintptr_t MappedTLVSectionAddress(const MachOSection& section,
	const MachOImage::Mapping& mapping)
{
	if (section.address > static_cast<std::uint64_t>(
		(std::numeric_limits<std::intptr_t>::max)()))
		throw std::overflow_error("Mach-O TLV section address cannot be slid safely");
	const auto address = static_cast<std::intptr_t>(section.address) + mapping.Slide();
	if (address <= 0)
		throw std::runtime_error("Mach-O TLV section address is invalid");
	return static_cast<std::uintptr_t>(address);
}

bool BindLazyAtLaunch(const MachOImage& image)
{
	// The classic x86_64 stub-helper protocol is the only path currently wired
	// to the Windows binder trampoline. Other formats remain eagerly resolved.
	const auto has_lazy_actions = std::any_of(image.BindActions().begin(),
		image.BindActions().end(), [](const DyldBindAction& action) { return action.lazy; });
	// The classic x86_64 stub-helper path remains unverified for linker-produced
	// guests. Eager binding is a compatibility fallback for images whose imports
	// all resolve at launch.
	// LogicBridge: guest-runtime mode binds eagerly. Lazy sessions are torn down
	// at process termination while guest worker threads (libdispatch) may still
	// take first-call stubs; dyld semantics are unaffected by eager binding.
	const auto force_eager = LB_ENV_ONCE("WINTOSH_FORCE_EAGER_BIND") != nullptr ||
		LB_ENV_ONCE("LOGICBRIDGE_GUEST_OBJC") != nullptr;
	const auto bind_lazy = force_eager || image.IsArm64() || image.Is32Bit() ||
		!image.ChainedFixups().empty() || !has_lazy_actions;
	if (LB_ENV_ONCE("WINTOSH_TRACE_LAZY_BIND") != nullptr) {
		std::fprintf(stderr,
			"WINTOSH_LAZY_IMAGE arm64=%d i386=%d chained=%zu actions=%zu has_lazy=%d eager=%d\n",
			image.IsArm64() ? 1 : 0, image.Is32Bit() ? 1 : 0,
			image.ChainedFixups().size(), image.BindActions().size(),
			has_lazy_actions ? 1 : 0, bind_lazy ? 1 : 0);
	}
	return bind_lazy;
}

class LazyBindingActivationStack final {
public:
	void reserve(std::size_t count) { activations_.reserve(count); }
	void activate(const MachOLazyBindingSession& session)
	{
		activations_.push_back(session.Activate());
	}
	~LazyBindingActivationStack() noexcept
	{
		// Nested activation restores the previous session, so teardown must be LIFO.
		while (!activations_.empty())
			activations_.pop_back();
	}

private:
	std::vector<MachOLazyBindingSession::Activation> activations_;
};

std::vector<std::byte> BuildTLVTemplate(const MachOImage& image,
	const MachOImage::Mapping& mapping)
{
	std::uint64_t begin = (std::numeric_limits<std::uint64_t>::max)();
	std::uint64_t end = 0;
	std::vector<const MachOSection*> data_sections;
	for (const auto& section : image.Sections()) {
		if (section.section_name != "__thread_data" &&
			section.section_name != "__thread_bss")
			continue;
		if (section.size > (std::numeric_limits<std::uint64_t>::max)() - section.address)
			throw std::runtime_error("Mach-O TLV template extent overflows");
		begin = (std::min)(begin, section.address);
		end = (std::max)(end, section.address + section.size);
		if (section.section_name == "__thread_data")
			data_sections.push_back(&section);
	}
	if (begin == (std::numeric_limits<std::uint64_t>::max)())
		return {};
	const auto extent = end - begin;
	if (extent > (std::numeric_limits<std::size_t>::max)())
		throw std::runtime_error("Mach-O TLV template exceeds host address space");
	std::vector<std::byte> result(static_cast<std::size_t>(extent));
	for (const auto* section : data_sections) {
		if (section->size == 0)
			continue;
		const auto address = MappedTLVSectionAddress(*section, mapping);
		std::memcpy(result.data() + static_cast<std::size_t>(section->address - begin),
			reinterpret_cast<const void*>(address), static_cast<std::size_t>(section->size));
	}
	return result;
}

WritableSection MakeSectionWritable(const MachOImage& image,
	const MachOImage::Mapping& mapping, const MachOSection& section)
{
	const auto address = MappedTLVSectionAddress(section, mapping);
	for (const auto& segment : image.Segments()) {
		if (segment.name != section.segment_name ||
			section.address < segment.vm_address ||
			section.address - segment.vm_address > segment.vm_size ||
			segment.vm_size - (section.address - segment.vm_address) < section.size)
			continue;
		DWORD old_protection = PAGE_NOACCESS;
		if (!VirtualProtect(reinterpret_cast<void*>(address),
			static_cast<SIZE_T>(section.size), PAGE_READWRITE, &old_protection)) {
			throw std::system_error(static_cast<int>(GetLastError()),
				std::system_category(), "VirtualProtect(Mach-O TLV initialization)");
		}
		return {reinterpret_cast<void*>(address),
			static_cast<std::size_t>(section.size),
			ProtectionForMachOSegment(segment.initial_protection)};
	}
	throw std::runtime_error("Mach-O TLV section is outside its segment");
}

void RestoreSectionProtection(const WritableSection& section)
{
	if (section.address == nullptr || section.bytes == 0)
		return;
	DWORD ignored = PAGE_NOACCESS;
	if (!VirtualProtect(section.address, static_cast<SIZE_T>(section.bytes),
		section.restore_protection, &ignored)) {
		throw std::system_error(static_cast<int>(GetLastError()),
			std::system_category(), "VirtualProtect(Mach-O TLV restore)");
	}
}

darling_objc_image_token* RegisterObjectiveCSections(const MachOImage& image,
	const MachOImage::Mapping& mapping)
{
	auto* token = darling_objc_begin_image_registration();
	if (token == nullptr)
		throw std::runtime_error("Objective-C image registration is already active");	std::uintptr_t image_vm_begin = std::numeric_limits<std::uintptr_t>::max();
	std::uintptr_t image_vm_end = 0;
	for (const auto& segment : image.Segments()) {
		if (segment.vm_size == 0 || segment.vm_address >
			std::numeric_limits<std::uintptr_t>::max() - segment.vm_size)
			continue;
		image_vm_begin = std::min(image_vm_begin,
			static_cast<std::uintptr_t>(segment.vm_address));
		image_vm_end = std::max(image_vm_end,
			static_cast<std::uintptr_t>(segment.vm_address + segment.vm_size));
	}
	// Class records must exist before categories are attached; Mach-O section
	// order does not guarantee that class lists precede category lists.
	for (const auto& section : image.Sections()) {
		if (section.section_name != "__objc_classlist" &&
			section.section_name != "__objc_nlclslist")
			continue;
		const auto address = image.SectionAddress(mapping, section.segment_name,
			section.section_name);
		BootstrapTrace("  objc %s size=%llu address=0x%llx",
			section.section_name.c_str(),
			static_cast<unsigned long long>(section.size),
			static_cast<unsigned long long>(address));
		darling_objc_register_macho_classlist(
			reinterpret_cast<const void*>(address),
			static_cast<std::size_t>(section.size), mapping.Slide(),
			image_vm_begin, image_vm_end);
	}
	for (const auto& section : image.Sections()) {
		if (section.section_name != "__objc_catlist" &&
			section.section_name != "__objc_selrefs" && section.section_name != "__cfstring")
			continue;
		const auto address = image.SectionAddress(mapping, section.segment_name,
			section.section_name);
		BootstrapTrace("  objc %s size=%llu address=0x%llx",
			section.section_name.c_str(),
			static_cast<unsigned long long>(section.size),
			static_cast<unsigned long long>(address));
		if (section.section_name == "__objc_catlist")
			darling_objc_register_macho_categories_with_slide(
				reinterpret_cast<const void*>(address),
				static_cast<std::size_t>(section.size), mapping.Slide(),
				image_vm_begin, image_vm_end);
		else if (section.section_name == "__cfstring")
            darling_objc_register_macho_constant_strings(reinterpret_cast<const void*>(address),
                static_cast<std::size_t>(section.size));
        else if (section.section_name == "__objc_selrefs")
			darling_objc_register_macho_selrefs(
				reinterpret_cast<const void*>(address),
				static_cast<std::size_t>(section.size), mapping.Slide(),
				image_vm_begin, image_vm_end);
	}
	darling_objc_end_image_registration(token);
	return token;
}

// Categories may extend classes that a later image defines. Registering every
// image's class lists first lets the per-image pass resolve category targets
// through the runtime class map instead of re-parsing foreign class_ro_t.
void RegisterObjectiveCClassListsOnly(const MachOImage& image,
	const MachOImage::Mapping& mapping)
{
	std::uintptr_t image_vm_begin = std::numeric_limits<std::uintptr_t>::max();
	std::uintptr_t image_vm_end = 0;
	for (const auto& segment : image.Segments()) {
		if (segment.vm_size == 0 || segment.vm_address >
			std::numeric_limits<std::uintptr_t>::max() - segment.vm_size)
			continue;
		image_vm_begin = std::min(image_vm_begin,
			static_cast<std::uintptr_t>(segment.vm_address));
		image_vm_end = std::max(image_vm_end,
			static_cast<std::uintptr_t>(segment.vm_address + segment.vm_size));
	}
	for (const auto& section : image.Sections()) {
		if (section.section_name != "__objc_classlist" &&
			section.section_name != "__objc_nlclslist")
			continue;
		const auto address = image.SectionAddress(mapping, section.segment_name,
			section.section_name);
		darling_objc_register_macho_classlist(
			reinterpret_cast<const void*>(address),
			static_cast<std::size_t>(section.size), mapping.Slide(),
			image_vm_begin, image_vm_end);
	}
}

void InitializeTLVSections(const MachOImage& image,
	const MachOImage::Mapping& mapping)
{
	const auto thread_template_storage = BuildTLVTemplate(image, mapping);
	const void* thread_template = thread_template_storage.empty() ? nullptr :
		thread_template_storage.data();
	const auto thread_template_bytes = thread_template_storage.size();
	std::vector<DarwinTLVDescriptorRange> tlv_ranges;
	std::vector<WritableSection> tlv_protections;
	for (const auto& section : image.Sections()) {
		if (section.section_name != "__thread_vars" || section.size == 0)
			continue;
		if (section.size % sizeof(DarwinTLVDescriptor) != 0)
			throw std::runtime_error("Mach-O __thread_vars section is not descriptor-aligned");
		auto* descriptors = reinterpret_cast<DarwinTLVDescriptor*>(
			MappedTLVSectionAddress(section, mapping));
		tlv_ranges.push_back({descriptors,
			static_cast<std::size_t>(section.size / sizeof(DarwinTLVDescriptor))});
		tlv_protections.push_back(MakeSectionWritable(image, mapping, section));
	}
	if (!tlv_ranges.empty())
		InitializeDarwinTLV(tlv_ranges.data(), tlv_ranges.size(),
			thread_template, thread_template_bytes);
	for (const auto& protection : tlv_protections)
		RestoreSectionProtection(protection);
	std::vector<std::uintptr_t> descriptor_addresses;
	std::vector<std::uintptr_t> pointer_slots;
	std::vector<WritableSection> pointer_protections;
	for (const auto& section : image.Sections()) {
		if (section.section_name == "__thread_vars") {
			if (section.size % sizeof(DarwinTLVDescriptor) != 0)
				throw std::runtime_error("Mach-O __thread_vars section is not descriptor-aligned");
			const auto address = MappedTLVSectionAddress(section, mapping);
			const auto count = static_cast<std::size_t>(section.size / sizeof(DarwinTLVDescriptor));
			for (std::size_t index = 0; index < count; ++index)
				descriptor_addresses.push_back(address + index * sizeof(DarwinTLVDescriptor));
		} else if (section.section_name == "__thread_ptrs") {
			if (section.size % sizeof(std::uintptr_t) != 0)
				throw std::runtime_error("Mach-O __thread_ptrs section is not pointer-aligned");
			const auto address = MappedTLVSectionAddress(section, mapping);
			const auto count = static_cast<std::size_t>(section.size / sizeof(std::uintptr_t));
			for (std::size_t index = 0; index < count; ++index)
				pointer_slots.push_back(address + index * sizeof(std::uintptr_t));
			if (count != 0)
				pointer_protections.push_back(MakeSectionWritable(image, mapping, section));
		}
	}
	// Local TLVs may use RIP-relative descriptors without any indirect pointer section.
    if (!pointer_slots.empty() && descriptor_addresses.size() != pointer_slots.size())
		throw std::runtime_error("Mach-O TLV descriptor and pointer counts do not match");
	for (std::size_t index = 0; index < pointer_slots.size(); ++index)
		std::memcpy(reinterpret_cast<void*>(pointer_slots[index]),
			&descriptor_addresses[index], sizeof(std::uintptr_t));
	for (const auto& protection : pointer_protections)
		RestoreSectionProtection(protection);
	if (std::getenv("WINTOSH_TRACE_TLV") != nullptr) {
		if (!descriptor_addresses.empty() && !pointer_slots.empty()) {
			const auto* descriptor = reinterpret_cast<const DarwinTLVDescriptor*>(
				descriptor_addresses.front());
			std::uintptr_t pointer_value = 0;
			std::memcpy(&pointer_value, reinterpret_cast<const void*>(pointer_slots.front()),
				sizeof(pointer_value));
			std::fprintf(stderr,
				"WINTOSH_TLV_TRACE descriptor=0x%llx thunk=0x%llx key=0x%llx slot=0x%llx value=0x%llx\n",
				static_cast<unsigned long long>(descriptor_addresses.front()),
				static_cast<unsigned long long>(reinterpret_cast<std::uintptr_t>(descriptor->thunk)),
				static_cast<unsigned long long>(descriptor->key),
				static_cast<unsigned long long>(pointer_slots.front()),
				static_cast<unsigned long long>(pointer_value));
		}
	}
}

std::string PathUtf8(const std::filesystem::path& path)
{
	const auto value = path.u8string();
	return std::string(reinterpret_cast<const char*>(value.data()), value.size());
}

}

// LogicBridge: "title|guest path|title|guest path…" of the user's folders and of the drives.
extern "C" void lb_start_watchers();
static std::wstring WindowsPlaces()
{
	std::wstring list;
	auto add = [&](const std::wstring& title, const std::wstring& path) {
		if (path.size() < 2 || path[1] != L':' || title.find(L'|') != std::wstring::npos) return; // (a network folder without a drive has no guest path)
		std::wstring guest = std::wstring(L"/Volumes/") + static_cast<wchar_t>(towupper(path[0])) + path.substr(2);
		for (auto& c : guest) if (c == L'\\') c = L'/';
		while (guest.back() == L'/') guest.pop_back();
		list += (list.empty() ? L"" : L"|") + title + L"|" + guest;
	};
	if (HMODULE shell = LoadLibraryExW(L"shell32.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32)) {
		using Folder = HRESULT(WINAPI*)(const GUID&, DWORD, HANDLE, PWSTR*);
		const auto folder = reinterpret_cast<Folder>(reinterpret_cast<void*>(GetProcAddress(shell, "SHGetKnownFolderPath")));
		using Free = void(WINAPI*)(void*);
		HMODULE ole = LoadLibraryExW(L"ole32.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
		const auto release = ole ? reinterpret_cast<Free>(reinterpret_cast<void*>(GetProcAddress(ole, "CoTaskMemFree"))) : nullptr;
		const struct { const wchar_t* title; GUID id; } folders[] = {
			{L"Desktop", {0xB4BFCC3A, 0xDB2C, 0x424C, {0xB0, 0x29, 0x7F, 0xE9, 0x9A, 0x87, 0xC6, 0x41}}},
			{L"Documents", {0xFDD39AD0, 0x238F, 0x46AF, {0xAD, 0xB4, 0x6C, 0x85, 0x48, 0x03, 0x69, 0xC7}}},
			{L"Downloads", {0x374DE290, 0x123F, 0x4565, {0x91, 0x64, 0x39, 0xC4, 0x92, 0x5E, 0x46, 0x7B}}},
			{L"Music", {0x4BD8D571, 0x6D19, 0x48D3, {0xBE, 0x97, 0x42, 0x22, 0x20, 0x08, 0x0E, 0x43}}}};
		for (const auto& f : folders) {
			PWSTR path = nullptr;
			if (folder && SUCCEEDED(folder(f.id, 0, nullptr, &path)) && path) add(f.title, path);
			if (path && release) release(path);
		}
	}
	DWORD before = 0; SetThreadErrorMode(SEM_FAILCRITICALERRORS, &before); // (no "insert a disk")
	const DWORD drives = GetLogicalDrives();
	for (int i = 0; i < 26; ++i) {
		if (!(drives >> i & 1)) continue;
		const std::wstring letter(1, static_cast<wchar_t>(L'A' + i)), root = letter + L":\\";
		const UINT kind = GetDriveTypeW(root.c_str());
		if (kind != DRIVE_FIXED && kind != DRIVE_REMOVABLE && kind != DRIVE_REMOTE) continue;
		wchar_t label[MAX_PATH + 1]{};
		if (kind != DRIVE_REMOTE && !GetVolumeInformationW(root.c_str(), label, MAX_PATH, nullptr, nullptr, nullptr, nullptr, 0)) continue; // no medium
		add((label[0] ? std::wstring(label) : std::wstring(kind == DRIVE_REMOTE ? L"Network Drive" : kind == DRIVE_REMOVABLE ? L"USB Drive" : kind == DRIVE_CDROM ? L"CD Drive" : L"Local Disk")) + L" (" + letter + L":)", root);
	}
	SetThreadErrorMode(before, nullptr);
	return list;
}

// LogicBridge (R562): the user's time zone as "Europe/Paris"; Windows calls it "Romance Standard Time", and its own ICU knows both.
static std::string WindowsTimeZone()
{
	using ZoneFor = std::int32_t (*)(const wchar_t*, std::int32_t, const char*, wchar_t*, std::int32_t, int*);
	DYNAMIC_TIME_ZONE_INFORMATION zone{};
	HMODULE icu = LoadLibraryExW(L"icu.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
	const auto zone_for = icu != nullptr ? reinterpret_cast<ZoneFor>(GetProcAddress(icu, "ucal_getTimeZoneIDForWindowsID")) : nullptr;
	std::string name;
	if (zone_for != nullptr && GetDynamicTimeZoneInformation(&zone) != TIME_ZONE_ID_INVALID)
	{
		wchar_t place[16] = L"", found[128] = L""; char region[16] = "";
		GetUserDefaultGeoName(place, 16);
		for (int i = 0; i < 15 && place[i] != 0; ++i) region[i] = static_cast<char>(place[i]);
		int status = 0;
		std::int32_t length = zone_for(zone.TimeZoneKeyName, -1, region[0] != 0 ? region : nullptr, found, 128, &status);
		if (status > 0 || length <= 0) { status = 0; length = zone_for(zone.TimeZoneKeyName, -1, nullptr, found, 128, &status); }
		if (status <= 0) for (std::int32_t i = 0; i < length && i < 127; ++i) name.push_back(static_cast<char>(found[i]));
	}
	if (icu != nullptr) FreeLibrary(icu);
	return name;
}

int DarwinBootstrap::Run(const std::filesystem::path& image_path,
	const DarwinLaunchOptions& launch_options)
{
	lb_start_watchers();
	DarwinLaunchOptions options = launch_options;
	// LogicBridge: there is no launchservicesd on Windows. The frameworks are told so; -[NSApplication finishLaunching] waited
	// five seconds for the event it would send.
	if (lb_objc4::Enabled() && std::none_of(options.environment.begin(), options.environment.end(),
			[](const std::string& entry) { return entry.rfind("SCDontUseServer=", 0) == 0; }))
	{
		options.environment.push_back("SCDontUseServer=1");
		SetEnvironmentVariableW(L"SCDontUseServer", L"1"); // (a guest's setenv reads the process environment anew)
	}
	if (lb_objc4::Enabled() && GetEnvironmentVariableW(L"TZFILE", nullptr, 0) == 0)
	{
		const std::string zone = WindowsTimeZone();
		if (!zone.empty())
		{
			options.environment.push_back("TZFILE=" + zone);
			SetEnvironmentVariableA("TZFILE", zone.c_str());
		}
	}
	if (lb_objc4::Enabled() && GetEnvironmentVariableW(L"LB_REGION", nullptr, 0) == 0)
	{
		wchar_t name[LOCALE_NAME_MAX_LENGTH]{};
		std::string region;
		if (GetUserDefaultLocaleName(name, LOCALE_NAME_MAX_LENGTH) > 0)
			for (const wchar_t* c = name; *c; ++c) region += *c < 128 ? static_cast<char>(*c) : '-';
		region.erase(0, region.rfind('-') == std::string::npos ? region.size() : region.rfind('-') + 1);
		if (region.size() == 2 || (region.size() == 3 && region.find_first_not_of("0123456789") == std::string::npos))
		{
			options.environment.push_back("LB_REGION=" + region);
			SetEnvironmentVariableA("LB_REGION", region.c_str());
		}
	}
	if (lb_objc4::Enabled() && GetEnvironmentVariableW(L"LB_WINDOWS_PLACES", nullptr, 0) == 0)
	{
		const std::wstring places = WindowsPlaces();
		const int size = WideCharToMultiByte(CP_UTF8, 0, places.data(), static_cast<int>(places.size()), nullptr, 0, nullptr, nullptr);
		std::string text(static_cast<std::size_t>(size), '\0');
		WideCharToMultiByte(CP_UTF8, 0, places.data(), static_cast<int>(places.size()), text.data(), size, nullptr, nullptr);
		options.environment.push_back("LB_WINDOWS_PLACES=" + text);
		SetEnvironmentVariableW(L"LB_WINDOWS_PLACES", places.c_str());
	}
	struct GuestExecutablePathScope final {
		std::wstring path;
		explicit GuestExecutablePathScope(const std::filesystem::path& image)
			: path(std::filesystem::absolute(image).lexically_normal().wstring())
		{
			const auto utf8_path = std::filesystem::path(path).u8string();
			darling_windows_set_guest_executable_path(path.c_str());
			darling_windows_CFBundleSetMainExecutablePath(
				reinterpret_cast<const char*>(utf8_path.c_str()));
		}
		~GuestExecutablePathScope()
		{
			darling_windows_set_guest_executable_path(nullptr);
			darling_windows_CFBundleSetMainExecutablePath(nullptr);
		}
	} guest_executable_path(image_path);
	// Darwin libSystem starts each process with a fresh thread-local errno
	// slot before dyld/entry initialization begins.
	DarwinErrno::Clear();
	// Bind the launch-owned environment before loading providers.  Their module
	// initializers are allowed to observe `environ`; binding only in
	// MachOImage::ExecuteEntry would expose the host environment during dyld
	// initialization and change Darwin's startup ordering.
	std::vector<const char*> launch_environment;
	launch_environment.reserve(options.environment.size() + 1);
	for (const auto& value : options.environment)
		launch_environment.push_back(value.c_str());
	launch_environment.push_back(nullptr);
	darling_windows_set_environ_vector(launch_environment.data());
	// Open through MachOImage first so fat binaries are sliced to the best
	// supported architecture before the bootstrap validates the header.
	const auto image = MachOImage::Open(image_path.wstring(), options.preferred_cpu_type);
	const auto& header = image.Header();
	SetDynamicImagePreferredCpuType(header.cpu_type);
	if ((header.magic == MH_MAGIC && header.cpu_type != CPU_TYPE_X86) ||
		(header.magic == MH_MAGIC_64 && header.cpu_type != CPU_TYPE_X86_64 &&
			header.cpu_type != CPU_TYPE_ARM64)) {
		throw std::runtime_error("Darwin bootstrap received an unsupported Mach-O CPU");
	}
	// Loading the graph first makes missing required dylibs fail before any
	// native entry code executes. Weak dependencies retain their optional
	// semantics in DylibGraph::Load.
	std::set<std::string> gaps;
	const bool tolerate_missing = options.tolerate_missing && !options.preflight;
    if(options.preflight) std::fprintf(stderr,"PREFLIGHT=darwin-bootstrap x64=%d guest_execution=disabled\n",header.cpu_type==CPU_TYPE_X86_64);
    const auto dependency_graph = DylibGraph::Load(
        image_path, options.rpaths, options.prefix, header.cpu_type,
        (options.preflight || tolerate_missing) ? &gaps : nullptr);
    if(options.preflight) {
        std::fprintf(stderr,"GRAPH_IMAGES=%zu REQUIRED_UNRESOLVED_COUNT=%zu\n",dependency_graph.size(),gaps.size());
        if (!gaps.empty()) return 20;
    }
	if (tolerate_missing && !gaps.empty())
		std::fprintf(stderr, "DEFERRED_IMAGES=%zu GRAPH_IMAGES=%zu\n", gaps.size(),
			dependency_graph.size());
	const auto bindings = DylibGraph::BindImports(
		image_path, options.rpaths, options.prefix, header.cpu_type,
		tolerate_missing);
	if(options.preflight) {
        std::fprintf(stderr,"BINDINGS=%zu stop=before-map\n",bindings.size());
        return 0;
    }
	const auto export_resolvers = DylibGraph::ExportResolverOrder(bindings, header.cpu_type);
    const auto mapping = image.MapSegments();
	BootstrapTrace("mapped main image at %zu segments",
		mapping.Segments().size());
	const auto preferred_provider_address = mapping.Segments().empty() ? 0 :
		mapping.Segments().front().address;
	struct Provider final {
		std::filesystem::path path;
		MachOImage image;
		MachOImage::Mapping mapping;
	};
	std::vector<Provider> providers;
	for (const auto& node : dependency_graph) {
		const auto normalized = node.path.lexically_normal();
		if (normalized == image_path.lexically_normal())
			continue;
		BootstrapTrace("mapping provider %s",
			normalized.filename().string().c_str());
		MachOImage provider_image = TakeLaunchImage(normalized, header.cpu_type);
		providers.push_back({normalized, std::move(provider_image), {}});
		providers.back().mapping = providers.back().image.MapSegments(
			preferred_provider_address);
	}
	EndLaunchImages();
	std::unordered_map<std::wstring, std::size_t> provider_index;
	for (std::size_t index = 0; index < providers.size(); ++index)
		provider_index.emplace(providers[index].path.wstring(), index);
	const auto normalized_main = image_path.lexically_normal();
	std::unordered_map<std::wstring, std::filesystem::path> normalized_provider_paths;
	BootstrapTrace("mapped %zu providers", providers.size());
	std::vector<DyldResolvedBinding> resolved;
	for (const auto& binding : bindings) {
		auto make_guest_host_address = [&mapping, &header](
			std::string_view symbol, std::uintptr_t address) {
			// Windows-ABI host exports get a SysV entry (lb_abi.hpp).
			address = lb_abi_guest_callable(address);
			return header.cpu_type == CPU_TYPE_ARM64 ?
				mapping.CreateArm64HostImportThunk(std::string(symbol), address) : address;
		};
		const auto host_binding = std::find_if(options.host_bindings.begin(),
			options.host_bindings.end(), [&binding](const auto& candidate) {
				return candidate.symbol == binding.name;
			});
		if (host_binding != options.host_bindings.end()) {
			auto guest_binding = *host_binding;
			guest_binding.address = make_guest_host_address(binding.name,
				guest_binding.address);
			resolved.push_back(std::move(guest_binding));
			continue;
		}
		if (binding.deferred) {
			// No image and no host implementation supplies this import. Bind a
			// named SysV trap so the first real use stops with a diagnostic
			// instead of calling through a fabricated address.
			resolved.push_back({binding.name,
				lb_deferred::Stub(binding.name.c_str()), binding.dylib_ordinal,
				binding.has_dylib_ordinal});
			continue;
		}
		if (binding.provider.empty()) {
			// Resolve the native Darling ABI table only for providerless imports.
			// A real dylib provider must retain precedence over an equally named
			// host export.
			const auto host_address = darling_windows_host_symbol(binding.name.c_str());
			if (host_address != 0) {
				resolved.push_back({binding.name, make_guest_host_address(binding.name,
					host_address),
					binding.dylib_ordinal, binding.has_dylib_ordinal});
				continue;
			}
			resolved.push_back({binding.name,
				static_cast<std::uintptr_t>(binding.provider_value),
				binding.dylib_ordinal, binding.has_dylib_ordinal});
			continue;
		}
		auto known_path = normalized_provider_paths.find(binding.provider.native());
		if (known_path == normalized_provider_paths.end())
			known_path = normalized_provider_paths.emplace(binding.provider.native(), binding.provider.lexically_normal()).first;
		const auto& normalized = known_path->second;
		if (normalized.native() == normalized_main.native()) {
			const auto descriptor_address = image.SymbolAddress(
				mapping, binding.provider_symbol);
			const auto pointer_address = image.TLVPointerAddress(
				mapping, descriptor_address);
			resolved.push_back({binding.name,
				pointer_address == 0 ? descriptor_address : pointer_address,
				binding.dylib_ordinal, binding.has_dylib_ordinal});
			continue;
		}
		const auto known_provider = provider_index.find(normalized.wstring());
		auto provider = known_provider != provider_index.end() ? providers.begin() + static_cast<std::ptrdiff_t>(known_provider->second) :
			std::find_if(providers.begin(), providers.end(),
			[&normalized](const Provider& candidate) {
				return candidate.path == normalized;
			});
		if (provider == providers.end()) {
			MachOImage provider_image = MachOImage::Open(normalized.wstring(), header.cpu_type);
			providers.push_back({normalized, std::move(provider_image), {}});
			providers.back().mapping = providers.back().image.MapSegments(
				preferred_provider_address);
			provider = std::prev(providers.end());
		}
		const auto descriptor_address = provider->image.SymbolAddress(
			provider->mapping, binding.provider_symbol);
		const auto pointer_address = provider->image.TLVPointerAddress(
			provider->mapping, descriptor_address);
		resolved.push_back({binding.name,
			pointer_address == 0 ? descriptor_address : pointer_address,
			binding.dylib_ordinal, binding.has_dylib_ordinal});
	}
	if (resolved.size() != bindings.size())
		throw std::logic_error("Darwin bootstrap lost a dependency binding record");
	// Optional diagnostic hooks: observe the guest application factory without
	// changing its semantics. The shims log and forward to the real code.
	if (std::getenv("LOGICBRIDGE_HOOK_FACTORY") != nullptr) {
		for (auto& entry : resolved) {
			if (entry.symbol == "_setupAppFactorySharedInstance" ||
				entry.symbol == "setupAppFactorySharedInstance") {
				lb_hooks::lbSetRealSetupAppFactory(
					reinterpret_cast<void* (*)()>(entry.address));
				entry.address = reinterpret_cast<std::uintptr_t>(
					&lb_hooks::lbSetupAppFactoryShim);
			} else if (entry.symbol == "_SetSetupAppFactoryCB" ||
				entry.symbol == "SetSetupAppFactoryCB") {
				lb_hooks::lbSetRealSetCB(
					reinterpret_cast<void (*)(void*)>(entry.address));
				entry.address = reinterpret_cast<std::uintptr_t>(
					&lb_hooks::lbSetSetupAppFactoryCBShim);
			}
		}
	}
	// Bindings are collected for the full dependency graph. Keep the client
	// image's subset for each relocation/bind pass: dylib ordinal 1 can name a
	// different provider in two different images.
	// LogicBridge: the normalized client and provider paths of the bindings, computed once (they were normalized
	// again for every binding in every call: once per image and once per export resolver for all images).
	std::vector<std::wstring> normalized_clients, normalized_providers;
	std::unordered_map<std::wstring, std::vector<std::size_t>> bindings_by_client;
	const auto prepare_binding_paths = [&bindings, &normalized_clients, &normalized_providers, &bindings_by_client]() {
		if (normalized_clients.size() == bindings.size())
			return;
		normalized_clients.clear(); normalized_providers.clear(); bindings_by_client.clear();
		normalized_clients.reserve(bindings.size()); normalized_providers.reserve(bindings.size());
		std::unordered_map<std::wstring, std::wstring> known; // (some hundred paths in tens of thousands of bindings)
		const auto normal = [&known](const std::filesystem::path& path) -> const std::wstring& {
			const auto found = known.find(path.native());
			return found != known.end() ? found->second : known.emplace(path.native(), path.lexically_normal().wstring()).first->second;
		};
		for (std::size_t index = 0; index < bindings.size(); ++index) {
			normalized_clients.push_back(normal(bindings[index].client_image));
			normalized_providers.push_back(normal(bindings[index].provider));
			bindings_by_client[normalized_clients.back()].push_back(index);
		}
	};
	const auto bindings_for_client = [&bindings, &resolved, &options, &mapping, &header, &prepare_binding_paths,
		&bindings_by_client](
		const std::filesystem::path& client_path) {
		std::vector<DyldResolvedBinding> client_bindings = options.host_bindings;
		if (header.cpu_type == CPU_TYPE_ARM64) {
			for (auto& binding : client_bindings)
				if (binding.address != 0)
					binding.address = mapping.CreateArm64HostImportThunk(
						binding.symbol, binding.address);
		}
		prepare_binding_paths();
		const auto found = bindings_by_client.find(client_path.lexically_normal().wstring());
		if (found != bindings_by_client.end())
			for (const auto index : found->second)
				client_bindings.push_back(resolved[index]);
		return client_bindings;
	};
	const auto initialization_order = DylibGraph::InitializationOrder(
		image_path, options.rpaths, options.prefix, header.cpu_type,
		tolerate_missing);
	std::unordered_map<std::wstring, std::size_t> initialization_rank;
	for (std::size_t index = 0; index < initialization_order.size(); ++index)
		initialization_rank.emplace(initialization_order[index].wstring(), index);
	const auto provider_rank = [&initialization_order, &initialization_rank](
		const std::filesystem::path& path) {
		const auto found = initialization_rank.find(path.native());
		return found == initialization_rank.end() ? initialization_order.size() : found->second;
	};
	std::stable_sort(providers.begin(), providers.end(),
		[&provider_rank](const Provider& left, const Provider& right) {
			return provider_rank(left.path) < provider_rank(right.path);
		});
	std::vector<std::string> guest_image_paths;
	guest_image_paths.reserve(providers.size() + 1);
	guest_image_paths.push_back(PathUtf8(image_path));
	for (const auto& provider : providers)
		guest_image_paths.push_back(PathUtf8(provider.path));
	std::vector<darling_dyld_image_info> guest_image_info;
	guest_image_info.reserve(providers.size() + 1);
	std::vector<std::vector<darling_dl_address_range>> guest_image_ranges;
	std::vector<std::vector<darling_dl_symbol_info>> guest_image_symbols;
	guest_image_ranges.reserve(providers.size() + 1);
	guest_image_symbols.reserve(providers.size() + 1);
	const auto header_address = [](const MachOImage::Mapping& image_mapping) -> const void* {
		const auto& segments = image_mapping.Segments();
		const auto text = std::find_if(segments.begin(), segments.end(),
			[](const MappedMachOSegment& segment) { return segment.name == "__TEXT"; });
		if (text != segments.end()) return reinterpret_cast<const void*>(text->address);
		const auto loadable = std::find_if(segments.begin(), segments.end(),
			[](const MappedMachOSegment& segment) { return segment.name != "__PAGEZERO"; });
		return loadable == segments.end() ? nullptr :
			reinterpret_cast<const void*>(loadable->address);
	};
	struct ImageTables final {
		std::vector<darling_dl_address_range> ranges;
		std::vector<darling_dl_symbol_info> symbols;
	};
	const auto gather_image = [](const MachOImage& image, const MachOImage::Mapping& image_mapping, ImageTables& tables) {
		auto& ranges = tables.ranges; auto& symbols = tables.symbols;
		symbols.reserve(image.Symbols().size());
		for (const auto& segment : image_mapping.Segments()) {
			if (segment.size == 0 || segment.address == 0 ||
				segment.address > (std::numeric_limits<std::uintptr_t>::max)() - segment.size)
				continue;
			ranges.push_back({segment.address, segment.address + segment.size});
		}
		for (const auto& symbol : image.Symbols()) {
			if (symbol.name.empty() || (symbol.type & 0x0e) == 0 ||
				(symbol.type & 0xe0) != 0) continue;
			try {
				const auto address = image.SymbolAddress(image_mapping, symbol.name);
				if (address != 0)
					symbols.push_back({address, symbol.name.c_str()});
			} catch (...) {}
		}
		std::sort(symbols.begin(), symbols.end(),
			[](const auto& left, const auto& right) {
				return left.address < right.address;
			});
	};
	// (every image on its own; the lists are put together in order afterwards)
	std::vector<ImageTables> image_tables(providers.size() + 1);
	{
		std::atomic<std::size_t> next{0};
		const auto run = [&] {
			for (std::size_t i; (i = next.fetch_add(1)) < image_tables.size();)
				if (i == 0) gather_image(image, mapping, image_tables[0]);
				else gather_image(providers[i - 1].image, providers[i - 1].mapping, image_tables[i]);
		};
		std::vector<std::thread> threads;
		for (unsigned i = 1; i < (std::min)(8u, (std::max)(1u, std::thread::hardware_concurrency())); ++i)
			try { threads.emplace_back(run); } catch (const std::system_error&) { break; }
		run();
		for (auto& thread : threads) thread.join();
	}
	const auto append_image = [&guest_image_info, &guest_image_paths,
		&guest_image_ranges, &guest_image_symbols, &header_address, &image_tables](
		std::size_t index, const MachOImage&,
		const MachOImage::Mapping& image_mapping) {
		if (image_mapping.Segments().empty()) return;
		const auto* header = header_address(image_mapping);
		if (header == nullptr) return;
		guest_image_ranges.push_back(std::move(image_tables[index].ranges));
		guest_image_symbols.push_back(std::move(image_tables[index].symbols));
		const auto& image_ranges = guest_image_ranges.back();
		const auto& image_symbols = guest_image_symbols.back();
		guest_image_info.push_back({guest_image_paths[index].c_str(),
			header,
			image_mapping.Slide(),
			image_ranges.data(), image_ranges.size(),
			image_symbols.data(), image_symbols.size()});
	};
	append_image(0, image, mapping);
	for (std::size_t index = 0; index < providers.size(); ++index)
		append_image(index + 1, providers[index].image, providers[index].mapping);
	struct GuestDyldImageListScope final {
		explicit GuestDyldImageListScope(
			const std::vector<darling_dyld_image_info>& images)
		{
			darling_windows_dyld_set_guest_image_list(images.data(), images.size());
		}
		~GuestDyldImageListScope()
		{
			darling_windows_dyld_set_guest_image_list(nullptr, 0);
		}
	} guest_dyld_image_scope(guest_image_info);
	for (auto& provider : providers) {
		auto provider_bindings = bindings_for_client(provider.path);
		BootstrapTrace("  rebase %s", provider.path.filename().string().c_str());
		provider.image.ApplyRebaseActions(provider.mapping);
		BootstrapTrace("  tlv %s", provider.path.filename().string().c_str());
		InitializeTLVSections(provider.image, provider.mapping);
		BootstrapTrace("  relocations %s", provider.path.filename().string().c_str());
		std::vector<std::uintptr_t> relocation_addresses(provider.image.Symbols().size());
		// (the addresses are for relocation records only, which few images have)
		for (std::size_t index = 0; index < (provider.image.Relocations().empty() ? 0 : provider.image.Symbols().size()); ++index) {
			const auto& symbol = provider.image.Symbols()[index];
			if ((symbol.type & 0xe0) != 0) continue;
			if ((symbol.type & 0x0e) != 0) {
				relocation_addresses[index] = provider.image.SymbolAddress(
					provider.mapping, symbol.name);
				continue;
			}
			const auto ordinal = MachOImage::IsFlatLookupUndefined(symbol) ? -2 :
				MachOLibraryOrdinalFromSymbolDescription(symbol.description);
			const auto binding = std::find_if(provider_bindings.begin(),
				provider_bindings.end(), [&symbol, ordinal](const DyldResolvedBinding& candidate) {
					return candidate.symbol == symbol.name &&
						(!candidate.has_dylib_ordinal ||
							candidate.dylib_ordinal == ordinal);
				});
			if (binding != provider_bindings.end())
				relocation_addresses[index] = binding->address;
		}
		if (!provider.image.Relocations().empty())
			provider.image.ApplyRelocations(provider.mapping, relocation_addresses, true);
		BootstrapTrace("  binds %s", provider.path.filename().string().c_str());
		if (!provider_bindings.empty()) {
			provider.image.ApplyBindActions(provider.mapping, provider_bindings);
			if (BindLazyAtLaunch(provider.image))
				MachOLazyBindingSession(provider.image, provider.mapping,
					provider_bindings).ApplyAll();
		}
		// Chained fixups also carry every rebase. Skipping them for an image
		// without imports would leave encoded offsets in __DATA and later
		// dereference values such as 0xF as pointers.
		if (!provider.image.ChainedFixups().empty()) {
			BootstrapTrace("  chained %s", provider.path.filename().string().c_str());
			provider.image.ApplyChainedFixups(provider.mapping, provider_bindings);
		}
		BootstrapTrace("  indirect %s", provider.path.filename().string().c_str());
		provider.image.ApplyIndirectImportBindings(provider.mapping, provider_bindings,
			BindLazyAtLaunch(provider.image));
	}
	auto main_bindings = bindings_for_client(image_path);
	image.ApplyRebaseActions(mapping);
	InitializeTLVSections(image, mapping);
	std::vector<std::uintptr_t> relocation_addresses(image.Symbols().size());
	for (std::size_t index = 0; index < (image.Relocations().empty() ? 0 : image.Symbols().size()); ++index) {
		const auto& symbol = image.Symbols()[index];
		if ((symbol.type & 0xe0) != 0) continue;
		if ((symbol.type & 0x0e) != 0) {
			relocation_addresses[index] = image.SymbolAddress(mapping, symbol.name);
			continue;
		}
		const auto ordinal = MachOImage::IsFlatLookupUndefined(symbol) ? -2 :
			MachOLibraryOrdinalFromSymbolDescription(symbol.description);
		const auto binding = std::find_if(main_bindings.begin(), main_bindings.end(),
			[&symbol, ordinal](const DyldResolvedBinding& candidate) {
				return candidate.symbol == symbol.name &&
					(!candidate.has_dylib_ordinal || candidate.dylib_ordinal == ordinal);
			});
		if (binding != main_bindings.end())
			relocation_addresses[index] = binding->address;
	}
	if (!image.Relocations().empty())
		image.ApplyRelocations(mapping, relocation_addresses, true);
	if (!main_bindings.empty()) {
		image.ApplyBindActions(mapping, main_bindings);
		if (BindLazyAtLaunch(image))
			MachOLazyBindingSession(image, mapping, main_bindings).ApplyAll();
	}
	if (!image.ChainedFixups().empty())
		image.ApplyChainedFixups(mapping, main_bindings);
	image.ApplyIndirectImportBindings(mapping, main_bindings, BindLazyAtLaunch(image));
	const auto reapply_client_bindings = [](const MachOImage& target_image,
		const MachOImage::Mapping& target_mapping,
		const std::vector<DyldResolvedBinding>& client_bindings,
		bool defer_unreachable_external, bool bind_lazy_at_launch) {
		std::vector<std::uintptr_t> symbol_addresses(target_image.Symbols().size());
		for (std::size_t index = 0; index < (target_image.Relocations().empty() ? 0 : target_image.Symbols().size()); ++index) {
			const auto& symbol = target_image.Symbols()[index];
			if ((symbol.type & 0xe0) != 0) continue;
			if ((symbol.type & 0x0e) != 0) {
				symbol_addresses[index] = target_image.SymbolAddress(
					target_mapping, symbol.name);
				continue;
			}
			const auto ordinal = MachOImage::IsFlatLookupUndefined(symbol) ? -2 :
				MachOLibraryOrdinalFromSymbolDescription(symbol.description);
			const auto found = std::find_if(client_bindings.begin(),
				client_bindings.end(), [&symbol, ordinal](
					const DyldResolvedBinding& candidate) {
						return candidate.symbol == symbol.name &&
							(!candidate.has_dylib_ordinal ||
								candidate.dylib_ordinal == ordinal);
					});
			if (found != client_bindings.end())
				symbol_addresses[index] = found->address;
		}
		if (!target_image.Relocations().empty())
			target_image.ApplyRelocations(target_mapping, symbol_addresses,
				defer_unreachable_external);
		target_image.ApplyBindActions(target_mapping, client_bindings);
		if (bind_lazy_at_launch)
			MachOLazyBindingSession(target_image, target_mapping,
				client_bindings).ApplyAll();
		target_image.ApplyChainedFixups(target_mapping, client_bindings);
		target_image.ApplyIndirectImportBindings(target_mapping, client_bindings,
			bind_lazy_at_launch);
	};
	// Rebinding a client whose bindings did not change rewrites identical
	// values, so only the clients touched by a resolver are rebound.
	// LB_REAPPLY_ALL=1 restores the full pass for comparison.
	const bool reapply_everything = [] {
		const char* value = std::getenv("LB_REAPPLY_ALL");
		return value && *value == '1';
	}();
	auto reapply_images = [&](const std::unordered_set<std::wstring>* dirty) {
		for (auto& provider : providers) {
			if (dirty && !reapply_everything &&
				!dirty->count(provider.path.lexically_normal().wstring()))
				continue;
			const auto client_bindings = bindings_for_client(provider.path);
			reapply_client_bindings(provider.image, provider.mapping,
				client_bindings, true, BindLazyAtLaunch(provider.image));
		}
		if (dirty && !reapply_everything &&
			!dirty->count(image_path.lexically_normal().wstring()))
			return;
		main_bindings = bindings_for_client(image_path);
		reapply_client_bindings(image, mapping, main_bindings, false,
			BindLazyAtLaunch(image));
	};
	BootstrapTrace("resolved %zu bindings (%zu deferred)", bindings.size(),
		static_cast<std::size_t>(std::count_if(bindings.begin(), bindings.end(),
			[](const DylibBinding& binding) { return binding.deferred; })));
	const auto resolve_export = [&](const DylibExportResolver& resolver) {
		const MachOImage* owner_image = nullptr;
		const MachOImage::Mapping* owner_mapping = nullptr;
		if (resolver.provider == image_path.lexically_normal()) {
			owner_image = &image;
			owner_mapping = &mapping;
		} else {
			const auto provider = std::find_if(providers.begin(), providers.end(),
				[&resolver](const Provider& candidate) {
					return candidate.path == resolver.provider;
				});
			if (provider == providers.end())
				throw std::logic_error("export resolver provider was not mapped");
			owner_image = &provider->image;
			owner_mapping = &provider->mapping;
		}
		const auto exported = std::find_if(owner_image->Symbols().begin(),
			owner_image->Symbols().end(), [&resolver](const MachOSymbol& candidate) {
				return candidate.name == resolver.symbol && candidate.has_resolver;
			});
		if (exported == owner_image->Symbols().end())
			throw std::logic_error("ordered Mach-O export resolver disappeared");
		const auto stub_address = owner_image->SymbolAddress(*owner_mapping,
			resolver.symbol);
		bool requested = false;
		prepare_binding_paths();
		const auto resolver_provider = resolver.provider.wstring();
		for (std::size_t index = 0; index < bindings.size(); ++index) {
			if (normalized_providers[index] == resolver_provider &&
				bindings[index].provider_symbol == resolver.symbol &&
				resolved[index].address == stub_address) {
				requested = true;
				break;
			}
		}
		if (!requested) return;
		const auto resolver_address = owner_image->SymbolResolverAddress(
			*owner_mapping, resolver.symbol);
		const auto implementation = abi::darling_windows_abi_call_export_resolver(
			resolver_address);
		if (implementation == 0)
			throw std::runtime_error("Mach-O export resolver failed or returned null");
		std::unordered_set<std::wstring> dirty_clients;
		for (std::size_t index = 0; index < bindings.size(); ++index) {
			if (normalized_providers[index] == resolver_provider &&
				bindings[index].provider_symbol == resolver.symbol) {
				if (resolved[index].address != implementation)
					dirty_clients.insert(normalized_clients[index]);
				resolved[index].address = implementation;
			}
		}
		if (!dirty_clients.empty() || reapply_everything)
			reapply_images(&dirty_clients);
	};
	// All images are now mapped, rebased and initially bound. Resolver code can
	// therefore call into any already loaded image before it selects targets.
	for (const auto& resolver : export_resolvers)
		resolve_export(resolver);
	// Keep one lazy-binding session per image alive through initialization,
	// entry and termination. The image-cache argument lets the binder select
	// the owning session even when guest code calls from another host thread.
	std::vector<std::unique_ptr<std::vector<DyldResolvedBinding>>> lazy_bindings;
	lazy_bindings.reserve(providers.size() + 1);
	std::vector<std::unique_ptr<MachOLazyBindingSession>> lazy_sessions;
	lazy_sessions.reserve(providers.size() + 1);
	for (auto& provider : providers) {
		BootstrapTrace("binding provider %s",
			provider.path.filename().string().c_str());
		lazy_bindings.push_back(std::make_unique<std::vector<DyldResolvedBinding>>(
			bindings_for_client(provider.path)));
		BootstrapTrace("  lazy list %s %zu",
			provider.path.filename().string().c_str(),
			lazy_bindings.back()->size());
		lazy_sessions.push_back(std::make_unique<MachOLazyBindingSession>(
			provider.image, provider.mapping, *lazy_bindings.back()));
		BootstrapTrace("  lazy session ready %s",
			provider.path.filename().string().c_str());
	}
	main_bindings = bindings_for_client(image_path);
	BootstrapTrace("main lazy list %zu", main_bindings.size());
	lazy_bindings.push_back(std::make_unique<std::vector<DyldResolvedBinding>>(
		main_bindings));
	lazy_sessions.push_back(std::make_unique<MachOLazyBindingSession>(
		image, mapping, *lazy_bindings.back()));
	BootstrapTrace("main lazy session ready");
	LazyBindingActivationStack lazy_activations;
	lazy_activations.reserve(lazy_sessions.size());
	for (const auto& session : lazy_sessions)
		lazy_activations.activate(*session);
	BootstrapTrace("lazy activations ready");
	lbSetProcessArguments(options.arguments);
	BootstrapTrace("process arguments bound");
	// Diagnostic: map every __stubs entry of the main image to the symbol that
	// its GOT slot resolved to. This turns the disassembly of the entry point
	// into a readable call list without an external debugger.
	if (std::getenv("LOGICBRIDGE_DUMP_STUBS") != nullptr) {
		for (const auto& section : image.Sections()) {
			if (section.section_name != "__stubs") continue;
			const auto stub_base = image.SectionAddress(mapping,
				section.segment_name, section.section_name);
			for (std::uint64_t offset = 0; offset + 6 <= section.size;
				offset += 6) {
				const auto stub_address =
					static_cast<std::uintptr_t>(stub_base + offset);
				const auto* bytes = reinterpret_cast<const std::uint8_t*>(
					stub_address);
				if (bytes[0] != 0xFF || bytes[1] != 0x25) continue;
				std::int32_t displacement = 0;
				std::memcpy(&displacement, bytes + 2, sizeof(displacement));
				const auto slot_address = static_cast<std::uintptr_t>(
					static_cast<std::intptr_t>(stub_address) + 6 + displacement);
				const auto target = *reinterpret_cast<const std::uintptr_t*>(
					slot_address);
				const char* symbol = "(unmapped)";
				const auto dump_bindings = bindings_for_client(image_path);
				for (const auto& binding : dump_bindings) {
					if (binding.address == target) {
						symbol = binding.symbol.c_str();
						break;
					}
				}
				std::fprintf(stderr,
					"STUB stub=0x%llX slot=0x%llX target=0x%llX symbol=%s\n",
					static_cast<unsigned long long>(stub_address),
					static_cast<unsigned long long>(slot_address),
					static_cast<unsigned long long>(target), symbol);
			}
		}
		std::fflush(stderr);
	}
	// Register all class lists before any category is applied so a category that
	// targets a class from another image finds a registered class object.
	// LOGICBRIDGE_GUEST_OBJC: Apple's objc4 runs as a guest library and owns all
	// Objective-C metadata; the host runtime must not register anything.
	const bool guest_objc = lb_objc4::Enabled();
	if (!guest_objc) {
		for (auto& provider : providers)
			RegisterObjectiveCClassListsOnly(provider.image, provider.mapping);
		RegisterObjectiveCClassListsOnly(image, mapping);
	}
	BootstrapTrace("class lists registered");
    // Every image is bound before initializers run; an initializer may call
	// into the main image or any dependency.
	// Guest objc4: in-memory Mach-O header of an image (its file-offset-0 segment).
	const auto header_of = [](const MachOImage& img, const MachOImage::Mapping& map) -> const void* {
		for (const auto& seg : img.Segments())
			if (seg.file_offset == 0 && seg.file_size != 0)
				return reinterpret_cast<const void*>(static_cast<std::uintptr_t>(
					static_cast<std::intptr_t>(seg.vm_address) + map.Slide()));
		return nullptr;
	};
	// _NSGetArgc/_NSGetArgv/_NSGetEnviron are valid before any initializer runs
	// on macOS (libSystem sets them first); module initializers may read them.
	lb_cf_set_arguments(options.arguments);
	bool objc_ready = false;
	std::vector<const void*> initialized_before_objc;
	for (auto& provider : providers) {
		BootstrapTrace("registering objc sections %s",
			provider.path.filename().string().c_str());
		auto* objc_token = guest_objc ? nullptr :
			RegisterObjectiveCSections(provider.image, provider.mapping);
		BootstrapTrace("initializing provider %s",
			provider.path.filename().string().c_str());
		if (guest_objc && objc_ready) lb_objc4::RunLoadImagesFor(header_of(provider.image, provider.mapping));
		provider.image.ExecuteInitializers(provider.mapping);
		if (guest_objc && !objc_ready) initialized_before_objc.push_back(header_of(provider.image, provider.mapping));
		if (!guest_objc &&
			!darling_objc_load_image(objc_token, provider.image.IsArm64()))
			throw std::runtime_error(
				"ARM64 Objective-C +load methods require the guest-call dispatcher");
		if (guest_objc && provider.path.filename() == "libobjc.A.dylib") {
			// On macOS libSystem's initializer calls _objc_init right after
			// libobjc is initialized; objc4 then registers with dyld, which maps
			// all loaded images and runs their +load methods.
			std::uintptr_t objc_init = 0;
			try { objc_init = provider.image.SymbolAddress(provider.mapping, "__objc_init"); }
			catch (...) { objc_init = 0; }
			if (objc_init == 0)
				throw std::runtime_error("guest libobjc.A.dylib does not export _objc_init");
			std::fprintf(stderr, "LB_OBJC4_INIT libobjc=%s\n",
				provider.path.string().c_str());
			std::fflush(stderr);
			using ObjcInit = __attribute__((sysv_abi)) void();
			reinterpret_cast<ObjcInit*>(objc_init)();
			objc_ready = true;
			// Images whose initializers already ran (libobjc and anything before it).
			for (const void* h : initialized_before_objc) lb_objc4::RunLoadImagesFor(h);
			std::fprintf(stderr, "LB_OBJC4_INIT_DONE\n");
			std::fflush(stderr);
		}
	}
	auto* objc_token = guest_objc ? nullptr : RegisterObjectiveCSections(image, mapping);
	BootstrapTrace("initializing main image");
	if (guest_objc) {
		lb_objc4::RunLoadImagesFor(header_of(image, mapping));
		lb_objc4::RunPendingLoadImages(); // anything not seen above (should be none)
	}
	image.ExecuteInitializers(mapping);
	if (!guest_objc && !darling_objc_load_image(objc_token, image.IsArm64()))
		throw std::runtime_error(
			"ARM64 Objective-C +load methods require the guest-call dispatcher");
	if (LB_ENV_ONCE("WINTOSH_TRACE_LAZY_BIND") != nullptr && !image.Is32Bit()) {
		for (const auto& section : image.Sections()) {
			if (section.section_name != "__la_symbol_ptr" &&
				section.section_name != "__got") continue;
			for (std::uint64_t offset = 0; offset + sizeof(std::uintptr_t) <= section.size;
				offset += sizeof(std::uintptr_t)) {
				const auto slot = static_cast<std::uintptr_t>(
					static_cast<std::intptr_t>(section.address + offset) + mapping.Slide());
				std::fprintf(stderr,
					"WINTOSH_LAZY_ENTRY_SLOT section=%s address=0x%llx value=0x%llx\n",
					section.section_name.c_str(),
					static_cast<unsigned long long>(slot),
					static_cast<unsigned long long>(
						*reinterpret_cast<const std::uintptr_t*>(slot)));
			}
		}
	}
	// Activations above remain alive until terminators finish.
	std::vector<std::pair<const MachOImage*, const MachOImage::Mapping*>>
		additional_guest_images;
	additional_guest_images.reserve(providers.size());
	for (const auto& provider : providers)
		additional_guest_images.emplace_back(&provider.image, &provider.mapping);
	const auto exit_code = image.ExecuteEntry(mapping, options.arguments,
		options.environment, options.apple_parameters, options.entry_abi,
		additional_guest_images);
	BootstrapTrace("guest entry returned %d", exit_code);
	// A normal return from the Darwin entry is the process-level exit path.
	// Run the existing atexit/__cxa_atexit registry before image terminators;
	// guest _exit remains an immediate ExitProcess and never reaches here.
	darling_windows_cxa_finalize(nullptr);
	image.ExecuteTerminators(mapping);
	for (auto provider = providers.rbegin(); provider != providers.rend(); ++provider)
		provider->image.ExecuteTerminators(provider->mapping);
	if (lb_objc4::Enabled()) {
		// LogicBridge: like Darwin's exit(), end the process here. Returning would
		// unmap the guest images while guest worker threads (libdispatch) still
		// run and later wake inside unmapped code.
		std::fflush(nullptr);
		ExitProcess(static_cast<UINT>(exit_code < 0 ? 1 : (exit_code > 255 ? 255 : exit_code)));
	}
	return exit_code;
}

} // namespace darling::windows_host
