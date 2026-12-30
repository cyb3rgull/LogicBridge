#import <Foundation/NSObject.h>
#import <Foundation/NSRange.h>

typedef struct RangeList RangeList;
typedef struct NSIndexSetCache NSIndexSetCache;

@interface NSIndexSet : NSObject <NSCopying, NSMutableCopying, NSSecureCoding>
{
@package
    struct {
        unsigned int _isEmpty:1;
        unsigned int _hasSingleRange:1;
        unsigned int _cacheValid:1;
        unsigned int _arrayBinderController:29;
    } _indexSetFlags;
    
    union {
        struct {
            NSRange _range;
        } _singleRange;
        struct {
            RangeList *_data;
            NSIndexSetCache *_cache;
        } _multipleRanges;
    } _internal;
}

+ (nonnull instancetype)indexSet;
+ (nonnull instancetype)indexSetWithIndex:(NSUInteger)value;
+ (nonnull instancetype)indexSetWithIndexesInRange:(NSRange)range;
- (nonnull instancetype)init;
- (nonnull instancetype)initWithIndex:(NSUInteger)value;
- (nonnull instancetype)initWithIndexesInRange:(NSRange)range;
- (nonnull instancetype)initWithIndexSet:(NSIndexSet *)indexSet;
- (BOOL)isEqualToIndexSet:(NSIndexSet *)indexSet;
@property (nonatomic, readonly) NSUInteger count;
@property (nonatomic, readonly) NSUInteger firstIndex;
@property (nonatomic, readonly) NSUInteger lastIndex;
- (NSUInteger)indexGreaterThanIndex:(NSUInteger)value;
- (NSUInteger)indexLessThanIndex:(NSUInteger)value;
- (NSUInteger)indexGreaterThanOrEqualToIndex:(NSUInteger)value;
- (NSUInteger)indexLessThanOrEqualToIndex:(NSUInteger)value;
- (NSUInteger)getIndexes:(NSUInteger *)indexBuffer maxCount:(NSUInteger)bufferSize inIndexRange:(NSRangePointer)range;
- (NSUInteger)countOfIndexesInRange:(NSRange)range;
- (BOOL)containsIndex:(NSUInteger)value;
- (BOOL)containsIndexesInRange:(NSRange)range;
- (BOOL)containsIndexes:(NSIndexSet *)indexSet;
- (BOOL)intersectsIndexesInRange:(NSRange)range;
#if NS_BLOCKS_AVAILABLE
#if __BLOCKS__
- (void)enumerateIndexesUsingBlock:(__attribute__((noescape)) void (^)(NSUInteger idx, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateIndexesWithOptions:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(NSUInteger idx, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateIndexesInRange:(NSRange)range options:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(NSUInteger idx, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSUInteger)indexPassingTest:(BOOL (^)(NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSUInteger)indexWithOptions:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSUInteger)indexInRange:(NSRange)range options:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSIndexSet * _Nonnull)indexesPassingTest:(BOOL (^)(NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSIndexSet * _Nonnull)indexesWithOptions:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSIndexSet * _Nonnull)indexesInRange:(NSRange)range options:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateRangesUsingBlock:(__attribute__((noescape)) void (^)(NSRange range, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateRangesWithOptions:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(NSRange range, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateRangesInRange:(NSRange)range options:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(NSRange range, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#endif

@end

@interface NSMutableIndexSet : NSIndexSet

- (void)addIndexes:(NSIndexSet *)indexSet;
- (void)removeIndexes:(NSIndexSet *)indexSet;
- (void)removeAllIndexes;
- (void)addIndex:(NSUInteger)value;
- (void)removeIndex:(NSUInteger)value;
- (void)addIndexesInRange:(NSRange)range;
- (void)removeIndexesInRange:(NSRange)range;
- (void)shiftIndexesStartingAtIndex:(NSUInteger)index by:(NSInteger)delta;

@end
