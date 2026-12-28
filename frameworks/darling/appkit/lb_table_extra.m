// LogicBridge: private AppKit methods of table header cells and font descriptors that Logic's own subclasses call.
#import <AppKit/AppKit.h>

@implementation NSTableHeaderCell (LBPrivate)

// The column whose header this cell is, when the cell is drawn in a table's header view.
- (NSTableColumn *) _lbColumnInView: (NSView *) view table: (NSTableView **) tableOut {
    NSTableView *table = nil;
    if ([view isKindOfClass: [NSTableHeaderView class]])
        table = [(NSTableHeaderView *) view tableView];
    else if ([view isKindOfClass: [NSTableView class]])
        table = (NSTableView *) view;
    if (tableOut != NULL)
        *tableOut = table;
    for (NSTableColumn *column in [table tableColumns])
        if ([column headerCell] == self)
            return column;
    return nil;
}

// Whether the header is drawn highlighted because the table sorts by (highlights) its column.
- (BOOL) _shouldShowHighlightForSort {
    NSTableView *table = nil;
    NSTableColumn *column = [self _lbColumnInView: [self controlView] table: &table];
    return column != nil && [table highlightedTableColumn] == column;
}

// Draws the sort indicator of the cell's column when the table shows one for it (the first sort descriptor).
- (void) _drawSortIndicatorIfNecessaryWithFrame: (NSRect) frame inView: (NSView *) view {
    NSTableView *table = nil;
    NSTableColumn *column = [self _lbColumnInView: view table: &table];
    if (column == nil)
        return;
    NSSortDescriptor *first = [[table sortDescriptors] count] > 0 ? [[table sortDescriptors] objectAtIndex: 0] : nil;
    NSSortDescriptor *prototype = [column sortDescriptorPrototype];
    if (first == nil || prototype == nil || ![[first key] isEqual: [prototype key]])
        return;
    [self drawSortIndicatorWithFrame: frame inView: view ascending: [first ascending] priority: 0];
}

@end

@implementation NSFontDescriptor (LBPrivate)

// The PostScript name of the font the descriptor names or matches.
- (NSString *) postscriptName {
    NSString *name = [self objectForKey: NSFontNameAttribute];
    if ([name isKindOfClass: [NSString class]] && [name length] > 0)
        return name;
    CGFloat size = [self pointSize] > 0 ? [self pointSize] : 12.0;
    return [[NSFont fontWithDescriptor: self size: size] fontName];
}

@end
