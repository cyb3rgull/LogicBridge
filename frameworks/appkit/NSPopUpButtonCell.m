/* Copyright (c) 2006-2007 Christopher J. W. Lloyd

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. */

#import <pthread.h>
#import <AppKit/NSEvent.h>
#import "NSImage+TemplateDrawing.h"
#import <AppKit/NSAppearance.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSGraphics.h>
#import <AppKit/NSGraphicsStyle.h>
#import <AppKit/NSImage.h>
#import <AppKit/NSMenu.h>
#import <AppKit/NSMenuView.h>
#import <AppKit/NSMenuWindow.h>
#import <AppKit/NSSubmenuView.h>
#import <AppKit/NSScreen.h>
#import <AppKit/NSMenu+Private.h>
#import <AppKit/NSPopUpButtonCell.h>
#import <AppKit/NSPopUpWindow.h>
#import <AppKit/NSRaise.h>
#import <Foundation/NSKeyedArchiver.h>
#import <objc/runtime.h>
extern BOOL NSCellLBAppKitTrackingEntered;

NSNotificationName NSPopUpButtonCellWillPopUpNotification =
        @"NSPopUpButtonCellWillPopUpNotification";

@interface NSButtonCell (AquaToolbarBezel)
- (NSRect) _aquaBezelArtworkRectForFrame: (NSRect) frame inView: (NSView *) controlView;
@end

// LogicBridge: as on macOS, a pop-up button cell follows its menu: when an item is added to the menu of a pop-up (not
// pull-down) cell that has no selected item, the first item becomes the selected one, so the button shows it. Programs
// that fill the menu directly ([[popUp menu] addItem...], Logic's plug-in pop-ups among them) and then select an item
// by a tag that is not (yet) there relied on this; without it their pop-ups showed no title at all.
static void LBObserveMenu(NSPopUpButtonCell *cell, NSMenu *menu) {
    if (menu != nil)
        [[NSNotificationCenter defaultCenter] addObserver: cell selector: @selector(_lbMenuDidAddItem:)
                                                     name: NSMenuDidAddItemNotification object: menu];
}

static void LBStopObservingMenu(NSPopUpButtonCell *cell, NSMenu *menu) {
    if (menu != nil)
        [[NSNotificationCenter defaultCenter] removeObserver: cell name: NSMenuDidAddItemNotification object: menu];
}

// LogicBridge: a button whose menu is taken away goes on showing the title it had (Logic gives its button a title that way:
// setTitle:, then setMenu: nil, and shows a menu of its own at a click).
static char sKeepsTitle;
static BOOL LBKeepsTitle(NSPopUpButtonCell *cell, NSMenu *menu) {
    return menu == nil && objc_getAssociatedObject(cell, &sKeepsTitle) != nil;
}
static void LBKeepTitle(NSPopUpButtonCell *cell, BOOL keeps) {
    objc_setAssociatedObject(cell, &sKeepsTitle, keeps ? cell : nil, OBJC_ASSOCIATION_ASSIGN);
}

@implementation NSPopUpButtonCell

- init {
    self = [super init];
    NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown = NO;
    _menu = [[NSMenu alloc] init];
    _selectedIndex = -1;
    LBObserveMenu(self, _menu);
    NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition = NSPopUpArrowAtCenter;
    NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge = NSMaxYEdge;
    NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem = YES;
    NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu = YES;
    // QUIRK: a new pop-up or pull-down button has the rounded bezel style. Not documented. Evidence:
    // black-box observation on macOS 10.14.4 (tier 2): -bezelStyle of a new NSPopUpButton is 1
    // (NSRoundedBezelStyle). Test: appkit-popup-aqua.m
    NS_EXTRA(NSButtonCell, self)->_bezelStyle = NSRoundedBezelStyle;
    // QUIRK: left aligned title, as in -initTextCell:pullsDown: (test_quirk_popup_title_left_aligned).
    [self setAlignment: NSTextAlignmentLeft];
    return self;
}

- (void) encodeWithCoder: (NSCoder *) coder {
    NSUnimplementedMethod();
}

- initWithCoder: (NSCoder *) coder {
    self = [super initWithCoder: coder];
    if ([coder allowsKeyedCoding]) {
        NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown = [coder decodeBoolForKey: @"NSPullDown"];
        _menu = [[coder decodeObjectForKey: @"NSMenu"] retain];
        LBObserveMenu(self, _menu);
        _selectedIndex = [coder decodeIntForKey: @"NSSelectedIndex"];
        NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition = [coder decodeIntForKey: @"NSArrowPosition"];
        NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge = [coder decodeIntForKey: @"NSPreferredEdge"];
        NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu = [coder decodeBoolForKey: @"NSUsesItemFromMenu"];
        // Written only when set (macOS 26.7.3, black-box).
        NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem = [coder decodeBoolForKey: @"NSAltersState"];

        [self synchronizeTitleAndSelectedItem];
    } else {
        int flags, selectedIndex;
        [coder decodeValuesOfObjCTypes: "i@i", &flags, &_menu, &selectedIndex];
        LBObserveMenu(self, _menu);
        _selectedIndex = selectedIndex;

        // The flag word, in Mac archives: bit 31 pulls down, bits 28-29 the preferred edge,
        // bit 27 uses the item from the menu, bit 26 alters the state of the selected
        // item and bits 24-25 the arrow position.
        NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown = (flags >> 31) & 1;
        NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge = (flags >> 28) & 3;
        NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu = (flags >> 27) & 1;
        NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem = (flags >> 26) & 1;
        NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition = (flags >> 24) & 3;

        // We can't call synchronizeTitleAndSelectedItem, as the _menu may not be finished decoding and we can't access the items
        NS_EXTRA(NSPopUpButtonCell, self)->_syncTitleNeeded = YES;
    }
    return self;
}

- copyWithZone: (NSZone *) zone {
    NSPopUpButtonCell *copy = [super copyWithZone: zone];

    NS_EXTRA_COPY(NSPopUpButtonCell, copy, self);
    NS_EXTRA(NSPopUpButtonCell, copy)->_delegate = nil;
    objc_storeWeak(&NS_EXTRA(NSPopUpButtonCell, copy)->_delegate, [self delegate]);
    copy->_menu = [_menu copy];
    LBObserveMenu(copy, copy->_menu);

    return copy;
}

- initTextCell: (NSString *) string pullsDown: (BOOL) pullDown {
    self = [super initTextCell: string];
    _menu = [[NSMenu alloc] initWithTitle: string ?: @""];
    LBObserveMenu(self, _menu);
    // The title becomes the first item; an empty title adds none.
    if ([string length] > 0) {
        [_menu addItemWithTitle: string action: [self action] keyEquivalent: @""];
        _selectedIndex = 0;
    } else {
        _selectedIndex = -1;
    }
    NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition = NSPopUpArrowAtCenter;
    NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge = NSMaxYEdge;
    NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown = pullDown;
    NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem = YES;
    NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu = YES;
    // QUIRK: the title of a new pop-up or pull-down button is left aligned (a plain button's is centered). Not
    // documented. Evidence: black-box observation on macOS 10.14.4 (tier 2): -alignment is 0 and the rendered title
    // starts at the title area's left edge. Test: tests/appkit-popup-title-rect.m (test_quirk_popup_title_left_aligned)
    [self setAlignment: NSTextAlignmentLeft];
    // QUIRK: a new pop-up or pull-down button has the rounded bezel style. Not documented. Evidence:
    // black-box observation on macOS 10.14.4 (tier 2): -bezelStyle of a new NSPopUpButton is 1
    // (NSRoundedBezelStyle). Test: appkit-popup-aqua.m
    NS_EXTRA(NSButtonCell, self)->_bezelStyle = NSRoundedBezelStyle;
    return self;
}

- (void) dealloc {
    if (NS_EXTRA_ALLOCATED(NSPopUpButtonCell, self))
        objc_storeWeak(&NS_EXTRA(NSPopUpButtonCell, self)->_delegate, nil);
    LBStopObservingMenu(self, _menu);
    [_menu release];
    NS_EXTRA_FREE(NSPopUpButtonCell, self);
    [super dealloc];
}

- (BOOL) isOpaque {
    return NO;
}

- (BOOL) pullsDown {
    return NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown;
}

- (NSMenu *) menu {
    return _menu;
}

- (BOOL) usesItemFromMenu {
    return NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu;
}

- (void) setUsesItemFromMenu: (BOOL) flag {
    NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu = flag;
    [self synchronizeTitleAndSelectedItem];
}

- (void) setMenuItem: (NSMenuItem *) item {
    BOOL independent = !NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu;
    BOOL removesOwnItem = independent && item == nil && [super menuItem] != nil;
    [super setMenuItem: item];
    if (independent) {
        // Explicitly removing an assigned independent item clears its title.
        if (removesOwnItem) {
            BOOL titleChanged = [[super title] length] != 0;
            [super setTitle: @""];
            if (titleChanged)
                [[self controlView] invalidateIntrinsicContentSize];
        }
        [self synchronizeTitleAndSelectedItem];
    }
}

// The cell's menu item is the item it shows.
- (NSMenuItem *) menuItem {
    return [self _displayedItem];
}

// The item whose title and image the button shows: the selected item of a
// pop-up menu or the first item of a pull-down menu, or, when the cell does
// not use an item from its menu, the cell's own menu item (none by default).
- (NSMenuItem *) _displayedItem {
    if (!NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu)
        return [super menuItem];

    NSArray *itemArray = [_menu itemArray];

    // A pop-up with no selection shows no title (title "" at index -1, macOS 26.1, tier 2, Mac probe P39).
    if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown) {
        if ([itemArray count] > 0)
            return [itemArray objectAtIndex: 0];
    } else if (_selectedIndex >= 0 && _selectedIndex < [itemArray count]) {
        return [itemArray objectAtIndex: _selectedIndex];
    }
    return nil;
}

- (BOOL) autoenablesItems {
    return NS_EXTRA(NSPopUpButtonCell, self)->_autoenablesItems;
}

- (NSPopUpArrowPosition) arrowPosition {
    return NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition;
}

- (NSRectEdge) preferredEdge {
    return NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge;
}

- (NSArray *) itemArray {
    return [_menu itemArray];
}

- (NSInteger) numberOfItems {
    return [_menu numberOfItems];
}

- (NSMenuItem *) itemAtIndex: (NSInteger) index {
    return [_menu itemAtIndex: index];
}

- (NSMenuItem *) itemWithTitle: (NSString *) title {
    return [_menu itemWithTitle: title];
}

- (NSMenuItem *) lastItem {
    if ([_menu numberOfItems] == 0)
        return nil;

    return [_menu itemAtIndex: [_menu numberOfItems] - 1];
}

- (NSInteger) indexOfItem: (NSMenuItem *) item {
    return [_menu indexOfItem: item];
}

- (NSInteger) indexOfItemWithTitle: (NSString *) title {
    return [_menu indexOfItemWithTitle: title];
}

- (NSInteger) indexOfItemWithTag: (NSInteger) tag {
    return [_menu indexOfItemWithTag: tag];
}

- (NSInteger) indexOfItemWithRepresentedObject: object {
    return [_menu indexOfItemWithRepresentedObject: object];
}

- (NSInteger) indexOfItemWithTarget: target andAction: (SEL) action {
    return [_menu indexOfItemWithTarget: target andAction: action];
}

- (NSMenuItem *) selectedItem {
    if (_selectedIndex < 0)
        return nil;

    if (_selectedIndex >= [_menu numberOfItems]) {
        return nil;
    }

    return [_menu itemAtIndex: _selectedIndex];
}

- (NSString *) titleOfSelectedItem {
    return [[self selectedItem] title];
}

// LogicBridge: the title of a pop-up button cell is the title of the item it shows (the selected item, or the first
// item of a pull-down), whenever it is asked. The stored copy was only refreshed by -synchronizeTitleAndSelectedItem,
// so a cell whose stored title was written afterwards (subclasses such as Logic's MAPopUpButtonCell, which draws
// [self title] itself) kept showing NSButtonCell's placeholder "Button" in front of a populated menu.
- (void) _lbRefreshStoredTitle {
    // (R584: an item of the cell's own, too: a subclass whose -synchronizeTitleAndSelectedItem does not reach this one showed no title in Logic's
    // automation pop-ups of the track headers.)
    if (NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu ? LBKeepsTitle(self, _menu) : [super menuItem] == nil)
        return;
    NSMenuItem *item = [self _displayedItem];
    NSString *shown = item != nil ? [item title] : (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown ? nil : @"");
    if (shown != nil && ![shown isEqualToString: [super title] ?: @""])
        [super setTitle: shown];
}

- (NSString *) title {
    [self _lbRefreshStoredTitle];
    return [super title];
}

- (NSAttributedString *) attributedTitle {
    [self _lbRefreshStoredTitle];
    NSAttributedString *title = [super attributedTitle];
    // The title of a pop-up button is one line: where it does not fit, it is cut and not wrapped (the names of the rows in Logic's step
    // sequencer, which its own cell draws with the attributes of this title).
    if ([title length] > 0) {
        NSParagraphStyle *style = [title attribute: NSParagraphStyleAttributeName atIndex: 0 effectiveRange: NULL];

        if (style != nil && ([style lineBreakMode] == NSLineBreakByWordWrapping || [style lineBreakMode] == NSLineBreakByCharWrapping)) {
            NSMutableParagraphStyle *line = [[style mutableCopy] autorelease];
            NSMutableAttributedString *cut = [[title mutableCopy] autorelease];

            [line setLineBreakMode: NSLineBreakByTruncatingTail];
            [cut addAttribute: NSParagraphStyleAttributeName value: line range: NSMakeRange(0, [cut length])];
            return cut;
        }
    }
    return title;
}

- (NSInteger) indexOfSelectedItem {
    return _selectedIndex;
}

- (void) setPullsDown: (BOOL) flag {
    NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown = flag;
}

- (void) setMenu: (NSMenu *) menu {
    if (menu != nil)
        LBKeepTitle(self, NO);
    else if (_menu != nil && [[self title] length] > 0)
        LBKeepTitle(self, YES);
    menu = [menu retain];
    LBStopObservingMenu(self, _menu);
    [_menu release];
    _menu = menu;
    LBObserveMenu(self, _menu);

    if ([_menu numberOfItems] > 0)
        _selectedIndex = 0;
    else
        _selectedIndex = -1;

    [self synchronizeTitleAndSelectedItem];
}

- (void) _lbMenuDidAddItem: (NSNotification *) note {
    if ([note object] != _menu || NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown || _selectedIndex >= 0 ||
        [_menu numberOfItems] == 0)
        return;
    [self selectItemAtIndex: 0];
}

- (void) setAutoenablesItems: (BOOL) value {
    NS_EXTRA(NSPopUpButtonCell, self)->_autoenablesItems = value ? YES : NO;
}

- (void) setArrowPosition: (NSPopUpArrowPosition) position {
    NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition = position;
}

- (void) setPreferredEdge: (NSRectEdge) edge {
    edge = NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge;
}

// Appends an item for the title without looking for an earlier item of the
// same title. The first item of an empty menu becomes the selected one.
- (NSMenuItem *) _appendItemWithTitle: (NSString *) title {
    NSMenuItem *item = [_menu addItemWithTitle: title
                                        action: @selector(_popUpItemAction:)
                                 keyEquivalent: @""];
    [item setTarget: self];

    if (_selectedIndex < 0) {
        _selectedIndex = 0;
        [self _setStateOfItemAtIndex: 0 to: NSControlStateValueOn];
    }
    return item;
}

- (void) _addItemWithTitle: (NSString *) title {

    // QUIRK: an item with an empty title never replaces an earlier one: only titled items are
    // de-duplicated, so adding @"" to a pop-up that holds a separator or an empty-titled item
    // keeps both. Not documented. Evidence: black-box observation of NSPopUpButtonCell on
    // macOS 26.7.3 and 10.14.4 (tier 2): [A]+A has 1 item, []+@"" 2, [A,@"",B]+@"" 4.
    // Test: appkit-nsmenuitem-title-never-nil (quirk: empty titles are not de-duplicated)
    NSMenuItem *duplicate = [title length] > 0 ? [_menu itemWithTitle: title] : nil;
    if (duplicate != nil) {
        // don't allow items with duplicate titles by default
        [_menu removeItem: duplicate];
    }

    [self _appendItemWithTitle: title];
}

- (void) addItemWithTitle: (NSString *) title {
    [self _addItemWithTitle: title];
    [self synchronizeTitleAndSelectedItem];
}

- (void) addItemsWithTitles: (NSArray *) titles {
    NSInteger i, count = [titles count];

    for (i = 0; i < count; i++)
        [self _addItemWithTitle: [titles objectAtIndex: i]];

    [self synchronizeTitleAndSelectedItem];
}

- (void) removeAllItems {
    [_menu removeAllItems];
    _selectedIndex = -1;
    [self synchronizeTitleAndSelectedItem];
}

- (void) removeItemAtIndex: (NSInteger) index {
    [_menu removeItemAtIndex: index];

    if (_selectedIndex >= [_menu numberOfItems]) {
        // Don't know what to select anymore...
        _selectedIndex = -1;
    }
    [self synchronizeTitleAndSelectedItem];
}

- (void) removeItemWithTitle: (NSString *) title {
    NSInteger index = [self indexOfItemWithTitle: title];
    [self removeItemAtIndex: index];
}

- (void) insertItemWithTitle: (NSString *) title atIndex: (NSInteger) index {
    [_menu insertItemWithTitle: title
                        action: @selector(_popUpItemAction:)
                 keyEquivalent: @""
                       atIndex: index];
    NSMenuItem *check = [_menu itemAtIndex: index];
    [check setTarget: self];

    [self synchronizeTitleAndSelectedItem];
}

- (void) selectItem: (NSMenuItem *) item {

    NSInteger selectedIndex = _selectedIndex;
    if (item == nil)
        selectedIndex = -1;
    else {
        NSInteger check = [[_menu itemArray] indexOfObjectIdenticalTo: item];

        selectedIndex = (check == NSNotFound) ? -1 : check;
    }

    // LogicBridge: the title is synchronized only when the selection changes. A subclass may select an item from its
    // own -synchronizeTitleAndSelectedItem (Logic's MAPopUpButtonCell picks the item to show there and then selects
    // it); synchronizing again for an unchanged selection would call that override back without end. That this
    // works on macOS shows that AppKit does not synchronize for an unchanged selection.
    BOOL changed = selectedIndex != _selectedIndex;
    if (changed) {
        [self willChangeValueForKey: @"selectedItem"];
        [self _setStateOfItemAtIndex: _selectedIndex to: NSControlStateValueOff];
        _selectedIndex = selectedIndex;
        [self didChangeValueForKey: @"selectedItem"];
    }
    [self _setStateOfItemAtIndex: _selectedIndex to: NSControlStateValueOn];
    // LogicBridge: selecting updates the title the cell shows, but it does not call an overriding
    // -synchronizeTitleAndSelectedItem. Logic's MAPopUpButtonCell overrides it to select the first item whose state is
    // on, and selects nothing when none is; its plug-in pop-ups do not alter the state of the selected item. Had selecting
    // called that override, every selection would end in "nothing selected" (as it did here: their titles stayed
    // empty), so on macOS -selectItem: cannot be calling it.
    if (changed)
        [self _lbSynchronizeTitleAndSelectedItem];
}

// An index that names no item selects nothing and raises nothing, while -itemAtIndex: raises for it. A table gives its
// pop-up data cell an index from the data source before the delegate fills the menu.
// Observed on macOS 26.7.3 and 10.14.4 (tier 2): [1 item] selectItemAtIndex: 1 and -1 and [0 items]
// selectItemAtIndex: 0 raise nothing and leave the index -1, whereas -itemAtIndex: 1 and -1 raise
// NSInternalInconsistencyException.
// Test: appkit-popup-cell-index-beyond-items
- (void) selectItemAtIndex: (NSInteger) index {
    NSMenuItem *item = (index < 0 || index >= [_menu numberOfItems]) ? nil : [self itemAtIndex: index];

    [self selectItem: item];
}

// The object value of a pop-up cell is the index of its selected item (-1 for none). Setting it
// selects that index for a number, or for a string by the integer value of the string (a title is
// not looked up), and selects nothing for nil, an index beyond the items or one below 0. The numeric
// and string accessors do not follow the index: they say whether an item is selected (1 or 0, "1" or
// "0"), and -setIntValue: and -setStringValue: do nothing (observed only with no selection; with a selection
// they and the other value setters, which still select through -setObjectValue:, were not observed). Not documented. Evidence:
// black-box observation of NSPopUpButtonCell and NSPopUpButton on macOS 26.1 (tier 2, Mac probes P35
// and P39): 3 items, fresh: index 0, objectValue 0, intValue 1; selected 1 or 2: intValue/integerValue/
// doubleValue 1, stringValue "1"; no selection: objectValue -1, those 0 and "0"; setObjectValue: @2 -> 2,
// @9 -> -1, @"item1" and @"nothing" -> 0, nil -> -1; with no selection, setIntValue:1 and
// setStringValue:@"item2" leave index -1. Not observed: floatValue (taken to be doubleValue), strings of
// digits, the other value setters.
// Test: appkit-popup-cell-set-object-value
- (void) setObjectValue: (id<NSCopying>) value {
    NSInteger index = -1;

    // NSButtonCell's initializers set the object value (the state) before the pop-up cell has its menu.
    if (_menu == nil)
        return;

    if ([(id) value isKindOfClass: [NSNumber class]] || [(id) value isKindOfClass: [NSString class]]) {
        index = [(id) value integerValue];
    }
    [self selectItemAtIndex: index];
}

- (id) objectValue {
    return [NSNumber numberWithInteger: [self indexOfSelectedItem]];
}

- (int) _hasSelectedItem {
    return _menu != nil && [self indexOfSelectedItem] >= 0;
}

- (int) intValue {
    return [self _hasSelectedItem];
}

- (NSInteger) integerValue {
    return [self _hasSelectedItem];
}

- (float) floatValue {
    return [self _hasSelectedItem];
}

- (double) doubleValue {
    return [self _hasSelectedItem];
}

- (NSString *) stringValue {
    return [self _hasSelectedItem] ? @"1" : @"0";
}

- (void) setIntValue: (int) value {
}

- (void) setStringValue: (NSString *) value {
}

// The state of the cell follows the selection: 1 with a selected item, 0 without, and setting it or stepping it to the
// next one changes nothing (an NSPopUpButton toggles the state of its cell after a selection, which must not select
// again). A button cell would derive the state from the object value, which here is the selected index. Not documented.
// Evidence: black-box observation of NSPopUpButtonCell and NSPopUpButton on macOS 26.7.3 and 10.14.4 (tier 2): 3 items,
// fresh: state 1; selectItemAtIndex: 2: state 1; selectItemAtIndex: -1: state 0; with item 0 selected, setState: 0 and
// setState: 1 both leave state 1 and index 0; toggling the state of a button's cell leaves its index.
// Test: appkit-popup-cell-set-object-value
- (NSControlStateValue) state {
    return [self _hasSelectedItem];
}

- (void) setState: (NSControlStateValue) value {
}

- (void) setNextState {
}

// QUIRK: a title that only matches a separator item (an empty title) selects nothing: the index
// of the selected item becomes -1. Not documented. Evidence: black-box observation of
// NSPopUpButtonCell on macOS 26.7.3 and 10.14.4 (tier 2), [A, separator] with @"".
// Test: appkit-nsmenuitem-title-never-nil (quirk: selecting the title of a separator)
- (void) selectItemWithTitle: (NSString *) title {
    NSInteger index = [self indexOfItemWithTitle: title];

    if (index >= 0 && [[self itemAtIndex: index] isSeparatorItem])
        index = -1;
    [self selectItemAtIndex: index];
}

- (BOOL) selectItemWithTag: (NSInteger) tag {
    NSInteger index = [self indexOfItemWithTag: tag];

    if (index < 0)
        return NO;

    [self selectItemAtIndex: index];
    return YES;
}

- (NSString *) itemTitleAtIndex: (NSInteger) index {
    return [[self itemAtIndex: index] title];
}

- (NSArray *) itemTitles {
    NSMutableArray *result = [NSMutableArray array];
    NSArray *array = [self itemArray];
    NSInteger i, count = [array count];

    for (i = 0; i < count; i++)
        [result addObject: [[array objectAtIndex: i] title]];

    return result;
}

- (BOOL) altersStateOfSelectedItem {
    return NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem;
}

// As on macOS 26.7.3 (black-box): turning it off clears the state of every item, turning it on
// sets the selected item's state and leaves the others alone.
- (void) setAltersStateOfSelectedItem: (BOOL) flag {
    NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem = flag;
    if (flag)
        [self _setStateOfItemAtIndex: _selectedIndex to: NSControlStateValueOn];
    else
        for (NSMenuItem *item in [_menu itemArray])
            [item setState: NSControlStateValueOff];
}

// With altersStateOfSelectedItem, the item a pop-up menu selects is turned on and the one it
// selected before is turned off (macOS 26.7.3, black-box). A pull-down menu's items keep their
// states.
- (void) _setStateOfItemAtIndex: (NSInteger) index to: (NSControlStateValue) state {
    if (!NS_EXTRA(NSPopUpButtonCell, self)->_altersStateOfSelectedItem || NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown)
        return;
    if (index >= 0 && index < [_menu numberOfItems])
        [[_menu itemAtIndex: index] setState: state];
}

- (void) synchronizeTitleAndSelectedItem {
    [self _lbSynchronizeTitleAndSelectedItem];
}

// The title of the cell from the item it shows, without going through subclass overrides of
// -synchronizeTitleAndSelectedItem.
- (void) _lbSynchronizeTitleAndSelectedItem {
    NSMenuItem *item = [self _displayedItem];
    // With no items the title is the empty string rather than nil.
    NSString *oldTitle = [[super title] retain];

    // With no independent menu item, the manually assigned title belongs
    // to the cell. Synchronization must leave its value intact.
    if (item != nil || (NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu && !LBKeepsTitle(self, _menu)))
        [super setTitle: item != nil ? [item title] : @""];
    // The size of a pop-up button follows the title it shows.
    if (![oldTitle isEqual: [super title]])
        [[self controlView] invalidateIntrinsicContentSize];
    [oldTitle release];
    // For a redraw of the control
    [(NSControl *) [self controlView] updateCell: self];
}

- (NSImage *) arrowImage {
    if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown)
        return [NSImage imageNamed: @"NSPopUpButtonCellPullDown"];
    else
        return [NSImage imageNamed: @"NSPopUpButtonCellPopUp"];
}

- (NSRect) _arrowRectForRect: (NSRect) frame {
    NSRect result;
    // For no arrow or no arrow image, return a zero-sized
    // rect positioned on the right edge of the frame.
    result.origin.x = NSMaxX(frame);
    result.origin.y = NSMaxY(frame);
    result.size.width = 0;
    result.size.height = frame.size.height;

    if (NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition != NSPopUpNoArrow) {
        NSImage *arrowImage =
                (NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition != NSPopUpNoArrow) ? [self arrowImage] : NULL;

        if (arrowImage != nil) {

            // Scale down the arrows so they look proportional to the control
            // size
            CGFloat sizeFactor = 0;

            switch ([self controlSize]) {
            case NSRegularControlSize:
            case NSControlSizeLarge:
                sizeFactor = 0;
                break;
            case NSSmallControlSize:
                sizeFactor = 1;
                break;
            case NSMiniControlSize:
                sizeFactor = 2;
                break;
            }
            NSRect otherFrame = frame;
            NSSize arrowSize = [arrowImage size];
            otherFrame.origin.x += otherFrame.size.width -
                                   (arrowSize.width + (4 - sizeFactor));
            otherFrame.origin.y +=
                    (otherFrame.size.height - arrowSize.height) / 2;
            otherFrame.size = arrowSize;

            result = NSInsetRect(otherFrame, sizeFactor, sizeFactor);
        }
    }
    return result;
}

// QUIRK: the title area of a bordered pop-up or pull-down button with an arrow starts a fixed distance from the left
// edge and leaves a fixed width at the right for the bezel's arrows, which is why a pop-up button sized to its widest
// title (see -cellSize) shows that title in full. The distances depend on the type and the control size (left, then
// total width taken, at the regular, small and mini sizes): pop-up 11/32, 11/31, 11/32; pull-down 12/34, 11/33, 10/31.
// Not documented. Evidence: black-box observation on macOS 10.14.4 (tier 2) of -titleRectForBounds: with bounds 60 and
// 200 points wide, and of the ink of a rendered title.
// Test: tests/appkit-popup-title-rect.m (test_quirk_popup_title_rect)
static void popUpTitleInsets(BOOL pullsDown, NSControlSize size, CGFloat *left, CGFloat *taken) {
    switch (size) {
    case NSSmallControlSize:
        *left = 11;
        *taken = pullsDown ? 33 : 31;
        break;
    case NSMiniControlSize:
        *left = pullsDown ? 10 : 11;
        *taken = pullsDown ? 31 : 32;
        break;
    default:
        *left = pullsDown ? 12 : 11;
        *taken = pullsDown ? 34 : 32;
        break;
    }
}

// QUIRK: with the textured rounded bezel style the title area starts 7 points from the left edge and leaves 23
// points (pop-up) or 24 (pull-down) at the right for the chevrons, 22 for a small pop-up. Not documented. Evidence:
// black-box observation of -titleRectForBounds: with 100 point bounds on macOS 10.14.4 (tier 2), probe
// mac-probes/aqua-toolbar.m of the research notes. Test: appkit-toolbar-controls-aqua.m (test_quirk_textured_popup)
static void texturedPopUpTitleInsets(BOOL pullsDown, NSControlSize size, CGFloat *left, CGFloat *taken) {
    *left = 7;
    *taken = pullsDown ? 24 : (size == NSSmallControlSize ? 22 : 23);
}

- (NSRect) titleRectForBounds: (NSRect) rect {
    rect = [super titleRectForBounds: rect];
    if (NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition != NSPopUpNoArrow) {
        if ([self isBordered]) {
            CGFloat left, taken;

            if (NS_EXTRA(NSButtonCell, self)->_bezelStyle == NSTexturedRoundedBezelStyle)
                texturedPopUpTitleInsets(NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown, [self controlSize], &left,
                                         &taken);
            else
                popUpTitleInsets(NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown, [self controlSize], &left, &taken);
            rect.origin.x += left;
            rect.size.width = MAX(0, rect.size.width - taken);
            // LogicBridge (R562): the area is as high as the line of text and lies where -drawTitle:withFrame:inView: draws it. Logic
            // places "View:" beside the zoom pop-up of its plug-in windows by this rectangle; with the full height it stood 3 points too high.
            CGFloat line = ceil([[self attributedTitle] size].height);
            if (line > 0 && line < rect.size.height) {
                CGFloat height = rect.size.height, middle = floor((height - line) / 2 + 0.5);

                // LogicBridge (R577): a subclass that draws its title itself, starting from this area, gets the place macOS gives: the
                // baseline does not depend on the size of the font. The numbers are those of Logic's own copy of the rule for the
                // usual fonts (-[MAPopUpButtonCell mapopupbuttoncell_titleRectForBounds:]); that a larger font keeps the baseline follows
                // from the insets of Retro Synth's menus (19 points in 29 down by 4, 13 points in 23 down by 1 or 2). Centered, they
                // stood 2 to 5 points too low. The titles drawn here stay in the middle, as in the controls of Windows.
                NSControlSize control = [self controlSize];
                if (NS_EXTRA(NSButtonCell, self)->_bezelStyle == NSRoundedBezelStyle && control != NSMiniControlSize && [self font] != nil &&
                    [self methodForSelector: @selector(titleRectForBounds:)] != [NSPopUpButtonCell instanceMethodForSelector: @selector(titleRectForBounds:)]) {
                    CGFloat usual = [[NSFont systemFontOfSize: [NSFont systemFontSizeForControlSize: control]] ascender];
                    middle = height <= 22 ? 2 : floor(height / 2 - (control == NSSmallControlSize ? 6 : 9));
                    middle = floor(middle + usual - [[self font] ascender] + 0.5);
                }
                rect.origin.y += middle;
                rect.size.height = line;
            }
            return rect;
        }
        // Don't use the room used by the arrow, with some margin
        NSRect arrowRect = [self _arrowRectForRect: rect];
        rect.size.width = NSMinX(arrowRect) - NSMinX(rect) - 5.;
    }
    return rect;
}

// QUIRK: a title that is a little too wide for its area is drawn with tighter spacing (here: squeezed horizontally) before it
// is shortened with an ellipsis: the overflow is taken up as long as it is at most 4% of the text's width. Not
// documented for this cell (the documented NSParagraphStyle property allowsDefaultTighteningForTruncation names the
// idea, not the limit). Evidence: black-box observation on macOS 10.14.4 (tier 2) of the rendered ink of a 13 and an
// 11 point title in areas 2 to 6 points narrower than the text: it narrows by the overflow up to about 4 points of
// 104 and 89, and loses a character from about 6 and 5 points on.
// Test: tests/appkit-popup-title-rect.m (test_quirk_popup_title_tightened)
- (NSRect) drawTitle: (NSAttributedString *) title withFrame: (NSRect) titleRect inView: (NSView *) controlView {
    CGFloat width = ceil([title size].width);
    CGFloat excess = width - titleRect.size.width;

    if (excess > 0 && excess <= width * 0.04) {
        // The text is squeezed horizontally into the area (its letters and the spaces between them).
        CGContextRef context = [[NSGraphicsContext currentContext] graphicsPort];
        NSRect wide = titleRect;
        NSRect result;

        wide.size.width = width;
        CGContextSaveGState(context);
        CGContextTranslateCTM(context, titleRect.origin.x, 0);
        CGContextScaleCTM(context, titleRect.size.width / width, 1);
        CGContextTranslateCTM(context, -titleRect.origin.x, 0);
        result = [super drawTitle: title withFrame: wide inView: controlView];
        CGContextRestoreGState(context);
        return result;
    }
    return [super drawTitle: title withFrame: titleRect inView: controlView];
}

// The border and background of a pop-up button cell is its bezel (with the arrows of the styles that have them), and
// the whole cell is that and then the interior, so a subclass overriding the step is called once, before the bezel.
// Observed on macOS 26.7.3 and 10.14.4 (x86_64 and i386), probe p767.m of batch 12a in mac-probes/cristim: for a
// bordered pop-up button cell the step draws the pixels of the bezel and calls it once.
- (void) drawBorderAndBackgroundWithFrame: (NSRect) cellFrame inView: (NSView *) controlView {
    [self drawBezelWithFrame: cellFrame inView: controlView];
}

- (void) drawWithFrame: (NSRect) cellFrame inView: (NSView *) controlView {
    _controlView = controlView;

    if ([self isTransparent])
        return;

    [self drawBorderAndBackgroundWithFrame: cellFrame inView: controlView];
    [self drawInteriorWithFrame: cellFrame inView: controlView];
}

// LogicBridge: a menu item cell draws its interior through -drawImageWithFrame:inView: and -drawTitleWithFrame:inView:
// (NSMenuItemCell), and pop-up button cell subclasses override these to draw the title or the image themselves (Logic's
// MAPopUpButtonCell draws its title with the text style of its asset in -drawTitleWithFrame:inView: and sets no title
// for the button cell drawing). A subclass that overrides either is drawn through them, image and then title; any other
// pop-up button cell keeps the button cell's interior drawing. Without this, such pop-up buttons showed no title.
static BOOL LBPopUpCellOverrides(NSPopUpButtonCell *cell, SEL selector) {
    // the class is looked up by name: this file refers to no class of its own otherwise
    return class_getMethodImplementation(object_getClass(cell), selector) !=
           class_getMethodImplementation(objc_getClass("NSPopUpButtonCell"), selector);
}

- (void) drawInteriorWithFrame: (NSRect) frame inView: (NSView *) controlView {
    if (!LBPopUpCellOverrides(self, @selector(drawTitleWithFrame:inView:)) &&
        !LBPopUpCellOverrides(self, @selector(drawImageWithFrame:inView:))) {
        [super drawInteriorWithFrame: frame inView: controlView];
        return;
    }
    [self drawImageWithFrame: frame inView: controlView];
    [self drawTitleWithFrame: frame inView: controlView];
}

// The image of the selected item in the image area of the cell.
- (void) drawImageWithFrame: (NSRect) frame inView: (NSView *) controlView {
    NSImage *image = [self image];
    if (image != nil)
        [self drawImage: image withFrame: [self imageRectForBounds: frame] inView: controlView];
}

// The title of the selected item in the title area of the cell.
- (void) drawTitleWithFrame: (NSRect) frame inView: (NSView *) controlView {
    NSAttributedString *title = [self attributedTitle];
    if ([title length] > 0)
        [self drawTitle: title withFrame: [self titleRectForBounds: frame] inView: controlView];
}

- (void) drawBezelWithFrame: (NSRect) frame inView: (NSView *) controlView {

    [super drawBezelWithFrame: frame inView: controlView];

    // Now draw the arrow, unless the bezel included it
    if ([self isBordered] && NS_EXTRA(NSButtonCell, self)->_bezelStyle == NSRoundedBezelStyle)
        return;
    if ([self isBordered] && NS_EXTRA(NSButtonCell, self)->_bezelStyle == NSTexturedRoundedBezelStyle) {
        if (NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition == NSPopUpNoArrow)
            return;

        // the chevrons are drawn by the style, on the bezel's artwork, for a view that is not flipped
        NSRect art = [self _aquaBezelArtworkRectForFrame: frame inView: controlView];
        CGContextRef context = [[NSGraphicsContext currentContext] graphicsPort];

        CGContextSaveGState(context);
        if ([controlView isFlipped]) {
            CGContextTranslateCTM(context, 0, 2 * art.origin.y + art.size.height);
            CGContextScaleCTM(context, 1, -1);
        }
        [[controlView graphicsStyle] drawTexturedPopUpArrowsInRect: art
                                                         pullsDown: NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown
                                                           enabled: [self isEnabled]
                                                       controlSize: [self controlSize]];
        CGContextRestoreGState(context);
        return;
    }
    if (NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition != NSPopUpNoArrow) {
        NSImage *arrowImage =
                (NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition != NSPopUpNoArrow) ? [self arrowImage] : NULL;

        if (arrowImage == NULL)
            return;

        NSRect arrowFrame = [self _arrowRectForRect: frame];
        // LogicBridge (R562): the black artwork is for the light appearance; in the dark one the arrows are as light as the title beside them
        if ([[[NSAppearance currentDrawingAppearance] bestMatchFromAppearancesWithNames: [NSArray arrayWithObjects: NSAppearanceNameAqua, NSAppearanceNameDarkAqua, nil]] isEqualToString: NSAppearanceNameDarkAqua])
            arrowImage = [arrowImage _imageTintedWithColor: [self isEnabled] ? [NSColor controlTextColor] : [NSColor disabledControlTextColor]];
        [[controlView graphicsStyle] drawButtonImage: arrowImage
                                              inRect: arrowFrame
                                             enabled: YES
                                               mixed: YES];
    }
}

// LogicBridge (R560): the widths of the titles of menus, which every pass of the layout asks for again (all scales of the piano roll's list twice per
// step of a divider).
static CGFloat LBWidthOfTitle(NSString *title, NSFont *font, NSDictionary *attributes) {
    static struct { NSString *title; NSFont *font; CGFloat width; } known[512];
    if (title == nil || font == nil || !pthread_main_np())
        return [title sizeWithAttributes: attributes].width;
    NSUInteger slot = ([title hash] ^ ((uintptr_t) font >> 4)) * 0x9E3779B97F4A7C15ull >> 55;
    if (known[slot].title != nil && known[slot].font == font && (known[slot].title == title || [known[slot].title isEqualToString: title]))
        return known[slot].width;
    CGFloat width = [title sizeWithAttributes: attributes].width;
    [known[slot].title release];
    [known[slot].font release];
    known[slot].title = [title copy];
    known[slot].font = [font retain];
    known[slot].width = width;
    return width;
}

// QUIRK: a pop-up button (not a pull-down) is as wide as its widest item, not as the item that is
// shown, so that the selection changing does not resize it: the widest title plus a fixed amount
// for the bezel and the arrows, rounded up. The amount depends on the control size. Not documented.
// Evidence: black-box observation on macOS 10.14.4 (tier 2) of the intrinsic width with titles of
// 156, 135 and 113 points at the three control sizes, probe mac-probes/ua5-intrinsic.m of the
// Darling research notes; 26.7.3 differs and is not followed.
// Test: tests/appkit-popup-stepper-intrinsic-size.m (test_quirk_popup_widest_item_width)
- (CGFloat) _widestItemWidthForPopUp {
    NSFont *font = [self font];
    NSDictionary *attributes = font != nil ? [NSDictionary dictionaryWithObject: font forKey: NSFontAttributeName] : nil;
    CGFloat widest = 0;

    for (NSMenuItem *item in [self itemArray]) {
        NSString *title = [item title];

        if (![item isSeparatorItem])
            widest = MAX(widest, LBWidthOfTitle(title, font, attributes));
    }
    return widest;
}

- (NSSize) cellSize {
    NSSize result = [super cellSize];

    if (!NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown && [[self itemArray] count] > 0) {
        CGFloat extra = 32;

        if ([self controlSize] == NSSmallControlSize)
            extra = 28;
        else if ([self controlSize] == NSMiniControlSize)
            extra = 33;
        CGFloat fitted = ceil([self _widestItemWidthForPopUp] + extra);

        result.width = MAX(result.width, fitted);
    } else if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown &&
               NS_EXTRA(NSPopUpButtonCell, self)->_arrowPosition != NSPopUpNoArrow) {
        if ([self isBordered]) {
            CGFloat left, taken;

            if (NS_EXTRA(NSButtonCell, self)->_bezelStyle == NSTexturedRoundedBezelStyle)
                texturedPopUpTitleInsets(YES, [self controlSize], &left, &taken);
            else
                popUpTitleInsets(YES, [self controlSize], &left, &taken);
            NSAttributedString *title = [self attributedTitle];
            CGFloat titleWidth = title != nil ? [title size].width : 0;
            NSImage *image = [self image];
            CGFloat imageWidth = image != nil ? [image size].width + 4 : 0;

            result.width = MAX(result.width, ceil(titleWidth + imageWidth + taken));
        } else {
            NSImage *arrowImage = [self arrowImage];
            if (arrowImage != nil) {
                CGFloat sizeFactor = 0;
                if ([self controlSize] == NSSmallControlSize)
                    sizeFactor = 1;
                else if ([self controlSize] == NSMiniControlSize)
                    sizeFactor = 2;
                result.width = ceil(result.width + [arrowImage size].width + (4 - sizeFactor) + 5.0);
            }
        }
    }

    switch ([self controlSize]) {

    case NSRegularControlSize:
    case NSControlSizeLarge:
        // LogicBridge: 20 where constraints place it, the height that nibs made with the SDK of macOS 14 and later leave for it. (Four rows of the
        // AAF export's grid did not fit: the last ones were cut.)
        result.height = [self controlView] != nil && ![[self controlView] translatesAutoresizingMaskIntoConstraints] ? 20 : 22;
        break;

    case NSSmallControlSize:
        result.height = 19;
        break;

    case NSMiniControlSize:
        result.height = 15;
        break;
    }

    return result;
}

- (void) setTitle: (NSString *) title {

    if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown) {
        // Doc.s for pulls down behavior are not correct, it just sets the title
        // to the argument and doesn't affect the selection
        [super setTitle: title];
    } else if (!NS_EXTRA(NSPopUpButtonCell, self)->_usesItemFromMenu && [super menuItem] != nil) {
        // LogicBridge (R574): a button that shows an item of its own gives the title to that item; its menu stays as it is. Logic does this
        // for the "Quantize Start" of the Live Loops grid, whose field stayed empty while the title went into the menu.
        [[super menuItem] setTitle: title != nil ? title : @""];
        [self synchronizeTitleAndSelectedItem];
    } else if (_menu == nil) {
        LBKeepTitle(self, YES);
        [super setTitle: title ?: @""];
        [[self controlView] invalidateIntrinsicContentSize];
        [(NSControl *) [self controlView] updateCell: self];
    } else {
        NSMenuItem *item = [_menu itemWithTitle: title];

        if (item == nil)
            [self addItemWithTitle: title];

        [self selectItemWithTitle: title];
    }
}

// From Cocoa doc :
// This method has no effect.
// The image displayed in a pop up button is taken from the selected menu item
// (in the case of a pop up menu) or from the first menu item (in the case of a
// pull-down menu).
- (void) setImage: (NSImage *) image {
}

- (NSImage *) image {
    return [[self _displayedItem] image];
}

- (NSCellImagePosition) imagePosition {
    // It seems Cocoa popup buttons never ignore the image - they are drawn at
    // Left position if set to None
    NSCellImagePosition imagePosition = [super imagePosition];
    return imagePosition == NSNoImage ? NSImageLeft : imagePosition;
}

- (NSInteger) tag {
    return [[self selectedItem] tag];
}

// Sent before the menu is shown. A subclass can fill the menu before it calls super.
- (void) attachPopUpWithFrame: (NSRect) cellFrame inView: (NSView *) controlView {
    if ([controlView isKindOfClass: [NSPopUpButton class]])
        [[NSNotificationCenter defaultCenter] postNotificationName: NSPopUpButtonWillPopUpNotification object: controlView];
    [[NSNotificationCenter defaultCenter] postNotificationName: NSPopUpButtonCellWillPopUpNotification object: self];
}

// R583: the list of a pop-up button has no submenus (Logic's Snap menu: "Automation" showed its arrow, and nothing opened). A menu that has some is
// shown as any other menu, where the list would be: the chosen entry over the button, a pull-down's menu below it. Answers the entry of the menu; an
// entry of a submenu is done here. The tracking tells the menu's delegate that it closed, and posts the end notification.
extern id _NSMenuTrackingBegin(NSMenu *menu);
static void LBLendFont(NSMenu *menu, NSFont *font, NSMutableArray *lent) { // to the menu and its submenus that have none of their own
    if ([menu _explicitFont] != nil || [lent indexOfObjectIdenticalTo: menu] != NSNotFound)
        return;
    [menu setFont: font];
    [lent addObject: menu];
    for (NSMenuItem *item in [menu itemArray])
        if ([item hasSubmenu])
            LBLendFont([item submenu], font, lent);
}
static NSInteger LBTrackWithSubmenus(NSMenu *menu, NSInteger selected, BOOL pullsDown, NSFont *font, NSPoint origin, CGFloat width, NSEvent *event) {
    NSMenuItem *title = pullsDown ? [menu itemAtIndex: 0] : nil;
    BOOL titleHidden = [title isHidden];
    NSMutableArray *lent = [NSMutableArray array];

    [menu retain];
    if (title != nil)
        [title setHidden: YES];
    if (font != nil)
        LBLendFont(menu, font, lent);

    if (getenv("LB_TRACE_MENU") != NULL)
        for (NSMenuItem *item in [menu itemArray])
            for (NSMenuItem *below in [[item submenu] itemArray])
                fprintf(stderr, "LB_MENU below \"%s\": \"%s\" action=%s target=%s enabled=%d auto=%d delegate=%s\n", [[item title] UTF8String], [[below title] UTF8String],
                        [below action] ? sel_getName([below action]) : "-", object_getClassName([below target]), [below isEnabled], [[item submenu] autoenablesItems],
                        object_getClassName([[item submenu] delegate]));
    NSMenuWindow *window = [[NSMenuWindow alloc] initWithMenu: menu];
    NSMenuView *view = [window menuView];
    NSRect frame = [window frame];
    if (NSWidth(frame) < width) {
        frame.size.width = width;
        [view setFrameSize: NSMakeSize(width, NSHeight([view frame]))];
    }
    CGFloat below = NSHeight(frame); // from the menu's top to what lies at the button's lower edge
    if (pullsDown)
        below = 0;
    else if (selected >= 0 && selected < [menu numberOfItems]) {
        NSUInteger row = [[view itemArray] indexOfObjectIdenticalTo: [menu itemAtIndex: selected]];
        if (row != NSNotFound)
            below = NSMaxY([(NSSubmenuView *) view rectForItemAtIndex: row]);
    }
    frame.origin = NSMakePoint(origin.x, origin.y + below - NSHeight(frame));
    NSRect screen = NSZeroRect;
    for (NSScreen *each in [NSScreen screens])
        if (NSIsEmptyRect(screen) || NSPointInRect(origin, [each frame]))
            screen = [each visibleFrame];
    frame.origin.x = MAX(NSMinX(screen), MIN(NSMinX(frame), NSMaxX(screen) - NSWidth(frame)));
    frame.origin.y = MAX(NSMinY(screen), MIN(NSMinY(frame), NSMaxY(screen) - NSHeight(frame)));

    [window setReleasedWhenClosed: YES];
    [window setFrame: frame display: NO];
    [window orderFront: nil];
    NSEvent *start = [NSEvent mouseEventWithType: NSLeftMouseDown
                                        location: [window convertScreenToBase: [NSEvent mouseLocation]]
                                   modifierFlags: 0
                                       timestamp: [event timestamp]
                                    windowNumber: [window windowNumber]
                                         context: nil
                                     eventNumber: 0
                                      clickCount: 1
                                        pressure: 0];
    NSMenuItem *chosen = [[[view _trackForEvent: start session: _NSMenuTrackingBegin(menu)] retain] autorelease];
    [window close];

    for (NSMenu *each in lent)
        [each setFont: nil];
    if (title != nil)
        [title setHidden: titleHidden];
    NSInteger result = NSNotFound;
    if ([chosen menu] == menu)
        result = [menu indexOfItem: chosen];
    else if (chosen != nil)
        [[chosen menu] performActionForItemAtIndex: [[chosen menu] indexOfItem: chosen]];
    [menu release];
    return result;
}

- (void) dismissPopUp {
}

- (BOOL) trackMouse: (NSEvent *) event
              inRect: (NSRect) cellFrame
              ofView: (NSView *) controlView
        untilMouseUp: (BOOL) flag
{
    NSCellLBAppKitTrackingEntered = YES; // LogicBridge: see -[NSControl mouseDown:]
    // LogicBridge: announced before the menu is looked at, because a program may fill it now, or show a menu of its own over a button that
    // has none (the output of Logic's "Create New Track").
    // R583: by way of -attachPopUpWithFrame:inView:, as on macOS: a cell that serves many rows of a table fills its menu there (the ports and
    // modes in Logic's Control Surfaces Setup: their menus held a placeholder, and choosing it gave a port that does not exist).
    NSMenu *had = _menu; NSString *shown = [[self title] retain]; NSInteger chosen = _selectedIndex;
    [had retain];
    [self attachPopUpWithFrame: cellFrame inView: controlView];
    if (_menu != had && _menu != nil && !NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown) {
        // (the entry it stands for: the ticked one, or the one with the title it showed)
        NSInteger at = -1, count = [_menu numberOfItems];
        for (NSInteger i = 0; at < 0 && i < count; ++i) if ([[_menu itemAtIndex: i] state] == NSControlStateValueOn) at = i;
        for (NSInteger i = 0; at < 0 && i < count; ++i) if ([[[_menu itemAtIndex: i] title] isEqualToString: shown]) at = i;
        if (at < 0 && chosen >= 0 && chosen < count && had == nil) at = chosen;
        if (at >= 0) _selectedIndex = at;
    }
    [had release]; [shown release];
    if (_menu == nil)
        return NO;
    // R578: the menu's window is placed by the LOWER edge of the button: the chosen entry lies over the button's title, a pull-down's menu
    // hangs below it. In a flipped view (every pop-up button is one) the origin is the upper edge: menus opened a line too high, the entry
    // below the chosen one lay under the pointer, and a press that moved by a few points chose that one.
    NSRect place = NSIsEmptyRect(cellFrame) ? [controlView bounds] : cellFrame;
    NSPoint origin = NSMakePoint(NSMinX(place), [controlView isFlipped] ? NSMaxY(place) : NSMinY(place));

#if 0
   // Note: the min options don't mean much unless we don't have room for the menu, so either way we just pop
   // up over the button itself. However, maxX and maxY *do* have special meanings
   switch( NS_EXTRA(NSPopUpButtonCell, self)->_preferredEdge )
   {
      case NSMinXEdge:
      case NSMinYEdge:
	     break;
	  case NSMaxXEdge:
		 origin.x += [controlView bounds].size.width;
	     break;
	  case NSMaxYEdge: 
         // Remember, our Y axis is flipped in Cocoa. Also, not sure why we need the -4 offset here, 
		 // can't figure out where the offset comes from, but it works			
		 origin.y -= [controlView bounds].size.height - 4;
	     break;
   }
#endif
    origin = [controlView convertPoint: origin toView: nil];
    origin = [[controlView window] convertBaseToScreen: origin];

    // The delegate calls are optional, and go to the menu itself, not to the copy shown for a pull-down: the
    // update (-menuNeedsUpdate: once, then the validation of the items), the tracking notification and
    // -menuWillOpen:, in the order macOS makes them; after the tracking come -menuDidClose: and the end
    // notification. The list of items does not open submenus, so a submenu's delegate is not asked: macOS
    // updates and opens a submenu of a pop-up, which is not implemented here.
    // QUIRK: a pop-up (not pull-down) button's menu is updated before NSMenuDidBeginTrackingNotification is
    // posted, a pull-down's after it. Not documented. Evidence: black-box observation on macOS 26.7.3 (tier 2).
    // Test: appkit-popupbuttoncell-menu-delegate (test_quirk_pop_up_updates_before_begin_notification)
    BOOL pullsDown = NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

    if (pullsDown) {
        [center postNotificationName: NSMenuDidBeginTrackingNotification object: _menu];
        [_menu _updateWithoutSubmenus];
    } else {
        [_menu _updateWithoutSubmenus];
        [center postNotificationName: NSMenuDidBeginTrackingNotification object: _menu];
    }
    // LogicBridge: an item that a program added to the menu itself ([[popUp menu] addItem:]) has no action, and in a pop-up button it needs
    // none: choosing it selects it. The validation of an ordinary menu had greyed such items (Logic's audio devices could not be chosen).
    if ([_menu autoenablesItems])
        for (NSMenuItem *item in [_menu itemArray])
            if ([item action] == NULL && ![item hasSubmenu] && ![item isSeparatorItem] && ![item isEnabled])
                [item setEnabled: YES];
    if ([[_menu delegate] respondsToSelector: @selector(menuWillOpen:)])
        [[_menu delegate] menuWillOpen: _menu];
    BOOL nested = NO;
    for (NSInteger i = pullsDown ? 1 : 0; i < [_menu numberOfItems]; i++)
        if ([[_menu itemAtIndex: i] hasSubmenu] && ![[_menu itemAtIndex: i] isHidden])
            nested = YES;
    if (nested) {
        NSInteger chosen = LBTrackWithSubmenus(_menu, _selectedIndex, pullsDown, [self font], origin, NSWidth(cellFrame), event);

        if (chosen == NSNotFound)
            return NO;
        if ([controlView respondsToSelector: @selector(selectItemAtIndex:)])
            [(id) controlView selectItemAtIndex: chosen];
        _selectedIndex = chosen;
        SEL own = [[_menu itemAtIndex: chosen] action];
        if (![controlView isKindOfClass: [NSPopUpButton class]] && own != NULL && own != @selector(_popUpItemAction:))
            [_menu performActionForItemAtIndex: chosen];
        return YES;
    }
    NSMenu *menu = [[_menu retain] autorelease];
    if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown && [_menu numberOfItems]) {
        // Don't display the first item for pullDowns controls
        menu = [[_menu copy] autorelease];
        [menu removeItemAtIndex: 0];
    }

    NSPopUpWindow *window = [[NSPopUpWindow alloc]
            initWithFrame: NSMakeRect(origin.x, origin.y, cellFrame.size.width,
                                      cellFrame.size.height)];
    [window setPullsDown: NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown];
    [window setMenu: menu];
    if ([self font] != nil)
        [window setFont: [self font]];

    if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown)
        [window selectItemAtIndex: -1]; // No initial selection for pullsDown
    else
        [window selectItemAtIndex: _selectedIndex];

    NSInteger itemIndex = [window runTrackingWithEvent: event];
    // (R583: the cell was given another menu meanwhile: the entry of that name in it)
    if (!pullsDown && _menu != menu && itemIndex != NSNotFound) {
        itemIndex = [_menu indexOfItemWithTitle: [[menu itemAtIndex: itemIndex] title]];
        if (itemIndex < 0)
            itemIndex = NSNotFound;
    }
    if (itemIndex != NSNotFound) {
        if (NS_EXTRA(NSPopUpButtonCell, self)->_pullsDown) {
            // remember that thing we did with the first menu item?
            itemIndex++;
        }
        // We can be embedded in controls other than a PopUpButton - so don't
        // assume selectItemAtIndex: is available
        if ([controlView respondsToSelector: @selector(selectItemAtIndex:)]) {
            [(id) controlView selectItemAtIndex: itemIndex];
        }
        _selectedIndex = itemIndex;
    }
    [window close]; // release when closed=YES
    if ([[_menu delegate] respondsToSelector: @selector(menuDidClose:)])
        [[_menu delegate] menuDidClose: _menu];
    [center postNotificationName: NSMenuDidEndTrackingNotification object: _menu];
    // R583: an entry with an action of its own does it. (NSPopUpButton does that itself; in a table nobody did.)
    if (itemIndex != NSNotFound && ![controlView isKindOfClass: [NSPopUpButton class]] && itemIndex < [_menu numberOfItems]) {
        SEL action = [[_menu itemAtIndex: itemIndex] action];
        if (action != NULL && action != @selector(_popUpItemAction:))
            [_menu performActionForItemAtIndex: itemIndex];
    }

    return itemIndex != NSNotFound;
}

- (void) moveUp: sender {
    NSInteger index = [self indexOfSelectedItem];

    if (index > 0)
        [self selectItemAtIndex: index - 1];
}

- (void) moveDown: sender {
    NSInteger index = [self indexOfSelectedItem];

    if (index < [self numberOfItems] - 1)
        [self selectItemAtIndex: index + 1];
}

/* That's the action the menu items are connected to in nibs */
- (void) _popUpItemAction: (id) sender {
    NSUInteger itemIndex = [_menu indexOfItem: sender];
    if (itemIndex != NSNotFound) {
        [self selectItemAtIndex: itemIndex];
    }
    [NSApp sendAction: [self action] to: [self target] from: _controlView];
}

- (void) setControlView: (NSView *) view {
    [super setControlView: view];

    // Is this hacky? We need to a way to sync the title after _menu is fully initialized
    if (NS_EXTRA(NSPopUpButtonCell, self)->_syncTitleNeeded) {
        [self synchronizeTitleAndSelectedItem];
        NS_EXTRA(NSPopUpButtonCell, self)->_syncTitleNeeded = NO;

    }
}

- (id) delegate {
    return objc_loadWeak(&NS_EXTRA(NSPopUpButtonCell, self)->_delegate);
}

- (void) setDelegate: (id) delegate {
    objc_storeWeak(&NS_EXTRA(NSPopUpButtonCell, self)->_delegate, delegate);
}

@end
