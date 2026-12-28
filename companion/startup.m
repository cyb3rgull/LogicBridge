// LogicBridge: what an application's start and end look like on Windows (R536).
//
// 1. The splash of the application (MASplashPanel of its own framework, with its own nib, picture and status texts) also says which
//    version this is and that it is the one for Windows: the name gets the major version, and a line under it says "for Windows".
//    (R563) At the bottom left, under the icon, it shows the user's Cybergull logo: who ported it.
//    Nothing of the application is changed; the views are asked for after the nib is loaded, before the window is shown.
// 2. On macOS an application goes on without a window: its menu bar is still there. Here the menu bar is in the window, so an
//    application whose last document was closed and that shows no window any more could not be used or ended. It is ended as by
//    its own Quit command (with everything the application does and asks then).
// 3. (R557) The application goes through its list of Audio Units, eight at a time, and lets the run loop turn for 20 ms after each round, so
//    that the validators it started can work. With a list that is validated already nothing is started, and the rounds only wait: 98 rounds,
//    2.7 s of a start with 784 entries. A round without a running validator does not wait; timers and sources get their turn as before.
//    LB_PLAIN_AU_ROUNDS=1: as before.
// 4. (R557) Fontconfig computes the SHA-256 of every font file an application registers. Nothing asks for it: 0.3 s of a start.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include <pthread.h>
#include <unistd.h>
#include <sys/mman.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define CLS(name) ((id) objc_getClass(name))

static void (*sShow)(id, SEL);
static void started(void);
static id label(CFStringRef text, id font) {
    id field = MSG(id)(MSG(id)(CLS("NSTextField"), S("alloc")), S("init"));
    MSG(void, signed char)(field, S("setBezeled:"), 0); MSG(void, signed char)(field, S("setDrawsBackground:"), 0);
    MSG(void, signed char)(field, S("setEditable:"), 0); MSG(void, signed char)(field, S("setSelectable:"), 0);
    MSG(void, id)(field, S("setFont:"), font); MSG(void, id)(field, S("setTextColor:"), MSG(id)(CLS("NSColor"), S("labelColor")));
    MSG(void, id)(field, S("setStringValue:"), (id) text); MSG(void, signed char)(field, S("setTranslatesAutoresizingMaskIntoConstraints:"), 0);
    return field;
}
static id tie(id a, long attribute, id b, double constant) {
    id c = MSG(id, id, long, long, id, long, double, double)(CLS("NSLayoutConstraint"), S("constraintWithItem:attribute:relatedBy:toItem:attribute:multiplier:constant:"), a, attribute, 0, b, b ? attribute : 0, 1.0, constant);
    MSG(void, signed char)(c, S("setActive:"), 1);
    return c;
}
#include "cybergull_png.h"
static void gull(id view, id window) { // in the picture for the scale of the display, so that none is resampled
    double scale = window ? MSG(double)(window, S("backingScaleFactor")) : 1; int k = 0; const int n = sizeof kGulls / sizeof *kGulls;
    while (k < n - 1 && kGulls[k].scale < scale - 0.01) k++;
    const double wide = kGulls[k].wide / kGulls[k].scale, high = kGulls[k].high / kGulls[k].scale;
    id data = MSG(id, const void *, unsigned long)(CLS("NSData"), S("dataWithBytes:length:"), kGulls[k].png, kGulls[k].length);
    CGImageRef image = MSG(CGImageRef)(MSG(id, id)(CLS("NSBitmapImageRep"), S("imageRepWithData:"), data), S("CGImage")); if (!image) return;
    // (as the content of a layer, pixel for pixel; an image view draws it a fraction beside)
    id shown = MSG(id)(MSG(id)(CLS("NSView"), S("alloc")), S("init")), layer = MSG(id)(CLS("CALayer"), S("layer"));
    MSG(void, double)(layer, S("setContentsScale:"), kGulls[k].scale); MSG(void, id)(layer, S("setContents:"), (id) image);
    MSG(void, id)(shown, S("setLayer:"), layer); MSG(void, signed char)(shown, S("setWantsLayer:"), 1);
    MSG(void, signed char)(shown, S("setTranslatesAutoresizingMaskIntoConstraints:"), 0); MSG(void, id)(view, S("addSubview:"), shown);
    tie(shown, 5 /* leading */, view, __builtin_round(80 * scale) / scale); // under the middle of the icon (56 to 192), on whole pixels
    tie(shown, 3 /* top */, view, __builtin_round(266.4 * scale) / scale - high); // its foot on the last line of the text beside it
    tie(shown, 7 /* width */, nil, wide); tie(shown, 8 /* height */, nil, high);
    MSG(void)(shown, S("release"));
}
static void LBShowSplash(id self, SEL cmd) {
    started(); // (the application has its notification center now; the constructor is too early for observers)
    id view = MSG(id)(self, S("view")), name = MSG(id)(self, S("appNameTextField")), version = MSG(id)(self, S("versionNr"));
    CFStringRef number = (CFStringRef) CFBundleGetValueForInfoDictionaryKey(CFBundleGetMainBundle(), CFSTR("CFBundleShortVersionString"));
    if (view && name && version && MSG(id)(name, S("superview")) == view && number && CFGetTypeID(number) == CFStringGetTypeID()) {
        CFStringRef title = (CFStringRef) MSG(id)(name, S("stringValue")); const long major = CFStringGetIntValue(number);
        if (title && major > 0) {
            CFStringRef full = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@ %ld"), title, major);
            MSG(void, id)(name, S("setStringValue:"), (id) full); CFRelease(full);
        }
        id line = label(CFSTR("for Windows"), MSG(id, double)(CLS("NSFont"), S("systemFontOfSize:"), 17.0));
        MSG(void, id)(view, S("addSubview:"), line);
        // The version keeps its distance from the line above it: the constraint between their baselines.
        id constraints = MSG(id)(view, S("constraints"));
        for (unsigned long i = 0, n = MSG(unsigned long)(constraints, S("count")); i < n; i++) {
            id c = MSG(id, unsigned long)(constraints, S("objectAtIndex:"), i);
            if (MSG(id)(c, S("firstItem")) == version && MSG(id)(c, S("secondItem")) == name && MSG(long)(c, S("firstAttribute")) >= 11)
                MSG(void, double)(c, S("setConstant:"), MSG(double)(c, S("constant")) + 21.0);
        }
        // (the picture of a view's layer ends at its bounds here: room for the descenders of the name)
        constraints = MSG(id)(name, S("constraints"));
        for (unsigned long i = 0, n = MSG(unsigned long)(constraints, S("count")); i < n; i++) {
            id c = MSG(id, unsigned long)(constraints, S("objectAtIndex:"), i);
            if (MSG(id)(c, S("firstItem")) == name && MSG(id)(c, S("secondItem")) == nil && MSG(long)(c, S("firstAttribute")) == 8) MSG(void, double)(c, S("setConstant:"), MSG(double)(c, S("constant")) + 5.0);
        }
        tie(line, 5 /* leading */, name, 0); tie(line, 12 /* first baseline */, name, 23);
        MSG(void)(line, S("release"));
        gull(view, MSG(id)(view, S("window")));
    }
    sShow(self, cmd);
}

// ------------------------------------------------------------ the last window
static BOOL sHadDocument, sWaiting, sTrace;
#define TRACE(...) do { if (sTrace) { fprintf(stderr, "LB_LAST_WINDOW " __VA_ARGS__); fflush(stderr); } } while (0)
static int sLooks;
static unsigned long documents(void) {
    id controller = MSG(id)(CLS("NSDocumentController"), S("sharedDocumentController"));
    return controller ? MSG(unsigned long)(MSG(id)(controller, S("documents")), S("count")) : 0;
}
static void look(CFRunLoopTimerRef timer, void *info) {
    id app = MSG(id)(CLS("NSApplication"), S("sharedApplication")), windows = MSG(id)(app, S("windows"));
    sWaiting = NO;
    TRACE("look %d, documents %lu, modal %s, windows %lu\n", sLooks, documents(), object_getClassName(MSG(id)(app, S("modalWindow"))), MSG(unsigned long)(windows, S("count")));
    if (!sHadDocument) return;
    if (documents() > 0 || ++sLooks > 60) { sHadDocument = documents() > 0; return; }
    BOOL shown = MSG(id)(app, S("modalWindow")) != nil;
    for (unsigned long i = 0, n = MSG(unsigned long)(windows, S("count")); i < n && !shown; i++) {
        id window = MSG(id, unsigned long)(windows, S("objectAtIndex:"), i);
        shown = MSG(signed char)(window, S("isVisible")) || MSG(signed char)(window, S("isMiniaturized"));
        if (shown) TRACE("%s is still there\n", object_getClassName(window));
    }
    if (!shown) {
        fprintf(stderr, "LB_LAST_WINDOW closed: the application quits\n"); fflush(stderr);
        sHadDocument = NO;
        MSG(void, id)(app, S("terminate:"), nil);
        return;
    }
    // Something is still there (a progress panel, a floating window): looked at again.
    sWaiting = YES;
    CFRunLoopTimerRef again = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 0.7, 0, 0, 0, look, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), again, kCFRunLoopDefaultMode); CFRelease(again);
}
static void closing(id object) {
    if (documents() > 0) sHadDocument = YES;
    TRACE("%s closes, documents %lu, had %d\n", object_getClassName(object), documents(), sHadDocument);
    if (!sHadDocument || sWaiting) return;
    sWaiting = YES; sLooks = 0;
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 1.0, 0, 0, 0, look, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopDefaultMode); CFRelease(timer);
}
// (a document leaves its controller before its window closes)
static void inFront(id object) {
    if (!sHadDocument && documents() > 0) sHadDocument = YES;
    TRACE("%s in front, documents %lu\n", object_getClassName(object), documents());
}
static void brand(void) {
    Class splash = objc_getClass("MASplashPanel");
    Method show = splash ? class_getInstanceMethod(splash, S("show")) : NULL;
    if (show && class_getInstanceMethod(splash, S("appNameTextField")) && class_getInstanceMethod(splash, S("versionNr")) && !sShow)
        sShow = (void (*)(id, SEL)) method_setImplementation(show, (IMP) LBShowSplash);
}
static void observe(CFStringRef name, void (*call)(id)) {
    MSG(id, id, id, id, void (^)(id))(MSG(id)(CLS("NSNotificationCenter"), S("defaultCenter")), S("addObserverForName:object:queue:usingBlock:"), (id) name, nil, nil, ^(id note) { call(MSG(id)(note, S("object"))); });
}
static void started(void) {
    static int done;
    if (done++) return;
    sTrace = getenv("LB_TRACE_LAST_WINDOW") != NULL;
    if (getenv("LB_KEEP_WITHOUT_WINDOWS")) return;
    TRACE("is watched\n");
    observe(CFSTR("NSWindowWillCloseNotification"), closing);
    observe(CFSTR("NSWindowDidBecomeKeyNotification"), inFront);
    observe(CFSTR("NSWindowDidBecomeMainNotification"), inFront);
}
// ------------------------------------------------------------ the list of Audio Units
typedef struct { id validator, unit, marker; float time; int state; signed char waits; } Slot; // (XAUCache's own, 40 bytes: ^{?=@@@fIc})
static ptrdiff_t oSlots, oCount;
static id sCache;
static unsigned (*sPerform)(id, SEL, id, id);
static void (*sRunUntil)(id, SEL, id);
static unsigned performPending(id self, SEL cmd, id units, id delegate) {
    if (!pthread_main_np()) return sPerform(self, cmd, units, delegate);
    id outer = sCache;
    sCache = self;
    @try { return sPerform(self, cmd, units, delegate); }
    @finally { sCache = outer; }
}
static void runUntil(id self, SEL cmd, id date) {
    if (sCache != nil && pthread_main_np()) {
        const Slot *slots = *(const Slot **) ((char *) sCache + oSlots);
        const unsigned count = *(const unsigned *) ((char *) sCache + oCount);
        BOOL works = slots == NULL || count > 256;
        for (unsigned i = 0; i < count && !works; i++) works = slots[i].unit != nil;
        if (!works) date = MSG(id)(CLS("NSDate"), S("distantPast"));
    }
    sRunUntil(self, cmd, date);
}
static void auRounds(void) {
    Class cache = objc_getClass("XAUCache"), loop = objc_getClass("NSRunLoop");
    Method perform = cache ? class_getInstanceMethod(cache, S("performPendingValidationAndPropertyUpdatesForAudioUnits:withDelegate:")) : NULL, run = loop ? class_getInstanceMethod(loop, S("runUntilDate:")) : NULL;
    Ivar slots = cache ? class_getInstanceVariable(cache, "_auvalData") : NULL, count = cache ? class_getInstanceVariable(cache, "_numProcs") : NULL;
    if (getenv("LB_PLAIN_AU_ROUNDS") || !perform || !run || !slots || !count || strcmp(ivar_getTypeEncoding(slots), "^{?=@@@fIc}") != 0 || strcmp(ivar_getTypeEncoding(count), "I") != 0 || sizeof(Slot) != 40) return;
    oSlots = ivar_getOffset(slots); oCount = ivar_getOffset(count);
    sPerform = (__typeof__(sPerform)) method_setImplementation(perform, (IMP) performPending);
    sRunUntil = (__typeof__(sRunUntil)) method_setImplementation(run, (IMP) runUntil);
}
// ------------------------------------------------------------ the hash of a font file
static char *noHash(const char *data, size_t length) { return strdup("sha256:0000000000000000000000000000000000000000000000000000000000000000"); }
static void fontHash(void) {
    unsigned char *at = getenv("LB_FONT_HASH") ? NULL : (unsigned char *) dlsym(RTLD_DEFAULT, "FcHashGetSHA256DigestFromMemory");
    if (getenv("LB_TRACE_START")) fprintf(stderr, "LB_START font hash at %p\n", at);
    if (at == NULL || at[0] != 0x55) return; // (push rbp: a plain function start)
    const uintptr_t page = (uintptr_t) getpagesize(), from = (uintptr_t) at & ~(page - 1), to = ((uintptr_t) at + 12 + page - 1) & ~(page - 1);
    if (mprotect((void *) from, to - from, PROT_READ | PROT_WRITE | PROT_EXEC) != 0) return;
    const uint64_t target = (uint64_t) (uintptr_t) noHash;
    at[0] = 0x48; at[1] = 0xb8; memcpy(at + 2, &target, 8); at[10] = 0xff; at[11] = 0xe0; // mov rax, noHash; jmp rax
    mprotect((void *) from, to - from, PROT_READ | PROT_EXEC);
}
__attribute__((constructor)) static void LBInstallStartup(void) {
    auRounds(); fontHash();
    brand(); // (the frameworks of the application belong to the launch: their classes are there)
}
