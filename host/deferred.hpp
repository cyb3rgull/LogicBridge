#pragma once
// LogicBridge deferred-symbol provider.
//
// The Logic Pro installer does not contain the macOS system frameworks it
// links against (Metal, SwiftUI, CoreML, ...). On Windows those images cannot
// be loaded, so the loader records them as gaps and keeps the ordinal slot
// empty. This provider makes the resulting gap explicit:
//
//   * a missing Objective-C class becomes a registered class object so that
//     messaging it reaches the runtime's normal lookup path and is reported by
//     the strict dispatch diagnostic instead of crashing on a bogus pointer;
//   * a missing function or data import becomes a generated SysV trampoline
//     that prints DEFERRED_SYMBOL_CALLED=<name> and terminates the guest.
//
// Nothing here returns a fabricated success value.
#include <windows.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "darling_windows_objc.h"

namespace lb_deferred {

#if defined(__clang__) && defined(__x86_64__)

inline constexpr std::size_t kStubBytes = 32;
// Logic's dependency graph currently needs more than 22,000 deferred imports
// (Swift standard library, Foundation overlays, system frameworks).
inline constexpr std::size_t kStubArea = 8 * 1024 * 1024;

struct StubState final {
	unsigned char* area = nullptr;
	std::size_t used = 0;
};

inline StubState& State()
{
	static StubState state;
	return state;
}

// Set by the host once the guest stack dumper is available (lb_objc4::DumpGuestStack).
inline void (*g_dump_guest_stack)(const std::uint64_t* sp, std::size_t words, std::uintptr_t pc) = nullptr;

[[noreturn]] __attribute__((sysv_abi)) inline void Trap(const char* symbol)
{
	std::fprintf(stderr, "DEFERRED_SYMBOL_CALLED=%s\n", symbol ? symbol : "(null)");
	if (g_dump_guest_stack != nullptr)
		g_dump_guest_stack(static_cast<const std::uint64_t*>(__builtin_frame_address(0)), 512, 0);
	std::fflush(stderr);
	TerminateProcess(GetCurrentProcess(), 87);
	std::abort();
}

// Returns a stable string that outlives the guest process.
inline const char* InternSymbol(const char* symbol)
{
	const std::size_t length = std::strlen(symbol);
	auto* copy = static_cast<char*>(std::malloc(length + 1));
	if (copy == nullptr) Trap("deferred symbol name allocation failed");
	std::memcpy(copy, symbol, length + 1);
	return copy;
}

// Emits a 22-byte SysV stub:
//   mov rdi, <symbol>   ; argument 0 = diagnostic name
//   mov rax, <Trap>     ; SysV entry point
//   jmp rax
inline std::uintptr_t Stub(const char* symbol)
{
	StubState& state = State();
	if (state.area == nullptr) {
		state.area = static_cast<unsigned char*>(VirtualAlloc(nullptr, kStubArea,
			MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
		if (state.area == nullptr) Trap("deferred stub page allocation failed");
	}
	if (state.used + kStubBytes > kStubArea)
		Trap("deferred stub area exhausted");
	DWORD previous = 0;
	if (!VirtualProtect(state.area, kStubArea, PAGE_EXECUTE_READWRITE, &previous))
		Trap("deferred stub page protection failed");
	unsigned char* code = state.area + state.used;
	state.used += kStubBytes;
	const char* name = InternSymbol(symbol);
	const auto handler = reinterpret_cast<std::uintptr_t>(&Trap);
	code[0] = 0x48;
	code[1] = 0xBF;
	std::memcpy(code + 2, &name, sizeof(name));
	code[10] = 0x48;
	code[11] = 0xB8;
	std::memcpy(code + 12, &handler, sizeof(handler));
	code[20] = 0xFF;
	code[21] = 0xE0;
	std::memset(code + 22, 0xCC, kStubBytes - 22);
	DWORD ignored = 0;
	VirtualProtect(state.area, kStubArea, PAGE_EXECUTE_READ, &ignored);
	return reinterpret_cast<std::uintptr_t>(code);
}

#endif

} // namespace lb_deferred

// Resolves Objective-C class metadata that no loaded image defines. Called
// from darling_windows_host_symbol after the framework providers had their
// chance; a non-zero result means the symbol now names a real class object.
inline std::uintptr_t lb_deferred_symbol(const char* name)
{
#if defined(__clang__) && defined(__x86_64__)
	if (name == nullptr) return 0;
	const char* base = name;
	if (base[0] == '_') ++base;
	constexpr const char* class_prefix = "OBJC_CLASS_$_";
	constexpr const char* metaclass_prefix = "OBJC_METACLASS_$_";
	bool metaclass = false;
	const char* class_name = nullptr;
	if (std::strncmp(base, metaclass_prefix, std::strlen(metaclass_prefix)) == 0) {
		metaclass = true;
		class_name = base + std::strlen(metaclass_prefix);
	} else if (std::strncmp(base, class_prefix, std::strlen(class_prefix)) == 0) {
		class_name = base + std::strlen(class_prefix);
	} else {
		return 0;
	}
	if (class_name == nullptr || *class_name == '\0') return 0;
	Class synthesized = darling_objc_synthesize_class(class_name, metaclass);
	if (synthesized == nullptr) return 0;
	std::fprintf(stderr, "DEFERRED_CLASS=%s%s\n",
		metaclass ? "metaclass:" : "class:", class_name);
	std::fflush(stderr);
	return reinterpret_cast<std::uintptr_t>(synthesized);
#else
	(void)name;
	return 0;
#endif
}
