// LogicBridge: the audio codecs of Windows (Media Foundation) for the guest's AudioToolbox: AAC, MP3, Apple Lossless and FLAC, to and from linear PCM.
//
// One codec is one transform. lbmf_put takes a packet (or PCM), lbmf_get gives what is ready, lbmf_end says that nothing follows, lbmf_reset
// starts over (after a seek). Nothing here knows files; the guest reads and writes the containers itself.
#pragma once
#define NOMINMAX
#include <new>
#include <windows.h>
#include <initguid.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <vector>
namespace lb_media {
#define LB_SYSV __attribute__((sysv_abi))
struct Want { std::uint32_t kind, encode; double rate; std::uint32_t channels, bits, frames, bitrate; const std::uint8_t* cookie; std::uint32_t cookieBytes, isFloat; }; // kind: 'aac ', '.mp3', 'alac', 'flac'
struct Got { double rate; std::uint32_t channels, bits, isFloat, bitrate, cookieBytes; std::uint8_t cookie[512]; };
struct Codec { IMFTransform* t = nullptr; Want want{}; Got got{}; bool ended = false, own = true, trace = false; DWORD room = 0; std::vector<std::uint8_t> rest; std::int64_t at = 0; };
struct Api {
	HRESULT(WINAPI* startup)(ULONG, DWORD); HRESULT(WINAPI* type)(IMFMediaType**); HRESULT(WINAPI* sample)(IMFSample**);
	HRESULT(WINAPI* memory)(DWORD, IMFMediaBuffer**); HRESULT(WINAPI* find)(GUID, UINT32, const MFT_REGISTER_TYPE_INFO*, const MFT_REGISTER_TYPE_INFO*, IMFActivate***, UINT32*);
	void(WINAPI* release)(void*); bool ok = false;
};
inline const Api& Mf()
{
	static Api a; static std::once_flag once;
	std::call_once(once, [] {
		HMODULE plat = LoadLibraryExW(L"mfplat.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32), ole = LoadLibraryExW(L"ole32.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
		if (!plat || !ole) return;
		auto get = [](HMODULE m, const char* n, auto& f) { f = reinterpret_cast<std::decay_t<decltype(f)>>(reinterpret_cast<void*>(GetProcAddress(m, n))); return f != nullptr; };
		HRESULT(WINAPI* apartment)(void**) = nullptr; void* cookie = nullptr;
		if (!get(plat, "MFStartup", a.startup) || !get(plat, "MFCreateMediaType", a.type) || !get(plat, "MFCreateSample", a.sample) || !get(plat, "MFCreateMemoryBuffer", a.memory) ||
		    !get(plat, "MFTEnumEx", a.find) || !get(ole, "CoTaskMemFree", a.release) || !get(ole, "CoIncrementMTAUsage", apartment)) return;
		apartment(&cookie); // the guest's threads have no apartment of their own: they are in the process' free one
		a.ok = SUCCEEDED(a.startup(MF_VERSION, MFSTARTUP_LITE));
	});
	return a;
}
inline GUID Subtype(std::uint32_t tag) { return {tag, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}; }
inline std::uint32_t Tag(std::uint32_t kind) { return kind == 'aac ' ? 0x1610 : kind == '.mp3' ? 0x55 : kind == 'alac' ? 0x6C61 : kind == 'flac' ? 0xF1AC : 0; }
inline IMFTransform* Find(const Want& w)
{
	const MFT_REGISTER_TYPE_INFO info{MFMediaType_Audio, Subtype(Tag(w.kind))};
	IMFActivate** list = nullptr; UINT32 n = 0; IMFTransform* t = nullptr;
	const GUID category = w.encode ? GUID{0x91c64bd0, 0xf91e, 0x4d8c, {0x92, 0x76, 0xdb, 0x24, 0x82, 0x79, 0xd9, 0x75}} : GUID{0x9ea73fb4, 0xef7a, 0x4559, {0x8d, 0x5d, 0x71, 0x9d, 0x8f, 0x04, 0x26, 0xc7}};
	const UINT32 flags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER; // (what Windows brings; no hardware, nothing asynchronous)
	if (FAILED(Mf().find(category, flags, w.encode ? nullptr : &info, w.encode ? &info : nullptr, &list, &n)) || !list) return nullptr;
	for (UINT32 i = 0; i < n; ++i) { if (!t && FAILED(list[i]->ActivateObject(IID_PPV_ARGS(&t)))) t = nullptr; list[i]->Release(); }
	Mf().release(list);
	return t;
}
inline IMFMediaType* Pcm(double rate, std::uint32_t channels, std::uint32_t bits, bool isFloat)
{
	IMFMediaType* m = nullptr; if (FAILED(Mf().type(&m))) return nullptr;
	const std::uint32_t bytes = (bits == 20 ? 24 : bits) / 8 * channels;
	m->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio); m->SetGUID(MF_MT_SUBTYPE, Subtype(isFloat ? 3 : 1)); m->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels);
	m->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, static_cast<UINT32>(rate)); m->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, bits == 20 ? 24 : bits);
	m->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, bytes); m->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, static_cast<UINT32>(rate) * bytes); m->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, 1);
	return m;
}
inline IMFMediaType* Packed(const Want& w)
{
	IMFMediaType* m = nullptr; if (FAILED(Mf().type(&m))) return nullptr;
	m->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio); m->SetGUID(MF_MT_SUBTYPE, Subtype(Tag(w.kind))); m->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, w.channels);
	m->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, static_cast<UINT32>(w.rate)); m->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 1);
	std::vector<std::uint8_t> user;
	if (w.kind == 'aac ') { user = {0, 0, 0xFE, 0, 0, 0, 0, 0, 0, 0, 0, 0}; m->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16); m->SetUINT32(MF_MT_AAC_PAYLOAD_TYPE, 0); m->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, w.bitrate ? w.bitrate / 8 : 16000); }
	else if (w.kind == '.mp3') { user = {1, 0, 2, 0, 0, 0, 0, 0, 1, 0, 0, 0}; m->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, w.bitrate ? w.bitrate / 8 : 16000); }
	else if (w.bits) m->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, w.bits);
	if (w.cookie) user.insert(user.end(), w.cookie, w.cookie + w.cookieBytes);
	if (!user.empty()) m->SetBlob(MF_MT_USER_DATA, user.data(), static_cast<UINT32>(user.size()));
	return m;
}
inline void Describe(Codec* c, IMFMediaType* m) // what comes out
{
	UINT32 v = 0; GUID sub{}; Got& g = c->got;
	if (SUCCEEDED(m->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &v))) g.rate = v;
	if (SUCCEEDED(m->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &v))) g.channels = v;
	if (SUCCEEDED(m->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &v))) g.bits = v;
	if (SUCCEEDED(m->GetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &v))) g.bitrate = v * 8;
	m->GetGUID(MF_MT_SUBTYPE, &sub); g.isFloat = sub.Data1 == 3;
	std::uint8_t user[512]; UINT32 n = 0; g.cookieBytes = 0;
	if (c->want.encode && SUCCEEDED(m->GetBlob(MF_MT_USER_DATA, user, sizeof user, &n))) { const UINT32 skip = c->want.kind == 'aac ' ? 12 : 0; if (n > skip) { g.cookieBytes = n - skip; std::memcpy(g.cookie, user + skip, n - skip); } }
}
inline bool ChooseOutput(Codec* c)
{
	IMFMediaType* best = nullptr; long score = -1;
	for (DWORD i = 0; i < 512; ++i) {
		IMFMediaType* m = nullptr; if (FAILED(c->t->GetOutputAvailableType(0, i, &m)) || !m) break;
		UINT32 rate = 0, channels = 0, bits = 0, bytes = 0; GUID sub{};
		m->GetGUID(MF_MT_SUBTYPE, &sub); m->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate); m->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &channels); m->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &bits); m->GetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &bytes);
		if (c->trace) std::fprintf(stderr, "LB_MEDIA   may give %lx: %u Hz %u ch %u bit %u bytes/s\n", static_cast<unsigned long>(sub.Data1), rate, channels, bits, bytes);
		long s = -1;
		if (c->want.encode) { // the bit rate nearest to the wish
			if (sub.Data1 == Tag(c->want.kind) && (!rate || rate == static_cast<UINT32>(c->want.rate)) && (!channels || channels == c->want.channels)) {
				UINT32 payload = 0; m->GetUINT32(MF_MT_AAC_PAYLOAD_TYPE, &payload);
				if (c->want.kind == 'alac') s = bits == (c->want.bits == 20 ? 24 : c->want.bits) ? 1 : 0; // (as wide as what goes in)
				else if (payload == 0) s = 100000000 - labs(static_cast<long>(bytes * 8) - static_cast<long>(c->want.bitrate ? c->want.bitrate : 256000));
			}
		} else if (channels == c->want.channels || !c->want.channels || c->want.kind == 'aac ') { // as many channels as the file has; float where there is a choice (nothing is lost then)
			s = (channels == c->want.channels ? 1000 : 0) + (sub.Data1 == 3 ? 500 : 0) + static_cast<long>(sub.Data1 == 1 ? bits : 0);
			if (c->want.kind == 'alac' || c->want.kind == 'flac') s = (channels == c->want.channels ? 1000 : 0) + (sub.Data1 == 1 && bits == (c->want.bits == 20 ? 24 : c->want.bits) ? 500 : 0) + static_cast<long>(bits); // lossless: its own width
		}
		if (s > score) { score = s; if (best) best->Release(); best = m; } else m->Release();
	}
	if (!best) return false;
	const HRESULT r = c->t->SetOutputType(0, best, 0);
	if (SUCCEEDED(r)) Describe(c, best);
	else if (c->trace) std::fprintf(stderr, "LB_MEDIA output refused %lx\n", static_cast<unsigned long>(r));
	best->Release();
	IMFMediaType* now = nullptr; if (SUCCEEDED(r) && SUCCEEDED(c->t->GetOutputCurrentType(0, &now)) && now) { Describe(c, now); now->Release(); }
	return SUCCEEDED(r);
}
inline void Sizes(Codec* c) { MFT_OUTPUT_STREAM_INFO o{}; c->t->GetOutputStreamInfo(0, &o); c->own = !(o.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)); c->room = std::max<DWORD>(o.cbSize, 65536); }
LB_SYSV inline void Close(Codec* c) { if (!c) return; if (c->t) { c->t->ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0); c->t->Release(); } delete c; }
LB_SYSV inline std::int32_t Open(const Want* w, Codec** out, Got* got)
{
	*out = nullptr; if (!w || !Tag(w->kind) || !Mf().ok) return -1;
	auto* c = new (std::nothrow) Codec; if (!c) return -1; c->want = *w; c->trace = std::getenv("LB_TRACE_MEDIA") != nullptr; c->got.rate = w->rate; c->got.channels = w->channels;
	auto fail = [&](const char* what, HRESULT r) { if (c->trace) std::fprintf(stderr, "LB_MEDIA %c%c%c%c %s: %s %lx\n", static_cast<char>(w->kind >> 24), static_cast<char>(w->kind >> 16), static_cast<char>(w->kind >> 8), static_cast<char>(w->kind), w->encode ? "encoder" : "decoder", what, static_cast<unsigned long>(r)); Close(c); return -1; };
	if (!(c->t = Find(*w))) return fail("none", 0);
	IMFMediaType* in = w->encode ? Pcm(w->rate, w->channels, w->bits ? w->bits : 16, w->isFloat != 0) : Packed(*w); if (!in) return fail("no memory", 0);
	HRESULT r;
	if (w->encode && w->kind == 'aac ') { const bool ok = ChooseOutput(c); r = ok ? c->t->SetInputType(0, in, 0) : E_FAIL; } // (an encoder may want its output first)
	else { r = c->t->SetInputType(0, in, 0); if (SUCCEEDED(r)) r = ChooseOutput(c) ? S_OK : E_FAIL; if (FAILED(r) && w->encode) r = ChooseOutput(c) ? c->t->SetInputType(0, in, 0) : E_FAIL; }
	in->Release(); if (FAILED(r)) return fail("format refused", r);
	Sizes(c); c->t->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0); c->t->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
	if (got) *got = c->got;
	if (c->trace) std::fprintf(stderr, "LB_MEDIA open: %.0f Hz %u ch %u bit float %u, %u bit/s, cookie %u\n", c->got.rate, c->got.channels, c->got.bits, c->got.isFloat, c->got.bitrate, c->got.cookieBytes);
	*out = c; return 0;
}
// 0: taken, 1: get first what is ready, -1: refused
LB_SYSV inline std::int32_t Put(Codec* c, const void* data, std::uint32_t bytes, std::uint32_t frames)
{
	if (!c || !bytes) return -1;
	IMFSample* s = nullptr; IMFMediaBuffer* b = nullptr; BYTE* p = nullptr;
	if (FAILED(Mf().sample(&s)) || FAILED(Mf().memory(bytes, &b))) { if (s) s->Release(); return -1; }
	if (FAILED(b->Lock(&p, nullptr, nullptr)) || !p) { b->Release(); s->Release(); return -1; }
	std::memcpy(p, data, bytes); b->Unlock(); b->SetCurrentLength(bytes); s->AddBuffer(b); b->Release();
	const double unit = 10000000.0 / (c->want.rate > 0 ? c->want.rate : 44100); s->SetSampleTime(static_cast<LONGLONG>(static_cast<double>(c->at) * unit)); s->SetSampleDuration(static_cast<LONGLONG>(frames * unit));
	const HRESULT r = c->t->ProcessInput(0, s, 0); s->Release();
	if (r == MF_E_NOTACCEPTING) return 1;
	if (FAILED(r)) { if (c->trace) std::fprintf(stderr, "LB_MEDIA input refused %lx (%u bytes)\n", static_cast<unsigned long>(r), bytes); return -1; }
	c->at += frames; return 0;
}
// 0: *bytes of data, 1: put more (or, after the end, nothing is left), 2: the format has changed (lbmf_format), 3: *bytes are needed, -1: failed
LB_SYSV inline std::int32_t Get(Codec* c, void* to, std::uint32_t room, std::uint32_t* bytes)
{
	if (!c || !bytes) return -1;
	*bytes = 0;
	if (c->rest.empty()) {
		for (int turn = 0;; ++turn) {
			MFT_OUTPUT_DATA_BUFFER o{}; DWORD status = 0; IMFMediaBuffer* b = nullptr;
			if (c->own) { if (FAILED(Mf().sample(&o.pSample)) || FAILED(Mf().memory(c->room, &b))) { if (o.pSample) o.pSample->Release(); return -1; } o.pSample->AddBuffer(b); b->Release(); b = nullptr; }
			const HRESULT r = c->t->ProcessOutput(0, 1, &o, &status);
			if (o.pEvents) o.pEvents->Release();
			if (FAILED(r)) {
				if (o.pSample) o.pSample->Release();
				if (r == MF_E_TRANSFORM_NEED_MORE_INPUT) return 1;
				if ((r == MF_E_TRANSFORM_STREAM_CHANGE || r == MF_E_TRANSFORM_TYPE_NOT_SET) && turn < 4) { if (!ChooseOutput(c)) return -1; Sizes(c); return 2; }
				if (r == MF_E_BUFFERTOOSMALL && turn < 4) { c->room *= 4; continue; }
				if (c->trace) std::fprintf(stderr, "LB_MEDIA output failed %lx\n", static_cast<unsigned long>(r));
				return -1;
			}
			if (o.pSample && SUCCEEDED(o.pSample->ConvertToContiguousBuffer(&b)) && b) { BYTE* p = nullptr; DWORD n = 0; if (SUCCEEDED(b->Lock(&p, nullptr, &n))) { try { c->rest.assign(p, p + n); } catch (...) { b->Unlock(); b->Release(); o.pSample->Release(); return -1; } b->Unlock(); } b->Release(); }
			if (o.pSample) o.pSample->Release();
			if (!c->rest.empty()) break;
			if (turn > 64) return 1;
		}
	}
	const auto n = static_cast<std::uint32_t>(c->rest.size()); *bytes = n; if (n > room || !to) return 3;
	std::memcpy(to, c->rest.data(), n); c->rest.clear(); return 0;
}
LB_SYSV inline std::int32_t Format(Codec* c, Got* got) { if (!c || !got) return -1; *got = c->got; return 0; }
LB_SYSV inline std::int32_t End(Codec* c) { if (!c) return -1; if (!c->ended) { c->ended = true; c->t->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0); c->t->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0); } return 0; }
LB_SYSV inline std::int32_t Reset(Codec* c) { if (!c) return -1; c->t->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0); c->rest.clear(); c->ended = false; c->t->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0); return 0; }
inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	while (*name == '_') ++name;
	if (std::strncmp(name, "lbmf_", 5) != 0) return 0;
	const struct { const char* name; std::uintptr_t address; } items[] = {
		{"lbmf_open", reinterpret_cast<std::uintptr_t>(&Open)}, {"lbmf_put", reinterpret_cast<std::uintptr_t>(&Put)}, {"lbmf_get", reinterpret_cast<std::uintptr_t>(&Get)}, {"lbmf_format", reinterpret_cast<std::uintptr_t>(&Format)},
		{"lbmf_end", reinterpret_cast<std::uintptr_t>(&End)}, {"lbmf_reset", reinterpret_cast<std::uintptr_t>(&Reset)}, {"lbmf_close", reinterpret_cast<std::uintptr_t>(&Close)}};
	for (const auto& e : items) if (std::strcmp(name, e.name) == 0) return e.address;
	return 0;
}
#undef LB_SYSV
} // namespace lb_media
