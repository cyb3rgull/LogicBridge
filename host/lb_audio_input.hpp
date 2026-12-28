#pragma once
// LogicBridge: the recording side of the host's audio layer (R550), next to lb_audio.hpp.
//
// An InputSource brings frames of a device (shared or exclusive WASAPI, ASIO; lb_audio.hpp). Its frames go into
// a ring buffer and are read by the guest's IO thread ("Pro Audio"), the same thread that serves the output, once per IO cycle: no second real-time
// thread, no lock.
//
// Two devices have two clocks. Every packet comes with the time at which its first frame was recorded; from those times the Follower knows
// which frame the input records at any instant, and it reads so that the frame it hands out was recorded a constant time before the output's cycle.
// Where both sides run from one clock (one interface) that is a plain copy, bit for bit. Where they drift apart, the reading follows by resampling
// (32 tap windowed sinc), a few millionths faster or slower. The constant delay is told to the guest, which puts it into the time stamps.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <vector>
namespace lb_audio {

class Follower {
public:
	static constexpr int kTaps = 32, kPhases = 512;
	// `margin`: seconds of room for packets that come late, until more is known
	// `ratio`: the input's frames per frame that is handed out, where the device has another rate than the client (`rate` is the device's)
	Follower(double rate, std::uint32_t channels, std::uint32_t frames, double margin = 0.0015, double ratio = 1) : rate_(rate), channels_(channels), frames_(frames), ratio_(ratio), span_(frames * ratio)
	{
		if (ratio != 1) taps_ = static_cast<int>(std::ceil(32 * (std::max)(1.0, ratio))) * 2;
		size_ = 1; while (size_ < static_cast<std::uint64_t>(rate) + 8ull * static_cast<std::uint64_t>(span_ + 1)) size_ <<= 1; // (more than a second)
		ring_.assign(static_cast<std::size_t>(size_ * channels), 0.0f);
		margin_ = rate * margin;
		MakeTable();
	}
	// `at`: when the first frame was recorded (ns), 0: not known
	void Push(const float* data, std::uint32_t frames, double at)
	{
		if (at > 0) {
			const double measured = at - static_cast<double>(written_) * 1e9 / rate_;
			if (packets_ == 0) zero_ = measured;
			else if (std::fabs(measured - zero_) > 2e7) { zero_ = measured; creep_ = 0; packets_ = 0; Prime(); ++resets_; } // (the device left something out)
			else { // (followed with its speed: a clock that runs a little fast would else always be seen a little late)
				zero_ += creep_; const double error = measured - zero_;
				if (packets_ < 32) zero_ += error / static_cast<double>(packets_ + 1); else { zero_ += error * 0.03; creep_ += error * 0.0003; }
			}
			++packets_;
		}
		for (std::uint32_t done = 0; done < frames;) {
			const std::uint64_t place = written_ & (size_ - 1);
			const std::uint32_t n = static_cast<std::uint32_t>((std::min)(static_cast<std::uint64_t>(frames - done), size_ - place));
			if (data) std::memcpy(&ring_[place * channels_], data + static_cast<std::size_t>(done) * channels_, static_cast<std::size_t>(n) * channels_ * 4);
			else std::memset(&ring_[place * channels_], 0, static_cast<std::size_t>(n) * channels_ * 4);
			written_ += n; done += n;
		}
	}
	// The frames for the cycle whose time is `now` (ns, from the output's clock). False: silence, the input is not there (yet).
	bool Pull(double now, float* out)
	{
		const std::size_t bytes = static_cast<std::size_t>(frames_) * channels_ * 4;
		if (packets_ < 4) { std::memset(out, 0, bytes); return false; }
		const double recorded = (now - zero_) * rate_ / 1e9; // the frame that is recorded at `now`
		if (!ready_) { // how far what has arrived lies behind that, at worst
			const double behind = recorded - static_cast<double>(written_);
			if (seen_ == 0 || behind > worst_) worst_ = behind;
			seen_ += span_;
			if (seen_ < rate_ * 0.25) { std::memset(out, 0, bytes); return false; }
			delay_ = (std::max)(std::ceil(worst_ + span_ + taps_ / 2 + margin_), least_);
			at_ = static_cast<std::uint64_t>((std::max)(0.0, std::floor(recorded - delay_ + 0.5))); part_ = 0; delay_ = recorded - static_cast<double>(at_);
			ready_ = true; engaged_ = false; pace_ = 0;
		}
		const double error = recorded - delay_ - (static_cast<double>(at_) + part_); // > 0: the reading is behind
		if (std::fabs(error) > rate_ * 0.02) { Prime(); ++resets_; std::memset(out, 0, bytes); return false; }
		smooth_ += (error - smooth_) * (std::min)(1.0, span_ / (rate_ * 0.5));
		if (!engaged_ && std::fabs(smooth_) > 2.0) engaged_ = true;
		double step = ratio_;
		if (engaged_) {
			const double seconds = span_ / rate_;
			pace_ = std::clamp(pace_ + smooth_ * seconds * 0.02 / rate_, -0.002, 0.002);   // the drift itself
			step = ratio_ * (1 + std::clamp(pace_ + smooth_ * 0.25 / rate_, -0.004, 0.004));
		}
		const double end = static_cast<double>(at_) + part_ + step * frames_ + taps_ / 2;
		if (end > static_cast<double>(written_)) { // it came too late
			++underruns_;
			if (recorded - late_ > rate_ * 10) lates_ = 0;
			if (recorded - late_ > span_ * 1.5) { ++lates_; lateFrom_ = recorded; } // (one after the other: the same one)
			else if (recorded - lateFrom_ > rate_ * 0.5) lates_ = kLates;
			late_ = recorded;
			if (lates_ < kLates) { // a hiccup of the system: this cycle is silent, the place of all that follows stays as the client knows it
				part_ += step * frames_; const double whole = std::floor(part_); at_ += static_cast<std::uint64_t>(whole); part_ -= whole;
				std::memset(out, 0, bytes); return false;
			}
			lates_ = 0; late_ = lateFrom_ = -1e18; // again and again: more room from now on
			margin_ = (std::min)(margin_ * 1.5 + 32, rate_ * 0.05); Prime(); std::memset(out, 0, bytes); return false;
		}
		if (written_ - at_ > size_ - static_cast<std::uint64_t>(span_ + 1)) { Prime(); ++resets_; std::memset(out, 0, bytes); return false; }
		if (step == 1 && part_ == 0) {
			for (std::uint32_t done = 0; done < frames_;) {
				const std::uint64_t place = (at_ + done) & (size_ - 1);
				const std::uint32_t n = static_cast<std::uint32_t>((std::min)(static_cast<std::uint64_t>(frames_ - done), size_ - place));
				std::memcpy(out + static_cast<std::size_t>(done) * channels_, &ring_[place * channels_], static_cast<std::size_t>(n) * channels_ * 4); done += n;
			}
			at_ += frames_;
			return true;
		}
		for (std::uint32_t i = 0; i < frames_; ++i) {
			Frame(out + static_cast<std::size_t>(i) * channels_);
			part_ += step; const double whole = std::floor(part_); at_ += static_cast<std::uint64_t>(whole); part_ -= whole;
		}
		return true;
	}
	double Delay() const { return (ready_ ? delay_ : least_) / ratio_; } // the client's frames from the recording of a frame to `now` of its cycle
	// The delay is this one when the input keeps to what it promises: the same at every start, and known before the first frame.
	void Least(double frames) { least_ = std::ceil(frames); }
	bool Grown() const { return ready_ && delay_ > least_ + 1; } // it needed more room than it had promised
	double Behind(double now) const { return (now - zero_) * rate_ / 1e9 - static_cast<double>(written_); } // how far what has arrived lies behind (tests)
	int Taps() const { return taps_; }
	bool Ready() const { return ready_; }
	bool Engaged() const { return engaged_; }
	double Pace() const { return pace_; }
	std::uint64_t Underruns() const { return underruns_; }
	std::uint64_t Resets() const { return resets_; }
	std::uint64_t Written() const { return written_; }
private:
	void Prime() { ready_ = false; seen_ = 0; smooth_ = 0; }
	static double Bessel(double x) { double sum = 1, term = 1; for (int k = 1; k < 40; ++k) { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; } return sum; }
	void MakeTable()
	{
		const double pi = 3.14159265358979323846, beta = 10.0, half = taps_ / 2, cut = ratio_ == 1 ? 1 : (std::min)(1.0, 1 / ratio_) * 0.97;
		table_.resize(static_cast<std::size_t>(kPhases + 1) * taps_);
		for (int p = 0; p <= kPhases; ++p) {
			double sum = 0; const double shift = static_cast<double>(p) / kPhases;
			for (int t = 0; t < taps_; ++t) {
				const double x = t - (half - 1) - shift, w = x / half;
				const double v = (std::fabs(x) < 1e-12 ? 1.0 : std::sin(pi * x * cut) / (pi * x * cut)) * (std::fabs(w) >= 1 ? 0.0 : Bessel(beta * std::sqrt(1 - w * w)) / Bessel(beta));
				table_[static_cast<std::size_t>(p) * taps_ + t] = static_cast<float>(v); sum += v;
			}
			for (int t = 0; t < taps_; ++t) table_[static_cast<std::size_t>(p) * taps_ + t] = static_cast<float>(table_[static_cast<std::size_t>(p) * taps_ + t] / sum);
		}
	}
	void Frame(float* out) const
	{
		const double where = part_ * kPhases; const int p = static_cast<int>(where); const float mix = static_cast<float>(where - p);
		const float* a = &table_[static_cast<std::size_t>(p) * taps_]; const float* b = a + taps_;
		for (std::uint32_t c = 0; c < channels_; ++c) out[c] = 0;
		for (int t = 0; t < taps_; ++t) {
			const float k = a[t] + (b[t] - a[t]) * mix;
			const std::uint64_t n = at_ + static_cast<std::uint64_t>(t) - (taps_ / 2 - 1); // (before the first frame: the ring is empty there)
			const float* in = &ring_[(n & (size_ - 1)) * channels_];
			for (std::uint32_t c = 0; c < channels_; ++c) out[c] += k * in[c];
		}
	}
	double rate_; std::uint32_t channels_, frames_;
	double ratio_, span_; int taps_ = kTaps;      // span: the input's frames per cycle
	std::vector<float> ring_, table_; std::uint64_t size_ = 0, written_ = 0, packets_ = 0;
	double zero_ = 0, creep_ = 0;                 // when frame 0 was recorded, counted back from the latest packet at the nominal rate; its change per packet
	bool ready_ = false, engaged_ = false;
	double seen_ = 0, worst_ = 0, delay_ = 0, least_ = 0, margin_ = 0, smooth_ = 0, pace_ = 0;
	std::uint64_t at_ = 0; double part_ = 0;      // where the reading is
	std::uint64_t underruns_ = 0, resets_ = 0;
	static constexpr int kLates = 4;              // so many times late within ten seconds of each other: not a hiccup
	double late_ = -1e18, lateFrom_ = -1e18; int lates_ = 0;
};
}
