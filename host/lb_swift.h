#pragma once
// LogicBridge partial Darwin x86-64 Swift runtime provider. Include in one TU.
#include <windows.h>
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <cstdio>
#include <malloc.h>
#if defined(__clang__) && defined(__x86_64__)
namespace lb_swift {
using Word = std::uintptr_t;
static_assert(sizeof(Word) == 8);
using Initializer = void (__attribute__((sysv_abi)) *)(void*);
[[noreturn]] static void fatal(const char* reason) {
    std::fprintf(stderr, "LOGICBRIDGE_SWIFT_ERROR=%s\n", reason);
    std::abort();
}
// Darwin dispatch_once fast paths inline a comparison against ~0. Other
// states belong to this provider and require an initially zero, aligned word.
static __attribute__((sysv_abi)) void* objcClass(const void* metadata) {
    if (!metadata) return nullptr;
    Word kind=0;
    std::memcpy(&kind,metadata,sizeof kind);
    // Swift ABI MetadataKind::ObjCClassWrapper, then the wrapped class.
    if (kind==0x305) {
        void* cls=nullptr;
        std::memcpy(&cls,static_cast<const unsigned char*>(metadata)+sizeof(Word),sizeof cls);
        return cls;
    }
    if (!kind || kind>0x7ff) return const_cast<void*>(metadata);
    fatal("non-class metadata");
}

// Value witness table functions for POD types: copy semantics, no destruction,
// single-payload enum tags return 0.
static __attribute__((sysv_abi)) void* podInitializeWithCopy(void* dest, void* src, void* self) {
    const auto bytes = *static_cast<const Word*>(self);
    if (bytes != 0) std::memcpy(dest, src, bytes);
    return dest;
}
static __attribute__((sysv_abi)) void podDestroy(void*, void*) {}
static __attribute__((sysv_abi)) void* podAssignWithCopy(void* dest, void* src, void* self) {
    return podInitializeWithCopy(dest, src, self);
}
static __attribute__((sysv_abi)) void* podInitializeWithTake(void* dest, void* src, void* self) {
    return podInitializeWithCopy(dest, src, self);
}
static __attribute__((sysv_abi)) void* podAssignWithTake(void* dest, void* src, void* self) {
    return podInitializeWithCopy(dest, src, self);
}
static __attribute__((sysv_abi)) std::uint32_t podGetEnumTagSinglePayload(
    void*, std::uint32_t, void*) {
    return 0;
}
static __attribute__((sysv_abi)) void podStoreEnumTagSinglePayload(
    void*, std::uint32_t, std::uint32_t, void*) {}

struct ValueWitnessTable final {
    Word size;
    Word stride;
    std::uint32_t flags;              // alignment mask in the low 16 bits
    std::uint32_t extra_inhabitant_count;
    void* initialize_with_copy;
    void* destroy;
    void* assign_with_copy;
    void* initialize_with_take;
    void* assign_with_take;
    void* get_enum_tag_single_payload;
    void* store_enum_tag_single_payload;
};

template <Word Size, Word AlignmentMask>
struct StaticValueWitnesses final {
    static ValueWitnessTable table;
};

template <Word Size, Word AlignmentMask>
ValueWitnessTable StaticValueWitnesses<Size, AlignmentMask>::table = {
    Size, Size, static_cast<std::uint32_t>(AlignmentMask), 0,
    reinterpret_cast<void*>(&podInitializeWithCopy),
    reinterpret_cast<void*>(&podDestroy),
    reinterpret_cast<void*>(&podAssignWithCopy),
    reinterpret_cast<void*>(&podInitializeWithTake),
    reinterpret_cast<void*>(&podAssignWithTake),
    reinterpret_cast<void*>(&podGetEnumTagSinglePayload),
    reinterpret_cast<void*>(&podStoreEnumTagSinglePayload),
};

// Metadata: the value witness pointer is the first field, followed by the
// MetadataKind (0x200 = struct). The guest only reads these two fields for a
// fundamental type.
struct MetadataHeader final {
    const void* value_witnesses;
    Word kind;
};

template <Word Size, Word AlignmentMask>
struct StaticMetadata final {
    static MetadataHeader metadata;
};

template <Word Size, Word AlignmentMask>
MetadataHeader StaticMetadata<Size, AlignmentMask>::metadata = {
    &StaticValueWitnesses<Size, AlignmentMask>::table, 0x200,
};

static __attribute__((sysv_abi)) void* boolMetadata() {
    return &StaticMetadata<1, 0>::metadata;
}
static __attribute__((sysv_abi)) void* intMetadata() {
    return &StaticMetadata<8, 7>::metadata;
}
static __attribute__((sysv_abi)) void* doubleMetadata() {
    return &StaticMetadata<8, 7>::metadata;
}
static __attribute__((sysv_abi)) void* floatMetadata() {
    return &StaticMetadata<4, 3>::metadata;
}
[[noreturn]] static __attribute__((sysv_abi)) void deleted() {
    std::fputs("LOGICBRIDGE_SWIFT_ERROR=call of deleted method\n",stderr);
    std::fflush(stderr);
    std::_Exit(86);
}
static __attribute__((sysv_abi)) void once(Word* token, Initializer fn, void* context) {
    constexpr Word done = ~Word{0};
    static SRWLOCK lock = SRWLOCK_INIT;
    static CONDITION_VARIABLE changed = CONDITION_VARIABLE_INIT;
    if (!token || (reinterpret_cast<Word>(token) & 7)) fatal("invalid once token");
    if (__atomic_load_n(token, __ATOMIC_ACQUIRE) == done) return;
    const Word owner = (Word{1} << 32) | GetCurrentThreadId();
    AcquireSRWLockExclusive(&lock);
    for (;;) {
        Word state = __atomic_load_n(token, __ATOMIC_ACQUIRE);
        if (state == done) {
            ReleaseSRWLockExclusive(&lock);
            return;
        }
        if (state == 0) break;
        if (state == owner) fatal("recursive once initialization");
        if ((state >> 32) != 1) fatal("unsupported once token state");
        if (!SleepConditionVariableSRW(&changed, &lock, INFINITE, 0))
            fatal("once wait failed");
    }
    if (!fn) fatal("missing initializer");
    __atomic_store_n(token, owner, __ATOMIC_RELAXED);
    ReleaseSRWLockExclusive(&lock);
    fn(context); // no runtime lock held when entering guest code
    AcquireSRWLockExclusive(&lock);
    __atomic_store_n(token, done, __ATOMIC_RELEASE);
    WakeAllConditionVariable(&changed);
    ReleaseSRWLockExclusive(&lock);
}
static __attribute__((sysv_abi)) void* alloc(Word size, Word mask) {
    if (!size) size = 1;
    const Word alignment = mask == ~Word{0} ? 16 : mask + 1;
    if ((alignment & (alignment - 1)) || size > ~Word{0} - alignment - 16)
        fatal("invalid allocation size or alignment");
    void* p = mask <= 15 ? HeapAlloc(GetProcessHeap(), 0, size)
                         : _aligned_malloc(size, alignment);
    if (!p) fatal("allocation failed");
    return p;
}
static __attribute__((sysv_abi)) void dealloc(void* ptr, Word, Word mask) {
    if (!ptr) return;
    if (mask > 15) _aligned_free(ptr);
    else if (!HeapFree(GetProcessHeap(), 0, ptr)) fatal("deallocation failed");
}

// Swift heap objects: 16-byte header (metadata pointer + 64-bit strong
// reference count) followed by the payload. The layout is owned by this
// provider, so retain/release only have to agree with each other; guest code
// never inspects the header directly.
struct HeapHeader final {
    void* metadata;
    Word references;
};

inline HeapHeader* headerOf(void* object) {
    return reinterpret_cast<HeapHeader*>(
        static_cast<char*>(object) - sizeof(HeapHeader));
}

static __attribute__((sysv_abi)) void* allocObject(void* metadata, Word size, Word alignMask) {
    Word alignment = alignMask == ~Word{0} ? 16 : alignMask + 1;
    if (size > ~Word{0} - sizeof(HeapHeader) - alignment)
        fatal("swift_allocObject size overflow");
    void* block = _aligned_malloc(size + sizeof(HeapHeader),
        alignment < 16 ? 16 : alignment);
    if (!block) fatal("swift_allocObject allocation failed");
    auto* header = static_cast<HeapHeader*>(block);
    header->metadata = metadata;
    header->references = 1;
    return static_cast<char*>(block) + sizeof(HeapHeader);
}

static __attribute__((sysv_abi)) void retainObject(void* object) {
    if (!object) return;
    __atomic_add_fetch(&headerOf(object)->references, 1, __ATOMIC_RELAXED);
}

static __attribute__((sysv_abi)) void retainObjectN(void* object, Word count) {
    if (!object) return;
    __atomic_add_fetch(&headerOf(object)->references, count, __ATOMIC_RELAXED);
}

static __attribute__((sysv_abi)) void releaseObject(void* object) {
    if (!object) return;
    auto* header = headerOf(object);
    const Word previous =
        __atomic_sub_fetch(&header->references, 1, __ATOMIC_ACQ_REL);
    if (previous == 0)
        _aligned_free(header);
}

static __attribute__((sysv_abi)) void releaseObjectN(void* object, Word count) {
    if (!object) return;
    auto* header = headerOf(object);
    const Word previous =
        __atomic_sub_fetch(&header->references, count, __ATOMIC_ACQ_REL);
    if (previous == 0)
        _aligned_free(header);
}

static __attribute__((sysv_abi)) bool uniquelyReferenced(void* object) {
    if (!object) return false;
    return __atomic_load_n(&headerOf(object)->references, __ATOMIC_ACQUIRE) == 1;
}

// swift_allocBox allocates a single pointer slot, mirroring the Swift ABI's
// small-box fast path for retainable pointers.
static __attribute__((sysv_abi)) void* allocBox(void* metadata) {
    void* box = allocObject(metadata, sizeof(void*), 7);
    if (box) *static_cast<void**>(box) = nullptr;
    return box;
}

// Swift class instances allocated by the Objective-C runtime are released with
// the same heap family that swift_slowAlloc uses.
static __attribute__((sysv_abi)) void deallocClassInstance(void* object,
    Word, Word alignMask) {
    if (!object) return;
    if (alignMask > 15) _aligned_free(object);
    else if (!HeapFree(GetProcessHeap(), 0, object))
        fatal("swift_deallocClassInstance deallocation failed");
}

// Access tracking is advisory; the host provides no exclusivity enforcement.
static __attribute__((sysv_abi)) void beginAccess(void*, void*, void*, void*) {}
static __attribute__((sysv_abi)) void endAccess(void*, void*, void*, void*) {}
}
#endif
static std::uintptr_t lbSwift(const char* name) {
#if defined(__clang__) && defined(__x86_64__)
    if (!name) return 0;
    if (!std::strcmp(name,"_swift_getObjCClassFromMetadata")) return reinterpret_cast<std::uintptr_t>(&lb_swift::objcClass);
    if (!std::strcmp(name,"_swift_deletedMethodError")) return reinterpret_cast<std::uintptr_t>(&lb_swift::deleted);
    if (std::strcmp(name,"_swift_once")==0) return reinterpret_cast<std::uintptr_t>(&lb_swift::once);
    if (std::strcmp(name,"_swift_slowAlloc")==0) return reinterpret_cast<std::uintptr_t>(&lb_swift::alloc);
    if (std::strcmp(name,"_swift_slowDealloc")==0) return reinterpret_cast<std::uintptr_t>(&lb_swift::dealloc);
    if (!std::strcmp(name,"_swift_allocObject")) return reinterpret_cast<std::uintptr_t>(&lb_swift::allocObject);
    if (!std::strcmp(name,"_swift_retain")) return reinterpret_cast<std::uintptr_t>(&lb_swift::retainObject);
    if (!std::strcmp(name,"_swift_retain_n")) return reinterpret_cast<std::uintptr_t>(&lb_swift::retainObjectN);
    if (!std::strcmp(name,"_swift_release")) return reinterpret_cast<std::uintptr_t>(&lb_swift::releaseObject);
    if (!std::strcmp(name,"_swift_release_n")) return reinterpret_cast<std::uintptr_t>(&lb_swift::releaseObjectN);
    if (!std::strcmp(name,"_swift_unknownRetain")) return reinterpret_cast<std::uintptr_t>(&lb_swift::retainObject);
    if (!std::strcmp(name,"_swift_unknownRelease")) return reinterpret_cast<std::uintptr_t>(&lb_swift::releaseObject);
    if (!std::strcmp(name,"_swift_isUniquelyReferenced_nonNull_native")) return reinterpret_cast<std::uintptr_t>(&lb_swift::uniquelyReferenced);
    if (!std::strcmp(name,"_swift_allocBox")) return reinterpret_cast<std::uintptr_t>(&lb_swift::allocBox);
    if (!std::strcmp(name,"_swift_deallocClassInstance")) return reinterpret_cast<std::uintptr_t>(&lb_swift::deallocClassInstance);
    if (!std::strcmp(name,"_swift_beginAccess")) return reinterpret_cast<std::uintptr_t>(&lb_swift::beginAccess);
    if (!std::strcmp(name,"_swift_endAccess")) return reinterpret_cast<std::uintptr_t>(&lb_swift::endAccess);
    if (!std::strcmp(name,"_$sSbMa")) return reinterpret_cast<std::uintptr_t>(&lb_swift::boolMetadata);
    if (!std::strcmp(name,"_$sSiMa")) return reinterpret_cast<std::uintptr_t>(&lb_swift::intMetadata);
    if (!std::strcmp(name,"_$sSdMa")) return reinterpret_cast<std::uintptr_t>(&lb_swift::doubleMetadata);
    if (!std::strcmp(name,"_$sSfMa")) return reinterpret_cast<std::uintptr_t>(&lb_swift::floatMetadata);
#endif
    return 0;
}
