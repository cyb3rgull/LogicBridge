#pragma once
// LogicBridge: sample formats of devices that take their own format (exclusive WASAPI, ASIO), to and from the client's 32 bit float (R558).
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>
namespace lb_audio {

// Little endian. Int32 is left aligned, whatever number of its bits the device uses; Int32Low* hold their value in the low bits (an ASIO speciality).
enum class Sample : std::uint32_t { None, Float32, Float64, Int16, Int24, Int32, Int32Low16, Int32Low18, Int32Low20, Int32Low24 };
inline std::uint32_t SampleBytes(Sample s) { return s == Sample::None ? 0 : s == Sample::Float64 ? 8 : s == Sample::Int16 ? 2 : s == Sample::Int24 ? 3 : 4; }
inline const char* SampleName(Sample s)
{
	static const char* const names[] = {"none", "float32", "float64", "int16", "int24", "int32", "int32low16", "int32low18", "int32low20", "int32low24"};
	return names[static_cast<std::uint32_t>(s)];
}
// `scale`: 2^(bits - 1). Full scale does not wrap around, and what is not a number becomes silence.
inline std::int32_t ToInt(float v, double scale)
{
	const double x = static_cast<double>(v) * scale;
	if (x >= scale - 1) return static_cast<std::int32_t>(scale - 1);
	if (x <= -scale) return static_cast<std::int32_t>(-scale);
	return x == x ? static_cast<std::int32_t>(std::lrint(x)) : 0;
}
// n samples; the steps count samples (channels of an interleaved buffer)
inline void PutSamples(Sample to, void* out, std::size_t outStep, const float* in, std::size_t inStep, std::size_t n)
{
	auto ints = [&](double scale) { auto* o = static_cast<std::int32_t*>(out); for (std::size_t i = 0; i < n; ++i) o[i * outStep] = ToInt(in[i * inStep], scale); };
	switch (to) {
	case Sample::Float32: { auto* o = static_cast<float*>(out); for (std::size_t i = 0; i < n; ++i) o[i * outStep] = in[i * inStep]; break; }
	case Sample::Float64: { auto* o = static_cast<double*>(out); for (std::size_t i = 0; i < n; ++i) o[i * outStep] = in[i * inStep]; break; }
	case Sample::Int16: { auto* o = static_cast<std::int16_t*>(out); for (std::size_t i = 0; i < n; ++i) o[i * outStep] = static_cast<std::int16_t>(ToInt(in[i * inStep], 32768)); break; }
	case Sample::Int24: {
		auto* o = static_cast<std::uint8_t*>(out);
		for (std::size_t i = 0; i < n; ++i) { const std::int32_t v = ToInt(in[i * inStep], 8388608); std::uint8_t* p = o + i * outStep * 3; p[0] = static_cast<std::uint8_t>(v); p[1] = static_cast<std::uint8_t>(v >> 8); p[2] = static_cast<std::uint8_t>(v >> 16); }
		break;
	}
	case Sample::Int32: ints(2147483648.0); break;
	case Sample::Int32Low16: ints(32768); break;
	case Sample::Int32Low18: ints(131072); break;
	case Sample::Int32Low20: ints(524288); break;
	case Sample::Int32Low24: ints(8388608); break;
	case Sample::None: break;
	}
}
inline void GetSamples(Sample from, const void* in, std::size_t inStep, float* out, std::size_t outStep, std::size_t n)
{
	auto ints = [&](double scale) { auto* p = static_cast<const std::int32_t*>(in); for (std::size_t i = 0; i < n; ++i) out[i * outStep] = static_cast<float>(p[i * inStep] / scale); };
	switch (from) {
	case Sample::Float32: { auto* p = static_cast<const float*>(in); for (std::size_t i = 0; i < n; ++i) out[i * outStep] = p[i * inStep]; break; }
	case Sample::Float64: { auto* p = static_cast<const double*>(in); for (std::size_t i = 0; i < n; ++i) out[i * outStep] = static_cast<float>(p[i * inStep]); break; }
	case Sample::Int16: { auto* p = static_cast<const std::int16_t*>(in); for (std::size_t i = 0; i < n; ++i) out[i * outStep] = p[i * inStep] / 32768.0f; break; }
	case Sample::Int24: {
		auto* b = static_cast<const std::uint8_t*>(in);
		for (std::size_t i = 0; i < n; ++i) { const std::uint8_t* p = b + i * inStep * 3; out[i * outStep] = static_cast<float>(static_cast<std::int32_t>(static_cast<std::uint32_t>(p[0]) << 8 | static_cast<std::uint32_t>(p[1]) << 16 | static_cast<std::uint32_t>(p[2]) << 24) >> 8) / 8388608.0f; }
		break;
	}
	case Sample::Int32: ints(2147483648.0); break;
	case Sample::Int32Low16: ints(32768); break;
	case Sample::Int32Low18: ints(131072); break;
	case Sample::Int32Low20: ints(524288); break;
	case Sample::Int32Low24: ints(8388608); break;
	case Sample::None: for (std::size_t i = 0; i < n; ++i) out[i * outStep] = 0; break;
	}
}

// Interleaved frames by their number in the stream. One thread writes, one reads; they tell each other what is there with a counter of their own.
class FrameRing {
public:
	void Shape(std::size_t frames, std::uint32_t channels) { size_ = 1; while (size_ < frames) size_ <<= 1; channels_ = channels; data_.assign(size_ * channels, 0.0f); }
	std::size_t Size() const { return size_; }
	void Write(std::uint64_t at, const float* in, std::size_t n) { Each(at, n, [&](float* here, std::size_t done, std::size_t count) { std::memcpy(here, in + done * channels_, count * channels_ * 4); }); }
	void Read(std::uint64_t at, float* out, std::size_t n) { Each(at, n, [&](float* here, std::size_t done, std::size_t count) { std::memcpy(out + done * channels_, here, count * channels_ * 4); }); }
	// one channel of n frames, straight from a device's buffer
	void WriteChannel(std::uint64_t at, std::uint32_t channel, Sample format, const void* in, std::size_t n)
	{
		Each(at, n, [&](float* here, std::size_t done, std::size_t count) { GetSamples(format, static_cast<const std::uint8_t*>(in) + done * SampleBytes(format), 1, here + channel, channels_, count); });
	}
private:
	template <class F> void Each(std::uint64_t at, std::size_t n, F f)
	{
		for (std::size_t done = 0; done < n;) { const std::size_t place = static_cast<std::size_t>(at + done) & (size_ - 1), count = n - done < size_ - place ? n - done : size_ - place; f(&data_[place * channels_], done, count); done += count; }
	}
	std::vector<float> data_; std::size_t size_ = 0; std::uint32_t channels_ = 0;
};
}
