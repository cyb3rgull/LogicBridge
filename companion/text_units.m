// -[NSString enumerateSubstringsInRange:options:usingBlock:] (and with it -enumerateLinesUsingBlock:) by what the options say. Foundation's
// own took them for a set of bits, where the unit is the number in the low byte - 0 lines, 1 paragraphs, 2 characters, 3 words, 4 sentences -,
// and enumerated words for lines. Logic's Vintage EQs read their circuits line by line and found none: "Opening plug-in failed."
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
typedef struct { unsigned long location, length; } LBRange;
typedef struct { void *isa; int flags, reserved; void (*invoke)(void *, id, LBRange, LBRange, BOOL *); } LBUnitBlock;
typedef struct { LBRange part, whole; } LBUnit;
typedef struct { LBUnit *at; unsigned long count, room; } LBUnits;
static void add(LBUnits *units, unsigned long from, unsigned long partEnd, unsigned long to) {
    if (units->count == units->room) units->at = realloc(units->at, (units->room = units->room ? units->room * 2 : 32) * sizeof(LBUnit));
    units->at[units->count++] = (LBUnit){{from, partEnd - from}, {from, to - from}};
}
static void enumerateUnits(id self, SEL cmd, LBRange range, unsigned long options, LBUnitBlock *block) {
    unsigned long length = ((unsigned long (*)(id, SEL)) objc_msgSend)(self, sel_registerName("length")), at = range.location, end = range.location + range.length;
    if (end < at || end > length)
        ((void (*)(id, SEL, id, CFStringRef)) objc_msgSend)((id) objc_getClass("NSException"), sel_registerName("raise:format:"), (id) CFSTR("NSRangeException"),
            CFSTR("-[NSString enumerateSubstringsInRange:options:usingBlock:]: Range out of bounds"));
    if (block == NULL || at >= end) return;
    LBUnits units = {0};
    unsigned long unit = options & 0xff;
    if (unit <= 1) {
        SEL lines = sel_registerName(unit == 0 ? "getLineStart:end:contentsEnd:forRange:" : "getParagraphStart:end:contentsEnd:forRange:");
        while (at < end) {
            unsigned long next = end, contents = end;
            ((void (*)(id, SEL, unsigned long *, unsigned long *, unsigned long *, LBRange)) objc_msgSend)(self, lines, NULL, &next, &contents, (LBRange){at, 0});
            if (next <= at) next = end;
            if (next > end) next = end;
            if (contents > next) contents = next;
            if (contents < at) contents = at;
            add(&units, at, contents, next);
            at = next;
        }
    } else if (unit == 2) {
        SEL character = sel_registerName("rangeOfComposedCharacterSequenceAtIndex:");
        while (at < end) {
            LBRange r = ((LBRange (*)(id, SEL, unsigned long)) objc_msgSend)(self, character, at);
            unsigned long next = r.location + r.length;
            if (next <= at) next = at + 1;
            if (next > end) next = end;
            add(&units, at, next, next);
            at = next;
        }
    } else {
        CFLocaleRef locale = CFLocaleCopyCurrent();
        CFStringTokenizerRef tokens = CFStringTokenizerCreate(NULL, (CFStringRef) self, CFRangeMake((CFIndex) at, (CFIndex) range.length), unit == 4 ? kCFStringTokenizerUnitSentence : kCFStringTokenizerUnitWord, locale);
        while (tokens != NULL && CFStringTokenizerAdvanceToNextToken(tokens) != kCFStringTokenizerTokenNone) {
            CFRange r = CFStringTokenizerGetCurrentTokenRange(tokens);
            if (r.location < 0 || r.length <= 0) break;
            add(&units, (unsigned long) r.location, (unsigned long) (r.location + r.length), (unsigned long) (r.location + r.length));
        }
        if (tokens) CFRelease(tokens);
        if (locale) CFRelease(locale);
        for (unsigned long i = 0; i < units.count; i++) { // what lies between two belongs to the first of them, what lies before the first one to it
            unsigned long from = i == 0 ? at : units.at[i].part.location, to = i + 1 < units.count ? units.at[i + 1].part.location : end;
            units.at[i].whole = (LBRange){from, to - from};
        }
    }
    BOOL stop = NO;
    SEL sub = sel_registerName("substringWithRange:");
    for (unsigned long i = 0; i < units.count && !stop; i++) {
        LBUnit u = units.at[options & 0x100 ? units.count - 1 - i : i];                                                         // NSStringEnumerationReverse
        block->invoke(block, options & 0x200 ? nil : ((id (*)(id, SEL, LBRange)) objc_msgSend)(self, sub, u.part), u.part, u.whole, &stop); // ...SubstringNotRequired
    }
    free(units.at);
}
__attribute__((constructor)) static void LBInstallTextUnits(void) {
    Method m = class_getInstanceMethod(objc_getClass("NSString"), sel_registerName("enumerateSubstringsInRange:options:usingBlock:"));
    if (m) method_setImplementation(m, (IMP) enumerateUnits);
}
