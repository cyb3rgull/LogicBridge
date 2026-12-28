#pragma once
// LogicBridge: Darwin-ABI Mach port calls for the guest system libraries
// (Apple's CoreFoundation run loop, libdispatch's main-queue port), on top of
// Wintosh's Mach IPC emulation (abi/darling_windows_mach.cpp). Wintosh's own
// mach_port_allocate takes no right argument; Darwin's does.
#include <cstdint>
#include <cstring>
#include <mutex>
#include <unordered_set>

namespace lb_mach {
#define LB_SYSV __attribute__((sysv_abi))
using port_t = std::uint32_t;
using kr_t = int;
enum : std::uint32_t { kRightSend = 0, kRightReceive = 1, kRightSendOnce = 2, kRightPortSet = 3, kRightDeadName = 4 };

inline std::mutex& SetsMutex() { static std::mutex m; return m; }
inline std::unordered_set<port_t>& Sets() { static std::unordered_set<port_t> s; return s; }
inline bool IsSet(port_t name) { std::lock_guard l(SetsMutex()); return Sets().count(name) != 0; }

LB_SYSV inline kr_t PortAllocate(port_t task, std::uint32_t right, port_t* name)
{
	if (name == nullptr) return 4;
	if (right == kRightPortSet) {
		const kr_t r = darling_windows_mach_port_set_allocate(task, name);
		if (r == 0) { std::lock_guard l(SetsMutex()); Sets().insert(*name); }
		return r;
	}
	if (right == kRightReceive) return darling_windows_mach_port_allocate(task, name);
	return 4; // dead names / send-once rights are not allocated directly here
}
LB_SYSV inline kr_t PortInsertMember(port_t task, port_t member, port_t set) { return darling_windows_mach_port_move_member(task, member, set); }
LB_SYSV inline kr_t PortExtractMember(port_t task, port_t member, port_t set) { return darling_windows_mach_port_remove_member(task, member, set); }
LB_SYSV inline kr_t PortMoveMember(port_t task, port_t member, port_t set) { return darling_windows_mach_port_move_member(task, member, set); }
LB_SYSV inline kr_t PortDestroy(port_t task, port_t name)
{
	if (IsSet(name)) {
		{ std::lock_guard l(SetsMutex()); Sets().erase(name); }
		return darling_windows_mach_port_set_destroy(task, name);
	}
	return darling_windows_mach_port_destroy(task, name);
}
LB_SYSV inline kr_t PortModRefs(port_t task, port_t name, std::uint32_t right, std::int32_t delta)
{
	if (right == kRightPortSet) return delta < 0 ? PortDestroy(task, name) : 0;
	return darling_windows_mach_port_mod_refs(task, name, right, delta);
}
// mach_port_construct(task, options, context, name): receive right, optional send right.
struct PortOptions { std::uint32_t flags; std::uint32_t qlimit; std::uint64_t reserved[2]; };
LB_SYSV inline kr_t PortConstruct(port_t task, const PortOptions* options, std::uint64_t, port_t* name)
{
	const kr_t r = PortAllocate(task, kRightReceive, name);
	if (r == 0 && options != nullptr && (options->flags & 0x10 /* MPO_INSERT_SEND_RIGHT */))
		return darling_windows_mach_port_insert_right(task, *name, *name, 20 /* MACH_MSG_TYPE_MAKE_SEND */);
	return r;
}
LB_SYSV inline kr_t PortDestruct(port_t task, port_t name, std::int32_t, std::uint64_t) { return PortDestroy(task, name); }
// mach_msg: voucher, importance and QoS options have no meaning without a Mach
// kernel; Wintosh's emulation rejects unknown options, so they are dropped.
LB_SYSV inline kr_t MachMsg(void* msg, std::uint32_t option, std::uint32_t send_size, std::uint32_t rcv_size,
	port_t rcv_name, std::uint32_t timeout, port_t notify)
{
	constexpr std::uint32_t kIgnored = 0x20 /* SEND_OVERRIDE */ | 0x800 /* RCV_VOUCHER */ | 0x4000 /* RCV_SYNC_WAIT */ |
		0x40000 /* SEND_NOIMPORTANCE */ | 0x80000 /* SEND_IMPORTANCE */ | 0x100000 /* SEND_SYNC_OVERRIDE */ |
		0x200000 /* SEND_PROPAGATE_QOS */;
	// Darwin MACH_RCV_LARGE 0x4 / MACH_RCV_LARGE_IDENTITY 0x8 are 0x1000 / 0x2000 in Wintosh.
	std::uint32_t translated = option & ~kIgnored & ~std::uint32_t{0xC};
	if (option & 0x4) translated |= 0x1000;
	if (option & 0x8) translated |= 0x2000;
	kr_t r = darling_windows_mach_msg(static_cast<darling_mach_msg_header*>(msg), translated,
		send_size, rcv_size, rcv_name, timeout, notify);
	if (r == 268) return 0x10004003; // Wintosh receive timeout -> MACH_RCV_TIMED_OUT
	// Wintosh's "send queue full" (0x10004002, its own code) after the send's timeout ran out is Darwin's
	// MACH_SEND_TIMED_OUT. CFRunLoopWakeUp sends to the run loop's wake-up port with a zero timeout and treats any
	// other result as fatal (CRASH "Unable to send message to wake up port"): a pending wake-up is the normal case.
	if (r == 0x10004002 && (option & 0x1 /* MACH_SEND_MSG */) && (option & 0x10 /* MACH_SEND_TIMEOUT */)) return 0x10000004;
	static const bool trace = std::getenv("LOGICBRIDGE_TRACE_MACH") != nullptr;
	if (trace && r != 0 && r != 0x10004003)
		std::fprintf(stderr, "LB_MACH_MSG option=0x%x send=%u rcv=%u rcv_name=%u timeout=%u -> 0x%x\n",
			option, send_size, rcv_size, rcv_name, timeout, static_cast<unsigned>(r));
	return r;
}
// Vouchers (importance donation) do not exist here.
// Darwin's mach_port_type bits (MACH_PORT_TYPE(right) = 1 << (right + 16)); Wintosh reports its own 1/2/4.
LB_SYSV inline kr_t PortType(port_t task, port_t name, std::uint32_t* type)
{
	if (type == nullptr) return 4;
	if (IsSet(name)) { *type = 0x80000u; return 0; }
	std::uint32_t own = 0;
	const kr_t r = darling_windows_mach_port_type(task, name, &own);
	if (r != 0) { *type = 0; return r; }
	*type = ((own & darling_mach_port_type_send) ? 0x10000u : 0u) |
		((own & darling_mach_port_type_receive) ? 0x20000u : 0u) |
		((own & darling_mach_port_type_send_once) ? 0x40000u : 0u);
	return 0;
}
LB_SYSV inline void* VoucherMachMsgAdopt(void*) { return reinterpret_cast<void*>(~std::uintptr_t{0}); }
LB_SYSV inline void VoucherMachMsgRevert(void*) {}
inline port_t g_task_self = 0;

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strcmp(n, "mach_task_self_") == 0) {
		g_task_self = darling_windows_mach_task_self();
		return reinterpret_cast<std::uintptr_t>(&g_task_self);
	}
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("mach_msg", MachMsg), LB_E("mach_port_allocate", PortAllocate), LB_E("mach_port_insert_member", PortInsertMember),
		LB_E("mach_port_extract_member", PortExtractMember), LB_E("mach_port_move_member", PortMoveMember),
		LB_E("mach_port_destroy", PortDestroy), LB_E("mach_port_mod_refs", PortModRefs),
		LB_E("mach_port_construct", PortConstruct), LB_E("mach_port_destruct", PortDestruct),
		LB_E("mach_port_type", PortType), LB_E("voucher_mach_msg_adopt", VoucherMachMsgAdopt), LB_E("voucher_mach_msg_revert", VoucherMachMsgRevert),
	};
#undef LB_E
	for (const auto& e : entries)
		if (std::strcmp(n, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_mach
