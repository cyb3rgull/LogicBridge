// LogicBridge: tries one Audio Unit package made for macOS, in a process of its own: aucheck <package> [nowindow]. What the LogicBridge Manager runs after installing one.
// Lines for the manager (tabs between the parts):  unit <n> <type> <subtype> <maker> <version> <name> | step <n> <what> | good <n> <what was heard> | bad <n> <why> | end
#import <AppKit/AppKit.h>
#include <math.h>
#include <objc/message.h>
#include "lb_au.h"
#include "au_calls.h"
@interface NSApplication : NSResponder
+ (NSApplication *) sharedApplication; - (void) finishLaunching; - (NSEvent *) nextEventMatchingMask: (unsigned long long) mask untilDate: (NSDate *) date inMode: (NSString *) mode dequeue: (BOOL) dequeue; - (void) sendEvent: (NSEvent *) event;
@end
extern NSApplication *NSApp;
static void say(const char *f, ...) { va_list a; va_start(a, f); fputs("\nLBAU\t", stdout); vfprintf(stdout, f, a); fputc('\n', stdout); fflush(stdout); va_end(a); }
static UInt32 seed = 1;
static OSStatus noise(void *ref, UInt32 *flags, const Stamp *at, UInt32 bus, UInt32 frames, Buffers *l) {
    for (UInt32 c = 0; c < l->count; c++) for (UInt32 i = 0; i < l->at[c].bytes / 4; i++) { seed = seed * 1103515245 + 12345; ((float *) l->at[c].data)[i] = (float) ((seed >> 16 & 0x7FFF) / 32768.0 - 0.5) * 0.5f; } return noErr; }
static OSStatus beat(void *r, Float64 *b, Float64 *t) { if (b) *b = 0; if (t) *t = 120; return noErr; }
static char *word(OSType t) { static char s[4][5]; static int k; k = (k + 1) % 4; for (int i = 0; i < 4; i++) { char c = (char) (t >> (24 - 8 * i)); s[k][i] = c < 32 || c > 126 ? '?' : c; } return s[k]; }
static OSType four(id s) { if ([s isKindOfClass: [NSNumber class]]) return [s unsignedIntValue]; const char *c = [s isKindOfClass: [NSString class]] ? [s UTF8String] : ""; OSType t = 0; for (int i = 0; i < 4; i++) t = t << 8 | (UInt8) (c[0] ? *c++ : ' '); return t; }
// How a project uses it: format, buffers, start, a second of sound (an instrument gets a note), stop. NULL: works.
static const char *play(Unit u, OSType type, double rate, BOOL *heard) {
    static char why[200]; OSStatus r; UInt32 size, ins = 0, outs = 0, frames = 512; static float data[32][512]; const BOOL notes = type == 'aumu' || type == 'aumf' || type == 'aumi';
    size = 4; AudioUnitGetProperty(u, kElementCount, kIn, 0, &ins, &size); size = 4; AudioUnitGetProperty(u, kElementCount, kOut, 0, &outs, &size);
    if (!outs) return "it has no output";
    AudioUnitSetProperty(u, kMaxFrames, kGlobal, 0, &frames, 4); HostCallbacks h = {.beat = beat}; AudioUnitSetProperty(u, kHostCallbacks, kGlobal, 0, &h, sizeof h);
    for (UInt32 scope = kIn; scope <= kOut; scope++) for (UInt32 b = 0; b < (scope == kIn ? ins : outs); b++) {
        Format f; size = sizeof f; if (AudioUnitGetProperty(u, kStreamFormat, scope, b, &f, &size) != noErr) continue;
        const UInt32 own = f.channels; if (b == 0) f.channels = 2; f.rate = rate;
        if (AudioUnitSetProperty(u, kStreamFormat, scope, b, &f, sizeof f) != noErr) { f.channels = own; if ((r = AudioUnitSetProperty(u, kStreamFormat, scope, b, &f, sizeof f)) != noErr && b == 0) { snprintf(why, sizeof why, "it does not take %.0f Hz (%d)", rate, (int) r); return why; } }
    }
    Callback c = {noise, NULL}; if (ins) AudioUnitSetProperty(u, kRenderCallback, kIn, 0, &c, sizeof c);
    if ((r = AudioUnitInitialize(u)) != noErr) { snprintf(why, sizeof why, "it does not start (%d)", (int) r); return why; }
    Format f; size = sizeof f; UInt32 channels = AudioUnitGetProperty(u, kStreamFormat, kOut, 0, &f, &size) == noErr ? f.channels : 2; if (channels > 32) channels = 32;
    struct { UInt32 n; Buffer b[32]; } list; const char *bad = NULL; *heard = NO;
    if (notes) MusicDeviceMIDIEvent(u, 0x90, 60, 100, 0);
    for (int k = 0; k < (int) (rate / frames) && !bad; k++) {
        list.n = channels; for (UInt32 i = 0; i < channels; i++) list.b[i] = (Buffer) {1, frames * 4, data[i]}; Stamp s = {.sample = k * (double) frames, .flags = 1}; UInt32 flags = 0;
        if (notes && k == 40) MusicDeviceMIDIEvent(u, 0x80, 60, 0, 0);
        if ((r = AudioUnitRender(u, &flags, &s, 0, frames, (Buffers *) &list)) != noErr) { snprintf(why, sizeof why, "it stops while it plays (%d)", (int) r); bad = why; break; }
        for (UInt32 i = 0; i < channels && !bad; i++) for (UInt32 j = 0; j < frames; j++) { const float x = ((float *) list.b[i].data)[j]; if (!isfinite(x)) { bad = "what comes out is no sound"; break; } if (fabsf(x) > 1e-5f) *heard = YES; }
    }
    AudioUnitUninitialize(u); return bad;
}
static const char *keep(Unit u) { // what a project saves of it, and gives it back
    CFPropertyListRef state = NULL; UInt32 size = 8; if (AudioUnitGetProperty(u, kClassInfo, kGlobal, 0, &state, &size) != noErr || !state) return "its settings can't be saved";
    NSData *d = [NSPropertyListSerialization dataWithPropertyList: (id) state format: NSPropertyListBinaryFormat_v1_0 options: 0 error: NULL]; id again = d ? [NSPropertyListSerialization propertyListWithData: d options: 0 format: NULL error: NULL] : nil;
    return again && AudioUnitSetProperty(u, kClassInfo, kGlobal, 0, &again, 8) == noErr ? NULL : "it does not take its saved settings back";
}
static const char *window(Unit u, NSSize *shown) { // NULL: there is one, or it has none of its own (then the program shows sliders)
    UInt32 size = 0; Boolean w; if (AudioUnitGetPropertyInfo(u, kCocoaUI, kGlobal, 0, &size, &w) != noErr || size < sizeof(CocoaView)) return NULL;
    CocoaView *v = calloc(1, size); if (AudioUnitGetProperty(u, kCocoaUI, kGlobal, 0, v, &size) != noErr) return NULL;
    NSBundle *b = [NSBundle bundleWithURL: (NSURL *) v->bundle]; Class k = [b classNamed: (NSString *) v->view[0]]; if (!k) k = NSClassFromString((NSString *) v->view[0]); if (!k) return "its window can't be loaded";
    id maker = [[k alloc] init]; NSView *view = ((id (*)(id, SEL, Unit, NSSize)) objc_msgSend)(maker, sel_registerName("uiViewForAudioUnit:withSize:"), u, NSMakeSize(400, 300)); if (!view) return "its window stays empty";
    *shown = [view frame].size; NSWindow *at = [[NSWindow alloc] initWithContentRect: NSMakeRect(0, 0, shown->width, shown->height) styleMask: 1 backing: 2 defer: NO]; [[at contentView] addSubview: view]; [at orderFront: nil];
    for (int i = 0; i < 20; i++) { @autoreleasepool { NSEvent *e; while ((e = [NSApp nextEventMatchingMask: ~0ull untilDate: [NSDate dateWithTimeIntervalSinceNow: 0.03] inMode: NSDefaultRunLoopMode dequeue: YES])) [NSApp sendEvent: e]; } }
    *shown = [view frame].size; [view removeFromSuperview]; [at orderOut: nil]; return shown->width < 1 || shown->height < 1 ? "its window stays empty" : NULL;
}
int main(int argc, const char **argv) { @autoreleasepool {
    if (argc < 2) return 2;
    NSString *bundle = [NSString stringWithUTF8String: argv[1]]; NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile: [bundle stringByAppendingPathComponent: @"Contents/Info.plist"]]; NSArray *units = [info objectForKey: @"AudioComponents"];
    const BOOL look = argc < 3 || strcmp(argv[2], "nowindow"); int good = 0;
    if (![units isKindOfClass: [NSArray class]] || ![units count]) { say("bad\t-1\tthe package names no Audio Unit"); return 1; }
    // (macOS always knows a language; here it comes with the program's settings, and this one has none)
    { CFArrayRef l = CFLocaleCopyPreferredLanguages(); if (!l || !CFArrayGetCount(l)) CFPreferencesSetAppValue(CFSTR("AppleLanguages"), (CFArrayRef) @[@"en"], kCFPreferencesCurrentApplication); }
    if (look) { [NSApplication sharedApplication]; [NSApp finishLaunching]; }
    for (int n = 0; n < (int) [units count]; n++) { @autoreleasepool {
        NSDictionary *e = [units objectAtIndex: n]; Description d = {four([e objectForKey: @"type"]), four([e objectForKey: @"subtype"]), four([e objectForKey: @"manufacturer"]), 0, 0}; NSString *name = [e objectForKey: @"name"];
        const UInt32 version = (UInt32) [[e objectForKey: @"version"] integerValue]; say("unit\t%d\t%s\t%s\t%s\t%u.%u.%u\t%s", n, word(d.type), word(d.subtype), word(d.maker), (unsigned) (version >> 16), (unsigned) (version >> 8 & 255), (unsigned) (version & 255), [name isKindOfClass: [NSString class]] ? [name UTF8String] : "?");
        ComponentRef c = AudioComponentFindNext(NULL, &d); if (!c) { say("bad\t%d\tthe program does not find it", n); continue; }
        say("step\t%d\topen", n); Unit u = NULL; OSStatus r = AudioComponentInstanceNew(c, &u); if (r != noErr || !u) { say("bad\t%d\tit does not open (%d)", n, (int) r); continue; }
        const char *bad = NULL; BOOL heard = NO; NSSize size = {0, 0};
        say("step\t%d\tplay at 44100", n); bad = play(u, d.type, 44100, &heard); if (!bad) { say("step\t%d\tplay at 48000", n); BOOL also = NO; bad = play(u, d.type, 48000, &also); heard |= also; }
        if (!bad) { say("step\t%d\tsettings", n); bad = keep(u); }
        if (!bad && look) { say("step\t%d\twindow", n); bad = window(u, &size); }
        if (bad) { say("bad\t%d\t%s", n, bad); continue; }
        say("step\t%d\tclose", n); AudioComponentInstanceDispose(u);
        say("good\t%d\t%s\t%.0fx%.0f", n, heard ? "sound" : "silent", size.width, size.height); good++;
    } }
    say("end"); fflush(stdout); _exit(good ? 0 : 1);
} }
