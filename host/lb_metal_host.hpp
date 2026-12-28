#pragma once
// LogicBridge: the Direct3D 11 side of the Metal layer (guest: darling/metal/lb_metal.m, Metal.framework and
// MetalKit.framework). Included by lb_winsrv.hpp after lb_gpu.hpp, inside its namespace; every Direct3D call runs on
// the GPU thread of lb_gpu.hpp (GpuRun).
//
// * Textures are lb_gpu.hpp's textures (one id space): what Metal renders into, the compositor draws directly - a
//   presented drawable reaches the window without any copy through the CPU.
// * Shaders are HLSL that tools/air2hlsl.py made from the library's Metal AIR; they are compiled here once per text
//   (cached in memory by content hash).
// * The guest records a command buffer as one stream (render passes, state, draws, the bytes of the buffers the
//   draws read) and commits it in one call.
#include <d3dcompiler.h>

enum : std::uint32_t {
	kMtlBeginPass = 1, kMtlEndPass = 2, kMtlPipeline = 3, kMtlViewport = 4, kMtlBuffer = 5, kMtlTexture = 6,
	kMtlSampler = 7, kMtlDraw = 8, kMtlScissor = 9,
	// R554: a pass with depth, multisampling and resolve; state; indexed draws; what blit encoders and MPSImageGaussianBlur do
	kMtlBeginPass2 = 10, kMtlDepthState = 11, kMtlRaster = 12, kMtlDrawIndexed = 13, kMtlMipmaps = 14, kMtlCopy = 15, kMtlBlur = 16, kMtlBlendColor = 17,
	// R562: kernels
	kMtlComputePipeline = 18, kMtlStorage = 19, kMtlDispatch = 20,
};

struct MtlShader { ID3D11VertexShader* vs = nullptr; ID3D11PixelShader* ps = nullptr; ID3D11ComputeShader* cs = nullptr; };
struct MtlPipeline {
	ID3D11VertexShader* vs = nullptr; ID3D11PixelShader* ps = nullptr; ID3D11BlendState* blend = nullptr;
	std::vector<std::pair<UINT, ID3D11SamplerState*>> vs_const_samplers, ps_const_samplers;
};
struct MtlState {
	std::unordered_map<std::uint64_t, MtlShader> shaders;            // by content hash
	std::unordered_map<std::uint64_t, MtlPipeline> pipelines;
	std::unordered_map<std::uint64_t, ID3D11SamplerState*> samplers;
	std::uint64_t next = 1;
	// One dynamic raw buffer per stage and Metal buffer index (Map DISCARD renames it per draw).
	struct Slot { ID3D11Buffer* buf = nullptr; ID3D11ShaderResourceView* srv = nullptr; UINT cap = 0; };
	Slot slots[3][16];
	std::uint64_t submits = 0, draws = 0;
	std::unordered_map<std::uint32_t, ID3D11DepthStencilState*> depth_states;   // compare | write << 8
	std::unordered_map<std::uint32_t, ID3D11RasterizerState*> raster_states;    // no depth clip | multisampled << 1
	ID3D11Buffer* index_buf = nullptr; UINT index_cap = 0;
	ID3D11VertexShader* blur_vs = nullptr; ID3D11PixelShader* blur_ps = nullptr; ID3D11Buffer* blur_cb = nullptr; bool blur_tried = false;
};
inline MtlState& MS() { static MtlState s; return s; }

inline std::uint64_t Fnv(const void* p, std::size_t n, std::uint64_t h = 1469598103934665603ull)
{
	const auto* b = static_cast<const std::uint8_t*>(p);
	for (std::size_t i = 0; i < n; i++) { h ^= b[i]; h *= 1099511628211ull; }
	return h;
}

inline DXGI_FORMAT MtlFormat(std::uint32_t f)
{
	switch (f) {
	case 80: return DXGI_FORMAT_B8G8R8A8_UNORM;      case 81: return DXGI_FORMAT_B8G8R8A8_UNORM_SRGB;
	case 70: return DXGI_FORMAT_R8G8B8A8_UNORM;      case 71: return DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
	case 10: return DXGI_FORMAT_R8_UNORM;            case 1: return DXGI_FORMAT_A8_UNORM;
	case 30: return DXGI_FORMAT_R8G8_UNORM;          case 25: return DXGI_FORMAT_R16_FLOAT;
	case 55: return DXGI_FORMAT_R32_FLOAT;           case 65: return DXGI_FORMAT_R16G16_FLOAT;
	case 115: return DXGI_FORMAT_R16G16B16A16_FLOAT; case 125: return DXGI_FORMAT_R32G32B32A32_FLOAT;
	case 252: return DXGI_FORMAT_D32_FLOAT;          case 255: return DXGI_FORMAT_D24_UNORM_S8_UINT;
	case 250: return DXGI_FORMAT_D16_UNORM;          case 260: return DXGI_FORMAT_D32_FLOAT_S8X24_UINT;
	default: return DXGI_FORMAT_UNKNOWN;
	}
}

// A texture of the Metal layer: id from the guest (its own id space in the shared table), shader-readable and, for
// render targets, a render target. usage: Metal's MTLTextureUsage bits (1 read, 2 write, 4 render target).
LB_SYSV inline std::uint32_t MtlTextureCreate(std::uint64_t id, std::uint32_t w, std::uint32_t h, std::uint32_t format, std::uint32_t usage)
{
	std::uint32_t ok = 0;
	GpuRun([&] {
		auto& g = G(); std::lock_guard l(g.m);
		if (!GpuInit() || w == 0 || h == 0 || w > 16384 || h > 16384) return;
		const DXGI_FORMAT f = MtlFormat(format);
		if (f == DXGI_FORMAT_UNKNOWN || f == DXGI_FORMAT_D32_FLOAT || f == DXGI_FORMAT_D24_UNORM_S8_UINT) {
			std::fprintf(stderr, "LB_METAL texture of pixel format %u is not supported yet\n", format);
			return;
		}
		GpuTexture& t = g.textures[id];
		SafeRelease(t.srv); SafeRelease(t.rtv); SafeRelease(t.tex);
		D3D11_TEXTURE2D_DESC td{}; td.Width = w; td.Height = h; td.MipLevels = td.ArraySize = 1; td.Format = f;
		td.SampleDesc.Count = 1; td.Usage = D3D11_USAGE_DEFAULT;
		td.BindFlags = D3D11_BIND_SHADER_RESOURCE | ((usage & 4) ? D3D11_BIND_RENDER_TARGET : 0);
		if (FAILED(g.dev->CreateTexture2D(&td, nullptr, &t.tex))) { g.textures.erase(id); return; }
		g.dev->CreateShaderResourceView(t.tex, nullptr, &t.srv);
		if (usage & 4) g.dev->CreateRenderTargetView(t.tex, nullptr, &t.rtv);
		t.w = w; t.h = h; t.format = f;
		ok = 1;
	});
	return ok;
}

// A Metal texture's pixels from the guest (replaceRegion:): rows of row_bytes, the region (x, y, w, h).
LB_SYSV inline void MtlTextureReplace(std::uint64_t id, const void* bytes, std::uint32_t row_bytes, std::uint32_t x, std::uint32_t y,
	std::uint32_t w, std::uint32_t h)
{
	if (!bytes || !w || !h) return;
	// Copied and queued like a submit, so it stays in order with the commands that use the texture.
	auto copy = std::make_shared<std::vector<std::uint8_t>>(static_cast<const std::uint8_t*>(bytes),
		static_cast<const std::uint8_t*>(bytes) + static_cast<std::size_t>(row_bytes) * (h - 1) + static_cast<std::size_t>(w) * (row_bytes / w));
	GpuPost([=] {
		auto& g = G(); std::lock_guard l(g.m);
		auto it = g.textures.find(id);
		if (it == g.textures.end() || !it->second.tex) return;
		D3D11_BOX box{x, y, 0, x + w, y + h, 1};
		g.ctx->UpdateSubresource(it->second.tex, 0, &box, copy->data(), row_bytes, 0);
		g.upload_bytes += static_cast<std::uint64_t>(w) * h * 4;
	});
}

// A texture with everything Metal's descriptor says. type: Metal's MTLTextureType (2 2D, 3 2D array, 4 2D multisample).
struct MtlTextureDescIn { std::uint32_t w, h, format, usage, samples, mips, layers, type; };
struct MtlDepthFormats { DXGI_FORMAT tex, view, read; };
inline bool MtlDepth(DXGI_FORMAT f, MtlDepthFormats& d)
{
	switch (f) {
	case DXGI_FORMAT_D32_FLOAT: d = {DXGI_FORMAT_R32_TYPELESS, f, DXGI_FORMAT_R32_FLOAT}; return true;
	case DXGI_FORMAT_D16_UNORM: d = {DXGI_FORMAT_R16_TYPELESS, f, DXGI_FORMAT_R16_UNORM}; return true;
	case DXGI_FORMAT_D24_UNORM_S8_UINT: d = {DXGI_FORMAT_R24G8_TYPELESS, f, DXGI_FORMAT_R24_UNORM_X8_TYPELESS}; return true;
	case DXGI_FORMAT_D32_FLOAT_S8X24_UINT: d = {DXGI_FORMAT_R32G8X24_TYPELESS, f, DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS}; return true;
	default: return false;
	}
}
inline std::uint32_t MtlSamples(DXGI_FORMAT f, std::uint32_t want)
{
	for (std::uint32_t n = want; n > 1; n /= 2) { UINT q = 0; if (SUCCEEDED(G().dev->CheckMultisampleQualityLevels(f, n, &q)) && q > 0) return n; }
	return 1;
}
LB_SYSV inline std::uint32_t MtlTextureCreate2(std::uint64_t id, const MtlTextureDescIn* in)
{
	std::uint32_t ok = 0;
	if (!in) return 0;
	const MtlTextureDescIn d = *in;
	GpuRun([&] {
		auto& g = G(); std::lock_guard l(g.m);
		if (!GpuInit() || d.w == 0 || d.h == 0 || d.w > 16384 || d.h > 16384 || d.layers == 0 || d.layers > 2048) return;
		const DXGI_FORMAT f = MtlFormat(d.format);
		if (f == DXGI_FORMAT_UNKNOWN) { std::fprintf(stderr, "LB_METAL texture of pixel format %u is not supported yet\n", d.format); return; }
		MtlDepthFormats df{}; const bool depth = MtlDepth(f, df), ms = d.type == 4 && d.samples > 1, array = d.type == 3;
		if (d.type != 2 && d.type != 3 && d.type != 4) { std::fprintf(stderr, "LB_METAL texture type %u is not supported yet\n", d.type); return; }
		GpuTexture& t = g.textures[id];
		SafeRelease(t.srv); SafeRelease(t.rtv); SafeRelease(t.dsv); SafeRelease(t.uav); SafeRelease(t.tex);
		D3D11_TEXTURE2D_DESC td{}; td.Width = d.w; td.Height = d.h; td.ArraySize = array ? d.layers : 1;
		td.MipLevels = ms ? 1 : (std::max)(1u, d.mips); td.Format = depth ? df.tex : f;
		td.SampleDesc.Count = ms ? MtlSamples(f, d.samples) : 1; td.Usage = D3D11_USAGE_DEFAULT;
		td.BindFlags = D3D11_BIND_SHADER_RESOURCE | (depth ? D3D11_BIND_DEPTH_STENCIL : D3D11_BIND_RENDER_TARGET);   // (a target in any case: mipmaps and blur draw into it)
		if (td.MipLevels > 1 && !depth) td.MiscFlags = D3D11_RESOURCE_MISC_GENERATE_MIPS;
		if (((d.usage & 2) || d.usage == 0) && !depth && !ms && !array) {   // written by a kernel (0: not said what for)
			UINT can = 0;
			if (SUCCEEDED(g.dev->CheckFormatSupport(f, &can)) && (can & D3D11_FORMAT_SUPPORT_TYPED_UNORDERED_ACCESS_VIEW)) td.BindFlags |= D3D11_BIND_UNORDERED_ACCESS;
			else std::fprintf(stderr, "LB_METAL this graphics card's kernels cannot write textures of pixel format %u\n", d.format);
		}
		if (FAILED(g.dev->CreateTexture2D(&td, nullptr, &t.tex))) { g.textures.erase(id); return; }
		D3D11_SHADER_RESOURCE_VIEW_DESC sv{}; sv.Format = depth ? df.read : f;
		if (ms) sv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS;
		else if (array) { sv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DARRAY; sv.Texture2DArray.MipLevels = td.MipLevels; sv.Texture2DArray.ArraySize = td.ArraySize; }
		else { sv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D; sv.Texture2D.MipLevels = td.MipLevels; }
		g.dev->CreateShaderResourceView(t.tex, &sv, &t.srv);
		if (depth) {
			D3D11_DEPTH_STENCIL_VIEW_DESC dv{}; dv.Format = df.view; dv.ViewDimension = ms ? D3D11_DSV_DIMENSION_TEXTURE2DMS : D3D11_DSV_DIMENSION_TEXTURE2D;
			g.dev->CreateDepthStencilView(t.tex, &dv, &t.dsv);
		} else if (!array) g.dev->CreateRenderTargetView(t.tex, nullptr, &t.rtv);
		if (td.BindFlags & D3D11_BIND_UNORDERED_ACCESS) g.dev->CreateUnorderedAccessView(t.tex, nullptr, &t.uav);
		t.w = d.w; t.h = d.h; t.format = f; t.samples = td.SampleDesc.Count; t.mips = td.MipLevels; t.layers = td.ArraySize;
		ok = 1;
	});
	return ok;
}
LB_SYSV inline void MtlTextureReplace2(std::uint64_t id, const void* bytes, std::uint32_t row_bytes, const std::uint32_t* region /* x, y, w, h, level, slice */)
{
	if (!bytes || !region || !region[2] || !region[3] || !row_bytes) return;
	const std::array<std::uint32_t, 6> r{region[0], region[1], region[2], region[3], region[4], region[5]};
	auto copy = std::make_shared<std::vector<std::uint8_t>>(static_cast<std::size_t>(row_bytes) * r[3] + 16);
	{   // the last row is read only as far as the region goes
		auto bpp = [](DXGI_FORMAT f) -> std::size_t { switch (f) { case DXGI_FORMAT_R8_UNORM: case DXGI_FORMAT_A8_UNORM: return 1; case DXGI_FORMAT_R8G8_UNORM: case DXGI_FORMAT_R16_FLOAT: return 2;
			case DXGI_FORMAT_R16G16B16A16_FLOAT: return 8; case DXGI_FORMAT_R32G32B32A32_FLOAT: return 16; default: return 4; } };
		DXGI_FORMAT f = DXGI_FORMAT_B8G8R8A8_UNORM;
		GpuRun([&] { auto& g = G(); std::lock_guard l(g.m); auto it = g.textures.find(id); if (it != g.textures.end()) f = it->second.format; });
		std::memcpy(copy->data(), bytes, static_cast<std::size_t>(row_bytes) * (r[3] - 1) + (std::min)(static_cast<std::size_t>(row_bytes), static_cast<std::size_t>(r[2]) * bpp(f)));
	}
	GpuPost([=] {
		auto& g = G(); std::lock_guard l(g.m);
		auto it = g.textures.find(id);
		if (it == g.textures.end() || !it->second.tex || it->second.dsv || it->second.samples > 1 || r[4] >= it->second.mips || r[5] >= it->second.layers) return;
		D3D11_BOX box{r[0], r[1], 0, r[0] + r[2], r[1] + r[3], 1};
		g.ctx->UpdateSubresource(it->second.tex, r[4] + r[5] * it->second.mips, &box, copy->data(), row_bytes, 0);
		g.upload_bytes += static_cast<std::uint64_t>(row_bytes) * r[3];
	});
}
// getBytes: waits for everything committed before, then copies the region out.
LB_SYSV inline std::uint32_t MtlTextureRead(std::uint64_t id, void* bytes, std::uint32_t row_bytes, const std::uint32_t* r /* x, y, w, h, level, slice */)
{
	std::uint32_t ok = 0;
	if (!bytes || !r) return 0;
	GpuRun([&] {
		auto& g = G(); std::lock_guard l(g.m);
		auto it = g.textures.find(id);
		if (it == g.textures.end() || !it->second.tex || it->second.dsv || it->second.samples > 1 || r[4] >= it->second.mips || r[5] >= it->second.layers) return;
		D3D11_TEXTURE2D_DESC td{}; it->second.tex->GetDesc(&td);
		td.Width = r[2]; td.Height = r[3]; td.MipLevels = td.ArraySize = 1; td.Usage = D3D11_USAGE_STAGING; td.BindFlags = 0; td.MiscFlags = 0; td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
		ID3D11Texture2D* s = nullptr;
		if (FAILED(g.dev->CreateTexture2D(&td, nullptr, &s))) return;
		D3D11_BOX box{r[0], r[1], 0, r[0] + r[2], r[1] + r[3], 1};
		g.ctx->CopySubresourceRegion(s, 0, 0, 0, 0, it->second.tex, r[4] + r[5] * it->second.mips, &box);
		D3D11_MAPPED_SUBRESOURCE m{};
		if (SUCCEEDED(g.ctx->Map(s, 0, D3D11_MAP_READ, 0, &m))) {
			for (std::uint32_t y = 0; y < r[3]; y++) std::memcpy(static_cast<std::uint8_t*>(bytes) + static_cast<std::size_t>(row_bytes) * y, static_cast<const std::uint8_t*>(m.pData) + static_cast<std::size_t>(m.RowPitch) * y, (std::min)(row_bytes, static_cast<std::uint32_t>(m.RowPitch)));
			g.ctx->Unmap(s, 0); ok = 1;
		}
		SafeRelease(s);
	});
	return ok;
}

inline ID3D11DepthStencilState* MtlDepthState(std::uint32_t compare, std::uint32_t write)
{
	auto& s = MS().depth_states[(compare & 7) | (write ? 256 : 0)];
	if (!s) {
		D3D11_DEPTH_STENCIL_DESC dd{}; dd.DepthEnable = TRUE; dd.DepthWriteMask = write ? D3D11_DEPTH_WRITE_MASK_ALL : D3D11_DEPTH_WRITE_MASK_ZERO;
		dd.DepthFunc = static_cast<D3D11_COMPARISON_FUNC>((compare & 7) + 1);   // Metal: never, less, equal, lessEqual, greater, notEqual, greaterEqual, always
		G().dev->CreateDepthStencilState(&dd, &s);
	}
	return s;
}
inline ID3D11RasterizerState* MtlRasterState(bool no_clip, bool multisampled)
{
	auto& s = MS().raster_states[(no_clip ? 1 : 0) | (multisampled ? 2 : 0)];
	if (!s) {
		D3D11_RASTERIZER_DESC rd{}; rd.FillMode = D3D11_FILL_SOLID; rd.CullMode = D3D11_CULL_NONE; rd.DepthClipEnable = !no_clip; rd.ScissorEnable = TRUE; rd.MultisampleEnable = multisampled;
		G().dev->CreateRasterizerState(&rd, &s);
	}
	return s;
}
// MPSImageGaussianBlur: two passes over a texture in between; edges as MPS has them by default (outside: zero).
inline void MtlBlur(std::uint64_t from, std::uint64_t to, float sigma)
{
	auto& g = G(); auto& ms = MS();
	auto a = g.textures.find(from), b = g.textures.find(to);
	if (a == g.textures.end() || b == g.textures.end() || !a->second.srv || !b->second.rtv || a->second.samples > 1 || b->second.samples > 1) return;
	if (!ms.blur_tried) {
		ms.blur_tried = true;
		static const char text[] = "Texture2D<float4> t : register(t0); cbuffer C : register(b0) { float2 dir; float sigma; float n; };"
			"float4 vs(uint i : SV_VertexID) : SV_Position { return float4(i == 1 ? 3 : -1, i == 2 ? -3 : 1, 0, 1); }"
			"float4 ps(float4 p : SV_Position) : SV_Target { float4 s = 0; float w = 0; int r = (int) n; int2 c = (int2) p.xy, d = (int2) dir;"
			" [loop] for (int i = -r; i <= r; i++) { float k = exp(-(float)(i * i) / (2 * sigma * sigma)); w += k; s += k * t.Load(int3(c + i * d, 0)); } return s / w; }";
		ID3DBlob *v = nullptr, *p = nullptr, *e = nullptr;
		if (SUCCEEDED(D3DCompile(text, sizeof(text) - 1, "blur", nullptr, nullptr, "vs", "vs_5_0", 0, 0, &v, &e))) g.dev->CreateVertexShader(v->GetBufferPointer(), v->GetBufferSize(), nullptr, &ms.blur_vs);
		else if (e) std::fprintf(stderr, "LB_METAL blur: %s\n", static_cast<const char*>(e->GetBufferPointer()));
		SafeRelease(e);
		if (SUCCEEDED(D3DCompile(text, sizeof(text) - 1, "blur", nullptr, nullptr, "ps", "ps_5_0", 0, 0, &p, &e))) g.dev->CreatePixelShader(p->GetBufferPointer(), p->GetBufferSize(), nullptr, &ms.blur_ps);
		else if (e) std::fprintf(stderr, "LB_METAL blur: %s\n", static_cast<const char*>(e->GetBufferPointer()));
		SafeRelease(e); SafeRelease(v); SafeRelease(p);
		D3D11_BUFFER_DESC bd{}; bd.ByteWidth = 16; bd.Usage = D3D11_USAGE_DEFAULT; bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER; g.dev->CreateBuffer(&bd, nullptr, &ms.blur_cb);
	}
	if (!ms.blur_vs || !ms.blur_ps || !ms.blur_cb) return;
	D3D11_TEXTURE2D_DESC td{}; td.Width = b->second.w; td.Height = b->second.h; td.MipLevels = td.ArraySize = 1; td.Format = b->second.format; td.SampleDesc.Count = 1;
	td.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
	ID3D11Texture2D* mid = nullptr; ID3D11ShaderResourceView* mid_srv = nullptr; ID3D11RenderTargetView* mid_rtv = nullptr;
	if (FAILED(g.dev->CreateTexture2D(&td, nullptr, &mid))) return;
	g.dev->CreateShaderResourceView(mid, nullptr, &mid_srv); g.dev->CreateRenderTargetView(mid, nullptr, &mid_rtv);
	D3D11_VIEWPORT vp{0, 0, static_cast<float>(td.Width), static_cast<float>(td.Height), 0, 1}; D3D11_RECT all{0, 0, static_cast<LONG>(td.Width), static_cast<LONG>(td.Height)};
	g.ctx->RSSetViewports(1, &vp); g.ctx->RSSetScissorRects(1, &all); g.ctx->RSSetState(MtlRasterState(true, false));
	const float factor[4] = {0, 0, 0, 0}; g.ctx->OMSetBlendState(nullptr, factor, 0xFFFFFFFF); g.ctx->OMSetDepthStencilState(MtlDepthState(7, 0), 0);
	g.ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST); g.ctx->VSSetShader(ms.blur_vs, nullptr, 0); g.ctx->PSSetShader(ms.blur_ps, nullptr, 0);
	const float s = (std::max)(0.01f, sigma);
	for (int k = 0; k < 2; k++) {
		const float c[4] = {k == 0 ? 1.0f : 0.0f, k == 0 ? 0.0f : 1.0f, s, (std::min)(128.0f, std::ceil(3 * s))};
		ID3D11ShaderResourceView *none = nullptr, *src = k == 0 ? a->second.srv : mid_srv; ID3D11RenderTargetView* dst = k == 0 ? mid_rtv : b->second.rtv;
		g.ctx->PSSetShaderResources(0, 1, &none); g.ctx->OMSetRenderTargets(1, &dst, nullptr); g.ctx->UpdateSubresource(ms.blur_cb, 0, nullptr, c, 0, 0);
		g.ctx->PSSetConstantBuffers(0, 1, &ms.blur_cb); g.ctx->PSSetShaderResources(0, 1, &src); g.ctx->Draw(3, 0);
	}
	ID3D11ShaderResourceView* none = nullptr; g.ctx->PSSetShaderResources(0, 1, &none); ID3D11RenderTargetView* nrt = nullptr; g.ctx->OMSetRenderTargets(1, &nrt, nullptr);
	SafeRelease(mid_srv); SafeRelease(mid_rtv); SafeRelease(mid);
}

// HLSL of one stage (0 vertex, 1 fragment): a shader handle (0: did not compile; the errors go to stderr).
LB_SYSV inline std::uint64_t MtlShaderCreate(std::uint32_t stage, const char* hlsl, const char* entry)
{
	std::uint64_t result = 0;
	GpuRun([&] {
		auto& g = G(); std::lock_guard l(g.m);
		if (!GpuInit() || !hlsl || !entry) return;
		const std::size_t n = std::strlen(hlsl);
		const std::uint64_t key = Fnv(entry, std::strlen(entry), Fnv(hlsl, n, stage + 1));
		auto& ms = MS();
		if (ms.shaders.count(key)) { result = key; return; }
		ID3DBlob *code = nullptr, *err = nullptr;
		HRESULT hr = D3DCompile(hlsl, n, entry, nullptr, nullptr, entry, stage == 0 ? "vs_5_0" : stage == 2 ? "cs_5_0" : "ps_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &err);
		if (FAILED(hr)) {
			std::fprintf(stderr, "LB_METAL shader %s does not compile (0x%08lx): %s\n", entry, hr, err ? static_cast<const char*>(err->GetBufferPointer()) : "");
			SafeRelease(err); SafeRelease(code); return;
		}
		MtlShader sh;
		if (stage == 0) g.dev->CreateVertexShader(code->GetBufferPointer(), code->GetBufferSize(), nullptr, &sh.vs);
		else if (stage == 2) g.dev->CreateComputeShader(code->GetBufferPointer(), code->GetBufferSize(), nullptr, &sh.cs);
		else g.dev->CreatePixelShader(code->GetBufferPointer(), code->GetBufferSize(), nullptr, &sh.ps);
		SafeRelease(code); SafeRelease(err);
		if (!sh.vs && !sh.ps && !sh.cs) return;
		ms.shaders[key] = sh;
		result = key;
		std::fprintf(stderr, "LB_METAL compiled %s shader %s\n", stage == 0 ? "vertex" : stage == 2 ? "kernel" : "fragment", entry);
	});
	return result;
}

// Metal's sampler description as the guest passes it (MTLSamplerDescriptor or a shader's constexpr sampler):
// address s/t/r (0 clamp to zero, 1 clamp to edge, 2 repeat, 3 mirrored repeat, 4 border), mag/min filter (0 nearest,
// 1 linear), mip filter (0 none, 1 nearest, 2 linear), max anisotropy, lod min/max, compare (Metal's enum).
struct MtlSamplerDescIn { std::uint32_t address[3], mag, min, mip, anisotropy, compare; float lod_min, lod_max, border; };
inline ID3D11SamplerState* MtlMakeSampler(const MtlSamplerDescIn& d)
{
	auto address = [](std::uint32_t a) {
		switch (a) { case 1: return D3D11_TEXTURE_ADDRESS_CLAMP; case 2: return D3D11_TEXTURE_ADDRESS_WRAP;
		case 3: return D3D11_TEXTURE_ADDRESS_MIRROR; default: return D3D11_TEXTURE_ADDRESS_BORDER; }
	};
	D3D11_SAMPLER_DESC sd{};
	const bool mag = d.mag == 1, min = d.min == 1, mip = d.mip == 2;
	sd.Filter = d.anisotropy > 1 ? D3D11_FILTER_ANISOTROPIC
		: static_cast<D3D11_FILTER>((min ? 0x10 : 0) | (mag ? 0x4 : 0) | (mip ? 0x1 : 0));
	sd.AddressU = address(d.address[0]); sd.AddressV = address(d.address[1]); sd.AddressW = address(d.address[2]);
	sd.MaxAnisotropy = (std::max)(1u, (std::min)(16u, d.anisotropy));
	sd.ComparisonFunc = D3D11_COMPARISON_NEVER;
	sd.MinLOD = d.mip == 0 ? 0 : d.lod_min; sd.MaxLOD = d.mip == 0 ? 0 : d.lod_max;
	if (d.border == 1) { sd.BorderColor[3] = 1; } else if (d.border == 2) { sd.BorderColor[0] = sd.BorderColor[1] = sd.BorderColor[2] = sd.BorderColor[3] = 1; }
	ID3D11SamplerState* s = nullptr;
	G().dev->CreateSamplerState(&sd, &s);
	return s;
}
LB_SYSV inline std::uint64_t MtlSamplerCreate(const MtlSamplerDescIn* d)
{
	std::uint64_t h = 0;
	GpuRun([&] {
		auto& g = G(); std::lock_guard l(g.m);
		if (!GpuInit() || !d) return;
		if (ID3D11SamplerState* s = MtlMakeSampler(*d)) { h = MS().next++; MS().samplers[h] = s; }
	});
	return h;
}

// Blending of colour attachment 0 as Metal describes it (MTLBlendFactor / MTLBlendOperation / MTLColorWriteMask).
struct MtlPipelineDescIn {
	std::uint64_t vs, ps;
	std::uint32_t blending, rgb_op, alpha_op, src_rgb, dst_rgb, src_alpha, dst_alpha, write_mask;
	std::uint32_t vs_const_count, ps_const_count;
	std::uint32_t vs_const_register[4], ps_const_register[4];
	MtlSamplerDescIn vs_const[4], ps_const[4];
};
inline D3D11_BLEND MtlBlend(std::uint32_t f)
{
	static const D3D11_BLEND map[] = {D3D11_BLEND_ZERO, D3D11_BLEND_ONE, D3D11_BLEND_SRC_COLOR, D3D11_BLEND_INV_SRC_COLOR,
		D3D11_BLEND_SRC_ALPHA, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_DEST_COLOR, D3D11_BLEND_INV_DEST_COLOR,
		D3D11_BLEND_DEST_ALPHA, D3D11_BLEND_INV_DEST_ALPHA, D3D11_BLEND_SRC_ALPHA_SAT, D3D11_BLEND_BLEND_FACTOR,
		D3D11_BLEND_INV_BLEND_FACTOR, D3D11_BLEND_BLEND_FACTOR, D3D11_BLEND_INV_BLEND_FACTOR, D3D11_BLEND_SRC1_COLOR,
		D3D11_BLEND_INV_SRC1_COLOR, D3D11_BLEND_SRC1_ALPHA, D3D11_BLEND_INV_SRC1_ALPHA};
	return f < sizeof(map) / sizeof(map[0]) ? map[f] : D3D11_BLEND_ONE;
}
inline D3D11_BLEND_OP MtlBlendOp(std::uint32_t o)
{
	switch (o) { case 1: return D3D11_BLEND_OP_SUBTRACT; case 2: return D3D11_BLEND_OP_REV_SUBTRACT; case 3: return D3D11_BLEND_OP_MIN;
	case 4: return D3D11_BLEND_OP_MAX; default: return D3D11_BLEND_OP_ADD; }
}
LB_SYSV inline std::uint64_t MtlPipelineCreate(const MtlPipelineDescIn* d)
{
	std::uint64_t h = 0;
	GpuRun([&] {
		auto& g = G(); std::lock_guard l(g.m);
		auto& ms = MS();
		if (!GpuInit() || !d) return;
		auto vs = ms.shaders.find(d->vs), ps = ms.shaders.find(d->ps);
		if (vs == ms.shaders.end() || !vs->second.vs || (d->ps && (ps == ms.shaders.end() || !ps->second.ps))) return;
		MtlPipeline p; p.vs = vs->second.vs; p.ps = d->ps ? ps->second.ps : nullptr;
		D3D11_BLEND_DESC bd{}; auto& rt = bd.RenderTarget[0];
		rt.BlendEnable = (d->blending & 1) ? TRUE : FALSE;   // bit 1: alpha to coverage
		bd.AlphaToCoverageEnable = (d->blending & 2) ? TRUE : FALSE;
		rt.SrcBlend = MtlBlend(d->src_rgb); rt.DestBlend = MtlBlend(d->dst_rgb); rt.BlendOp = MtlBlendOp(d->rgb_op);
		rt.SrcBlendAlpha = MtlBlend(d->src_alpha); rt.DestBlendAlpha = MtlBlend(d->dst_alpha); rt.BlendOpAlpha = MtlBlendOp(d->alpha_op);
		// Metal's write mask is alpha 1, blue 2, green 4, red 8; Direct3D's red 1, green 2, blue 4, alpha 8.
		const std::uint32_t m = d->write_mask;
		rt.RenderTargetWriteMask = static_cast<UINT8>(((m & 8) ? 1 : 0) | ((m & 4) ? 2 : 0) | ((m & 2) ? 4 : 0) | ((m & 1) ? 8 : 0));
		g.dev->CreateBlendState(&bd, &p.blend);
		for (std::uint32_t i = 0; i < d->vs_const_count && i < 4; i++) p.vs_const_samplers.push_back({d->vs_const_register[i], MtlMakeSampler(d->vs_const[i])});
		for (std::uint32_t i = 0; i < d->ps_const_count && i < 4; i++) p.ps_const_samplers.push_back({d->ps_const_register[i], MtlMakeSampler(d->ps_const[i])});
		h = ms.next++;
		ms.pipelines[h] = std::move(p);
	});
	return h;
}

inline ID3D11ShaderResourceView* MtlSlotData(std::uint32_t stage, std::uint32_t index, const void* bytes, std::uint32_t len)
{
	auto& g = G(); auto& s = MS().slots[stage < 3 ? stage : 1][index & 15];
	const UINT need = (std::max)(16u, (len + 15u) & ~15u);
	if (need > s.cap) {
		SafeRelease(s.srv); SafeRelease(s.buf);
		UINT cap = 256; while (cap < need) cap *= 2;
		D3D11_BUFFER_DESC bd{}; bd.ByteWidth = cap; bd.Usage = D3D11_USAGE_DYNAMIC; bd.BindFlags = D3D11_BIND_SHADER_RESOURCE;
		bd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE; bd.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS;
		if (FAILED(g.dev->CreateBuffer(&bd, nullptr, &s.buf))) { s.cap = 0; return nullptr; }
		D3D11_SHADER_RESOURCE_VIEW_DESC sv{}; sv.Format = DXGI_FORMAT_R32_TYPELESS; sv.ViewDimension = D3D11_SRV_DIMENSION_BUFFEREX;
		sv.BufferEx.NumElements = cap / 4; sv.BufferEx.Flags = D3D11_BUFFEREX_SRV_FLAG_RAW;
		g.dev->CreateShaderResourceView(s.buf, &sv, &s.srv);
		s.cap = cap;
	}
	D3D11_MAPPED_SUBRESOURCE map{};
	if (FAILED(g.ctx->Map(s.buf, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) return nullptr;
	std::memcpy(map.pData, bytes, len);
	g.ctx->Unmap(s.buf, 0);
	return s.srv;
}

// One committed command buffer (records: u32 op, u32 size of the whole record, payload; 8-byte aligned).
// Queued, not waited for (a Metal commit returns at once): the GPU thread may be waiting for a vertical blank in a
// present, and a guest render thread that held a lock meanwhile would starve the other views' renders. The work
// stays in order with the texture updates and releases, which go through the same queue.
LB_SYSV inline void MtlSubmit(const void* stream_in, std::uint32_t length)
{
	if (!stream_in || !length) return;
	auto copy = std::make_shared<std::vector<std::uint8_t>>(static_cast<const std::uint8_t*>(stream_in), static_cast<const std::uint8_t*>(stream_in) + length);
	GpuPost([copy, length] {
		const void* stream = copy->data();
		auto& g = G(); std::lock_guard l(g.m);
		auto& ms = MS();
		if (!GpuInit() || !stream) return;
		ms.submits++;
		const auto* p = static_cast<const std::uint8_t*>(stream);
		const std::uint8_t* end = p + length;
		D3D11_VIEWPORT vp{}; bool have_vp = false; std::uint32_t target_w = 0, target_h = 0;
		D3D11_PRIMITIVE_TOPOLOGY topologies[] = {D3D11_PRIMITIVE_TOPOLOGY_POINTLIST, D3D11_PRIMITIVE_TOPOLOGY_LINELIST,
			D3D11_PRIMITIVE_TOPOLOGY_LINESTRIP, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP};
		g.ctx->IASetInputLayout(nullptr);
		float blend_color[4] = {0, 0, 0, 0}; ID3D11BlendState* blend = nullptr; bool multisampled = false; std::uint64_t resolve_from = 0, resolve_to = 0; ID3D11ComputeShader* kernel = nullptr;
		auto whole_target = [&] { D3D11_RECT r{0, 0, static_cast<LONG>(target_w), static_cast<LONG>(target_h)}; g.ctx->RSSetScissorRects(1, &r); };
		g.ctx->RSSetState(MtlRasterState(false, false)); g.ctx->OMSetDepthStencilState(MtlDepthState(7, 0), 0);
		while (p + 8 <= end) {
			std::uint32_t op, size; std::memcpy(&op, p, 4); std::memcpy(&size, p + 4, 4);
			if (size < 8 || p + size > end) break;
			const std::uint8_t* a = p + 8;
			switch (op) {
			case kMtlBeginPass: {
				std::uint64_t tex; std::uint32_t load; float clear[4];
				std::memcpy(&tex, a, 8); std::memcpy(&load, a + 8, 4); std::memcpy(clear, a + 16, 16);
				auto it = g.textures.find(tex);
				ID3D11RenderTargetView* rtv = it != g.textures.end() ? it->second.rtv : nullptr;
				g.ctx->OMSetRenderTargets(1, &rtv, nullptr);
				if (rtv && load == 2) g.ctx->ClearRenderTargetView(rtv, clear);
				target_w = it != g.textures.end() ? it->second.w : 0; target_h = it != g.textures.end() ? it->second.h : 0;
				vp = D3D11_VIEWPORT{0, 0, static_cast<float>(target_w), static_cast<float>(target_h), 0, 1}; have_vp = true;
				g.ctx->RSSetViewports(1, &vp); whole_target(); multisampled = false; resolve_from = resolve_to = 0;
				g.ctx->RSSetState(MtlRasterState(false, false)); g.ctx->OMSetDepthStencilState(MtlDepthState(7, 0), 0);
				break;
			}
			case kMtlBeginPass2: {
				struct { std::uint64_t color, resolve, depth; std::uint32_t color_load, color_store, depth_load, pad; float clear[4], clear_depth, pad2; } b;
				if (size - 8 < sizeof b) break;
				std::memcpy(&b, a, sizeof b);
				ID3D11ShaderResourceView* unbound[16] = {}; g.ctx->VSSetShaderResources(0, 16, unbound); g.ctx->PSSetShaderResources(0, 16, unbound);
				auto ci = g.textures.find(b.color), di = g.textures.find(b.depth);
				ID3D11RenderTargetView* rtv = ci != g.textures.end() ? ci->second.rtv : nullptr;
				ID3D11DepthStencilView* dsv = di != g.textures.end() ? di->second.dsv : nullptr;
				g.ctx->OMSetRenderTargets(1, &rtv, dsv);
				if (rtv && b.color_load == 2) g.ctx->ClearRenderTargetView(rtv, b.clear);
				if (dsv && b.depth_load == 2) g.ctx->ClearDepthStencilView(dsv, D3D11_CLEAR_DEPTH, b.clear_depth, 0);
				const GpuTexture* t = rtv ? &ci->second : dsv ? &di->second : nullptr;
				target_w = t ? t->w : 0; target_h = t ? t->h : 0; multisampled = t && t->samples > 1;
				vp = D3D11_VIEWPORT{0, 0, static_cast<float>(target_w), static_cast<float>(target_h), 0, 1}; have_vp = t != nullptr;
				g.ctx->RSSetViewports(1, &vp); whole_target();
				g.ctx->RSSetState(MtlRasterState(false, multisampled)); g.ctx->OMSetDepthStencilState(MtlDepthState(7, 0), 0);
				const bool resolves = b.color_store == 2 || b.color_store == 3;   // multisampleResolve, storeAndMultisampleResolve
				resolve_from = resolves ? b.color : 0; resolve_to = resolves ? b.resolve : 0;
				break;
			}
			case kMtlEndPass: {
				ID3D11RenderTargetView* none = nullptr; g.ctx->OMSetRenderTargets(1, &none, nullptr);
				if (resolve_from && resolve_to) {
					auto s = g.textures.find(resolve_from), t = g.textures.find(resolve_to);
					if (s != g.textures.end() && t != g.textures.end()) {
						if (s->second.samples > 1) g.ctx->ResolveSubresource(t->second.tex, 0, s->second.tex, 0, s->second.format);
						else g.ctx->CopySubresourceRegion(t->second.tex, 0, 0, 0, 0, s->second.tex, 0, nullptr);
					}
					resolve_from = resolve_to = 0;
				}
				break;
			}
			case kMtlDepthState: { std::uint32_t v[2]; std::memcpy(v, a, 8); g.ctx->OMSetDepthStencilState(MtlDepthState(v[0], v[1]), 0); break; }
			case kMtlRaster: { std::uint32_t v[2]; std::memcpy(v, a, 8); g.ctx->RSSetState(MtlRasterState(v[0] != 0, multisampled)); break; }
			case kMtlBlendColor: { std::memcpy(blend_color, a, 16); g.ctx->OMSetBlendState(blend, blend_color, 0xFFFFFFFF); break; }
			case kMtlMipmaps: {
				std::uint64_t tex; std::memcpy(&tex, a, 8); auto it = g.textures.find(tex);
				if (it != g.textures.end() && it->second.srv && it->second.mips > 1 && !it->second.dsv) g.ctx->GenerateMips(it->second.srv);
				break;
			}
			case kMtlCopy: {   // source, destination; then source origin x y, size w h, destination origin x y, source level slice, destination level slice
				std::uint64_t t[2]; std::uint32_t v[10]; std::memcpy(t, a, 16); std::memcpy(v, a + 16, sizeof v);
				auto s = g.textures.find(t[0]), o = g.textures.find(t[1]);
				if (s == g.textures.end() || o == g.textures.end()) break;
				const UINT from = v[6] + v[7] * s->second.mips, to = v[8] + v[9] * o->second.mips;
				if (s->second.dsv || s->second.samples > 1) g.ctx->CopySubresourceRegion(o->second.tex, to, 0, 0, 0, s->second.tex, from, nullptr);   // (these only as a whole)
				else { D3D11_BOX box{v[0], v[1], 0, v[0] + v[2], v[1] + v[3], 1}; g.ctx->CopySubresourceRegion(o->second.tex, to, v[4], v[5], 0, s->second.tex, from, &box); }
				break;
			}
			case kMtlBlur: {
				std::uint64_t t[2]; float sigma; std::memcpy(t, a, 16); std::memcpy(&sigma, a + 16, 4); MtlBlur(t[0], t[1], sigma);
				break;
			}
			case kMtlPipeline: {
				std::uint64_t h; std::memcpy(&h, a, 8);
				auto it = ms.pipelines.find(h);
				if (it == ms.pipelines.end()) break;
				g.ctx->VSSetShader(it->second.vs, nullptr, 0); g.ctx->PSSetShader(it->second.ps, nullptr, 0);
				blend = it->second.blend; g.ctx->OMSetBlendState(blend, blend_color, 0xFFFFFFFF);
				for (auto& s : it->second.vs_const_samplers) g.ctx->VSSetSamplers(s.first, 1, &s.second);
				for (auto& s : it->second.ps_const_samplers) g.ctx->PSSetSamplers(s.first, 1, &s.second);
				break;
			}
			case kMtlViewport: {
				double v[6]; std::memcpy(v, a, sizeof v);
				vp = D3D11_VIEWPORT{static_cast<float>(v[0]), static_cast<float>(v[1]), static_cast<float>(v[2]), static_cast<float>(v[3]),
					static_cast<float>(v[4]), static_cast<float>(v[5])};
				g.ctx->RSSetViewports(1, &vp);
				break;
			}
			case kMtlBuffer: {
				std::uint32_t stage, index, len; std::memcpy(&stage, a, 4); std::memcpy(&index, a + 4, 4); std::memcpy(&len, a + 8, 4);
				if (index < 16 && 16 + len <= size - 8) {
					ID3D11ShaderResourceView* srv = MtlSlotData(stage, index, a + 16, len);
					if (stage == 0) g.ctx->VSSetShaderResources(16 + index, 1, &srv); else if (stage == 2) g.ctx->CSSetShaderResources(16 + index, 1, &srv); else g.ctx->PSSetShaderResources(16 + index, 1, &srv);
				}
				break;
			}
			case kMtlTexture: {
				std::uint32_t stage, index; std::uint64_t tex; std::memcpy(&stage, a, 4); std::memcpy(&index, a + 4, 4); std::memcpy(&tex, a + 8, 8);
				auto it = g.textures.find(tex);
				ID3D11ShaderResourceView* srv = it != g.textures.end() ? it->second.srv : nullptr;
				if (index < 16) { if (stage == 0) g.ctx->VSSetShaderResources(index, 1, &srv); else if (stage == 2) g.ctx->CSSetShaderResources(index, 1, &srv); else g.ctx->PSSetShaderResources(index, 1, &srv); }
				break;
			}
			case kMtlSampler: {
				std::uint32_t stage, index; std::uint64_t h; std::memcpy(&stage, a, 4); std::memcpy(&index, a + 4, 4); std::memcpy(&h, a + 8, 8);
				auto it = ms.samplers.find(h);
				ID3D11SamplerState* s = it != ms.samplers.end() ? it->second : nullptr;
				if (index < 12) { if (stage == 0) g.ctx->VSSetSamplers(index, 1, &s); else if (stage == 2) g.ctx->CSSetSamplers(index, 1, &s); else g.ctx->PSSetSamplers(index, 1, &s); }
				break;
			}
			case kMtlComputePipeline: {
				std::uint64_t h; std::memcpy(&h, a, 8); auto it = ms.shaders.find(h); kernel = it != ms.shaders.end() ? it->second.cs : nullptr;
				// (what a pass before has drawn into, or a shader of it still reads, is read or written here)
				ID3D11RenderTargetView* nrt = nullptr; g.ctx->OMSetRenderTargets(1, &nrt, nullptr);
				ID3D11ShaderResourceView* unbound[16] = {}; g.ctx->VSSetShaderResources(0, 16, unbound); g.ctx->PSSetShaderResources(0, 16, unbound);
				g.ctx->CSSetShader(kernel, nullptr, 0);
				break;
			}
			case kMtlStorage: {
				std::uint32_t index; std::uint64_t tex; std::memcpy(&index, a + 4, 4); std::memcpy(&tex, a + 8, 8);
				auto it = g.textures.find(tex); ID3D11UnorderedAccessView* uav = it != g.textures.end() ? it->second.uav : nullptr;
				if (index < 8) g.ctx->CSSetUnorderedAccessViews(index, 1, &uav, nullptr);
				break;
			}
			case kMtlDispatch: {
				std::uint32_t n[3]; std::memcpy(n, a, 12);
				if (kernel && n[0] <= 65535 && n[1] <= 65535 && n[2] <= 65535) { g.ctx->Dispatch(n[0], n[1], n[2]); ms.draws++; }
				ID3D11UnorderedAccessView* nua[8] = {}; g.ctx->CSSetUnorderedAccessViews(0, 8, nua, nullptr);
				ID3D11ShaderResourceView* nsr[32] = {}; g.ctx->CSSetShaderResources(0, 32, nsr);
				break;
			}
			case kMtlScissor: {
				std::uint32_t v[4]; std::memcpy(v, a, 16);
				D3D11_RECT r{static_cast<LONG>(v[0]), static_cast<LONG>(v[1]), static_cast<LONG>(v[0] + v[2]), static_cast<LONG>(v[1] + v[3])};
				g.ctx->RSSetScissorRects(1, &r);
				break;
			}
			case kMtlDrawIndexed: {   // primitive, count, bytes per index, instances; then the indices
				std::uint32_t v[4]; std::memcpy(v, a, 16); const std::uint32_t bytes = v[1] * v[2];
				if (v[0] > 4 || !have_vp || !bytes || 16 + static_cast<std::uint64_t>(bytes) > size - 8) break;
				if (bytes > ms.index_cap) {
					SafeRelease(ms.index_buf); UINT cap = 4096; while (cap < bytes) cap *= 2;
					D3D11_BUFFER_DESC bd{}; bd.ByteWidth = cap; bd.Usage = D3D11_USAGE_DYNAMIC; bd.BindFlags = D3D11_BIND_INDEX_BUFFER; bd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
					ms.index_cap = SUCCEEDED(g.dev->CreateBuffer(&bd, nullptr, &ms.index_buf)) ? cap : 0;
				}
				D3D11_MAPPED_SUBRESOURCE map{};
				if (!ms.index_buf || FAILED(g.ctx->Map(ms.index_buf, 0, D3D11_MAP_WRITE_DISCARD, 0, &map))) break;
				std::memcpy(map.pData, a + 16, bytes); g.ctx->Unmap(ms.index_buf, 0);
				g.ctx->IASetIndexBuffer(ms.index_buf, v[2] == 4 ? DXGI_FORMAT_R32_UINT : DXGI_FORMAT_R16_UINT, 0);
				g.ctx->IASetPrimitiveTopology(topologies[v[0]]);
				if (v[3] > 1) g.ctx->DrawIndexedInstanced(v[1], v[3], 0, 0, 0); else g.ctx->DrawIndexed(v[1], 0, 0);
				ms.draws++;
				break;
			}
			case kMtlDraw: {
				std::uint32_t prim, start, count, instances;
				std::memcpy(&prim, a, 4); std::memcpy(&start, a + 4, 4); std::memcpy(&count, a + 8, 4); std::memcpy(&instances, a + 12, 4);
				if (prim > 4 || !have_vp) break;
				g.ctx->IASetPrimitiveTopology(topologies[prim]);
				if (instances > 1) g.ctx->DrawInstanced(count, instances, start, 0); else g.ctx->Draw(count, start);
				ms.draws++;
				break;
			}
			default: break;
			}
			p += (size + 7) & ~7u;
		}
		// The compositor binds its own state again for every frame; unbind what may be a compositor texture.
		ID3D11ShaderResourceView* none[32] = {};
		g.ctx->VSSetShaderResources(0, 32, none); g.ctx->PSSetShaderResources(0, 32, none);
		ID3D11RenderTargetView* nrt = nullptr; g.ctx->OMSetRenderTargets(1, &nrt, nullptr); g.ctx->OMSetDepthStencilState(nullptr, 0);
	});
}
