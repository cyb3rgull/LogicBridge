// LogicBridge: Blocks runtime (libclosure ABI) for guest mode.
//
// In guest mode (LOGICBRIDGE_GUEST_OBJC) Apple's objc4 runs as a guest and
// blocks are plain libclosure blocks. Wintosh's host implementation treats
// them as host ObjC objects and calls the compiler-generated copy/dispose
// helpers with the Windows ABI, which corrupts blocks that capture objects or
// __block variables. This is a self-contained implementation of
// libclosure's runtime semantics (Block_private.h layout, x86_64):
//   _Block_copy/_Block_release, _Block_object_assign/_Block_object_dispose,
//   __block byref copy/release, _Block_use_RR2 retain/release callbacks,
//   _Block_isDeallocating/_Block_tryRetain, _Block_size and the
//   _NSConcrete*Block isa symbols.
// Guest helpers and callbacks are called with the SysV ABI.
#pragma once

#if defined(_WIN32) && (defined(__x86_64__) || defined(_M_X64))
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace lb_blocks {
#define LB_SYSV __attribute__((sysv_abi))

enum : std::int32_t {
	kDeallocating = 0x0001, kRefcountMask = 0xfffe, kSmallDescriptor = 1 << 22,
	kNeedsFree = 1 << 24, kHasCopyDispose = 1 << 25, kIsGlobal = 1 << 28,
	kHasSignature = 1 << 30,
};
// __block (byref) flags
enum : std::int32_t { kByrefHasCopyDispose = 1 << 25, kByrefLayoutMask = 0xf << 28, kByrefLayoutExtended = 1 << 28 };
// _Block_object_assign / _dispose field flags
enum : int { kFieldIsObject = 3, kFieldIsBlock = 7, kFieldIsByref = 8, kFieldIsWeak = 16, kByrefCaller = 128 };

using CopyHelper = LB_SYSV void (*)(void* dst, const void* src);
using DisposeHelper = LB_SYSV void (*)(const void* src);
using ObjectCallback = LB_SYSV void (*)(const void* object);

struct Descriptor1 { std::uintptr_t reserved; std::uintptr_t size; };
struct Descriptor2 { CopyHelper copy; DisposeHelper dispose; };
struct Layout { void* isa; std::int32_t flags; std::int32_t reserved; void* invoke; Descriptor1* descriptor; };

struct Byref { void* isa; Byref* forwarding; std::int32_t flags; std::uint32_t size; };
struct Byref2 { CopyHelper keep; DisposeHelper destroy; };
struct Byref3 { const char* layout; };

// isa words for the block kinds (Darwin exports them as void*[32]).
inline void* g_stack_block[32];
inline void* g_malloc_block[32];
inline void* g_global_block[32];
inline void* g_auto_block[32];
inline void* g_finalizing_block[32];
inline void* g_weak_block_variable[32];

inline std::atomic<ObjectCallback> g_retain{nullptr};
inline std::atomic<ObjectCallback> g_release{nullptr};

[[noreturn]] inline void Fatal(const char* what)
{
	std::fprintf(stderr, "LB_BLOCKS_FATAL %s\n", what);
	std::fflush(stderr);
	std::abort();
}

inline std::atomic_ref<std::int32_t> Flags(std::int32_t& f) { return std::atomic_ref<std::int32_t>(f); }

// libclosure latching_incr_int: saturates at the refcount mask.
inline void LatchingIncr(std::int32_t& where)
{
	auto ref = Flags(where);
	std::int32_t old = ref.load(std::memory_order_relaxed);
	for (;;) {
		if ((old & kRefcountMask) == kRefcountMask) return;
		if (ref.compare_exchange_weak(old, old + 2, std::memory_order_relaxed)) return;
	}
}

inline bool LatchingTryIncr(std::int32_t& where)
{
	auto ref = Flags(where);
	std::int32_t old = ref.load(std::memory_order_relaxed);
	for (;;) {
		if (old & kDeallocating) return false;
		if ((old & kRefcountMask) == kRefcountMask) return true;
		if (ref.compare_exchange_weak(old, old + 2, std::memory_order_relaxed)) return true;
	}
}

// libclosure latching_decr_int_should_deallocate.
inline bool LatchingDecrShouldDeallocate(std::int32_t& where)
{
	auto ref = Flags(where);
	std::int32_t old = ref.load(std::memory_order_relaxed);
	for (;;) {
		if ((old & kRefcountMask) == kRefcountMask) return false; // latched high
		if ((old & kRefcountMask) == 0) return false;            // underflow, latched low
		std::int32_t next = old - 2;
		bool result = false;
		if ((old & (kRefcountMask | kDeallocating)) == 2) { next = old - 1; result = true; }
		if (ref.compare_exchange_weak(old, next, std::memory_order_release)) {
			if (result) std::atomic_thread_fence(std::memory_order_acquire);
			return result;
		}
	}
}

inline Descriptor2* CopyDispose(const Layout* b)
{
	if (!(b->flags & kHasCopyDispose)) return nullptr;
	if (b->flags & kSmallDescriptor) Fatal("BLOCK_SMALL_DESCRIPTOR is not supported on x86_64");
	return reinterpret_cast<Descriptor2*>(reinterpret_cast<char*>(b->descriptor) + sizeof(Descriptor1));
}

LB_SYSV inline void* BlockCopy(const void* arg)
{
	if (arg == nullptr) return nullptr;
	auto* a = const_cast<Layout*>(static_cast<const Layout*>(arg));
	if (a->flags & kNeedsFree) { LatchingIncr(a->flags); return a; }
	if (a->flags & kIsGlobal) return a;
	if (a->flags & kSmallDescriptor) Fatal("BLOCK_SMALL_DESCRIPTOR is not supported on x86_64");
	const std::size_t size = a->descriptor->size;
	auto* r = static_cast<Layout*>(std::malloc(size));
	if (r == nullptr) return nullptr;
	std::memmove(r, a, size);
	r->flags &= ~(kRefcountMask | kDeallocating);
	r->flags |= kNeedsFree | 2;
	if (auto* d = CopyDispose(a)) d->copy(r, a);
	r->isa = g_malloc_block;
	return r;
}

LB_SYSV inline void BlockRelease(const void* arg)
{
	if (arg == nullptr) return;
	auto* a = const_cast<Layout*>(static_cast<const Layout*>(arg));
	if (a->flags & kIsGlobal) return;
	if (!(a->flags & kNeedsFree)) return;
	if (LatchingDecrShouldDeallocate(a->flags)) {
		if (auto* d = CopyDispose(a)) d->dispose(a);
		std::free(a);
	}
}

inline Byref* ByrefCopy(const void* arg)
{
	auto* src = const_cast<Byref*>(static_cast<const Byref*>(arg));
	if ((src->forwarding->flags & kRefcountMask) == 0) {
		auto* copy = static_cast<Byref*>(std::malloc(src->size));
		if (copy == nullptr) Fatal("out of memory copying a __block variable");
		copy->isa = nullptr;
		// One reference for the caller, one for the stack (released when the
		// stack frame's __block variable goes out of scope).
		copy->flags = src->flags | kNeedsFree | 4;
		copy->forwarding = copy;
		src->forwarding = copy;
		copy->size = src->size;
		if (src->flags & kByrefHasCopyDispose) {
			auto* src2 = reinterpret_cast<Byref2*>(src + 1);
			auto* copy2 = reinterpret_cast<Byref2*>(copy + 1);
			copy2->keep = src2->keep;
			copy2->destroy = src2->destroy;
			if (src->flags & kByrefLayoutExtended)
				reinterpret_cast<Byref3*>(copy2 + 1)->layout = reinterpret_cast<Byref3*>(src2 + 1)->layout;
			src2->keep(copy, src);
		} else {
			std::memmove(copy + 1, src + 1, src->size - sizeof(Byref));
		}
	} else if (src->forwarding->flags & kNeedsFree) {
		LatchingIncr(src->forwarding->flags);
	}
	return src->forwarding;
}

inline void ByrefRelease(const void* arg)
{
	auto* byref = static_cast<const Byref*>(arg)->forwarding;
	if (byref->flags & kNeedsFree) {
		if (LatchingDecrShouldDeallocate(byref->flags)) {
			if (byref->flags & kByrefHasCopyDispose) reinterpret_cast<Byref2*>(byref + 1)->destroy(byref);
			std::free(byref);
		}
	}
}

LB_SYSV inline void ObjectAssign(void* dest_addr, const void* object, int flags)
{
	auto** dest = static_cast<const void**>(dest_addr);
	switch (flags & 0xff) {
	case kFieldIsObject:
		if (auto retain = g_retain.load(std::memory_order_acquire)) retain(object);
		*dest = object;
		break;
	case kFieldIsBlock:
		*dest = BlockCopy(object);
		break;
	case kFieldIsByref | kFieldIsWeak:
	case kFieldIsByref:
		*dest = ByrefCopy(object);
		break;
	case kByrefCaller | kFieldIsObject:
	case kByrefCaller | kFieldIsBlock:
	case kByrefCaller | kFieldIsObject | kFieldIsWeak:
	case kByrefCaller | kFieldIsBlock | kFieldIsWeak:
		*dest = object;
		break;
	default:
		break;
	}
}

LB_SYSV inline void ObjectDispose(const void* object, int flags)
{
	switch (flags & 0xff) {
	case kFieldIsByref | kFieldIsWeak:
	case kFieldIsByref:
		ByrefRelease(object);
		break;
	case kFieldIsBlock:
		BlockRelease(object);
		break;
	case kFieldIsObject:
		if (auto release = g_release.load(std::memory_order_acquire)) release(object);
		break;
	default:
		break; // byref-caller variants: nothing to do
	}
}

// _Block_use_RR2(const Block_callbacks_RR*): { size, retain, release, destructInstance }
struct CallbacksRR { std::size_t size; ObjectCallback retain; ObjectCallback release; ObjectCallback destruct_instance; };
LB_SYSV inline void UseRR2(const CallbacksRR* callbacks)
{
	if (callbacks == nullptr) return;
	g_retain.store(callbacks->retain, std::memory_order_release);
	g_release.store(callbacks->release, std::memory_order_release);
}

LB_SYSV inline bool IsDeallocating(const void* arg)
{
	return (static_cast<const Layout*>(arg)->flags & kDeallocating) != 0;
}
LB_SYSV inline bool TryRetain(const void* arg)
{
	return LatchingTryIncr(const_cast<Layout*>(static_cast<const Layout*>(arg))->flags);
}
LB_SYSV inline std::size_t Size(const void* arg)
{
	return static_cast<const Layout*>(arg)->descriptor->size;
}

#define LB_SYSV_BLOCKS_SIG __attribute__((sysv_abi))
// _Block_signature: the ObjC type encoding of a block with BLOCK_HAS_SIGNATURE.
LB_SYSV_BLOCKS_SIG inline const char* BlockSignature(const void* block)
{
	if (block == nullptr) return nullptr;
	const auto* b = static_cast<const std::uint8_t*>(block);
	std::int32_t flags; std::memcpy(&flags, b + 8, 4);
	if ((flags & (1 << 30)) == 0) return nullptr;
	const void* const* desc = *reinterpret_cast<const void* const* const*>(b + 24);
	std::size_t index = 2; // reserved, size
	if (flags & (1 << 25)) index += 2; // copy, dispose helpers
	return static_cast<const char*>(desc[index]);
}

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	struct Entry { const char* name; std::uintptr_t address; };
	static const Entry entries[] = {
		{"Block_signature", reinterpret_cast<std::uintptr_t>(&BlockSignature)},
		{"Block_copy", reinterpret_cast<std::uintptr_t>(&BlockCopy)},
		{"Block_release", reinterpret_cast<std::uintptr_t>(&BlockRelease)},
		{"Block_object_assign", reinterpret_cast<std::uintptr_t>(&ObjectAssign)},
		{"Block_object_dispose", reinterpret_cast<std::uintptr_t>(&ObjectDispose)},
		{"Block_use_RR2", reinterpret_cast<std::uintptr_t>(&UseRR2)},
		{"Block_isDeallocating", reinterpret_cast<std::uintptr_t>(&IsDeallocating)},
		{"Block_tryRetain", reinterpret_cast<std::uintptr_t>(&TryRetain)},
		{"Block_size", reinterpret_cast<std::uintptr_t>(&Size)},
		{"NSConcreteStackBlock", reinterpret_cast<std::uintptr_t>(g_stack_block)},
		{"NSConcreteMallocBlock", reinterpret_cast<std::uintptr_t>(g_malloc_block)},
		{"NSConcreteGlobalBlock", reinterpret_cast<std::uintptr_t>(g_global_block)},
		{"NSConcreteAutoBlock", reinterpret_cast<std::uintptr_t>(g_auto_block)},
		{"NSConcreteFinalizingBlock", reinterpret_cast<std::uintptr_t>(g_finalizing_block)},
		{"NSConcreteWeakBlockVariable", reinterpret_cast<std::uintptr_t>(g_weak_block_variable)},
	};
	for (const auto& entry : entries)
		if (std::strcmp(n, entry.name) == 0) return entry.address;
	return 0;
}

#undef LB_SYSV
} // namespace lb_blocks
#else
namespace lb_blocks { inline std::uintptr_t Resolve(const char*) { return 0; } }
#endif
