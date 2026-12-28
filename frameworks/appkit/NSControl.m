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

#import <AppKit/NSGestureRecognizer.h>
#import "NSViewLayoutInternal.h"
#import <AppKit/NSApplication.h>
#import <AppKit/NSButton.h>
#import <AppKit/NSButtonCell.h>
#import <AppKit/NSCell.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSClipView.h>
#import <AppKit/NSControl.h>
#import <AppKit/NSMatrix.h>
#import <AppKit/NSBezierPath.h>
#import <AppKit/NSControlAuxiliary.h>
#import <AppKit/NSEvent.h>
#import <AppKit/NSFont.h>
#import <AppKit/NSRaise.h>
#import <AppKit/NSTextStorage.h>
#import <AppKit/NSTextView.h>
#import <AppKit/NSWindow.h>
#import <Foundation/NSKeyedArchiver.h>
//#import <AppKit/NSObject+BindingSupport.h>
#import <AppKit/NSKeyValueBinding.h>
#import "NSKeyValueBinding/NSObject+BindingSupport.h"
#import "NSKeyValueBinding/NSTargetBinder.h"
#import "NSKeyValueBinding/NSKVOBinder.h"
#import <AppKit/NSObjectController.h>
#import <AppKit/NSTextField.h>
#import <objc/runtime.h>
#include <dlfcn.h>

NSString *const NSControlTextDidBeginEditingNotification =
        @"NSControlTextDidBeginEditingNotification";
NSString *const NSControlTextDidChangeNotification =
        @"NSControlTextDidChangeNotification";
NSString *const NSControlTextDidEndEditingNotification =
        @"NSControlTextDidEndEditingNotification";

// Not declared in a public header.
APPKIT_EXPORT const NSNotificationName NSControlWillBeginContinuousTrackingNotification;
APPKIT_EXPORT const NSNotificationName NSControlDidEndContinuousTrackingNotification;
const NSNotificationName NSControlWillBeginContinuousTrackingNotification =
        @"NSControlWillBeginContinuousTrackingNotification";
const NSNotificationName NSControlDidEndContinuousTrackingNotification =
        @"NSControlDidEndContinuousTrackingNotification";

@interface NSCell (LBButtonActionMask)
- (NSInteger) _lbEffectiveSendActionMask;
@end

@interface NSButtonCell (LBButtonActionMask)
- (BOOL) _lbTrackButtonMouse: (NSEvent *) event inRect: (NSRect) frame
                       ofView: (NSView *) view mask: (NSInteger) mask
                  appliesMask: (BOOL) appliesMask;
@end

@implementation NSControl

// Controls resist growing taller than their content (observed on macOS 10.14.4 and 26.7.3).
- (NSLayoutPriority) _defaultContentHuggingPriorityForOrientation: (NSLayoutConstraintOrientation) orientation {
    return orientation == NSLayoutConstraintOrientationVertical ? NSLayoutPriorityDefaultHigh : NSLayoutPriorityDefaultLow;
}


// QUIRK: controls answer NO, whatever their opacity; NSTextField goes back
// to the view rule. Not documented. Evidence: black-box observation on
// macOS 27.0.1 arm64 (tier 2): NSButton and NSImageView answer NO, a label
// text field YES and an editable one NO, while a plain non-opaque NSView
// answers YES. Test: appkit_view_window_macos_defaults.m
// (mouseDownCanMoveWindow QUIRK).
- (BOOL) mouseDownCanMoveWindow {
    return NO;
}

NS_EXTRA_SYNTHESIZE_ASSIGN(NSControl, allowsExpansionToolTips, _allowsExpansionToolTips, BOOL, allowsExpansionToolTips, setAllowsExpansionToolTips:)
NS_EXTRA_SYNTHESIZE_ASSIGN(NSControl, allowsLogicalLayoutDirection, _allowsLogicalLayoutDirection, BOOL, allowsLogicalLayoutDirection, setAllowsLogicalLayoutDirection:)

static NSMutableDictionary *cellClassDictionary = nil;

// A cell-less control owns its enabled state independently of any attached cell.
// Store only the disabled marker, preserving the existing NSControl object ABI.
static char celllessDisabledKey;

static BOOL celllessControlEnabled(NSControl *control) {
    return objc_getAssociatedObject(control, &celllessDisabledKey) == nil;
}

static void setCelllessControlEnabled(NSControl *control, BOOL enabled) {
    // The control itself serves only as a non-owning presence marker.
    objc_setAssociatedObject(control, &celllessDisabledKey, enabled ? nil : control,
                             OBJC_ASSOCIATION_ASSIGN);
}

+ (void) initialize {
    if (cellClassDictionary == nil)
        cellClassDictionary = [[NSMutableDictionary alloc] init];
}

+ (Class) cellClass {
    // LogicBridge: a class without a registration of its own uses its nearest ancestor's.
    for (Class cls = self; cls != Nil; cls = class_getSuperclass(cls)) {
        Class registered = [cellClassDictionary objectForKey: NSStringFromClass(cls)];
        if (registered != Nil)
            return registered;
    }
    return Nil;
}

// LogicBridge: the cell class a new control of the given class gets. +setCellClass: on a class holds for that class
// and its subclasses until a subclass says otherwise, either with +setCellClass: or with its own +cellClass. The
// controls of this framework give their default with a +cellClass override, which must not hide a registration made
// further down (Logic's MASegmentedControl registers MASegmentedCell in +initialize and expects its subclasses and
// itself to get that cell although NSSegmentedControl overrides +cellClass).
static Class NSControlCellClassForClass(Class controlClass) {
    for (Class cls = controlClass; cls != Nil; cls = class_getSuperclass(cls)) {
        Class registered = [cellClassDictionary objectForKey: NSStringFromClass(cls)];
        if (registered != Nil)
            return registered;
        Method own = class_getClassMethod(cls, @selector(cellClass));
        Class superclass = class_getSuperclass(cls);
        Method inherited = superclass != Nil ? class_getClassMethod(superclass, @selector(cellClass)) : NULL;
        if (own != NULL && own != inherited && cls != [NSControl class])
            return [cls cellClass];
    }
    return Nil;
}

+ (void) setCellClass: (Class) aClass {
    if (aClass == Nil)
        [cellClassDictionary removeObjectForKey: NSStringFromClass(self)];
    else
        [cellClassDictionary setObject: aClass forKey: NSStringFromClass(self)];
}

- (NSControlSize) controlSize {
    return [_cell controlSize];
}

- (void) setControlSize: (NSControlSize) size {
    [_cell setControlSize: size];
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay: YES];
}

- (void) encodeWithCoder: (NSCoder *) coder {
    [super encodeWithCoder: coder];

    if (coder.allowsKeyedCoding) {
        [coder encodeObject: _cell forKey: @"NSCell"];
        if (_cell == nil)
            [coder encodeBool: celllessControlEnabled(self) forKey: @"NSEnabled"];
        else if (!celllessControlEnabled(self))
            // Preserve a dormant independent disabled state without modifying
            // the archived cell's own effective enabled value.
            [coder encodeBool: YES forKey: @"LogicBridge.NSControl.CelllessDisabled"];
        [coder encodeInteger: _aux.tag forKey: @"NSTag"];
        [coder encodeObject: _aux.target forKey: @"NSControlTarget"];
        if (_aux.action != NULL) {
            [coder encodeObject: NSStringFromSelector(_aux.action)
                         forKey: @"NSControlAction"];
        }
    } else {
        [NSException raise: NSInvalidArchiveOperationException
                    format: @"TODO: support unkeyed encoding in NSControl"];
    }
}

// A hook so that a subclass can limit what it changes in the decoder to the
// decoding of its own cell (see NSSecureTextField).
- (id) _decodeCellWithKeyedCoder: (NSCoder *) coder {
    return [coder decodeObjectForKey: @"NSCell"];
}

- initWithCoder: (NSCoder *) coder {
    [super initWithCoder: coder];

    _aux = [[NSControlAuxiliary alloc] init];

    if ([coder allowsKeyedCoding]) {
        NSKeyedUnarchiver *keyed = (NSKeyedUnarchiver *) coder;
        [self setCell: [self _decodeCellWithKeyedCoder: keyed]];
        if (_cell == nil && [keyed containsValueForKey: @"NSEnabled"])
            setCelllessControlEnabled(self, [keyed decodeBoolForKey: @"NSEnabled"]);
        else if (_cell != nil && [keyed containsValueForKey: @"LogicBridge.NSControl.CelllessDisabled"])
            setCelllessControlEnabled(self, ![keyed decodeBoolForKey: @"LogicBridge.NSControl.CelllessDisabled"]);

        [_aux setTag: [keyed decodeIntegerForKey: @"NSTag"]];

        SEL sel = NSSelectorFromString(
                [keyed decodeObjectForKey: @"NSControlAction"]);
        if (sel)
            [_aux setAction: sel];
        [_aux setTarget: [keyed decodeObjectForKey: @"NSControlTarget"]];
    } else {
        NSInteger version = [coder versionForClassName: @"NSControl"];

        // Layouts 17 and later start with a flag byte whose lowest bit is the
        // control's own enabled state; it is what a control without a cell
        // (a scroller, a colour well) reports, a control with a cell reports
        // the cell's state and ignores it. The other flag bytes (and the flag
        // short of the oldest layout) are read but not interpreted: setting
        // them one at a time changes nothing that the control reports through
        // public accessors on macOS, so what they stand for is unknown.
        if (version <= 16) {
            int tag;
            id cell;
            unsigned short flags;

            [coder decodeValuesOfObjCTypes: "i@s", &tag, &cell, &flags];
            [_aux setTag: tag];
            NS_EXTRA(NSView, self)->_tag = tag;
            [self setCell: cell];
            [cell release];
        } else if (version <= 40) {
            int tag = 0;
            uint8_t flags1 = 0, flags2 = 0, flags3 = 0;

            [coder decodeValuesOfObjCTypes: "i", &tag];
            [coder decodeValuesOfObjCTypes: "c", &flags1];
            [coder decodeValuesOfObjCTypes: "c", &flags2];
            [coder decodeValuesOfObjCTypes: "c", &flags3];

            [_aux setTag: tag];
            NS_EXTRA(NSView, self)->_tag = tag;
            [self setCell: [coder decodeObject]];
            if (_cell == nil)
                [self setEnabled: (flags1 & 1) != 0];
        } else {
            int tag = 0;
            uint8_t flags1 = 0, flags2 = 0;
            id cell = nil;

            [coder decodeValuesOfObjCTypes: "icc@", &tag, &flags1, &flags2,
                                            &cell];

            [_aux setTag: tag];
            NS_EXTRA(NSView, self)->_tag = tag;
            [self setCell: cell];
            [cell release];
            if (_cell == nil)
                [self setEnabled: (flags1 & 1) != 0];
        }
    }

    return self;
}

- initWithFrame: (NSRect) frame {
    [super initWithFrame: frame];
    // FIX, verify in subclasses
    _aux = [[NSControlAuxiliary alloc] init];
    Class cellClass = NSControlCellClassForClass([self class]);
    if (cellClass != nil) {
        NSCell *cell = [[[cellClass alloc] init] autorelease];
        [self setCell: cell];
    }
    return self;
}

- (void) viewWillMoveToWindow: (NSWindow *) newWindow {
    NSWindow *oldWindow = [self window];
    if (oldWindow != nil && newWindow != oldWindow) {
        if (NS_EXTRA(NSControl, self)->_currentEditor != nil)
            [self abortEditing];
        if ([oldWindow firstResponder] == self)
            [oldWindow makeFirstResponder: nil];
    }
    [super viewWillMoveToWindow: newWindow];
}

- (void) dealloc {
    // Don't do anything with the cell until we've cleared the bindings!
    [self _unbindAllBindings];
    [_aux release];
    [_cell release];
    if (NS_EXTRA_ALLOCATED(NSControl, self))
        [NS_EXTRA(NSControl, self)->_bezelColorOfSelectedSegment release];
    NS_EXTRA_FREE(NSControl, self);
    [super dealloc];
}

- cell {
    return _cell;
}

- (BOOL) _shouldDelegateTargetActionForSelector: (SEL) selector {
    if (_cell == nil) {
        return NO;
    }
    IMP baseImp = class_getMethodImplementation([NSCell class], selector);
    IMP cellImp = class_getMethodImplementation([_cell class], selector);

    return baseImp == nil || cellImp != baseImp;
}

- target {
    if ([self _shouldDelegateTargetActionForSelector: _cmd]) {
        return [_cell target];
    } else {
        return [_aux target];
    }
}

- (SEL) action {
    if ([self _shouldDelegateTargetActionForSelector: _cmd]) {
        return [_cell action];
    } else {
        return [_aux action];
    }
}

- (NSInteger) tag {
    return NS_EXTRA(NSView, self)->_tag;
}

- (NSFont *) font {
    return [_cell font];
}

- (NSImage *) image {
    return [[self cell] image];
}

- (NSTextAlignment) alignment {
    return [_cell alignment];
}

- (BOOL) isEnabled {
    return _cell != nil ? [_cell isEnabled] : celllessControlEnabled(self);
}

- (BOOL) isHighlighted {
    return [_cell isHighlighted];
}

- (BOOL) isEditable {
    return [_cell isEditable];
}

- (BOOL) isSelectable {
    return [_cell isSelectable];
}

- (BOOL) isScrollable {
    return [_cell isScrollable];
}

- (BOOL) isBordered {
    return [_cell isBordered];
}

- (BOOL) isBezeled {
    return [_cell isBezeled];
}

- (BOOL) isContinuous {
    return [_cell isContinuous];
}

- (BOOL) needsPanelToBecomeKey {
    // The Apple way
    return [_cell isSelectable];
}

- (BOOL) refusesFirstResponder {
    return [_cell refusesFirstResponder];
}

- (id) formatter {
    return [_cell formatter];
}

- (NSLineBreakMode) lineBreakMode {
    return [_cell lineBreakMode];
}

- (BOOL) usesSingleLineMode {
    return [_cell usesSingleLineMode];
}

- objectValue {
    return [[self selectedCell] objectValue];
}

- (NSString *) stringValue {
    return [[self selectedCell] stringValue];
}

- (NSAttributedString *) attributedStringValue {
    return [[self selectedCell] attributedStringValue];
}

- (int) intValue {
    return [[self selectedCell] intValue];
}

- (float) floatValue {
    return [[self selectedCell] floatValue];
}

- (double) doubleValue {
    return [[self selectedCell] doubleValue];
}

- (NSInteger) integerValue {
    return [[self selectedCell] integerValue];
}

- selectedCell {
    return _cell;
}

- (NSInteger) selectedTag {
    return [[self selectedCell] tag];
}

- (void) setCell: (NSCell *) cell {
    cell = [cell retain];
    [_cell release];
    _cell = cell;
    // The cell belongs to this control from now on, also before the first drawing.
    [_cell setControlView: self];
}

- (void) setTarget: target {
    if ([self _shouldDelegateTargetActionForSelector: _cmd]) {
        [_cell setTarget: target];
    } else {
        [_aux setTarget: target];
    }
}

- (void) setAction: (SEL) action {
    if ([self _shouldDelegateTargetActionForSelector: _cmd]) {
        [_cell setAction: action];
    } else {
        [_aux setAction: action];
    }
}

- (void) setTag: (NSInteger) tag {
    NS_EXTRA(NSView, self)->_tag = tag;
}

- (void) setFont: (NSFont *) font {
    NSFont *before = [[_cell font] retain];

    [_cell setFont: font];
    if (!(before == font || [before isEqual: font]))
        [self invalidateIntrinsicContentSize];
    [before release];
    [self setNeedsDisplay: YES];
}

- (void) setImage: (NSImage *) image {
    [[self cell] setImage: image];
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay: YES];
}

- (void) setAlignment: (NSTextAlignment) alignment {
    [_cell setAlignment: alignment];
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay: YES];
}

- (void) setFloatingPointFormat: (BOOL) fpp
                           left: (NSUInteger) left
                          right: (NSUInteger) right
{
    [_cell setFloatingPointFormat: fpp left: left right: right];
}

- (void) setEnabled: (BOOL) flag {
    if (_cell != nil)
        [_cell setEnabled: flag];
    else
        setCelllessControlEnabled(self, flag);
    [self setNeedsDisplay: YES];
}

- (void) setHighlighted: (BOOL) flag {
    [_cell setHighlighted: flag];
    [self setNeedsDisplay: YES];
}

- (void) setEditable: (BOOL) flag {
    [_cell setEditable: flag];
}

- (void) setSelectable: (BOOL) flag {
    [_cell setSelectable: flag];
}

- (void) setScrollable: (BOOL) flag {
    [_cell setScrollable: flag];
}

- (void) setBordered: (BOOL) flag {
    [_cell setBordered: flag];
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay: YES];
}

- (void) setBezeled: (BOOL) flag {
    [_cell setBezeled: flag];
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay: YES];
}

- (void) setContinuous: (BOOL) flag {
    [_cell setContinuous: flag];
}

- (void) setRefusesFirstResponder: (BOOL) flag {
    [_cell setRefusesFirstResponder: flag];
}

- (void) setFormatter: (NSFormatter *) formatter {
    [_cell setFormatter: formatter];
    [self setNeedsDisplay: YES];
}

- (void) setLineBreakMode: (NSLineBreakMode) lineBreakMode {
    [_cell setLineBreakMode: lineBreakMode];
}

- (void) setUsesSingleLineMode: (BOOL) flag {
    [_cell setUsesSingleLineMode: flag];
}

// Whether the value a control shows is part of its intrinsic size, as the text of a label is. A control that is the same
// size whatever its value (a slider) says no, so that moving it does not have the layout of its window solved again.
- (BOOL) _intrinsicContentSizeDependsOnValue {
    return YES;
}

- (void) invalidateIntrinsicContentSizeForCell: (NSCell *) cell {
    if (cell != nil && (cell == _cell || cell == [self selectedCell]))
        [self invalidateIntrinsicContentSize];
}

// The value a control shows is part of its intrinsic size; setting the value it already has changes nothing.
- (void) _intrinsicContentSizeMayHaveChangedFromValue: (id) before {
    id after = [[self selectedCell] objectValue];

    if ([self _intrinsicContentSizeDependsOnValue] && !(before == after || [before isEqual: after]))
        [self invalidateIntrinsicContentSize];
    [before release];
}

- (void) setObjectValue: (id<NSCopying>) object {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [(NSCell *) [self selectedCell] setObjectValue: object];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) setStringValue: (NSString *) value {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] setStringValue: value];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) setIntValue: (int) value {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] setIntValue: value];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) setFloatValue: (float) value {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] setFloatValue: value];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) setDoubleValue: (double) value {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] setDoubleValue: value];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) setIntegerValue: (NSInteger) value {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] setIntegerValue: value];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) setAttributedStringValue: (NSAttributedString *) value {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] setAttributedStringValue: value];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) takeObjectValueFrom: sender {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] takeObjectValueFrom: sender];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) takeStringValueFrom: sender {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] takeStringValueFrom: sender];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) takeIntValueFrom: sender {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] takeIntValueFrom: sender];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) takeFloatValueFrom: sender {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] takeFloatValueFrom: sender];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) takeDoubleValueFrom: sender {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] takeDoubleValueFrom: sender];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) takeIntegerValueFrom: sender {
    [self abortEditing];
    id before = [[[self selectedCell] objectValue] retain];
    [[self selectedCell] takeIntegerValueFrom: sender];
    [self _intrinsicContentSizeMayHaveChangedFromValue: before];
    [self setNeedsDisplay: YES];
}

- (void) selectCell: (NSCell *) cell {
    if (_cell == cell) {
        [_cell setState: YES];
        [self setNeedsDisplay: YES];
    }
}

- (void) drawCell: (NSCell *) cell {
    if (_cell == cell) {
        [_cell setControlView: self];
        [_cell drawWithFrame: _bounds inView: self];
    }
}

- (void) drawCellInside: (NSCell *) cell {
    if (_cell == cell)
        [_cell drawInteriorWithFrame: _bounds inView: self];
}

- (void) updateCell: (NSCell *) cell {
    if (_cell == cell) {
        [self setNeedsDisplay: YES];
    }
}

- (void) updateCellInside: (NSCell *) cell {
    if (_cell == cell)
        [self setNeedsDisplay: YES];
}

// Hmm, shouldn't this just noop?
- (void) performClick: sender {
    //   NSUnimplementedMethod();
}

// The target and argument bindings name a message of their own, sent with
// the control's action; they do not change the control's target and action.
+ (Class) _binderClassForBinding: (id) binding {
    if (_NSIsTargetOrArgumentBinding(binding))
        return [_NSTargetBinder class];
    return [super _binderClassForBinding: binding];
}

// A control whose value is bound writes it to what it is bound to when it sends its action. The controls of AppKit tell of every change of
// their value; one that keeps the value to itself (the number fields of Logic's plug-ins: the Auto Sampler's Range, Sample Every, Sustain) is
// asked here. What it is bound to has the value already in all other cases, and then nothing is written.
static void LBWriteBoundValue(NSControl *self) {
    if ([self isKindOfClass: [NSTextField class]] || [self isKindOfClass: [NSMatrix class]])
        return; // (these end an editing, or have cells)
    _NSBinder *binder = [self _binderForBinding: @"value"];
    if (![binder isKindOfClass: [_NSKVOBinder class]] || ![[binder binding] isEqual: @"value"])
        return;
    id shown = nil, held = nil;
    @try {
        shown = [self valueForKeyPath: [binder bindingPath]];
        held = [[binder destination] valueForKeyPath: [binder keyPath]];
    } @catch (id ex) {
        return;
    }
    if (shown == nil || held == NSMultipleValuesMarker || held == NSNoSelectionMarker || held == NSNotApplicableMarker)
        return;
    if (shown == held || [shown isEqual: held] || (held != nil && [shown isEqual: [binder transformedObject: held]]))
        return;
    if (![binder allowsReverseTransformation])
        return;
    // (as -[_NSBinder observeValueForKeyPath:ofObject:change:context:])
    [[binder retain] autorelease];
    [binder stopObservingChanges];
    @try {
        [[binder destination] setValue: [binder reverseTransformedObject: shown] forKeyPath: [binder keyPath]];
    } @finally {
        [binder startObservingChanges];
    }
}

- (BOOL) sendAction: (SEL) action to: target {
    LBWriteBoundValue(self);
    BOOL sentBound = _NSSendTargetBindingAction(self);
    return [NSApp sendAction: action to: target from: self] || sentBound;
}

- (NSInteger) sendActionOn: (NSInteger) mask {
    return [_cell sendActionOn: mask];
}

// A control whose single cell draws its own bezel or glyph has the ring drawn along it (see NSCell).
- (NSBezierPath *) _focusRingShape {
    if ([self isKindOfClass: [NSMatrix class]])
        return nil;

    NSCell *cell = [self selectedCell];

    if (![cell _hasKeyboardFocusInView: self])
        return nil;
    return [cell _focusRingPathWithFrame: [self bounds] inView: self];
}

- (NSText *) currentEditor {
    return NS_EXTRA(NSControl, self)->_currentEditor;
}

- (void) validateEditing {
    if (NS_EXTRA(NSControl, self)->_currentEditor) {
        NSString *string = [NS_EXTRA(NSControl, self)->_currentEditor string];
        BOOL acceptsString = YES;
        NSFormatter *formatter = [self formatter];
        if (formatter) {
            acceptsString = NO;

            id objectValue = nil;
            NSString *error = nil;
            if ([formatter getObjectValue: &objectValue
                                forString: string
                         errorDescription: &error] == YES) {
                [[self selectedCell] setObjectValue: objectValue];
            }
        }
        if (acceptsString) {
            if ([NS_EXTRA(NSControl, self)->_currentEditor isRichText]) {
                if ([NS_EXTRA(NSControl, self)->_currentEditor isKindOfClass: [NSTextView class]]) {
                    NSTextView *textview = (NSTextView *) NS_EXTRA(NSControl, self)->_currentEditor;
                    NSAttributedString *text = [textview textStorage];
                    NSAttributedString *string = [[[NSAttributedString alloc]
                            initWithAttributedString: text] autorelease];
                    [[self selectedCell] setAttributedStringValue: string];
                } else {
                    [[self selectedCell] setStringValue: string];
                }
            } else {
                [[self selectedCell] setStringValue: string];
            }
        }
    }
}

- (BOOL) abortEditing {
    if (NS_EXTRA(NSControl, self)->_currentEditor != nil) {
        // this may be invalid after endEditingFor: if we dont retain it
        NSView *superview = [[[NS_EXTRA(NSControl, self)->_currentEditor superview] retain] autorelease];

        // we don't want delegate messages when aborting
        [NS_EXTRA(NSControl, self)->_currentEditor setDelegate: nil];

        [[self window] endEditingFor: self];

        if ([superview isKindOfClass: [NSClipView class]])
            [superview removeFromSuperview];

        [NS_EXTRA(NSControl, self)->_currentEditor release];
        NS_EXTRA(NSControl, self)->_currentEditor = nil;
    }
    return NO;
}

- (void) calcSize {
    // do nothing
}

// The cell's size is that of the frame; the intrinsic size is that of the alignment rectangle.
- (NSSize) intrinsicContentSize {
    NSSize size = [[self cell] cellSize];
    NSEdgeInsets insets = [self alignmentRectInsets];

    size.width = MAX(size.width - insets.left - insets.right, 0);
    size.height = MAX(size.height - insets.top - insets.bottom, 0);
    return size;
}

// Text is centered vertically in the alignment rectangle, whose height is the
// control's intrinsic height when it has one (it is the height of one line of
// the font otherwise): the first baseline is below the top by the space above
// the line and the ascent, the last above the bottom by the space below it and
// the descent. A control without a font has no baselines.
- (CGFloat) _textBaselineSpaceAbove: (BOOL) above {
    NSFont *font = [self font];

    if (font == nil)
        return -1;

    // The line is as high as the text drawn in it: ascent and descent rounded up together. Rounded up one by one (13 + 4 for the
    // 13 point system font, whose text is 16 high) the baseline of a button was given a point above its title's (LogicBridge R562).
    CGFloat ascent = ceil([font ascender]);
    CGFloat descent = MAX(ceil([font ascender] - [font descender]) - ascent, 0);
    CGFloat height = [self intrinsicContentSize].height;

    // The two offsets always add up to the control's height: when the
    // intrinsic height is less than the rounded-up ascent plus descent, the
    // descent gives way.
    if (height > 0 && height < ascent + descent)
        descent = MAX(height - ascent, 0);

    CGFloat spare = height > ascent + descent ? height - ascent - descent : 0;
    CGFloat spaceAbove = floor(spare / 2 + ([self isKindOfClass: [NSButton class]] ? 0.5 : 0)); // (-[NSButtonCell drawTitle:withFrame:inView:] rounds the half point so)

    return above ? spaceAbove + ascent : spare - spaceAbove + descent;
}

- (CGFloat) firstBaselineOffsetFromTop {
    CGFloat offset = [self _textBaselineSpaceAbove: YES];

    return offset >= 0 ? offset : [super firstBaselineOffsetFromTop];
}

- (CGFloat) lastBaselineOffsetFromBottom {
    CGFloat offset = [self _textBaselineSpaceAbove: NO];

    return offset >= 0 ? offset : [super lastBaselineOffsetFromBottom];
}

- (void) sizeToFit {
    NSSize cellSize = [[self cell] cellSize];

    [self setFrameSize: cellSize];
}

// The size the cell needs within the given one; a wrapping text cell wraps at
// its width. A control without a cell keeps the size it has.
- (NSSize) sizeThatFits: (NSSize) size {
    NSCell *cell = [self cell];

    if (cell == nil)
        return [self frame].size;
    return [cell cellSizeForBounds: NSMakeRect(0, 0, size.width, size.height)];
}

- (void) setNeedsDisplay {
    [self setNeedsDisplay: YES];
}

// LogicBridge (R565): a control that is not enabled does not take the keyboard, as documented for its cell. (The first check box of Logic's Stem Splitter,
// which is only a picture of its state, had the focus ring when the window opened.)
- (BOOL) acceptsFirstResponder {
    return (_cell == nil || [_cell isEnabled]) && ![self refusesFirstResponder];
}

// LogicBridge: a value the formatter rejects holds the focus only while the editor of the control has it. When the control
// itself is the first responder it hands the focus over to that editor (or nothing is being edited): refusing there left
// a field whose value cannot be parsed ("-∞ dB") on screen without ever taking a key.
- (BOOL) resignFirstResponder {
    if (NS_EXTRA(NSControl, self)->_currentEditor &&
        [[self window] firstResponder] != (NSResponder *) self) {
        return [[self selectedCell] hasValidObjectValue];
    }
    return YES;
}

- (void) lockFocus {
    [self calcSize];
    [super lockFocus];
}

- (void) textDidBeginEditing: (NSNotification *) note {
    if ([note object] != NS_EXTRA(NSControl, self)->_currentEditor)
        return;

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSControlTextDidBeginEditingNotification
                          object: self
                        userInfo: [NSDictionary
                                          dictionaryWithObject: [note object]
                                                        forKey: @"NSFieldEdito"
                                                                @"r"]];

    // If this control's value is bound to an object that conforms to
    // NSEditorRegistration, register as an editor.
    NSDictionary *bindingInfo = nil; // [self infoForBinding:@"value"];
    if (bindingInfo) {
        id observedObject = [bindingInfo objectForKey: NSObservedObjectKey];
        if ([observedObject
                    respondsToSelector: @selector(objectDidBeginEditing:)])
            [observedObject objectDidBeginEditing: self];
    }
}

- (void) textDidChange: (NSNotification *) note {
    if ([note object] != NS_EXTRA(NSControl, self)->_currentEditor)
        return;

    // FIX, Add formatter logic here
    [[self selectedCell] setStringValue: [[note object] string]];

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSControlTextDidChangeNotification
                          object: self
                        userInfo: [NSDictionary
                                          dictionaryWithObject: [note object]
                                                        forKey: @"NSFieldEdito"
                                                                @"r"]];
}

- (void) textDidEndEditing: (NSNotification *) note {
    // It is possible for an NSControl subclass to be the delegate of another
    // text view
    if ([note object] != NS_EXTRA(NSControl, self)->_currentEditor)
        return;

    [self validateEditing];
    [self abortEditing];

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSControlTextDidEndEditingNotification
                          object: self
                        userInfo: [NSDictionary
                                          dictionaryWithObject: [note object]
                                                        forKey: @"NSFieldEdito"
                                                                @"r"]];

    // If this control's value is bound to an object that conforms to
    // NSEditorRegistration, unregister as an editor.
    NSDictionary *bindingInfo = nil; // [self infoForBinding:@"value"];
    if (bindingInfo) {
        id observedObject = [bindingInfo objectForKey: NSObservedObjectKey];
        if ([observedObject
                    respondsToSelector: @selector(objectDidEndEditing:)])
            [observedObject objectDidEndEditing: self];
    }

    [self setNeedsDisplay: YES];
}

- (void) drawRect: (NSRect) rect {
    [_cell setControlView: self];
    [_cell drawWithFrame: _bounds inView: self];
}

// LogicBridge: in AppKit the cell's -trackMouse:inRect:ofView:untilMouseUp: does everything a
// click means (next state, sending the action); -[NSControl mouseDown:] only starts it. AppKit's
// own cells here leave that to the control below. A cell class whose tracking comes from another
// image (MAToolKit's sliders and knobs, for example) does it itself, as on macOS, so the control
// must not change its state or send its action a second time. Such a class that tracks through
// AppKit's own code (by calling super) still gets what the control does for AppKit's cells.
extern BOOL NSCellLBAppKitTrackingEntered;

static BOOL usesStockButtonActionMask(NSControl *control, NSCell *cell, BOOL untilMouseUp) {
    if (!untilMouseUp || ![control isKindOfClass: [NSButton class]] ||
        ![cell isKindOfClass: [NSButtonCell class]] || [cell isContinuous] ||
        [control cell] != cell || [control selectedCell] != cell)
        return NO;
    SEL track = @selector(trackMouse:inRect:ofView:untilMouseUp:);
    IMP stock = class_getMethodImplementation([NSButtonCell class], track);
    if (class_getMethodImplementation([cell class], track) != stock)
        return NO;
    // A replacement IMP on the base class must still belong to AppKit.
    Dl_info stockInfo, helperInfo;
    IMP helper = class_getMethodImplementation([NSButtonCell class],
        @selector(_lbTrackButtonMouse:inRect:ofView:mask:appliesMask:));
    return dladdr((void *) stock, &stockInfo) && dladdr((void *) helper, &helperInfo) &&
           stockInfo.dli_fbase == helperInfo.dli_fbase;
}

static BOOL cellTracksOnItsOwn(NSCell *cell) {
    static IMP appKitTrack;
    static void *appKitBase;
    SEL sel = @selector(trackMouse:inRect:ofView:untilMouseUp:);
    if (appKitTrack == NULL) {
        Dl_info info;
        appKitTrack = class_getMethodImplementation([NSCell class], sel);
        if (dladdr((void *) appKitTrack, &info) != 0)
            appKitBase = info.dli_fbase;
    }
    IMP imp = class_getMethodImplementation([cell class], sel);
    if (imp == appKitTrack || appKitBase == NULL)
        return NO;
    Dl_info info;
    return dladdr((void *) imp, &info) != 0 && info.dli_fbase != appKitBase;
}

// LogicBridge (R565): a slider whose own gesture recognizer has begun with this press is followed by that recognizer. Following it here as well did the first
// step of a click twice (Logic's zoom sliders), and the loop below swallowed the release, so that the recognizer never ended.
static BOOL pressBelongsToGesture(NSControl *self) {
    if (![self isKindOfClass: objc_getClass("NSSlider")]) return NO;
    for (NSGestureRecognizer *each in [self gestureRecognizers]) {
        NSGestureRecognizerState state = [each state];
        if ([each isEnabled] && (state == NSGestureRecognizerStateBegan || state == NSGestureRecognizerStateChanged)) return YES;
    }
    return NO;
}

- (void) mouseDown: (NSEvent *) event {
    if (pressBelongsToGesture(self)) return;
    [[self retain] autorelease];
    BOOL sendAction = NO;
    BOOL untilMouseUp = [[_cell class] prefersTrackingUntilMouseUp];

    // A cell-less subclass handles tracking itself; there is no cell to track.
    if (_cell == nil || ![self isEnabled])
        return;

    [self lockFocus];

    do {
        NSPoint point = [self convertPoint: [event locationInWindow]
                                  fromView: nil];

        if (NSMouseInRect(point, [self bounds], [self isFlipped])) {
            if (usesStockButtonActionMask(self, _cell, untilMouseUp)) {
                NSButtonCell *pressedCell = [[(NSButtonCell *) _cell retain] autorelease];
                NSInteger mask = [pressedCell _lbEffectiveSendActionMask];
                [pressedCell highlight: YES withFrame: [self bounds] inView: self];
                [self setNeedsDisplay: YES];
                BOOL tracked = [pressedCell _lbTrackButtonMouse: event inRect: [self bounds]
                    ofView: self mask: mask appliesMask: YES];
                if (tracked && _cell == pressedCell && [self cell] == pressedCell)
                    [pressedCell setNextState];
                [pressedCell highlight: NO withFrame: [self bounds] inView: self];
                [self setNeedsDisplay: YES];
                [self unlockFocus];
                if (tracked && (mask & NSLeftMouseUpMask) &&
                    _cell == pressedCell && [self cell] == pressedCell) {
                    [self sendAction: [self action] to: [self target]];
                    [self lockFocus];
                    [pressedCell highlight: NO withFrame: [self bounds] inView: self];
                    [self unlockFocus];
                    [self setNeedsDisplay: YES];
                }
                return;
            }

            [_cell highlight: YES withFrame: [self bounds] inView: self];
            [self setNeedsDisplay: YES];

            NSCellLBAppKitTrackingEntered = NO;
            if ([_cell trackMouse: event
                              inRect: [self bounds]
                              ofView: self
                        untilMouseUp: untilMouseUp]) {
                if (!NSCellLBAppKitTrackingEntered && cellTracksOnItsOwn(_cell)) {
                    [self setNeedsDisplay: YES];
                    break;
                }
                if ([_cell isKindOfClass: [NSButtonCell class]])
                    [_cell setNextState];
                else
                    [_cell setState: ![_cell state]];
                [self setNeedsDisplay: YES];
                sendAction = YES;
                break;
            }

            [_cell highlight: NO withFrame: [self bounds] inView: self];
            [self setNeedsDisplay: YES];
            if (untilMouseUp)
                break;
        }

        [[self window] flushWindow];
        event = [[self window] nextEventMatchingMask: NSLeftMouseUpMask |
                                                      NSLeftMouseDraggedMask];
    } while (event != nil && [event type] != NSLeftMouseUp);

    [self unlockFocus];

    if (sendAction) {
        [self sendAction: [self action] to: [self target]];
        [self lockFocus];
        [_cell highlight: NO withFrame: [self bounds] inView: self];
        [self unlockFocus];
        [self setNeedsDisplay: YES];
    }
}

- (BOOL) _setsMaxLayoutWidthAtFirstLayout {
    return NS_EXTRA(NSControl, self)->_setsMaxLayoutWidthAtFirstLayout;
}

- (void) _setSetsMaxLayoutWidthAtFirstLayout: (BOOL) setsMaxLayoutWidthAtFirstLayout {
    NS_EXTRA(NSControl, self)->_setsMaxLayoutWidthAtFirstLayout = setsMaxLayoutWidthAtFirstLayout;
}

// NSEditor methods

- (BOOL) commitEditing {
    [self validateEditing];
    return YES;
}

- (void) discardEditing {
    [self abortEditing];
}

@end
