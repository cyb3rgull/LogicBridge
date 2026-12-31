// LogicBridge R567: the language of the program. On macOS it is chosen in the System Settings (General > Language & Region > Applications), which leave the
// choice as AppleLanguages in the program's own preferences; the program has no place for it. Here it stands in Logic's settings, on the page General > Project
// Handling under the last row, made like the rows above it. It holds from the next start on, as on macOS, and the row says so. What it offers are the
// languages the program itself brings along. LB_NO_LANGUAGE_CHOICE=1: without the row.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CGGeometry.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define S(name) sel_registerName(name)
#define ID(o, name) ((id (*)(id, SEL)) objc_msgSend)((o), S(name))
#define ID1(o, name, a) ((id (*)(id, SEL, id)) objc_msgSend)((o), S(name), (id) (a))
#define VOID1(o, name, a) ((void (*)(id, SEL, id)) objc_msgSend)((o), S(name), (id) (a))
#define LONG(o, name) ((long (*)(id, SEL)) objc_msgSend)((o), S(name))
#define SETLONG(o, name, a) ((void (*)(id, SEL, long)) objc_msgSend)((o), S(name), (a))
#define SETBOOL(o, name, a) ((void (*)(id, SEL, signed char)) objc_msgSend)((o), S(name), (a))

// The folder in the program, how the language calls itself, "Language:" and "From the next start on" in it.
static const struct { const char *folder; CFStringRef name, label, later; } kLanguages[] = {
    {"de", CFSTR("Deutsch"), CFSTR("Sprache:"), CFSTR("Gilt ab dem n\u00e4chsten Start.\nEr dauert einmalig etwa 1 Minute.")},
    {"en", CFSTR("English"), CFSTR("Language:"), CFSTR("Takes effect at the next start.\nThat one takes about 1 minute.")},
    {"es", CFSTR("Espa\u00f1ol"), CFSTR("Idioma:"), CFSTR("Se aplica en el pr\u00f3ximo inicio.\nEse tardar\u00e1 cerca de 1 minuto.")},
    {"fr", CFSTR("Fran\u00e7ais"), CFSTR("Langue\u00a0:"), CFSTR("Prend effet au prochain d\u00e9marrage.\nCelui-ci prendra environ 1 minute.")},
    {"it", CFSTR("Italiano"), CFSTR("Lingua:"), CFSTR("Attiva dal prossimo avvio.\nQuesto richieder\u00e0 circa 1 minuto.")},
    {"ja", CFSTR("\u65e5\u672c\u8a9e"), CFSTR("\u8a00\u8a9e:"), CFSTR("\u6b21\u56de\u306e\u8d77\u52d5\u6642\u306b\u6709\u52b9\u306b\u306a\u308a\u307e\u3059\u3002\n\u521d\u56de\u306e\u307f\u7d041\u5206\u304b\u304b\u308a\u307e\u3059\u3002")},
    {"ko", CFSTR("\ud55c\uad6d\uc5b4"), CFSTR("\uc5b8\uc5b4:"), CFSTR("\ub2e4\uc74c \uc2dc\uc791 \uc2dc \uc801\uc6a9\ub429\ub2c8\ub2e4.\n\ucc98\uc74c \ud55c \ubc88\uc740 \uc57d 1\ubd84\uc774 \uac78\ub9bd\ub2c8\ub2e4.")},
    {"pt", CFSTR("Portugu\u00eas"), CFSTR("Idioma:"), CFSTR("Aplica-se na pr\u00f3xima inicializa\u00e7\u00e3o.\nEla levar\u00e1 cerca de 1 minuto.")},
    {"zh_CN", CFSTR("\u7b80\u4f53\u4e2d\u6587"), CFSTR("\u8bed\u8a00\uff1a"), CFSTR("\u4e0b\u6b21\u542f\u52a8\u65f6\u751f\u6548\u3002\n\u9996\u6b21\u542f\u52a8\u7ea6\u97001\u5206\u949f\u3002")},
    {"zh_TW", CFSTR("\u7e41\u9ad4\u4e2d\u6587"), CFSTR("\u8a9e\u8a00\uff1a"), CFSTR("\u4e0b\u6b21\u555f\u52d5\u6642\u751f\u6548\u3002\n\u9996\u6b21\u555f\u52d5\u7d04\u97001\u5206\u9418\u3002")},
};
enum { COUNT = sizeof kLanguages / sizeof *kLanguages };
static int sRunning = 1; // the language the program has started in
static int indexOf(CFStringRef code) {
    char text[32];
    if (!code || CFGetTypeID(code) != CFStringGetTypeID() || !CFStringGetCString(code, text, sizeof text, kCFStringEncodingUTF8)) return -1;
    for (char *c = text; *c; c++) if (*c == '-') *c = '_';
    for (int i = 0; i < COUNT; i++) if (!strcmp(text, kLanguages[i].folder)) return i;
    if (!strncmp(text, "zh_Hans", 7)) return 8;
    if (!strncmp(text, "zh_Hant", 7) || !strcmp(text, "zh_HK")) return 9;
    for (int i = 0; i < 8; i++) if (!strncmp(text, kLanguages[i].folder, 2)) return i;
    return -1;
}
static int chosen(void) {
    CFPropertyListRef list = CFPreferencesCopyAppValue(CFSTR("AppleLanguages"), kCFPreferencesCurrentApplication);
    int found = -1;
    if (list && CFGetTypeID(list) == CFArrayGetTypeID() && CFArrayGetCount(list) > 0) found = indexOf(CFArrayGetValueAtIndex(list, 0));
    if (list) CFRelease(list);
    return found < 0 ? sRunning : found;
}
static char kNote; // the pop-up's text on the right
static void choose(id self, SEL cmd, id popup) {
    const int language = (int) LONG(ID(popup, "selectedItem"), "tag");
    if (language < 0 || language >= COUNT) return;
    CFStringRef code = CFStringCreateWithCString(NULL, kLanguages[language].folder, kCFStringEncodingUTF8);
    CFArrayRef list = CFArrayCreate(NULL, (const void **) &code, 1, &kCFTypeArrayCallBacks);
    CFPreferencesSetAppValue(CFSTR("AppleLanguages"), list, kCFPreferencesCurrentApplication);
    CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication);
    CFRelease(list);
    CFRelease(code);
    id note = objc_getAssociatedObject(popup, &kNote);
    VOID1(note, "setStringValue:", language == sRunning ? CFSTR("") : kLanguages[language].later);
    fprintf(stderr, "LB_LANGUAGE %s from the next start on\n", kLanguages[language].folder);
}
static id popupWithAction(id view, SEL action, Class kind) {
    id views = ID(view, "subviews");
    for (long i = 0, n = LONG(views, "count"); i < n; i++) {
        id one = ((id (*)(id, SEL, long)) objc_msgSend)(views, S("objectAtIndex:"), i);
        if (((signed char (*)(id, SEL, Class)) objc_msgSend)(one, S("isKindOfClass:"), kind) && ((SEL (*)(id, SEL)) objc_msgSend)(one, S("action")) == action) return one;
        id below = popupWithAction(one, action, kind);
        if (below) return below;
    }
    return nil;
}
enum { LEADING = 5, TRAILING = 6, TOP = 3, BOTTOM = 4, WIDTH = 7, FIRST_BASELINE = 12 };
static void tie(id view, id a, long at, long relation, id b, long to, double constant) {
    id one = ((id (*)(id, SEL, id, long, long, id, long, double, double)) objc_msgSend)((id) objc_getClass("NSLayoutConstraint"),
        S("constraintWithItem:attribute:relatedBy:toItem:attribute:multiplier:constant:"), a, at, relation, b, to, 1, constant);
    VOID1(view, "addConstraint:", one);
}
static id field(id like, CFStringRef text) { // a text like another one
    id label = ((id (*)(id, SEL, CGRect)) objc_msgSend)(ID((id) object_getClass(like), "alloc"), S("initWithFrame:"), CGRectMake(0, 0, 100, 16));
    SETBOOL(label, "setBezeled:", 0); SETBOOL(label, "setBordered:", 0); SETBOOL(label, "setDrawsBackground:", 0); SETBOOL(label, "setEditable:", 0); SETBOOL(label, "setSelectable:", 0);
    VOID1(label, "setFont:", ID(like, "font"));
    VOID1(label, "setTextColor:", ID(like, "textColor"));
    SETLONG(label, "setAlignment:", LONG(like, "alignment"));
    VOID1(label, "setStringValue:", text);
    SETBOOL(label, "setTranslatesAutoresizingMaskIntoConstraints:", 0);
    return label;
}
static void addRow(id page) {
    // (the page is a controller; its view may not be named yet, the tabs are)
    id root = class_respondsToSelector(object_getClass(page), S("view")) ? ID(page, "view") : nil;
    id last = popupWithAction(root, S("change_globNumberOfRecentItems:"), objc_getClass("NSPopUpButton"));
    id view = last ? ID(last, "superview") : nil, above = nil, views = view ? ID(view, "subviews") : nil;
    const CGRect row = last ? ((CGRect (*)(id, SEL)) objc_msgSend_stret)(last, S("frame")) : CGRectZero;
    for (long i = 0, n = views ? LONG(views, "count") : 0; i < n; i++) { // the text before the last row
        id one = ((id (*)(id, SEL, long)) objc_msgSend)(views, S("objectAtIndex:"), i);
        if (!((signed char (*)(id, SEL, Class)) objc_msgSend)(one, S("isKindOfClass:"), objc_getClass("NSTextField"))) continue;
        const CGRect at = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(one, S("frame"));
        if (at.origin.y + at.size.height > row.origin.y && at.origin.y < row.origin.y + row.size.height) above = one;
    }
    if (!above) { fprintf(stderr, "LB_LANGUAGE no place for the choice\n"); return; }
    id popup = ((id (*)(id, SEL, CGRect, signed char)) objc_msgSend)(ID((id) object_getClass(last), "alloc"), S("initWithFrame:pullsDown:"), CGRectMake(0, 0, 200, 24), 0);
    VOID1(popup, "setFont:", ID(last, "font"));
    SETLONG(popup, "setBezelStyle:", LONG(last, "bezelStyle"));
    SETLONG(ID(popup, "cell"), "setControlSize:", LONG(ID(last, "cell"), "controlSize"));
    SETBOOL(popup, "setTranslatesAutoresizingMaskIntoConstraints:", 0);
    id folders = ID(ID((id) objc_getClass("NSBundle"), "mainBundle"), "localizations");
    for (int i = 0; i < COUNT; i++) {
        CFStringRef code = CFStringCreateWithCString(NULL, kLanguages[i].folder, kCFStringEncodingUTF8);
        const signed char there = ((signed char (*)(id, SEL, id)) objc_msgSend)(folders, S("containsObject:"), (id) code);
        CFRelease(code);
        if (!there) continue;
        VOID1(popup, "addItemWithTitle:", kLanguages[i].name);
        SETLONG(ID(popup, "lastItem"), "setTag:", i);
    }
    const int now = chosen();
    ((signed char (*)(id, SEL, long)) objc_msgSend)(popup, S("selectItemWithTag:"), now);
    VOID1(popup, "setTarget:", object_getClass(page)); // (a class stays)
    ((void (*)(id, SEL, SEL)) objc_msgSend)(popup, S("setAction:"), S("lb_chooseLanguage:"));
    id label = field(above, kLanguages[sRunning].label), note = field(above, now == sRunning ? CFSTR("") : kLanguages[now].later);
    SETLONG(note, "setAlignment:", 0);
    objc_setAssociatedObject(popup, &kNote, note, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    VOID1(view, "addSubview:", label); VOID1(view, "addSubview:", popup); VOID1(view, "addSubview:", note);
    tie(view, popup, LEADING, 0, last, LEADING, 0); tie(view, popup, WIDTH, 0, last, WIDTH, 0); tie(view, popup, TOP, 0, last, BOTTOM, 8); tie(view, view, BOTTOM, 1, popup, BOTTOM, 20);
    tie(view, label, LEADING, 0, above, LEADING, 0); tie(view, label, TRAILING, 0, above, TRAILING, 0); tie(view, label, FIRST_BASELINE, 0, popup, FIRST_BASELINE, 0);
    tie(view, note, LEADING, 0, popup, TRAILING, 8); tie(view, note, FIRST_BASELINE, 0, popup, FIRST_BASELINE, 0);
    ID(label, "release"); ID(popup, "release"); ID(note, "release");
}
static void (*sAwake)(id, SEL);
static void awake(id self, SEL cmd) { sAwake(self, cmd); @try { addRow(self); } @catch (id e) { char why[256] = ""; CFStringGetCString((CFStringRef) ID(e, "description"), why, sizeof why, kCFStringEncodingUTF8); fprintf(stderr, "LB_LANGUAGE the choice could not be made: %s\n", why); } }
static void install(void) {
    Class page = objc_getClass("PrefsGlobalView");
    Method m = page ? class_getInstanceMethod(page, S("awakeFromNib")) : NULL;
    if (!m || sAwake) return;
    id codes = ID(ID((id) objc_getClass("NSBundle"), "mainBundle"), "preferredLocalizations");
    const int running = LONG(codes, "count") > 0 ? indexOf((CFStringRef) ((id (*)(id, SEL, long)) objc_msgSend)(codes, S("objectAtIndex:"), 0)) : -1;
    if (running >= 0) sRunning = running;
    class_addMethod(object_getClass((id) page), S("lb_chooseLanguage:"), (IMP) choose, "v@:@");
    sAwake = (__typeof__(sAwake)) method_getImplementation(m);
    if (!class_addMethod(page, S("awakeFromNib"), (IMP) awake, method_getTypeEncoding(m))) method_setImplementation(m, (IMP) awake);
    fprintf(stderr, "LB_LANGUAGE %s\n", kLanguages[sRunning].folder);
}
// CoreFoundation here knows the languages of a user only from the environment, not from the preferences, and decides once: it is told before it asks.
static void tellCoreFoundation(void) {
    const unsigned char *known = dlsym(RTLD_DEFAULT, "CFBundleCopyPreferredLocalizationsFromArray"), *base = known - 0x28330;
    static const unsigned char once[] = {0x55, 0x48, 0x89, 0xe5, 0x48, 0x83, 0x3d, 0x44, 0x0e, 0x13, 0x00, 0xff};
    if (!known || memcmp(base + 0x280a0, once, sizeof once)) { fprintf(stderr, "LB_LANGUAGE another CoreFoundation, left as it is\n"); return; }
    CFPropertyListRef list = CFPreferencesCopyAppValue(CFSTR("AppleLanguages"), kCFPreferencesCurrentApplication);
    if (!list) return;
    if (CFGetTypeID(list) != CFArrayGetTypeID() || CFArrayGetCount(list) < 1 || indexOf(CFArrayGetValueAtIndex(list, 0)) < 0) { CFRelease(list); return; }
    *(CFTypeRef *) (base + 0x158ee8) = list; // (kept)
    *(long *) (base + 0x158ef0) = -1;
}
// How dates and numbers are written: the program's language and the region set in Windows, as macOS puts them together. Without it they were written as
// in no country at all ("2026 M12 30" in Logic's undo history).
static void tellRegion(void) {
    const char *region = getenv("LB_REGION");
    if (!region || !*region || strlen(region) > 3) return;
    const char *language = kLanguages[chosen()].folder; char name[32];
    snprintf(name, sizeof name, "%s_%s", !strcmp(language, "zh_CN") ? "zh-Hans" : !strcmp(language, "zh_TW") ? "zh-Hant" : language, region);
    CFStringRef value = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    CFPreferencesSetAppValue(CFSTR("AppleLocale"), value, kCFPreferencesCurrentApplication);
    CFRelease(value);
    fprintf(stderr, "LB_LANGUAGE region %s\n", name);
}
__attribute__((constructor)) static void LBInstallLanguage(void) {
    tellCoreFoundation();
    tellRegion();
    if (getenv("LB_NO_LANGUAGE_CHOICE")) return;
    ((id (*)(id, SEL, id, id, id, void (^)(id))) objc_msgSend)(ID((id) objc_getClass("NSNotificationCenter"), "defaultCenter"), S("addObserverForName:object:queue:usingBlock:"),
        (id) CFSTR("NSApplicationWillFinishLaunchingNotification"), nil, nil, ^(id note) { install(); });
}
