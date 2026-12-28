// LogicBridge: neural networks on the graphics processor, with DirectML and Direct3D 12 as they come with Windows (System32; nothing is brought along). A model of lb_nn_gpu.h
// becomes a list of calculations over one block of memory; the list is recorded once and run as often as asked. Without a graphics card with memory of its own,
// or with an operation that is not known here, open() says why and the caller calculates on the processor.
#pragma once
#include "lb_nn_gpu.h"
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <d3dcompiler.h>
#include <DirectML.h>
#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
namespace lbgpu {
template <class T> struct Ref {
	T* p = nullptr; Ref() = default; Ref(const Ref& o) : p(o.p) { if (p) p->AddRef(); } Ref(Ref&& o) noexcept : p(o.p) { o.p = nullptr; } ~Ref() { if (p) p->Release(); }
	Ref& operator=(Ref o) { std::swap(p, o.p); return *this; } T* operator->() const { return p; } explicit operator bool() const { return p != nullptr; }
	void** put() { if (p) { p->Release(); p = nullptr; } return reinterpret_cast<void**>(&p); }
};
struct Failure { std::string why; };
[[noreturn]] inline void Fail(const char* f, ...) { char t[300]; va_list a; va_start(a, f); vsnprintf(t, sizeof t, f, a); va_end(a); throw Failure{t}; }
inline void Good(HRESULT r, const char* what) { if (FAILED(r)) Fail("%s: 0x%08lx", what, static_cast<unsigned long>(r)); }
inline double Now() { LARGE_INTEGER t, f; QueryPerformanceCounter(&t); QueryPerformanceFrequency(&f); return static_cast<double>(t.QuadPart) / static_cast<double>(f.QuadPart); }

// The device: one for the process, kept.
struct Device {
	Ref<ID3D12Device> d3d; Ref<IDMLDevice> dml; std::string name; UINT64 memory = 0; std::string why;
	static Device& get() { static Device d; return d; }
	Device() { try { open(); } catch (const Failure& f) { why = f.why; d3d = {}; dml = {}; } }
	void open() {
		const HMODULE gi = LoadLibraryExW(L"dxgi.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32), d12 = LoadLibraryExW(L"d3d12.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32), ml = LoadLibraryExW(L"DirectML.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
		if (!gi || !d12 || !ml) Fail("DirectML is not there");
		using F = HRESULT(WINAPI*)(UINT, REFIID, void**); using D = HRESULT(WINAPI*)(IUnknown*, D3D_FEATURE_LEVEL, REFIID, void**); using M = HRESULT(WINAPI*)(ID3D12Device*, DML_CREATE_DEVICE_FLAGS, DML_FEATURE_LEVEL, REFIID, void**);
		const auto factory = reinterpret_cast<F>(GetProcAddress(gi, "CreateDXGIFactory2")); const auto device = reinterpret_cast<D>(GetProcAddress(d12, "D3D12CreateDevice")); const auto model = reinterpret_cast<M>(GetProcAddress(ml, "DMLCreateDevice1"));
		if (!factory || !device || !model) Fail("DirectML is too old");
		Ref<IDXGIFactory6> f; Good(factory(0, __uuidof(IDXGIFactory6), f.put()), "DXGI");
		Ref<IDXGIAdapter1> best; for (UINT i = 0;; i++) {
			Ref<IDXGIAdapter1> a; if (FAILED(f->EnumAdapterByGpuPreference(i, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, __uuidof(IDXGIAdapter1), a.put()))) break;
			DXGI_ADAPTER_DESC1 d{}; a->GetDesc1(&d); if (d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE || d.DedicatedVideoMemory <= memory) continue; memory = d.DedicatedVideoMemory; best = a;
			char n[256]{}; WideCharToMultiByte(CP_UTF8, 0, d.Description, -1, n, sizeof n - 1, nullptr, nullptr); name = n;
		}
		if (!best || memory < (UINT64{3} << 30)) Fail("no graphics card with 3 GB of its own");
		Good(device(best.p, D3D_FEATURE_LEVEL_11_0, __uuidof(ID3D12Device), d3d.put()), "Direct3D 12"); Good(model(d3d.p, DML_CREATE_DEVICE_FLAG_NONE, DML_FEATURE_LEVEL_3_0, __uuidof(IDMLDevice), dml.put()), "DirectML");
	}
};

inline Ref<ID3D12Resource> Buffer(ID3D12Device* d, UINT64 size, D3D12_HEAP_TYPE heap) {
	D3D12_HEAP_PROPERTIES h{}; h.Type = heap; D3D12_RESOURCE_DESC r{}; r.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; r.Width = (std::max)(size, UINT64{256}) + 255 & ~UINT64{255}; r.Height = r.DepthOrArraySize = r.MipLevels = 1; r.SampleDesc.Count = 1; r.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
	const bool own = heap == D3D12_HEAP_TYPE_DEFAULT; if (own) r.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
	Ref<ID3D12Resource> b; Good(d->CreateCommittedResource(&h, D3D12_HEAP_FLAG_NONE, &r, own ? D3D12_RESOURCE_STATE_COMMON : heap == D3D12_HEAP_TYPE_UPLOAD ? D3D12_RESOURCE_STATE_GENERIC_READ : D3D12_RESOURCE_STATE_COPY_DEST, nullptr, __uuidof(ID3D12Resource), b.put()), "graphics memory"); return b;
}

using Dims = std::vector<UINT>;
struct Tensor { Dims size, stride; }; // stride empty: packed
struct Place { ID3D12Resource* buffer = nullptr; UINT64 offset = 0, size = 0; };
struct Compiled { Ref<IDMLCompiledOperator> op; DML_BINDING_PROPERTIES need{}; UINT64 kept = 0; };

class Model {
	Device& gpu = Device::get(); ID3D12Device* d; IDMLDevice* ml;
	Ref<ID3D12CommandQueue> queue; Ref<ID3D12Fence> fence; UINT64 ticks = 0; HANDLE done = nullptr;
	Ref<ID3D12CommandAllocator> allocator; std::vector<Ref<ID3D12GraphicsCommandList>> lists; Ref<ID3D12DescriptorHeap> heap; UINT step = 0;
	Ref<IDMLCommandRecorder> recorder; Ref<ID3D12RootSignature> root; std::map<std::string, Ref<ID3D12PipelineState>> pipes; std::map<std::string, std::unique_ptr<Compiled>> compiled;
	Ref<ID3D12Resource> memory, constants, temporary, persistent, upload, readback; std::vector<Ref<IDMLBindingTable>> tables; Ref<IDMLOperatorInitializer> initializer;
	struct Work { Compiled* op = nullptr; ID3D12PipelineState* pipe = nullptr; std::vector<Place> in; Place out; UINT slots = 0 /* places for inputs, some of them empty */, number[8]{}, groups = 0; double cost = 0; }; std::vector<Work> works;
	std::vector<UINT64> at; UINT64 all = 0, scratch = 0, scratch_at = 0; const lbgpu_model& m; std::vector<UINT64> in_at, out_at, in_size, out_size; std::vector<int> outs_from;
	std::mutex one;
	static constexpr UINT64 kAlign = 256;
public:
	explicit Model(const lbgpu_model& model) : d(gpu.d3d.p), ml(gpu.dml.p), m(model) { if (!d) Fail("%s", gpu.why.c_str()); build(); }
	~Model() { if (queue && fence && done) { try { wait(); } catch (const Failure&) {} } if (done) CloseHandle(done); }
	size_t steps() const { return works.size(); } size_t kinds() const { return compiled.size(); } UINT64 bytes() const { return all + scratch; }

	void run(const float* const* in, float* const* out) {
		std::lock_guard<std::mutex> hold(one); BYTE* p = nullptr; const D3D12_RANGE none{0, 0}; Good(upload->Map(0, &none, reinterpret_cast<void**>(&p)), "upload"); for (size_t i = 0; i < in_at.size(); i++) memcpy(p + in_at[i], in[i], in_size[i]); upload->Unmap(0, nullptr);
		for (auto& l : lists) { ID3D12CommandList* one_ = l.p; queue->ExecuteCommandLists(1, &one_); } wait();
		Good(readback->Map(0, nullptr, reinterpret_cast<void**>(&p)), "readback"); for (size_t i = 0; i < out_at.size(); i++) if (out[i]) memcpy(out[i], p + out_at[i], out_size[i]); readback->Unmap(0, &none);
	}
private:
	void wait() { Good(queue->Signal(fence.p, ++ticks), "the graphics card"); if (fence->GetCompletedValue() < ticks) { Good(fence->SetEventOnCompletion(ticks, done), "the graphics card"); if (WaitForSingleObject(done, 60000) != WAIT_OBJECT_0) Fail("the graphics card does not answer"); } Good(d->GetDeviceRemovedReason(), "the graphics card"); }

	// ---- where the values are
	const lbgpu_value& V(int v) const { return m.value[v]; }
	Place place(int v, UINT64 numbers_from = 0, UINT64 numbers = 0) { const lbgpu_value& x = V(v); const UINT64 off = at[x.root] + (x.shift + numbers_from) * 4, size = (numbers ? numbers : x.count) * 4; if (off & 15) Fail("a view that begins between places"); return {V(x.root).source == LBGPU_CONST ? constants.p : memory.p, off, size}; }
	void plan() {
		at.assign(static_cast<size_t>(m.values), 0); UINT64 c = 0; std::vector<char> read(static_cast<size_t>(m.values), 0); std::vector<int> last(static_cast<size_t>(m.values), -1);
		for (int i = 0; i < m.nodes; i++) if (m.node[i].op != LBNN_NOTHING && m.node[i].op != LBNN_VIEW) for (int k = 0; k < m.node[i].ins; k++) { last[V(m.node[i].in[k]).root] = i; read[V(m.node[i].in[k]).root] = 1; }
		for (int i = 0; i < m.outputs; i++) { last[V(m.output[i]).root] = m.nodes; read[V(m.output[i]).root] = 1; }
		for (int v = 0; v < m.values; v++) if (V(v).source == LBGPU_CONST && read[v]) { if (!V(v).numbers) Fail("numbers that are gone"); at[v] = c; c += (V(v).count * 4 + kAlign - 1) & ~(kAlign - 1); } const UINT64 total = c;
		struct Live { UINT64 from, to; int last; }; std::vector<Live> live; const auto lay = [&](int v, int now) { const UINT64 need = (V(v).count * 4 + kAlign - 1) & ~(kAlign - 1); std::erase_if(live, [&](const Live& l) { return l.last < now; }); std::sort(live.begin(), live.end(), [](const Live& a, const Live& b) { return a.from < b.from; }); UINT64 a = 0; for (const Live& l : live) { if (a + need <= l.from) break; a = (std::max)(a, l.to); } at[v] = a; live.push_back({a, a + need, (std::max)(last[v], now)}); all = (std::max)(all, a + need); };
		for (int i = 0; i < m.inputs; i++) lay(m.input[i], -1); for (int i = 0; i < m.nodes; i++) if (m.node[i].op != LBNN_NOTHING && V(m.node[i].out).root == m.node[i].out) lay(m.node[i].out, i);
		if (all > gpu.memory / 2 || total > gpu.memory / 3) Fail("too large for the graphics card"); constants = Buffer(d, total, D3D12_HEAP_TYPE_DEFAULT);
	}

	// ---- the calculations of DirectML
	struct Build { std::string key; std::deque<Dims> dims; std::deque<DML_BUFFER_TENSOR_DESC> buffers; std::deque<DML_TENSOR_DESC> tensors;
		const DML_TENSOR_DESC* add(const Tensor& t) {
			if (t.size.size() > 8) Fail("too many dimensions"); dims.push_back(t.size); const Dims& s = dims.back(); const Dims* st = nullptr; if (!t.stride.empty()) { dims.push_back(t.stride); st = &dims.back(); }
			UINT64 end = 1; if (st) for (size_t i = 0; i < s.size(); i++) end += static_cast<UINT64>(s[i] - 1) * (*st)[i]; else for (UINT v : s) end *= v;
			buffers.push_back({DML_TENSOR_DATA_TYPE_FLOAT32, DML_TENSOR_FLAG_NONE, static_cast<UINT>(s.size()), s.data(), st ? st->data() : nullptr, end * 4, 0}); tensors.push_back({DML_TENSOR_TYPE_BUFFER, &buffers.back()});
			key += '|'; for (UINT v : s) key += std::to_string(v) + ','; key += st ? ':' : ';'; if (st) for (UINT v : *st) key += std::to_string(v) + ','; return &tensors.back(); }
		void number(double v) { char t[40]; snprintf(t, sizeof t, "#%.9g", v); key += t; } };
	Compiled* compile(Build& b, DML_OPERATOR_TYPE type, const void* desc) {
		b.key += "@" + std::to_string(static_cast<int>(type)); auto& c = compiled[b.key]; if (c) return c.get(); c = std::make_unique<Compiled>();
		const DML_OPERATOR_DESC o{type, desc}; Ref<IDMLOperator> op; HRESULT r = ml->CreateOperator(&o, __uuidof(IDMLOperator), op.put()); if (FAILED(r)) Fail("the operation %s: 0x%08lx", b.key.substr(0, 200).c_str(), static_cast<unsigned long>(r));
		static const bool half = [] { char v[8]{}; return GetEnvironmentVariableA("LB_COREML_GPU_HALF", v, sizeof v) != 0; }(); Good(ml->CompileOperator(op.p, half ? DML_EXECUTION_FLAG_ALLOW_HALF_PRECISION_COMPUTATION : DML_EXECUTION_FLAG_NONE, __uuidof(IDMLCompiledOperator), c->op.put()), "compiling"); c->need = c->op->GetBindingProperties(); return c.get();
	}
	void use(Compiled* c, std::vector<Place> in, Place out, double cost = 0, UINT slots = 0) { Work w; w.op = c; w.in = std::move(in); w.slots = slots; w.out = out; w.cost = cost; works.push_back(std::move(w)); }
	static UINT U(int64_t v) { if (v < 1 || v > 0x7FFFFFFF) Fail("a dimension of %lld", static_cast<long long>(v)); return static_cast<UINT>(v); }
	static Dims packed(const Dims& s) { Dims r(s.size()); UINT e = 1; for (size_t i = s.size(); i-- > 0;) { r[i] = e; e *= s[i]; } return r; }
	static Dims dims(const lbgpu_value& v) { Dims r; for (int i = 0; i < v.rank; i++) r.push_back(U(v.dim[i])); while (r.size() < 4) r.insert(r.begin(), 1); return r; }
	static UINT whole(const lbgpu_value& v, int from, int to) { int64_t r = 1; for (int i = from; i < to; i++) r *= v.dim[i]; return U(r); }
	static Tensor spread(const lbgpu_value& x, const Dims& y) { Dims s = dims(x); while (s.size() < y.size()) s.insert(s.begin(), 1); Dims st = packed(s); if (s.size() != y.size()) Fail("shapes that do not fit"); for (size_t i = 0; i < y.size(); i++) if (s[i] != y[i]) st[i] = 0; return {y, st}; }
	void gemm(const Tensor& a, const Tensor& b, const Tensor* c, const Tensor& y, bool ta, bool tb, float alpha, std::vector<Place> in, Place out, double cost) {
		Build k; DML_GEMM_OPERATOR_DESC g{}; g.ATensor = k.add(a); g.BTensor = k.add(b); g.CTensor = c ? k.add(*c) : nullptr; g.OutputTensor = k.add(y); g.TransA = ta ? DML_MATRIX_TRANSFORM_TRANSPOSE : DML_MATRIX_TRANSFORM_NONE; g.TransB = tb ? DML_MATRIX_TRANSFORM_TRANSPOSE : DML_MATRIX_TRANSFORM_NONE; g.Alpha = alpha; g.Beta = 1; k.number(alpha); k.number(ta * 2 + tb + (c ? 4 : 0));
		use(compile(k, DML_OPERATOR_GEMM, &g), std::move(in), out, cost, 3);
	}

	// ---- calculations of our own
	ID3D12PipelineState* shader(const char* name, const char* body) {
		auto& p = pipes[name]; if (p) return p.p; static const auto compile_ = reinterpret_cast<pD3DCompile>(GetProcAddress(LoadLibraryExW(L"d3dcompiler_47.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32), "D3DCompile")); if (!compile_) Fail("no shader compiler");
		const std::string text = std::string("RWByteAddressBuffer Y : register(u0); RWByteAddressBuffer X : register(u1); RWByteAddressBuffer A : register(u2); RWByteAddressBuffer B : register(u3); cbuffer N : register(b0) { uint n0, n1, n2, n3, start, n5, n6, n7; }\n") + body;
		Ref<ID3DBlob> code, error; if (FAILED(compile_(text.data(), text.size(), name, nullptr, nullptr, "main", "cs_5_1", D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, reinterpret_cast<ID3DBlob**>(code.put()), reinterpret_cast<ID3DBlob**>(error.put())))) Fail("the shader %s: %.200s", name, error ? static_cast<const char*>(error->GetBufferPointer()) : "");
		D3D12_COMPUTE_PIPELINE_STATE_DESC s{}; s.pRootSignature = root.p; s.CS = {code->GetBufferPointer(), code->GetBufferSize()}; Good(d->CreateComputePipelineState(&s, __uuidof(ID3D12PipelineState), p.put()), "a shader"); return p.p;
	}
	void own(ID3D12PipelineState* p, std::vector<Place> in, Place out, std::initializer_list<UINT> numbers, UINT64 items) { // 64 items for each group, at most 65535 groups at once
		for (UINT64 from = 0; from < items; from += 64ull * 65535) { Work w; w.pipe = p; w.in = in; w.out = out; int i = 0; for (UINT v : numbers) w.number[i++] = v; w.number[4] = static_cast<UINT>(from); w.groups = static_cast<UINT>(((std::min)(items - from, UINT64{64} * 65535) + 63) / 64); w.cost = static_cast<double>(items); works.push_back(w); }
	}

	void node(const lbnn_node& n) {
		const lbgpu_value &x = V(n.in[0]), &y = V(n.out); const Place X = place(n.in[0]), Y = place(n.out); const double count = static_cast<double>(y.count);
		const auto simple = [&](DML_OPERATOR_TYPE t, auto& desc, Build& b) { use(compile(b, t, &desc), {X}, Y, count); };
		switch (n.op) {
		case LBNN_LINEAR: {
			const lbgpu_value& w = V(n.in[1]); const UINT in = U(w.dim[1]), out = U(w.dim[0]), rows = whole(x, 0, x.rank - 1); std::vector<Place> p{X, place(n.in[1])}; const Tensor c{{1, 1, rows, out}, {0, 0, 0, 1}}; if (n.ins > 2) p.push_back(place(n.in[2]));
			gemm({{1, 1, rows, in}, {}}, {{1, 1, out, in}, {}}, n.ins > 2 ? &c : nullptr, {{1, 1, rows, out}, {}}, false, true, 1, p, Y, count * in); return; }
		case LBNN_MATMUL: {
			const lbgpu_value& z = V(n.in[1]); const UINT r = U(y.dim[y.rank - 2]), c = U(y.dim[y.rank - 1]), s = U(static_cast<int64_t>(y.count / (static_cast<uint64_t>(r) * c)));
			const auto side = [&](const lbgpu_value& v) { const UINT a = U(v.dim[v.rank - 2]), b = U(v.dim[v.rank - 1]); const bool single = v.count == static_cast<uint64_t>(a) * b; return Tensor{{1, s, a, b}, {0, single ? 0 : a * b, b, 1}}; };
			gemm(side(x), side(z), nullptr, {{1, s, r, c}, {}}, n.transpose_x != 0, n.transpose_y != 0, 1, {X, place(n.in[1])}, Y, count * static_cast<double>(x.dim[x.rank - (n.transpose_x ? 2 : 1)])); return; }
		case LBNN_ATTENTION: { // in pieces, for the rows times rows numbers between the two products
			const lbgpu_value &k = V(n.in[1]), &v = V(n.in[2]); const UINT rows = U(x.dim[x.rank - 2]), wide = U(x.dim[x.rank - 1]), from = U(k.dim[k.rank - 2]), out = U(v.dim[v.rank - 1]), stacks = U(static_cast<int64_t>(x.count / (static_cast<uint64_t>(rows) * wide)));
			const UINT64 one_ = static_cast<UINT64>(rows) * from * 4, room = UINT64{512} << 20; const UINT most = static_cast<UINT>((std::max)(UINT64{1}, room / one_));
			for (UINT s = 0; s < stacks; s += most) {
				const UINT now = (std::min)(most, stacks - s); const UINT64 size = one_ * now; scratch = (std::max)(scratch, size); const Place S{nullptr, 0, size}; const auto part = [&](int id, UINT64 each) { return place(id, each * s, each * now); };
				const double cost = static_cast<double>(now) * rows * from; const UINT64 xe = static_cast<UINT64>(rows) * wide, ke = static_cast<UINT64>(from) * wide, ve = static_cast<UINT64>(from) * out, ye = static_cast<UINT64>(rows) * out;
				gemm({{1, now, rows, wide}, {}}, {{1, now, from, wide}, {}}, nullptr, {{1, now, rows, from}, {}}, false, true, n.alpha, {part(n.in[0], xe), part(n.in[1], ke)}, S, cost * wide);
				Build b; DML_ACTIVATION_SOFTMAX_OPERATOR_DESC f{}; const Tensor flat{{1, 1, U(static_cast<int64_t>(now) * rows), from}, {}}; f.InputTensor = b.add(flat); f.OutputTensor = b.add(flat); use(compile(b, DML_OPERATOR_ACTIVATION_SOFTMAX, &f), {S}, S, cost);
				gemm({{1, now, rows, from}, {}}, {{1, now, from, out}, {}}, nullptr, {{1, now, rows, out}, {}}, false, false, 1, {S, part(n.in[2], ve)}, part(n.out, ye), cost * out);
			} return; }
		case LBNN_SOFTMAX: { if (n.axis != x.rank - 1) Fail("a softmax along another dimension"); Build b; DML_ACTIVATION_SOFTMAX_OPERATOR_DESC f{}; const Tensor flat{{1, 1, whole(x, 0, x.rank - 1), U(x.dim[x.rank - 1])}, {}}; f.InputTensor = b.add(flat); f.OutputTensor = b.add(flat); simple(DML_OPERATOR_ACTIVATION_SOFTMAX, f, b); return; }
		case LBNN_ROTATE:
			own(shader("rotate", "[numthreads(64, 1, 1)] void main(uint3 id : SV_DispatchThreadID) { const uint i = id.x + start; if (i >= n0) return; const uint at = i * 8, t = (i % n1) * 8; const float2 x = asfloat(X.Load2(at)), c = asfloat(A.Load2(t)), s = asfloat(B.Load2(t)); Y.Store2(at, asuint(x * c + float2(-x.y, x.x) * s)); }"),
				{X, place(n.in[1]), place(n.in[2])}, Y, {U(static_cast<int64_t>(y.count / 2)), U(static_cast<int64_t>(V(n.in[1]).count / 2))}, y.count / 2); return;
		case LBNN_GELU:
			if (n.alpha != 0) own(shader("gelu2", "[numthreads(64, 1, 1)] void main(uint3 id : SV_DispatchThreadID) { const uint i = id.x + start; if (i >= n0) return; const float x = asfloat(X.Load(i * 4)); Y.Store(i * 4, asuint(0.5 * x * (1 + tanh(clamp(0.7978845608 * (x + 0.044715 * x * x * x), -20, 20))))); }"), {X}, Y, {U(static_cast<int64_t>(y.count))}, y.count);
			else own(shader("gelu", "[numthreads(64, 1, 1)] void main(uint3 id : SV_DispatchThreadID) { const uint i = id.x + start; if (i >= n0) return; const float v = asfloat(X.Load(i * 4)), z = abs(v) * 0.70710678118, t = 1 / (1 + 0.5 * z);"
				" float p = 0.17087277; p = p * t - 0.82215223; p = p * t + 1.48851587; p = p * t - 1.13520398; p = p * t + 0.27886807; p = p * t - 0.18628806; p = p * t + 0.09678418; p = p * t + 0.37409196; p = p * t + 1.00002368; p = p * t - 1.26551223;"
				" const float h = 0.5 * t * exp(p - z * z); Y.Store(i * 4, asuint(v * (v < 0 ? h : 1 - h))); }"), {X}, Y, {U(static_cast<int64_t>(y.count))}, y.count); return;
#define ARITHMETIC(NAME) { Build b; DML_ELEMENT_WISE_##NAME##_OPERATOR_DESC o{}; const Dims s = dims(y); o.ATensor = b.add(spread(x, s)); o.BTensor = b.add(spread(V(n.in[1]), s)); o.OutputTensor = b.add({s, {}}); use(compile(b, DML_OPERATOR_ELEMENT_WISE_##NAME, &o), {X, place(n.in[1])}, Y, count); return; }
		case LBNN_ADD: ARITHMETIC(ADD) case LBNN_SUB: ARITHMETIC(SUBTRACT) case LBNN_MUL: ARITHMETIC(MULTIPLY) case LBNN_DIV: ARITHMETIC(DIVIDE) case LBNN_MAX: ARITHMETIC(MAX) case LBNN_MIN: ARITHMETIC(MIN)
#define SINGLE(TYPE) { Build b; DML_##TYPE##_OPERATOR_DESC o{}; const Tensor f{{1, 1, 1, U(static_cast<int64_t>(y.count))}, {}}; o.InputTensor = b.add(f); o.OutputTensor = b.add(f); simple(DML_OPERATOR_##TYPE, o, b); return; }
		case LBNN_RELU: SINGLE(ACTIVATION_RELU) case LBNN_SIGMOID: SINGLE(ACTIVATION_SIGMOID) case LBNN_TANH: SINGLE(ACTIVATION_TANH) case LBNN_ABS: SINGLE(ELEMENT_WISE_ABS) case LBNN_EXP: SINGLE(ELEMENT_WISE_EXP) case LBNN_SQRT: SINGLE(ELEMENT_WISE_SQRT)
		case LBNN_LEAKY: { Build b; DML_ACTIVATION_LEAKY_RELU_OPERATOR_DESC o{}; const Tensor f{{1, 1, 1, U(static_cast<int64_t>(y.count))}, {}}; o.InputTensor = b.add(f); o.OutputTensor = b.add(f); o.Alpha = n.alpha; b.number(n.alpha); simple(DML_OPERATOR_ACTIVATION_LEAKY_RELU, o, b); return; }
		case LBNN_MEAN: case LBNN_NORM: { // over the last dimensions together
			Build b; DML_REDUCE_OPERATOR_DESC o{}; const UINT rows = whole(x, 0, x.rank - n.axis), wide = whole(x, x.rank - n.axis, x.rank); static const UINT axis = 3; o.Function = n.op == LBNN_MEAN ? DML_REDUCE_FUNCTION_AVERAGE : DML_REDUCE_FUNCTION_L2; o.InputTensor = b.add({{1, 1, rows, wide}, {}}); o.OutputTensor = b.add({{1, 1, rows, 1}, {}}); o.AxisCount = 1; o.Axes = &axis; b.number(o.Function); use(compile(b, DML_OPERATOR_REDUCE, &o), {X}, Y, static_cast<double>(x.count)); return; }
		case LBNN_TILE: { copy(spread(x, dims(y)), X, Y, count); return; }
		case LBNN_TRANSPOSE: { const Dims s = dims(x), st = packed(s), t = dims(y); const size_t more = s.size() - static_cast<size_t>(x.rank); Dims r(s.size(), 0); for (int i = 0; i < x.rank; i++) r[more + static_cast<size_t>(i)] = st[more + static_cast<size_t>(n.perm[i])]; copy({t, r}, X, Y, count); return; }
		case LBNN_SLICE: { const Dims s = dims(x), t = dims(y); const size_t more = s.size() - static_cast<size_t>(x.rank); Dims from(s.size(), 0); UINT64 off = 0; const Dims st = packed(s); for (int i = 0; i < x.rank; i++) { from[more + static_cast<size_t>(i)] = static_cast<UINT>(n.begin[i]); off += static_cast<UINT64>(n.begin[i]) * st[more + static_cast<size_t>(i)]; }
			if (((V(n.in[0]).shift + off) & 3) == 0) { UINT64 end = 1; for (size_t i = 0; i < t.size(); i++) end += static_cast<UINT64>(t[i] - 1) * st[i]; copy({t, st}, place(n.in[0], off, end), Y, count); return; }
			Build b; DML_SLICE1_OPERATOR_DESC o{}; const std::vector<INT> steps_(s.size(), 1); o.InputTensor = b.add({s, {}}); o.OutputTensor = b.add({t, {}}); o.DimensionCount = static_cast<UINT>(s.size()); o.InputWindowOffsets = from.data(); o.InputWindowSizes = t.data(); o.InputWindowStrides = steps_.data(); for (UINT v : from) b.number(v); simple(DML_OPERATOR_SLICE1, o, b); return; }
		case LBNN_CONCAT: { // each part to its place; places between those a value may begin at: together
			const size_t axis = dims(y).size() - static_cast<size_t>(y.rank) + static_cast<size_t>(n.axis); Build b; DML_JOIN_OPERATOR_DESC o{}; std::vector<DML_TENSOR_DESC> list; std::vector<Place> p; for (int i = 0; i < n.ins; i++) { list.push_back(*b.add({dims(V(n.in[i])), {}})); p.push_back(place(n.in[i])); }
			o.InputCount = static_cast<UINT>(list.size()); o.InputTensors = list.data(); o.OutputTensor = b.add({dims(y), {}}); o.Axis = static_cast<UINT>(axis); b.number(o.Axis); use(compile(b, DML_OPERATOR_JOIN, &o), p, Y, count); return; }
		case LBNN_PAD: { Build b; DML_PADDING_OPERATOR_DESC o{}; const UINT rows = whole(x, 0, x.rank - 1); const UINT before[4] = {0, 0, 0, static_cast<UINT>(n.pad[2])}, after[4] = {0, 0, 0, static_cast<UINT>(n.pad[3])}; o.InputTensor = b.add({{1, 1, rows, U(x.dim[x.rank - 1])}, {}}); o.OutputTensor = b.add({{1, 1, rows, U(y.dim[y.rank - 1])}, {}});
			o.PaddingMode = n.axis ? DML_PADDING_MODE_REFLECTION : DML_PADDING_MODE_CONSTANT; o.PaddingValue = n.axis ? 0 : n.alpha; o.DimensionCount = 4; o.StartPadding = before; o.EndPadding = after; b.number(o.PaddingMode); b.number(o.PaddingValue); b.number(n.pad[2]); b.number(n.pad[3]); simple(DML_OPERATOR_PADDING, o, b); return; }
		case LBNN_CONV: case LBNN_DECONV: {
			const bool back = n.op == LBNN_DECONV; const lbgpu_value& w = V(n.in[1]); const auto four = [](const lbgpu_value& v) { return v.rank == 4 ? Dims{U(v.dim[0]), U(v.dim[1]), U(v.dim[2]), U(v.dim[3])} : v.rank == 3 ? Dims{U(v.dim[0]), U(v.dim[1]), 1, U(v.dim[2])} : (Fail("a convolution of %d dimensions", v.rank), Dims{}); };
			Build b; DML_CONVOLUTION_OPERATOR_DESC o{}; const Dims ws = four(w), ys = four(y); std::vector<Place> p{X, place(n.in[1])}; o.InputTensor = b.add({four(x), {}}); o.FilterTensor = b.add({ws, {}}); if (n.ins > 2) { o.BiasTensor = b.add({{1, ys[1], 1, 1}, {}}); p.push_back(place(n.in[2])); } o.OutputTensor = b.add({ys, {}});
			const auto n1 = [](int v) { return static_cast<UINT>(v < 1 ? 1 : v); }; const UINT stride[2] = {back ? 1 : n1(n.stride[0]), n1(n.stride[1])}, wide[2] = {back ? 1 : n1(n.dilation[0]), n1(n.dilation[1])}, before[2] = {back ? 0 : static_cast<UINT>(n.pad[0]), static_cast<UINT>(n.pad[2])}, after[2] = {back ? 0 : static_cast<UINT>(n.pad[1]), static_cast<UINT>(n.pad[3])}, more[2] = {0, 0};
			o.Mode = DML_CONVOLUTION_MODE_CROSS_CORRELATION; o.Direction = back ? DML_CONVOLUTION_DIRECTION_BACKWARD : DML_CONVOLUTION_DIRECTION_FORWARD; o.DimensionCount = 2; o.Strides = stride; o.Dilations = wide; o.StartPadding = before; o.EndPadding = after; o.OutputPadding = more; o.GroupCount = n1(n.groups);
			for (const UINT* q : {stride, wide, before, after}) { b.number(q[0]); b.number(q[1]); } b.number(o.GroupCount); b.number(back); b.number(n.ins); use(compile(b, DML_OPERATOR_CONVOLUTION, &o), p, Y, count * ws[1] * ws[3], 3); return; }
		default: Fail("the operation %d", n.op);
		}
	}
	void copy(const Tensor& from, Place a, Place b, double cost) { Build k; DML_ELEMENT_WISE_IDENTITY_OPERATOR_DESC o{}; o.InputTensor = k.add(from); o.OutputTensor = k.add({from.size, {}}); use(compile(k, DML_OPERATOR_ELEMENT_WISE_IDENTITY, &o), {a}, b, cost); }

	// ---- commands
	Ref<ID3D12GraphicsCommandList> list() { Ref<ID3D12GraphicsCommandList> l; Good(d->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_COMPUTE, allocator.p, nullptr, __uuidof(ID3D12GraphicsCommandList), l.put()), "a list of commands"); return l; }
	void send(Ref<ID3D12GraphicsCommandList>& l) { Good(l->Close(), "the commands"); ID3D12CommandList* p = l.p; queue->ExecuteCommandLists(1, &p); wait(); }
	static void between(ID3D12GraphicsCommandList* l) { D3D12_RESOURCE_BARRIER b{}; b.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV; l->ResourceBarrier(1, &b); }
	static void change(ID3D12GraphicsCommandList* l, ID3D12Resource* r, D3D12_RESOURCE_STATES a, D3D12_RESOURCE_STATES b) { D3D12_RESOURCE_BARRIER x{}; x.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION; x.Transition = {r, D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES, a, b}; l->ResourceBarrier(1, &x); }
	void constants_up() { // through a window of 64 MB
		const UINT64 room = UINT64{64} << 20; Ref<ID3D12Resource> window = Buffer(d, room, D3D12_HEAP_TYPE_UPLOAD); BYTE* p; const D3D12_RANGE none{0, 0}; Good(window->Map(0, &none, reinterpret_cast<void**>(&p)), "upload"); UINT64 used = 0; Ref<ID3D12GraphicsCommandList> l = list(); Ref<ID3D12CommandAllocator> a;
		const auto flush = [&] { send(l); Good(allocator->Reset(), "the commands"); Good(l->Reset(allocator.p, nullptr), "the commands"); used = 0; };
		std::vector<char> read(static_cast<size_t>(m.values), 0); for (int i = 0; i < m.nodes; i++) if (m.node[i].op != LBNN_NOTHING && m.node[i].op != LBNN_VIEW) for (int k = 0; k < m.node[i].ins; k++) read[V(m.node[i].in[k]).root] = 1; for (int i = 0; i < m.outputs; i++) read[V(m.output[i]).root] = 1;
		for (int v = 0; v < m.values; v++) if (V(v).source == LBGPU_CONST && read[v]) for (UINT64 from = 0, size = V(v).count * 4; from < size;) { if (used + 256 > room) flush(); const UINT64 n = (std::min)(size - from, room - used); memcpy(p + used, reinterpret_cast<const BYTE*>(V(v).numbers) + from, n); l->CopyBufferRegion(constants.p, at[v] + from, window.p, used, n); from += n; used += (n + 15) & ~UINT64{15}; }
		send(l); Good(allocator->Reset(), "the commands");
	}
	void build() {
		D3D12_COMMAND_QUEUE_DESC q{}; q.Type = D3D12_COMMAND_LIST_TYPE_COMPUTE; Good(d->CreateCommandQueue(&q, __uuidof(ID3D12CommandQueue), queue.put()), "a queue"); Good(d->CreateFence(0, D3D12_FENCE_FLAG_NONE, __uuidof(ID3D12Fence), fence.put()), "a fence"); done = CreateEventW(nullptr, FALSE, FALSE, nullptr);
		Good(d->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_COMPUTE, __uuidof(ID3D12CommandAllocator), allocator.put()), "commands"); Good(ml->CreateCommandRecorder(__uuidof(IDMLCommandRecorder), recorder.put()), "commands");
		{ D3D12_ROOT_PARAMETER p[5]{}; for (int i = 0; i < 4; i++) { p[i].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV; p[i].Descriptor.ShaderRegister = static_cast<UINT>(i); } // (what is read lies in the same block as what is written)
		  p[4].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS; p[4].Constants.Num32BitValues = 8;
		  D3D12_ROOT_SIGNATURE_DESC r{}; r.NumParameters = 5; r.pParameters = p; static const auto make = reinterpret_cast<PFN_D3D12_SERIALIZE_ROOT_SIGNATURE>(GetProcAddress(GetModuleHandleW(L"d3d12.dll"), "D3D12SerializeRootSignature")); Ref<ID3DBlob> b, e; Good(make(&r, D3D_ROOT_SIGNATURE_VERSION_1, reinterpret_cast<ID3DBlob**>(b.put()), reinterpret_cast<ID3DBlob**>(e.put())), "the shaders' parameters"); Good(d->CreateRootSignature(0, b->GetBufferPointer(), b->GetBufferSize(), __uuidof(ID3D12RootSignature), root.put()), "the shaders' parameters"); }
		plan(); memory = Buffer(d, all, D3D12_HEAP_TYPE_DEFAULT); constants_up();
		for (int i = 0; i < m.nodes; i++) if (m.node[i].op != LBNN_NOTHING && m.node[i].op != LBNN_VIEW) node(m.node[i]);
		scratch_at = 0; Ref<ID3D12Resource> between_; if (scratch) { between_ = Buffer(d, scratch, D3D12_HEAP_TYPE_DEFAULT); for (Work& w : works) { for (Place& p : w.in) if (!p.buffer) p.buffer = between_.p; if (!w.out.buffer) w.out.buffer = between_.p; } more.push_back(between_); }
		// what the operations keep, what they need while they run
		UINT64 kept = 0, temp = 0; UINT handles = 0; std::vector<IDMLCompiledOperator*> ops; for (auto& c : compiled) { c.second->kept = kept; kept += (c.second->need.PersistentResourceSize + 255) & ~UINT64{255}; temp = (std::max)(temp, c.second->need.TemporaryResourceSize); ops.push_back(c.second->op.p); }
		Good(ml->CreateOperatorInitializer(static_cast<UINT>(ops.size()), ops.data(), __uuidof(IDMLOperatorInitializer), initializer.put()), "preparing"); const DML_BINDING_PROPERTIES first = initializer->GetBindingProperties(); temp = (std::max)(temp, first.TemporaryResourceSize); handles = first.RequiredDescriptorCount; for (const Work& w : works) if (w.op) handles += w.op->need.RequiredDescriptorCount;
		if (temp) temporary = Buffer(d, temp, D3D12_HEAP_TYPE_DEFAULT); if (kept) persistent = Buffer(d, kept, D3D12_HEAP_TYPE_DEFAULT); more_bytes = temp + kept;
		D3D12_DESCRIPTOR_HEAP_DESC h{}; h.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV; h.NumDescriptors = (std::max)(handles, 1u); h.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE; Good(d->CreateDescriptorHeap(&h, __uuidof(ID3D12DescriptorHeap), heap.put()), "a list of places"); step = d->GetDescriptorHandleIncrementSize(h.Type); UINT used = 0;
		const auto table = [&](IDMLDispatchable* what, UINT size) { DML_BINDING_TABLE_DESC t{}; t.Dispatchable = what; t.CPUDescriptorHandle = {heap->GetCPUDescriptorHandleForHeapStart().ptr + static_cast<SIZE_T>(used) * step}; t.GPUDescriptorHandle = {heap->GetGPUDescriptorHandleForHeapStart().ptr + static_cast<UINT64>(used) * step}; t.SizeInDescriptors = size; used += size; Ref<IDMLBindingTable> r; Good(ml->CreateBindingTable(&t, __uuidof(IDMLBindingTable), r.put()), "a table of places"); return r; };
		{ Ref<ID3D12GraphicsCommandList> l = list(); l->SetDescriptorHeaps(1, &heap.p); auto t = table(initializer.p, first.RequiredDescriptorCount); std::vector<DML_BUFFER_BINDING> to(ops.size()); std::vector<DML_BINDING_DESC> out(ops.size()); size_t i = 0; for (auto& c : compiled) { const UINT64 size = c.second->need.PersistentResourceSize; if (size) { to[i] = {persistent.p, c.second->kept, size}; out[i] = {DML_BINDING_TYPE_BUFFER, &to[i]}; } else out[i] = {DML_BINDING_TYPE_NONE, nullptr}; i++; }
		  t->BindOutputs(static_cast<UINT>(out.size()), out.data()); if (first.TemporaryResourceSize) { const DML_BUFFER_BINDING b{temporary.p, 0, first.TemporaryResourceSize}; const DML_BINDING_DESC x{DML_BINDING_TYPE_BUFFER, &b}; t->BindTemporaryResource(&x); } recorder->RecordDispatch(l.p, initializer.p, t.p); tables.push_back(t); send(l); lists.clear(); Good(allocator->Reset(), "the commands"); }
		// inputs and outputs
		UINT64 a = 0, b = 0; for (int i = 0; i < m.inputs; i++) { in_at.push_back(a); in_size.push_back(V(m.input[i]).count * 4); a += (in_size.back() + 255) & ~UINT64{255}; } for (int i = 0; i < m.outputs; i++) { out_at.push_back(b); out_size.push_back(V(m.output[i]).count * 4); b += (out_size.back() + 255) & ~UINT64{255}; } upload = Buffer(d, a, D3D12_HEAP_TYPE_UPLOAD); readback = Buffer(d, b, D3D12_HEAP_TYPE_READBACK);
		// The lists. Windows takes a card that is busy with one list for two seconds as hung, so each has only so much to do.
		Ref<ID3D12GraphicsCommandList> l = list(); l->SetDescriptorHeaps(1, &heap.p); double cost = 0; const auto next = [&] { Good(l->Close(), "the commands"); lists.push_back(l); l = list(); l->SetDescriptorHeaps(1, &heap.p); cost = 0; };
		for (int i = 0; i < m.inputs; i++) l->CopyBufferRegion(memory.p, at[V(m.input[i]).root], upload.p, in_at[static_cast<size_t>(i)], in_size[static_cast<size_t>(i)]); next();
		for (const Work& w : works) {
			if (w.op) {
				auto t = table(w.op->op.p, w.op->need.RequiredDescriptorCount); std::vector<DML_BUFFER_BINDING> in; for (const Place& p : w.in) in.push_back({p.buffer, p.offset, p.size}); std::vector<DML_BINDING_DESC> list_; for (const auto& p : in) list_.push_back({DML_BINDING_TYPE_BUFFER, &p}); if (w.slots > list_.size()) list_.resize(w.slots, {DML_BINDING_TYPE_NONE, nullptr});
				t->BindInputs(static_cast<UINT>(list_.size()), list_.data()); const DML_BUFFER_BINDING o{w.out.buffer, w.out.offset, w.out.size}; const DML_BINDING_DESC od{DML_BINDING_TYPE_BUFFER, &o}; t->BindOutputs(1, &od);
				if (const UINT64 s = w.op->need.TemporaryResourceSize) { const DML_BUFFER_BINDING x{temporary.p, 0, s}; const DML_BINDING_DESC y{DML_BINDING_TYPE_BUFFER, &x}; t->BindTemporaryResource(&y); } if (const UINT64 s = w.op->need.PersistentResourceSize) { const DML_BUFFER_BINDING x{persistent.p, w.op->kept, s}; const DML_BINDING_DESC y{DML_BINDING_TYPE_BUFFER, &x}; t->BindPersistentResource(&y); }
				recorder->RecordDispatch(l.p, w.op->op.p, t.p); tables.push_back(t);
			} else {
				l->SetComputeRootSignature(root.p); l->SetPipelineState(w.pipe); for (UINT i = 0; i < 3; i++) { const Place& p = w.in[(std::min)(static_cast<size_t>(i), w.in.size() - 1)]; l->SetComputeRootUnorderedAccessView(i + 1, p.buffer->GetGPUVirtualAddress() + p.offset); } l->SetComputeRootUnorderedAccessView(0, w.out.buffer->GetGPUVirtualAddress() + w.out.offset); l->SetComputeRoot32BitConstants(4, 8, w.number, 0); l->Dispatch(w.groups, 1, 1);
			}
			between(l.p); if ((cost += w.cost) > 3e10) next();
		}
		next(); change(l.p, memory.p, D3D12_RESOURCE_STATE_COMMON, D3D12_RESOURCE_STATE_COPY_SOURCE); for (int i = 0; i < m.outputs; i++) { const Place p = place(m.output[i]); l->CopyBufferRegion(readback.p, out_at[static_cast<size_t>(i)], p.buffer, p.offset, p.size); } change(l.p, memory.p, D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_COMMON); Good(l->Close(), "the commands"); lists.push_back(l);
	}
	std::vector<Ref<ID3D12Resource>> more; public: UINT64 more_bytes = 0;
};
} // namespace lbgpu
