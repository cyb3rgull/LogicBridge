/* Copyright (c) 2006-2007 Christopher J. W. Lloyd <cjwl@objc.net>
                 2009 Markus Hitter <mah@jump-ing.de>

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

#import <AppKit/NSGraphicsContextFunctions.h>
#import <AppKit/NSLayoutManager.h>
#import <AppKit/NSStringDrawer.h>
#import <AppKit/NSAttributedString.h>
#import <AppKit/NSParagraphStyle.h>
#include <stdio.h>
#include <stdlib.h>
#import <AppKit/NSStringDrawing.h>
#import <AppKit/NSTextContainer.h>
#import <AppKit/NSTextStorage.h>
#import <AppKit/NSView.h>
#import <AppKit/AKThreadShared.h>
#import <ApplicationServices/ApplicationServices.h>

const CGFloat NSStringDrawerLargeDimension = 1000000.;

typedef struct {
    NSUInteger _limit;
    NSSize _used;
    NSRange _lastLine;
    NSUInteger _visibleLines;
    BOOL _fitted;
    BOOL _hidden;
} LBFittingResult;

@interface NSStringDrawer_CacheItem : NSObject {
    @public
    NSString* _string;
    NSDictionary* _attributes;
    NSAttributedString* _attributedString;
    NSSize _maxSize;
    @private
    LBFittingResult _fit;
}
- (LBFittingResult *)lbFitting;


-(instancetype) initWithString: (NSString *) string
                    attributes: (NSDictionary *) attribs
                       maxSize: (NSSize) size;
-(instancetype) initWithAttributedString: (NSAttributedString *) string
                                 maxSize: (NSSize) size;
-(instancetype) initWithCopiedString: (NSString *) string
                          attributes: (NSDictionary *) attribs
                             maxSize: (NSSize) size;
-(instancetype) initWithCopiedAttributedString: (NSAttributedString *) string
                                       maxSize: (NSSize) size;
@end

@interface NSStringDrawer_Engine : NSObject {
    NSTextStorage *_textStorage;
    NSLayoutManager *_layoutManager;
    NSTextContainer *_textContainer;
}

- (instancetype) initWithString: (NSString *) string
                     attributes: (NSDictionary *) attributes
                        maxSize: (NSSize) size;
- (instancetype) initWithAttributedString: (NSAttributedString *) string
                                  maxSize: (NSSize) size;
- (void) drawAtPoint: (NSPoint) point;
- (void) lbDrawInRect: (NSRect) rect;
@end

@interface NSLayoutManager (LBRunFragments)
- (NSRect) _lbRunFragmentRectForGlyphAtIndex: (NSUInteger) glyphIndex effectiveRange: (NSRangePointer) effectiveGlyphRange;
- (NSRect) _lbRunFragmentUsedRectForGlyphAtIndex: (NSUInteger) glyphIndex effectiveRange: (NSRangePointer) effectiveGlyphRange;
- (NSPoint) _lbRunLocationForGlyphAtIndex: (NSUInteger) glyphIndex;
@end
NSAttributedString *NSStringDrawerEllipsizedString(NSAttributedString *string, CGFloat width, NSLineBreakMode lineBreakMode);

static BOOL truncates(NSLineBreakMode mode) {
    return mode == NSLineBreakByTruncatingHead || mode == NSLineBreakByTruncatingMiddle || mode == NSLineBreakByTruncatingTail;
}

// Drawn in a rectangle, a line whose paragraph style shortens it gets its "…" where it is wider than that (drawInRect:withAttributes: and
// drawInRect:). nil: the string is drawn as it is.
static NSAttributedString *truncatedLine(NSAttributedString *string, CGFloat width) {
    if ([string length] == 0 || width <= 0)
        return nil;
    NSLineBreakMode mode = [[string attribute: NSParagraphStyleAttributeName atIndex: 0 effectiveRange: NULL] lineBreakMode];

    if (!truncates(mode) || [[string string] rangeOfString: @"\n"].location != NSNotFound || [string size].width <= width + 1)
        return nil;
    return NSStringDrawerEllipsizedString(string, width, mode);
}

// LogicBridge (R574): a short text in one line that is wider than its place by about a point is not broken. macOS sets
// its system font a little closer than the font's own widths (at 13 points by 0.6 %), and the labels of Logic's windows are made to
// measure with it: "Aktuell:" (dialog "Go to Position") put its colon into a second line. The width the text is laid out in.
static CGFloat roomFor(NSStringDrawer *drawer, NSAttributedString *string, CGFloat width) {
    NSUInteger length = [string length];

    if (length < 2 || length > 64 || width < 8 || width >= NSStringDrawerLargeDimension)
        return width;
    NSParagraphStyle *paragraph = [string attribute: NSParagraphStyleAttributeName atIndex: 0 effectiveRange: NULL];
    if (paragraph != nil && [paragraph lineBreakMode] != NSLineBreakByWordWrapping)
        return width;
    if ([[string string] rangeOfCharacterFromSet: [NSCharacterSet newlineCharacterSet]].location != NSNotFound)
        return width;
    CGFloat natural = [drawer sizeOfAttributedString: string inSize: NSZeroSize].width;
    return natural > width && natural < width + 1.25 ? natural + 0.01 : width;
}

@implementation NSStringDrawer

+ (NSStringDrawer *) sharedStringDrawer {
    return AKThreadSharedInstance(@"NSStringDrawer");
}

- (NSStringDrawer *) init {
    self = [super init];
    if (self != nil) {
        _textStorage = [NSTextStorage new];
        _layoutManager = [NSLayoutManager new];
        _textContainer = [[NSTextContainer alloc] init];
        [_textContainer setLineFragmentPadding: 0];

        // A table of a few hundred rows needs a measured size and a layout for each of its distinct strings; with fewer entries than
        // that, scrolling through it measured and laid out the same strings again at every frame.
        _cache = [NSCache new];
        _cache.countLimit = 2000;

        _drawCache = [NSCache new];
        _drawCache.countLimit = 800;

        [_textStorage addLayoutManager: _layoutManager];
        [_layoutManager addTextContainer: _textContainer];
    }
    return self;
}

- (void) dealloc {
    [_textStorage release];
    [_layoutManager release];
    [_textContainer release];
    [_cache release];
    [_drawCache release];
    [super dealloc];
}

// The probe key only has to compare equal, so it retains what it was given.
// The key that stays in the cache copies instead, see initWithCopiedString:.
- (NSStringDrawer_Engine *) _engineForString: (NSString *) string
                                  attributes: (NSDictionary *) attributes
                                     maxSize: (NSSize) maxSize
{
    NSStringDrawer_CacheItem* probe = [[NSStringDrawer_CacheItem alloc]
            initWithString: string
                attributes: attributes
                   maxSize: maxSize];
    NSStringDrawer_Engine* engine = [_drawCache objectForKey: probe];
    [probe release];

    if (engine != nil)
        return engine;

    engine = [[[NSStringDrawer_Engine alloc] initWithString: string
                                                 attributes: attributes
                                                    maxSize: maxSize]
            autorelease];

    NSStringDrawer_CacheItem* key = [[NSStringDrawer_CacheItem alloc]
            initWithCopiedString: string
                      attributes: attributes
                         maxSize: maxSize];
    [_drawCache setObject: engine forKey: key];
    [key release];

    return engine;
}

- (NSStringDrawer_Engine *) _engineForAttributedString:
                                  (NSAttributedString *) string
                                               maxSize: (NSSize) maxSize
{
    NSStringDrawer_CacheItem* probe = [[NSStringDrawer_CacheItem alloc]
            initWithAttributedString: string
                             maxSize: maxSize];
    NSStringDrawer_Engine* engine = [_drawCache objectForKey: probe];
    [probe release];

    if (engine != nil)
        return engine;

    engine = [[[NSStringDrawer_Engine alloc] initWithAttributedString: string
                                                              maxSize: maxSize]
            autorelease];

    NSStringDrawer_CacheItem* key = [[NSStringDrawer_CacheItem alloc]
            initWithCopiedAttributedString: string
                                   maxSize: maxSize];
    [_drawCache setObject: engine forKey: key];
    [key release];

    return engine;
}

- (NSSize) sizeOfString: (NSString *) string
         withAttributes: (NSDictionary *) attributes
                 inSize: (NSSize) maxSize
{
    if (maxSize.width == NSZeroSize.width &&
        maxSize.height == NSZeroSize.height)
        maxSize = NSMakeSize(NSStringDrawerLargeDimension,
                             NSStringDrawerLargeDimension);

    static NSStringDrawer_CacheItem* fastCacheKey;
    if (!fastCacheKey)
        fastCacheKey = [NSStringDrawer_CacheItem alloc];
    fastCacheKey->_string = string;
    fastCacheKey->_attributes = attributes;
    fastCacheKey->_maxSize = maxSize;
    
    NSValue* entry = [_cache objectForKey: fastCacheKey];
    if (entry != nil)
    {
        return [entry sizeValue];
    }

    [_textContainer setContainerSize: maxSize];
    [_textStorage beginEditing];
    [_textStorage
            replaceCharactersInRange: NSMakeRange(0, [_textStorage length])
                          withString: string];
    [_textStorage setAttributes: attributes
                          range: NSMakeRange(0, [_textStorage length])];
    [_textStorage endEditing];
    NSSize result = [_layoutManager usedRectForTextContainer: _textContainer].size;

    NSStringDrawer_CacheItem* cacheKey = [[NSStringDrawer_CacheItem alloc]
            initWithCopiedString: string
                      attributes: attributes
                         maxSize: maxSize];
    [_cache setObject: [NSValue valueWithSize: result]
              forKey: cacheKey];

    [cacheKey release];
    return result;
}

- (void) drawString: (NSString *) string
        withAttributes: (NSDictionary *) attributes
                inRect: (NSRect) rect
{
    NSParagraphStyle *paragraph = [attributes objectForKey: NSParagraphStyleAttributeName];

    if (paragraph != nil && truncates([paragraph lineBreakMode])) {
        NSAttributedString *line = [[[NSAttributedString alloc] initWithString: string attributes: attributes] autorelease];

        if (truncatedLine(line, rect.size.width) != nil) {
            [self drawAttributedString: line inRect: rect];
            return;
        }
    }
    NSStringDrawer_Engine* engine =
            [self _engineForString: string
                        attributes: attributes
                           maxSize: rect.size];
    [engine lbDrawInRect: rect];
}

- (void) drawString: (NSString *) string
        withAttributes: (NSDictionary *) attributes
               atPoint: (NSPoint) point
                inSize: (NSSize) maxSize
{
    if (maxSize.width == NSZeroSize.width &&
        maxSize.height == NSZeroSize.height) {
        // As with attributed point drawing, align lines within their natural width.
        NSSize natural = [self sizeOfString: string withAttributes: attributes inSize: NSZeroSize];
        maxSize = NSMakeSize(natural.width > 0 ? ceil(natural.width) : NSStringDrawerLargeDimension,
                             NSStringDrawerLargeDimension);
    }
    NSStringDrawer_Engine* engine =
            [self _engineForString: string
                        attributes: attributes
                           maxSize: maxSize];
    [engine drawAtPoint: point];
}

- (NSSize) sizeOfAttributedString: (NSAttributedString *) astring
                           inSize: (NSSize) maxSize
{
    if (maxSize.width == NSZeroSize.width &&
        maxSize.height == NSZeroSize.height)
        maxSize = NSMakeSize(NSStringDrawerLargeDimension,
                             NSStringDrawerLargeDimension);

    static NSStringDrawer_CacheItem* fastCacheKey;
    if (!fastCacheKey)
        fastCacheKey = [NSStringDrawer_CacheItem alloc];
    fastCacheKey->_maxSize = maxSize;
    fastCacheKey->_attributedString = astring;
    
    NSValue* entry = [_cache objectForKey: fastCacheKey];
    if (entry != nil)
    {
        return [entry sizeValue];
    }

    [_textContainer setContainerSize: NSMakeSize(roomFor(self, astring, maxSize.width), maxSize.height)];
    [_textStorage setAttributedString: astring];
    NSSize result = [_layoutManager usedRectForTextContainer: _textContainer].size;

    NSStringDrawer_CacheItem* realCacheKey = [[NSStringDrawer_CacheItem alloc]
            initWithCopiedAttributedString: astring
                                   maxSize: maxSize];
    [_cache setObject: [NSValue valueWithSize: result]
              forKey: realCacheKey];

    [realCacheKey release];
    return result;
}

- (void) drawAttributedString: (NSAttributedString *) astring
                       inRect: (NSRect) rect
{
    NSAttributedString *cut = truncatedLine(astring, rect.size.width);

    if (cut != nil)
        astring = cut;
    else
        rect.size.width = roomFor(self, astring, rect.size.width);
    NSStringDrawer_Engine* engine =
            [self _engineForAttributedString: astring
                                     maxSize: rect.size];
    [engine lbDrawInRect: rect];
}

- (void) drawAttributedString: (NSAttributedString *) astring
                      atPoint: (NSPoint) point
                       inSize: (NSSize) maxSize
{
    if (maxSize.width == NSZeroSize.width &&
        maxSize.height == NSZeroSize.height) {
        // -drawAtPoint: has no width to align in: the lines are laid out in a container as wide as the widest of
        // them, so centered or right-aligned text starts at the point (and only lines of different widths move
        // against each other), as on macOS. An unlimited container put centered text half a million points away.
        NSSize natural = [self sizeOfAttributedString: astring inSize: NSZeroSize];
        maxSize = NSMakeSize(natural.width > 0 ? ceil(natural.width) : NSStringDrawerLargeDimension,
                             NSStringDrawerLargeDimension);
    }
    NSStringDrawer_Engine* engine =
            [self _engineForAttributedString: astring
                                     maxSize: maxSize];
    [engine drawAtPoint: point];
}

- (NSSize) sizeOfAttributedString: (NSAttributedString *) astring
                    fittingInSize: (NSSize) maxSize
                    lastLineRange: (NSRange *) lastLine
                    hasHiddenText: (BOOL *) hasHiddenText
{
    return [self sizeOfAttributedString: astring
                          fittingInSize: maxSize
                   maximumNumberOfLines: 0
                          lastLineRange: lastLine
                          hasHiddenText: hasHiddenText];
}

- (NSSize) sizeOfAttributedString: (NSAttributedString *) astring
                    fittingInSize: (NSSize) maxSize
             maximumNumberOfLines: (NSUInteger) maximumNumberOfLines
                    lastLineRange: (NSRange *) lastLine
                    hasHiddenText: (BOOL *) hasHiddenText
{
    return [self sizeOfAttributedString: astring
                          fittingInSize: maxSize
                   maximumNumberOfLines: maximumNumberOfLines
                          lastLineRange: lastLine
                          hasHiddenText: hasHiddenText
                          numberOfLines: NULL];
}

- (NSSize) sizeOfAttributedString: (NSAttributedString *) astring
                    fittingInSize: (NSSize) maxSize
             maximumNumberOfLines: (NSUInteger) maximumNumberOfLines
                    lastLineRange: (NSRange *) lastLine
                    hasHiddenText: (BOOL *) hasHiddenText
                    numberOfLines: (NSUInteger *) numberOfLines
{
    if (lastLine != NULL)
        *lastLine = NSMakeRange(0, 0);
    if (hasHiddenText != NULL)
        *hasHiddenText = NO;
    if (numberOfLines != NULL)
        *numberOfLines = 0;
    if ([astring length] == 0)
        return NSZeroSize;

    // This path also returns line counts and truncation metadata. The
    // regular size cache only stores dimensions. Keep fitting entries
    // distinct even for equal dimensions and unlimited line counts.
    // Avoid holding attachments, long documents or custom mutable data.
    NSDictionary *singleRun = nil;
    NSUInteger length = [astring length];
    if (length <= 256 && maxSize.width >= 0 && maxSize.height >= 0 &&
        maxSize.width <= NSStringDrawerLargeDimension && maxSize.height <= NSStringDrawerLargeDimension) {
        NSRange run;
        NSDictionary *attrs = [astring attributesAtIndex: 0 effectiveRange: &run];
        if (run.location == 0 && run.length == length) {
            singleRun = attrs;
            for (id key in attrs) {
                if (![key isEqual: NSFontAttributeName] && ![key isEqual: NSForegroundColorAttributeName] &&
                    ![key isEqual: NSParagraphStyleAttributeName] && ![key isEqual: NSKernAttributeName]) {
                    singleRun = nil;
                    break;
                }
            }
        }
    }
    if (singleRun != nil) {
        NSStringDrawer_CacheItem *lookup = [[NSStringDrawer_CacheItem alloc]
                initWithAttributedString: astring maxSize: maxSize];
        [lookup lbFitting]->_fitted = YES;
        [lookup lbFitting]->_limit = maximumNumberOfLines;
        NSStringDrawer_CacheItem *hit = [_cache objectForKey: lookup];
        [lookup release];
        if (hit != nil && [hit->_attributedString length] == length &&
            [[hit->_attributedString string] compare: [astring string] options: NSLiteralSearch] == NSOrderedSame) {
            if (lastLine != NULL) *lastLine = [hit lbFitting]->_lastLine;
            if (hasHiddenText != NULL) *hasHiddenText = [hit lbFitting]->_hidden;
            if (numberOfLines != NULL) *numberOfLines = [hit lbFitting]->_visibleLines;
            if (getenv("LB_TRACE_TEXT_FIT") != NULL) fprintf(stderr, "LB_FIT_TEXT hit\n");
            return [hit lbFitting]->_used;
        }
    }

    CGFloat room = roomFor(self, astring, maxSize.width);

    // Lay out with an unlimited height: a container that is too short makes the
    // layout manager emit a clipped fragment for the line that does not fit.
    [_textContainer setContainerSize: NSMakeSize(room, NSStringDrawerLargeDimension)];
    [_textStorage setAttributedString: astring];
    NSRange glyphs = [_layoutManager glyphRangeForTextContainer: _textContainer];

    NSMutableArray *lines = [NSMutableArray array];
    CGFloat height = 0, lineTop = 0, lineMiddle = 0, lineStart = 0, lineEnd = 0;
    NSUInteger index = 0;
    while (index < glyphs.length) {
        NSRange lineGlyphs;
        NSRect fragment = [_layoutManager _lbRunFragmentRectForGlyphAtIndex: index
                                                           effectiveRange: &lineGlyphs];
        if ([lines count] > 0 && NSMinY(fragment) < lineMiddle) {
            // Another run (font) of the line there is already: "0.0" with digits of one width and an ordinary point is one line.
            NSRect more = [_layoutManager _lbRunFragmentUsedRectForGlyphAtIndex: index effectiveRange: NULL];
            NSRange chars = [_layoutManager characterRangeForGlyphRange: lineGlyphs actualGlyphRange: NULL];
            NSUInteger entry = [lines count] - 2;
            if ([lines count] > 2 && NSMaxY(fragment) > maxSize.height + 0.01) { // too high for what is left: the line goes as a whole
                [lines removeObjectsInRange: NSMakeRange(entry, 2)];
                height = lineTop;
                break;
            }
            if (more.size.width > 0) {
                lineStart = lineEnd > lineStart ? MIN(lineStart, NSMinX(more)) : NSMinX(more);
                lineEnd = MAX(lineEnd, NSMaxX(more));
            }
            [lines replaceObjectAtIndex: entry withObject: [NSValue valueWithRange: NSUnionRange([[lines objectAtIndex: entry] rangeValue], chars)]];
            [lines replaceObjectAtIndex: entry + 1 withObject: [NSNumber numberWithDouble: lineEnd - lineStart]];
            height = MAX(height, NSMaxY(fragment));
            index = NSMaxRange(lineGlyphs);
            continue;
        }
        if ([lines count] > 0 && NSMaxY(fragment) > maxSize.height + 0.01)
            break;
        // Each line adds two entries to the array.
        if (maximumNumberOfLines > 0 && [lines count] / 2 >= maximumNumberOfLines)
            break;
        NSRect used = [_layoutManager _lbRunFragmentUsedRectForGlyphAtIndex: index
                                                           effectiveRange: NULL];
        NSRange chars = [_layoutManager characterRangeForGlyphRange: lineGlyphs
                                                   actualGlyphRange: NULL];
        [lines addObject: [NSValue valueWithRange: chars]];
        [lines addObject: [NSNumber numberWithDouble: used.size.width]];
        lineTop = NSMinY(fragment);
        lineMiddle = NSMidY(fragment);
        lineStart = NSMinX(used);
        lineEnd = NSMaxX(used);
        height = NSMaxY(fragment);
        index = NSMaxRange(lineGlyphs);
    }

    NSString *plain = [astring string];
    NSCharacterSet *spaces = [NSCharacterSet whitespaceCharacterSet];
    CGFloat width = 0;
    NSRange last = NSMakeRange(0, 0);
    for (NSUInteger i = 0; i + 1 < [lines count]; i += 2) {
        NSRange chars = [[lines objectAtIndex: i] rangeValue];
        CGFloat lineWidth = [[lines objectAtIndex: i + 1] doubleValue];
        NSUInteger end = NSMaxRange(chars);
        BOOL wrapped = end < [plain length];
        if (wrapped && end > chars.location && [spaces characterIsMember: [plain characterAtIndex: end - 1]]) {
            while (end > chars.location && [spaces characterIsMember: [plain characterAtIndex: end - 1]])
                end--;
            // Measured through the cached size path, which reuses the shared layout.
            lineWidth = [self sizeOfAttributedString:
                                [astring attributedSubstringFromRange:
                                        NSMakeRange(chars.location, end - chars.location)]
                                              inSize: NSZeroSize].width;
        }
        width = MAX(width, lineWidth);
        last = chars;
    }

    if (lastLine != NULL)
        *lastLine = last;
    if (hasHiddenText != NULL)
        *hasHiddenText = NSMaxRange(last) < [astring length];
    if (numberOfLines != NULL)
        *numberOfLines = [lines count] / 2;
    if (singleRun != nil) {
        // Copy the paragraph separately. Copying an attributed string alone
        // does not prevent subsequent mutations of the original style.
        id style = [singleRun objectForKey: NSParagraphStyleAttributeName];
        NSMutableDictionary *attrs = [singleRun mutableCopy];
        if (style != nil) {
            id snapshot = [style copy];
            [attrs setObject: snapshot forKey: NSParagraphStyleAttributeName];
            [snapshot release];
        }
        NSAttributedString *label = [[NSAttributedString alloc] initWithString: [astring string] attributes: attrs];
        [attrs release];
        NSStringDrawer_CacheItem *entry = [[NSStringDrawer_CacheItem alloc]
                initWithAttributedString: label maxSize: maxSize];
        [label release];
        [entry lbFitting]->_fitted = YES;
        [entry lbFitting]->_limit = maximumNumberOfLines;
        [entry lbFitting]->_used = NSMakeSize(width, height);
        [entry lbFitting]->_lastLine = last;
        [entry lbFitting]->_hidden = NSMaxRange(last) < [astring length];
        [entry lbFitting]->_visibleLines = [lines count] / 2;
        [_cache setObject: entry forKey: entry];
        [entry release];
    }
    return NSMakeSize(width, height);
}

@end

@implementation NSString (NSStringDrawer)

- (void) _clipAndDrawInRect: (NSRect) rect
             withAttributes: (NSDictionary *) attributes
             truncatingTail: (BOOL) truncateTail
{
    NSAttributedString *string = [[[NSAttributedString alloc]
            initWithString: self
                attributes: attributes] autorelease];
    [string _clipAndDrawInRect: rect truncatingTail: truncateTail];
}

// Draw self in the rect, clipped - add ellipsis if needed
- (void) _clipAndDrawInRect: (NSRect) rect
             withAttributes: (NSDictionary *) attributes
{
    [self _clipAndDrawInRect: rect
              withAttributes: attributes
              truncatingTail: YES];
}

@end

// Shrink candidate ranges inward rather than cutting a surrogate pair or a
// composed character at the ellipsis boundary. Preserve the original attributes.
static NSAttributedString *titleSubstring(NSAttributedString *string,
                                          NSRange range) {
    NSString *text = [string string];
    NSUInteger start = range.location;
    NSUInteger end = NSMaxRange(range);
    if (start < [text length]) {
        NSRange cluster = [text rangeOfComposedCharacterSequenceAtIndex: start];
        if (cluster.location < start)
            start = NSMaxRange(cluster);
    }
    if (end < [text length]) {
        NSRange cluster = [text rangeOfComposedCharacterSequenceAtIndex: end];
        if (cluster.location < end)
            end = cluster.location;
    }
    return [string attributedSubstringFromRange:
            NSMakeRange(start, end > start ? end - start : 0)];
}

// The string reduced to a single line that fits the width, with an ellipsis in place of the
// removed characters: at the end (tail), at the start (head) or around the middle. The result
// always has an ellipsis, so the caller decides whether the string needs one at all. Other line
// break modes leave the string as it is.
// LogicBridge: the search below lays out about seven strings that are thrown away for every title that is too long: most of the
// time of drawing a column of names. The offsets of the characters in one Core Text line tell where the cut is; the strings on
// both sides of it are then measured whole, so that the result is that of the search. Only for text in one line without
// tabs and attachments, whose width the text system and Core Text agree on.
static NSAttributedString *cutString(NSAttributedString *string, NSAttributedString *ellipsis, NSLineBreakMode mode, NSInteger kept) {
    NSInteger length = [string length], front = mode == NSLineBreakByTruncatingTail ? kept : mode == NSLineBreakByTruncatingMiddle ? (kept + 1) / 2 : 0;
    NSInteger back = kept - front;
    NSMutableAttributedString *result = [[[NSMutableAttributedString alloc]
            initWithAttributedString: front > 0 || mode != NSLineBreakByTruncatingHead ? titleSubstring(string, NSMakeRange(0, front)) : ellipsis] autorelease];
    if (front > 0 || mode != NSLineBreakByTruncatingHead)
        [result appendAttributedString: ellipsis];
    if (mode != NSLineBreakByTruncatingTail)
        [result appendAttributedString: titleSubstring(string, NSMakeRange(length - back, back))];
    return result;
}

static double lineWidth(NSAttributedString *string) {
    CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef) string);
    double width = line != NULL ? CTLineGetTypographicBounds(line, NULL, NULL, NULL) : 0;
    if (line != NULL) CFRelease(line);
    return width;
}

static NSAttributedString *ellipsizedLine(NSAttributedString *string, NSAttributedString *ellipsis, CGFloat width, NSLineBreakMode mode) {
    NSInteger length = [string length];
    unichar text[512];
    if (length > 512)
        return nil;
    [[string string] getCharacters: text range: NSMakeRange(0, length)];
    for (NSInteger i = 0; i < length; i++)
        if (text[i] < 0x20 || text[i] == 0x85 || text[i] == 0x2028 || text[i] == 0x2029 || text[i] == 0xFFFC)
            return nil;
    CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef) string);
    if (line == NULL)
        return nil;
    double whole = CTLineGetTypographicBounds(line, NULL, NULL, NULL), room = width - lineWidth(ellipsis);
    NSInteger low = 0, high = length;
    while (low < high) { // the most characters whose advances leave room for the ellipsis
        NSInteger kept = (low + high + 1) / 2, front = mode == NSLineBreakByTruncatingTail ? kept : mode == NSLineBreakByTruncatingMiddle ? (kept + 1) / 2 : 0;
        double taken = CTLineGetOffsetForStringIndex(line, front, NULL);
        if (kept > front) taken += whole - CTLineGetOffsetForStringIndex(line, length - (kept - front), NULL);
        if (taken <= room) low = kept; else high = kept - 1;
    }
    CFRelease(line);
    NSAttributedString *result = cutString(string, ellipsis, mode, low);
    // Kerning at the cut, and characters that cannot be parted, move it by a character or two.
    while (low > 0 && lineWidth(result) > width)
        result = cutString(string, ellipsis, mode, --low);
    while (low < length) {
        NSAttributedString *more = cutString(string, ellipsis, mode, low + 1);
        if (lineWidth(more) > width) break;
        result = more;
        ++low;
    }
    return result;
}

__attribute__((visibility("hidden"))) NSAttributedString *NSStringDrawerEllipsizedString(
        NSAttributedString *string, CGFloat width, NSLineBreakMode lineBreakMode) {
    if ([string length] == 0)
        return string;

    // Get the attributes of the last character
    NSDictionary *attributes = [string attributesAtIndex:[string length] - 1 effectiveRange: NULL];
    NSAttributedString *ellipsis = [[[NSAttributedString alloc] initWithString:@"…" attributes: attributes] autorelease];

    if (lineBreakMode == NSLineBreakByTruncatingHead || lineBreakMode == NSLineBreakByTruncatingMiddle || lineBreakMode == NSLineBreakByTruncatingTail) {
        NSAttributedString *result = ellipsizedLine(string, ellipsis, width, lineBreakMode);
        if (result != nil)
            return result;
    }

    NSInteger left = 0;
    NSInteger right = [string length] + 1;
    NSInteger mid;

    NSMutableAttributedString *tmpString = nil;

    // Handle each truncation case separately
    // Search for the truncation point using binary search (fast approach)
    switch (lineBreakMode) {
        case NSLineBreakByTruncatingHead: {
            while (left + 1 < right) {
                mid = (left + right) / 2;
                NSAttributedString *clippedTitle = titleSubstring(string, NSMakeRange([string length] - mid, mid));
                tmpString = [[[NSMutableAttributedString alloc]
                    initWithAttributedString:ellipsis] autorelease];
                [tmpString appendAttributedString:clippedTitle];

                CGSize tmpSize = [tmpString size];

                if (tmpSize.width > width) {
                    right = mid;
                } else {
                    left = mid;
                }
            }
            tmpString = [[[NSMutableAttributedString alloc]
                initWithAttributedString:ellipsis] autorelease];
            [tmpString appendAttributedString:titleSubstring(string, NSMakeRange([string length] - left, left))];
            break;
        }

        case NSLineBreakByTruncatingMiddle: {
            while (left + 1 < right) {
                mid = (left + right) / 2;
                NSInteger prefixLength = (mid + 1) / 2;
                NSInteger suffixLength = mid / 2;
                NSAttributedString *clippedTitle = titleSubstring(string, NSMakeRange(0, prefixLength));
                NSAttributedString *clippedTail = titleSubstring(string, NSMakeRange([string length] - suffixLength, suffixLength));

                tmpString = [[[NSMutableAttributedString alloc]
                    initWithAttributedString:clippedTitle] autorelease];
                [tmpString appendAttributedString:ellipsis];
                [tmpString appendAttributedString:clippedTail];

                CGSize tmpSize = [tmpString size];

                if (tmpSize.width > width) {
                    right = mid;
                } else {
                    left = mid;
                }
            }
            NSInteger prefixLength = (left + 1) / 2;
            NSInteger suffixLength = left / 2;
            NSAttributedString *clippedTitle = titleSubstring(string, NSMakeRange(0, prefixLength));
            NSAttributedString *clippedTail = titleSubstring(string, NSMakeRange([string length] - suffixLength, suffixLength));

            tmpString = [[[NSMutableAttributedString alloc]
                initWithAttributedString:clippedTitle] autorelease];
            [tmpString appendAttributedString:ellipsis];
            [tmpString appendAttributedString:clippedTail];
            break;
        }

        case NSLineBreakByTruncatingTail: {
            while (left + 1 < right) {
                mid = (left + right) / 2;
                NSAttributedString *clippedTitle = titleSubstring(string, NSMakeRange(0, mid));
                tmpString = [[[NSMutableAttributedString alloc]
                    initWithAttributedString:clippedTitle] autorelease];
                [tmpString appendAttributedString:ellipsis];

                CGSize tmpSize = [tmpString size];

                if (tmpSize.width > width) {
                    right = mid;
                } else {
                    left = mid;
                }
            }
            NSAttributedString *clippedTitle = titleSubstring(string, NSMakeRange(0, left));
            tmpString = [[[NSMutableAttributedString alloc]
                initWithAttributedString:clippedTitle] autorelease];
            [tmpString appendAttributedString:ellipsis];
            break;
        }
        default:
            break;
    }

    return tmpString != nil ? tmpString : string;
}

@implementation NSAttributedString (NSStringDrawer)

// Draw self in the rect, clipped - add ellipsis if needed

- (void) _clipAndDrawInRect: (NSRect) rect
             truncatingTail: (BOOL) truncateTail {

    if (truncateTail) {
        [self _clipAndDrawInRect: rect
                   lineBreakMode: NSLineBreakByTruncatingTail];
    } else {
        [self _clipAndDrawInRect: rect
                   lineBreakMode: NSLineBreakByClipping];
    }
}

- (void) _clipAndDrawInRect: (NSRect) rect {
   [self _clipAndDrawInRect: rect truncatingTail: YES];
}

- (void) _clipAndDrawInRect: (NSRect) rect
              lineBreakMode: (NSLineBreakMode) lineBreakMode {

    if (!truncates(lineBreakMode))
        rect.size.width = roomFor([NSStringDrawer sharedStringDrawer], self, rect.size.width);

    // Get the current graphics context and save its state
    CGContextRef graphicsPort = NSCurrentGraphicsPort();
    CGContextSaveGState(graphicsPort);

    // Clip the drawing to the specified rectangle
    CGContextClipToRect(graphicsPort, rect);

    NSAttributedString *string = self;
    NSSize size = [string size];

    // Check if the string width is larger than the rect and if truncation is necessary
    if (size.width > rect.size.width &&
        [string length] > 0 &&
        (lineBreakMode == NSLineBreakByTruncatingHead ||
         lineBreakMode == NSLineBreakByTruncatingMiddle ||
         lineBreakMode == NSLineBreakByTruncatingTail)) {

        string = NSStringDrawerEllipsizedString(string, rect.size.width, lineBreakMode);
    }

    [[NSStringDrawer sharedStringDrawer] drawAttributedString: string atPoint: rect.origin inSize: rect.size]; // (the cells place their rect themselves)
    CGContextRestoreGState(graphicsPort);
}

@end

@implementation NSStringDrawer_CacheItem
- (LBFittingResult *)lbFitting { return &_fit; }
-(instancetype) initWithString: (NSString *) string
     attributes: (NSDictionary *) attribs
        maxSize: (NSSize) size
{
    _string = [string retain];
    _attributes = [attribs retain];
    _maxSize = size;

    return self;
}

-(instancetype) initWithAttributedString: (NSAttributedString *) string
                                 maxSize: (NSSize) size;
{
    _attributedString = [string retain];
    _maxSize = size;

    return self;
}

// Keys that stay in a cache have to snapshot what they were given. NSCache
// retains its keys, so a caller mutating a string it drew with would move a
// live key out from under its own hash, leaving an entry that can neither be
// found again nor evicted when the cache trims.
-(instancetype) initWithCopiedString: (NSString *) string
                          attributes: (NSDictionary *) attribs
                             maxSize: (NSSize) size
{
    _string = [string copy];
    _attributes = [attribs copy];
    _maxSize = size;

    return self;
}

-(instancetype) initWithCopiedAttributedString: (NSAttributedString *) string
                                       maxSize: (NSSize) size
{
    _attributedString = [string copy];
    _maxSize = size;

    return self;
}

- (NSUInteger) hash {
    NSUInteger h;

    if (_attributedString != nil)
        h = [_attributedString hash];
    else
        h = [_string hash] ^ [_attributes hash];

    return h ^ (_fit._fitted ? 0x9e3779b9u + _fit._limit : 0) ^ ((unsigned long)(_maxSize.width * _maxSize.height));
}

- (BOOL) isEqual: (id) object {
    if (self == object) {
        return YES;
    }
    if (![object isKindOfClass: [NSStringDrawer_CacheItem class]]) {
        return NO;
    }
    NSStringDrawer_CacheItem *oo = (NSStringDrawer_CacheItem *) object;

    if (_fit._fitted != oo->_fit._fitted || _fit._limit != oo->_fit._limit)
        return NO;
    if (!CGSizeEqualToSize(_maxSize, oo->_maxSize))
        return NO;

    if ((_attributedString == nil) != (oo->_attributedString == nil))
        return NO;

    if (_attributedString != nil) {
        if (![_attributedString isEqual: oo->_attributedString])
            return NO;
    } else {
        if (_string != oo->_string && ![_string isEqual: oo->_string])
            return NO;

        if (_attributes != oo->_attributes &&
            ![_attributes isEqual: oo->_attributes])
            return NO;
    }

    return YES;
}

- (void) dealloc {
    [_string release];
    [_attributes release];
    [_attributedString release];
    [super dealloc];
}
@end

@implementation NSStringDrawer_Engine

- (void) _setUpWithMaxSize: (NSSize) size {
    _textStorage = [NSTextStorage new];
    _layoutManager = [NSLayoutManager new];
    _textContainer = [[NSTextContainer alloc] init];
    [_textContainer setLineFragmentPadding: 0];

    [_textStorage addLayoutManager: _layoutManager];
    [_layoutManager addTextContainer: _textContainer];
    [_textContainer setContainerSize: size];
}

- (instancetype) initWithString: (NSString *) string
                     attributes: (NSDictionary *) attributes
                        maxSize: (NSSize) size {
    self = [super init];
    if (self != nil) {
        [self _setUpWithMaxSize: size];

        [_textStorage beginEditing];
        [_textStorage
                replaceCharactersInRange: NSMakeRange(0, [_textStorage length])
                              withString: string];
        [_textStorage setAttributes: attributes
                              range: NSMakeRange(0, [_textStorage length])];
        [_textStorage endEditing];
    }
    return self;
}

- (instancetype) initWithAttributedString: (NSAttributedString *) string
                                  maxSize: (NSSize) size {
    self = [super init];
    if (self != nil) {
        [self _setUpWithMaxSize: size];

        [_textStorage setAttributedString: string];
    }
    return self;
}

- (void) drawAtPoint: (NSPoint) point {
    NSRange glyphRange =
            [_layoutManager glyphRangeForTextContainer: _textContainer];
    [_layoutManager drawBackgroundForGlyphRange: glyphRange
                                        atPoint: point];
    [_layoutManager drawGlyphsForGlyphRange: glyphRange atPoint: point];
}

// Text begins at the top of its rect, whichever way the axis of the context points.
- (void) lbDrawInRect: (NSRect) rect {
    NSPoint point = rect.origin;
    if (![[NSGraphicsContext currentContext] isFlipped]) {
        [_layoutManager glyphRangeForTextContainer: _textContainer];
        point.y = NSMaxY(rect) - NSHeight([_layoutManager usedRectForTextContainer: _textContainer]);
    }
    [self drawAtPoint: point];
}

- (void) dealloc {
    [_textStorage release];
    [_layoutManager release];
    [_textContainer release];
    [super dealloc];
}

@end
