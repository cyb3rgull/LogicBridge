// LogicBridge: private NSCell API that Logic's toolkit (MAToolKit) builds on.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

@interface NSCell (LBCellExtra)
@end

@implementation NSCell (LBCellExtra)

// The attributes a cell draws its text with: its font, the control text colour (the disabled one for a disabled cell)
// and a paragraph style with the cell's alignment and line break mode. MAToolKit's cells start from this dictionary
// (-[NSCell MAKitTextAttributes] calls it) and change single entries. The keys are the public attribute names; that
// AppKit's own dictionary holds exactly these three entries is an assumption.
- (NSDictionary *)_textAttributes
{
    NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [style setAlignment:[self alignment]];
    [style setLineBreakMode:[self lineBreakMode]];
    NSMutableDictionary *attributes = [NSMutableDictionary dictionary];
    NSFont *font = [self font];
    if (font == nil) font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:[self controlSize]]];
    [attributes setObject:font forKey:NSFontAttributeName];
    [attributes setObject:[self isEnabled] ? [NSColor controlTextColor] : [NSColor disabledControlTextColor]
                   forKey:NSForegroundColorAttributeName];
    [attributes setObject:style forKey:NSParagraphStyleAttributeName];
    return attributes;
}


// Private: the typesetter behaviour the cell's text is laid out with. AppKit's cells use the latest behaviour unless
// an application was linked against a very old SDK; MAToolKit passes the value on to its own layout manager.
- (NSTypesetterBehavior)_typesetterBehavior
{
    return NSTypesetterLatestBehavior;
}

@end

// Private NSCell and NSButtonCell API that MAToolKit's cells call on themselves or on super while drawing. The names
// are AppKit's; what each returns follows the name and how MAToolKit uses the value (noted per method).
@interface NSCell (LBCellExtraPrivate)
@end

@implementation NSCell (LBCellExtraPrivate)

// Whether the cell centres its text vertically in its frame (stored; read by -_centerInnerBounds: below).
static char LBVerticallyCenteredKey, LBMouseDownFlagsKey;
- (void)_setVerticallyCentered:(BOOL)flag
{
    objc_setAssociatedObject(self, &LBVerticallyCenteredKey, flag ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (BOOL)_verticallyCentered
{
    return objc_getAssociatedObject(self, &LBVerticallyCenteredKey) != nil;
}

// The rectangle of the cell's content centred vertically in the given bounds, when centring is on.
- (NSRect)_centerInnerBounds:(NSRect)bounds
{
    if (![self _verticallyCentered]) return bounds;
    NSSize needed = [self cellSizeForBounds:bounds];
    if (needed.height >= bounds.size.height) return bounds;
    bounds.origin.y += floor((bounds.size.height - needed.height) / 2);
    bounds.size.height = needed.height;
    return bounds;
}

// LogicBridge (R564): kept where MAToolKit looks for it, at bit 50 of the cell's flags. (The fields of the control bar do not draw the value that is being typed.)
- (void)_setCurrentlyEditing:(BOOL)flag
{
    if (flag) _cFlags |= (NSUInteger)1 << 50; else _cFlags &= ~((NSUInteger)1 << 50);
}
- (BOOL)_currentlyEditing
{
    return (_cFlags >> 50) & 1;
}

- (void)_setMouseDownFlags:(NSInteger)flags
{
    objc_setAssociatedObject(self, &LBMouseDownFlagsKey, [NSNumber numberWithInteger:flags], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end

@interface NSButtonCell (LBCellExtraPrivate)
@end

@implementation NSButtonCell (LBCellExtraPrivate)

// Where the button's image goes inside the given rectangle. This is the primitive behind -imageRectForBounds::
// subclasses override the public method and call this one from it (MAToolKit's MAButtonCell does), so it runs
// NSButtonCell's own computation and never the receiver's override.
// The rectangle comes by reference (MAButtonCell passes its address; read by value it was whatever lay on the stack).
- (NSRect)_imageRectWithRect:(const NSRect *)bounds
{
    NSRect rect = bounds != NULL ? *bounds : NSZeroRect;
    SEL sel = @selector(imageRectForBounds:);
    NSRect (*base)(id, SEL, NSRect) = (NSRect (*)(id, SEL, NSRect))class_getMethodImplementation([NSButtonCell class], sel);
    // LogicBridge: -imageRectForBounds: here gives the image's size at the rectangle's origin, and
    // -[NSButtonCell drawInteriorWithFrame:inView:] places it afterwards. A caller of this primitive draws its image in
    // the returned rectangle, so it gets the place: centred, or at the edge the image position names. Without this
    // MAToolKit's image-only buttons drew their image in the corner (the plug-in window's link button, cut at the top).
    NSRect image = base(self, sel, rect);
    if (NSWidth(image) <= 0 || NSHeight(image) <= 0)
        return image;
    CGFloat dx = floor((NSWidth(rect) - NSWidth(image)) / 2), dy = floor((NSHeight(rect) - NSHeight(image)) / 2);
    CGFloat bottom = [[self controlView] isFlipped] ? 2 * dy : 0, top = [[self controlView] isFlipped] ? 0 : 2 * dy;
    if (getenv("LB_TRACE_BUTTON_IMAGE") != NULL)
        fprintf(stderr, "LB_BUTTON_IMAGE %s in %s %s flipped %d position %d rect %s image %s frame %s\n", object_getClassName(self),
                object_getClassName([self controlView]), object_getClassName([[self controlView] superview]), [[self controlView] isFlipped],
                (int) [self imagePosition], [NSStringFromRect(rect) UTF8String], [NSStringFromRect(image) UTF8String],
                [NSStringFromRect([[self controlView] frame]) UTF8String]);
    switch ((int) [self imagePosition]) {
    case NSImageOnly:
    case NSImageOverlaps:
        return NSOffsetRect(image, dx, dy);
    case NSImageLeft:
    case 7: // NSImageLeading
        return NSOffsetRect(image, 0, dy);
    case NSImageRight:
    case 8: // NSImageTrailing
        return NSOffsetRect(image, NSWidth(rect) - NSWidth(image), dy);
    case NSImageAbove:
        return NSOffsetRect(image, dx, top);
    case NSImageBelow:
        return NSOffsetRect(image, dx, bottom);
    default:
        return image;
    }
}

// The contents shown in the alternate state (AppKit's _altContents ivar): the alternate title.
- (id)_altContents
{
    return [self alternateTitle];
}

@end

// Private NSSegmentedCell names that Logic's segmented cells (CLgSegmentedCell, MAToolKit) use. They are the older
// spellings of what -[NSSegmentedControl setShowsMenuIndicator:forSegment:] and -rectForSegment:inFrame: do.
@interface NSSegmentedCell (LBPrivateDeclared)
- (BOOL) _showsMenuIndicatorForSegment: (NSInteger) segment;
- (void) _setShowsMenuIndicator: (BOOL) flag forSegment: (NSInteger) segment;
- (NSRect) rectForSegment: (NSInteger) segment inFrame: (NSRect) frame;
@end

@implementation NSSegmentedCell (LBPrivate)

- (void) setMenuIndicatorShown: (BOOL) shown forSegment: (NSInteger) segment {
    if (segment < 0 || segment >= [self segmentCount])
        return;
    [self _setShowsMenuIndicator: shown forSegment: segment];
    [[self controlView] setNeedsDisplay: YES];
}

- (BOOL) isMenuIndicatorShownForSegment: (NSInteger) segment {
    if (segment < 0 || segment >= [self segmentCount])
        return NO;
    return [self _showsMenuIndicatorForSegment: segment];
}

- (NSRect) _rectForSegment: (NSInteger) segment inFrame: (NSRect) frame {
    return [self rectForSegment: segment inFrame: frame];
}

@end

@implementation NSSegmentedCell (LBPrivateLabel)

// The rectangle of a segment's label inside the segment's frame: as large as the label's text, centred in the frame
// (after the image when the segment has both). MAToolKit's MASegmentedCell calls this through super, re-centres the
// result vertically itself and draws its own label cell there, so the size has to be the text's size.
// Semantics inferred from that caller (Logic 12.3.1, MASegmentedCell -_labelRectForSegment:inFrame:withView:).
- (NSRect) _labelRectForSegment: (NSInteger) segment inFrame: (NSRect) frame withView: (NSView *) view {
    if (segment < 0 || segment >= [self segmentCount])
        return NSZeroRect;
    NSString *label = [self labelForSegment: segment];
    NSFont *font = [self font];
    if (font == nil)
        font = [NSFont systemFontOfSize: [NSFont systemFontSizeForControlSize: [self controlSize]]];
    NSSize text = [label length] > 0 ? [label sizeWithAttributes: [NSDictionary dictionaryWithObject: font forKey: NSFontAttributeName]]
                                     : NSZeroSize;
    text.width = ceil(text.width);
    text.height = ceil(text.height);
    NSImage *image = [self imageForSegment: segment];
    CGFloat imageWidth = (image != nil && [label length] > 0) ? [image size].width + 4.0 : 0.0;
    CGFloat width = MAX(0.0, MIN(text.width, NSWidth(frame) - imageWidth));
    CGFloat x = NSMinX(frame) + floor((NSWidth(frame) - (imageWidth + width)) / 2.0) + imageWidth;
    CGFloat y = NSMinY(frame) + floor((NSHeight(frame) - text.height) / 2.0);
    return NSMakeRect(x, y, width, text.height);
}

@end

@implementation NSCell (LBCalcDrawInfo)

// Documented NSCell method (deprecated): "recalculates the cell geometry"; NSCell's own implementation does nothing.
// Subclasses call it on super (MAToolKit's MAMixerPannerCell).
- (void) calcDrawInfo: (NSRect) rect {
}

@end

// LogicBridge (R564): +popUpContextMenu:withEvent:forView: shows nothing for a menu without items, but asked the menu's delegate for
// the items only after that check, once the menu was open. A menu that its delegate fills at the first opening (the Edit, Functions
// and View menus above Logic's tracks) therefore never opened. The delegate is asked first, as macOS does.
@interface NSMenu (LBUpdateWithoutSubmenus)
- (void)_updateWithoutSubmenus;
@end
static void (*sPopUpContext)(id, SEL, NSMenu *, NSEvent *, NSView *);
static void LBPopUpContext(id self, SEL _cmd, NSMenu *menu, NSEvent *event, NSView *view)
{
    if (menu != nil && [menu numberOfItems] == 0) [menu _updateWithoutSubmenus];
    sPopUpContext(self, _cmd, menu, event, view);
}
__attribute__((constructor)) static void LBInstallPopUpContext(void)
{
    Method method = class_getClassMethod(objc_getClass("NSMenu"), sel_registerName("popUpContextMenu:withEvent:forView:"));
    if (method != NULL) sPopUpContext = (void *)method_setImplementation(method, (IMP)LBPopUpContext);
}
