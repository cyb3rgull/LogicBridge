// LogicBridge R562: NSItemProvider, as Apple documents it. Foundation's class had -registeredTypeIdentifiers (always empty) and nothing else, so nothing
// could be dragged out of or dropped into Logic's newer (SwiftUI) views: samples into Quick Sampler and Sample Alchemy, content out of the browser.
// Completion handlers are called on a background queue, as on macOS.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dispatch/dispatch.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define C(name) ((id) objc_getClass(name))
static BOOL has(id o, const char *s) { return o != nil && class_respondsToSelector(object_getClass(o), S(s)); }
static NSString *const kFileURL = @"public.file-url", *const kURL = @"public.url", *const kText = @"public.utf8-plain-text", *const kPaths = @"NSFilenamesPboardType";
typedef void (^LBDataDone)(NSData *, NSError *);
typedef void (^LBItemDone)(id, NSError *);
typedef void (^LBFileDone)(NSURL *, BOOL, NSError *);

// One of the forms in which a provider offers what it holds.
@interface LBItemForm : NSObject { @public NSString *type; id item, object, load; NSURL *file; int kind; }
@end
enum { kItem, kFile, kObject, kLoadData, kLoadFile, kLoadItem };
@implementation LBItemForm
- (void) dealloc { [type release]; [item release]; [object release]; [load release]; [file release]; [super dealloc]; }
@end

static char sForms, sName;
static NSMutableArray *forms(id provider) {
    NSMutableArray *a = objc_getAssociatedObject(provider, &sForms);
    if (a == nil) { a = [NSMutableArray array]; objc_setAssociatedObject(provider, &sForms, a, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    return a;
}
static LBItemForm *offer(id provider, NSString *type, int kind) {
    LBItemForm *f = [[LBItemForm alloc] init];
    f->type = [type copy]; f->kind = kind;
    [forms(provider) addObject: f];
    [f release];
    return f;
}
static BOOL conforms(NSString *type, NSString *to) {
    if ([type isEqualToString: to]) return YES;
    id a = MSG(id, id)(C("UTType"), S("typeWithIdentifier:"), type), b = MSG(id, id)(C("UTType"), S("typeWithIdentifier:"), to);
    return a != nil && b != nil && MSG(signed char, id)(a, S("conformsToType:"), b);
}
static LBItemForm *formFor(id provider, NSString *type) {
    NSArray *all = forms(provider);
    for (LBItemForm *f in all) if ([f->type isEqualToString: type]) return f;
    for (LBItemForm *f in all) if (conforms(f->type, type)) return f;
    return nil;
}
static NSError *unavailable(NSString *type) {
    return [NSError errorWithDomain: @"NSItemProviderErrorDomain" code: -1000 userInfo:
            [NSDictionary dictionaryWithObject: [NSString stringWithFormat: @"Cannot load representation of type %@", type] forKey: NSLocalizedDescriptionKey]];
}
static id progress(void) {
    id p = C("NSProgress") ? MSG(id, long long)(C("NSProgress"), S("progressWithTotalUnitCount:"), 1) : nil;
    return p != nil ? p : [[[NSObject alloc] init] autorelease];
}
static NSString *typeOfFile(NSURL *url) {
    BOOL folder = NO;
    NSString *path = [url path], *extension = [path pathExtension];
    if ([[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &folder] && folder && ![extension length]) return @"public.folder";
    id type = [extension length] ? MSG(id, id)(C("UTType"), S("typeWithFilenameExtension:"), extension) : nil;
    NSString *name = type != nil ? MSG(id)(type, S("identifier")) : nil;
    return name != nil ? name : folder ? @"public.folder" : @"public.data";
}
static NSData *dataOfItem(id item) {
    if ([item isKindOfClass: [NSData class]]) return item;
    if ([item isKindOfClass: [NSURL class]]) return [[item absoluteString] dataUsingEncoding: NSUTF8StringEncoding];
    if ([item isKindOfClass: [NSString class]]) return [item dataUsingEncoding: NSUTF8StringEncoding];
    if (item == nil) return nil;
    @try { return [NSKeyedArchiver archivedDataWithRootObject: item]; } @catch (id e) { return nil; }
}

// MARK: what a form holds
static void loadData(id provider, LBItemForm *f, LBDataDone done) {
    switch (f->kind) {
    case kItem: { NSData *d = dataOfItem(f->item); done(d, d ? nil : unavailable(f->type)); return; }
    case kFile: { NSData *d = [NSData dataWithContentsOfURL: f->file]; done(d, d ? nil : unavailable(f->type)); return; }
    case kLoadData: { ((id (^)(LBDataDone)) f->load)(done); return; }
    case kLoadFile:
        ((id (^)(LBFileDone)) f->load)(^(NSURL *url, BOOL coordinated, NSError *error) { done(url ? [NSData dataWithContentsOfURL: url] : nil, error); });
        return;
    case kLoadItem:
        ((void (^)(LBItemDone, Class, NSDictionary *)) f->load)(^(id item, NSError *error) { done(dataOfItem(item), error); }, [NSData class], [NSDictionary dictionary]);
        return;
    case kObject: {
        id object = f->object;
        if (has(object, "loadDataWithTypeIdentifier:forItemProviderCompletionHandler:")) {
            MSG(id, id, id)(object, S("loadDataWithTypeIdentifier:forItemProviderCompletionHandler:"), f->type, done);
            return;
        }
        NSData *d = dataOfItem(object);
        done(d, d ? nil : unavailable(f->type));
        return;
    }
    }
}
// The file itself (in place), or a copy that lives as long as the handler runs: the receiver may move it away.
static void loadFile(id provider, LBItemForm *f, BOOL inPlace, LBFileDone done) {
    void (^copyOf)(NSURL *) = ^(NSURL *url) {
        if (url == nil) { done(nil, NO, unavailable(f->type)); return; }
        if (inPlace) { done(url, YES, nil); return; }
        NSFileManager *files = [NSFileManager defaultManager];
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSProcessInfo processInfo] globallyUniqueString]];
        [files createDirectoryAtPath: folder withIntermediateDirectories: YES attributes: nil error: NULL];
        NSString *path = [folder stringByAppendingPathComponent: [[url path] lastPathComponent]];
        NSError *error = nil;
        BOOL made = [files copyItemAtPath: [url path] toPath: path error: &error];
        done(made ? [NSURL fileURLWithPath: path] : nil, NO, made ? nil : error);
        [files removeItemAtPath: folder error: NULL];
    };
    if (f->kind == kFile) { copyOf(f->file); return; }
    if (f->kind == kLoadFile) {
        ((id (^)(LBFileDone)) f->load)(^(NSURL *url, BOOL coordinated, NSError *error) { if (url) copyOf(url); else done(nil, NO, error); });
        return;
    }
    if ([f->type isEqualToString: kFileURL]) {   // (what the URL names)
        loadData(provider, f, ^(NSData *data, NSError *error) {
            NSString *text = data ? [[[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] autorelease] : nil;
            copyOf(text ? [NSURL URLWithString: text] : nil);
        });
        return;
    }
    loadData(provider, f, ^(NSData *data, NSError *error) {
        if (data == nil) { done(nil, NO, error); return; }
        NSFileManager *files = [NSFileManager defaultManager];
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSProcessInfo processInfo] globallyUniqueString]], *name = objc_getAssociatedObject(provider, &sName);
        id type = MSG(id, id)(C("UTType"), S("typeWithIdentifier:"), f->type);
        NSString *extension = type ? MSG(id)(type, S("preferredFilenameExtension")) : nil;
        if (![name length]) name = @"item";
        if ([extension length] && ![[name pathExtension] length]) name = [name stringByAppendingPathExtension: extension];
        [files createDirectoryAtPath: folder withIntermediateDirectories: YES attributes: nil error: NULL];
        NSString *path = [folder stringByAppendingPathComponent: name];
        BOOL made = [data writeToFile: path atomically: NO];
        done(made ? [NSURL fileURLWithPath: path] : nil, NO, made ? nil : unavailable(f->type));
        [files removeItemAtPath: folder error: NULL];
    });
}
static void later(void (^work)(void)) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ @autoreleasepool { work(); } });
}

// MARK: NSItemProvider
static id initWithItem(id self, SEL cmd, id item, NSString *type) {
    self = MSG(id)(self, S("init"));
    if (self != nil && type != nil) offer(self, type, kItem)->item = [item retain];
    return self;
}
static void registerObject(id self, id object) {
    NSArray *types = nil;
    if (has(object, "writableTypeIdentifiersForItemProvider")) types = MSG(id)(object, S("writableTypeIdentifiersForItemProvider"));
    else if (has((id) object_getClass(object), "writableTypeIdentifiersForItemProvider")) types = MSG(id)((id) object_getClass(object), S("writableTypeIdentifiersForItemProvider"));
    else if ([object isKindOfClass: [NSURL class]]) types = [object isFileURL] ? [NSArray arrayWithObjects: kFileURL, kURL, nil] : [NSArray arrayWithObject: kURL];
    else if ([object isKindOfClass: [NSString class]]) types = [NSArray arrayWithObject: kText];
    for (NSString *type in types) offer(self, type, kObject)->object = [object retain];
}
static id initWithObject(id self, SEL cmd, id object) {
    self = MSG(id)(self, S("init"));
    if (self != nil && object != nil) registerObject(self, object);
    return self;
}
static id initWithFile(id self, SEL cmd, NSURL *url) {
    self = MSG(id)(self, S("init"));
    if (self == nil || url == nil) return self;
    offer(self, typeOfFile(url), kFile)->file = [url retain];
    objc_setAssociatedObject(self, &sName, [[url path] lastPathComponent], OBJC_ASSOCIATION_COPY_NONATOMIC);
    return self;
}
static id types(id self, SEL cmd) {
    NSMutableArray *out = [NSMutableArray array];
    for (LBItemForm *f in forms(self)) if (![out containsObject: f->type]) [out addObject: f->type];
    return out;
}
static id typesWithOptions(id self, SEL cmd, long options) { return types(self, cmd); }
static signed char hasType(id self, SEL cmd, NSString *type) {
    if (type == nil) return NO;
    for (LBItemForm *f in forms(self)) if (conforms(f->type, type)) return YES;
    return NO;
}
static signed char hasTypeWithOptions(id self, SEL cmd, NSString *type, long options) { return hasType(self, cmd, type); }
static void addLoader(id self, NSString *type, int kind, id load) { if (type && load) offer(self, type, kind)->load = [load copy]; }
static void registerItem(id self, SEL cmd, NSString *type, id load) { addLoader(self, type, kLoadItem, load); }
static void registerData(id self, SEL cmd, NSString *type, long visibility, id load) { addLoader(self, type, kLoadData, load); }
static void registerFile(id self, SEL cmd, NSString *type, long options, long visibility, id load) { addLoader(self, type, kLoadFile, load); }
static void registerObjectOf(id self, SEL cmd, id object, long visibility) { registerObject(self, object); }
static id suggestedName(id self, SEL cmd) { return objc_getAssociatedObject(self, &sName); }
static void setSuggestedName(id self, SEL cmd, id name) { objc_setAssociatedObject(self, &sName, name, OBJC_ASSOCIATION_COPY_NONATOMIC); }
static id copyProvider(id self, SEL cmd, void *zone) {
    id made = [[object_getClass(self) alloc] init];
    [forms(made) setArray: forms(self)];
    setSuggestedName(made, NULL, suggestedName(self, NULL));
    return made;
}
static id loadDataFor(id self, SEL cmd, NSString *type, LBDataDone done) {
    LBItemForm *f = formFor(self, type);
    done = [[done copy] autorelease];
    later(^{ if (f) loadData(self, f, done); else done(nil, unavailable(type)); });
    return progress();
}
static id loadFileFor(id self, SEL cmd, NSString *type, void (^done)(NSURL *, NSError *)) {
    LBItemForm *f = formFor(self, type);
    done = [[done copy] autorelease];
    later(^{ if (f) loadFile(self, f, NO, ^(NSURL *url, BOOL inPlace, NSError *error) { done(url, error); }); else done(nil, unavailable(type)); });
    return progress();
}
static id loadFileInPlace(id self, SEL cmd, NSString *type, LBFileDone done) {
    LBItemForm *f = formFor(self, type);
    done = [[done copy] autorelease];
    later(^{ if (f) loadFile(self, f, YES, done); else done(nil, NO, unavailable(type)); });
    return progress();
}
static void loadItemFor(id self, SEL cmd, NSString *type, NSDictionary *options, LBItemDone done) {
    LBItemForm *f = formFor(self, type);
    done = [[done copy] autorelease];
    later(^{
        if (f == nil) done(nil, unavailable(type));
        else if (f->kind == kItem) done(f->item, nil);
        else if (f->kind == kFile) done(f->file, nil);
        else if (f->kind == kLoadItem) ((void (^)(LBItemDone, Class, NSDictionary *)) f->load)(done, Nil, options ? options : [NSDictionary dictionary]);
        else loadData(self, f, ^(NSData *data, NSError *error) { done(data, error); });
    });
}
static NSArray *readable(Class of) {
    if (has((id) of, "readableTypeIdentifiersForItemProvider")) return MSG(id)((id) of, S("readableTypeIdentifiersForItemProvider"));
    if ([of isSubclassOfClass: [NSURL class]]) return [NSArray arrayWithObjects: kFileURL, kURL, nil];
    if ([of isSubclassOfClass: [NSString class]]) return [NSArray arrayWithObjects: kText, @"public.plain-text", @"public.text", nil];
    return nil;
}
static LBItemForm *formForClass(id self, Class of) {
    for (NSString *type in readable(of)) { LBItemForm *f = formFor(self, type); if (f) return f; }
    return nil;
}
static signed char canLoad(id self, SEL cmd, Class of) { return formForClass(self, of) != nil; }
static id loadObject(id self, SEL cmd, Class of, LBItemDone done) {
    LBItemForm *f = formForClass(self, of);
    done = [[done copy] autorelease];
    later(^{
        if (f == nil) { done(nil, unavailable(NSStringFromClass(of))); return; }
        if ((f->kind == kObject && [f->object isKindOfClass: of]) || (f->kind == kItem && [f->item isKindOfClass: of])) { done(f->kind == kObject ? f->object : f->item, nil); return; }
        loadData(self, f, ^(NSData *data, NSError *error) {
            if (data == nil) { done(nil, error); return; }
            if (has((id) of, "objectWithItemProviderData:typeIdentifier:error:")) {
                NSError *why = nil;
                id object = MSG(id, id, id, NSError **)((id) of, S("objectWithItemProviderData:typeIdentifier:error:"), data, f->type, &why);
                done(object, object ? nil : why);
                return;
            }
            NSString *text = [[[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] autorelease];
            id object = [of isSubclassOfClass: [NSURL class]] ? (text ? [NSURL URLWithString: text] : nil) : text;
            done(object, object ? nil : unavailable(f->type));
        });
    });
    return progress();
}

// MARK: the pasteboard of a drag
static NSArray *sDragged;          // the providers of the drag that started here …
static long sDraggedCount = -1;    // … as long as the pasteboard still holds it
static id dragPasteboard(void) { return MSG(id, id)(C("NSPasteboard"), S("pasteboardWithName:"), @"Apple CFPasteboard drag"); }
/// A provider for each thing on the pasteboard. While a drag hovers only the kinds matter; what is dropped is read at once, because the source may be gone later.
static id providersFrom(id self, SEL cmd, id pasteboard, signed char withData) {
    if (sDragged != nil && MSG(long)(pasteboard, S("changeCount")) == sDraggedCount && [MSG(id)(pasteboard, S("name")) isEqual: MSG(id)(dragPasteboard(), S("name"))]) return sDragged;
    NSMutableArray *out = [NSMutableArray array];
    for (id item in (NSArray *) MSG(id)(pasteboard, S("pasteboardItems"))) {
        NSArray *offered = MSG(id)(item, S("types"));
        id provider = [[[C("NSItemProvider") alloc] init] autorelease];
        if ([offered containsObject: kFileURL]) {
            NSURL *url = [NSURL URLWithString: MSG(id, id)(item, S("stringForType:"), kFileURL)];
            if (url != nil && [url isFileURL]) {
                NSURL *plain = [NSURL fileURLWithPath: [url path]];   // (without a file reference)
                offer(provider, typeOfFile(plain), kFile)->file = [plain retain];
                offer(provider, kFileURL, kItem)->item = [[[plain absoluteString] dataUsingEncoding: NSUTF8StringEncoding] retain];
                setSuggestedName(provider, NULL, [[plain path] lastPathComponent]);
            }
        }
        for (NSString *type in offered) {
            if ([type isEqualToString: kFileURL] || [type isEqualToString: kPaths] || [type rangeOfString: @"promise"].length) continue;
            LBItemForm *f = offer(provider, type, kItem);
            if (withData) f->item = [MSG(id, id)(item, S("dataForType:"), type) retain];
        }
        if ([forms(provider) count]) [out addObject: provider];
    }
    if (![out count]) for (NSString *path in (NSArray *) MSG(id, id)(pasteboard, S("propertyListForType:"), kPaths)) {   // (older sources)
        id provider = [[[C("NSItemProvider") alloc] init] autorelease];
        NSURL *url = [NSURL fileURLWithPath: path];
        offer(provider, typeOfFile(url), kFile)->file = [url retain];
        offer(provider, kFileURL, kItem)->item = [[[url absoluteString] dataUsingEncoding: NSUTF8StringEncoding] retain];
        setSuggestedName(provider, NULL, [path lastPathComponent]);
        [out addObject: provider];
    }
    return out;
}
/// What this provider puts on the pasteboard when it is dragged.
static id pasteboardWriter(id self, SEL cmd) {
    for (LBItemForm *f in forms(self)) if (f->kind == kObject && has(f->object, "writableTypesForPasteboard:")) return f->object;
    id item = [[[C("NSPasteboardItem") alloc] init] autorelease];
    for (LBItemForm *f in forms(self)) {
        __block NSData *got = nil;
        __block BOOL done = NO;
        if (f->kind == kFile) {
            got = [[[f->file absoluteString] dataUsingEncoding: NSUTF8StringEncoding] retain];
            if (got) MSG(signed char, id, id)(item, S("setData:forType:"), got, kFileURL);
            [got release];
            continue;
        }
        loadData(self, f, ^(NSData *data, NSError *error) { got = [data retain]; done = YES; });
        for (int i = 0; !done && i < 100; i++) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
        if (done && got) MSG(signed char, id, id)(item, S("setData:forType:"), got, f->type);
        if (done) [got release];
    }
    return item;
}
static void dragStarted(id self, SEL cmd, NSArray *providers) {
    NSArray *old = sDragged;
    sDragged = [providers copy];
    [old release];
    sDraggedCount = MSG(long)(dragPasteboard(), S("changeCount"));
}

__attribute__((constructor)) static void LBInstallItemProvider(void) {
    Class c = objc_getClass("NSItemProvider");
    if (c == Nil) return;
    const struct { const char *name; IMP imp; const char *types; } own[] = {
        {"initWithItem:typeIdentifier:", (IMP) initWithItem, "@32@0:8@16@24"}, {"initWithObject:", (IMP) initWithObject, "@24@0:8@16"},
        {"initWithContentsOfURL:", (IMP) initWithFile, "@24@0:8@16"}, {"registeredTypeIdentifiers", (IMP) types, "@16@0:8"},
        {"registeredTypeIdentifiersWithFileOptions:", (IMP) typesWithOptions, "@24@0:8q16"},
        {"hasItemConformingToTypeIdentifier:", (IMP) hasType, "c24@0:8@16"},
        {"hasRepresentationConformingToTypeIdentifier:fileOptions:", (IMP) hasTypeWithOptions, "c32@0:8@16q24"},
        {"registerItemForTypeIdentifier:loadHandler:", (IMP) registerItem, "v32@0:8@16@?24"},
        {"registerDataRepresentationForTypeIdentifier:visibility:loadHandler:", (IMP) registerData, "v40@0:8@16q24@?32"},
        {"registerFileRepresentationForTypeIdentifier:fileOptions:visibility:loadHandler:", (IMP) registerFile, "v48@0:8@16q24q32@?40"},
        {"registerObject:visibility:", (IMP) registerObjectOf, "v32@0:8@16q24"},
        {"suggestedName", (IMP) suggestedName, "@16@0:8"}, {"setSuggestedName:", (IMP) setSuggestedName, "v24@0:8@16"},
        {"copyWithZone:", (IMP) copyProvider, "@24@0:8^v16"},
        {"loadDataRepresentationForTypeIdentifier:completionHandler:", (IMP) loadDataFor, "@32@0:8@16@?24"},
        {"loadFileRepresentationForTypeIdentifier:completionHandler:", (IMP) loadFileFor, "@32@0:8@16@?24"},
        {"loadInPlaceFileRepresentationForTypeIdentifier:completionHandler:", (IMP) loadFileInPlace, "@32@0:8@16@?24"},
        {"loadItemForTypeIdentifier:options:completionHandler:", (IMP) loadItemFor, "v40@0:8@16@24@?32"},
        {"canLoadObjectOfClass:", (IMP) canLoad, "c24@0:8#16"}, {"loadObjectOfClass:completionHandler:", (IMP) loadObject, "@32@0:8#16@?24"},
        {"_lbPasteboardWriter", (IMP) pasteboardWriter, "@16@0:8"},
    };
    for (unsigned i = 0; i < sizeof own / sizeof *own; i++) class_replaceMethod(c, S(own[i].name), own[i].imp, own[i].types);
    class_replaceMethod(object_getClass((id) c), S("_lbProvidersFrom:withData:"), (IMP) providersFrom, "@28@0:8@16c24");
    class_replaceMethod(object_getClass((id) c), S("_lbDragStarted:"), (IMP) dragStarted, "v24@0:8@16");
}
