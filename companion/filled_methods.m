// LogicBridge (R564): what Apple documents for AppKit's classes, Logic's frameworks send or hand on to their superclass, and this AppKit did not have or only
// reported as missing. Found by comparing, class by class, what is documented with what is there (quellen/teststand/r564/apiscan.py, stubscan.py). The one
// that was noticed: -[NSCell acceptsFirstResponder]. The fields of Logic's control bar (tempo, position, time signature) ask their cell for it at every press;
// the exception ended the gesture, so dragging and a double click did nothing.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define C(name) ((id) objc_getClass(name))
#define APP MSG(id)(C("NSApplication"), S("sharedApplication"))
#define RECT "{CGRect={CGPoint=dd}{CGSize=dd}}"
static BOOL has(id o, const char *s) { return o != nil && class_respondsToSelector(object_getClass(o), S(s)); }
static id kept(id self, const char *what) { return objc_getAssociatedObject(self, S(what)); }
static void keep(id self, const char *what, id value) { objc_setAssociatedObject(self, S(what), value, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
static void redraw(id self) { if (has(self, "setNeedsDisplay:")) MSG(void, signed char)(self, S("setNeedsDisplay:"), 1); }

static signed char LBNo(id self, SEL cmd) { return 0; }
static signed char LBYes(id self, SEL cmd) { return 1; }
static id LBNil(id self, SEL cmd) { return nil; }
static long LBZero(id self, SEL cmd) { return 0; }
static void LBQuiet(id self, SEL cmd) { }
static void LBQuietAbout(id self, SEL cmd, id about) { }
static void LBQuietFlag(id self, SEL cmd, signed char flag) { }

// Cells
static signed char LBCellAcceptsKeys(id self, SEL cmd) { return MSG(signed char)(self, S("isEnabled")) && !(has(self, "refusesFirstResponder") && MSG(signed char)(self, S("refusesFirstResponder"))); }
static id LBCellKey(id self, SEL cmd) { return @""; }
static long LBCellCompare(id self, SEL cmd, id other) {
    if (!has(other, "stringValue")) [NSException raise: @"NSBadComparisonException" format: @"compare: with %@", other];
    return [MSG(NSString *)(self, S("stringValue")) compare: MSG(NSString *)(other, S("stringValue"))];
}
static long LBCellAttribute(id self, SEL cmd, unsigned long which) {
    switch (which) {
        case 0: return !MSG(signed char)(self, S("isEnabled"));
        case 1: return MSG(long)(self, S("state"));
        case 3: return MSG(signed char)(self, S("isEditable"));
        case 5: return MSG(signed char)(self, S("isHighlighted"));
        case 6: return MSG(signed char)(self, S("isBordered"));
    }
    return 0;
}
static void LBCellSetAttribute(id self, SEL cmd, unsigned long which, long value) {
    switch (which) {
        case 0: MSG(void, signed char)(self, S("setEnabled:"), !value); break;
        case 1: MSG(void, long)(self, S("setState:"), value); break;
        case 3: MSG(void, signed char)(self, S("setEditable:"), value != 0); break;
        case 5: MSG(void, signed char)(self, S("setHighlighted:"), value != 0); break;
        case 6: MSG(void, signed char)(self, S("setBordered:"), value != 0); break;
    }
}
static id LBCellHighlight(id self, SEL cmd, CGRect frame, id view) { return MSG(id)(C("NSColor"), S("selectedControlColor")); }
static void LBCellDelay(id self, SEL cmd, float *delay, float *interval) { if (delay) *delay = 0.2f; if (interval) *interval = 0.025f; }
static unsigned long LBCellHit(id self, SEL cmd, id event, CGRect frame, id view) { // 1 content, 2 text that can be edited, 4 something that tracks the mouse
    CGPoint at = MSG(CGPoint, CGPoint, id)(view, S("convertPoint:fromView:"), MSG(CGPoint)(event, S("locationInWindow")), nil);
    if (!CGRectContainsPoint(frame, at)) return 0;
    BOOL enabled = MSG(signed char)(self, S("isEnabled")), text = MSG(unsigned long)(self, S("type")) == 1, control = [self isKindOfClass: (Class) C("NSButtonCell")] || [self isKindOfClass: (Class) C("NSSliderCell")] || [self isKindOfClass: (Class) C("NSSegmentedCell")] || [self isKindOfClass: (Class) C("NSStepperCell")];
    return 1 | (enabled && text && MSG(signed char)(self, S("isEditable")) ? 2 : 0) | (enabled && control ? 4 : 0);
}
static CGRect LBCellExpansion(id self, SEL cmd, CGRect frame, id view) { return CGRectZero; }
static void LBCellDrawExpansion(id self, SEL cmd, CGRect frame, id view) { MSG(void, CGRect, id)(self, S("drawInteriorWithFrame:inView:"), frame, view); }

// Responders and views
static signed char LBNotAlong(id self, SEL cmd, long axis) { return 0; }
static signed char LBMayRespond(id self, SEL cmd, id responder, id event) { return 1; }
static void LBHandOn(id self, SEL cmd, id event) { id next = MSG(id)(self, S("nextResponder")); if (next && class_respondsToSelector(object_getClass(next), cmd)) MSG(void, id)(next, cmd, event); }
static void LBEndEditing(id self, SEL cmd, id text) { id cell = MSG(id)(self, S("selectedCell")); if (has(cell, "endEditing:")) MSG(void, id)(cell, S("endEditing:"), text); }

// What a control says for its cell
static void LBCellFlag(id self, SEL cmd, signed char flag) { id cell = MSG(id)(self, S("cell")); if (cell && class_respondsToSelector(object_getClass(cell), cmd)) MSG(void, signed char)(cell, cmd, flag); }
static void LBButtonGetDelay(id self, SEL cmd, float *delay, float *interval) { MSG(void, float *, float *)(MSG(id)(self, S("cell")), S("getPeriodicDelay:interval:"), delay, interval); }
static void LBButtonSetDelay(id self, SEL cmd, float delay, float interval) { MSG(void, float, float)(MSG(id)(self, S("cell")), S("setPeriodicDelay:interval:"), delay, interval); }
static unsigned long LBSliderType(id self, SEL cmd) { return MSG(unsigned long)(MSG(id)(self, S("cell")), S("sliderType")); }
static void LBSetSliderType(id self, SEL cmd, unsigned long type) { MSG(void, unsigned long)(MSG(id)(self, S("cell")), S("setSliderType:"), type); redraw(self); }
static void LBAttachPopUp(id self, SEL cmd, CGRect frame, id view) { MSG(void, CGRect, id)(self, S("performClickWithFrame:inView:"), frame, view); }
static id (*sAlternate)(id, SEL);
static id LBAlternateTitle(id self, SEL cmd) {
    NSAttributedString *own = kept(self, "attributedAlternateTitle");
    return own && [[own string] isEqual: MSG(id)(self, S("alternateTitle"))] ? own : sAlternate(self, cmd);
}
static void LBSetAlternateTitle(id self, SEL cmd, NSAttributedString *title) {
    MSG(void, id)(self, S("setAlternateTitle:"), title ? [title string] : @""); id own = [title copy]; keep(self, "attributedAlternateTitle", own); [own release];
}

// Gradients in rings
static CGGradientRef gradientOf(id self) {
    long n = MSG(long)(self, S("numberOfColorStops")); if (n < 1) return NULL;
    CFMutableArrayRef colors = CFArrayCreateMutable(NULL, n, &kCFTypeArrayCallBacks); CGFloat *at = calloc(n, sizeof *at);
    for (long i = 0; i < n; i++) {
        id color = nil; MSG(void, id *, CGFloat *, long)(self, S("getColor:location:atIndex:"), &color, &at[i], i);
        CGColorRef c = color ? MSG(CGColorRef)(color, S("CGColor")) : NULL; if (c) CFArrayAppendValue(colors, c);
    }
    CGGradientRef made = CFArrayGetCount(colors) == n ? CGGradientCreateWithColors(NULL, colors, at) : NULL;
    CFRelease(colors); free(at); return made;
}
static CGContextRef drawing(void) { id now = MSG(id)(C("NSGraphicsContext"), S("currentContext")); return now ? MSG(CGContextRef)(now, S("graphicsPort")) : NULL; }
static void LBDrawRings(id self, SEL cmd, CGPoint from, double inner, CGPoint to, double outer, unsigned long options) {
    CGContextRef context = drawing(); CGGradientRef gradient = context ? gradientOf(self) : NULL; if (!gradient) return;
    CGContextDrawRadialGradient(context, gradient, from, inner, to, outer, (CGGradientDrawingOptions) (options & 3)); CGGradientRelease(gradient);
}
static void ringsIn(id self, CGRect r, CGPoint center) { // from the point (-1 to 1 each way) to the farthest corner
    CGPoint at = CGPointMake(CGRectGetMidX(r) + center.x * r.size.width / 2, CGRectGetMidY(r) + center.y * r.size.height / 2);
    double x = fmax(at.x - CGRectGetMinX(r), CGRectGetMaxX(r) - at.x), y = fmax(at.y - CGRectGetMinY(r), CGRectGetMaxY(r) - at.y);
    LBDrawRings(self, NULL, at, 0, at, hypot(x, y), 3);
}
static void LBDrawRingsInRect(id self, SEL cmd, CGRect r, CGPoint center) {
    CGContextRef context = drawing(); if (!context || CGRectIsEmpty(r)) return;
    CGContextSaveGState(context); CGContextClipToRect(context, r); ringsIn(self, r, center); CGContextRestoreGState(context);
}
static void LBDrawRingsInPath(id self, SEL cmd, id path, CGPoint center) {
    if (path == nil || MSG(signed char)(path, S("isEmpty"))) return;
    MSG(void)(C("NSGraphicsContext"), S("saveGraphicsState")); MSG(void)(path, S("addClip"));
    ringsIn(self, ((CGRect (*)(id, SEL)) objc_msgSend_stret)(path, S("bounds")), center);
    MSG(void)(C("NSGraphicsContext"), S("restoreGraphicsState"));
}

// Tables and outlines
static signed char LBMayDrag(id self, SEL cmd, id rows, CGPoint at) { return 1; }
static id LBDragPicture(id self, SEL cmd, id rows, id columns, id event, CGPoint *offset) {
    return has(self, "dragImageForRows:event:dragImageOffset:") ? MSG(id, id, id, CGPoint *)(self, S("dragImageForRows:event:dragImageOffset:"), rows, event, offset) : nil;
}
static void LBRowView(id self, SEL cmd, id view, long row) { }
static long LBChildren(id self, SEL cmd, id item) { return MSG(long, id, id)(MSG(id)(self, S("dataSource")), S("outlineView:numberOfChildrenOfItem:"), self, item); }
static id LBChild(id self, SEL cmd, long index, id item) { return MSG(id, id, long, id)(MSG(id)(self, S("dataSource")), S("outlineView:child:ofItem:"), self, index, item); }
static long LBChildIndex(id self, SEL cmd, id item) {
    id parent = MSG(id, id)(self, S("parentForItem:"), item);
    for (long i = 0, n = LBChildren(self, cmd, parent); i < n; i++) if (LBChild(self, cmd, i, parent) == item) return i;
    return -1;
}

// Menus
static double LBMenuWidth(id self, SEL cmd) { return [kept(self, "minimumWidth") doubleValue]; }
static void LBSetMenuWidth(id self, SEL cmd, double width) { keep(self, "minimumWidth", [NSNumber numberWithDouble: width]); }
static long LBMenuMode(id self, SEL cmd) { return [kept(self, "selectionMode") integerValue]; }
static void LBSetMenuMode(id self, SEL cmd, long mode) { keep(self, "selectionMode", [NSNumber numberWithInteger: mode]); }
static id LBMenuSelected(id self, SEL cmd) {
    NSMutableArray *on = [NSMutableArray array];
    for (id item in MSG(NSArray *)(self, S("itemArray"))) if (MSG(long)(item, S("state")) == 1) [on addObject: item];
    return on;
}
static void LBSetMenuSelected(id self, SEL cmd, NSArray *on) {
    for (id item in MSG(NSArray *)(self, S("itemArray"))) MSG(void, long)(item, S("setState:"), [on indexOfObjectIdenticalTo: item] != NSNotFound && on != nil);
}
static signed char LBItemLit(id self, SEL cmd) { id menu = MSG(id)(self, S("menu")); return menu != nil && MSG(id)(menu, S("highlightedItem")) == self; }
static signed char LBItemUnseen(id self, SEL cmd) {
    for (id item = self; item != nil; item = MSG(id)(item, S("parentItem"))) if (MSG(signed char)(item, S("isHidden"))) return 1;
    return 0;
}

// Fonts
static id LBFontOfSize(id self, SEL cmd, double size) { return MSG(id, id, double)(C("NSFont"), S("fontWithDescriptor:size:"), MSG(id)(self, S("fontDescriptor")), size); }
static CGRect LBGlyphBox(id self, SEL cmd, unsigned glyph) {
    static CGRect (*boxes)(void *, int, const unsigned short *, CGRect *, CFIndex);
    if (!boxes) *(void **) &boxes = dlsym(RTLD_DEFAULT, "CTFontGetBoundingRectsForGlyphs");
    unsigned short g = (unsigned short) glyph; CGRect box = CGRectZero;
    if (boxes) boxes(self, 0, &g, &box, 1);
    return box;
}

// The browser: columns of matrices
static id columnMatrix(id self, long column) { return column < 0 ? nil : MSG(id, long)(self, S("matrixInColumn:"), column); }
static id LBBrowserCell(id self, SEL cmd, long row, long column) {
    id matrix = columnMatrix(self, column); if (!matrix || row < 0 || row >= MSG(long)(matrix, S("numberOfRows"))) return nil;
    return MSG(id, long, long)(matrix, S("cellAtRow:column:"), row, 0);
}
static signed char LBBrowserAt(id self, SEL cmd, long *row, long *column, CGPoint at) {
    for (long c = MSG(long)(self, S("firstVisibleColumn")), last = MSG(long)(self, S("lastColumn")); c <= last; c++) {
        if (!CGRectContainsPoint(((CGRect (*)(id, SEL, long)) objc_msgSend_stret)(self, S("frameOfColumn:"), c), at)) continue;
        id matrix = columnMatrix(self, c); long r = -1, k = -1;
        CGPoint in = matrix ? MSG(CGPoint, CGPoint, id)(matrix, S("convertPoint:fromView:"), at, self) : at;
        BOOL hit = matrix && ((signed char (*)(id, SEL, long *, long *, CGPoint)) objc_msgSend)(matrix, S("getRow:column:forPoint:"), &r, &k, in);
        if (row) *row = hit ? r : -1;
        if (column) *column = c;
        return hit;
    }
    if (row) *row = -1;
    if (column) *column = -1;
    return 0;
}
static id LBBrowserPath(id self, SEL cmd) {
    NSIndexPath *path = [[NSIndexPath new] autorelease];
    for (long c = 0, last = MSG(long)(self, S("selectedColumn")); c <= last; c++) { long row = MSG(long, long)(self, S("selectedRowInColumn:"), c); if (row < 0) break; path = [path indexPathByAddingIndex: row]; }
    return [path length] ? path : nil;
}
static id LBBrowserPaths(id self, SEL cmd) {
    NSIndexPath *path = LBBrowserPath(self, cmd); if (!path) return [NSArray array];
    NSMutableArray *all = [NSMutableArray array]; NSIndexPath *parent = [path indexPathByRemovingLastIndex];
    NSIndexSet *rows = MSG(id, long)(self, S("selectedRowIndexesInColumn:"), (long) [path length] - 1);
    for (NSUInteger row = [rows firstIndex]; row != NSNotFound; row = [rows indexGreaterThanIndex: row]) [all addObject: [parent indexPathByAddingIndex: row]];
    return all;
}
static void LBBrowserSelect(id self, SEL cmd, NSIndexPath *path) { for (NSUInteger i = 0; i < [path length]; i++) MSG(void, long, long)(self, S("selectRow:inColumn:"), [path indexAtPosition: i], i); }
static void LBBrowserSelectAll(id self, SEL cmd, NSArray *paths) {
    if (![paths count]) return;
    LBBrowserSelect(self, cmd, [paths objectAtIndex: 0]); NSMutableIndexSet *rows = [NSMutableIndexSet indexSet]; NSUInteger depth = [(NSIndexPath *) [paths objectAtIndex: 0] length];
    for (NSIndexPath *path in paths) if ([path length] == depth && depth) [rows addIndex: [path indexAtPosition: depth - 1]];
    if ([rows count] > 1) MSG(void, id, long)(self, S("selectRowIndexes:inColumn:"), rows, (long) depth - 1);
}
static id LBBrowserItem(id self, SEL cmd, NSIndexPath *path) {
    id delegate = MSG(id)(self, S("delegate")), item = has(delegate, "rootItemForBrowser:") ? MSG(id, id)(delegate, S("rootItemForBrowser:"), self) : nil;
    if (!has(delegate, "browser:child:ofItem:")) return nil;
    for (NSUInteger i = 0; i < [path length]; i++) item = MSG(id, id, long, id)(delegate, S("browser:child:ofItem:"), self, [path indexAtPosition: i], item);
    return item;
}
static signed char LBBrowserLeaf(id self, SEL cmd, id item) { id delegate = MSG(id)(self, S("delegate")); return has(delegate, "browser:isLeafItem:") ? MSG(signed char, id, id)(delegate, S("browser:isLeafItem:"), self, item) : 0; }
static signed char LBBrowserLoaded(id self, SEL cmd) { return MSG(long)(self, S("lastColumn")) >= 0; }
static double LBBrowserWidth(id self, SEL cmd, long column) { return ((CGRect (*)(id, SEL, long)) objc_msgSend_stret)(self, S("frameOfColumn:"), column).size.width; }

static void LBMatrixSort(id self, SEL cmd, SEL how) {
    long rows = MSG(long)(self, S("numberOfRows")), columns = MSG(long)(self, S("numberOfColumns")); NSArray *sorted = [MSG(NSArray *)(self, S("cells")) sortedArrayUsingSelector: how];
    for (long i = 0; i < rows * columns && i < (long) [sorted count]; i++) MSG(void, id, long, long)(self, S("putCell:atRow:column:"), [sorted objectAtIndex: i], i / columns, i % columns);
}
static signed char LBMayEdit(id self, SEL cmd, id text) {
    id delegate = MSG(id)(self, S("delegate"));
    return has(delegate, "control:textShouldBeginEditing:") ? MSG(signed char, id, id)(delegate, S("control:textShouldBeginEditing:"), self, text) : 1;
}

// Values that are set and read again
#define OBJECT(get, name) static id get(id self, SEL cmd) { return kept(self, name); }
OBJECT(LBToolTip, "toolTip") OBJECT(LBPlaceholder, "placeholderString") OBJECT(LBPathTypes, "allowedTypes") OBJECT(LBSymbol, "symbolConfiguration") OBJECT(LBTabImage, "image")
static void LBSetToolTip(id self, SEL cmd, id v) { keep(self, "toolTip", v); }
static void LBSetPlaceholder(id self, SEL cmd, id v) { keep(self, "placeholderString", v); }
static void LBSetPathTypes(id self, SEL cmd, id v) { keep(self, "allowedTypes", v); }
static void LBSetTabImage(id self, SEL cmd, id v) { keep(self, "image", v); }
static void LBSetSymbol(id self, SEL cmd, id v) {
    keep(self, "symbolConfiguration", v); id image = MSG(id)(self, S("image")), made = image && v && has(image, "imageWithSymbolConfiguration:") ? MSG(id, id)(image, S("imageWithSymbolConfiguration:"), v) : nil;
    if (made) MSG(void, id)(self, S("setImage:"), made);
}
static double LBAmount(id self, SEL cmd) { return [kept(self, "amount") doubleValue]; }
static void LBSetAmount(id self, SEL cmd, double v) { keep(self, "amount", [NSNumber numberWithDouble: v]); }

// Toolbars, windows, layers
static void LBSetToolbarItems(id self, SEL cmd, NSArray *names) {
    if ([MSG(NSArray *)(self, S("itemIdentifiers")) isEqual: names]) return;
    for (long i = (long) [MSG(NSArray *)(self, S("items")) count] - 1; i >= 0; i--) MSG(void, long)(self, S("removeItemAtIndex:"), i);
    for (id name in names) MSG(void, id, long)(self, S("insertItemWithItemIdentifier:atIndex:"), name, [MSG(NSArray *)(self, S("items")) count]);
}
static void LBDiscard(id self, SEL cmd, unsigned long mask, id event) { MSG(void, unsigned long, id)(APP, S("discardEventsMatchingMask:beforeEvent:"), mask, event); }
static CGRect LBBoxBorder(id self, SEL cmd) {
    CGRect r = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(self, S("bounds")); unsigned long title = MSG(unsigned long)(self, S("titlePosition"));
    if (title == 0 || ![MSG(NSString *)(self, S("title")) length]) return r;
    double height = MSG(CGSize)(MSG(id)(self, S("titleCell")), S("cellSize")).height, half = title == 2 || title == 5 ? height / 2 : title == 1 || title == 4 ? height : 0; // over, on, under the line; at the top or the bottom
    if (title <= 3) r.size.height -= half; else { r.origin.y += half; r.size.height -= half; }
    return r;
}
static signed char LBOverlay(id self, SEL cmd) { return self == C("NSScroller"); }
static CGSize LBLayerPreferred(id self, SEL cmd) { return ((CGRect (*)(id, SEL)) objc_msgSend_stret)(self, S("bounds")).size; }
static id LBSame(id self, SEL cmd, id given) { return given; }
static void LBFromTo(id self, SEL cmd, id from, id to) { }

// Methods of AppKit's own that Logic's controls call on what they inherit
static void LBCellSends(id self, SEL cmd, id view) { // the action, as from the control
    SEL action = MSG(SEL)(self, S("action")); if (!action) return;
    if (has(view, "sendAction:to:")) MSG(signed char, SEL, id)(view, S("sendAction:to:"), action, MSG(id)(self, S("target")));
    else MSG(signed char, SEL, id, id)(APP, S("sendAction:to:from:"), action, MSG(id)(self, S("target")), view);
}
static id LBEventIn(id self, SEL cmd, id window) { // the same event, its place counted from another window
    id own = MSG(id)(self, S("window")); long type = MSG(long)(self, S("type"));
    if (window == nil || own == window || !((type >= 1 && type <= 7) || (type >= 25 && type <= 27))) return self;
    CGPoint at = MSG(CGPoint)(self, S("locationInWindow")); if (own) at = MSG(CGPoint, CGPoint)(own, S("convertPointToScreen:"), at);
    at = MSG(CGPoint, CGPoint)(window, S("convertPointFromScreen:"), at);
    return ((id (*)(id, SEL, unsigned long, CGPoint, unsigned long, double, long, id, long, long, float)) objc_msgSend)(C("NSEvent"),
        S("mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:"), type, at, MSG(unsigned long)(self, S("modifierFlags")),
        MSG(double)(self, S("timestamp")), MSG(long)(window, S("windowNumber")), nil, 0, MSG(long)(self, S("clickCount")), 1);
}
static void cycle(BOOL back) {
    NSMutableArray *can = [NSMutableArray array];
    for (id w in MSG(NSArray *)(APP, S("orderedWindows"))) if (MSG(signed char)(w, S("isVisible")) && MSG(signed char)(w, S("canBecomeKeyWindow")) && MSG(id)(w, S("sheetParent")) == nil) [can addObject: w];
    if ([can count] < 2) return;
    if (back) MSG(void, id)([can objectAtIndex: 1], S("makeKeyAndOrderFront:"), nil);
    else MSG(void, id)([can lastObject], S("makeKeyAndOrderFront:"), nil);
}
static void LBCycle(id self, SEL cmd, id sender) { cycle(NO); }
static void LBCycleBack(id self, SEL cmd, id sender) { cycle(YES); }
static signed char LBAlternateLook(id self, SEL cmd, CGRect frame, id view) {
    id window = view ? MSG(id)(view, S("window")) : nil;
    return MSG(signed char)(self, S("isHighlighted")) && window != nil && MSG(signed char)(window, S("isKeyWindow")) && MSG(id)(window, S("firstResponder")) == view;
}
static id LBTableValue(id self, SEL cmd, id column, long row) {
    id source = MSG(id)(self, S("dataSource"));
    return has(source, "tableView:objectValueForTableColumn:row:") ? MSG(id, id, id, long)(source, S("tableView:objectValueForTableColumn:row:"), self, column, row) : nil;
}
// The cell as the delegate of the text it is edited in, and what it makes of the text
static signed char LBMayChange(id self, SEL cmd, id text, NSRange range, id with) { return 1; }
static signed char LBValueFor(id self, SEL cmd, id *value, NSString *text, id *error) {
    id formatter = MSG(id)(self, S("formatter")), made = nil; NSString *why = nil;
    if (formatter == nil) { if (value) *value = text; return 1; }
    BOOL ok = ((signed char (*)(id, SEL, id *, id, NSString **)) objc_msgSend)(formatter, S("getObjectValue:forString:errorDescription:"), &made, text, &why);
    if (value && ok) *value = made;
    if (error) *error = why;
    return ok;
}
static signed char LBAcceptable(id self, SEL cmd, NSString *text) { return ((signed char (*)(id, SEL, id *, id, id *)) objc_msgSend)(self, S("_objectValue:forString:errorDescription:"), NULL, text, NULL); }
static signed char LBValidate(id self, SEL cmd, NSString *text, signed char *handled) { if (handled) *handled = 0; return MSG(signed char, id)(self, S("isEntryAcceptable:"), text); }
static void LBSelectOrEdit(id self, SEL cmd, CGRect frame, id view, id target, id editor, id event, long start, long end) {
    Class cell = objc_getClass("NSCell");
    if (event) ((void (*)(id, SEL, CGRect, id, id, id, id)) class_getMethodImplementation(cell, S("editWithFrame:inView:editor:delegate:event:")))(self, S("editWithFrame:inView:editor:delegate:event:"), frame, view, editor, target, event);
    else ((void (*)(id, SEL, CGRect, id, id, id, long, long)) class_getMethodImplementation(cell, S("selectWithFrame:inView:editor:delegate:start:length:")))(self, S("selectWithFrame:inView:editor:delegate:start:length:"), frame, view, editor, target, start, end - start);
}
static signed char LBNotAt(id self, SEL cmd, id button) { return 0; }

static void add(const char *name, BOOL ofClass, const char *selector, void *imp, const char *types) {
    Class c = objc_getClass(name); if (c && ofClass) c = object_getClass((id) c);
    if (c && !class_getInstanceMethod(c, S(selector))) class_addMethod(c, S(selector), (IMP) imp, types);
}
static IMP put(const char *name, const char *selector, void *imp, const char *types) { // (in place of one that only reports itself as missing)
    Class c = objc_getClass(name); Method m = c ? class_getInstanceMethod(c, S(selector)) : NULL; IMP old = m ? method_getImplementation(m) : NULL;
    if (c && !class_addMethod(c, S(selector), (IMP) imp, types)) method_setImplementation(m, (IMP) imp);
    return old;
}
__attribute__((constructor)) static void LBInstallFilledMethods(void) {
    static const struct { const char *name, *selector; void *imp; const char *types; } methods[] = {
        {"NSCell", "acceptsFirstResponder", LBCellAcceptsKeys, "c16@0:8"}, {"NSCell", "isOpaque", LBNo, "c16@0:8"}, {"NSCell", "keyEquivalent", LBCellKey, "@16@0:8"},
        {"NSCell", "compare:", LBCellCompare, "q24@0:8@16"}, {"NSCell", "cellAttribute:", LBCellAttribute, "q24@0:8Q16"}, {"NSCell", "setCellAttribute:to:", LBCellSetAttribute, "v32@0:8Q16q24"},
        {"NSCell", "highlightColorWithFrame:inView:", LBCellHighlight, "@56@0:8" RECT "16@48"}, {"NSCell", "getPeriodicDelay:interval:", LBCellDelay, "v32@0:8^f16^f24"},
        {"NSCell", "wantsNotificationForMarkedText", LBNo, "c16@0:8"}, {"NSCell", "importsGraphics", LBNo, "c16@0:8"}, {"NSCell", "setImportsGraphics:", LBQuietFlag, "v20@0:8c16"},
        {"NSCell", "hitTestForEvent:inRect:ofView:", LBCellHit, "Q64@0:8@16" RECT "24@56"}, {"NSCell", "expansionFrameWithFrame:inView:", LBCellExpansion, RECT "56@0:8" RECT "16@48"},
        {"NSCell", "drawWithExpansionFrame:inView:", LBCellDrawExpansion, "v56@0:8" RECT "16@48"}, {"NSTextFieldCell", "setWantsNotificationForMarkedText:", LBQuietFlag, "v20@0:8c16"},
        {"NSResponder", "smartMagnifyWithEvent:", LBHandOn, "v24@0:8@16"}, {"NSResponder", "quickLookWithEvent:", LBHandOn, "v24@0:8@16"}, {"NSResponder", "wantsScrollEventsForSwipeTrackingOnAxis:", LBNotAlong, "c24@0:8q16"},
        {"NSResponder", "validateProposedFirstResponder:forEvent:", LBMayRespond, "c32@0:8@16@24"},
        {"NSControl", "endEditing:", LBEndEditing, "v24@0:8@16"}, {"NSView", "draggingEnded:", LBQuietAbout, "v24@0:8@16"}, {"NSView", "updateDraggingItemsForDrag:", LBQuietAbout, "v24@0:8@16"}, {"NSView", "wantsPeriodicDraggingUpdates", LBYes, "c16@0:8"},
        {"NSPopUpButton", "setUsesItemFromMenu:", LBCellFlag, "v20@0:8c16"}, {"NSPopUpButton", "setAltersStateOfSelectedItem:", LBCellFlag, "v20@0:8c16"},
        {"NSPopUpButtonCell", "attachPopUpWithFrame:inView:", LBAttachPopUp, "v56@0:8" RECT "16@48"}, {"NSPopUpButtonCell", "dismissPopUp", LBQuiet, "v16@0:8"},
        {"NSTextField", "importsGraphics", LBNo, "c16@0:8"}, {"NSTextField", "setImportsGraphics:", LBQuietFlag, "v20@0:8c16"}, {"NSSlider", "sliderType", LBSliderType, "Q16@0:8"}, {"NSSlider", "setSliderType:", LBSetSliderType, "v24@0:8Q16"},
        {"NSScrollView", "flashScrollers", LBQuiet, "v16@0:8"}, {"NSTableView", "canDragRowsWithIndexes:atPoint:", LBMayDrag, "c40@0:8@16{CGPoint=dd}24"},
        {"NSTableView", "dragImageForRowsWithIndexes:tableColumns:event:offset:", LBDragPicture, "@48@0:8@16@24@32^{CGPoint=dd}40"}, {"NSTableView", "didAddRowView:forRow:", LBRowView, "v32@0:8@16q24"},
        {"NSOutlineView", "numberOfChildrenOfItem:", LBChildren, "q24@0:8@16"}, {"NSOutlineView", "child:ofItem:", LBChild, "@32@0:8q16@24"}, {"NSOutlineView", "childIndexForItem:", LBChildIndex, "q24@0:8@16"},
        {"NSMenu", "minimumWidth", LBMenuWidth, "d16@0:8"}, {"NSMenu", "setMinimumWidth:", LBSetMenuWidth, "v24@0:8d16"}, {"NSMenu", "selectionMode", LBMenuMode, "q16@0:8"}, {"NSMenu", "setSelectionMode:", LBSetMenuMode, "v24@0:8q16"},
        {"NSMenu", "selectedItems", LBMenuSelected, "@16@0:8"}, {"NSMenu", "setSelectedItems:", LBSetMenuSelected, "v24@0:8@16"}, {"NSMenu", "submenuAction:", LBQuietAbout, "v24@0:8@16"}, {"NSMenu", "sizeToFit", LBQuiet, "v16@0:8"},
        {"NSMenuItem", "isHighlighted", LBItemLit, "c16@0:8"}, {"NSMenuItem", "isHiddenOrHasHiddenAncestor", LBItemUnseen, "c16@0:8"}, {"NSEvent", "context", LBNil, "@16@0:8"},
        {"NSMagnificationGestureRecognizer", "magnification", LBAmount, "d16@0:8"}, {"NSMagnificationGestureRecognizer", "setMagnification:", LBSetAmount, "v24@0:8d16"}, {"NSRotationGestureRecognizer", "rotation", LBAmount, "d16@0:8"},
        {"NSRotationGestureRecognizer", "setRotation:", LBSetAmount, "v24@0:8d16"}, {"NSImageView", "symbolConfiguration", LBSymbol, "@16@0:8"}, {"NSImageView", "setSymbolConfiguration:", LBSetSymbol, "v24@0:8@16"},
        {"NSFont", "isVertical", LBNo, "c16@0:8"}, {"NSFont", "fontWithSize:", LBFontOfSize, "@24@0:8d16"}, {"NSGraphicsContext", "attributes", LBNil, "@16@0:8"},
        {"NSSplitView", "isPaneSplitter", LBNo, "c16@0:8"}, {"NSSplitView", "setIsPaneSplitter:", LBQuietFlag, "v20@0:8c16"},
        {"NSCollectionViewItem", "applyLayoutAttributes:", LBQuietAbout, "v24@0:8@16"}, {"NSCollectionViewItem", "willTransitionFromLayout:toLayout:", LBFromTo, "v32@0:8@16@24"}, {"NSCollectionViewItem", "didTransitionFromLayout:toLayout:", LBFromTo, "v32@0:8@16@24"},
        {"NSCollectionViewItem", "preferredLayoutAttributesFittingAttributes:", LBSame, "@24@0:8@16"},
        {"NSBrowser", "isLoaded", LBBrowserLoaded, "c16@0:8"}, {"NSBrowser", "itemAtIndexPath:", LBBrowserItem, "@24@0:8@16"}, {"NSBrowser", "isLeafItem:", LBBrowserLeaf, "c24@0:8@16"}, {"NSBrowser", "selectionIndexPath", LBBrowserPath, "@16@0:8"},
        {"NSBrowser", "selectionIndexPaths", LBBrowserPaths, "@16@0:8"}, {"NSBrowser", "setSelectionIndexPath:", LBBrowserSelect, "v24@0:8@16"}, {"NSBrowser", "setSelectionIndexPaths:", LBBrowserSelectAll, "v24@0:8@16"},
        {"NSBrowser", "loadedCellAtRow:column:", LBBrowserCell, "@32@0:8q16q24"}, {"NSBrowser", "getRow:column:forPoint:", LBBrowserAt, "c48@0:8^q16^q24{CGPoint=dd}32"}, {"NSBrowser", "widthOfColumn:", LBBrowserWidth, "d24@0:8q16"},
        {"NSBrowser", "allowsTypeSelect", LBNo, "c16@0:8"}, {"NSBrowser", "setAllowsTypeSelect:", LBQuietFlag, "v20@0:8c16"},
        {"NSMatrix", "sortUsingSelector:", LBMatrixSort, "v24@0:8:16"}, {"NSMatrix", "textShouldBeginEditing:", LBMayEdit, "c24@0:8@16"},
        {"NSTabViewItem", "image", LBTabImage, "@16@0:8"}, {"NSTabViewItem", "setImage:", LBSetTabImage, "v24@0:8@16"}, {"NSTabViewItem", "toolTip", LBToolTip, "@16@0:8"}, {"NSTabViewItem", "setToolTip:", LBSetToolTip, "v24@0:8@16"},
        {"NSSavePanel", "isExpanded", LBYes, "c16@0:8"}, {"NSToolbar", "setItemIdentifiers:", LBSetToolbarItems, "v24@0:8@16"}, {"NSVisualEffectView", "interiorBackgroundStyle", LBZero, "q16@0:8"},
        {"NSPathControl", "allowedTypes", LBPathTypes, "@16@0:8"}, {"NSPathControl", "setAllowedTypes:", LBSetPathTypes, "v24@0:8@16"}, {"NSPathControl", "placeholderString", LBPlaceholder, "@16@0:8"}, {"NSPathControl", "setPlaceholderString:", LBSetPlaceholder, "v24@0:8@16"},
        {"NSDocument", "autosavingIsImplicitlyCancellable", LBNo, "c16@0:8"}, {"NSDocument", "backupFileURL", LBNil, "@16@0:8"}, {"NSDocument", "isLocked", LBNo, "c16@0:8"},
        {"NSCell", "_sendActionFrom:", LBCellSends, "v24@0:8@16"}, {"NSEvent", "_eventRelativeToWindow:", LBEventIn, "@24@0:8@16"}, {"NSApplication", "_cycleWindows:", LBCycle, "v24@0:8@16"}, {"NSApplication", "_cycleWindowsBackwards:", LBCycleBack, "v24@0:8@16"},
        {"NSWindow", "_blockHeartBeat:", LBQuietFlag, "v20@0:8c16"}, {"NSWindow", "_defaultButtonPaused", LBNo, "c16@0:8"}, {"NSWindow", "_setDefaultButtonPaused:", LBQuietFlag, "v20@0:8c16"}, {"NSWindow", "_setDefaultButtonIndicatorNeedsDisplay", LBQuiet, "v16@0:8"},
        {"NSCell", "_usingAlternateHighlightColorWithFrame:inView:", LBAlternateLook, "c56@0:8" RECT "16@48"}, {"NSCell", "_updateInvalidatedObjectValue:", LBQuietAbout, "v24@0:8@16"}, {"NSTableView", "_dataSourceValueForColumn:row:", LBTableValue, "@32@0:8@16q24"},
        {"NSSavePanel", "_updateOkButtonEnabledState", LBQuiet, "v16@0:8"}, {"NSView", "_mouseInGroup:", LBNotAt, "c24@0:8@16"},
        {"NSCell", "textView:shouldChangeTextInRange:replacementString:", LBMayChange, "c48@0:8@16{_NSRange=QQ}24@40"}, {"NSCell", "_objectValue:forString:errorDescription:", LBValueFor, "c40@0:8^@16@24^@32"},
        {"NSCell", "isEntryAcceptable:", LBAcceptable, "c24@0:8@16"}, {"NSCell", "_validateEntryString:uiHandled:", LBValidate, "c32@0:8@16^c24"}, {"NSCell", "_selectOrEdit:inView:target:editor:event:start:end:", LBSelectOrEdit, "v96@0:8" RECT "16@48@56@64@72q80q88"},
        {"CALayer", "preferredFrameSize", LBLayerPreferred, "{CGSize=dd}16@0:8"},
    };
    for (unsigned i = 0; i < sizeof methods / sizeof *methods; i++) add(methods[i].name, NO, methods[i].selector, methods[i].imp, methods[i].types);
    add("NSScroller", YES, "isCompatibleWithOverlayScrollers", LBOverlay, "c16@0:8");
    put("NSGradient", "drawFromCenter:radius:toCenter:radius:options:", LBDrawRings, "v72@0:8{CGPoint=dd}16d32{CGPoint=dd}40d56Q64");
    put("NSGradient", "drawInRect:relativeCenterPosition:", LBDrawRingsInRect, "v64@0:8" RECT "16{CGPoint=dd}48");
    put("NSGradient", "drawInBezierPath:relativeCenterPosition:", LBDrawRingsInPath, "v40@0:8@16{CGPoint=dd}24");
    put("NSButton", "getPeriodicDelay:interval:", LBButtonGetDelay, "v32@0:8^f16^f24");
    put("NSButton", "setPeriodicDelay:interval:", LBButtonSetDelay, "v24@0:8f16f20");
    *(IMP *) &sAlternate = put("NSButtonCell", "attributedAlternateTitle", LBAlternateTitle, "@16@0:8");
    put("NSButtonCell", "setAttributedAlternateTitle:", LBSetAlternateTitle, "v24@0:8@16");
    put("NSWindow", "discardEventsMatchingMask:beforeEvent:", LBDiscard, "v32@0:8Q16@24");
    put("NSBox", "borderRect", LBBoxBorder, RECT "16@0:8");
    put("NSFont", "boundingRectForGlyph:", LBGlyphBox, RECT "20@0:8I16");
    put("NSApplication", "deactivate", LBQuiet, "v16@0:8");
    put("NSImageView", "setAllowsCutCopyPaste:", LBQuietFlag, "v20@0:8c16");
}
