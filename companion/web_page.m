// LogicBridge R573: the pages a program brings along itself. Darling's WebKit has no engine: every load fails, and a WKWebView stays empty. "What's New" of
// Logic is such a page, an HTML file with its style sheet and pictures in the program's own folder. Pages of that kind, text with headings, links, pictures
// and a grid, are laid out here with the system's own text and image views: the HTML is read, the style sheets with their part for the dark appearance
// apply, and the web view's delegate hears of the finished load as from WebKit. What a page needs beyond that (scripts, forms, frames, media) is not guessed
// at: such a page goes to WebKit as before, which says that it cannot be loaded. LB_NO_WEB_PAGE=1: none of this. LB_TRACE_WEB_PAGE=1 tells what is done.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define S(name) sel_registerName(name)
#define CLS(name) ((id) objc_getClass(name))
#define SEND(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
static CGRect frameOf(id o, const char *s) { return ((CGRect (*)(id, SEL)) objc_msgSend_stret)(o, S(s)); }
static BOOL tracing(void) { static int on = -1; if (on < 0) on = getenv("LB_TRACE_WEB_PAGE") != NULL; return on; }

// ---------------------------------------------------------------------------------------------- the page's text
// An element is a dictionary (tag, attrs, kids); a kid is an element or a string.
static NSString *entities(NSString *text) {
    if ([text rangeOfString:@"&"].location == NSNotFound) return text;
    NSMutableString *out = [NSMutableString string]; const NSUInteger n = [text length]; NSUInteger i = 0;
    static NSDictionary *names; if (!names) names = [[NSDictionary alloc] initWithObjectsAndKeys:@"&", @"amp", @"<", @"lt", @">", @"gt", @"\"", @"quot", @"'", @"apos", @"\u00a0", @"nbsp", @"\u2013", @"ndash", @"\u2014", @"mdash", @"\u2026", @"hellip", @"\u00a9", @"copy", @"\u2019", @"rsquo", @"\u2018", @"lsquo", @"\u201c", @"ldquo", @"\u201d", @"rdquo", nil];
    while (i < n) {
        const unichar c = [text characterAtIndex:i];
        if (c == '&') {
            const NSRange end = [text rangeOfString:@";" options:0 range:NSMakeRange(i, MIN(n - i, 12))];
            if (end.location != NSNotFound) {
                NSString *name = [text substringWithRange:NSMakeRange(i + 1, end.location - i - 1)], *is = [names objectForKey:name];
                if (!is && [name hasPrefix:@"#"] && [name length] > 1) {
                    const BOOL hex = [name length] > 2 && ([name characterAtIndex:1] | 32) == 'x'; const unsigned long v = strtoul([[name substringFromIndex:hex ? 2 : 1] UTF8String], NULL, hex ? 16 : 10);
                    if (v && v < 0x10000) is = [NSString stringWithFormat:@"%C", (unichar)v]; else if (v < 0x110000 && v) { const unichar two[2] = {(unichar)(0xD7C0 + (v >> 10)), (unichar)(0xDC00 + (v & 0x3FF))}; is = [NSString stringWithCharacters:two length:2]; }
                }
                if (is) { [out appendString:is]; i = end.location + 1; continue; }
            }
        }
        [out appendFormat:@"%C", c]; i++;
    }
    return out;
}
static NSString *trimmed(NSString *s) { return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }
static BOOL among(NSString *tag, const char *list) { NSString *all = [NSString stringWithUTF8String:list]; return [all rangeOfString:[NSString stringWithFormat:@" %@ ", tag]].location != NSNotFound; }
static NSMutableDictionary *element(NSString *tag) {
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:tag, @"tag", [NSMutableDictionary dictionary], @"attrs", [NSMutableArray array], @"kids", nil];
}
// The tree of the page. sheets takes the text of its <style> elements in order, links the style sheets it names.
static NSMutableDictionary *parsed(NSString *html, NSMutableArray *sheets) {
    NSMutableDictionary *root = element(@"root"); NSMutableArray *open = [NSMutableArray arrayWithObject:root]; const NSUInteger n = [html length]; NSUInteger i = 0;
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    while (i < n) {
        const NSRange lt = [html rangeOfString:@"<" options:0 range:NSMakeRange(i, n - i)]; const NSUInteger to = lt.location == NSNotFound ? n : lt.location;
        if (to > i) [[[open lastObject] objectForKey:@"kids"] addObject:entities([html substringWithRange:NSMakeRange(i, to - i)])];
        if (to >= n) break;
        i = to;
        if (i + 4 <= n && [[html substringWithRange:NSMakeRange(i, 4)] isEqual:@"<!--"]) { const NSRange e = [html rangeOfString:@"-->" options:0 range:NSMakeRange(i, n - i)]; i = e.location == NSNotFound ? n : NSMaxRange(e); continue; }
        NSUInteger e = i + 1; unichar quote = 0; // the end of the tag, outside of quotes
        for (; e < n; e++) { const unichar c = [html characterAtIndex:e]; if (quote) { if (c == quote) quote = 0; } else if (c == '"' || c == '\'') quote = c; else if (c == '>') break; }
        if (e >= n) break;
        NSString *inside = [html substringWithRange:NSMakeRange(i + 1, e - i - 1)]; i = e + 1;
        if ([inside hasPrefix:@"!"] || [inside hasPrefix:@"?"]) continue;
        if ([inside hasPrefix:@"/"]) {
            NSString *tag = [trimmed([inside substringFromIndex:1]) lowercaseString];
            for (NSUInteger k = [open count]; k-- > 1;) if ([[[open objectAtIndex:k] objectForKey:@"tag"] isEqual:tag]) { [open removeObjectsInRange:NSMakeRange(k, [open count] - k)]; break; }
            continue;
        }
        const BOOL closed = [inside hasSuffix:@"/"]; if (closed) inside = [inside substringToIndex:[inside length] - 1];
        NSScanner *scan = [NSScanner scannerWithString:inside]; [scan setCharactersToBeSkipped:nil]; NSString *name = nil; if (![scan scanUpToCharactersFromSet:space intoString:&name]) continue;
        name = [name lowercaseString]; NSMutableDictionary *it = element(name), *attrs = [it objectForKey:@"attrs"];
        NSCharacterSet *stop = [NSCharacterSet characterSetWithCharactersInString:@"= \t\r\n"];
        while (![scan isAtEnd]) {
            NSString *key = nil, *value = @""; [scan scanCharactersFromSet:space intoString:NULL]; if (![scan scanUpToCharactersFromSet:stop intoString:&key]) { if (![scan isAtEnd]) [scan setScanLocation:[scan scanLocation] + 1]; continue; }
            [scan scanCharactersFromSet:space intoString:NULL];
            if ([scan scanString:@"=" intoString:NULL]) {
                [scan scanCharactersFromSet:space intoString:NULL]; NSString *q = [scan scanString:@"\"" intoString:NULL] ? @"\"" : [scan scanString:@"'" intoString:NULL] ? @"'" : nil;
                if (q) { if (![scan scanUpToString:q intoString:&value]) value = @""; [scan scanString:q intoString:NULL]; } else [scan scanUpToCharactersFromSet:space intoString:&value];
            }
            [attrs setObject:entities(value) forKey:[key lowercaseString]];
        }
        if ([name isEqual:@"p"] || among(name, " div ul ol h1 h2 h3 h4 h5 h6 p ")) for (NSUInteger k = [open count]; k-- > 1;) if ([[[open objectAtIndex:k] objectForKey:@"tag"] isEqual:@"p"]) { [open removeObjectsInRange:NSMakeRange(k, [open count] - k)]; break; }
        if ([name isEqual:@"li"] && [[[open lastObject] objectForKey:@"tag"] isEqual:@"li"]) [open removeLastObject];
        if ([name isEqual:@"style"] || [name isEqual:@"script"] || [name isEqual:@"title"]) {
            const NSRange end = [html rangeOfString:[NSString stringWithFormat:@"</%@", name] options:NSCaseInsensitiveSearch range:NSMakeRange(i, n - i)]; const NSUInteger at = end.location == NSNotFound ? n : end.location;
            BOOL drawn = NO; for (NSDictionary *o in open) if ([[o objectForKey:@"tag"] isEqual:@"svg"]) drawn = YES; // (a drawing's own style: for its paths)
            if ([name isEqual:@"style"] && !drawn) [sheets addObject:[html substringWithRange:NSMakeRange(i, at - i)]];
            if ([name isEqual:@"script"]) [[[open lastObject] objectForKey:@"kids"] addObject:it];
            i = at; continue;
        }
        if ([name isEqual:@"link"] && [[[attrs objectForKey:@"rel"] lowercaseString] isEqual:@"stylesheet"] && [attrs objectForKey:@"href"]) [sheets addObject:[NSURL URLWithString:[attrs objectForKey:@"href"]] ?: (id)@""];
        [[[open lastObject] objectForKey:@"kids"] addObject:it];
        if (!closed && !among(name, " br img hr meta link input source wbr col embed area base ")) [open addObject:it];
    }
    return root;
}

// ---------------------------------------------------------------------------------------------- style sheets
// Rules in order: {selector, properties, weight}. The parts for the other appearance are left out.
static void readRules(NSString *css, BOOL dark, NSArray *outer, NSMutableArray *rules, NSMutableDictionary *own) {
    const NSUInteger n = [css length]; NSUInteger i = 0;
    while (i < n) {
        NSUInteger e = i; for (; e < n; e++) { const unichar c = [css characterAtIndex:e]; if (c == '{' || c == '}' || c == ';') break; }
        NSString *head = trimmed([css substringWithRange:NSMakeRange(i, e - i)]);
        if (e < n && [css characterAtIndex:e] == '{') {
            NSUInteger k = e + 1; int depth = 1; for (; k < n && depth; k++) { const unichar c = [css characterAtIndex:k]; if (c == '{') depth++; else if (c == '}') depth--; }
            NSString *body = [css substringWithRange:NSMakeRange(e + 1, (depth ? k : k - 1) - e - 1)]; i = k;
            if ([head hasPrefix:@"@"]) {
                if (![head hasPrefix:@"@media"]) continue;
                const BOOL forDark = [head rangeOfString:@"dark"].location != NSNotFound, forLight = [head rangeOfString:@"light"].location != NSNotFound;
                if ((forDark && !dark) || (forLight && dark) || [head rangeOfString:@"print"].location != NSNotFound) continue;
                if (own) readRules(body, dark, outer, rules, own); else readRules(body, dark, nil, rules, nil);
                continue;
            }
            NSMutableDictionary *said = [NSMutableDictionary dictionary]; readRules(body, dark, [head componentsSeparatedByString:@","], rules, said);
            for (NSString *one in [head componentsSeparatedByString:@","]) {
                NSString *selector = trimmed(one); if (![selector length]) continue;
                const NSUInteger dots = [[selector componentsSeparatedByString:@"."] count] - 1 + [[selector componentsSeparatedByString:@"#"] count] - 1;
                [rules addObject:[NSArray arrayWithObjects:selector, said, [NSNumber numberWithUnsignedInteger:dots], nil]];
            }
            continue;
        }
        const NSRange colon = [head rangeOfString:@":"];
        if (own && colon.location != NSNotFound) {
            NSString *value = trimmed([[head substringFromIndex:colon.location + 1] stringByReplacingOccurrencesOfString:@"!important" withString:@""]);
            [own setObject:value forKey:[trimmed([head substringToIndex:colon.location]) lowercaseString]];
            NSMutableArray *order = [own objectForKey:@" order"]; if (!order) { order = [NSMutableArray array]; [own setObject:order forKey:@" order"]; }
            NSString *key = [trimmed([head substringToIndex:colon.location]) lowercaseString]; [order removeObject:key]; [order addObject:key];
        }
        i = e + 1;
    }
}
static NSString *withoutComments(NSString *css) {
    NSMutableString *s = [NSMutableString stringWithString:css];
    for (NSRange a; (a = [s rangeOfString:@"/*"]).location != NSNotFound;) { NSRange b = [s rangeOfString:@"*/" options:0 range:NSMakeRange(a.location, [s length] - a.location)]; [s deleteCharactersInRange:NSMakeRange(a.location, (b.location == NSNotFound ? [s length] : NSMaxRange(b)) - a.location)]; }
    [s replaceOccurrencesOfString:@"*/" withString:@"" options:0 range:NSMakeRange(0, [s length])]; // (the end of a comment that ended before)
    return s;
}
static BOOL fits(NSString *selector, NSDictionary *it) {
    if ([selector rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" >+~["]].location != NSNotFound) return NO; // (no combinations)
    const NSRange colon = [selector rangeOfString:@":"]; if (colon.location != NSNotFound) { if (![[selector substringFromIndex:colon.location] isEqual:@":link"]) return NO; selector = [selector substringToIndex:colon.location]; }
    NSString *tag = [it objectForKey:@"tag"]; NSDictionary *attrs = [it objectForKey:@"attrs"]; NSArray *parts = [selector componentsSeparatedByString:@"."]; NSString *first = [parts objectAtIndex:0];
    const NSRange hash = [first rangeOfString:@"#"]; if (hash.location != NSNotFound) { if (![[first substringFromIndex:hash.location + 1] isEqual:[attrs objectForKey:@"id"]]) return NO; first = [first substringToIndex:hash.location]; }
    if ([first length] && ![first isEqual:@"*"] && ![[first lowercaseString] isEqual:tag]) return NO;
    NSArray *classes = [([attrs objectForKey:@"class"] ?: @"") componentsSeparatedByString:@" "];
    for (NSUInteger i = 1; i < [parts count]; i++) if (![classes containsObject:[parts objectAtIndex:i]]) return NO;
    return YES;
}
// A length in points; em is the size of the text.
static double length(NSString *v, double em, double none) {
    if (!v) return none;
    const double x = strtod([v UTF8String], NULL);
    if ([v hasSuffix:@"em"]) return x * em; if ([v hasSuffix:@"pt"]) return x * 4 / 3; if ([v hasSuffix:@"%"]) return none; if ([v isEqual:@"auto"] || [v isEqual:@"normal"]) return none;
    return x;
}
static id colour(NSString *v) { // an NSColor, or nil for what is not a colour or not to be seen
    double r = 0, g = 0, b = 0, a = 1; if (![v length]) return nil; v = [v lowercaseString];
    static NSDictionary *names; if (!names) names = [[NSDictionary alloc] initWithObjectsAndKeys:@"#000000", @"black", @"#ffffff", @"white", @"#ff0000", @"red", @"#808080", @"gray", @"#808080", @"grey", @"#0000ff", @"blue", nil];
    if ([names objectForKey:v]) v = [names objectForKey:v];
    if ([v hasPrefix:@"#"]) {
        NSString *h = [v substringFromIndex:1]; if ([h length] == 3) h = [NSString stringWithFormat:@"%C%C%C%C%C%C", [h characterAtIndex:0], [h characterAtIndex:0], [h characterAtIndex:1], [h characterAtIndex:1], [h characterAtIndex:2], [h characterAtIndex:2]];
        if ([h length] != 6) return nil; const unsigned long x = strtoul([h UTF8String], NULL, 16); r = (x >> 16 & 255) / 255.; g = (x >> 8 & 255) / 255.; b = (x & 255) / 255.;
    } else if ([v hasPrefix:@"rgb"]) {
        const NSRange p = [v rangeOfString:@"("]; if (p.location == NSNotFound) return nil; NSArray *n = [[v substringFromIndex:p.location + 1] componentsSeparatedByString:@","]; if ([n count] < 3) return nil;
        r = [[n objectAtIndex:0] doubleValue] / 255; g = [[n objectAtIndex:1] doubleValue] / 255; b = [[n objectAtIndex:2] doubleValue] / 255; if ([n count] > 3) a = [[n objectAtIndex:3] doubleValue];
    } else return nil;
    return a > 0 ? SEND(id, double, double, double, double)(CLS("NSColor"), S("colorWithSRGBRed:green:blue:alpha:"), r, g, b, a) : nil;
}
static double weightOf(NSString *v) { if ([v hasPrefix:@"bold"]) return 700; const double w = [v doubleValue]; return w >= 100 ? w : 400; }

typedef struct { double x, y, w, h; } Box;
typedef struct { BOOL dark; NSURL *base; NSArray *rules; id view; double scale; NSMutableArray *links; } Page;

// What holds for an element: what it says itself on what it takes over from its parent.
static NSDictionary *styled(Page *page, NSDictionary *it, NSDictionary *parent) {
    NSMutableDictionary *s = [NSMutableDictionary dictionary]; NSString *tag = [it objectForKey:@"tag"];
    for (NSString *k in [NSArray arrayWithObjects:@"color", @"font-size", @"font-weight", @"line-height", @"text-align", @"fill", nil]) if ([parent objectForKey:k]) [s setObject:[parent objectForKey:k] forKey:k];
    const double em = [[s objectForKey:@"font-size"] doubleValue] ?: 16;
    static const struct { const char *tag; double size; const char *margin; } heads[] = {{"h1", 2, ".67em"}, {"h2", 1.5, ".83em"}, {"h3", 1.17, "1em"}, {"h4", 1, "1.33em"}, {"h5", .83, "1.67em"}, {"h6", .67, "2.33em"}};
    for (int i = 0; i < 6; i++) if ([tag isEqual:[NSString stringWithUTF8String:heads[i].tag]]) { [s setObject:@"700" forKey:@"font-weight"]; [s setObject:[NSString stringWithFormat:@"%g", em * heads[i].size] forKey:@"font-size"]; [s setObject:[NSString stringWithUTF8String:heads[i].margin] forKey:@"margin-top"]; [s setObject:[NSString stringWithUTF8String:heads[i].margin] forKey:@"margin-bottom"]; }
    if (among(tag, " p ul ol ")) { [s setObject:@"1em" forKey:@"margin-top"]; [s setObject:@"1em" forKey:@"margin-bottom"]; }
    if (among(tag, " b strong th ")) [s setObject:@"700" forKey:@"font-weight"];
    if ([tag isEqual:@"body"]) for (NSString *k in [NSArray arrayWithObjects:@"margin-top", @"margin-right", @"margin-bottom", @"margin-left", nil]) [s setObject:@"8px" forKey:k];
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger weight = 0; weight < 4; weight++) for (NSArray *rule in page->rules) if (MIN([[rule objectAtIndex:2] unsignedIntegerValue], 3) == weight && fits([rule objectAtIndex:0], it)) [all addObject:[rule objectAtIndex:1]];
    if ([[it objectForKey:@"attrs"] objectForKey:@"style"]) { NSMutableDictionary *own = [NSMutableDictionary dictionary]; readRules([[[it objectForKey:@"attrs"] objectForKey:@"style"] stringByAppendingString:@";"], page->dark, nil, nil, own); [all addObject:own]; }
    for (NSDictionary *said in all) for (NSString *key in [said objectForKey:@" order"]) {
        NSString *v = [said objectForKey:key];
        if ([key isEqual:@"margin"] || [key isEqual:@"padding"]) {
            NSMutableArray *p = [NSMutableArray array]; for (NSString *one in [v componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) if ([one length]) [p addObject:one];
            const NSUInteger n = [p count]; if (!n || n > 4) continue; static const int which[5][4] = {{0}, {0, 0, 0, 0}, {0, 1, 0, 1}, {0, 1, 2, 1}, {0, 1, 2, 3}}; static NSString *const sides[] = {@"top", @"right", @"bottom", @"left"};
            for (int k = 0; k < 4; k++) [s setObject:[p objectAtIndex:which[n][k]] forKey:[NSString stringWithFormat:@"%@-%@", key, sides[k]]];
        } else if ([key isEqual:@"font"]) { // [weight] size[/line] family
            [s setObject:@"400" forKey:@"font-weight"]; [s removeObjectForKey:@"line-height"];
            for (NSString *one in [v componentsSeparatedByString:@" "]) {
                NSArray *two = [one componentsSeparatedByString:@"/"]; NSString *size = [two objectAtIndex:0];
                if ([size hasSuffix:@"px"] || [size hasSuffix:@"pt"] || [size hasSuffix:@"em"]) { [s setObject:[NSString stringWithFormat:@"%g", length(size, em, em)] forKey:@"font-size"]; if ([two count] > 1) [s setObject:[two objectAtIndex:1] forKey:@"line-height"]; break; }
                if ([size isEqual:@"bold"] || [size doubleValue] >= 100) [s setObject:[NSString stringWithFormat:@"%g", weightOf(size)] forKey:@"font-weight"];
            }
        } else if ([key isEqual:@"font-size"]) [s setObject:[NSString stringWithFormat:@"%g", [v hasSuffix:@"%"] ? em * [v doubleValue] / 100 : length(v, em, em)] forKey:key];
        else if ([key isEqual:@"font-weight"]) [s setObject:[NSString stringWithFormat:@"%g", weightOf(v)] forKey:key];
        else if ([key isEqual:@"background"]) [s setObject:v forKey:@"background-color"];
        else if ([key isEqual:@"grid-gap"] || [key isEqual:@"gap"]) { [s setObject:v forKey:@"row-gap"]; [s setObject:v forKey:@"column-gap"]; }
        else if ([key hasPrefix:@"grid-row-gap"]) [s setObject:v forKey:@"row-gap"]; else if ([key hasPrefix:@"grid-column-gap"]) [s setObject:v forKey:@"column-gap"];
        else [s setObject:v forKey:key];
    }
    return s;
}

// ---------------------------------------------------------------------------------------------- views
static id fontOf(NSDictionary *s) {
    const double w = [[s objectForKey:@"font-weight"] doubleValue] ?: 400, size = [[s objectForKey:@"font-size"] doubleValue] ?: 16;
    return SEND(id, double, double)(CLS("NSFont"), S("systemFontOfSize:weight:"), size, w >= 800 ? .56 : w >= 700 ? .4 : w >= 600 ? .3 : w >= 500 ? .23 : w >= 400 ? 0 : -.4);
}
static id paragraph(NSDictionary *s) {
    id p = [SEND(id)(SEND(id)(CLS("NSMutableParagraphStyle"), S("alloc")), S("init")) autorelease]; const double em = [[s objectForKey:@"font-size"] doubleValue] ?: 16; NSString *v = [s objectForKey:@"line-height"];
    double line = v ? length(v, em, 0) : 0; if (v && line > 0 && line < 5 && ![v hasSuffix:@"px"]) line *= em; // (a plain number: times the size)
    if (line > 0) { SEND(void, double)(p, S("setMinimumLineHeight:"), line); SEND(void, double)(p, S("setMaximumLineHeight:"), line); }
    NSString *align = [s objectForKey:@"text-align"]; SEND(void, long)(p, S("setAlignment:"), [align isEqual:@"center"] ? 1 : [align isEqual:@"right"] ? 2 : 0);
    return p;
}
static void addText(NSMutableAttributedString *out, NSString *text, NSDictionary *s) {
    // White space becomes one space, none at the start of a line.
    NSMutableString *t = [NSMutableString string]; const NSUInteger n = [text length]; const unichar before = [out length] ? [[out string] characterAtIndex:[out length] - 1] : '\n'; BOOL gap = before == ' ' || before == '\n';
    for (NSUInteger i = 0; i < n; i++) { const unichar c = [text characterAtIndex:i]; if (c == ' ' || c == '\n' || c == '\t' || c == '\r') { if (!gap) [t appendString:@" "]; gap = YES; } else { [t appendFormat:@"%C", c]; gap = NO; } }
    if (![t length]) return;
    NSMutableDictionary *a = [NSMutableDictionary dictionaryWithObjectsAndKeys:fontOf(s), @"NSFont", paragraph(s), @"NSParagraphStyle", nil]; id c = colour([s objectForKey:@"color"]) ?: SEND(id)(CLS("NSColor"), S("labelColor")); [a setObject:c forKey:@"NSColor"];
    [out appendAttributedString:[[[NSAttributedString alloc] initWithString:t attributes:a] autorelease]];
}
static id labelFor(NSAttributedString *text) {
    id f = [SEND(id, CGRect)(SEND(id)(CLS("NSTextField"), S("alloc")), S("initWithFrame:"), CGRectMake(0, 0, 100, 20)) autorelease];
    SEND(void, signed char)(f, S("setBezeled:"), 0); SEND(void, signed char)(f, S("setBordered:"), 0); SEND(void, signed char)(f, S("setDrawsBackground:"), 0); SEND(void, signed char)(f, S("setEditable:"), 0); SEND(void, signed char)(f, S("setSelectable:"), 0);
    id cell = SEND(id)(f, S("cell")); SEND(void, signed char)(cell, S("setWraps:"), 1); SEND(void, long)(cell, S("setLineBreakMode:"), 0); SEND(void, id)(f, S("setAttributedStringValue:"), text);
    return f;
}
static CGSize sizeIn(id label, double width) { return SEND(CGSize, CGRect)(SEND(id)(label, S("cell")), S("cellSizeForBounds:"), CGRectMake(0, 0, width, 100000)); }
static void put(id parent, id view, CGRect at) { SEND(void, CGRect)(view, S("setFrame:"), at); SEND(void, id)(parent, S("addSubview:"), view); }

// The picture an <img> or <picture> shows: that for the appearance and the scale of the display.
static NSURL *nearest(Page *page, NSString *src, NSString *set, double *factor) {
    double best = 1; NSString *name = src;
    for (NSString *one in [set componentsSeparatedByString:@","]) {
        NSArray *p = [trimmed(one) componentsSeparatedByString:@" "]; const double k = [p count] > 1 ? [[p lastObject] doubleValue] : 1; if (![[p objectAtIndex:0] length] || k <= 0) continue;
        if (!name || (best < page->scale && k > best) || (k >= page->scale && k < best)) { best = k; name = [p objectAtIndex:0]; }
    }
    *factor = best; NSString *plain = [name stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
    NSURL *url = name ? [[NSURL URLWithString:plain relativeToURL:page->base] absoluteURL] : nil; return [url isFileURL] ? url : nil;
}
static NSDictionary *firstOf(NSDictionary *it, NSString *tag) {
    for (id kid in [it objectForKey:@"kids"]) if ([kid isKindOfClass:[NSDictionary class]]) { if ([[kid objectForKey:@"tag"] isEqual:tag]) return kid; NSDictionary *in = firstOf(kid, tag); if (in) return in; }
    return nil;
}
static id imageFor(Page *page, NSDictionary *it, CGSize *size) {
    NSDictionary *img = [[it objectForKey:@"tag"] isEqual:@"img"] ? it : firstOf(it, @"img"), *attrs = [img objectForKey:@"attrs"]; NSString *src = [attrs objectForKey:@"src"], *set = [attrs objectForKey:@"srcset"];
    if ([[it objectForKey:@"tag"] isEqual:@"picture"]) for (id kid in [it objectForKey:@"kids"]) if ([kid isKindOfClass:[NSDictionary class]] && [[kid objectForKey:@"tag"] isEqual:@"source"]) {
        NSDictionary *a = [kid objectForKey:@"attrs"]; NSString *media = [a objectForKey:@"media"]; const BOOL forDark = [media rangeOfString:@"dark"].length > 0, forLight = [media rangeOfString:@"light"].length > 0;
        if (media && !(forDark && page->dark) && !(forLight && !page->dark)) continue;
        src = [a objectForKey:@"src"] ?: src; set = [a objectForKey:@"srcset"]; break;
    }
    double factor = 1; NSURL *url = nearest(page, src, set, &factor); NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil; id rep = data ? SEND(id, id)(CLS("NSBitmapImageRep"), S("imageRepWithData:"), data) : nil;
    if (!rep) { if (tracing()) fprintf(stderr, "LB_WEB_PAGE no picture %s\n", [[url path] UTF8String]); return nil; }
    CGSize s = {SEND(long)(rep, S("pixelsWide")) / factor, SEND(long)(rep, S("pixelsHigh")) / factor}; const double w = length([attrs objectForKey:@"width"], 16, 0), h = length([attrs objectForKey:@"height"], 16, 0);
    if (w > 0 && h > 0) s = CGSizeMake(w, h); else if (w > 0) s = CGSizeMake(w, s.height * w / s.width); else if (h > 0) s = CGSizeMake(s.width * h / s.height, h);
    SEND(void, CGSize)(rep, S("setSize:"), s); id image = [SEND(id, CGSize)(SEND(id)(CLS("NSImage"), S("alloc")), S("initWithSize:"), s) autorelease]; SEND(void, id)(image, S("addRepresentation:"), rep);
    id view = [SEND(id, CGRect)(SEND(id)(CLS("NSImageView"), S("alloc")), S("initWithFrame:"), CGRectMake(0, 0, s.width, s.height)) autorelease]; SEND(void, long)(view, S("setImageScaling:"), 1); SEND(void, id)(view, S("setImage:"), image);
    *size = s; return view;
}

// A drawing inside of the text, of filled paths: a view of its own class that keeps them.
static char kPath, kColour, kTarget;
static CGMutablePathRef pathOf(NSString *d) {
    CGMutablePathRef p = CGPathCreateMutable(); const char *c = [d UTF8String]; char op = 0; double v[6], x = 0, y = 0;
    while (c && *c) {
        while (*c == ' ' || *c == ',' || *c == '\n' || *c == '\t' || *c == '\r') c++;
        if (!*c) break;
        if ((*c >= 'A' && *c <= 'Z') || (*c >= 'a' && *c <= 'z')) { op = *c++; if (op == 'Z' || op == 'z') { CGPathCloseSubpath(p); continue; } }
        const int n = strchr("MLml", op) ? 2 : strchr("Cc", op) ? 6 : strchr("HhVv", op) ? 1 : 0; if (!op || !n) { CGPathRelease(p); return NULL; } // (arcs and the like)
        for (int i = 0; i < n; i++) { while (*c == ' ' || *c == ',' || *c == '\n') c++; char *e; v[i] = strtod(c, &e); if (e == c) { CGPathRelease(p); return NULL; } c = e; }
        const double ox = op >= 'a' ? x : 0, oy = op >= 'a' ? y : 0;
        switch (op | 32) {
        case 'm': x = v[0] + ox; y = v[1] + oy; CGPathMoveToPoint(p, NULL, x, y); op = op == 'm' ? 'l' : 'L'; break;
        case 'l': x = v[0] + ox; y = v[1] + oy; CGPathAddLineToPoint(p, NULL, x, y); break;
        case 'h': x = v[0] + ox; CGPathAddLineToPoint(p, NULL, x, y); break;
        case 'v': y = v[0] + oy; CGPathAddLineToPoint(p, NULL, x, y); break;
        case 'c': CGPathAddCurveToPoint(p, NULL, v[0] + ox, v[1] + oy, v[2] + ox, v[3] + oy, v[4] + ox, v[5] + oy); x = v[4] + ox; y = v[5] + oy; break;
        }
    }
    return p;
}
static signed char yes(id self, SEL cmd) { return 1; }
static CGContextRef current(void) { return SEND(CGContextRef)(SEND(id)(CLS("NSGraphicsContext"), S("currentContext")), S("CGContext")); }
static void drawIcon(id self, SEL cmd, CGRect dirty) {
    CGContextRef c = current(); id path = objc_getAssociatedObject(self, &kPath), fill = objc_getAssociatedObject(self, &kColour); if (!c || !path) return;
    SEND(void)(fill ?: SEND(id)(CLS("NSColor"), S("labelColor")), S("set")); CGContextAddPath(c, (CGPathRef)path); CGContextFillPath(c);
}
static void openTarget(id self) {
    NSURL *url = objc_getAssociatedObject(self, &kTarget); id web = nil; for (id v = self; v && !web; v = SEND(id)(v, S("superview"))) if ([v isKindOfClass:CLS("WKWebView")]) web = v;
    if (tracing()) fprintf(stderr, "LB_WEB_PAGE link %s\n", [[url absoluteString] UTF8String]);
    if (url && web) SEND(signed char, id)(SEND(id)(CLS("NSWorkspace"), S("sharedWorkspace")), S("openURL:"), url);
}
static void linkDown(id self, SEL cmd, id event) {}
static void linkUp(id self, SEL cmd, id event) {
    const CGPoint p = SEND(CGPoint, CGPoint, id)(self, S("convertPoint:fromView:"), SEND(CGPoint)(event, S("locationInWindow")), nil); if (CGRectContainsPoint(frameOf(self, "bounds"), p)) openTarget(self);
}
static id linkHit(id self, SEL cmd, CGPoint p) { return CGRectContainsPoint(frameOf(self, "frame"), p) ? self : nil; } // (its text does not take the click)
static void linkCursor(id self, SEL cmd) { SEND(void, CGRect, id)(self, S("addCursorRect:cursor:"), frameOf(self, "bounds"), SEND(id)(CLS("NSCursor"), S("pointingHandCursor"))); }
static void relaid(id self);
static void pageSized(id self, SEL cmd, CGSize size) {
    struct objc_super up = {self, class_getSuperclass(objc_getClass("LBWebPage"))}; const CGSize old = frameOf(self, "frame").size; ((void (*)(struct objc_super *, SEL, CGSize)) objc_msgSendSuper)(&up, cmd, size);
    if (old.width != size.width) relaid(self);
}
static void pageLooks(id self, SEL cmd) { relaid(self); }
// The bar over the page: only the part that is taken hold of, light on dark pages and dark on light ones.
static void drawBar(id self, SEL cmd, CGRect dirty) {
    const CGRect knob = ((CGRect (*)(id, SEL, unsigned long)) objc_msgSend_stret)(self, S("rectForPart:"), 2); CGContextRef c = current(); if (!c || knob.size.height < 12 || !SEND(signed char)(self, S("isEnabled"))) return;
    CGMutablePathRef p = CGPathCreateMutable(); CGPathAddRoundedRect(p, NULL, CGRectMake(CGRectGetMaxX(knob) - 9, knob.origin.y + 2, 6, knob.size.height - 4), 3, 3);
    SEND(void)(SEND(id, double)(SEND(id)(CLS("NSColor"), S("labelColor")), S("colorWithAlphaComponent:"), .4), S("set")); CGContextAddPath(c, p); CGContextFillPath(c); CGPathRelease(p);
}
// What is turned over something the program laid over the page comes up to the web view, and the page scrolls all the same.
static char kPage;
static void (*sWheel)(id, SEL, id);
static void webWheel(id self, SEL cmd, id event) {
    static BOOL inside; NSArray *in = SEND(id)(objc_getAssociatedObject(self, &kPage), S("subviews"));
    if (inside || ![in count]) { struct objc_super up = {self, class_getSuperclass(objc_getClass("WKWebView"))}; if (sWheel) sWheel(self, cmd, event); else ((void (*)(struct objc_super *, SEL, id)) objc_msgSendSuper)(&up, cmd, event); return; }
    inside = YES; SEND(void, id)([in objectAtIndex:0], cmd, event); inside = NO; // (at its end it comes up again)
}
static Class made(const char *name, const char *super) { Class c = objc_allocateClassPair(objc_getClass(super), name, 0); return c; }
static void classes(void) {
    if (objc_getClass("LBWebPage")) return;
    Class c = made("LBWebFlow", "NSView"); class_addMethod(c, S("isFlipped"), (IMP)yes, "c@:"); objc_registerClassPair(c);
    c = made("LBWebIcon", "NSView"); class_addMethod(c, S("isFlipped"), (IMP)yes, "c@:"); class_addMethod(c, S("drawRect:"), (IMP)drawIcon, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}"); objc_registerClassPair(c);
    c = made("LBWebLink", "NSView"); class_addMethod(c, S("isFlipped"), (IMP)yes, "c@:"); class_addMethod(c, S("mouseDown:"), (IMP)linkDown, "v@:@"); class_addMethod(c, S("mouseUp:"), (IMP)linkUp, "v@:@");
    class_addMethod(c, S("hitTest:"), (IMP)linkHit, "@@:{CGPoint=dd}"); class_addMethod(c, S("resetCursorRects"), (IMP)linkCursor, "v@:"); objc_registerClassPair(c);
    c = made("LBWebScroller", "NSScroller"); class_addMethod(c, S("drawRect:"), (IMP)drawBar, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}"); objc_registerClassPair(c);
    c = made("LBWebPage", "NSView"); class_addMethod(c, S("isFlipped"), (IMP)yes, "c@:"); class_addMethod(c, S("setFrameSize:"), (IMP)pageSized, "v@:{CGSize=dd}"); class_addMethod(c, S("viewDidChangeEffectiveAppearance"), (IMP)pageLooks, "v@:"); objc_registerClassPair(c);
}
static id viewOf(const char *name, CGRect at) { return [SEND(id, CGRect)(SEND(id)(CLS(name), S("alloc")), S("initWithFrame:"), at) autorelease]; }

// ---------------------------------------------------------------------------------------------- layout
static BOOL isBlock(NSDictionary *it) { return among([it objectForKey:@"tag"], " div p h1 h2 h3 h4 h5 h6 ul ol li section article header footer main hr table body center blockquote "); }
static void collect(Page *page, NSDictionary *it, NSDictionary *s, NSMutableAttributedString *text, NSMutableArray *icons) { // the text of an element and what is inside of it
    for (id kid in [it objectForKey:@"kids"]) {
        if ([kid isKindOfClass:[NSString class]]) { addText(text, kid, s); continue; }
        NSString *tag = [kid objectForKey:@"tag"];
        if ([tag isEqual:@"br"]) addText(text, @"\u2028", s); else if ([tag isEqual:@"svg"]) [icons addObject:kid]; else collect(page, kid, styled(page, kid, s), text, icons);
    }
}
static id iconFor(Page *page, NSDictionary *svg, NSDictionary *s, CGSize *size) {
    NSDictionary *a = [svg objectForKey:@"attrs"]; NSString *d = [[firstOf(svg, @"path") objectForKey:@"attrs"] objectForKey:@"d"]; CGMutablePathRef p = d ? pathOf(d) : NULL; if (!p) return nil;
    const double w = length([a objectForKey:@"width"], 16, 16), h = length([a objectForKey:@"height"], 16, 16); double box[4] = {0, 0, w, h}; int n = 0;
    for (NSString *one in [[a objectForKey:@"viewbox"] componentsSeparatedByString:@" "]) if ([one length] && n < 4) box[n++] = [one doubleValue];
    const double k = box[2] > 0 && box[3] > 0 ? MIN(w / box[2], h / box[3]) : 1; CGAffineTransform t = CGAffineTransformMake(k, 0, 0, k, (w - box[2] * k) / 2 - box[0] * k, (h - box[3] * k) / 2 - box[1] * k);
    CGPathRef q = CGPathCreateCopyByTransformingPath(p, &t); CGPathRelease(p); id view = viewOf("LBWebIcon", CGRectMake(0, 0, w, h)); NSDictionary *own = styled(page, svg, s);
    objc_setAssociatedObject(view, &kPath, (id)q, OBJC_ASSOCIATION_RETAIN); CGPathRelease(q); objc_setAssociatedObject(view, &kColour, colour([own objectForKey:@"fill"]) ?: colour([own objectForKey:@"color"]), OBJC_ASSOCIATION_RETAIN); *size = CGSizeMake(w, h); return view;
}
// A run of text, links and pictures at (x, y) in a width; how high it is.
static double inlined(Page *page, NSArray *run, NSDictionary *s, id parent, double x, double y, double w) {
    double top = y; NSMutableAttributedString *text = [[[NSMutableAttributedString alloc] init] autorelease]; NSMutableArray *icons = [NSMutableArray array]; NSURL *target = nil; BOOL other = NO;
    for (id one in run) {
        if ([one isKindOfClass:[NSString class]]) { const NSUInteger was = [text length]; addText(text, one, s); if ([text length] > was && [trimmed(one) length]) other = YES; continue; }
        NSString *tag = [one objectForKey:@"tag"];
        if (among(tag, " img picture ")) { CGSize size = {0, 0}; id v = imageFor(page, one, &size); if (v) { put(parent, v, CGRectMake(x, y, size.width, size.height)); y += size.height; } continue; }
        if ([tag isEqual:@"br"]) { if ([text length]) addText(text, @"\u2028", s); else y += length([s objectForKey:@"line-height"], 16, [[s objectForKey:@"font-size"] doubleValue] * 1.2); continue; }
        if ([tag isEqual:@"svg"]) { [icons addObject:one]; continue; }
        NSString *href = [tag isEqual:@"a"] ? [[one objectForKey:@"attrs"] objectForKey:@"href"] : nil; if (href && !target) target = [[NSURL URLWithString:href relativeToURL:page->base] absoluteURL]; else other = YES;
        collect(page, one, styled(page, one, s), text, icons);
    }
    while ([text length]) { const unichar c = [[text string] characterAtIndex:[text length] - 1]; if (c != ' ' && c != 0x2028) break; [text deleteCharactersInRange:NSMakeRange([text length] - 1, 1)]; }
    if (![text length]) return y - top;
    id label = labelFor(text); const CGSize one = sizeIn(label, 100000), size = sizeIn(label, w + 4); id where = parent; double ax = x, ay = y;
    if (target && !other) { // the whole run is a link: a view of its own takes the click
        double more = 0; for (NSDictionary *svg in icons) more += length([[svg objectForKey:@"attrs"] objectForKey:@"width"], 16, 16) + 4;
        where = viewOf("LBWebLink", CGRectZero); objc_setAssociatedObject(where, &kTarget, target, OBJC_ASSOCIATION_RETAIN); put(parent, where, CGRectMake(x, y, MIN(w, one.width - 4 + more), size.height)); ax = ay = 0;
    }
    put(where, label, CGRectMake(ax - 2, ay, MIN(w + 4, MAX(size.width, one.width > w + 4 ? w + 4 : one.width) + 1), size.height)); // (a text field keeps two points free at its sides)
    if (one.width <= w + 4) { double at = ax + one.width - 4 + 4; for (NSDictionary *svg in icons) { CGSize is; id v = iconFor(page, svg, s, &is); if (v) { put(where, v, CGRectMake(at, ay + (size.height - is.height) / 2, is.width, is.height)); at += is.width + 4; } } }
    return y + size.height - top;
}
static double block(Page *page, NSDictionary *it, NSDictionary *s, id parent, double x, double y, double w);
static double sideOf(NSDictionary *s, NSString *what, NSString *side) { return length([s objectForKey:[NSString stringWithFormat:@"%@-%@", what, side]], [[s objectForKey:@"font-size"] doubleValue] ?: 16, 0); }
// What an element holds, one below the other. Margins of neighbours fall together.
static double flow(Page *page, NSDictionary *it, NSDictionary *s, id parent, double x, double y, double w) {
    const double top = y; NSMutableArray *run = [NSMutableArray array]; double below = 0;
    for (id kid in [[it objectForKey:@"kids"] arrayByAddingObject:[NSNull null]]) {
        const BOOL end = kid == (id)[NSNull null], element = !end && [kid isKindOfClass:[NSDictionary class]];
        if (element && [[kid objectForKey:@"tag"] isEqual:@"head"]) continue;
        if (!end && !(element && isBlock(kid))) { [run addObject:kid]; continue; }
        const double high = [run count] ? inlined(page, run, s, parent, x, y + below, w) : 0; [run removeAllObjects]; if (high > 0) { y += below + high; below = 0; }
        if (end) break;
        NSDictionary *own = styled(page, kid, s); if ([[own objectForKey:@"display"] isEqual:@"none"]) continue;
        const double before = sideOf(own, @"margin", @"top"), left = sideOf(own, @"margin", @"left"), right = sideOf(own, @"margin", @"right");
        y += (before < 0 ? below + before : MAX(below, before)); y += block(page, kid, own, parent, x + left, y, w - left - right); below = sideOf(own, @"margin", @"bottom");
    }
    return y + MAX(below, 0) - top;
}
static double grid(Page *page, NSDictionary *it, NSDictionary *s, id parent, double x, double y, double w) {
    double cols[12], shares = 0, taken = 0, xs[13]; int n = 0; BOOL share[12]; const double em = [[s objectForKey:@"font-size"] doubleValue] ?: 16, gapX = length([s objectForKey:@"column-gap"], em, 0), gapY = length([s objectForKey:@"row-gap"], em, 0);
    for (NSString *one in [[s objectForKey:@"grid-template-columns"] componentsSeparatedByString:@" "]) if ([one length] && n < 12) { share[n] = [one hasSuffix:@"fr"]; cols[n] = share[n] ? [one doubleValue] : length(one, em, 0); if (share[n]) shares += cols[n]; else taken += cols[n]; n++; }
    if (!n) return flow(page, it, s, parent, x, y, w);
    const double room = MAX(0, w - taken - gapX * (n - 1)); xs[0] = x; for (int i = 0; i < n; i++) { if (share[i]) cols[i] = room * cols[i] / shares; xs[i + 1] = xs[i] + cols[i] + gapX; }
    NSMutableArray *cells = [NSMutableArray array]; int next = 0, rows = 0; // {row, column, element, style}
    for (id kid in [it objectForKey:@"kids"]) if ([kid isKindOfClass:[NSDictionary class]]) {
        NSDictionary *own = styled(page, kid, s); int row = next / n, col = next % n; NSArray *area = [[own objectForKey:@"grid-area"] componentsSeparatedByString:@"/"];
        if ([area count] >= 2) { row = [[area objectAtIndex:0] intValue] - 1; col = [[area objectAtIndex:1] intValue] - 1; } if (row < 0 || col < 0 || col >= n || row > 200) continue;
        next = row * n + col + 1; rows = MAX(rows, row + 1); [cells addObject:[NSArray arrayWithObjects:[NSNumber numberWithInt:row], [NSNumber numberWithInt:col], kid, own, nil]];
    }
    const double top = y;
    for (int row = 0; row < rows; row++) { double high = 0; for (NSArray *c in cells) if ([[c objectAtIndex:0] intValue] == row) { const int col = [[c objectAtIndex:1] intValue]; high = MAX(high, block(page, [c objectAtIndex:2], [c objectAtIndex:3], parent, xs[col], y, cols[col])); } y += high + (row + 1 < rows ? gapY : 0); }
    return y - top;
}
static double block(Page *page, NSDictionary *it, NSDictionary *s, id parent, double x, double y, double w) {
    double edge = 0; NSString *border = [s objectForKey:@"border"]; if (border && ![border hasPrefix:@"none"]) edge = length([[border componentsSeparatedByString:@" "] objectAtIndex:0], 16, 0);
    const double l = sideOf(s, @"padding", @"left") + edge, r = sideOf(s, @"padding", @"right") + edge, t = sideOf(s, @"padding", @"top") + edge, b = sideOf(s, @"padding", @"bottom") + edge, given = length([s objectForKey:@"height"], 16, -1), wide = length([s objectForKey:@"width"], 16, -1);
    if (wide >= 0) w = MIN(w, wide + l + r); const double h = [[s objectForKey:@"display"] isEqual:@"grid"] ? grid(page, it, s, parent, x + l, y + t, w - l - r) : flow(page, it, s, parent, x + l, y + t, w - l - r), all = (given >= 0 ? given : h) + t + b;
    id fill = [[it objectForKey:@"tag"] isEqual:@"body"] ? nil : colour([s objectForKey:@"background-color"]);
    if (fill && all > 0) { // (behind what it holds)
        id back = viewOf("LBWebIcon", CGRectZero); const double round = MIN(length([s objectForKey:@"border-radius"], 16, 0), MIN(w, all) / 2); CGMutablePathRef p = CGPathCreateMutable(); CGPathAddRoundedRect(p, NULL, CGRectMake(0, 0, w, all), round, round);
        objc_setAssociatedObject(back, &kPath, (id)p, OBJC_ASSOCIATION_RETAIN); CGPathRelease(p); objc_setAssociatedObject(back, &kColour, fill, OBJC_ASSOCIATION_RETAIN); SEND(void, CGRect)(back, S("setFrame:"), CGRectMake(x, y, w, all)); SEND(void, id, long, id)(parent, S("addSubview:positioned:relativeTo:"), back, -1, nil);
    }
    return all;
}

// ---------------------------------------------------------------------------------------------- the web view
static char kTree, kSheets, kBase;
static BOOL isDark(id view) {
    id name = SEND(id)(SEND(id)(view, S("effectiveAppearance")) ?: SEND(id)(SEND(id)(CLS("NSApplication"), S("sharedApplication")), S("effectiveAppearance")), S("name"));
    return [name isKindOfClass:[NSString class]] && [name rangeOfString:@"Dark"].location != NSNotFound;
}
static void relaid(id self) {
    NSDictionary *tree = objc_getAssociatedObject(self, &kTree); NSArray *sheets = objc_getAssociatedObject(self, &kSheets); if (!tree) return;
    @autoreleasepool {
        const CGSize size = frameOf(self, "bounds").size; id window = SEND(id)(self, S("window")), web = SEND(id)(self, S("superview")); NSMutableArray *rules = [NSMutableArray array];
        Page page = {isDark(self), objc_getAssociatedObject(self, &kBase), rules, self, window ? SEND(double)(window, S("backingScaleFactor")) : 2, nil}; for (NSString *css in sheets) readRules(withoutComments(css), page.dark, nil, rules, nil);
        for (id old in [[SEND(id)(self, S("subviews")) copy] autorelease]) SEND(void)(old, S("removeFromSuperview"));
        NSDictionary *body = firstOf(tree, @"body") ?: tree, *plain = [NSDictionary dictionaryWithObjectsAndKeys:@"16", @"font-size", @"400", @"font-weight", page.dark ? @"#ffffff" : @"#000000", @"color", nil], *s = styled(&page, body, plain);
        id scroll = viewOf("NSScrollView", CGRectMake(0, 0, size.width, size.height)), sheet = viewOf("LBWebFlow", CGRectMake(0, 0, size.width, size.height));
        SEND(void, id)(scroll, S("setVerticalScroller:"), viewOf("LBWebScroller", CGRectMake(0, 0, 16, size.height))); SEND(void, signed char)(scroll, S("setHasVerticalScroller:"), 1); SEND(void, signed char)(scroll, S("setAutohidesScrollers:"), 1); SEND(void, long)(scroll, S("setBorderType:"), 0); if ([scroll respondsToSelector:S("setScrollerStyle:")]) SEND(void, long)(scroll, S("setScrollerStyle:"), 1); // (over the page, as WebKit's)
        SEND(void, unsigned long)(scroll, S("setAutoresizingMask:"), 18);
        const BOOL paints = ![web respondsToSelector:S("drawsBackground")] || SEND(signed char)(web, S("drawsBackground")); id ground = paints ? (colour([s objectForKey:@"background-color"]) ?: SEND(id)(CLS("NSColor"), page.dark ? S("blackColor") : S("whiteColor"))) : nil;
        SEND(void, signed char)(scroll, S("setDrawsBackground:"), ground != nil); if (ground) SEND(void, id)(scroll, S("setBackgroundColor:"), ground);
        const double top = sideOf(s, @"margin", @"top"), left = sideOf(s, @"margin", @"left"), right = sideOf(s, @"margin", @"right"), high = top + block(&page, body, s, sheet, left, top, size.width - left - right) + sideOf(s, @"margin", @"bottom");
        SEND(void, CGSize)(sheet, S("setFrameSize:"), CGSizeMake(size.width, MAX(size.height, high))); SEND(void, id)(scroll, S("setDocumentView:"), sheet); SEND(void, id)(self, S("addSubview:"), scroll);
        if (tracing()) fprintf(stderr, "LB_WEB_PAGE laid out in %.0f x %.0f, %s, %.0f high, scale %.2f\n", size.width, size.height, page.dark ? "dark" : "light", high, page.scale);
    }
}
static BOOL plainPage(NSDictionary *it) { // only what is laid out here
    for (id kid in [it objectForKey:@"kids"]) if ([kid isKindOfClass:[NSDictionary class]]) {
        if (among([kid objectForKey:@"tag"], " script form input textarea select button iframe frame frameset object embed video audio canvas table marquee ")) { if (tracing()) fprintf(stderr, "LB_WEB_PAGE left to WebKit: <%s>\n", [[kid objectForKey:@"tag"] UTF8String]); return NO; }
        if (![[kid objectForKey:@"tag"] isEqual:@"svg"] && !plainPage(kid)) return NO;
    }
    return YES;
}
static NSString *textOf(NSURL *url) { NSData *d = [url isFileURL] ? [NSData dataWithContentsOfURL:url] : nil; return d ? ([[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] ?: [[[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] autorelease]) : nil; }
static BOOL show(id web, NSString *html, NSURL *base) {
    NSMutableArray *found = [NSMutableArray array], *sheets = [NSMutableArray array]; NSDictionary *tree = parsed(html, found); if (!plainPage(tree)) return NO;
    for (id one in found) { NSString *css = [one isKindOfClass:[NSURL class]] ? textOf([[NSURL URLWithString:[one relativeString] relativeToURL:base] absoluteURL]) : one; if (css) [sheets addObject:css]; }
    classes(); SEND(void)(objc_getAssociatedObject(web, &kPage), S("removeFromSuperview")); const CGSize size = frameOf(web, "bounds").size; id page = viewOf("LBWebPage", CGRectMake(0, 0, size.width, size.height));
    objc_setAssociatedObject(page, &kTree, tree, OBJC_ASSOCIATION_RETAIN); objc_setAssociatedObject(page, &kSheets, sheets, OBJC_ASSOCIATION_RETAIN); objc_setAssociatedObject(page, &kBase, base, OBJC_ASSOCIATION_RETAIN);
    SEND(void, unsigned long)(page, S("setAutoresizingMask:"), 18); objc_setAssociatedObject(web, &kPage, page, OBJC_ASSOCIATION_RETAIN); SEND(void, id, long, id)(web, S("addSubview:positioned:relativeTo:"), page, -1, nil); relaid(page); // (below what the program itself laid over the page)
    return YES;
}
static id finished(id web) { // the navigation, and its delegate hears of it as from WebKit, after this turn
    Class kind = objc_getClass("WKNavigation"); id navigation = kind ? [SEND(id)(SEND(id)((id)kind, S("alloc")), S("init")) autorelease] : nil; [web retain];
    dispatch_async(dispatch_get_main_queue(), ^{
        id delegate = SEND(id)(web, S("navigationDelegate"));
        for (NSString *name in [NSArray arrayWithObjects:@"webView:didStartProvisionalNavigation:", @"webView:didCommitNavigation:", @"webView:didFinishNavigation:", nil]) if ([delegate respondsToSelector:NSSelectorFromString(name)]) SEND(void, id, id)(delegate, NSSelectorFromString(name), web, navigation);
        [web release];
    });
    return navigation;
}
static id (*sLoadFile)(id, SEL, id, id);
static id LBLoadFile(id self, SEL cmd, NSURL *url, NSURL *access) {
    NSString *html = [url isFileURL] && [[NSArray arrayWithObjects:@"html", @"htm", nil] containsObject:[[url pathExtension] lowercaseString]] ? textOf(url) : nil;
    if (tracing()) fprintf(stderr, "LB_WEB_PAGE file %s (%lu characters)\n", [[url path] UTF8String], (unsigned long)[html length]);
    if (html && [NSThread isMainThread]) @try { if (show(self, html, [url absoluteURL])) return finished(self); } @catch (NSException *e) { fprintf(stderr, "LB_WEB_PAGE failed: %s\n", [[e description] UTF8String]); }
    return sLoadFile(self, cmd, url, access);
}
static id (*sLoadString)(id, SEL, id, id);
static id LBLoadString(id self, SEL cmd, NSString *html, NSURL *base) {
    if (tracing()) fprintf(stderr, "LB_WEB_PAGE text of %lu characters, base %s\n", (unsigned long)[html length], [[base absoluteString] UTF8String]);
    if (html && [NSThread isMainThread]) @try { if (show(self, html, [base absoluteURL])) return finished(self); } @catch (NSException *e) { fprintf(stderr, "LB_WEB_PAGE failed: %s\n", [[e description] UTF8String]); }
    return sLoadString(self, cmd, html, base);
}
static void hook(void) {
    Class web = objc_getClass("WKWebView"); Method m = web ? class_getInstanceMethod(web, S("loadFileURL:allowingReadAccessToURL:")) : NULL, t = web ? class_getInstanceMethod(web, S("loadHTMLString:baseURL:")) : NULL; if (!m || !t || sLoadFile) return;
    sLoadFile = (id (*)(id, SEL, id, id)) method_getImplementation(m); sLoadString = (id (*)(id, SEL, id, id)) method_getImplementation(t);
    class_replaceMethod(web, S("loadFileURL:allowingReadAccessToURL:"), (IMP)LBLoadFile, method_getTypeEncoding(m)); class_replaceMethod(web, S("loadHTMLString:baseURL:"), (IMP)LBLoadString, method_getTypeEncoding(t));
    Method w = class_getInstanceMethod(web, S("scrollWheel:")); if (w && !class_addMethod(web, S("scrollWheel:"), (IMP)webWheel, method_getTypeEncoding(w))) sWheel = (void (*)(id, SEL, id)) method_setImplementation(w, (IMP)webWheel);
}
__attribute__((constructor)) static void LBInstallWebPage(void) {
    if (getenv("LB_NO_WEB_PAGE")) return;
    hook();
    [[NSNotificationCenter defaultCenter] addObserverForName:@"NSApplicationWillFinishLaunchingNotification" object:nil queue:nil usingBlock:^(NSNotification *note) { hook(); }];
}
