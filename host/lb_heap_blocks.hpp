#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <unordered_map>
#include <unordered_set>

namespace lb_objc4 {

// Negative filter for the locked over-aligned allocation map. Only powers
// of two above 16 enter that map. Collisions require an exact lookup, but
// cannot hide another block. Updates are made under the map lock before
// returning a new allocation or releasing its backing store. The caller
// synchronizes any cross-thread handoff of the pointer itself.
class AlignedBlockIndex {
    static constexpr std::size_t slots = 1u << 15;
    std::atomic<std::size_t> counts[slots]{};
    static std::size_t slot(const void* p) {
        return (reinterpret_cast<std::uintptr_t>(p) >> 5) & (slots - 1);
    }
public:
    bool mayContain(const void* p) const {
        return (reinterpret_cast<std::uintptr_t>(p) & 31) == 0 &&
               counts[slot(p)].load(std::memory_order_relaxed) != 0;
    }
    void insert(const void* p) { counts[slot(p)].fetch_add(1, std::memory_order_relaxed); }
    void erase(const void* p) { counts[slot(p)].fetch_sub(1, std::memory_order_relaxed); }
};

// Index exact live allocation starts. HeapAlloc on x64 returns 16-byte aligned
// blocks, so one bit per 16 bytes of address space says it all. The bits live in
// a three-level table over the 47-bit user address space whose parts are made on
// first use and stay: insert, erase and contains are a few loads and one atomic
// bit operation, with no lock. (It was a sharded mutex and hash map; every malloc
// and free of the guest passes here.)
// A query never examines memory at the caller's address. Whoever hands a pointer
// to another thread synchronizes that handoff.
class HeapBlocks {
    struct Leaf { std::atomic<std::uint64_t> words[1u << 14]; };   // 16 MiB of addresses
    struct Middle { std::atomic<Leaf*> leaves[1u << 12]; };        // 64 GiB
    std::atomic<Middle*> middles[1u << 11]{};                      // 128 TiB
    // Addresses the table has no place for: not aligned, above the user range, or no memory for a part.
    std::mutex mutex;
    std::unordered_set<const void*> others;
    std::atomic<std::size_t> otherCount{0};

    // The part from slot, made by the first thread that needs it. VirtualAlloc returns zeroed pages.
    template<class T> static T* part(std::atomic<T*>& slot, bool create) {
        T* p = slot.load(std::memory_order_acquire);
        if (p || !create) return p;
        T* fresh = static_cast<T*>(VirtualAlloc(nullptr, sizeof(T), MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE));
        if (!fresh) return nullptr;
        if (slot.compare_exchange_strong(p, fresh, std::memory_order_acq_rel, std::memory_order_acquire)) return fresh;
        VirtualFree(fresh, 0, MEM_RELEASE);
        return p;
    }
    std::atomic<std::uint64_t>* word(std::uintptr_t a, bool create) {
        if ((a & 15) != 0 || (a >> 47) != 0) return nullptr;
        Middle* middle = part(middles[a >> 36], create);
        Leaf* leaf = middle ? part(middle->leaves[(a >> 24) & 4095], create) : nullptr;
        return leaf ? &leaf->words[(a >> 10) & 16383] : nullptr;
    }
    static std::uint64_t bit(std::uintptr_t a) { return std::uint64_t{1} << ((a >> 4) & 63); }

public:
    void insert(const void* p) {
        const auto a = reinterpret_cast<std::uintptr_t>(p);
        if (auto* w = word(a, true)) { w->fetch_or(bit(a), std::memory_order_relaxed); return; }
        std::lock_guard guard(mutex);
        if (others.insert(p).second) otherCount.fetch_add(1, std::memory_order_relaxed);
    }
    // Whether it was there.
    bool erase(const void* p) {
        const auto a = reinterpret_cast<std::uintptr_t>(p);
        if (auto* w = word(a, false); w && (w->fetch_and(~bit(a), std::memory_order_relaxed) & bit(a)) != 0) return true;
        if (otherCount.load(std::memory_order_relaxed) == 0) return false;
        std::lock_guard guard(mutex);
        if (!others.erase(p)) return false;
        otherCount.fetch_sub(1, std::memory_order_relaxed);
        return true;
    }
    bool contains(const void* p) {
        const auto a = reinterpret_cast<std::uintptr_t>(p);
        if (auto* w = word(a, false); w && (w->load(std::memory_order_relaxed) & bit(a))) return true;
        if (otherCount.load(std::memory_order_relaxed) == 0) return false;
        std::lock_guard guard(mutex);
        return others.contains(p);
    }
};
} // namespace lb_objc4
