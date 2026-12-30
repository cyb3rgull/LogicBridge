// LogicBridge additions linked into the guest libobjc.A.dylib.
#include <malloc/malloc.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef unsigned long long malloc_zone_malloc_options_t;
extern "C" void *malloc_zone_malloc_with_options(malloc_zone_t *zone, size_t align,
	size_t size, malloc_zone_malloc_options_t options)
{
	// macOS 15 libmalloc API, expressed with long-standing zone primitives.
	if (zone == nullptr) zone = malloc_default_zone();
	if (align < sizeof(void *)) align = sizeof(void *);
	void *p = malloc_zone_memalign(zone, align, size);
	if (p != nullptr && (options & 1ull) != 0) memset(p, 0, size);
	return p;
}
namespace std { inline namespace __1 {
[[noreturn]] void __libcpp_verbose_abort(const char *format, ...)
{
	va_list list;
	va_start(list, format);
	vfprintf(stderr, format, list);
	va_end(list);
	abort();
}
} }
