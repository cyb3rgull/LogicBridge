#pragma once
// LogicBridge: HTTP(S) transport of the host for the guest's libcurl (outputs/LogicBridge/darling/net/lb_curl.c), on
// WinHTTP. Guest code calls these lbnet_* functions (SysV ABI) through the host symbol table, as with lbau_*/lbws_*.
//
// One host thread per transfer runs the request synchronously and queues what it receives as events: the response
// headers (status line and header lines, CRLF-terminated, ending with an empty line, as curl hands them to a header
// callback), blocks of the body, and the end with a curl result code. The guest takes the events in its own thread
// (curl_multi_perform), so the guest's callbacks run where curl would run them. At most kQueueLimit bytes wait in a
// transfer's queue; the thread reading the body waits while the queue is full (a paused transfer stops reading).
//
// Certificates are verified by Windows (WinHTTP and the Windows certificate store). Redirects are not followed (the
// guest's NSURLSession follows them itself, as with CURLOPT_FOLLOWLOCATION 0). Content-Encoding is decoded when asked
// (CURLOPT_ACCEPT_ENCODING ""), the headers are passed on unchanged, as curl does.
#include <windows.h>
#include <winhttp.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#pragma comment(lib, "winhttp.lib")

namespace lb_net {
#define LB_SYSV __attribute__((sysv_abi))

enum : std::uint32_t { kNone = 0, kHeaders = 1, kBody = 2, kDone = 3 };
enum : std::uint32_t { kFlagHead = 1, kFlagNoVerify = 2, kFlagDecompress = 4 };
constexpr std::size_t kQueueLimit = 4u << 20;

struct Event { std::uint32_t kind; std::string data; std::int64_t code; };
struct Transfer {
	std::mutex m;
	std::condition_variable cv;
	std::deque<Event> events;
	std::size_t queued = 0;
	std::atomic<bool> cancel{false};
	HINTERNET request = nullptr, connection = nullptr;
	long verify_result = 0;
	std::wstring method, url, headers;
	std::string body;
	std::uint32_t flags = 0, connect_ms = 0, total_ms = 0, idle_ms = 0;
};

inline std::mutex& RegistryLock() { static std::mutex m; return m; }
inline std::unordered_map<std::uint64_t, std::shared_ptr<Transfer>>& Registry() { static std::unordered_map<std::uint64_t, std::shared_ptr<Transfer>> r; return r; }
inline std::atomic<std::uint64_t>& NextId() { static std::atomic<std::uint64_t> n{1}; return n; }
// Signalled whenever a transfer queues an event: lbnet_wait returns.
inline HANDLE WakeEvent() { static HANDLE e = CreateEventW(nullptr, FALSE, FALSE, nullptr); return e; }

inline bool Trace() { static const bool on = std::getenv("LB_TRACE_NET") != nullptr; return on; }

inline HINTERNET Session()
{
	static HINTERNET s = [] {
		HINTERNET h = WinHttpOpen(L"LogicBridge-CFNetwork", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
		if (h == nullptr) // before Windows 8.1
			h = WinHttpOpen(L"LogicBridge-CFNetwork", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
		if (h != nullptr) {
			DWORD protocols = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | 0x00002000 /* WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3 */;
			if (!WinHttpSetOption(h, WINHTTP_OPTION_SECURE_PROTOCOLS, &protocols, sizeof protocols)) {
				protocols = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
				WinHttpSetOption(h, WINHTTP_OPTION_SECURE_PROTOCOLS, &protocols, sizeof protocols);
			}
		}
		return h;
	}();
	return s;
}

inline std::wstring Wide(const char* s)
{
	if (s == nullptr || *s == 0) return {};
	const int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
	std::wstring w(n > 0 ? n - 1 : 0, L'\0');
	if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s, -1, w.data(), n);
	return w;
}
inline std::string Narrow(const wchar_t* s, std::size_t len)
{
	if (len == 0) return {};
	const int n = WideCharToMultiByte(CP_UTF8, 0, s, static_cast<int>(len), nullptr, 0, nullptr, nullptr);
	std::string r(n > 0 ? n : 0, '\0');
	if (n > 0) WideCharToMultiByte(CP_UTF8, 0, s, static_cast<int>(len), r.data(), n, nullptr, nullptr);
	return r;
}

// Queues an event; a body block waits while the queue is full (unless the transfer is cancelled).
inline void Push(Transfer& t, std::uint32_t kind, std::string data, std::int64_t code = 0)
{
	if (Trace() && kind != kBody) std::fprintf(stderr, "LB_NET event %u bytes=%zu code=%lld\n", kind, data.size(), static_cast<long long>(code));
	{
		std::unique_lock l(t.m);
		if (kind == kBody) t.cv.wait(l, [&] { return t.queued < kQueueLimit || t.cancel.load(); });
		if (t.cancel.load() && kind != kDone) return;
		t.queued += data.size();
		t.events.push_back(Event{kind, std::move(data), code});
	}
	SetEvent(WakeEvent());
}

// curl result codes (curl.h) for WinHTTP errors.
inline std::int64_t CurlCode(DWORD error, Transfer& t)
{
	switch (error) {
	case ERROR_WINHTTP_NAME_NOT_RESOLVED: return 6;              // CURLE_COULDNT_RESOLVE_HOST
	case ERROR_WINHTTP_CANNOT_CONNECT: return 7;                 // CURLE_COULDNT_CONNECT
	case ERROR_WINHTTP_TIMEOUT: return 28;                       // CURLE_OPERATION_TIMEDOUT
	case ERROR_WINHTTP_INVALID_URL: case ERROR_WINHTTP_UNRECOGNIZED_SCHEME: return 3; // CURLE_URL_MALFORMAT
	case ERROR_WINHTTP_SECURE_FAILURE: case ERROR_WINHTTP_SECURE_INVALID_CA: case ERROR_WINHTTP_SECURE_CERT_DATE_INVALID:
	case ERROR_WINHTTP_SECURE_CERT_CN_INVALID: case ERROR_WINHTTP_SECURE_CERT_REVOKED: case ERROR_WINHTTP_SECURE_INVALID_CERT:
	case ERROR_WINHTTP_SECURE_CERT_WRONG_USAGE: case ERROR_WINHTTP_SECURE_CHANNEL_ERROR:
		t.verify_result = static_cast<long>(error);
		return 60;                                               // CURLE_PEER_FAILED_VERIFICATION
	case ERROR_WINHTTP_OPERATION_CANCELLED: return 42;           // CURLE_ABORTED_BY_CALLBACK
	case ERROR_WINHTTP_INVALID_SERVER_RESPONSE: return 8;        // CURLE_WEIRD_SERVER_REPLY
	default: return 56;                                          // CURLE_RECV_ERROR
	}
}

// The value of a header in a block of header lines (empty: not there).
inline std::string HeaderValue(const std::string& headers, const char* name)
{
	const std::size_t n = std::strlen(name);
	for (std::size_t at = headers.find("\r\n"); at != std::string::npos; at = headers.find("\r\n", at + 2)) {
		const char* line = headers.c_str() + at + 2;
		if (_strnicmp(line, name, n) != 0 || line[n] != ':') continue;
		std::size_t from = at + 2 + n + 1; const std::size_t to = headers.find("\r\n", from);
		while (from < headers.size() && (headers[from] == ' ' || headers[from] == '\t')) ++from;
		return headers.substr(from, to == std::string::npos ? to : to - from);
	}
	return {};
}

// What a transfer has got so far, for going on where it broke off.
struct Progress {
	std::uint64_t received = 0, length = 0;   // length: of the whole body, 0 when unknown
	std::string validator;                    // ETag (strong) or Last-Modified, empty: cannot go on
	bool begun = false;                       // the headers have gone to the guest
};
enum class Outcome { finished, failed, broken }; // broken: the body broke off and can be continued

inline Outcome Attempt(Transfer& t, Progress& got, const wchar_t* host, INTERNET_PORT port, const std::wstring& object, bool secure, ULONGLONG deadline, DWORD& error)
{
	error = 0;
	HINTERNET session = Session();
	if (session == nullptr) { error = GetLastError(); return Outcome::failed; }
	HINTERNET connection = WinHttpConnect(session, host, port, 0);
	if (connection == nullptr) { error = GetLastError(); return Outcome::failed; }
	HINTERNET request = WinHttpOpenRequest(connection, t.method.c_str(), object.c_str(), nullptr, WINHTTP_NO_REFERER,
	                                       WINHTTP_DEFAULT_ACCEPT_TYPES, secure ? WINHTTP_FLAG_SECURE : 0);
	if (request == nullptr) { error = GetLastError(); WinHttpCloseHandle(connection); return Outcome::failed; }
	{
		std::lock_guard l(t.m);
		if (t.cancel.load()) { WinHttpCloseHandle(request); WinHttpCloseHandle(connection); error = ERROR_WINHTTP_OPERATION_CANCELLED; return Outcome::failed; }
		t.request = request; t.connection = connection;
	}
	// the handles are closed here when the attempt ends, unless lbnet_close already closed them
	struct Handles { Transfer& t; ~Handles() {
		std::lock_guard l(t.m);
		if (t.request) { WinHttpCloseHandle(t.request); t.request = nullptr; }
		if (t.connection) { WinHttpCloseHandle(t.connection); t.connection = nullptr; }
	} } handles{t};
	DWORD feature = WINHTTP_DISABLE_REDIRECTS;
	WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &feature, sizeof feature);
	if (t.flags & kFlagDecompress) { DWORD all = WINHTTP_DECOMPRESSION_FLAG_ALL; WinHttpSetOption(request, WINHTTP_OPTION_DECOMPRESSION, &all, sizeof all); }
	if (t.flags & kFlagNoVerify) {
		DWORD ignore = SECURITY_FLAG_IGNORE_UNKNOWN_CA | SECURITY_FLAG_IGNORE_CERT_DATE_INVALID | SECURITY_FLAG_IGNORE_CERT_CN_INVALID | SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE;
		WinHttpSetOption(request, WINHTTP_OPTION_SECURITY_FLAGS, &ignore, sizeof ignore);
	}
	// The longest silence that is waited for: the idle time, or what is left of the time for the whole transfer (0: no limit).
	const auto silence = [&]() -> int {
		ULONGLONG ms = t.idle_ms;
		if (deadline) { const ULONGLONG now = GetTickCount64(), left = now < deadline ? deadline - now : 1; if (ms == 0 || left < ms) ms = left; }
		return static_cast<int>((std::min)(ms, static_cast<ULONGLONG>(0x7fffffff)));
	};
	const int connect = t.connect_ms ? static_cast<int>((std::min)(t.connect_ms, 0x7fffffffu)) : 60000;
	WinHttpSetTimeouts(request, connect, connect, silence(), silence());
	DWORD response = static_cast<DWORD>(silence()); // (waiting for the answer has a limit of its own, 90 s without this)
	if (response == 0) response = 0xffffffff;
	WinHttpSetOption(request, WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, &response, sizeof response);
	std::wstring lines = t.headers;
	if (got.received) lines += L"Range: bytes=" + std::to_wstring(got.received) + L"-\r\nIf-Range: " + Wide(got.validator.c_str()) + L"\r\n";
	const Outcome early = got.received ? Outcome::broken : Outcome::failed; // (a try at going on that fails may be tried again)
	BOOL ok = WinHttpSendRequest(request, lines.empty() ? WINHTTP_NO_ADDITIONAL_HEADERS : lines.c_str(),
	                             lines.empty() ? 0 : static_cast<DWORD>(-1L), t.body.empty() ? WINHTTP_NO_REQUEST_DATA : t.body.data(),
	                             static_cast<DWORD>(t.body.size()), static_cast<DWORD>(t.body.size()), 0);
	if (ok) ok = WinHttpReceiveResponse(request, nullptr);
	if (!ok) { error = GetLastError(); return early; }

	DWORD size = 0;
	WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, WINHTTP_HEADER_NAME_BY_INDEX, WINHTTP_NO_OUTPUT_BUFFER, &size, WINHTTP_NO_HEADER_INDEX);
	std::wstring raw(size / sizeof(wchar_t) + 1, L'\0');
	if (!WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, WINHTTP_HEADER_NAME_BY_INDEX, raw.data(), &size, WINHTTP_NO_HEADER_INDEX)) {
		error = GetLastError(); return early;
	}
	raw.resize(size / sizeof(wchar_t));
	std::string headers = Narrow(raw.data(), raw.size());
	DWORD status = 0, status_size = sizeof status;
	WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX, &status, &status_size, WINHTTP_NO_HEADER_INDEX);
	if (got.begun) {
		// Going on: only with the same file from exactly this place. Another answer (changed file, no ranges) ends the transfer with the error it broke off with.
		unsigned long long from = 0;
		if (status != 206 || std::sscanf(HeaderValue(headers, "Content-Range").c_str(), "bytes %llu-", &from) != 1 || from != got.received) {
			if (Trace()) std::fprintf(stderr, "LB_NET cannot go on: status %lu\n", status);
			error = 0; return status >= 500 ? Outcome::broken : Outcome::failed;
		}
	} else {
		// WinHTTP reports an HTTP/2 response as "HTTP/2.0"; curl's status line says "HTTP/2".
		if (headers.rfind("HTTP/2.0 ", 0) == 0) headers.replace(0, 8, "HTTP/2");
		while (headers.size() >= 2 && headers.compare(headers.size() - 2, 2, "\r\n") == 0 &&
		       !(headers.size() >= 4 && headers.compare(headers.size() - 4, 4, "\r\n\r\n") == 0))
			headers += "\r\n";
		if (headers.size() < 4 || headers.compare(headers.size() - 4, 4, "\r\n\r\n") != 0) headers += "\r\n\r\n";
		const std::string coding = HeaderValue(headers, "Content-Encoding");
		if (!(t.flags & kFlagHead) && _wcsicmp(t.method.c_str(), L"HEAD") != 0 && (coding.empty() || _stricmp(coding.c_str(), "identity") == 0) && status != 204 && status != 304) {
			got.length = std::strtoull(HeaderValue(headers, "Content-Length").c_str(), nullptr, 10);
			std::string tag = HeaderValue(headers, "ETag");
			if (tag.rfind("W/", 0) == 0) tag.clear();
			if (tag.empty()) tag = HeaderValue(headers, "Last-Modified");
			if (status == 200 && got.length && t.body.empty() && _wcsicmp(t.method.c_str(), L"GET") == 0 && _stricmp(HeaderValue(headers, "Accept-Ranges").c_str(), "bytes") == 0 &&
			    t.headers.find(L"Range:") == std::wstring::npos) got.validator = tag;
		}
		got.begun = true;
		Push(t, kHeaders, std::move(headers));
	}
	if (t.flags & kFlagHead) return Outcome::finished;

	// LogicBridge diagnostic (LB_NET_DUMP=<folder>): each response body is also written to <folder>\<n>_<name>.
	FILE* dump = nullptr;
	if (const char* folder = std::getenv("LB_NET_DUMP")) {
		static std::atomic<int> serial{0};
		const auto slash = t.url.find_last_of(L'/');
		std::wstring name = std::wstring(folder, folder + std::strlen(folder)) + L"\\" + std::to_wstring(++serial) + L"_" +
			(slash == std::wstring::npos ? std::wstring(L"body") : t.url.substr(slash + 1));
		_wfopen_s(&dump, name.c_str(), L"wb");
	}
	struct DumpClose { FILE*& f; ~DumpClose() { if (f) std::fclose(f); } } dump_close{dump};
	std::string block(64 * 1024, '\0');
	for (;;) {
		if (t.cancel.load()) { error = ERROR_WINHTTP_OPERATION_CANCELLED; return Outcome::failed; }
		DWORD part = 0;
		if (deadline) WinHttpSetTimeouts(request, connect, connect, silence(), silence());
		if (!WinHttpReadData(request, block.data(), static_cast<DWORD>(block.size()), &part)) { error = GetLastError(); return Outcome::broken; }
		if (part == 0) break;
		if (dump) std::fwrite(block.data(), 1, part, dump);
		got.received += part;
		Push(t, kBody, block.substr(0, part));
	}
	if (got.length && got.received < got.length) { error = ERROR_HANDLE_EOF; return Outcome::broken; }
	return Outcome::finished;
}

inline DWORD WINAPI Run(LPVOID p)
{
	std::shared_ptr<Transfer> keep(*static_cast<std::shared_ptr<Transfer>*>(p));
	delete static_cast<std::shared_ptr<Transfer>*>(p);
	Transfer& t = *keep;
	const auto fail = [&](DWORD error) { if (Trace()) std::fprintf(stderr, "LB_NET WinHTTP error %lu\n", error); Push(t, kDone, {}, error == ERROR_HANDLE_EOF ? 18 /* CURLE_PARTIAL_FILE */ : CurlCode(error, t)); };

	std::wstring address = t.url;
	if (const char* map = std::getenv("LB_TEST_NET_MAP")) {
		const std::wstring both = Wide(map); const auto cut = both.find(L'=');
		bool ours = cut != std::wstring::npos && cut > 0 && address.compare(0, cut, both, 0, cut) == 0;
		if (const char* except = std::getenv("LB_TEST_NET_NOT")) { // (';'-separated parts of addresses that go where they always go)
			const std::wstring list = Wide(except) + L";";
			for (std::size_t from = 0, to; ours && (to = list.find(L';', from)) != std::wstring::npos; from = to + 1) if (to > from && address.find(list.substr(from, to - from)) != std::wstring::npos) ours = false;
		}
		if (ours) address = both.substr(cut + 1) + address.substr(cut);
	}
	URL_COMPONENTS u{}; u.dwStructSize = sizeof u;
	wchar_t host[256] = L"", path[8192] = L"", extra[8192] = L"";
	u.lpszHostName = host; u.dwHostNameLength = 256; u.lpszUrlPath = path; u.dwUrlPathLength = 8192;
	u.lpszExtraInfo = extra; u.dwExtraInfoLength = 8192;
	if (!WinHttpCrackUrl(address.c_str(), 0, 0, &u)) { fail(GetLastError()); return 0; }
	if (u.nScheme != INTERNET_SCHEME_HTTP && u.nScheme != INTERNET_SCHEME_HTTPS) { Push(t, kDone, {}, 1 /* CURLE_UNSUPPORTED_PROTOCOL */); return 0; }
	const std::wstring object = std::wstring(path) + extra;
	const ULONGLONG deadline = t.total_ms ? GetTickCount64() + t.total_ms : 0;

	Progress got;
	DWORD reason = 0;
	for (int tries = 0;;) {
		const std::uint64_t before = got.received;
		DWORD error = 0;
		const Outcome outcome = Attempt(t, got, host, u.nPort, object, u.nScheme == INTERNET_SCHEME_HTTPS, deadline, error);
		if (outcome == Outcome::finished) { Push(t, kDone, {}, 0); return 0; }
		if (t.cancel.load()) { fail(ERROR_WINHTTP_OPERATION_CANCELLED); return 0; }
		if (error) reason = error;
		if (got.received != before) tries = 0;
		if (outcome == Outcome::failed || got.validator.empty() || got.received == 0 || ++tries > 6 || (deadline && GetTickCount64() >= deadline)) { fail(reason); return 0; }
		const DWORD pause = tries == 1 ? 1000 : tries == 2 ? 2000 : tries == 3 ? 5000 : tries == 4 ? 10000 : 30000;
		if (Trace()) std::fprintf(stderr, "LB_NET broke off at %llu of %llu (error %lu), going on in %lu ms\n", static_cast<unsigned long long>(got.received), static_cast<unsigned long long>(got.length), reason, pause);
		std::unique_lock l(t.m);
		t.cv.wait_for(l, std::chrono::milliseconds(pause), [&] { return t.cancel.load(); });
	}
}

// Starts a transfer. headers: request header lines, each ending with CRLF. flags: kFlag*. Answers a handle (0: no
// memory or thread).
// idle_ms: the longest silence of the server that is waited for (0: no limit).
LB_SYSV inline std::uint64_t StartIdle(const char* method, const char* url, const char* headers, const void* body, std::uint64_t body_length,
                                       std::uint32_t flags, std::uint32_t connect_ms, std::uint32_t total_ms, std::uint32_t idle_ms)
{
	auto t = std::make_shared<Transfer>();
	t->method = Wide(method && *method ? method : ((flags & kFlagHead) ? "HEAD" : "GET"));
	t->url = Wide(url); t->headers = Wide(headers);
	if (body && body_length) t->body.assign(static_cast<const char*>(body), static_cast<std::size_t>(body_length));
	t->flags = flags; t->connect_ms = connect_ms; t->total_ms = total_ms; t->idle_ms = idle_ms;
	const std::uint64_t id = NextId()++;
	if (Trace()) std::fprintf(stderr, "LB_NET start %llu %s %s flags=%u body=%llu\n", static_cast<unsigned long long>(id), method ? method : "", url ? url : "", flags, static_cast<unsigned long long>(body_length));
	{ std::lock_guard l(RegistryLock()); Registry()[id] = t; }
	auto* arg = new std::shared_ptr<Transfer>(t);
	HANDLE th = CreateThread(nullptr, 0, Run, arg, 0, nullptr);
	if (th == nullptr) { delete arg; std::lock_guard l(RegistryLock()); Registry().erase(id); return 0; }
	CloseHandle(th);
	return id;
}
LB_SYSV inline std::uint64_t Start(const char* method, const char* url, const char* headers, const void* body, std::uint64_t body_length,
                                   std::uint32_t flags, std::uint32_t connect_ms, std::uint32_t total_ms)
{
	return StartIdle(method, url, headers, body, body_length, flags, connect_ms, total_ms, 60000);
}

inline std::shared_ptr<Transfer> Find(std::uint64_t id)
{
	std::lock_guard l(RegistryLock());
	auto it = Registry().find(id);
	return it == Registry().end() ? nullptr : it->second;
}

// Takes up to `capacity` bytes of the transfer's next event into `buffer`: the event's kind (0: none queued),
// *length the bytes copied, *code the result of a kDone event. The rest of a larger event stays queued.
LB_SYSV inline std::uint32_t Next(std::uint64_t id, void* buffer, std::uint64_t capacity, std::uint64_t* length, std::int64_t* code)
{
	auto t = Find(id);
	if (length) *length = 0;
	if (code) *code = 0;
	if (!t) return kNone;
	std::lock_guard l(t->m);
	if (t->events.empty()) return kNone;
	Event& e = t->events.front();
	const std::uint32_t kind = e.kind;
	const std::size_t n = (std::min)(static_cast<std::size_t>(capacity), e.data.size());
	if (n && buffer) std::memcpy(buffer, e.data.data(), n);
	if (length) *length = n;
	if (code) *code = e.code;
	t->queued -= n;
	if (n < e.data.size()) e.data.erase(0, n);
	else t->events.pop_front();
	t->cv.notify_all();
	return kind;
}

// Whether the transfer has an event queued.
LB_SYSV inline int Ready(std::uint64_t id)
{
	auto t = Find(id);
	if (!t) return 0;
	std::lock_guard l(t->m);
	return t->events.empty() ? 0 : 1;
}

// Waits up to `ms` milliseconds for any transfer to queue an event.
LB_SYSV inline void Wait(std::uint32_t ms) { WaitForSingleObject(WakeEvent(), ms); }

// The Windows error of a failed certificate check (CURLINFO_SSL_VERIFYRESULT), 0 if none.
LB_SYSV inline long VerifyResult(std::uint64_t id) { auto t = Find(id); return t ? t->verify_result : 0; }

// Ends a transfer: a running request is cancelled; its thread ends on its own.
LB_SYSV inline void Close(std::uint64_t id)
{
	std::shared_ptr<Transfer> t;
	{ std::lock_guard l(RegistryLock()); auto it = Registry().find(id); if (it == Registry().end()) return; t = it->second; Registry().erase(it); }
	t->cancel.store(true);
	{
		std::lock_guard l(t->m);
		// closing the handles makes a blocking WinHTTP call of the transfer's thread return
		if (t->request) { WinHttpCloseHandle(t->request); t->request = nullptr; }
		if (t->connection) { WinHttpCloseHandle(t->connection); t->connection = nullptr; }
		t->events.clear(); t->queued = 0;
	}
	t->cv.notify_all();
}

// Network reachability for the guest's Network framework (NWPathMonitor): Windows' own connectivity hint
// (GetNetworkConnectivityHint, Windows 10 2004 and later), looked up at run time. Packed as
// level | cost << 8 | approaching-data-limit << 16 | over-data-limit << 17 | roaming << 18, with the Windows values
// (level: 1 none, 2 local access, 3 internet access, 4 constrained internet access, 5 hidden; cost: 1 unrestricted,
// 2 fixed, 3 variable). 0 when Windows cannot say.
LB_SYSV inline std::uint32_t Connectivity()
{
	struct Hint { int level; int cost; BOOLEAN approaching; BOOLEAN over; BOOLEAN roaming; };
	using Fn = DWORD (WINAPI*)(Hint*);
	static const Fn fn = [] {
		HMODULE m = LoadLibraryW(L"iphlpapi.dll");
		return m ? reinterpret_cast<Fn>(GetProcAddress(m, "GetNetworkConnectivityHint")) : nullptr;
	}();
	if (fn == nullptr) return 0;
	Hint h{};
	if (fn(&h) != NO_ERROR) return 0;
	return static_cast<std::uint32_t>(h.level & 0xff) | (static_cast<std::uint32_t>(h.cost & 0xff) << 8) |
		(h.approaching ? 1u << 16 : 0) | (h.over ? 1u << 17 : 0) | (h.roaming ? 1u << 18 : 0);
}


// The hardware address of the network interface that macOS would name en0: the first built-in physical network
// adapter. Windows lists the adapters with GetIfTable2; physical (hardware, not filter) adapters with a 6-byte address
// count, wired Ethernet before Wi-Fi, then in the order of their interface LUIDs. LB_EN0_ADAPTER=<part of the
// adapter's alias or description> picks another of this computer's own adapters. Writes 6 bytes; 1 when found.
LB_SYSV inline int PrimaryMac(unsigned char* out)
{
	if (out == nullptr) return 0;
	using GetTable = DWORD (WINAPI*)(PMIB_IF_TABLE2*);
	using FreeTable = void (WINAPI*)(PVOID);
	static HMODULE m = LoadLibraryW(L"iphlpapi.dll");
	static const GetTable get = m ? reinterpret_cast<GetTable>(GetProcAddress(m, "GetIfTable2")) : nullptr;
	static const FreeTable release = m ? reinterpret_cast<FreeTable>(GetProcAddress(m, "FreeMibTable")) : nullptr;
	if (get == nullptr || release == nullptr) return 0;
	PMIB_IF_TABLE2 table = nullptr;
	if (get(&table) != NO_ERROR || table == nullptr) return 0;
	const char* want = std::getenv("LB_EN0_ADAPTER");
	std::wstring wantW;
	if (want) { for (const char* c = want; *c; ++c) wantW += static_cast<wchar_t>(towlower(static_cast<unsigned char>(*c))); }
	const MIB_IF_ROW2* best = nullptr;
	auto rank = [](const MIB_IF_ROW2& r) { return r.Type == IF_TYPE_ETHERNET_CSMACD ? 0 : r.Type == IF_TYPE_IEEE80211 ? 1 : 2; };
	static bool logged = false;
	for (ULONG i = 0; i < table->NumEntries; ++i) {
		const MIB_IF_ROW2& r = table->Table[i];
		if (!r.InterfaceAndOperStatusFlags.HardwareInterface || r.InterfaceAndOperStatusFlags.FilterInterface || r.PhysicalAddressLength != 6) continue;
		if (rank(r) > 1) continue;
		if (!logged) std::fprintf(stderr, "LB_EN0 candidate \"%ls\" (%ls) type=%lu luid=%llu %02X:%02X:%02X:%02X:%02X:%02X\n", r.Alias, r.Description,
			static_cast<unsigned long>(r.Type), static_cast<unsigned long long>(r.InterfaceLuid.Value), r.PhysicalAddress[0], r.PhysicalAddress[1],
			r.PhysicalAddress[2], r.PhysicalAddress[3], r.PhysicalAddress[4], r.PhysicalAddress[5]);
		if (!wantW.empty()) {
			std::wstring hay = std::wstring(r.Alias) + L" " + r.Description;
			for (auto& c : hay) c = static_cast<wchar_t>(towlower(c));
			if (hay.find(wantW) == std::wstring::npos) continue;
		}
		if (best == nullptr || rank(r) < rank(*best) || (rank(r) == rank(*best) && r.InterfaceLuid.Value < best->InterfaceLuid.Value)) best = &r;
	}
	const int found = best != nullptr;
	if (found) std::memcpy(out, best->PhysicalAddress, 6);
	if (!logged) { logged = true; if (found) std::fprintf(stderr, "LB_EN0 is \"%ls\"\n", best->Alias); else std::fprintf(stderr, "LB_EN0 no physical adapter\n"); }
	release(table);
	return found;
}

inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strncmp(n, "lbnet_", 6) != 0) return 0;
	struct Entry { const char* name; std::uintptr_t address; };
#define LB_E(sym, fn) {sym, reinterpret_cast<std::uintptr_t>(&fn)}
	static const Entry entries[] = {
		LB_E("lbnet_start", Start), LB_E("lbnet_start_idle", StartIdle), LB_E("lbnet_next", Next), LB_E("lbnet_ready", Ready), LB_E("lbnet_wait", Wait),
		LB_E("lbnet_verify_result", VerifyResult), LB_E("lbnet_close", Close),
		LB_E("lbnet_connectivity", Connectivity), LB_E("lbnet_primary_mac", PrimaryMac),
	};
#undef LB_E
	for (const auto& e : entries)
		if (std::strcmp(n, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_net
