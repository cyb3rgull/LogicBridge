#pragma once
// LogicBridge R540: the guest's small heap blocks (up to 1 KiB).
//
// Objective-C, CoreFoundation and Swift allocate and free thousands of small blocks per frame. The process heap takes several locked steps
// for each, and a separate table had to remember which addresses are blocks. Here each thread keeps two lists of free blocks per size and
// normally needs no lock; full and empty lists are exchanged with a depot per size (Bonwick's magazines).
//
// The blocks live in one reserved range of addresses, cut into spans of 64 KiB with blocks of one size: whether an address is a block and
// how large it is follows from the address alone. The lists hold addresses outside of the blocks: nothing is ever written into a freed
// block, as with the process heap. Memory is not given back to Windows; it is used again.
//
// LB_NO_SMALL_BLOCKS=1: off. LB_SMALL_BLOCKS_CHECK=1: remembers which blocks are in use, reports a block freed twice, and fills freed blocks
// with 0x55 so that a use after free shows.
#include <windows.h>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace lb_small {
constexpr std::size_t kLargest = 1024, kSpan = 64 * 1024, kSpans = 1u << 20, kRange = kSpan * kSpans; // 64 GiB of addresses
constexpr unsigned kClasses = 24;
constexpr std::uint16_t kSizes[kClasses] = {16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208, 224, 240, 256, 320, 384, 448, 512, 640, 768, 896, 1024};
struct ClassTable { std::uint8_t of[kLargest / 16 + 1]; };
constexpr ClassTable kClass = [] {
	ClassTable t{}; unsigned c = 0;
	for (std::size_t i = 0; i <= kLargest / 16; ++i) { while (kSizes[c] < i * 16) ++c; t.of[i] = static_cast<std::uint8_t>(c); }
	return t;
}();
constexpr unsigned kRoom = 125;
struct List { List* next; std::uint32_t count, room; void* items[kRoom + 1]; }; // 1 KiB
static_assert(sizeof(List) == 1024);
constexpr unsigned roomFor(unsigned c) { const std::size_t n = 32768 / kSizes[c]; return n > kRoom ? kRoom : static_cast<unsigned>(n); }

struct alignas(64) Depot {
	SRWLOCK lock = SRWLOCK_INIT;
	List *full = nullptr, *empty = nullptr;
	char *at = nullptr, *end = nullptr; // the rest of the newest span
};
struct Lock { SRWLOCK& l; explicit Lock(SRWLOCK& x) : l(x) { AcquireSRWLockExclusive(&l); } ~Lock() { ReleaseSRWLockExclusive(&l); } };
struct Heap {
	std::atomic<char*> base{nullptr};
	std::atomic<std::uint32_t> spans{0};
	std::atomic<std::uint64_t>* used = nullptr; // LB_SMALL_BLOCKS_CHECK: a bit per 16 bytes
	Depot depots[kClasses];
	SRWLOCK listLock = SRWLOCK_INIT;
	char *listAt = nullptr, *listEnd = nullptr;
	DWORD slot = FLS_OUT_OF_INDEXES;
	INIT_ONCE once = INIT_ONCE_STATIC_INIT;
	bool off = false, check = false;
};
inline constinit Heap g_heap;
inline std::uint8_t g_spanClass[kSpans]; // class + 1
inline std::atomic_ref<std::uint8_t> classOf(std::size_t span) { return std::atomic_ref<std::uint8_t>(g_spanClass[span]); }

enum : std::uint8_t { kNew = 0, kLive = 1, kDead = 2 };
struct Cache { List *loaded[kClasses], *previous[kClasses]; std::uint8_t state; };
inline constinit thread_local Cache t_cache{};

inline List* newList(unsigned c)
{
	Heap& h = g_heap; Lock l(h.listLock);
	if (h.listAt == h.listEnd) {
		h.listAt = static_cast<char*>(VirtualAlloc(nullptr, kSpan, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE));
		h.listEnd = h.listAt ? h.listAt + kSpan : nullptr;
		if (!h.listAt) return nullptr;
	}
	auto* n = reinterpret_cast<List*>(h.listAt); h.listAt += sizeof(List);
	n->next = nullptr; n->count = 0; n->room = roomFor(c);
	return n;
}
// Blocks that were never used, into an empty list; under the depot's lock.
inline bool fill(Depot& d, unsigned c, List* n)
{
	Heap& h = g_heap; const std::size_t size = kSizes[c];
	if (static_cast<std::size_t>(d.end - d.at) < size) {
		const std::uint32_t s = h.spans.fetch_add(1, std::memory_order_relaxed);
		if (s >= kSpans) { h.spans.store(kSpans, std::memory_order_relaxed); return false; }
		char* p = h.base.load(std::memory_order_relaxed) + static_cast<std::size_t>(s) * kSpan;
		if (!VirtualAlloc(p, kSpan, MEM_COMMIT, PAGE_READWRITE)) return false;
		classOf(s).store(static_cast<std::uint8_t>(c + 1), std::memory_order_release);
		d.at = p; d.end = p + kSpan / size * size;
	}
	while (n->count < n->room && d.at < d.end) { n->items[n->count++] = d.at; d.at += size; }
	// The next ones out are the last ones in: ascending addresses.
	for (std::uint32_t i = 0, j = n->count - 1; i < j; ++i, --j) { void* t = n->items[i]; n->items[i] = n->items[j]; n->items[j] = t; }
	return true;
}
inline void put(Depot& d, List* n) { List*& to = n->count != 0 ? d.full : d.empty; n->next = to; to = n; }
inline List* take(List*& from) { List* n = from; if (n) { from = n->next; n->next = nullptr; } return n; }

inline void WINAPI threadEnds(void*)
{
	Cache& t = t_cache; t.state = kDead;
	for (unsigned c = 0; c < kClasses; ++c) {
		List *a = t.loaded[c], *b = t.previous[c]; t.loaded[c] = t.previous[c] = nullptr;
		if (!a && !b) continue;
		Lock l(g_heap.depots[c].lock);
		if (a) put(g_heap.depots[c], a);
		if (b) put(g_heap.depots[c], b);
	}
}
inline BOOL CALLBACK begin(PINIT_ONCE, void*, void**)
{
	Heap& h = g_heap;
	h.off = std::getenv("LB_NO_SMALL_BLOCKS") != nullptr; h.check = std::getenv("LB_SMALL_BLOCKS_CHECK") != nullptr;
	if (h.off) return TRUE;
	h.slot = FlsAlloc(&threadEnds);
	if (h.check) h.used = static_cast<std::atomic<std::uint64_t>*>(VirtualAlloc(nullptr, kRange / 128, MEM_RESERVE, PAGE_READWRITE));
	char* p = h.slot != FLS_OUT_OF_INDEXES ? static_cast<char*>(VirtualAlloc(nullptr, kRange, MEM_RESERVE, PAGE_READWRITE)) : nullptr;
	if (!p) { h.off = true; return TRUE; }
	h.base.store(p, std::memory_order_release);
	return TRUE;
}
// The first call of a thread; false: no lists of its own (small blocks are off, or the thread is ending).
inline bool enter()
{
	Cache& t = t_cache;
	if (t.state == kDead) return false;
	InitOnceExecuteOnce(&g_heap.once, &begin, nullptr, nullptr);
	if (g_heap.off || !FlsSetValue(g_heap.slot, reinterpret_cast<void*>(1))) return false;
	t.state = kLive;
	return true;
}
inline bool owns(const void* p) { return reinterpret_cast<std::uintptr_t>(p) - reinterpret_cast<std::uintptr_t>(g_heap.base.load(std::memory_order_relaxed)) < kRange && g_heap.base.load(std::memory_order_relaxed) != nullptr; }

// The size of the block that starts here (0: none does); for an address that owns() took.
inline std::size_t sizeOf(const void* p)
{
	const std::size_t offset = static_cast<const char*>(p) - g_heap.base.load(std::memory_order_relaxed);
	const unsigned c = classOf(offset / kSpan).load(std::memory_order_acquire);
	if (c == 0) return 0;
	const std::uint32_t size = kSizes[c - 1];
	const std::uint32_t in = static_cast<std::uint32_t>(offset % kSpan);
	return in % size == 0 && in + size <= kSpan ? size : 0;
}
inline bool checked(const void* p, bool now) // LB_SMALL_BLOCKS_CHECK: whether it changed
{
	const std::size_t bit = (static_cast<const char*>(p) - g_heap.base.load(std::memory_order_relaxed)) / 16; auto* w = &g_heap.used[bit / 64];
	if (now) VirtualAlloc(w, 8, MEM_COMMIT, PAGE_READWRITE);
	const std::uint64_t m = std::uint64_t{1} << (bit % 64);
	return now ? (w->fetch_or(m) & m) == 0 : (w->fetch_and(~m) & m) != 0;
}

inline __declspec(noinline) void* allocateSlow(unsigned c)
{
	Cache& t = t_cache;
	if (t.state != kLive && !enter()) {
		if (g_heap.off || !g_heap.base.load(std::memory_order_acquire)) return nullptr;
		Lock l(g_heap.depots[c].lock); Depot& d = g_heap.depots[c]; // an ending thread
		if (!d.full) { List* n = take(d.empty); if (!n) n = newList(c); if (!n) return nullptr; const bool ok = fill(d, c, n); put(d, n); if (!ok) return nullptr; }
		List* n = d.full; void* p = n->items[--n->count];
		if (n->count == 0) { take(d.full); put(d, n); }
		return p;
	}
	List *a = t.loaded[c], *b = t.previous[c];
	if (b && b->count != 0) { t.loaded[c] = b; t.previous[c] = a; return b->items[--b->count]; }
	{
		Depot& d = g_heap.depots[c]; Lock l(d.lock);
		if (List* n = take(d.full)) { if (b) put(d, b); t.previous[c] = a; t.loaded[c] = n; return n->items[--n->count]; }
		if (!a) a = take(d.empty);
		if (!a) a = newList(c);
		if (!a) return nullptr;
		t.loaded[c] = a;
		if (!fill(d, c, a)) return nullptr;
	}
	return a->items[--a->count];
}
inline void* allocate(std::size_t bytes) // 1 to kLargest; null: the process heap has to serve it
{
	const unsigned c = kClass.of[(bytes + 15) / 16];
	List* n = t_cache.loaded[c];
	void* p = n && n->count != 0 ? n->items[--n->count] : allocateSlow(c);
	if (g_heap.check && p) checked(p, true);
	return p;
}

inline __declspec(noinline) void releaseSlow(void* p, unsigned c)
{
	Cache& t = t_cache; Depot& d = g_heap.depots[c];
	if (t.state != kLive && !enter()) {
		Lock l(d.lock); List* n = d.full;
		if (!n || n->count == n->room) { n = take(d.empty); if (!n) n = newList(c); if (!n) return; n->items[n->count++] = p; put(d, n); }
		else n->items[n->count++] = p;
		return;
	}
	List *a = t.loaded[c], *b = t.previous[c];
	if (b && b->count == 0) { t.loaded[c] = b; t.previous[c] = a; b->items[b->count++] = p; return; }
	Lock l(d.lock);
	List* n = take(d.empty);
	if (!n) n = newList(c);
	if (!n) return; // (no memory for a list: the block is lost)
	if (b) put(d, b);
	t.previous[c] = a; t.loaded[c] = n; n->items[n->count++] = p;
}
// For a block that owns() took. False: there is no block at this address.
inline bool release(void* p)
{
	const std::size_t offset = static_cast<char*>(p) - g_heap.base.load(std::memory_order_relaxed);
	const unsigned c = classOf(offset / kSpan).load(std::memory_order_relaxed) - 1u;
	if (c >= kClasses) return false;
	const std::uint32_t in = static_cast<std::uint32_t>(offset % kSpan);
	if (in % kSizes[c] != 0 || in + kSizes[c] > kSpan) return false; // inside of a block
	if (g_heap.check) {
		if (!checked(p, false)) return false;
		std::memset(p, 0x55, kSizes[c]);
	}
	List* n = t_cache.loaded[c];
	if (n && n->count != 0 && n->items[n->count - 1] == p) return false; // freed twice in a row
	if (n && n->count < n->room) { n->items[n->count++] = p; return true; }
	releaseSlow(p, c);
	return true;
}
} // namespace lb_small
