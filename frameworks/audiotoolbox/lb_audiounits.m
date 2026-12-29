// LogicBridge: Audio Components and Audio Units for the guest.
//
// * The component list: what a program registers itself (AudioComponentRegister) and the Windows plug-ins (VST 3) that are installed.
//   Those appear as Audio Units of the types aufx (effect), aumu (instrument) and aumi (notes in and out, no sound); subtype and manufacturer are made from the plug-in's
//   class identifier and vendor, so a project finds them again.
// * AudioUnit... and MusicDevice... go through the component's own table of functions, as documented for version 2 units.
// * AUEventListener and AUParameterListener.
// * The unit that stands for a Windows plug-in (struct Plug). Its values are the plug-in's normalized ones (0 to 1), or steps.
// LB_TRACE_AU=1: every call with its result.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "lb_au.h"
#define EXPORT __attribute__((visibility("default")))
#define COUNT(a) (sizeof(a) / sizeof *(a))

static int tracing(void) { static int on = -1; if (on < 0) on = getenv("LB_TRACE_AU") != NULL; return on; }
#define TRACE(...) do { if (tracing()) fprintf(stderr, "LB_AU " __VA_ARGS__); } while (0)
static const char *code(OSType t) { static __thread char s[4][5]; static __thread int n; char *c = s[n++ & 3]; for (int i = 0; i < 4; i++) { char x = (char) (t >> (24 - 8 * i)); c[i] = x >= 32 && x < 127 ? x : '.'; } c[4] = 0; return c; }

// ---- components
struct Component { Description about; CFStringRef name; UInt32 version; Factory factory; int entry; /* of the host's list, or -1 */ CFURLRef where; char *binary, *symbol; /* of a macOS unit: its program and the function that makes it */ };
struct Instance { UInt32 magic; ComponentRef component; Interface *calls; void *(*lookup)(SInt16); };
enum { kMagic = 0x4C424155 };
static struct Component *sComponents[4096]; static int sCount;
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static Interface *plugFactory(const Description *);
static void makeManager(void);

static UInt32 hash(const char *s) { UInt32 h = 2166136261u; while (*s) h = (h ^ (UInt8) *s++) * 16777619u; return h; }
static OSType four(UInt32 h) { static const char set[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"; OSType t = 0; for (int i = 0; i < 4; i++, h /= 62) t = t << 8 | (UInt8) set[h % 62]; return t; }
static UInt32 versionOf(const char *s) { unsigned a = 0, b = 0, c = 0; sscanf(s, "%u.%u.%u", &a, &b, &c); return (a & 0xFFFF) << 16 | (b & 0xFF) << 8 | (c & 0xFF); }
static void findMacUnits(void);
static void findPlugIns(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        findMacUnits();
        if (lbv3_count == NULL || getenv("LB_NO_VST3")) return;
        int n = lbv3_count();
        for (int i = 0; i < n && sCount < (int) COUNT(sComponents); i++) {
            V3Entry e; if (lbv3_entry(i, &e) != 0) continue;
            struct Component *c = calloc(1, sizeof *c);
            char maker[128]; int k = 0; for (const char *p = e.vendor; *p && k < 127; p++) if (*p != ' ') maker[k++] = *p; maker[k] = 0;
            char known[4096]; const BOOL notes = lbv3_process_midi && lbv3_about(i, known, sizeof known) == 0 && strstr(known, "\tmidi");
            c->about = (Description) {notes ? 'aumi' : e.instrument ? 'aumu' : 'aufx', four(hash(e.cid)), four(hash(maker) | 1), 0, 0};
            // A manufacturer code needs a capital letter: Apple keeps those without one.
            if ((c->about.maker >> 24) - 'A' > 25u) c->about.maker = (c->about.maker & 0xFFFFFF) | (UInt32) ('A' + (c->about.maker >> 24) % 26) << 24;
            for (int j = 0; j < sCount; j++) if (sComponents[j]->about.type == c->about.type && sComponents[j]->about.subtype == c->about.subtype && sComponents[j]->about.maker == c->about.maker) { c->about.subtype++; j = -1; }
            c->name = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@: %@"), [NSString stringWithUTF8String: e.vendor] ?: @"Unknown", [NSString stringWithUTF8String: e.name] ?: @"?");
            c->version = versionOf(e.version); c->factory = plugFactory; c->entry = i;
            NSString *path = [NSString stringWithUTF8String: e.path];
            if (path) { path = [path stringByReplacingOccurrencesOfString: @"\\" withString: @"/"]; if ([path length] > 2 && [path characterAtIndex: 1] == ':') path = [NSString stringWithFormat: @"/Volumes/%@%@", [path substringToIndex: 1], [path substringFromIndex: 2]]; c->where = (CFURLRef) [[NSURL fileURLWithPath: path] retain]; }
            sComponents[sCount++] = c;
            TRACE("component %s %s %s version %x \"%s\"\n", code(c->about.type), code(c->about.subtype), code(c->about.maker), (unsigned) c->version, [(NSString *) c->name UTF8String]);
        }
    });
}
// R579: Audio Units made for macOS (*.component), where macOS has them: the program's own folder of plug-ins and the user's. The list comes from their
// Info.plist, as on macOS; the program itself is loaded when the first unit is made (InstanceNew).
static OSType typeOf(NSString *s);
static BOOL runsHere(NSString *file) { // it has a part for the processor the program runs on (x86_64); one for Apple's own processors alone can't run here
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath: file]; NSData *d = [h readDataOfLength: 4096]; [h closeFile];
    const UInt8 *p = [d bytes]; const NSUInteger n = [d length];
    #define BE(q) ((UInt32) p[q] << 24 | (UInt32) p[(q) + 1] << 16 | (UInt32) p[(q) + 2] << 8 | p[(q) + 3])
    if (n < 32) return NO;
    if (p[0] == 0xCF && p[1] == 0xFA && p[2] == 0xED && p[3] == 0xFE) return p[4] == 7 && p[7] == 1;
    const UInt32 magic = BE(0), count = BE(4), step = magic == 0xCAFEBABF ? 32 : 20;
    if (magic != 0xCAFEBABE && magic != 0xCAFEBABF) return NO;
    for (UInt32 i = 0; i < count && 8 + (NSUInteger) (i + 1) * step <= n; i++) if (BE(8 + i * step) == 0x01000007) return YES;
    #undef BE
    return NO;
}
static void findMacUnits(void) { // (with nobody else in the list yet)
    if (getenv("LB_NO_AU")) return;
    @autoreleasepool {
        NSFileManager *files = [NSFileManager defaultManager];
        for (NSString *folder in @[@"/Library/Audio/Plug-Ins/Components", [NSHomeDirectory() stringByAppendingPathComponent: @"Library/Audio/Plug-Ins/Components"]])
            for (NSString *one in [[files contentsOfDirectoryAtPath: folder error: NULL] sortedArrayUsingSelector: @selector(compare:)]) {
                if (![[one pathExtension] isEqual: @"component"]) continue;
                NSString *bundle = [folder stringByAppendingPathComponent: one];
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile: [bundle stringByAppendingPathComponent: @"Contents/Info.plist"]];
                NSString *program = [info objectForKey: @"CFBundleExecutable"]; NSArray *units = [info objectForKey: @"AudioComponents"];
                if (![program isKindOfClass: [NSString class]] || ![units isKindOfClass: [NSArray class]]) { TRACE("%s: no list of units in it\n", [bundle UTF8String]); continue; }
                NSString *binary = [[bundle stringByAppendingPathComponent: @"Contents/MacOS"] stringByAppendingPathComponent: program];
                if (!runsHere(binary)) { fprintf(stderr, "LB_AU %s is not made for Intel processors, left out\n", [bundle UTF8String]); continue; }
                for (NSDictionary *u in units) {
                    if (![u isKindOfClass: [NSDictionary class]] || sCount >= (int) COUNT(sComponents)) continue;
                    NSString *symbol = [u objectForKey: @"factoryFunction"]; id word[3] = {[u objectForKey: @"type"], [u objectForKey: @"subtype"], [u objectForKey: @"manufacturer"]};
                    if (![symbol isKindOfClass: [NSString class]] || ![word[0] isKindOfClass: [NSString class]] || ![word[1] isKindOfClass: [NSString class]] || ![word[2] isKindOfClass: [NSString class]]) continue;
                    Description about = {typeOf(word[0]), typeOf(word[1]), typeOf(word[2]), 0, 0}; BOOL known = !about.type;
                    for (int i = 0; i < sCount; i++) known |= sComponents[i]->about.type == about.type && sComponents[i]->about.subtype == about.subtype && sComponents[i]->about.maker == about.maker;
                    if (known) continue;
                    struct Component *c = calloc(1, sizeof *c); NSString *name = [u objectForKey: @"name"];
                    c->about = about; c->name = CFStringCreateCopy(NULL, (CFStringRef) ([name isKindOfClass: [NSString class]] ? name : one)); c->version = (UInt32) [[u objectForKey: @"version"] integerValue]; c->entry = -1;
                    c->where = (CFURLRef) [[NSURL fileURLWithPath: bundle] retain]; c->binary = strdup([binary fileSystemRepresentation]); c->symbol = strdup([symbol UTF8String]);
                    sComponents[sCount++] = c;
                    TRACE("macOS unit %s %s %s version %x \"%s\"\n", code(about.type), code(about.subtype), code(about.maker), (unsigned) c->version, [(NSString *) c->name UTF8String]);
                }
            }
    }
}
static Interface *macUnit(ComponentRef c) {
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER; pthread_mutex_lock(&lock);
    if (c->factory == NULL && c->binary != NULL) {
        void *image = dlopen(c->binary, RTLD_LAZY | RTLD_LOCAL); Factory f = image ? (Factory) dlsym(image, c->symbol) : NULL;
        if (f == NULL) fprintf(stderr, "LB_AU %s %s\n", c->binary, image ? "has no such function" : dlerror());
        c->factory = f;
    }
    pthread_mutex_unlock(&lock);
    return c->factory ? c->factory(&c->about) : NULL;
}
static BOOL matches(const Description *want, const Description *have) {
    return (!want->type || want->type == have->type) && (!want->subtype || want->subtype == have->subtype) && (!want->maker || want->maker == have->maker) && ((want->flags ^ have->flags) & want->mask) == 0;
}
EXPORT ComponentRef AudioComponentFindNext(ComponentRef after, const Description *want) {
    static const Description any;
    findPlugIns();
    makeManager();
    if (want == NULL) want = &any;
    ComponentRef found = NULL;
    pthread_mutex_lock(&sLock);
    int i = 0;
    if (after != NULL) { while (i < sCount && sComponents[i] != after) i++; i++; }
    for (; i < sCount && found == NULL; i++) if (matches(want, &sComponents[i]->about)) found = sComponents[i];
    pthread_mutex_unlock(&sLock);
    TRACE("FindNext %s %s %s -> %s\n", code(want->type), code(want->subtype), code(want->maker), found ? [(NSString *) found->name UTF8String] : "-");
    return found;
}
EXPORT UInt32 AudioComponentCount(const Description *want) { UInt32 n = 0; ComponentRef c = NULL; while ((c = AudioComponentFindNext(c, want)) != NULL) n++; return n; }
EXPORT ComponentRef AudioComponentRegister(const Description *about, CFStringRef name, UInt32 version, Factory factory) {
    if (about == NULL || factory == NULL) return NULL;
    findPlugIns();
    struct Component *c = calloc(1, sizeof *c);
    c->about = *about; c->name = name ? CFStringCreateCopy(NULL, name) : CFSTR(""); c->version = version; c->factory = factory; c->entry = -1;
    pthread_mutex_lock(&sLock);
    BOOL room = sCount < (int) COUNT(sComponents); if (room) sComponents[sCount++] = c;
    pthread_mutex_unlock(&sLock);
    TRACE("Register %s %s %s \"%s\"\n", code(about->type), code(about->subtype), code(about->maker), [(NSString *) c->name UTF8String]);
    return room ? c : NULL;
}
EXPORT OSStatus AudioComponentCopyName(ComponentRef c, CFStringRef *name) { if (!c || !name) return kParamError; *name = CFRetain(c->name); return noErr; }
EXPORT OSStatus AudioComponentGetDescription(ComponentRef c, Description *about) { if (!c || !about) return kParamError; *about = c->about; return noErr; }
EXPORT OSStatus AudioComponentGetVersion(ComponentRef c, UInt32 *version) { if (!c || !version) return kParamError; *version = c->version; return noErr; }
EXPORT OSStatus AudioComponentCopyComponentURL(ComponentRef c, CFURLRef *url) { if (!c || !url) return kParamError; *url = c->where ? CFRetain(c->where) : NULL; return c->where ? noErr : -1; }
EXPORT ComponentRef AudioComponentInstanceGetComponent(Unit u) { return u && u->magic == kMagic ? u->component : NULL; }

EXPORT OSStatus AudioComponentInstanceNew(ComponentRef c, Unit *out) {
    if (!c || !out) return kParamError;
    *out = NULL;
    Interface *calls = macUnit(c);
    if (calls == NULL) return -3000 /* invalidComponentID */;
    struct Instance *u = calloc(1, sizeof *u);
    *u = (struct Instance) {kMagic, c, calls, calls->lookup};
    if (calls->reserved == (void *) plugFactory) *(ComponentRef *) (calls + 1) = c; // (which plug-in it is)
    OSStatus r = calls->open ? calls->open(calls, u) : noErr;
    TRACE("InstanceNew \"%s\" -> %p (%d)\n", [(NSString *) c->name UTF8String], u, (int) r);
    if (r != noErr) { if (calls->close) calls->close(calls); u->magic = 0; free(u); return r; }
    *out = u;
    return noErr;
}
static void forgetEvents(Unit u);
OSStatus AudioUnitGetPropertyInfo(Unit, UInt32, UInt32, UInt32, UInt32 *, Boolean *); OSStatus AudioUnitGetProperty(Unit, UInt32, UInt32, UInt32, void *, UInt32 *); OSStatus AudioComponentInstanceDispose(Unit);
static NSArray *channelsOf(Unit u, UInt32 scope) { // the number of channels of every bus
    UInt32 n = 0, size = sizeof n; NSMutableArray *a = [NSMutableArray array];
    if (AudioUnitGetProperty(u, 11 /* ElementCount */, scope, 0, &n, &size) != noErr) return a;
    for (UInt32 i = 0; i < n; i++) { struct { double rate; UInt32 v[8]; } f; size = sizeof f; [a addObject: [NSNumber numberWithInt: AudioUnitGetProperty(u, 8, scope, i, &f, &size) == noErr ? (int) f.v[5] : 0]]; }
    return a;
}
EXPORT OSStatus AudioComponentCopyConfigurationInfo(ComponentRef c, CFDictionaryRef *info) { // what macOS keeps of a unit from its validation; asked from the unit here
    if (!c || !info) return kParamError;
    *info = NULL;
    if (c->entry >= 0) { char about[4096]; if (lbv3_about(c->entry, about, sizeof about) == 0) { @autoreleasepool { // (kept from the check: the plug-in is not opened)
        NSArray *part = [[NSString stringWithUTF8String: about] componentsSeparatedByString: @"\t"]; NSMutableArray *lists[3] = {[NSMutableArray array], [NSMutableArray array], [NSMutableArray array]};
        for (int k = 0; k < 3 && k < (int) [part count]; k++) for (NSString *one in [[part objectAtIndex: k] componentsSeparatedByString: @","]) {
            if (![one length]) continue;
            NSArray *n = [one componentsSeparatedByString: @":"]; [lists[k] addObject: k ? (id) [NSNumber numberWithInt: [one intValue]] : (id) @[[NSNumber numberWithInt: [[n objectAtIndex: 0] intValue]], [NSNumber numberWithInt: [[n lastObject] intValue]]]];
        }
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys: @[[NSNumber numberWithBool: NO], [NSNumber numberWithBool: NO]], @"BusCountWritable", lists[1], @"InitialInputs", lists[2], @"InitialOutputs", [NSNumber numberWithBool: YES], @"HasCustomView", nil];
        if ([lists[0] count]) [d setObject: lists[0] forKey: @"ChannelConfigurations"]; else if ([lists[2] count]) [d setObject: @[@[[lists[1] count] ? [lists[1] objectAtIndex: 0] : @0, [lists[2] objectAtIndex: 0]]] forKey: @"ChannelConfigurations"];
        *info = (CFDictionaryRef) [d copy]; } return noErr; } }
    @autoreleasepool {
        Unit u = NULL; OSStatus r = AudioComponentInstanceNew(c, &u); if (r != noErr) return r;
        NSMutableDictionary *d = [NSMutableDictionary dictionary]; UInt32 size = 0; Boolean in = 0, out = 0;
        if (AudioUnitGetPropertyInfo(u, 13 /* SupportedNumChannels */, 0, 0, &size, NULL) == noErr && size >= 4) {
            SInt16 *p = calloc(1, size); NSMutableArray *a = [NSMutableArray array];
            if (AudioUnitGetProperty(u, 13, 0, 0, p, &size) == noErr) for (UInt32 i = 0; i < size / 4; i++) [a addObject: @[[NSNumber numberWithInt: p[2 * i]], [NSNumber numberWithInt: p[2 * i + 1]]]];
            free(p); [d setObject: a forKey: @"ChannelConfigurations"];
        }
        AudioUnitGetPropertyInfo(u, 11, 1, 0, &size, &in); AudioUnitGetPropertyInfo(u, 11, 2, 0, &size, &out);
        [d setObject: @[[NSNumber numberWithBool: in], [NSNumber numberWithBool: out]] forKey: @"BusCountWritable"];
        [d setObject: channelsOf(u, 1) forKey: @"InitialInputs"]; [d setObject: channelsOf(u, 2) forKey: @"InitialOutputs"];
        [d setObject: [NSNumber numberWithBool: AudioUnitGetPropertyInfo(u, 31 /* CocoaUI */, 0, 0, &size, NULL) == noErr] forKey: @"HasCustomView"];
        AudioComponentInstanceDispose(u);
        TRACE("CopyConfigurationInfo \"%s\" %s\n", [(NSString *) c->name UTF8String], [[d description] UTF8String]);
        *info = (CFDictionaryRef) [d copy];
    }
    return noErr;
}
EXPORT void AudioComponentInstantiate(ComponentRef c, UInt32 options, void (^done)(Unit, OSStatus)) {
    TRACE("Instantiate options %x\n", (unsigned) options);
    void (^finish)(Unit, OSStatus) = [done copy];
    dispatch_async(dispatch_get_main_queue(), ^{ Unit u = NULL; OSStatus r = AudioComponentInstanceNew(c, &u); finish(u, r); [finish release]; });
}
EXPORT OSStatus AudioComponentInstanceDispose(Unit u) {
    TRACE("InstanceDispose %p\n", u);
    if (!u || u->magic != kMagic) return kParamError;
    forgetEvents(u);
    OSStatus r = u->calls->close ? u->calls->close(u->calls) : noErr;
    u->magic = 0; free(u);
    return r;
}
EXPORT Boolean AudioComponentInstanceCanDo(Unit u, SInt16 selector) { return u && u->magic == kMagic && u->lookup(selector) != NULL; }

// ---- calls to a unit
#define CALL(u, selector, type, ...) ({ OSStatus _r = kParamError; if ((u) && (u)->magic == kMagic) { __typeof__(type) *_t = NULL; __typeof__(*_t) _f = (__typeof__(*_t)) (u)->lookup(selector); _r = _f ? _f((u)->calls, ##__VA_ARGS__) : -4; } _r; })
typedef OSStatus (*Fn0)(void *);
EXPORT OSStatus AudioUnitInitialize(Unit u) { OSStatus r = CALL(u, kSelInitialize, Fn0); TRACE("Initialize %p -> %d\n", u, (int) r); return r; }
EXPORT OSStatus AudioUnitUninitialize(Unit u) { OSStatus r = CALL(u, kSelUninitialize, Fn0); TRACE("Uninitialize %p -> %d\n", u, (int) r); return r; }
EXPORT OSStatus AudioUnitGetPropertyInfo(Unit u, UInt32 id, UInt32 scope, UInt32 element, UInt32 *size, Boolean *writable) {
    UInt32 s = 0; Boolean w = 0;
    OSStatus r = CALL(u, kSelPropertyInfo, OSStatus (*)(void *, UInt32, UInt32, UInt32, UInt32 *, Boolean *), id, scope, element, &s, &w);
    if (size) *size = s; if (writable) *writable = w;
    TRACE("PropertyInfo %p %u scope %u/%u -> %d size %u%s\n", u, (unsigned) id, (unsigned) scope, (unsigned) element, (int) r, (unsigned) s, w ? " writable" : "");
    return r;
}
EXPORT OSStatus AudioUnitGetProperty(Unit u, UInt32 id, UInt32 scope, UInt32 element, void *data, UInt32 *size) {
    if (size == NULL) return kParamError;
    if (data == NULL) return AudioUnitGetPropertyInfo(u, id, scope, element, size, NULL);
    // As in Apple's dispatcher a short buffer gets the beginning of the value.
    UInt32 room = *size, need = 0; Boolean w;
    OSStatus r = CALL(u, kSelPropertyInfo, OSStatus (*)(void *, UInt32, UInt32, UInt32, UInt32 *, Boolean *), id, scope, element, &need, &w);
    if (r == noErr) {
        if (room < need) {
            void *whole = calloc(1, need);
            r = CALL(u, kSelGetProperty, OSStatus (*)(void *, UInt32, UInt32, UInt32, void *, UInt32 *), id, scope, element, whole, &need);
            if (r == noErr) memcpy(data, whole, room);
            free(whole);
        } else { *size = need; r = CALL(u, kSelGetProperty, OSStatus (*)(void *, UInt32, UInt32, UInt32, void *, UInt32 *), id, scope, element, data, size); }
    }
    TRACE("GetProperty %p %u scope %u/%u room %u -> %d size %u\n", u, (unsigned) id, (unsigned) scope, (unsigned) element, (unsigned) room, (int) r, (unsigned) *size);
    return r;
}
EXPORT OSStatus AudioUnitSetProperty(Unit u, UInt32 id, UInt32 scope, UInt32 element, const void *data, UInt32 size) {
    OSStatus r = CALL(u, kSelSetProperty, OSStatus (*)(void *, UInt32, UInt32, UInt32, const void *, UInt32), id, scope, element, data, size);
    TRACE("SetProperty %p %u scope %u/%u size %u -> %d\n", u, (unsigned) id, (unsigned) scope, (unsigned) element, (unsigned) size, (int) r);
    return r;
}
EXPORT OSStatus AudioUnitGetParameter(Unit u, UInt32 id, UInt32 scope, UInt32 element, Float32 *value) { return CALL(u, kSelGetParameter, OSStatus (*)(void *, UInt32, UInt32, UInt32, Float32 *), id, scope, element, value); }
EXPORT OSStatus AudioUnitSetParameter(Unit u, UInt32 id, UInt32 scope, UInt32 element, Float32 value, UInt32 offset) { return CALL(u, kSelSetParameter, OSStatus (*)(void *, UInt32, UInt32, UInt32, Float32, UInt32), id, scope, element, value, offset); }
EXPORT OSStatus AudioUnitReset(Unit u, UInt32 scope, UInt32 element) { return CALL(u, kSelReset, OSStatus (*)(void *, UInt32, UInt32), scope, element); }
EXPORT OSStatus AudioUnitRender(Unit u, UInt32 *flags, const Stamp *at, UInt32 bus, UInt32 frames, Buffers *data) {
    UInt32 none = 0;
    return CALL(u, kSelRender, OSStatus (*)(void *, UInt32 *, const Stamp *, UInt32, UInt32, Buffers *), flags ? flags : &none, at, bus, frames, data);
}
EXPORT OSStatus AudioUnitAddPropertyListener(Unit u, UInt32 id, PropertyListener proc, void *ref) { return CALL(u, kSelAddListener, OSStatus (*)(void *, UInt32, PropertyListener, void *), id, proc, ref); }
EXPORT OSStatus AudioUnitRemovePropertyListenerWithUserData(Unit u, UInt32 id, PropertyListener proc, void *ref) { return CALL(u, kSelRemoveListenerRef, OSStatus (*)(void *, UInt32, PropertyListener, void *), id, proc, ref); }
EXPORT OSStatus AudioUnitAddRenderNotify(Unit u, RenderCallback proc, void *ref) { return CALL(u, kSelAddNotify, OSStatus (*)(void *, RenderCallback, void *), proc, ref); }
EXPORT OSStatus AudioUnitRemoveRenderNotify(Unit u, RenderCallback proc, void *ref) { return CALL(u, kSelRemoveNotify, OSStatus (*)(void *, RenderCallback, void *), proc, ref); }
EXPORT OSStatus AudioUnitScheduleParameters(Unit u, const void *events, UInt32 count) { return CALL(u, kSelSchedule, OSStatus (*)(void *, const void *, UInt32), events, count); }
EXPORT OSStatus MusicDeviceMIDIEvent(Unit u, UInt32 status, UInt32 a, UInt32 b, UInt32 offset) { return CALL(u, kSelMidi, OSStatus (*)(void *, UInt32, UInt32, UInt32, UInt32), status, a, b, offset); }
EXPORT OSStatus MusicDeviceSysEx(Unit u, const UInt8 *data, UInt32 length) { return CALL(u, kSelSysEx, OSStatus (*)(void *, const UInt8 *, UInt32), data, length); }
EXPORT OSStatus MusicDeviceMIDIEventList(Unit u, UInt32 offset, const void *list) { return CALL(u, kSelMidiList, OSStatus (*)(void *, UInt32, const void *), offset, list); }

// ---- listeners
typedef void (^ListenerBlock)(void *object, const UnitEvent *event, UInt64 time, Float32 value);
typedef void (*ListenerProc)(void *ref, void *object, const UnitEvent *event, UInt64 time, Float32 value);
struct Wanted { void *object; UnitEvent event; Float32 sent; BOOL known; };
struct Pending { void *object; UnitEvent event; UInt64 time; Float32 value; };
typedef struct Listener { struct Listener *next; int refs; BOOL gone, armed; ListenerProc proc; void *ref; ListenerBlock block; CFRunLoopRef loop; CFStringRef mode; dispatch_queue_t queue; double interval; Float32 grain;
    struct Wanted *wanted; int count, room; struct Pending *pending; int first, waiting, waitingRoom; } Listener; // (pending: from first to waiting)
static Listener *sListeners; static pthread_mutex_t sEventLock = PTHREAD_MUTEX_INITIALIZER;
extern uint64_t mach_absolute_time(void);

static void drop(Listener *l) { // with the lock held
    if (--l->refs > 0) return;
    ListenerBlock b = l->block; CFRunLoopRef loop = l->loop; CFStringRef mode = l->mode; dispatch_queue_t q = l->queue;
    free(l->wanted); free(l->pending); free(l);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ [b release]; if (loop) CFRelease(loop); if (mode) CFRelease(mode); if (q) dispatch_release(q); });
}
static void arm(Listener *l);
static void deliver(Listener *l) { // on its run loop or queue
    pthread_mutex_lock(&sEventLock);
    l->armed = NO;
    for (int n = l->waiting - l->first; n > 0 && !l->gone && l->first < l->waiting; n--) { // (one by one: meanwhile events may be forgotten)
        struct Pending e = l->pending[l->first++];
        if (l->first == l->waiting) l->first = l->waiting = 0;
        pthread_mutex_unlock(&sEventLock);
        if (l->proc) l->proc(l->ref, e.object, &e.event, e.time, e.value); else if (l->block) l->block(e.object, &e.event, e.time, e.value);
        pthread_mutex_lock(&sEventLock);
    }
    if (l->first < l->waiting && !l->gone) arm(l);
    drop(l);
    pthread_mutex_unlock(&sEventLock);
}
static void arm(Listener *l) { // with the lock held
    if (l->armed) return;
    l->armed = YES; l->refs++;
    if (l->queue) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (l->interval * 1e9)), l->queue, ^{ deliver(l); });
    else {
        CFRunLoopTimerRef t = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + l->interval, 0, 0, 0, ^(CFRunLoopTimerRef timer) { deliver(l); });
        CFRunLoopAddTimer(l->loop, t, l->mode); CFRelease(t); CFRunLoopWakeUp(l->loop);
    }
}
static BOOL sameUnitEvent(const UnitEvent *a, const UnitEvent *b) {
    return a->type == b->type && a->at.parameter.unit == b->at.parameter.unit && a->at.parameter.id == b->at.parameter.id && a->at.parameter.scope == b->at.parameter.scope && a->at.parameter.element == b->at.parameter.element;
}
static void announce(Listener *from, void *object, const UnitEvent *event, Float32 value) {
    const UInt64 now = mach_absolute_time();
    pthread_mutex_lock(&sEventLock);
    for (Listener *l = sListeners; l; l = l->next)
        for (int i = 0; i < l->count; i++) {
            struct Wanted *w = &l->wanted[i];
            const BOOL any = event->type != kEventProperty && w->event.at.parameter.id == 0xFFFFFFFF && w->event.type == event->type && w->event.at.parameter.unit == event->at.parameter.unit;
            if ((!any && !sameUnitEvent(&w->event, event)) || (l == from && w->object == object)) continue;
            if (event->type == kEventValue && !any) { if (w->known && l->grain > 0 && fabsf(value - w->sent) < l->grain) continue; w->sent = value; w->known = YES; }
            // Of several values waiting only the last one counts, unless a gesture began or ended in between.
            int at = l->waiting;
            if (event->type == kEventValue) for (int k = l->waiting - 1; k >= l->first; k--) { if (l->pending[k].object == w->object && sameUnitEvent(&l->pending[k].event, event)) { at = k; break; } if (l->pending[k].event.type != kEventValue) break; }
            if (at == l->waiting) {
                if (l->waiting == l->waitingRoom) { l->waitingRoom = l->waitingRoom ? l->waitingRoom * 2 : 32; l->pending = realloc(l->pending, (size_t) l->waitingRoom * sizeof *l->pending); }
                l->waiting++;
            }
            l->pending[at] = (struct Pending) {w->object, *event, now, value};
            arm(l);
        }
    pthread_mutex_unlock(&sEventLock);
}
static OSStatus addListener(Listener *l, Listener **out) { pthread_mutex_lock(&sEventLock); l->refs = 1; l->next = sListeners; sListeners = l; pthread_mutex_unlock(&sEventLock); *out = l; return noErr; }
EXPORT OSStatus AUEventListenerCreate(ListenerProc proc, void *ref, CFRunLoopRef loop, CFStringRef mode, Float32 interval, Float32 grain, Listener **out) {
    if (!proc || !out) return kParamError;
    Listener *l = calloc(1, sizeof *l); l->proc = proc; l->ref = ref; l->loop = (CFRunLoopRef) CFRetain(loop ? loop : CFRunLoopGetCurrent()); l->mode = CFRetain(mode ? mode : kCFRunLoopDefaultMode); l->interval = interval; l->grain = grain;
    TRACE("EventListenerCreate %p interval %g\n", l, interval); return addListener(l, out);
}
EXPORT OSStatus AUEventListenerCreateWithDispatchQueue(Listener **out, Float32 interval, Float32 grain, dispatch_queue_t queue, ListenerBlock block) {
    if (!block || !out || !queue) return kParamError;
    Listener *l = calloc(1, sizeof *l); l->block = [block copy]; dispatch_retain(queue); l->queue = queue; l->interval = interval; l->grain = grain;
    TRACE("EventListenerCreate %p (queue) interval %g\n", l, interval); return addListener(l, out);
}
typedef void (^ValueBlock)(void *object, const ParameterRef *parameter, Float32 value);
typedef void (*ValueProc)(void *ref, void *object, const ParameterRef *parameter, Float32 value);
struct ValueCall { ValueProc proc; void *ref; };
static void toValueProc(void *ref, void *object, const UnitEvent *e, UInt64 time, Float32 value) { struct ValueCall *c = ref; c->proc(c->ref, object, &e->at.parameter, value); }
EXPORT OSStatus AUListenerCreate(ValueProc proc, void *ref, CFRunLoopRef loop, CFStringRef mode, Float32 interval, Listener **out) {
    if (!proc) return kParamError;
    struct ValueCall *c = malloc(sizeof *c); *c = (struct ValueCall) {proc, ref}; return AUEventListenerCreate(toValueProc, c, loop, mode, interval, 0, out);
}
EXPORT OSStatus AUListenerCreateWithDispatchQueue(Listener **out, Float32 interval, dispatch_queue_t queue, ValueBlock block) {
    ValueBlock kept = [block copy]; return AUEventListenerCreateWithDispatchQueue(out, interval, 0, queue, ^(void *object, const UnitEvent *e, UInt64 time, Float32 value) { kept(object, &e->at.parameter, value); });
}
EXPORT OSStatus AUListenerDispose(Listener *l) {
    if (!l) return kParamError;
    pthread_mutex_lock(&sEventLock);
    for (Listener **p = &sListeners; *p; p = &(*p)->next) if (*p == l) { *p = l->next; l->gone = YES; drop(l); break; }
    pthread_mutex_unlock(&sEventLock);
    return noErr;
}
static void forgetWaiting(Listener *l, BOOL (^which)(const struct Pending *p)) { // with the lock held
    int n = l->first; for (int i = l->first; i < l->waiting; i++) if (!which(&l->pending[i])) l->pending[n++] = l->pending[i];
    l->waiting = n; if (l->first == l->waiting) l->first = l->waiting = 0;
}
static void forgetEvents(Unit u) {
    pthread_mutex_lock(&sEventLock);
    for (Listener *l = sListeners; l; l = l->next) { for (int i = l->count - 1; i >= 0; i--) if (l->wanted[i].event.at.parameter.unit == u) l->wanted[i] = l->wanted[--l->count]; forgetWaiting(l, ^BOOL(const struct Pending *p) { return p->event.at.parameter.unit == u; }); }
    pthread_mutex_unlock(&sEventLock);
}
EXPORT OSStatus AUEventListenerAddEventType(Listener *l, void *object, const UnitEvent *event) {
    if (!l || !event) return kParamError;
    TRACE("ListenerAdd %p type %u unit %p id %u scope %u/%u\n", l, (unsigned) event->type, event->at.parameter.unit, (unsigned) event->at.parameter.id, (unsigned) event->at.parameter.scope, (unsigned) event->at.parameter.element);
    pthread_mutex_lock(&sEventLock);
    BOOL have = NO; for (int i = 0; i < l->count; i++) have |= l->wanted[i].object == object && sameUnitEvent(&l->wanted[i].event, event);
    if (!have) { if (l->count == l->room) { l->room = l->room ? l->room * 2 : 16; l->wanted = realloc(l->wanted, (size_t) l->room * sizeof *l->wanted); } l->wanted[l->count++] = (struct Wanted) {object, *event, 0, NO}; }
    pthread_mutex_unlock(&sEventLock);
    return noErr;
}
EXPORT OSStatus AUEventListenerRemoveEventType(Listener *l, void *object, const UnitEvent *event) {
    if (!l || !event) return kParamError;
    pthread_mutex_lock(&sEventLock);
    for (int i = 0; i < l->count; i++) if (l->wanted[i].object == object && sameUnitEvent(&l->wanted[i].event, event)) { l->wanted[i] = l->wanted[--l->count]; break; }
    const UnitEvent gone = *event; forgetWaiting(l, ^BOOL(const struct Pending *p) { return p->object == object && (sameUnitEvent(&p->event, &gone) || (gone.type != kEventProperty && gone.at.parameter.id == 0xFFFFFFFF && p->event.type == gone.type && p->event.at.parameter.unit == gone.at.parameter.unit)); });
    pthread_mutex_unlock(&sEventLock);
    return noErr;
}
EXPORT OSStatus AUListenerAddParameter(Listener *l, void *object, const ParameterRef *p) { UnitEvent e = {kEventValue}; e.at.parameter = *p; return AUEventListenerAddEventType(l, object, &e); }
EXPORT OSStatus AUListenerRemoveParameter(Listener *l, void *object, const ParameterRef *p) { UnitEvent e = {kEventValue}; e.at.parameter = *p; return AUEventListenerRemoveEventType(l, object, &e); }
EXPORT OSStatus AUEventListenerNotify(Listener *from, void *object, const UnitEvent *event) {
    if (!event) return kParamError;
    Float32 value = 0;
    if (event->type != kEventProperty) AudioUnitGetParameter(event->at.parameter.unit, event->at.parameter.id, event->at.parameter.scope, event->at.parameter.element, &value);
    announce(from, object, event, value);
    return noErr;
}
EXPORT OSStatus AUParameterListenerNotify(Listener *from, void *object, const ParameterRef *p) { UnitEvent e = {kEventValue}; e.at.parameter = *p; return AUEventListenerNotify(from, object, &e); }
EXPORT OSStatus AUParameterSet(Listener *from, void *object, const ParameterRef *p, Float32 value, UInt32 offset) {
    OSStatus r = AudioUnitSetParameter(p->unit, p->id, p->scope, p->element, value, offset);
    if (r == noErr) { UnitEvent e = {kEventValue}; e.at.parameter = *p; announce(from, object, &e, value); }
    return r;
}
#include "lb_plug.m"
#include "lb_auval.m"
