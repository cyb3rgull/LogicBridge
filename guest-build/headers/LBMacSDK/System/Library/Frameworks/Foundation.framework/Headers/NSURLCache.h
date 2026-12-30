#import <Foundation/NSObject.h>

typedef NS_ENUM(NSUInteger, NSURLCacheStoragePolicy) {
    NSURLCacheStorageAllowed,
    NSURLCacheStorageAllowedInMemoryOnly,
    NSURLCacheStorageNotAllowed,
};

@class NSData, NSDictionary, NSURLRequest, NSURLResponse;

// DARLING: CFCachedURLResponseRef is CFNetwork's private type; SDK consumers,
// which may declare it themselves, see the ivar as a plain pointer
#ifdef DARLING
typedef struct _CFCachedURLResponse* CFCachedURLResponseRef;
#endif

@interface NSCachedURLResponse : NSObject <NSCoding, NSCopying>
{
    NSURLResponse* _response;
#ifdef DARLING
    CFCachedURLResponseRef _cachedResponseRef;
#else
    void *_cachedResponseRef; // a CFCachedURLResponseRef
#endif
}

- (id)initWithResponse:(NSURLResponse *)response data:(NSData *)data;
- (id)initWithResponse:(NSURLResponse *)response data:(NSData *)data userInfo:(NSDictionary *)userInfo storagePolicy:(NSURLCacheStoragePolicy)storagePolicy;
@property (nonatomic, readonly) NSURLResponse * response;
@property (nonatomic, readonly, copy) NSData * data;
@property (nonatomic, readonly, copy) NSDictionary * userInfo;
@property (nonatomic, readonly) NSURLCacheStoragePolicy storagePolicy;

@end

// DARLING: CFURLCacheRef is CFNetwork's private type; SDK consumers, which may
// declare it themselves, see the ivar as a plain pointer
#ifdef DARLING
typedef struct _CFURLCache* CFURLCacheRef;
#endif

@interface NSURLCache : NSObject
{
#ifdef DARLING
    CFURLCacheRef _cacheRef;
#else
    void *_cacheRef; // a CFURLCacheRef
#endif
}

@property (class, nonatomic, readonly) NSURLCache * sharedURLCache;
+ (void)setSharedURLCache:(NSURLCache *)cache;
- (id)initWithMemoryCapacity:(NSUInteger)memoryCapacity diskCapacity:(NSUInteger)diskCapacity diskPath:(NSString *)path;
- (id)initWithMemoryCapacity:(NSUInteger)memoryCapacity diskCapacity:(NSUInteger)diskCapacity directoryURL:(NSURL *)directoryURL;
- (NSCachedURLResponse *)cachedResponseForRequest:(NSURLRequest *)request;
- (void)storeCachedResponse:(NSCachedURLResponse *)cachedResponse forRequest:(NSURLRequest *)request;
- (void)removeCachedResponseForRequest:(NSURLRequest *)request;
- (void)removeAllCachedResponses;
@property (nonatomic, assign) NSUInteger memoryCapacity;
@property (nonatomic, assign) NSUInteger diskCapacity;
@property (nonatomic, readonly) NSUInteger currentMemoryUsage;
@property (nonatomic, readonly) NSUInteger currentDiskUsage;

@end
