// LogicBridge R584: the font panel (Logic: the texts and numbers of the score, "Choose ..." in the score settings). The one of the AppKit here came from a nib in
// English, with a white list nobody could read and a button to press after every choice. This one has the lists of family, style and size and a sample,
// in the words of the program's language, and a choice counts at once, as on macOS. Only the panel's own methods are replaced; the font manager around it
// stays as it is. LB_OLD_FONT_PANEL=1: the one of before.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define S(name) sel_registerName(name)
#define SEND(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
static CGRect frameOf(id view) { return ((CGRect (*)(id, SEL)) objc_msgSend_stret)(view, sel_registerName("frame")); }
#define R(x, y, w, h) CGRectMake(x, y, w, h)
static id cls(const char *name) { return (id) objc_getClass(name); }
static id make(const char *name, CGRect r) { return [SEND(id, CGRect)(SEND(id)(cls(name), S("alloc")), S("initWithFrame:"), r) autorelease]; }
static const struct { const char *language; NSString *title, *family, *style, *size; } kWords[] = {
    {"en", @"Fonts", @"Family", @"Style", @"Size"}, {"de", @"Schriften", @"Familie", @"Schnitt", @"Gr\u00f6\u00dfe"}, {"fr", @"Polices", @"Famille", @"Style", @"Taille"},
    {"es", @"Tipos de letra", @"Familia", @"Estilo", @"Tama\u00f1o"}, {"it", @"Font", @"Famiglia", @"Stile", @"Dimensione"}, {"pt", @"Fontes", @"Fam\u00edlia", @"Estilo", @"Tamanho"},
    {"ja", @"\u30d5\u30a9\u30f3\u30c8", @"\u30d5\u30a1\u30df\u30ea", @"\u30b9\u30bf\u30a4\u30eb", @"\u30b5\u30a4\u30ba"}, {"ko", @"\uc11c\uccb4", @"\uc11c\uccb4 \ubaa8\uc74c", @"\uc2a4\ud0c0\uc77c", @"\ud06c\uae30"},
    {"zh_TW", @"\u5b57\u9ad4", @"\u5b57\u9ad4\u5bb6\u65cf", @"\u6a23\u5f0f", @"\u5927\u5c0f"}, {"zh", @"\u5b57\u4f53", @"\u5b57\u4f53\u65cf", @"\u6837\u5f0f", @"\u5927\u5c0f"}};
static int words(void) {
    NSArray *now = [[NSBundle mainBundle] preferredLocalizations]; const char *is = [now count] ? [[now objectAtIndex:0] UTF8String] : "en"; if (strstr(is, "Hant")) is = "zh_TW";
    for (int i = 0; i < (int) (sizeof kWords / sizeof *kWords); i++) if (!strncmp(is, kWords[i].language, strlen(kWords[i].language))) return i;
    return 0;
}
static const CGFloat kSizes[] = {6, 7, 8, 9, 10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72, 96}; enum { SIZES = sizeof kSizes / sizeof *kSizes };
static const char kKey;

// The lists and what stands beside them; kept by the panel
@interface LBFontLists : NSObject { @public id panel, tables[3], sample, field, font; NSArray *families, *members; BOOL filling, applying; CGSize size; }
@end
@implementation LBFontLists
- (void)dealloc { [families release]; [members release]; [font release]; [super dealloc]; }
- (long)numberOfRowsInTableView:(id)table { return table == tables[0] ? (long) [families count] : table == tables[1] ? (long) [members count] : SIZES; }
- (id)tableView:(id)table objectValueForTableColumn:(id)column row:(long)row {
    if (table == tables[0]) return row < (long) [families count] ? [families objectAtIndex:row] : @"";
    if (table == tables[1]) return row < (long) [members count] ? [[members objectAtIndex:row] objectAtIndex:1] : @"";
    return [NSString stringWithFormat:@"%g", kSizes[row]];
}
- (CGFloat)points { const double p = SEND(double)(field, S("doubleValue")); return p >= 1 && p <= 1000 ? p : font ? SEND(CGFloat)(font, S("pointSize")) : 12; }
- (void)show {
    const CGFloat size = font ? SEND(CGFloat)(font, S("pointSize")) : 12;
    NSString *name = font ? SEND(id)(font, S("familyName")) : @""; if (!name || [name hasPrefix:@"."] || [name hasPrefix:@"LB"]) name = @"AaBbCc 123"; // (a font of the interface has no name of its own)
    SEND(void, id)(sample, S("setFont:"), font ? SEND(id, id, CGFloat)(cls("NSFont"), S("fontWithName:size:"), SEND(id)(font, S("fontName")), size < 8 ? 8 : size > 36 ? 36 : size) : nil); SEND(void, id)(sample, S("setStringValue:"), name);
}
- (void)choose:(int)list row:(long)row {
    if (row < 0) SEND(void, id)(tables[list], S("deselectAll:"), nil);
    else { SEND(void, id, signed char)(tables[list], S("selectRowIndexes:byExtendingSelection:"), [NSIndexSet indexSetWithIndex:row], 0); SEND(void, long)(tables[list], S("scrollRowToVisible:"), row); }
}
- (void)fill:(id)now { // the lists for this font
    filling = YES; [now retain]; [font release]; font = now;
    id manager = SEND(id)(cls("NSFontManager"), S("sharedFontManager"));
    if (!families) { NSMutableArray *all = [NSMutableArray array]; for (NSString *f in SEND(id)(manager, S("availableFontFamilies"))) if (![f hasPrefix:@"."] && ![f hasPrefix:@"LB"]) [all addObject:f]; families = [all copy]; SEND(void)(tables[0], S("reloadData")); }
    NSString *family = font ? SEND(id)(font, S("familyName")) : nil, *name = font ? SEND(id)(font, S("fontName")) : nil; NSUInteger f = family ? [families indexOfObject:family] : NSNotFound; long style = -1;
    [members release]; members = f == NSNotFound ? nil : [SEND(id, id)(manager, S("availableMembersOfFontFamily:"), family) copy]; SEND(void)(tables[1], S("reloadData"));
    for (NSUInteger i = 0; i < [members count]; i++) if ([[[members objectAtIndex:i] objectAtIndex:0] isEqual:name]) style = i;
    [self choose:0 row:f == NSNotFound ? -1 : (long) f]; [self choose:1 row:style < 0 && [members count] ? 0 : style];
    const CGFloat size = font ? SEND(CGFloat)(font, S("pointSize")) : 12; long s = -1; for (int i = 0; i < SIZES; i++) if (kSizes[i] == size) s = i;
    [self choose:2 row:s]; SEND(void, id)(field, S("setStringValue:"), [NSString stringWithFormat:@"%g", size]); [self show]; filling = NO;
}
- (id)chosen { // the font the lists stand at
    const long f = SEND(long)(tables[0], S("selectedRow")), s = SEND(long)(tables[1], S("selectedRow")); const CGFloat size = [self points]; id made = nil;
    if (f >= 0 && [members count]) made = SEND(id, id, CGFloat)(cls("NSFont"), S("fontWithName:size:"), [[members objectAtIndex:s >= 0 && s < (long) [members count] ? s : 0] objectAtIndex:0], size);
    return made ? made : font ? SEND(id, id, CGFloat)(cls("NSFont"), S("fontWithName:size:"), SEND(id)(font, S("fontName")), size) : nil;
}
- (void)apply { id made = [self chosen]; if (!made) return; [made retain]; [font release]; font = made; [self show]; applying = YES; SEND(void, id)(SEND(id)(cls("NSFontManager"), S("sharedFontManager")), S("modifyFontViaPanel:"), panel); applying = NO; }
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    id table = [note object]; const long row = SEND(long)(table, S("selectedRow")); if (filling) return;
    if (row < 0) { [self fill:font]; return; } // (a click below the last line takes nothing away)
    filling = YES;
    if (table == tables[0]) { // the same style of the other family, if it has one
        const long s = SEND(long)(tables[1], S("selectedRow")); NSString *style = s >= 0 && s < (long) [members count] ? [[[[members objectAtIndex:s] objectAtIndex:1] retain] autorelease] : @"Regular"; long same = 0;
        [members release]; members = [SEND(id, id)(SEND(id)(cls("NSFontManager"), S("sharedFontManager")), S("availableMembersOfFontFamily:"), [families objectAtIndex:row]) copy]; SEND(void)(tables[1], S("reloadData"));
        for (NSUInteger i = [members count]; i-- > 0;) if ([[[members objectAtIndex:i] objectAtIndex:1] isEqual:style]) same = i;
        [self choose:1 row:[members count] ? same : -1];
    }
    if (table == tables[2]) SEND(void, id)(field, S("setStringValue:"), [NSString stringWithFormat:@"%g", kSizes[row]]);
    filling = NO; [self apply];
}
- (void)typed:(id)sender { if (filling) return; const CGFloat size = [self points]; long s = -1; for (int i = 0; i < SIZES; i++) if (kSizes[i] == size) s = i; filling = YES; [self choose:2 row:s]; filling = NO; [self apply]; }
@end

static id label(id into, NSString *text, CGRect r) {
    id l = make("NSTextField", r); SEND(void, signed char)(l, S("setEditable:"), 0); SEND(void, signed char)(l, S("setSelectable:"), 0); SEND(void, signed char)(l, S("setBezeled:"), 0); SEND(void, signed char)(l, S("setBordered:"), 0); SEND(void, signed char)(l, S("setDrawsBackground:"), 0);
    SEND(void, id)(l, S("setStringValue:"), text); SEND(void, id)(l, S("setFont:"), SEND(id, CGFloat)(cls("NSFont"), S("systemFontOfSize:"), 12)); SEND(void, id)(l, S("setTextColor:"), SEND(id)(cls("NSColor"), S("labelColor"))); SEND(void, id)(into, S("addSubview:"), l); return l;
}
static LBFontLists *lists(id panel) { return objc_getAssociatedObject(panel, &kKey); }
static void LBAwake(id self, SEL cmd) {
    enum { W = 520, H = 400, SAMPLE = 64, M = 16, TOP = H - M - SAMPLE - 12 }; const int w = words();
    LBFontLists *l = [[LBFontLists new] autorelease]; l->panel = self; objc_setAssociatedObject(self, &kKey, l, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    l->size = CGSizeMake(W, H); SEND(void, CGSize)(self, S("setContentSize:"), l->size); SEND(void, id)(self, S("setTitle:"), kWords[w].title); SEND(void, signed char)(self, S("setBecomesKeyOnlyIfNeeded:"), 1);
    id root = make("NSView", R(0, 0, W, H)); SEND(void, id)(self, S("setContentView:"), root);
    l->sample = label(root, @"", R(M, H - M - SAMPLE, W - 2 * M, SAMPLE)); SEND(void, long)(l->sample, S("setAlignment:"), 2 - 0); SEND(void, unsigned long)(SEND(id)(l->sample, S("cell")), S("setLineBreakMode:"), 4);
    const CGFloat left[] = {M, M + 252, W - M - 84}, wide[] = {240, 140, 84}; NSString *const heads[] = {kWords[w].family, kWords[w].style, kWords[w].size};
    for (int i = 0; i < 3; i++) {
        label(root, heads[i], R(left[i] - 2, TOP - 18, wide[i], 17)); const CGFloat down = i == 2 ? 28 : 0;
        const CGRect r = R(left[i], M, wide[i], TOP - 24 - M - down); id scroll = make("NSScrollView", r), table = make("NSTableView", R(0, 0, r.size.width - 2, r.size.height - 2)), column = [SEND(id, id)(SEND(id)(cls("NSTableColumn"), S("alloc")), S("initWithIdentifier:"), @"name") autorelease];
        SEND(void, CGFloat)(column, S("setWidth:"), wide[i] - 20); SEND(void, signed char)(column, S("setEditable:"), 0); SEND(void, id)(SEND(id)(column, S("dataCell")), S("setFont:"), SEND(id, CGFloat)(cls("NSFont"), S("systemFontOfSize:"), 12));
        SEND(void, id)(table, S("addTableColumn:"), column); SEND(void, id)(table, S("setHeaderView:"), nil); SEND(void, CGFloat)(table, S("setRowHeight:"), 19); SEND(void, signed char)(table, S("setAllowsMultipleSelection:"), 0); SEND(void, signed char)(table, S("setAllowsEmptySelection:"), 1);
        SEND(void, long)(scroll, S("setBorderType:"), 1); SEND(void, signed char)(scroll, S("setHasVerticalScroller:"), 1); SEND(void, id)(scroll, S("setDocumentView:"), table); SEND(void, id)(root, S("addSubview:"), scroll);
        l->tables[i] = table; SEND(void, id)(table, S("setDataSource:"), l); SEND(void, id)(table, S("setDelegate:"), l);
    }
    l->field = make("NSTextField", R(left[2], TOP - 46, wide[2], 22)); SEND(void, id)(l->field, S("setFont:"), SEND(id, CGFloat)(cls("NSFont"), S("systemFontOfSize:"), 12)); SEND(void, id)(l->field, S("setTarget:"), l); SEND(void, SEL)(l->field, S("setAction:"), @selector(typed:)); SEND(void, id)(root, S("addSubview:"), l->field);
}
static void LBSetFont(id self, SEL cmd, id font, signed char multiple) { // (the font manager has just given the window the place and size of last time)
    LBFontLists *l = lists(self); const CGSize is = frameOf(SEND(id)(self, S("contentView"))).size; if (l && (is.width != l->size.width || is.height != l->size.height)) SEND(void, CGSize)(self, S("setContentSize:"), l->size);
    if (getenv("LB_TRACE_FONT_PANEL")) fprintf(stderr, "LB_FONT_PANEL %s %.1f%s\n", font ? [SEND(id)(font, S("fontName")) UTF8String] : "-", font ? SEND(CGFloat)(font, S("pointSize")) : 0, l->applying ? " while a choice is given" : "");
    if (font && !l->applying) [l fill:font]; // (Logic names the font of before while it takes the new one)
}
static id LBChosen(id self, SEL cmd) { return [lists(self) chosen]; }
static id LBConvert(id self, SEL cmd, id font) { id made = [lists(self) chosen]; return made ? made : font; }
static void LBReload(id self, SEL cmd) { LBFontLists *l = lists(self); if (l) { [l->families release]; l->families = nil; [l fill:l->font]; } }
static void LBAccessory(id self, SEL cmd, id view) { // below the lists, as on macOS
    LBFontLists *l = lists(self); static const char key; id old = objc_getAssociatedObject(self, &key); if (!l || old == view) return;
    const CGFloat was = old ? frameOf(old).size.height : 0, is = view ? frameOf(view).size.height : 0; id root = SEND(id)(self, S("contentView")); if (old) SEND(void)(old, S("removeFromSuperview"));
    for (id v in SEND(id)(root, S("subviews"))) { CGPoint p = frameOf(v).origin; p.y += is - was; SEND(void, CGPoint)(v, S("setFrameOrigin:"), p); }
    l->size = CGSizeMake(l->size.width, l->size.height + is - was); SEND(void, CGSize)(self, S("setContentSize:"), l->size); if (view) { SEND(void, CGPoint)(view, S("setFrameOrigin:"), CGPointMake(0, 0)); SEND(void, id)(root, S("addSubview:"), view); }
    objc_setAssociatedObject(self, &key, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
__attribute__((constructor)) static void LBInstallFontPanel(void) {
    Class c = objc_getClass("NSFontPanel"); if (!c || getenv("LB_OLD_FONT_PANEL")) return;
    const struct { const char *name; IMP by; } of[] = {{"awakeFromNib", (IMP) LBAwake}, {"setPanelFont:isMultiple:", (IMP) LBSetFont}, {"selectedFont", (IMP) LBChosen}, {"panelConvertFont:", (IMP) LBConvert}, {"reloadDefaultFontFamilies", (IMP) LBReload}, {"setAccessoryView:", (IMP) LBAccessory}};
    for (int i = 0; i < 6; i++) { Method m = class_getInstanceMethod(c, S(of[i].name)); if (m) method_setImplementation(m, of[i].by); else fprintf(stderr, "LB_FONT_PANEL no -%s\n", of[i].name); }
}
