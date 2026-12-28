#pragma once
// LogicBridge runtime hooks for observing the guest application factory. The
// entry point registers a setup callback (SetSetupAppFactoryCB) and later code
// obtains the shared setup instance (setupAppFactorySharedInstance). These
// shims log both transitions and forward to the real guest implementation.
#include <cstdint>
#include <cstdio>
#include <cstdlib>

namespace lb_hooks {

inline void* (*g_real_setup_app_factory)() = nullptr;
inline void (*g_real_set_cb)(void*) = nullptr;

inline void lbSetRealSetupAppFactory(void* (*function)())
{
	g_real_setup_app_factory = function;
}

inline void lbSetRealSetCB(void (*function)(void*))
{
	g_real_set_cb = function;
}

#if defined(__clang__) && defined(__x86_64__)

__attribute__((sysv_abi)) inline void* lbSetupAppFactoryShim()
{
	std::fprintf(stderr, "SETUP_APP_FACTORY_GETTER_CALLED\n");
	std::fflush(stderr);
	if (g_real_setup_app_factory == nullptr)
		return nullptr;
	return g_real_setup_app_factory();
}

__attribute__((sysv_abi)) inline void lbSetSetupAppFactoryCBShim(void* callback)
{
	std::fprintf(stderr, "SETUP_APP_FACTORY_CB callback=%p\n", callback);
	std::fflush(stderr);
	if (g_real_set_cb != nullptr)
		g_real_set_cb(callback);
}

#endif

} // namespace lb_hooks
