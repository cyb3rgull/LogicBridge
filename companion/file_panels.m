// LogicBridge: NSSavePanel and NSOpenPanel are shown.
//
// AppKit first offers a panel to the desktop's file chooser (a portal of Linux desktops). The stand-in for it in liblbuicompat answered -1, which
// is a yes with nothing chosen: -runModal came back at once, and File > Open, Save As, Bounce and every Export did nothing at all.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/attr.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
static signed char LBPortalRunModal(void *panel, long *response); // (the dialog of Windows, at the end of the file)
static signed char LBPortalBegin(void *panel, void *window, void *handler);

__attribute__((visibility("hidden"))) unsigned LBRebind(const char *suffix, void *from, void *to) {
    unsigned done = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        size_t n = name ? strlen(name) : 0, s = strlen(suffix);
        if (n < s || strcmp(name + n - s, suffix) != 0) continue;
        const struct mach_header_64 *h = (const struct mach_header_64 *) _dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct load_command *c = (const struct load_command *) (h + 1);
        for (uint32_t k = 0; k < h->ncmds; k++, c = (const struct load_command *) ((const char *) c + c->cmdsize)) {
            if (c->cmd != LC_SEGMENT_64) continue;
            const struct segment_command_64 *g = (const struct segment_command_64 *) c;
            const struct section_64 *t = (const struct section_64 *) (g + 1);
            for (uint32_t j = 0; j < g->nsects; j++, t++) {
                uint32_t type = t->flags & SECTION_TYPE;
                if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
                void **p = (void **) (uintptr_t) (t->addr + (uint64_t) slide);
                for (uint64_t q = 0; q < t->size / 8; q++) {
                    if (p[q] != from) continue;
                    uintptr_t page = (uintptr_t) getpagesize(), at = (uintptr_t) (p + q) & ~(page - 1);
                    if (mprotect((void *) at, page, PROT_READ | PROT_WRITE) != 0) continue;
                    p[q] = to; done++;
                }
            }
        }
    }
    return done;
}
__attribute__((constructor)) static void LBInstallFilePanels(void) {
    void *portal = dlsym(RTLD_DEFAULT, "DarlingPortalRunModal"), *begin = dlsym(RTLD_DEFAULT, "DarlingPortalBegin");
    if (portal && LBRebind("/AppKit", portal, (void *) LBPortalRunModal) == 0) fprintf(stderr, "LB_FILE_PANELS no caller of the portal\n");
    if (begin && LBRebind("/AppKit", begin, (void *) LBPortalBegin) == 0) fprintf(stderr, "LB_FILE_PANELS no caller of the portal's sheets\n");
}

// ---- What the panels look like, where they lead, and what they ask.
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define C(name) ((id) objc_getClass(name))
#define STR(s) ((id) CFSTR(s))
typedef struct { double x, y, w, h; } Rect4;
static id ivar(id o, const char *name) { void *v = NULL; object_getInstanceVariable(o, name, &v); return (id) v; }
static Rect4 frameOf(id view) {
    // (a structure of four doubles comes back in memory)
    return ((Rect4 (*)(id, SEL)) objc_msgSend_stret)(view, S("frame"));
}
static signed char isDark(id view) {
    id a = MSG(id)(view, S("effectiveAppearance"));
    id names = MSG(id, id, id, id)(C("NSArray"), S("arrayWithObjects:"), STR("NSAppearanceNameAqua"), STR("NSAppearanceNameDarkAqua"), nil);
    id best = a ? MSG(id, id)(a, S("bestMatchFromAppearancesWithNames:"), names) : nil;
    return best != nil && MSG(signed char, id)(best, S("isEqualToString:"), STR("NSAppearanceNameDarkAqua"));
}
static id gray(double white) { return MSG(id, double, double)(C("NSColor"), S("colorWithCalibratedWhite:alpha:"), white, 1.0); }
static signed char isFolder(id path) {
    signed char dir = 0;
    return MSG(signed char, id, signed char *)(MSG(id)(C("NSFileManager"), S("defaultManager")), S("fileExistsAtPath:isDirectory:"), path, &dir) && dir;
}
static id place(id title, id path) {
    return MSG(id, id, id, id, id, id)(C("NSDictionary"), S("dictionaryWithObjectsAndKeys:"), title, STR("title"), path, STR("path"), nil);
}
// The folders and drives of Windows first (the host names them: LB_WINDOWS_PLACES=title|guest path|title|guest path…), then the program's own.
static id LBFavoritePlaces(id self, SEL cmd) {
    id list = MSG(id)(C("NSMutableArray"), S("array"));
    const char *text = getenv("LB_WINDOWS_PLACES");
    id parts = text ? MSG(id, id)(MSG(id, const char *)(C("NSString"), S("stringWithUTF8String:"), text), S("componentsSeparatedByString:"), STR("|")) : nil;
    for (long i = 0, n = parts ? MSG(long)(parts, S("count")) : 0; i + 1 < n; i += 2) {
        id path = MSG(id, long)(parts, S("objectAtIndex:"), i + 1);
        // (a drive is not looked at: one on a network that cannot be reached would hold up the panel)
        if (MSG(long)(path, S("length")) <= 10 || isFolder(path)) MSG(void, id)(list, S("addObject:"), place(MSG(id, long)(parts, S("objectAtIndex:"), i), path));
    }
    id home = (id) ((id (*)(void)) dlsym(RTLD_DEFAULT, "NSHomeDirectory"))();
    id projects = MSG(id, id)(home, S("stringByAppendingPathComponent:"), STR("Music/Logic"));
    if (isFolder(projects)) MSG(void, id)(list, S("addObject:"), place(STR("Logic"), projects));
    MSG(void, id)(list, S("addObject:"), place(STR("Mac Home"), home));
    MSG(void, id)(list, S("addObject:"), place(STR("/"), STR("/")));
    return list;
}
static void sidebarColors(id nav) {
    id sidebar = ivar(nav, "_sidebar"), scroll = ivar(nav, "_sidebarScroll");
    id color = gray(isDark(ivar(nav, "_panel")) ? 0.145 : 0.92);
    MSG(void, id)(sidebar, S("setBackgroundColor:"), color); MSG(void, id)(scroll, S("setBackgroundColor:"), color);
}
// A push button of the standard height is 32 points, 20 of them drawn. The panel's are 28: too low for their titles.
static void tallButton(id button) {
    if (button == nil) return;
    Rect4 f = frameOf(button);
    if (f.h != 28) return;
    f.y -= 2; f.h = 32;
    MSG(void, Rect4)(button, S("setFrame:"), f);
}
static id spelled(id name) { return name ? MSG(id)(name, S("precomposedStringWithCanonicalMapping")) : nil; }
// Go to Folder with the path of a file shows its folder and selects it: also where the name is spelled with its accents apart.
static void (*sConfirmed)(id, SEL, id);
static void LBConfirmed(id self, SEL cmd, id sender) {
    id typed = MSG(id)(MSG(id)(MSG(id)(ivar(self, "_goToField"), S("stringValue")), S("retain")), S("autorelease"));
    sConfirmed(self, cmd, sender);
    if (ivar(self, "_goToSheet") != nil && MSG(signed char)(ivar(self, "_goToSheet"), S("isVisible"))) return; // (not found)
    id list = ivar(self, "_list"), wanted = spelled(MSG(id)(typed, S("lastPathComponent")));
    if (MSG(long)(list, S("selectedRow")) >= 0) return;
    for (long i = 0, n = MSG(long)(list, S("numberOfRows")); i < n; i++) {
        id url = MSG(id, long)(list, S("itemAtRow:"), i);
        if (!MSG(signed char, id)(spelled(MSG(id)(url, S("lastPathComponent"))), S("isEqualToString:"), wanted)) continue;
        if (MSG(signed char, id, id)(self, S("outlineView:shouldSelectItem:"), list, url)) {
            MSG(void, id, signed char)(list, S("selectRowIndexes:byExtendingSelection:"), MSG(id, unsigned long)(C("NSIndexSet"), S("indexSetWithIndex:"), (unsigned long) i), 0);
            MSG(void, long)(list, S("scrollRowToVisible:"), i);
        }
        break;
    }
}
static const char kNewFolder;
static void (*sInstallLayout)(id, SEL);
static void LBInstallLayout(id self, SEL cmd) {
    sInstallLayout(self, cmd);
    id content = ivar(self, "_content"), list = ivar(self, "_list");
    id views = MSG(id)(content, S("subviews")), font = MSG(id, double)(C("NSFont"), S("systemFontOfSize:"), 13.0);
    for (long i = 0, n = MSG(long)(views, S("count")); i < n; i++) {
        id v = MSG(id, long)(views, S("objectAtIndex:"), i);
        if (!MSG(signed char, id)(v, S("isKindOfClass:"), C("NSButton"))) continue;
        tallButton(v);
        MSG(void, id)(v, S("setFont:"), font); // (the nib names a font of its own for the two buttons and the list)
    }
    // Both columns are drawn by the same kind of cell: the kind stood higher than the name beside it.
    id name = MSG(id, id)(list, S("tableColumnWithIdentifier:"), STR("name")), kind = MSG(id, id)(list, S("tableColumnWithIdentifier:"), STR("kind"));
    if (name && kind) {
        MSG(void, id)(MSG(id)(name, S("dataCell")), S("setFont:"), font);
        id cell = MSG(id)(MSG(id)(MSG(id)(name, S("dataCell")), S("copy")), S("autorelease"));
        MSG(void, id)(cell, S("setIcon:"), nil);
        MSG(void, id)(kind, S("setDataCell:"), cell);
    }
    MSG(void, signed char)(ivar(self, "_sidebarScroll"), S("setHasVerticalScroller:"), MSG(long)(ivar(self, "_places"), S("count")) > 16);
    // The columns fill the list exactly: a few points too many brought a scroller for them.
    id listScroll = ivar(self, "_listScroll");
    MSG(void, signed char)(listScroll, S("setHasHorizontalScroller:"), 0);
    if (name && kind) { MSG(void, double)(name, S("setWidth:"), MSG(double)(name, S("width")) - 8); MSG(void, double)(kind, S("setWidth:"), 116.0); }
    id places = MSG(id)(MSG(id)(ivar(self, "_sidebar"), S("tableColumns")), S("firstObject"));
    MSG(void, unsigned long)(MSG(id)(places, S("dataCell")), S("setLineBreakMode:"), 4); // one line, cut at its end
    sidebarColors(self);
}
// The text of a row stands in its middle, as the icon does.
static void (*sCellInterior)(id, SEL, Rect4, id);
static void LBCellInterior(id self, SEL cmd, Rect4 f, id view) {
    CGSize text = MSG(CGSize)(self, S("cellSize"));
    double d = (double) (long) ((f.h - text.height) / 2);
    if (d > 0) { f.y += d; f.h -= 2 * d; }
    sCellInterior(self, cmd, f, view);
}
static id folderNameField(id alert, id directory) {
    MSG(void, id)(alert, S("setMessageText:"), STR("New Folder"));
    MSG(void, id)(alert, S("setInformativeText:"), MSG(id, id, id)(C("NSString"), S("stringWithFormat:"), STR("Name of new folder inside “%@”:"), MSG(id)(directory, S("lastPathComponent"))));
    MSG(id, id)(alert, S("addButtonWithTitle:"), STR("Create")); MSG(id, id)(alert, S("addButtonWithTitle:"), STR("Cancel"));
    id field = MSG(id)(MSG(id, Rect4)(MSG(id)(C("NSTextField"), S("alloc")), S("initWithFrame:"), (Rect4){0, 0, 260, 22}), S("autorelease"));
    MSG(void, id)(field, S("setStringValue:"), STR("untitled folder"));
    MSG(void, id)(alert, S("setAccessoryView:"), field);
    MSG(void)(alert, S("layout"));
    MSG(void, id)(MSG(id)(alert, S("window")), S("setInitialFirstResponder:"), field);
    return field;
}
static void LBNewFolder(id self, SEL cmd, id sender) {
    id panel = ivar(self, "_panel"), directory = MSG(id)(panel, S("directory"));
    id alert = MSG(id)(MSG(id)(MSG(id)(C("NSAlert"), S("alloc")), S("init")), S("autorelease"));
    id field = folderNameField(alert, directory);
    if (MSG(long)(alert, S("runModal")) != 1000) return;
    id name = MSG(id, id)(MSG(id)(field, S("stringValue")), S("stringByTrimmingCharactersInSet:"), MSG(id)(C("NSCharacterSet"), S("whitespaceAndNewlineCharacterSet")));
    if (MSG(long)(name, S("length")) == 0 || MSG(signed char, id)(name, S("hasPrefix:"), STR("."))) { ((void (*)(void)) dlsym(RTLD_DEFAULT, "NSBeep"))(); return; }
    name = MSG(id, id)(MSG(id, id)(name, S("componentsSeparatedByString:"), STR("/")), S("componentsJoinedByString:"), STR(":")); // (as Finder does)
    id path = MSG(id, id)(directory, S("stringByAppendingPathComponent:"), name), error = nil;
    if (MSG(signed char, id, signed char, id, id *)(MSG(id)(C("NSFileManager"), S("defaultManager")), S("createDirectoryAtPath:withIntermediateDirectories:attributes:error:"), path, 0, nil, &error))
        MSG(void, id)(panel, S("setDirectory:"), path);
    else if (error) MSG(signed char, id)(MSG(id)(C("NSApplication"), S("sharedApplication")), S("presentError:"), error);
}
static void newFolderButton(id nav) {
    id panel = ivar(nav, "_panel"), content = ivar(nav, "_content"), options = ivar(nav, "_optionsButton");
    signed char wanted = MSG(signed char)(panel, S("canCreateDirectories")) &&
        (!MSG(signed char, id)(panel, S("isKindOfClass:"), C("NSOpenPanel")) || MSG(signed char)(panel, S("canChooseDirectories")));
    id button = objc_getAssociatedObject(nav, &kNewFolder);
    if (button == nil && wanted) {
        button = MSG(id)(MSG(id, Rect4)(MSG(id)(C("NSButton"), S("alloc")), S("initWithFrame:"), (Rect4){16, 14, 112, 32}), S("autorelease"));
        MSG(void, id)(button, S("setTitle:"), STR("New Folder"));
        MSG(void, long)(button, S("setBezelStyle:"), 1);
        MSG(void, long)(button, S("setButtonType:"), 7);
        MSG(void, id)(button, S("setTarget:"), nav);
        MSG(void, SEL)(button, S("setAction:"), S("_lbNewFolder:"));
        MSG(void, unsigned long)(button, S("setAutoresizingMask:"), 4 | 32); // at the lower left
        MSG(void, id)(content, S("addSubview:"), button);
        objc_setAssociatedObject(nav, &kNewFolder, button, OBJC_ASSOCIATION_ASSIGN); // (the content view keeps it)
    }
    if (button == nil) return;
    MSG(void, signed char)(button, S("setHidden:"), !wanted);
    signed char beside = options != nil && !MSG(signed char)(options, S("isHidden"));
    // (beside the sidebar where that reaches the lower edge: no accessory view is shown)
    double left = frameOf(ivar(nav, "_sidebarScroll")).y > 0 ? 16 : 162;
    Rect4 f = frameOf(button); f.x = beside && left == 16 ? 16 + 90 + 4 : left;
    MSG(void, Rect4)(button, S("setFrame:"), f);
}
static void (*sPlaceViews)(id, SEL);
static void LBPlaceViews(id self, SEL cmd) { sPlaceViews(self, cmd); if (objc_getAssociatedObject(self, &kNewFolder) != nil) newFolderButton(self); }
static void (*sOptions)(id, SEL);
static void LBOptions(id self, SEL cmd) { sOptions(self, cmd); tallButton(ivar(self, "_optionsButton")); newFolderButton(self); }
static void (*sWillShow)(id, SEL), (*sDirectoryDidChange)(id, SEL);
static void LBWillShow(id self, SEL cmd) { sWillShow(self, cmd); if (sDirectoryDidChange) sDirectoryDidChange(self, S("directoryDidChange")); sidebarColors(self); newFolderButton(self); }
static void (*sWillDisplay)(id, SEL, id, id, id, long);
static void LBWillDisplay(id self, SEL cmd, id table, id cell, id column, long row) {
    if (table != ivar(self, "_sidebar")) { sWillDisplay(self, cmd, table, cell, column, row); return; }
    MSG(void, id)(cell, S("setTextColor:"), gray(isDark(table) ? 0.9 : 0.0));
    id entry = MSG(id, long)(ivar(self, "_places"), S("objectAtIndex:"), row), icon = MSG(id, id)(entry, S("objectForKey:"), STR("icon"));
    if (icon == nil) {
        id path = MSG(id, id)(entry, S("objectForKey:"), STR("path"));
        if (MSG(signed char, id)(path, S("hasPrefix:"), STR("/Volumes/")) && MSG(long)(path, S("length")) == 10) path = STR("/Volumes/C"); // (every drive looks like this one, also one that cannot be reached now)
        icon = MSG(id, id)(MSG(id)(C("NSWorkspace"), S("sharedWorkspace")), S("iconForFile:"), path);
        if (icon) MSG(void, id, id)(entry, S("setObject:forKey:"), icon, STR("icon"));
    }
    MSG(void, id)(cell, S("setIcon:"), icon);
}
static void LBSidebarSelection(id self, SEL cmd, long column, long row, Rect4 rect) {
    MSG(void)(gray(isDark(self) ? 0.30 : 0.80), S("setFill"));
    ((void (*)(Rect4)) dlsym(RTLD_DEFAULT, "NSRectFill"))(rect);
}
// A save panel asks before a file is replaced. Applications rely on it and write at once.
static signed char (*sValidate)(id, SEL, id);
static signed char LBValidate(id self, SEL cmd, id paths) {
    if (!sValidate(self, cmd, paths)) return 0;
    if (ivar(self, "_nameField") == nil || MSG(long)(paths, S("count")) != 1) return 1;
    id path = MSG(id, long)(paths, S("objectAtIndex:"), 0);
    if (!MSG(signed char, id)(MSG(id)(C("NSFileManager"), S("defaultManager")), S("fileExistsAtPath:"), path)) return 1;
    id alert = MSG(id)(MSG(id)(MSG(id)(C("NSAlert"), S("alloc")), S("init")), S("autorelease"));
    MSG(void, id)(alert, S("setMessageText:"), MSG(id, id, id)(C("NSString"), S("stringWithFormat:"), STR("“%@” already exists. Do you want to replace it?"), MSG(id)(path, S("lastPathComponent"))));
    MSG(void, id)(alert, S("setInformativeText:"), MSG(id, id, id)(C("NSString"), S("stringWithFormat:"),
        STR("A file or folder with the same name already exists in the folder “%@”. Replacing it will overwrite its current contents."), MSG(id)(MSG(id)(path, S("stringByDeletingLastPathComponent")), S("lastPathComponent"))));
    MSG(id, id)(alert, S("addButtonWithTitle:"), STR("Cancel")); MSG(id, id)(alert, S("addButtonWithTitle:"), STR("Replace"));
    return MSG(long)(alert, S("runModal")) == 1001;
}
// While a panel is up, it names what is chosen in it at the moment. (Logic's panel for audio files asks at every change of the selection what it can
// preview; it got the choice of the last time, or none.)
static id sWindowsPanel, sWindowsPaths; // the panel that is shown as a dialog of Windows, and what is selected there
static signed char isUp(id panel) {
    if (panel == sWindowsPanel) return 1;
    if (!MSG(signed char)(panel, S("isVisible"))) return 0;
    id nav = MSG(id, id)(C("_NSSavePanelNavigation"), S("navigationForPanel:"), panel);
    return nav != nil && ivar(nav, "_list") != nil;
}
static id chosen(id panel) { // paths
    if (panel == sWindowsPanel) return sWindowsPaths;
    if (ivar(panel, "_nameField") == nil) return MSG(id)(panel, S("_acceptablePaths"));
    id name = MSG(id)(panel, S("nameFieldStringValue")), directory = MSG(id)(panel, S("directory"));
    if (name == nil || directory == nil || MSG(long)(name, S("length")) == 0) return nil;
    return MSG(id, id)(C("NSArray"), S("arrayWithObject:"), MSG(id, id)(directory, S("stringByAppendingPathComponent:"), MSG(id, id)(panel, S("_nameWithAllowedExtension:"), name)));
}
static id urls(id paths) {
    id list = MSG(id)(C("NSMutableArray"), S("array"));
    for (long i = 0, n = paths ? MSG(long)(paths, S("count")) : 0; i < n; i++) MSG(void, id)(list, S("addObject:"), MSG(id, id)(C("NSURL"), S("fileURLWithPath:"), MSG(id, long)(paths, S("objectAtIndex:"), i)));
    return list;
}
static id (*sURL)(id, SEL), (*sURLs)(id, SEL), (*sFilename)(id, SEL), (*sFilenames)(id, SEL);
static id LBURL(id self, SEL cmd) { id c = isUp(self) ? chosen(self) : nil; return c && MSG(long)(c, S("count")) ? MSG(id, long)(urls(c), S("objectAtIndex:"), 0) : isUp(self) ? nil : sURL(self, cmd); }
static id LBURLs(id self, SEL cmd) { return isUp(self) ? urls(chosen(self)) : sURLs(self, cmd); }
static id LBFilename(id self, SEL cmd) { id c = isUp(self) ? chosen(self) : nil; return c && MSG(long)(c, S("count")) ? MSG(id, long)(c, S("objectAtIndex:"), 0) : sFilename(self, cmd); }
static id LBFilenames(id self, SEL cmd) { id c = isUp(self) ? chosen(self) : nil; return isUp(self) ? (c ? c : MSG(id)(C("NSArray"), S("array"))) : sFilenames(self, cmd); }
// Files and folders that Windows hides are not listed (desktop.ini; the links of old Windows versions in the user's folders).
typedef struct { unsigned short count, reserved; unsigned common, volume, dir, file, fork; } Wanted;
static id hiddenNames(const char *path) {
    int fd = open(path, O_RDONLY); if (fd < 0) return nil;
    id names = MSG(id)(C("NSMutableSet"), S("set"));
    Wanted w = {5, 0, 0x80000000u | 1 | 0x40000u, 0, 0, 0, 0}; // returned attributes, name, flags
    char *buffer = malloc(1 << 16);
    for (int n; (n = getattrlistbulk(fd, &w, buffer, 1 << 16, 0)) > 0;) for (char *p = buffer; n--; p += *(unsigned *) p) {
        unsigned got = *(unsigned *) (p + 4), flags = 0; char *q = p + 24; const char *name = NULL;
        if (got & 1) { name = q + *(int *) q; q += 8; }
        if (got & 0x40000u) flags = *(unsigned *) q;
        if (name && flags & 0x8000) { id s = MSG(id, const char *)(C("NSString"), S("stringWithUTF8String:"), name); if (s) MSG(void, id)(names, S("addObject:"), spelled(s)); }
    }
    free(buffer); close(fd);
    return names;
}
static void (*sReload)(id, SEL);
static void LBReload(id self, SEL cmd) {
    sReload(self, cmd);
    id path = MSG(id)(MSG(id)(self, S("rootURL")), S("path"));
    if (path == nil || MSG(signed char)(self, S("showsHiddenFiles")) || !MSG(signed char, id)(path, S("hasPrefix:"), STR("/Volumes/"))) return;
    id hidden = hiddenNames(MSG(const char *)(path, S("fileSystemRepresentation"))), entries = ivar(self, "_entries");
    if (hidden == nil || MSG(long)(hidden, S("count")) == 0) return;
    for (long i = MSG(long)(entries, S("count")) - 1; i >= 0; i--) {
        if (!MSG(signed char, id)(hidden, S("containsObject:"), spelled(MSG(id)(MSG(id, long)(entries, S("objectAtIndex:"), i), S("lastPathComponent"))))) continue;
        MSG(void, long)(entries, S("removeObjectAtIndex:"), i);
        MSG(void, long)(ivar(self, "_directoryFlags"), S("removeObjectAtIndex:"), i);
        MSG(void, long)(ivar(self, "_enabledFlags"), S("removeObjectAtIndex:"), i);
    }
}
// A document that is a folder (a package) has the icon of its type, which its application names. It looked like any folder.
static id (*sIconByType)(id, SEL, id, signed char);
static id LBIconByType(id self, SEL cmd, id path, signed char directory) {
    id extension = directory ? MSG(id)(path, S("pathExtension")) : nil;
    if (extension != nil && MSG(long)(extension, S("length")) > 0) {
        static id known; // extension -> icon, or the null object
        if (known == nil) known = MSG(id)(MSG(id)(C("NSMutableDictionary"), S("alloc")), S("init"));
        id icon = MSG(id, id)(known, S("objectForKey:"), extension);
        if (icon == nil) {
            id bundle = MSG(id)(C("NSBundle"), S("mainBundle")), types = MSG(id, id)(bundle, S("objectForInfoDictionaryKey:"), STR("CFBundleDocumentTypes")), file = nil;
            for (long i = 0, n = types ? MSG(long)(types, S("count")) : 0; i < n && file == nil; i++) {
                id type = MSG(id, long)(types, S("objectAtIndex:"), i), names = MSG(id, id)(type, S("objectForKey:"), STR("CFBundleTypeExtensions"));
                if (names && MSG(signed char, id)(names, S("containsObject:"), extension)) file = MSG(id, id)(type, S("objectForKey:"), STR("CFBundleTypeIconFile"));
            }
            if (file) {
                id where = MSG(id, id, id)(bundle, S("pathForResource:ofType:"), file, MSG(long)(MSG(id)(file, S("pathExtension")), S("length")) ? nil : STR("icns"));
                if (where) icon = MSG(id)(MSG(id, id)(MSG(id)(C("NSImage"), S("alloc")), S("initWithContentsOfFile:"), where), S("autorelease"));
            }
            if (icon == nil) icon = MSG(id)(C("NSNull"), S("null"));
            MSG(void, id, id)(known, S("setObject:forKey:"), icon, extension);
        }
        if (icon != MSG(id)(C("NSNull"), S("null"))) return icon;
    }
    return sIconByType(self, cmd, path, directory);
}
// A modal window that another one ran over (an alert of a file panel) is the key window in front again. Windows chose the main window, which then lay
// over the panel and took the keys.
static void (*sEndModal)(id, SEL, id);
static id sBlocking; // the session of the sheet that is ending
static void LBEndModal(id self, SEL cmd, id session) {
    if (session != nil && session == sBlocking) return; // it blocked its own window only and never ran
    id was = MSG(id)(session, S("modalWindow"));
    sEndModal(self, cmd, session);
    id outer = MSG(id)(self, S("modalWindow"));
    if (outer != nil && outer != was && MSG(signed char)(outer, S("isVisible"))) MSG(void, id)(outer, S("makeKeyAndOrderFront:"), nil);
}
// A sheet is a modal session of its own window, and its end goes through -endModalSession:. An application that overrides the method counts there: Logic
// hides its progress window from -beginSheet:… until then, so after the first sheet no progress was shown again.
static void (*sEndSheet)(id, SEL, id, long);
static void LBEndSheet(id self, SEL cmd, id sheet, long code) {
    id windows = MSG(id)(self, S("windows")); signed char attached = 0;
    for (long i = 0, n = sheet ? MSG(long)(windows, S("count")) : 0; i < n && !attached; i++) attached = MSG(id)(MSG(id, long)(windows, S("objectAtIndex:"), i), S("attachedSheet")) == sheet;
    if (attached && !MSG(signed char, id)(MSG(id)(C("NSUserDefaults"), S("standardUserDefaults")), S("boolForKey:"), STR("NSRunAllSheetsAsModalPanel"))) {
        id session = MSG(id, id)(MSG(id)(C("NSModalSessionX"), S("alloc")), S("initWithWindow:"), sheet), before = sBlocking;
        sBlocking = session; MSG(void, id)(self, S("endModalSession:"), session); sBlocking = before;
        MSG(id)(session, S("autorelease"));
    }
    sEndSheet(self, cmd, sheet, code);
}
// An alert shows the icon of the application; only a critical one shows the yellow sign.
static void (*sAlertLayout)(id, SEL);
static void LBAlertLayout(id self, SEL cmd) {
    id sign = MSG(id, id)(C("NSImage"), S("imageNamed:"), STR("NSAlertPanelExclamation"));
    if (MSG(id)(self, S("icon")) == sign && MSG(long)(self, S("alertStyle")) != 2) {
        id own = MSG(id)(MSG(id)(C("NSApplication"), S("sharedApplication")), S("applicationIconImage"));
        if (own != nil) MSG(void, id)(self, S("setIcon:"), own);
    }
    sAlertLayout(self, cmd);
}
// ---- The dialog of Windows (lb_filedlg.hpp in the host). LB_NO_WINDOWS_DIALOG=1: AppKit's own panels.
// The dialog runs on a thread of the host. The guest goes on meanwhile: it draws, plays, and hears what is selected. The options of the application
// (the accessory view: the format of an export, listening to a file) are a window of their own that stays below the dialog.
static struct { unsigned long long (*open)(const char *); int (*event)(unsigned long long, char *, unsigned); void (*tell)(unsigned long long, const char *), (*close)(unsigned long long); } sW;
static signed char windowsDialog(void) {
    static signed char known = -1;
    if (known < 0) {
        *(void **) &sW.open = dlsym(RTLD_DEFAULT, "lbws_filedlg_open"); *(void **) &sW.event = dlsym(RTLD_DEFAULT, "lbws_filedlg_event");
        *(void **) &sW.tell = dlsym(RTLD_DEFAULT, "lbws_filedlg_tell"); *(void **) &sW.close = dlsym(RTLD_DEFAULT, "lbws_filedlg_close");
        known = sW.open && sW.event && sW.tell && sW.close && getenv("LB_NO_WINDOWS_DIALOG") == NULL;
    }
    return known;
}
static unsigned long long sHandle;
static signed char sTelling, sPlain; // sPlain: this panel is one of AppKit's (Windows could not show its own)
static void tell(const char *key, id value) {
    if (sHandle == 0 || value == nil) return;
    sW.tell(sHandle, MSG(const char *)(MSG(id, id, const char *, id)(C("NSString"), S("stringWithFormat:"), STR("%s=%@"), key, value), S("UTF8String")));
}
static signed char some(id string) { return string != nil && MSG(long)(string, S("length")) > 0; }
static void LBDirectoryDidChange(id self, SEL cmd) { } // (LBWillShow does it for a panel of AppKit)

// The extensions of what a panel allows. An identifier of a type stands for every extension in use here that belongs to it.
static id extensionsOf(id panel) {
    static const char *const used[] = {"logicx", "logic", "band", "aif", "aiff", "aifc", "wav", "wave", "bwf", "rf64", "caf", "sd2", "snd", "au", "mp3", "m4a", "aac", "flac", "mp4", "m4v", "mov", "avi", "mid", "midi", "kar",
        "xml", "musicxml", "mxl", "fcpxml", "aaf", "omf", "rex", "rx2", "rcy", "rmx", "exs", "sf2", "dls", "aupreset", "pst", "patch", "cst", "logikcs", "plist", "txt", "pdf", "png", "jpg", "jpeg", "tif", "tiff", "tsv", "csv", "json", "sdir", "irs", "zip"};
    id types = MSG(id)(panel, S("allowedFileTypes")), list = MSG(id)(C("NSMutableArray"), S("array"));
    if ((types == nil || MSG(long)(types, S("count")) == 0) && some(MSG(id)(panel, S("requiredFileType")))) types = MSG(id, id)(C("NSArray"), S("arrayWithObject:"), MSG(id)(panel, S("requiredFileType")));
    CFStringRef (*preferred)(CFStringRef, CFStringRef, CFStringRef) = dlsym(RTLD_DEFAULT, "UTTypeCreatePreferredIdentifierForTag"), (*tag)(CFStringRef, CFStringRef) = dlsym(RTLD_DEFAULT, "UTTypeCopyPreferredTagWithClass");
    unsigned char (*conforms)(CFStringRef, CFStringRef) = dlsym(RTLD_DEFAULT, "UTTypeConformsTo");
    for (long i = 0, n = types ? MSG(long)(types, S("count")) : 0; i < n; i++) {
        id type = MSG(id, long)(types, S("objectAtIndex:"), i);
        if (!MSG(signed char, id)(type, S("isKindOfClass:"), C("NSString")) || !some(type) || MSG(signed char, id)(type, S("hasPrefix:"), STR("'"))) continue; // ('AIFF': a type of the old Mac OS)
        if (((CFRange (*)(id, SEL, id)) objc_msgSend)(type, S("rangeOfString:"), STR(".")).length == 0) {
            type = MSG(id)(type, S("lowercaseString"));
            if (!MSG(signed char, id)(list, S("containsObject:"), type)) MSG(void, id)(list, S("addObject:"), type);
            continue;
        }
        if (preferred == NULL || tag == NULL || conforms == NULL) continue;
        CFStringRef own = tag((CFStringRef) type, CFSTR("public.filename-extension"));
        if (own != NULL) { if (!MSG(signed char, id)(list, S("containsObject:"), (id) own)) MSG(void, id)(list, S("addObject:"), (id) own); CFRelease(own); }
        for (unsigned k = 0; k < sizeof used / sizeof *used; k++) {
            id extension = MSG(id, const char *)(C("NSString"), S("stringWithUTF8String:"), used[k]);
            CFStringRef identifier = preferred(CFSTR("public.filename-extension"), (CFStringRef) extension, NULL);
            if (identifier && conforms(identifier, (CFStringRef) type) && !MSG(signed char, id)(list, S("containsObject:"), extension)) MSG(void, id)(list, S("addObject:"), extension);
            if (identifier) CFRelease(identifier);
        }
    }
    return list;
}
static id packages(void) { // what is a document though it is a folder (R584: the packages of the system too: Logic asks for its "Logic Pro Library.bundle")
    static id list;
    if (list != nil) return list;
    list = MSG(id)(MSG(id, id, id, id)(C("NSMutableArray"), S("arrayWithObjects:"), STR("logicx"), STR("band"), nil), S("retain"));
    id system[] = {STR("bundle"), STR("app"), STR("component"), STR("plugin"), STR("vst"), STR("vst3"), STR("appex"), STR("rtfd")};
    for (unsigned i = 0; i < sizeof system / sizeof *system; i++) MSG(void, id)(list, S("addObject:"), system[i]);
    id types = MSG(id, id)(MSG(id)(C("NSBundle"), S("mainBundle")), S("objectForInfoDictionaryKey:"), STR("CFBundleDocumentTypes"));
    for (long i = 0, n = types ? MSG(long)(types, S("count")) : 0; i < n; i++) {
        id type = MSG(id, long)(types, S("objectAtIndex:"), i), names = MSG(id, id)(type, S("objectForKey:"), STR("CFBundleTypeExtensions")), is = MSG(id, id)(type, S("objectForKey:"), STR("LSTypeIsPackage"));
        if (is == nil || !MSG(signed char)(is, S("boolValue"))) continue;
        for (long k = 0, m = names ? MSG(long)(names, S("count")) : 0; k < m; k++) {
            id name = MSG(id)(MSG(id, long)(names, S("objectAtIndex:"), k), S("lowercaseString"));
            if (!MSG(signed char, id)(name, S("isEqualToString:"), STR("*")) && !MSG(signed char, id)(list, S("containsObject:"), name)) MSG(void, id)(list, S("addObject:"), name);
        }
    }
    return list;
}
static void (*sSetTypes)(id, SEL, id), (*sSetType)(id, SEL, id), (*sSetName)(id, SEL, id);
static void newExtension(id panel) {
    if (panel != sWindowsPanel || ivar(panel, "_nameField") == nil) return;
    id list = extensionsOf(panel);
    if (MSG(long)(list, S("count")) > 0) tell("extension", MSG(id, long)(list, S("objectAtIndex:"), 0));
}
static void LBSetTypes(id self, SEL cmd, id types) { sSetTypes(self, cmd, types); newExtension(self); }
static void LBSetType(id self, SEL cmd, id type) { sSetType(self, cmd, type); newExtension(self); }
static void LBSetName(id self, SEL cmd, id name) { sSetName(self, cmd, name); if (self == sWindowsPanel && !sTelling) tell("name", name); }

static id requestFor(id panel, id window) {
    signed char save = ivar(panel, "_nameField") != nil, files = save || MSG(signed char)(panel, S("canChooseFiles")), folders = !save && MSG(signed char)(panel, S("canChooseDirectories"));
    id text = MSG(id)(C("NSMutableString"), S("string"));
    id app = MSG(id)(C("NSApplication"), S("sharedApplication"));
    #define ADD(key, value) do { id v_ = (value); if (some(v_)) MSG(void, id, const char *, id)(text, S("appendFormat:"), STR("%s=%@\n"), key, MSG(id, id)(MSG(id, id)(v_, S("componentsSeparatedByString:"), STR("\n")), S("componentsJoinedByString:"), STR(" "))); } while (0)
    ADD("save", save ? STR("1") : STR("0")); ADD("files", files ? STR("1") : STR("0")); ADD("folders", folders ? STR("1") : STR("0"));
    if (!save && MSG(signed char)(panel, S("allowsMultipleSelection"))) ADD("many", STR("1"));
    id message = MSG(id)(panel, S("message")), prompt = MSG(id)(panel, S("prompt")), usual = save ? STR("Save") : STR("Open");
    id title = MSG(id)(panel, S("title")); // (without a title of its own it is named after what its button does: "Export", not "Open")
    if (!some(title) || (some(prompt) && (MSG(signed char, id)(title, S("isEqualToString:"), STR("Open")) || MSG(signed char, id)(title, S("isEqualToString:"), STR("Save"))))) title = some(prompt) ? prompt : usual;
    ADD("title", some(message) ? message : title);
    if (some(prompt) && !MSG(signed char, id)(prompt, S("isEqualToString:"), usual)) ADD("button", prompt); // (else Windows has its own word)
    if (window == nil) window = MSG(id)(app, S("modalWindow"));
    if (window == nil) window = MSG(id)(app, S("keyWindow"));
    if (window == nil) window = MSG(id)(app, S("mainWindow"));
    if (window != nil) ADD("owner", MSG(id)(MSG(id, long)(C("NSNumber"), S("numberWithLong:"), MSG(long)(window, S("windowNumber"))), S("stringValue")));
    id extensions = extensionsOf(panel); long count = MSG(long)(extensions, S("count"));
    for (long i = 0; i < count; i++) ADD("type", MSG(id, long)(extensions, S("objectAtIndex:"), i));
    if (save) {
        if (count > 0) ADD("extension", MSG(id, long)(extensions, S("objectAtIndex:"), 0));
        if (MSG(signed char, SEL)(panel, S("respondsToSelector:"), S("allowsOtherFileTypes")) && MSG(signed char)(panel, S("allowsOtherFileTypes"))) ADD("other", STR("1"));
        id name = MSG(id)(panel, S("nameFieldStringValue"));
        if (some(name)) ADD("name", MSG(id, id)(panel, S("_nameWithAllowedExtension:"), name));
    }
    if (files && !MSG(signed char)(panel, S("treatsFilePackagesAsDirectories"))) for (long i = 0, n = MSG(long)(packages(), S("count")); i < n; i++) {
        id each = MSG(id, long)(packages(), S("objectAtIndex:"), i);
        if (save || count == 0 || MSG(signed char, id)(extensions, S("containsObject:"), each)) ADD("package", each); // (one that cannot be chosen can be looked into)
    }
    id home = ((id (*)(void)) dlsym(RTLD_DEFAULT, "NSHomeDirectory"))(), documents = MSG(id, id)(home, S("stringByAppendingPathComponent:"), STR("Documents"));
    id projects = MSG(id, id)(home, S("stringByAppendingPathComponent:"), STR("Music/Logic")), directory = MSG(id)(panel, S("directory"));
    if (some(directory) && !MSG(signed char, id)(directory, S("isEqualToString:"), home) && !MSG(signed char, id)(directory, S("isEqualToString:"), documents)) ADD("folder", directory); // (else where Windows was last)
    if (isFolder(projects)) { ADD("place", MSG(id, id)(STR("Logic|"), S("stringByAppendingString:"), projects)); ADD("usual", projects); }
    #undef ADD
    return text;
}
static id linesOf(const char *text) {
    id string = MSG(id, const char *)(C("NSString"), S("stringWithUTF8String:"), text);
    return some(string) ? MSG(id, id)(string, S("componentsSeparatedByString:"), STR("\n")) : MSG(id)(C("NSArray"), S("array"));
}
static void setPaths(id paths) { id was = sWindowsPaths; sWindowsPaths = MSG(id)(paths, S("copy")); if (was) MSG(void)(was, S("release")); }
static void wentTo(id panel, id directory) {
    void *was = NULL; object_getInstanceVariable(panel, "_directory", &was);
    object_setInstanceVariable(panel, "_directory", MSG(id)(directory, S("copy")));
    if (was) MSG(void)((id) was, S("release"));
    id nav = MSG(id, id)(C("_NSSavePanelNavigation"), S("navigationForPanel:"), panel);
    if (nav) MSG(void)(nav, S("_notifyDirectoryChange"));
}
// What -_selectFile: does with what is chosen: the delegate is asked, and the panel answers with it from then on.
static signed char accepts(id panel, id paths) {
    if (MSG(long)(paths, S("count")) == 0) return 0;
    if (ivar(panel, "_nameField") != nil) {
        id path = MSG(id, long)(paths, S("objectAtIndex:"), 0), name = MSG(id)(path, S("lastPathComponent")), full = MSG(id, id)(panel, S("_nameWithAllowedExtension:"), name);
        signed char same = MSG(signed char, id)(full, S("isEqualToString:"), name);
        id folder = MSG(id)(path, S("stringByDeletingLastPathComponent")), target = same ? path : MSG(id, id)(folder, S("stringByAppendingPathComponent:"), full), all = MSG(id, id)(C("NSArray"), S("arrayWithObject:"), target);
        wentTo(panel, folder); sTelling = 1; MSG(void, id)(panel, S("setNameFieldStringValue:"), full); sTelling = 0;
        if (!(same ? sValidate(panel, S("_validatePaths:"), all) : LBValidate(panel, S("_validatePaths:"), all))) return 0; // (Windows has asked about replacing the name it knows)
        MSG(void, id)(panel, S("_setFilename:"), target);
        return 1;
    }
    id delegate = MSG(id)(panel, S("delegate"));
    if (delegate && MSG(signed char, SEL)(delegate, S("respondsToSelector:"), S("panel:shouldEnableURL:")))
        for (long i = 0, n = MSG(long)(paths, S("count")); i < n; i++)
            if (!MSG(signed char, id, id)(delegate, S("panel:shouldEnableURL:"), panel, MSG(id, id)(C("NSURL"), S("fileURLWithPath:"), MSG(id, long)(paths, S("objectAtIndex:"), i)))) { ((void (*)(void)) dlsym(RTLD_DEFAULT, "NSBeep"))(); return 0; }
    if (!sValidate(panel, S("_validatePaths:"), paths)) return 0;
    MSG(void, id)(panel, S("_setAcceptedPaths:"), paths);
    return 1;
}
#define EDGE 12.0
// The window for the accessory view; the view stays with the holder that the panel's layout has for it, which knows its size.
static signed char LBYes(id self, SEL cmd) { return 1; }
static id optionsWindow(id panel, id nav, id host) {
    static Class kind; // without a title bar, as a part of the dialog; it still takes the keys for its fields
    if (kind == Nil) { kind = objc_allocateClassPair(objc_getClass("NSPanel"), "LBOptionsPanel", 0); class_addMethod(kind, S("canBecomeKeyWindow"), (IMP) LBYes, "c16@0:8"); objc_registerClassPair(kind); }
    Rect4 f = frameOf(host), content = {0, 0, f.w + 2 * EDGE, f.h + 2 * EDGE};
    id w = MSG(id, Rect4, unsigned long, unsigned long, signed char)(MSG(id)((id) kind, S("alloc")), S("initWithContentRect:styleMask:backing:defer:"), content, 0, 2, 0);
    MSG(void, signed char)(w, S("setReleasedWhenClosed:"), 0);
    MSG(void, id)(w, S("setTitle:"), STR("Options"));
    MSG(void, signed char)(w, S("setHidesOnDeactivate:"), 0);
    id look = MSG(id)(panel, S("appearance"));
    if (look) MSG(void, id)(w, S("setAppearance:"), look);
    MSG(void, id)(MSG(id)(w, S("contentView")), S("addSubview:"), host);
    MSG(void, CGPoint)(host, S("setFrameOrigin:"), (CGPoint){EDGE, EDGE});
    return w;
}
static double sWide; // the dialog's width in points: its options are as wide, so that both look like one
static void fitOptions(id w, id host) {
    Rect4 f = frameOf(host), c = frameOf(MSG(id)(w, S("contentView")));
    double wide = f.w + 2 * EDGE > sWide ? f.w + 2 * EDGE : sWide, x = __builtin_floor((wide - f.w) / 2);
    if (f.x != x || f.y != EDGE) MSG(void, CGPoint)(host, S("setFrameOrigin:"), (CGPoint){x, EDGE});
    if (c.w == wide && c.h == f.h + 2 * EDGE) return;
    MSG(void, CGSize)(w, S("setContentSize:"), (CGSize){wide, f.h + 2 * EDGE});
    tell("size", STR("1"));
}
// 1: OK, 0: cancelled, -1: Windows could not show it.
static long runWindowsDialog(id panel, id window) {
    id app = MSG(id)(C("NSApplication"), S("sharedApplication")), pool = MSG(id)(MSG(id)(C("NSAutoreleasePool"), S("alloc")), S("init"));
    id before = sWindowsPanel, beforePaths = sWindowsPaths; unsigned long long beforeHandle = sHandle;
    unsigned long long handle = sW.open(MSG(const char *)(requestFor(panel, window), S("UTF8String")));
    if (handle == 0) { MSG(void)(pool, S("drain")); return -1; }
    MSG(id)(panel, S("retain"));
    sWindowsPanel = panel; sWindowsPaths = nil; sHandle = handle; setPaths(MSG(id)(C("NSArray"), S("array")));
    id nav = MSG(id, id)(C("_NSSavePanelNavigation"), S("navigationForPanel:"), panel), options = nil, host = nil, home = nil; Rect4 place = {0, 0, 0, 0};
    if (nav && MSG(id)(panel, S("accessoryView")) != nil) {
        if (ivar(panel, "_nameField") == nil) MSG(void, signed char)(panel, S("setAccessoryViewDisclosed:"), 1);
        host = ivar(nav, "_accessoryHost");
        if (host != nil && frameOf(host).w > 0) { home = MSG(id)(MSG(id)(host, S("superview")), S("retain")); place = frameOf(host); MSG(id)(host, S("retain")); options = optionsWindow(panel, nav, host); } else host = nil;
    }
    static char text[1 << 18];
    sWide = 0;
    long answer = -2; signed char shown = 0;
    MSG(void)(pool, S("drain"));
    while (answer == -2) {
        pool = MSG(id)(MSG(id)(C("NSAutoreleasePool"), S("alloc")), S("init"));
        id e = MSG(id, unsigned long, id, id, signed char)(app, S("nextEventMatchingMask:untilDate:inMode:dequeue:"), ~0ul, MSG(id, double)(C("NSDate"), S("dateWithTimeIntervalSinceNow:"), 0.02), STR("NSModalPanelRunLoopMode"), 1);
        if (e != nil) { // what is meant for other windows waits for the end of the dialog as it does for that of a modal window: not at all
            unsigned long type = MSG(unsigned long)(e, S("type"));
            signed char input = (type >= 1 && type <= 11) || type == 22 || (type >= 25 && type <= 27);
            id at = input ? MSG(id)(e, S("window")) : nil;
            if (!input || (options != nil && (at == options || (at != nil && MSG(id)(at, S("parentWindow")) == options)))) MSG(void, id)(app, S("sendEvent:"), e);
        }
        if (options != nil && shown) fitOptions(options, host);
        for (int what; answer == -2 && (what = sW.event(handle, text, sizeof text)) != 0;) {
            if (what == 1) { setPaths(linesOf(text)); MSG(void)(panel, S("_navigationSelectionChanged")); }
            else if (what == 2) {
                wentTo(panel, MSG(id, const char *)(C("NSString"), S("stringWithUTF8String:"), text));
                if (options != nil && !shown) { // (the dialog is there now)
                    shown = 1; fitOptions(options, host); MSG(void, id)(options, S("orderFront:"), nil);
                    tell("dock", MSG(id)(MSG(id, long)(C("NSNumber"), S("numberWithLong:"), MSG(long)(options, S("windowNumber"))), S("stringValue")));
                }
            } else if (what == 3) {
                id paths = linesOf(text); setPaths(paths);
                signed char yes = accepts(panel, paths);
                sHandle = handle; tell("accept", yes ? STR("1") : STR("0"));
            } else if (what == 7) sWide = options != nil ? atof(text) / MSG(double)(options, S("backingScaleFactor")) : 0;
            else answer = what == 4 ? 1 : what == 5 ? 0 : -1;
        }
        MSG(void)(pool, S("drain"));
    }
    sW.close(handle);
    if (options != nil) {
        MSG(void, id)(options, S("orderOut:"), nil);
        MSG(void, id)(home, S("addSubview:"), host); MSG(void, Rect4)(host, S("setFrame:"), place);
        MSG(void)(options, S("close")); MSG(id)(options, S("autorelease")); MSG(void)(host, S("release")); MSG(void)(home, S("release"));
    }
    if (nav) MSG(void)(nav, S("panelDidEnd"));
    if (sWindowsPaths) MSG(void)(sWindowsPaths, S("release"));
    sWindowsPanel = before; sWindowsPaths = beforePaths; sHandle = beforeHandle;
    MSG(id)(panel, S("autorelease"));
    return answer;
}
static const char kAnswer, kLater;
static signed char mainThread(void) { return MSG(signed char)(C("NSThread"), S("isMainThread")); }
static void LBRunNow(id self, SEL cmd) {
    long answer = runWindowsDialog(self, nil);
    objc_setAssociatedObject(self, &kAnswer, MSG(id, long)(C("NSNumber"), S("numberWithLong:"), answer), OBJC_ASSOCIATION_RETAIN);
}
static signed char LBPortalRunModal(void *object, long *response) {
    id panel = (id) object; long answer;
    if (!windowsDialog() || sPlain) return 0;
    if (mainThread()) answer = runWindowsDialog(panel, nil);
    else { // (a sheet of the old kind waits on a thread of its own)
        MSG(void, SEL, id, signed char, id)(panel, S("performSelectorOnMainThread:withObject:waitUntilDone:modes:"), S("_lbRunNow"), nil, 1,
            MSG(id, id, id, id)(C("NSArray"), S("arrayWithObjects:"), STR("kCFRunLoopDefaultMode"), STR("NSModalPanelRunLoopMode"), nil));
        id number = objc_getAssociatedObject(panel, &kAnswer); answer = number ? MSG(long)(number, S("longValue")) : -1;
    }
    if (answer < 0) return 0;
    *response = answer;
    return 1;
}
// A panel that is a sheet, or stands by itself, comes back at once and tells its answer later.
static void LBRunLater(id self, SEL cmd, id what) { // [window or null, handler or null]
    id null = MSG(id)(C("NSNull"), S("null")), window = MSG(id, long)(what, S("objectAtIndex:"), 0), handler = MSG(id, long)(what, S("objectAtIndex:"), 1);
    if (window == null) window = nil;
    if (handler == null) handler = nil;
    MSG(id)(what, S("retain"));
    objc_setAssociatedObject(self, &kLater, nil, OBJC_ASSOCIATION_RETAIN);
    long answer = runWindowsDialog(self, window);
    if (answer < 0) {
        sPlain = 1;
        if (window) MSG(void, id, id)(self, S("beginSheetModalForWindow:completionHandler:"), window, handler); else MSG(void, id)(self, S("beginWithCompletionHandler:"), handler);
        sPlain = 0;
    } else if (handler) ((void (^)(long)) handler)(answer);
    MSG(void)(what, S("autorelease"));
}
static signed char LBPortalBegin(void *object, void *window, void *handler) {
    id panel = (id) object, null = MSG(id)(C("NSNull"), S("null"));
    if (!windowsDialog() || sPlain || !mainThread() || objc_getAssociatedObject(panel, &kLater) != nil) return 0;
    id block = handler ? MSG(id)(MSG(id)((id) handler, S("copy")), S("autorelease")) : null;
    id what = MSG(id, id, id, id)(C("NSArray"), S("arrayWithObjects:"), window ? (id) window : null, block, nil);
    objc_setAssociatedObject(panel, &kLater, what, OBJC_ASSOCIATION_RETAIN);
    MSG(void, SEL, id, double, id)(panel, S("performSelector:withObject:afterDelay:inModes:"), S("_lbRunLater:"), what, 0.0,
        MSG(id, id, id, id)(C("NSArray"), S("arrayWithObjects:"), STR("kCFRunLoopDefaultMode"), STR("NSModalPanelRunLoopMode"), nil));
    return 1;
}
// (R581) A panel comes out of its nib with a reference for whoever loaded it, and nobody gave that one back: every save and every export left a panel behind, with
// its views and pictures. Its receiver gets it autoreleased, as on macOS; a panel that waits or is open is held by the ones above.
static id (*sSavePanel)(id, SEL), (*sOpenPanel)(id, SEL);
static id LBSavePanel(id self, SEL cmd) { return MSG(id)(sSavePanel(self, cmd), S("autorelease")); }
static id LBOpenPanel(id self, SEL cmd) { return MSG(id)(sOpenPanel(self, cmd), S("autorelease")); }
static void *swap(const char *name, const char *sel, void *to) {
    Class c = objc_getClass(name);
    Method m = c ? class_getInstanceMethod(c, S(sel)) : NULL;
    if (m == NULL) { fprintf(stderr, "LB_FILE_PANELS -[%s %s] is missing\n", name, sel); return NULL; }
    void *old = (void *) method_getImplementation(m);
    if (!class_addMethod(c, S(sel), (IMP) to, method_getTypeEncoding(m))) method_setImplementation(m, (IMP) to);
    return old;
}
__attribute__((constructor)) static void LBInstallPanelLook(void) {
    if (objc_getClass("_NSSavePanelNavigation") == Nil) return;
    const char *nav = "_NSSavePanelNavigation";
    if (!getenv("LB_KEEP_PANELS")) {
        Method m = class_getClassMethod(objc_getClass("NSSavePanel"), S("savePanel"));
        if (m) sSavePanel = (void *) method_setImplementation(m, (IMP) LBSavePanel);
        m = class_getClassMethod(objc_getClass("NSOpenPanel"), S("openPanel"));
        if (m) sOpenPanel = (void *) method_setImplementation(m, (IMP) LBOpenPanel);
    }
    sInstallLayout = swap(nav, "installLayout", (void *) LBInstallLayout);
    sOptions = swap(nav, "_updateOptionsButton", (void *) LBOptions);
    sReload = swap("_NSFileSystemDataSource", "reload", (void *) LBReload);
    sURL = swap("NSSavePanel", "URL", (void *) LBURL); sFilename = swap("NSSavePanel", "filename", (void *) LBFilename);
    sURLs = swap("NSOpenPanel", "URLs", (void *) LBURLs); sFilenames = swap("NSOpenPanel", "filenames", (void *) LBFilenames);
    sConfirmed = swap(nav, "_goToFolderConfirmed:", (void *) LBConfirmed);
    sPlaceViews = swap(nav, "_placeViews", (void *) LBPlaceViews);
    sWillShow = swap(nav, "panelWillShow", (void *) LBWillShow);
    if (windowsDialog()) { // (a panel that is a dialog of Windows does not read the folder itself)
        sDirectoryDidChange = swap(nav, "directoryDidChange", (void *) LBDirectoryDidChange);
        sSetTypes = swap("NSSavePanel", "setAllowedFileTypes:", (void *) LBSetTypes);
        sSetType = swap("NSSavePanel", "setRequiredFileType:", (void *) LBSetType);
        sSetName = swap("NSSavePanel", "setNameFieldStringValue:", (void *) LBSetName);
        class_addMethod(objc_getClass("NSSavePanel"), S("_lbRunLater:"), (IMP) LBRunLater, "v24@0:8@16");
        class_addMethod(objc_getClass("NSSavePanel"), S("_lbRunNow"), (IMP) LBRunNow, "v16@0:8");
    }
    sWillDisplay = swap(nav, "tableView:willDisplayCell:forTableColumn:row:", (void *) LBWillDisplay);
    swap(nav, "_favoritePlaces", (void *) LBFavoritePlaces);
    class_addMethod(objc_getClass(nav), S("_lbNewFolder:"), (IMP) LBNewFolder, "v24@0:8@16");
    swap("_NSSavePanelSidebarTableView", "drawHighlightedSelectionForColumn:row:inRect:", (void *) LBSidebarSelection);
    sCellInterior = swap("_NSSavePanelSidebarCell", "drawInteriorWithFrame:inView:", (void *) LBCellInterior);
    sValidate = swap("NSSavePanel", "_validatePaths:", (void *) LBValidate);
    sEndModal = swap("NSApplication", "endModalSession:", (void *) LBEndModal);
    if (objc_getClass("NSModalSessionX")) sEndSheet = swap("NSApplication", "endSheet:returnCode:", (void *) LBEndSheet);
    sAlertLayout = swap("NSAlert", "layout", (void *) LBAlertLayout);
    sIconByType = swap("MacWorkspace", "_iconByTypeForPath:isDirectory:", (void *) LBIconByType);
}
