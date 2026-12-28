#pragma once
// LogicBridge: the sound goes to the device as the client wrote it. (The test build has another file of this name.)
#include <cstdint>
namespace lb_audio {
inline constexpr bool kMute = false;
class Tap {
public:
	static bool Allowed() { return true; }
	bool Open(double, std::uint32_t, std::uint32_t) { return true; }
	void Record(float*, std::uint32_t, bool) {}
};
}
