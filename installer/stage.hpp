// Where the window's picture is shown: with a transparency of its own, so that the round corners are drawn here, smooth on every Windows, and nothing of
// the system's own window (its white frame showed at the corners) lies under them. A soft shadow is part of the picture, in a rim around it.
#pragma once
#include "seven.hpp"
#include <windows.h>
#include <d2d1_1.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dxgi1_3.h>
#include <algorithm>
#include <cmath>
#include <vector>
namespace stage {
template <class T> using Ref = seven::Ref<T>;
constexpr float Rim = 30, Radius = 9;
struct Stage {
	Ref<ID3D11Device> d3d; Ref<ID2D1DeviceContext> dc; Ref<IDXGISwapChain1> chain; Ref<IDCompositionDevice> comp; Ref<IDCompositionTarget> target; Ref<IDCompositionVisual> visual;
	Ref<ID2D1Bitmap1> back, sheet, shadow; Ref<ID2D1BitmapBrush> paper; UINT w = 0, h = 0, m = 0; float scale = 1;
	// inner: the size of the picture in pixels; the window is larger by the rim on each side.
	bool open(ID2D1Factory1* f, HWND window, UINT innerW, UINT innerH, float s) {
		w = innerW; h = innerH; scale = s; m = rim(s); HRESULT r = E_FAIL;
		for (D3D_DRIVER_TYPE kind : {D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP}) if ((r = D3D11CreateDevice(nullptr, kind, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &d3d.p, nullptr, nullptr)) == S_OK) break;
		Ref<IDXGIDevice1> dxgi; Ref<IDXGIAdapter> adapter; Ref<IDXGIFactory2> factory; Ref<ID2D1Device> device;
		if (r != S_OK || d3d->QueryInterface(IID_PPV_ARGS(&dxgi.p)) != S_OK || dxgi->GetAdapter(&adapter.p) != S_OK || adapter->GetParent(IID_PPV_ARGS(&factory.p)) != S_OK) return false;
		DXGI_SWAP_CHAIN_DESC1 d{w + 2 * m, h + 2 * m, DXGI_FORMAT_B8G8R8A8_UNORM, FALSE, {1, 0}, DXGI_USAGE_RENDER_TARGET_OUTPUT, 2, DXGI_SCALING_STRETCH, DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, DXGI_ALPHA_MODE_PREMULTIPLIED, 0};
		if (factory->CreateSwapChainForComposition(d3d.p, &d, nullptr, &chain.p) != S_OK || f->CreateDevice(dxgi.p, &device.p) != S_OK || device->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &dc.p) != S_OK) return false;
		Ref<IDXGISurface> surface; const auto form = D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED); const float dpi = 96 * s;
		if (chain->GetBuffer(0, IID_PPV_ARGS(&surface.p)) != S_OK || dc->CreateBitmapFromDxgiSurface(surface.p, D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW, form, 96, 96), &back.p) != S_OK) return false;
		if (dc->CreateBitmap(D2D1::SizeU(w, h), nullptr, 0, D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET, form, 96, 96), &sheet.p) != S_OK) return false;
		if (dc->CreateBitmapBrush(sheet.p, D2D1::BitmapBrushProperties(D2D1_EXTEND_MODE_CLAMP, D2D1_EXTEND_MODE_CLAMP, D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR), &paper.p) != S_OK || !shade(form)) return false;
		dc->SetDpi(dpi, dpi);
		return DCompositionCreateDevice(dxgi.p, IID_PPV_ARGS(&comp.p)) == S_OK && comp->CreateTargetForHwnd(window, TRUE, &target.p) == S_OK && comp->CreateVisual(&visual.p) == S_OK && visual->SetContent(chain.p) == S_OK && target->SetRoot(visual.p) == S_OK && comp->Commit() == S_OK;
	}
	static UINT rim(float s) { return UINT(Rim * s + .5f); }
	bool shade(D2D1_PIXEL_FORMAT form) { // the shadow: wide and faint, a little below the window
		const UINT aw = w + 2 * m, ah = h + 2 * m; std::vector<UINT32> px(size_t(aw) * ah); const double hw = w / 2.0, hh = h / 2.0, round = Radius * scale, drop = 7 * scale, reach = m - drop;
		auto away = [&](double x, double y, double r) { const double dx = std::max(std::abs(x) - hw + r, 0.0), dy = std::max(std::abs(y) - hh + r, 0.0); return std::sqrt(dx * dx + dy * dy) - r; };
		for (UINT y = 0; y < ah; y++) for (UINT x = 0; x < aw; x++) { const double t = std::clamp(1 - std::max(away(x + .5 - aw / 2.0, y + .5 - ah / 2.0 - drop, round * 2), 0.0) / reach, 0.0, 1.0); px[size_t(y) * aw + x] = UINT32(.34 * t * t * t * 255 + .5) << 24; }
		return dc->CreateBitmap(D2D1::SizeU(aw, ah), px.data(), aw * 4, D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE, form, 96, 96), &shadow.p) == S_OK;
	}
	template <class Draw> bool paint(Draw draw) {
		dc->SetTarget(sheet.p); dc->SetDpi(96 * scale, 96 * scale); dc->BeginDraw(); draw(); if (dc->EndDraw() != S_OK) return false;
		dc->SetTarget(back.p); dc->SetDpi(96, 96); dc->BeginDraw(); dc->Clear(D2D1::ColorF(0, 0)); dc->DrawBitmap(shadow.p, D2D1::RectF(0, 0, float(w + 2 * m), float(h + 2 * m)), 1, D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR);
		paper->SetTransform(D2D1::Matrix3x2F::Translation(float(m), float(m))); dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(float(m), float(m), float(m + w), float(m + h)), Radius * scale, Radius * scale), paper.p);
		if (dc->EndDraw() != S_OK) return false; const HRESULT r = chain->Present(1, 0); return r == S_OK || r == DXGI_STATUS_OCCLUDED;
	}
	// What was shown last, 0xAARRGGBB with the colours multiplied by the alpha (test aid).
	bool read(std::vector<UINT32>& px, UINT& aw, UINT& ah) {
		aw = w + 2 * m; ah = h + 2 * m; Ref<ID2D1Bitmap1> copy; D2D1_MAPPED_RECT at{};
		if (dc->CreateBitmap(D2D1::SizeU(aw, ah), nullptr, 0, D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_CPU_READ | D2D1_BITMAP_OPTIONS_CANNOT_DRAW, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96), &copy.p) != S_OK) return false;
		Ref<IDXGISurface> front; Ref<ID2D1Bitmap1> shown; if (chain->GetBuffer(1, IID_PPV_ARGS(&front.p)) != S_OK || dc->CreateBitmapFromDxgiSurface(front.p, D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_CANNOT_DRAW, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96), &shown.p) != S_OK) return false;
		if (copy->CopyFromBitmap(nullptr, shown.p, nullptr) != S_OK || copy->Map(D2D1_MAP_OPTIONS_READ, &at) != S_OK) return false;
		px.resize(size_t(aw) * ah); for (UINT y = 0; y < ah; y++) memcpy(px.data() + size_t(y) * aw, at.bits + size_t(y) * at.pitch, aw * 4); copy->Unmap(); return true;
	}
};
}
