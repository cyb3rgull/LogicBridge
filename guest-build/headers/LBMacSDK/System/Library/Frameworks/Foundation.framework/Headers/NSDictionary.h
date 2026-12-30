#import <Foundation/NSObject.h>
#import <Foundation/NSEnumerator.h>

@class NSArray<ObjectType>, NSSet<ObjectType>, NSString, NSURL;

@interface NSDictionary<__covariant KeyType, __covariant ObjectType> : NSObject <NSCopying, NSMutableCopying, NSSecureCoding, NSFastEnumeration>

@property (nonatomic, readonly) NSUInteger count;
- (ObjectType)objectForKey:(KeyType)aKey;
- (NSEnumerator<KeyType> *)keyEnumerator;

@end

@interface NSDictionary<KeyType, ObjectType> (NSExtendedDictionary)

@property (nonatomic, readonly, copy) NSArray<KeyType> * allKeys;
- (NSArray<KeyType> *)allKeysForObject:(ObjectType)anObject;

@property (nonatomic, readonly, copy) NSArray<ObjectType> * allValues;
@property (nonatomic, readonly, copy) NSString * description;
@property (nonatomic, readonly, copy) NSString * descriptionInStringsFileFormat;
- (NSString *)descriptionWithLocale:(id)locale;
- (NSString *)descriptionWithLocale:(id)locale indent:(NSUInteger)level;
- (BOOL)isEqualToDictionary:(NSDictionary *)otherDictionary;
- (NSEnumerator<ObjectType> *)objectEnumerator;
- (NSArray<ObjectType> *)objectsForKeys:(NSArray<KeyType> *)keys notFoundMarker:(id)marker;
- (BOOL)writeToFile:(NSString *)path atomically:(BOOL)useAuxiliaryFile;
- (BOOL)writeToURL:(NSURL *)url atomically:(BOOL)atomically;
- (BOOL)writeToURL:(NSURL *)url error:(NSError **)error;
- (NSArray<KeyType> *)keysSortedByValueUsingSelector:(SEL)comparator;
- (void)getObjects:(ObjectType __unsafe_unretained [])objects andKeys:(KeyType __unsafe_unretained [])keys;
- (ObjectType)objectForKeyedSubscript:(id)key;
#if NS_BLOCKS_AVAILABLE
#if __BLOCKS__
- (void)enumerateKeysAndObjectsUsingBlock:(__attribute__((noescape)) void (^)(KeyType key, ObjectType obj, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)enumerateKeysAndObjectsWithOptions:(NSEnumerationOptions)opts usingBlock:(__attribute__((noescape)) void (^)(KeyType key, ObjectType obj, BOOL * _Nonnull stop))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSArray<KeyType> *)keysSortedByValueUsingComparator:(NSComparator)cmptr;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSArray<KeyType> *)keysSortedByValueWithOptions:(NSSortOptions)opts usingComparator:(__attribute__((noescape)) NSComparator)cmptr;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSSet<KeyType> *)keysOfEntriesPassingTest:(BOOL (^)(id key, id obj, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (NSSet<KeyType> *)keysOfEntriesWithOptions:(NSEnumerationOptions)opts passingTest:(__attribute__((noescape)) BOOL (^)(id key, id obj, BOOL * _Nonnull stop))predicate;
#endif /* __BLOCKS__ */
#endif

@end

@interface NSDictionary<KeyType, ObjectType> (NSDictionaryCreation)

+ (nonnull instancetype)dictionary;
+ (nonnull instancetype)dictionaryWithObject:(ObjectType)object forKey:(KeyType <NSCopying>)key;
+ (nonnull instancetype)dictionaryWithObjects:(const ObjectType _Nonnull [_Nullable])objects forKeys:(const KeyType <NSCopying> _Nonnull [_Nullable])keys count:(NSUInteger)cnt;
+ (nonnull instancetype)dictionaryWithObjectsAndKeys:(ObjectType)firstObject, ... NS_REQUIRES_NIL_TERMINATION;
+ (nonnull instancetype)dictionaryWithDictionary:(NSDictionary<KeyType, ObjectType> *)dict;
+ (nonnull instancetype)dictionaryWithObjects:(NSArray<ObjectType> *)objects forKeys:(NSArray<KeyType> *)keys;
+ (instancetype)dictionaryWithContentsOfFile:(NSString *)path;
+ (instancetype)dictionaryWithContentsOfURL:(NSURL *)url;
+ (instancetype)dictionaryWithContentsOfURL:(NSURL *)url error:(NSError **)error;
- (nonnull instancetype)initWithObjects:(const ObjectType _Nonnull [_Nullable])objects forKeys:(const KeyType <NSCopying> _Nonnull [_Nullable])keys count:(NSUInteger)cnt;
- (nonnull instancetype)initWithObjectsAndKeys:(ObjectType)firstObject, ... NS_REQUIRES_NIL_TERMINATION;
- (nonnull instancetype)initWithDictionary:(NSDictionary<KeyType, ObjectType> *)otherDictionary;
- (nonnull instancetype)initWithDictionary:(NSDictionary<KeyType, ObjectType> *)otherDictionary copyItems:(BOOL)flag;
- (nonnull instancetype)initWithObjects:(NSArray<ObjectType> *)objects forKeys:(NSArray<KeyType> *)keys;
- (instancetype)initWithContentsOfFile:(NSString *)path;
- (instancetype)initWithContentsOfURL:(NSURL *)url;
- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)error;

@end

@interface NSMutableDictionary<KeyType, ObjectType> : NSDictionary<KeyType, ObjectType>

- (void)removeObjectForKey:(KeyType)aKey;
- (void)setObject:(ObjectType)anObject forKey:(KeyType <NSCopying>)aKey;

@end

@interface NSMutableDictionary<KeyType, ObjectType> (NSExtendedMutableDictionary)

- (void)addEntriesFromDictionary:(NSDictionary<KeyType, ObjectType> *)otherDictionary;
- (void)removeAllObjects;
- (void)removeObjectsForKeys:(NSArray<KeyType> *)keyArray;
@property (nonatomic, copy) NSDictionary<KeyType, ObjectType> * dictionary;
- (void)setObject:(ObjectType)obj forKeyedSubscript:(KeyType <NSCopying>)key;

@end

@interface NSMutableDictionary<KeyType, ObjectType> (NSMutableDictionaryCreation)

+ (nonnull instancetype)dictionaryWithCapacity:(NSUInteger)numItems;
- (nonnull instancetype)initWithCapacity:(NSUInteger)numItems;

@end

@interface NSDictionary<KeyType, ObjectType> (NSSharedKeySetDictionary)

+ (id)sharedKeySetForKeys:(NSArray<KeyType> *)keys;

@end

@interface NSMutableDictionary<KeyType, ObjectType> (NSSharedKeySetDictionary)

+ (nonnull instancetype)dictionaryWithSharedKeySet:(id)keyset;

@end

@interface NSDictionary<K, V> (NSGenericFastEnumeraiton) <NSFastEnumeration>
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state objects:(K __unsafe_unretained [])buffer count:(NSUInteger)len;
@end
