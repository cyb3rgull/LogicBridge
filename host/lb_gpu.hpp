#pragma once
#include <atomic>
#include <deque>
// LogicBridge: GPU compositor (Direct3D 11) for the guest's windows. Included by lb_winsrv.hpp, inside its namespace.
//
// The guest (AppKit backend Win32Display.m, QuartzCore CARenderer.m) no longer flattens its layer trees into one CPU
// picture. It hands over, per frame:
//   * textures: layer contents (view backing stores, images) uploaded once and then only in their changed rectangles
//     (lbws_gpu_texture_update), kept on the GPU between frames, released when no layer uses them any more;
//   * a list of quads in window pixels: an affine placement of the unit square, texture coordinates, a premultiplied
//     colour (opacity), a clip rectangle, the layer's own rounded shape (background fills, corner radii, borders as
//     rings) and the rounded clip of a masking ancestor (lbws_gpu_frame).
// The GPU draws the quads (premultiplied alpha blending, analytic anti-aliased rounded rectangles in the pixel
// shader) into a flip-model swap chain and presents. Nothing is presented when nothing changed (the guest does not
// call lbws_gpu_frame then); WM_PAINT draws the last frame again from the textures still on the GPU.
// LB_SOFTWARE_COMPOSITOR=1 keeps the CPU path (lbws_gpu_available answers 0). LB_GPU_STATS=1 prints, every 2 seconds,
// frames, CPU time of the frame call, GPU time of the frame (timestamp queries), quads, draw calls and uploaded bytes.
// (Direct3D headers: included at the top of lb_winsrv.hpp, outside its namespace.)

// Keep in sync with LBGpuQuad in QuartzCore (CARenderer.m) and the AppKit backend (Win32Display.m). 128 bytes.
struct GpuQuad {
	std::uint64_t tex;          // 0: a solid colour
	float m[6];                 // unit square (u, v) -> window pixels: x = m0 u + m2 v + m4, y = m1 u + m3 v + m5 (y down)
	float uv[4];                // texture coordinates at (0,0) and (1,1)
	float color[4];             // premultiplied; multiplies the texture
	float clip[4];              // x0 y0 x1 y1: nothing outside is drawn
	float shape[4];             // x0 y0 x1 y1: the layer's own rectangle (used with shape_radius / border)
	float rclip[4];             // x0 y0 x1 y1: rounded clip of a masking ancestor (used with rclip_radius)
	float shape_radius, border, rclip_radius;
	std::uint32_t flags;        // 1 nearest-neighbour sampling, 2 shape is rounded/bordered, 4 rounded clip
};
static_assert(sizeof(GpuQuad) == 128, "GpuQuad layout");

struct GpuTexture { ID3D11Texture2D* tex = nullptr; ID3D11ShaderResourceView* srv = nullptr; ID3D11RenderTargetView* rtv = nullptr; std::uint32_t w = 0, h = 0; DXGI_FORMAT format = DXGI_FORMAT_B8G8R8A8_UNORM;
	ID3D11DepthStencilView* dsv = nullptr; ID3D11UnorderedAccessView* uav = nullptr; std::uint32_t samples = 1, mips = 1, layers = 1; // (Metal textures only, lb_metal_host.hpp)
	std::uint64_t changed = 0; }; // changed: when the guest updated it, until a frame that uses it came

struct GpuWin {
	std::uint64_t submitted_ns = 0;
	IDXGISwapChain1* chain = nullptr;
	// Frame pacing: the swap chain's frame latency waitable object (signalled when the chain takes another frame) and
	// the thread-pool wait for it while a frame is held back (see GpuRender).
	HANDLE waitable = nullptr, wait = nullptr;
	bool waiting = false;
	UINT flags = 0;
	ID3D11RenderTargetView* rtv = nullptr;
	UINT bw = 0, bh = 0;
	std::vector<GpuQuad> last;
	std::uint32_t width = 0, height = 0;
	// The guest's last frame as a picture (its top left part).
	ID3D11Texture2D* shot = nullptr; ID3D11RenderTargetView* shot_rtv = nullptr; UINT sw = 0, sh = 0;
	ID3D11ShaderResourceView* shot_srv = nullptr;
	// What sticks to the right and to the bottom edge of the guest's window, learnt while it is resized: the pictures that moved with the
	// edge (texture ids), and where that puts them in the last frame: how much from the right edge on; how much from the bottom edge on, for
	// each range of columns (a list beside the mixer stays at the top).
	std::unordered_set<std::uint64_t> at_right, at_bottom;
	UINT right = 1;
	struct Column { float x0, x1, bottom; };
	std::vector<Column> columns;
	bool composed = false;
	bool slot = false; // the waitable object is taken for a frame that was not presented yet: only a present gives it back
};

struct Gpu {
	std::mutex m;
	bool tried = false, ok = false;
	ID3D11Device* dev = nullptr;
	ID3D11DeviceContext* ctx = nullptr;
	IDXGIFactory2* factory = nullptr;
	ID3D11VertexShader* vs = nullptr;
	ID3D11PixelShader* ps = nullptr;
	ID3D11Buffer* quads = nullptr; ID3D11ShaderResourceView* quads_srv = nullptr; UINT quads_cap = 0;
	ID3D11Buffer* cb = nullptr;
	ID3D11SamplerState* linear = nullptr; ID3D11SamplerState* nearest = nullptr;
	ID3D11BlendState* blend = nullptr;
	ID3D11RasterizerState* raster = nullptr;
	ID3D11Texture2D* white = nullptr; ID3D11ShaderResourceView* white_srv = nullptr;
	std::unordered_map<std::uint64_t, GpuTexture> textures;
	std::uint64_t released = 0; // when the guest last gave a texture back
	// statistics (LB_GPU_STATS)
	bool stats = false;
	ULONGLONG stat_since = 0;
	std::uint32_t frames = 0, draws = 0; std::uint64_t quads_drawn = 0, upload_bytes = 0, cpu_us = 0, cpu_us_max = 0;
	double gpu_ms = 0, gpu_ms_max = 0; std::uint32_t gpu_samples = 0;
	ID3D11Query* q_disjoint[4] = {}; ID3D11Query* q_begin[4] = {}; ID3D11Query* q_end[4] = {}; int q_next = 0; bool q_used[4] = {};
	char adapter[128] = {};
};
inline Gpu& G() { static Gpu g; return g; }

static const char kGpuShader[] = R"(
struct Q { uint2 tex; float m[6]; float4 uv; float4 color; float4 clip; float4 shape; float4 rclip; float sr; float bw; float rr; uint flags; };
StructuredBuffer<Q> quads : register(t1);
Texture2D image : register(t0);
SamplerState linearSampler : register(s0);
SamplerState nearestSampler : register(s1);
cbuffer C : register(b0) { float2 scale; uint base; uint pad; };
// Everything per quad travels to the pixel shader as constant (nointerpolation) attributes: no buffer reads per pixel.
struct V {
	float4 pos : SV_Position; float2 uv : TEXCOORD0; float2 dev : TEXCOORD1;
	nointerpolation float4 color : TEXCOORD2; nointerpolation float4 clip : TEXCOORD3;
	nointerpolation float4 shape : TEXCOORD4; nointerpolation float4 rclip : TEXCOORD5;
	nointerpolation float4 params : TEXCOORD6;   // shape radius, border, rounded clip radius, flags
};
V vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID)
{
	V o; Q q = quads[base + iid];
	float2 u = float2(vid & 1, vid >> 1);
	float2 p = float2(q.m[0] * u.x + q.m[2] * u.y + q.m[4], q.m[1] * u.x + q.m[3] * u.y + q.m[5]);
	// An axis-aligned quad is cut to its clip here (no pixels drawn and then discarded).
	if (q.m[1] == 0 && q.m[2] == 0 && q.m[0] != 0 && q.m[3] != 0) {
		p = clamp(p, q.clip.xy, max(q.clip.xy, q.clip.zw));
		u = (p - float2(q.m[4], q.m[5])) / float2(q.m[0], q.m[3]);
	}
	// R540: a turned area of one colour (the hand of a knob) gets smooth edges, as Core Animation draws them: half a pixel more at each side,
	// and the pixel shader takes the part of a pixel between two opposite edges. A line of one pixel was a flight of stairs.
	float2 size = float2(length(float2(q.m[0], q.m[1])), length(float2(q.m[2], q.m[3])));
	if (q.flags & 8) {
		u = lerp(-1 / max(size, 0.001), 1 + 1 / max(size, 0.001), u);
		p = float2(q.m[0] * u.x + q.m[2] * u.y + q.m[4], q.m[1] * u.x + q.m[3] * u.y + q.m[5]);
		q.shape = float4(size, 0, 0); q.uv = float4(0, 0, 1, 1);
	}
	o.pos = float4(p.x * scale.x - 1, 1 - p.y * scale.y, 0, 1);
	o.uv = lerp(q.uv.xy, q.uv.zw, u); o.dev = p;
	o.color = q.color; o.clip = q.clip; o.shape = q.shape; o.rclip = q.rclip;
	o.params = float4(q.sr, q.bw, q.rr, (float) q.flags);
	return o;
}
float roundRect(float2 p, float4 r, float radius)
{
	float2 c = (r.xy + r.zw) * 0.5, h = (r.zw - r.xy) * 0.5;
	radius = min(radius, min(h.x, h.y));
	float2 d = abs(p - c) - h + radius;
	return length(max(d, 0)) + min(max(d.x, d.y), 0) - radius;
}
float4 ps_main(V v) : SV_Target
{
	float2 p = v.dev;
	if (p.x < v.clip.x || p.y < v.clip.y || p.x >= v.clip.z || p.y >= v.clip.w) discard;
	uint flags = (uint) v.params.w;
	float a = 1;
	if (flags & 2) {
		float d = roundRect(p, v.shape, v.params.x);
		a *= saturate(0.5 - d);
		if (v.params.y > 0) a *= saturate(0.5 + d + v.params.y);
	}
	if (flags & 4) a *= saturate(0.5 - roundRect(p, v.rclip, v.params.z));
	if (flags & 8) { float2 part = saturate(saturate(v.uv * v.shape.xy + 0.5) + saturate((1 - v.uv) * v.shape.xy + 0.5) - 1); a *= part.x * part.y; }
	float4 t = (flags & 1) ? image.Sample(nearestSampler, v.uv) : image.Sample(linearSampler, v.uv);
	return t * v.color * a;
}
)";


// All Direct3D work runs on one host thread with a large stack: guest threads have stacks the driver's deep call
// chains (and its stack probes) do not fit in. Callers wait for their job (GpuRun) or only queue it (GpuPost).
// LB_GPU_SLOW=<ms>: every step of this thread that takes that long, by name.
struct GpuSlow {
	const char* what; std::uint64_t from; std::uint64_t size;
	static double limit() { static const double l = [] { const char* v = std::getenv("LB_GPU_SLOW"); return v ? std::atof(v) : 0.0; }(); return l; }
	explicit GpuSlow(const char* w, std::uint64_t n = 0) : what(w), from(limit() > 0 ? NowNs() : 0), size(n) {}
	~GpuSlow() { if (from == 0) return; const double ms = (NowNs() - from) / 1e6; if (ms >= limit()) std::fprintf(stderr, "LB_GPU_SLOW %s %.2f ms at %.3f, %llu bytes\n", what, ms, from / 1e6, static_cast<unsigned long long>(size)); }
};
struct GpuWorker {
	std::mutex m; std::condition_variable cv;
	std::deque<std::function<void()>> jobs;
	DWORD id = 0; std::once_flag once;
};
inline GpuWorker& GW() { static GpuWorker w; return w; }
inline DWORD WINAPI GpuWorkerMain(LPVOID)
{
	auto& w = GW();
	for (;;) {
		std::function<void()> job;
		{ std::unique_lock l(w.m); w.cv.wait(l, [&] { return !w.jobs.empty(); }); job = std::move(w.jobs.front()); w.jobs.pop_front(); }
		job();
	}
}
inline void GpuPost(std::function<void()> job)
{
	auto& w = GW();
	std::call_once(w.once, [&] { CreateThread(nullptr, 16u << 20, GpuWorkerMain, nullptr, STACK_SIZE_PARAM_IS_A_RESERVATION, &w.id); });
	{ std::lock_guard l(w.m); w.jobs.push_back(std::move(job)); }
	w.cv.notify_one();
}
inline void GpuRun(const std::function<void()>& job)
{
	auto& w = GW();
	if (w.id != 0 && GetCurrentThreadId() == w.id) { job(); return; }
	std::mutex dm; std::condition_variable dcv; bool done = false;
	GpuPost([&] { job(); { std::lock_guard l(dm); done = true; } dcv.notify_one(); });
	std::unique_lock l(dm); dcv.wait(l, [&] { return done; });
}

template <class T> inline void SafeRelease(T*& p) { if (p) { p->Release(); p = nullptr; } }

inline bool GpuInit()
{
	auto& g = G();
	if (g.tried) return g.ok;
	g.tried = true;
	if (std::getenv("LB_SOFTWARE_COMPOSITOR") != nullptr) return false;
	g.stats = std::getenv("LB_GPU_STATS") != nullptr;
	D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
	UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
	HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, levels, 2, D3D11_SDK_VERSION, &g.dev, nullptr, &g.ctx);
	if (FAILED(hr)) hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, levels + 1, 1, D3D11_SDK_VERSION, &g.dev, nullptr, &g.ctx);
	if (FAILED(hr)) { std::fprintf(stderr, "LB_GPU no Direct3D 11 hardware device (0x%08lx): software compositing\n", hr); return false; }
	ID3D10Multithread* mt = nullptr;
	if (SUCCEEDED(g.ctx->QueryInterface(__uuidof(ID3D10Multithread), reinterpret_cast<void**>(&mt)))) { mt->SetMultithreadProtected(TRUE); mt->Release(); }
	IDXGIDevice* xd = nullptr; IDXGIAdapter* ad = nullptr;
	if (SUCCEEDED(g.dev->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void**>(&xd))) && SUCCEEDED(xd->GetAdapter(&ad))) {
		DXGI_ADAPTER_DESC desc{}; ad->GetDesc(&desc);
		WideCharToMultiByte(CP_UTF8, 0, desc.Description, -1, g.adapter, sizeof(g.adapter), nullptr, nullptr);
		ad->GetParent(__uuidof(IDXGIFactory2), reinterpret_cast<void**>(&g.factory));
	}
	SafeRelease(ad); SafeRelease(xd);
	if (!g.factory) { std::fprintf(stderr, "LB_GPU no DXGI 1.2 factory: software compositing\n"); return false; }

	ID3DBlob *vsb = nullptr, *psb = nullptr, *err = nullptr;
	hr = D3DCompile(kGpuShader, sizeof(kGpuShader) - 1, "lb_gpu", nullptr, nullptr, "vs_main", "vs_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &vsb, &err);
	if (SUCCEEDED(hr)) { SafeRelease(err); hr = D3DCompile(kGpuShader, sizeof(kGpuShader) - 1, "lb_gpu", nullptr, nullptr, "ps_main", "ps_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &psb, &err); }
	if (FAILED(hr)) {
		std::fprintf(stderr, "LB_GPU shader compile failed (0x%08lx): %s\n", hr, err ? static_cast<const char*>(err->GetBufferPointer()) : "");
		SafeRelease(err); SafeRelease(vsb); SafeRelease(psb); return false;
	}
	g.dev->CreateVertexShader(vsb->GetBufferPointer(), vsb->GetBufferSize(), nullptr, &g.vs);
	g.dev->CreatePixelShader(psb->GetBufferPointer(), psb->GetBufferSize(), nullptr, &g.ps);
	SafeRelease(vsb); SafeRelease(psb);

	D3D11_BUFFER_DESC cbd{}; cbd.ByteWidth = 16; cbd.Usage = D3D11_USAGE_DYNAMIC; cbd.BindFlags = D3D11_BIND_CONSTANT_BUFFER; cbd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
	g.dev->CreateBuffer(&cbd, nullptr, &g.cb);
	D3D11_SAMPLER_DESC sd{}; sd.AddressU = sd.AddressV = sd.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP; sd.MaxLOD = D3D11_FLOAT32_MAX;
	sd.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR; g.dev->CreateSamplerState(&sd, &g.linear);
	sd.Filter = D3D11_FILTER_MIN_MAG_MIP_POINT; g.dev->CreateSamplerState(&sd, &g.nearest);
	D3D11_BLEND_DESC bd{}; auto& rt = bd.RenderTarget[0];
	rt.BlendEnable = TRUE; rt.SrcBlend = D3D11_BLEND_ONE; rt.DestBlend = D3D11_BLEND_INV_SRC_ALPHA; rt.BlendOp = D3D11_BLEND_OP_ADD;
	rt.SrcBlendAlpha = D3D11_BLEND_ONE; rt.DestBlendAlpha = D3D11_BLEND_INV_SRC_ALPHA; rt.BlendOpAlpha = D3D11_BLEND_OP_ADD;
	rt.RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
	g.dev->CreateBlendState(&bd, &g.blend);
	D3D11_RASTERIZER_DESC rd{}; rd.FillMode = D3D11_FILL_SOLID; rd.CullMode = D3D11_CULL_NONE; rd.DepthClipEnable = TRUE;
	g.dev->CreateRasterizerState(&rd, &g.raster);
	// A 1x1 white texture for solid quads (one shader path for everything).
	const std::uint32_t white = 0xFFFFFFFFu;
	D3D11_TEXTURE2D_DESC td{}; td.Width = td.Height = 1; td.MipLevels = td.ArraySize = 1; td.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
	td.SampleDesc.Count = 1; td.Usage = D3D11_USAGE_IMMUTABLE; td.BindFlags = D3D11_BIND_SHADER_RESOURCE;
	D3D11_SUBRESOURCE_DATA init{&white, 4, 4};
	g.dev->CreateTexture2D(&td, &init, &g.white);
	if (g.white) g.dev->CreateShaderResourceView(g.white, nullptr, &g.white_srv);
	if (g.stats)
		for (int i = 0; i < 4; i++) {
			D3D11_QUERY_DESC qd{D3D11_QUERY_TIMESTAMP_DISJOINT, 0}; g.dev->CreateQuery(&qd, &g.q_disjoint[i]);
			qd.Query = D3D11_QUERY_TIMESTAMP; g.dev->CreateQuery(&qd, &g.q_begin[i]); g.dev->CreateQuery(&qd, &g.q_end[i]);
		}
	g.ok = g.vs && g.ps && g.cb && g.linear && g.nearest && g.blend && g.raster && g.white_srv;
	std::fprintf(stderr, "LB_GPU Direct3D 11 compositor %s on \"%s\"\n", g.ok ? "ready" : "NOT ready", g.adapter);
	g.stat_since = GetTickCount64();
	return g.ok;
}

LB_SYSV inline std::uint32_t GpuAvailable()
{
	bool ok = false;
	GpuRun([&] { std::lock_guard l(G().m); ok = GpuInit(); });
	return ok ? 1u : 0u;
}

// Pixels: 32-bit BGRA premultiplied, rows top first. (x, y, rw, rh): the part that changed (rw <= 0: all of it).
inline void GpuTextureUpdateNow(std::uint64_t id, const void* bytes, std::uint32_t w, std::uint32_t h, std::uint32_t row_bytes,
	std::int32_t x, std::int32_t y, std::int32_t rw, std::int32_t rh);
// The sizes of the textures as the guest made them (the GPU thread may not have made them yet).
inline std::mutex& GpuSizesLock() { static std::mutex m; return m; }
inline std::unordered_map<std::uint64_t, std::uint64_t>& GpuSizes() { static std::unordered_map<std::uint64_t, std::uint64_t> m; return m; }
// One bounded comparison buffer, for the largest active Win32 backing store.
// Accessed under GpuSizesLock. Layer, Metal and auxiliary textures bypass it.
struct WindowPixels {
    std::uint64_t id=0, size=0;
    BackingDamage damage;
    void clear() { id=size=0; damage.reset(); }
};
inline WindowPixels& LastWindowPixels() { static WindowPixels p; return p; }
// The copies on their way to the GPU thread. What is not used for a while is given back.
struct UploadBuffers {
	struct Buffer { std::uint8_t* p; std::size_t room; std::uint64_t used; };
	std::mutex m; std::vector<Buffer> free; std::size_t kept = 0;
	std::uint8_t* take(std::size_t n, std::size_t& room)
	{
		{
			std::lock_guard l(m);
			std::size_t best = free.size();
			for (std::size_t i = 0; i < free.size(); ++i)
				if (free[i].room >= n && (best == free.size() || free[i].room < free[best].room)) best = i;
			if (best < free.size()) { Buffer b = free[best]; free.erase(free.begin() + static_cast<std::ptrdiff_t>(best)); kept -= b.room; room = b.room; return b.p; }
		}
		room = (n + n / 4 + 65535) & ~std::size_t{65535};
		return static_cast<std::uint8_t*>(VirtualAlloc(nullptr, room, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE));
	}
	void give(std::uint8_t* p, std::size_t room)
	{
		std::vector<Buffer> old; const std::uint64_t now = GetTickCount64();
		{
			std::lock_guard l(m);
			free.push_back({p, room, now}); kept += room;
			for (std::size_t i = 0; i < free.size();)
				if (now - free[i].used > 3000 || (kept > (std::size_t{192} << 20) && i + 1 < free.size())) { kept -= free[i].room; old.push_back(free[i]); free.erase(free.begin() + static_cast<std::ptrdiff_t>(i)); }
				else ++i;
		}
		for (const auto& b : old) VirtualFree(b.p, 0, MEM_RELEASE);
	}
};
inline UploadBuffers& Uploads() { static UploadBuffers* u = new UploadBuffers; return *u; }
// R542: rows of a large picture, copied by up to four threads (Windows' own pool; this one takes the first part).
struct RowsJob { std::uint8_t* to; const std::uint8_t* from; std::size_t to_row, from_row, bytes; std::uint32_t rows, parts; std::atomic<std::uint32_t> next; };
inline void CopySomeRows(RowsJob& j)
{
	for (std::uint32_t i; (i = j.next.fetch_add(1)) < j.parts;) {
		const std::uint32_t a = static_cast<std::uint32_t>(std::uint64_t(j.rows) * i / j.parts), b = static_cast<std::uint32_t>(std::uint64_t(j.rows) * (i + 1) / j.parts);
		if (j.to_row == j.bytes && j.from_row == j.bytes) std::memcpy(j.to + a * j.to_row, j.from + a * j.from_row, (b - a) * j.bytes);
		else for (std::uint32_t r = a; r < b; ++r) std::memcpy(j.to + r * j.to_row, j.from + r * j.from_row, j.bytes);
	}
}
inline void CALLBACK CopyRowsWork(PTP_CALLBACK_INSTANCE, void* job, PTP_WORK) { CopySomeRows(*static_cast<RowsJob*>(job)); }
inline void CopyRows(std::uint8_t* to, std::size_t to_row, const std::uint8_t* from, std::size_t from_row, std::size_t bytes, std::uint32_t rows)
{
	RowsJob j{to, from, to_row, from_row, bytes, rows, 1, {0}};
	PTP_WORK work = bytes * rows >= (std::size_t{2} << 20) && rows >= 64 ? CreateThreadpoolWork(CopyRowsWork, &j, nullptr) : nullptr;
	if (work) { j.parts = 16; for (int i = 0; i < 3; ++i) SubmitThreadpoolWork(work); }
	CopySomeRows(j);
	if (work) { WaitForThreadpoolWorkCallbacks(work, TRUE); CloseThreadpoolWork(work); } // (TRUE: who has not begun has nothing left to do; who has is waited for)
}
struct UploadCopy {
	std::uint8_t* p; std::size_t room = 0;
	std::atomic<std::uint32_t> left{0}; // parts that are not copied yet
	void part_done() { if (left.fetch_sub(1) == 1) left.notify_all(); }
	void wait() { for (std::uint32_t n; (n = left.load()) != 0;) left.wait(n); }
	explicit UploadCopy(std::size_t n) : p(Uploads().take(n, room)) {}
	~UploadCopy() { if (p) Uploads().give(p, room); }
	UploadCopy(const UploadCopy&) = delete; UploadCopy& operator=(const UploadCopy&) = delete;
	std::uint8_t* data() const { return p; }
};
// R559: copies made beside the thread that asked for them (upload_host.py).
struct LaterCopies {
	struct Part { std::shared_ptr<UploadCopy> to; std::uint8_t* at; const std::uint8_t* from; std::size_t to_row, from_row, bytes; std::uint32_t rows; };
	std::mutex m; std::deque<Part> parts; std::vector<std::shared_ptr<UploadCopy>> begun; // (begun: only of the thread that asks)
	PTP_WORK work = CreateThreadpoolWork([](PTP_CALLBACK_INSTANCE, void* self, PTP_WORK) { static_cast<LaterCopies*>(self)->some(); }, this, nullptr);
	bool one()
	{
		Part p;
		{ std::lock_guard l(m); if (parts.empty()) return false; p = std::move(parts.front()); parts.pop_front(); }
		if (p.to_row == p.bytes && p.from_row == p.bytes) std::memcpy(p.at, p.from, p.bytes * p.rows);
		else for (std::uint32_t r = 0; r < p.rows; ++r) std::memcpy(p.at + r * p.to_row, p.from + r * p.from_row, p.bytes);
		p.to->part_done();
		return true;
	}
	void some() { while (one()) {} }
	void add(const std::shared_ptr<UploadCopy>& to, const std::uint8_t* from, std::size_t from_row, std::size_t bytes, std::uint32_t rows)
	{
		const std::uint32_t each = static_cast<std::uint32_t>((std::max)(std::size_t{1}, (std::size_t{512} << 10) / bytes)), n = (rows + each - 1) / each;
		to->left.store(n); begun.push_back(to);
		{ std::lock_guard l(m); for (std::uint32_t r = 0; r < rows; r += each) parts.push_back({to, to->data() + r * bytes, from + r * from_row, bytes, from_row, bytes, (std::min)(each, rows - r)}); }
		for (std::uint32_t i = 0; i < (std::min)(n, 4u); ++i) SubmitThreadpoolWork(work);
	}
	void finish() { if (begun.empty()) return; some(); for (const auto& c : begun) c->wait(); begun.clear(); }
};
inline LaterCopies& Later() { static auto* l = new LaterCopies; return *l; }
inline thread_local bool copy_later = false;
// Queued, not waited for: the pixels are copied (only the rows and columns of the update) and the GPU thread applies
// them in order with the frames that use them. Waiting here made the main thread wait for the GPU thread's presents
// (vertical blanks) on every layer upload.
LB_SYSV inline void GpuTextureUpdate(std::uint64_t id, const void* bytes, std::uint32_t w, std::uint32_t h, std::uint32_t row_bytes,
	std::int32_t x, std::int32_t y, std::int32_t rw, std::int32_t rh)
{
	if (!bytes && id <= 1) {
		static const bool off = std::getenv("LB_NO_LATER_UPLOADS") != nullptr;
		if (copy_later) Later().finish();
		copy_later = id == 1 && !off;
		return;
	}
	if (!bytes || w == 0 || h == 0 || w > 16384 || h > 16384) return;
	if (row_bytes<w*4) return;
	bool known;
	{
		std::lock_guard l(GpuSizesLock());
		auto& size = GpuSizes()[id];
		const std::uint64_t want = (static_cast<std::uint64_t>(w) << 32) | h;
		known = size == want;
		size = want;
		if (!known || rw <= 0 || rh <= 0) { x = 0; y = 0; rw = static_cast<std::int32_t>(w); rh = static_cast<std::int32_t>(h); }
		static const bool enabled=std::getenv("LB_DISABLE_BACKING_DIFF")==nullptr;
		if (enabled && (id>>56)==0xff) {
			auto& cache=LastWindowPixels();
			if (!known && id==cache.id) cache.clear();
			const std::uint64_t length=std::uint64_t(w)*h*4;
			// (R542: not for a picture of a new size)
			if (known && length>=4*1024*1024 && length<=128*1024*1024 &&
				(id==cache.id || (length>cache.size && rw==int(w) && rh==int(h)))) {
				if (id!=cache.id) { cache.clear(); cache.id=id; cache.size=length; }
				DirtyPixels area{(std::max)(0,x),(std::max)(0,y),
					int((std::min<std::int64_t>)(w,std::int64_t(x)+rw)),
					int((std::min<std::int64_t>)(h,std::int64_t(y)+rh))};
				if (area.empty()) return;
				DirtyPixels clip=cache.damage.update(static_cast<const std::uint8_t*>(bytes),w,h,row_bytes,area);
				static const bool trace=std::getenv("LB_TRACE_BACKING_DIFF")!=nullptr;
				if (trace) std::fprintf(stderr,"LB_BACKING %dx%d -> %dx%d\n",rw,rh,clip.right-clip.left,clip.bottom-clip.top);
				if (clip.empty()) return;
				x=clip.left; y=clip.top; rw=clip.right-x; rh=clip.bottom-y;
			}
		}
	}
	const std::int32_t x0 = (std::max)(0, x), y0 = (std::max)(0, y);
	const std::int32_t x1 = (std::min)(static_cast<std::int32_t>(w), x + rw), y1 = (std::min)(static_cast<std::int32_t>(h), y + rh);
	if (x1 <= x0 || y1 <= y0) return;
	const std::uint32_t cw = static_cast<std::uint32_t>(x1 - x0), ch = static_cast<std::uint32_t>(y1 - y0), crow = cw * 4;
	auto copy = std::make_shared<UploadCopy>(static_cast<std::size_t>(crow) * ch);
	if (!copy->data()) return;
	const auto* first = static_cast<const std::uint8_t*>(bytes) + static_cast<std::size_t>(y0) * row_bytes + static_cast<std::size_t>(x0) * 4;
	if (copy_later && static_cast<std::size_t>(crow) * ch >= 32768) Later().add(copy, first, row_bytes, crow, ch);
	else CopyRows(copy->data(), crow, first, row_bytes, crow, ch);
	GpuPost([=] {
		{ GpuSlow slow("wait-copy", std::uint64_t(crow) * ch); copy->wait(); }
		if (!known) { GpuTextureUpdateNow(id, copy->data(), w, h, crow, 0, 0, 0, 0); return; }
		// The copy starts at (x0, y0): a pointer that many rows and columns before it gives the update its coordinates.
		auto& g = G();
		std::lock_guard l(g.m);
		auto it = g.textures.find(id);
		if (it == g.textures.end() || !it->second.tex || it->second.w != w || it->second.h != h) return;
		D3D11_BOX box{static_cast<UINT>(x0), static_cast<UINT>(y0), 0, static_cast<UINT>(x1), static_cast<UINT>(y1), 1};
		it->second.changed = NowNs();
		GpuSlow slow("update", std::uint64_t(crow) * ch);
		g.ctx->UpdateSubresource(it->second.tex, 0, &box, copy->data(), crow, 0);
		g.upload_bytes += static_cast<std::uint64_t>(cw) * ch * 4;
	});
}
inline void GpuTextureUpdateNow(std::uint64_t id, const void* bytes, std::uint32_t w, std::uint32_t h, std::uint32_t row_bytes,
	std::int32_t x, std::int32_t y, std::int32_t rw, std::int32_t rh)
{
	auto& g = G();
	std::lock_guard l(g.m);
	if (!GpuInit() || !bytes || w == 0 || h == 0 || w > 16384 || h > 16384) return;
	GpuTexture& t = g.textures[id];
	t.changed = NowNs();
	if (!t.tex || t.w != w || t.h != h) {
		SafeRelease(t.srv); SafeRelease(t.tex);
		D3D11_TEXTURE2D_DESC td{}; td.Width = w; td.Height = h; td.MipLevels = td.ArraySize = 1; td.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
		td.SampleDesc.Count = 1; td.Usage = D3D11_USAGE_DEFAULT; td.BindFlags = D3D11_BIND_SHADER_RESOURCE;
		D3D11_SUBRESOURCE_DATA init{bytes, row_bytes, 0};
		GpuSlow slow("create", std::uint64_t(w) * h * 4);
		if (FAILED(g.dev->CreateTexture2D(&td, &init, &t.tex))) { g.textures.erase(id); return; }
		g.dev->CreateShaderResourceView(t.tex, nullptr, &t.srv);
		t.w = w; t.h = h;
		g.upload_bytes += static_cast<std::uint64_t>(w) * h * 4;
		return;
	}
	if (rw <= 0 || rh <= 0) { x = 0; y = 0; rw = static_cast<std::int32_t>(w); rh = static_cast<std::int32_t>(h); }
	const std::int32_t x0 = (std::max)(0, x), y0 = (std::max)(0, y);
	const std::int32_t x1 = (std::min)(static_cast<std::int32_t>(w), x + rw), y1 = (std::min)(static_cast<std::int32_t>(h), y + rh);
	if (x1 <= x0 || y1 <= y0) return;
	D3D11_BOX box{static_cast<UINT>(x0), static_cast<UINT>(y0), 0, static_cast<UINT>(x1), static_cast<UINT>(y1), 1};
	g.ctx->UpdateSubresource(t.tex, 0, &box, static_cast<const std::uint8_t*>(bytes) + static_cast<std::size_t>(y0) * row_bytes + x0 * 4, row_bytes, 0);
	g.upload_bytes += static_cast<std::uint64_t>(x1 - x0) * (y1 - y0) * 4;
}

LB_SYSV inline void GpuTextureRelease(std::uint64_t id)
{
	{ std::lock_guard l(GpuSizesLock()); GpuSizes().erase(id); if (LastWindowPixels().id==id) LastWindowPixels().clear(); }
	GpuPost([id] {
	auto& g = G();
	std::lock_guard l(g.m);
	auto it = g.textures.find(id);
	if (it == g.textures.end()) return;
	GpuSlow slow("release", std::uint64_t(it->second.w) * it->second.h * 4);
	SafeRelease(it->second.srv); SafeRelease(it->second.rtv); SafeRelease(it->second.dsv); SafeRelease(it->second.uav); SafeRelease(it->second.tex);
	g.textures.erase(it); g.released = NowNs();
	});
}

inline void GpuDropWindow(Win* w)
{
	if (!w->gpu) return;
	GpuRun([w] {
	auto& g = G();
	std::lock_guard l(g.m);
	auto* gw = static_cast<GpuWin*>(w->gpu);
	if (!gw) return;
	if (gw->wait) { UnregisterWaitEx(gw->wait, INVALID_HANDLE_VALUE); gw->wait = nullptr; }
	if (gw->waitable) { CloseHandle(gw->waitable); gw->waitable = nullptr; }
	SafeRelease(gw->rtv); SafeRelease(gw->chain); SafeRelease(gw->shot_srv); SafeRelease(gw->shot_rtv); SafeRelease(gw->shot);
	delete gw; w->gpu = nullptr;
	});
}

inline void GpuStatsTick(std::uint64_t cpu_us)
{
	auto& g = G();
	g.frames++; g.cpu_us += cpu_us; g.cpu_us_max = (std::max)(g.cpu_us_max, cpu_us);
	const ULONGLONG now = GetTickCount64();
	if (now - g.stat_since < 2000) return;
	const double secs = (now - g.stat_since) / 1000.0;
	std::fprintf(stderr, "LB_GPU_STATS %.1f fps | frame call cpu avg %.2f ms max %.2f ms | gpu avg %.3f ms max %.3f ms (%u samples) | "
		"%llu quads, %u draws per frame avg | uploads %.1f MB/s | %zu textures on \"%s\"\n",
		g.frames / secs, g.frames ? g.cpu_us / 1000.0 / g.frames : 0.0, g.cpu_us_max / 1000.0,
		g.gpu_samples ? g.gpu_ms / g.gpu_samples : 0.0, g.gpu_ms_max, g.gpu_samples,
		static_cast<unsigned long long>(g.frames ? g.quads_drawn / g.frames : 0), g.frames ? g.draws / g.frames : 0,
		g.upload_bytes / 1048576.0 / secs, g.textures.size(), g.adapter);
	g.stat_since = now; g.frames = 0; g.draws = 0; g.quads_drawn = 0; g.upload_bytes = 0; g.cpu_us = 0; g.cpu_us_max = 0;
	g.gpu_ms = 0; g.gpu_ms_max = 0; g.gpu_samples = 0;
}

inline void GpuCollectTimestamps()
{
	auto& g = G();
	for (int i = 0; i < 4; i++) {
		if (!g.q_used[i]) continue;
		D3D11_QUERY_DATA_TIMESTAMP_DISJOINT dj{}; UINT64 b = 0, e = 0;
		if (g.ctx->GetData(g.q_disjoint[i], &dj, sizeof(dj), D3D11_ASYNC_GETDATA_DONOTFLUSH) != S_OK) continue;
		if (g.ctx->GetData(g.q_begin[i], &b, sizeof(b), D3D11_ASYNC_GETDATA_DONOTFLUSH) != S_OK) continue;
		if (g.ctx->GetData(g.q_end[i], &e, sizeof(e), D3D11_ASYNC_GETDATA_DONOTFLUSH) != S_OK) continue;
		g.q_used[i] = false;
		if (dj.Disjoint || dj.Frequency == 0) continue;
		const double ms = (e - b) * 1000.0 / dj.Frequency;
		g.gpu_ms += ms; g.gpu_ms_max = (std::max)(g.gpu_ms_max, ms); g.gpu_samples++;
	}
}

inline bool GpuRender(Win* w, GpuWin* gw, bool present, bool slot_taken = false);
inline void GpuFrameLog(char kind, std::uint32_t window, std::uint32_t quads, double cpu_ms);

// A frame held back until the swap chain takes one: when its waitable object is signalled (a vertical blank freed a
// buffer), the window's newest quads are drawn and presented on the GPU thread. Called with G().m held.
inline void GpuHoldFrame(Win* w, GpuWin* gw)
{
	if (gw->waiting) return;
	gw->waiting = true;
	if (gw->wait) { UnregisterWait(gw->wait); gw->wait = nullptr; }
	struct Ctx { Win* w; GpuWin* gw; };
	auto* ctx = new Ctx{w, gw};
	auto fired = [](PVOID p, BOOLEAN timed_out) {
		Ctx c = *static_cast<Ctx*>(p); delete static_cast<Ctx*>(p);
		GpuPost([c, timed_out] {
			{
				// the window may have gone meanwhile
				std::lock_guard sl(S().lock);
				bool alive = false;
				for (auto& [h, win] : S().windows) if (win == c.w) { alive = true; break; }
				if (!alive) return;
			}
			std::lock_guard l(G().m);
			if (c.w->gpu != c.gw) return;
			c.gw->waiting = false;
			const std::uint64_t t0 = NowNs();
			if (!GpuRender(c.w, c.gw, true, !timed_out)) return;
			S().stat_presents++;
			GpuFrameLog('h', c.w->guest_id, static_cast<std::uint32_t>(c.gw->last.size()), (NowNs() - t0) / 1e6);
		});
	};
	if (!RegisterWaitForSingleObject(&gw->wait, gw->waitable, fired, ctx, 100, WT_EXECUTEONLYONCE)) {
		delete ctx; gw->waiting = false; gw->wait = nullptr;
	}
}

// The guest's last quads as a picture. Called with G().m held.
inline bool GpuCompose(GpuWin* gw)
{
	auto& g = G();
	const UINT nw = (std::max)(1u, gw->width), nh = (std::max)(1u, gw->height);
	if (!gw->shot || gw->sw < nw || gw->sh < nh || gw->sw > nw * 2 + 512 || gw->sh > nh * 2 + 512) {
		SafeRelease(gw->shot_srv); SafeRelease(gw->shot_rtv); SafeRelease(gw->shot); gw->composed = false;
		D3D11_TEXTURE2D_DESC td{}; td.Width = (std::min)(16384u, (nw + 255) & ~255u); td.Height = (std::min)(16384u, (nh + 255) & ~255u); td.MipLevels = td.ArraySize = 1;
		td.Format = DXGI_FORMAT_B8G8R8A8_UNORM; td.SampleDesc.Count = 1; td.Usage = D3D11_USAGE_DEFAULT; td.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
		if (FAILED(g.dev->CreateTexture2D(&td, nullptr, &gw->shot))) return false;
		g.dev->CreateRenderTargetView(gw->shot, nullptr, &gw->shot_rtv);
		if (!gw->shot_rtv) return false;
		g.dev->CreateShaderResourceView(gw->shot, nullptr, &gw->shot_srv);
		gw->sw = td.Width; gw->sh = td.Height;
	}
	int qi = -1;
	if (g.stats) {
		GpuCollectTimestamps();
		for (int i = 0; i < 4; i++) { int k = (g.q_next + i) % 4; if (!g.q_used[k] && g.q_disjoint[k]) { qi = k; break; } }
		if (qi >= 0) { g.ctx->Begin(g.q_disjoint[qi]); g.ctx->End(g.q_begin[qi]); }
	}
	const float clear[4] = {0.16f, 0.16f, 0.16f, 1.0f};
	g.ctx->ClearRenderTargetView(gw->shot_rtv, clear);
	const UINT count = static_cast<UINT>(gw->last.size());
	if (count > 0) {
		if (count > g.quads_cap) {
			SafeRelease(g.quads_srv); SafeRelease(g.quads);
			UINT cap = 1024; while (cap < count) cap *= 2;
			D3D11_BUFFER_DESC bd{}; bd.ByteWidth = cap * sizeof(GpuQuad); bd.Usage = D3D11_USAGE_DYNAMIC; bd.BindFlags = D3D11_BIND_SHADER_RESOURCE;
			bd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE; bd.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED; bd.StructureByteStride = sizeof(GpuQuad);
			if (FAILED(g.dev->CreateBuffer(&bd, nullptr, &g.quads))) { g.quads_cap = 0; return false; }
			D3D11_SHADER_RESOURCE_VIEW_DESC sv{}; sv.Format = DXGI_FORMAT_UNKNOWN; sv.ViewDimension = D3D11_SRV_DIMENSION_BUFFER; sv.Buffer.NumElements = cap;
			g.dev->CreateShaderResourceView(g.quads, &sv, &g.quads_srv);
			g.quads_cap = cap;
		}
		D3D11_MAPPED_SUBRESOURCE map{};
		if (FAILED(g.ctx->Map(g.quads, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) return false;
		std::memcpy(map.pData, gw->last.data(), count * sizeof(GpuQuad));
		g.ctx->Unmap(g.quads, 0);
		D3D11_VIEWPORT vp{0, 0, static_cast<float>(gw->width), static_cast<float>(gw->height), 0, 1};
		g.ctx->RSSetViewports(1, &vp);
		g.ctx->RSSetState(g.raster);
		g.ctx->OMSetRenderTargets(1, &gw->shot_rtv, nullptr);
		const float factor[4] = {0, 0, 0, 0};
		g.ctx->OMSetBlendState(g.blend, factor, 0xFFFFFFFF);
		g.ctx->IASetInputLayout(nullptr);
		g.ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
		g.ctx->VSSetShader(g.vs, nullptr, 0); g.ctx->PSSetShader(g.ps, nullptr, 0);
		g.ctx->VSSetShaderResources(1, 1, &g.quads_srv);
		ID3D11SamplerState* samplers[2] = {g.linear, g.nearest};
		g.ctx->PSSetSamplers(0, 2, samplers);
		g.ctx->VSSetConstantBuffers(0, 1, &g.cb);
		// One instanced draw per run of quads with the same texture.
		UINT start = 0;
		while (start < count) {
			const std::uint64_t id = gw->last[start].tex;
			UINT end = start + 1;
			while (end < count && gw->last[end].tex == id) end++;
			ID3D11ShaderResourceView* srv = g.white_srv;
			if (id != 0) { auto it = g.textures.find(id); srv = it != g.textures.end() && it->second.srv ? it->second.srv : nullptr; }
			if (srv) {
				struct { float sx, sy; std::uint32_t base, pad; } c{2.0f / (std::max)(1u, gw->width), 2.0f / (std::max)(1u, gw->height), start, 0};
				if (SUCCEEDED(g.ctx->Map(g.cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) { std::memcpy(map.pData, &c, sizeof(c)); g.ctx->Unmap(g.cb, 0); }
				g.ctx->PSSetShaderResources(0, 1, &srv);
				g.ctx->DrawInstanced(4, end - start, 0, 0);
				g.draws++;
			}
			start = end;
		}
		g.quads_drawn += count;
	}
	if (qi >= 0) { g.ctx->End(g.q_end[qi]); g.ctx->End(g.q_disjoint[qi]); g.q_used[qi] = true; g.q_next = (qi + 1) % 4; }
	gw->composed = true;
	return true;
}

// LB_FRAME_DUMP=<folder> with LB_FRAME_DUMP_AT=<first ms>:<last ms> after the first frame: every presented picture of a window wider than
// 1200 pixels, one pixel in three each way, as f<time>_w<window>.bmp (test aid).
inline void GpuDumpFrame(Win* w, GpuWin* gw)
{
	static const char* folder = std::getenv("LB_FRAME_DUMP"); if (!folder) return;
	static const std::uint64_t t0 = NowNs(); static double from = 0, to = 1e9;
	static const bool once = [] { if (const char* at = std::getenv("LB_FRAME_DUMP_AT")) std::sscanf(at, "%lf:%lf", &from, &to); return true; }(); (void) once;
	const double ms = (NowNs() - t0) / 1e6; static int n = 0;
	static const int least = [] { const char* v = std::getenv("LB_FRAME_DUMP_WIDTH"); return v ? std::atoi(v) : 1200; }();
	if (ms < from || ms > to || gw->bw < least || n >= (least < 1200 ? 600 : 240)) return;
	auto& g = G(); ID3D11Texture2D *back = nullptr, *copy = nullptr;
	if (FAILED(gw->chain->GetBuffer(0, __uuidof(ID3D11Texture2D), reinterpret_cast<void**>(&back)))) return;
	D3D11_TEXTURE2D_DESC td{}; back->GetDesc(&td); td.Usage = D3D11_USAGE_STAGING; td.BindFlags = 0; td.CPUAccessFlags = D3D11_CPU_ACCESS_READ; td.MiscFlags = 0;
	D3D11_MAPPED_SUBRESOURCE map{};
	if (SUCCEEDED(g.dev->CreateTexture2D(&td, nullptr, &copy)) && (g.ctx->CopyResource(copy, back), SUCCEEDED(g.ctx->Map(copy, 0, D3D11_MAP_READ, 0, &map)))) {
		const UINT step = td.Width < 1200 ? 1 : 3, fw = td.Width / step, fh = td.Height / step; std::vector<std::uint32_t> px(static_cast<std::size_t>(fw) * fh);
		for (UINT y = 0; y < fh; ++y) for (UINT x = 0; x < fw; ++x) px[static_cast<std::size_t>(y) * fw + x] = reinterpret_cast<const std::uint32_t*>(static_cast<const std::uint8_t*>(map.pData) + static_cast<std::size_t>(y) * step * map.RowPitch)[x * step];
		g.ctx->Unmap(copy, 0);
		char path[600]; std::snprintf(path, sizeof path, "%s/f%07.0f_w%u.bmp", folder, ms, w->guest_id);
		if (FILE* f = std::fopen(path, "wb")) {
			BITMAPFILEHEADER bh{}; BITMAPINFOHEADER bi{}; bi.biSize = sizeof bi; bi.biWidth = static_cast<LONG>(fw); bi.biHeight = -static_cast<LONG>(fh); bi.biPlanes = 1; bi.biBitCount = 32;
			bh.bfType = 0x4D42; bh.bfOffBits = sizeof bh + sizeof bi; bh.bfSize = bh.bfOffBits + static_cast<DWORD>(px.size() * 4);
			std::fwrite(&bh, sizeof bh, 1, f); std::fwrite(&bi, sizeof bi, 1, f); std::fwrite(px.data(), 4, px.size(), f); std::fclose(f); n++;
		}
	}
	SafeRelease(copy); SafeRelease(back);
}

// Shows the picture of the guest's last frame. Called with G().m held.
// The swap chain holds at most one frame waiting for the display (frame latency 1, flip model): a frame is presented
// only when the chain can take it, so Present never blocks the GPU thread on a vertical blank (every job on this
// thread, and the guest threads waiting for one, would wait with it). A frame that comes while the chain is full is
// held back; the newest quads of the window are presented once it can take one. slot_taken: the caller has already
// taken the chain's waitable object.
// While the window is resized, what a frame has in another place than the one before tells what sticks to the edges.
inline void GpuLearnEdges(GpuWin* gw, const std::vector<GpuQuad>& now, std::uint32_t width, std::uint32_t height)
{
	const float dw = static_cast<float>(width) - static_cast<float>(gw->width), dh = static_cast<float>(height) - static_cast<float>(gw->height);
	if (std::abs(dw) < 3 && std::abs(dh) < 3) return;
	std::unordered_map<std::uint64_t, const GpuQuad*> before;
	for (const auto& q : gw->last) if (q.tex != 0) { auto [it, first] = before.emplace(q.tex, &q); if (!first) it->second = nullptr; }
	for (const auto& q : now) {
		if (q.tex == 0 || q.m[1] != 0 || q.m[2] != 0) continue;
		const auto it = before.find(q.tex); if (it == before.end() || it->second == nullptr) continue;
		const GpuQuad& o = *it->second;
		if (std::abs(dw) >= 3) { if (std::abs(q.m[4] - o.m[4] - dw) <= 1.5f) gw->at_right.insert(q.tex); else gw->at_right.erase(q.tex); }
		if (std::abs(dh) >= 3) { if (std::abs(q.m[5] - o.m[5] - dh) <= 1.5f) gw->at_bottom.insert(q.tex); else gw->at_bottom.erase(q.tex); }
	}
}
inline void GpuPlaceEdges(GpuWin* gw)
{
	const float width = static_cast<float>(gw->width), height = static_cast<float>(gw->height);
	float left = width - 1;
	struct Box { float x0, x1, y; }; std::vector<Box> low; std::vector<float> cuts{0, width};
	for (const auto& q : gw->last) {
		if (q.tex == 0 || q.m[1] != 0 || q.m[2] != 0) continue;
		const bool r = gw->at_right.count(q.tex) != 0, b = gw->at_bottom.count(q.tex) != 0; if (!r && !b) continue;
		const float x = (std::max)(0.f, (std::max)((std::min)(q.m[4], q.m[4] + q.m[0]), q.clip[0])), y = (std::max)((std::min)(q.m[5], q.m[5] + q.m[3]), q.clip[1]);
		const float xe = (std::min)(width, (std::min)((std::max)(q.m[4], q.m[4] + q.m[0]), q.clip[2])), ye = (std::min)((std::max)(q.m[5], q.m[5] + q.m[3]), q.clip[3]);
		if (xe - x < 4 || ye - y < 4) continue;
		if (r && ye - y > height * 0.25f && x > width * 0.3f) left = (std::min)(left, x);
		if (b && xe - x >= 8 && y > height * 0.2f) { low.push_back({std::floor(x), std::ceil(xe), std::floor(y)}); cuts.push_back(std::floor(x)); cuts.push_back(std::ceil(xe)); }
	}
	gw->right = static_cast<UINT>(width - std::floor(left));
	std::sort(cuts.begin(), cuts.end()); cuts.erase(std::unique(cuts.begin(), cuts.end()), cuts.end());
	gw->columns.clear();
	for (std::size_t i = 0; i + 1 < cuts.size(); i++) {
		float y = height - 1;
		for (const auto& b : low) if (b.x0 <= cuts[i] && b.x1 >= cuts[i + 1]) y = (std::min)(y, b.y);
		if (!gw->columns.empty() && gw->columns.back().bottom == height - y) gw->columns.back().x1 = cuts[i + 1]; else gw->columns.push_back({cuts[i], cuts[i + 1], height - y});
	}
	static const bool trace = std::getenv("LB_TRACE_FIT") != nullptr;
	if (trace) {
		std::string text; for (const auto& c : gw->columns) text += " " + std::to_string(static_cast<int>(c.x0)) + ":" + std::to_string(static_cast<int>(c.bottom));
		std::fprintf(stderr, "LB_FIT %ux%u right %u columns%s\n", gw->width, gw->height, gw->right, text.c_str());
	}
}

// The guest's last picture fitted to a window of another size: the parts at the right and bottom edge stay there; between them and the
// rest the last column and row before them are repeated, or columns and rows are left out. The back buffer is the target of the drawing.
inline bool GpuFit(GpuWin* gw, UINT cw, UINT ch, UINT top, UINT cut)
{
	auto& g = G();
	if (!gw->shot_srv || !g.quads || g.quads_cap < 16) return false;
	struct Part { float s0, s1, d0, d1; };
	auto parts = [](float from, float have, float at, float get, float edge, Part* out) { // have pixels from `from` on become get pixels from `at` on
		edge = (std::max)(0.f, (std::min)(edge, (std::min)(have, get) - 1)); int n = 0;
		const float keep = (std::min)(have, get) - edge, more = get - have;
		if (keep > 0) out[n++] = {from, from + keep, at, at + keep};
		if (more > 0) out[n++] = {from + keep - 0.5f, from + keep - 0.5f, at + keep, at + keep + more};
		if (edge > 0) out[n++] = {from + have - edge, from + have, at + get - edge, at + get};
		return n;
	};
	Part xs[3], ys[4];
	std::vector<GpuQuad> all;
	const int nx = parts(0, static_cast<float>(gw->width), 0, static_cast<float>(cw), static_cast<float>(gw->right), xs);
	const GpuWin::Column whole{0, static_cast<float>(gw->width), 1}; const GpuWin::Column* columns = gw->columns.empty() ? &whole : gw->columns.data();
	const std::size_t column_count = gw->columns.empty() ? 1 : gw->columns.size();
	for (std::size_t k = 0; k < column_count; k++) {
		int ny = parts(static_cast<float>(cut), static_cast<float>(gw->height - cut), static_cast<float>(top), static_cast<float>(ch - top), columns[k].bottom, ys);
		if (top > 0) ys[ny++] = {cut + 0.5f, cut + 0.5f, 0, static_cast<float>(top)};
		for (int i = 0; i < nx; i++) {
			Part x = xs[i];
			if (x.s0 == x.s1) { if (x.s0 < columns[k].x0 || x.s0 >= columns[k].x1) continue; } // (a column that is repeated)
			else {
				const float a = (std::max)(x.s0, columns[k].x0), b = (std::min)(x.s1, columns[k].x1); if (a >= b) continue;
				x.d0 += a - x.s0; x.d1 = x.d0 + (b - a); x.s0 = a; x.s1 = b;
			}
			for (int j = 0; j < ny; j++) {
				GpuQuad one{}; const Part& y = ys[j];
				one.tex = 1; one.m[0] = x.d1 - x.d0; one.m[3] = y.d1 - y.d0; one.m[4] = x.d0; one.m[5] = y.d0;
				one.uv[0] = x.s0 / gw->sw; one.uv[1] = y.s0 / gw->sh; one.uv[2] = x.s1 / gw->sw; one.uv[3] = y.s1 / gw->sh;
				for (float& c : one.color) c = 1;
				one.clip[2] = static_cast<float>(cw); one.clip[3] = static_cast<float>(ch); one.flags = 1;
				all.push_back(one);
			}
		}
	}
	const UINT count = static_cast<UINT>(all.size()); if (count == 0 || count > g.quads_cap) return false;
	D3D11_MAPPED_SUBRESOURCE map{};
	if (FAILED(g.ctx->Map(g.quads, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) return false;
	std::memcpy(map.pData, all.data(), count * sizeof(GpuQuad));
	g.ctx->Unmap(g.quads, 0);
	struct { float sx, sy; std::uint32_t base, pad; } c{2.0f / cw, 2.0f / ch, 0, 0};
	if (FAILED(g.ctx->Map(g.cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) return false;
	std::memcpy(map.pData, &c, sizeof(c)); g.ctx->Unmap(g.cb, 0);
	g.ctx->OMSetRenderTargets(1, &gw->rtv, nullptr);
	D3D11_VIEWPORT vp{0, 0, static_cast<float>(cw), static_cast<float>(ch), 0, 1}; g.ctx->RSSetViewports(1, &vp); g.ctx->RSSetState(g.raster);
	const float factor[4] = {0, 0, 0, 0}; g.ctx->OMSetBlendState(g.blend, factor, 0xFFFFFFFF);
	g.ctx->IASetInputLayout(nullptr); g.ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
	g.ctx->VSSetShader(g.vs, nullptr, 0); g.ctx->PSSetShader(g.ps, nullptr, 0); g.ctx->VSSetShaderResources(1, 1, &g.quads_srv);
	ID3D11SamplerState* samplers[2] = {g.linear, g.nearest}; g.ctx->PSSetSamplers(0, 2, samplers); g.ctx->VSSetConstantBuffers(0, 1, &g.cb);
	g.ctx->PSSetShaderResources(0, 1, &gw->shot_srv); g.ctx->DrawInstanced(4, count, 0, 0);
	ID3D11ShaderResourceView* none = nullptr; g.ctx->PSSetShaderResources(0, 1, &none);
	g.ctx->OMSetRenderTargets(0, nullptr, nullptr);
	return true;
}

inline bool GpuRender(Win* w, GpuWin* gw, bool present, bool slot_taken)
{
	auto& g = G();
	if (!gw->composed && !GpuCompose(gw)) return false;
	RECT rc; GetClientRect(w->hwnd, &rc);
	if (const int sw = w->show_w, sh = w->show_h; sw > 0 && sh > 0) { rc.right = sw; rc.bottom = sh; } // (a dragged edge: the size that comes now)
	const UINT cw = static_cast<UINT>((std::max)(1L, rc.right)), ch = static_cast<UINT>((std::max)(1L, rc.bottom));
	if (!gw->chain) {
		DXGI_SWAP_CHAIN_DESC1 d{}; d.Width = cw; d.Height = ch; d.Format = DXGI_FORMAT_B8G8R8A8_UNORM; d.SampleDesc.Count = 1;
		d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; d.BufferCount = 2; d.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
		d.AlphaMode = DXGI_ALPHA_MODE_IGNORE; d.Scaling = DXGI_SCALING_NONE;
		static const bool waitable = std::getenv("LB_GPU_BLOCKING_PRESENT") == nullptr;
		if (waitable) d.Flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
		HRESULT hr = g.factory->CreateSwapChainForHwnd(g.dev, w->hwnd, &d, nullptr, nullptr, &gw->chain);
		if (FAILED(hr)) { d.Scaling = DXGI_SCALING_STRETCH; hr = g.factory->CreateSwapChainForHwnd(g.dev, w->hwnd, &d, nullptr, nullptr, &gw->chain); }
		if (FAILED(hr)) { std::fprintf(stderr, "LB_GPU swap chain for window failed (0x%08lx)\n", hr); return false; }
		g.factory->MakeWindowAssociation(w->hwnd, DXGI_MWA_NO_ALT_ENTER);
		gw->bw = cw; gw->bh = ch;
		gw->flags = d.Flags;
		const DXGI_RGBA uncovered{0.16f, 0.16f, 0.16f, 1.0f}; gw->chain->SetBackgroundColor(&uncovered); // (black otherwise, where the window grew)
		if (d.Flags & DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT) {
			IDXGISwapChain2* chain2 = nullptr;
			if (SUCCEEDED(gw->chain->QueryInterface(__uuidof(IDXGISwapChain2), reinterpret_cast<void**>(&chain2)))) {
				chain2->SetMaximumFrameLatency(1);
				gw->waitable = chain2->GetFrameLatencyWaitableObject();
				chain2->Release();
			}
		}
	}
	if (slot_taken) gw->slot = true;
	if (present && w->held_w != 0) return false; // (the window is about to get another size, together with the picture for it)
	// While its edge waits for this frame the window still has its old size (WM_SIZING): the frame comes with the new one.
	if (present && w->want_w != 0 && (static_cast<int>(gw->width) != static_cast<int>(cw) || static_cast<int>(gw->height) != static_cast<int>(ch) - w->top_gap)) return false;
	if (present && gw->waitable && !gw->slot) {
		if (WaitForSingleObject(gw->waitable, 0) != WAIT_OBJECT_0) { GpuHoldFrame(w, gw); return false; }
		gw->slot = true;
	}
	if (gw->bw != cw || gw->bh != ch) {
		SafeRelease(gw->rtv);
		g.ctx->OMSetRenderTargets(0, nullptr, nullptr);
		if (FAILED(gw->chain->ResizeBuffers(0, cw, ch, DXGI_FORMAT_UNKNOWN, gw->flags))) return false;
		gw->bw = cw; gw->bh = ch;
	}
	if (!gw->rtv) {
		ID3D11Texture2D* back = nullptr;
		if (FAILED(gw->chain->GetBuffer(0, __uuidof(ID3D11Texture2D), reinterpret_cast<void**>(&back)))) return false;
		g.dev->CreateRenderTargetView(back, nullptr, &gw->rtv); back->Release();
		if (!gw->rtv) return false;
	}
	// The guest's content starts below the gap under the menu bar, which continues the content's first row (a negative gap: the top
	// rows of the guest's frame are cut off, see Win::crop). Where the window is larger than the frame, a plain dark grey.
	const UINT top = static_cast<UINT>((std::min)(static_cast<int>(ch), (std::max)(0, w->top_gap))), cut = static_cast<UINT>((std::min)(static_cast<int>(gw->height), (std::max)(0, -w->top_gap)));
	const UINT pw = (std::min)(cw, gw->width), ph = (std::min)(ch - top, gw->height - cut);
	const bool same = gw->width == cw && gw->height - cut == ch - top;
	if (same && !w->late) w->fitted = false;
	const bool fit = !same && w->fitted && gw->width > 8 && gw->height > cut + 8 && ch > top + 8 && GpuFit(gw, cw, ch, top, cut);
	if (!fit && (pw < cw || top + ph < ch)) { const float clear[4] = {0.16f, 0.16f, 0.16f, 1.0f}; g.ctx->ClearRenderTargetView(gw->rtv, clear); }
	ID3D11Resource* back = nullptr; gw->rtv->GetResource(&back);
	if (!fit && back && pw > 0 && ph > 0) {
		D3D11_BOX box{0, cut, 0, pw, cut + ph, 1}; g.ctx->CopySubresourceRegion(back, 0, 0, top, 0, gw->shot, 0, &box);
		box.bottom = cut + 1;
		for (UINT row = 0; row < top; row++) g.ctx->CopySubresourceRegion(back, 0, 0, row, 0, gw->shot, 0, &box);
	}
	SafeRelease(back);
	if (present) {
		GpuDumpFrame(w, gw);
		gw->slot = false;
		const HRESULT result = gw->chain->Present(1, 0);
		w->shown_w = static_cast<int>(cw); w->shown_h = static_cast<int>(ch);
		if (const int sw = w->show_w, sh = w->show_h; sw != 0 && sw == static_cast<int>(cw) && sh == static_cast<int>(ch) && w->sized) SetEvent(w->sized);
		if (fit) GpuFrameLog('f', w->guest_id, static_cast<std::uint32_t>(gw->last.size()), 0);
		static const bool timing = std::getenv("LB_INPUT_TIMING") != nullptr;
		if (timing && result == S_OK)
			std::fprintf(stderr, "LB_PRESENT w=%u submitted=%llu returned=%llu\n", w->guest_id,
				(unsigned long long)gw->submitted_ns, (unsigned long long)NowNs());
	}
	return present;
}

// LB_FRAME_LOG=1: one line per presented frame (kind g = a new frame from the guest, t = the same quads presented
// again because a GPU texture changed), with the time in ms since the first one, for frame time statistics.
inline void GpuFrameLog(char kind, std::uint32_t window, std::uint32_t quads, double cpu_ms)
{
	static const bool on = std::getenv("LB_FRAME_LOG") != nullptr;
	if (!on) return;
	static const std::uint64_t t0 = NowNs();
	std::fprintf(stderr, "LB_FRAME %c w=%u t=%.3f quads=%u cpu=%.3f\n", kind, window, (NowNs() - t0) / 1e6, quads, cpu_ms);
}

// One frame of a window: `count` quads of `quad_size` bytes, for content `width` x `height` pixels.
LB_SYSV inline void GpuFrame(std::uint64_t handle, std::uint32_t width, std::uint32_t height, const void* quads, std::uint32_t count, std::uint32_t quad_size)
{
	Win* w = Lookup(handle);
	if (!w || quad_size != sizeof(GpuQuad) || (count && !quads)) return;
	const std::uint64_t t0 = NowNs();
	// Queued, not waited for, with at most two frames of a window in flight: the guest goes on while the GPU thread
	// presents (a present waits for a vertical blank).
	static std::mutex flight_m; static std::condition_variable flight_cv; static std::unordered_map<Win*, int> in_flight;
	{
		std::unique_lock l(flight_m);
		flight_cv.wait(l, [&] { return in_flight[w] < 2; });
		in_flight[w]++;
	}
	auto copy = std::make_shared<std::vector<GpuQuad>>(static_cast<const GpuQuad*>(quads), static_cast<const GpuQuad*>(quads) + count);
	GpuPost([=] {
	struct Done { Win* w; ~Done() { { std::lock_guard l(flight_m); in_flight[w]--; } flight_cv.notify_all(); } } done{w};
	auto& g = G();
	std::lock_guard l(g.m);
	if (!GpuInit()) return;
	auto* gw = static_cast<GpuWin*>(w->gpu);
	if (!gw) {
		gw = new GpuWin; w->gpu = gw;
		if (g.stats) std::fprintf(stderr, "LB_GPU first frame of window %u: %ux%u, %u quads\n", w->guest_id, width, height, count);
	}
	gw->submitted_ns = t0;
	if (w->fitted) GpuLearnEdges(gw, *copy, width, height);
	gw->last.assign(copy->begin(), copy->end());
	gw->width = width; gw->height = height;
	if (w->fitted) GpuPlaceEdges(gw);
	for (const auto& q : gw->last) if (auto it = g.textures.find(q.tex); it != g.textures.end()) it->second.changed = 0;
	{ GpuSlow slow("compose", count); if (!GpuCompose(gw)) return; }
	GpuSlow slow("render", count);
	if (const int hw = w->held_w, hh = w->held_h; hw != 0) {
		if (std::abs(static_cast<int>(width) - hw) <= 1 && std::abs(static_cast<int>(height) - hh) <= 1 && !w->held_ready.exchange(true)) PostMessageW(w->hwnd, kMsgHeld, 0, 0);
		GpuFrameLog('q', w->guest_id, count, (NowNs() - t0) / 1e6); return;
	}
	if (const int ww = w->want_w, wh = w->want_h; ww != 0 && std::abs(static_cast<int>(width) - ww) <= 1 && std::abs(static_cast<int>(height) - wh) <= 1) SetEvent(w->sized);
	if (!GpuRender(w, gw, true)) return;   // held back until the swap chain takes it
	S().stat_presents++;
	if (g.stats) GpuStatsTick((NowNs() - t0) / 1000);
	GpuFrameLog('g', w->guest_id, count, (NowNs() - t0) / 1e6);
	});
}

// The pixels of a texture changed on the GPU (a presented Metal drawable that is drawn again into the same texture):
// each window whose last frame shows it is drawn and presented again with the same quads, without a new frame from
// the guest (no layer tree pass for a change only the GPU made). Requests while one is queued are merged.
inline std::mutex& GpuChangedLock() { static std::mutex m; return m; }
inline std::vector<std::uint64_t>& GpuChangedTextures() { static std::vector<std::uint64_t> v; return v; }
LB_SYSV inline void GpuTextureChanged(std::uint64_t id)
{
	{
		std::lock_guard l(GpuChangedLock());
		auto& v = GpuChangedTextures();
		const bool queued = !v.empty();
		if (std::find(v.begin(), v.end(), id) == v.end()) v.push_back(id);
		if (queued) return;
	}
	GpuPost([] {
		std::vector<std::uint64_t> ids;
		{ std::lock_guard l(GpuChangedLock()); ids.swap(GpuChangedTextures()); }
		std::vector<Win*> wins;
		{ std::lock_guard l(S().lock); for (auto& [h, w] : S().windows) if (w && w->gpu) wins.push_back(w); }
		std::lock_guard l(G().m);
		for (Win* w : wins) {
			auto* gw = static_cast<GpuWin*>(w->gpu);
			if (!gw) continue;
			bool shows = false;
			for (const auto& q : gw->last) if (std::find(ids.begin(), ids.end(), q.tex) != ids.end()) { shows = true; break; }
			if (!shows) continue;
			const std::uint64_t t0 = NowNs();
			// Amid the updates for the guest's next frame (which follows and shows the change) its last quads do not fit the textures.
			bool amid = t0 - G().released < 150000000;
			if (amid) { amid = false; for (const auto& q : gw->last) if (q.tex != 0 && G().textures.find(q.tex) == G().textures.end()) { amid = true; break; } }
			for (const auto& q : gw->last) {
				if (amid) break;
				auto it = q.tex ? G().textures.find(q.tex) : G().textures.end();
				if (it != G().textures.end() && it->second.changed && t0 - it->second.changed < 150000000 && std::find(ids.begin(), ids.end(), q.tex) == ids.end()) amid = true;
			}
			if (amid) continue;
			if (!GpuCompose(gw) || !GpuRender(w, gw, true)) continue;
			S().stat_presents++;
			if (G().stats) GpuStatsTick((NowNs() - t0) / 1000);
			GpuFrameLog('t', w->guest_id, static_cast<std::uint32_t>(gw->last.size()), (NowNs() - t0) / 1e6);
		}
	});
}

// WM_PAINT of a window the GPU draws: the last frame again (the textures are still on the GPU).
inline bool GpuRepaint(Win* w)
{
	if (!w->gpu) return false;
	// Queued, not waited for: the window thread must not wait for the GPU thread (a swap chain may talk to it).
	GpuPost([w] {
		std::lock_guard l(G().m);
		if (auto* gw = static_cast<GpuWin*>(w->gpu)) GpuRender(w, gw, true);
	});
	return true;
}
