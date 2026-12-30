// LogicBridge: an object that goes while others still observe it takes its list of observers along (R581).
// Foundation keeps the lists in a table by address. NSKVODeallocate says in the log that observers were left and leaves the list in the table: a new
// object at the same address then has the observers of the old one, and tells objects that may be long gone themselves. Since macOS 10.13 such an
// object may go without a word, and Logic relies on it: a song left 5,500 lists with 62,000 entries. Here the list leaves the table before the memory
// of the object is given back. Entries that follow a path are observers themselves, of the objects on that path: such a list is only taken out of the
// table, not freed. A key that stands for other plain keys of the same object has nothing of the kind.
// Second: -removeObserver:… takes a reference to the list and gives it back only when the list became empty, so every list that ever lost one of several
// observers stayed for good. Third: NSManagedObject keeps the address of its list itself, and nobody gave the list back when such an object went: 5,000 lists
// with 40,000 entries a song, from the library of sounds. Fourth: a class that tells of its changes itself (automaticallyNotifiesObserversForKey: NO, as every
// managed object) is never exchanged for one that comes by NSKVODeallocate, so its objects get their end with the first observer. LB_NO_KVO_DEALLOC=1: off.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <libkern/OSAtomic.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static CFMutableDictionaryRef *sTable;
static OSSpinLock *sLock;
static NSRecursiveLock **sRegistration;
static Class sPlain;
static ptrdiff_t sAffecting;
static char sEndKey;
static IMP sDeallocate;

static BOOL plainKey(id property) {
    if (object_getClass(property) != sPlain) return NO;
    for (id other in *(NSArray **) ((char *) (void *) property + sAffecting)) if (object_getClass(other) != sPlain) return NO; // (the list has the keys behind keys too)
    return YES;
}
static id listOf(id object) { // (retained)
    OSSpinLockLock(sLock);
    id list = *sTable ? (id) CFDictionaryGetValue(*sTable, object) : nil;
    [list retain];
    OSSpinLockUnlock(sLock);
    return list;
}
// Belongs to the object that goes and goes as one of the last things of it, just before its memory does.
@interface LBObservedEnd : NSObject { @public void *object; id own; } @end // own: the list of an object that keeps it itself (retained)
@implementation LBObservedEnd
- (void) dealloc {
    id list = nil;
    [*sRegistration lock];
    OSSpinLockLock(sLock);
    if (*sTable != NULL && (list = (id) CFDictionaryGetValue(*sTable, object)) != nil) {
        [list retain];
        CFDictionaryRemoveValue(*sTable, object);
    }
    OSSpinLockUnlock(sLock);
    [*sRegistration unlock];
    if (own != nil) {
        if (list == nil && (id) [(NSObject *) object observationInfo] == own) list = own; // (its variables are still there; what it held is given back below)
        [own release];
    }
    if (list != nil) {
        BOOL plain = YES;
        NSArray *entries = [((id (*)(id, SEL)) objc_msgSend)(list, @selector(observances)) copy];
        for (id entry in entries) {
            id property = ((id (*)(id, SEL)) objc_msgSend)(entry, @selector(property));
            if (!plainKey(property)) { plain = NO; break; }
        }
        if (plain) {
            for (id entry in entries) if ([entry retainCount] > 2) [entry autorelease]; // (addObserver leaves one for removeObserver to give back)
            [list autorelease];
        }
        [entries release];
    }
    [super dealloc];
}
@end
static void giveEnd(id self) { // (one for the whole life of the object: exchanged for another it would do its work too early)
    id list = listOf(self), own = list ? nil : (id) [self observationInfo];
    LBObservedEnd *end = objc_getAssociatedObject(self, &sEndKey);
    if (end != nil) {
        if (end->own != own) { [own retain]; [end->own release]; end->own = own; }
    } else if (list != nil || own != nil) {
        end = [[LBObservedEnd alloc] init];
        end->object = self;
        end->own = [own retain];
        objc_setAssociatedObject(self, &sEndKey, end, OBJC_ASSOCIATION_RETAIN);
        [end release];
    }
    [list release];
}
static void (*sAdd)(id, SEL, id, id, NSUInteger, void *);
static void addEntry(id self, SEL cmd, id observer, id property, NSUInteger options, void *context) { // (under the lock of the registration)
    sAdd(self, cmd, observer, property, options, context);
    if (class_getMethodImplementation(object_getClass(self), @selector(dealloc)) != sDeallocate) giveEnd(self);
}
static void deallocate(id self, SEL cmd) {
    struct objc_super above = {self, class_getSuperclass(object_getClass(self))};
    giveEnd(self);
    ((void (*)(struct objc_super *, SEL)) objc_msgSendSuper)(&above, cmd);
}
static void (*sRemove)(id, SEL, id, id, id);
static void removeEntry(id self, SEL cmd, id observer, id property, id entry) {
    id list = [(id) [self observationInfo] retain];
    sRemove(self, cmd, observer, property, entry);
    if (list != nil && (id) [self observationInfo] == list) { // the reference it took and kept
        if ([((id (*)(id, SEL)) objc_msgSend)(list, @selector(observances)) count] == 0) {
            id common = listOf(self);
            [self setObservationInfo:NULL];
            if (common == nil) [list release]; // (an object that keeps the list itself does not let go of it)
            [common release];
        }
        [list release];
    }
    [list release];
}
static void find(const char *const *names, void **found, int count) { // the names an image keeps for itself
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *path = _dyld_get_image_name(i);
        if (path == NULL || strstr(path, "/Foundation.framework/") == NULL) continue;
        const struct mach_header_64 *head = (const struct mach_header_64 *) _dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct symtab_command *table = NULL; const struct segment_command_64 *edit = NULL;
        const struct load_command *c = (const struct load_command *) (head + 1);
        for (uint32_t n = 0; n < head->ncmds; n++, c = (const struct load_command *) ((const char *) c + c->cmdsize)) {
            if (c->cmd == LC_SYMTAB) table = (const struct symtab_command *) c;
            if (c->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *) c)->segname, "__LINKEDIT") == 0) edit = (const struct segment_command_64 *) c;
        }
        if (table == NULL || edit == NULL) return;
        const char *base = (const char *) (slide + edit->vmaddr - edit->fileoff), *strings = base + table->stroff;
        const struct nlist_64 *all = (const struct nlist_64 *) (base + table->symoff);
        for (uint32_t s = 0; s < table->nsyms; s++) {
            if ((all[s].n_type & N_STAB) || (all[s].n_type & N_TYPE) != N_SECT) continue;
            const char *name = strings + all[s].n_un.n_strx;
            for (int k = 0; k < count; k++) if (found[k] == NULL && strcmp(name, names[k]) == 0) found[k] = (void *) (slide + all[s].n_value);
        }
        return;
    }
}
__attribute__((constructor)) static void install(void) {
    if (getenv("LB_NO_KVO_DEALLOC")) return;
    static const char *const names[] = {"_NSKVODeallocate", "__NSKeyValueGlobalObservationInfo", "__NSKeyValueObservationInfoSpinLock", "___NSKeyValueObserverRegisterationLock"};
    void *found[4] = {0};
    find(names, found, 4);
    sPlain = objc_getClass("NSKeyValueUnnestedProperty");
    Ivar v = sPlain ? class_getInstanceVariable(sPlain, "_affectingProperties") : NULL;
    unsigned char *at = found[0];
    if (at == NULL || at[0] != 0x55 || !found[1] || !found[2] || !found[3] || v == NULL) { fprintf(stderr, "LB_KVO_DEALLOC not installed %p %p %p %p %p\n", found[0], found[1], found[2], found[3], v); return; }
    sTable = found[1]; sLock = found[2]; sRegistration = found[3]; sAffecting = ivar_getOffset(v);
    const uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) at & ~(page - 1), to = ((uintptr_t) at + 12 + page - 1) & ~(page - 1);
    if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE | PROT_EXEC) != 0) return;
    const uint64_t target = (uint64_t) (uintptr_t) deallocate;
    at[0] = 0x48; at[1] = 0xb8; memcpy(at + 2, &target, 8); at[10] = 0xff; at[11] = 0xe0; // mov rax, target; jmp rax
    mprotect((void *) from, to - from, PROT_READ | PROT_EXEC);
    Method remove = class_getInstanceMethod([NSObject class], @selector(_removeObserver:forProperty:optionalObservance:));
    Method add = class_getInstanceMethod([NSObject class], @selector(addObserver:forProperty:options:context:));
    sDeallocate = (IMP) at;
    if (add) sAdd = (void (*)(id, SEL, id, id, NSUInteger, void *)) method_setImplementation(add, (IMP) addEntry);
    else fprintf(stderr, "LB_KVO_DEALLOC no addObserver:forProperty:\n");
    if (remove) sRemove = (void (*)(id, SEL, id, id, id)) method_setImplementation(remove, (IMP) removeEntry);
}
