// LogicBridge R540: class_getInstanceMethod for the units of this library. The checks of a table's delegate (whether it has group rows,
// whether it gives views) ask for the same few methods for every cell; the runtime walks through the lists of the class and its
// superclasses each time, which was a sixth of the time a table took to put its rows together. The answers to these questions (kTable) are
// kept for a tenth of a second, on the main thread. Everything else is asked as before: the hooks that this library installs look for a
// method, add it, and look again. The definition here is taken by the linker for this library alone.
#import <objc/runtime.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <mach/mach_time.h>

static Method (*sLook)(Class, SEL);
static struct { Class cls; SEL sel; Method found; uint64_t until; } sKept[1024];
static uint64_t sTenth;
enum { kTable = 5 };
static SEL sTable[kTable];
__attribute__((constructor(101))) static void LBFindLook(void) {
    void *runtime = dlopen("/usr/lib/libobjc.A.dylib", RTLD_LAZY | RTLD_NOLOAD);
    sLook = (Method (*)(Class, SEL)) dlsym(runtime ? runtime : RTLD_NEXT, "class_getInstanceMethod");
    const char *names[kTable] = {"tableView:viewForTableColumn:row:", "tableView:objectValueForTableColumn:row:", "tableView:isGroupRow:", "tableView:rowViewForRow:", "tableView:heightOfRow:"};
    for (int i = 0; i < kTable; i++) sTable[i] = sel_registerName(names[i]);
    mach_timebase_info_data_t t;
    mach_timebase_info(&t);
    sTenth = 100000000ull * t.denom / t.numer;
}
__attribute__((visibility("hidden"))) Method LBLookForMethod(Class cls, SEL sel) __asm__("_class_getInstanceMethod");
Method LBLookForMethod(Class cls, SEL sel) {
    if (sLook == NULL) LBFindLook();
    if (cls == Nil || (sel != sTable[0] && sel != sTable[1] && sel != sTable[2] && sel != sTable[3] && sel != sTable[4]) || !pthread_main_np()) return sLook(cls, sel);
    uintptr_t h = ((uintptr_t) cls >> 4) * 31 + ((uintptr_t) sel >> 3);
    __typeof__(&sKept[0]) k = &sKept[(h ^ h >> 11) & 1023];
    uint64_t now = mach_absolute_time();
    if (k->cls == cls && k->sel == sel && now < k->until) return k->found;
    Method found = sLook(cls, sel);
    k->cls = cls; k->sel = sel; k->found = found; k->until = now + sTenth;
    return found;
}
