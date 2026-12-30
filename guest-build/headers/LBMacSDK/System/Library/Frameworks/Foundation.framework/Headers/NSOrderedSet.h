#import <Foundation/NSObject.h>
#import <Foundation/NSRange.h>
#import <Foundation/NSEnumerator.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSOrderedCollectionDifference.h>

@class NSArray, NSIndexSet, NSLocale, NSSet, NSString;

@interface NSOrderedSet<__covariant ObjectType> : NSObject <NSCopying, NSMutableCopying, NSSecureCoding, NSFastEnumeration>

+ (nonnull instancetype)orderedSet;
+ (nonnull instancetype)orderedSetWithObject:(id)object;
+ (nonnull instancetype)orderedSetWithObjects:(const id [])objects count:(NSUInteger)count;
+ (nonnull instancetype)orderedSetWithObjects:(id)firstObj, ... NS_REQUIRES_NIL_TERMINATION;
+ (nonnull instancetype)orderedSetWithOrderedSet:(NSOrderedSet *)set;
+ (nonnull instancetype)orderedSetWithOrderedSet:(NSOrderedSet *)set range:(NSRange)range copyItems:(BOOL)flag;
+ (nonnull instancetype)orderedSetWithArray:(NSArray *)array;
+ (nonnull instancetype)orderedSetWithArray:(NSArray *)array range:(NSRange)range copyItems:(BOOL)flag;
+ (nonnull instancetype)orderedSetWithSet:(NSSet *)set;
+ (nonnull instancetype)orderedSetWithSet:(NSSet *)set copyItems:(BOOL)flag;
- (nonnull instancetype)init;
- (nonnull instancetype)initWithObject:(id)object;
- (nonnull instancetype)initWithObjects:(const id [])objects count:(NSUInteger)count;
- (nonnull instancetype)initWithObjects:(id)firstObj, ... NS_REQUIRES_NIL_TERMINATION;
- (nonnull instancetype)initWithOrderedSet:(NSOrderedSet *)set;
- (nonnull instancetype)initWithOrderedSet:(NSOrderedSet *)set copyItems:(BOOL)flag;
- (nonnull instancetype)initWithOrderedSet:(NSOrderedSet *)set range:(NSRange)range copyItems:(BOOL)flag;
- (nonnull instancetype)initWithArray:(NSArray *)array;
- (nonnull instancetype)initWithArray:(NSArray *)set copyItems:(BOOL)flag;
- (nonnull instancetype)initWithArray:(NSArray *)set range:(NSRange)range copyItems:(BOOL)flag;
- (nonnull instancetype)initWithSet:(NSSet *)set;
- (nonnull instancetype)initWithSet:(NSSet *)set copyItems:(BOOL)flag;

@property (nonatomic, readonly) NSUInteger count;
- (id)objectAtIndex:(NSUInteger)idx;
- (NSUInteger)indexOfObject:(id)object;
- (void)getObjects:(id __unsafe_unretained [])objects range:(NSRange)range;
- (NSArray *)objectsAtIndexes:(NSIndexSet *)indexes;
@property (nonatomic, readonly) id firstObject;
@property (nonatomic, readonly) id lastObject;
- (BOOL)isEqualToOrderedSet:(NSOrderedSet *)other;
- (BOOL)containsObject:(id)object;
- (BOOL)intersectsOrderedSet:(NSOrderedSet *)other;
- (BOOL)intersectsSet:(NSSet *)set;
- (BOOL)isSubsetOfOrderedSet:(NSOrderedSet *)other;
- (BOOL)isSubsetOfSet:(NSSet *)set;
- (id)objectAtIndexedSubscript:(NSUInteger)idx;
- (NSEnumerator *)objectEnumerator;
- (NSEnumerator *)reverseObjectEnumerator;
@property (nonatomic, readonly, copy) NSOrderedSet * reversedOrderedSet;
@property (nonatomic, readonly, copy) NSArray * array;
- (NSSet *)set;
#if NS_BLOCKS_AVAILABLE
#if __BLOCKS__
- (void)enumerateObjectsUsingBlock:(__attribute__((noescape)) void (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateObjectsWithOptions:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateObjectsAtIndexes:(NSIndexSet *)s options:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSUInteger)indexOfObjectPassingTest:(BOOL (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSUInteger)indexOfObjectWithOptions:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSUInteger)indexOfObjectAtIndexes:(NSIndexSet *)s options:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSIndexSet *)indexesOfObjectsPassingTest:(BOOL (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSIndexSet *)indexesOfObjectsWithOptions:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSIndexSet *)indexesOfObjectsAtIndexes:(NSIndexSet *)s options:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(id obj, NSUInteger idx, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
#if __BLOCKS__
#endif /* __BLOCKS__ */
- (NSUInteger)indexOfObject:(id)object inSortedRange:(NSRange)range options:(NSBinarySearchingOptions)opts usingComparator:(__attribute__((noescape)) NSComparator)comparator; // binary search
- (NSArray *)sortedArrayUsingComparator:(NSComparator)comparator;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSArray *)sortedArrayWithOptions:(NSSortOptions)opts usingComparator:(__attribute__((noescape)) NSComparator)comparator;
#endif /* __BLOCKS__ */
#endif
@property (nonatomic, readonly, copy) NSString * description;
- (NSString *)descriptionWithLocale:(NSLocale *)locale;
- (NSString *)descriptionWithLocale:(NSLocale *)locale indent:(NSUInteger)level;

@end

@interface NSMutableOrderedSet<ObjectType> : NSOrderedSet<ObjectType>

- (void)insertObject:(id)object atIndex:(NSUInteger)idx;
- (void)removeObjectAtIndex:(NSUInteger)idx;
- (void)replaceObjectAtIndex:(NSUInteger)idx withObject:(id)object;
- (void)addObject:(id)object;
- (void)addObjects:(const id [])objects count:(NSUInteger)count;
- (void)addObjectsFromArray:(NSArray *)array;
- (void)exchangeObjectAtIndex:(NSUInteger)idx1 withObjectAtIndex:(NSUInteger)idx2;
- (void)moveObjectsAtIndexes:(NSIndexSet *)indexes toIndex:(NSUInteger)idx;
- (void)insertObjects:(NSArray *)objects atIndexes:(NSIndexSet *)indexes;
- (void)setObject:(id)obj atIndex:(NSUInteger)idx;
- (void)setObject:(id)obj atIndexedSubscript:(NSUInteger)idx;
- (void)replaceObjectsInRange:(NSRange)range withObjects:(const id [])objects count:(NSUInteger)count;
- (void)replaceObjectsAtIndexes:(NSIndexSet *)indexes withObjects:(NSArray *)objects;
- (void)removeObjectsInRange:(NSRange)range;
- (void)removeObjectsAtIndexes:(NSIndexSet *)indexes;
- (void)removeAllObjects;
- (void)removeObject:(id)object;
- (void)removeObjectsInArray:(NSArray *)array;
- (void)intersectOrderedSet:(NSOrderedSet *)other;
- (void)minusOrderedSet:(NSOrderedSet *)other;
- (void)unionOrderedSet:(NSOrderedSet *)other;
- (void)intersectSet:(NSSet *)other;
- (void)minusSet:(NSSet *)other;
- (void)unionSet:(NSSet *)other;
#if NS_BLOCKS_AVAILABLE
#if __BLOCKS__
- (void)sortUsingComparator:(NSComparator)comparitor;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)sortWithOptions:(NSSortOptions)opts usingComparator:(__attribute__((noescape)) NSComparator)comparitor;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)sortRange:(NSRange)range options:(NSSortOptions)opts usingComparator:(__attribute__((noescape)) NSComparator)comparator;
#endif /* __BLOCKS__ */
#endif
+ (nonnull instancetype)orderedSetWithCapacity:(NSUInteger)capacity;
- (nonnull instancetype)initWithCapacity:(NSUInteger)capacity;
- (nonnull instancetype)init;

@end

NS_SWIFT_UNAVAILABLE("NSOrderedSet diffing methods are not available in Swift, use Collection.difference(from:) instead")
@interface NSOrderedSet<ObjectType> (NSOrderedSetDiffing)

#if __BLOCKS__
- (NSOrderedCollectionDifference<ObjectType> *)differenceFromOrderedSet:(NSOrderedSet<ObjectType> *)other withOptions:(NSOrderedCollectionDifferenceCalculationOptions)options usingEquivalenceTest:(BOOL (NS_NOESCAPE ^)(ObjectType obj1, ObjectType obj2))block;
#endif /* __BLOCKS__ */
- (NSOrderedCollectionDifference<ObjectType> *)differenceFromOrderedSet:(NSOrderedSet<ObjectType> *)other withOptions:(NSOrderedCollectionDifferenceCalculationOptions)options;
- (NSOrderedCollectionDifference<ObjectType> *)differenceFromOrderedSet:(NSOrderedSet<ObjectType> *)other;
- (NSOrderedSet<ObjectType> *)orderedSetByApplyingDifference:(NSOrderedCollectionDifference<ObjectType> *)difference;

@end

NS_SWIFT_UNAVAILABLE("NSMutableOrderedSet diffing methods are not available in Swift")
@interface NSMutableOrderedSet<ObjectType> (NSMutableOrderedSetDiffing)

- (void)applyDifference:(NSOrderedCollectionDifference<ObjectType> *)difference;

@end
