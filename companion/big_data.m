// LogicBridge R566: long downloads. A download task of our CFNetwork kept the whole file in memory until it was complete, and NSMutableData grew by exactly the
// bytes that were appended, so that all of it was copied again for every block: a pack of 700 MB came at an eighth of the line's speed and took as much memory.
// A download now goes into a file from the first block on (the object that takes the blocks stands for the data and gives the file away when it is asked to
// write itself), and a mutable data object that has to grow gets room to spare.
#import <objc/runtime.h>
#import <objc/message.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
typedef unsigned long NSUInteger;
extern id NSTemporaryDirectory(void);
typedef struct { int fd, failed; long long length; char *path; void *bytes; } LBFile;
static ptrdiff_t gFile, gReceived, gInner; static Class gClass; static int gTrace;
#define FILE_OF(self) ((LBFile *) ((char *) (self) + gFile))
static int openFile(LBFile *f) {
    if (f->path != NULL) return f->fd >= 0;
    char path[4096]; const char *folder = MSG(const char *)(NSTemporaryDirectory(), S("fileSystemRepresentation"));
    snprintf(path, sizeof path, "%s/CFNetworkDownload_XXXXXX", folder != NULL ? folder : "/tmp"); f->fd = mkstemp(path); f->path = strdup(path);
    if (f->fd < 0) { f->failed = errno; fprintf(stderr, "LB_DOWNLOAD no file in %s (%d)\n", path, errno); }
    if (gTrace) fprintf(stderr, "LB_DOWNLOAD into %s\n", path);
    return f->fd >= 0;
}
static void append(id self, SEL cmd, const void *bytes, NSUInteger length) {
    LBFile *f = FILE_OF(self); if (!openFile(f)) return;
    for (NSUInteger done = 0; done < length && !f->failed;) {
        ssize_t n = write(f->fd, (const char *) bytes + done, length - done);
        if (n > 0) { done += (NSUInteger) n; f->length += n; } else if (n == 0 || errno != EINTR) { f->failed = errno != 0 ? errno : EIO; fprintf(stderr, "LB_DOWNLOAD write failed (%d)\n", f->failed); }
    }
}
static void appendData(id self, SEL cmd, id data) { append(self, cmd, MSG(const void *)(data, S("bytes")), MSG(NSUInteger)(data, S("length"))); }
static NSUInteger length(id self, SEL cmd) { return (NSUInteger) FILE_OF(self)->length; }
static void setLength(id self, SEL cmd, NSUInteger length) {
    LBFile *f = FILE_OF(self); if (f->fd < 0 || (long long) length == f->length) return;
    if (ftruncate(f->fd, (off_t) length) == 0 && lseek(f->fd, 0, SEEK_END) >= 0) f->length = (long long) length; else f->failed = errno;
}
// (Only for one who wants to look into the data after all.)
static const void *bytesOf(id self, SEL cmd) {
    LBFile *f = FILE_OF(self); if (f->bytes != NULL || f->length == 0 || f->path == NULL) return f->bytes;
    int in = open(f->path, O_RDONLY); char *all = in >= 0 ? malloc((size_t) f->length) : NULL; long long got = 0; ssize_t n = 1;
    while (all != NULL && got < f->length && (n = read(in, all + got, (size_t) (f->length - got > 1 << 24 ? 1 << 24 : f->length - got))) > 0) got += n;
    if (in >= 0) close(in); if (got < f->length) { free(all); all = NULL; }
    return f->bytes = all;
}
static signed char writeToFile(id self, SEL cmd, id path, signed char atomically) {
    LBFile *f = FILE_OF(self); const char *to = path != nil ? MSG(const char *)(path, S("fileSystemRepresentation")) : NULL;
    if (to == NULL || !openFile(f) || f->failed) return 0;
    int closed = close(f->fd); f->fd = -1; if (closed != 0) { f->failed = errno; return 0; }
    if (rename(f->path, to) != 0) { fprintf(stderr, "LB_DOWNLOAD %s could not become %s (%d)\n", f->path, to, errno); f->failed = errno; return 0; }
    if (gTrace) fprintf(stderr, "LB_DOWNLOAD %lld bytes in %s\n", f->length, to);
    free(f->path); f->path = strdup(to); f->failed = -1; return 1; // (it is the other's file from here on)
}
static id copyWithZone(id self, SEL cmd, void *zone) { return MSG(id)(self, S("retain")); }
static void deallocFile(id self, SEL cmd) {
    LBFile *f = FILE_OF(self); if (f->fd >= 0) close(f->fd); if (f->path != NULL && f->failed != -1) unlink(f->path); free(f->path); free(f->bytes);
    struct objc_super up = {self, class_getSuperclass(gClass)}; ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&up, cmd);
}
static id (*sInit)(id, SEL, id, id, NSUInteger, id);
static id initTask(id self, SEL cmd, id session, id request, NSUInteger number, id handler) {
    self = sInit(self, cmd, session, request, number, handler); id inner = self != nil ? *(id *) ((char *) self + gInner) : nil;
    if (inner == nil || *(id *) ((char *) inner + gReceived) != nil) return self;
    id file = class_createInstance(gClass, 0); FILE_OF(file)->fd = -1; *(id *) ((char *) inner + gReceived) = file; return self;
}

static ptrdiff_t gLength, gCapacity, gBytes, gFlags; static void (*sAppend)(id, SEL, const void *, NSUInteger);
static void appendBytes(id self, SEL cmd, const void *bytes, NSUInteger count) {
    uint32_t *capacity = (uint32_t *) ((char *) self + gCapacity); uint64_t need = (uint64_t) *(uint32_t *) ((char *) self + gLength) + count;
    if (*capacity >= 4096 && need > *capacity && need < UINT32_MAX) {
        uint64_t room = *capacity + (uint64_t) *capacity / 2; if (room < need) room = need; if (room > UINT32_MAX) room = UINT32_MAX;
        // (the bytes to append may be the object's own)
        char **own = (char **) ((char *) self + gBytes); size_t inside = (size_t) ((const char *) bytes - *own); int mine = *own != NULL && (const char *) bytes >= *own && inside < *capacity;
        char *more = realloc(*own, (size_t) room);
        if (more != NULL) { *own = more; *capacity = (uint32_t) room; *(unsigned char *) ((char *) self + gFlags) &= 0xfd; if (mine) bytes = more + inside; }
    }
    sAppend(self, cmd, bytes, count);
}
static int offset(Class c, const char *name, ptrdiff_t *at) { Ivar v = class_getInstanceVariable(c, name); if (v == NULL) return 0; *at = ivar_getOffset(v); return 1; }
__attribute__((constructor)) static void LBInstallBigData(void) {
    if (getenv("LB_NO_BIG_DATA") != NULL) return; gTrace = getenv("LB_TRACE_NET") != NULL || getenv("LB_TRACE_DOWNLOAD") != NULL;
    Class data = objc_getClass("NSConcreteMutableData"), base = objc_getClass("NSMutableData"), task = objc_getClass("__NSCFURLSessionDownloadTask"), inner = objc_getClass("__NSCFURLSessionDataTask");
    if (data != Nil && offset(data, "_length", &gLength) && offset(data, "_capacity", &gCapacity) && offset(data, "_bytes", &gBytes) && offset(data, "_bytesNotYetInitialized", &gFlags))
        sAppend = (void *) method_setImplementation(class_getInstanceMethod(data, S("appendBytes:length:")), (IMP) appendBytes);
    Method m = task != Nil ? class_getInstanceMethod(task, S("_initWithSession:request:identifier:completionHandler:")) : NULL;
    if (m == NULL || inner == Nil || base == Nil || !offset(task, "_innerTask", &gInner) || !offset(inner, "_receivedData", &gReceived)) { fprintf(stderr, "LB_DOWNLOAD no download task to extend\n"); return; }
    Class c = objc_allocateClassPair(base, "LBDownloadedFile", 0); if (c == Nil || !class_addIvar(c, "_file", sizeof(LBFile), 3, "{?=iiq*^v}")) return;
    class_addMethod(c, S("appendBytes:length:"), (IMP) append, "v@:r^vQ"); class_addMethod(c, S("appendData:"), (IMP) appendData, "v@:@"); class_addMethod(c, S("length"), (IMP) length, "Q@:");
    class_addMethod(c, S("setLength:"), (IMP) setLength, "v@:Q"); class_addMethod(c, S("bytes"), (IMP) bytesOf, "r^v@:"); class_addMethod(c, S("writeToFile:atomically:"), (IMP) writeToFile, "c@:@c");
    class_addMethod(c, S("copyWithZone:"), (IMP) copyWithZone, "@@:^v"); class_addMethod(c, S("copy"), (IMP) copyWithZone, "@@:"); class_addMethod(c, S("dealloc"), (IMP) deallocFile, "v@:");
    objc_registerClassPair(c); gClass = c; offset(c, "_file", &gFile); sInit = (void *) method_setImplementation(m, (IMP) initTask);
}
