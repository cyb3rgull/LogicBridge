// NSPersistentDocument: a document whose content is a Core Data context. AppKit's (Cocotron) made a context at once with a model that is not
// there (-[NSManagedObjectModel initWithName:]) and had nothing but "not implemented" for the rest: Logic's Auto Sampler, which is such a
// document, stayed an empty window. As on macOS: the context comes when it is asked for, with a coordinator for the document's model (all models
// of the application, unless the document says otherwise) and the document's undo manager; what the document reads and writes are the
// coordinator's persistent stores. Moving a saved document to another place (Save As) needs a migration of the store, which our Core Data does not have
// yet: the document says that it could not be written.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
extern id objc_retain(id);
extern void objc_release(id);
static id send(id o, const char *sel) { return ((id (*)(id, SEL)) objc_msgSend)(o, sel_registerName(sel)); }
static id send1(id o, const char *sel, id a) { return ((id (*)(id, SEL, id)) objc_msgSend)(o, sel_registerName(sel), a); }
static BOOL ask(id o, const char *sel) { return ((BOOL (*)(id, SEL)) objc_msgSend)(o, sel_registerName(sel)); }
static Class sSelf;
static Ivar sContext;
static id superSend(id self, const char *sel) { struct objc_super up = {self, class_getSuperclass(sSelf)}; return ((id (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&up, sel_registerName(sel)); }

static id documentInit(id self, SEL cmd) { return superSend(self, "init"); }
static id modelOf(id self, SEL cmd) {
    static id merged;
    @synchronized (sSelf) { if (merged == nil) merged = objc_retain(send1((id) objc_getClass("NSManagedObjectModel"), "mergedModelFromBundles:", nil)); }
    return merged;
}
static void setContext(id self, SEL cmd, id context) {
    id old = object_getIvar(self, sContext);
    if (old == context) return;
    object_setIvar(self, sContext, objc_retain(context));
    objc_release(old);
    // one undo manager for the document and its content
    struct objc_super up = {self, class_getSuperclass(sSelf)};
    if (context) ((void (*)(struct objc_super *, SEL, id)) objc_msgSendSuper)(&up, sel_registerName("setUndoManager:"), send(context, "undoManager"));
}
static id contextOf(id self, SEL cmd) {
    id context = object_getIvar(self, sContext);
    if (context) return context;
    context = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(send((id) objc_getClass("NSManagedObjectContext"), "alloc"), sel_registerName("initWithConcurrencyType:"), 2);
    id model = send(self, "managedObjectModel");
    if (model) {
        id coordinator = send1(send((id) objc_getClass("NSPersistentStoreCoordinator"), "alloc"), "initWithManagedObjectModel:", model);
        send1(context, "setPersistentStoreCoordinator:", coordinator); objc_release(coordinator);
    }
    id undo = superSend(self, "undoManager");
    if (undo) send1(context, "setUndoManager:", undo);
    send1(self, "setManagedObjectContext:", context);
    objc_release(context);
    return object_getIvar(self, sContext);
}
static id storeType(id self, SEL cmd, CFStringRef type) {
    // the names of the store types are their values
    if (type && CFStringFindWithOptions(type, CFSTR("xml"), CFRangeMake(0, CFStringGetLength(type)), kCFCompareCaseInsensitive, NULL)) return (id) CFSTR("XML");
    if (type && CFStringFindWithOptions(type, CFSTR("binary"), CFRangeMake(0, CFStringGetLength(type)), kCFCompareCaseInsensitive, NULL)) return (id) CFSTR("Binary");
    return (id) CFSTR("SQLite");
}
static BOOL failed(id *error, long code) {   // (in Cocoa's domain)
    if (error && *error == nil) *error = ((id (*)(id, SEL, CFStringRef, long, id)) objc_msgSend)((id) objc_getClass("NSError"), sel_registerName("errorWithDomain:code:userInfo:"), CFSTR("NSCocoaErrorDomain"), code, nil);
    return NO;
}
static BOOL configure(id self, SEL cmd, id url, id type, id configuration, id options, id *error) {
    id coordinator = send(send(self, "managedObjectContext"), "persistentStoreCoordinator");
    if (coordinator == nil) return failed(error, 134080);   // NSPersistentStoreOpenError
    return ((id (*)(id, SEL, id, id, id, id, id *)) objc_msgSend)(coordinator, sel_registerName("addPersistentStoreWithType:configuration:URL:options:error:"),
                                                                   send1(self, "persistentStoreTypeForFileType:", type), configuration, url, options, error) != nil;
}
static BOOL configureShort(id self, SEL cmd, id url, id type, id *error) {
    return ((BOOL (*)(id, SEL, id, id, id, id, id *)) objc_msgSend)(self, sel_registerName("configurePersistentStoreCoordinatorForURL:ofType:modelConfiguration:storeOptions:error:"), url, type, nil, nil, error);
}
// the way documents ask: subclasses that only know the older call get that one
static BOOL openStore(id self, id url, id type, id *error) {
    SEL old = sel_registerName("configurePersistentStoreCoordinatorForURL:ofType:error:");
    if (class_getMethodImplementation(object_getClass(self), old) != (IMP) configureShort) return ((BOOL (*)(id, SEL, id, id, id *)) objc_msgSend)(self, old, url, type, error);
    return configureShort(self, old, url, type, error);
}
static id storesOf(id self) { return send(send(send(self, "managedObjectContext"), "persistentStoreCoordinator"), "persistentStores"); }
static BOOL leaveStores(id self, id *error) {
    id coordinator = send(send(self, "managedObjectContext"), "persistentStoreCoordinator"), all = objc_retain(storesOf(self));
    BOOL good = YES;
    for (long i = 0, n = all ? CFArrayGetCount((CFArrayRef) all) : 0; i < n && good; i++)
        good = ((BOOL (*)(id, SEL, id, id *)) objc_msgSend)(coordinator, sel_registerName("removePersistentStore:error:"), (id) CFArrayGetValueAtIndex((CFArrayRef) all, i), error);
    objc_release(all);
    return good;
}
static BOOL readFrom(id self, SEL cmd, id url, id type, id *error) { return openStore(self, url, type, error); }
static BOOL revertTo(id self, SEL cmd, id url, id type, id *error) {
    send(send(self, "managedObjectContext"), "reset");
    return leaveStores(self, error) && ((BOOL (*)(id, SEL, id, id, id *)) objc_msgSend)(self, sel_registerName("readFromURL:ofType:error:"), url, type, error);
}
// A store that was made for the document and never written, because saving failed: the content is in it (and stays), only its place may change.
static char sUnwritten;
static BOOL writeTo(id self, SEL cmd, id url, id type, unsigned long operation, id original, id *error) {
    id context = send(self, "managedObjectContext"), stores = storesOf(self), coordinator = send(context, "persistentStoreCoordinator");
    id store = stores != nil && CFArrayGetCount((CFArrayRef) stores) != 0 ? (id) CFArrayGetValueAtIndex((CFArrayRef) stores, 0) : nil;
    BOOL (*save)(id, SEL, id *) = (BOOL (*)(id, SEL, id *)) objc_msgSend;
    if (error) *error = nil;
    if (store != nil && objc_getAssociatedObject(self, &sUnwritten) != store) {
        if (operation == 1 || operation == 2) {
            if (((id (*)(id, SEL, id, id, id, id, id *)) objc_msgSend)(coordinator, sel_registerName("migratePersistentStore:toURL:options:withType:error:"), store, url, nil,
                                                                      send1(self, "persistentStoreTypeForFileType:", type), error) == nil) return failed(error, 512);   // NSFileWriteUnknownError
        }
        return save(context, sel_registerName("save:"), error) || failed(error, 512);
    }
    // The first time. A file that is replaced goes out of the way (its content would be opened, and joined with the document's) and comes back when this fails.
    id files = send((id) objc_getClass("NSFileManager"), "defaultManager"), path = send(url, "path"), aside = nil;
    BOOL (*move)(id, SEL, id, id, id *) = (BOOL (*)(id, SEL, id, id, id *)) objc_msgSend;
    if (path && ((BOOL (*)(id, SEL, id)) objc_msgSend)(files, sel_registerName("fileExistsAtPath:"), path)) {
        CFStringRef own = CFStringCreateWithFormat(NULL, NULL, CFSTR(".before-save-%.0f"), CFAbsoluteTimeGetCurrent() * 1000);
        aside = send1(path, "stringByAppendingString:", (id) own);
        CFRelease(own);
        if (!move(files, sel_registerName("moveItemAtPath:toPath:error:"), path, aside, error)) return failed(error, 512);
    }
    BOOL good = NO;
    @try {
        if (store) ((void (*)(id, SEL, id, id)) objc_msgSend)(coordinator, sel_registerName("setURL:forPersistentStore:"), url, store);
        else if (openStore(self, url, type, error)) {
            id all = storesOf(self);
            store = all != nil && CFArrayGetCount((CFArrayRef) all) != 0 ? (id) CFArrayGetValueAtIndex((CFArrayRef) all, 0) : nil;
            objc_setAssociatedObject(self, &sUnwritten, store, OBJC_ASSOCIATION_ASSIGN);
        }
        good = store != nil && save(context, sel_registerName("save:"), error);
    } @finally {
        SEL discard = sel_registerName("removeItemAtPath:error:");
        if (good) objc_setAssociatedObject(self, &sUnwritten, nil, OBJC_ASSOCIATION_ASSIGN);
        if (aside && !good) { ((BOOL (*)(id, SEL, id, id *)) objc_msgSend)(files, discard, path, NULL); move(files, sel_registerName("moveItemAtPath:toPath:error:"), aside, path, NULL); }
        else if (aside) ((BOOL (*)(id, SEL, id, id *)) objc_msgSend)(files, discard, aside, NULL);
    }
    return good || failed(error, 512);
}
static BOOL isEdited(id self, SEL cmd) { id context = object_getIvar(self, sContext); return context != nil && ask(context, "hasChanges"); }
static id undoOf(id self, SEL cmd) { id context = object_getIvar(self, sContext); return context ? send(context, "undoManager") : superSend(self, "undoManager"); }
static BOOL yes(id self, SEL cmd) { return YES; }

// NSObjectController and NSArrayController over a Core Data context: the context, the entity and what to fetch (AppKit's had none of it, and a
// controller of a nib whose context is bound failed there, before its content came).
#define OWN(NAME, POLICY) \
static char s##NAME; \
static id get##NAME(id self, SEL cmd) { return objc_getAssociatedObject(self, &s##NAME); } \
static void set##NAME(id self, SEL cmd, id value) { objc_setAssociatedObject(self, &s##NAME, value, POLICY); }
OWN(ControllerContext, OBJC_ASSOCIATION_RETAIN)
OWN(Entity, OBJC_ASSOCIATION_COPY)
OWN(Predicate, OBJC_ASSOCIATION_RETAIN)
#undef OWN
static char sLazy;
static BOOL usesLazy(id self, SEL cmd) { return objc_getAssociatedObject(self, &sLazy) != nil; }
static void setLazy(id self, SEL cmd, BOOL lazy) { objc_setAssociatedObject(self, &sLazy, lazy ? self : nil, OBJC_ASSOCIATION_ASSIGN); }
static id defaultRequest(id self, SEL cmd) {
    id name = send(self, "entityName");
    if (name == nil) return nil;
    id request = send1((id) objc_getClass("NSFetchRequest"), "fetchRequestWithEntityName:", name);
    send1(request, "setPredicate:", send(self, "fetchPredicate"));
    return request;
}
static BOOL fetchWith(id self, SEL cmd, id request, BOOL merge, id *error) {
    id context = send(self, "managedObjectContext");
    if (request == nil) request = send(self, "defaultFetchRequest");
    if (context == nil || request == nil) return failed(error, 134060);   // NSCoreDataError
    id found = ((id (*)(id, SEL, id, id *)) objc_msgSend)(context, sel_registerName("executeFetchRequest:error:"), request, error);
    if (found == nil) return NO;
    BOOL many = ((BOOL (*)(id, SEL, Class)) objc_msgSend)(self, sel_registerName("isKindOfClass:"), objc_getClass("NSArrayController"));
    send1(self, "setContent:", many ? found : send(found, "lastObject"));
    return YES;
}
static void fetchNow(id self, SEL cmd, id sender) {
    id error = nil;
    ((BOOL (*)(id, SEL, id, BOOL, id *)) objc_msgSend)(self, sel_registerName("fetchWithRequest:merge:error:"), nil, NO, &error);
}
static void installControllers(void) {
    Class c = objc_getClass("NSObjectController");
    const struct { const char *name; IMP with; const char *types; } own[] = {
        {"managedObjectContext", (IMP) getControllerContext, "@@:"}, {"setManagedObjectContext:", (IMP) setControllerContext, "v@:@"}, {"entityName", (IMP) getEntity, "@@:"}, {"setEntityName:", (IMP) setEntity, "v@:@"},
        {"fetchPredicate", (IMP) getPredicate, "@@:"}, {"setFetchPredicate:", (IMP) setPredicate, "v@:@"}, {"usesLazyFetching", (IMP) usesLazy, "c@:"}, {"setUsesLazyFetching:", (IMP) setLazy, "v@:c"},
        {"defaultFetchRequest", (IMP) defaultRequest, "@@:"}, {"fetchWithRequest:merge:error:", (IMP) fetchWith, "c@:@c^@"}, {"fetch:", (IMP) fetchNow, "v@:@"}};
    for (unsigned i = 0; c && i < sizeof own / sizeof *own; i++) if (!class_getInstanceMethod(c, sel_registerName(own[i].name))) class_addMethod(c, sel_registerName(own[i].name), own[i].with, own[i].types);
}

__attribute__((constructor)) static void LBInstallPersistentDocument(void) {
    installControllers();
    sSelf = objc_getClass("NSPersistentDocument");
    if (sSelf == Nil || (sContext = class_getInstanceVariable(sSelf, "_context")) == NULL) return;
    const struct { const char *name; IMP with; const char *types; } own[] = {
        {"init", (IMP) documentInit, "@@:"}, {"managedObjectModel", (IMP) modelOf, "@@:"}, {"managedObjectContext", (IMP) contextOf, "@@:"},
        {"setManagedObjectContext:", (IMP) setContext, "v@:@"}, {"persistentStoreTypeForFileType:", (IMP) storeType, "@@:@"},
        {"configurePersistentStoreCoordinatorForURL:ofType:modelConfiguration:storeOptions:error:", (IMP) configure, "c@:@@@@^@"},
        {"configurePersistentStoreCoordinatorForURL:ofType:error:", (IMP) configureShort, "c@:@@^@"},
        {"readFromURL:ofType:error:", (IMP) readFrom, "c@:@@^@"}, {"revertToContentsOfURL:ofType:error:", (IMP) revertTo, "c@:@@^@"},
        {"writeToURL:ofType:forSaveOperation:originalContentsURL:error:", (IMP) writeTo, "c@:@@Q@^@"},
        {"isDocumentEdited", (IMP) isEdited, "c@:"}, {"undoManager", (IMP) undoOf, "@@:"}, {"hasUndoManager", (IMP) yes, "c@:"}};
    for (unsigned i = 0; i < sizeof own / sizeof *own; i++) class_replaceMethod(sSelf, sel_registerName(own[i].name), own[i].with, own[i].types);
}
