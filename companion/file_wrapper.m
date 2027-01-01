// R585: subclasses of NSFileWrapper.
// +[NSFileWrapper alloc] of our Foundation answers one placeholder for the whole process, made with the class that asked first. When that was a
// subclass (Logic's MACompressedFileWrapper, for the first patch that is loaded), every later [NSFileWrapper alloc] was an object of the subclass,
// which hands plain files and folders to NSFileWrapper: endless recursion and the end of the program (0xC00000FD). And a subclass's
// [super initWithURL:] answered an object of another class, into which the subclass then wrote its own variables.
// Here the placeholder is always a plain NSFileWrapper, a subclass gets an object of its own, and that object keeps what NSFileWrapper's
// initializers make in `inner` and asks it.
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#define S(n) sel_registerName(n)
#define MSG(type, ...) ((type (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
typedef id (*LBCall)(id, SEL, id, id, id, id);

static Class sBase, sNode;
static id sPlain; // the placeholder of NSFileWrapper itself
static char innerKey;
static BOOL LBIsOwn(id self) { // an object of a subclass outside of Foundation
    Class c = object_getClass(self);
    if (c == sBase) return NO;
    for (; c != Nil; c = class_getSuperclass(c)) if (c == sNode) return NO;
    return YES;
}
static id LBInner(id self) { return LBIsOwn(self) ? objc_getAssociatedObject(self, &innerKey) : nil; }

static id LBAlloc(Class self, SEL cmd) { return self == sBase ? sPlain : class_createInstance(self, 0); }

static IMP sSetFilename, sSetPreferred, sSetAttributes;
static id LBTake(id self, id made) { // `made` with its reference
    if (made == nil) { MSG(void)(self, S("release")); return nil; }
    objc_setAssociatedObject(self, &innerKey, made, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id name = MSG(id)(made, S("filename")), preferred = MSG(id)(made, S("preferredFilename")), attributes = MSG(id)(made, S("fileAttributes"));
    if (name) ((void (*)(id, SEL, id)) sSetFilename)(self, S("setFilename:"), name);
    if (preferred) ((void (*)(id, SEL, id)) sSetPreferred)(self, S("setPreferredFilename:"), preferred);
    if (attributes) ((void (*)(id, SEL, id)) sSetAttributes)(self, S("setFileAttributes:"), attributes);
    MSG(void)(made, S("release"));
    return self;
}

#define INITS(X) X(0, "initWithURL:options:error:") X(1, "initWithPath:") X(2, "initRegularFileWithContents:") X(3, "initDirectoryWithFileWrappers:") \
    X(4, "initSymbolicLinkWithDestination:") X(5, "initSymbolicLinkWithDestinationURL:") X(6, "initWithSerializedRepresentation:") X(7, "initWithCoder:")
// (all of their arguments and answers are words)
#define ASKS(X) X(10, "updateFromPath:attributes:") X(11, "updateFromPath:") X(12, "readFromURL:options:error:") X(13, "matchesContentsOfURL:") \
    X(14, "matchesNodeAtURL:attributes:") X(15, "recordedModificationDate") X(16, "madeAt") X(17, "regularFileContents") X(18, "symbolicLinkDestination") \
    X(19, "symbolicLinkDestinationURL") X(20, "isRegularFile") X(21, "isDirectory") X(22, "isSymbolicLink") X(23, "removeFileWrapper:") X(24, "addFileWrapper:") \
    X(25, "addRegularFileWithContents:preferredFilename:") X(26, "keyForFileWrapper:") X(27, "fileWrappers") X(28, "writeToFile:atomically:updateFilenames:") \
    X(29, "needsToBeUpdatedFromPath:") X(30, "serializedRepresentation")
#define INIT(n, name) static IMP sOld##n; static id LBNew##n(id self, SEL cmd, id a, id b, id c, id d) { \
    return LBIsOwn(self) ? LBTake(self, ((LBCall) sOld##n)(sPlain, cmd, a, b, c, d)) : ((LBCall) sOld##n)(self, cmd, a, b, c, d); }
#define ASK(n, name) static IMP sOld##n; static id LBNew##n(id self, SEL cmd, id a, id b, id c, id d) { \
    id inner = LBInner(self); return inner ? ((LBCall) objc_msgSend)(inner, cmd, a, b, c, d) : ((LBCall) sOld##n)(self, cmd, a, b, c, d); }
INITS(INIT) ASKS(ASK)

static id LBWriteToURL(id self, SEL cmd, id url, id options, id original, id error) { // (only the classes inside of Foundation had it)
    id inner = LBInner(self);
    if (inner == nil) { MSG(void, SEL)(self, S("doesNotRecognizeSelector:"), cmd); return nil; }
    return ((LBCall) objc_msgSend)(inner, cmd, url, options, original, error);
}
#define SETTER(name, selector) static void LB##name(id self, SEL cmd, id value) { \
    ((void (*)(id, SEL, id)) s##name)(self, cmd, value); id inner = LBInner(self); if (inner) MSG(void, id)(inner, cmd, value); }
SETTER(SetFilename, ) SETTER(SetPreferred, ) SETTER(SetAttributes, )

static IMP LBReplace(const char *name, IMP with) {
    Method m = NULL; unsigned n = 0; // the base's own one only
    Method *all = class_copyMethodList(sBase, &n);
    for (unsigned i = 0; i < n; i++) if (strcmp(sel_getName(method_getName(all[i])), name) == 0) m = all[i];
    if (all) free(all);
    return m ? method_setImplementation(m, with) : NULL;
}

__attribute__((constructor)) static void LBInstallFileWrapper(void) {
    sBase = objc_getClass("NSFileWrapper"); sNode = objc_getClass("NSFileWrapperNode");
    Method alloc = sBase ? class_getClassMethod(sBase, S("alloc")) : NULL;
    if (sNode == Nil || alloc == NULL) { fprintf(stderr, "LB_FILE_WRAPPER not installed\n"); return; }
    sPlain = class_createInstance(sBase, 0);
    sSetFilename = LBReplace("setFilename:", (IMP) LBSetFilename);
    sSetPreferred = LBReplace("setPreferredFilename:", (IMP) LBSetPreferred);
    sSetAttributes = LBReplace("setFileAttributes:", (IMP) LBSetAttributes);
    #define TAKE(n, name) sOld##n = LBReplace(name, (IMP) LBNew##n);
    INITS(TAKE) ASKS(TAKE)
    class_addMethod(sBase, S("writeToURL:options:originalContentsURL:error:"), (IMP) LBWriteToURL, "c48@0:8@16Q24@32^@40");
    method_setImplementation(alloc, (IMP) LBAlloc);
}
