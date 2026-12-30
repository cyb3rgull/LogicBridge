#import <Foundation/NSObject.h>
#import <Foundation/NSSet.h>
#import <libkern/OSAtomic.h>

@class NSString, NSCache;

@protocol NSCacheDelegate <NSObject>
@optional
- (void)cache:(NSCache *)cache willEvictObject:(id)obj;
@end

typedef struct __CFDictionary* CFMutableDictionaryRef;

@interface NSCache : NSObject {
    CFMutableDictionaryRef _objects;
    NSMutableSet *_discardableObjects;
    NSString *_cacheName;
    NSInteger _countLimit;
    NSInteger _costLimit;
    NSInteger _currentCost;
    BOOL _evictsContent;
    OSSpinLock _accessLock;
    id _delegate;
    
    struct {
        unsigned willEvictObject : 1;
    } _delegateHas;
}

@property (nonatomic, copy) NSString * name;
@property (nonatomic, strong) id <NSCacheDelegate> delegate;
- (id)objectForKey:(id)key;
- (void)setObject:(id)obj forKey:(id)key;
- (void)setObject:(id)obj forKey:(id)key cost:(NSUInteger)cost;
- (void)removeObjectForKey:(id)key;
- (void)removeAllObjects;
@property (nonatomic, assign) NSUInteger totalCostLimit;
@property (nonatomic, assign) NSUInteger countLimit;
@property (nonatomic, assign) BOOL evictsObjectsWithDiscardedContent;

@end
