// LogicBridge: a device that does not know the client's rate (R558; included by lb_audio.hpp, within lb_audio).
//
// Windows itself converts in shared mode. In exclusive mode and with ASIO many devices know one or two rates only (monitors and headsets often just 48000 Hz),
// and a project in another rate would play too fast or too slow. Then the stream runs in the nearest rate the device has, and what the client writes is
// converted here, cycle by cycle, by a windowed sinc with exactly the positions of the ratio of both rates. Where the device knows the rate nothing of this happens.
inline constexpr double kRates[] = {44100, 48000, 88200, 96000, 176400, 192000}; // the bits of `rates`
inline std::vector<double> RatesFor(double rate) // in the order in which they are tried: the rate itself, the higher ones, the lower ones
{
	std::vector<double> all{rate};
	for (double r : kRates) if (r > rate) all.push_back(r);
	for (int i = 5; i >= 0; --i) if (kRates[i] < rate) all.push_back(kRates[i]);
	return all;
}
class RateChange {
public:
	static std::uint32_t Most(std::uint32_t frames, double from, double to) { return static_cast<std::uint32_t>(std::ceil(frames * to / from - 1e-9)); }
	RateChange(double from, double to, std::uint32_t channels, std::uint32_t frames) : frames(frames), channels_(channels)
	{
		std::uint32_t a = static_cast<std::uint32_t>(to), b = static_cast<std::uint32_t>(from); while (b != 0) { const std::uint32_t t = a % b; a = b; b = t; }
		up_ = static_cast<std::uint32_t>(to) / a; down_ = static_cast<std::uint32_t>(from) / a;
		const double narrow = (std::min)(1.0, to / from), cut = narrow * 0.97, pi = 3.14159265358979323846; half = static_cast<std::uint32_t>(std::ceil(32 / narrow)); taps_ = half * 2;
		auto bessel = [](double x) { double sum = 1, term = 1; for (int k = 1; k < 40; ++k) { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; } return sum; };
		table_.resize(static_cast<std::size_t>(up_) * taps_);
		for (std::uint32_t p = 0; p < up_; ++p) {
			double sum = 0; float* row = &table_[static_cast<std::size_t>(p) * taps_];
			for (std::uint32_t t = 0; t < taps_; ++t) {
				const double x = t - (half - 1.0) - static_cast<double>(p) / up_, w = x / half, s = pi * x * cut;
				const double v = (std::fabs(s) < 1e-12 ? 1.0 : std::sin(s) / s) * (std::fabs(w) >= 1 ? 0.0 : bessel(8.0 * std::sqrt(1 - w * w))); row[t] = static_cast<float>(v); sum += v;
			}
			for (std::uint32_t t = 0; t < taps_; ++t) row[t] = static_cast<float>(row[t] / sum);
		}
		kept_.assign(static_cast<std::size_t>(taps_ - 1 + frames) * channels, 0.0f); made.assign(static_cast<std::size_t>(Most(frames, from, to) + 1) * channels, 0.0f);
	}
	float* Input() { return &kept_[static_cast<std::size_t>(taps_ - 1) * channels_]; } // where the client writes its cycle
	std::uint32_t Run() // converts it into `made`; the frames there. Every sound comes `half` of the client's frames later.
	{
		std::uint32_t n = 0;
		for (; place_ < frames; ++n) {
			const float* row = &table_[static_cast<std::size_t>(phase_) * taps_]; const float* in = &kept_[static_cast<std::size_t>(place_) * channels_]; float* out = &made[static_cast<std::size_t>(n) * channels_];
			for (std::uint32_t c = 0; c < channels_; ++c) out[c] = 0;
			if (channels_ == 2) { float l = 0, r = 0; for (std::uint32_t t = 0; t < taps_; ++t) { l += row[t] * in[t * 2]; r += row[t] * in[t * 2 + 1]; } out[0] = l; out[1] = r; }
			else for (std::uint32_t t = 0; t < taps_; ++t, in += channels_) for (std::uint32_t c = 0; c < channels_; ++c) out[c] += row[t] * in[c];
			phase_ += down_; place_ += phase_ / up_; phase_ %= up_;
		}
		place_ -= frames; std::memmove(kept_.data(), &kept_[static_cast<std::size_t>(frames) * channels_], static_cast<std::size_t>(taps_ - 1) * channels_ * 4);
		return n;
	}
	const std::uint32_t frames; std::uint32_t half = 0; std::vector<float> made;
private:
	std::uint32_t channels_, up_ = 1, down_ = 1, taps_ = 0, phase_ = 0, place_ = 0; std::vector<float> table_, kept_;
};
