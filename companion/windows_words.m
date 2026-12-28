// LogicBridge (R562): what a program's texts say about the Mac around it, in the words of Windows: Finder is Explorer, the Trash the Recycle Bin, System
// Settings are Windows Settings, the Command key is Ctrl and the Option key Alt (R565; as the menus show them and the keyboard works), and "your Mac" a PC.
// Only these phrases are changed, so that names stay ("Peak Finder", the loop "Trash Can Solo Beat", "Logic Pro for Mac"). Texts come from the program's
// tables, and titles of menu items also from its code (Quick Sampler's "Show in Finder"). LB_MAC_WORDS=1: as the program has them.
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
static const struct { CFStringRef mac, windows; } kPhrases[] = { // (longer ones first)
    {CFSTR("System Settings > Privacy & Security"), CFSTR("Windows Settings > Privacy & security")}, {CFSTR("System Settings"), CFSTR("Windows Settings")},
    {CFSTR("Command-Period (\u2318-.)"), CFSTR("Ctrl-Period (Ctrl-.)")}, {CFSTR("Command-Period"), CFSTR("Ctrl-Period")},
    {CFSTR("Command-Click"), CFSTR("Ctrl-Click")}, {CFSTR("Command-click"), CFSTR("Ctrl-click")}, {CFSTR("Command-drag"), CFSTR("Ctrl-drag")},
    {CFSTR("Option-Click"), CFSTR("Alt-Click")}, {CFSTR("Option-click"), CFSTR("Alt-click")}, {CFSTR("Option-drag"), CFSTR("Alt-drag")},
    {CFSTR("the Trash"), CFSTR("the Recycle Bin")}, {CFSTR("Empty Trash"), CFSTR("Empty Recycle Bin")}, {CFSTR("Move to Trash"), CFSTR("Move to Recycle Bin")},
    {CFSTR("in the Finder"), CFSTR("in Explorer")}, {CFSTR("in Finder"), CFSTR("in Explorer")}, {CFSTR("using Finder"), CFSTR("using Explorer")},
    {CFSTR("on my Mac"), CFSTR("on my PC")}, {CFSTR("your Mac"), CFSTR("your PC")}, {CFSTR("Your Mac"), CFSTR("Your PC")},
    // (R567: German. Its words do not appear in the texts of the other languages.)
    {CFSTR("Im Finder"), CFSTR("Im Explorer")}, {CFSTR("im Finder"), CFSTR("im Explorer")},
    {CFSTR("in der Systemeinstellung \u201eNetzwerk\u201c"), CFSTR("in den Windows-Einstellungen unter \u201eNetzwerk\u201c")}, {CFSTR("Systemeinstellungen"), CFSTR("Windows-Einstellungen")},
    {CFSTR("Command-Punkt (\u2318-.)"), CFSTR("Strg-Punkt (Strg-.)")}, {CFSTR("Befehl-Punkt"), CFSTR("Strg-Punkt")}, {CFSTR("\u2318-Punkt"), CFSTR("Strg-Punkt")},
    {CFSTR("Befehlstaste-Mausklick"), CFSTR("Strg-Mausklick")}, {CFSTR("Befehlstaste"), CFSTR("Strg-Taste")},
    {CFSTR("Wahltaste"), CFSTR("Alt-Taste")}, {CFSTR("Option-Taste"), CFSTR("Alt-Taste")}, {CFSTR("\u2325-Taste"), CFSTR("Alt-Taste")},
    {CFSTR("Dein Mac"), CFSTR("Dein PC")}, {CFSTR("deinem Mac"), CFSTR("deinem PC")}, {CFSTR("deinen Mac"), CFSTR("deinen PC")}, {CFSTR("mein Mac"), CFSTR("mein PC")}, {CFSTR("auf dem Mac"), CFSTR("auf dem PC")},
    {CFSTR("Fenster im Dock ablegen"), CFSTR("Fenster minimieren")},
};
static BOOL letter(UniChar c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= 0xc0 && !(c >= 0x2000 && c < 0x3000)); /* (not quotation marks) */ }
static BOOL speaksOfMac(CFStringRef text, CFIndex length) {
    static const char *const words[] = {"Finder", "Trash", "Command-", "Option-", "System", "Mac", "Befehl", "Wahltaste", "Dock"};
    UniChar c[1024];
    CFStringGetCharacters(text, CFRangeMake(0, length), c);
    for (CFIndex i = 0; i + 2 < length; i++) {
        if (c[i] != 'F' && c[i] != 'T' && c[i] != 'C' && c[i] != 'O' && c[i] != 'S' && c[i] != 'M' && c[i] != 'B' && c[i] != 'W' && c[i] != 'D') {
            if (c[i] == 0x2318 || c[i] == 0x2325) return YES;
            continue;
        }
        for (int k = 0; k < 9; k++) {
            CFIndex n = 0;
            while (words[k][n] && i + n < length && c[i + n] == (UniChar) words[k][n]) n++;
            if (!words[k][n]) return YES;
        }
    }
    return NO;
}
// The text itself, or another one (autoreleased).
static id inWindowsWords(id text) {
    if (text == nil) return text;
    CFStringRef string = (CFStringRef) text;
    const CFIndex length = CFStringGetLength(string);
    if (length < 5 || length > 1024 || !speaksOfMac(string, length)) return text;
    CFMutableStringRef changed = NULL;
    for (size_t i = 0; i < sizeof kPhrases / sizeof *kPhrases; i++) {
        CFRange found;
        for (CFIndex from = 0;; from = found.location) {
            CFStringRef now = changed ? changed : string;
            const CFIndex all = CFStringGetLength(now);
            if (from >= all || !CFStringFindWithOptions(now, kPhrases[i].mac, CFRangeMake(from, all - from), 0, &found)) break;
            const CFIndex next = found.location + found.length;
            if ((found.location > 0 && letter(CFStringGetCharacterAtIndex(now, found.location - 1))) || (next < all && letter(CFStringGetCharacterAtIndex(now, next)))) { found.location = next; continue; }
            if (!changed) changed = CFStringCreateMutableCopy(NULL, 0, string);
            CFStringReplace(changed, found, kPhrases[i].windows);
            found.location += CFStringGetLength(kPhrases[i].windows);
        }
    }
    if (!changed) return text;
    // A text with a number in it carries its singular and plural along.
    const SEL configuration = sel_registerName("_localizedFormatConfiguration"), make = sel_registerName("_initWithFormat:configuration:");
    id result = (id) changed;
    if (class_respondsToSelector(object_getClass(text), configuration)) {
        id numbers = ((id (*)(id, SEL)) objc_msgSend)(text, configuration);
        if (!class_respondsToSelector(object_getClass(text), make)) { CFRelease(changed); return text; }
        result = ((id (*)(id, SEL, id, id)) objc_msgSend)(((id (*)(id, SEL)) objc_msgSend)((id) object_getClass(text), sel_registerName("alloc")), make, (id) changed, numbers);
        CFRelease(changed);
    }
    return ((id (*)(id, SEL)) objc_msgSend)(result, sel_registerName("autorelease"));
}
static id (*sLocalized)(id, SEL, id, id, id);
static id localized(id self, SEL cmd, id key, id value, id table) { return inWindowsWords(sLocalized(self, cmd, key, value, table)); }
static void (*sSetTitle)(id, SEL, id);
static void setTitle(id self, SEL cmd, id title) { sSetTitle(self, cmd, inWindowsWords(title)); }
static id (*sWithTitle)(id, SEL, id, SEL, id);
static id withTitle(id self, SEL cmd, id title, SEL action, id key) { return sWithTitle(self, cmd, inWindowsWords(title), action, key); }
__attribute__((constructor)) static void LBInstallWindowsWords(void) {
    Class bundle = objc_getClass("NSBundle"), item = objc_getClass("NSMenuItem");
    Method m = bundle ? class_getInstanceMethod(bundle, sel_registerName("localizedStringForKey:value:table:")) : NULL;
    if (!m || getenv("LB_MAC_WORDS")) { fprintf(stderr, "LB_WINDOWS_WORDS not installed\n"); return; }
    sLocalized = (__typeof__(sLocalized)) method_setImplementation(m, (IMP) localized);
    Method title = item ? class_getInstanceMethod(item, sel_registerName("setTitle:")) : NULL, make = item ? class_getInstanceMethod(item, sel_registerName("initWithTitle:action:keyEquivalent:")) : NULL;
    if (title) sSetTitle = (__typeof__(sSetTitle)) method_setImplementation(title, (IMP) setTitle);
    if (make) sWithTitle = (__typeof__(sWithTitle)) method_setImplementation(make, (IMP) withTitle);
}
