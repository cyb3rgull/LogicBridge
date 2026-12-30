// LogicBridge LBMacSDK: the subset of the AppKit interface that the LogicBridge SwiftUI module is compiled against.
// Hand-written declarations of public AppKit API (class names, selectors and types as documented by Apple); the
// implementation at run time is the guest AppKit (darling-cocotron). Extended when SwiftUI needs more.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@class NSWindow, NSEvent, NSGraphicsContext, NSImage, NSColor, NSFont, NSView, NSMenu, NSCursor, NSTrackingArea;

typedef NS_OPTIONS(NSUInteger, NSEventModifierFlags) {
    NSEventModifierFlagCapsLock = 1 << 16,
    NSEventModifierFlagShift = 1 << 17,
    NSEventModifierFlagControl = 1 << 18,
    NSEventModifierFlagOption = 1 << 19,
    NSEventModifierFlagCommand = 1 << 20,
    NSEventModifierFlagNumericPad = 1 << 21,
    NSEventModifierFlagFunction = 1 << 23,
};

@interface NSResponder : NSObject <NSCoding>
- (void)mouseDown:(NSEvent *)event NS_SWIFT_NAME(mouseDown(with:));
- (void)mouseUp:(NSEvent *)event NS_SWIFT_NAME(mouseUp(with:));
- (void)mouseDragged:(NSEvent *)event NS_SWIFT_NAME(mouseDragged(with:));
- (void)mouseMoved:(NSEvent *)event NS_SWIFT_NAME(mouseMoved(with:));
- (void)mouseEntered:(NSEvent *)event NS_SWIFT_NAME(mouseEntered(with:));
- (void)mouseExited:(NSEvent *)event NS_SWIFT_NAME(mouseExited(with:));
- (void)rightMouseDown:(NSEvent *)event NS_SWIFT_NAME(rightMouseDown(with:));
- (void)scrollWheel:(NSEvent *)event NS_SWIFT_NAME(scrollWheel(with:));
- (void)keyDown:(NSEvent *)event NS_SWIFT_NAME(keyDown(with:));
@property (readonly) BOOL acceptsFirstResponder;
@end

@interface NSEvent : NSObject
@property (readonly) NSPoint locationInWindow;
@property (readonly) NSInteger clickCount;
@property (readonly) NSEventModifierFlags modifierFlags;
@property (readonly) CGFloat scrollingDeltaX;
@property (readonly) CGFloat scrollingDeltaY;
@property (readonly) BOOL hasPreciseScrollingDeltas;
@property (readonly, getter=phase) NSUInteger wheelPhase;
@property (nullable, readonly, copy) NSString *characters;
@property (readonly) unsigned short keyCode;
@end

typedef NS_OPTIONS(NSUInteger, NSAutoresizingMaskOptions) {
    NSViewNotSizable = 0,
    NSViewMinXMargin = 1,
    NSViewWidthSizable = 2,
    NSViewMaxXMargin = 4,
    NSViewMinYMargin = 8,
    NSViewHeightSizable = 16,
    NSViewMaxYMargin = 32,
};

@class NSLayoutDimension;
@interface NSView : NSResponder
- (instancetype)initWithFrame:(NSRect)frameRect NS_DESIGNATED_INITIALIZER;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_DESIGNATED_INITIALIZER;
@property (nullable, readonly, assign) NSWindow *window;
@property (nullable, readonly, assign) NSView *superview;
@property (copy) NSArray<__kindof NSView *> *subviews;
@property NSRect frame;
@property NSRect bounds;
@property (readonly, getter=isFlipped) BOOL flipped;
@property (readonly, getter=isOpaque) BOOL opaque;
@property BOOL needsDisplay;
@property BOOL needsLayout;
@property (getter=isHidden) BOOL hidden;
@property NSAutoresizingMaskOptions autoresizingMask;
@property BOOL translatesAutoresizingMaskIntoConstraints;
@property BOOL needsUpdateConstraints;
- (void)updateConstraints;
@property (readonly, strong) NSLayoutDimension *widthAnchor;
@property (readonly, strong) NSLayoutDimension *heightAnchor;
@property (readonly) NSSize intrinsicContentSize;
@property (readonly) NSSize fittingSize;
- (void)invalidateIntrinsicContentSize;
- (void)drawRect:(NSRect)dirtyRect;
- (void)layout;
- (void)setFrameSize:(NSSize)newSize;
- (void)setFrameOrigin:(NSPoint)newOrigin;
- (void)addSubview:(NSView *)view;
- (void)removeFromSuperview;
- (void)viewDidMoveToWindow;
- (void)viewDidMoveToSuperview;
- (NSPoint)convertPoint:(NSPoint)point fromView:(nullable NSView *)view;
- (NSPoint)convertPoint:(NSPoint)point toView:(nullable NSView *)view;
- (BOOL)acceptsFirstMouse:(nullable NSEvent *)event NS_SWIFT_NAME(acceptsFirstMouse(for:));
- (nullable NSView *)hitTest:(NSPoint)point;
- (void)updateTrackingAreas;
- (void)addTrackingArea:(NSTrackingArea *)trackingArea NS_SWIFT_NAME(addTrackingArea(_:));
- (void)removeTrackingArea:(NSTrackingArea *)trackingArea NS_SWIFT_NAME(removeTrackingArea(_:));
@end

typedef NS_OPTIONS(NSUInteger, NSTrackingAreaOptions) {
    NSTrackingMouseEnteredAndExited = 0x01,
    NSTrackingMouseMoved = 0x02,
    NSTrackingActiveAlways = 0x80,
    NSTrackingInVisibleRect = 0x200,
};

@interface NSTrackingArea : NSObject
- (instancetype)initWithRect:(NSRect)rect options:(NSTrackingAreaOptions)options owner:(nullable id)owner userInfo:(nullable NSDictionary *)userInfo;
@end

@interface NSViewController : NSResponder
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_DESIGNATED_INITIALIZER;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_DESIGNATED_INITIALIZER;
@property (strong) NSView *view;
- (void)loadView;
- (void)viewDidLoad;
@property (nullable, copy) NSString *title;
@property NSSize preferredContentSize;
@property (readonly, getter=isViewLoaded) BOOL viewLoaded;
@end

@interface NSWindow : NSResponder
@property (nullable, strong) __kindof NSView *contentView;
@property (readonly) CGFloat backingScaleFactor;
@property (readonly) NSRect frame;
@property (readonly, getter=isKeyWindow) BOOL keyWindow;
@end

@interface NSGraphicsContext : NSObject
@property (class, nullable, strong) NSGraphicsContext *currentContext;
+ (void)saveGraphicsState;
+ (void)restoreGraphicsState;
@end

@interface NSColor : NSObject <NSCopying>
+ (NSColor *)colorWithSRGBRed:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue alpha:(CGFloat)alpha;
+ (NSColor *)colorWithWhite:(CGFloat)white alpha:(CGFloat)alpha;
@property (class, strong, readonly) NSColor *labelColor NS_SWIFT_NAME(labelColor);
@property (class, strong, readonly) NSColor *secondaryLabelColor NS_SWIFT_NAME(secondaryLabelColor);
@property (class, strong, readonly) NSColor *tertiaryLabelColor NS_SWIFT_NAME(tertiaryLabelColor);
@property (class, strong, readonly) NSColor *separatorColor NS_SWIFT_NAME(separatorColor);
@property (class, strong, readonly) NSColor *controlAccentColor NS_SWIFT_NAME(controlAccentColor);
@property (class, strong, readonly) NSColor *windowBackgroundColor NS_SWIFT_NAME(windowBackgroundColor);
@property (class, strong, readonly) NSColor *controlColor NS_SWIFT_NAME(controlColor);
@property (class, strong, readonly) NSColor *controlTextColor NS_SWIFT_NAME(controlTextColor);
@property (class, strong, readonly) NSColor *whiteColor NS_SWIFT_NAME(white);
@property (class, strong, readonly) NSColor *blackColor NS_SWIFT_NAME(black);
@property (class, strong, readonly) NSColor *clearColor NS_SWIFT_NAME(clear);
@property (class, strong, readonly) NSColor *disabledControlTextColor NS_SWIFT_NAME(disabledControlTextColor);
@property (class, strong, readonly) NSColor *controlBackgroundColor NS_SWIFT_NAME(controlBackgroundColor);
- (NSColor *)colorWithAlphaComponent:(CGFloat)alpha;
- (nullable NSColor *)colorUsingColorSpaceName:(nullable NSString *)name;
@property (readonly) CGFloat redComponent;
@property (readonly) CGFloat greenComponent;
@property (readonly) CGFloat blueComponent;
@property (readonly) CGFloat alphaComponent;
- (void)set;
- (void)setFill;
- (void)setStroke;
@end

FOUNDATION_EXPORT NSString *const NSCalibratedRGBColorSpace;
FOUNDATION_EXPORT NSString *const NSDeviceRGBColorSpace;

@interface NSFont : NSObject <NSCopying>
+ (NSFont *)systemFontOfSize:(CGFloat)fontSize;
+ (NSFont *)boldSystemFontOfSize:(CGFloat)fontSize;
+ (NSFont *)systemFontOfSize:(CGFloat)fontSize weight:(CGFloat)weight;
+ (nullable NSFont *)fontWithName:(NSString *)fontName size:(CGFloat)fontSize;
@property (class, readonly) CGFloat systemFontSize;
@property (class, readonly) CGFloat smallSystemFontSize;
@property (readonly) CGFloat pointSize;
@property (readonly) CGFloat ascender;
@property (readonly) CGFloat descender;
@property (readonly) CGFloat leading;
@property (readonly, copy) NSString *fontName;
@end

@interface NSBezierPath : NSObject <NSCopying>
+ (NSBezierPath *)bezierPath;
+ (NSBezierPath *)bezierPathWithRect:(NSRect)rect;
+ (NSBezierPath *)bezierPathWithOvalInRect:(NSRect)rect;
+ (NSBezierPath *)bezierPathWithRoundedRect:(NSRect)rect xRadius:(CGFloat)xRadius yRadius:(CGFloat)yRadius;
- (void)moveToPoint:(NSPoint)point;
- (void)lineToPoint:(NSPoint)point;
- (void)curveToPoint:(NSPoint)endPoint controlPoint1:(NSPoint)controlPoint1 controlPoint2:(NSPoint)controlPoint2;
- (void)closePath;
- (void)appendBezierPath:(NSBezierPath *)path;
@property CGFloat lineWidth;
- (void)setLineDash:(nullable const CGFloat *)pattern count:(NSInteger)count phase:(CGFloat)phase;
- (void)fill;
- (void)stroke;
- (void)addClip;
@property (readonly) NSRect bounds;
@end

@interface NSAffineTransform (AppKitAdditions)
- (void)concat;
@end

typedef NS_ENUM(NSUInteger, NSCompositingOperation) {
    NSCompositingOperationSourceOver = 2,
};

@interface NSImage : NSObject <NSCopying>
+ (nullable NSImage *)imageNamed:(NSString *)name;
- (nullable instancetype)initWithContentsOfFile:(NSString *)fileName;
@property NSSize size;
@property (getter=isTemplate) BOOL template;
- (void)drawInRect:(NSRect)dstSpacePortionRect fromRect:(NSRect)srcSpacePortionRect operation:(NSCompositingOperation)op fraction:(CGFloat)requestedAlpha respectFlipped:(BOOL)respectContextIsFlipped hints:(nullable NSDictionary *)hints;
@end

@interface NSBundle (NSImageAdditions)
- (nullable NSImage *)imageForResource:(NSString *)name;
@end

typedef NS_ENUM(NSInteger, NSTextAlignment) {
    NSTextAlignmentLeft = 0,
    NSTextAlignmentRight = 1,
    NSTextAlignmentCenter = 2,
    NSTextAlignmentJustified = 3,
    NSTextAlignmentNatural = 4,
};

typedef NS_ENUM(NSUInteger, NSLineBreakMode) {
    NSLineBreakByWordWrapping = 0,
    NSLineBreakByCharWrapping,
    NSLineBreakByClipping,
    NSLineBreakByTruncatingHead,
    NSLineBreakByTruncatingTail,
    NSLineBreakByTruncatingMiddle,
};

@interface NSParagraphStyle : NSObject <NSCopying, NSMutableCopying>
@end

@interface NSMutableParagraphStyle : NSParagraphStyle
@property NSTextAlignment alignment;
@property NSLineBreakMode lineBreakMode;
@property CGFloat lineSpacing;
@end

FOUNDATION_EXPORT NSString *const NSFontAttributeName;
FOUNDATION_EXPORT NSString *const NSForegroundColorAttributeName;
FOUNDATION_EXPORT NSString *const NSParagraphStyleAttributeName;
FOUNDATION_EXPORT NSString *const NSUnderlineStyleAttributeName;
FOUNDATION_EXPORT NSString *const NSStrikethroughStyleAttributeName;
FOUNDATION_EXPORT NSString *const NSKernAttributeName;

typedef NS_OPTIONS(NSInteger, NSStringDrawingOptions) {
    NSStringDrawingUsesLineFragmentOrigin = 1 << 0,
    NSStringDrawingUsesFontLeading = 1 << 1,
    NSStringDrawingTruncatesLastVisibleLine = 1 << 5,
};

@interface NSAttributedString (NSStringDrawing)
- (NSSize)size;
- (void)drawAtPoint:(NSPoint)point;
- (void)drawInRect:(NSRect)rect;
- (void)drawWithRect:(NSRect)rect options:(NSStringDrawingOptions)options;
- (NSRect)boundingRectWithSize:(NSSize)size options:(NSStringDrawingOptions)options;
@end

// ---- Additions for controls, menus, gradients, shadows and symbol images ----

@interface NSImage (LBSymbolImages)
+ (nullable instancetype)imageWithSystemSymbolName:(NSString *)name accessibilityDescription:(nullable NSString *)description NS_SWIFT_NAME(init(systemSymbolName:accessibilityDescription:));
@end

@interface NSColor (LBNamedColors)
+ (nullable NSColor *)colorNamed:(NSString *)name bundle:(nullable NSBundle *)bundle NS_SWIFT_NAME(init(named:bundle:));
@property (class, strong, readonly) NSColor *textBackgroundColor NS_SWIFT_NAME(textBackgroundColor);
@property (class, strong, readonly) NSColor *selectedContentBackgroundColor NS_SWIFT_NAME(selectedContentBackgroundColor);
@property (class, strong, readonly) NSColor *quaternaryLabelColor NS_SWIFT_NAME(quaternaryLabelColor);
@property (class, strong, readonly) NSColor *linkColor NS_SWIFT_NAME(linkColor);
@end

@interface NSGradient : NSObject <NSCopying>
- (nullable instancetype)initWithColors:(NSArray<NSColor *> *)colorArray atLocations:(nullable const CGFloat *)locations colorSpace:(id)colorSpace;
- (nullable instancetype)initWithColors:(NSArray<NSColor *> *)colorArray;
- (void)drawFromPoint:(NSPoint)startingPoint toPoint:(NSPoint)endingPoint options:(NSUInteger)options;
- (void)drawInRect:(NSRect)rect angle:(CGFloat)angle;
@end

@interface NSColorSpace : NSObject
@property (class, strong, readonly) NSColorSpace *sRGBColorSpace NS_SWIFT_NAME(sRGB);
@end

@interface NSShadow : NSObject <NSCopying>
- (instancetype)init;
@property NSSize shadowOffset;
@property CGFloat shadowBlurRadius;
@property (nullable, copy) NSColor *shadowColor;
- (void)set;
@end

@interface NSMenuItem : NSObject <NSCopying>
- (instancetype)initWithTitle:(NSString *)string action:(nullable SEL)selector keyEquivalent:(NSString *)charCode;
+ (NSMenuItem *)separatorItem NS_SWIFT_NAME(separator());
@property (copy) NSString *title;
@property (nullable, weak) id target;
@property (nullable) SEL action;
@property NSInteger tag;
@property NSInteger state;
@property (getter=isEnabled) BOOL enabled;
@property (nullable, strong) NSMenu *submenu;
@property (nullable, strong) id representedObject;
@property (nullable, strong) NSImage *image;
@end

@interface NSMenu : NSObject <NSCopying>
- (instancetype)initWithTitle:(NSString *)title;
- (void)addItem:(NSMenuItem *)newItem NS_SWIFT_NAME(addItem(_:));
@property (readonly, copy) NSArray<NSMenuItem *> *itemArray NS_SWIFT_NAME(items);
@property BOOL autoenablesItems;
- (BOOL)popUpMenuPositioningItem:(nullable NSMenuItem *)item atLocation:(NSPoint)location inView:(nullable NSView *)view NS_SWIFT_NAME(popUp(positioning:at:in:));
@end

@interface NSControl : NSView
@property (nullable, weak) id target;
@property (nullable) SEL action;
@property (copy) NSString *stringValue;
@property (getter=isEnabled) BOOL enabled;
@property (nullable, strong) NSFont *font;
@property NSTextAlignment alignment;
- (void)sizeToFit;
@end

@protocol NSTextFieldDelegate <NSObject>
@optional
- (void)controlTextDidBeginEditing:(NSNotification *)obj;
- (void)controlTextDidEndEditing:(NSNotification *)obj;
- (void)controlTextDidChange:(NSNotification *)obj;
@end

@interface NSTextField : NSControl
@property (nullable, copy) NSString *placeholderString;
@property (nullable, copy) NSColor *backgroundColor;
@property (nullable, copy) NSColor *textColor;
@property BOOL drawsBackground;
@property (getter=isBordered) BOOL bordered;
@property (getter=isBezeled) BOOL bezeled;
@property (getter=isEditable) BOOL editable;
@property (getter=isSelectable) BOOL selectable;
@property (nullable, weak) id<NSTextFieldDelegate> delegate;
@end

@interface NSView (LBMore)
@property (nullable, copy) NSString *toolTip;
- (nullable NSMenu *)menuForEvent:(NSEvent *)event NS_SWIFT_NAME(menu(for:));
@property (nullable, strong) NSMenu *menu;
- (void)setNeedsDisplayInRect:(NSRect)invalidRect NS_SWIFT_NAME(setNeedsDisplay(_:));
@end

@interface NSWindow (LBMore)
- (BOOL)makeFirstResponder:(nullable NSResponder *)responder;
@property (nullable, readonly, weak) NSResponder *firstResponder;
@end

@interface NSResponder (LBMore)
- (void)rightMouseUp:(NSEvent *)event NS_SWIFT_NAME(rightMouseUp(with:));
- (void)keyUp:(NSEvent *)event NS_SWIFT_NAME(keyUp(with:));
- (BOOL)becomeFirstResponder;
- (BOOL)resignFirstResponder;
@end

@interface NSEvent (LBMore)
@property (nullable, readonly, copy) NSString *charactersIgnoringModifiers;
@property (readonly, getter=isARepeat) BOOL ARepeat NS_SWIFT_NAME(isARepeat);
@end

// Window toolbars and titles (SwiftUI toolbar and navigationTitle), images drawn on demand (ImageRenderer) and decoded
// from data (AsyncImage). Declarations as in Apple's AppKit; identifiers are plain strings here.
@class NSToolbar, NSToolbarItem;
@protocol NSToolbarDelegate <NSObject>
@optional
- (nullable NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)itemIdentifier willBeInsertedIntoToolbar:(BOOL)flag;
- (NSArray<NSString *> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar;
- (NSArray<NSString *> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar;
@end

@interface NSToolbarItem : NSObject <NSCopying>
- (instancetype)initWithItemIdentifier:(NSString *)itemIdentifier;
@property (readonly, copy) NSString *itemIdentifier;
@property (nullable, strong) NSView *view;
@property NSSize minSize;
@property NSSize maxSize;
@property (copy) NSString *label;
@property (getter=isNavigational) BOOL navigational;
@end

@interface NSToolbar : NSObject
- (instancetype)initWithIdentifier:(NSString *)identifier;
@property (nullable, weak) id<NSToolbarDelegate> delegate;
@property (readonly, copy) NSArray<NSToolbarItem *> *items;
@property (nullable, copy) NSString *centeredItemIdentifier;
- (void)insertItemWithItemIdentifier:(NSString *)itemIdentifier atIndex:(NSInteger)index;
- (void)removeItemAtIndex:(NSInteger)index;
@property BOOL allowsUserCustomization;
@property (getter=isVisible) BOOL visible;
@end
extern NSString * const NSToolbarFlexibleSpaceItemIdentifier;

@interface NSWindow (LBToolbar)
@property (nullable, strong) NSToolbar *toolbar;
@property (copy) NSString *title;
@end

@interface NSImage (LBDrawingHandler)
+ (instancetype)imageWithSize:(NSSize)size flipped:(BOOL)drawingHandlerShouldBeCalledWithFlippedContext drawingHandler:(BOOL (^)(NSRect dstRect))drawingHandler NS_SWIFT_NAME(init(size:flipped:drawingHandler:));
- (nullable instancetype)initWithData:(NSData *)data;
@end

// Appearances (light/dark) for SwiftUI's colour scheme and control drawing.
@interface NSAppearance : NSObject
+ (nullable NSAppearance *)appearanceNamed:(NSString *)name NS_SWIFT_NAME(init(named:));
@property (readonly, copy) NSString *name;
- (nullable NSString *)bestMatchFromAppearancesWithNames:(NSArray<NSString *> *)appearances NS_SWIFT_NAME(bestMatch(from:));
@property (class, readonly, strong) NSAppearance *currentDrawingAppearance;
@end
extern NSString * const NSAppearanceNameAqua;
extern NSString * const NSAppearanceNameDarkAqua;
@interface NSWindow (LBFit)
- (void)setFrame:(NSRect)frame display:(BOOL)display;
@property (nullable, readonly) NSWindow *sheetParent;
@end
@interface NSView (LBShortcuts)
- (BOOL)performKeyEquivalent:(NSEvent *)event NS_SWIFT_NAME(performKeyEquivalent(with:));
@property (readonly, getter=isHiddenOrHasHiddenAncestor) BOOL hiddenOrHasHiddenAncestor;
@end
@interface NSEvent (LBShortcuts)
@property (readonly) unsigned long type NS_SWIFT_NAME(kind);
@end
@interface NSView (LBAppearance)
@property (readonly, strong) NSAppearance *effectiveAppearance;
@property (nullable, strong) NSAppearance *appearance;
@end

// Popovers (SwiftUI popover).
typedef NS_ENUM(NSInteger, NSPopoverBehavior) {
    NSPopoverBehaviorApplicationDefined = 0,
    NSPopoverBehaviorTransient = 1,
    NSPopoverBehaviorSemitransient = 2,
};
@interface NSPopover : NSResponder
@property (nullable, strong) NSViewController *contentViewController;
@property NSPopoverBehavior behavior;
@property NSSize contentSize;
@property (readonly, getter=isShown) BOOL shown;
- (void)showRelativeToRect:(NSRect)positioningRect ofView:(NSView *)positioningView preferredEdge:(NSRectEdge)preferredEdge;
- (void)close;
@end

// ---- AppKit Swift overlay (work/swift-overlay-gen/AppKit, built into /usr/lib/swift/libswiftAppKit.dylib) ----
// Declarations as in Apple's AppKit; the typed values are the ones the overlay's _AppKitKitNumericRawRepresentable
// conformances are written for.
@class NSLayoutConstraint, NSStackView, NSTouchBarItem, NSPopUpButtonCell;
@interface NSLayoutConstraint : NSObject
@property CGFloat constant;
@property (getter=isActive) BOOL active;
@end
@interface NSStackView : NSView
@end
@interface NSTouchBarItem : NSObject
@end
typedef NSInteger NSWindowLevel NS_TYPED_EXTENSIBLE_ENUM NS_SWIFT_NAME(NSWindow.Level);
typedef NSInteger NSToolbarItemVisibilityPriority NS_TYPED_EXTENSIBLE_ENUM NS_SWIFT_NAME(NSToolbarItem.VisibilityPriority);
typedef float NSLayoutPriority NS_TYPED_EXTENSIBLE_ENUM NS_SWIFT_NAME(NSLayoutConstraint.Priority);
@interface NSLayoutConstraint (LBPriority)
@property NSLayoutPriority priority;
@end
@interface NSLayoutDimension : NSObject
- (NSLayoutConstraint *)constraintLessThanOrEqualToConstant:(CGFloat)c NS_SWIFT_NAME(constraint(lessThanOrEqualToConstant:));
@end
typedef float NSStackViewVisibilityPriority NS_TYPED_EXTENSIBLE_ENUM NS_SWIFT_NAME(NSStackView.VisibilityPriority);
typedef float NSTouchBarItemPriority NS_TYPED_EXTENSIBLE_ENUM NS_SWIFT_NAME(NSTouchBarItem.Priority);
typedef CGFloat NSFontWeight NS_TYPED_EXTENSIBLE_ENUM NS_SWIFT_NAME(NSFont.Weight);
typedef double NSAppKitVersion NS_TYPED_EXTENSIBLE_ENUM;

@interface NSGraphicsContext (LBOverlay)
@property NSCompositingOperation compositingOperation;
@end
extern void NSRectFillUsingOperation(NSRect rect, NSCompositingOperation op) NS_REFINED_FOR_SWIFT;
extern void NSFrameRectWithWidthUsingOperation(NSRect rect, CGFloat frameWidth, NSCompositingOperation op) NS_REFINED_FOR_SWIFT;
extern void NSRectClip(NSRect rect) NS_REFINED_FOR_SWIFT;
extern void NSBeep(void) NS_REFINED_FOR_SWIFT;
@interface NSSound : NSObject
@end

@interface NSMenuItem (LBOverlay)
+ (NSMenuItem *)sectionHeaderWithTitle:(NSString *)title NS_REFINED_FOR_SWIFT;
@property (readonly, getter=isSectionHeader) BOOL sectionHeader;
@end
typedef NS_ENUM(NSUInteger, NSCellImagePosition) {
    NSNoImage = 0, NSImageOnly = 1, NSImageLeft = 2, NSImageRight = 3, NSImageBelow = 4, NSImageAbove = 5, NSImageOverlaps = 6,
};
@interface NSCell : NSObject <NSCopying>
@end
@interface NSControl (LBOverlay)
@property (nullable, strong) __kindof NSCell *cell;
@end
@interface NSButton : NSControl
@property NSCellImagePosition imagePosition;
@property (nullable, strong) NSImage *image;
@end
@interface NSPopUpButtonCell : NSCell
@property BOOL usesItemFromMenu;
@property (nullable, strong) NSMenuItem *menuItem;
@property BOOL pullsDown;
@end
@interface NSPopUpButton : NSButton
- (instancetype)initWithFrame:(NSRect)buttonFrame pullsDown:(BOOL)flag;
@property (nullable, strong) NSMenu *menu;
@property BOOL pullsDown;
@end



// LogicBridge SDK: table views (declarations as in Apple's NSTableView.h; implemented by Cocotron's AppKit).
@class NSTableView;
@interface NSTableColumn : NSObject
@property (copy) NSString *identifier;
@end
@interface NSTableRowView : NSView
@end
@protocol NSTableViewDataSource <NSObject>
@optional
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView;
@end
@protocol NSTableViewDelegate <NSObject>
@optional
- (nullable NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(nullable NSTableColumn *)tableColumn row:(NSInteger)row;
- (nullable NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row;
- (BOOL)tableView:(NSTableView *)tableView isGroupRow:(NSInteger)row;
@end
@interface NSTableView : NSControl
@property (nullable, weak) id<NSTableViewDataSource> dataSource;
@property (nullable, weak) id<NSTableViewDelegate> delegate;
@property (readonly) NSInteger numberOfRows;
@property (readonly, copy) NSArray<NSTableColumn *> *tableColumns;
- (void)reloadData;
@end

NS_ASSUME_NONNULL_END

// ---- R562: alerts, sheets, the open panel and the search field of SwiftUI views ----
NS_ASSUME_NONNULL_BEGIN
@interface NSAlert : NSObject
@property (copy) NSString *messageText;
@property (copy) NSString *informativeText;
@property NSUInteger alertStyle;
@property (readonly, strong) NSWindow *window;
- (NSButton *)addButtonWithTitle:(NSString *)title;
- (void)beginSheetModalForWindow:(NSWindow *)sheetWindow completionHandler:(void (^ _Nullable)(NSInteger returnCode))handler;
@end
@interface NSButton (LBKeys)
@property (copy) NSString *keyEquivalent;
@end
@interface NSWindow (LBSheets)
- (instancetype)initWithContentRect:(NSRect)contentRect styleMask:(NSUInteger)style backing:(NSUInteger)backing defer:(BOOL)flag;
@property (nullable, strong) NSViewController *contentViewController;
@property (getter=isReleasedWhenClosed) BOOL releasedWhenClosed;
- (void)setContentSize:(NSSize)size;
- (void)orderOut:(nullable id)sender;
- (void)beginSheet:(NSWindow *)sheetWindow completionHandler:(void (^ _Nullable)(NSInteger returnCode))handler;
- (void)endSheet:(NSWindow *)sheetWindow;
@end
@interface NSOpenPanel : NSWindow
+ (NSOpenPanel *)openPanel NS_SWIFT_NAME(panel());
@property BOOL canChooseFiles;
@property BOOL canChooseDirectories;
@property BOOL allowsMultipleSelection;
@property (nullable, copy) NSArray<NSString *> *allowedFileTypes;
@property (readonly, copy) NSArray<NSURL *> *URLs NS_SWIFT_NAME(urls);
- (NSInteger)runModal;
@end
@interface NSSearchField : NSTextField
@end
NS_ASSUME_NONNULL_END

// ---- R562: dragging in SwiftUI views ----
NS_ASSUME_NONNULL_BEGIN
@interface NSPasteboard : NSObject
@property (readonly) NSInteger changeCount;
@end
@protocol NSDraggingInfo <NSObject>
@property (readonly) NSPoint draggingLocation;
@property (readonly) NSUInteger draggingSourceOperationMask;
@property (readonly) NSPasteboard *draggingPasteboard;
@end
@interface NSDraggingItem : NSObject
- (instancetype)initWithPasteboardWriter:(id)pasteboardWriter;
- (void)setDraggingFrame:(NSRect)frame contents:(nullable id)contents;
@end
@interface NSDraggingSession : NSObject
@end
@interface NSView (LBDragging)
- (void)registerForDraggedTypes:(NSArray<NSString *> *)newTypes;
- (nullable NSDraggingSession *)beginDraggingSessionWithItems:(NSArray<NSDraggingItem *> *)items event:(NSEvent *)event source:(id)source;
@end
@interface NSItemProvider (LBDragging)   // work/r533/companion/item_provider.m
+ (NSArray<NSItemProvider *> *)_lbProvidersFrom:(NSPasteboard *)pasteboard withData:(BOOL)withData NS_SWIFT_NAME(_lbProviders(from:withData:));
+ (void)_lbDragStarted:(NSArray<NSItemProvider *> *)providers;
- (nullable id)_lbPasteboardWriter;
- (id)loadObjectOfClass:(Class)aClass completionHandler:(void (^)(id _Nullable object, NSError * _Nullable error))completionHandler NS_SWIFT_NAME(_lbLoadObject(of:completionHandler:));
- (id)loadFileRepresentationForTypeIdentifier:(NSString *)type completionHandler:(void (^)(NSURL * _Nullable url, NSError * _Nullable error))completionHandler NS_SWIFT_NAME(_lbLoadFile(_:completionHandler:));
- (id)loadInPlaceFileRepresentationForTypeIdentifier:(NSString *)type completionHandler:(void (^)(NSURL * _Nullable url, BOOL inPlace, NSError * _Nullable error))completionHandler NS_SWIFT_NAME(_lbLoadInPlaceFile(_:completionHandler:));
@end
NS_ASSUME_NONNULL_END
