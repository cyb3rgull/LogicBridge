// LogicBridge: which audio devices there are, in which modes, and what each can do (R558; included by lb_audio.hpp, within lb_audio).
//
// Every endpoint of Windows is a device in shared mode, and once more in exclusive mode where its driver allows that; every ASIO driver is a device for its
// outputs and one for its inputs. So the mode is chosen where the device is chosen: in Logic's own audio settings.
//
// What a driver can do has to be asked of the driver. That is done by a program of its own (lbaudioscan.exe, one process for each ASIO driver: one that hangs
// or crashes takes nothing with it) and kept in a file, so that the devices are known when Logic starts. The starter runs `lbaudioscan watch` beside Logic, which
// asks again when a device comes or goes; this process, which may not start programs, reads the file again when it has changed.
struct DeviceInfo { // shared with the guest (lbau_device_t)
	Endpoint endpoint;             // uid: see lb_audio.hpp. In shared mode the periods are those of the engine, else min_period is the smallest IO size
	std::uint32_t backend, rates;  // Backend; bits of kRates, 0: every rate (Windows converts in shared mode, else lb_audio_convert.inc where the device does not know one)
	std::uint32_t reserved[2];
	char maker[64];
};
struct AsioCaps { std::uint32_t state = 0, inputs = 0, outputs = 0, rates = 0; long least = 0, most = 0, preferred = 0, step = 0; }; // state 1: usable, 2: it cannot say now
struct ExclusiveCaps { std::uint32_t channels = 0, rates = 0; long long least = 0; bool busy = false; }; // least: the shortest period in 100 ns; busy: it cannot say now
inline const char* AsioTestId() { static const char* id = _wgetenv(L"LB_ASIO_TEST") != nullptr ? "{4C420000-5445-5354-4153-494F44524956}" : nullptr; return id; }

// ---- asking (in lbaudioscan.exe)
inline AsioCaps AskAsio(const char* id)
{
	AsioCaps caps; AsioDriver* d = AsioDriver::Of(id); if (d == nullptr) return caps;
	std::lock_guard<std::mutex> g(d->config);
	d->Run([&]() -> HRESULT {
		if (d->created) return E_FAIL;
		HRESULT hr = d->asio != nullptr ? S_OK : d->Load(); if (FAILED(hr)) return hr;
		lb_asio::Long in = 0, out = 0; if (d->asio->getChannels(&in, &out) != 0 || d->asio->getBufferSize(&caps.least, &caps.most, &caps.preferred, &caps.step) != 0) return E_FAIL;
		in = (std::min)(in, AsioDriver::kMostChannels); out = (std::min)(out, AsioDriver::kMostChannels);
		auto known = [&](lb_asio::Long input) { lb_asio::Channel c{}; c.isInput = input; return d->asio->getChannelInfo(&c) == 0 && AsioDriver::FormatOf(c.type) != Sample::None; };
		caps.inputs = in > 0 && known(1) ? static_cast<std::uint32_t>(in) : 0; caps.outputs = out > 0 && known(0) ? static_cast<std::uint32_t>(out) : 0;
		double now = 0; lb_asio::Long told = d->asio->getSampleRate(&now); std::string answers;
		for (const double r : {48000.0, 44100.0}) if (told != 0 || now <= 0) { d->asio->setSampleRate(r); told = d->asio->getSampleRate(&now); } // (its device may be in use)
		for (int i = 0; i < 6; ++i) { const lb_asio::Long e = d->asio->canSampleRate(kRates[i]); if (e == 0 || e == lb_asio::kSuccess) caps.rates |= 1u << i; else if (told == 0 && now == kRates[i]) caps.rates |= 1u << i; else answers += " " + std::to_string(static_cast<int>(kRates[i])) + ":" + std::to_string(e); }
		if (!answers.empty()) std::fprintf(stderr, "LB_ASIO %s runs at %.0f Hz (%ld); rates it refuses:%s\n", id, now, told, answers.c_str());
		caps.state = caps.rates == 0 && (told != 0 || now <= 0) ? 2 : caps.rates != 0 && caps.inputs + caps.outputs != 0 ? 1 : 0;
		d->Unload(); return S_OK;
	});
	return caps;
}
inline ExclusiveCaps AskExclusive(IMMDevice* device)
{
	ExclusiveCaps caps; IAudioClient* client = nullptr; WAVEFORMATEX* mix = nullptr;
	if (FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client))) || client == nullptr) return caps;
	std::uint32_t usual = 2; if (SUCCEEDED(client->GetMixFormat(&mix)) && mix != nullptr) { usual = mix->nChannels; CoTaskMemFree(mix); }
	for (const std::uint32_t channels : {usual, 2u, 1u, 4u, 6u, 8u}) {
		ExclusiveFormat f; const DWORD mask = MaskOf(client, channels);
		for (int i = 0; i < 6; ++i) { HRESULT why = S_OK; if (FindExclusive(client, kRates[i], channels, mask, f, &why)) caps.rates |= 1u << i; else if (why == AUDCLNT_E_DEVICE_IN_USE) caps.busy = true; }
		if (caps.rates != 0) { caps.channels = channels; break; }
	}
	REFERENCE_TIME normal = 0, least = 0; if (SUCCEEDED(client->GetDevicePeriod(&normal, &least))) caps.least = least;
	client->Release(); return caps;
}
inline std::string Line(const char* id, const AsioCaps& c) { char t[256]; std::snprintf(t, sizeof t, "asio %s %u %u %u %u %ld %ld %ld %ld\n", id, c.state, c.inputs, c.outputs, c.rates, c.least, c.most, c.preferred, c.step); return t; }
inline std::string Line(const char* id, const ExclusiveCaps& c) { char t[256]; std::snprintf(t, sizeof t, "exclusive %s %u %u %lld\n", id, c.channels, c.rates, c.least); return t; }
inline std::string AskEveryExclusive()
{
	std::string text; IMMDeviceCollection* all = nullptr; UINT count = 0;
	if (Enumerator() == nullptr || FAILED(Enumerator()->EnumAudioEndpoints(eAll, DEVICE_STATE_ACTIVE, &all)) || all == nullptr) return text;
	all->GetCount(&count);
	for (UINT i = 0; i < count; ++i) {
		IMMDevice* d = nullptr; LPWSTR id = nullptr; if (FAILED(all->Item(i, &d)) || d == nullptr) continue;
		if (SUCCEEDED(d->GetId(&id)) && id != nullptr) { char uid[160]; Utf8(id, uid, sizeof uid); CoTaskMemFree(id); const ExclusiveCaps c = AskExclusive(d); if (!c.busy) text += Line(uid, c); }
		d->Release();
	}
	all->Release(); return text;
}

// ---- knowing
struct AsioName { std::string id, name; };
inline std::vector<AsioName> AsioDrivers() // as they are registered
{
	std::vector<AsioName> all; HKEY root = nullptr;
	if (AsioTestId() != nullptr) all.push_back({AsioTestId(), "LogicBridge Test ASIO"});
	if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\ASIO", 0, KEY_READ | KEY_WOW64_64KEY, &root) != ERROR_SUCCESS) return all;
	for (DWORD i = 0;; ++i) {
		wchar_t key[128], id[64]{}; DWORD n = 128, size = sizeof id - sizeof(wchar_t);
		if (RegEnumKeyExW(root, i, key, &n, nullptr, nullptr, nullptr, nullptr) != ERROR_SUCCESS) break;
		if (RegGetValueW(root, key, L"CLSID", RRF_RT_REG_SZ, nullptr, id, &size) != ERROR_SUCCESS) continue;
		wchar_t server[160]; HKEY in = nullptr; swprintf(server, 160, L"SOFTWARE\\Classes\\CLSID\\%ls\\InprocServer32", id); // (a 32 bit driver alone cannot be used here)
		if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, server, 0, KEY_READ | KEY_WOW64_64KEY, &in) != ERROR_SUCCESS) continue;
		RegCloseKey(in);
		char name[128], text[64]; Utf8(key, name, sizeof name); Utf8(id, text, sizeof text); std::string shown = name;
		std::string low = shown; for (char& c : low) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
		if (low.find("asio") == std::string::npos) shown += " (ASIO)";
		all.push_back({text, shown});
	}
	RegCloseKey(root); return all;
}
class Catalog {
public:
	static Catalog& One() { static auto* c = new Catalog; return *c; }
	bool Exclusive(const std::string& id, ExclusiveCaps& out) { std::lock_guard<std::mutex> g(lock_); Load(); const auto it = exclusive_.find(id); if (it == exclusive_.end()) return false; out = it->second; return true; }
	bool Asio(const std::string& id, AsioCaps& out) { std::lock_guard<std::mutex> g(lock_); Load(); const auto it = asio_.find(id); if (it == asio_.end()) return false; out = it->second; return true; }
	void Begin() { static std::once_flag once; std::call_once(once, [this] { if (_wgetenv(L"LB_AUDIO_NO_SCAN") == nullptr) CloseHandle(CreateThread(nullptr, 0, &Keep, this, 0, nullptr)); }); }
	// What the scanner says, taken over. True: it is something new.
	bool Learn(const std::string& text)
	{
		std::lock_guard<std::mutex> g(lock_); Load(); return Parse(text);
	}
	void Save()
	{
		std::string text = "lbaudio 1\n";
		{ std::lock_guard<std::mutex> g(lock_); if (!set_.empty()) text += "devices " + set_ + "\n"; for (const auto& [id, c] : exclusive_) text += Line(id.c_str(), c); for (const auto& [id, c] : asio_) if (AsioTestId() == nullptr || id != AsioTestId()) text += Line(id.c_str(), c); }
		const auto path = Path(); if (path.empty()) return;
		std::error_code e; std::filesystem::create_directories(path.parent_path(), e); auto part = path; part += L".part";
		if (FILE* f = _wfopen(part.c_str(), L"wb")) { std::fwrite(text.data(), 1, text.size(), f); std::fclose(f); std::filesystem::rename(part, path, e); }
	}
	static std::filesystem::path Path()
	{
		if (const wchar_t* own = _wgetenv(L"LB_AUDIO_CACHE")) return own;
		const wchar_t* local = _wgetenv(L"LOCALAPPDATA"); return local != nullptr && *local != 0 ? std::filesystem::path(local) / L"LogicBridge" / L"audio-v1.txt" : std::filesystem::path();
	}
	// ---- in lbaudioscan.exe
	// Asks everything that can be asked now. A driver that a LogicBridge has open is left alone: it is there, and most serve one program at a time.
	// Asking an ASIO driver can end every stream of its device, also those of other programs (one maker's does): a driver that is known to work is therefore
	// asked again only with `all`, which is before Logic plays anything and only when the devices are others than those the file was written with.
	void Ask(bool all)
	{
		const std::string now = Set();
		Learn(Scan(L"exclusive", 20000));
		for (const auto& d : AsioDrivers()) {
			if (AsioTestId() != nullptr && d.id == AsioTestId()) continue;
			if (AsioCaps c; !all && Asio(d.id, c) && c.state == 1) continue;
			if (HANDLE used = OpenMutexW(SYNCHRONIZE, FALSE, AsioDriver::Mark(d.id).c_str())) { CloseHandle(used); continue; }
			const std::string said = Scan(L"asio " + std::wstring(d.id.begin(), d.id.end()), 15000); Learn(said.empty() ? Line(d.id.c_str(), AsioCaps{}) : said);
		}
		if (all) { std::lock_guard<std::mutex> g(lock_); set_ = now; }
		Save();
	}
	// The devices and drivers that are there now, as one word.
	static std::string Set()
	{
		std::set<std::string> ids; for (std::uint32_t direction = 0; direction < 2; ++direction) { Endpoint e; for (std::uint32_t i = 0; EndpointAt(direction, i, &e) == 0; ++i) if (e.available && std::strchr(e.uid, '{') != nullptr) ids.insert(e.uid); }
		for (const auto& d : AsioDrivers()) ids.insert(d.id);
		std::uint64_t h = 1469598103934665603ull; for (const auto& id : ids) for (const char c : id + '\n') h = (h ^ static_cast<unsigned char>(c)) * 1099511628211ull;
		char t[24]; std::snprintf(t, sizeof t, "%016llx", static_cast<unsigned long long>(h)); return t;
	}
	// As long as the process `parent` runs: at once, and whenever a device came or went.
	void Watch(DWORD parent)
	{
		HANDLE p = OpenProcess(SYNCHRONIZE, FALSE, parent); if (p == nullptr) return;
		std::uint32_t known = Changed().count.load();
		bool all; { std::lock_guard<std::mutex> g(lock_); Load(); all = set_ != Set(); }
		for (DWORD wait = 0; WaitForSingleObject(p, wait) == WAIT_TIMEOUT; wait = 1500, all = false) { // (its driver may need a moment until it answers)
			known = Changed().count.load(); Ask(all);
			while (Changed().count.load() == known) if (WaitForSingleObject(p, 1000) != WAIT_TIMEOUT) return;
		}
	}
	// Runs lbaudioscan.exe on a desktop nobody looks at (drivers put up windows when their device is missing) and answers its output.
	static std::string Scan(const std::wstring& arguments, DWORD limit)
	{
		wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH);
		const wchar_t* other = _wgetenv(L"LB_AUDIO_SCANNER"); const std::filesystem::path tool = other ? std::filesystem::path(other) : std::filesystem::path(self).parent_path() / L"lbaudioscan.exe";
		SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE}; HANDLE out = nullptr, in = nullptr; if (!CreatePipe(&out, &in, &sa, 1 << 16)) return "";
		SetHandleInformation(out, HANDLE_FLAG_INHERIT, 0);
		HANDLE nowhere = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, nullptr);
		STARTUPINFOW si{}; si.cb = sizeof si; si.dwFlags = STARTF_USESTDHANDLES; si.hStdOutput = in; si.hStdError = nowhere;
		static HDESK apart = CreateDesktopW(L"LogicBridgeCheck", nullptr, nullptr, 0, GENERIC_ALL, nullptr); wchar_t where[] = L"LogicBridgeCheck"; if (apart) si.lpDesktop = where;
		PROCESS_INFORMATION pi{}; std::wstring line = L"\"" + tool.native() + L"\" " + arguments; std::string text;
		const BOOL ok = CreateProcessW(tool.c_str(), line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW | BELOW_NORMAL_PRIORITY_CLASS, nullptr, nullptr, &si, &pi);
		CloseHandle(in); CloseHandle(nowhere);
		if (ok) {
			if (WaitForSingleObject(pi.hProcess, limit) != WAIT_OBJECT_0) TerminateProcess(pi.hProcess, 99);
			WaitForSingleObject(pi.hProcess, 2000); CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
			for (;;) { DWORD there = 0, n = 0; char part[4096]; if (!PeekNamedPipe(out, nullptr, 0, nullptr, &there, nullptr) || there == 0 || !ReadFile(out, part, sizeof part, &n, nullptr) || n == 0) break; text.append(part, n); }
		} else std::fprintf(stderr, "LB_AUDIO the scanner did not start: %lu\n", GetLastError());
		CloseHandle(out); return text;
	}
private:
	void Load() { if (loaded_) return; loaded_ = true; Read(); }
	bool Parse(const std::string& text)
	{
		bool fresh = false;
		for (std::size_t a = 0, b; a < text.size(); a = b + 1) {
			b = text.find('\n', a); if (b == std::string::npos) b = text.size();
			const std::string line = text.substr(a, b - a); char id[160]{}; AsioCaps c; ExclusiveCaps x;
			if (std::sscanf(line.c_str(), "devices %159s", id) == 1) { set_ = id; continue; }
			if (std::sscanf(line.c_str(), "asio %159s %u %u %u %u %ld %ld %ld %ld", id, &c.state, &c.inputs, &c.outputs, &c.rates, &c.least, &c.most, &c.preferred, &c.step) == 9) {
				if (c.state == 2) continue; // (what is known of it stays)
				auto& old = asio_[id]; fresh |= old.state != c.state || old.inputs != c.inputs || old.outputs != c.outputs || old.rates != c.rates; old = c;
			} else if (std::sscanf(line.c_str(), "exclusive %159s %u %u %lld", id, &x.channels, &x.rates, &x.least) == 4) {
				auto& old = exclusive_[id]; fresh |= old.channels != x.channels || old.rates != x.rates; old = x;
			}
		}
		return fresh;
	}
	static DWORD WINAPI Keep(void* context)
	{
		auto* c = static_cast<Catalog*>(context);
		for (;;) {
			Sleep(1000); std::error_code e; const auto now = std::filesystem::last_write_time(Path(), e); if (e || now == c->read_) continue;
			bool fresh; { std::lock_guard<std::mutex> g(c->lock_); fresh = c->Read(); }
			if (fresh) { std::fprintf(stderr, "LB_AUDIO the devices' modes have changed\n"); Changed().Told(); }
		}
	}
	bool Read()
	{
		const auto path = Path(); if (path.empty()) return false;
		std::error_code e; read_ = std::filesystem::last_write_time(path, e); std::string text;
		if (FILE* f = _wfopen(path.c_str(), L"rb")) { char part[4096]; for (std::size_t n; (n = std::fread(part, 1, sizeof part, f)) > 0;) text.append(part, n); std::fclose(f); }
		return text.rfind("lbaudio 1\n", 0) == 0 && Parse(text);
	}
	std::filesystem::file_time_type read_{};
	std::mutex lock_; bool loaded_ = false; std::map<std::string, ExclusiveCaps> exclusive_; std::map<std::string, AsioCaps> asio_; std::string set_; // (set_: Set() when everything was asked)
};
// Logic keeps and compares only the beginning of a device's name (31 characters): there no two may be the same, or the second one could never be chosen.
class Names {
public:
	std::string Own(const std::string& name)
	{
		std::string shown = name;
		for (int n = 2; !taken_.insert(Begin(shown)).second && n < 100; ++n) {
			const auto at = name.find(" ("); const std::string number = std::to_string(n);
			shown = at != std::string::npos && at < 26 ? name.substr(0, at) + " " + number + name.substr(at) : number + ": " + name;
		}
		return shown;
	}
private:
	static std::string Begin(const std::string& s) { std::size_t i = 0; for (int count = 0; i < s.size(); ++i) if ((s[i] & 0xC0) != 0x80 && ++count > 31) break; return s.substr(0, i); }
	std::set<std::string> taken_;
};
// Every device of a direction: first those of Windows in shared mode (the default one first), then exclusive mode, then ASIO. 0: there is one with this index.
// The list is made with index 0 and stays the same until then.
LB_SYSV inline int DeviceAt(std::uint32_t direction, std::uint32_t index, DeviceInfo* out)
{
	static std::mutex lock; static std::vector<DeviceInfo> lists[2];
	if (out == nullptr || direction > 1) return -1;
	std::lock_guard<std::mutex> g(lock); auto& list = lists[direction];
	if (index == 0) {
		list.clear(); auto& catalog = Catalog::One(); Names names; auto call = [&](DeviceInfo& d, const std::string& name) { std::snprintf(d.endpoint.name, sizeof d.endpoint.name, "%s", names.Own(name).c_str()); };
		for (std::uint32_t i = 0;; ++i) {
			DeviceInfo d{}; if (EndpointAt(direction, i, &d.endpoint) != 0) break;
			if (!d.endpoint.available) continue;
			const std::string id = d.endpoint.uid; std::snprintf(d.endpoint.uid, sizeof d.endpoint.uid, "WASAPI:%s", id.c_str());
			call(d, d.endpoint.name); std::strcpy(d.maker, "Windows (WASAPI)"); list.push_back(d);
		}
		for (std::size_t i = 0, n = list.size(); i < n; ++i) {
			ExclusiveCaps c; const std::string id = list[i].endpoint.uid + 7; if (!catalog.Exclusive(id, c) || c.rates == 0) continue;
			DeviceInfo d = list[i]; d.backend = static_cast<std::uint32_t>(Backend::Exclusive); d.rates = 0; d.endpoint.channels = c.channels;
			std::snprintf(d.endpoint.uid, sizeof d.endpoint.uid, "WASAPI-EX:%s", id.c_str()); call(d, std::string("Exclusive: ") + d.endpoint.name);
			bool same = false; for (int k = 0; k < 6; ++k) same |= (c.rates >> k & 1) != 0 && kRates[k] == d.endpoint.rate;
			if (!same) for (int k = 0; k < 6; ++k) if (c.rates >> k & 1) { d.endpoint.rate = kRates[k]; if (k == 1) break; }
			d.endpoint.min_period = d.endpoint.fundamental_period = 32; d.endpoint.max_period = 4096; d.endpoint.default_period = static_cast<std::uint32_t>(static_cast<double>(c.least) * d.endpoint.rate / 1e7 + 0.5);
			std::strcpy(d.maker, "Windows (WASAPI Exclusive)"); list.push_back(d);
		}
		for (const auto& a : AsioDrivers()) {
			AsioCaps c; if (AsioTestId() != nullptr && a.id == AsioTestId()) { static const AsioCaps test = AskAsio(a.id.c_str()); c = test; } else catalog.Asio(a.id, c);
			const std::uint32_t channels = direction == 0 ? c.outputs : c.inputs; if (c.state != 1 || channels == 0) continue;
			DeviceInfo d{}; d.backend = static_cast<std::uint32_t>(Backend::Asio); d.rates = 0; auto& e = d.endpoint;
			e.available = 1; e.channels = channels; for (int k = 5; k >= 0; --k) if (c.rates >> k & 1) e.rate = kRates[k]; if (c.rates & 2) e.rate = 48000;
			e.min_period = e.fundamental_period = 32; e.max_period = 4096; e.default_period = static_cast<std::uint32_t>(c.preferred);
			call(d, a.name); std::snprintf(e.uid, sizeof e.uid, "ASIO:%s%s", a.id.c_str(), direction == 0 ? "" : ":in"); std::strcpy(d.maker, "ASIO"); list.push_back(d);
		}
		catalog.Begin();
	}
	if (index >= list.size()) return 1;
	*out = list[index]; return 0;
}
// The channels under which the guest knows this endpoint in exclusive mode; 0: not asked yet.
inline std::uint32_t ExclusiveChannels(const char* uid) { ExclusiveCaps c; return uid != nullptr && Catalog::One().Exclusive(uid, c) ? c.channels : 0; }
