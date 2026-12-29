// The manager's window: the same picture as that of the installer (its painter is the base), with three pages. The waveform on the shore tells what goes on:
// how far a package is, or how much Logic has to do while a fault is recorded (the marks stand in it).
#pragma once
#include "../setup/ui.hpp"
#include "../starter/lb_project.hpp"
#include "record.hpp"
#include "win.hpp"
#include "words.hpp"
#include <deque>
#include <imm.h>
#pragma comment(lib, "imm32.lib")
namespace manager {
using namespace ui; using say::Word; using std::string;
enum : int { Minimise = 900, Tab = 910, Next = 920, Kinds = 960, Start = 930, Last, Pictures, Stop_, Mark, Save, Discard, Show, View, Report, Story, SetLanguage, DesktopLogic, DesktopOwn, SetProjects, CheckAll, Logs, Data, Update, RemoveRow = 1000, CheckRow = 1200, WhyRow = 1400, Pick0 = 1600 };
constexpr const wchar_t* kPage = L"https://github.com/cyb3rgull/LogicBridge"; constexpr int Rows = 5; constexpr float RowH = 58, Left = 560, Right = 1024, Top = 84;
enum class Busy { None, Read, Test, Windows, Log }; enum class Take { Idle, Run, Written, Saved };
struct Row { wstring name, under; bool good = true, can = true; wstring id, file, why; };
struct Bar { float level = 0; bool mark = false; };
struct Now : ui::State {
	int page = 0, kind = 0, scroll = 0, sure = -1; Busy busy = Busy::None; bool told = false, fine = false; wstring headline, words_, name; std::vector<Row> mac, windows; int winGood = 0; bool winKnown = false;
	Take take = Take::Idle; bool runs = false, waits = false, answers = true, crashed = false, pictures = false; int seconds = 0, marks = 0, hangs = 0; double cpu = 0, memory = 0; std::deque<Bar> load; wstring story, saved; size_t caret = 0; bool typing = false;
	bool icon = false, own = false; wchar_t version[32] = LB_VERSION;
};
struct Painter : ui::Painter {
	const Now* n = nullptr; int seenPage = -1; float shown = 0, storyScroll = 0; Take seenTake = Take::Idle; Busy seenBusy = Busy::None; bool seenTold = false; D2D1_RECT_F field{}; Ref<IDWriteTextLayout> storyText;
	wstring w(Word k) const { return say::kWords[k][n->language]; }
	static ui::Id id(int i) { return ui::Id(i); }
	void panel(D2D1_RECT_F r) { rt->FillRoundedRectangle(RoundedRect(r, 12, 12), ink(rgb(0x05222a, words))); }
	// One line that ends with … where it is too long.
	float line(const wstring& t, float x, float mid, float width, float size, int weight, D2D1_COLOR_F c, float right = 0) { auto l = layout(t, size, width, weight); l->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP); DWRITE_TRIMMING cut{DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0}; Ref<IDWriteInlineObject> dots; write->CreateEllipsisTrimmingSign(l.p, &dots.p); l->SetTrimming(&cut, dots.p); c.a *= words; const float wide = ui::Painter::width(l); rt->DrawTextLayout(Point2F(right ? right - wide : x, mid - height(l) / 2), l.p, ink(c), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT); return wide; }
	void rule(float y) { rt->DrawLine(Point2F(Left + 26, y), Point2F(Right - 26, y), ink(rgb(0x1c474f, words)), 1); }
	void move(float dt) {
		const bool busy = n->busy != Busy::None, run = n->take == Take::Run && n->page == 1, list = n->page == 2 || (n->page == 0 && (n->kind == 1 || !n->mac.empty())), open = (n->page == 0 && !list) || (n->page == 1 && n->take == Take::Saved); const float k = still ? 1 : 1 - std::exp(-dt * 7), soft = still ? 1 : 1 - std::exp(-dt * 4), wave = still ? 0 : n->t; auto to = [](float& v, float goal, float k) { v += (goal - v) * k; };
		const bool over = n->over, side = !open && !busy && !over; to(head, busy ? float(n->share) * W : 0, k); to(sunY, over ? 440.f : busy ? 570 - 240 * float(n->share) : n->told && n->fine ? 372.f : open ? 470.f : 610.f, soft); to(amp, busy ? 1.f : over ? .85f : side ? .42f : .3f, k); to(warm, over ? 1.f : 0.f, k); to(white, n->told && n->fine ? 1.f : 0.f, soft);
		to(gullX, busy ? std::clamp(head - 95, 24.f, 866.f) : side ? 372.f : 600.f, k); to(gullY, busy ? 262 + 6 * std::sin(wave * 1.6f) : side ? 352 + (run ? 7 * std::sin(wave * 1.6f) : 0) : over ? 210.f : n->told ? 120.f : 176 + 7 * std::sin(wave * 1.1f), k); to(gullW, busy ? 190.f : side ? 128.f : 400.f, k);
		if (seenPage != n->page || seenTake != n->take || seenTold != n->told || (seenBusy == Busy::None) != !busy) { seenPage = n->page; seenTake = n->take; seenTold = n->told; words = still ? 1.f : 0.f; } seenBusy = n->busy; words = std::min(1.f, words + dt * 4);
	}
	void settle() { const bool was = still; still = true; move(1); still = was; words = 1; }
	void scene() {
		{ D2D1_GRADIENT_STOP g[] = {{0, rgb(0x062b34)}, {1, rgb(0x1b727b)}}; Ref<ID2D1GradientStopCollection> c; rt->CreateGradientStopCollection(g, 2, &c.p); Ref<ID2D1LinearGradientBrush> sky; rt->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties(Point2F(0, 0), Point2F(0, Shore)), c.p, &sky.p); rt->FillRectangle(RectF(0, 0, W, Shore), sky.p); }
		rt->PushAxisAlignedClip(RectF(0, 0, W, Shore), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); rt->FillEllipse(D2D1::Ellipse(Point2F(800, sunY), 130, 130), ink(rgb(0xffbd8f))); rt->PopAxisAlignedClip(); rt->FillRectangle(RectF(0, Shore, W, H), ink(rgb(0x05222a)));
		const bool busy = n->busy != Busy::None, run = n->page == 1 && n->take == Take::Run; const float time = still ? 0 : n->t;
		for (int i = 0; i < 108; i++) {
			const float x = i * 10 + 3.f, wave = 1 + .16f * std::sin(time * 2.2f + i * .35f), near_ = busy ? std::max(0.f, 1 - std::abs(x - head) / 70) * .35f : 0, passed = busy ? std::clamp((head - x) / 6, 0.f, 1.f) : white; float a = busy ? .3f + (amp - .3f) * passed : amp, up = std::max(3.f, a * shape[i] * wave * (1 + near_) * 118); auto c = mix(mix(rgb(0x6fb3b5), rgb(0xffd9bf), warm), rgb(0xffffff), passed);
			if (run) { const int back = 107 - i; const bool have = back < int(n->load.size()); const Bar b = have ? n->load[n->load.size() - 1 - back] : Bar{}; up = have ? std::max(3.f, 6 + b.level * 104 * (.8f + .2f * shape[i])) : 3.f; c = b.mark ? rgb(0xffbd8f) : have ? rgb(0xffffff) : rgb(0x3f7d83); if (b.mark) up = 104; }
			rt->FillRoundedRectangle(RoundedRect(RectF(x, Shore - up, x + 5, Shore + up * .72f), 2.5f, 2.5f), ink(c));
		}
		if (busy) rt->FillRectangle(RectF(head, 338, head + 2, 598), ink(rgb(0xffffff)));
		image(IDR_GULL, gullX, gullY, gullW); if (!busy) image(IDR_LOGO, W - 172, H - 28 - 51.3f, 132, 1);
	}
	void bar() { // name, pages, buttons of the window
		const float was = words; words = 1; text(L"LogicBridge Manager", 24, 13, 300, 15, 600, rgb(0xffffff)); auto* b = ink(rgb(0xffffff));
		{ const auto r = RectF(W - 48, 0, W, 48); buttons.push_back({Close, r}); if (n->hover == Close) rt->FillRectangle(r, ink(rgb(n->down == Close ? 0x9b1a10 : 0xc42b1c))); b = ink(rgb(0xffffff)); rt->DrawLine(Point2F(W - 29, 19), Point2F(W - 19, 29), b, 1.4f); rt->DrawLine(Point2F(W - 19, 19), Point2F(W - 29, 29), b, 1.4f); ring(RectF(W - 42, 6, W - 6, 42), 4, Close); }
		{ const auto r = RectF(W - 96, 0, W - 48, 48); buttons.push_back({id(Minimise), r}); if (n->hover == id(Minimise)) rt->FillRectangle(r, ink(rgb(0x1b727b))); rt->DrawLine(Point2F(W - 77, 24), Point2F(W - 67, 24), ink(rgb(0xffffff)), 1.4f); }
		float wide = 0; std::vector<Ref<IDWriteTextLayout>> l; for (int i = 0; i < 3; i++) { l.push_back(layout(w(Word(say::tabPlugins + i)), 15, 300, 600)); wide += width(l.back()) + 40; } float x = (W - wide) / 2; const auto all = RectF(x - 4, 8, x + wide + 4, 46); rt->FillRoundedRectangle(RoundedRect(all, 19, 19), ink(rgb(0x05222a, .7f)));
		for (int i = 0; i < 3; i++) { const float k = width(l[i]) + 40; const auto r = RectF(x, 12, x + k, 42); buttons.push_back({id(Tab + i), RectF(x, 6, x + k, 48)}); const bool on = n->page == i, hot = n->hover == id(Tab + i); if (on || hot) rt->FillRoundedRectangle(RoundedRect(r, 15, 15), ink(on ? rgb(0xffffff) : rgb(0x146069))); rt->DrawTextLayout(Point2F(x + 20, 27 - height(l[i]) / 2), l[i].p, ink(rgb(on ? 0x062b34 : 0xffffff))); ring(r, 15, id(Tab + i)); x += k; }
		words = was;
	}
	void switchOf(int i, float mid, bool on) { check(id(i), Right - 48, mid - 11, on); const auto r = RectF(Left + 16, mid - 20, Right - 16, mid + 20); buttons.push_back({id(i), r}); ring(RectF(Right - 48, mid - 11, Right - 26, mid + 11), 5, id(i)); }
	void plugins() {
		const auto pale = rgb(0xd9eceb), full = rgb(0xffffff); const float x = 56; const bool list = n->kind == 1 || !n->mac.empty(); const Words& t = *kLanguages[n->language].words;
		if (n->busy == Busy::Read || n->busy == Busy::Test || n->busy == Busy::Windows) {
			text(std::to_wstring(int(n->share * 100 + 1e-6)) + kLanguages[n->language].percent, x - 4, 70, 700, 88, 500, full); float y = 180; y += text(n->busy == Busy::Read ? w(say::reading) : n->busy == Busy::Windows ? w(say::checking) : filled(w(say::testing), n->name), x, y, 800, 21, 400, full) + 4; line(n->busy == Busy::Test ? w(say::testingMore) : n->name, x, y + 11, 700, 16, 400, pale); button(Cancel, t.cancel, W - 32, H - 72, 44, 20, 16, Dark, true); return; }
		if (n->over) { title(t.over, x, 108, 480, 50, 3); return; }
		if (n->told) { float y = 100; y += title(n->headline, x, y, 480, 44, 3) + 18; y += text(n->words_, x, y, 470, 18, 400, pale, 1.45f) + 22; button(id(Next), w(say::next), x, y, 48, 28, 17, White); if (list) rows(); return; }
		if (n->kind == 1) { float y = 96; y += title(w(say::setWindows), x, y, 440, 42, 3) + 18; y += text(w(say::winText), x, y, 440, 18, 400, pale, 1.45f) + 22; if (n->winKnown && n->winGood) text(filled(w(say::winFine), std::to_wstring(n->winGood)), x, y, 440, 18, 600, full); rows(); return; }
		float y = list ? 96.f : 108.f; y += title(w(say::dropTitle), x, y, list ? 440.f : 480.f, list ? 42.f : 50.f, 3) + 18; y += text(w(say::dropText), x, y, 440, 18, 400, pale, 1.45f) + 22; button(PickFile, t.pickFile, x, y, 48, 24, 17, White); if (list) rows(); else kinds(x, 600 + 6);
	}
	void kinds(float x, float y) { float at = x; for (int i = 0; i < 2; i++) { const bool on = n->kind == i; wstring name = w(Word(say::forMac + i)); if (const size_t c = i ? n->windows.size() : n->mac.size()) name += L"  " + std::to_wstring(c); auto l = layout(name, 15, 400, 600); const float k = width(l) + 32; const auto r = RectF(at, y, at + k, y + 32); buttons.push_back({id(Kinds + i), r}); const bool hot = n->hover == id(Kinds + i); if (on || hot) rt->FillRoundedRectangle(RoundedRect(r, 16, 16), ink(rgb(on ? 0x1b727b : 0x0d4b55, words))); rt->DrawTextLayout(Point2F(at + 16, y + 16 - height(l) / 2), l.p, ink(rgb(0xffffff, words))); ring(r, 16, id(Kinds + i)); at += k + 6; } }
	void rows() {
		const auto& all = n->kind ? n->windows : n->mac; const float bottom = Top + 56 + Rows * RowH + 8; panel(RectF(Left, Top, Right, bottom)); kinds(Left + 14, Top + 12); const auto pale = rgb(0x9fc3c4); const float from = Top + 56;
		if (n->kind == 1) { button(id(CheckAll), w(say::checkAll), Right - 14, Top + 12, 32, 14, 14, Line, true); }
		if (all.empty()) { const wstring big = !n->kind ? w(say::empty) : n->winKnown ? w(say::winNone) : L"", under = n->kind && !n->winKnown ? w(say::winLater) : L""; float y = from + 90; if (!big.empty()) y += text(big, Left + 26, y, 412, 19, 600, rgb(0xffffff)) + 6; text(under, Left + 26, y, 412, 15, 400, pale, 1.4f); return; }
		rt->PushAxisAlignedClip(RectF(Left, from, Right, bottom), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
		for (int i = 0; i < Rows && i + n->scroll < int(all.size()); i++) { const int k = i + n->scroll; const Row& r = all[k]; const float y = from + i * RowH, mid = y + RowH / 2; if (i) rule(y); rt->FillEllipse(D2D1::Ellipse(Point2F(Left + 32, mid), 5, 5), ink(rgb(r.good ? 0x7fe0b0 : 0xffbd8f, words))); float right = Right - 22;
			if (r.can) { if (n->kind == 0) { const auto b = button(id(RemoveRow + k), n->sure == k ? w(say::sure) : w(say::remove), right, mid - 16, 32, 14, 14, n->sure == k ? Peach : Line, true); right = b.left - 8; } if (n->kind == 1 || !r.good) { const auto b = button(id(CheckRow + k), w(say::check), right, mid - 16, 32, 14, 14, Line, true); right = b.left - 8; } }
			if (!r.good) { const auto b = RectF(Left + 16, y + 4, right, y + RowH - 4); buttons.push_back({id(WhyRow + k), b}); if (n->hover == id(WhyRow + k)) rt->FillRoundedRectangle(RoundedRect(b, 8, 8), ink(rgb(0x0d3f48, words))); rt->FillEllipse(D2D1::Ellipse(Point2F(Left + 32, mid), 5, 5), ink(rgb(0xffbd8f, words))); ring(b, 8, id(WhyRow + k)); }
			line(r.name, Left + 50, mid - 10, right - Left - 58, 16, 600, rgb(0xffffff)); line(r.under, Left + 50, mid + 12, right - Left - 58, 13, 400, pale); }
		rt->PopAxisAlignedClip(); if (int(all.size()) > Rows) { const float h = Rows * RowH, part = h * Rows / all.size(), y = from + h * n->scroll / all.size(); rt->FillRoundedRectangle(RoundedRect(RectF(Right - 9, y, Right - 5, y + part), 2, 2), ink(rgb(0x5c8f94, words))); }
	}
	void record() {
		const auto pale = rgb(0xd9eceb), full = rgb(0xffffff), faint = rgb(0x9fc3c4); const float x = 56;
		if (n->busy == Busy::Log) { title(w(say::recSaving), x, 108, 480, 50, 3); return; }
		if (n->take == Take::Idle) {
			float y = 96; y += title(w(say::recTitle), x, y, 470, 50, 2) + 18; y += text(n->runs ? w(say::recTextRuns) : w(say::recText), x, y, 450, 18, 400, pale, 1.45f) + 24; button(id(Start), w(say::recStart), x, y, 52, 30, 18, Peach);
			panel(RectF(Left, Top, Right, Top + 268)); y = Top + 22; y += text(w(say::recPrivate), Left + 26, y, 412, 16, 400, full, 1.45f) + 18; y = std::max(y, Top + 110.f); rule(y); line(w(say::recPictures), Left + 26, y + 26, 370, 16, 400, full); line(w(say::recPicturesMore), Left + 26, y + 47, 370, 13, 400, faint); switchOf(Pictures, y + 36, n->pictures); y += 74; rule(y); button(id(Last), w(say::recLast), Left + 26, y + 20, 40, 20, 15, Line);
		} else if (n->take == Take::Run) {
			wchar_t c[32]; swprintf_s(c, L"%d:%02d", n->seconds / 60, n->seconds % 60); text(c, x - 4, 70, 480, 88, 500, full); const bool calm = n->answers; rt->FillEllipse(D2D1::Ellipse(Point2F(x + 7, 194), 7, 7), ink(rgb(0xff6b57, words * (still ? 1.f : .55f + .45f * std::sin(n->t * 4))))); line(n->waits ? w(say::recWaiting) : w(say::recRuns), x + 24, 194, 420, 21, 400, full);
			const auto a = button(id(Mark), w(say::recMark), x, 226, 52, 28, 18, Peach); button(id(Stop_), w(say::recStop), a.right + 12, 226, 52, 28, 18, White); line(n->language == 0 ? L"Strg+Alt+M" : L"Ctrl+Alt+M", x + 28, 296, 300, 14, 400, pale);
			panel(RectF(Left, Top, Right, Top + 246)); float y = Top + 8; auto row = [&](const wstring& l, const wstring& v, bool first = false) { if (!first) rule(y); line(l, Left + 26, y + 23, 220, 16, 400, full); if (!v.empty()) line(v, 0, y + 23, 200, 16, 600, full, Right - 26); y += 46; };
			rt->FillEllipse(D2D1::Ellipse(Point2F(Right - 32, y + 23), 6, 6), ink(rgb(n->waits ? 0x5c8f94 : calm ? 0x7fe0b0 : 0xff6b57, words))); row(n->waits ? w(say::recWaiting) : calm ? w(say::recAnswers) : w(say::recNoAnswer), L"", true); wchar_t v[64]; swprintf_s(v, L"%.0f", n->cpu); row(w(say::recLoad), v + wstring(kLanguages[n->language].percent)); swprintf_s(v, L"%.1f GB", n->memory / 1024); wstring g = v; if (kLanguages[n->language].comma) std::replace(g.begin(), g.end(), L'.', L','); row(w(say::recMemory), g); row(w(say::recMarks), std::to_wstring(n->marks)); row(w(say::recHangs), std::to_wstring(n->hangs));
		} else if (n->take == Take::Written) {
			float y = 96; y += title(n->crashed ? w(say::recCrashed) : w(say::recEnded), x, y, 460, 44, 3) + 16; y += text(w(say::recEndedText), x, y, 440, 18, 400, pale, 1.45f) + 24; const auto a = button(id(Save), w(say::recSave), x, y, 52, 28, 18, Peach); button(id(Discard), w(say::recDiscard), a.right + 12, y, 52, 24, 17, Line);
			field = RectF(Left, Top, Right, Top + 316); buttons.push_back({id(Story), field}); panel(field); rt->DrawRoundedRectangle(RoundedRect(field, 12, 12), ink(rgb(n->typing ? 0xffbd8f : 0x5c8f94, words)), n->typing ? 2.f : 1.f); storyText = layout(n->story.empty() ? w(say::recHint) : n->story, 17, field.right - field.left - 44, 400, 1.5f);
			float cx = 0, cy = 0; DWRITE_HIT_TEST_METRICS m{}; if (!n->story.empty()) { const bool end = n->caret >= n->story.size(); storyText->HitTestTextPosition(UINT32(end ? n->story.size() - 1 : n->caret), end, &cx, &cy, &m); if (end && n->story.back() == L'\n') { cx = 0; cy = height(storyText) - 25.5f; } } const float room = field.bottom - field.top - 36; if (cy + 26 - storyScroll > room) storyScroll = cy + 26 - room; if (cy < storyScroll) storyScroll = cy; storyScroll = std::max(0.f, storyScroll);
			rt->PushAxisAlignedClip(RectF(field.left, field.top + 14, field.right, field.bottom - 14), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); rt->DrawTextLayout(Point2F(field.left + 22, field.top + 18 - storyScroll), storyText.p, ink(n->story.empty() ? rgb(0x7fa8ab, words) : rgb(0xffffff, words)), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT); if (n->typing && (still || std::fmod(n->t, 1.06f) < .6f)) rt->FillRectangle(RectF(field.left + 21.5f + cx, field.top + 20 - storyScroll + cy, field.left + 23.5f + cx, field.top + 41 - storyScroll + cy), ink(rgb(0xffbd8f, words))); rt->PopAxisAlignedClip();
		} else { float y = 100; y += title(w(say::recSaved), x, y, 470, 46, 3) + 18; y += text(filled(w(say::recSavedText), n->saved), x, y, 460, 18, 400, pale, 1.45f) + 24; const auto a = button(id(Show), w(say::recShow), x, y, 48, 26, 17, White), b = button(id(View), w(say::recLook), a.right + 12, y, 48, 24, 17, Line); button(id(Report), w(say::recReport), b.right + 12, y, 48, 24, 17, Line); }
	}
	void settings() {
		const float x = 56; const auto full = rgb(0xffffff), pale = rgb(0xd9eceb); const Words& t = *kLanguages[n->language].words; float y = 96; y += title(w(say::tabSettings), x, y, 470, 50, 2) + 16; text(L"LogicBridge " + wstring(n->version), x, y, 460, 18, 400, pale); button(id(Update), w(say::update), x, y + 42, 48, 24, 17, Line);
		panel(RectF(Left, Top, Right, Top + 7 * 48 + 12)); y = Top + 6; auto row = [&](const wstring& l, float room) { if (y > Top + 10) rule(y); line(l, Left + 26, y + 24, room, 16, 400, full); y += 48; return y - 24; }; auto act = [&](int i, const wstring& l, const wstring& b) { auto k = layout(b, 14, 300, 400); const float mid = row(l, Right - Left - 26 - 48 - 28 - width(k)); button(id(i), b, Right - 26, mid - 16, 32, 14, 14, Line, true); };
		{ const float mid = row(t.language, 180); const auto r = RectF(Right - 206, mid - 18, Right - 26, mid + 18); buttons.push_back({id(SetLanguage), r}); rt->FillRoundedRectangle(RoundedRect(r, 8, 8), ink(rgb(n->hover == id(SetLanguage) ? 0x146069 : 0x0d4b55, words))); rt->DrawRoundedRectangle(RoundedRect(r, 8, 8), ink(rgb(0x5c8f94, words)), 1); line(kLanguages[n->language].name, r.left + 14, mid, 130, 15, 400, full); auto* b = ink(rgb(0xffffff, words)); rt->DrawLine(Point2F(r.right - 25, mid - 2), Point2F(r.right - 20, mid + 3), b, 1.5f); rt->DrawLine(Point2F(r.right - 20, mid + 3), Point2F(r.right - 15, mid - 2), b, 1.5f); ring(r, 8, id(SetLanguage)); }
		switchOf(DesktopLogic, row(w(say::setDesktop), 390), n->icon); switchOf(DesktopOwn, row(w(say::setOwn), 390), n->own); switchOf(SetProjects, row(t.projects, 390), n->projects); act(CheckAll, w(say::setWindows), w(say::checkAll)); act(Logs, w(say::setLogs), w(say::open)); act(Data, w(say::setData), w(say::open));
		if (n->list) { const float h = 32, ly = Top + 52; const auto r = RectF(Right - 246, ly, Right - 16, ly + 12 + 10 * h); rt->FillRoundedRectangle(RoundedRect(RectF(r.left - 1, r.top - 1, r.right + 1, r.bottom + 1), 11, 11), ink(rgb(0x5c8f94))); rt->FillRoundedRectangle(RoundedRect(r, 10, 10), ink(rgb(0x0a3b44))); buttons.clear();
			for (int i = 0; i < 10; i++) { const auto k = RectF(r.left + 6, ly + 6 + i * h, r.right - 6, ly + 6 + (i + 1) * h); buttons.push_back({id(Pick0 + i), k}); if (n->hover == id(Pick0 + i) || (n->keys && n->focus == id(Pick0 + i))) rt->FillRoundedRectangle(RoundedRect(k, 6, 6), ink(rgb(0x1b727b))); line(kLanguages[i].name, k.left + 12, (k.top + k.bottom) / 2, 190, 15, i == n->language ? 600 : 400, full); } }
	}
	void draw(const Now& now, float dt) { n = &now; s = &now; buttons.clear(); move(dt); scene(); bar(); if (now.page == 0 || (now.over && now.busy == Busy::None)) plugins(); else if (now.busy == Busy::Read || now.busy == Busy::Test || now.busy == Busy::Windows) plugins(); else if (now.page == 1) record(); else settings(); }
};
// Pictures of all the states, without a window (tests).
inline bool pictures(const wstring& dir, int language, float scale) {
	Ref<ID2D1Factory> f; if (D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &f.p) != S_OK) return false; Now d; d.language = language; d.t = 1; d.icon = d.own = d.projects = true; auto w = [&](Word k) { return wstring(say::kWords[k][language]); }; std::vector<std::pair<const wchar_t*, Now>> all; auto put = [&](const wchar_t* name, auto&& change) { Now n = d; change(n); all.push_back({name, n}); };
	auto macs = [&](Now& n) { n.mac = {{L"Dexed", L"Digital Suburban  1.1.1", true, true}, {L"Surge XT", L"Surge Synth Team  1.3.4", true, true}, {L"Shaper Deluxe", w(say::guarded), false, true}}; }; auto wins = [&](Now& n) { n.kind = 1; n.winKnown = true; n.winGood = 782; for (int i = 0; i < 9; i++) n.windows.push_back({L"Valhalla Freq Echo " + std::to_wstring(i), L"44100: output is not a number, 48000: output is not a number", false, true}); };
	put(L"01-empty", [](Now&) {}); put(L"02-over", [](Now& n) { n.over = true; }); put(L"03-read", [](Now& n) { n.busy = Busy::Read; n.share = .37; n.name = L"Dexed-1.1.1-macOS.dmg"; }); put(L"04-test", [](Now& n) { n.busy = Busy::Test; n.share = .8; n.name = L"Dexed"; }); put(L"05-good", [&](Now& n) { macs(n); n.told = n.fine = true; n.headline = filled(w(say::good), L"Dexed"); n.words_ = filled(w(say::goodText), L"Digital Suburban") + L" " + w(say::restart); });
	put(L"06-bad", [&](Now& n) { macs(n); n.told = true; n.headline = filled(w(say::bad), L"Shaper Deluxe"); n.words_ = w(say::guarded); }); put(L"07-nothing", [&](Now& n) { n.told = true; n.headline = w(say::nothing); n.words_ = filled(w(say::nothingText), L"Plugin Installer.dmg"); }); put(L"08-list", macs); put(L"09-windows", wins); put(L"10-windows-none", [](Now& n) { n.kind = 1; n.winKnown = true; n.winGood = 784; });
	put(L"11-record", [](Now& n) { n.page = 1; }); put(L"12-running", [](Now& n) { n.page = 1; n.take = Take::Run; n.seconds = 161; n.marks = 2; n.hangs = 1; n.cpu = 23; n.memory = 3480; for (int i = 0; i < 90; i++) n.load.push_back({.2f + .15f * float(std::sin(i * .3)) + (i > 50 && i < 60 ? .5f : 0), i == 58 || i == 80}); }); put(L"13-story", [](Now& n) { n.page = 1; n.take = Take::Written; }); put(L"14-story", [](Now& n) { n.page = 1; n.take = Take::Written; n.typing = true; n.story = L"Live Loops geöffnet, dann zehnmal mit der Taste V hin und her geschaltet.\nBeim elften Mal blieb das Bild stehen."; n.caret = n.story.size(); }); put(L"15-crashed", [](Now& n) { n.page = 1; n.take = Take::Written; n.crashed = true; });
	put(L"16-saved", [](Now& n) { n.page = 1; n.take = Take::Saved; n.saved = L"LogicBridge-Log 2026-12-29 18.50.zip"; }); put(L"17-settings", [](Now& n) { n.page = 2; }); put(L"18-language", [](Now& n) { n.page = 2; n.list = true; });
	for (auto& [name, now] : all) { Painter p; Ref<IWICBitmap> b; const UINT cx = UINT(W * scale), cy = UINT(H * scale); p.images->CreateBitmap(cx, cy, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnLoad, &b.p); ID2D1RenderTarget* rt = nullptr; if (f->CreateWicBitmapRenderTarget(b.p, D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT, D2D1::PixelFormat(), 96 * scale, 96 * scale), &rt) != S_OK) return false;
		p.target(rt); rt->Release(); p.n = &now; p.s = &now; p.settle(); p.still = true; rt->BeginDraw(); p.draw(now, 0); p.buttons.clear(); if (rt->EndDraw() != S_OK) return false; p.target(nullptr);
		Ref<IWICStream> o; p.images->CreateStream(&o.p); if (o->InitializeFromFilename((dir + L"\\" + kLanguages[language].locale + L"-" + name + L".png").c_str(), GENERIC_WRITE) != S_OK) return false; Ref<IWICBitmapEncoder> e; p.images->CreateEncoder(GUID_ContainerFormatPng, nullptr, &e.p); e->Initialize(o.p, WICBitmapEncoderNoCache); Ref<IWICBitmapFrameEncode> fr; e->CreateNewFrame(&fr.p, nullptr); fr->Initialize(nullptr); fr->SetSize(cx, cy); WICPixelFormatGUID k = GUID_WICPixelFormat32bppBGRA; fr->SetPixelFormat(&k); if (fr->WriteSource(b.p, nullptr) != S_OK || fr->Commit() != S_OK || e->Commit() != S_OK) return false; }
	return true;
}

// ---------------------------------------------------------------- the window
struct Window : seven::Counted<IDropTarget> {
	HWND h = nullptr; Now s; Painter p; Ref<ID2D1Factory1> d2d; std::unique_ptr<stage::Stage> rt; float scale = 1; mac::Place at; engine::Progress progress; std::atomic<bool>& stop = progress.stop; std::thread worker; bool closing = false; std::deque<wstring> queue; Ref<ITaskbarList3> bar;
	std::mutex lock; string naming; std::vector<mac::Package> added; mac::Trouble trouble = mac::Trouble::None; wstring where; std::atomic<int> done{0}, all{0}; wstring zipped; record::Recorder recorder; ULONGLONG lastBar = 0; int lastMarks = 0; bool marked = false, runningNow = false; ULONGLONG lastLook = 0;
	static constexpr UINT kAdded = WM_APP + 1, kLooked = WM_APP + 2, kSaved = WM_APP + 3; enum { Hot = 1 };
	Window() : Counted(__uuidof(IDropTarget)) {}
	wstring w(Word k) const { return say::kWords[k][s.language]; }
	const Words& t() const { return *kLanguages[s.language].words; }
	// ---- what is kept
	wstring notes() const { return at.data + L"\\manager.txt"; }
	string kept(const string& key) const { const string all = "\n" + engine::slurp(notes()); const size_t i = all.find("\n" + key + "="); return i == string::npos ? "" : all.substr(i + key.size() + 2, all.find('\n', i + 1) - i - key.size() - 2); }
	void keep() { try { engine::put(notes(), "language=" + engine::utf8(kLanguages[s.language].logic) + "\npictures=" + (s.pictures ? "1" : "0") + "\n"); } catch (const engine::Failure&) {} }
	// ---- the lists
	wstring reason(const mac::Package& q) const { if (q.good()) return L""; const std::pair<const char*, Word> k[] = {{"apple", say::apple}, {"guarded", say::guarded}, {"old", say::old}, {"crash", say::crash}, {"hangs", say::hangs}, {"refuses", say::refuses}, {"damaged", say::damagedText}}; for (auto& [n, v] : k) if (q.state == n) return w(v); return w(say::refuses) + (q.detail.empty() ? L"" : L" (" + engine::wide(q.detail) + L")"); }
	void lists() {
		s.mac.clear(); s.windows.clear(); s.sure = -1; for (auto& r : mac::all(at)) for (auto& q : r.packages) { Row o; o.id = q.id; o.file = q.file; o.good = q.good(); o.name = engine::wide(q.name.empty() ? engine::utf8(q.file) : q.name); o.under = engine::wide(q.maker) + (q.maker.empty() ? L"" : L"  ") + engine::wide(q.version); if (!o.good) o.under = o.why = reason(q); s.mac.push_back(o); }
		std::sort(s.mac.begin(), s.mac.end(), [](auto& a, auto& b) { return engine::lower(a.name) < engine::lower(b.name); }); const auto l = win::read(at); s.winKnown = l.known; s.winGood = l.good; for (auto& b : l.bad) { Row o; o.good = false; o.name = engine::wide(b.name) + (b.vendor.empty() ? L"" : L"  " + engine::wide(b.vendor)); o.under = o.why = engine::wide(b.why); o.file = b.path; s.windows.push_back(o); }
		const int n = int((s.kind ? s.windows : s.mac).size()); s.scroll = std::clamp(s.scroll, 0, std::max(0, n - Rows)); }
	void shell() { const wstring d = engine::known(FOLDERID_Desktop); s.icon = false; for (const wchar_t* n : engine::kLinks) s.icon |= engine::lower(engine::leadsTo(d + n)) == engine::lower(at.target + L"\\Logic Pro.exe"); s.own = engine::lower(engine::leadsTo(d + engine::kManagerLink)) == engine::lower(own()); s.projects = lb_project::Integrated(); }
	wstring own() const { return at.target + L"\\LogicBridge Manager.exe"; }
	// ---- dropping
	static std::vector<wstring> given(IDataObject* d) { FORMATETC f{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL}; STGMEDIUM m{}; std::vector<wstring> r; if (d->GetData(&f, &m) != S_OK) return r; HDROP list = (HDROP)m.hGlobal; for (UINT i = 0, all = DragQueryFileW(list, 0xFFFFFFFF, nullptr, 0); i < all; i++) { const UINT n = DragQueryFileW(list, i, nullptr, 0); wstring one(n, 0); DragQueryFileW(list, i, one.data(), n + 1); r.push_back(one); } ReleaseStgMedium(&m); return r; }
	bool files = false; bool free() const { return s.busy == Busy::None && s.take != Take::Run; }
	HRESULT __stdcall DragEnter(IDataObject* d, DWORD, POINTL, DWORD* e) override { files = free() && !given(d).empty(); s.over = files; *e = files ? DROPEFFECT_COPY : DROPEFFECT_NONE; return S_OK; }
	HRESULT __stdcall DragOver(DWORD, POINTL, DWORD* e) override { *e = files ? DROPEFFECT_COPY : DROPEFFECT_NONE; return S_OK; }
	HRESULT __stdcall DragLeave() override { s.over = files = false; return S_OK; }
	HRESULT __stdcall Drop(IDataObject* d, DWORD, POINTL, DWORD* e) override { *e = files ? DROPEFFECT_COPY : DROPEFFECT_NONE; s.over = false; if (files) for (auto& f : given(d)) queue.push_back(f); files = false; next(); return S_OK; }
	// ---- work beside the window, one after the other
	void join() { if (worker.joinable()) worker.join(); }
	void begin(Busy b) { join(); stop = false; progress.done = 0; progress.total = 1; progress.phase = 0; done = all = 0; s.busy = b; s.share = 0; s.told = false; s.name.clear(); { std::lock_guard l(lock); naming.clear(); } trouble = mac::Trouble::None; where.clear(); if (bar) bar->SetProgressState(h, TBPF_NORMAL); }
	void name(const string& n) { std::lock_guard l(lock); naming = n; }
	void next() {
		if (!free() || queue.empty()) return; const wstring path = queue.front(); queue.pop_front(); s.page = 0; s.kind = 0; begin(Busy::Read); s.name = engine::leaf(path); added.clear();
		worker = std::thread([this, path] { (void)CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED); try { added = mac::add(at, path, progress, [this](const string& n) { name(n); }).packages; } catch (const mac::Stop& e) { trouble = e.what; where = e.detail.empty() ? engine::leaf(path) : e.detail; } catch (const engine::Failure& e) { trouble = mac::Trouble::Write; where = e.detail; } catch (...) { trouble = mac::Trouble::Read; where = engine::leaf(path); } PostMessageW(h, kAdded, 0, 0); });
	}
	void again(const Row& r) { const wstring id = r.id, file = r.file; begin(Busy::Test); s.name = r.name; added.clear(); progress.phase = 1; worker = std::thread([this, id, file] { try { added = {mac::again(at, id, file, stop)}; } catch (const mac::Stop& e) { trouble = e.what; where = file; } catch (...) { trouble = mac::Trouble::Read; where = file; } PostMessageW(h, kAdded, 0, 0); }); }
	void look(const wstring& path) { if (!free()) return; if (mac::logicRuns(at)) { result(false, t().inUse, w(say::inUseText)); return; } begin(Busy::Windows); s.page = 0; s.kind = 1; worker = std::thread([this, path] { try { win::forget(at, path); win::look(at, stop, [this](int d, int a, const string& n) { done = d; all = a; name(n); }); } catch (...) {} PostMessageW(h, kLooked, 0, 0); }); }
	void result(bool fine, const wstring& head, const wstring& words) { s.page = 0; s.told = true; s.fine = fine; s.headline = head; s.words_ = words; }
	void ended() { join(); s.busy = Busy::None; if (bar) bar->SetProgressState(h, TBPF_NOPROGRESS); if (GetForegroundWindow() != h) { FLASHWINFO f{sizeof f, h, FLASHW_TRAY | FLASHW_TIMERNOFG, 0, 0}; FlashWindowEx(&f); } }
	void addedNow() {
		ended(); lists(); if (closing) { DestroyWindow(h); return; } using T = mac::Trouble; const bool runs = mac::logicRuns(at);
		if (trouble == T::Cancelled) { queue.clear(); return; }
		if (trouble != T::None) { switch (trouble) { case T::Nothing: result(false, w(say::nothing), filled(w(say::nothingText), where)); break; case T::Apple: { wstring n = where; const size_t d = n.find_last_of(L'.'); if (d != wstring::npos) n.resize(d); result(false, filled(w(say::bad), n), w(say::apple)); break; } case T::Program: result(false, w(say::program), filled(w(say::programText), where)); break; case T::Space: result(false, t().full, w(say::spaceText)); break; case T::Write: result(false, t().noWrite, w(say::spaceText)); break; case T::InUse: result(false, t().inUse, w(say::inUseText)); break; default: result(false, t().noRead, filled(t().noReadMore, where)); } return; }
		std::vector<const mac::Package*> good, bad; for (auto& q : added) (q.good() ? good : bad).push_back(&q); if (good.empty()) { result(false, filled(w(say::bad), engine::wide(bad.empty() ? "" : bad[0]->name)), bad.empty() ? L"" : reason(*bad[0])); return; }
		wstring text = filled(w(say::goodText), engine::wide(good[0]->maker.empty() ? good[0]->name : good[0]->maker)); if (runs) text += L"\n" + w(say::restart); for (auto* b : bad) text += L"\n" + filled(w(say::bad), engine::wide(b->name)); result(true, good.size() == 1 ? filled(w(say::good), engine::wide(good[0]->name)) : filled(w(say::goodMany), std::to_wstring(good.size())), text);
	}
	// ---- the log runner
	void recording() { if (!free()) return; s.told = false; recorder.at = at; recorder.options.pictures = s.pictures; if (!recorder.start()) { s.page = 1; return; } s.take = Take::Run; s.load.clear(); s.story.clear(); s.caret = 0; s.marks = s.hangs = s.seconds = 0; s.crashed = false; s.saved.clear(); lastMarks = 0; marked = false; RegisterHotKey(h, Hot, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'M'); }
	void mark() { if (s.take != Take::Run || recorder.phase != record::Phase::Running) return; recorder.mark(); marked = true; FLASHWINFO f{sizeof f, h, FLASHW_TRAY, 1, 0}; FlashWindowEx(&f); }
	void finish(bool byItself) { UnregisterHotKey(h, Hot); recorder.stop(); s.crashed = false; if (byItself) { std::lock_guard l(recorder.lock); for (auto& e : recorder.events) if (e.what.rfind("LOGIC HAS ENDED", 0) == 0) s.crashed = e.what.find("code 0 ") == string::npos; } s.take = Take::Written; s.typing = true; s.focus = None; if (byItself && GetForegroundWindow() != h) { FLASHWINFO f{sizeof f, h, FLASHW_TRAY | FLASHW_TIMERNOFG, 0, 0}; FlashWindowEx(&f); } }
	void save() { if (s.busy != Busy::None) return; begin(Busy::Log); s.typing = false; const string story = engine::utf8(s.story); recorder.at = at; worker = std::thread([this, story] { (void)CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED); try { zipped = recorder.save(story, engine::known(FOLDERID_Desktop)); } catch (...) { zipped.clear(); } PostMessageW(h, kSaved, 0, 0); }); }
	void savedNow() { ended(); if (closing) { DestroyWindow(h); return; } if (zipped.empty()) { s.take = recorder.when.empty() ? Take::Idle : Take::Written; result(false, t().noWrite, filled(t().noWriteMore, L"Desktop")); return; } s.saved = engine::leaf(zipped); s.take = Take::Saved; }
	void open(const wstring& what, const wchar_t* verb = nullptr) { ShellExecuteW(h, verb, what.c_str(), nullptr, nullptr, SW_SHOWNORMAL); }
	void view() { // the report as text, in Windows' own editor
		wchar_t d[MAX_PATH]; GetTempPathW(MAX_PATH, d); const wstring f = wstring(d) + L"LogicBridge-Log.txt"; try { engine::put(f, "\xEF\xBB\xBF" + recorder.report); open(f); } catch (const engine::Failure&) {} }
	wstring ask() { Ref<IFileOpenDialog> d; wstring r; if (CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&d.p)) != S_OK) return r; DWORD o; d->GetOptions(&o); d->SetOptions(o | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST); COMDLG_FILTERSPEC f[] = {{L"DMG, PKG, ZIP", L"*.dmg;*.pkg;*.mpkg;*.zip"}, {L"*.*", L"*.*"}}; d->SetFileTypes(2, f); if (d->Show(h) == S_OK) { Ref<IShellItem> i; PWSTR n = nullptr; if (d->GetResult(&i.p) == S_OK && i->GetDisplayName(SIGDN_FILESYSPATH, &n) == S_OK) r = n; CoTaskMemFree(n); } return r; }
	void act(int id) {
		const int was = s.sure; s.sure = -1; if (id != Story) s.typing = s.typing && id == 0; if (s.list && id < Pick0) { s.list = false; if (s.keys) s.focus = ui::Id(SetLanguage); return; }
		if (id >= Pick0) { s.language = id - Pick0; s.list = false; if (s.keys) s.focus = ui::Id(SetLanguage); keep(); lists(); return; }
		if (id >= WhyRow) { const auto& l = s.kind ? s.windows : s.mac; if (size_t(id - WhyRow) < l.size()) { const Row r = l[id - WhyRow]; const int kind = s.kind; result(false, filled(w(say::bad), r.name), r.why); s.kind = kind; } return; }
		if (id >= CheckRow) { const auto& l = s.kind ? s.windows : s.mac; if (size_t(id - CheckRow) < l.size()) { const Row r = l[id - CheckRow]; if (s.kind) look(r.file); else again(r); } return; }
		if (id >= RemoveRow) { const int i = id - RemoveRow; if (size_t(i) >= s.mac.size()) return; if (was != i) { s.sure = i; return; } const Row r = s.mac[i]; try { mac::remove(at, r.id, r.file); } catch (const mac::Stop&) { result(false, t().inUse, w(say::inUseText)); } catch (const engine::Failure&) {} lists(); return; }
		if (id >= Tab && id < Tab + 3) { if (s.busy == Busy::None) { s.page = id - Tab; s.told = false; if (s.page == 0) lists(); if (s.page == 2) shell(); if (s.page == 1 && s.take == Take::Written) s.typing = true; if (s.take == Take::Saved) s.take = Take::Idle; } return; }
		if (id == Kinds || id == Kinds + 1) { s.kind = id - Kinds; s.scroll = 0; s.told = false; lists(); return; }
		switch (id) {
		case ui::Close: close(); break; case Minimise: ShowWindow(h, SW_MINIMIZE); break; case ui::PickFile: if (const wstring f = ask(); !f.empty()) { queue.push_back(f); next(); } break; case Next: s.told = false; next(); break; case ui::Cancel: stop = true; break;
		case Start: recording(); break; case Last: if (free()) { if (record::sessions(at).empty()) result(false, w(say::recNothing), L""); else save(); } break; case Pictures: s.pictures = !s.pictures; keep(); break; case Mark: mark(); break; case Stop_: finish(false); break; case Save: save(); break; case Discard: s.take = Take::Idle; recorder.phase = record::Phase::Idle; recorder.session.clear(); recorder.events.clear(); recorder.samples.clear(); recorder.shots.clear(); recorder.when.clear(); break;
		case Show: { if (PIDLIST_ABSOLUTE i = ILCreateFromPathW(zipped.c_str())) { SHOpenFolderAndSelectItems(i, 0, nullptr, 0); ILFree(i); } break; } case View: view(); break; case Report: open(wstring(kPage) + L"/issues/new"); break; case Story: s.typing = true; break;
		case SetLanguage: s.list = true; if (s.keys) s.focus = ui::Id(Pick0 + s.language); break; case DesktopLogic: { const wstring d = engine::known(FOLDERID_Desktop), exe = at.target + L"\\Logic Pro.exe"; if (s.icon) engine::withdraw(d, exe); else engine::offer(d, exe); shell(); break; }
		case DesktopOwn: { const wstring d = engine::known(FOLDERID_Desktop); if (s.own) engine::withdrawManager(d, at.target); else engine::offerManager(d, at.target); shell(); break; }
		case SetProjects: { wstring line = L"\"" + at.target + L"\\Logic Pro.exe\" " + (s.projects ? L"--disintegrate" : L"--integrate"); s.projects = !s.projects; join(); worker = std::thread([this, line] { engine::run(line, at.target, 120000); }); break; }
		case CheckAll: look(L""); break; case Logs: engine::makeDirs(at.data + L"\\Logs"); open(at.data + L"\\Logs"); break; case Data: open(at.data); break; case Update: open(wstring(kPage) + L"/releases/latest"); break;
		}
	}
	void close() { if (s.busy != Busy::None) { closing = true; stop = true; return; } if (s.take == Take::Run) { finish(false); return; } /* (what was recorded is not thrown away by one click) */ DestroyWindow(h); }
	// ---- writing
	void insert(const wstring& x) { if (s.story.size() + x.size() > 6000) return; s.story.insert(s.caret, x); s.caret += x.size(); }
	void write(wchar_t c) { if (c == L'\r') c = L'\n'; if (c >= 32 || c == L'\n') insert(wstring(1, c)); }
	size_t back(size_t i) const { if (!i) return 0; i--; if (i && IS_LOW_SURROGATE(s.story[i]) && IS_HIGH_SURROGATE(s.story[i - 1])) i--; return i; }
	size_t on(size_t i) const { if (i >= s.story.size()) return s.story.size(); i++; if (i < s.story.size() && IS_LOW_SURROGATE(s.story[i]) && IS_HIGH_SURROGATE(s.story[i - 1])) i++; return i; }
	size_t place(float x, float y) const { if (s.story.empty() || !p.storyText) return 0; BOOL after = FALSE, inside = FALSE; DWRITE_HIT_TEST_METRICS m{}; p.storyText->HitTestPoint(x, y, &after, &inside, &m); return std::min(s.story.size(), size_t(m.textPosition + (after ? m.length : 0))); }
	bool key(WPARAM k) { // in the field for the story
		if (GetKeyState(VK_CONTROL) < 0 && k == 'V') { if (OpenClipboard(h)) { if (HANDLE d = GetClipboardData(CF_UNICODETEXT)) if (const wchar_t* c = (const wchar_t*)GlobalLock(d)) { wstring x; for (; *c; c++) if (*c != L'\r' && (*c >= 32 || *c == L'\n')) x += *c; GlobalUnlock(d); insert(x.substr(0, 6000 - s.story.size())); } CloseClipboard(); } return true; }
		float cx = 0, cy = 0; DWRITE_HIT_TEST_METRICS m{}; if (p.storyText && !s.story.empty()) p.storyText->HitTestTextPosition(UINT32(std::min(s.caret, s.story.size() - 1)), s.caret >= s.story.size(), &cx, &cy, &m);
		switch (k) { case VK_BACK: if (s.caret) { const size_t b = back(s.caret); s.story.erase(b, s.caret - b); s.caret = b; } return true; case VK_DELETE: s.story.erase(s.caret, on(s.caret) - s.caret); return true; case VK_LEFT: s.caret = back(s.caret); return true; case VK_RIGHT: s.caret = on(s.caret); return true; case VK_HOME: s.caret = place(0, cy + 5); return true; case VK_END: s.caret = place(5000, cy + 5); return true; case VK_UP: s.caret = place(cx, cy - 10); return true; case VK_DOWN: s.caret = place(cx, cy + 36); return true; case VK_ESCAPE: s.typing = false; return true; } return false; }
	// ---- the window itself
	int rim() const { return int(stage::Stage::rim(scale)); } int wide() const { return int(UINT(W * scale + .5f) + 2 * stage::Stage::rim(scale)); } int high() const { return int(UINT(H * scale + .5f) + 2 * stage::Stage::rim(scale)); }
	void size() { p.target(nullptr); p.storyText = {}; rt.reset(); }
	void fit(bool centre) { MONITORINFO m{sizeof m}; GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m); const float aw = float(m.rcWork.right - m.rcWork.left), ah = float(m.rcWork.bottom - m.rcWork.top); scale = std::min({GetDpiForWindow(h) / 96.f, aw / (W + 24), ah / (H + 24)}); const int cx = wide(), cy = high(); RECT r; GetWindowRect(h, &r); SetWindowPos(h, nullptr, centre ? m.rcWork.left + int(aw - cx) / 2 : r.left, centre ? m.rcWork.top + int(ah - cy) / 2 : r.top, cx, cy, SWP_NOZORDER | SWP_NOACTIVATE); size(); }
	void tab(int by) { std::vector<ui::Id> ids; for (auto& b : p.buttons) if (b.id != ui::Close && b.id != ui::Id(Minimise)) ids.push_back(b.id); if (!s.list) { ids.push_back(ui::Id(Minimise)); ids.push_back(ui::Close); } if (ids.empty()) return; auto i = std::find(ids.begin(), ids.end(), s.focus); const int n = int(ids.size()); s.focus = ids[i == ids.end() ? (by > 0 ? 0 : n - 1) : (int(i - ids.begin()) + by + n) % n]; s.keys = true; s.typing = s.focus == ui::Id(Story); }
	void tick() {
		const ULONGLONG now = GetTickCount64();
		if (s.busy != Busy::None) { { std::lock_guard l(lock); if (!naming.empty()) { string n = naming; while (!n.empty() && (unsigned char)n.back() <= 32) n.pop_back(); if (const size_t c = n.find(": "); c != string::npos && s.busy != Busy::Windows) n.erase(0, c + 2); /* (maker: name) */ s.name = engine::wide(n); } } if (s.busy == Busy::Read && progress.phase == 1) s.busy = Busy::Test; const double read = progress.share(); double share = s.busy == Busy::Read ? read * .7 : s.busy == Busy::Test ? std::min(.98, std::max(s.share, .7) + .0004) : s.busy == Busy::Windows ? (all ? double(done) / all : 0) : .5; s.share = std::max(s.share, share); if (bar) bar->SetProgressValue(h, ULONGLONG(s.share * 1000), 1000); }
		if (s.take == Take::Run) { const auto phase = recorder.phase.load(); s.waits = phase == record::Phase::Starting; s.answers = recorder.answers; s.seconds = recorder.seconds; s.marks = recorder.marks; s.hangs = recorder.hangs; s.cpu = recorder.cpu; s.memory = recorder.memory; if (now - lastBar > 500) { lastBar = now; Bar b; b.level = float(std::min(1.0, std::sqrt(std::max(0.0, s.cpu) / 100))); b.mark = marked; marked = false; s.load.push_back(b); if (s.load.size() > 108) s.load.pop_front(); } if (phase == record::Phase::Ended) finish(true); }
		else if (now - lastLook > 2000) { lastLook = now; s.runs = s.page == 1 && s.take == Take::Idle && record::logicProcess(at) != 0; }
	}
	void paint(float dt) { if (!rt) { rt = std::make_unique<stage::Stage>(); if (!rt->open(d2d.p, h, UINT(W * scale + .5f), UINT(H * scale + .5f), scale)) { rt.reset(); Sleep(50); return; } p.target(rt->dc.p); } if (!rt->paint([&] { p.draw(s, dt); })) size(); }
	LRESULT message(UINT m, WPARAM wp, LPARAM l) {
		auto spot = [&] { return Point2F((GET_X_LPARAM(l) - rim()) / scale, (GET_Y_LPARAM(l) - rim()) / scale); };
		switch (m) {
		case WM_GETMINMAXINFO: { auto* i = (MINMAXINFO*)l; i->ptMinTrackSize = i->ptMaxTrackSize = {long(wide()), long(high())}; return 0; } case WM_NCCALCSIZE: return 0; case WM_ERASEBKGND: return 1; case WM_PAINT: ValidateRect(h, nullptr); return 0;
		case WM_NCHITTEST: { POINT c{GET_X_LPARAM(l), GET_Y_LPARAM(l)}; ScreenToClient(h, &c); c.x -= rim(); c.y -= rim(); if (c.x < 0 || c.y < 0 || c.x >= W * scale || c.y >= H * scale) return HTTRANSPARENT; return c.y < 48 * scale && p.at(c.x / scale, c.y / scale) == None ? HTCAPTION : HTCLIENT; }
		case WM_MOUSEMOVE: { const auto c = spot(); s.hover = p.at(c.x, c.y); TRACKMOUSEEVENT e{sizeof e, TME_LEAVE, h, 0}; TrackMouseEvent(&e); return 0; } case WM_MOUSELEAVE: s.hover = None; return 0;
		case WM_LBUTTONDOWN: { const auto c = spot(); s.keys = false; s.hover = s.down = p.at(c.x, c.y); if (s.list && s.down == None) s.list = false; if (s.down == None) s.typing = false; SetCapture(h); return 0; }
		case WM_LBUTTONUP: { const auto c = spot(); const ui::Id id = p.at(c.x, c.y); const bool same = id != None && id == s.down; s.down = None; ReleaseCapture(); if (same) act(id); if (same && id == ui::Id(Story)) s.caret = place(c.x - p.field.left - 22, c.y - p.field.top - 18 + p.storyScroll); return 0; } case WM_CAPTURECHANGED: s.down = None; return 0;
		case WM_MOUSEWHEEL: { const int n = int((s.kind ? s.windows : s.mac).size()); if (s.page == 0 && s.busy == Busy::None) s.scroll = std::clamp(s.scroll - GET_WHEEL_DELTA_WPARAM(wp) / WHEEL_DELTA, 0, std::max(0, n - Rows)); return 0; }
		case WM_SETCURSOR: if (LOWORD(l) == HTCLIENT) { SetCursor(LoadCursorW(nullptr, s.hover == ui::Id(Story) ? IDC_IBEAM : s.hover != None && s.hover != ui::Close && s.hover != ui::Id(Minimise) ? IDC_HAND : IDC_ARROW)); return TRUE; } break;
		case WM_CHAR: if (s.typing && s.page == 1 && s.take == Take::Written && s.busy == Busy::None && (wp >= 32 || wp == 13)) { write(wchar_t(wp)); } return 0;
		case WM_IME_STARTCOMPOSITION: if (HIMC c = ImmGetContext(h)) { COMPOSITIONFORM f{CFS_POINT, {long((p.field.left + 22) * scale) + rim(), long((p.field.top + 20) * scale) + rim()}, {}}; ImmSetCompositionWindow(c, &f); ImmReleaseContext(h, c); } break;
		case WM_KEYDOWN: if (s.typing && s.page == 1 && s.take == Take::Written && wp != VK_TAB) { key(wp); return 0; } if (wp == VK_TAB) tab(GetKeyState(VK_SHIFT) < 0 ? -1 : 1); else if (wp == VK_DOWN && s.list) tab(1); else if (wp == VK_UP && s.list) tab(-1); else if (wp == VK_ESCAPE && s.list) s.list = false; else if ((wp == VK_RETURN || wp == VK_SPACE) && s.keys && s.focus != None) { for (auto& b : p.buttons) if (b.id == s.focus) { act(s.focus); break; } } return 0;
		case WM_HOTKEY: mark(); return 0; case WM_COPYDATA: { const auto* d = (const COPYDATASTRUCT*)l; if (d->dwData == 1 && d->cbData >= 2) { queue.push_back(wstring((const wchar_t*)d->lpData, d->cbData / 2)); next(); } return TRUE; }
		case kAdded: addedNow(); return 0; case kLooked: ended(); lists(); if (closing) DestroyWindow(h); return 0; case kSaved: savedNow(); return 0;
		case WM_DPICHANGED: { const RECT* r = (const RECT*)l; SetWindowPos(h, nullptr, r->left, r->top, 0, 0, SWP_NOSIZE | SWP_NOZORDER); fit(false); return 0; } case WM_CLOSE: close(); return 0; case WM_DESTROY: stop = true; join(); RevokeDragDrop(h); PostQuitMessage(0); return 0;
		}
		return DefWindowProcW(h, m, wp, l);
	}
	static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) { if (m == WM_NCCREATE) { auto* o = (Window*)((CREATESTRUCTW*)l)->lpCreateParams; o->h = h; SetWindowLongPtrW(h, GWLP_USERDATA, (LONG_PTR)o); } auto* o = (Window*)GetWindowLongPtrW(h, GWLP_USERDATA); return o ? o->message(m, w, l) : DefWindowProcW(h, m, w, l); }
	int show(const mac::Place& where_, const std::vector<wstring>& first) {
		at = where_; SetEnvironmentVariableW(L"LB_DATA_HOME", at.data.c_str()); const string tongue = kept("language").empty() ? engine::noted(at.target, "language") : kept("language"); s.language = systemLanguage(); for (int i = 0; i < 10; i++) if (engine::wide(tongue) == kLanguages[i].logic) s.language = i; s.pictures = kept("pictures") == "1"; mac::restore(at); lists(); shell();
		(void)D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &d2d.p); BOOL moves = TRUE; SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &moves, 0); p.still = !moves; WNDCLASSEXW c{sizeof c}; c.lpfnWndProc = proc; c.hInstance = GetModuleHandleW(nullptr); c.lpszClassName = L"LogicBridgeManager"; c.hIcon = (HICON)LoadImageW(c.hInstance, MAKEINTRESOURCEW(1), IMAGE_ICON, 48, 48, 0); c.hIconSm = (HICON)LoadImageW(c.hInstance, MAKEINTRESOURCEW(1), IMAGE_ICON, 16, 16, 0); RegisterClassExW(&c);
		CreateWindowExW(WS_EX_APPWINDOW | WS_EX_NOREDIRECTIONBITMAP, c.lpszClassName, L"LogicBridge Manager", WS_POPUP | WS_SYSMENU | WS_MINIMIZEBOX, CW_USEDEFAULT, 0, 1080, 680, nullptr, nullptr, c.hInstance, this); if (!h) return 1; const DWORD own_ = 1 /* DWMWCP_DONOTROUND: the corners are part of the picture */; DwmSetWindowAttribute(h, 33, &own_, sizeof own_);
		fit(true); RegisterDragDrop(h, this); (void)CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&bar.p)); p.n = &s; p.s = &s; p.settle(); paint(0); ShowWindow(h, SW_SHOWNORMAL); SetForegroundWindow(h); for (auto& f : first) queue.push_back(f); next();
		LARGE_INTEGER hz, last, now; QueryPerformanceFrequency(&hz); QueryPerformanceCounter(&last);
		for (MSG m;;) {
			while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { if (m.message == WM_QUIT) return int(m.wParam); TranslateMessage(&m); DispatchMessageW(&m); }
			tick(); if (IsIconic(h)) { MsgWaitForMultipleObjects(0, nullptr, FALSE, 200, QS_ALLINPUT); QueryPerformanceCounter(&last); continue; }
			// (while Logic plays, this window draws no more often than it has to)
			if (s.take == Take::Run && GetForegroundWindow() != h) MsgWaitForMultipleObjects(0, nullptr, FALSE, 200, QS_ALLINPUT);
			QueryPerformanceCounter(&now); const float dt = std::min(.1f, float(now.QuadPart - last.QuadPart) / hz.QuadPart); last = now; s.t += dt; paint(dt);
		}
	}
};
}
