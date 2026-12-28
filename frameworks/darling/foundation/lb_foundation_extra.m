// LogicBridge: Foundation API Logic uses that darling-foundation lacks; linked into Foundation.framework.
#import <Foundation/Foundation.h>

#ifndef NSURLRelationshipContains
typedef NS_ENUM(NSInteger, NSURLRelationship) { NSURLRelationshipContains, NSURLRelationshipSame, NSURLRelationshipOther };
#endif

@implementation NSFileManager (LBRelationship)
// macOS 10.10: is `url` the directory itself, inside it, or elsewhere? (Path comparison after resolving symlinks.)
- (BOOL)getRelationship:(NSURLRelationship *)outRelationship ofDirectoryAtURL:(NSURL *)directoryURL
            toItemAtURL:(NSURL *)otherURL error:(NSError **)error
{
    if (outRelationship == NULL || directoryURL == nil || otherURL == nil) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
        return NO;
    }
    NSString *dir = [[[directoryURL URLByResolvingSymlinksInPath] path] stringByStandardizingPath];
    NSString *item = [[[otherURL URLByResolvingSymlinksInPath] path] stringByStandardizingPath];
    if ([item isEqualToString:dir]) *outRelationship = NSURLRelationshipSame;
    else if ([item hasPrefix:[dir hasSuffix:@"/"] ? dir : [dir stringByAppendingString:@"/"]]) *outRelationship = NSURLRelationshipContains;
    else *outRelationship = NSURLRelationshipOther;
    return YES;
}

- (BOOL)getRelationship:(NSURLRelationship *)outRelationship ofDirectory:(NSSearchPathDirectory)directory
               inDomain:(NSSearchPathDomainMask)domainMask toItemAtURL:(NSURL *)url error:(NSError **)error
{
    NSArray *dirs = [self URLsForDirectory:directory inDomains:domainMask ? domainMask : NSUserDomainMask];
    if ([dirs count] == 0) {
        if (outRelationship) *outRelationship = NSURLRelationshipOther;
        return YES;
    }
    for (NSURL *d in dirs) {
        NSURLRelationship r = NSURLRelationshipOther;
        if ([self getRelationship:&r ofDirectoryAtURL:d toItemAtURL:url error:error] && r != NSURLRelationshipOther) {
            if (outRelationship) *outRelationship = r;
            return YES;
        }
    }
    if (outRelationship) *outRelationship = NSURLRelationshipOther;
    return YES;
}
@end

// ---- NSMeasurementFormatter formatting (LogicBridge) ----
// darling-foundation has the class and its properties but no formatting. This formats the number with the formatter's
// NSNumberFormatter (default: decimal style, at most two fraction digits) followed by the unit's symbol.
// Not done (macOS does): conversion to the locale's preferred unit (the provided unit is always used, as with
// NSMeasurementFormatterUnitOptionsProvidedUnit) and spelled-out unit names for the long style (the symbol is used).
@interface NSMeasurementFormatter (LBFormatting)
@end
@implementation NSMeasurementFormatter (LBFormatting)
- (NSString *)stringFromUnit:(NSUnit *)unit { return unit != nil ? [unit symbol] : @""; }
- (NSString *)stringFromMeasurement:(NSMeasurement *)measurement
{
    if (measurement == nil) return @"";
    NSNumberFormatter *numbers = [self numberFormatter];
    NSString *number = nil;
    if (numbers != nil) number = [numbers stringFromNumber:[NSNumber numberWithDouble:[measurement doubleValue]]];
    if (number == nil) {
        NSNumberFormatter *plain = [[[NSNumberFormatter alloc] init] autorelease];
        [plain setNumberStyle:NSNumberFormatterDecimalStyle];
        [plain setMaximumFractionDigits:2];
        if ([self locale] != nil) [plain setLocale:[self locale]];
        number = [plain stringFromNumber:[NSNumber numberWithDouble:[measurement doubleValue]]] ?: [NSString stringWithFormat:@"%g", [measurement doubleValue]];
    }
    NSString *symbol = [[measurement unit] symbol] ?: @"";
    if ([symbol length] == 0) return number;
    BOOL attached = [self unitStyle] == NSFormattingUnitStyleShort || [symbol isEqualToString:@"%"] || [symbol hasPrefix:@"°"];
    return [NSString stringWithFormat:(attached ? @"%@%@" : @"%@ %@"), number, symbol];
}
- (NSString *)stringForObjectValue:(id)obj
{
    return [obj isKindOfClass:[NSMeasurement class]] ? [self stringFromMeasurement:obj] : nil;
}
@end

// LogicBridge diagnostic (LB_ZOMBIE=1): objects are not freed when deallocated; they become zombies of a class named
// after the original one, and any later retain, release, autorelease or other message to them is logged with the
// original class and the caller, then traps. Finds over-released objects. Memory is never given back in this mode.
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
extern void *objc_destructInstance(id obj);
static void LBZombieReport(id self, SEL _cmd, void *caller) {
    const char *name = class_getName(object_getClass(self)) + strlen("LBZombie_");
    Dl_info info;
    const char *image = "?"; unsigned long offset = 0;
    if (dladdr(caller, &info) && info.dli_fname) {
        const char *slash = strrchr(info.dli_fname, '/'), *back = strrchr(info.dli_fname, '\\');
        image = back > slash ? back + 1 : slash ? slash + 1 : info.dli_fname;
        offset = (unsigned long)((char *)caller - (char *)info.dli_fbase);
    }
    fprintf(stderr, "LB_ZOMBIE -[%s %s] sent to deallocated instance %p, from %s+0x%lx\n", name, sel_getName(_cmd), self, image, offset);
    void *frames[3] = { __builtin_return_address(1), __builtin_return_address(2), __builtin_return_address(3) };
    for (int i = 0; i < 3; i++)
        if (dladdr(frames[i], &info) && info.dli_fname) {
            const char *slash = strrchr(info.dli_fname, '/'), *back = strrchr(info.dli_fname, '\\');
            fprintf(stderr, "LB_ZOMBIE   %s+0x%lx %s\n", back > slash ? back + 1 : slash ? slash + 1 : info.dli_fname,
                    (unsigned long)((char *)frames[i] - (char *)info.dli_fbase), info.dli_sname ?: "");
        }
    Class zc = object_getClass(self);
    size_t count = 12;
    void **slots = (void **)self + 1;
    fprintf(stderr, "LB_ZOMBIE deallocated by:\n");
    for (size_t i = 0; i < count; i++) {
        if (slots[i] == NULL) continue;
        if (dladdr(slots[i], &info) && info.dli_fname) {
            const char *slash = strrchr(info.dli_fname, '/'), *back = strrchr(info.dli_fname, 92);
            fprintf(stderr, "LB_ZOMBIE   dealloc %s+0x%lx %s\n", back > slash ? back + 1 : slash ? slash + 1 : info.dli_fname,
                    (unsigned long)((char *)slots[i] - (char *)info.dli_fbase), info.dli_sname ?: "");
        } else break;
    }
    (void)zc;
    fflush(stderr);
    __builtin_trap();
}
static void LBZombieInitialize(id self, SEL _cmd) { }
static id LBZombieRetain(id self, SEL _cmd) { LBZombieReport(self, _cmd, __builtin_return_address(0)); return self; }
static void LBZombieRelease(id self, SEL _cmd) { LBZombieReport(self, _cmd, __builtin_return_address(0)); }
static id LBZombieForward(id self, SEL _cmd, SEL sel) { LBZombieReport(self, sel, __builtin_return_address(0)); return nil; }
static Class LBZombieClassFor(Class original) {
    char name[512];
    snprintf(name, sizeof name, "LBZombie_%s", class_getName(original));
    Class zombie = objc_getClass(name);
    if (zombie != Nil) return zombie;
    zombie = objc_allocateClassPair(Nil, name, 0);
    if (zombie == Nil) return objc_getClass(name);
    class_addMethod(zombie, @selector(retain), (IMP)LBZombieRetain, "@@:");
    class_addMethod(zombie, @selector(release), (IMP)LBZombieRelease, "v@:");
    class_addMethod(zombie, @selector(autorelease), (IMP)LBZombieRetain, "@@:");
    class_addMethod(zombie, @selector(forwardingTargetForSelector:), (IMP)LBZombieForward, "@@::");
    class_addMethod(object_getClass(zombie), @selector(initialize), (IMP)LBZombieInitialize, "v@:");
    objc_registerClassPair(zombie);
    return zombie;
}
static void LBZombieDealloc(id self, SEL _cmd) {
    Class original = object_getClass(self);
    size_t size = class_getInstanceSize(original);
    objc_destructInstance(self);
    object_setClass(self, LBZombieClassFor(original));
    // The frames that led to the deallocation are kept in the zombie's own bytes (after isa), as many as fit.
    void **slots = (void **)self + 1;
    size_t count = size > 8 ? (size - 8) / 8 : 0;
    if (count > 12) count = 12;
    void **frame = (void **)__builtin_frame_address(0);
    for (size_t i = 0; i < count; i++) {
        if (frame == NULL || ((uintptr_t)frame & 7) != 0) { slots[i] = NULL; continue; }
        slots[i] = frame[1];
        void **next = (void **)frame[0];
        frame = next > frame ? next : NULL;
    }
}
__attribute__((constructor)) static void LBInstallZombies(void) {
    if (getenv("LB_ZOMBIE") == NULL) return;
    Method dealloc = class_getInstanceMethod([NSObject class], @selector(dealloc));
    if (dealloc != NULL) {
        method_setImplementation(dealloc, (IMP)LBZombieDealloc);
        fprintf(stderr, "LB_ZOMBIE enabled: deallocated objects are kept as zombies\n");
    }
}

// LogicBridge diagnostic (LB_TRACE_SQLITE=1): SQLite's own error log (every failing statement, open or I/O call with
// its message), registered before SQLite initializes.
static void LBSQLiteLog(void *unused, int code, const char *message) {
    fprintf(stderr, "LB_SQLITE %d: %s\n", code, message ? message : "");
    fflush(stderr);
}
__attribute__((constructor)) static void LBInstallSQLiteLog(void) {
    if (getenv("LB_TRACE_SQLITE") == NULL) return;
    void *library = dlopen("/usr/lib/libsqlite3.dylib", RTLD_NOW);
    int (*config)(int, ...) = library ? (int (*)(int, ...))dlsym(library, "sqlite3_config") : NULL;
    int result = config ? config(16 /* SQLITE_CONFIG_LOG */, LBSQLiteLog, NULL) : -1;
    fprintf(stderr, "LB_SQLITE log %s (%d)\n", result == 0 ? "enabled" : "not available", result);
}
