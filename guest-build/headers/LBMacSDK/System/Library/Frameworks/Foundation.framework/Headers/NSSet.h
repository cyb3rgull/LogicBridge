#import <Foundation/NSObject.h>
#import <Foundation/NSEnumerator.h>

@class NSArray, NSDictionary, NSString;

@interface NSSet<__covariant ObjectType> : NSObject <NSCopying, NSMutableCopying, NSSecureCoding, NSFastEnumeration>

@property (nonatomic, readonly) NSUInteger count;
- (ObjectType)member:(ObjectType)object;
- (NSEnumerator<ObjectType> *)objectEnumerator;

@end

@interface NSSet<__covariant ObjectType> (NSExtendedSet)

@property (nonatomic, readonly, copy) NSArray * allObjects;
- (ObjectType)anyObject;
- (BOOL)containsObject:(ObjectType)anObject;
@property (nonatomic, readonly, copy) NSString * description;
- (NSString *)descriptionWithLocale:(id)locale;
- (BOOL)intersectsSet:(NSSet *)other;
- (BOOL)isEqualToSet:(NSSet *)other;
- (BOOL)isSubsetOfSet:(NSSet *)other;
- (void)makeObjectsPerformSelector:(SEL)sel;
- (void)makeObjectsPerformSelector:(SEL)sel withObject:(id)argument;
- (NSSet<ObjectType> *)setByAddingObject:(ObjectType)anObject;
- (NSSet<ObjectType> *)setByAddingObjectsFromSet:(NSSet<ObjectType> *)other;
- (NSSet<ObjectType> *)setByAddingObjectsFromArray:(NSArray<ObjectType> *)other;
#if NS_BLOCKS_AVAILABLE
#if __BLOCKS__
- (void)enumerateObjectsUsingBlock:(__attribute__((noescape)) void (^)(ObjectType obj, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateObjectsWithOptions:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(ObjectType obj, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSSet *)objectsPassingTest:(BOOL (^)(ObjectType obj, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSSet *)objectsWithOptions:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(ObjectType obj, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#endif

@end

@interface NSSet<__covariant ObjectType> (NSSetCreation)

+ (nonnull instancetype)set;
+ (nonnull instancetype)setWithObject:(id)object;
+ (nonnull instancetype)setWithObjects:(const ObjectType _Nonnull [_Nullable])objects count:(NSUInteger)cnt;
+ (nonnull instancetype)setWithObjects:(ObjectType)firstObj, ... NS_REQUIRES_NIL_TERMINATION;
+ (nonnull instancetype)setWithSet:(NSSet<ObjectType> *)set;
+ (nonnull instancetype)setWithArray:(NSArray<ObjectType> *)array;
- (nonnull instancetype)initWithObjects:(const ObjectType _Nonnull [_Nullable])objects count:(NSUInteger)cnt;
- (nonnull instancetype)initWithObjects:(ObjectType)firstObj, ... NS_REQUIRES_NIL_TERMINATION;
- (nonnull instancetype)initWithSet:(NSSet<ObjectType> *)set;
- (nonnull instancetype)initWithSet:(NSSet<ObjectType> *)set copyItems:(BOOL)flag;
- (nonnull instancetype)initWithArray:(NSArray<ObjectType> *)array;

@end

@interface NSMutableSet<__covariant ObjectType> : NSSet

- (void)addObject:(ObjectType)object;
- (void)removeObject:(ObjectType)object;

@end

@interface NSMutableSet<__covariant ObjectType> (NSExtendedMutableSet)

- (void)addObjectsFromArray:(NSArray<ObjectType> *)array;
- (void)intersectSet:(NSSet<ObjectType> *)other;
- (void)minusSet:(NSSet<ObjectType> *)other;
- (void)removeAllObjects;
- (void)unionSet:(NSSet<ObjectType> *)other;

- (void)setSet:(NSSet<ObjectType> *)other;

@end

@interface NSMutableSet (NSMutableSetCreation)

+ (id)setWithCapacity:(NSUInteger)numItems;
- (id)initWithCapacity:(NSUInteger)numItems;

@end

typedef struct __CFBag* CFMutableBagRef;
@interface NSCountedSet<__covariant ObjectType> : NSMutableSet
{
    CFMutableBagRef _table;
    void *_reserved;
}

- (nonnull instancetype)initWithCapacity:(NSUInteger)numItems;
- (nonnull instancetype)initWithArray:(NSArray<ObjectType> *)array;
- (nonnull instancetype)initWithSet:(NSSet<ObjectType> *)set;
- (NSUInteger)countForObject:(ObjectType)object;
- (NSEnumerator<ObjectType> *)objectEnumerator;
- (void)addObject:(ObjectType)object;
- (void)removeObject:(ObjectType)object;

@end
