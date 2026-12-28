// LogicBridge (R563): menu entries that only mean something on a Mac are not shown: hiding the application and all others (Windows minimises windows),
// the menu of system services, and handing a song to AirDrop, Mail, iTunes or Voice Memos. None of these programs and services exists here; the entries
// did nothing. The commands themselves stay. Lines that separated them go with them. LB_MAC_MENUS=1: every entry as the program has it.
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
static id send(id o, const char *s) { return ((id (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s)); }
static BOOL flag(id o, const char *s) { return ((BOOL (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s)); }
static id at(id array, unsigned long i) { return ((id (*)(id, SEL, unsigned long)) objc_msgSend)(array, sel_registerName("objectAtIndex:"), i); }
static id (*sShown)(id, SEL, unsigned long);
static CFMutableSetRef sTitles;      // as the program's own tables have them, in its language
static id sServices;

static void learnTitles(void) {
    static const CFStringRef keys[] = {CFSTR("AirDrop…"), CFSTR("Mail…"), CFSTR("Song to iTunes…"), CFSTR("Song to Voice Memos…")};
    sTitles = CFSetCreateMutable(NULL, 0, &kCFTypeSetCallBacks);
    id bundles = send((id) objc_getClass("NSBundle"), "allFrameworks"), main = send((id) objc_getClass("NSBundle"), "mainBundle");
    unsigned long n = (unsigned long) send(bundles, "count");
    for (unsigned long b = 0; b <= n; b++) {
        id bundle = b < n ? at(bundles, b) : main;
        for (int k = 0; k < 4; k++) {
            id text = ((id (*)(id, SEL, id, id, id)) objc_msgSend)(bundle, sel_registerName("localizedStringForKey:value:table:"), (id) keys[k], (id) keys[k], nil);
            if (text != nil) CFSetAddValue(sTitles, (CFStringRef) text);
        }
    }
    sServices = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "servicesMenu");
}
static BOOL onlyMac(id item) {
    SEL action = ((SEL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("action"));
    if (action != NULL) {
        const char *name = sel_getName(action);
        if (strcmp(name, "hide:") == 0 || strcmp(name, "hideOtherApplications:") == 0 || strcmp(name, "unhideAllApplications:") == 0) return YES;
    }
    id under = send(item, "submenu");
    if (under != nil) return under == sServices;
    id title = send(item, "title");
    return title != nil && CFSetContainsValue(sTitles, (CFStringRef) title);
}
static id shown(id self, SEL cmd, unsigned long flags) {
    id items = sShown(self, cmd, flags);
    if (send(self, "supermenu") == nil) return items;    // the bar itself, and menus of the mouse
    id top = self, above, app = send((id) objc_getClass("NSApplication"), "sharedApplication");
    while ((above = send(top, "supermenu")) != nil) top = above;
    if (top != send(app, "mainMenu")) return items;
    if (sTitles == NULL) learnTitles();
    unsigned long n = (unsigned long) send(items, "count");
    BOOL left = NO;
    for (unsigned long i = 0; i < n && !left; i++) left = onlyMac(at(items, i));
    if (!left) return items;
    id kept = send((id) objc_getClass("NSMutableArray"), "array"), line = nil;
    for (unsigned long i = 0; i < n; i++) {
        id item = at(items, i);
        if (flag(item, "isSeparatorItem")) { line = item; continue; }
        if (onlyMac(item)) continue;
        if (line != nil && (unsigned long) send(kept, "count") > 0) ((void (*)(id, SEL, id)) objc_msgSend)(kept, sel_registerName("addObject:"), line);
        line = nil;
        ((void (*)(id, SEL, id)) objc_msgSend)(kept, sel_registerName("addObject:"), item);
    }
    return kept;
}
__attribute__((constructor)) static void LBInstallWindowsMenu(void) {
    Class menu = objc_getClass("NSMenu");
    Method m = menu ? class_getInstanceMethod(menu, sel_registerName("_shownItemsWithModifierFlags:")) : NULL;
    if (!m || getenv("LB_MAC_MENUS")) { fprintf(stderr, "LB_WINDOWS_MENU not installed\n"); return; }
    sShown = (__typeof__(sShown)) method_setImplementation(m, (IMP) shown);
}
