#include "lb_swift.h"
#include <thread>
#include <vector>
#include <atomic>
using Word = std::uintptr_t;
static std::atomic<int> calls{0}, errors{0}, ready{0};
static Word token;
static int observed;
static __attribute__((sysv_abi)) void slow(void* arg) {
    ++calls;
    Sleep(20);
    observed = *static_cast<int*>(arg);
}
int main() {
    const auto once = reinterpret_cast<decltype(&lb_swift::once)>(lbSwift("_swift_once"));
    if (!once || lbSwift("_swift_missing")) return 1;
    std::vector<std::thread> threads;
    for(int i=0; i<16; ++i) {
        threads.emplace_back([=]{
            int arg=123;
            ++ready;
            while (ready.load()<16) std::this_thread::yield();
            for(int j=0;j<1000;++j) {
                once(&token,slow,&arg);
                if(observed!=123 || token!=~Word{0}) ++errors;
            }
        });
    }
    for(auto& thread:threads) thread.join();
    std::printf("swift_once: threads=16 calls=16000 initializers=%d errors=%d\n",calls.load(),errors.load());
    return calls.load()!=1 || errors.load()!=0;
}
