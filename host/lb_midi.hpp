#pragma once
// LogicBridge: the MIDI ports of Windows for the guest's CoreMIDI (darling/audio/lb_coremidi.c).
// Guest code calls these lbmi_* functions (SysV ABI) through the host symbol table, as with lbau_* (lb_audio.hpp).
//
// WinMM is used because every driver has it, on Windows 10 and 11, old interfaces with drivers of their own included. A port keeps its number (`key`)
// for as long as the program runs, also while its device is unplugged, so that the guest can tell a device that comes back from a new one.
//
//   Manager   one thread: lists the ports, notices devices that come and go, opens and closes the inputs the guest listens to
//   In        a port that is listened to; the driver's callback puts what arrives into one queue, with the time of its arrival
//   Out       a port that is sent to, with a thread of its own: each message leaves at its time, and a long SysEx holds up nobody else
//
// LB_TEST_MIDI=<dll>: this library instead of winmm.dll (tests without a device).
#include <windows.h>
#include <mmsystem.h>
#include <cfgmgr32.h>
#pragma comment(lib, "cfgmgr32.lib")
#include <avrt.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <queue>
#include <set>
#include <string>
#include <thread>
#include <type_traits>
#include <vector>

extern "C" std::uint64_t darling_windows_mach_absolute_time();

namespace lb_midi {
#define LB_SYSV __attribute__((sysv_abi))

// Shared with the guest (keep in sync with lb_coremidi.c).
struct Port {
	std::uint32_t key, input, online, number;      // number: which of the device's ports of this direction, from 0
	std::uint32_t usb;                             // vendor << 16 | product, 0: not known
	std::int32_t id;                               // the same in every session
	char name[128], device[128];                   // UTF-8
	char unit[160];                                // the same for all ports of one device
	char serial[64];
};
struct Arrival { std::uint32_t key, size; std::uint64_t time; };

struct Mm {
	decltype(&::midiInGetNumDevs) inCount; decltype(&::midiInGetDevCapsW) inCaps; decltype(&::midiInMessage) inMessage; decltype(&::midiInOpen) inOpen;
	decltype(&::midiInClose) inClose; decltype(&::midiInStart) inStart; decltype(&::midiInReset) inReset; decltype(&::midiInPrepareHeader) inPrepare;
	decltype(&::midiInUnprepareHeader) inUnprepare; decltype(&::midiInAddBuffer) inAdd;
	decltype(&::midiOutGetNumDevs) outCount; decltype(&::midiOutGetDevCapsW) outCaps; decltype(&::midiOutMessage) outMessage; decltype(&::midiOutOpen) outOpen;
	decltype(&::midiOutClose) outClose; decltype(&::midiOutShortMsg) outShort; decltype(&::midiOutLongMsg) outLong; decltype(&::midiOutReset) outReset;
	decltype(&::midiOutPrepareHeader) outPrepare; decltype(&::midiOutUnprepareHeader) outUnprepare;
	bool ok = false, test = false;
	Mm()
	{
		const char* other = std::getenv("LB_TEST_MIDI"); test = other && *other;
		const HMODULE m = test ? LoadLibraryA(other) : LoadLibraryExW(L"winmm.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
		if (m == nullptr) return;
		ok = true;
		const auto get = [&](auto& f, const char* name) { f = reinterpret_cast<std::remove_reference_t<decltype(f)>>(reinterpret_cast<void*>(GetProcAddress(m, name))); if (!f) ok = false; };
		get(inCount, "midiInGetNumDevs"); get(inCaps, "midiInGetDevCapsW"); get(inMessage, "midiInMessage"); get(inOpen, "midiInOpen"); get(inClose, "midiInClose");
		get(inStart, "midiInStart"); get(inReset, "midiInReset"); get(inPrepare, "midiInPrepareHeader"); get(inUnprepare, "midiInUnprepareHeader"); get(inAdd, "midiInAddBuffer");
		get(outCount, "midiOutGetNumDevs"); get(outCaps, "midiOutGetDevCapsW"); get(outMessage, "midiOutMessage"); get(outOpen, "midiOutOpen"); get(outClose, "midiOutClose");
		get(outShort, "midiOutShortMsg"); get(outLong, "midiOutLongMsg"); get(outReset, "midiOutReset"); get(outPrepare, "midiOutPrepareHeader"); get(outUnprepare, "midiOutUnprepareHeader");
	}
};
inline Mm& mm() { static Mm* m = new Mm; return *m; }
inline std::uint64_t Now() { return darling_windows_mach_absolute_time(); } // nanoseconds
inline std::string Utf8(const std::wstring& w)
{
	std::string s(WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr), '\0');
	WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), s.data(), static_cast<int>(s.size()), nullptr, nullptr);
	return s;
}
template <std::size_t N> void Copy(char (&to)[N], const std::string& s)
{
	std::size_t n = (std::min)(s.size(), N - 1);
	while (n > 0 && n < s.size() && (static_cast<unsigned char>(s[n]) & 0xC0) == 0x80) --n; // (no half letters)
	std::memcpy(to, s.data(), n); std::memset(to + n, 0, N - n);
}
inline void RealTime() { static thread_local HANDLE h = nullptr; if (h == nullptr) { DWORD task = 0; h = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task); if (h) AvSetMmThreadPriority(h, AVRT_PRIORITY_HIGH); } }

// ---- what arrives ----
struct In;
struct Item { std::uint32_t key; std::uint64_t time; std::uint8_t data[3]; std::uint8_t size; MIDIHDR* header; std::shared_ptr<In> from; };
struct Queue {
	std::mutex mutex; std::condition_variable more; std::deque<Item> items;
	void Put(Item&& i) { { std::lock_guard lock(mutex); if (items.size() < 65536 || i.header) items.push_back(std::move(i)); } more.notify_one(); }
};
inline Queue& queue() { static Queue* q = new Queue; return *q; }

constexpr int kBuffers = 8, kBufferSize = 4096;
struct In : std::enable_shared_from_this<In> {
	std::uint32_t key = 0; HMIDIIN handle = nullptr; std::mutex mutex; bool open = false;
	std::vector<MIDIHDR> headers; std::vector<std::vector<char>> memory;
	static int Length(std::uint8_t status)
	{
		if (status < 0x80) return 0;
		if (status < 0xF0) return (status & 0xE0) == 0xC0 ? 2 : 3;
		static constexpr int common[16] = {0, 2, 3, 2, 0, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 1};
		return common[status & 15];
	}
	static void CALLBACK Arrived(HMIDIIN, UINT what, DWORD_PTR me, DWORD_PTR a, DWORD_PTR)
	{
		In* in = reinterpret_cast<In*>(me);
		if (what == MIM_DATA || what == MIM_MOREDATA) {
			const int n = Length(static_cast<std::uint8_t>(a));
			if (n) queue().Put({in->key, Now(), {static_cast<std::uint8_t>(a), static_cast<std::uint8_t>(a >> 8), static_cast<std::uint8_t>(a >> 16)}, static_cast<std::uint8_t>(n), nullptr, nullptr});
		} else if (what == MIM_LONGDATA || what == MIM_LONGERROR) {
			MIDIHDR* h = reinterpret_cast<MIDIHDR*>(a);
			if (h && h->dwBytesRecorded) if (auto self = in->weak_from_this().lock()) queue().Put({in->key, Now(), {}, 0, h, std::move(self)}); // (0 bytes: handed back at the end)
		}
	}
	MMRESULT Open(UINT device, std::uint32_t k)
	{
		key = k;
		const MMRESULT r = mm().inOpen(&handle, device, reinterpret_cast<DWORD_PTR>(&Arrived), reinterpret_cast<DWORD_PTR>(this), CALLBACK_FUNCTION);
		if (r != MMSYSERR_NOERROR) { handle = nullptr; return r; }
		headers.resize(kBuffers); memory.assign(kBuffers, std::vector<char>(kBufferSize));
		std::lock_guard lock(mutex); open = true;
		for (int i = 0; i < kBuffers; ++i) {
			headers[i] = {}; headers[i].lpData = memory[i].data(); headers[i].dwBufferLength = kBufferSize;
			if (mm().inPrepare(handle, &headers[i], sizeof(MIDIHDR)) == MMSYSERR_NOERROR) mm().inAdd(handle, &headers[i], sizeof(MIDIHDR));
		}
		return mm().inStart(handle);
	}
	// (not in the callback: drivers may not be called from there)
	void Again(MIDIHDR* h) { std::lock_guard lock(mutex); if (!open) return; h->dwBytesRecorded = 0; mm().inAdd(handle, h, sizeof(MIDIHDR)); }
	void Close()
	{
		{ std::lock_guard lock(mutex); if (!open) return; open = false; }
		mm().inReset(handle);
		for (auto& h : headers) mm().inUnprepare(handle, &h, sizeof(MIDIHDR));
		mm().inClose(handle); handle = nullptr;
	}
};

// ---- what is sent ----
struct Out {
	struct Message { std::uint64_t time, number; std::vector<std::uint8_t> bytes; bool operator<(const Message& o) const { return time != o.time ? time > o.time : number > o.number; } };
	std::mutex mutex; std::priority_queue<Message> waiting; std::uint64_t count = 0;
	std::vector<std::uint8_t> sysex; std::uint8_t status = 0, part[3]{}; int have = 0;   // the stream of bytes, taken apart
	HANDLE wake = CreateEventW(nullptr, FALSE, FALSE, nullptr); std::atomic<UINT> device{UINT(-1)}; std::atomic<unsigned> epoch{0}; std::string name;
	bool running = false;

	void Put(std::uint64_t time, const std::uint8_t* p, std::size_t n) { waiting.push({time, ++count, std::vector<std::uint8_t>(p, p + n)}); }
	void Byte(std::uint64_t time, std::uint8_t b)
	{
		if (b >= 0xF8) { Put(time, &b, 1); return; }                     // may stand inside any other message
		if (!sysex.empty()) {
			if (b < 0x80) { if (sysex.size() < (1u << 20)) sysex.push_back(b); return; }
			sysex.push_back(0xF7); Put(time, sysex.data(), sysex.size()); sysex.clear();
			if (b == 0xF7) return;                                     // (any other status ends an unfinished one)
		}
		if (b == 0xF7) return;
		if (b == 0xF0) { sysex.assign(1, b); status = 0; have = 0; return; }
		if (b >= 0x80) { status = b; part[0] = b; have = 1; }
		else { if (!status) return; if (!have) { part[0] = status; have = 1; } part[have++] = b; }
		if (have == In::Length(status)) { Put(time, part, static_cast<std::size_t>(have)); have = 0; if (status >= 0xF0) status = 0; }
	}
	void Send(const std::uint8_t* p, std::size_t n, std::uint64_t time)
	{
		{ std::lock_guard lock(mutex); for (std::size_t i = 0; i < n; ++i) Byte(time, p[i]); if (!running) { running = true; std::thread([this] { Run(); }).detach(); } }
		SetEvent(wake);
	}
	void Flush() { std::lock_guard lock(mutex); waiting = {}; sysex.clear(); have = 0; }
	void Run() // (for as long as the program runs: ports are few)
	{
		RealTime();
		HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, 0x2 /* CREATE_WAITABLE_TIMER_HIGH_RESOLUTION */, TIMER_ALL_ACCESS);
		if (!timer) timer = CreateWaitableTimerW(nullptr, FALSE, nullptr);
		const HANDLE sent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
		HMIDIOUT handle = nullptr; unsigned opened = 0; std::uint64_t failed = 0; const HANDLE both[2] = {wake, timer};
		for (;;) {
			Message m; bool now = false;
			if (handle && opened != epoch) { mm().outReset(handle); mm().outClose(handle); handle = nullptr; } // unplugged, or listed anew
			{
				std::lock_guard lock(mutex);
				if (!waiting.empty()) {
					const std::uint64_t t = Now();
					if (waiting.top().time <= t) { m = waiting.top(); waiting.pop(); now = true; }
					else { LARGE_INTEGER due; due.QuadPart = -static_cast<LONGLONG>((waiting.top().time - t + 99) / 100); SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE); }
				}
			}
			if (!now) { WaitForMultipleObjects(2, both, FALSE, INFINITE); continue; }
			const UINT d = device;
			if (d == UINT(-1)) continue;                               // (not there now: gone, as with a pulled cable)
			if (!handle) {
				if (failed && Now() - failed < 2000000000ull) continue;
				const unsigned e = epoch; const MMRESULT r = mm().outOpen(&handle, d, reinterpret_cast<DWORD_PTR>(sent), 0, CALLBACK_EVENT);
				if (r != MMSYSERR_NOERROR) { if (!failed) std::fprintf(stderr, "LB_MIDI output \"%s\" cannot be opened: %u%s\n", name.c_str(), r, r == MMSYSERR_ALLOCATED ? " (in use by another program)" : ""); failed = Now(); handle = nullptr; continue; }
				opened = e; failed = 0; std::fprintf(stderr, "LB_MIDI output \"%s\" open\n", name.c_str());
			}
			if (m.bytes.size() <= 3 && m.bytes[0] != 0xF0) {
				DWORD w = 0; for (std::size_t i = 0; i < m.bytes.size(); ++i) w |= DWORD(m.bytes[i]) << (8 * i);
				mm().outShort(handle, w);
			} else {
				MIDIHDR h{}; h.lpData = reinterpret_cast<char*>(m.bytes.data()); h.dwBufferLength = h.dwBytesRecorded = static_cast<DWORD>(m.bytes.size());
				if (mm().outPrepare(handle, &h, sizeof h) != MMSYSERR_NOERROR) continue;
				const std::uint64_t end = Now() + 2000000000ull + m.bytes.size() * 1000000ull;
				if (mm().outLong(handle, &h, sizeof h) == MMSYSERR_NOERROR) while (!(reinterpret_cast<volatile DWORD&>(h.dwFlags) & MHDR_DONE) && Now() < end) WaitForSingleObject(sent, 20);
				if (!(reinterpret_cast<volatile DWORD&>(h.dwFlags) & MHDR_DONE)) mm().outReset(handle);
				mm().outUnprepare(handle, &h, sizeof h);
			}
		}
	}
};

// ---- the ports ----
struct Manager {
	struct Known { Port port; UINT device = UINT(-1); bool wanted = false; std::shared_ptr<In> in; std::unique_ptr<Out> out; std::uint64_t failed = 0; unsigned tries = 0; std::wstring path; };
	std::mutex mutex; std::condition_variable listed; std::vector<std::unique_ptr<Known>> ports; std::uint32_t generation = 0; bool started = false;
	HANDLE wake = CreateEventW(nullptr, FALSE, FALSE, nullptr); std::atomic<std::uint64_t> changed{0};

	struct Seen { bool input; UINT device; std::wstring name, path; };
	static std::vector<Seen> List()
	{
		std::vector<Seen> all; Mm& m = mm();
		if (!m.ok) return all;
		constexpr UINT kSize = DRV_RESERVED + 13, kPath = DRV_RESERVED + 12;  // DRV_QUERYDEVICEINTERFACE…
		const auto path = [&](auto message, UINT d) {
			ULONG bytes = 0;
			if (message(d, kSize, reinterpret_cast<DWORD_PTR>(&bytes), 0) != MMSYSERR_NOERROR || bytes < 4 || bytes > 4096) return std::wstring();
			std::wstring p(bytes / 2, L'\0');
			if (message(d, kPath, reinterpret_cast<DWORD_PTR>(p.data()), bytes) != MMSYSERR_NOERROR) return std::wstring();
			p.resize(std::wcslen(p.c_str())); return p;
		};
		for (UINT d = 0, n = m.inCount(); d < n; ++d) {
			MIDIINCAPSW c{}; if (m.inCaps(d, &c, sizeof c) != MMSYSERR_NOERROR) continue;
			c.szPname[MAXPNAMELEN - 1] = 0;
			all.push_back({true, d, c.szPname, path([&](UINT_PTR i, UINT u, DWORD_PTR a, DWORD_PTR b) { return m.inMessage(reinterpret_cast<HMIDIIN>(i), u, a, b); }, d)});
		}
		for (UINT d = 0, n = m.outCount(); d < n; ++d) {
			MIDIOUTCAPSW c{}; if (m.outCaps(d, &c, sizeof c) != MMSYSERR_NOERROR) continue;
			if (c.wTechnology == MOD_SWSYNTH || c.wTechnology == MOD_MAPPER) continue; // Windows' own synthesizer is no device
			c.szPname[MAXPNAMELEN - 1] = 0;
			all.push_back({false, d, c.szPname, path([&](UINT_PTR i, UINT u, DWORD_PTR a, DWORD_PTR b) { return m.outMessage(reinterpret_cast<HMIDIOUT>(i), u, a, b); }, d)});
		}
		return all;
	}
	// "MIDIIN2 (Launchkey)" is the second port of "Launchkey".
	static std::wstring Device(const std::wstring& name, unsigned& number)
	{
		number = 0;
		const std::size_t skip = !name.compare(0, 6, L"MIDIIN") ? 6 : !name.compare(0, 7, L"MIDIOUT") ? 7 : 0;
		if (!skip) return name;
		std::size_t at = skip; unsigned n = 0;
		while (at < name.size() && name[at] >= L'0' && name[at] <= L'9') n = n * 10 + unsigned(name[at++] - L'0');
		if (n < 1 || n > 64 || name.compare(at, 2, L" (") != 0) return name;
		number = n - 1; at += 2;
		return name.substr(at, name.size() - at - (name.back() == L')' ? 1 : 0));   // (Windows cuts long names, the bracket with them)
	}
	void Refresh()
	{
		const std::vector<Seen> seen = List(); std::vector<std::shared_ptr<In>> gone; bool news = false;
		{
			std::lock_guard lock(mutex); std::map<std::wstring, int> same; std::set<Known*> here;
			for (const Seen& s : seen) {
				std::wstring text = (s.input ? L"in|" : L"out|") + s.path + L"|" + s.name; const int nth = same[text]++; if (nth) text += L"|" + std::to_wstring(nth);
				Known* k = nullptr;
				for (auto& p : ports) if (p->path == text) k = p.get();
				if (!k) {
					ports.push_back(std::make_unique<Known>()); k = ports.back().get(); k->path = text; Port& p = k->port = {};
					p.key = static_cast<std::uint32_t>(ports.size()); p.input = s.input; unsigned number; const std::wstring device = Device(s.name, number);
					p.number = number; Copy(p.name, Utf8(s.name)); Copy(p.device, Utf8(device));
					std::uint32_t hash = 2166136261u; for (wchar_t c : text) hash = (hash ^ c) * 16777619u;
					p.id = static_cast<std::int32_t>(hash & 0x7FFFFFFF); if (!p.id) p.id = 1;
					const std::size_t end = s.path.rfind(L"#{"); std::wstring unit = end == std::wstring::npos ? s.path : s.path.substr(0, end);
					Copy(p.unit, Utf8(unit.empty() ? device : unit));
					const auto hex = [&](const wchar_t* tag) { const std::size_t a = s.path.find(tag); return a == std::wstring::npos ? 0u : static_cast<unsigned>(std::wcstoul(s.path.substr(a + 4, 4).c_str(), nullptr, 16)); };
					if (const unsigned v = hex(L"vid_")) p.usb = v << 16 | hex(L"pid_");
					// …#vid_1234&pid_5678#<serial>#{…}: a "&" in it means that Windows made it up
					if (p.usb && end != std::wstring::npos) { const std::size_t a = unit.rfind(L'#'); const std::wstring serial = unit.substr(a + 1); if (serial.find(L'&') == std::wstring::npos) Copy(p.serial, Utf8(serial)); }
					std::fprintf(stderr, "LB_MIDI %s \"%s\" of \"%s\" port %u\n", s.input ? "input" : "output", p.name, p.device, number + 1);
					if (!s.input) { k->out = std::make_unique<Out>(); k->out->name = p.name; }
				}
				here.insert(k);
				if (!k->port.online) { k->port.online = 1; k->failed = 0; k->tries = 0; news = true; }
				// Windows counts the devices anew each time one comes or goes; what is open stays with its device.
				if (k->device != s.device) { k->device = s.device; if (k->out) k->out->device = s.device; }
			}
			for (auto& p : ports) if (p->port.online && !here.count(p.get())) {
				p->port.online = 0; p->device = UINT(-1); news = true; std::fprintf(stderr, "LB_MIDI \"%s\" is gone\n", p->port.name);
				if (p->in) gone.push_back(std::move(p->in));
				if (p->out) { p->out->device = UINT(-1); ++p->out->epoch; SetEvent(p->out->wake); }
			}
			if (news || !generation) ++generation;
		}
		listed.notify_all();
		for (auto& in : gone) in->Close();
	}
	void Inputs()
	{
		std::vector<std::shared_ptr<In>> gone; std::vector<Known*> open;
		{
			std::lock_guard lock(mutex);
			for (auto& p : ports) {
				if (!p->port.input) continue;
				if (!p->wanted && p->in) gone.push_back(std::move(p->in));
				if (p->wanted && !p->in && p->port.online && (!p->failed || Now() - p->failed > 3000000000ull)) open.push_back(p.get());
			}
		}
		for (auto& in : gone) in->Close();
		for (Known* k : open) { // (a driver can take its time here: not under the lock)
			auto in = std::make_shared<In>(); const MMRESULT r = in->Open(k->device, k->port.key);
			std::lock_guard lock(mutex);
			if (r == MMSYSERR_NOERROR) { k->in = in; k->failed = 0; std::fprintf(stderr, "LB_MIDI input \"%s\" open\n", k->port.name); }
			else { in->Close(); k->failed = Now(); if (!k->tries++) std::fprintf(stderr, "LB_MIDI input \"%s\" cannot be opened: %u%s; trying again\n", k->port.name, r, r == MMSYSERR_ALLOCATED ? " (in use by another program)" : ""); }
		}
	}
	bool Waiting() { std::lock_guard lock(mutex); for (auto& p : ports) if (p->port.input && p->wanted && !p->in && p->port.online) return true; return false; }
	static DWORD CALLBACK Plugged(HCMNOTIFICATION, void* me, CM_NOTIFY_ACTION action, PCM_NOTIFY_EVENT_DATA, DWORD)
	{
		if (action == CM_NOTIFY_ACTION_DEVICEINTERFACEARRIVAL || action == CM_NOTIFY_ACTION_DEVICEINTERFACEREMOVAL) { auto* m = static_cast<Manager*>(me); m->changed = Now(); SetEvent(m->wake); }
		return ERROR_SUCCESS;
	}
	void Run()
	{
		if (!mm().ok) { std::fprintf(stderr, "LB_MIDI winmm is not usable\n"); std::lock_guard lock(mutex); ++generation; listed.notify_all(); return; }
		CM_NOTIFY_FILTER filter{}; filter.cbSize = sizeof filter; filter.Flags = CM_NOTIFY_FILTER_FLAG_ALL_INTERFACE_CLASSES; filter.FilterType = CM_NOTIFY_FILTER_TYPE_DEVICEINTERFACE;
		HCMNOTIFICATION note = nullptr; const bool told = CM_Register_Notification(&filter, this, &Plugged, &note) == CR_SUCCESS && !mm().test;
		Refresh(); std::uint64_t done = Now();
		for (;;) {
			Inputs();
			const std::uint64_t c = changed; const bool settling = c && Now() - c < 4000000000ull;
			WaitForSingleObject(wake, settling ? 400 : Waiting() ? 3000 : told ? INFINITE : 1000);
			// A device is there a little after Windows told about it: looked at more than once.
			if (!told || (changed && done < changed + 4000000000ull)) { Refresh(); done = Now(); }
		}
	}
	void Start() { { std::lock_guard lock(mutex); if (started) return; started = true; } std::thread([this] { Run(); }).detach(); }
	Known* Find(std::uint32_t key) { return key && key <= ports.size() ? ports[key - 1].get() : nullptr; }
};
inline Manager& manager() { static Manager* m = new Manager; return *m; }

// The number of the list, which grows with every change; waits up to `ms` for one other than `known`.
LB_SYSV inline std::uint32_t WaitChange(std::uint32_t known, std::uint32_t ms)
{
	Manager& m = manager(); m.Start(); std::unique_lock lock(m.mutex);
	m.listed.wait_for(lock, std::chrono::milliseconds(ms), [&] { return m.generation != known; }); return m.generation;
}
LB_SYSV inline int PortAt(std::uint32_t index, Port* out)
{
	Manager& m = manager(); std::lock_guard lock(m.mutex);
	if (!out || index >= m.ports.size()) return 0;
	*out = m.ports[index]->port; return 1;
}
LB_SYSV inline void Listen(std::uint32_t key, std::uint32_t on)
{
	Manager& m = manager(); { std::lock_guard lock(m.mutex); if (auto* k = m.Find(key)) { k->wanted = on != 0; k->failed = 0; } } SetEvent(m.wake);
}
// The next thing that arrived, at most `room` bytes (the rest comes with the next call). 0: nothing within `ms`.
LB_SYSV inline int Read(Arrival* a, std::uint8_t* data, std::uint32_t room, std::uint32_t ms)
{
	RealTime(); static Item item{}; static std::uint32_t at = 0; // (one reader)
	Queue& q = queue();
	if (!item.header) {
		std::unique_lock lock(q.mutex);
		if (!q.more.wait_for(lock, std::chrono::milliseconds(ms), [&] { return !q.items.empty(); })) return 0;
		item = std::move(q.items.front()); q.items.pop_front(); at = 0;
	}
	a->key = item.key; a->time = item.time;
	if (!item.header) { a->size = item.size; std::memcpy(data, item.data, item.size); return 1; }
	const std::uint32_t n = (std::min<std::uint32_t>)(room, item.header->dwBytesRecorded - at);
	std::memcpy(data, item.header->lpData + at, n); a->size = n; at += n;
	if (at >= item.header->dwBytesRecorded) { item.from->Again(item.header); item = Item{}; }
	return 1;
}
LB_SYSV inline void Send(std::uint32_t key, const std::uint8_t* data, std::uint32_t size, std::uint64_t time)
{
	Out* out = nullptr; { Manager& m = manager(); std::lock_guard lock(m.mutex); if (auto* k = m.Find(key)) out = k->out.get(); }
	if (out) out->Send(data, size, time);
}
LB_SYSV inline void Flush(std::uint32_t key)
{
	Manager& m = manager(); std::lock_guard lock(m.mutex);
	for (auto& p : m.ports) if (p->out && (!key || p->port.key == key)) p->out->Flush();
}
LB_SYSV inline void Rescan() { Manager& m = manager(); m.Start(); m.changed = Now(); SetEvent(m.wake); }

inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strncmp(n, "lbmi_", 5) != 0) return 0;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {LB_E("lbmi_wait_change", WaitChange), LB_E("lbmi_port_at", PortAt), LB_E("lbmi_listen", Listen), LB_E("lbmi_read", Read), LB_E("lbmi_send", Send), LB_E("lbmi_flush", Flush), LB_E("lbmi_rescan", Rescan)};
#undef LB_E
	for (const auto& e : entries) if (std::strcmp(n, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_midi
