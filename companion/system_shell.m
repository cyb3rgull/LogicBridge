// LogicBridge (R564): what a program hands to the system. NSWorkspace raised for all of it, so "Show in Explorer", links to web pages, the user guide and
// the icons of files did nothing; and what was moved to the trash went into a folder nobody sees. The host asks Windows (runtime/lb_filedlg.hpp,
// lbws_shell_...): pages and files open as they do from Explorer, files are shown selected in their folder, and the trash is the recycle bin.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <ctype.h>
#include <stdlib.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define GUIDE "https://support.apple.com/guide/logicpro/"
static int (*sOpen)(const char *), (*sShow)(const char *), (*sTrash)(const char *), (*sIcon)(const char *, unsigned, unsigned *);

static void openGuide(NSString *page);
static BOOL openURL(NSURL *url) {
    if (url == nil) return NO;
    if ([url isFileURL]) return sOpen([[url path] fileSystemRepresentation]) != 0;
    NSString *text = [url absoluteString];
    if ([[url scheme] caseInsensitiveCompare: @"help"] == NSOrderedSame) { // (a page of the user guide: help:anchor='lgcp...' bookID=...)
        NSRange a = [text rangeOfString: @"anchor='"], end = a.length ? [text rangeOfString: @"'" options: 0 range: NSMakeRange(NSMaxRange(a), [text length] - NSMaxRange(a))] : a;
        openGuide(end.length ? [text substringWithRange: NSMakeRange(NSMaxRange(a), end.location - NSMaxRange(a))] : nil);
        return YES;
    }
    if ([text hasPrefix: @"x-apple.systempreferences:"]) // (System Settings: Windows has the page as well)
        text = [text rangeOfString: @"Microphone"].length ? @"ms-settings:privacy-microphone" : [text rangeOfString: @"Privacy"].length ? @"ms-settings:privacy" : @"ms-settings:";
    return sOpen([text UTF8String]) != 0;
}
static id failure(void) { return [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileNoSuchFileError userInfo: nil]; }
static id program(void) { return MSG(id)(MSG(id)(MSG(id)((id) objc_getClass("NSRunningApplication"), S("alloc")), S("init")), S("autorelease")); }

static signed char LBOpenURL(id self, SEL cmd, NSURL *url) { return openURL(url); }
static void LBOpenURLThen(id self, SEL cmd, NSURL *url, id how, void (^done)(id, id)) { BOOL ok = openURL(url); if (done) done(ok ? program() : nil, ok ? nil : failure()); }
static void LBOpenURLsThen(id self, SEL cmd, NSArray *urls, NSURL *with, id how, void (^done)(id, id)) {
    BOOL ok = [urls count] != 0;
    for (NSURL *url in urls) ok = openURL(url) && ok;
    if (done) done(ok ? program() : nil, ok ? nil : failure());
}
static void LBOpenProgram(id self, SEL cmd, NSURL *url, id how, void (^done)(id, id)) { if (done) done(nil, failure()); } // (a Mac program is not there)
static signed char LBOpenFile(id self, SEL cmd, NSString *path) { return path != nil && sOpen([path fileSystemRepresentation]) != 0; }
static signed char LBOpenFileWith(id self, SEL cmd, NSString *path, NSString *with) { return LBOpenFile(self, cmd, path); }
static signed char LBShowFile(id self, SEL cmd, NSString *path, NSString *root) { return [path length] ? sShow([path fileSystemRepresentation]) != 0 : [root length] ? LBOpenFile(self, cmd, root) : NO; }
static NSString *lines(NSArray *urls) {
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *url in urls) if ([url isFileURL] && [url path]) [paths addObject: [url path]];
    return [paths componentsJoinedByString: @"\n"];
}
static void LBShowFiles(id self, SEL cmd, NSArray *urls) { NSString *all = lines(urls); if ([all length]) sShow([all fileSystemRepresentation]); }

static signed char (*sToTrash)(id, SEL, NSURL *, NSURL **, NSError **);
static signed char LBToTrash(id self, SEL cmd, NSURL *url, NSURL **where, NSError **error) {
    if (![url isFileURL] || ![self fileExistsAtPath: [url path]]) return sToTrash(self, cmd, url, where, error); // (its own errors)
    if (where) *where = nil;
    if (error) *error = nil;
    if (sTrash([[url path] fileSystemRepresentation])) return YES;
    if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnknownError userInfo: [NSDictionary dictionaryWithObject: url forKey: NSURLErrorKey]];
    return NO;
}
static signed char LBFileOperation(id self, SEL cmd, NSString *what, NSString *from, NSString *to, NSArray *files, long *tag) {
    BOOL ok = [what isEqual: @"recycle"] && [files count];
    if (ok) for (NSString *file in files) ok = sTrash([[from stringByAppendingPathComponent: file] fileSystemRepresentation]) && ok;
    if (tag) *tag = ok ? 0 : -1;
    return ok;
}

// Kinds of files, by their names.
static CFStringRef (*sTypeOfTag)(CFStringRef, CFStringRef, CFStringRef), (*sTagOfType)(CFStringRef, CFStringRef); static Boolean (*sConforms)(CFStringRef, CFStringRef);
static id typeOfEnding(NSString *ending) { return [ending length] && sTypeOfTag ? [(id) sTypeOfTag(CFSTR("public.filename-extension"), (CFStringRef) ending, NULL) autorelease] : nil; }
static signed char LBConforms(id self, SEL cmd, NSString *type, NSString *to) { return type && to && ([type isEqual: to] || (sConforms && sConforms((CFStringRef) type, (CFStringRef) to))); }
static id LBEndingOfType(id self, SEL cmd, NSString *type) { return type && sTagOfType ? [(id) sTagOfType((CFStringRef) type, CFSTR("public.filename-extension")) autorelease] : nil; }
static signed char LBPackage(id self, SEL cmd, NSString *path) {
    BOOL folder = NO; NSString *ending = [[path pathExtension] lowercaseString];
    if (![ending length] || ![[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &folder] || !folder) return NO;
    if ([[NSArray arrayWithObjects: @"logicx", @"band", @"app", @"bundle", @"component", @"plugin", @"framework", @"concert", @"fcpxmld", @"vst3", @"rtfd", @"pkg", nil] containsObject: ending]) return YES;
    return LBConforms(self, cmd, typeOfEnding(ending), @"com.apple.package");
}
static id LBTypeOfFile(id self, SEL cmd, NSString *path, NSError **error) {
    BOOL folder = NO;
    if (error) *error = nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &folder]) { if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileReadNoSuchFileError userInfo: nil]; return nil; }
    id type = typeOfEnding([path pathExtension]);
    if (folder) return type && LBPackage(self, cmd, path) ? type : @"public.folder";
    return type ? type : @"public.data";
}
static signed char LBEndingFits(id self, SEL cmd, NSString *ending, NSString *type) { return LBConforms(self, cmd, typeOfEnding(ending), type); }
static signed char LBFileInfo(id self, SEL cmd, NSString *path, NSString **with, NSString **type) {
    if (with) *with = nil;
    if (type) *type = [path pathExtension];
    return [[NSFileManager defaultManager] fileExistsAtPath: path];
}

// Icons: those Windows shows. An ending has one icon for all its files, but programs and shortcuts bring their own.
static id picture(const char *what) {
    id image = MSG(id, CGSize)(MSG(id)((id) objc_getClass("NSImage"), S("alloc")), S("initWithSize:"), CGSizeMake(32, 32)); BOOL any = NO;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    static const struct { unsigned pixels; double points; } sizes[] = {{20, 16}, {32, 16}, {40, 32}, {64, 32}, {256, 128}};
    for (int i = 0; i < 5; i++) {
        unsigned n = sizes[i].pixels; NSMutableData *data = [NSMutableData dataWithLength: n * n * 4];
        if (!sIcon(what, n, [data mutableBytes])) continue;
        CGDataProviderRef from = CGDataProviderCreateWithCFData((CFDataRef) data);
        CGImageRef made = CGImageCreate(n, n, 8, 32, n * 4, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little, from, NULL, true, kCGRenderingIntentDefault);
        id rep = made ? MSG(id, CGImageRef)(MSG(id)((id) objc_getClass("NSBitmapImageRep"), S("alloc")), S("initWithCGImage:"), made) : nil;
        if (rep) { MSG(void, CGSize)(rep, S("setSize:"), CGSizeMake(sizes[i].points, sizes[i].points)); MSG(void, id)(image, S("addRepresentation:"), rep); [rep release]; any = YES; }
        if (made) CGImageRelease(made);
        CGDataProviderRelease(from);
    }
    CGColorSpaceRelease(space);
    if (!any) { [image release]; return nil; }
    return [image autorelease];
}
static id iconNamed(NSString *key) {
    static NSMutableDictionary *kept; id image;
    @synchronized ([NSFileManager class]) {
        if (kept == nil) kept = [NSMutableDictionary new];
        image = [kept objectForKey: key];
        if (image == nil && (image = picture([key fileSystemRepresentation])) != nil) [kept setObject: image forKey: key];
    }
    return [[image copy] autorelease]; // (whoever gets it may change its size)
}
static id LBIconForFile(id self, SEL cmd, NSString *path) {
    BOOL folder = NO; NSString *ending = [[path pathExtension] lowercaseString]; id image = nil;
    if (path == nil) return nil;
    if ([[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &folder] && (folder || [[NSArray arrayWithObjects: @"exe", @"lnk", @"ico", @"url", nil] containsObject: ending]))
        image = picture([path fileSystemRepresentation]); // (drives, the user's folders and projects have their own)
    if (image == nil) image = iconNamed(folder ? @"/" : [@"." stringByAppendingString: [ending length] ? ending : @"-"]);
    return image;
}
static id LBIconForFiles(id self, SEL cmd, NSArray *paths) { return [paths count] == 1 ? LBIconForFile(self, cmd, [paths objectAtIndex: 0]) : iconNamed(@".-"); }
static id LBIconForType(id self, SEL cmd, NSString *type) {
    if ([type isEqual: @"public.folder"] || [type isEqual: @"public.directory"]) return iconNamed(@"/");
    NSString *ending = [type rangeOfString: @"."].length ? LBEndingOfType(self, cmd, type) : type;
    return iconNamed([@"." stringByAppendingString: [ending length] ? [ending lowercaseString] : @"-"]);
}
static id LBIconForContentType(id self, SEL cmd, id type) { return LBIconForType(self, cmd, MSG(id)(type, S("identifier"))); }

static signed char LBNo(id self, SEL cmd) { return 0; }
static id LBNothing(id self, SEL cmd, id with) { return nil; }
static id LBNone(id self, SEL cmd) { return [NSArray array]; }
static void LBQuiet(id self, SEL cmd) { }
static void LBQuietAbout(id self, SEL cmd, id about) { }

// The user guide: Apple keeps it on the web, a page's anchor is part of its address.
static void openGuide(NSString *page) {
    BOOL fits = [page length] > 6 && [page length] < 24 && [page hasPrefix: @"lg"];
    for (NSUInteger i = 0; fits && i < [page length]; i++) { unichar c = [page characterAtIndex: i]; fits = c < 128 && isalnum(c); }
    sOpen([[NSString stringWithFormat: @GUIDE "%@/mac", fits ? page : @"welcome"] UTF8String]);
}
static void LBOpenAnchor(id self, SEL cmd, NSString *anchor, id book) { openGuide(anchor); }
static void LBShowHelp(id self, SEL cmd, id sender) { openGuide(nil); }

static void LBRecycle(id self, SEL cmd, NSArray *urls, void (^done)(id, id)) {
    NSMutableDictionary *gone = [NSMutableDictionary dictionary]; BOOL all = YES;
    for (NSURL *url in urls) if ([url isFileURL] && sTrash([[url path] fileSystemRepresentation])) [gone setObject: url forKey: url]; else all = NO;
    if (done) done(gone, all ? nil : failure());
}
static id LBOpenURLWith(id self, SEL cmd, NSURL *url, NSUInteger options, id how, NSError **error) { if (openURL(url)) return program(); if (error) *error = failure(); return nil; }

static void put(const char *name, const char *selector, IMP imp, const char *types) {
    Class c = objc_getClass(name); Method m = c ? class_getInstanceMethod(c, S(selector)) : NULL;
    if (c == Nil || class_addMethod(c, S(selector), imp, types)) return;
    method_setImplementation(m, imp);
}
// R565: a drive is shown by the name Explorer gives it ("Windows (C:)", from the host: LB_WINDOWS_PLACES=title|guest path|…), the folder of all of them as "This PC".
static id (*sNameOf)(id, SEL, NSString *);
static id LBNameOf(id self, SEL _cmd, NSString *path) {
    if ([path isEqualToString: @"/Volumes"]) return @"This PC";
    if ([path length] == 10 && [path hasPrefix: @"/Volumes/"]) {
        const char *text = getenv("LB_WINDOWS_PLACES");
        NSArray *places = text ? [[NSString stringWithUTF8String: text] componentsSeparatedByString: @"|"] : nil;
        for (NSUInteger i = 0; i + 1 < [places count]; i += 2)
            if ([[places objectAtIndex: i + 1] caseInsensitiveCompare: path] == NSOrderedSame) return [places objectAtIndex: i];
        return [NSString stringWithFormat: @"%@:", [path substringFromIndex: 9]]; // (plugged in since)
    }
    return sNameOf(self, _cmd, path);
}

__attribute__((constructor)) static void LBInstallSystemShell(void) {
    *(void **) &sOpen = dlsym(RTLD_DEFAULT, "lbws_shell_open"); *(void **) &sShow = dlsym(RTLD_DEFAULT, "lbws_shell_show");
    *(void **) &sTrash = dlsym(RTLD_DEFAULT, "lbws_shell_trash"); *(void **) &sIcon = dlsym(RTLD_DEFAULT, "lbws_shell_icon");
    if (!sOpen || !sShow || !sTrash || !sIcon) return; // (an older host)
    *(void **) &sTypeOfTag = dlsym(RTLD_DEFAULT, "UTTypeCreatePreferredIdentifierForTag"); *(void **) &sTagOfType = dlsym(RTLD_DEFAULT, "UTTypeCopyPreferredTagWithClass"); *(void **) &sConforms = dlsym(RTLD_DEFAULT, "UTTypeConformsTo");
    for (int i = 0; i < 2; i++) { // (the shared object is of the second class, with methods of its own for much of it)
    const char *w = i ? "MacWorkspace" : "NSWorkspace";
    put(w, "openURL:", (IMP) LBOpenURL, "c24@0:8@16");
    put(w, "openURL:configuration:completionHandler:", (IMP) LBOpenURLThen, "v40@0:8@16@24@?32");
    put(w, "openURLs:withApplicationAtURL:configuration:completionHandler:", (IMP) LBOpenURLsThen, "v48@0:8@16@24@32@?40");
    put(w, "openApplicationAtURL:configuration:completionHandler:", (IMP) LBOpenProgram, "v40@0:8@16@24@?32");
    put(w, "openFile:", (IMP) LBOpenFile, "c24@0:8@16");
    put(w, "openFile:withApplication:", (IMP) LBOpenFileWith, "c32@0:8@16@24");
    put(w, "selectFile:inFileViewerRootedAtPath:", (IMP) LBShowFile, "c32@0:8@16@24");
    put(w, "activateFileViewerSelectingURLs:", (IMP) LBShowFiles, "v24@0:8@16");
    put(w, "URLForApplicationWithBundleIdentifier:", (IMP) LBNothing, "@24@0:8@16");
    put(w, "URLForApplicationToOpenURL:", (IMP) LBNothing, "@24@0:8@16");
    put(w, "absolutePathForAppBundleWithIdentifier:", (IMP) LBNothing, "@24@0:8@16");
    put(w, "fullPathForApplication:", (IMP) LBNothing, "@24@0:8@16");
    put(w, "launchedApplications", (IMP) LBNone, "@16@0:8");
    put(w, "noteFileSystemChanged", (IMP) LBQuiet, "v16@0:8");
    put(w, "noteFileSystemChanged:", (IMP) LBQuietAbout, "v24@0:8@16");
    put(w, "performFileOperation:source:destination:files:tag:", (IMP) LBFileOperation, "c56@0:8@16@24@32@40^q48");
    put(w, "isFilePackageAtPath:", (IMP) LBPackage, "c24@0:8@16");
    put(w, "typeOfFile:error:", (IMP) LBTypeOfFile, "@32@0:8@16^@24");
    put(w, "type:conformsToType:", (IMP) LBConforms, "c32@0:8@16@24");
    put(w, "filenameExtension:isValidForType:", (IMP) LBEndingFits, "c32@0:8@16@24");
    put(w, "preferredFilenameExtensionForType:", (IMP) LBEndingOfType, "@24@0:8@16");
    put(w, "getInfoForFile:application:type:", (IMP) LBFileInfo, "c40@0:8@16^@24^@32");
    put(w, "iconForFile:", (IMP) LBIconForFile, "@24@0:8@16");
    put(w, "iconForFiles:", (IMP) LBIconForFiles, "@24@0:8@16");
    put(w, "iconForFileType:", (IMP) LBIconForType, "@24@0:8@16");
    put(w, "iconForContentType:", (IMP) LBIconForContentType, "@24@0:8@16");
    put(w, "recycleURLs:completionHandler:", (IMP) LBRecycle, "v32@0:8@16@?24");
    put(w, "openURL:options:configuration:error:", (IMP) LBOpenURLWith, "@48@0:8@16Q24@32^@40");
    }
    put("NSHelpManager", "openHelpAnchor:inBook:", (IMP) LBOpenAnchor, "v32@0:8@16@24");
    put("NSApplication", "showHelp:", (IMP) LBShowHelp, "v24@0:8@16");
    Method n = class_getInstanceMethod(objc_getClass("NSFileManager"), S("displayNameAtPath:"));
    if (n) *(IMP *) &sNameOf = method_setImplementation(n, (IMP) LBNameOf);
    Method m = class_getInstanceMethod(objc_getClass("NSFileManager"), S("trashItemAtURL:resultingItemURL:error:"));
    if (m) *(IMP *) &sToTrash = method_setImplementation(m, (IMP) LBToTrash);
}
