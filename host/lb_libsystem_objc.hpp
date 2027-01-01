#pragma once
// LogicBridge libSystem/dyld layer for Apple's objc4 running as a guest
// library (LOGICBRIDGE_GUEST_OBJC=1).
//
// On macOS, libobjc talks to dyld through private SPI: dyld reports every
// mapped image that carries Objective-C metadata (_dyld_objc_register_callbacks,
// v4) and objc4 asks dyld where each metadata section lives
// (_dyld_lookup_section_info). There is no dyld shared cache on Windows, so
// every shared-cache query answers "not present", and sections are found by
// walking the image's own load commands - exactly what dyld does for images
// outside the cache.
//
// All entry points use the SysV ABI because the caller is guest code.
#include <condition_variable>
#include <windows.h>
#include "lb_heap_blocks.hpp"
#include "lb_small_blocks.hpp"
#include <atomic>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

extern "C" std::uintptr_t darling_windows_host_symbol(const char* name);

namespace lb_objc4 {

#if defined(__clang__) && defined(__x86_64__)
#define LB_SYSV __attribute__((sysv_abi))

inline bool Enabled()
{
	static const bool enabled = std::getenv("LOGICBRIDGE_GUEST_OBJC") != nullptr;
	return enabled;
}

// ------------------------------------------------------------ Mach-O walk
struct Segment64 { std::uint32_t cmd, cmdsize; char segname[16]; std::uint64_t vmaddr, vmsize,
	fileoff, filesize; std::uint32_t maxprot, initprot, nsects, flags; };
struct Section64 { char sectname[16]; char segname[16]; std::uint64_t addr, size;
	std::uint32_t offset, align, reloff, nreloc, flags, reserved1, reserved2, reserved3; };

struct ImageView {
	const std::uint8_t* header = nullptr;
	const char* path = nullptr;
	std::uint64_t text_vm = 0;
	std::uint64_t end_vm = 0;
	std::uint64_t text_size = 0; // size of the __TEXT segment (code and read-only data)
	bool valid = false;
	std::uintptr_t Slid(std::uint64_t vm) const
	{
		return reinterpret_cast<std::uintptr_t>(header) + (vm - text_vm);
	}
};

template <typename F> inline void ForEachCommand(const std::uint8_t* header, F&& f)
{
	std::uint32_t magic = 0, count = 0;
	std::memcpy(&magic, header, 4);
	if (magic != 0xfeedfacf) return;
	std::memcpy(&count, header + 16, 4);
	const std::uint8_t* cursor = header + 32;
	for (std::uint32_t i = 0; i < count && i < 4096; ++i) {
		std::uint32_t cmd = 0, size = 0;
		std::memcpy(&cmd, cursor, 4);
		std::memcpy(&size, cursor + 4, 4);
		if (size < 8) return;
		if (!f(cmd, cursor)) return;
		cursor += size;
	}
}

inline ImageView View(const void* header, const char* path = nullptr)
{
	ImageView view;
	if (header == nullptr) return view;
	view.header = static_cast<const std::uint8_t*>(header);
	view.path = path;
	std::uint64_t text = UINT64_MAX, end = 0;
	ForEachCommand(view.header, [&](std::uint32_t cmd, const std::uint8_t* p) {
		if (cmd == 0x19) {
			Segment64 seg; std::memcpy(&seg, p, sizeof(seg));
			if (seg.fileoff == 0 && seg.filesize != 0) { text = seg.vmaddr; view.text_size = seg.vmsize; }
			if (seg.vmsize != 0 && std::strncmp(seg.segname, "__PAGEZERO", 16) != 0)
				end = (std::max)(end, seg.vmaddr + seg.vmsize);
		}
		return true;
	});
	if (text == UINT64_MAX || end <= text) return view;
	view.text_vm = text;
	view.end_vm = end;
	view.valid = true;
	return view;
}

// Finds a section by name in any segment whose name starts with one of the
// given prefixes (objc metadata moves between __DATA, __DATA_CONST,
// __DATA_DIRTY and __AUTH*). Returns the slid address.
inline bool FindSection(const ImageView& view, const char* const* segments,
	const char* section, std::uintptr_t& address, std::uint64_t& size,
	std::uint64_t* unslid = nullptr)
{
	bool found = false;
	ForEachCommand(view.header, [&](std::uint32_t cmd, const std::uint8_t* p) {
		if (cmd != 0x19) return true;
		Segment64 seg; std::memcpy(&seg, p, sizeof(seg));
		bool segment_match = false;
		for (const char* const* s = segments; *s != nullptr; ++s)
			if (std::strncmp(seg.segname, *s, 16) == 0) segment_match = true;
		if (!segment_match) return true;
		const std::uint8_t* sp = p + sizeof(Segment64);
		for (std::uint32_t i = 0; i < seg.nsects && i < 1024; ++i, sp += sizeof(Section64)) {
			Section64 sect; std::memcpy(&sect, sp, sizeof(sect));
			if (std::strncmp(sect.sectname, section, 16) == 0) {
				address = view.Slid(sect.addr);
				size = sect.size;
				if (unslid) *unslid = sect.addr;
				found = true;
				return false;
			}
		}
		return true;
	});
	return found;
}

inline const char* const kDataSegments[] = {"__DATA", "__DATA_CONST", "__DATA_DIRTY",
	"__AUTH", "__AUTH_CONST", "__OBJC_RO", nullptr};
inline const char* const kTextSegments[] = {"__TEXT", nullptr};

// ------------------------------------------------------------ image list
struct Image { const void* header; const char* path; std::intptr_t slide; };

extern "C" void darling_windows_dyld_each_image(void (*each)(void*, const void*, const char*, std::intptr_t), void* to);
inline std::vector<Image> Images()
{
	std::vector<Image> result;
	darling_windows_dyld_each_image([](void* to, const void* header, const char* path, std::intptr_t slide) {
		if (header != nullptr) static_cast<std::vector<Image>*>(to)->push_back({header, path, slide});
	}, &result);
	return result;
}

inline const Image* ImageContaining(const std::vector<Image>& images, const void* address)
{
	const auto a = reinterpret_cast<std::uintptr_t>(address);
	for (const auto& image : images) {
		const auto view = View(image.header);
		if (!view.valid) continue;
		const auto base = reinterpret_cast<std::uintptr_t>(image.header);
		if (a >= base && a - base < view.end_vm - view.text_vm) return &image;
	}
	return nullptr;
}

// ------------------------------------------------------------ dyld SPI
struct SectionInfoResult { void* buffer; std::size_t size; };

// Order and names follow enum _dyld_section_location_kind (dyld_priv.h).
struct SectionKind { const char* const* segments; const char* name; };
inline const SectionKind kSectionKinds[] = {
	{kTextSegments, "__swift5_protos"}, {kTextSegments, "__swift5_proto"},
	{kTextSegments, "__swift5_types"}, {kTextSegments, "__swift5_replace"},
	{kTextSegments, "__swift5_replac2"}, {kTextSegments, "__swift5_acfuncs"},
	{kDataSegments, "__objc_imageinfo"}, {kDataSegments, "__objc_selrefs"},
	{kDataSegments, "__objc_msgrefs"}, {kDataSegments, "__objc_classrefs"},
	{kDataSegments, "__objc_superrefs"}, {kDataSegments, "__objc_protorefs"},
	{kDataSegments, "__objc_classlist"}, {kDataSegments, "__objc_nlclslist"},
	{kDataSegments, "__objc_stublist"}, {kDataSegments, "__objc_catlist"},
	{kDataSegments, "__objc_catlist2"}, {kDataSegments, "__objc_nlcatlist"},
	{kDataSegments, "__objc_protolist"}, {kDataSegments, "__objc_fork_ok"},
	{kDataSegments, "__objc_rawisa"},
};

LB_SYSV inline SectionInfoResult LookupSectionInfo(const void* mh, void*, unsigned kind)
{
	// Apple: found {start, size}; unknown kind {nullptr, -1}; absent {nullptr, 0}.
	if (kind >= sizeof(kSectionKinds) / sizeof(kSectionKinds[0]))
		return {nullptr, static_cast<std::size_t>(-1)};
	const auto view = View(mh);
	std::uintptr_t address = 0; std::uint64_t size = 0;
	if (!view.valid || !FindSection(view, kSectionKinds[kind].segments,
		kSectionKinds[kind].name, address, size)) return {nullptr, 0};
	return {reinterpret_cast<void*>(address), static_cast<std::size_t>(size)};
}

struct MappedInfo {
	const void* mh;
	const char* path;
	void* section_location_metadata;
	std::uint32_t refs_optimized_and_flags;
};
typedef LB_SYSV void MappedFn(unsigned, const MappedInfo*, void*);
typedef LB_SYSV void InitFn(const MappedInfo*);
struct CallbacksV4 { std::uintptr_t version; MappedFn* mapped; InitFn* init; void* unmapped; void* patches; };

// _dyld_objc_mark_image_mutable block passed to "mapped". objc4 calls it before
// writing into an image's ObjC metadata (e.g. when attaching categories). All
// images are mapped writable here, so it is a no-op.
LB_SYSV inline void MarkMutableInvoke(void*, std::uint32_t) {}
struct BlockDescriptor { unsigned long reserved, size; };
struct BlockLiteral { void* isa; int flags; int reserved; void* invoke; const BlockDescriptor* descriptor; };
inline BlockLiteral* MarkMutableBlock()
{
	static BlockDescriptor descriptor{0, sizeof(BlockLiteral)};
	static BlockLiteral block{nullptr, 1 << 28 /* BLOCK_IS_GLOBAL */, 0,
		reinterpret_cast<void*>(&MarkMutableInvoke), &descriptor};
	if (block.isa == nullptr)
		block.isa = reinterpret_cast<void*>(darling_windows_host_symbol("__NSConcreteGlobalBlock"));
	return &block;
}

inline std::mutex& CallbackMutex() { static std::mutex m; return m; }
inline CallbacksV4& Registered() { static CallbacksV4 c{}; return c; }
inline std::vector<MappedInfo>& PendingInits() { static std::vector<MappedInfo> v; return v; }

LB_SYSV inline void RegisterCallbacks(const CallbacksV4* callbacks)
{
	if (callbacks == nullptr) return;
	if (callbacks->version != 4) {
		std::fprintf(stderr, "LB_OBJC4_CALLBACKS_UNSUPPORTED version=%llu\n",
			static_cast<unsigned long long>(callbacks->version));
		std::fflush(stderr);
		TerminateProcess(GetCurrentProcess(), 89);
	}
	{
		std::lock_guard lock(CallbackMutex());
		Registered() = *callbacks;
	}
	// dyld reports already-loaded images synchronously, then runs objc's
	// "init" (load_images -> +load) for each one. Dependencies come first:
	// providers in load order, the main executable last.
	const auto images = Images();
	std::vector<MappedInfo> infos;
	auto consider = [&](const Image& image) {
		const auto view = View(image.header, image.path);
		std::uintptr_t address = 0; std::uint64_t size = 0;
		if (view.valid && FindSection(view, kDataSegments, "__objc_imageinfo", address, size))
			infos.push_back({image.header, image.path, nullptr, 0});
	};
	for (std::size_t i = 1; i < images.size(); ++i) consider(images[i]);
	if (!images.empty()) consider(images[0]);
	std::fprintf(stderr, "LB_OBJC4_MAP_IMAGES count=%zu of %zu\n", infos.size(), images.size());
	std::fflush(stderr);
	if (!infos.empty() && callbacks->mapped != nullptr)
		callbacks->mapped(static_cast<unsigned>(infos.size()), infos.data(), MarkMutableBlock());
	{
		std::lock_guard lock(CallbackMutex());
		PendingInits() = std::move(infos);
	}
}

// dyld runs objc's "init" (load_images: +load, and on the first call after
// registration the attachment of all startup categories) right before each
// image's initializers - i.e. after _dyld_objc_register_callbacks returned.
// The bootstrap calls this once _objc_init has returned.
inline void RunPendingLoadImages()
{
	std::vector<MappedInfo> infos;
	InitFn* init = nullptr;
	{
		std::lock_guard lock(CallbackMutex());
		infos.swap(PendingInits());
		init = Registered().init;
	}
	for (const auto& info : infos) {
		if (std::getenv("LOGICBRIDGE_TRACE_OBJC4") != nullptr) {
			std::fprintf(stderr, "LB_OBJC4_LOAD_IMAGES %s\n", info.path ? info.path : "?");
			std::fflush(stderr);
		}
		if (init != nullptr) init(&info);
	}
	if (!infos.empty()) std::fprintf(stderr, "LB_OBJC4_LATE_LOAD_IMAGES images=%zu\n", infos.size());
	std::fflush(stderr);
}

// Darwin order: dyld calls objc's load_images for an image right before that
// image's own initializers, dependencies first. The bootstrap calls this per image
// (for the ones initialized before _objc_init, right after it).
inline void RunLoadImagesFor(const void* header)
{
	MappedInfo info{};
	InitFn* init = nullptr;
	{
		std::lock_guard lock(CallbackMutex());
		auto& pending = PendingInits();
		auto it = std::find_if(pending.begin(), pending.end(), [&](const MappedInfo& m) { return m.mh == header; });
		if (it == pending.end()) return;
		info = *it;
		pending.erase(it);
		init = Registered().init;
	}
	if (std::getenv("LOGICBRIDGE_TRACE_OBJC4") != nullptr) {
		std::fprintf(stderr, "LB_OBJC4_LOAD_IMAGES %s\n", info.path ? info.path : "?");
		std::fflush(stderr);
	}
	if (init != nullptr) init(&info);
}

LB_SYSV inline const void* ProgImageHeader()
{
	return darling_windows_dyld_image_count() > 0 ? darling_windows_dyld_get_image_header(0) : nullptr;
}

LB_SYSV inline std::intptr_t ImageSlide(const void* mh)
{
	for (const auto& image : Images()) if (image.header == mh) return image.slide;
	return 0;
}

LB_SYSV inline bool ImageUuid(const void* mh, std::uint8_t* uuid)
{
	if (mh == nullptr || uuid == nullptr) return false;
	bool found = false;
	ForEachCommand(static_cast<const std::uint8_t*>(mh), [&](std::uint32_t cmd, const std::uint8_t* p) {
		if (cmd == 0x1b) { std::memcpy(uuid, p + 8, 16); found = true; return false; }
		return true;
	});
	return found;
}

LB_SYSV inline const void* DlopenImageHeader(void* handle)
{
	// Wintosh dlopen handles are not mapped to Mach-O headers yet.
	static std::atomic<int> reported{0};
	if (reported.fetch_add(1) < 4) {
		std::fprintf(stderr, "LB_OBJC4_DLOPEN_HEADER_UNKNOWN handle=%p\n", handle);
		std::fflush(stderr);
	}
	return nullptr;
}

LB_SYSV inline const void* SharedCacheRange(std::size_t* length) { if (length) *length = 0; return nullptr; }
LB_SYSV inline bool IsMemoryImmutable(const void*, std::size_t) { return false; }
LB_SYSV inline bool SharedCacheImageOverridden() { return false; }
LB_SYSV inline const void* HeaderOptRo() { return nullptr; }
LB_SYSV inline void* HeaderOptRw() { return nullptr; }
LB_SYSV inline std::uint32_t ObjcClassCount() { return 0; }
LB_SYSV inline void ForEachObjcClass(const char*, void*) {}
LB_SYSV inline void ForEachObjcProtocol(const char*, void*) {}
// R559: libobjc asks here first for the selector of a name; what it gets is the selector, for good. So this is the registry (libobjc's own table stays
// empty): read without a lock, written under one. A slot: the address of the name kept here, with 16 bits of its hash in the unused top of the address.
// In front of it a small table by the address of the caller's string (mostly a literal), checked against the text, as that memory may change.
struct SelectorTable {
	static constexpr std::size_t kSlots = std::size_t{1} << 20, kFull = kSlots / 4 * 3, kNear = std::size_t{1} << 14;
	std::atomic<std::uint64_t>* slots; std::atomic<const char*>* by_place; std::mutex m; std::size_t used = 0; char* arena = nullptr; std::size_t left = 0;
	SelectorTable()
	{
		slots = static_cast<std::atomic<std::uint64_t>*>(VirtualAlloc(nullptr, kSlots * sizeof(*slots), MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE));
		by_place = static_cast<std::atomic<const char*>*>(VirtualAlloc(nullptr, kNear * sizeof(*by_place), MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE));
	}
	static std::uint64_t hash(const char* s, std::size_t& n)
	{
		std::uint64_t h = 0xcbf29ce484222325ull; const char* p = s;
		for (; *p; ++p) h = (h ^ static_cast<unsigned char>(*p)) * 0x100000001b3ull;
		n = static_cast<std::size_t>(p - s); h ^= h >> 32; return h * 0x9E3779B97F4A7C15ull;
	}
	const char* look(const char* name, std::uint64_t h, std::size_t& at) const
	{
		const std::uint64_t mark = h >> 48;
		for (at = (h >> 20) & (kSlots - 1);; at = (at + 1) & (kSlots - 1)) {
			const std::uint64_t v = slots[at].load(std::memory_order_acquire);
			if (v == 0) return nullptr;
			if (v >> 48 != mark) continue;
			const char* known = reinterpret_cast<const char*>(v & 0xFFFFFFFFFFFFull);
			if (std::strcmp(known, name) == 0) return known;
		}
	}
	const char* get(const char* name)
	{
		const auto place = reinterpret_cast<std::uintptr_t>(name);
		auto& near_by = by_place[((place >> 14) ^ place) * 0x9E3779B97F4A7C15ull >> 50];
		if (const char* k = near_by.load(std::memory_order_acquire); k != nullptr && std::strcmp(k, name) == 0) return k;
		std::size_t n = 0, at = 0; const std::uint64_t h = hash(name, n);
		const char* k = look(name, h, at);
		if (k == nullptr) {
			std::lock_guard l(m);
			k = look(name, h, at);
			if (k == nullptr) {
				if (used >= kFull) return nullptr; // (then libobjc keeps the further ones itself)
				if (left < n + 1) {
					const std::size_t room = (std::max)(std::size_t{1} << 20, n + 1);
					arena = static_cast<char*>(VirtualAlloc(nullptr, room, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE)); left = arena ? room : 0;
					if (!arena) return nullptr;
				}
				std::memcpy(arena, name, n + 1); k = arena; arena += n + 1; left -= n + 1; ++used;
				slots[at].store(reinterpret_cast<std::uint64_t>(k) | (h >> 48 << 48), std::memory_order_release);
			}
		}
		near_by.store(k, std::memory_order_release);
		return k;
	}
};
LB_SYSV inline const char* ObjcSelector(const char* name)
{
	static SelectorTable* const table = std::getenv("LB_NO_SELECTOR_TABLE") ? nullptr : new SelectorTable;
	return table && table->slots && table->by_place && name ? table->get(name) : nullptr;
}
LB_SYSV inline std::uint32_t ActivePlatform() { return 1; /* PLATFORM_MACOS */ }
LB_SYSV inline bool ProgramSdkAtLeast(std::uint64_t) { return true; }

LB_SYSV inline const void* HeaderContainingAddress(const void* address)
{
	const auto images = Images();
	const auto* image = ImageContaining(images, address);
	return image ? image->header : nullptr;
}

LB_SYSV inline const char* PathContainingAddress(const void* address)
{
	const auto images = Images();
	const auto* image = ImageContaining(images, address);
	return image ? image->path : nullptr;
}

// ------------------------------------------------------------ libmacho
LB_SYSV inline std::uint8_t* GetSegmentData(const void* mh, const char* segname, unsigned long* size)
{
	const auto view = View(mh);
	std::uint8_t* result = nullptr;
	if (size) *size = 0;
	if (!view.valid || segname == nullptr) return nullptr;
	ForEachCommand(view.header, [&](std::uint32_t cmd, const std::uint8_t* p) {
		if (cmd != 0x19) return true;
		Segment64 seg; std::memcpy(&seg, p, sizeof(seg));
		if (std::strncmp(seg.segname, segname, 16) != 0) return true;
		result = reinterpret_cast<std::uint8_t*>(view.Slid(seg.vmaddr));
		if (size) *size = static_cast<unsigned long>(seg.vmsize);
		return false;
	});
	return result;
}

// Apple semantics: returns the UNSLID section address; callers add the slide.
LB_SYSV inline char* GetSectDataFromHeader64(const void* mh, const char* segname,
	const char* sectname, std::uint64_t* size)
{
	if (size) *size = 0;
	const auto view = View(mh);
	if (!view.valid || segname == nullptr || sectname == nullptr) return nullptr;
	const char* segments[] = {segname, nullptr};
	std::uintptr_t address = 0; std::uint64_t length = 0, unslid = 0;
	if (!FindSection(view, segments, sectname, address, length, &unslid)) return nullptr;
	if (size) *size = length;
	return reinterpret_cast<char*>(unslid);
}


// ------------------------------------------------------------ libc / libmalloc
// The host heap is the Windows process heap (HeapAlloc, 16-byte alignment).
// Larger alignments (objc4 allocates 4 KiB-aligned autorelease pages with
// posix_memalign and frees them with free()) are over-allocated and recorded
// so that free()/malloc_size() recognise them.
// Live guest heap blocks (guest-objc mode). objc4 uses malloc_size() to ask
// "is this a heap block?" for pointers that may be static image data; probing
// such pointers with HeapValidate/HeapSize can trip Windows' heap corruption
// fail-fast. Only blocks recorded here are ever passed to HeapSize.
inline HeapBlocks& LiveBlocks() { static HeapBlocks blocks; return blocks; }
inline void TrackAlloc(const void* p)
{
	if (p && Enabled()) LiveBlocks().insert(p);
}
inline bool TrackFree(const void* p) // whether it was a plain block
{
	return p && Enabled() && LiveBlocks().erase(p);
}
inline bool IsTracked(const void* p)
{
	return LiveBlocks().contains(p);
}

inline void* LargeAlloc(std::size_t size);
constexpr std::size_t kLargeBlock = 128 * 1024;
// R540: a block of the usual alignment: small ones from lb_small_blocks.hpp, the others from the process heap (R559: large ones see LargeAlloc).
inline void* PlainAlloc(std::size_t size, bool zero = false)
{
	if (size == 0) size = 1;
	if (size <= lb_small::kLargest)
		if (void* p = lb_small::allocate(size)) { if (zero) std::memset(p, 0, size); return p; }
	if (size >= kLargeBlock) if (void* p = LargeAlloc(size)) return p; // (always zero, as from the heap)
	void* p = HeapAlloc(GetProcessHeap(), zero ? HEAP_ZERO_MEMORY : 0, size);
	TrackAlloc(p);
	return p;
}

inline void DumpGuestStack(const std::uint64_t* sp, std::size_t words, std::uintptr_t pc);
inline void Free(void* p);
// realloc() of a small block; null: no memory, and the block stays.
inline void* SmallRealloc(void* p, std::size_t size)
{
	const std::size_t had = lb_small::sizeOf(p);
	if (had == 0) { Free(p); return nullptr; } // no block (Free reports it)
	if (size <= had && (had <= 64 || size > had / 2)) return p;
	void* moved = PlainAlloc(size);
	if (moved == nullptr) return nullptr;
	std::memcpy(moved, p, (std::min)(size, had));
	Free(p);
	return moved;
}

struct AlignedBlock { void* base; std::size_t size; std::size_t room = 0; }; // (room: of a large block, base is its start)
inline std::mutex& AlignedMutex() { static std::mutex m; return m; }
inline std::unordered_map<void*, AlignedBlock>& AlignedBlocks() { static std::unordered_map<void*, AlignedBlock> m; return m; }
inline AlignedBlockIndex& AlignedIndex() { static AlignedBlockIndex index; return index; }

inline void* AlignedAlloc(std::size_t alignment, std::size_t size)
{
	if (size == 0) size = 1;
	if (alignment <= 16) return PlainAlloc(size);
	if ((alignment & (alignment - 1)) != 0) return nullptr;
	if (size > SIZE_MAX - alignment) return nullptr;
	void* base = HeapAlloc(GetProcessHeap(), 0, size + alignment);
	if (base == nullptr) return nullptr;
	auto aligned = (reinterpret_cast<std::uintptr_t>(base) + alignment - 1) & ~(alignment - 1);
	void* result = reinterpret_cast<void*>(aligned);
	std::lock_guard lock(AlignedMutex());
	AlignedBlocks()[result] = {base, size};
	AlignedIndex().insert(result);
	return result;
}

// R559: large blocks. A freed one waits for the next of about its size; what is not used for some seconds goes back to Windows. A new one is zero, as
// fresh memory is: programs (Logic's, too) read bitmaps and tables they never cleared, and Darwin serves large blocks from zero pages.
struct LargeBlocks {
	enum State { Used, Cleaning, Clean }; // (Used: as its last owner left it)
	struct Spare { void* p; std::size_t room; std::uint64_t since; State state; };
	static constexpr std::size_t kKept = std::size_t{160} << 20, kEach = std::size_t{48} << 20;
	std::mutex m; std::condition_variable cleaned; std::vector<Spare> spare; std::vector<void*> gone; std::size_t kept = 0;
	PTP_WORK work = std::getenv("LB_NO_CLEAN_AHEAD") ? nullptr : CreateThreadpoolWork([](PTP_CALLBACK_INSTANCE, void* self, PTP_WORK) { static_cast<LargeBlocks*>(self)->clean(); }, this, nullptr);
	void drop(std::size_t i) { kept -= spare[i].room; spare[i] = spare.back(); spare.pop_back(); }
	bool find(std::size_t size, Spare& found)
	{
		std::unique_lock l(m);
		for (;;) {
			std::size_t best = spare.size();
			for (std::size_t i = 0; i < spare.size(); ++i) {
				const Spare& s = spare[i];
				if (s.room < size || s.room - size > size / 2 + 65536) continue;
				// A clean one, else one this thread clears, else the one being cleared; the smallest of them.
				const auto rank = [](const Spare& x) { return x.state == Clean ? 0 : x.state == Used ? 1 : 2; };
				if (best == spare.size() || rank(s) < rank(spare[best]) || (rank(s) == rank(spare[best]) && s.room <= spare[best].room)) best = i;
			}
			if (best == spare.size()) return false;
			if (spare[best].state == Cleaning) { cleaned.wait(l); continue; }
			found = spare[best]; drop(best);
			return true;
		}
	}
	void* take(std::size_t size, std::size_t& room)
	{
		Spare s{};
		if (size <= kEach && find(size, s)) { room = s.room; if (s.state != Clean) std::memset(s.p, 0, size); return s.p; }
		if (size > SIZE_MAX / 2) return nullptr;
		room = (size + size / 16 + 65535) & ~std::size_t{65535};
		return VirtualAlloc(nullptr, room, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
	}
	void clean()
	{
		for (;;) {
			void* p = nullptr; std::size_t room = 0; std::vector<void*> old;
			{
				std::lock_guard l(m);
				old.swap(gone);
				if (old.empty()) {
					for (auto& s : spare) if (s.state == Used) { s.state = Cleaning; p = s.p; room = s.room; break; }
					if (p == nullptr) return;
				}
			}
			for (void* o : old) VirtualFree(o, 0, MEM_RELEASE);
			if (p == nullptr) continue;
			std::memset(p, 0, room);
			{ std::lock_guard l(m); for (auto& s : spare) if (s.p == p) { s.state = Clean; break; } }
			cleaned.notify_all();
		}
	}
	void give(void* p, std::size_t room)
	{
		std::vector<void*> old; const std::uint64_t now = GetTickCount64();
		{
			std::lock_guard l(m);
			if (room > kEach) old.push_back(p); else { spare.push_back({p, room, now, Used}); kept += room; }
			for (std::size_t i = 0; i < spare.size();)
				if (spare[i].state != Cleaning && now - spare[i].since > 4000) { old.push_back(spare[i].p); drop(i); } else ++i;
			while (kept > kKept) { // (the one that waits longest)
				std::size_t first = spare.size();
				for (std::size_t i = 0; i < spare.size(); ++i) if (spare[i].state != Cleaning && (first == spare.size() || spare[i].since < spare[first].since)) first = i;
				if (first == spare.size()) break;
				old.push_back(spare[first].p); drop(first);
			}
			if (work) { gone.insert(gone.end(), old.begin(), old.end()); old.clear(); }
		}
		if (work) SubmitThreadpoolWork(work);
		for (void* o : old) VirtualFree(o, 0, MEM_RELEASE);
	}
};
inline LargeBlocks& Larges() { static LargeBlocks* l = new LargeBlocks; return *l; }
inline void* LargeAlloc(std::size_t size)
{
	static const bool off = std::getenv("LB_NO_LARGE_BLOCKS") != nullptr;
	if (off) return nullptr;
	std::size_t room = 0; void* p = Larges().take(size, room);
	if (p == nullptr) return nullptr;
	std::lock_guard lock(AlignedMutex());
	AlignedBlocks()[p] = {p, size, room};
	AlignedIndex().insert(p);
	return p;
}
// Called by the host free(): true if the pointer was an aligned block.
inline bool FreeAligned(void* p)
{
	if (p == nullptr || !AlignedIndex().mayContain(p)) return false;
	void* base = nullptr; std::size_t room = 0;
	{
		std::lock_guard lock(AlignedMutex());
		auto it = AlignedBlocks().find(p);
		if (it == AlignedBlocks().end()) return false;
		base = it->second.base; room = it->second.room;
		AlignedBlocks().erase(it);
		AlignedIndex().erase(p);
	}
	if (room) Larges().give(base, room); else HeapFree(GetProcessHeap(), 0, base);
	return true;
}

// realloc() of an over-aligned block: copy into a plain heap block.
inline bool ReallocAligned(void* p, std::size_t size, void*& result)
{
	if (p == nullptr || !AlignedIndex().mayContain(p)) return false;
	AlignedBlock block{};
	{
		std::lock_guard lock(AlignedMutex());
		auto it = AlignedBlocks().find(p);
		if (it == AlignedBlocks().end()) return false;
		block = it->second;
		if (block.room >= size && size >= block.room / 2 && size >= kLargeBlock) { // (a large block with room for it)
			if (size > block.size) std::memset(static_cast<char*>(p) + block.size, 0, size - block.size);
			it->second.size = size; result = p; return true;
		}
	}
	result = PlainAlloc(size);
	if (result == nullptr) return true; // original stays valid, like realloc
	std::memcpy(result, p, (std::min)(size, block.size));
	FreeAligned(p);
	return true;
}

// free(): a small block, a block of the process heap (one look tells), or an over-aligned one.
inline void Free(void* p)
{
	if (p == nullptr) return;
	if (lb_small::owns(p)) {
		if (lb_small::release(p)) return;
		static std::atomic<int> reports{0};
		if (reports.fetch_add(1) < 8) { std::fprintf(stderr, "LB_FREE %p is no block in use (freed twice?)\n", p); std::uint64_t here = 0; DumpGuestStack(&here, 4096, 0); std::fflush(stderr); }
		return;
	}
	if (TrackFree(p) || !FreeAligned(p)) HeapFree(GetProcessHeap(), 0, p);
}

LB_SYSV inline std::size_t MallocSize(const void* p)
{
	if (p == nullptr) return 0;
	if (lb_small::owns(p)) return lb_small::sizeOf(p);
	if (AlignedIndex().mayContain(p)) {
		std::lock_guard lock(AlignedMutex());
		auto it = AlignedBlocks().find(const_cast<void*>(p));
		if (it != AlignedBlocks().end()) return it->second.size;
	}
	if (!IsTracked(p)) return 0;
	const SIZE_T size = HeapSize(GetProcessHeap(), 0, p);
	return size == static_cast<SIZE_T>(-1) ? 0 : size;
}

// Darwin C11 aligned_alloc shares ownership with free/realloc/malloc_size.
// Unlike posix_memalign it requires an integral number of aligned units.
LB_SYSV inline void* C11AlignedAlloc(std::size_t alignment, std::size_t size)
{
	if (alignment < sizeof(void*) || (alignment & (alignment - 1)) != 0 ||
		(size & (alignment - 1)) != 0) {
		*darling_windows_errno() = 22; // EINVAL
		return nullptr;
	}
	void* p = AlignedAlloc(alignment, size);
	if (p == nullptr) *darling_windows_errno() = 12; // ENOMEM
	return p;
}

LB_SYSV inline int PosixMemalign(void** out, std::size_t alignment, std::size_t size)
{
	if (out == nullptr || alignment < sizeof(void*) || (alignment & (alignment - 1)) != 0) return 22; // EINVAL
	void* p = AlignedAlloc(alignment, size);
	if (p == nullptr) return 12; // ENOMEM
	*out = p;
	return 0;
}

LB_SYSV inline void* ZoneMemalign(void*, std::size_t alignment, std::size_t size) { return AlignedAlloc(alignment, size); }

LB_SYSV inline void* Reallocf(void* p, std::size_t size)
{
	if (p != nullptr && AlignedIndex().mayContain(p)) {
		AlignedBlock block{};
		bool aligned = false;
		{
			std::lock_guard lock(AlignedMutex());
			auto it = AlignedBlocks().find(p);
			if (it != AlignedBlocks().end()) { block = it->second; aligned = true; }
			if (aligned && block.room >= size && size >= block.room / 2 && size >= kLargeBlock) {
				if (size > block.size) std::memset(static_cast<char*>(p) + block.size, 0, size - block.size);
				it->second.size = size; return p;
			}
		}
		if (aligned) {
			void* q = PlainAlloc(size);
			if (q != nullptr) std::memcpy(q, p, (std::min)(size, block.size));
			FreeAligned(p);
			return q;
		}
	}
	if (p == nullptr) return PlainAlloc(size);
	// Size zero gives a new minimum-sized block and frees the old one (Darwin realloc(3)), never NULL.
	if (size == 0) size = 1;
	if (lb_small::owns(p)) { void* moved = SmallRealloc(p, size); if (moved == nullptr) Free(p); return moved; }
	TrackFree(p);
	void* q = HeapReAlloc(GetProcessHeap(), 0, p, size);
	if (q == nullptr) HeapFree(GetProcessHeap(), 0, p); // reallocf frees on failure
	TrackAlloc(q);
	return q;
}

// malloc_zone_t (only the leading members are ever touched by objc4).
LB_SYSV inline std::size_t ZoneSize(void*, const void* p) { return MallocSize(p); }
LB_SYSV inline void* ZoneMalloc(void*, std::size_t n) { return PlainAlloc(n); }
LB_SYSV inline void* ZoneCalloc(void*, std::size_t c, std::size_t n) { return PlainAlloc(c * n, true); }
LB_SYSV inline void* ZoneValloc(void*, std::size_t n) { return AlignedAlloc(4096, n); }
LB_SYSV inline void ZoneFree(void*, void* p) { Free(p); }
LB_SYSV inline void* ZoneRealloc(void*, void* p, std::size_t n) { return Reallocf(p, n); }
struct MallocZone { void* reserved1; void* reserved2; void* size; void* malloc; void* calloc; void* valloc;
	void* free; void* realloc; void* destroy; const char* zone_name; void* rest[16]; };
LB_SYSV inline MallocZone* DefaultZone()
{
	static MallocZone zone{nullptr, nullptr, reinterpret_cast<void*>(&ZoneSize), reinterpret_cast<void*>(&ZoneMalloc),
		reinterpret_cast<void*>(&ZoneCalloc), reinterpret_cast<void*>(&ZoneValloc), reinterpret_cast<void*>(&ZoneFree),
		reinterpret_cast<void*>(&ZoneRealloc), nullptr, "DefaultMallocZone", {}};
	return &zone;
}

// Darwin _RuneLocale (x86-64 layout) for the C locale, used by <ctype.h> macros.
struct RuneRange { int count; void* ranges; };
struct RuneLocale {
	char magic[8]; char encoding[32]; void* sgetrune; void* sputrune; std::int32_t invalid_rune;
	std::uint32_t runetype[256]; std::int32_t maplower[256]; std::int32_t mapupper[256];
	RuneRange runetype_ext, maplower_ext, mapupper_ext; void* variable; int variable_len;
	int ncharclasses; void* charclasses;
};
inline RuneLocale* DefaultRuneLocale()
{
	static RuneLocale locale = [] {
		RuneLocale l{};
		std::memcpy(l.magic, "RuneMagA", 8);
		std::memcpy(l.encoding, "NONE", 5);
		l.invalid_rune = 0xfffd;
		constexpr std::uint32_t A = 0x100, C = 0x200, D = 0x400, G = 0x800, L = 0x1000, P = 0x2000,
			S = 0x4000, U = 0x8000, X = 0x10000, B = 0x20000, R = 0x40000, SW1 = 0x40000000;
		for (int c = 0; c < 256; ++c) {
			std::uint32_t t = 0;
			if (c < 0x80) {
				if (c < 0x20 || c == 0x7f) t |= C;
				if (c == ' ' || (c >= '\t' && c <= '\r')) t |= S;
				if (c == ' ' || c == '\t') t |= B;
				if (c >= 0x20 && c < 0x7f) t |= R | SW1;
				if (c > 0x20 && c < 0x7f) t |= G;
				if (c >= '0' && c <= '9') t |= D | X | static_cast<std::uint32_t>(c - '0');
				if (c >= 'A' && c <= 'Z') t |= U | A;
				if (c >= 'a' && c <= 'z') t |= L | A;
				if ((c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f')) t |= X | static_cast<std::uint32_t>(10 + ((c | 0x20) - 'a'));
				if ((t & G) && !(t & (A | D))) t |= P;
			}
			l.runetype[c] = t;
			l.maplower[c] = (c >= 'A' && c <= 'Z') ? c + 32 : c;
			l.mapupper[c] = (c >= 'a' && c <= 'z') ? c - 32 : c;
		}
		return l;
	}();
	return &locale;
}

// libclosure flags (Block_private.h)
LB_SYSV inline bool BlockHasSignature(void* block)
{
	if (block == nullptr) return false;
	int flags = 0; std::memcpy(&flags, static_cast<char*>(block) + 8, 4);
	return (flags & (1 << 30)) != 0;
}
LB_SYSV inline bool BlockUseStret(void* block)
{
	if (block == nullptr) return false;
	int flags = 0; std::memcpy(&flags, static_cast<char*>(block) + 8, 4);
	const int required = (1 << 30) | (1 << 29);
	return (flags & required) == required;
}

LB_SYSV inline const void* NSGetMachExecuteHeader() { return ProgImageHeader(); }

inline const char** Progname()
{
	static const char* name = "LogicBridge";
	static std::string storage;
	if (storage.empty() && darling_windows_dyld_image_count() > 0) {
		const char* path = darling_windows_dyld_get_image_name(0);
		if (path != nullptr) {
			storage = path;
			const auto slash = storage.find_last_of("/\\");
			if (slash != std::string::npos) storage.erase(0, slash + 1);
			name = storage.c_str();
		}
	}
	return &name;
}

// (the host's own function, with the Windows calling convention: darling_windows_host_symbol() gives the plain address)
extern "C" void darling_windows_arc4random_buf(void* buffer, std::size_t bytes);
LB_SYSV inline std::uint32_t Arc4randomUniform(std::uint32_t bound)
{
	if (bound < 2) return 0;
	const std::uint32_t minimum = (0u - bound) % bound; // reject values below this
	for (;;) {
		std::uint32_t r = 0;
		::darling_windows_arc4random_buf(&r, sizeof(r));
		if (r >= minimum) return r % bound;
	}
}

// The guest uses a different unwind format. Its direct call site is
// available at this ABI boundary even when deeper frames cannot be unwound.
// Foundation omits that first entry in +[NSThread callStackReturnAddresses].
LB_SYSV __attribute__((noinline)) inline int Backtrace(void** frames, int capacity)
{
    if (!frames || capacity <= 0) return 0;
    frames[0] = __builtin_return_address(0);
    return 1;
}
LB_SYSV inline char** BacktraceSymbols(void* const* frames, int count)
{
	if (count < 0) return nullptr;
	const std::size_t table = sizeof(char*) * static_cast<std::size_t>(count);
	char* block = static_cast<char*>(HeapAlloc(GetProcessHeap(), 0, table + 32u * count + 1));
	if (block == nullptr) return nullptr;
	char** names = reinterpret_cast<char**>(block);
	char* text = block + table;
	for (int i = 0; i < count; ++i) {
		names[i] = text;
		text += std::snprintf(text, 32, "%-4d %p", i, frames ? frames[i] : nullptr) + 1;
	}
	return names;
}
LB_SYSV inline void BacktraceSymbolsFd(void* const*, int, int) {}

LB_SYSV inline int Fileno(FILE* stream) { return stream ? _fileno(stream) : -1; }
LB_SYSV inline int Putchar(int c) { return std::fputc(c, stdout); }
LB_SYSV inline int Strncmp(const char* a, const char* b, std::size_t n) { return std::strncmp(a, b, n); }
LB_SYSV inline unsigned long long Strtoull(const char* s, char** end, int base) { return std::strtoull(s, end, base); }

LB_SYSV inline int Issetugid() { return 0; }

LB_SYSV inline const char* MachErrorString(int kr)
{
	switch (kr) {
	case 0: return "(os/kern) successful";
	case 1: return "(os/kern) invalid address";
	case 2: return "(os/kern) protection failure";
	case 3: return "(os/kern) no space available";
	case 4: return "(os/kern) invalid argument";
	case 5: return "(os/kern) failure";
	default: return "(os/kern) unknown error code";
	}
}

// vm_allocate(task, &address, size, flags): VM_FLAGS_ANYWHERE = 1.
LB_SYSV inline int VmAllocate(std::uint32_t, std::uintptr_t* address, std::size_t size, int flags)
{
	if (address == nullptr || size == 0) return 4;
	void* hint = (flags & 1) ? nullptr : reinterpret_cast<void*>(*address);
	void* p = VirtualAlloc(hint, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	if (p == nullptr) return 3;
	*address = reinterpret_cast<std::uintptr_t>(p);
	return 0;
}

typedef LB_SYSV std::uint32_t TaskSelfFn();
inline std::uint32_t* MachTaskSelfVariable()
{
	static std::uint32_t port = 0;
	if (port == 0) {
		auto* fn = reinterpret_cast<TaskSelfFn*>(darling_windows_host_symbol("_mach_task_self"));
		port = fn ? fn() : 0x103;
	}
	return &port;
}

// ------------------------------------------------------------ misc
LB_SYSV inline bool VariantFalse(const char*) { return false; }

LB_SYSV inline int FaultWithPayload(std::uint32_t ns, std::uint64_t code, void*, std::uint32_t,
	const char* message, std::uint64_t)
{
	std::fprintf(stderr, "LB_OS_FAULT namespace=%u code=%llu %s\n", ns,
		static_cast<unsigned long long>(code), message ? message : "");
	std::fflush(stderr);
	return 0;
}

[[noreturn]] LB_SYSV inline void AbortWithReason(std::uint32_t ns, std::uint64_t code,
	const char* message, std::uint64_t)
{
	std::fprintf(stderr, "LB_ABORT_WITH_REASON namespace=%u code=%llu %s\n", ns,
		static_cast<unsigned long long>(code), message ? message : "");
	std::fflush(stderr);
	TerminateProcess(GetCurrentProcess(), 134);
	std::abort();
}

// vm_remap(target, &address, size, mask, flags, source_task, source, copy, ...)
// objc4 only uses it to place a copy of its block-trampoline text pages at a
// fixed address right after their data pages (VM_FLAGS_FIXED|VM_FLAGS_OVERWRITE,
// copy=TRUE). Implemented exactly for that: copy, then make it executable.
LB_SYSV inline int VmRemap(std::uint32_t, std::uintptr_t* address, std::size_t size,
	std::uintptr_t, int flags, std::uint32_t, std::uintptr_t source, int copy,
	int* current_protection, int* max_protection, unsigned)
{
	constexpr int kFixed = 0x0000, kAnywhere = 0x0001, kOverwrite = 0x4000;
	if (address == nullptr || *address == 0 || (flags & kAnywhere) != 0 ||
		(flags & kOverwrite) == 0 || !copy || size == 0) {
		std::fprintf(stderr, "LB_VM_REMAP_UNSUPPORTED flags=0x%x copy=%d\n", flags, copy);
		std::fflush(stderr);
		return 1; // KERN_INVALID_ADDRESS
	}
	(void)kFixed;
	void* target = reinterpret_cast<void*>(*address);
	MEMORY_BASIC_INFORMATION info{};
	if (VirtualQuery(target, &info, sizeof(info)) == 0 || info.State != MEM_COMMIT) {
		if (VirtualAlloc(target, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE) == nullptr)
			return 3; // KERN_NO_SPACE
	}
	DWORD old = 0;
	if (!VirtualProtect(target, size, PAGE_READWRITE, &old)) return 2; // KERN_PROTECTION_FAILURE
	std::memcpy(target, reinterpret_cast<const void*>(source), size);
	if (!VirtualProtect(target, size, PAGE_EXECUTE_READ, &old)) return 2;
	FlushInstructionCache(GetCurrentProcess(), target, size);
	if (current_protection) *current_protection = 5; // VM_PROT_READ|VM_PROT_EXECUTE
	if (max_protection) *max_protection = 7;
	return 0;
}

// Crash diagnostics: guest return addresses on the faulting stack, as
// image+vmoffset (for disassembly with the Mach-O file).
// Install name from the image's own LC_ID_DYLIB (main executable: nullptr).
inline const char* HeaderIdName(const void* header)
{
	const char* result = nullptr;
	ForEachCommand(static_cast<const std::uint8_t*>(header), [&](std::uint32_t cmd, const std::uint8_t* p) {
		if (cmd == 0xD) { std::uint32_t off; std::memcpy(&off, p + 8, 4); result = reinterpret_cast<const char*>(p + off); return false; }
		return true;
	});
	return result;
}

// Another thread's stack (LB_HANG_DUMP): the dumping thread sets the upper bound of that stack here.
inline thread_local std::uintptr_t g_dump_stack_high = 0;
inline bool Peek(std::uint64_t at, void* to, std::size_t n) { SIZE_T got = 0; return at > 0xFFFF && ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<const void*>(at), to, n, &got) && got == n; }
// The class of an object, "" if the word is none: isa, then the name in the class' read-only data (Swift classes have the same head).
inline std::string ClassNameAt(std::uint64_t object)
{
	std::uint64_t isa = 0, bits = 0, ro = 0, name = 0; std::uint32_t flags = 0; char text[96]{};
	if ((object & 7) || !Peek(object, &isa, 8)) return {};
	for (const std::uint64_t cls : {isa, isa & 0x7FFFFFFFFFF8ull}) {
		if ((cls & 7) || !Peek(cls + 32, &bits, 8)) continue;
		ro = bits & 0x7FFFFFFFFFF8ull;
		for (int step = 0; step < 3; ++step) { // (class_rw_t, its extension or the class_ro_t itself)
			if (Peek(ro + 24, &name, 8) && Peek(name, text, sizeof(text) - 1) && text[0] > 32) {
				std::size_t n = 0; while (n < sizeof(text) && text[n] > 32 && text[n] < 127) ++n;
				if (n > 2 && text[n] == 0) return text;
			}
			if (!Peek(ro, &flags, 4) || !Peek(ro + 8, &ro, 8)) break;
			ro &= ~7ull; if (step == 1) break;
		}
	}
	return {};
}
// (Its own function: DumpGuestStack is also in objects of the parent that are linked as they are, and the linker takes theirs.)
struct FaultRange { std::uintptr_t begin, end; std::uint64_t text_vm; const char* path; };
inline std::vector<FaultRange> FaultRanges()
{
	std::vector<FaultRange> ranges;
	for (const auto& image : Images()) {
		const auto view = View(image.header); if (!view.valid) continue;
		const auto base = reinterpret_cast<std::uintptr_t>(image.header); const char* id = HeaderIdName(image.header);
		ranges.push_back({base, base + (view.text_size != 0 ? view.text_size : view.end_vm - view.text_vm), view.text_vm, id ? id : "<main>"});
	}
	return ranges;
}
inline void DumpFault(const CONTEXT& c, const std::vector<FaultRange>& ranges)
{
	const auto where = [&](std::uint64_t v) {
		for (const auto& r : ranges) if (v >= r.begin && v < r.end) {
			const char* name = r.path; if (const char* slash = std::strrchr(name, '/')) name = slash + 1;
			char t[256]; std::snprintf(t, sizeof t, "%s+0x%llX", name, static_cast<unsigned long long>(v - r.begin + r.text_vm)); return std::string(t);
		}
		return ClassNameAt(v);
	};
	const auto words = [&](const char* label, std::uint64_t at, int n) {
		std::string line = label; char t[64]; std::snprintf(t, sizeof t, " %llx:", static_cast<unsigned long long>(at)); line += t; std::uint64_t v = 0; bool any = false;
		for (int i = 0; i < n && Peek(at + 8 * i, &v, 8); ++i) { any = true; const auto s = where(v); std::snprintf(t, sizeof t, " %llx", static_cast<unsigned long long>(v)); line += t; if (!s.empty()) line += "(" + s + ")"; }
		line += "\n"; DWORD written = 0; if (any) WriteFile(GetStdHandle(STD_ERROR_HANDLE), line.data(), static_cast<DWORD>(line.size()), &written, nullptr);
	};
	const struct { const char* n; std::uint64_t v; } regs[] = {{"rax", c.Rax}, {"rbx", c.Rbx}, {"rcx", c.Rcx}, {"rdx", c.Rdx}, {"rsi", c.Rsi}, {"rdi", c.Rdi}, {"r8", c.R8}, {"r9", c.R9}, {"r12", c.R12}, {"r13", c.R13}, {"r15", c.R15}};
	for (const auto& r : regs) { char t[32]; std::snprintf(t, sizeof t, "LB_FAULT_REG %s", r.n); if (r.v > 0xFFFF) words(t, r.v, 6); }
	// An async function keeps its context in r14: {the caller's context, where the caller goes on, …}. Contexts lie in the heap of the task.
	std::uint64_t at = c.R14, up = 0, go = 0;
	for (int i = 0; i < 24 && at && !(at & 15) && Peek(at, &up, 8) && Peek(at + 8, &go, 8); ++i) {
		const auto s = where(go); if (go && s.empty()) break; // (r14 was no context)
		char t[32]; std::snprintf(t, sizeof t, "LB_ASYNC_FRAME[%d]", i); words(t, at, 20); if (up == at) break; at = up & ~1ull;
	}
}
// R579: a read behind a heap block that is in use, where Windows has not committed the heap's next page yet; Darwin's zones are mapped as a whole.
inline bool ReadBehindBlock(const EXCEPTION_RECORD& r)
{
	static_assert(kLargeBlock == 128 * 1024); constexpr std::uintptr_t reach = 16 * 1024, page = 4096;
	if (r.ExceptionCode != EXCEPTION_ACCESS_VIOLATION || r.NumberParameters < 2 || r.ExceptionInformation[0] != 0) return false;
	const std::uintptr_t at = r.ExceptionInformation[1] & ~(page - 1); if (at < 0x1000000 || at >> 47) return false;
	static const bool off = std::getenv("LB_NO_READ_BEHIND") != nullptr; if (off) return false;
	MEMORY_BASIC_INFORMATION here{};
	if (!VirtualQuery(reinterpret_cast<void*>(at), &here, sizeof here)) return false;
	if (std::getenv("LB_TRACE_READ_BEHIND")) { char t[200]; const int k = std::snprintf(t, sizeof t, "LB_READ_BEHIND? %llx state=%lx protect=%lx type=%lx base=%p allocation=%p size=%zx\n", static_cast<unsigned long long>(r.ExceptionInformation[1]), here.State, here.Protect, here.Type, here.BaseAddress, here.AllocationBase, here.RegionSize); DWORD w = 0; WriteFile(GetStdHandle(STD_ERROR_HANDLE), t, static_cast<DWORD>(k), &w, nullptr); }
	if (here.State == MEM_COMMIT && here.Protect != PAGE_NOACCESS) return (here.Protect & (PAGE_READONLY | PAGE_READWRITE)) != 0 && (here.Protect & PAGE_GUARD) == 0; // (another thread was first)
	bool behind = lb_small::owns(reinterpret_cast<void*>(at)) && lb_small::owns(reinterpret_cast<void*>(at - reach)); // (its spans are in use from the front)
	for (std::uintptr_t b = at - 16; !behind && b >= at - reach - kLargeBlock; b -= 16) if (IsTracked(reinterpret_cast<void*>(b))) { // the nearest block's memory has to reach near here
		MEMORY_BASIC_INFORMATION block{}; if (!VirtualQuery(reinterpret_cast<void*>(b), &block, sizeof block) || block.State != MEM_COMMIT) break;
		behind = reinterpret_cast<std::uintptr_t>(block.BaseAddress) + block.RegionSize >= at - reach; break;
	}
	if (!behind) return false;
	DWORD was = 0; if (here.State == MEM_COMMIT) { if (!VirtualProtect(reinterpret_cast<void*>(at), page, PAGE_READONLY, &was)) return false; } // (the page Windows puts behind a part of its heap)
	else if (here.State == MEM_RESERVE) { if (!VirtualAlloc(reinterpret_cast<void*>(at), page, MEM_COMMIT, PAGE_READONLY)) return false; }
	else if (!VirtualAlloc(reinterpret_cast<void*>(at & ~std::uintptr_t{0xFFFF}), 0x10000, MEM_RESERVE | MEM_COMMIT, PAGE_READONLY)) { // (the rest of 64 KB behind the heap's own end belongs to nobody and cannot be had)
		const char t[] = "LB_READ_BEHIND the heap's end\n"; DWORD w = 0; WriteFile(GetStdHandle(STD_ERROR_HANDLE), t, sizeof t - 1, &w, nullptr); return false;
	}
	static std::atomic<int> told{0}; const int n = told.fetch_add(1);
	if (n < 4) { char t[96]; const int k = std::snprintf(t, sizeof t, "LB_READ_BEHIND a heap block at %llx\n", static_cast<unsigned long long>(r.ExceptionInformation[1])); DWORD w = 0; WriteFile(GetStdHandle(STD_ERROR_HANDLE), t, static_cast<DWORD>(k), &w, nullptr); }
	return true;
}
// Before the runner's handler writes its report and ends the program. (Only code of the guest; at most four reports.)
inline LONG CALLBACK SeeFault(EXCEPTION_POINTERS* e)
{
	static std::atomic<int> left{4}; static thread_local bool inside = false; const auto code = e->ExceptionRecord->ExceptionCode;
	if (ReadBehindBlock(*e->ExceptionRecord)) return EXCEPTION_CONTINUE_EXECUTION;
	if ((code != EXCEPTION_ACCESS_VIOLATION && code != EXCEPTION_ILLEGAL_INSTRUCTION) || inside) return EXCEPTION_CONTINUE_SEARCH;
	inside = true; const auto ranges = FaultRanges(); const std::uint64_t pc = e->ContextRecord->Rip;
	for (const auto& r : ranges) if (pc >= r.begin && pc < r.end) { if (left.fetch_sub(1) > 0) DumpFault(*e->ContextRecord, ranges); break; }
	inside = false; return EXCEPTION_CONTINUE_SEARCH;
}
inline void SeeFaults() { static PVOID const once = AddVectoredExceptionHandler(1, &SeeFault); (void)once; }
inline void DumpGuestStack(const std::uint64_t* sp, std::size_t words, std::uintptr_t pc = 0)
{
	const auto images = Images();
	struct Range { std::uintptr_t begin, end; std::uint64_t text_vm; const char* path; };
	std::vector<Range> ranges;
	for (const auto& image : images) {
		const auto view = View(image.header);
		if (!view.valid) continue;
		const auto base = reinterpret_cast<std::uintptr_t>(image.header);
		const char* id = HeaderIdName(image.header);
		// Return addresses live in __TEXT; scanning only that segment keeps data words (class and string pointers
		// in __DATA) out of the frame list.
		const auto size = view.text_size != 0 ? view.text_size : view.end_vm - view.text_vm;
		ranges.push_back({base, base + size, view.text_vm, id ? id : "<main>"});
	}
	if (pc != 0) {
		for (const auto& r : ranges)
			if (pc >= r.begin && pc < r.end) {
				const char* name = r.path; if (const char* slash = std::strrchr(name, '/')) name = slash + 1;
				std::fprintf(stderr, "LB_GUEST_PC=%s+0x%llX\n", name, static_cast<unsigned long long>(pc - r.begin + r.text_vm));
			}
	}
	int printed = 0;
	ULONG_PTR low = 0, high = 0;
	GetCurrentThreadStackLimits(&low, &high);
	if (g_dump_stack_high != 0) { low = reinterpret_cast<ULONG_PTR>(sp); high = g_dump_stack_high; }
	static const int max_frames = std::getenv("LB_GUEST_FRAMES") ? std::atoi(std::getenv("LB_GUEST_FRAMES")) : 40;
	for (std::size_t i = 0; i < words && printed < max_frames; ++i) {
		const auto address = reinterpret_cast<std::uintptr_t>(sp + i);
		if (address < low || address + sizeof(std::uint64_t) > high) break;
		const std::uint64_t value = sp[i];
		const Range* best = nullptr; // smallest containing range (ranges can overlap)
		for (const auto& r : ranges)
			if (value >= r.begin && value < r.end && (best == nullptr || r.end - r.begin < best->end - best->begin)) best = &r;
		for (const Range* rp = best; rp != nullptr; rp = nullptr) {
			const auto& r = *rp;
			{
				const char* name = r.path ? r.path : "?";
				if (const char* slash = std::strrchr(name, '/')) name = slash + 1;
				char line[512];
				const int n = std::snprintf(line, sizeof(line), "LB_GUEST_FRAME[%zu]=%s+0x%llX\n", i, name,
					static_cast<unsigned long long>(value - r.begin + r.text_vm));
				DWORD written = 0;
				if (n > 0) WriteFile(GetStdHandle(STD_ERROR_HANDLE), line, static_cast<DWORD>(n), &written, nullptr);
				++printed;
				break;
			}
		}
	}
}

// R583: the stack is used up: the calls that repeat say why, not the last function. On a thread of its own: the one that ran out has no room for it.
// Counts what looks like a return address (a call stands before it).
struct Overflow { const std::uint64_t* sp; ULONG_PTR high; DWORD thread; };
inline DWORD WINAPI ReportOverflow(void* given)
{
	const Overflow& o = *static_cast<const Overflow*>(given); const auto images = Images();
	struct Range { std::uintptr_t begin, end; std::uint64_t text_vm; const char* path; };
	std::vector<Range> ranges;
	for (const auto& image : images) {
		const auto view = View(image.header); if (!view.valid) continue;
		const auto base = reinterpret_cast<std::uintptr_t>(image.header); const char* id = HeaderIdName(image.header);
		ranges.push_back({base, base + (view.text_size != 0 ? view.text_size : view.end_vm - view.text_vm), view.text_vm, id ? id : "<main>"});
	}
	const auto called = [&](std::uint64_t value) -> const Range* {
		for (const auto& r : ranges) {
			if (value < r.begin + 8 || value >= r.end) continue;
			unsigned char c[7]; SIZE_T got = 0;
			if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<const void*>(value - 7), c, 7, &got) || got != 7) return nullptr;
			const auto indirect = [&](int at) { return c[at] == 0xFF && ((c[at + 1] >> 3) & 7) == 2; };
			return c[2] == 0xE8 || indirect(1) || indirect(4) || indirect(5) || indirect(3) || indirect(0) ? &r : nullptr;
		}
		return nullptr;
	};
	const auto say = [&](const char* what, std::size_t n, std::uint64_t value) {
		const Range* r = called(value); if (r == nullptr) return;
		const char* name = r->path; if (const char* slash = std::strrchr(name, '/')) name = slash + 1;
		std::fprintf(stderr, "%s[%zu]=%s+0x%llX\n", what, n, name, static_cast<unsigned long long>(value - r->begin + r->text_vm));
	};
	std::fprintf(stderr, "LB_OVERFLOW thread=%lu stack=%llu KB\n", static_cast<unsigned long>(o.thread), static_cast<unsigned long long>((o.high - reinterpret_cast<ULONG_PTR>(o.sp)) >> 10));
	std::vector<std::uint64_t> all; std::uint64_t last = 0;
	const std::size_t deep = (o.high - reinterpret_cast<ULONG_PTR>(o.sp)) / sizeof(std::uint64_t);
	for (std::size_t i = 0; i < deep; ++i) {
		const std::uint64_t value = o.sp[i]; if (value < 0x10000 || value == last || called(value) == nullptr) continue;
		last = value; all.push_back(value); if (all.size() <= 60) say("LB_OVERFLOW_CALL", i, value);
	}
	std::sort(all.begin(), all.end());
	std::vector<std::pair<std::size_t, std::uint64_t>> often;
	for (std::size_t i = 0, j = 0; i < all.size(); i = j) { for (j = i; j < all.size() && all[j] == all[i];) ++j; if (j - i > 8) often.emplace_back(j - i, all[i]); }
	std::sort(often.rbegin(), often.rend());
	for (std::size_t i = 0; i < often.size() && i < 40; ++i) say("LB_OVERFLOW_OFTEN", often[i].first, often[i].second);
	std::fflush(stderr); return 0;
}
inline LONG CALLBACK OnOverflow(EXCEPTION_POINTERS* e)
{
	static std::atomic<bool> told{false}; static Overflow o;
	if (e->ExceptionRecord->ExceptionCode != EXCEPTION_STACK_OVERFLOW || told.exchange(true)) return EXCEPTION_CONTINUE_SEARCH;
	ULONG_PTR low = 0, high = 0; GetCurrentThreadStackLimits(&low, &high);
	const auto sp = static_cast<ULONG_PTR>(e->ContextRecord->Rsp) & ~ULONG_PTR(7); if (sp < low || sp >= high) return EXCEPTION_CONTINUE_SEARCH;
	o = {reinterpret_cast<const std::uint64_t*>(sp), high, GetCurrentThreadId()};
	if (const HANDLE h = CreateThread(nullptr, 1 << 20, ReportOverflow, &o, 0, nullptr)) { WaitForSingleObject(h, 8000); CloseHandle(h); }
	return EXCEPTION_CONTINUE_SEARCH;
}

inline std::uintptr_t Resolve(const char* name)
{
	if (!Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n; // accept any leading-underscore spelling
	// Data symbols are resolved outside the static table: computing them may
	// call back into darling_windows_host_symbol.
	if (std::strcmp(n, "DefaultRuneLocale") == 0) return reinterpret_cast<std::uintptr_t>(DefaultRuneLocale());
	if (std::strcmp(n, "progname") == 0) return reinterpret_cast<std::uintptr_t>(Progname());
	if (std::strcmp(n, "mach_task_self_") == 0) return reinterpret_cast<std::uintptr_t>(MachTaskSelfVariable());
	struct Entry { const char* name; std::uintptr_t address; };
	static const Entry entries[] = {
		{"dyld_objc_register_callbacks", reinterpret_cast<std::uintptr_t>(&RegisterCallbacks)},
		{"dyld_lookup_section_info", reinterpret_cast<std::uintptr_t>(&LookupSectionInfo)},
		{"dyld_get_prog_image_header", reinterpret_cast<std::uintptr_t>(&ProgImageHeader)},
		{"dyld_get_image_slide", reinterpret_cast<std::uintptr_t>(&ImageSlide)},
		{"dyld_get_image_uuid", reinterpret_cast<std::uintptr_t>(&ImageUuid)},
		{"dyld_get_dlopen_image_header", reinterpret_cast<std::uintptr_t>(&DlopenImageHeader)},
		{"dyld_get_shared_cache_range", reinterpret_cast<std::uintptr_t>(&SharedCacheRange)},
		{"dyld_is_memory_immutable", reinterpret_cast<std::uintptr_t>(&IsMemoryImmutable)},
		{"dyld_shared_cache_some_image_overridden", reinterpret_cast<std::uintptr_t>(&SharedCacheImageOverridden)},
		{"dyld_for_objc_header_opt_ro", reinterpret_cast<std::uintptr_t>(&HeaderOptRo)},
		{"dyld_for_objc_header_opt_rw", reinterpret_cast<std::uintptr_t>(&HeaderOptRw)},
		{"dyld_objc_class_count", reinterpret_cast<std::uintptr_t>(&ObjcClassCount)},
		{"dyld_for_each_objc_class", reinterpret_cast<std::uintptr_t>(&ForEachObjcClass)},
		{"dyld_for_each_objc_protocol", reinterpret_cast<std::uintptr_t>(&ForEachObjcProtocol)},
		{"dyld_get_objc_selector", reinterpret_cast<std::uintptr_t>(&ObjcSelector)},
		{"dyld_get_active_platform", reinterpret_cast<std::uintptr_t>(&ActivePlatform)},
		{"dyld_program_sdk_at_least", reinterpret_cast<std::uintptr_t>(&ProgramSdkAtLeast)},
		{"dyld_image_header_containing_address", reinterpret_cast<std::uintptr_t>(&HeaderContainingAddress)},
		{"dyld_image_path_containing_address", reinterpret_cast<std::uintptr_t>(&PathContainingAddress)},
		{"getsegmentdata", reinterpret_cast<std::uintptr_t>(&GetSegmentData)},
		{"getsectdatafromheader_64", reinterpret_cast<std::uintptr_t>(&GetSectDataFromHeader64)},
		{"os_variant_allows_internal_security_policies", reinterpret_cast<std::uintptr_t>(&VariantFalse)},
		{"os_variant_has_internal_diagnostics", reinterpret_cast<std::uintptr_t>(&VariantFalse)},
		{"os_fault_with_payload", reinterpret_cast<std::uintptr_t>(&FaultWithPayload)},
		{"abort_with_reason", reinterpret_cast<std::uintptr_t>(&AbortWithReason)},
		{"vm_remap", reinterpret_cast<std::uintptr_t>(&VmRemap)},
		{"Block_has_signature", reinterpret_cast<std::uintptr_t>(&BlockHasSignature)},
		{"Block_use_stret", reinterpret_cast<std::uintptr_t>(&BlockUseStret)},
		{"NSGetMachExecuteHeader", reinterpret_cast<std::uintptr_t>(&NSGetMachExecuteHeader)},
		{"arc4random_uniform", reinterpret_cast<std::uintptr_t>(&Arc4randomUniform)},
		{"backtrace", reinterpret_cast<std::uintptr_t>(&Backtrace)},
		{"backtrace_symbols", reinterpret_cast<std::uintptr_t>(&BacktraceSymbols)},
		{"backtrace_symbols_fd", reinterpret_cast<std::uintptr_t>(&BacktraceSymbolsFd)},
		{"fileno", reinterpret_cast<std::uintptr_t>(&Fileno)},
		{"issetugid", reinterpret_cast<std::uintptr_t>(&Issetugid)},
		{"mach_error_string", reinterpret_cast<std::uintptr_t>(&MachErrorString)},
		{"malloc_default_zone", reinterpret_cast<std::uintptr_t>(&DefaultZone)},
		{"malloc_size", reinterpret_cast<std::uintptr_t>(&MallocSize)},
		{"malloc_zone_memalign", reinterpret_cast<std::uintptr_t>(&ZoneMemalign)},
		{"aligned_alloc", reinterpret_cast<std::uintptr_t>(&C11AlignedAlloc)},
		{"posix_memalign", reinterpret_cast<std::uintptr_t>(&PosixMemalign)},
		{"putchar", reinterpret_cast<std::uintptr_t>(&Putchar)},
		{"reallocf", reinterpret_cast<std::uintptr_t>(&Reallocf)},
		{"strncmp", reinterpret_cast<std::uintptr_t>(&Strncmp)},
		{"strtoull", reinterpret_cast<std::uintptr_t>(&Strtoull)},
		{"vm_allocate", reinterpret_cast<std::uintptr_t>(&VmAllocate)},
	};
	for (const auto& entry : entries)
		if (std::strcmp(n, entry.name) == 0) return entry.address;
	// Darwin symbol variants the host implements under the plain name.
	if (std::strcmp(n, "Exit") == 0) return darling_windows_host_symbol("__exit");
	return 0;
}

#undef LB_SYSV
#else
inline bool Enabled() { return false; }
inline std::uintptr_t Resolve(const char*) { return 0; }
#endif

} // namespace lb_objc4
