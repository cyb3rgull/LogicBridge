#pragma once
// LogicBridge: libSystem pieces Apple's CoreFoundation (darling-corefoundation)
// needs beyond lb_libsystem_cf/libc: Mach timers (mk_timer, the CFRunLoop timer
// source), OSAtomic/OSSpinLock, uuid, *_chk, Mach port queries, file attribute
// calls, and an in-process libxpc object model (no XPC services exist: every
// connection reports XPC_ERROR_CONNECTION_INVALID).
#include <atomic>
#include <cstdint>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <string>
#include <string>
#include <vector>

extern "C" std::uint64_t darling_windows_mach_absolute_time();
extern "C" int darling_windows_mach_port_debug(std::uint32_t name, char* out, std::size_t size);

// Defined by the including Wintosh translation unit.
namespace { std::uintptr_t GuestLaunchImageSymbol(const char* symbol); }

namespace lb_darwin {
#define LB_SYSV __attribute__((sysv_abi))
using port_t = std::uint32_t;

// ------------------------------------------------------------ mk_timer
// One high-resolution waitable timer per live Mach timer, with the original
// timer-queue fallback. Public deadlines remain Mach/QPC nanoseconds.
struct MkTimer {
    std::mutex operation;
    HANDLE legacy = nullptr;
    HANDLE high_timer = nullptr;
    PTP_WAIT high_wait = nullptr;
    bool tried_high = false;
    bool using_high = false;
    std::uint64_t armed_for = 0;
    std::uint64_t fired_at = 0;
    int last_send = -1;
};

// Host callbacks may still be executing during process teardown. Explicit
// Mach timer destruction drains and releases all of its native resources.
inline std::mutex& TimerMutex() { static auto* mutex = new std::mutex; return *mutex; }
inline std::map<port_t, std::shared_ptr<MkTimer>>& Timers() {
    static auto* timers = new std::map<port_t, std::shared_ptr<MkTimer>>;
    return *timers;
}
inline std::shared_ptr<MkTimer> FindTimer(port_t port)
{
    std::lock_guard lock(TimerMutex());
    auto it = Timers().find(port);
    return it != Timers().end() ? it->second : nullptr;
}
inline bool CurrentTimerLocked(port_t port, const std::shared_ptr<MkTimer>& timer)
{
    auto it = Timers().find(port);
    return it != Timers().end() && it->second == timer;
}

inline void SendWake(port_t port)
{
    struct { darling_mach_msg_header h; std::uint64_t fire; } msg{};
    msg.h.msgh_bits = 19; // MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0)
    msg.h.msgh_size = sizeof(msg);
    msg.h.msgh_remote_port = port;
    msg.fire = darling_windows_mach_absolute_time();
    const int result = darling_windows_mach_msg(&msg.h, 0x1 | 0x10 /* SEND_MSG|SEND_TIMEOUT */,
        sizeof(msg), 0, 0, 0, 0);
    static const bool trace = std::getenv("LB_TRACE_MKTIMER") != nullptr;
    if (trace || (result != 0 && result != 0x10004002))
        std::fprintf(stderr, "LB_MKTIMER fire port %u -> send 0x%x\n", port, static_cast<unsigned>(result));
    if (trace) {
        std::lock_guard lock(TimerMutex());
        auto it = Timers().find(port);
        if (it != Timers().end()) {
            it->second->fired_at = msg.fire;
            it->second->last_send = result;
        }
    }
}

inline VOID CALLBACK LegacyTimerFired(PVOID parameter, BOOLEAN);
inline VOID CALLBACK HighTimerFired(PTP_CALLBACK_INSTANCE, PVOID parameter, PTP_WAIT, TP_WAIT_RESULT);

inline DWORD TimerMilliseconds(std::uint64_t deadline, std::uint64_t now)
{
    const std::uint64_t remaining = deadline > now ? deadline - now : 0;
    const std::uint64_t milliseconds = remaining / 1000000 + (remaining % 1000000 != 0);
    return static_cast<DWORD>((std::min)(milliseconds, std::uint64_t{0x7fffffff}));
}
inline bool ScheduleLegacyLocked(port_t port, MkTimer& timer, std::uint64_t now)
{
    const DWORD ms = TimerMilliseconds(timer.armed_for, now);
    timer.using_high = false;
    HANDLE scheduled = nullptr;
    if (!CreateTimerQueueTimer(&scheduled, nullptr, &LegacyTimerFired,
        reinterpret_cast<PVOID>(static_cast<std::uintptr_t>(port)), ms, 0,
        WT_EXECUTEINTIMERTHREAD | WT_EXECUTEONLYONCE)) {
        // This is the final scheduling route. An output handle is defined
        // only on success, and no callback exists for a failed arm.
        timer.legacy = nullptr;
        timer.armed_for = 0;
        return false;
    }
    timer.legacy = scheduled;
    return true;
}
inline bool ScheduleLocked(port_t port, MkTimer& timer, std::uint64_t now)
{
    if (!timer.tried_high) {
        timer.tried_high = true;
        timer.high_timer = CreateWaitableTimerExW(nullptr, nullptr,
            CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
        if (timer.high_timer) {
            timer.high_wait = CreateThreadpoolWait(&HighTimerFired,
                reinterpret_cast<PVOID>(static_cast<std::uintptr_t>(port)), nullptr);
            if (!timer.high_wait) {
                CloseHandle(timer.high_timer);
                timer.high_timer = nullptr;
            }
        }
    }
    if (timer.high_timer) {
        // Relative Windows waitable-timer units are 100 ns. Round upward so
        // conversion cannot move the intended Darwin deadline earlier.
        const std::uint64_t remaining = timer.armed_for > now ? timer.armed_for - now : 1;
        const auto ticks = remaining / 100 + (remaining % 100 != 0);
        LARGE_INTEGER due{};
        due.QuadPart = -static_cast<std::int64_t>(ticks);
        if (SetWaitableTimer(timer.high_timer, &due, 0, nullptr, nullptr, FALSE)) {
            timer.using_high = true;
            SetThreadpoolWait(timer.high_wait, timer.high_timer, nullptr);
            return true;
        }
    }
    return ScheduleLegacyLocked(port, timer, now);
}

// An early callback is allowed to rearm itself without waiting on its own
// completion. Guest arm/cancel/destroy instead drain prior callbacks outside
// TimerMutex, so a stale callback cannot consume a replacement deadline.
inline void TimerFired(port_t port, bool high)
{
    for (;;) {
        {
            std::lock_guard lock(TimerMutex());
            auto it = Timers().find(port);
            if (it == Timers().end()) return;
            auto& timer = *it->second;
            if (!timer.armed_for || timer.using_high != high) return;
            const std::uint64_t now = darling_windows_mach_absolute_time();
            if (now >= timer.armed_for) {
                timer.armed_for = 0;
                break;
            }
            if (timer.armed_for - now > 2000000) {
                if (!high && timer.legacy) {
                    DeleteTimerQueueTimer(nullptr, timer.legacy, nullptr);
                    timer.legacy = nullptr;
                }
                if (!ScheduleLocked(port, timer, now)) {
                    // This callback has no synchronous caller to report
                    // the later scheduling failure to. Leave it disarmed
                    // and report the failure without sending an early wake.
                    const DWORD error = GetLastError();
                    std::fprintf(stderr,
                        "LB_MKTIMER asynchronous rearm failed kern=6 win32=%lu\n", error);
                }
                return;
            }
        }
        SwitchToThread();
    }
    SendWake(port);
}
inline VOID CALLBACK LegacyTimerFired(PVOID parameter, BOOLEAN)
{
    TimerFired(static_cast<port_t>(reinterpret_cast<std::uintptr_t>(parameter)), false);
}
inline VOID CALLBACK HighTimerFired(PTP_CALLBACK_INSTANCE, PVOID parameter, PTP_WAIT, TP_WAIT_RESULT result)
{
    if (result == WAIT_OBJECT_0)
        TimerFired(static_cast<port_t>(reinterpret_cast<std::uintptr_t>(parameter)), true);
}

inline HANDLE DisarmLocked(MkTimer& timer)
{
    timer.armed_for = 0;
    if (timer.high_wait) SetThreadpoolWait(timer.high_wait, nullptr, nullptr);
    if (timer.high_timer) CancelWaitableTimer(timer.high_timer);
    HANDLE legacy = timer.legacy;
    timer.legacy = nullptr;
    return legacy;
}
inline void Drain(MkTimer& timer, HANDLE legacy)
{
    // Neither wait can run under TimerMutex: the native callback uses it.
    if (legacy)
        DeleteTimerQueueTimer(nullptr, legacy, INVALID_HANDLE_VALUE);
    if (timer.high_wait)
        WaitForThreadpoolWaitCallbacks(timer.high_wait, TRUE);
}

LB_SYSV inline port_t MkTimerCreate()
{
    port_t port = 0;
    const auto task = darling_windows_mach_task_self();
    if (darling_windows_mach_port_allocate(task, &port) != 0) return 0;
    darling_windows_mach_port_insert_right(task, port, port, 20 /* MAKE_SEND */);
    std::lock_guard lock(TimerMutex());
    Timers()[port] = std::make_shared<MkTimer>();
    return port;
}
LB_SYSV inline int MkTimerArm(port_t port, std::uint64_t expire)
{
    auto timer = FindTimer(port);
    if (!timer) return 4;
    std::lock_guard operation(timer->operation);
    HANDLE old;
    {
        std::lock_guard lock(TimerMutex());
        if (!CurrentTimerLocked(port, timer)) return 4;
        old = DisarmLocked(*timer);
    }
    Drain(*timer, old);
    std::lock_guard lock(TimerMutex());
    const std::uint64_t now = darling_windows_mach_absolute_time();
    timer->armed_for = expire ? expire : 1;
    const DWORD ms = TimerMilliseconds(expire, now);
    const bool ok = ScheduleLocked(port, *timer, now);
    if (!ok) {
        const DWORD error = GetLastError();
        std::fprintf(stderr, "LB_MKTIMER arm failed kern=6 win32=%lu\n", error);
        return 6; // KERN_RESOURCE_SHORTAGE
    }
    static const bool trace = std::getenv("LB_TRACE_MKTIMER") != nullptr;
    if (trace) std::fprintf(stderr, "LB_MKTIMER arm port %u in %lu ms -> %d\n", port, ms, ok);
    return 0;
}
LB_SYSV inline int MkTimerCancel(port_t port, std::uint64_t* result)
{
    if (result) *result = 0;
    auto timer = FindTimer(port);
    if (!timer) return 4;
    std::lock_guard operation(timer->operation);
    HANDLE old;
    {
        std::lock_guard lock(TimerMutex());
        if (!CurrentTimerLocked(port, timer)) return 4;
        old = DisarmLocked(*timer);
    }
    Drain(*timer, old);
    return 0;
}
LB_SYSV inline int MkTimerDestroy(port_t port)
{
    auto timer = FindTimer(port);
    if (!timer) return 4; // KERN_INVALID_ARGUMENT: timer ports only.
    std::lock_guard operation(timer->operation);
    HANDLE old;
    {
        std::lock_guard lock(TimerMutex());
        if (!CurrentTimerLocked(port, timer)) return 4;
        old = DisarmLocked(*timer);
    }
    Drain(*timer, old);
    {
        std::lock_guard lock(TimerMutex());
        if (timer->high_wait) CloseThreadpoolWait(timer->high_wait);
        if (timer->high_timer) CloseHandle(timer->high_timer);
        Timers().erase(port);
    }
    return darling_windows_mach_port_destroy(darling_windows_mach_task_self(), port);
}

// Existing diagnostic watcher remains fixed to the preexisting explicit trace.
inline DWORD WINAPI MkTimerWatch(LPVOID)
{
    struct Snapshot { port_t port; bool armed; std::uint64_t deadline, fired; int last_send; };
    for (;;) {
        Sleep(5000);
        std::vector<Snapshot> copy;
        {
            std::lock_guard lock(TimerMutex());
            for (const auto& entry : Timers()) {
                const auto& timer = *entry.second;
                copy.push_back({entry.first, timer.armed_for != 0, timer.armed_for, timer.fired_at, timer.last_send});
            }
        }
        const std::uint64_t now = darling_windows_mach_absolute_time();
        for (const auto& timer : copy) {
            char line[300] = "";
            darling_windows_mach_port_debug(timer.port, line, sizeof line);
            std::fprintf(stderr, "LB_MKWATCH %s armed=%d deadline%+lldms lastfire%+lldms send=0x%x\n",
                line, timer.armed,
                timer.deadline ? static_cast<long long>((static_cast<std::int64_t>(timer.deadline - now)) / 1000000) : 0LL,
                timer.fired ? static_cast<long long>((static_cast<std::int64_t>(timer.fired - now)) / 1000000) : 0LL,
                timer.last_send);
        }
        std::fflush(stderr);
    }
}
inline void StartMkWatch() { if (std::getenv("LB_TRACE_MKTIMER")) CreateThread(nullptr, 0, MkTimerWatch, nullptr, 0, nullptr); } // (from main(), see StartWatchers)

// ------------------------------------------------------------ Mach port queries
LB_SYSV inline int PortGetAttributes(port_t, port_t, int flavor, int* info, std::uint32_t* count)
{
	if (info && count && *count) { std::memset(info, 0, *count * sizeof(int)); if (flavor == 1 /* LIMITS */) info[0] = 5; }
	return 0;
}
LB_SYSV inline int PortSetAttributes(port_t, port_t, int, const int*, std::uint32_t) { return 0; }
LB_SYSV inline int KernFailure() { return 5; }
LB_SYSV inline int TaskGetSpecialPort(port_t, int, port_t* port) { if (port) *port = 0; return 0; }

// ------------------------------------------------------------ atomics
LB_SYSV inline std::int32_t OSAtomicIncrement32(volatile std::int32_t* v) { return __atomic_add_fetch(v, 1, __ATOMIC_SEQ_CST); }
LB_SYSV inline std::int32_t OSAtomicDecrement32(volatile std::int32_t* v) { return __atomic_sub_fetch(v, 1, __ATOMIC_SEQ_CST); }
LB_SYSV inline bool OSAtomicCAS64(std::int64_t o, std::int64_t n, volatile std::int64_t* v) { return __atomic_compare_exchange_n(v, &o, n, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); }
LB_SYSV inline void OSSpinLockLock(volatile std::int32_t* l) { while (__atomic_exchange_n(l, 1, __ATOMIC_ACQUIRE)) SwitchToThread(); }
LB_SYSV inline void OSSpinLockUnlock(volatile std::int32_t* l) { __atomic_store_n(l, 0, __ATOMIC_RELEASE); }
LB_SYSV inline bool OSSpinLockTry(volatile std::int32_t* l) { return __atomic_exchange_n(l, 1, __ATOMIC_ACQUIRE) == 0; }

// ------------------------------------------------------------ libc pieces
LB_SYSV inline char* StrcpyChk(char* d, const char* s, std::size_t n)
{
	const std::size_t len = std::strlen(s) + 1;
	if (len > n) { std::fprintf(stderr, "LB_STRCPY_CHK overflow\n"); std::abort(); }
	return static_cast<char*>(std::memcpy(d, s, len));
}
LB_SYSV inline int Unsupported() { *darling_windows_errno() = 45; return -1; }
// Darwin getattrlist(2). Fixed-size fields are packed on four-byte boundaries,
// in bit order, even when the file identifiers are 64 bits wide.
struct AttrList {
	std::uint16_t count, reserved;
	std::uint32_t common, volume, directory, file, fork;
};
static_assert(sizeof(AttrList) == 24);
// getattrlistbulk groups begin on 8-byte boundaries. Fixed fields are
// packed at 4-byte alignment, followed by the relative, NUL-inclusive name.
// Keep the cursor on the Windows handle itself, including across dup/close.
LB_SYSV inline int GetAttrListBulk(int fd,const AttrList* list,void* buffer,std::size_t capacity,std::uint64_t options)
{
	auto fail=[](int code){lb_libc::SetErrno(code); return -1;};
	if (!list || !buffer) return fail(14);
	constexpr unsigned required=0x80000001, error=0x20000000, type=8, modified=0x400,
	                   finder=0x4000, flags=0x40000, fileId=0x2000000, mount=4, dataLength=0x200;
	if (list->count!=5 || (list->common & required)!=required) return fail(22);
	if ((list->common & ~(required|error|type|modified|finder|flags|fileId)) ||
	    list->volume || (list->directory & ~mount) || (list->file & ~dataLength) ||
	    list->fork || (options & ~std::uint64_t(8))) return Unsupported();
	HANDLE handle;
	try { handle=global_syscalls.MappingHandle(fd); } catch (...) { return fail(9); }
	BY_HANDLE_FILE_INFORMATION info{};
	if (!GetFileInformationByHandle(handle,&info)) return fail(9);
	if (!(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) return fail(20);
	// Windows records contain at least 104 bytes plus the UTF-16 name.
	// Even with PACK_INVAL and UTF-8 expansion the supported Darwin record
	// uses less than twice that. Reserve space for a full NTFS component
	// before advancing the cursor, without retaining any per-fd overflow.
	static_assert(offsetof(FILE_ID_BOTH_DIR_INFO,FileName)>=104);
	alignas(8) unsigned char batch[8192];
	const auto limit=static_cast<DWORD>((std::min)(capacity/2,sizeof(batch)) & ~std::size_t(7));
	if (limit < 624) return fail(34); // ERANGE
	const auto mask=*list;
	auto* out=static_cast<unsigned char*>(buffer);
	std::size_t remaining=capacity;
	try {
		for (;;) {
			if (!GetFileInformationByHandleEx(handle,FileIdBothDirectoryInfo,batch,limit)) {
				const DWORD code=GetLastError();
				if (code==ERROR_NO_MORE_FILES) return 0;
				return fail(code==ERROR_ACCESS_DENIED ? 13 : code==ERROR_MORE_DATA ? 34 : 5);
			}
			int count=0;
			DWORD pos=0;
			do {
				const auto& item=*reinterpret_cast<const FILE_ID_BOTH_DIR_INFO*>(batch+pos);
				pos=item.NextEntryOffset ? pos+item.NextEntryOffset : 0;
				std::wstring name(item.FileName,item.FileNameLength/sizeof(wchar_t));
				if (name==L"." || name==L"..") continue;
				lb_pathchars::ToGuest(name);
				char utf8[1024];
				const int bytes=WideCharToMultiByte(CP_UTF8,0,name.c_str(),-1,utf8,sizeof(utf8),nullptr,nullptr);
				if (!bytes) return fail(63);
				// Maximum fixed portion is 112 bytes including the directory
				// and file slots together. Guard the output even if a future
				// filesystem or name conversion expands beyond today's bound.
				if (((112u+static_cast<unsigned>(bytes)+7u)&~7u)>remaining) return fail(34);
				const auto a=item.FileAttributes;
				const bool symlink=(a & FILE_ATTRIBUTE_REPARSE_POINT)!=0;
				const bool dir=!symlink && (a & FILE_ATTRIBUTE_DIRECTORY);
				const bool pack=(options & 8)!=0;
				const std::uint32_t common=mask.common, directory=dir ? mask.directory : 0;
				const std::uint32_t file=dir || symlink ? 0 : mask.file;
				std::uint32_t size=4;
				auto put=[&](auto v){std::memcpy(out+size,&v,sizeof(v));size+=sizeof(v);};
				put(common); put(0u); put(directory); put(file); put(0u);
				if (common & error) put(0u);
				const auto ref=size;
				put(0u); put(std::uint32_t(bytes));
				if (common & type) put(symlink ? 5u : dir ? 2u : 1u);
				if (common & modified) {
					const auto ticks=item.LastWriteTime.QuadPart-116444736000000000LL;
					const auto seconds=ticks/10000000-(ticks%10000000<0);
					put(seconds); put((ticks-seconds*10000000)*100);
				}
				if (common & finder) { std::memset(out+size,0,32); size+=32; }
				if (common & flags) put((a & FILE_ATTRIBUTE_HIDDEN) ? 0x8000u : 0u);
				if (common & fileId) put(item.FileId.QuadPart);
				if (directory || (pack && mask.directory)) put(0u);
				if (file || (pack && mask.file)) put(file ? item.EndOfFile.QuadPart : 0LL);
				const auto offset=size-ref;
				std::memcpy(out+ref,&offset,4);
				std::memcpy(out+size,utf8,bytes);
				size+=bytes;
				const auto total=(size+7u)&~7u;
				std::memset(out+size,0,total-size);
				std::memcpy(out,&total,4);
				out+=total;
				remaining-=total;
				++count;
			} while (pos);
			if (count) {
				if (std::getenv("LB_TRACE_DIR")) std::fprintf(stderr,"LB_ATTR bulk fd=%d count=%d\n",fd,count);
				return count;
			}
		}
	} catch (...) { return fail(12); }
}
LB_SYSV inline int GetAttrList(const char* path, const AttrList* list, void* buffer,
                              std::size_t capacity, std::uint64_t options)
{
	constexpr unsigned type = 0x8, fileId = 0x02000000, parentId = 0x04000000;
	constexpr unsigned mountStatus = 0x4, noFollow = 1, reportFullSize = 4;
	auto fail = [](int code) { lb_libc::SetErrno(code); return -1; };
	if (!path || !list || !buffer) return fail(14); // EFAULT
	if (list->count != 5 || capacity < 4) return fail(22);
	if ((list->common & ~(type | fileId | parentId)) || list->volume ||
	    (list->directory & ~mountStatus) || list->file || list->fork ||
	    (options & ~(std::uint64_t(noFollow | reportFullSize)))) return Unsupported();
	if (!*path) return fail(2);
	try {
		std::string name(path);
		while (name.size() > 1 && name.back() == '/') name.pop_back();
		darling_darwin_stat node{}, parent{};
		if ((options & noFollow ? darling_windows_lstat : darling_windows_stat)(name.c_str(), &node)) return -1;
		const unsigned mode = node.st_mode & 0170000;
		const std::uint32_t kind = mode == 0040000 ? 2 : mode == 0120000 ? 5 : 1;
		// The prefix and drive letters are distinct mount roots in the guest
		// namespace, even if both are backed by the same NTFS volume.
		bool root = name == "/" || (name.size() == 10 && name.compare(0, 9, "/Volumes/") == 0 &&
		                            ((name[9] >= 'A' && name[9] <= 'Z') || (name[9] >= 'a' && name[9] <= 'z')));
		if (root) parent = node;
		else if ((list->common & parentId) || (list->directory && kind == 2)) {
			const auto slash = name.rfind('/');
			const auto dir = slash == std::string::npos ? std::string(".") :
			                 slash == 0 ? std::string("/") : name.substr(0, slash);
			if (darling_windows_stat(dir.c_str(), &parent)) return -1;
			root = node.st_dev != parent.st_dev;
		}
		std::uint8_t result[28]{};
		std::uint32_t size = 4;
		auto append = [&](auto value) { std::memcpy(result + size, &value, sizeof(value)); size += sizeof(value); };
		if (list->common & type) append(kind);
		if (list->common & fileId) append(std::uint64_t(node.st_ino));
		if (list->common & parentId) append(std::uint64_t(parent.st_ino));
		if (list->directory && kind == 2) append(std::uint32_t(root));
		const auto copied = static_cast<std::uint32_t>((std::min)(capacity, std::size_t(size)));
		const auto reported = options & reportFullSize ? size : copied;
		std::memcpy(result, &reported, 4);
		std::memcpy(buffer, result, copied);
		return 0;
	} catch (...) { return fail(12); }
}

LB_SYSV inline long long XattrMissing() { *darling_windows_errno() = 93 /* ENOATTR */; return -1; }
// listxattr/flistxattr: Windows files carry no Darwin extended attributes (getxattr reports ENOATTR for every name),
// so the list is empty: 0 bytes, nothing written to the buffer.
LB_SYSV inline long long XattrListEmpty() { return 0; }
LB_SYSV inline int NoSearchPaths(...) { return 0; }

// ------------------------------------------------------------ stat (Darwin x86_64 layout)
// Darwin's struct stat (64-bit inodes): dev_t is 32-bit, so st_mode sits at offset 4.
// Wintosh's darling_darwin_stat uses a 64-bit st_dev; convert for guests.
struct DarwinStat64 {
	std::int32_t st_dev; std::uint16_t st_mode; std::uint16_t st_nlink; std::uint64_t st_ino;
	std::uint32_t st_uid; std::uint32_t st_gid; std::int32_t st_rdev; std::int32_t pad;
	darling_timespec st_atimespec, st_mtimespec, st_ctimespec, st_birthtimespec;
	std::int64_t st_size; std::int64_t st_blocks; std::int32_t st_blksize; std::uint32_t st_flags;
	std::uint32_t st_gen; std::int32_t st_lspare; std::int64_t st_qspare[2];
};
static_assert(sizeof(DarwinStat64) == 144, "Darwin struct stat is 144 bytes");
inline void ToDarwin(const darling_darwin_stat& h, DarwinStat64* d)
{
	std::memset(d, 0, sizeof(*d));
	d->st_dev = static_cast<std::int32_t>(h.st_dev); d->st_mode = h.st_mode; d->st_nlink = h.st_nlink;
	d->st_ino = h.st_ino; d->st_uid = h.st_uid; d->st_gid = h.st_gid; d->st_rdev = static_cast<std::int32_t>(h.st_rdev);
	d->st_atimespec = h.st_atimespec; d->st_mtimespec = h.st_mtimespec; d->st_ctimespec = h.st_ctimespec;
	d->st_birthtimespec = h.st_birthtimespec; d->st_size = h.st_size; d->st_blocks = h.st_blocks;
	d->st_blksize = h.st_blksize; d->st_flags = h.st_flags; d->st_gen = h.st_gen;
}
LB_SYSV inline int Stat(const char* path, DarwinStat64* out)
{
	darling_darwin_stat h{}; const int r = darling_windows_stat(path, &h);
	if (r == 0 && out) ToDarwin(h, out);
	return r;
}
LB_SYSV inline int Lstat(const char* path, DarwinStat64* out)
{
	darling_darwin_stat h{}; const int r = darling_windows_lstat(path, &h);
	if (r == 0 && out) ToDarwin(h, out);
	return r;
}
LB_SYSV inline int Fstat(int fd, DarwinStat64* out)
{
	darling_darwin_stat h{}; const int r = darling_windows_fstat(fd, &h);
	if (r == 0 && out) ToDarwin(h, out);
	return r;
}
LB_SYSV inline int Fstatat(int dirfd, const char* path, DarwinStat64* out, int flags)
{
	darling_darwin_stat h{}; const int r = darling_windows_fstatat(dirfd, path, &h, flags);
	if (r == 0 && out) ToDarwin(h, out);
	return r;
}
// nftw: FTW_PHYS 1, FTW_MOUNT 2, FTW_DEPTH 4, FTW_CHDIR 8; FTW_F 0, FTW_D 1, FTW_DNR 2,
// FTW_NS 3, FTW_SL 4, FTW_DP 5, FTW_SLN 6. The callback is guest code (SysV).
struct Ftw { int base; int level; };
using NftwFn = int (__attribute__((sysv_abi)) *)(const char*, const DarwinStat64*, int, Ftw*);
inline int NftwWalk(const std::string& path, NftwFn fn, int flags, int level)
{
	DarwinStat64 st{};
	const bool phys = (flags & 1) != 0;
	const int sr = phys ? Lstat(path.c_str(), &st) : Stat(path.c_str(), &st);
	Ftw f{static_cast<int>(path.find_last_of('/') == std::string::npos ? 0 : path.find_last_of('/') + 1), level};
	if (sr != 0) return fn(path.c_str(), &st, 3, &f);
	const unsigned type = st.st_mode & 0170000;
	if (type == 0120000) return fn(path.c_str(), &st, 4, &f);
	if (type != 0040000) return fn(path.c_str(), &st, 0, &f);
	const bool depth = (flags & 4) != 0;
	if (!depth) { const int r = fn(path.c_str(), &st, 1, &f); if (r) return r; }
	if (auto* dir = lb_cf::Opendir(path.c_str())) {
		std::vector<std::string> names;
		while (auto* e = lb_cf::Readdir(dir))
			if (std::strcmp(e->d_name, ".") != 0 && std::strcmp(e->d_name, "..") != 0) names.push_back(e->d_name);
		lb_cf::Closedir(dir);
		for (const auto& n : names) {
			const int r = NftwWalk(path + "/" + n, fn, flags, level + 1);
			if (r) return r;
		}
	} else if (!depth) {
		return 0;
	}
	return depth ? fn(path.c_str(), &st, 5, &f) : 0;
}
LB_SYSV inline int Nftw(const char* path, NftwFn fn, int, int flags)
{
	if (path == nullptr || fn == nullptr) { *darling_windows_errno() = 22; return -1; }
	std::string p = path;
	while (p.size() > 1 && p.back() == '/') p.pop_back();
	return NftwWalk(p, fn, flags, 0);
}

// ------------------------------------------------------------ uuid
LB_SYSV inline void UuidClear(unsigned char* u) { std::memset(u, 0, 16); }
LB_SYSV inline void UuidCopy(unsigned char* d, const unsigned char* s) { std::memcpy(d, s, 16); }
LB_SYSV inline int UuidIsNull(const unsigned char* u) { for (int i = 0; i < 16; ++i) if (u[i]) return 0; return 1; }
LB_SYSV inline void UuidGenerateRandom(unsigned char* u)
{
	GUID g{}; CoCreateGuid(&g); std::memcpy(u, &g, 16);
	u[6] = static_cast<unsigned char>((u[6] & 0x0f) | 0x40); u[8] = static_cast<unsigned char>((u[8] & 0x3f) | 0x80);
}
// Darwin uuid_generate_time returns a version 1 UUID in wire order.
// Use a private random node rather than exposing the machine's network
// address in documents (RFC 9562, sections 5.1 and 6.10).
struct UuidClock {
	std::mutex guard;
	std::uint64_t sample = 0;
	std::uint64_t emitted = 0;
	std::uint16_t sequence = 0;
	unsigned char node[6];
	UuidClock()
	{
		unsigned char seed[16];
		UuidGenerateRandom(seed);
		sequence = static_cast<std::uint16_t>(((seed[0] << 8) | seed[1]) & 0x3fff);
		std::memcpy(node, seed + 10, sizeof(node));
		node[0] |= 1;
	}
};
LB_SYSV inline void UuidGenerateTime(unsigned char* u)
{
	static UuidClock clock;
	std::lock_guard<std::mutex> lock(clock.guard);
	FILETIME ft{};
	GetSystemTimePreciseAsFileTime(&ft);
	// Both clocks count 100 ns units. FILETIME starts on 1601-01-01,
	// UUID time on 1582-10-15.
	const std::uint64_t sampled = ((std::uint64_t(ft.dwHighDateTime) << 32) |
		ft.dwLowDateTime) + 5748192000000000ULL;
	if (sampled < clock.sample) {
		clock.sequence = (clock.sequence + 1) & 0x3fff;
		clock.emitted = 0;
	}
	clock.sample = sampled;
	const auto t = clock.emitted = sampled > clock.emitted ? sampled : clock.emitted + 1;
	u[0] = static_cast<unsigned char>(t >> 24);
	u[1] = static_cast<unsigned char>(t >> 16);
	u[2] = static_cast<unsigned char>(t >> 8);
	u[3] = static_cast<unsigned char>(t);
	u[4] = static_cast<unsigned char>(t >> 40);
	u[5] = static_cast<unsigned char>(t >> 32);
	u[6] = static_cast<unsigned char>(0x10 | ((t >> 56) & 0x0f));
	u[7] = static_cast<unsigned char>(t >> 48);
	u[8] = static_cast<unsigned char>(0x80 | (clock.sequence >> 8));
	u[9] = static_cast<unsigned char>(clock.sequence);
	std::memcpy(u + 10, clock.node, sizeof(clock.node));
}
LB_SYSV inline void UuidUnparseUpper(const unsigned char* u, char* out)
{
	std::snprintf(out, 37, "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
		u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
}
LB_SYSV inline void UuidUnparseLower(const unsigned char* u, char* out)
{
	std::snprintf(out, 37, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
		u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
}

// ------------------------------------------------------------ libxpc (in-process objects)
struct XpcType { const char* name; };
inline XpcType g_types[12] = {{"array"}, {"bool"}, {"connection"}, {"data"}, {"date"}, {"dictionary"},
	{"double"}, {"int64"}, {"null"}, {"string"}, {"uint64"}, {"uuid"}};
enum TypeIndex { TArray, TBool, TConnection, TData, TDate, TDictionary, TDouble, TInt64, TNull, TString, TUint64, TUuid, TError };
struct XpcObject {
	const XpcType* type; std::atomic<int> refs{1};
	bool b = false; std::int64_t i = 0; std::uint64_t u = 0; double d = 0;
	std::string s; std::vector<XpcObject*> array; std::map<std::string, XpcObject*> dict;
	XpcObject* handler = nullptr; // connection: event handler block (unused)
	bool localUnavailable = false;
};
inline XpcObject* Make(int t) { auto* o = new XpcObject(); o->type = &g_types[t]; return o; }
LB_SYSV inline XpcObject* XpcRetain(XpcObject* o) { if (o && o->type != &g_types[TBool] && o->type != &g_types[TNull]) o->refs++; return o; }
inline void Release(XpcObject* o);
LB_SYSV inline void XpcRelease(XpcObject* o) { Release(o); }
inline XpcObject g_true{&g_types[TBool]}, g_false{&g_types[TBool]}, g_null{&g_types[TNull]};
inline XpcType g_error_type{"error"};
inline XpcObject g_error_invalid{&g_error_type}, g_error_interrupted{&g_error_type};
inline void Release(XpcObject* o)
{
	if (!o || o == &g_true || o == &g_false || o == &g_null || o->type == &g_error_type) return;
	if (--o->refs > 0) return;
	for (auto* c : o->array) Release(c);
	for (auto& kv : o->dict) Release(kv.second);
	delete o;
}
LB_SYSV inline const XpcType* XpcGetType(XpcObject* o) { return o ? o->type : nullptr; }
LB_SYSV inline XpcObject* XpcBoolCreate(bool v) { g_true.b = true; return v ? &g_true : &g_false; }
LB_SYSV inline bool XpcBoolGetValue(XpcObject* o) { return o == &g_true; }
LB_SYSV inline XpcObject* XpcNullCreate() { return &g_null; }
LB_SYSV inline XpcObject* XpcInt64Create(std::int64_t v) { auto* o = Make(TInt64); o->i = v; return o; }
LB_SYSV inline std::int64_t XpcInt64GetValue(XpcObject* o) { return o ? o->i : 0; }
LB_SYSV inline XpcObject* XpcUint64Create(std::uint64_t v) { auto* o = Make(TUint64); o->u = v; return o; }
LB_SYSV inline std::uint64_t XpcUint64GetValue(XpcObject* o) { return o ? o->u : 0; }
LB_SYSV inline XpcObject* XpcDoubleCreate(double v) { auto* o = Make(TDouble); o->d = v; return o; }
LB_SYSV inline double XpcDoubleGetValue(XpcObject* o) { return o ? o->d : 0; }
LB_SYSV inline XpcObject* XpcDateCreate(std::int64_t v) { auto* o = Make(TDate); o->i = v; return o; }
LB_SYSV inline std::int64_t XpcDateGetValue(XpcObject* o) { return o ? o->i : 0; }
LB_SYSV inline XpcObject* XpcStringCreate(const char* s) { auto* o = Make(TString); o->s = s ? s : ""; return o; }
LB_SYSV inline std::size_t XpcStringGetLength(XpcObject* o) { return o ? o->s.size() : 0; }
LB_SYSV inline const char* XpcStringGetPtr(XpcObject* o) { return o ? o->s.c_str() : nullptr; }
LB_SYSV inline XpcObject* XpcDataCreate(const void* p, std::size_t n) { auto* o = Make(TData); o->s.assign(static_cast<const char*>(p), n); return o; }
LB_SYSV inline const void* XpcDataGetBytesPtr(XpcObject* o) { return o ? o->s.data() : nullptr; }
LB_SYSV inline std::size_t XpcDataGetLength(XpcObject* o) { return o ? o->s.size() : 0; }
LB_SYSV inline XpcObject* XpcUuidCreate(const unsigned char* u) { auto* o = Make(TUuid); o->s.assign(reinterpret_cast<const char*>(u), 16); return o; }
LB_SYSV inline const unsigned char* XpcUuidGetBytes(XpcObject* o) { return o ? reinterpret_cast<const unsigned char*>(o->s.data()) : nullptr; }
LB_SYSV inline XpcObject* XpcArrayCreate(XpcObject* const* items, std::size_t n)
{
	auto* o = Make(TArray);
	for (std::size_t k = 0; k < n; ++k) o->array.push_back(XpcRetain(items[k]));
	return o;
}
LB_SYSV inline std::size_t XpcArrayGetCount(XpcObject* o) { return o ? o->array.size() : 0; }
inline XpcObject* At(XpcObject* o, std::size_t k) { return o && k < o->array.size() ? o->array[k] : nullptr; }
LB_SYSV inline std::int64_t XpcArrayGetInt64(XpcObject* o, std::size_t k) { auto* v = At(o, k); return v ? v->i : 0; }
LB_SYSV inline const char* XpcArrayGetString(XpcObject* o, std::size_t k) { auto* v = At(o, k); return v && v->type == &g_types[TString] ? v->s.c_str() : nullptr; }
LB_SYSV inline void XpcArraySetString(XpcObject* o, std::size_t k, const char* s)
{
	if (!o) return;
	auto* v = XpcStringCreate(s);
	if (k == static_cast<std::size_t>(-1) || k >= o->array.size()) o->array.push_back(v);
	else { Release(o->array[k]); o->array[k] = v; }
}
// Blocks: invoke pointer at +16, SysV calling convention.
struct BlockLayout { void* isa; int flags; int reserved; void* invoke; };
LB_SYSV inline bool XpcArrayApply(XpcObject* o, BlockLayout* block)
{
	if (!o || !block) return true;
	using Fn = bool (__attribute__((sysv_abi)) *)(void*, std::size_t, XpcObject*);
	for (std::size_t k = 0; k < o->array.size(); ++k)
		if (!reinterpret_cast<Fn>(block->invoke)(block, k, o->array[k])) return false;
	return true;
}
LB_SYSV inline XpcObject* XpcDictionaryCreate(const char* const* keys, XpcObject* const* values, std::size_t n)
{
	auto* o = Make(TDictionary);
	for (std::size_t k = 0; k < n; ++k) if (keys && keys[k]) o->dict[keys[k]] = XpcRetain(values[k]);
	return o;
}
LB_SYSV inline XpcObject* XpcDictionaryCreateReply(XpcObject*) { return Make(TDictionary); }
inline XpcObject* Get(XpcObject* o, const char* k) { if (!o || !k) return nullptr; auto it = o->dict.find(k); return it == o->dict.end() ? nullptr : it->second; }
LB_SYSV inline XpcObject* XpcDictionaryGetValue(XpcObject* o, const char* k) { return Get(o, k); }
LB_SYSV inline std::size_t XpcDictionaryGetCount(XpcObject* o) { return o ? o->dict.size() : 0; }
LB_SYSV inline bool XpcDictionaryGetBool(XpcObject* o, const char* k) { return Get(o, k) == &g_true; }
LB_SYSV inline std::int64_t XpcDictionaryGetInt64(XpcObject* o, const char* k) { auto* v = Get(o, k); return v ? v->i : 0; }
LB_SYSV inline std::uint64_t XpcDictionaryGetUint64(XpcObject* o, const char* k) { auto* v = Get(o, k); return v ? v->u : 0; }
LB_SYSV inline const char* XpcDictionaryGetString(XpcObject* o, const char* k) { auto* v = Get(o, k); return v && v->type == &g_types[TString] ? v->s.c_str() : nullptr; }
LB_SYSV inline const void* XpcDictionaryGetData(XpcObject* o, const char* k, std::size_t* n) { auto* v = Get(o, k); if (n) *n = v ? v->s.size() : 0; return v ? v->s.data() : nullptr; }
LB_SYSV inline XpcObject* XpcDictionaryGetRemoteConnection(XpcObject*) { return nullptr; }
inline void Set(XpcObject* o, const char* k, XpcObject* v)
{
	if (!o || !k) { Release(v); return; }
	auto it = o->dict.find(k);
	if (it != o->dict.end()) { Release(it->second); if (v) it->second = v; else o->dict.erase(it); }
	else if (v) o->dict[k] = v;
}
LB_SYSV inline void XpcDictionarySetValue(XpcObject* o, const char* k, XpcObject* v) { Set(o, k, v ? XpcRetain(v) : nullptr); }
LB_SYSV inline void XpcDictionarySetBool(XpcObject* o, const char* k, bool v) { Set(o, k, XpcBoolCreate(v)); }
LB_SYSV inline void XpcDictionarySetInt64(XpcObject* o, const char* k, std::int64_t v) { Set(o, k, XpcInt64Create(v)); }
LB_SYSV inline void XpcDictionarySetUint64(XpcObject* o, const char* k, std::uint64_t v) { Set(o, k, XpcUint64Create(v)); }
LB_SYSV inline void XpcDictionarySetString(XpcObject* o, const char* k, const char* v) { Set(o, k, XpcStringCreate(v)); }
LB_SYSV inline void XpcDictionarySetData(XpcObject* o, const char* k, const void* p, std::size_t n) { Set(o, k, XpcDataCreate(p, n)); }
LB_SYSV inline bool XpcDictionaryApply(XpcObject* o, BlockLayout* block)
{
	if (!o || !block) return true;
	using Fn = bool (__attribute__((sysv_abi)) *)(void*, const char*, XpcObject*);
	for (auto& kv : o->dict)
		if (!reinterpret_cast<Fn>(block->invoke)(block, kv.first.c_str(), kv.second)) return false;
	return true;
}
// Connections: there are no XPC services on Windows.
LB_SYSV inline XpcObject* XpcConnectionCreate(...)
{
	auto* connection = Make(TConnection);
	connection->localUnavailable = true;
	return connection;
}
LB_SYSV inline void XpcConnectionNoop(...) {}
LB_SYSV inline XpcObject* XpcSendWithReplySync(XpcObject*, XpcObject*) { return &g_error_invalid; }
// Local connections have no transport. Deliver the same permanent error
// as the synchronous API, on the caller's guest queue. The connection
// and message may both be released as soon as the send returns.
LB_SYSV inline void XpcInvalidReply(void* context)
{
	auto* block = static_cast<lb_blocks::Layout*>(context);
	using Handler = void (__attribute__((sysv_abi)) *)(void*, XpcObject*);
	reinterpret_cast<Handler>(block->invoke)(block, &g_error_invalid);
	lb_blocks::BlockRelease(block);
}
LB_SYSV inline void XpcSendWithReply(XpcObject* connection, XpcObject* message,
	void* queue, BlockLayout* handler)
{
	if (!connection || connection->type != &g_types[TConnection] || !connection->localUnavailable ||
		!message || !handler || !handler->invoke) return;
	// Resolve only launch-image exports. The similarly named Windows host
	// fallback cannot consume a guest libdispatch queue or a SysV callback.
	using Work = void (__attribute__((sysv_abi)) *)(void*);
	using Submit = void (__attribute__((sysv_abi)) *)(void*, void*, Work);
	auto submit = reinterpret_cast<Submit>(GuestLaunchImageSymbol("dispatch_async_f"));
	if (!queue) {
		using Global = void* (__attribute__((sysv_abi)) *)(std::intptr_t, std::uintptr_t);
		auto global = reinterpret_cast<Global>(GuestLaunchImageSymbol("dispatch_get_global_queue"));
		if (global) queue = global(0, 0);
	}
	if (!queue || !submit) {
		std::fprintf(stderr, "LB_XPC no guest libdispatch for asynchronous error reply\n");
		return;
	}
	void* copy = lb_blocks::BlockCopy(handler);
	if (!copy) {
		std::fprintf(stderr, "LB_XPC cannot copy asynchronous reply handler\n");
		return;
	}
	submit(queue, copy, XpcInvalidReply);
}

LB_SYSV inline XpcObject* XpcEndpointCreate(XpcObject*) { return Make(TConnection); }

// ------------------------------------------------------------ Foundation's further needs
// os_log: no unified logging here; errors and faults go to stderr.
// os_log_t is an Objective-C object (ARC retains/releases it). Its isa is the guest class OS_os_log (libswiftos,
// immortal like Apple's: retain/release are no-ops); layout = that class's ivars: subsystem, category, disabled.
struct OsLog { void* isa; const char* subsystem; const char* category; std::uintptr_t disabled; };
inline OsLog g_os_log_default{nullptr, "", "", 0}, g_os_log_disabled{nullptr, "", "", 1};
inline void* OsLogClass()
{
	static void* cls = nullptr;
	if (cls == nullptr) cls = darling_windows_dlsym(reinterpret_cast<void*>(static_cast<std::intptr_t>(-2)), "OBJC_CLASS_$_OS_os_log");
	if (cls != nullptr) {
		if (g_os_log_default.isa == nullptr) g_os_log_default.isa = cls;
		if (g_os_log_disabled.isa == nullptr) g_os_log_disabled.isa = cls;
	}
	return cls;
}
LB_SYSV inline OsLog* OsLogCreate(const char* sub, const char* cat)
{
	return new OsLog{OsLogClass(), _strdup(sub ? sub : ""), _strdup(cat ? cat : ""), 0};
}
// Errors and faults always; default, info and debug messages too with LB_OS_LOG_ALL=1 (diagnostic).
inline bool OsLogAll() { static const bool all = std::getenv("LB_OS_LOG_ALL") != nullptr; return all; }
LB_SYSV inline bool OsLogTypeEnabled(OsLog* log, std::uint8_t type) { (void)OsLogClass(); return log != &g_os_log_disabled && (type >= 0x10 || OsLogAll()); }
// The description of a guest Objective-C object (%@), through the guest's own -description and -UTF8String.
inline const char* OsLogDescribe(void* object)
{
	using SelFn = __attribute__((sysv_abi)) void* (*)(const char*);
	using MsgFn = __attribute__((sysv_abi)) void* (*)(void*, void*);
	static SelFn selRegister = nullptr;
	static MsgFn msgSend = nullptr;
	if (selRegister == nullptr) {
		void* any = reinterpret_cast<void*>(static_cast<std::intptr_t>(-2));
		selRegister = reinterpret_cast<SelFn>(darling_windows_dlsym(any, "sel_registerName"));
		msgSend = reinterpret_cast<MsgFn>(darling_windows_dlsym(any, "objc_msgSend"));
	}
	if (object == nullptr) return "(null)";
	if (selRegister == nullptr || msgSend == nullptr) return "<object>";
	void* text = msgSend(object, selRegister("description"));
	const char* utf8 = text != nullptr ? static_cast<const char*>(msgSend(text, selRegister("UTF8String"))) : nullptr;
	return utf8 != nullptr ? utf8 : "(null)";
}
// The message with its arguments filled in. The buffer is Apple's os_log encoding: summary byte, argument count, then
// per argument a descriptor byte (high nibble: 0 scalar, 1 count, 2 string, 3 pointer, 4 object), a size byte and the
// value. Private arguments are shown too: this log goes only to the local console.
inline std::string OsLogFormat(const char* format, const std::uint8_t* buf, std::uint32_t size)
{
	struct Arg { int kind; std::uint64_t value; };
	std::vector<Arg> args;
	if (buf != nullptr && size >= 2) {
		std::uint32_t count = buf[1], at = 2;
		for (std::uint32_t i = 0; i < count && at + 2 <= size; i++) {
			const int kind = buf[at] >> 4;
			const std::uint32_t len = buf[at + 1];
			at += 2;
			if (at + len > size) break;
			std::uint64_t value = 0;
			std::memcpy(&value, buf + at, len < 8 ? len : 8);
			at += len;
			if (kind == 1) continue; // precision/count, belongs to the next argument
			args.push_back({kind, value});
		}
	}
	std::string out;
	std::size_t next = 0;
	for (const char* p = format ? format : ""; *p; ) {
		if (*p != '%') { out += *p++; continue; }
		if (p[1] == '%') { out += '%'; p += 2; continue; }
		const char* start = p++;
		if (*p == '{') { while (*p && *p != '}') p++; if (*p) p++; }
		std::string spec = "%";
		while (*p && std::strchr("-+ #0123456789.*hlqjztL", *p)) spec += *p++;
		const char conv = *p ? *p++ : 0;
		(void)start;
		const Arg arg = next < args.size() ? args[next++] : Arg{-1, 0};
		char tmp[64];
		if (arg.kind < 0) { out += "<?>"; continue; }
		switch (conv) {
		case '@': out += arg.kind == 4 ? OsLogDescribe(reinterpret_cast<void*>(arg.value)) : "<?>"; break;
		case 's': out += arg.value ? reinterpret_cast<const char*>(arg.value) : "(null)"; break;
		case 'd': case 'i': std::snprintf(tmp, sizeof tmp, "%lld", static_cast<long long>(arg.value)); out += tmp; break;
		case 'u': std::snprintf(tmp, sizeof tmp, "%llu", static_cast<unsigned long long>(arg.value)); out += tmp; break;
		case 'x': case 'X': case 'p': std::snprintf(tmp, sizeof tmp, "0x%llx", static_cast<unsigned long long>(arg.value)); out += tmp; break;
		case 'f': case 'g': case 'e': { double d; std::memcpy(&d, &arg.value, 8); std::snprintf(tmp, sizeof tmp, "%g", d); out += tmp; break; }
		default: std::snprintf(tmp, sizeof tmp, "<%c:0x%llx>", conv, static_cast<unsigned long long>(arg.value)); out += tmp;
		}
	}
	return out;
}
LB_SYSV inline void OsLogImpl(void*, OsLog* log, std::uint8_t type, const char* format, const std::uint8_t* buf, std::uint32_t size)
{
	if (log == &g_os_log_disabled || (type < 0x10 && !OsLogAll())) return;
	std::fprintf(stderr, "os_log[%s]: %s\n", type == 0x11 ? "fault" : type == 0x10 ? "error" : type == 0x02 ? "debug" : type == 0x01 ? "info" : "default", OsLogFormat(format, buf, size).c_str());
}
LB_SYSV inline void OsLogLevelImpl(void* dso, OsLog* log, std::uint8_t type, const char* f, const std::uint8_t* b, std::uint32_t n) { OsLogImpl(dso, log, type, f, b, n); }
LB_SYSV inline void Clearerr(FILE* f) { if (f) std::clearerr(f); }
LB_SYSV inline int Ferror(FILE* f) { return f ? std::ferror(f) : 0; }
LB_SYSV inline std::uint32_t DyldProgramSdkVersion() { return 0x000F0000; } // 15.0
struct DarwinGroup { char* gr_name; char* gr_passwd; std::uint32_t gr_gid; char** gr_mem; };
LB_SYSV inline DarwinGroup* Getgrgid(std::uint32_t gid)
{
	static char name[] = "staff"; static char pw[] = "*"; static char* mem[] = {nullptr};
	static DarwinGroup g{name, pw, 20, mem};
	g.gr_gid = gid;
	return &g;
}
// Darwin long and long long are both signed 64-bit. Never round via Win32 long.
LB_SYSV inline long long Llround(double x) { return std::llround(x); }
LB_SYSV inline double Trunc(double x) { return std::trunc(x); }
LB_SYSV inline lb_cf::DarwinTm* Localtime(const long long* t) { static thread_local lb_cf::DarwinTm tm{}; return lb_cf::LocaltimeR(t, &tm); }
LB_SYSV inline std::size_t Strftime(char* out, std::size_t max, const char* fmt, const lb_cf::DarwinTm* d)
{
	if (!out || !fmt || !d || max == 0) return 0;
	std::tm tm{}; tm.tm_sec = d->tm_sec; tm.tm_min = d->tm_min; tm.tm_hour = d->tm_hour; tm.tm_mday = d->tm_mday;
	tm.tm_mon = d->tm_mon; tm.tm_year = d->tm_year; tm.tm_wday = d->tm_wday; tm.tm_yday = d->tm_yday; tm.tm_isdst = d->tm_isdst;
	return std::strftime(out, max, fmt, &tm);
}
LB_SYSV inline void* MallocCreateZone(std::size_t, unsigned) { return lb_objc4::DefaultZone(); }
LB_SYSV inline void MallocDestroyZone(void*) {}
LB_SYSV inline const char* MallocGetZoneName(void*) { return "DefaultMallocZone"; }
LB_SYSV inline void MallocSetZoneName(void*, const char*) {}
LB_SYSV inline int SpawnAttrInit(void** attr) { if (attr) *attr = std::calloc(1, 64); return 0; }
LB_SYSV inline int SpawnAttrDestroy(void** attr) { if (attr && *attr) { std::free(*attr); *attr = nullptr; } return 0; }
LB_SYSV inline int ReturnZero(...) { return 0; }
struct SchedParam { int sched_priority; char opaque[4]; };
LB_SYSV inline int PthreadGetschedparam(std::uint64_t, int* policy, SchedParam* p) { if (policy) *policy = 1; if (p) p->sched_priority = 31; return 0; }
LB_SYSV inline int SchedPriorityMax(int) { return 47; }
LB_SYSV inline int SchedPriorityMin(int) { return 15; }
// rand() and random() give 31 bits, the same numbers as macOS for the same seed, one sequence for all threads.
inline std::uint32_t MinimalStandard(std::uint32_t x)
{
	if (x == 0) x = 123459876;
	std::int32_t r = 16807 * (static_cast<std::int32_t>(x) % 127773) - 2836 * (static_cast<std::int32_t>(x) / 127773);
	return static_cast<std::uint32_t>(r < 0 ? r + 0x7fffffff : r);
}
inline std::atomic<std::uint32_t> g_rand{1};
LB_SYSV inline int Rand()
{
	std::uint32_t was = g_rand.load(std::memory_order_relaxed), is;
	do is = MinimalStandard(was); while (!g_rand.compare_exchange_weak(was, is, std::memory_order_relaxed));
	return static_cast<int>(is);
}
inline void RandSeed(unsigned s) { g_rand.store(s, std::memory_order_relaxed); }
struct RandomState {
	SRWLOCK lock = SRWLOCK_INIT; std::uint32_t r[31]; int f = 3, b = 0;
	RandomState() { Seed(1); }
	std::uint32_t Next() { r[f] += r[b]; const std::uint32_t i = r[f] >> 1; f = (f + 1) % 31; b = (b + 1) % 31; return i; }
	void Seed(std::uint32_t s) { r[0] = s; for (int i = 1; i < 31; ++i) r[i] = MinimalStandard(r[i - 1]); f = 3; b = 0; for (int i = 0; i < 310; ++i) Next(); }
};
inline RandomState& TheRandom() { static RandomState s; return s; }
LB_SYSV inline std::int64_t Random() { auto& s = TheRandom(); AcquireSRWLockExclusive(&s.lock); const auto v = s.Next(); ReleaseSRWLockExclusive(&s.lock); return v; }
LB_SYSV inline void Srandom(unsigned v) { auto& s = TheRandom(); AcquireSRWLockExclusive(&s.lock); s.Seed(v); ReleaseSRWLockExclusive(&s.lock); }
LB_SYSV inline int UuidCompare(const unsigned char* a, const unsigned char* b) { return std::memcmp(a, b, 16); }
LB_SYSV inline int VmCopy(std::uint32_t, std::uintptr_t src, std::size_t size, std::uintptr_t dst) { std::memmove(reinterpret_cast<void*>(dst), reinterpret_cast<const void*>(src), size); return 0; }
inline XpcObject g_error_termination{&g_error_type};
inline XpcType g_type_endpoint{"endpoint"};
LB_SYSV inline void XpcArrayAppendValue(XpcObject* o, XpcObject* v) { if (o && v) o->array.push_back(XpcRetain(v)); }
LB_SYSV inline XpcObject* XpcArrayGetValue(XpcObject* o, std::size_t k) { return At(o, k); }
LB_SYSV inline void XpcDictionarySetDouble(XpcObject* o, const char* k, double v) { Set(o, k, XpcDoubleCreate(v)); }
LB_SYSV inline char* XpcCopyDescription(XpcObject* o) { const char* t = o && o->type ? o->type->name : "null"; char* r = static_cast<char*>(lb_objc4::ZoneMalloc(nullptr, std::strlen(t) + 8)); std::snprintf(r, std::strlen(t) + 8, "<xpc %s>", t); return r; }
LB_SYSV inline XpcObject* ReturnNull(...) { return nullptr; }
[[noreturn]] LB_SYSV inline void XpcMain(void*) { std::fprintf(stderr, "LB: xpc_main called (no XPC services)\n"); ExitProcess(1); }

// ---- libnotify, in-process: names, tokens, state and post generations. Posts from other processes do not
// arrive (there are none in this environment); dispatch/Mach/signal/fd delivery is registered but never fires.
struct NotifyName { std::uint64_t state = 0; std::uint64_t generation = 0; };
struct NotifyToken { std::string name; std::uint64_t seen = 0; bool checked = false; };
inline std::mutex& NotifyMutex() { static std::mutex m; return m; }
inline std::unordered_map<std::string, NotifyName>& NotifyNames() { static std::unordered_map<std::string, NotifyName> m; return m; }
inline std::unordered_map<int, NotifyToken>& NotifyTokens() { static std::unordered_map<int, NotifyToken> m; return m; }
inline int NotifyNewToken(const char* name)
{
	static int next = 1;
	std::lock_guard l(NotifyMutex());
	const int t = next++;
	auto& n = NotifyNames()[name];
	NotifyTokens()[t] = NotifyToken{name, n.generation};
	return t;
}
constexpr std::uint32_t kNotifyStatusOK = 0, kNotifyStatusInvalidName = 1, kNotifyStatusInvalidToken = 2;
LB_SYSV inline std::uint32_t NotifyRegisterCheck(const char* name, int* token)
{
	if (name == nullptr || token == nullptr) return kNotifyStatusInvalidName;
	*token = NotifyNewToken(name);
	return kNotifyStatusOK;
}
// notify_register_dispatch(name, &token, queue, handler): the handler is kept by nobody, as posts never arrive.
LB_SYSV inline std::uint32_t NotifyRegisterDispatch(const char* name, int* token, void*, void*) { return NotifyRegisterCheck(name, token); }
// notify_register_signal(name, sig, &token)
LB_SYSV inline std::uint32_t NotifyRegisterSignal(const char* name, int, int* token) { return NotifyRegisterCheck(name, token); }
// notify_register_file_descriptor(name, &fd, flags, &token): no descriptor can be given.
LB_SYSV inline std::uint32_t NotifyRegisterFileDescriptor(const char*, int*, int, int*) { return 1000000; /* NOTIFY_STATUS_FAILED */ }
LB_SYSV inline std::uint32_t NotifyRegisterMachPort(const char* name, std::uint32_t* port, int, int* token)
{
	if (port != nullptr && *port == 0) darling_windows_mach_port_allocate(darling_windows_mach_task_self(), port);
	return NotifyRegisterCheck(name, token);
}
LB_SYSV inline std::uint32_t NotifyCheck(int token, int* check)
{
	std::lock_guard l(NotifyMutex());
	auto t = NotifyTokens().find(token);
	if (t == NotifyTokens().end()) return kNotifyStatusInvalidToken;
	const auto gen = NotifyNames()[t->second.name].generation;
	// The first check after registering reports a change, as libnotify does.
	if (check) *check = (!t->second.checked || t->second.seen != gen) ? 1 : 0;
	t->second.checked = true;
	t->second.seen = gen;
	return kNotifyStatusOK;
}
LB_SYSV inline std::uint32_t NotifyPost(const char* name)
{
	if (name == nullptr) return kNotifyStatusInvalidName;
	std::lock_guard l(NotifyMutex());
	NotifyNames()[name].generation++;
	return kNotifyStatusOK;
}
LB_SYSV inline std::uint32_t NotifyCancel(int token)
{
	std::lock_guard l(NotifyMutex());
	return NotifyTokens().erase(token) ? kNotifyStatusOK : kNotifyStatusInvalidToken;
}
LB_SYSV inline std::uint32_t NotifyGetState(int token, std::uint64_t* state)
{
	std::lock_guard l(NotifyMutex());
	auto t = NotifyTokens().find(token);
	if (t == NotifyTokens().end()) return kNotifyStatusInvalidToken;
	if (state) *state = NotifyNames()[t->second.name].state;
	return kNotifyStatusOK;
}
LB_SYSV inline std::uint32_t NotifySetState(int token, std::uint64_t state)
{
	std::lock_guard l(NotifyMutex());
	auto t = NotifyTokens().find(token);
	if (t == NotifyTokens().end()) return kNotifyStatusInvalidToken;
	NotifyNames()[t->second.name].state = state;
	return kNotifyStatusOK;
}
LB_SYSV inline int NotifyIsValidToken(int token) { std::lock_guard l(NotifyMutex()); return NotifyTokens().count(token) ? 1 : 0; }
LB_SYSV inline std::uint32_t NotifySuspendResume(int) { return kNotifyStatusOK; }

inline std::uintptr_t Resolve(const char* name)
{
	if (!lb_objc4::Enabled() || name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("notify_register_check", NotifyRegisterCheck), LB_E("notify_register_dispatch", NotifyRegisterDispatch),
		LB_E("notify_register_signal", NotifyRegisterSignal), LB_E("notify_register_file_descriptor", NotifyRegisterFileDescriptor),
		LB_E("notify_register_mach_port", NotifyRegisterMachPort), LB_E("notify_check", NotifyCheck),
		LB_E("notify_post", NotifyPost), LB_E("notify_cancel", NotifyCancel), LB_E("notify_get_state", NotifyGetState),
		LB_E("notify_set_state", NotifySetState), LB_E("notify_is_valid_token", NotifyIsValidToken),
		LB_E("notify_suspend", NotifySuspendResume), LB_E("notify_resume", NotifySuspendResume),
		LB_E("mk_timer_create", MkTimerCreate), LB_E("mk_timer_arm", MkTimerArm), LB_E("mk_timer_cancel", MkTimerCancel),
		LB_E("mk_timer_destroy", MkTimerDestroy),
		LB_E("mach_port_get_attributes", PortGetAttributes), LB_E("mach_port_set_attributes", PortSetAttributes),
		LB_E("mach_port_get_set_status", KernFailure), LB_E("mach_port_space_info", KernFailure),
		LB_E("mach_vm_map", KernFailure), LB_E("mach_make_memory_entry_64", KernFailure),
		LB_E("task_get_special_port", TaskGetSpecialPort),
		LB_E("OSAtomicIncrement32", OSAtomicIncrement32), LB_E("OSAtomicIncrement32Barrier", OSAtomicIncrement32),
		LB_E("OSAtomicDecrement32", OSAtomicDecrement32), LB_E("OSAtomicDecrement32Barrier", OSAtomicDecrement32),
		LB_E("OSAtomicCompareAndSwap64Barrier", OSAtomicCAS64), LB_E("OSAtomicCompareAndSwap64", OSAtomicCAS64),
		LB_E("OSAtomicCompareAndSwapLongBarrier", OSAtomicCAS64), LB_E("OSAtomicCompareAndSwapPtrBarrier", OSAtomicCAS64),
		LB_E("OSSpinLockLock", OSSpinLockLock), LB_E("OSSpinLockUnlock", OSSpinLockUnlock), LB_E("OSSpinLockTry", OSSpinLockTry),
		LB_E("strcpy_chk", StrcpyChk),
		LB_E("stat$INODE64", Stat), LB_E("lstat$INODE64", Lstat), LB_E("fstat$INODE64", Fstat),
		LB_E("fstatat$INODE64", Fstatat),
		LB_E("nftw$INODE64", Nftw),
		LB_E("getattrlist", GetAttrList), LB_E("fgetattrlist", Unsupported), LB_E("getfsstat$INODE64", Unsupported),
		 LB_E("lchflags", Unsupported),
		LB_E("getxattr", XattrMissing), LB_E("listxattr", XattrListEmpty), LB_E("flistxattr", XattrListEmpty), LB_E("fgetxattr", XattrMissing), LB_E("setxattr", Unsupported),
		
		LB_E("uuid_clear", UuidClear), LB_E("uuid_copy", UuidCopy), LB_E("uuid_is_null", UuidIsNull),
		LB_E("uuid_generate_random", UuidGenerateRandom), LB_E("uuid_generate_time", UuidGenerateTime),
		LB_E("uuid_generate", UuidGenerateRandom), LB_E("uuid_unparse_upper", UuidUnparseUpper),
		LB_E("uuid_unparse", UuidUnparseUpper), LB_E("uuid_unparse_lower", UuidUnparseLower),
		LB_E("xpc_retain", XpcRetain), LB_E("xpc_release", XpcRelease), LB_E("xpc_get_type", XpcGetType),
		LB_E("xpc_bool_create", XpcBoolCreate), LB_E("xpc_bool_get_value", XpcBoolGetValue), LB_E("xpc_null_create", XpcNullCreate),
		LB_E("xpc_int64_create", XpcInt64Create), LB_E("xpc_int64_get_value", XpcInt64GetValue),
		LB_E("xpc_uint64_create", XpcUint64Create), LB_E("xpc_uint64_get_value", XpcUint64GetValue),
		LB_E("xpc_double_create", XpcDoubleCreate), LB_E("xpc_double_get_value", XpcDoubleGetValue),
		LB_E("xpc_date_create", XpcDateCreate), LB_E("xpc_date_get_value", XpcDateGetValue),
		LB_E("xpc_string_create", XpcStringCreate), LB_E("xpc_string_get_length", XpcStringGetLength),
		LB_E("xpc_string_get_string_ptr", XpcStringGetPtr), LB_E("xpc_data_create", XpcDataCreate),
		LB_E("xpc_data_get_bytes_ptr", XpcDataGetBytesPtr), LB_E("xpc_data_get_length", XpcDataGetLength),
		LB_E("xpc_uuid_create", XpcUuidCreate), LB_E("xpc_uuid_get_bytes", XpcUuidGetBytes),
		LB_E("xpc_array_create", XpcArrayCreate), LB_E("xpc_array_get_count", XpcArrayGetCount),
		LB_E("xpc_array_get_int64", XpcArrayGetInt64), LB_E("xpc_array_get_string", XpcArrayGetString),
		LB_E("xpc_array_set_string", XpcArraySetString), LB_E("xpc_array_apply", XpcArrayApply),
		LB_E("xpc_dictionary_create", XpcDictionaryCreate), LB_E("xpc_dictionary_create_reply", XpcDictionaryCreateReply),
		LB_E("xpc_dictionary_get_value", XpcDictionaryGetValue), LB_E("xpc_dictionary_get_count", XpcDictionaryGetCount),
		LB_E("xpc_dictionary_get_bool", XpcDictionaryGetBool), LB_E("xpc_dictionary_get_int64", XpcDictionaryGetInt64),
		LB_E("xpc_dictionary_get_uint64", XpcDictionaryGetUint64), LB_E("xpc_dictionary_get_string", XpcDictionaryGetString),
		LB_E("xpc_dictionary_get_data", XpcDictionaryGetData), LB_E("xpc_dictionary_get_remote_connection", XpcDictionaryGetRemoteConnection),
		LB_E("xpc_dictionary_set_value", XpcDictionarySetValue), LB_E("xpc_dictionary_set_bool", XpcDictionarySetBool),
		LB_E("xpc_dictionary_set_int64", XpcDictionarySetInt64), LB_E("xpc_dictionary_set_uint64", XpcDictionarySetUint64),
		LB_E("xpc_dictionary_set_string", XpcDictionarySetString), LB_E("xpc_dictionary_set_data", XpcDictionarySetData),
		LB_E("xpc_dictionary_apply", XpcDictionaryApply),
		LB_E("xpc_connection_create", XpcConnectionCreate), LB_E("xpc_connection_create_mach_service", XpcConnectionCreate),
		LB_E("xpc_connection_create_from_endpoint", XpcConnectionCreate), LB_E("xpc_endpoint_create", XpcEndpointCreate),
		LB_E("xpc_connection_cancel", XpcConnectionNoop), LB_E("xpc_connection_resume", XpcConnectionNoop),
		LB_E("xpc_connection_send_message", XpcConnectionNoop), LB_E("xpc_connection_set_event_handler", XpcConnectionNoop),
		LB_E("xpc_connection_set_target_queue", XpcConnectionNoop), LB_E("xpc_connection_send_message_with_reply", XpcSendWithReply),
		LB_E("xpc_connection_send_message_with_reply_sync", XpcSendWithReplySync),
		LB_E("os_log_create", OsLogCreate), LB_E("os_log_type_enabled", OsLogTypeEnabled), LB_E("os_log_impl", OsLogImpl),
		LB_E("os_log_debug_impl", OsLogLevelImpl), LB_E("os_log_error_impl", OsLogLevelImpl), LB_E("os_log_fault_impl", OsLogLevelImpl),
		LB_E("clearerr", Clearerr), LB_E("ferror", Ferror),
		LB_E("dyld_get_program_sdk_version", DyldProgramSdkVersion), LB_E("getgrgid", Getgrgid),
		LB_E("lround", Llround), LB_E("llround", Llround), LB_E("trunc", Trunc), LB_E("localtime", Localtime), LB_E("strftime", Strftime),
		LB_E("malloc_create_zone", MallocCreateZone), LB_E("malloc_destroy_zone", MallocDestroyZone),
		LB_E("malloc_get_zone_name", MallocGetZoneName), LB_E("malloc_set_zone_name", MallocSetZoneName),
		LB_E("posix_spawnattr_init", SpawnAttrInit), LB_E("posix_spawnattr_destroy", SpawnAttrDestroy),
		LB_E("posix_spawnattr_setflags", ReturnZero), LB_E("posix_spawnattr_setpgroup", ReturnZero),
		LB_E("posix_spawnattr_setsigdefault", ReturnZero), LB_E("posix_spawnattr_setsigmask", ReturnZero),
		LB_E("posix_spawn_file_actions_addinherit_np", ReturnZero), LB_E("pthread_getschedparam", PthreadGetschedparam),
		LB_E("sched_get_priority_max", SchedPriorityMax), LB_E("sched_get_priority_min", SchedPriorityMin),
		LB_E("rand", Rand), LB_E("random", Random), LB_E("srandom", Srandom), LB_E("utimes", ReturnZero),
		LB_E("uuid_compare", UuidCompare), LB_E("vm_copy", VmCopy),
		LB_E("xpc_array_append_value", XpcArrayAppendValue), LB_E("xpc_array_get_value", XpcArrayGetValue),
		LB_E("xpc_dictionary_set_double", XpcDictionarySetDouble), LB_E("xpc_copy_description", XpcCopyDescription),
		LB_E("xpc_connection_activate", XpcConnectionNoop), LB_E("xpc_connection_suspend", XpcConnectionNoop),
		LB_E("xpc_connection_send_barrier", XpcConnectionNoop), LB_E("xpc_connection_get_asid", ReturnZero),
		LB_E("xpc_connection_get_audit_token", XpcConnectionNoop), LB_E("xpc_connection_get_egid", ReturnZero),
		LB_E("xpc_connection_get_euid", ReturnZero), LB_E("xpc_connection_get_pid", ReturnZero),
		LB_E("xpc_data_create_with_dispatch_data", ReturnNull), LB_E("xpc_main", XpcMain),
		LB_E("xpc_transaction_begin", XpcConnectionNoop), LB_E("xpc_transaction_end", XpcConnectionNoop),
	};
#undef LB_E
	for (const auto& e : entries)
		if (std::strcmp(n, e.name) == 0) return e.address;
	// Data symbols: type descriptors and the shared error objects.
	static const struct { const char* name; void* address; } data[] = {
		{"xpc_type_array", &g_types[TArray]}, {"xpc_type_bool", &g_types[TBool]}, {"xpc_type_connection", &g_types[TConnection]},
		{"xpc_type_data", &g_types[TData]}, {"xpc_type_date", &g_types[TDate]}, {"xpc_type_dictionary", &g_types[TDictionary]},
		{"xpc_type_double", &g_types[TDouble]}, {"xpc_type_int64", &g_types[TInt64]}, {"xpc_type_null", &g_types[TNull]},
		{"xpc_type_string", &g_types[TString]}, {"xpc_type_uint64", &g_types[TUint64]}, {"xpc_type_uuid", &g_types[TUuid]},
		{"xpc_type_error", &g_error_type},
		{"xpc_error_connection_invalid", &g_error_invalid}, {"xpc_error_connection_interrupted", &g_error_interrupted},
		{"xpc_error_termination_imminent", &g_error_termination}, {"xpc_type_endpoint", &g_type_endpoint},
		{"os_log_default", &g_os_log_default}, {"os_log_disabled", &g_os_log_disabled},
	};
	for (const auto& d : data)
		if (std::strcmp(n, d.name) == 0) return reinterpret_cast<std::uintptr_t>(d.address);
	return 0;
}
#undef LB_SYSV
} // namespace lb_darwin
