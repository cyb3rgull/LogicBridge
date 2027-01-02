// The window of the setup: one picture, drawn with Direct2D. A sunset over the sea, the waveform is the shore; the gull flies along the playhead while
// the setup works, and the sun rises with it. All words come from text.hpp (ten languages, the first one is that of Windows).
#pragma once
#include "install.hpp"
#include "text.hpp"
#include "resource.h"
#include "stage.hpp"
#include <d2d1_1.h>
#include <dwmapi.h>
#include <dwrite_3.h>
#include <wincodec.h>
#include <windowsx.h>
#include <shellapi.h>
#include <cmath>
#include <memory>
namespace ui {
using std::wstring; using D2D1::ColorF; using D2D1::Point2F; using D2D1::RectF; using D2D1::RoundedRect;
template <class T> using Ref = seven::Ref<T>;
enum class Step { Drop, Look, Ready, Run, Done, Wrong, Ask, Leave, Gone }; // (the last three: taking the program away)
enum Id { None, Close, PickFile, PickFolder, Install, Language, Place, Desktop, Projects, Cancel, Open, Again, Remove, Keep, Choice0 /* and nine more */ };
constexpr float W = 1080, H = 680, Shore = 470;
inline D2D1_COLOR_F rgb(UINT32 c, float a = 1) { return ColorF(c, a); }
inline D2D1_COLOR_F mix(D2D1_COLOR_F a, D2D1_COLOR_F b, float t) { return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t}; }

struct State { // what is shown; the drawing needs nothing else
	Step step = Step::Drop; bool over = false, carried = false; int language = 0; wstring source, version, place, fault, faultText; UINT64 need = 0, space = 0; bool desktop = true, projects = true, list = false, keep = false; double share = 0; int phase = 0; float t = 0;
	Id hover = None, down = None, focus = None; bool keys = false;
};
struct Button { Id id; D2D1_RECT_F at; };

struct Painter {
	Ref<IDWriteFactory3> write; Ref<IWICImagingFactory> images; Ref<ID2D1RenderTarget> rt; Ref<ID2D1SolidColorBrush> brush; std::map<int, std::vector<Ref<ID2D1Bitmap>>> pictures; wstring family; std::vector<Button> buttons; const State* s = nullptr; std::array<float, 108> shape;
	float sunY = 470, gullX = 600, gullY = 176, gullW = 400, amp = .3f, warm = 0, white = 0, head = 0, words = 1; bool still = false; Step seen = Step::Drop;
	Painter() {
		(void)DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory3), (IUnknown**)&write.p); (void)CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&images.p));
		for (int i = 0; i < 108; i++) { const float a = std::abs(std::sin(i * .21f) * std::sin(i * .057f + .6f)), b = std::abs(std::sin(i * 1.7f + std::sin(i * .9f) * 2)); shape[i] = .14f + .62f * a + .24f * b * (.35f + a); }
		family = L"Segoe UI"; Ref<IDWriteFontCollection> all; if (write && write->GetSystemFontCollection(&all.p) == S_OK) for (const wchar_t* n : {L"Segoe UI Variable Display"}) { UINT32 i; BOOL there = FALSE; all->FindFamilyName(n, &i, &there); if (there) family = n; }
	}
	void target(ID2D1RenderTarget* t) { rt = Ref<ID2D1RenderTarget>(t); brush = {}; pictures.clear(); if (t) { t->AddRef(); t->CreateSolidColorBrush(rgb(0xffffff), &brush.p); t->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE); } }
	ID2D1SolidColorBrush* ink(D2D1_COLOR_F c) { brush->SetColor(c); return brush.p; }
	// A picture in halves of its size, so that it stays smooth when it is drawn small.
	ID2D1Bitmap* picture(int id, float pixels) {
		auto& row = pictures[id];
		if (row.empty()) {
			HRSRC r = FindResourceW(nullptr, MAKEINTRESOURCEW(id), RT_RCDATA); if (!r) return nullptr; Ref<IWICStream> in; images->CreateStream(&in.p); in->InitializeFromMemory((BYTE*)LockResource(LoadResource(nullptr, r)), SizeofResource(nullptr, r));
			Ref<IWICBitmapDecoder> d; if (images->CreateDecoderFromStream(in.p, nullptr, WICDecodeMetadataCacheOnLoad, &d.p) != S_OK) return nullptr; Ref<IWICBitmapFrameDecode> f; d->GetFrame(0, &f.p); Ref<IWICFormatConverter> c; images->CreateFormatConverter(&c.p); c->Initialize(f.p, GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom);
			UINT w, h; c->GetSize(&w, &h); for (; w > 60 && h > 8; w /= 2, h /= 2) { Ref<IWICBitmapScaler> k; images->CreateBitmapScaler(&k.p); k->Initialize(c.p, w, h, WICBitmapInterpolationModeFant); Ref<ID2D1Bitmap> b; if (rt->CreateBitmapFromWicBitmap(k.p, nullptr, &b.p) != S_OK) break; row.push_back(b); }
		}
		ID2D1Bitmap* best = nullptr; for (auto& b : row) if (!best || b->GetPixelSize().width >= pixels) best = b.p; return best;
	}
	void image(int id, float x, float y, float w, float a = 1) { float dx, dy; rt->GetDpi(&dx, &dy); if (auto* b = picture(id, w * dx / 96)) { const auto z = b->GetPixelSize(); rt->DrawBitmap(b, RectF(x, y, x + w, y + w * z.height / z.width), a, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR); } }
	Ref<IDWriteTextLayout> layout(const wstring& t, float size, float width, int weight, float line = 0) {
		Ref<IDWriteTextFormat> f; write->CreateTextFormat(family.c_str(), nullptr, DWRITE_FONT_WEIGHT(weight), DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, kLanguages[s->language].locale, &f.p); Ref<IDWriteTextLayout> l; write->CreateTextLayout(t.data(), UINT32(t.size()), f.p, width, 4000, &l.p);
		if (line) l->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, size * line, size * (line - .32f)); return l;
	}
	static float height(const Ref<IDWriteTextLayout>& l) { DWRITE_TEXT_METRICS m{}; l->GetMetrics(&m); return m.height; }
	static float width(const Ref<IDWriteTextLayout>& l) { DWRITE_TEXT_METRICS m{}; l->GetMetrics(&m); return m.widthIncludingTrailingWhitespace; }
	float text(const wstring& t, float x, float y, float w, float size, int weight, D2D1_COLOR_F c, float line = 0) { auto l = layout(t, size, w, weight, line); c.a *= words; rt->DrawTextLayout(Point2F(x, y), l.p, ink(c), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT); return height(l); }
	// (lines of about the same length: no single word at the end)
	// Big words: smaller where a language needs more room, never more than `lines`.
	float title(const wstring& t, float x, float y, float w, float size, int lines) { for (;; size -= 2) { auto l = layout(t, size, w, 600, 1.12f); DWRITE_TEXT_METRICS m{}; l->GetMetrics(&m); float widest = 0; l->DetermineMinWidth(&widest); if ((m.lineCount > UINT32(lines) || widest > w) && size >= 26) continue;
		float narrow = w; for (float n = w - 12; n > std::max(widest, w * .45f); n -= 12) { l->SetMaxWidth(n); DWRITE_TEXT_METRICS k{}; l->GetMetrics(&k); if (k.lineCount > m.lineCount) break; narrow = n; } return text(t, x, y, narrow, size, 600, rgb(0xffffff), 1.12f); } }
	void ring(D2D1_RECT_F r, float radius, Id id) { if (s->keys && s->focus == id) rt->DrawRoundedRectangle(RoundedRect(RectF(r.left - 4, r.top - 4, r.right + 4, r.bottom + 4), radius + 4, radius + 4), ink(rgb(0xffbd8f)), 3); }
	enum Look { White, Peach, Line, Dark };
	D2D1_RECT_F button(Id id, const wstring& t, float x, float y, float h, float pad, float size, Look look, bool fromRight = false) {
		auto l = layout(t, size, 600, look == Line || look == Dark ? 400 : 600); const float w = width(l) + 2 * pad; if (fromRight) x -= w; const auto r = RectF(x, y, x + w, y + h); buttons.push_back({id, r}); const bool hot = s->hover == id, down = s->down == id && hot; const float a = words;
		if (look == White || look == Peach) rt->FillRoundedRectangle(RoundedRect(r, h / 2, h / 2), ink(mix(rgb(look == White ? 0xffffff : 0xffbd8f, a), rgb(look == White ? 0xffd9bf : 0xffd2b0, a), down ? 1.f : hot ? .6f : 0.f)));
		else { if (look == Dark || hot) rt->FillRoundedRectangle(RoundedRect(r, h / 2, h / 2), ink(rgb(down ? 0x1b727b : hot ? 0x0d4b55 : 0x05222a, a))); rt->DrawRoundedRectangle(RoundedRect(r, h / 2, h / 2), ink(rgb(0x5c8f94, a)), 1); }
		rt->DrawTextLayout(Point2F(x + pad, y + (h - height(l)) / 2), l.p, ink(rgb(look == White || look == Peach ? 0x062b34 : 0xffffff, a))); ring(r, h / 2, id); return r;
	}
	void check(Id id, float x, float y, bool on) { // 22 x 22
		const auto r = RoundedRect(RectF(x, y, x + 22, y + 22), 5, 5); const bool hot = s->hover == id; if (on) { rt->FillRoundedRectangle(r, ink(rgb(hot ? 0xffd2b0 : 0xffbd8f, words))); auto* b = ink(rgb(0x062b34, words)); rt->DrawLine(Point2F(x + 5.5f, y + 11.5f), Point2F(x + 9.5f, y + 15.5f), b, 2.2f); rt->DrawLine(Point2F(x + 9.2f, y + 15.5f), Point2F(x + 16.5f, y + 7), b, 2.2f); }
		else rt->DrawRoundedRectangle(r, ink(rgb(hot ? 0xffffff : 0x8fb9bc, words)), 1.5f); }
	void row(float y, bool line) { if (line) rt->DrawLine(Point2F(586, y), Point2F(998, y), ink(rgb(0x1c474f, words)), 1); }

	void move(float dt) { // everything glides to its place
		const bool run = s->step == Step::Run || s->step == Step::Leave, done = s->step == Step::Done || s->step == Step::Ask, ready = s->step == Step::Ready; const float p = float(s->share), wave = still ? 0 : s->t;
		const float k = still ? 1 : 1 - std::exp(-dt * 7), soft = still ? 1 : 1 - std::exp(-dt * 4); auto to = [](float& v, float goal, float k) { v += (goal - v) * k; };
		to(head, run ? p * W : done ? W : 0, k); to(sunY, s->step == Step::Gone ? 620.f : done ? 372 : run ? 570 - 240 * p : s->over ? 440.f : ready ? 610 : 470, soft); to(amp, s->step == Step::Ask ? .3f : done ? .6f : run ? 1 : s->over ? .85f : ready ? .42f : .3f, k); to(warm, s->over ? 1.f : 0.f, k); to(white, done ? 1.f : 0.f, soft);
		to(gullX, run ? std::clamp(head - 95, 24.f, 866.f) : ready ? 356.f : 600.f, k); to(gullY, run ? 262 + 6 * std::sin(wave * 1.6f) : ready ? 338.f : done ? 104.f : s->over ? 210.f : 176 + 7 * std::sin(wave * 1.1f), k); to(gullW, run ? 190.f : ready ? 150.f : 400.f, k);
		if (seen != s->step) { seen = s->step; words = still ? 1.f : 0.f; } words = std::min(1.f, words + dt * 4);
	}
	void settle() { const bool was = still; still = true; move(1); still = was; }
	void draw(const State& state, float dt) {
		s = &state; buttons.clear(); move(dt); const Words& t = *kLanguages[s->language].words; const bool leave = s->step == Step::Leave, run = s->step == Step::Run || leave; const float time = still ? 0 : s->t;
		// the sky, the sun, the sea
		{ D2D1_GRADIENT_STOP g[] = {{0, rgb(0x062b34)}, {1, rgb(0x1b727b)}}; Ref<ID2D1GradientStopCollection> c; rt->CreateGradientStopCollection(g, 2, &c.p); Ref<ID2D1LinearGradientBrush> sky; rt->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties(Point2F(0, 0), Point2F(0, Shore)), c.p, &sky.p); rt->FillRectangle(RectF(0, 0, W, Shore), sky.p); }
		rt->PushAxisAlignedClip(RectF(0, 0, W, Shore), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); rt->FillEllipse(D2D1::Ellipse(Point2F(800, sunY), 130, 130), ink(rgb(0xffbd8f))); rt->PopAxisAlignedClip(); rt->FillRectangle(RectF(0, Shore, W, H), ink(rgb(0x05222a)));
		for (int i = 0; i < 108; i++) {
			const float x = i * 10 + 3.f, wave = 1 + .16f * std::sin(time * 2.2f + i * .35f), near_ = run ? std::max(0.f, 1 - std::abs(x - head) / 70) * .35f : 0, passed = run ? std::clamp((head - x) / 6, 0.f, 1.f) : white;
			const float a = run ? .3f + (amp - .3f) * passed : amp, up = std::max(3.f, a * shape[i] * wave * (1 + near_) * 118); rt->FillRoundedRectangle(RoundedRect(RectF(x, Shore - up, x + 5, Shore + up * .72f), 2.5f, 2.5f), ink(mix(mix(rgb(0x6fb3b5), rgb(0xffd9bf), warm), rgb(0xffffff), passed)));
		}
		if (run) rt->FillRectangle(RectF(head, 338, head + 2, 598), ink(rgb(0xffffff)));
		image(IDR_GULL, gullX, gullY, gullW); if (!run) image(IDR_LOGO, W - 172, H - 28 - 51.3f, 132, words);
		// the title bar
		{ const float w = words; words = 1; text(s->step >= Step::Ask ? L"Logic Pro" : L"LogicBridge", 24, 13, 300, 15, 600, rgb(0xffffff)); words = w; const auto r = RectF(W - 48, 0, W, 48); buttons.push_back({Close, r}); if (s->hover == Close) rt->FillRectangle(r, ink(rgb(s->down == Close ? 0x9b1a10 : 0xc42b1c))); auto* b = ink(rgb(0xffffff)); rt->DrawLine(Point2F(W - 29, 19), Point2F(W - 19, 29), b, 1.4f); rt->DrawLine(Point2F(W - 19, 19), Point2F(W - 29, 29), b, 1.4f); ring(RectF(W - 42, 6, W - 6, 42), 4, Close); }
		const auto pale = rgb(0xd9eceb), full = rgb(0xffffff); const float x = 56;
		if (s->step == Step::Drop) {
			float y = 108; y += title(s->over ? t.over : t.drop, x, y, 480, 50, 3) + 20; if (!s->over) { y += text(t.dropText, x, y, 460, 19, 400, pale, 1.45f) + 22; const auto r = button(PickFile, t.pickFile, x, y, 48, 24, 17, White); button(PickFolder, t.pickFolder, r.right + 12, y, 48, 22, 17, Line); }
		} else if (s->step == Step::Look) { title(t.look, x, 108, 480, 50, 3); }
		else if (s->step == Step::Wrong) { float y = 108; y += title(s->fault, x, y, 500, 44, 3) + 20; y += text(s->faultText, x, y, 480, 19, 400, pale, 1.45f) + 22; button(Again, t.again, x, y, 48, 24, 17, White); }
		else if (s->step == Step::Ready) {
			float y = 96; y += title(filled(t.found, s->version), x, y, 440, 44, 3) + 16; y += text(s->carried ? wstring(t.carried) : filled(t.foundText, s->source), x, y, 430, 18, 400, pale, 1.45f) + 20; button(Install, t.install, x, y, 52, 34, 18, Peach);
			const float top = 96; rt->FillRoundedRectangle(RoundedRect(RectF(560, top, 1024, top + 334), 12, 12), ink(rgb(0x05222a, words))); y = top + 10; auto label = [&](const wstring& l, float mid, float w = 270) { auto o = layout(l, 16, w, 400); rt->DrawTextLayout(Point2F(586, mid - height(o) / 2), o.p, ink(rgb(0xffffff, words))); };
			auto right = [&](const wstring& l, float mid, float edge) { auto o = layout(l, 16, 400, 400); rt->DrawTextLayout(Point2F(edge - width(o), mid - height(o) / 2), o.p, ink(rgb(0xffffff, words))); };
			label(t.language, y + 31); { const auto r = RectF(818, y + 9, 998, y + 53); buttons.push_back({Language, r}); rt->FillRoundedRectangle(RoundedRect(r, 8, 8), ink(rgb(s->hover == Language ? 0x146069 : 0x0d4b55, words))); rt->DrawRoundedRectangle(RoundedRect(r, 8, 8), ink(rgb(0x5c8f94, words)), 1); auto o = layout(kLanguages[s->language].name, 16, 140, 400); rt->DrawTextLayout(Point2F(832, y + 31 - height(o) / 2), o.p, ink(rgb(0xffffff, words))); auto* b = ink(rgb(0xffffff, words)); rt->DrawLine(Point2F(974, y + 28), Point2F(979, y + 33), b, 1.5f); rt->DrawLine(Point2F(979, y + 33), Point2F(984, y + 28), b, 1.5f); ring(r, 8, Language); }
			y += 62; row(y, true); { const auto r = button(Place, t.change, 998, y + 14, 44, 16, 16, Line, true); auto a = layout(t.place, 16, 280, 400), b = layout(s->place, 15, r.left - 600, 400); b->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP); DWRITE_TRIMMING cut{DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0}; Ref<IDWriteInlineObject> dots; write->CreateEllipsisTrimmingSign(b.p, &dots.p); b->SetTrimming(&cut, dots.p); rt->DrawTextLayout(Point2F(586, y + 14), a.p, ink(rgb(0xffffff, words))); rt->DrawTextLayout(Point2F(586, y + 37), b.p, ink(rgb(0xb5d3d3, words))); }
			y += 72; row(y, true); label(t.space, y + 28); { const bool tight = s->space && s->space < s->need; wchar_t n[64]; swprintf_s(n, L"%.1f GB", s->need / 1e9); wstring v = n; if (kLanguages[s->language].comma) std::replace(v.begin(), v.end(), L'.', L','); right(v, y + 28, 998); if (tight) rt->FillEllipse(D2D1::Ellipse(Point2F(900, y + 28), 5, 5), ink(rgb(0xff6b57, words))); }
			for (auto [id, words_, on] : {std::tuple<Id, const wchar_t*, bool>{Desktop, t.desktop, s->desktop}, {Projects, t.projects, s->projects}}) { y += id == Desktop ? 56 : 62; row(y, true); label(words_, y + 31, 350); check(id, 976, y + 20, on); const auto r = RectF(576, y + 4, 1008, y + 58); buttons.push_back({id, r}); ring(RectF(976, y + 20, 998, y + 42), 5, id); }
			if (s->list) { const float h = 38, lx = 780, ly = 164; const auto r = RectF(lx, ly, 1024, ly + 12 + 10 * h); rt->FillRoundedRectangle(RoundedRect(RectF(r.left - 1, r.top - 1, r.right + 1, r.bottom + 1), 11, 11), ink(rgb(0x5c8f94))); rt->FillRoundedRectangle(RoundedRect(r, 10, 10), ink(rgb(0x0a3b44))); buttons.clear();
				for (int i = 0; i < 10; i++) { const auto line = RectF(lx + 6, ly + 6 + i * h, 1018, ly + 6 + (i + 1) * h); const Id id = Id(Choice0 + i); buttons.push_back({id, line}); if (s->hover == id || (s->keys && s->focus == id)) rt->FillRoundedRectangle(RoundedRect(line, 6, 6), ink(rgb(0x1b727b))); auto o = layout(kLanguages[i].name, 16, 200, i == s->language ? 600 : 400); rt->DrawTextLayout(Point2F(lx + 20, line.top + (h - height(o)) / 2), o.p, ink(rgb(i == s->language ? 0xffbd8f : 0xffffff))); } }
		} else if (run) {
			float y = 84; text(std::to_wstring(int(s->share * 100 + 1e-6)) + kLanguages[s->language].percent, x - 4, y - 14, 700, 88, 500, full); y += 96; const wchar_t* a[] = {t.copy, t.compare, t.windows, t.last}; const wchar_t* b[] = {t.copyMore, t.compareMore, t.windowsMore, t.lastMore}; if (leave) { y += text(t.removing, x, y, 700, 21, 400, full) + 4; text(t.removingMore, x, y, 700, 16, 400, pale); return; } const int i = std::clamp(s->phase, 0, 3);
			y += text(a[i], x, y, 700, 21, 400, full) + 4; text(i ? wstring(b[i]) : filled(b[0], s->source), x, y, 700, 16, 400, pale); button(Cancel, t.cancel, W - 32, H - 72, 44, 20, 16, Dark, true);
		} else if (s->step == Step::Done) { float y = 108; y += title(t.done, x, y, 480, 50, 3) + 20; y += text(s->desktop ? t.doneDesktop : t.doneMenu, x, y, 470, 19, 400, pale, 1.45f) + 22; button(Open, t.open, x, y, 52, 30, 18, White); }
		else if (s->step == Step::Ask) { float y = 96; y += title(t.remove, x, y, 500, 50, 3) + 20; y += text(t.removeMore, x, y, 480, 19, 400, pale, 1.45f) + 14; { auto o = layout(t.keep, 17, 420, 400); const float h = std::max(44.f, height(o)); check(Keep, x, y + h / 2 - 11, s->keep); rt->DrawTextLayout(Point2F(x + 34, y + (h - height(o)) / 2), o.p, ink(rgb(0xffffff, words))); buttons.push_back({Keep, RectF(x - 6, y, x + 44 + width(o), y + h)}); ring(RectF(x, y + h / 2 - 11, x + 22, y + h / 2 + 11), 5, Keep); y += h + 14; } const auto r = button(Remove, t.removeYes, x, y, 52, 30, 18, Peach); button(Cancel, t.cancel, r.right + 12, y, 52, 26, 17, Line); }
		else if (s->step == Step::Gone) { float y = 108; y += title(t.removed, x, y, 500, 50, 3) + 20; text(t.removedMore, x, y, 470, 19, 400, pale, 1.45f); }
	}
	Id at(float x, float y) const { for (size_t i = buttons.size(); i-- > 0;) { const auto& r = buttons[i].at; if (x >= r.left && x < r.right && y >= r.top && y < r.bottom) return buttons[i].id; } return None; }
};
// Pictures of all steps in a folder, without a window (tests).
inline bool pictures(const wstring& dir, int language, float scale) {
	Painter p; Ref<ID2D1Factory> f; if (D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &f.p) != S_OK) return false; const Words& t = *kLanguages[language].words;
	struct Shot { const wchar_t* name; State s; }; State d; d.language = language; d.source = L"Logic Pro.dmg"; d.version = L"13.0.1"; d.place = L"C:\\Users\\Name\\AppData\\Local\\Programs\\Logic Pro"; d.need = 4700000000; d.space = 1ull << 40; d.t = 1; std::vector<Shot> all{{L"9-ask", d}, {L"10-leave", d}, {L"11-gone", d}, {L"1-drop", d}, {L"2-over", d}, {L"3-ready", d}, {L"4-list", d}, {L"5-run", d}, {L"6-done", d}, {L"7-wrong", d}, {L"8-damaged", d}};
	all[0].s.step = Step::Ask; all[1].s.step = Step::Leave; all[1].s.share = .4; all[2].s.step = Step::Gone; const std::vector<Shot> going(all.begin(), all.begin() + 3); all.erase(all.begin(), all.begin() + 3); all[1].s.over = true; all[2].s.step = all[3].s.step = Step::Ready; all[3].s.list = true; all[4].s.step = Step::Run; all[4].s.share = .58; all[5].s.step = Step::Done; all[6].s.step = all[7].s.step = Step::Wrong; all[6].s.fault = t.notLogic; all[6].s.faultText = filled(t.notLogicMore, L"Urlaub 2025"); all[7].s.fault = t.damaged; all[7].s.faultText = t.damagedMore;
	all.insert(all.end(), going.begin(), going.end()); all.push_back({L"12-carried", d}); all.back().s.step = Step::Ready; all.back().s.carried = true;
	for (auto& shot : all) {
		Ref<IWICBitmap> b; const UINT w = UINT(W * scale), h = UINT(H * scale); p.images->CreateBitmap(w, h, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnLoad, &b.p); ID2D1RenderTarget* rt = nullptr; if (f->CreateWicBitmapRenderTarget(b.p, D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT, D2D1::PixelFormat(), 96 * scale, 96 * scale), &rt) != S_OK) return false;
		p.target(rt); rt->Release(); p.s = &shot.s; p.settle(); p.words = 1; p.seen = shot.s.step; rt->BeginDraw(); p.draw(shot.s, 0); if (rt->EndDraw() != S_OK) return false; p.target(nullptr);
		Ref<IWICStream> o; p.images->CreateStream(&o.p); if (o->InitializeFromFilename((dir + L"\\" + kLanguages[language].locale + L"-" + shot.name + L".png").c_str(), GENERIC_WRITE) != S_OK) return false; Ref<IWICBitmapEncoder> e; p.images->CreateEncoder(GUID_ContainerFormatPng, nullptr, &e.p); e->Initialize(o.p, WICBitmapEncoderNoCache); Ref<IWICBitmapFrameEncode> fr; e->CreateNewFrame(&fr.p, nullptr); fr->Initialize(nullptr); fr->SetSize(w, h); GUID px = GUID_WICPixelFormat32bppBGRA; fr->SetPixelFormat(&px); fr->WriteSource(b.p, nullptr); fr->Commit(); e->Commit();
	}
	return true;
}

// ---------------------------------------------------------------- the window
struct Window : seven::Counted<IDropTarget> {
	HWND h = nullptr; State s; Painter p; Ref<ID2D1Factory1> d2d; std::unique_ptr<stage::Stage> rt; float scale = 1; engine::Choice choice = engine::standard(); std::unique_ptr<engine::Source> source; engine::Bundle windows{}; engine::Progress progress; std::thread worker; bool closing = false, update = false /* started by the manager: installs at once, over the program that is there */; wstring leaving; /* the folder to take away */ UINT64 mine = 0; Ref<ITaskbarList3> bar;
	static constexpr UINT kFound = WM_APP + 1, kFault = WM_APP + 2, kEnd = WM_APP + 3, kTake = WM_APP + 4; engine::Failure failure{engine::Fault::None, L""};
	Window() : Counted(__uuidof(IDropTarget)) {}
	const Words& words() const { return *kLanguages[s.language].words; }
	// dropping
	static wstring first(IDataObject* d) { FORMATETC f{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL}; STGMEDIUM m{}; wstring r; if (d->GetData(&f, &m) != S_OK) return r; HDROP list = (HDROP)m.hGlobal; if (const UINT n = DragQueryFileW(list, 0, nullptr, 0)) { r.resize(n); DragQueryFileW(list, 0, r.data(), n + 1); } ReleaseStgMedium(&m); return r; }
	bool open() const { return leaving.empty() && s.step != Step::Run && s.step != Step::Look; } bool files = false; Step before = Step::Drop;
	HRESULT __stdcall DragEnter(IDataObject* d, DWORD, POINTL, DWORD* e) override { files = open() && !first(d).empty(); if (files) { before = s.step; s.step = Step::Drop; s.over = true; s.list = false; } *e = files ? DROPEFFECT_COPY : DROPEFFECT_NONE; return S_OK; }
	HRESULT __stdcall DragOver(DWORD, POINTL, DWORD* e) override { *e = files ? DROPEFFECT_COPY : DROPEFFECT_NONE; return S_OK; }
	HRESULT __stdcall DragLeave() override { if (files) s.step = before; s.over = files = false; return S_OK; }
	HRESULT __stdcall Drop(IDataObject* d, DWORD, POINTL, DWORD* e) override { *e = files ? DROPEFFECT_COPY : DROPEFFECT_NONE; s.over = false; if (files) take(first(d)); files = false; return S_OK; } // (the file itself stays where it is)
	void take(const wstring& path) {
		if (path.empty() || !open()) return; join(); s.step = Step::Look; s.carried = path.find(L'*') != wstring::npos; s.source = s.carried ? L"Logic Pro" : engine::leaf(path); failure = {engine::Fault::None, L""};
		worker = std::thread([this, path] { try { source = std::make_unique<engine::Source>(engine::identify(path)); PostMessageW(h, kFound, 0, 0); } catch (const engine::Failure& f) { failure = f; PostMessageW(h, kFault, 0, 0); } catch (...) { failure = {engine::Fault::Read, path}; PostMessageW(h, kFault, 0, 0); } });
	}
	void join() { if (worker.joinable()) worker.join(); }
	void place() { s.place = choice.target; s.space = engine::freeSpace(choice.target); if (source) s.need = source->bytes + mine; }
	void install() {
		join(); choice.desktop = s.desktop; choice.projects = s.projects; choice.language = kLanguages[s.language].logic; if (update) { if (const std::string l = engine::noted(choice.target, "language"); !l.empty()) choice.language = engine::wide(l); update = false; } progress.stop = false; progress.done = 0; progress.phase = 0; s.share = 0; s.phase = 0; s.step = Step::Run; if (bar) bar->SetProgressState(h, TBPF_NORMAL);
		worker = std::thread([this] { (void)CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED); try { engine::install(*source, windows, choice, progress); PostMessageW(h, kEnd, 0, 0); } catch (const engine::Failure& f) { failure = f; PostMessageW(h, kFault, 0, 0); } catch (...) { failure = {engine::Fault::Write, L""}; PostMessageW(h, kFault, 0, 0); } CoUninitialize(); });
	}
	void remove() { // (the program was closed, or this ends with a word about it)
		join(); progress.stop = false; progress.done = 0; s.share = 0; s.step = Step::Leave; if (bar) bar->SetProgressState(h, TBPF_NORMAL);
		worker = std::thread([this] { (void)CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED); try { engine::uninstall(leaving, true, s.keep, &progress); PostMessageW(h, kEnd, 0, 0); } catch (const engine::Failure& f) { failure = f; PostMessageW(h, kFault, 0, 0); } catch (...) { failure = {engine::Fault::Write, leaving}; PostMessageW(h, kFault, 0, 0); } CoUninitialize(); });
	}
	void failed() {
		join(); if (bar) bar->SetProgressState(h, TBPF_NOPROGRESS); if (closing) { DestroyWindow(h); return; } const Words& t = words(); using F = engine::Fault; if (failure.what == F::Cancelled) { s.step = Step::Ready; return; } s.step = Step::Wrong; wchar_t need[32]; swprintf_s(need, L"%.1f", s.need / 1e9);
		switch (failure.what) { case F::NotLogic: s.fault = t.notLogic; s.faultText = filled(t.notLogicMore, s.source); break; case F::Damaged: s.fault = t.damaged; s.faultText = t.damagedMore; break; case F::Version: s.fault = filled(t.version, failure.detail); s.faultText = t.versionMore; break; case F::Space: s.fault = t.full; s.faultText = filled(t.fullMore, need); break; case F::InUse: if (!leaving.empty()) s.share = 0; s.fault = t.inUse; s.faultText = t.inUseMore; break; case F::Write: s.fault = t.noWrite; s.faultText = filled(t.noWriteMore, choice.target); break; case F::Deep: s.fault = t.noWrite; s.faultText = filled(t.tooDeep, choice.target); break; case F::Links: s.fault = t.noWrite; s.faultText = filled(t.noLinks, choice.target); break; default: s.fault = t.noRead; s.faultText = filled(t.noReadMore, s.source); }
	}
	wstring ask(bool folder) { Ref<IFileOpenDialog> d; wstring r; if (CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&d.p)) != S_OK) return r; DWORD o; d->GetOptions(&o); d->SetOptions(o | FOS_FORCEFILESYSTEM | (folder ? FOS_PICKFOLDERS : 0)); if (!folder) { COMDLG_FILTERSPEC f[] = {{L"DMG", L"*.dmg;*.img;*.iso"}, {L"*.*", L"*.*"}}; d->SetFileTypes(2, f); }
		if (d->Show(h) == S_OK) { Ref<IShellItem> i; PWSTR n = nullptr; if (d->GetResult(&i.p) == S_OK && i->GetDisplayName(SIGDN_FILESYSPATH, &n) == S_OK) r = n; CoTaskMemFree(n); } return r; }
	void act(Id id) {
		if (s.list && id < Choice0) { s.list = false; if (s.keys) s.focus = Language; return; }
		switch (id) {
		case Close: close(); break; case PickFile: take(ask(false)); break; case PickFolder: take(ask(true)); break; case Install: if (s.space && s.space < s.need) { failure = {engine::Fault::Space, L""}; failed(); } else install(); break;
		case Language: s.list = true; if (s.keys) s.focus = Id(Choice0 + s.language); break; case Desktop: s.desktop = !s.desktop; break; case Projects: s.projects = !s.projects; break; case Cancel: if (leaving.empty()) progress.stop = true; else DestroyWindow(h); break; case Remove: remove(); break; case Keep: s.keep = !s.keep; break;
		case Place: { wstring d = ask(true); if (d.empty()) break; while (d.size() > 1 && d.back() == L'\\') d.pop_back(); const wstring up = engine::lower(engine::leaf(d)) == L"logic pro" ? d.substr(0, d.find_last_of(L'\\')) : d; choice.target = up + L"\\Logic Pro"; choice.data = up + L"\\Logic Pro Data"; place(); break; } // (sounds need room as well: they lie beside it)
		case Open: ShellExecuteW(h, nullptr, (choice.target + L"\\Logic Pro.exe").c_str(), nullptr, choice.target.c_str(), SW_SHOWNORMAL); DestroyWindow(h); break;
		case Again: s.step = !leaving.empty() ? Step::Ask : source && failure.what != engine::Fault::NotLogic && failure.what != engine::Fault::Damaged && failure.what != engine::Fault::Version && failure.what != engine::Fault::Read ? Step::Ready : Step::Drop; break;
		default: if (id >= Choice0) { s.language = id - Choice0; s.list = false; if (s.keys) s.focus = Language; } }
	}
	void close() { if (s.step == Step::Leave) return; if (s.step == Step::Run) { closing = true; progress.stop = true; } else DestroyWindow(h); }
	void tab(int by) { std::vector<Id> ids; for (auto& b : p.buttons) if (b.id != Close) ids.push_back(b.id); if (!s.list) ids.push_back(Close); if (ids.empty()) return; auto i = std::find(ids.begin(), ids.end(), s.focus); const int n = int(ids.size()); s.focus = ids[i == ids.end() ? (by > 0 ? 0 : n - 1) : (int(i - ids.begin()) + by + n) % n]; s.keys = true; }
	void size() { p.target(nullptr); rt.reset(); } // (made anew by the next picture)
	void fit(bool centre) { // smaller where the screen has less room than the window wants
		MONITORINFO m{sizeof m}; GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m); const float aw = float(m.rcWork.right - m.rcWork.left), ah = float(m.rcWork.bottom - m.rcWork.top); scale = std::min({GetDpiForWindow(h) / 96.f, aw / (W + 24), ah / (H + 24)}); const int w = wide(), hh = high(); RECT r; GetWindowRect(h, &r);
		SetWindowPos(h, nullptr, centre ? m.rcWork.left + int(aw - w) / 2 : r.left, centre ? m.rcWork.top + int(ah - hh) / 2 : r.top, w, hh, SWP_NOZORDER | SWP_NOACTIVATE); size(); }
	int wide() const { return int(UINT(W * scale + .5f) + 2 * stage::Stage::rim(scale)); }
	int high() const { return int(UINT(H * scale + .5f) + 2 * stage::Stage::rim(scale)); }
	int rim() const { return int(stage::Stage::rim(scale)); }
	void paint(float dt) {
		if (!rt) { rt = std::make_unique<stage::Stage>(); if (!rt->open(d2d.p, h, UINT(W * scale + .5f), UINT(H * scale + .5f), scale)) { rt.reset(); Sleep(50); return; } p.target(rt->dc.p); }
		if (s.step == Step::Run || s.step == Step::Leave) { s.phase = progress.phase; s.share = std::max(s.share, progress.share()); if (bar) bar->SetProgressValue(h, ULONGLONG(s.share * 1000), 1000); }
		if (!rt->paint([&] { p.draw(s, dt); })) size();
	}
	LRESULT message(UINT m, WPARAM w, LPARAM l) {
		auto where = [&] { return Point2F((GET_X_LPARAM(l) - rim()) / scale, (GET_Y_LPARAM(l) - rim()) / scale); };
		switch (m) {
		case WM_GETMINMAXINFO: { auto* i = (MINMAXINFO*)l; i->ptMinTrackSize = i->ptMaxTrackSize = {long(wide()), long(high())}; return 0; } case WM_NCCALCSIZE: return 0; case WM_ERASEBKGND: return 1; case WM_PAINT: ValidateRect(h, nullptr); return 0;
		case WM_NCHITTEST: { POINT c{GET_X_LPARAM(l), GET_Y_LPARAM(l)}; ScreenToClient(h, &c); c.x -= rim(); c.y -= rim(); if (c.x < 0 || c.y < 0 || c.x >= W * scale || c.y >= H * scale) return HTTRANSPARENT; return c.y < 48 * scale && c.x < (W - 48) * scale ? HTCAPTION : HTCLIENT; }
		case WM_MOUSEMOVE: { const auto c = where(); s.hover = p.at(c.x, c.y); TRACKMOUSEEVENT t{sizeof t, TME_LEAVE, h, 0}; TrackMouseEvent(&t); return 0; } case WM_MOUSELEAVE: s.hover = None; return 0;
		case WM_LBUTTONDOWN: { const auto c = where(); s.keys = false; s.hover = s.down = p.at(c.x, c.y); if (s.list && s.down == None) s.list = false; SetCapture(h); return 0; }
		case WM_LBUTTONUP: { const auto c = where(); const Id id = p.at(c.x, c.y); const bool same = id != None && id == s.down; s.down = None; ReleaseCapture(); /* (tells this window at once that the button is forgotten) */ if (same) act(id); return 0; } case WM_CAPTURECHANGED: s.down = None; return 0;
		case WM_SETCURSOR: if (LOWORD(l) == HTCLIENT) { SetCursor(LoadCursorW(nullptr, s.hover != None && s.hover != Close ? IDC_HAND : IDC_ARROW)); return TRUE; } break;
		case WM_KEYDOWN: if (w == VK_TAB) tab(GetKeyState(VK_SHIFT) < 0 ? -1 : 1); else if (w == VK_DOWN && s.list) tab(1); else if (w == VK_UP && s.list) tab(-1); else if (w == VK_RETURN || w == VK_SPACE) { if (s.keys && s.focus != None) { for (auto& b : p.buttons) if (b.id == s.focus) { act(s.focus); break; } } else if (w == VK_RETURN && s.step == Step::Ready) act(Install); else if (w == VK_RETURN && s.step == Step::Done) act(Open); else if (w == VK_RETURN && s.step == Step::Gone) act(Close); } else if (w == VK_ESCAPE) { if (s.list) s.list = false; else if (s.step == Step::Run) act(Cancel); } return 0;
		case kTake: { std::unique_ptr<wstring> path((wstring*)l); take(*path); return 0; }
		case kFound: join(); s.version = source->version; place(); s.step = Step::Ready; s.focus = None; if (update) act(Install); return 0; case kFault: failed(); return 0; case kEnd: join(); if (bar) bar->SetProgressState(h, TBPF_NOPROGRESS); if (closing) { DestroyWindow(h); return 0; } s.share = 1; s.step = leaving.empty() ? Step::Done : Step::Gone; FlashWindow(h, TRUE); return 0;
		case WM_DPICHANGED: { const RECT* r = (const RECT*)l; SetWindowPos(h, nullptr, r->left, r->top, 0, 0, SWP_NOSIZE | SWP_NOZORDER); fit(false); return 0; } case WM_CLOSE: close(); return 0; case WM_DESTROY: progress.stop = true; join(); RevokeDragDrop(h); PostQuitMessage(0); return 0;
		}
		return DefWindowProcW(h, m, w, l);
	}
	static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) { if (m == WM_NCCREATE) { auto* o = (Window*)((CREATESTRUCTW*)l)->lpCreateParams; o->h = h; SetWindowLongPtrW(h, GWLP_USERDATA, (LONG_PTR)o); } auto* o = (Window*)GetWindowLongPtrW(h, GWLP_USERDATA); return o ? o->message(m, w, l) : DefWindowProcW(h, m, w, l); }
	int show(const wstring& given, engine::Bundle b, const wstring& leave = L"") {
		windows = b; if (b.data) mine = engine::contents(b).bytes; if (given.find(L'*') != wstring::npos) mine += engine::carriedBytes(); s.language = systemLanguage(); leaving = leave; if (!leave.empty()) s.step = Step::Ask; (void)D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &d2d.p); BOOL moves = TRUE; SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &moves, 0); p.still = !moves;
		if (const wstring old = engine::readValue(engine::kRemove, L"InstallLocation"); !old.empty() && engine::isFile(old + L"\\" + engine::kOwn)) { choice.target = old; const std::string kept = engine::slurp(old + L"\\" + engine::kOwn); for (auto [key, to] : {std::pair<const char*, wstring*>{"\ndata=", &choice.data}, {"\nmusic=", &choice.music}}) if (const size_t i = kept.find(key); i != std::string::npos) { const size_t a = i + strlen(key); *to = engine::wide(kept.substr(a, kept.find('\n', a) - a)); } } // (an update goes where the program is)
		WNDCLASSEXW c{sizeof c}; c.lpfnWndProc = proc; c.hInstance = GetModuleHandleW(nullptr); c.lpszClassName = L"LogicBridgeSetup"; c.hIcon = (HICON)LoadImageW(c.hInstance, MAKEINTRESOURCEW(1), IMAGE_ICON, 48, 48, 0); c.hIconSm = (HICON)LoadImageW(c.hInstance, MAKEINTRESOURCEW(1), IMAGE_ICON, 16, 16, 0); RegisterClassExW(&c);
		CreateWindowExW(WS_EX_APPWINDOW | WS_EX_NOREDIRECTIONBITMAP, c.lpszClassName, leave.empty() ? L"LogicBridge" : L"Logic Pro", WS_POPUP | WS_SYSMENU | WS_MINIMIZEBOX, CW_USEDEFAULT, 0, 1080, 680, nullptr, nullptr, c.hInstance, this); if (!h) return 1; const DWORD own = 1 /* DWMWCP_DONOTROUND: the corners are part of the picture */; DwmSetWindowAttribute(h, 33, &own, sizeof own);
		fit(true); RegisterDragDrop(h, this); (void)CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&bar.p)); p.s = &s; p.settle(); paint(0); ShowWindow(h, SW_SHOWNORMAL); SetForegroundWindow(h); if (!given.empty()) take(given);
		LARGE_INTEGER hz, last, now; QueryPerformanceFrequency(&hz); QueryPerformanceCounter(&last);
		for (MSG m;;) {
			while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { if (m.message == WM_QUIT) return int(m.wParam); TranslateMessage(&m); DispatchMessageW(&m); }
			if (IsIconic(h)) { if (s.step == Step::Run && bar) bar->SetProgressValue(h, ULONGLONG(progress.share() * 1000), 1000); MsgWaitForMultipleObjects(0, nullptr, FALSE, 200, QS_ALLINPUT); QueryPerformanceCounter(&last); continue; }
			QueryPerformanceCounter(&now); const float dt = std::min(.1f, float(now.QuadPart - last.QuadPart) / hz.QuadPart); last = now; s.t += dt; paint(dt); // (waits for the screen)
		}
	}
};
}
