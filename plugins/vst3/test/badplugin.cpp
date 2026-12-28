#include <windows.h>
extern "C" __declspec(dllexport) void* __stdcall GetPluginFactory() {
#ifdef HANG
	Sleep(INFINITE);
#else
	*(volatile int*) 16 = 1;
#endif
	return nullptr;
}
