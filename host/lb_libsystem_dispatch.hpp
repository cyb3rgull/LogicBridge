// LogicBridge: libSystem functions required by libdispatch as a guest library
// (swift-corelibs-libdispatch, built as x86_64 Mach-O, see outputs/LogicBridge/dispatch).
//
//  * kqueue/kevent   - in-process emulation of the Darwin kqueue API with the
//                      filters libdispatch uses: EVFILT_USER, EVFILT_TIMER,
//                      EVFILT_READ, EVFILT_WRITE (fd readiness via the Wintosh
//                      poll implementation). VNODE/PROC/SIGNAL/MACHPORT are
//                      accepted but never fire yet (logged once).
//  * __ulock_wait/__ulock_wake - Darwin's futex, on WaitOnAddress.
//  * sem_init & co.  - unnamed POSIX semaphores on Win32 semaphores (Darwin
//                      does not implement them; libdispatch's POSIX path uses them).
//  * small helpers   - pthread_main_np, syslog, vm_deallocate, __udivti3, ...
//
// Included by platform/darling_windows_stdio.cpp after lb_abi.hpp. All entry
// points are SysV (called directly by guest code). Active only in guest mode
// (LOGICBRIDGE_GUEST_OBJC), like lb_libsystem_objc.hpp.
#pragma once

#if defined(_WIN32) && (defined(__x86_64__) || defined(_M_X64))
#include <windows.h>
#include <synchapi.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <climits>
#include <cstdlib>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#pragma comment(lib, "synchronization.lib")
#define LB_DISPATCH_SYSV __attribute__((sysv_abi))

extern "C" LB_DISPATCH_SYSV int lb_dispatch_vsyslog(int priority, const char* fmt, void* ap);
extern "C" void lb_dispatch_syslog(); // lb_sysv_varargs_x64.S

extern "C" void darling_windows_run_pthread_tls_destructors();
extern "C" void darling_windows_pthread_leave(void* result);

namespace lb_dispatch {
#define LB_SYSV __attribute__((sysv_abi))

// Darwin errno values.
enum : int { kEPERM = 1, kENOENT = 2, kEINTR = 4, kEBADF = 9, kENOMEM = 12, kEFAULT = 14,
	kEINVAL = 22, kEAGAIN = 35, kENOTSUP = 45, kETIMEDOUT = 60 };

inline void SetErrno(int value) { *darling_windows_errno() = value; }

inline bool Trace() { static const bool on = std::getenv("LOGICBRIDGE_TRACE_DISPATCH") != nullptr; return on; }

// ------------------------------------------------------------------ clocks
struct DarwinTimespec { std::int64_t tv_sec; std::int64_t tv_nsec; };

inline std::uint64_t MonotonicNs()
{
	static const std::uint64_t freq = [] { LARGE_INTEGER f; QueryPerformanceFrequency(&f); return static_cast<std::uint64_t>(f.QuadPart); }();
	LARGE_INTEGER c; QueryPerformanceCounter(&c);
	const auto v = static_cast<std::uint64_t>(c.QuadPart);
	return (v / freq) * 1000000000ull + (v % freq) * 1000000000ull / freq;
}

inline std::int64_t WallNs()
{
	FILETIME ft; GetSystemTimePreciseAsFileTime(&ft);
	const std::uint64_t t = (static_cast<std::uint64_t>(ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
	return static_cast<std::int64_t>(t - 116444736000000000ull) * 100;
}

// mach_absolute_time units -> ns, using the host's timebase.
inline std::uint64_t MachToNs(std::uint64_t mach)
{
	static const darling_mach_timebase_info tb = [] {
		darling_mach_timebase_info info{}; darling_windows_mach_timebase_info(&info);
		if (info.numer == 0 || info.denom == 0) { info.numer = 1; info.denom = 1; }
		return info;
	}();
	if (tb.numer == tb.denom) return mach;
	return static_cast<std::uint64_t>(static_cast<long double>(mach) * tb.numer / tb.denom);
}
inline std::uint64_t MachNowNs() { return MachToNs(darling_windows_mach_absolute_time()); }

inline DWORD MsUntil(std::uint64_t deadline_ns, std::uint64_t now_ns)
{
	if (deadline_ns <= now_ns) return 0;
	const std::uint64_t ms = (deadline_ns - now_ns + 999999) / 1000000;
	return ms >= INFINITE ? INFINITE - 1 : static_cast<DWORD>(ms);
}

// ------------------------------------------------------------------ ulock
// __ulock_wait(operation, addr, value, timeout_us); __ulock_wake(operation, addr, wake_value)
constexpr std::uint32_t kUlOpcodeMask = 0xff, kUlCompareAndWait64 = 5, kUlUnfairLock64 = 6;
constexpr std::uint32_t kUlfWakeAll = 0x100, kUlfNoErrno = 0x01000000;

LB_SYSV inline int UlockWait(std::uint32_t op, void* addr, std::uint64_t value, std::uint32_t timeout_us)
{
	const bool no_errno = (op & kUlfNoErrno) != 0;
	if (addr == nullptr) { if (no_errno) return -kEINVAL; SetErrno(kEINVAL); return -1; }
	const std::uint32_t code = op & kUlOpcodeMask;
	const bool wide = code == kUlCompareAndWait64 || code == kUlUnfairLock64;
	std::uint32_t v32 = static_cast<std::uint32_t>(value);
	const DWORD ms = timeout_us == 0 ? INFINITE : static_cast<DWORD>((static_cast<std::uint64_t>(timeout_us) + 999) / 1000);
	const BOOL ok = wide ? WaitOnAddress(addr, &value, 8, ms) : WaitOnAddress(addr, &v32, 4, ms);
	if (!ok && GetLastError() == ERROR_TIMEOUT) {
		if (no_errno) return -kETIMEDOUT;
		SetErrno(kETIMEDOUT); return -1;
	}
	return 0;
}

LB_SYSV inline int UlockWake(std::uint32_t op, void* addr, std::uint64_t)
{
	if (addr == nullptr) { if (op & kUlfNoErrno) return -kEINVAL; SetErrno(kEINVAL); return -1; }
	// Darwin can wake one specific thread (ULF_WAKE_THREAD); waking all is a
	// correct superset because every waiter re-checks its condition.
	if (op & (kUlfWakeAll | 0x200)) WakeByAddressAll(addr); else WakeByAddressSingle(addr);
	return 0;
}

// ------------------------------------------------------------------ semaphores
// Darwin sem_t is an int; it holds 1 + index into this table.
struct SemTable { std::mutex mutex; std::vector<HANDLE> handles; };
inline SemTable& Sems() { static SemTable t; return t; }
inline HANDLE SemHandle(const int* sem)
{
	if (sem == nullptr || *sem <= 0) return nullptr;
	std::lock_guard lock(Sems().mutex);
	const auto index = static_cast<std::size_t>(*sem - 1);
	return index < Sems().handles.size() ? Sems().handles[index] : nullptr;
}

LB_SYSV inline int SemInit(int* sem, int, unsigned value)
{
	if (sem == nullptr || value > static_cast<unsigned>(LONG_MAX)) { SetErrno(kEINVAL); return -1; }
	HANDLE h = CreateSemaphoreW(nullptr, static_cast<LONG>(value), LONG_MAX, nullptr);
	if (h == nullptr) { SetErrno(kENOMEM); return -1; }
	std::lock_guard lock(Sems().mutex);
	auto& v = Sems().handles;
	for (std::size_t i = 0; i < v.size(); ++i)
		if (v[i] == nullptr) { v[i] = h; *sem = static_cast<int>(i + 1); return 0; }
	v.push_back(h); *sem = static_cast<int>(v.size());
	return 0;
}

LB_SYSV inline int SemDestroy(int* sem)
{
	if (sem == nullptr || *sem <= 0) { SetErrno(kEINVAL); return -1; }
	std::lock_guard lock(Sems().mutex);
	const auto index = static_cast<std::size_t>(*sem - 1);
	if (index >= Sems().handles.size() || Sems().handles[index] == nullptr) { SetErrno(kEINVAL); return -1; }
	CloseHandle(Sems().handles[index]); Sems().handles[index] = nullptr; *sem = 0;
	return 0;
}

LB_SYSV inline int SemPost(int* sem)
{
	HANDLE h = SemHandle(sem);
	if (h == nullptr) { SetErrno(kEINVAL); return -1; }
	return ReleaseSemaphore(h, 1, nullptr) ? 0 : (SetErrno(kEINVAL), -1);
}

inline int SemWaitMs(int* sem, DWORD ms)
{
	HANDLE h = SemHandle(sem);
	if (h == nullptr) { SetErrno(kEINVAL); return -1; }
	const DWORD r = WaitForSingleObject(h, ms);
	if (r == WAIT_OBJECT_0) return 0;
	SetErrno(r == WAIT_TIMEOUT ? kETIMEDOUT : kEINVAL);
	return -1;
}
LB_SYSV inline int SemWait(int* sem) { return SemWaitMs(sem, INFINITE); }
LB_SYSV inline int SemTrywait(int* sem)
{
	const int r = SemWaitMs(sem, 0);
	if (r != 0 && *darling_windows_errno() == kETIMEDOUT) SetErrno(kEAGAIN);
	return r;
}
LB_SYSV inline int SemTimedwait(int* sem, const DarwinTimespec* abstime)
{
	if (abstime == nullptr) { SetErrno(kEINVAL); return -1; }
	const std::int64_t target = abstime->tv_sec * 1000000000ll + abstime->tv_nsec;
	const std::int64_t now = WallNs();
	const DWORD ms = target <= now ? 0 : static_cast<DWORD>(std::min<std::int64_t>((target - now + 999999) / 1000000, INFINITE - 1));
	return SemWaitMs(sem, ms);
}

// ------------------------------------------------------------------ kqueue
extern "C" int darling_windows_dispatch_poll_descriptor(int descriptor, int writable, std::uint64_t* data);
struct DKevent {
	std::uint64_t ident; std::int16_t filter; std::uint16_t flags; std::uint32_t fflags;
	std::int64_t data; void* udata;
};
static_assert(sizeof(DKevent) == 32, "Darwin struct kevent is 32 bytes on x86_64");

enum : std::int16_t { kFiltRead = -1, kFiltWrite = -2, kFiltAio = -3, kFiltVnode = -4, kFiltProc = -5,
	kFiltSignal = -6, kFiltTimer = -7, kFiltMachport = -8, kFiltFs = -9, kFiltUser = -10, kFiltVm = -12,
	kFiltExcept = -15 };
enum : std::uint16_t { kEvAdd = 0x1, kEvDelete = 0x2, kEvEnable = 0x4, kEvDisable = 0x8, kEvOneshot = 0x10,
	kEvClear = 0x20, kEvReceipt = 0x40, kEvDispatch = 0x80, kEvUdataSpecific = 0x100, kEvError = 0x4000,
	kEvEof = 0x8000 };
// EVFILT_TIMER fflags
enum : std::uint32_t { kNoteSeconds = 0x1, kNoteUseconds = 0x2, kNoteNseconds = 0x4, kNoteAbsolute = 0x8,
	kNoteMachContinuous = 0x80, kNoteMachtime = 0x100 };
// EVFILT_USER fflags
enum : std::uint32_t { kNoteTrigger = 0x01000000, kNoteFfand = 0x40000000, kNoteFfor = 0x80000000,
	kNoteFfcopy = 0xc0000000, kNoteFfctrlMask = 0xc0000000, kNoteFflagsMask = 0x00ffffff };

struct Knote {
	DKevent kev{};             // registration (ident/filter/flags/fflags/data/udata)
	bool enabled = true;
	bool active = false;        // USER: triggered; TIMER: expirations pending
	std::uint32_t user_fflags = 0;
	std::int64_t pending = 0;   // TIMER expiration count
	std::uint64_t deadline = 0; // TIMER: monotonic ns of next expiry (0 = none)
	std::uint64_t period = 0;   // TIMER: ns, 0 = one shot
	bool fd_suppressed = false; // READ/WRITE with EV_CLEAR: delivered, wait for re-arm
	std::int64_t fd_bytes = 1;  // READ: how many bytes wait
};

struct Kqueue {
	std::mutex mutex;
	std::condition_variable_any cv;
	std::vector<Knote> knotes;
	std::uint64_t generation = 0;
};

struct KqTable { std::mutex mutex; std::unordered_map<int, std::shared_ptr<Kqueue>> map; int next = 0x7ff00000; };
inline KqTable& Kqs() { static KqTable t; return t; }
inline std::shared_ptr<Kqueue> FindKq(int fd)
{
	std::lock_guard lock(Kqs().mutex);
	auto it = Kqs().map.find(fd);
	return it == Kqs().map.end() ? nullptr : it->second;
}

LB_SYSV inline int KqueueCreate()
{
	auto kq = std::make_shared<Kqueue>();
	std::lock_guard lock(Kqs().mutex);
	const int fd = Kqs().next++;
	Kqs().map.emplace(fd, std::move(kq));
	if (Trace()) std::fprintf(stderr, "LB_KQUEUE fd=0x%x\n", fd);
	return fd;
}

inline bool SameKnote(const Knote& k, const DKevent& e)
{
	if (k.kev.ident != e.ident || k.kev.filter != e.filter) return false;
	if ((k.kev.flags & kEvUdataSpecific) || (e.flags & kEvUdataSpecific)) return k.kev.udata == e.udata;
	return true;
}

inline void ArmTimer(Knote& k, std::uint64_t now)
{
	const std::uint32_t ff = k.kev.fflags;
	std::uint64_t amount = static_cast<std::uint64_t>(k.kev.data < 0 ? 0 : k.kev.data);
	k.pending = 0; k.active = false; k.period = 0;
	if (ff & kNoteMachtime) {
		const std::uint64_t ns = MachToNs(amount);
		if (ff & kNoteAbsolute) { const std::uint64_t mach_now = MachNowNs(); k.deadline = now + (ns > mach_now ? ns - mach_now : 0); }
		else { k.deadline = now + ns; k.period = ns; }
	} else {
		std::uint64_t ns = amount;
		if (ff & kNoteSeconds) ns = amount * 1000000000ull;
		else if (ff & kNoteUseconds) ns = amount * 1000ull;
		else if (!(ff & kNoteNseconds)) ns = amount * 1000000ull; // default: milliseconds
		if (ff & kNoteAbsolute) {
			const std::int64_t wall = WallNs();
			k.deadline = now + (static_cast<std::int64_t>(ns) > wall ? static_cast<std::uint64_t>(static_cast<std::int64_t>(ns) - wall) : 0);
		} else { k.deadline = now + ns; k.period = ns; }
	}
	if (k.kev.flags & kEvOneshot) k.period = 0;
	if (k.deadline == 0) k.deadline = 1; // 0 means "no deadline"; fire at once
	if (Trace())
		std::fprintf(stderr, "LB_KEVENT_TIMER ident=0x%llx fflags=0x%x in_ms=%lld period_ms=%lld mach_now_ns=%llu\n",
			static_cast<unsigned long long>(k.kev.ident), ff,
			static_cast<long long>((static_cast<long long>(k.deadline) - static_cast<long long>(now)) / 1000000),
			static_cast<long long>(k.period / 1000000), static_cast<unsigned long long>(MachNowNs()));
}

inline void LogUnsupported(std::int16_t filter)
{
	static std::atomic<std::uint32_t> seen{0};
	const std::uint32_t bit = 1u << (static_cast<unsigned>(-filter) & 31);
	if ((seen.fetch_or(bit) & bit) == 0)
		std::fprintf(stderr, "LB_KEVENT_UNSUPPORTED_FILTER filter=%d (registered, never fires)\n", filter);
}

// Applies one change; returns 0 or a Darwin errno.
inline int ApplyChange(Kqueue& kq, const DKevent& e, std::uint64_t now)
{
	auto it = std::find_if(kq.knotes.begin(), kq.knotes.end(), [&](const Knote& k) { return SameKnote(k, e); });
	if (e.flags & kEvDelete) {
		if (it == kq.knotes.end()) return kENOENT;
		kq.knotes.erase(it);
		return 0;
	}
	if (it == kq.knotes.end()) {
		if (!(e.flags & kEvAdd)) return kENOENT;
		switch (e.filter) {
		case kFiltRead: case kFiltWrite: case kFiltTimer: case kFiltUser: break;
		case kFiltVnode: case kFiltProc: case kFiltSignal: case kFiltMachport: case kFiltVm: case kFiltFs: case kFiltExcept:
			LogUnsupported(e.filter); break;
		default: return kEINVAL;
		}
		kq.knotes.emplace_back();
		it = kq.knotes.end() - 1;
		it->kev = e;
		it->kev.flags &= static_cast<std::uint16_t>(~(kEvAdd | kEvReceipt | kEvEnable | kEvDisable | kEvError | kEvEof));
		it->user_fflags = e.filter == kFiltUser ? (e.fflags & kNoteFflagsMask) : 0;
		if (e.filter == kFiltTimer) ArmTimer(*it, now);
	} else if (e.flags & kEvAdd) {
		// Re-registration updates the filter parameters (and udata).
		const std::uint16_t keep = static_cast<std::uint16_t>(e.flags & (kEvOneshot | kEvClear | kEvDispatch | kEvUdataSpecific));
		it->kev.flags = keep;
		it->kev.udata = e.udata;
		if (e.filter != kFiltUser) { it->kev.fflags = e.fflags; it->kev.data = e.data; }
		if (e.filter == kFiltTimer) ArmTimer(*it, now);
		it->fd_suppressed = false;
	}
	Knote& k = *it;
	if (e.flags & kEvDisable) k.enabled = false;
	if (e.flags & (kEvEnable | kEvAdd)) { if (!(e.flags & kEvDisable)) { k.enabled = true; k.fd_suppressed = false; } }
	if (e.filter == kFiltUser) {
		const std::uint32_t ctl = e.fflags & kNoteFfctrlMask, bits = e.fflags & kNoteFflagsMask;
		if (ctl == kNoteFfand) k.user_fflags &= bits;
		else if (ctl == kNoteFfor) k.user_fflags |= bits;
		else if (ctl == kNoteFfcopy) k.user_fflags = bits;
		if (e.fflags & kNoteTrigger) k.active = true;
		if (!(e.flags & kEvAdd) && e.data) k.kev.data = e.data;
	}
	return 0;
}

// Collects ready events (kq.mutex held). Returns number written; sets *next_deadline.
inline int Collect(Kqueue& kq, DKevent* out, int max, std::uint64_t now, std::uint64_t* next_deadline, bool* has_fd)
{
	int n = 0;
	*has_fd = false;
	std::vector<darling::windows_host::darling_pollfd> polls;
	std::vector<std::size_t> poll_index;
	for (std::size_t i = 0; i < kq.knotes.size(); ++i) {
		Knote& k = kq.knotes[i];
		if (k.kev.filter == kFiltTimer && k.deadline != 0) {
			if (k.deadline <= now) {
				if (k.period) {
					const std::uint64_t missed = (now - k.deadline) / k.period + 1;
					k.pending += static_cast<std::int64_t>(missed);
					k.deadline += missed * k.period;
				} else { k.pending += 1; k.deadline = 0; }
				k.active = true;
			}
			if (k.deadline != 0 && (*next_deadline == 0 || k.deadline < *next_deadline)) *next_deadline = k.deadline;
		}
		if ((k.kev.filter == kFiltRead || k.kev.filter == kFiltWrite) && k.enabled && !k.fd_suppressed) {
			darling::windows_host::darling_pollfd p{};
			p.fd = static_cast<int>(k.kev.ident);
			p.events = k.kev.filter == kFiltRead ? 0x0001 : 0x0004;
			polls.push_back(p); poll_index.push_back(i);
		}
	}
	if (!polls.empty()) {
		*has_fd = true;
		if (darling_windows_poll(polls.data(), polls.size(), 0) > 0) {
			for (std::size_t j = 0; j < polls.size(); ++j) {
				if (polls[j].revents == 0) continue;
				Knote& k = kq.knotes[poll_index[j]];
				k.active = true;
				k.pending = (polls[j].revents & 0x0010) ? kEvEof : 0; // reuse as EOF marker
				k.fd_bytes = 1;
				if (k.kev.filter == kFiltRead) {
					std::uint64_t bytes = 1;
					if ((polls[j].revents & 0x0001) == 0) k.fd_bytes = 0; // closed and empty
					else if (darling_windows_dispatch_poll_descriptor(polls[j].fd, 0, &bytes) > 0) k.fd_bytes = static_cast<std::int64_t>(bytes);
				}
			}
		}
	}
	for (std::size_t i = 0; i < kq.knotes.size() && n < max;) {
		Knote& k = kq.knotes[i];
		if (!k.enabled || !k.active) { ++i; continue; }
		DKevent ev = k.kev;
		ev.flags = static_cast<std::uint16_t>(k.kev.flags & (kEvOneshot | kEvClear | kEvDispatch | kEvUdataSpecific));
		switch (k.kev.filter) {
		case kFiltUser: ev.fflags = k.user_fflags; break;
		case kFiltTimer: ev.data = k.pending; break;
		case kFiltRead: case kFiltWrite:
			ev.data = k.fd_bytes;
			if (k.pending == kEvEof) ev.flags |= kEvEof;
			break;
		default: break;
		}
		out[n++] = ev;
		if (k.kev.flags & kEvOneshot) { kq.knotes.erase(kq.knotes.begin() + static_cast<std::ptrdiff_t>(i)); continue; }
		if (k.kev.flags & kEvDispatch) k.enabled = false;
		switch (k.kev.filter) {
		case kFiltUser:
			if (k.kev.flags & kEvClear) { k.active = false; k.user_fflags = 0; }
			break;
		case kFiltTimer: k.pending = 0; k.active = false; break;
		case kFiltRead: case kFiltWrite:
			k.active = false; k.pending = 0;
			if (k.kev.flags & kEvClear) k.fd_suppressed = true;
			break;
		default: k.active = false; break;
		}
		++i;
	}
	return n;
}

LB_SYSV inline int Kevent(int kqfd, const DKevent* changes, int nchanges, DKevent* events, int nevents,
	const DarwinTimespec* timeout)
{
	auto kq = FindKq(kqfd);
	if (kq == nullptr) { SetErrno(kEBADF); return -1; }
	if (nchanges < 0 || nevents < 0) { SetErrno(kEINVAL); return -1; }
	std::unique_lock lock(kq->mutex);
	std::uint64_t now = MonotonicNs();
	int written = 0;
	for (int i = 0; i < nchanges; ++i) {
		const int err = ApplyChange(*kq, changes[i], now);
		if (Trace())
			std::fprintf(stderr, "LB_KEVENT_CHANGE kq=0x%x ident=0x%llx filter=%d flags=0x%x fflags=0x%x data=%lld udata=%p err=%d\n",
				kqfd, static_cast<unsigned long long>(changes[i].ident), changes[i].filter, changes[i].flags,
				changes[i].fflags, static_cast<long long>(changes[i].data), changes[i].udata, err);
		if ((err != 0 || (changes[i].flags & kEvReceipt)) ) {
			if (written < nevents) {
				events[written] = changes[i];
				events[written].flags = static_cast<std::uint16_t>(changes[i].flags | kEvError);
				events[written].data = err;
				++written;
			} else if (err != 0) {
				SetErrno(err);
				kq->generation++; kq->cv.notify_all();
				return -1;
			}
		}
	}
	if (nchanges > 0) { kq->generation++; kq->cv.notify_all(); }
	if (written > 0 || nevents == 0) return written;

	const bool forever = timeout == nullptr;
	const std::uint64_t until = forever ? 0 :
		now + static_cast<std::uint64_t>(timeout->tv_sec < 0 ? 0 : timeout->tv_sec) * 1000000000ull +
			static_cast<std::uint64_t>(timeout->tv_nsec < 0 ? 0 : timeout->tv_nsec);
	for (;;) {
		now = MonotonicNs();
		std::uint64_t next = 0; bool has_fd = false;
		const int n = Collect(*kq, events, nevents, now, &next, &has_fd);
		if (n > 0) return n;
		if (!forever && now >= until) return 0;
		std::uint64_t wake = forever ? 0 : until;
		if (next != 0 && (wake == 0 || next < wake)) wake = next;
		DWORD ms = wake == 0 ? INFINITE : MsUntil(wake, now);
		if (has_fd && (ms == INFINITE || ms > 5)) ms = 5; // fd readiness is polled
		const std::uint64_t gen = kq->generation;
		if (ms == INFINITE) kq->cv.wait(lock, [&] { return kq->generation != gen; });
		else if (ms > 0) kq->cv.wait_for(lock, std::chrono::milliseconds(ms), [&] { return kq->generation != gen; });
	}
}

// ------------------------------------------------------------------ misc
// The guest's main thread: the thread that enters the guest entry point
// (lb_cf::SetArguments updates it); defaults to the thread of static init.
inline DWORD g_main_thread_id = GetCurrentThreadId();

LB_SYSV inline int PthreadMainNp() { return GetCurrentThreadId() == g_main_thread_id ? 1 : 0; }
LB_SYSV inline void* PthreadGetStackaddrNp(void*)
{
	ULONG_PTR low = 0, high = 0; GetCurrentThreadStackLimits(&low, &high);
	return reinterpret_cast<void*>(high);
}
LB_SYSV inline int PthreadSetschedparam(void*, int, const void*) { return 0; }
// Darwin pthread_exit runs the thread's TSD destructors. When the main thread
// leaves (dispatch_main does that), the process keeps running until exit():
// libdispatch's destructor then turns the main queue into an ordinary serial
// queue. Windows would report the guest as finished, so the main thread parks.
[[noreturn]] LB_SYSV inline void PthreadExit(void* result)
{
	if (GetCurrentThreadId() == g_main_thread_id) {
		darling_windows_run_pthread_tls_destructors();
		for (;;) Sleep(INFINITE);
	}
	darling_windows_pthread_leave(result); // R540: who joins the thread gets its result
	ExitThread(0);
}
LB_SYSV inline int Sigsuspend(const void*) { for (;;) Sleep(INFINITE); }
LB_SYSV inline void BlockUseRR2(const void*) {}
LB_SYSV inline int Atoi(const char* s) { return s ? std::atoi(s) : 0; }
LB_SYSV inline std::size_t StrlcpyChk(char* dst, const char* src, std::size_t size, std::size_t dstlen)
{
	if (size > dstlen) { std::fprintf(stderr, "LB_STRLCPY_CHK overflow\n"); std::abort(); }
	const std::size_t len = std::strlen(src);
	if (size != 0) { const std::size_t c = len >= size ? size - 1 : len; std::memcpy(dst, src, c); dst[c] = 0; }
	return len;
}
LB_SYSV inline int VmDeallocate(std::uint32_t, std::uintptr_t address, std::size_t size)
{
	if (address == 0 || size == 0) return 0;
	MEMORY_BASIC_INFORMATION mbi{};
	if (VirtualQuery(reinterpret_cast<void*>(address), &mbi, sizeof(mbi)) && mbi.AllocationBase == reinterpret_cast<void*>(address))
		return VirtualFree(reinterpret_cast<void*>(address), 0, MEM_RELEASE) ? 0 : 1;
	return VirtualFree(reinterpret_cast<void*>(address), size, MEM_DECOMMIT) ? 0 : 1;
}
[[noreturn]] LB_SYSV inline void UnwindResume(void*)
{
	std::fprintf(stderr, "LB_UNWIND_RESUME: C++/ObjC exception propagation through guest frames is not implemented\n");
	std::fflush(stderr);
	std::abort();
}

// compiler-rt: unsigned 128-bit division (SysV passes/returns __int128 in register pairs).
LB_SYSV inline unsigned __int128 Udivti3(unsigned __int128 n, unsigned __int128 d)
{
	if (d == 0) return 0;
	const std::uint64_t dh = static_cast<std::uint64_t>(d >> 64), nh = static_cast<std::uint64_t>(n >> 64);
	if (dh == 0 && nh == 0) return static_cast<std::uint64_t>(n) / static_cast<std::uint64_t>(d);
	unsigned __int128 q = 0, r = 0;
	for (int i = 127; i >= 0; --i) {
		r = (r << 1) | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= static_cast<unsigned __int128>(1) << i; }
	}
	return q;
}

inline std::size_t* VmPageSize() { static std::size_t v = 4096; return &v; }

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strcmp(n, "vm_page_size") == 0) return reinterpret_cast<std::uintptr_t>(VmPageSize());
	struct Entry { const char* name; std::uintptr_t address; };
	static const Entry entries[] = {
		{"kqueue", reinterpret_cast<std::uintptr_t>(&KqueueCreate)},
		{"kevent", reinterpret_cast<std::uintptr_t>(&Kevent)},
		{"ulock_wait", reinterpret_cast<std::uintptr_t>(&UlockWait)},
		{"ulock_wake", reinterpret_cast<std::uintptr_t>(&UlockWake)},
		{"sem_init", reinterpret_cast<std::uintptr_t>(&SemInit)},
		{"sem_destroy", reinterpret_cast<std::uintptr_t>(&SemDestroy)},
		{"sem_post", reinterpret_cast<std::uintptr_t>(&SemPost)},
		{"sem_wait", reinterpret_cast<std::uintptr_t>(&SemWait)},
		{"sem_trywait", reinterpret_cast<std::uintptr_t>(&SemTrywait)},
		{"sem_timedwait", reinterpret_cast<std::uintptr_t>(&SemTimedwait)},
		{"pthread_main_np", reinterpret_cast<std::uintptr_t>(&PthreadMainNp)},
		{"pthread_get_stackaddr_np", reinterpret_cast<std::uintptr_t>(&PthreadGetStackaddrNp)},
		{"pthread_setschedparam", reinterpret_cast<std::uintptr_t>(&PthreadSetschedparam)},
		{"pthread_exit", reinterpret_cast<std::uintptr_t>(&PthreadExit)},
		{"sigsuspend", reinterpret_cast<std::uintptr_t>(&Sigsuspend)},
		{"atoi", reinterpret_cast<std::uintptr_t>(&Atoi)},
		{"strlcpy_chk", reinterpret_cast<std::uintptr_t>(&StrlcpyChk)},
		{"vm_deallocate", reinterpret_cast<std::uintptr_t>(&VmDeallocate)},
		{"Unwind_Resume", reinterpret_cast<std::uintptr_t>(&UnwindResume)},
		{"udivti3", reinterpret_cast<std::uintptr_t>(&Udivti3)},
		{"syslog$DARWIN_EXTSN", reinterpret_cast<std::uintptr_t>(&lb_dispatch_syslog)},
		{"syslog", reinterpret_cast<std::uintptr_t>(&lb_dispatch_syslog)},
		{"vsyslog", reinterpret_cast<std::uintptr_t>(&lb_dispatch_vsyslog)},
	};
	for (const auto& entry : entries)
		if (std::strcmp(n, entry.name) == 0) return entry.address;
	return 0;
}

#undef LB_SYSV
} // namespace lb_dispatch

extern "C" LB_DISPATCH_SYSV int lb_dispatch_vsyslog(int priority, const char* fmt, void* ap)
{
	const std::string text = lb_abi::Format(fmt, static_cast<lb_abi::SysvVaList*>(ap));
	std::fprintf(stderr, "LB_SYSLOG[%d] %s\n", priority & 7, text.c_str());
	std::fflush(stderr);
	return 0;
}
#else
namespace lb_dispatch { inline std::uintptr_t Resolve(const char*) { return 0; } }
#endif
