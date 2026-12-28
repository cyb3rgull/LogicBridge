// Re-exported by the AppKit overlay. Keep path components in the existing
// NSPathCell so drawing, hit testing and older clients use the same objects.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

@class NSImage, NSPathComponentCell;
@interface NSObject (LBPathComponentAPI)
- (id)initTextCell:(NSString *)value;
- (NSString *)stringValue;
- (void)setStringValue:(NSString *)value;
- (NSAttributedString *)attributedStringValue;
- (void)setAttributedStringValue:(NSAttributedString *)value;
- (NSImage *)image;
- (void)setImage:(NSImage *)image;
- (NSURL *)URL;
- (void)setURL:(NSURL *)url;
- (void)setNeedsDisplay:(BOOL)dirty;
@end

@interface NSPathControlItem : NSObject {
    id _component;
}
- (id)lb_initWithComponent:(id)component;
- (id)lb_component;
@end

@implementation NSPathControlItem
- (id)init {
    id component = [[NSClassFromString(@"NSPathComponentCell") alloc] initTextCell:@""];
    self = [self lb_initWithComponent:component];
    [component release];
    return self;
}
- (id)lb_initWithComponent:(id)component {
    self = [super init];
    if (self) _component = [component retain];
    return self;
}
- (void)dealloc {
    [_component release];
    [super dealloc];
}
- (id)lb_component { return _component; }
- (NSString *)title { return [_component stringValue]; }
- (void)setTitle:(NSString *)title { [_component setStringValue:title ?: @""]; }
- (NSAttributedString *)attributedTitle { return [_component attributedStringValue]; }
- (void)setAttributedTitle:(NSAttributedString *)value { [_component setAttributedStringValue:value]; }
- (NSURL *)URL { return [_component URL]; }
- (void)setURL:(NSURL *)url { [_component setURL:url]; }
- (NSImage *)image { return [_component image]; }
- (void)setImage:(NSImage *)image { [_component setImage:image]; }
@end

// The SDK used for the supplemental objects only exposes part of AppKit.
@interface NSResponder : NSObject @end
@interface NSView : NSResponder @end
@interface NSControl : NSView @end
@interface NSPathControl : NSControl
- (NSArray *)pathComponentCells;
- (void)setPathComponentCells:(NSArray *)cells;
- (id)clickedPathComponentCell;
@end

static char lbPathItemsKey;
@implementation NSPathControl (LBItems)
- (void)setPathItems:(NSArray *)items {
    NSMutableArray *cells = [NSMutableArray arrayWithCapacity:[items count]];
    for (NSPathControlItem *item in items) [cells addObject:[item lb_component]];
    [self setPathComponentCells:cells];
    objc_setAssociatedObject(self, &lbPathItemsKey, items ?: [NSArray array], OBJC_ASSOCIATION_COPY_NONATOMIC);
    [self setNeedsDisplay:YES];
}

- (NSArray *)pathItems {
    NSArray *cells = [self pathComponentCells];
    NSArray *items = objc_getAssociatedObject(self, &lbPathItemsKey);
    BOOL current = items && [items count] == [cells count];
    for (NSUInteger i = 0; current && i < [cells count]; ++i)
        current = [[items objectAtIndex:i] lb_component] == [cells objectAtIndex:i];
    if (current) return items;

    // Legacy callers may have set URL or pathComponentCells directly.
    NSMutableArray *updated = [NSMutableArray arrayWithCapacity:[cells count]];
    for (id cell in cells) {
        NSPathControlItem *match = nil;
        for (NSPathControlItem *old in items)
            if ([old lb_component] == cell) { match = old; break; }
        if (!match) match = [[[NSPathControlItem alloc] lb_initWithComponent:cell] autorelease];
        [updated addObject:match];
    }
    objc_setAssociatedObject(self, &lbPathItemsKey, updated, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return objc_getAssociatedObject(self, &lbPathItemsKey);
}

- (NSPathControlItem *)clickedPathItem {
    id clicked = [self clickedPathComponentCell];
    if (clicked)
        for (NSPathControlItem *item in [self pathItems])
            if ([item lb_component] == clicked) return item;
    return nil;
}
@end
