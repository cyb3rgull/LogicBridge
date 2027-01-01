// LogicBridge test aid (LB_TEST_WHEEL=<file>, never set in normal use): turns of the mouse wheel for automated runs. The
// control queue of the background runs has clicks, drags and keys only. The file is looked for every 100 ms and taken away when
// read; it holds "<part of the window title, or *> <x> <y> <lines> <count> <ms between>": x, y in pixels of a 125 % screen
// from the top left of the window. Or it holds "menu <title of an item of the main menu>": the item is chosen; "open <path>": the document is opened;
// "tree": the views of every window are printed (dump_tree.m). The events are made like the host's (CGSWin32 _postScroll:) and stay in this process.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mach/mach_time.h>

extern CGEventRef CGEventCreateScrollWheelEvent2(CGEventSourceRef, CGScrollEventUnit, uint32_t, int32_t, int32_t, int32_t);
static void (*sPost)(CGEventRef);
static const char *sFile;
static struct { char title[64]; double x, y, lines; int left, ms; CFAbsoluteTime next; } sJob;

static id send(id o, const char *s) { return ((id (*)(id, SEL)) objc_msgSend)(o, sel_registerName(s)); }
static int choose(id menu, const char *title) {
    id owner = send(menu, "delegate"); // (as when it opens: the delegate fills it first)
    if (owner && ((BOOL (*)(id, SEL, SEL)) objc_msgSend)(owner, sel_registerName("respondsToSelector:"), sel_registerName("menuNeedsUpdate:"))) ((void (*)(id, SEL, id)) objc_msgSend)(owner, sel_registerName("menuNeedsUpdate:"), menu);
    ((void (*)(id, SEL)) objc_msgSend)(menu, sel_registerName("update"));
    id items = send(menu, "itemArray");
    for (unsigned long i = 0, n = (unsigned long) send(items, "count"); i < n; i++) {
        id item = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(items, sel_registerName("objectAtIndex:"), i), below = send(item, "submenu");
        const char *t = (const char *) send(send(item, "title"), "UTF8String");
        if (below != nil) { int got = choose(below, title); if (got) return got; }
        else if (t != NULL && strncmp(t, title, strlen(title)) == 0) {
            SEL a = ((SEL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("action")); BOOL on = ((BOOL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("isEnabled"));
            fprintf(stderr, "LB_WHEEL menu \"%s\" action %s enabled %d\n", t, a ? sel_getName(a) : "-", on);
            id bar = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "mainMenu"), name = ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "NSMenuDidEndTrackingNotification");
            ((void (*)(id, SEL, id, id)) objc_msgSend)(send((id) objc_getClass("NSNotificationCenter"), "defaultCenter"), sel_registerName("postNotificationName:object:"), name, bar);
            if (on) ((void (*)(id, SEL, long)) objc_msgSend)(menu, sel_registerName("performActionForItemAtIndex:"), (long) i);
            return 2;
        }
    }
    return 0;
}
// "size <w1> <h1> <w2> <h2> <steps>": the frame of the main window goes from one size (points) to the other in steps of 1/60 s and back, as when its edge is dragged.
static struct { double a[4]; int steps, at, real; CFAbsoluteTime began; } sSize;
static void sizeStep(void) {
    if (sSize.steps == 0) return;
    int at = (int) ((CFAbsoluteTimeGetCurrent() - sSize.began) * 60);
    if (at == sSize.at) return;
    sSize.at = at;
    double part = at >= 2 * sSize.steps ? 0 : at > sSize.steps ? 2 - (double) at / sSize.steps : (double) at / sSize.steps;
    id window = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "mainWindow");
    id parent = send(window, "sheetParent"); if (parent != nil) window = parent; // (behind a sheet, the window it belongs to)
    CGRect frame = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(window, sel_registerName("frame"));
    double top = frame.origin.y + frame.size.height;
    frame.size.width = sSize.a[0] + part * (sSize.a[2] - sSize.a[0]); frame.size.height = sSize.a[1] + part * (sSize.a[3] - sSize.a[1]); frame.origin.y = top - frame.size.height;
    if (sSize.real) ((void (*)(id, SEL, CGRect)) objc_msgSend)(send(window, "platformWindow"), sel_registerName("setFrame:"), frame); // (the window hears of it from Windows, as when a hand drags it)
    else ((void (*)(id, SEL, CGRect, BOOL)) objc_msgSend)(window, sel_registerName("setFrame:display:"), frame, NO);
    if (at >= 2 * sSize.steps) { sSize.steps = 0; fprintf(stderr, "LB_WHEEL size done after %d ms\n", (int) ((CFAbsoluteTimeGetCurrent() - sSize.began) * 1000)); }
}
// "dbl <x> <y> [clicks]": clicks at a place of the main window (pixels at 125 %, from its top left), 60 ms down, 90 ms between.
static struct { double x, y; int left, down, count, right; CFAbsoluteTime next; } sDouble;
static void clickStep(void) {
    if (sDouble.left == 0 || CFAbsoluteTimeGetCurrent() < sDouble.next) return;
    id window = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "mainWindow");
    CGRect frame = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(window, sel_registerName("frame"));
    CGRect all = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(((id (*)(id, SEL, unsigned long)) objc_msgSend)(send((id) objc_getClass("NSScreen"), "screens"), sel_registerName("objectAtIndex:"), 0), sel_registerName("frame"));
    CGPoint at = CGPointMake(frame.origin.x + sDouble.x / 1.25, all.size.height - (frame.origin.y + frame.size.height) + sDouble.y / 1.25);
    if (!sDouble.down) sDouble.count++;
    CGEventRef e = CGEventCreateMouseEvent(NULL, sDouble.right ? (sDouble.down ? kCGEventRightMouseUp : kCGEventRightMouseDown) : sDouble.down ? kCGEventLeftMouseUp : kCGEventLeftMouseDown, at, sDouble.right ? kCGMouseButtonRight : kCGMouseButtonLeft);
    long number = (long) send(window, "windowNumber");
    CGEventSetIntegerValueField(e, kCGMouseEventClickState, sDouble.count);
    CGEventSetIntegerValueField(e, kCGMouseEventWindowUnderMousePointer, number);
    CGEventSetIntegerValueField(e, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, number);
    CGEventSetTimestamp(e, mach_absolute_time());
    sPost(e);
    fprintf(stderr, "LB_WHEEL %s click %d at %.0f,%.0f\n", sDouble.down ? "up" : "down", sDouble.count, at.x, at.y);
    sDouble.next = CFAbsoluteTimeGetCurrent() + (sDouble.down ? 0.09 : 0.06);
    if (sDouble.down) sDouble.left--;
    sDouble.down = !sDouble.down;
}
// "pick <title>|<title>|…": the next contextual menu is not shown; the item with the first title is taken in it, in its submenu the one with the second title, and so
// on, the first one where no title is given. "pick ?": the menu's titles are printed and nothing is chosen.
static char sPick[256];
static id (*sTrack)(id, id);
static const char *titleOf(id item) { const char *t = (const char *) send(send(item, "title"), "UTF8String"); return t ? t : ""; }
static void titles(id menu, int depth) {
    send(menu, "_updateWithoutSubmenus");
    id items = send(menu, "itemArray");
    for (unsigned long i = 0, n = (unsigned long) send(items, "count"); i < n; i++) {
        id item = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(items, sel_registerName("objectAtIndex:"), i), below = send(item, "submenu");
        if (below) { SEL act = (SEL) send(item, "action"); id what = send(item, "representedObject");
            fprintf(stderr, "LB_PICK %*s%s  [submenu, action %s, target %s, object %s]\n", depth * 2, "", titleOf(item), act ? sel_getName(act) : "-", object_getClassName(send(item, "target")), what ? (const char *) send(send(what, "description"), "UTF8String") : "-"); }
        else fprintf(stderr, "LB_PICK %*s%s%s\n", depth * 2, "", titleOf(item), ((BOOL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("isEnabled")) ? "" : "\tgrey");
        if (below && depth < 3) titles(below, depth + 1);
    }
}
static id LBTrackPicked(id menu, id window) {
    if (sPick[0] == 0) return sTrack(menu, window);
    char want[256], *rest = want;
    strlcpy(want, sPick, sizeof want);
    sPick[0] = 0;
    if (want[0] == '?') { titles(menu, 0); return nil; }
    id item = nil;
    for (int level = 0; menu != nil && level < 8; level++) {
        const char *title = strsep(&rest, "|");
        if (title && strcmp(title, ".") == 0) break; // "A|B|.": B itself is taken, though it has a submenu
        send(menu, "_updateWithoutSubmenus");
        id items = send(menu, "itemArray");
        item = nil;
        for (unsigned long i = 0, n = (unsigned long) send(items, "count"); i < n && item == nil; i++) {
            id one = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(items, sel_registerName("objectAtIndex:"), i);
            if (titleOf(one)[0] != 0 && !((BOOL (*)(id, SEL)) objc_msgSend)(one, sel_registerName("isSeparatorItem")) && (title == NULL || strcmp(titleOf(one), title) == 0)) item = one;
        }
        fprintf(stderr, "LB_PICK > %s\n", item ? titleOf(item) : "(none)");
        menu = item ? send(item, "submenu") : nil;
    }
    return item;
}
// "scan": what the text functions of Foundation make of some texts
static id str(const char *t) { return ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), t); }
static void lineOf(void *block, id line, BOOL *stop) { fprintf(stderr, "LB_SCAN line \"%s\"\n", line ? (const char *) send(line, "UTF8String") : "(nil)"); }
static void plurals(void) { // texts with a number, one and several of it (from the program's .stringsdict tables)
    static const char *const key[] = {"%d Region(s) and %d File(s) selected#Dict", "%d Region(s)#Dict", "%ld Note(s) (%@)#Dict", "You are deleting %ld audio file(s) from the project.\nBe aware that other projects may also use these files. After the project is closed, the deleted audio files will be moved to the Trash.#Dict", "Found Take Folder “%@” with %ld problem(s). Delete it?#Dict", "%d key command(s) where a System Settings shortcut takes precedence#Dict", "Empty Trash", NULL};
    id all = send((id) objc_getClass("NSBundle"), "allFrameworks"), string = (id) objc_getClass("NSString");
    for (unsigned long i = 0, n = (unsigned long) send(all, "count"); i < n; i++) {
        id bundle = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(all, sel_registerName("objectAtIndex:"), i);
        const char *path = (const char *) send(send(bundle, "bundlePath"), "UTF8String");
        if (!path || !strstr(path, "/Logic.framework")) continue;
        for (int k = 0; key[k]; k++) for (long number = 1; number <= 2; number++) {
            id format = ((id (*)(id, SEL, id, id, id)) objc_msgSend)(bundle, sel_registerName("localizedStringForKey:value:table:"), str(key[k]), nil, nil);
            id text = strstr(key[k], "“%@”") ? ((id (*)(id, SEL, id, ...)) objc_msgSend)(string, sel_registerName("localizedStringWithFormat:"), format, str("A"), number)
                    : ((id (*)(id, SEL, id, ...)) objc_msgSend)(string, sel_registerName(k == 1 ? "stringWithFormat:" : "localizedStringWithFormat:"), format, number, k == 2 ? (long) str("C3") : 3 - number);
            fprintf(stderr, "LB_SCAN %s \"%s\" = \"%s\"\n", object_getClassName(format), (const char *) send(format, "UTF8String"), (const char *) send(text, "UTF8String"));
        }
    }
}
static void scan(void) {
    plurals();
    static const char *const number[] = {"1", "0", "10e3", "0.0", "47e-9", "2.5e3", ";0", "Uin", "-3.5", "1.5E-3", ".5", "7 8", "  12", "1e", NULL};
    for (int i = 0; number[i]; i++) {
        double d = -99; int n = -99;
        id s = ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("NSScanner"), sel_registerName("scannerWithString:"), str(number[i]));
        BOOL ok = ((BOOL (*)(id, SEL, double *)) objc_msgSend)(s, sel_registerName("scanDouble:"), &d);
        unsigned long at = (unsigned long) send(s, "scanLocation");
        s = ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("NSScanner"), sel_registerName("scannerWithString:"), str(number[i]));
        BOOL ok2 = ((BOOL (*)(id, SEL, int *)) objc_msgSend)(s, sel_registerName("scanInt:"), &n);
        fprintf(stderr, "LB_SCAN \"%s\" double %d %.12g at %lu, int %d %d\n", number[i], ok, d, at, ok2, n);
    }
    id text = str("  Uin \t1 \t;0  \n   P2 3 ;1\n\nlast ");
    struct { void *isa; int flags, reserved; void (*invoke)(void *, id, BOOL *); void *descriptor; } block = {dlsym(RTLD_DEFAULT, "_NSConcreteStackBlock"), 0, 0, lineOf, (unsigned long[2]){0, 32}};
    ((void (*)(id, SEL, void *)) objc_msgSend)(text, sel_registerName("enumerateLinesUsingBlock:"), &block);
    id parts = ((id (*)(id, SEL, id)) objc_msgSend)(text, sel_registerName("componentsSeparatedByCharactersInSet:"), send((id) objc_getClass("NSCharacterSet"), "whitespaceCharacterSet"));
    fprintf(stderr, "LB_SCAN %lu parts: %s\n", (unsigned long) send(parts, "count"), (const char *) send(send(parts, "description"), "UTF8String"));
}
static char sMenu[512];
static void chooseNow(CFRunLoopTimerRef timer, void *info) {
    // The application hears that its menu bar is in use, as with the mouse: Logic brings its items up to date only then.
    id bar = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "mainMenu"), center = send((id) objc_getClass("NSNotificationCenter"), "defaultCenter");
    id (*str)(id, SEL, const char *) = (id (*)(id, SEL, const char *)) objc_msgSend; void (*post)(id, SEL, id, id) = (void (*)(id, SEL, id, id)) objc_msgSend;
    post(center, sel_registerName("postNotificationName:object:"), str((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "NSMenuDidBeginTrackingNotification"), bar);
    int found = choose(bar, sMenu);
    if (!found) fprintf(stderr, "LB_WHEEL no such item: %s\n", sMenu);
    if (found != 2) post(center, sel_registerName("postNotificationName:object:"), str((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), "NSMenuDidEndTrackingNotification"), bar);
}
// "press <title>": the button with this title (the key window first); "text <text>": typed into the field that has the keyboard, in place of its text.
static id buttonIn(id view, const char *title) {
    if (((BOOL (*)(id, SEL, Class)) objc_msgSend)(view, sel_registerName("isKindOfClass:"), objc_getClass("NSButton")) && !((BOOL (*)(id, SEL)) objc_msgSend)(view, sel_registerName("isHidden"))) {
        const char *t = (const char *) send(send(view, "title"), "UTF8String");
        if (t && strcmp(t, title) == 0) return view;
    }
    id views = send(view, "subviews"), found = nil;
    for (unsigned long i = 0, n = (unsigned long) send(views, "count"); i < n && found == nil; i++) found = buttonIn(((id (*)(id, SEL, unsigned long)) objc_msgSend)(views, sel_registerName("objectAtIndex:"), i), title);
    return found;
}
static char sPress[256];
static void pressNow(CFRunLoopTimerRef timer, void *info) {
    id app = send((id) objc_getClass("NSApplication"), "sharedApplication"), key = send(app, "keyWindow"), found = key ? buttonIn(send(key, "contentView"), sPress) : nil, windows = send(app, "windows");
    for (unsigned long i = 0, n = (unsigned long) send(windows, "count"); i < n && found == nil; i++) {
        id w = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(windows, sel_registerName("objectAtIndex:"), i);
        if (((BOOL (*)(id, SEL)) objc_msgSend)(w, sel_registerName("isVisible"))) found = buttonIn(send(w, "contentView"), sPress);
    }
    fprintf(stderr, "LB_WHEEL press \"%s\" %s in %s\n", sPress, found ? "found" : "missing", found ? object_getClassName(send(found, "window")) : "-");
    if (found) ((void (*)(id, SEL, id)) objc_msgSend)(found, sel_registerName("performClick:"), nil);
}
static void printMenu(id menu, int depth) { // "menus": all of the main menu
    id seen = menu ? ((id (*)(id, SEL, unsigned long)) objc_msgSend)(menu, sel_registerName("_shownItemsWithModifierFlags:"), 0) : nil;
    for (unsigned long i = 0, n = seen ? (unsigned long) send(seen, "count") : 0; i < n; i++) {
        id item = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(seen, sel_registerName("objectAtIndex:"), i); const char *t = (const char *) send(send(item, "title"), "UTF8String");
        SEL does = ((SEL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("action")); id to = send(item, "target");
        fprintf(stderr, "LB_MENU %*s%s\t[%s %s] tag %ld%s%s\n", depth * 2, "", t ? t : "-", to ? object_getClassName(to) : "", does ? sel_getName(does) : "", (long) send(item, "tag"), ((BOOL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("isHidden")) ? " hidden" : "", ((BOOL (*)(id, SEL)) objc_msgSend)(item, sel_registerName("isEnabled")) ? "" : " grey"); if (depth < 3) printMenu(send(item, "submenu"), depth + 1);
    }
}
static unsigned long sFlags;
static void turn(CFRunLoopTimerRef timer, void *info) {
    sizeStep(); clickStep();
    FILE *f = fopen(sFile, "r");
    if (f != NULL) {
        char line[512] = "";
        if (fgets(line, sizeof line, f) && strncmp(line, "menu ", 5) == 0) {
            line[strcspn(line, "\r\n")] = 0; fclose(f); unlink(sFile);
            id app = send((id) objc_getClass("NSApplication"), "sharedApplication"), key = send(app, "keyWindow"), main = send(app, "mainWindow");
            fprintf(stderr, "LB_WHEEL key window %p %s visible %d, main window %p %s\n", key, key ? object_getClassName(key) : "-", key ? ((BOOL (*)(id, SEL)) objc_msgSend)(key, sel_registerName("isVisible")) : 0, main, main ? object_getClassName(main) : "-");
            strlcpy(sMenu, line + 5, sizeof sMenu);   // (on its own timer: a panel's loop runs within the action, and this one goes on)
            CFRunLoopAddTimer(CFRunLoopGetMain(), CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent(), 0, 0, 0, chooseNow, NULL), kCFRunLoopCommonModes);
            return;
        }
        if (strncmp(line, "menus", 5) == 0) { fclose(f); unlink(sFile); printMenu(send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "mainMenu"), 0); return; }
        if (strncmp(line, "go ", 3) == 0) { // "go <path>": the sheet for a path of the file panel that has the keyboard (then "press Go")
            line[strcspn(line, "\r\n")] = 0; fclose(f); unlink(sFile); id key = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "keyWindow");
            id nav = ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("_NSSavePanelNavigation"), sel_registerName("navigationForPanel:"), key);
            fprintf(stderr, "LB_WHEEL go in %s\n", nav ? object_getClassName(key) : "-");
            if (nav) ((void (*)(id, SEL, id)) objc_msgSend)(nav, sel_registerName("showGoToFolderWithText:"), ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), line + 3));
            return;
        }
        if (strncmp(line, "press ", 6) == 0) {
            line[strcspn(line, "\r\n")] = 0; fclose(f); unlink(sFile); strlcpy(sPress, line + 6, sizeof sPress);
            CFRunLoopAddTimer(CFRunLoopGetMain(), CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent(), 0, 0, 0, pressNow, NULL), kCFRunLoopCommonModes);
            return;
        }
        if (strncmp(line, "text ", 5) == 0) {
            line[strcspn(line, "\r\n")] = 0; fclose(f); unlink(sFile);
            id key = send(send((id) objc_getClass("NSApplication"), "sharedApplication"), "keyWindow"), who = send(key, "firstResponder");
            BOOL takes = who && ((BOOL (*)(id, SEL, SEL)) objc_msgSend)(who, sel_registerName("respondsToSelector:"), sel_registerName("insertText:"));
            fprintf(stderr, "LB_WHEEL text into %s of %s: %s\n", who ? object_getClassName(who) : "-", key ? object_getClassName(key) : "-", takes ? "yes" : "no");
            if (takes) { ((void (*)(id, SEL, id)) objc_msgSend)(who, sel_registerName("selectAll:"), nil);
                ((void (*)(id, SEL, id)) objc_msgSend)(who, sel_registerName("insertText:"), ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), line + 5)); }
            return;
        }
        if (strncmp(line, "size ", 5) == 0 || strncmp(line, "edge ", 5) == 0) {
            sSize.real = line[0] == 'e'; sscanf(line + 5, "%lf %lf %lf %lf %d", &sSize.a[0], &sSize.a[1], &sSize.a[2], &sSize.a[3], &sSize.steps); fclose(f); unlink(sFile);
            sSize.began = CFAbsoluteTimeGetCurrent(); sSize.at = -1; fprintf(stderr, "LB_WHEEL size\n"); return;
        }
        if (strncmp(line, "dbl ", 4) == 0 || strncmp(line, "rgt ", 4) == 0) { // "rgt x y": one click with the other button
            sDouble.right = line[0] == 'r'; sDouble.left = sDouble.right ? 1 : 2; sscanf(line + 4, "%lf %lf %d", &sDouble.x, &sDouble.y, &sDouble.left); fclose(f); unlink(sFile); sDouble.count = 0; sDouble.down = 0; sDouble.next = 0; return;
        }
        if (strncmp(line, "scan", 4) == 0) { scan(); fclose(f); unlink(sFile); return; }
        if (strncmp(line, "pick ", 5) == 0) {
            line[strcspn(line, "\r\n")] = 0; strlcpy(sPick, line + 5, sizeof sPick); fclose(f); unlink(sFile);
            id (**track)(id, id) = (id (**)(id, id)) dlsym(RTLD_DEFAULT, "LBNativeTrackContextMenu");
            if (track && *track != LBTrackPicked) { sTrack = *track; *track = LBTrackPicked; }
            fprintf(stderr, "LB_PICK %s\n", track ? "ready" : "no menus"); return;
        }
        if (strncmp(line, "tree", 4) == 0) { __attribute__((visibility("hidden"))) extern void LBDumpTreeAgain(void), LBDumpTreeIfDue(void); fclose(f); unlink(sFile); LBDumpTreeAgain(); LBDumpTreeIfDue(); return; }
        if (strncmp(line, "panel", 5) == 0) { // an open panel for several files and folders, and what it answers
            fclose(f); unlink(sFile);
            id panel = send((id) objc_getClass("NSOpenPanel"), "openPanel");
            ((void (*)(id, SEL, signed char)) objc_msgSend)(panel, sel_registerName("setAllowsMultipleSelection:"), 1);
            long answer = (long) send(panel, "runModal"); id urls = send(panel, "URLs");
            fprintf(stderr, "LB_WHEEL panel answered %ld with %lu: %s\n", answer, (unsigned long) send(urls, "count"), (const char *) send(send(urls, "description"), "UTF8String"));
            return;
        }
        if (strncmp(line, "open ", 5) == 0) {
            line[strcspn(line, "\r\n")] = 0; fclose(f); unlink(sFile);
            id path = ((id (*)(id, SEL, const char *)) objc_msgSend)((id) objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), line + 5);
            id url = ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("NSURL"), sel_registerName("fileURLWithPath:"), path), app = send((id) objc_getClass("NSApplication"), "sharedApplication"), files = ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("NSArray"), sel_registerName("arrayWithObject:"), url);
            fprintf(stderr, "LB_WHEEL open %s\n", line + 5);
            id delegate = send(app, "delegate"); SEL many = sel_registerName("application:openFiles:"), one = sel_registerName("application:openFile:");
            if (((BOOL (*)(id, SEL, SEL)) objc_msgSend)(delegate, sel_registerName("respondsToSelector:"), sel_registerName("application:openURLs:"))) ((void (*)(id, SEL, id, id)) objc_msgSend)(delegate, sel_registerName("application:openURLs:"), app, files);
            else if (((BOOL (*)(id, SEL, SEL)) objc_msgSend)(delegate, sel_registerName("respondsToSelector:"), many)) ((void (*)(id, SEL, id, id)) objc_msgSend)(delegate, many, app, ((id (*)(id, SEL, id)) objc_msgSend)((id) objc_getClass("NSArray"), sel_registerName("arrayWithObject:"), path));
            else ((void (*)(id, SEL, id, id)) objc_msgSend)(delegate, one, app, path);
            return;
        }
        rewind(f);
        int got = fscanf(f, "%63s %lf %lf %lf %d %d", sJob.title, &sJob.x, &sJob.y, &sJob.lines, &sJob.left, &sJob.ms);
        if (fscanf(f, " %lx", &sFlags) != 1) sFlags = 0; // (modifiers, hexadecimal, may be left out)
        fclose(f); unlink(sFile);
        if (got != 6) sJob.left = 0;
        fprintf(stderr, "LB_WHEEL start %s %.0f,%.0f lines %.2f count %d every %d ms\n", sJob.title, sJob.x, sJob.y, sJob.lines, sJob.left, sJob.ms);
        sJob.next = CFAbsoluteTimeGetCurrent();
    }
    // As a wheel would: what is due by the clock comes, also after a stall.
    for (int k = 0; sJob.left > 0 && CFAbsoluteTimeGetCurrent() >= sJob.next && k < 64; k++) {
        sJob.next += sJob.ms / 1000.0; sJob.left--;
        id windows = send((id) objc_getClass("NSApplication"), "sharedApplication"), found = nil;
        if (sJob.title[0] == '^') found = send(windows, "keyWindow"); // ("^": the window with the keyboard, also a sheet)
        windows = send(windows, sJob.title[0] == '*' ? "orderedWindows" : "windows"); // (panels are not among the ordered ones)
        for (unsigned long i = 0, n = (unsigned long) send(windows, "count"); i < n && found == nil; i++) {
            id w = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(windows, sel_registerName("objectAtIndex:"), i);
            const char *title = (const char *) send(send(w, "title"), "UTF8String");
            if (sJob.title[0] == '*' || (title != NULL && strstr(title, sJob.title) != NULL)) found = w;
        }
        if (found == nil) { fprintf(stderr, "LB_WHEEL no window\n"); sJob.left = 0; return; }
        CGRect frame = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(found, sel_registerName("frame"));
        id screen = ((id (*)(id, SEL, unsigned long)) objc_msgSend)(send((id) objc_getClass("NSScreen"), "screens"), sel_registerName("objectAtIndex:"), 0);
        CGRect all = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(screen, sel_registerName("frame"));
        CGEventRef e = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitLine, 2, (int32_t) sJob.lines, 0, 0);
        if (e == NULL) return;
        CGEventSetDoubleValueField(e, kCGScrollWheelEventFixedPtDeltaAxis1, sJob.lines);
        CGEventSetLocation(e, CGPointMake(frame.origin.x + sJob.x / 1.25, all.size.height - (frame.origin.y + frame.size.height) + sJob.y / 1.25));
        long number = (long) send(found, "windowNumber");
        static id last;
        if (found != last) { last = found; const char *t = (const char *) send(send(found, "title"), "UTF8String");
            fprintf(stderr, "LB_WHEEL to %p %s \"%s\" number %ld frame %.0f,%.0f %.0fx%.0f\n", found, object_getClassName(found), t ? t : "", number, frame.origin.x, frame.origin.y, frame.size.width, frame.size.height); }
        CGEventSetIntegerValueField(e, kCGMouseEventWindowUnderMousePointer, number);
        CGEventSetIntegerValueField(e, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, number);
        if (sFlags) CGEventSetFlags(e, sFlags);
        CGEventSetTimestamp(e, mach_absolute_time());
        __attribute__((visibility("hidden"))) extern void LBWheelTurnedOver(long); // (what the host says with a real one)
        LBWheelTurnedOver(number);
        sPost(e);
        if (sJob.left == 0) fprintf(stderr, "LB_WHEEL done\n");
    }
}
__attribute__((constructor)) static void LBInstallWheelTest(void) {
    if ((sFile = getenv("LB_TEST_WHEEL")) == NULL) return;
    if ((sPost = dlsym(RTLD_DEFAULT, "_CGSEventStreamPost")) == NULL && (sPost = dlsym(RTLD_DEFAULT, "CGSEventStreamPost")) == NULL) { fprintf(stderr, "LB_WHEEL no post function\n"); return; }
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 5, 0.008, 0, 0, turn, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, CFSTR("NSModalPanelRunLoopMode"));
}
