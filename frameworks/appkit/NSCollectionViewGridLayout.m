/*
 This file is part of Darling.

 Copyright (C) 2019 Lubos Dolezel

 Darling is free software: you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation, either version 3 of the License, or
 (at your option) any later version.

 Darling is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License
 along with Darling.  If not, see <http://www.gnu.org/licenses/>.
*/

#import <AppKit/NSCollectionViewLayout.h>
#import <AppKit/AppKitIvarLayout.h>
#import <AppKit/NSCollectionView.h>
#import <AppKit/NSCollectionViewItem.h>
#import <AppKit/NSCollectionViewLayoutAttributes.h>
#import <AppKit/NSView.h>
#include <math.h>

@interface NSCollectionViewGridLayout : NSCollectionViewLayout {
    NS_LEGACY_IVAR_PAD(_NSCollectionViewGridLayoutReserved, 140)
}
@end

typedef struct {
    NSInteger count, columns;
    NSSize cell;
} LBGrid;

// R562: what a collection view with content and an item prototype lays its items out by: rows of equal cells from the top left. A cell is at least
// minItemSize, or as large as the prototype's view where that is zero, and grows in width up to maxItemSize to fill the row.
static LBGrid gridOf(NSCollectionView *view)
{
    LBGrid grid = {0, 1, {1, 1}};
    if (view == nil || [view numberOfSections] == 0)
        return grid;
    grid.count = [view numberOfItemsInSection: 0];
    NSSize least = [view minItemSize], most = [view maxItemSize], proto = [[[view itemPrototype] view] frame].size;
    double width = [view frame].size.width;
    grid.cell.width = MAX(1, least.width > 0 ? least.width : proto.width);
    grid.cell.height = MAX(1, least.height > 0 ? least.height : proto.height);
    grid.columns = MAX(1, (NSInteger) floor(width / grid.cell.width));
    if ([view maxNumberOfColumns] > 0)
        grid.columns = MIN(grid.columns, (NSInteger) [view maxNumberOfColumns]);
    if (most.width > grid.cell.width)
        grid.cell.width = MAX(grid.cell.width, MIN(most.width, floor(width / grid.columns)));
    return grid;
}

static NSCollectionViewLayoutAttributes *attributesInGrid(LBGrid grid, NSInteger index)
{
    NSCollectionViewLayoutAttributes *attributes =
        [[NSCollectionViewLayout layoutAttributesClass] layoutAttributesForItemWithIndexPath: [NSIndexPath indexPathForItem: index inSection: 0]];
    attributes.frame = NSMakeRect((index % grid.columns) * grid.cell.width, (index / grid.columns) * grid.cell.height,
                                  grid.cell.width, grid.cell.height);
    return attributes;
}

@implementation NSCollectionViewGridLayout

- (NSSize) collectionViewContentSize {
    LBGrid grid = gridOf([self collectionView]);
    return NSMakeSize(MIN(grid.columns, grid.count) * grid.cell.width, (grid.count + grid.columns - 1) / grid.columns * grid.cell.height);
}

- (NSArray *) layoutAttributesForElementsInRect: (NSRect) rect {
    LBGrid grid = gridOf([self collectionView]);
    NSMutableArray *result = [NSMutableArray array];
    NSInteger first = MAX(0, (NSInteger) floor(NSMinY(rect) / grid.cell.height)) * grid.columns;
    NSInteger end = MIN(grid.count, MAX(0, (NSInteger) ceil(NSMaxY(rect) / grid.cell.height)) * grid.columns);
    for (NSInteger index = first; index < end; index++) {
        NSCollectionViewLayoutAttributes *attributes = attributesInGrid(grid, index);
        if (NSIntersectsRect(attributes.frame, rect))
            [result addObject: attributes];
    }
    return result;
}

- (NSCollectionViewLayoutAttributes *) layoutAttributesForItemAtIndexPath: (NSIndexPath *) path {
    LBGrid grid = gridOf([self collectionView]);
    return path != nil && path.section == 0 && path.item >= 0 && path.item < grid.count ? attributesInGrid(grid, path.item) : nil;
}

- (BOOL) shouldInvalidateLayoutForBoundsChange: (NSRect) bounds {
    return bounds.size.width != [[self collectionView] frame].size.width;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)aSelector
{
    return [NSMethodSignature signatureWithObjCTypes: "v@:"];
}

- (void)forwardInvocation:(NSInvocation *)anInvocation
{
    NSLog(@"Stub called: %@ in %@", NSStringFromSelector([anInvocation selector]), [self class]);
}

@end
