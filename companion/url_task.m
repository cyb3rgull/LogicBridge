// LogicBridge R579: what NSURLSessionTask promises and our CFNetwork's download task left out. Logic asks a download that ended with an error for -error
// (its pack downloads: "was it cancelled?"), and the unknown message ended the program: every cancelled or broken pack download took Logic with it.
// The other missing methods of the class answer what a task says that has no such value; a download cannot be continued from resume data here (nil, as
// Apple documents for that case; the transport itself goes on after an interruption, lb_net.hpp).
#import <objc/runtime.h>
#import <objc/message.h>
#include <stddef.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
static ptrdiff_t gError, gInner;
static id error(id self, SEL s) { id e = *(id *) ((char *) self + gError); if (e != nil) return e; id inner = *(id *) ((char *) self + gInner); return inner != nil ? MSG(id)(inner, s) : nil; }
static long long none(id self, SEL s) { return 0; }
static long long unknown(id self, SEL s) { return -1; }
static signed char yes(id self, SEL s) { return 1; }
static id nothing(id self, SEL s) { return nil; }
static void ignoreCount(id self, SEL s, long long n) {}
static void ignoreFlag(id self, SEL s, signed char f) {}
static char kDate;
static id date(id self, SEL s) { return objc_getAssociatedObject(self, &kDate); }
static void setDate(id self, SEL s, id d) { objc_setAssociatedObject(self, &kDate, d, OBJC_ASSOCIATION_COPY); }
static void cancelForData(id self, SEL s, void (^handler)(id)) { MSG(void)(self, S("cancel")); if (handler) handler(nil); }
__attribute__((constructor)) static void install(void) {
    Class task = objc_getClass("NSURLSessionTask"), down = objc_getClass("__NSCFURLSessionDownloadTask");
    Ivar e = down ? class_getInstanceVariable(down, "_error") : NULL, i = down ? class_getInstanceVariable(down, "_innerTask") : NULL;
    if (e != NULL && i != NULL) { gError = ivar_getOffset(e); gInner = ivar_getOffset(i); class_addMethod(down, S("error"), (IMP) error, "@16@0:8"); class_addMethod(down, S("cancelByProducingResumeData:"), (IMP) cancelForData, "v24@0:8@?16"); }
    if (task == Nil) return; // (class_addMethod leaves a method alone that the class has; subclasses with their own keep it)
    class_addMethod(task, S("error"), (IMP) nothing, "@16@0:8");
    class_addMethod(task, S("countOfBytesSent"), (IMP) none, "q16@0:8"); class_addMethod(task, S("countOfBytesExpectedToSend"), (IMP) none, "q16@0:8");
    class_addMethod(task, S("countOfBytesClientExpectsToSend"), (IMP) unknown, "q16@0:8"); class_addMethod(task, S("setCountOfBytesClientExpectsToSend:"), (IMP) ignoreCount, "v24@0:8q16");
    class_addMethod(task, S("countOfBytesClientExpectsToReceive"), (IMP) unknown, "q16@0:8"); class_addMethod(task, S("setCountOfBytesClientExpectsToReceive:"), (IMP) ignoreCount, "v24@0:8q16");
    class_addMethod(task, S("prefersIncrementalDelivery"), (IMP) yes, "c16@0:8"); class_addMethod(task, S("setPrefersIncrementalDelivery:"), (IMP) ignoreFlag, "v20@0:8c16");
    class_addMethod(task, S("earliestBeginDate"), (IMP) date, "@16@0:8"); class_addMethod(task, S("setEarliestBeginDate:"), (IMP) setDate, "v24@0:8@16");
}
