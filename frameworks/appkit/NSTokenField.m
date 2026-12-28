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

#import <AppKit/NSTokenField.h>
#import <AppKit/NSTokenFieldCell.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSBezierPath.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSCursor.h>
#import <AppKit/NSEvent.h>
#import <AppKit/NSFont.h>
#import <AppKit/NSStringDrawing.h>
#import <AppKit/NSAttributedString.h>
#import <AppKit/NSWindow.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSNotification.h>
#import <Foundation/NSValue.h>
#import <objc/runtime.h>

// LogicBridge (R561): tokens. The field showed the names of its objects as one text ("$Track Name,$Custom" in Logic's export dialog). It now shows each object as
// a token with the name its delegate gives it. A token is chosen by a click and removed by Delete; it is dragged to another place or into another
// field of the window; what is typed between them becomes a token at the tokenizing character, at Return and when the field is left.
static char sStateKey; // what is being typed, where, and which token is chosen
static NSMutableDictionary *LBState(id field) {
    NSMutableDictionary *state = objc_getAssociatedObject(field, &sStateKey);
    if (state == nil) {
        state = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(field, &sStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}
static const CGFloat LBTokenGap = 3, LBTokenInset = 6, LBTokenLine = 19;

@interface NSObject (LBTokenDelegate)
- (NSTokenStyle) tokenField: (NSTokenField *) field styleForRepresentedObject: (id) token;
- (NSString *) tokenField: (NSTokenField *) field displayStringForRepresentedObject: (id) token;
- (id) tokenField: (NSTokenField *) field representedObjectForEditingString: (NSString *) text;
- (NSArray *) tokenField: (NSTokenField *) field shouldAddObjects: (NSArray *) tokens atIndex: (NSUInteger) index;
@end

@interface NSTokenField (LBTokens)
- (BOOL) _lbDrawTokensInRect: (NSRect) frame;
@end

@implementation NSTokenField

+ (Class) cellClass {
    return [NSTokenFieldCell class];
}

+ (NSTimeInterval) defaultCompletionDelay {
    return 0;
}

+ (NSCharacterSet *) defaultTokenizingCharacterSet {
    return [NSCharacterSet characterSetWithCharactersInString: @","];
}

- (NSTokenFieldCell *) _tokenFieldCell {
    return [self cell];
}

- (NSTokenStyle) tokenStyle {
    return [[self _tokenFieldCell] tokenStyle];
}

- (NSCharacterSet *) tokenizingCharacterSet {
    return [[self _tokenFieldCell] tokenizingCharacterSet];
}

- (NSTimeInterval) completionDelay {
    return [[self _tokenFieldCell] completionDelay];
}

- (void) setTokenStyle: (NSTokenStyle) style {
    [[self _tokenFieldCell] setTokenStyle: style];
}

- (void) setTokenizingCharacterSet: (NSCharacterSet *) set {
    [[self _tokenFieldCell] setTokenizingCharacterSet: set];
}

- (void) setCompletionDelay: (NSTimeInterval) delay {
    [[self _tokenFieldCell] setCompletionDelay: delay];
}

- (NSArray *) _lbTokens {
    id value = [[self cell] objectValue];
    return [value isKindOfClass: [NSArray class]] ? value : nil;
}

- (NSString *) _lbNameOf: (id) token {
    id delegate = [self delegate];
    NSString *name = nil;
    if ([delegate respondsToSelector: @selector(tokenField:displayStringForRepresentedObject:)])
        name = [delegate tokenField: self displayStringForRepresentedObject: token];
    if (name == nil)
        name = [token isKindOfClass: [NSString class]] ? token : [token description];
    return name;
}

- (BOOL) _lbIsPlain: (id) token {
    id delegate = [self delegate];
    NSTokenStyle style = [self tokenStyle];
    if ([delegate respondsToSelector: @selector(tokenField:styleForRepresentedObject:)]) {
        NSTokenStyle own = [delegate tokenField: self styleForRepresentedObject: token];
        if (own != NSTokenStyleDefault)
            style = own;
    }
    return style == NSTokenStyleNone;
}

- (NSDictionary *) _lbTokenAttributes: (NSColor *) color {
    return [NSDictionary dictionaryWithObjectsAndKeys: [self font] ?: [NSFont systemFontOfSize: 13], NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
}

- (NSInteger) _lbCaret {
    NSNumber *at = [LBState(self) objectForKey: @"caret"];
    NSInteger count = [[self _lbTokens] count];
    return at == nil ? count : MIN([at integerValue], count);
}

- (NSInteger) _lbChosen {
    NSNumber *at = [LBState(self) objectForKey: @"chosen"];
    return at == nil || [at integerValue] >= (NSInteger) [[self _lbTokens] count] ? -1 : [at integerValue];
}

- (void) _lbCaret: (NSInteger) caret chosen: (NSInteger) chosen typed: (NSString *) typed {
    NSMutableDictionary *state = LBState(self);
    [state setObject: [NSNumber numberWithInteger: caret] forKey: @"caret"];
    [state setObject: [NSNumber numberWithInteger: chosen] forKey: @"chosen"];
    [state setObject: typed ?: @"" forKey: @"typed"];
    [self setNeedsDisplay: YES];
}

// The places of the tokens, one after another; at the caret is room for what is being typed. The last entry is the caret itself.
- (NSArray *) _lbPlacesIn: (NSRect) frame {
    NSMutableArray *places = [NSMutableArray array];
    NSArray *tokens = [self _lbTokens];
    NSDictionary *attributes = [self _lbTokenAttributes: [NSColor controlTextColor]];
    NSString *typed = [LBState(self) objectForKey: @"typed"];
    NSInteger caret = [self _lbCaret], count = [tokens count];
    BOOL bezeled = [self isBezeled] || [self isBordered];
    CGFloat left = NSMinX(frame) + (bezeled ? 2 : 0), right = NSMaxX(frame) - 2, x = left, y = NSMinY(frame);
    NSRect mark = NSZeroRect;
    if (NSHeight(frame) < 2 * LBTokenLine)
        y += floor((NSHeight(frame) - LBTokenLine) / 2);
    for (NSInteger i = 0; i <= count; i++) {
        if (i == caret) {
            CGFloat wide = [typed length] > 0 ? ceil([typed sizeWithAttributes: attributes].width) : 0;
            mark = NSMakeRect(x, y, wide, LBTokenLine);
            x += wide > 0 ? wide + LBTokenGap : 0;
        }
        if (i == count)
            break;
        id token = [tokens objectAtIndex: i];
        CGFloat wide = ceil([[self _lbNameOf: token] sizeWithAttributes: attributes].width) + ([self _lbIsPlain: token] ? 0 : 2 * LBTokenInset);
        if (x > left && x + wide > right) {
            x = left;
            y += LBTokenLine + LBTokenGap;
        }
        [places addObject: [NSValue valueWithRect: NSMakeRect(x, y, wide, LBTokenLine)]];
        x += wide + LBTokenGap;
    }
    [places addObject: [NSValue valueWithRect: mark]];
    return places;
}

- (void) _lbDrawToken: (id) token in: (NSRect) r chosen: (BOOL) chosen {
    NSColor *ink = [NSColor controlTextColor];
    if (![self _lbIsPlain: token] || chosen) {
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: NSInsetRect(r, 0.5, 0.5) xRadius: 4 yRadius: 4];
        [(chosen ? [NSColor controlAccentColor] : [ink colorWithAlphaComponent: 0.13]) set];
        [path fill];
        [[ink colorWithAlphaComponent: 0.14] set];
        [path stroke];
    }
    NSString *name = [self _lbNameOf: token];
    NSDictionary *attributes = [self _lbTokenAttributes: chosen ? [NSColor whiteColor] : ink];
    NSSize size = [name sizeWithAttributes: attributes];
    [name drawAtPoint: NSMakePoint(r.origin.x + floor((NSWidth(r) - ceil(size.width)) / 2), r.origin.y + floor((NSHeight(r) - size.height) / 2)) withAttributes: attributes];
}

- (BOOL) _lbDrawTokensInRect: (NSRect) frame {
    NSArray *tokens = [self _lbTokens];
    if (tokens == nil && [[LBState(self) objectForKey: @"typed"] length] == 0 && [[self window] firstResponder] != self)
        return NO; // (a text, or the placeholder)
    NSArray *places = [self _lbPlacesIn: frame];
    BOOL active = [[self window] firstResponder] == self;
    for (NSUInteger i = 0; i < [tokens count]; i++)
        [self _lbDrawToken: [tokens objectAtIndex: i] in: [[places objectAtIndex: i] rectValue] chosen: active && (NSInteger) i == [self _lbChosen]];
    NSRect mark = [[places lastObject] rectValue];
    NSString *typed = [LBState(self) objectForKey: @"typed"];
    NSDictionary *attributes = [self _lbTokenAttributes: [NSColor controlTextColor]];
    if ([typed length] > 0)
        [typed drawAtPoint: NSMakePoint(NSMinX(mark), NSMinY(mark) + floor((LBTokenLine - [typed sizeWithAttributes: attributes].height) / 2)) withAttributes: attributes];
    if ((active && [self isEditable] && [self _lbChosen] < 0) || [LBState(self) objectForKey: @"over"] != nil) {
        [[NSColor controlTextColor] set];
        NSRectFill(NSMakeRect(NSMaxX(mark) - (NSWidth(mark) > 0 ? 0 : 1), NSMinY(mark) + 2, 1, LBTokenLine - 4));
    }
    return YES;
}

- (void) _lbTake: (NSArray *) tokens caret: (NSInteger) caret {
    [LBState(self) setObject: @"" forKey: @"typed"];
    [[self cell] setObjectValue: tokens];
    [self _lbCaret: caret chosen: -1 typed: @""];
    [[NSNotificationCenter defaultCenter] postNotificationName: NSControlTextDidChangeNotification object: self];
    if ([self action] != NULL)
        [NSApp sendAction: [self action] to: [self target] from: self];
}

- (void) _lbInsert: (NSArray *) added at: (NSInteger) at {
    id delegate = [self delegate];
    if ([delegate respondsToSelector: @selector(tokenField:shouldAddObjects:atIndex:)])
        added = [delegate tokenField: self shouldAddObjects: added atIndex: at];
    if ([added count] == 0) {
        [self _lbCaret: at chosen: -1 typed: @""];
        return;
    }
    NSMutableArray *tokens = [NSMutableArray arrayWithArray: [self _lbTokens] ?: [NSArray array]];
    for (NSUInteger i = 0; i < [added count]; i++)
        [tokens insertObject: [added objectAtIndex: i] atIndex: at + i];
    [self _lbTake: tokens caret: at + [added count]];
}

- (void) _lbFinishTyping {
    NSString *typed = [[[LBState(self) objectForKey: @"typed"] retain] autorelease];
    if ([typed length] == 0)
        return;
    id delegate = [self delegate], token = typed;
    if ([delegate respondsToSelector: @selector(tokenField:representedObjectForEditingString:)])
        token = [delegate tokenField: self representedObjectForEditingString: typed] ?: typed;
    [LBState(self) setObject: @"" forKey: @"typed"];
    [self _lbInsert: [NSArray arrayWithObject: token] at: [self _lbCaret]];
}

- (NSInteger) _lbPlaceAt: (NSPoint) point token: (NSInteger *) token {
    NSArray *places = [self _lbPlacesIn: [self bounds]];
    NSInteger count = [places count] - 1, caret = count;
    *token = -1;
    for (NSInteger i = 0; i < count; i++) {
        NSRect r = [[places objectAtIndex: i] rectValue];
        if (point.y >= NSMaxY(r) + LBTokenGap)
            continue;
        if (NSPointInRect(point, r))
            *token = i;
        if (point.x < NSMidX(r))
            return i;
        BOOL last = i + 1 == count || NSMinY([[places objectAtIndex: i + 1] rectValue]) > NSMinY(r);
        if (last)
            return i + 1;
    }
    return caret;
}

- (BOOL) acceptsFirstResponder {
    return [self isEnabled] && ([self isEditable] || [self isSelectable]);
}

- (BOOL) becomeFirstResponder {
    if ([self _lbTokens] == nil && [[self stringValue] length] > 0)
        return [super becomeFirstResponder];
    [self setNeedsDisplay: YES];
    return YES;
}

- (BOOL) resignFirstResponder {
    [self _lbFinishTyping];
    [self _lbCaret: [[self _lbTokens] count] chosen: -1 typed: @""];
    return [super resignFirstResponder];
}

- (void) mouseDown: (NSEvent *) event {
    if (![self isEnabled] || ([self _lbTokens] == nil && [[self stringValue] length] > 0)) {
        [super mouseDown: event];
        return;
    }
    [self _lbFinishTyping];
    if ([[self window] firstResponder] != self)
        [[self window] makeFirstResponder: self];
    NSInteger chosen, caret = [self _lbPlaceAt: [self convertPoint: [event locationInWindow] fromView: nil] token: &chosen];
    [self _lbCaret: caret chosen: chosen typed: @""];
    if (chosen < 0)
        return;
    id token = [[[[self _lbTokens] objectAtIndex: chosen] retain] autorelease];
    NSPoint from = [event locationInWindow];
    NSTokenField *over = nil;
    BOOL dragged = NO;
    while ((event = [[self window] nextEventMatchingMask: NSLeftMouseUpMask | NSLeftMouseDraggedMask]) != nil) {
        NSPoint to = [event locationInWindow];
        if (!dragged && hypot(to.x - from.x, to.y - from.y) > 4) {
            dragged = YES;
            [[NSCursor closedHandCursor] push];
        }
        if (dragged) {
            NSView *view = [[[self window] contentView] hitTest: [[[[self window] contentView] superview] convertPoint: to fromView: nil]];
            NSTokenField *field = [view isKindOfClass: [NSTokenField class]] && [(NSTokenField *) view isEditable] && [(NSTokenField *) view isEnabled] ? (NSTokenField *) view : nil;
            if (over != field && over != nil) {
                [LBState(over) removeObjectForKey: @"over"];
                [over setNeedsDisplay: YES];
            }
            over = field;
            if (over != nil) {
                NSInteger unused, place = [over _lbPlaceAt: [over convertPoint: to fromView: nil] token: &unused];
                [LBState(over) setObject: @"" forKey: @"over"];
                [over _lbCaret: place chosen: over == self ? [self _lbChosen] : -1 typed: @""];
            }
        }
        if ([event type] == NSLeftMouseUp)
            break;
    }
    if (!dragged)
        return;
    [NSCursor pop];
    if (over == nil)
        return;
    [LBState(over) removeObjectForKey: @"over"];
    NSInteger place = [over _lbCaret];
    if (over == self) { // (it moves)
        NSMutableArray *tokens = [NSMutableArray arrayWithArray: [self _lbTokens]];
        [tokens removeObjectAtIndex: chosen];
        if (place > chosen)
            place--;
        [tokens insertObject: token atIndex: place];
        [self _lbTake: tokens caret: place + 1];
    } else {
        [over _lbInsert: [NSArray arrayWithObject: token] at: place];
        [[self window] makeFirstResponder: over];
    }
}

- (void) keyDown: (NSEvent *) event {
    NSString *characters = [event characters];
    unichar c = [characters length] > 0 ? [characters characterAtIndex: 0] : 0;
    NSString *typed = [LBState(self) objectForKey: @"typed"] ?: @"";
    NSInteger caret = [self _lbCaret], chosen = [self _lbChosen], count = [[self _lbTokens] count];
    if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask) || c == 0 || c == '\t' || c == 25 || c == 27) {
        [super keyDown: event];
        return;
    }
    if (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
        [self _lbFinishTyping];
        caret = [self _lbCaret];
        count = [[self _lbTokens] count];
        [self _lbCaret: c == NSLeftArrowFunctionKey ? MAX(0, chosen >= 0 ? chosen : caret - 1) : MIN(count, chosen >= 0 ? chosen + 1 : caret + 1) chosen: -1 typed: @""];
        return;
    }
    if (![self isEditable])
        return;
    if (c == '\r' || c == 3 || c == '\n') {
        if ([typed length] > 0)
            [self _lbFinishTyping];
        else
            [super keyDown: event]; // (the dialog's usual button)
        return;
    }
    if (c == 0x7f || c == 8 || c == NSDeleteFunctionKey) {
        if ([typed length] > 0 && c != NSDeleteFunctionKey) {
            [self _lbCaret: caret chosen: -1 typed: [typed substringToIndex: [typed length] - 1]];
            return;
        }
        NSInteger gone = chosen >= 0 ? chosen : c == NSDeleteFunctionKey ? caret : caret - 1;
        if (gone < 0 || gone >= count)
            return;
        NSMutableArray *tokens = [NSMutableArray arrayWithArray: [self _lbTokens]];
        [tokens removeObjectAtIndex: gone];
        [self _lbTake: tokens caret: gone];
        return;
    }
    if (c < 0x20 || (c >= 0xF700 && c <= 0xF8FF))
        return;
    if (chosen >= 0) { // (what is typed takes the place of the chosen one)
        NSMutableArray *tokens = [NSMutableArray arrayWithArray: [self _lbTokens]];
        [tokens removeObjectAtIndex: chosen];
        [self _lbTake: tokens caret: chosen];
        caret = chosen;
    }
    if ([[self tokenizingCharacterSet] ?: [[self class] defaultTokenizingCharacterSet] characterIsMember: c]) {
        [self _lbFinishTyping];
        return;
    }
    [self _lbCaret: caret chosen: -1 typed: [typed stringByAppendingString: characters]];
}

@end
