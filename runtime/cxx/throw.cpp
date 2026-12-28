static volatile int cleanups;
struct Guard { ~Guard(){cleanups=cleanups+1;} };
extern "C" int cleanup_count(){return cleanups;}
__attribute__((noinline)) static void do_throw(int code){throw code;}
extern "C" __attribute__((noinline)) void raise_code(int code) {
    Guard g;
    do_throw(code);
}
#include <stdexcept>
extern "C" __attribute__((noinline)) void raise_object() {
    Guard g;
    throw std::runtime_error("bridge");
}
