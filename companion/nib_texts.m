// LogicBridge R567: the texts of a window file in the running language. Logic keeps one file per window (Base.lproj/X.nib) with the English texts in it and a
// table per language beside it (de.lproj/X.strings): each text in the file is an NSLocalizableString with its English words and its key in that table. The
// decoder here made the English words of it always, so that the menus spoke the chosen language and the windows did not. While a file is unpacked its name and
// its bundle are known, and a text comes from the table; one without an entry keeps its English words. LB_NO_NIB_TEXTS=1: as before.
// The texts of the system itself (the question before a changed project is closed, the menu of a text field) have no tables here. Logic asks the same
// questions elsewhere and brings the words along in all its languages: they are taken from its table.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#define S(name) sel_registerName(name)
#define ID(o, name) ((id (*)(id, SEL)) objc_msgSend)((o), S(name))
#define ID1(o, name, a) ((id (*)(id, SEL, id)) objc_msgSend)((o), S(name), (id) (a))
#define IS(o, name, a) ((signed char (*)(id, SEL, id)) objc_msgSend)((o), S(name), (id) (a))

static char kPath;
static id sBundle, sTable; // of the file that is being unpacked (on the main thread; files inside files put them back)
static id (*sWithFile)(id, SEL, id);
static id withFile(id self, SEL cmd, id path) {
    id nib = sWithFile(self, cmd, path);
    if (nib && path) objc_setAssociatedObject(nib, &kPath, path, OBJC_ASSOCIATION_COPY);
    return nib;
}
// The bundle a file in …/<Name>.framework/Versions/A/Resources/Base.lproj lies in; none for a file that belongs to one language already.
static id bundleOf(id path) {
    id folder = ID(path, "stringByDeletingLastPathComponent");
    if (!IS(ID(folder, "lastPathComponent"), "isEqualToString:", CFSTR("Base.lproj"))) return nil;
    for (int i = 0; i < 6; i++) {
        folder = ID(folder, "stringByDeletingLastPathComponent");
        if (CFStringGetLength((CFStringRef) ID(folder, "pathExtension")) > 1) return ID1((id) objc_getClass("NSBundle"), "bundleWithPath:", folder);
    }
    return nil;
}
static id (*sUnpack)(id, SEL, id);
static id unpack(id self, SEL cmd, id table) {
    if (!pthread_main_np()) return sUnpack(self, cmd, table);
    id bundle = sBundle, name = sTable, path = objc_getAssociatedObject(self, &kPath);
    sBundle = path ? bundleOf(path) : nil;
    sTable = sBundle ? ID(ID(path, "lastPathComponent"), "stringByDeletingPathExtension") : nil;
    @try { return sUnpack(self, cmd, table); }
    @finally { sBundle = bundle; sTable = name; }
}
static id (*sBuiltin)(id, SEL, unsigned, id);
static id builtin(id self, SEL cmd, unsigned object, id kind) {
    id words = sBuiltin(self, cmd, object, kind);
    if (!sBundle || !words || !pthread_main_np() || !IS(kind, "isEqualToString:", CFSTR("NSLocalizableString"))) return words;
    const void *value = ((const void *(*)(id, SEL, id, unsigned)) objc_msgSend)(self, S("_valueNamed:ofObject:"), (id) CFSTR("NSKey"), object);
    id key = value ? ((id (*)(id, SEL, const void *)) objc_msgSend)(self, S("_objectForValue:"), value) : nil;
    if (!key || CFGetTypeID((CFTypeRef) key) != CFStringGetTypeID()) return words;
    id said = ((id (*)(id, SEL, id, id, id)) objc_msgSend)(sBundle, S("localizedStringForKey:value:table:"), key, words, sTable);
    if (!said || said == words) return words;
    said = ID(said, "copy");
    ID(words, "release");
    return said;
}
static CFStringRef inTable(CFStringRef words) { // (Logic's own table; one spelling of the apostrophe and of the quotation marks)
    static id logic;
    static signed char asked;
    if (!asked) { asked = 1; logic = ID(ID1((id) objc_getClass("NSBundle"), "bundleWithIdentifier:", CFSTR("com.apple.logic.framework")) ?: ID1((id) objc_getClass("NSBundle"), "bundleWithPath:",
        ID1(ID(ID((id) objc_getClass("NSBundle"), "mainBundle"), "privateFrameworksPath"), "stringByAppendingPathComponent:", CFSTR("Logic.framework"))), "retain"); }
    if (!logic || !words || CFStringGetLength(words) < 2 || CFStringGetLength(words) > 200) return NULL;
    static const CFStringRef changes[][2] = {{CFSTR("'"), CFSTR("\u2019")}, {CFSTR("%@\u201d"), CFSTR("%@\u201c")}};
    for (int i = 0; i < 4; i++) {
        CFMutableStringRef key = CFStringCreateMutableCopy(NULL, 0, words);
        for (int k = 0; k < 2; k++) if (i & 1 << k) CFStringFindAndReplace(key, changes[k][0], changes[k][1], CFRangeMake(0, CFStringGetLength(key)), 0);
        CFStringRef said = (CFStringRef) ((id (*)(id, SEL, id, id, id)) objc_msgSend)(logic, S("localizedStringForKey:value:table:"), (id) key, (id) CFSTR("\1"), nil);
        const int found = said && !CFEqual(said, CFSTR("\1"));
        CFRelease(key);
        if (found) return said;
    }
    // (R581: the box in an alert. Logic has it in its windows only, where it is a key of theirs.)
    if (CFEqual(words, CFSTR("Do not show this message again"))) {
        CFStringRef said = (CFStringRef) ((id (*)(id, SEL, id, id, id)) objc_msgSend)(logic, S("localizedStringForKey:value:table:"), (id) CFSTR("100165.title"), (id) CFSTR("\1"), (id) CFSTR("ImportAudioChannelModeDialog"));
        if (said && !CFEqual(said, CFSTR("\1"))) return said;
    }
    return NULL;
}
static id (*sLocalized)(id, SEL, id, id, id);
static id localized(id self, SEL cmd, id key, id value, id table) {
    id said = sLocalized(self, cmd, key, value, table);
    if (!said || !key || (said != key && !CFEqual((CFStringRef) said, (CFStringRef) key))) return said;
    id path = ID(self, "bundlePath");
    if (!path || !CFStringHasPrefix((CFStringRef) path, CFSTR("/System/Library/"))) return said;
    return (id) inTable((CFStringRef) key) ?: said;
}
// What an alert says, if it is one of the system's texts, with the name of a document in it or not.
static id asSystemSays(id text) {
    if (!text || CFGetTypeID((CFTypeRef) text) != CFStringGetTypeID()) return text;
    static const CFStringRef asks[] = {CFSTR("Do you want to save the changes made to the document \u201c%@\u201d?"), CFSTR("Do you want to save the document \u201c%@\u201d?")};
    for (int i = 0; i < 2; i++) {
        const CFRange hole = CFStringFind(asks[i], CFSTR("%@"), 0);
        CFStringRef head = CFStringCreateWithSubstring(NULL, asks[i], CFRangeMake(0, hole.location)), tail = CFStringCreateWithSubstring(NULL, asks[i], CFRangeMake(hole.location + 2, CFStringGetLength(asks[i]) - hole.location - 2));
        const CFIndex length = CFStringGetLength((CFStringRef) text), open = CFStringGetLength(head), shut = CFStringGetLength(tail);
        const int fits = length > open + shut && CFStringHasPrefix((CFStringRef) text, head) && CFStringHasSuffix((CFStringRef) text, tail);
        CFRelease(head); CFRelease(tail);
        CFStringRef said = fits ? inTable(asks[i]) : NULL;
        if (!said) continue;
        CFStringRef name = CFStringCreateWithSubstring(NULL, (CFStringRef) text, CFRangeMake(open, length - open - shut));
        CFMutableStringRef whole = CFStringCreateMutableCopy(NULL, 0, said);
        CFStringFindAndReplace(whole, CFSTR("%@"), name, CFRangeMake(0, CFStringGetLength(whole)), 0);
        CFRelease(name);
        return ID((id) whole, "autorelease");
    }
    return (id) inTable((CFStringRef) text) ?: text;
}
static void (*sMessage)(id, SEL, id), (*sInformative)(id, SEL, id);
static void message(id self, SEL cmd, id text) { sMessage(self, cmd, asSystemSays(text)); }
static void informative(id self, SEL cmd, id text) { sInformative(self, cmd, asSystemSays(text)); }
static id (*sButton)(id, SEL, id);
static id button(id self, SEL cmd, id title) { return sButton(self, cmd, asSystemSays(title)); }
static void replace(Class kind, const char *name, void *with, void *old) {
    Method m = kind ? class_getInstanceMethod(kind, S(name)) : NULL;
    if (!m) { fprintf(stderr, "LB_LANGUAGE no %s\n", name); return; }
    *(IMP *) old = method_getImplementation(m);
    method_setImplementation(m, (IMP) with);
}
__attribute__((constructor)) static void LBInstallNibTexts(void) {
    if (getenv("LB_NO_NIB_TEXTS")) return;
    CFArrayRef codes = (CFArrayRef) ID(ID((id) objc_getClass("NSBundle"), "mainBundle"), "preferredLocalizations"); // (language.m has told CoreFoundation before)
    if (!codes || CFArrayGetCount(codes) < 1 || CFStringHasPrefix(CFArrayGetValueAtIndex(codes, 0), CFSTR("en"))) return; // the files speak English
    Class nib = objc_getClass("NSNib"), decoder = objc_getClass("UINibDecoder");
    if (!nib || !decoder) { fprintf(stderr, "LB_LANGUAGE no window files\n"); return; }
    replace(nib, "initWithContentsOfFile:", withFile, &sWithFile);
    replace(nib, "instantiateNibWithExternalNameTable:", unpack, &sUnpack);
    replace(decoder, "_createBuiltinForObject:className:", builtin, &sBuiltin);
    replace(objc_getClass("NSBundle"), "localizedStringForKey:value:table:", localized, &sLocalized);
    replace(objc_getClass("NSAlert"), "setMessageText:", message, &sMessage);
    replace(objc_getClass("NSAlert"), "setInformativeText:", informative, &sInformative);
    replace(objc_getClass("NSAlert"), "addButtonWithTitle:", button, &sButton);
}
