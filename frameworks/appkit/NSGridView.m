/* LogicBridge: NSGridView, NSGridRow, NSGridColumn, NSGridCell.

 Written for LogicBridge from Apple's public documentation of the classes and from the keyed-archive keys of compiled
 nibs (NSGrid_rows, NSGrid_columns, NSGrid_cells, NSGrid_content, ...). It replaces darling-cocotron's placeholder,
 which decoded nothing and answered every message with a logged stub.

 Layout is done with Auto Layout: every visible column and row gets a layout guide; the guides are chained across the
 grid with the spacing and padding values, and every cell's content view is placed inside its guides (or inside the
 span of its merged region) according to the effective placement and row alignment. A hidden row or column takes no
 room and its content views are hidden.

 Not done: animation of changes, right-to-left specifics beyond what leading/trailing anchors give.

 Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
 documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
 rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
 persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright notice
 and this permission notice shall be included in all copies or substantial portions of the Software.
 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND. */
#import <AppKit/NSGridView.h>
#import <AppKit/NSLayoutAnchor.h>
#import <AppKit/NSLayoutGuide.h>
#import <Foundation/Foundation.h>
#include <float.h>

const CGFloat NSGridViewSizeForContent = FLT_MIN;

static const NSLayoutPriority LBGridShrinkPriority = 100;

@interface NSGridView () {
  @public
    NSMutableArray *_rows;
    NSMutableArray *_columns;
    CGFloat _rowSpacing, _columnSpacing;
    NSGridCellPlacement _xPlacement, _yPlacement;
    NSGridRowAlignment _rowAlignment;
    NSMutableArray *_gridConstraints;
    NSMutableArray *_gridGuides;
    BOOL _gridDirty;
}
- (void) _gridChanged;
- (void) _cell: (NSGridCell *) cell replacedContent: (NSView *) old;
@end

@interface NSGridRow () {
  @public
    NSGridView *_grid;
    NSMutableArray *_cells;
    CGFloat _height, _topPadding, _bottomPadding;
    NSGridCellPlacement _yPlacement;
    NSGridRowAlignment _rowAlignment;
    BOOL _hidden;
    NSLayoutGuide *_guide;
}
@end

@interface NSGridColumn () {
  @public
    NSGridView *_grid;
    CGFloat _width, _leadingPadding, _trailingPadding;
    NSGridCellPlacement _xPlacement;
    BOOL _hidden;
    NSLayoutGuide *_guide;
}
@end

@interface NSGridCell () {
  @public
    NSGridRow *_row;
    NSGridColumn *_column;
    NSView *_contentView;
    NSGridCell *_mergeHead;
    NSGridCellPlacement _xPlacement, _yPlacement;
    NSGridRowAlignment _rowAlignment;
    NSArray *_customPlacementConstraints;
    BOOL _hiddenByGrid;
}
@end

static NSGridCell *LBNewCell(NSGridRow *row, NSGridColumn *column, NSView *view) {
    NSGridCell *cell = [[NSGridCell alloc] init];
    cell->_row = row;
    cell->_column = column;
    cell->_contentView = [view retain];
    return cell;
}

#pragma mark -

@implementation NSGridCell

+ (NSView *) emptyContentView {
    static NSView *empty = nil;
    @synchronized(self) {
        if (empty == nil)
            empty = [[NSView alloc] initWithFrame: NSZeroRect];
    }
    return empty;
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    self = [super init];
    if (self == nil)
        return nil;
    _row = [coder decodeObjectForKey: @"NSGrid_owningRow"];
    _column = [coder decodeObjectForKey: @"NSGrid_owningColumn"];
    _mergeHead = [coder decodeObjectForKey: @"NSGrid_mergeHead"];
    _xPlacement = [coder decodeIntegerForKey: @"NSGrid_xPlacement"];
    _yPlacement = [coder decodeIntegerForKey: @"NSGrid_yPlacement"];
    _rowAlignment = [coder decodeIntegerForKey: @"NSGrid_alignment"];
    _contentView = [[coder decodeObjectForKey: @"NSGrid_content"] retain];
    _customPlacementConstraints = [[coder decodeObjectForKey: @"NSGrid_customPlacementConstraints"] copy];
    return self;
}

- (void) encodeWithCoder: (NSCoder *) coder {
    [coder encodeConditionalObject: _row forKey: @"NSGrid_owningRow"];
    [coder encodeConditionalObject: _column forKey: @"NSGrid_owningColumn"];
    [coder encodeConditionalObject: _mergeHead forKey: @"NSGrid_mergeHead"];
    [coder encodeInteger: _xPlacement forKey: @"NSGrid_xPlacement"];
    [coder encodeInteger: _yPlacement forKey: @"NSGrid_yPlacement"];
    [coder encodeInteger: _rowAlignment forKey: @"NSGrid_alignment"];
    [coder encodeObject: _contentView forKey: @"NSGrid_content"];
    if (_customPlacementConstraints != nil)
        [coder encodeObject: _customPlacementConstraints forKey: @"NSGrid_customPlacementConstraints"];
}

- (void) dealloc {
    [_contentView release];
    [_customPlacementConstraints release];
    [super dealloc];
}

- (NSGridRow *) row { return _row; }
- (NSGridColumn *) column { return _column; }
- (NSView *) contentView { return _contentView; }

- (void) setContentView: (NSView *) view {
    if (view == _contentView)
        return;
    NSView *old = _contentView;
    _contentView = [view retain];
    _hiddenByGrid = NO;
    [_row->_grid _cell: self replacedContent: old];
    [old release];
}

- (NSGridCellPlacement) xPlacement { return _xPlacement; }
- (void) setXPlacement: (NSGridCellPlacement) value { _xPlacement = value; [_row->_grid _gridChanged]; }
- (NSGridCellPlacement) yPlacement { return _yPlacement; }
- (void) setYPlacement: (NSGridCellPlacement) value { _yPlacement = value; [_row->_grid _gridChanged]; }
- (NSGridRowAlignment) rowAlignment { return _rowAlignment; }
- (void) setRowAlignment: (NSGridRowAlignment) value { _rowAlignment = value; [_row->_grid _gridChanged]; }
- (NSArray *) customPlacementConstraints { return _customPlacementConstraints != nil ? _customPlacementConstraints : [NSArray array]; }

- (void) setCustomPlacementConstraints: (NSArray *) constraints {
    if (_customPlacementConstraints != nil)
        [NSLayoutConstraint deactivateConstraints: _customPlacementConstraints];
    NSArray *copy = [constraints copy];
    [_customPlacementConstraints release];
    _customPlacementConstraints = copy;
    [_row->_grid _gridChanged];
}

@end

#pragma mark -

@implementation NSGridRow

- (instancetype) init {
    self = [super init];
    if (self != nil) {
        _cells = [[NSMutableArray alloc] init];
        _height = NSGridViewSizeForContent;
    }
    return self;
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    self = [super init];
    if (self == nil)
        return nil;
    _grid = [coder decodeObjectForKey: @"NSGrid_owningGrid"];
    _yPlacement = [coder decodeIntegerForKey: @"NSGrid_yPlacement"];
    _rowAlignment = [coder decodeIntegerForKey: @"NSGrid_alignment"];
    _height = [coder containsValueForKey: @"NSGrid_height"] ? [coder decodeDoubleForKey: @"NSGrid_height"]
                                                            : NSGridViewSizeForContent;
    _topPadding = [coder decodeDoubleForKey: @"NSGrid_topPadding"];
    _bottomPadding = [coder decodeDoubleForKey: @"NSGrid_bottomPadding"];
    _hidden = [coder decodeBoolForKey: @"NSGrid_hidden"];
    NSArray *cells = [coder decodeObjectForKey: @"NSGrid_cells"];
    _cells = cells != nil ? [cells mutableCopy] : [[NSMutableArray alloc] init];
    return self;
}

- (void) encodeWithCoder: (NSCoder *) coder {
    [coder encodeConditionalObject: _grid forKey: @"NSGrid_owningGrid"];
    [coder encodeInteger: _yPlacement forKey: @"NSGrid_yPlacement"];
    [coder encodeInteger: _rowAlignment forKey: @"NSGrid_alignment"];
    [coder encodeDouble: _height forKey: @"NSGrid_height"];
    [coder encodeDouble: _topPadding forKey: @"NSGrid_topPadding"];
    [coder encodeDouble: _bottomPadding forKey: @"NSGrid_bottomPadding"];
    [coder encodeBool: _hidden forKey: @"NSGrid_hidden"];
    [coder encodeObject: _cells forKey: @"NSGrid_cells"];
}

- (void) dealloc {
    [_cells release];
    [super dealloc];
}

- (NSGridView *) gridView { return _grid; }
- (NSInteger) numberOfCells { return [_cells count]; }

- (NSGridCell *) cellAtIndex: (NSInteger) index {
    if (index < 0 || index >= (NSInteger) [_cells count])
        [NSException raise: NSRangeException format: @"NSGridRow: cell index %ld is out of bounds (%lu cells)",
                                                     (long) index, (unsigned long) [_cells count]];
    return [_cells objectAtIndex: index];
}

- (NSGridCellPlacement) yPlacement { return _yPlacement; }
- (void) setYPlacement: (NSGridCellPlacement) value { _yPlacement = value; [_grid _gridChanged]; }
- (NSGridRowAlignment) rowAlignment { return _rowAlignment; }
- (void) setRowAlignment: (NSGridRowAlignment) value { _rowAlignment = value; [_grid _gridChanged]; }
- (CGFloat) height { return _height; }
- (void) setHeight: (CGFloat) value { _height = value; [_grid _gridChanged]; }
- (CGFloat) topPadding { return _topPadding; }
- (void) setTopPadding: (CGFloat) value { _topPadding = value; [_grid _gridChanged]; }
- (CGFloat) bottomPadding { return _bottomPadding; }
- (void) setBottomPadding: (CGFloat) value { _bottomPadding = value; [_grid _gridChanged]; }
- (BOOL) isHidden { return _hidden; }

- (void) setHidden: (BOOL) flag {
    if (_hidden == flag)
        return;
    _hidden = flag;
    [_grid _gridChanged];
}

- (void) mergeCellsInRange: (NSRange) range {
    NSInteger index = [_grid indexOfRow: self];
    if (index != NSNotFound)
        [_grid mergeCellsInHorizontalRange: range verticalRange: NSMakeRange(index, 1)];
}

@end

#pragma mark -

@implementation NSGridColumn

- (instancetype) init {
    self = [super init];
    if (self != nil)
        _width = NSGridViewSizeForContent;
    return self;
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    self = [super init];
    if (self == nil)
        return nil;
    _grid = [coder decodeObjectForKey: @"NSGrid_owningGrid"];
    _xPlacement = [coder decodeIntegerForKey: @"NSGrid_xPlacement"];
    _width = [coder containsValueForKey: @"NSGrid_width"] ? [coder decodeDoubleForKey: @"NSGrid_width"]
                                                          : NSGridViewSizeForContent;
    _leadingPadding = [coder decodeDoubleForKey: @"NSGrid_leadingPadding"];
    _trailingPadding = [coder decodeDoubleForKey: @"NSGrid_trailingPadding"];
    _hidden = [coder decodeBoolForKey: @"NSGrid_hidden"];
    return self;
}

- (void) encodeWithCoder: (NSCoder *) coder {
    [coder encodeConditionalObject: _grid forKey: @"NSGrid_owningGrid"];
    [coder encodeInteger: _xPlacement forKey: @"NSGrid_xPlacement"];
    [coder encodeDouble: _width forKey: @"NSGrid_width"];
    [coder encodeDouble: _leadingPadding forKey: @"NSGrid_leadingPadding"];
    [coder encodeDouble: _trailingPadding forKey: @"NSGrid_trailingPadding"];
    [coder encodeBool: _hidden forKey: @"NSGrid_hidden"];
}

- (NSGridView *) gridView { return _grid; }
- (NSInteger) numberOfCells { return [_grid numberOfRows]; }

- (NSGridCell *) cellAtIndex: (NSInteger) index {
    return [_grid cellAtColumnIndex: [_grid indexOfColumn: self] rowIndex: index];
}

- (NSGridCellPlacement) xPlacement { return _xPlacement; }
- (void) setXPlacement: (NSGridCellPlacement) value { _xPlacement = value; [_grid _gridChanged]; }
- (CGFloat) width { return _width; }
- (void) setWidth: (CGFloat) value { _width = value; [_grid _gridChanged]; }
- (CGFloat) leadingPadding { return _leadingPadding; }
- (void) setLeadingPadding: (CGFloat) value { _leadingPadding = value; [_grid _gridChanged]; }
- (CGFloat) trailingPadding { return _trailingPadding; }
- (void) setTrailingPadding: (CGFloat) value { _trailingPadding = value; [_grid _gridChanged]; }
- (BOOL) isHidden { return _hidden; }

- (void) setHidden: (BOOL) flag {
    if (_hidden == flag)
        return;
    _hidden = flag;
    [_grid _gridChanged];
}

- (void) mergeCellsInRange: (NSRange) range {
    NSInteger index = [_grid indexOfColumn: self];
    if (index != NSNotFound)
        [_grid mergeCellsInHorizontalRange: NSMakeRange(index, 1) verticalRange: range];
}

@end

#pragma mark -

@implementation NSGridView

- (void) _setUpGrid {
    _rows = [[NSMutableArray alloc] init];
    _columns = [[NSMutableArray alloc] init];
    _rowSpacing = 6;
    _columnSpacing = 6;
    _xPlacement = NSGridCellPlacementLeading;
    _yPlacement = NSGridCellPlacementTop;
    _rowAlignment = NSGridRowAlignmentNone;
    _gridConstraints = [[NSMutableArray alloc] init];
    _gridGuides = [[NSMutableArray alloc] init];
    _gridDirty = YES;
}

// A grid hugs its content with 600 unless told otherwise (NSGridView.h): more than a window holds on to its size
// (NSLayoutPriorityWindowSizeStayPut), so that a window gives way instead of rows drifting apart.
- (void) _hugContent {
    [self setContentHuggingPriority: 600 forOrientation: NSLayoutConstraintOrientationHorizontal];
    [self setContentHuggingPriority: 600 forOrientation: NSLayoutConstraintOrientationVertical];
}

- (void) setContentHuggingPriority: (NSLayoutPriority) priority
                    forOrientation: (NSLayoutConstraintOrientation) orientation {
    BOOL same = priority == [self contentHuggingPriorityForOrientation: orientation];
    [super setContentHuggingPriority: priority forOrientation: orientation];
    if (!same && _rows != nil)
        [self _gridChanged];
}

+ (instancetype) gridViewWithNumberOfColumns: (NSInteger) columnCount rows: (NSInteger) rowCount {
    NSGridView *grid = [[[self alloc] initWithFrame: NSZeroRect] autorelease];
    for (NSInteger i = 0; i < columnCount; i++)
        [grid addColumnWithViews: [NSArray array]];
    for (NSInteger i = 0; i < rowCount; i++)
        [grid addRowWithViews: [NSArray array]];
    return grid;
}

+ (instancetype) gridViewWithViews: (NSArray *) rows {
    NSGridView *grid = [[[self alloc] initWithFrame: NSZeroRect] autorelease];
    for (NSArray *views in rows)
        [grid addRowWithViews: views];
    return grid;
}

- (instancetype) initWithFrame: (NSRect) frame {
    self = [super initWithFrame: frame];
    if (self != nil) {
        [self _setUpGrid];
        [self _hugContent];
    }
    return self;
}

- (instancetype) initWithCoder: (NSCoder *) coder {
    self = [super initWithCoder: coder];
    if (self == nil)
        return nil;
    [self _setUpGrid];
    if (![coder containsValueForKey: @"NSHuggingPriority"])
        [self _hugContent];
    if ([coder containsValueForKey: @"NSGrid_rowSpacing"])
        _rowSpacing = [coder decodeDoubleForKey: @"NSGrid_rowSpacing"];
    if ([coder containsValueForKey: @"NSGrid_columnSpacing"])
        _columnSpacing = [coder decodeDoubleForKey: @"NSGrid_columnSpacing"];
    if ([coder containsValueForKey: @"NSGrid_xPlacement"])
        _xPlacement = [coder decodeIntegerForKey: @"NSGrid_xPlacement"];
    if ([coder containsValueForKey: @"NSGrid_yPlacement"])
        _yPlacement = [coder decodeIntegerForKey: @"NSGrid_yPlacement"];
    if ([coder containsValueForKey: @"NSGrid_alignment"])
        _rowAlignment = [coder decodeIntegerForKey: @"NSGrid_alignment"];
    NSArray *columns = [coder decodeObjectForKey: @"NSGrid_columns"];
    NSArray *rows = [coder decodeObjectForKey: @"NSGrid_rows"];
    if (columns != nil)
        [_columns setArray: columns];
    if (rows != nil)
        [_rows setArray: rows];
    for (NSGridColumn *column in _columns)
        column->_grid = self;
    // A row's cells are kept in column order, one per column, whatever the archive's order was.
    for (NSGridRow *row in _rows) {
        row->_grid = self;
        NSMutableArray *ordered = [NSMutableArray arrayWithCapacity: [_columns count]];
        for (NSGridColumn *column in _columns) {
            NSGridCell *found = nil;
            for (NSGridCell *cell in row->_cells)
                if (cell->_column == column) {
                    found = cell;
                    break;
                }
            if (found == nil)
                found = [LBNewCell(row, column, nil) autorelease];
            found->_row = row;
            [ordered addObject: found];
        }
        [row->_cells setArray: ordered];
    }
    [self setNeedsUpdateConstraints: YES];
    return self;
}

- (void) encodeWithCoder: (NSCoder *) coder {
    [super encodeWithCoder: coder];
    [coder encodeDouble: _rowSpacing forKey: @"NSGrid_rowSpacing"];
    [coder encodeDouble: _columnSpacing forKey: @"NSGrid_columnSpacing"];
    [coder encodeInteger: _xPlacement forKey: @"NSGrid_xPlacement"];
    [coder encodeInteger: _yPlacement forKey: @"NSGrid_yPlacement"];
    [coder encodeInteger: _rowAlignment forKey: @"NSGrid_alignment"];
    [coder encodeObject: _rows forKey: @"NSGrid_rows"];
    [coder encodeObject: _columns forKey: @"NSGrid_columns"];
}

- (void) dealloc {
    for (NSGridRow *row in _rows)
        row->_grid = nil;
    for (NSGridColumn *column in _columns)
        column->_grid = nil;
    [_rows release];
    [_columns release];
    [_gridConstraints release];
    [_gridGuides release];
    [super dealloc];
}

#pragma mark Structure

- (NSInteger) numberOfRows { return [_rows count]; }
- (NSInteger) numberOfColumns { return [_columns count]; }

- (NSGridRow *) rowAtIndex: (NSInteger) index {
    if (index < 0 || index >= (NSInteger) [_rows count])
        [NSException raise: NSRangeException format: @"NSGridView: row index %ld is out of bounds (%lu rows)",
                                                     (long) index, (unsigned long) [_rows count]];
    return [_rows objectAtIndex: index];
}

- (NSInteger) indexOfRow: (NSGridRow *) row {
    NSUInteger index = [_rows indexOfObjectIdenticalTo: row];
    return index == NSNotFound ? NSNotFound : (NSInteger) index;
}

- (NSGridColumn *) columnAtIndex: (NSInteger) index {
    if (index < 0 || index >= (NSInteger) [_columns count])
        [NSException raise: NSRangeException format: @"NSGridView: column index %ld is out of bounds (%lu columns)",
                                                     (long) index, (unsigned long) [_columns count]];
    return [_columns objectAtIndex: index];
}

- (NSInteger) indexOfColumn: (NSGridColumn *) column {
    NSUInteger index = [_columns indexOfObjectIdenticalTo: column];
    return index == NSNotFound ? NSNotFound : (NSInteger) index;
}

- (NSGridCell *) cellAtColumnIndex: (NSInteger) columnIndex rowIndex: (NSInteger) rowIndex {
    NSGridRow *row = [self rowAtIndex: rowIndex];
    [self columnAtIndex: columnIndex];
    return [row->_cells objectAtIndex: columnIndex];
}

- (NSGridCell *) cellForView: (NSView *) view {
    for (NSView *candidate = view; candidate != nil && candidate != self; candidate = [candidate superview])
        for (NSGridRow *row in _rows)
            for (NSGridCell *cell in row->_cells)
                if (cell->_contentView == candidate)
                    return cell;
    return nil;
}

- (void) _adoptContentView: (NSView *) view {
    if (view == nil || view == [NSGridCell emptyContentView])
        return;
    [view setTranslatesAutoresizingMaskIntoConstraints: NO];
    if ([view superview] != self)
        [self addSubview: view];
}

- (void) _cell: (NSGridCell *) cell replacedContent: (NSView *) old {
    if (old != nil && [old superview] == self)
        [old removeFromSuperview];
    [self _adoptContentView: cell->_contentView];
    [self _gridChanged];
}

- (NSGridColumn *) _insertEmptyColumnAtIndex: (NSInteger) index {
    NSGridColumn *column = [[[NSGridColumn alloc] init] autorelease];
    column->_grid = self;
    [_columns insertObject: column atIndex: index];
    for (NSGridRow *row in _rows) {
        NSGridCell *cell = LBNewCell(row, column, nil);
        [row->_cells insertObject: cell atIndex: index];
        [cell release];
    }
    return column;
}

- (NSGridRow *) _insertEmptyRowAtIndex: (NSInteger) index {
    NSGridRow *row = [[[NSGridRow alloc] init] autorelease];
    row->_grid = self;
    for (NSGridColumn *column in _columns) {
        NSGridCell *cell = LBNewCell(row, column, nil);
        [row->_cells addObject: cell];
        [cell release];
    }
    [_rows insertObject: row atIndex: index];
    return row;
}

- (NSGridRow *) insertRowAtIndex: (NSInteger) index withViews: (NSArray *) views {
    if (index < 0 || index > (NSInteger) [_rows count])
        [NSException raise: NSRangeException format: @"NSGridView: cannot insert a row at index %ld", (long) index];
    while ([_columns count] < [views count])
        [self _insertEmptyColumnAtIndex: [_columns count]];
    NSGridRow *row = [self _insertEmptyRowAtIndex: index];
    for (NSUInteger i = 0; i < [views count]; i++) {
        NSView *view = [views objectAtIndex: i];
        NSGridCell *cell = [row->_cells objectAtIndex: i];
        if (view != [NSGridCell emptyContentView]) {
            cell->_contentView = [view retain];
            [self _adoptContentView: view];
        }
    }
    [self _gridChanged];
    return row;
}

- (NSGridRow *) addRowWithViews: (NSArray *) views {
    return [self insertRowAtIndex: [_rows count] withViews: views];
}

- (NSGridColumn *) insertColumnAtIndex: (NSInteger) index withViews: (NSArray *) views {
    if (index < 0 || index > (NSInteger) [_columns count])
        [NSException raise: NSRangeException format: @"NSGridView: cannot insert a column at index %ld", (long) index];
    while ([_rows count] < [views count])
        [self _insertEmptyRowAtIndex: [_rows count]];
    NSGridColumn *column = [self _insertEmptyColumnAtIndex: index];
    for (NSUInteger i = 0; i < [views count]; i++) {
        NSView *view = [views objectAtIndex: i];
        NSGridCell *cell = [((NSGridRow *) [_rows objectAtIndex: i])->_cells objectAtIndex: index];
        if (view != [NSGridCell emptyContentView]) {
            cell->_contentView = [view retain];
            [self _adoptContentView: view];
        }
    }
    [self _gridChanged];
    return column;
}

- (NSGridColumn *) addColumnWithViews: (NSArray *) views {
    return [self insertColumnAtIndex: [_columns count] withViews: views];
}

- (void) moveRowAtIndex: (NSInteger) fromIndex toIndex: (NSInteger) toIndex {
    NSGridRow *row = [[self rowAtIndex: fromIndex] retain];
    [self rowAtIndex: toIndex];
    [_rows removeObjectAtIndex: fromIndex];
    [_rows insertObject: row atIndex: toIndex];
    [row release];
    [self _gridChanged];
}

- (void) moveColumnAtIndex: (NSInteger) fromIndex toIndex: (NSInteger) toIndex {
    NSGridColumn *column = [[self columnAtIndex: fromIndex] retain];
    [self columnAtIndex: toIndex];
    [_columns removeObjectAtIndex: fromIndex];
    [_columns insertObject: column atIndex: toIndex];
    [column release];
    for (NSGridRow *row in _rows) {
        NSGridCell *cell = [[row->_cells objectAtIndex: fromIndex] retain];
        [row->_cells removeObjectAtIndex: fromIndex];
        [row->_cells insertObject: cell atIndex: toIndex];
        [cell release];
    }
    [self _gridChanged];
}

- (void) _dropCell: (NSGridCell *) cell {
    NSView *view = cell->_contentView;
    if (view != nil && [view superview] == self)
        [view removeFromSuperview];
    for (NSGridRow *row in _rows)
        for (NSGridCell *other in row->_cells)
            if (other->_mergeHead == cell)
                other->_mergeHead = nil;
    cell->_row = nil;
    cell->_column = nil;
}

- (void) removeRowAtIndex: (NSInteger) index {
    NSGridRow *row = [[self rowAtIndex: index] retain];
    for (NSGridCell *cell in row->_cells)
        [self _dropCell: cell];
    row->_grid = nil;
    [_rows removeObjectAtIndex: index];
    [row release];
    [self _gridChanged];
}

- (void) removeColumnAtIndex: (NSInteger) index {
    NSGridColumn *column = [[self columnAtIndex: index] retain];
    for (NSGridRow *row in _rows) {
        [self _dropCell: [row->_cells objectAtIndex: index]];
        [row->_cells removeObjectAtIndex: index];
    }
    column->_grid = nil;
    [_columns removeObjectAtIndex: index];
    [column release];
    [self _gridChanged];
}

- (void) mergeCellsInHorizontalRange: (NSRange) hRange verticalRange: (NSRange) vRange {
    if (NSMaxRange(hRange) > [_columns count] || NSMaxRange(vRange) > [_rows count] || hRange.length == 0 ||
        vRange.length == 0)
        [NSException raise: NSRangeException format: @"NSGridView: merge range is outside the grid"];
    NSGridCell *head = [self cellAtColumnIndex: hRange.location rowIndex: vRange.location];
    for (NSUInteger r = vRange.location; r < NSMaxRange(vRange); r++)
        for (NSUInteger c = hRange.location; c < NSMaxRange(hRange); c++) {
            NSGridCell *cell = [self cellAtColumnIndex: c rowIndex: r];
            cell->_mergeHead = head;
        }
    [self _gridChanged];
}

#pragma mark Settings

- (NSGridCellPlacement) xPlacement { return _xPlacement; }
- (void) setXPlacement: (NSGridCellPlacement) value { _xPlacement = value; [self _gridChanged]; }
- (NSGridCellPlacement) yPlacement { return _yPlacement; }
- (void) setYPlacement: (NSGridCellPlacement) value { _yPlacement = value; [self _gridChanged]; }
- (NSGridRowAlignment) rowAlignment { return _rowAlignment; }
- (void) setRowAlignment: (NSGridRowAlignment) value { _rowAlignment = value; [self _gridChanged]; }
- (CGFloat) rowSpacing { return _rowSpacing; }
- (void) setRowSpacing: (CGFloat) value { _rowSpacing = value; [self _gridChanged]; }
- (CGFloat) columnSpacing { return _columnSpacing; }
- (void) setColumnSpacing: (CGFloat) value { _columnSpacing = value; [self _gridChanged]; }

#pragma mark Layout

- (void) _gridChanged {
    _gridDirty = YES;
    [self setNeedsUpdateConstraints: YES];
    [self setNeedsLayout: YES];
    [self invalidateIntrinsicContentSize];
}

static void LBAdd(NSMutableArray *list, NSLayoutConstraint *constraint, NSLayoutPriority priority) {
    if (constraint == nil)
        return;
    [constraint setPriority: priority];
    [list addObject: constraint];
}

- (NSLayoutGuide *) _newGridGuide {
    NSLayoutGuide *guide = [[NSLayoutGuide alloc] init];
    [self addLayoutGuide: guide];
    [_gridGuides addObject: guide];
    [guide release];
    return guide;
}

- (void) _rebuildGridConstraints {
    if ([_gridConstraints count] > 0)
        [self removeConstraints: _gridConstraints];
    [_gridConstraints removeAllObjects];
    for (NSLayoutGuide *guide in _gridGuides)
        [self removeLayoutGuide: guide];
    [_gridGuides removeAllObjects];

    NSMutableArray *list = _gridConstraints;
    const NSLayoutPriority required = NSLayoutPriorityRequired;

    // Columns, leading to trailing.
    NSGridColumn *previousColumn = nil;
    for (NSGridColumn *column in _columns) {
        column->_guide = nil;
        if (column->_hidden)
            continue;
        NSLayoutGuide *guide = [self _newGridGuide];
        column->_guide = guide;
        if (previousColumn == nil)
            LBAdd(list, [[guide leadingAnchor] constraintEqualToAnchor: [self leadingAnchor]
                                                             constant: column->_leadingPadding], required);
        else
            LBAdd(list, [[guide leadingAnchor]
                                constraintEqualToAnchor: [previousColumn->_guide trailingAnchor]
                                               constant: previousColumn->_trailingPadding + _columnSpacing +
                                                         column->_leadingPadding], required);
        if (column->_width != NSGridViewSizeForContent)
            LBAdd(list, [[guide widthAnchor] constraintEqualToConstant: column->_width], required);
        else
            LBAdd(list, [[guide widthAnchor] constraintEqualToConstant: 0], LBGridShrinkPriority);
        previousColumn = column;
    }
    if (previousColumn != nil)
        LBAdd(list, [[self trailingAnchor] constraintEqualToAnchor: [previousColumn->_guide trailingAnchor]
                                                         constant: previousColumn->_trailingPadding], required);
    else
        LBAdd(list, [[self widthAnchor] constraintEqualToConstant: 0], LBGridShrinkPriority);

    // Rows, top to bottom.
    NSGridRow *previousRow = nil;
    for (NSGridRow *row in _rows) {
        row->_guide = nil;
        if (row->_hidden)
            continue;
        NSLayoutGuide *guide = [self _newGridGuide];
        row->_guide = guide;
        if (previousRow == nil)
            LBAdd(list, [[guide topAnchor] constraintEqualToAnchor: [self topAnchor] constant: row->_topPadding],
                  required);
        else
            LBAdd(list, [[guide topAnchor] constraintEqualToAnchor: [previousRow->_guide bottomAnchor]
                                                         constant: previousRow->_bottomPadding + _rowSpacing +
                                                                   row->_topPadding], required);
        if (row->_height != NSGridViewSizeForContent)
            LBAdd(list, [[guide heightAnchor] constraintEqualToConstant: row->_height], required);
        else
            LBAdd(list, [[guide heightAnchor] constraintEqualToConstant: 0], LBGridShrinkPriority);
        previousRow = row;
    }
    if (previousRow != nil)
        LBAdd(list, [[self bottomAnchor] constraintEqualToAnchor: [previousRow->_guide bottomAnchor]
                                                       constant: previousRow->_bottomPadding], required);
    // The grid has no taller rows than their content needs, as strongly as it hugs it, but always below the resistance
    // of the content itself. The columns only shrink weakly: text whose resistance is low would be cut otherwise.
    NSLayoutPriority hugging = MIN([self contentHuggingPriorityForOrientation: NSLayoutConstraintOrientationVertical],
                                   NSLayoutPriorityDefaultHigh - 1);
    for (NSGridRow *row in _rows)
        for (NSGridCell *cell in row->_cells)
            if (!row->_hidden && cell->_contentView != nil)
                hugging = MIN(hugging, [cell->_contentView contentCompressionResistancePriorityForOrientation:
                                                                   NSLayoutConstraintOrientationVertical] - 1);
    LBAdd(list, [[self heightAnchor] constraintEqualToConstant: 0],
          previousRow == nil ? LBGridShrinkPriority : MAX(hugging, LBGridShrinkPriority));

    // Cells.
    NSUInteger rowCount = [_rows count], columnCount = [_columns count];
    for (NSUInteger r = 0; r < rowCount; r++) {
        NSGridRow *row = [_rows objectAtIndex: r];
        NSView *baselineAnchorView = nil;
        NSGridRowAlignment baselineKind = NSGridRowAlignmentNone;
        for (NSUInteger c = 0; c < columnCount; c++) {
            NSGridCell *cell = [row->_cells objectAtIndex: c];
            NSGridColumn *column = [_columns objectAtIndex: c];
            NSView *view = cell->_contentView;
            if (view == nil || [view superview] != self)
                continue;

            // The region the content occupies: the cell, or the visible part of its merged region.
            BOOL isHead = cell->_mergeHead == nil || cell->_mergeHead == cell;
            NSLayoutGuide *left = nil, *right = nil, *top = nil, *bottom = nil;
            NSUInteger rightIndex = 0;
            if (isHead) {
                for (NSUInteger rr = r; rr < rowCount; rr++) {
                    NSGridRow *otherRow = [_rows objectAtIndex: rr];
                    for (NSUInteger cc = 0; cc < columnCount; cc++) {
                        NSGridCell *other = [otherRow->_cells objectAtIndex: cc];
                        if (other != cell && other->_mergeHead != cell)
                            continue;
                        NSGridColumn *otherColumn = [_columns objectAtIndex: cc];
                        if (otherRow->_guide == nil || otherColumn->_guide == nil)
                            continue;
                        // Cells are visited row by row with rising column index, and a merged region is a
                        // rectangle that starts at its head, so the first hit is the leading guide and the widest
                        // column index reached is the trailing one.
                        if (left == nil)
                            left = otherColumn->_guide;
                        if (right == nil || cc >= rightIndex) {
                            right = otherColumn->_guide;
                            rightIndex = cc;
                        }
                        if (top == nil)
                            top = otherRow->_guide;
                        bottom = otherRow->_guide;
                    }
                }
            }
            BOOL visible = isHead && left != nil && top != nil;
            if (!visible) {
                if (![view isHidden]) {
                    [view setHidden: YES];
                    cell->_hiddenByGrid = YES;
                }
                continue;
            }
            if (cell->_hiddenByGrid) {
                cell->_hiddenByGrid = NO;
                [view setHidden: NO];
            }

            NSGridCellPlacement xp = cell->_xPlacement;
            if (xp == NSGridCellPlacementInherited)
                xp = column->_xPlacement;
            if (xp == NSGridCellPlacementInherited)
                xp = _xPlacement;
            if (xp == NSGridCellPlacementInherited)
                xp = NSGridCellPlacementLeading;
            NSGridCellPlacement yp = cell->_yPlacement;
            if (yp == NSGridCellPlacementInherited)
                yp = row->_yPlacement;
            if (yp == NSGridCellPlacementInherited)
                yp = _yPlacement;
            if (yp == NSGridCellPlacementInherited)
                yp = NSGridCellPlacementTop;
            NSGridRowAlignment alignment = cell->_rowAlignment;
            if (alignment == NSGridRowAlignmentInherited)
                alignment = row->_rowAlignment;
            if (alignment == NSGridRowAlignmentInherited)
                alignment = _rowAlignment;

            // Horizontal.
            if (xp != NSGridCellPlacementNone) {
                LBAdd(list, [[view leadingAnchor] constraintGreaterThanOrEqualToAnchor: [left leadingAnchor]], required);
                LBAdd(list, [[view trailingAnchor] constraintLessThanOrEqualToAnchor: [right trailingAnchor]], required);
            }
            switch (xp) {
            case NSGridCellPlacementLeading:
                LBAdd(list, [[view leadingAnchor] constraintEqualToAnchor: [left leadingAnchor]], required);
                break;
            case NSGridCellPlacementTrailing:
                LBAdd(list, [[view trailingAnchor] constraintEqualToAnchor: [right trailingAnchor]], required);
                break;
            case NSGridCellPlacementCenter:
                if (left == right) {
                    LBAdd(list, [[view centerXAnchor] constraintEqualToAnchor: [left centerXAnchor]], required);
                } else {
                    NSLayoutGuide *span = [self _newGridGuide];
                    LBAdd(list, [[span leadingAnchor] constraintEqualToAnchor: [left leadingAnchor]], required);
                    LBAdd(list, [[span trailingAnchor] constraintEqualToAnchor: [right trailingAnchor]], required);
                    LBAdd(list, [[view centerXAnchor] constraintEqualToAnchor: [span centerXAnchor]], required);
                }
                break;
            case NSGridCellPlacementFill:
                LBAdd(list, [[view leadingAnchor] constraintEqualToAnchor: [left leadingAnchor]], required);
                LBAdd(list, [[view trailingAnchor] constraintEqualToAnchor: [right trailingAnchor]], required);
                break;
            default:
                break;
            }

            // A view that has no width of its own (and is given none) takes the column's.
            // (Stronger than the 100 with which such controls hug what they are made of, weaker than the default 250.)
            if (xp != NSGridCellPlacementNone && xp != NSGridCellPlacementFill && left == right &&
                [view intrinsicContentSize].width == NSViewNoIntrinsicMetric)
                LBAdd(list, [[view widthAnchor] constraintEqualToAnchor: [left widthAnchor]], LBGridShrinkPriority + 50);

            // Vertical. Views of a row that are aligned by baseline stay inside the row; their placement only says
            // where the row's spare room goes, for all of them together (a taller one has its baseline further down,
            // so the first one cannot insist on the edge of the row).
            BOOL byBaseline = (alignment == NSGridRowAlignmentFirstBaseline ||
                               alignment == NSGridRowAlignmentLastBaseline) && top == bottom;
            if (yp != NSGridCellPlacementNone || byBaseline) {
                LBAdd(list, [[view topAnchor] constraintGreaterThanOrEqualToAnchor: [top topAnchor]], required);
                LBAdd(list, [[view bottomAnchor] constraintLessThanOrEqualToAnchor: [bottom bottomAnchor]], required);
            }
            if (byBaseline && baselineAnchorView != nil && baselineKind == alignment) {
                if (alignment == NSGridRowAlignmentFirstBaseline)
                    LBAdd(list, [[view firstBaselineAnchor]
                                        constraintEqualToAnchor: [baselineAnchorView firstBaselineAnchor]], required);
                else
                    LBAdd(list, [[view lastBaselineAnchor]
                                        constraintEqualToAnchor: [baselineAnchorView lastBaselineAnchor]], required);
            } else if (byBaseline) {
                baselineAnchorView = view;
                baselineKind = alignment;
            }
            const NSLayoutPriority vertical = byBaseline ? LBGridShrinkPriority / 2 : required;
            switch (yp) {
            case NSGridCellPlacementTop:
                LBAdd(list, [[view topAnchor] constraintEqualToAnchor: [top topAnchor]], vertical);
                break;
            case NSGridCellPlacementBottom:
                LBAdd(list, [[view bottomAnchor] constraintEqualToAnchor: [bottom bottomAnchor]], vertical);
                break;
            case NSGridCellPlacementCenter:
                if (top == bottom) {
                    LBAdd(list, [[view centerYAnchor] constraintEqualToAnchor: [top centerYAnchor]], vertical);
                } else {
                    NSLayoutGuide *span = [self _newGridGuide];
                    LBAdd(list, [[span topAnchor] constraintEqualToAnchor: [top topAnchor]], required);
                    LBAdd(list, [[span bottomAnchor] constraintEqualToAnchor: [bottom bottomAnchor]], required);
                    LBAdd(list, [[view centerYAnchor] constraintEqualToAnchor: [span centerYAnchor]], required);
                }
                break;
            case NSGridCellPlacementFill:
                LBAdd(list, [[view topAnchor] constraintEqualToAnchor: [top topAnchor]], vertical);
                LBAdd(list, [[view bottomAnchor] constraintEqualToAnchor: [bottom bottomAnchor]], vertical);
                // A title filling the row hugs its text as strongly as a pop-up button beside it resists: the button decides. (Its height is fixed.)
                if (top == bottom && [view respondsToSelector: @selector(setButtonType:)] && [view intrinsicContentSize].height > 0)
                    LBAdd(list, [[top heightAnchor] constraintGreaterThanOrEqualToConstant: [view intrinsicContentSize].height],
                          MIN([view contentCompressionResistancePriorityForOrientation: NSLayoutConstraintOrientationVertical], NSLayoutPriorityRequired - 1));
                break;
            default:
                break;
            }
        }
    }
    if ([list count] > 0)
        [self addConstraints: list];
    for (NSGridRow *row in _rows)
        for (NSGridCell *cell in row->_cells)
            if (cell->_customPlacementConstraints != nil && cell->_contentView != nil &&
                ![cell->_contentView isHidden])
                [NSLayoutConstraint activateConstraints: cell->_customPlacementConstraints];
}

- (void) updateConstraints {
    if (_gridDirty) {
        _gridDirty = NO;
        [self _rebuildGridConstraints];
    }
    [super updateConstraints];
}

// A subview that is exchanged for another one hands its cell over to it. (Nib placeholders are exchanged for the
// real view this way; a cell that kept the old view would leave the new one without a place in the grid.)
- (void) replaceSubview: (NSView *) oldView with: (NSView *) newView {
    NSGridCell *cell = nil;
    if (oldView != nil && newView != nil && oldView != newView && [oldView superview] == self)
        for (NSGridRow *row in _rows)
            for (NSGridCell *candidate in row->_cells)
                if (candidate->_contentView == oldView)
                    cell = candidate;
    BOOL hiddenByGrid = cell != nil && cell->_hiddenByGrid;
    [oldView retain];
    [super replaceSubview: oldView with: newView];
    if (cell != nil && [newView superview] == self && cell->_contentView == oldView) {
        cell->_contentView = [newView retain];
        cell->_hiddenByGrid = NO;
        if (hiddenByGrid)
            [oldView setHidden: NO];
        [oldView release];
        [self _adoptContentView: newView];
        [self _gridChanged];
    }
    [oldView release];
}

- (void) willRemoveSubview: (NSView *) subview {
    [super willRemoveSubview: subview];
    for (NSGridRow *row in _rows)
        for (NSGridCell *cell in row->_cells)
            if (cell->_contentView == subview) {
                [self _gridChanged];
                return;
            }
}

@end
