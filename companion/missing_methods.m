// LogicBridge: AppKit methods that Logic's frameworks send and that were not there ("unrecognized selector": the click or drag that
// needed one did nothing). Found by comparing every selector the application refers to with every method of the loaded
// frameworks (work/r533/analysis/audit.py). Each does what Apple documents, with the methods this AppKit has; one that AppKit gains
// itself is left alone.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define APP MSG(id)((id) objc_getClass("NSApplication"), S("sharedApplication"))
static BOOL has(id o, const char *s) { return o != nil && class_respondsToSelector(object_getClass(o), S(s)); }

// -[NSView beginDraggingSessionWithItems:gesture:source:]: the drag starts from the event the gesture recognizer is at. (Dragging a
// plug-in or a strip in the mixer.)
static id LBDragWithGesture(id self, SEL cmd, id items, id gesture, id source) {
    id event = MSG(id)(APP, S("currentEvent")), window = MSG(id)(self, S("window"));
    long type = event ? MSG(long)(event, S("type")) : 0;
    if (!(type >= 1 && type <= 7) || MSG(id)(event, S("window")) != window) {
        CGPoint at = MSG(CGPoint, id)(gesture ? gesture : window, gesture ? S("locationInView:") : S("mouseLocationOutsideOfEventStream"), nil);
        event = ((id (*)(id, SEL, unsigned long, CGPoint, unsigned long, double, long, id, long, long, float)) objc_msgSend)((id) objc_getClass("NSEvent"),
            S("mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:"), 6 /* left dragged */, at,
            MSG(unsigned long)((id) objc_getClass("NSEvent"), S("modifierFlags")), [[NSProcessInfo processInfo] systemUptime], MSG(long)(window, S("windowNumber")), nil, 0, 1, 1);
    }
    return MSG(id, id, id, id)(self, S("beginDraggingSessionWithItems:event:source:"), items, event, source);
}

// A drag begins once the event that asked for it has been dealt with. If the button was let go by then (a quick flick), nothing
// was left to end the drag: the program hung in it until the next click. The release is given to it again.
static id sRelease; // the last left mouse-up, until the next press of any button
static IMP sSendEvent, sStartDrag;
static void LBSendEvent(id self, SEL cmd, id event) {
    long type = event ? MSG(long)(event, S("type")) : 0;
    if (type == 1 || type == 2 || type == 3 || type == 25) { id old = sRelease; sRelease = type == 2 ? [event retain] : nil; [old release]; }
    ((void (*)(id, SEL, id)) sSendEvent)(self, cmd, event);
}
static void LBStartDrag(id self, SEL cmd) {
    if (sRelease != nil && !(MSG(unsigned long)((id) objc_getClass("NSEvent"), S("pressedMouseButtons")) & 1)) MSG(void, id, signed char)(APP, S("postEvent:atStart:"), sRelease, 1);
    ((void (*)(id, SEL)) sStartDrag)(self, cmd);
}

// View controllers shown in a popover, and their way back. The controller and its popover hold each other until it closes, however
// it does.
static char sPopover, sPresenting;
@interface LBPopoverEnd : NSObject @end
@implementation LBPopoverEnd
+ (void) closed: (NSNotification *) note {
    id popover = [note object], controller = MSG(id)(popover, S("contentViewController"));
    if (controller == nil || objc_getAssociatedObject(controller, &sPopover) != popover) return;
    [[NSNotificationCenter defaultCenter] removeObserver: self name: [note name] object: popover];
    [[popover retain] autorelease]; [[controller retain] autorelease];
    objc_setAssociatedObject(controller, &sPopover, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, &sPresenting, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@end
static void LBPresentAsPopover(id self, SEL cmd, id controller, CGRect rect, id view, unsigned long edge, long behavior) {
    if (controller == nil || view == nil) return;
    id popover = MSG(id)(MSG(id)((id) objc_getClass("NSPopover"), S("alloc")), S("init"));
    MSG(void, id)(popover, S("setContentViewController:"), controller);
    CGSize size = MSG(CGSize)(controller, S("preferredContentSize"));
    if (!(size.width > 0) || !(size.height > 0)) size = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(MSG(id)(controller, S("view")), S("frame")).size;
    if (size.width > 0 && size.height > 0) MSG(void, CGSize)(popover, S("setContentSize:"), size);
    MSG(void, long)(popover, S("setBehavior:"), behavior);
    objc_setAssociatedObject(controller, &sPopover, popover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, &sPresenting, [NSValue valueWithNonretainedObject: self], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [[NSNotificationCenter defaultCenter] addObserver: [LBPopoverEnd class] selector: @selector(closed:) name: @"NSPopoverDidCloseNotification" object: popover];
    MSG(void, CGRect, id, unsigned long)(popover, S("showRelativeToRect:ofView:preferredEdge:"), rect, view, edge);
    [popover release];
}
// Shown in a window of its own, as a sheet or for the whole application, until it is dismissed.
static char sOwnWindow;
static id LBOwnWindow(id self, id controller) {
    id window = controller ? MSG(id, id)((id) objc_getClass("NSWindow"), S("windowWithContentViewController:"), controller) : nil;
    if (window == nil) return nil;
    CGSize size = MSG(CGSize)(controller, S("preferredContentSize"));
    if (size.width > 0 && size.height > 0) MSG(void, CGSize)(window, S("setContentSize:"), size); // (as large as the controller prefers)
    MSG(void, signed char)(window, S("setReleasedWhenClosed:"), 0);
    objc_setAssociatedObject(controller, &sOwnWindow, window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, &sPresenting, [NSValue valueWithNonretainedObject: self], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return window;
}
static void LBForgetOwnWindow(id controller) {
    objc_setAssociatedObject(controller, &sPresenting, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, &sOwnWindow, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void LBPresentAsSheet(id self, SEL cmd, id controller) {
    id parent = MSG(id)(MSG(id)(self, S("view")), S("window")), window = parent ? LBOwnWindow(self, controller) : nil;
    if (window) MSG(void, id, id)(parent, S("beginSheet:completionHandler:"), window, nil);
}
static void LBPresentAsModalWindow(id self, SEL cmd, id controller) {
    id window = [[LBOwnWindow(self, controller) retain] autorelease];
    if (window == nil) return;
    [[controller retain] autorelease];
    id title = MSG(id)(controller, S("title"));
    if (title) MSG(void, id)(window, S("setTitle:"), title);
    MSG(void)(window, S("center"));
    MSG(long, id)(APP, S("runModalForWindow:"), window);
    if (objc_getAssociatedObject(controller, &sOwnWindow) == window) LBForgetOwnWindow(controller); // (closed with its button)
}
static BOOL LBDismissOwnWindow(id controller) {
    id window = [[objc_getAssociatedObject(controller, &sOwnWindow) retain] autorelease];
    if (window == nil) return NO;
    LBForgetOwnWindow(controller);
    id parent = has(window, "sheetParent") ? MSG(id)(window, S("sheetParent")) : nil;
    if (parent) MSG(void, id)(parent, S("endSheet:"), window);
    else {
        if (MSG(id)(APP, S("modalWindow")) == window) MSG(void)(APP, S("stopModal"));
        MSG(void)(window, S("close"));
    }
    return YES;
}
static void LBDismissViewController(id self, SEL cmd, id controller) {
    if (LBDismissOwnWindow(controller)) return;
    id popover = [objc_getAssociatedObject(controller, &sPopover) retain]; // (closing lets go of both)
    MSG(void)(popover, S("close"));
    [popover release];
}
static id LBPresentingViewController(id self, SEL cmd) { return [objc_getAssociatedObject(self, &sPresenting) nonretainedObjectValue]; }
static void LBDismissController(id self, SEL cmd, id sender) {
    if (objc_getAssociatedObject(self, &sPopover) != nil || objc_getAssociatedObject(self, &sOwnWindow) != nil) { LBDismissViewController(nil, NULL, self); return; }
    id window = MSG(id)(MSG(id)(self, S("view")), S("window"));
    if (has(self, "window")) window = MSG(id)(self, S("window")); // (a window controller has it as well)
    id parent = has(window, "sheetParent") ? MSG(id)(window, S("sheetParent")) : nil;
    if (parent) MSG(void, id)(parent, S("endSheet:"), window);
    else MSG(void)(window, S("close"));
}

// NSCollectionView: items come and go without the animation.
static void LBBatchUpdates(id self, SEL cmd, void (^updates)(void), void (^completion)(BOOL)) {
    if (updates) updates();
    MSG(void)(self, S("reloadData"));
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); });
}
static void LBReloadForItems(id self, SEL cmd, id paths) { MSG(void)(self, S("reloadData")); }

// NSBrowser
static long LBVisibleColumns(id self, SEL cmd) {
    long first = MSG(long)(self, S("firstVisibleColumn")), last = MSG(long)(self, S("lastVisibleColumn"));
    return last >= first && last >= 0 ? last - first + 1 : 0;
}
static void LBScrollRow(id self, SEL cmd, long row, long column) {
    id matrix = has(self, "matrixInColumn:") ? MSG(id, long)(self, S("matrixInColumn:"), column) : nil;
    if (has(matrix, "scrollCellToVisibleAtRow:column:")) MSG(void, long, long)(matrix, S("scrollCellToVisibleAtRow:column:"), row, 0);
}

static CGRect LBFrameOfRow(id self, SEL cmd, long row, long column) {
    id matrix = has(self, "matrixInColumn:") ? MSG(id, long)(self, S("matrixInColumn:"), column) : nil;
    if (matrix == nil || row < 0 || row >= MSG(long)(matrix, S("numberOfRows"))) return CGRectZero;
    CGRect cell = ((CGRect (*)(id, SEL, long, long)) objc_msgSend_stret)(matrix, S("cellFrameAtRow:column:"), row, 0);
    return ((CGRect (*)(id, SEL, CGRect, id)) objc_msgSend_stret)(self, S("convertRect:fromView:"), cell, matrix);
}
static signed char LBMayDragRows(id self, SEL cmd, id rows, long column, id event) { return 1; }

// Panels: whether files that lie in iCloud are fetched. There are none; what was set is what is answered.
static signed char LBAnswerSet(id self, SEL cmd) { return [objc_getAssociatedObject(self, cmd) boolValue]; }
static void LBSetDownloads(id self, SEL cmd, signed char yes) { objc_setAssociatedObject(self, S("canDownloadUbiquitousContents"), [NSNumber numberWithBool: yes], OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
static void LBSetConflicts(id self, SEL cmd, signed char yes) { objc_setAssociatedObject(self, S("canResolveUbiquitousConflicts"), [NSNumber numberWithBool: yes], OBJC_ASSOCIATION_RETAIN_NONATOMIC); }

// A path is as large as its components beside each other, and nothing without any. (It answered a cell's "as large as you like", 10000 points: the titles
// beside it in Logic's recording settings had no room left.)
static CGSize LBPathCellSize(id self, SEL cmd) {
    CGSize size = {0, 0};
    for (id cell in MSG(id)(self, S("pathComponentCells"))) {
        CGSize one = MSG(CGSize)(cell, S("cellSize"));
        if (one.width < 10000) size.width += one.width;
        if (one.height < 10000 && one.height > size.height) size.height = one.height;
    }
    return size;
}

static void LBCompress(id self, SEL cmd, id options) {}
static CGSize LBMinimumSize(id self, SEL cmd, id options) { return MSG(CGSize)(self, S("intrinsicContentSize")); }
static id LBNoCompression(id self, SEL cmd) { id c = (id) objc_getClass("NSUserInterfaceCompressionOptions"); return c ? [MSG(id)(MSG(id)(c, S("alloc")), S("init")) autorelease] : nil; }

static void LBAddRowWithCells(id self, SEL cmd, id cells) { MSG(void, long, id)(self, S("insertRow:withCells:"), MSG(long)(self, S("numberOfRows")), cells); }
static id LBHighlightedItem(id self, SEL cmd) {
    for (id window in MSG(id)(APP, S("windows"))) {
        id view = has(window, "menuView") ? MSG(id)(window, S("menuView")) : nil;
        if (view != nil && MSG(id)(view, S("menu")) == self) return MSG(id)(view, S("itemAtSelectedIndex"));
    }
    return nil;
}
static id LBImageWithSymbol(id self, SEL cmd, id name, id bundle, double value) {
    id image = has(self, "imageWithSymbolName:bundle:") ? MSG(id, id, id)(self, S("imageWithSymbolName:bundle:"), name, bundle) : nil;
    if (image == nil && has(bundle, "imageForResource:")) image = MSG(id, id)(bundle, S("imageForResource:"), name);
    return image ? image : MSG(id, id, id)(self, S("imageWithSystemSymbolName:accessibilityDescription:"), name, nil);
}
static CGRect LBLineFragment(id self, SEL cmd, unsigned long glyph, NSRange *range, signed char without) {
    return ((CGRect (*)(id, SEL, unsigned long, NSRange *)) objc_msgSend_stret)(self, S("lineFragmentRectForGlyphAtIndex:effectiveRange:"), glyph, range);
}
static void LBAddChildWindow(id self, SEL cmd, id child, long order, signed char share) { MSG(void, id, long)(self, S("addChildWindow:ordered:"), child, order); }
static id LBCopyDragCursor(id self, SEL cmd) { return [MSG(id)(self, S("dragCopyCursor")) retain]; } // (a method named copy gives the object away)
static double LBKeyRepeatDelay(id self, SEL cmd) { return 0.5; }
static double LBKeyRepeatInterval(id self, SEL cmd) { return 1.0 / 30; }
static signed char LBNo(id self, SEL cmd) { return 0; }

static void add(const char *name, BOOL ofClass, const char *selector, IMP imp, const char *types) {
    Class c = objc_getClass(name);
    if (c == Nil) return;
    if (ofClass) c = object_getClass((id) c);
    if (!class_getInstanceMethod(c, S(selector))) class_addMethod(c, S(selector), imp, types);
}
// CGPathGetTypeID and CGFontGetTypeID were numbers no object answered to, so CFGetTypeID(path) == CGPathGetTypeID() never held: an
// application that looks at what it was given (MACGPathUtilities, for every shape set as a CGPath) went on without a path, and the
// coloured rings of Logic's knobs were never drawn. The other CoreGraphics types tell their type already.
static CFTypeID (*sPathType)(void), (*sFontType)(void);
static CFTypeID LBPathType(id self, SEL cmd) { return sPathType(); }
static CFTypeID LBFontType(id self, SEL cmd) { return sFontType(); }

// +[NSColor colorWithCIColor:]: the same components in the sRGB space. (Step FX colours its scrollers this way; its editor was given
// up for the plain list of controls.)
static id LBColorWithCIColor(id cls, SEL cmd, id color) {
    if (color == nil) return nil;
    CGFloat r = MSG(CGFloat)(color, S("red")), g = MSG(CGFloat)(color, S("green")), b = MSG(CGFloat)(color, S("blue")), a = MSG(CGFloat)(color, S("alpha"));
    return ((id (*)(id, SEL, CGFloat, CGFloat, CGFloat, CGFloat)) objc_msgSend)(cls, S("colorWithSRGBRed:green:blue:alpha:"), r, g, b, a);
}

// Is this the window of the modal session? (MAToolKit asks it of every window before it brings one to the front.)
static signed char LBIsModalPanel(id self, SEL cmd) { return MSG(id)(APP, S("modalWindow")) == self; }
// -[NSCollectionView makeItemWithIdentifier:forIndexPath:]: registering is optional where the identifier is the name of an item class, or of a nib beside
// the data source. (The icons of Logic's "Assign Track Icon".)
static id (*sMakeItem)(id, SEL, id, id);
static id LBMakeItem(id self, SEL cmd, id identifier, id path) {
    Ivar classes = class_getInstanceVariable(object_getClass(self), "_itemClasses"), nibs = class_getInstanceVariable(object_getClass(self), "_itemNibs");
    if (identifier && classes && nibs && ![(id) object_getIvar(self, classes) objectForKey: identifier] && ![(id) object_getIvar(self, nibs) objectForKey: identifier]) {
        id source = MSG(id)(self, S("dataSource")), nib = nil; NSBundle *in[2] = {source ? [NSBundle bundleForClass: object_getClass(source)] : nil, [NSBundle mainBundle]};
        for (int i = 0; i < 2 && !nib; i++) if ([in[i] pathForResource: identifier ofType: @"nib"]) nib = MSG(id, id, id)([objc_getClass("NSNib") alloc], S("initWithNibNamed:bundle:"), identifier, in[i]);
        Class item = objc_getClass("NSCollectionViewItem"), named = nib ? Nil : NSClassFromString(identifier), k = named; while (k && k != item) k = class_getSuperclass(k);
        if (nib) { MSG(void, id, id)(self, S("registerNib:forItemWithIdentifier:"), nib, identifier); [nib release]; }
        else if (k) MSG(void, Class, id)(self, S("registerClass:forItemWithIdentifier:"), named, identifier);
    }
    return sMakeItem(self, cmd, identifier, path);
}

// -[NSURL fileReferenceURL] answered nil for every file. MACore finds a file's real place with [[url fileReferenceURL] filePathURL]
// (for a new file: that of its folder), so Logic had no place to export MIDI to and wrote nothing. This file system keeps no
// file numbers that can be asked for by path; as on a volume without them, the answer is the file's own path. A file that is not there has none.
static id (*sReference)(id, SEL), (*sFilePath)(id, SEL);
static id LBFileReferenceURL(id self, SEL cmd) {
    id got = sReference(self, cmd); BOOL folder = NO; NSString *path;
    if (got || ![self isFileURL] || (path = [self path]) == nil || ![[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &folder]) return got;
    return MSG(id, id, signed char)((id) objc_getClass("NSURL"), S("fileURLWithPath:isDirectory:"), path, folder);
}
static id LBFilePathURL(id self, SEL cmd) { id got = sFilePath(self, cmd); return got ? got : [self isFileURL] ? [[self retain] autorelease] : nil; }

// -[NSDictionary boolForKey:] and its relatives: small readers macOS keeps on every dictionary. Without the first, the Project Audio
// window opened empty and unseen.
static signed char LBDictionaryBool(id self, SEL cmd, id key) { id v = [(NSDictionary *) self objectForKey: key]; return has(v, "boolValue") ? [v boolValue] : NO; }
static long LBDictionaryInteger(id self, SEL cmd, id key) { id v = [(NSDictionary *) self objectForKey: key]; return has(v, "integerValue") ? [v integerValue] : 0; }
static double LBDictionaryDouble(id self, SEL cmd, id key) { id v = [(NSDictionary *) self objectForKey: key]; return has(v, "doubleValue") ? [v doubleValue] : 0; }
static float LBDictionaryFloat(id self, SEL cmd, id key) { return (float) LBDictionaryDouble(self, cmd, key); }

__attribute__((constructor)) static void LBInstallMissingMethods(void) {
    add("NSDictionary", NO, "boolForKey:", (IMP) LBDictionaryBool, "c24@0:8@16");
    add("NSDictionary", NO, "integerForKey:", (IMP) LBDictionaryInteger, "q24@0:8@16");
    add("NSDictionary", NO, "doubleForKey:", (IMP) LBDictionaryDouble, "d24@0:8@16");
    add("NSDictionary", NO, "floatForKey:", (IMP) LBDictionaryFloat, "f24@0:8@16");
    Class url = objc_getClass("NSURL"); Method reference = url ? class_getInstanceMethod(url, S("fileReferenceURL")) : NULL, place = url ? class_getInstanceMethod(url, S("filePathURL")) : NULL;
    if (reference) sReference = (id (*)(id, SEL)) method_setImplementation(reference, (IMP) LBFileReferenceURL);
    if (place) sFilePath = (id (*)(id, SEL)) method_setImplementation(place, (IMP) LBFilePathURL);
    add("NSWindow", NO, "isModalPanel", (IMP) LBIsModalPanel, "c16@0:8");
    add("NSColor", YES, "colorWithCIColor:", (IMP) LBColorWithCIColor, "@24@0:8@16");
    Class path = objc_getClass("O2Path"), font = objc_getClass("O2Font");
    sPathType = (CFTypeID (*)(void)) dlsym(RTLD_DEFAULT, "CGPathGetTypeID"); sFontType = (CFTypeID (*)(void)) dlsym(RTLD_DEFAULT, "CGFontGetTypeID");
    if (path && sPathType) class_addMethod(path, S("_cfTypeID"), (IMP) LBPathType, "Q16@0:8");
    Class grid = objc_getClass("NSCollectionView"); Method make = grid ? class_getInstanceMethod(grid, S("makeItemWithIdentifier:forIndexPath:")) : NULL; if (make) sMakeItem = (id (*)(id, SEL, id, id)) method_setImplementation(make, (IMP) LBMakeItem);
    if (font && sFontType) class_addMethod(font, S("_cfTypeID"), (IMP) LBFontType, "Q16@0:8");
    add("NSView", NO, "beginDraggingSessionWithItems:gesture:source:", (IMP) LBDragWithGesture, "@40@0:8@16@24@32");
    Class app = objc_getClass("NSApplication"), session = objc_getClass("NSDraggingSession");
    Method send = app ? class_getInstanceMethod(app, S("sendEvent:")) : NULL, start = session ? class_getInstanceMethod(session, S("_start")) : NULL;
    if (send && start) { sSendEvent = method_setImplementation(send, (IMP) LBSendEvent); sStartDrag = method_setImplementation(start, (IMP) LBStartDrag); }
    add("NSViewController", NO, "presentViewController:asPopoverRelativeToRect:ofView:preferredEdge:behavior:", (IMP) LBPresentAsPopover, "v80@0:8@16{CGRect={CGPoint=dd}{CGSize=dd}}24@56Q64q72");
    add("NSViewController", NO, "dismissViewController:", (IMP) LBDismissViewController, "v24@0:8@16");
    add("NSViewController", NO, "presentingViewController", (IMP) LBPresentingViewController, "@16@0:8");
    add("NSViewController", NO, "dismissController:", (IMP) LBDismissController, "v24@0:8@16");
    add("NSWindowController", NO, "dismissController:", (IMP) LBDismissController, "v24@0:8@16");
    add("NSCollectionView", NO, "performBatchUpdates:completionHandler:", (IMP) LBBatchUpdates, "v32@0:8@?16@?24");
    add("NSCollectionView", NO, "insertItemsAtIndexPaths:", (IMP) LBReloadForItems, "v24@0:8@16");
    add("NSCollectionView", NO, "deleteItemsAtIndexPaths:", (IMP) LBReloadForItems, "v24@0:8@16");
    add("NSBrowser", NO, "numberOfVisibleColumns", (IMP) LBVisibleColumns, "q16@0:8");
    add("NSBrowser", NO, "scrollRowToVisible:inColumn:", (IMP) LBScrollRow, "v32@0:8q16q24");
    add("NSBrowser", NO, "frameOfRow:inColumn:", (IMP) LBFrameOfRow, "{CGRect={CGPoint=dd}{CGSize=dd}}32@0:8q16q24");
    add("NSBrowser", NO, "canDragRowsWithIndexes:inColumn:withEvent:", (IMP) LBMayDragRows, "c40@0:8@16q24@32");
    add("NSOpenPanel", NO, "canDownloadUbiquitousContents", (IMP) LBAnswerSet, "c16@0:8");
    add("NSOpenPanel", NO, "setCanDownloadUbiquitousContents:", (IMP) LBSetDownloads, "v20@0:8c16");
    add("NSOpenPanel", NO, "canResolveUbiquitousConflicts", (IMP) LBAnswerSet, "c16@0:8");
    add("NSOpenPanel", NO, "setCanResolveUbiquitousConflicts:", (IMP) LBSetConflicts, "v20@0:8c16");
    add("NSViewController", NO, "presentViewControllerAsSheet:", (IMP) LBPresentAsSheet, "v24@0:8@16");
    add("NSViewController", NO, "presentViewControllerAsModalWindow:", (IMP) LBPresentAsModalWindow, "v24@0:8@16");
    Class path_ = objc_getClass("NSPathCell"); // (a cell's own answer is inherited: this one is laid over it)
    if (path_) class_addMethod(path_, S("cellSize"), (IMP) LBPathCellSize, "{CGSize=dd}16@0:8");
    add("NSMatrix", NO, "addRowWithCells:", (IMP) LBAddRowWithCells, "v24@0:8@16");
    const char *const compressed[] = {"NSButton", "NSSegmentedControl"}; // (no control here draws itself narrower: what may be left out never is)
    for (int i = 0; i < 2; i++) {
        add(compressed[i], NO, "compressWithPrioritizedCompressionOptions:", (IMP) LBCompress, "v24@0:8@16");
        add(compressed[i], NO, "minimumSizeWithPrioritizedCompressionOptions:", (IMP) LBMinimumSize, "{CGSize=dd}24@0:8@16");
        add(compressed[i], NO, "activeCompressionOptions", (IMP) LBNoCompression, "@16@0:8");
    }
    add("NSMenu", NO, "highlightedItem", (IMP) LBHighlightedItem, "@16@0:8");
    add("NSImage", YES, "imageWithSymbolName:bundle:variableValue:", (IMP) LBImageWithSymbol, "@40@0:8@16@24d32");
    add("NSLayoutManager", NO, "lineFragmentRectForGlyphAtIndex:effectiveRange:withoutAdditionalLayout:", (IMP) LBLineFragment, "{CGRect={CGPoint=dd}{CGSize=dd}}36@0:8Q16^{_NSRange=QQ}24c32");
    add("NSWindow", NO, "addChildWindow:ordered:shareKey:", (IMP) LBAddChildWindow, "v36@0:8@16q24c32");
    add("NSCursor", YES, "_copyDragCursor", (IMP) LBCopyDragCursor, "@16@0:8");
    add("NSEvent", YES, "keyRepeatDelay", (IMP) LBKeyRepeatDelay, "d16@0:8");
    add("NSEvent", YES, "keyRepeatInterval", (IMP) LBKeyRepeatInterval, "d16@0:8");
    add("NSScreen", YES, "screensHaveSeparateSpaces", (IMP) LBNo, "c16@0:8");
}
