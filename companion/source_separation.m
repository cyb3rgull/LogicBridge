// The Stem Splitter. Logic brings its code and both neural networks for x86-64 as well, but offers it only where the machine's processor is Apple's: an Intel Mac would take too
// long. Here the networks run in CoreML's engine (work/r536/nn), 13 seconds of music in 6 on 22 threads, so the question "is it available" is answered by what counts: the memory
// Logic itself asks for, and an engine that takes the networks. Nothing else in Logic is told that this were an Apple processor. LB_NO_STEM_SPLITTER=1: as on an Intel Mac.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
static signed char available(id self, SEL cmd) {
    Ivar info = self ? class_getInstanceVariable(object_getClass(self), "_info") : NULL; (void) cmd; // the list of stems, three pointers, then the memory a run takes
    const uint64_t bytes = info ? *(const uint64_t *) ((const char *) self + ivar_getOffset(info) + 24) : 0; uint64_t memory = 0; size_t size = sizeof memory;
    if (sysctlbyname("hw.memsize", &memory, &size, NULL, 0) != 0) memory = 0;
    unsigned a = 7, b = 0, c = 0, d = 0; __asm__("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d)); // (without AVX2 it would take minutes for each of those 13 seconds)
    return bytes <= memory && memory >= (uint64_t) 8 << 30 && (b >> 5 & 1);
}
// The command itself asks another class first, which shows "This feature requires Apple silicon." The Writing Tools of the notes ask it as well; for them the answer stays.
static signed char (*sCase)(id, SEL), (*sAlert)(id, SEL);
static int forStems(const void *caller) { Dl_info i; memset(&i, 0, sizeof i); return dladdr(caller, &i) && i.dli_sname && strstr(i.dli_sname, "SeparateStemsCommand") != NULL; }
static signed char intelCase(id self, SEL cmd) { return forStems(__builtin_return_address(0)) ? 0 : sCase(self, cmd); }
static signed char alertShown(id self, SEL cmd) { return forStems(__builtin_return_address(0)) ? 0 : sAlert(self, cmd); }
__attribute__((constructor)) static void install(void) { // (the frameworks of the application belong to the launch: their classes are there)
    if (getenv("LB_NO_STEM_SPLITTER")) return; Class c = objc_getClass("SourceSeparationInfoImpl"); Method m = c ? class_getInstanceMethod(c, sel_registerName("isAvailable")) : NULL; if (m == NULL) return;
    Class asked = object_getClass((id) objc_getClass("RosettaIntelAlertController")); Method one = asked ? class_getInstanceMethod(asked, sel_registerName("rosettaIntelCase")) : NULL, two = asked ? class_getInstanceMethod(asked, sel_registerName("showAlertIfNecessary")) : NULL;
    if (one && two && available(nil, NULL)) { sCase = (void *) method_setImplementation(one, (IMP) intelCase); sAlert = (void *) method_setImplementation(two, (IMP) alertShown); }
    method_setImplementation(m, (IMP) available); if (getenv("LB_TRACE_STEMS")) { unsigned n = 0; Ivar *v = class_copyIvarList(c, &n); for (unsigned i = 0; i < n; i++) fprintf(stderr, "LB_STEMS %s %s at %ld\n", ivar_getName(v[i]), ivar_getTypeEncoding(v[i]), (long) ivar_getOffset(v[i])); free(v); }
}
