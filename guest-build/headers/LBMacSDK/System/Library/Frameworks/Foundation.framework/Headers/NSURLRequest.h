#import <Foundation/NSObject.h>
#import <Foundation/NSDate.h>

@class NSData, NSDictionary, NSInputStream, NSString, NSURL;

typedef NS_ENUM(NSUInteger, NSURLRequestCachePolicy) {
    NSURLRequestUseProtocolCachePolicy                = 0,
    NSURLRequestReloadIgnoringLocalCacheData          = 1,
    NSURLRequestReloadIgnoringLocalAndRemoteCacheData = 4,
    NSURLRequestReloadIgnoringCacheData               = NSURLRequestReloadIgnoringLocalCacheData,
    NSURLRequestReturnCacheDataElseLoad               = 2,
    NSURLRequestReturnCacheDataDontLoad               = 3,
    NSURLRequestReloadRevalidatingCacheData           = 5,
};

typedef NS_ENUM(NSUInteger, NSURLRequestNetworkServiceType) {
    NSURLNetworkServiceTypeDefault    = 0,
    NSURLNetworkServiceTypeVoIP       = 1,
    NSURLNetworkServiceTypeVideo      = 2,
    NSURLNetworkServiceTypeBackground = 3,
    NSURLNetworkServiceTypeVoice      = 4
};

@class NSURLRequestInternal;

@interface NSURLRequest : NSObject <NSSecureCoding, NSCopying, NSMutableCopying>
{
    NSURLRequestInternal *_internal;
}

+ (id)requestWithURL:(NSURL *)URL;
+ (id)requestWithURL:(NSURL *)URL cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeoutInterval:(NSTimeInterval)timeoutInterval;
- (id)initWithURL:(NSURL *)URL;
- (id)initWithURL:(NSURL *)URL cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeoutInterval:(NSTimeInterval)timeoutInterval;
@property (nonatomic, readonly, copy) NSURL * URL;
@property (nonatomic, readonly) NSURLRequestCachePolicy cachePolicy;
@property (nonatomic, readonly) NSTimeInterval timeoutInterval;
@property (nonatomic, readonly, copy) NSURL * mainDocumentURL;
@property (nonatomic, readonly) NSURLRequestNetworkServiceType networkServiceType;
@property (readonly) BOOL allowsCellularAccess;
@property (readonly) BOOL allowsExpensiveNetworkAccess;
@property (readonly) BOOL allowsConstrainedNetworkAccess;

@end

@interface NSMutableURLRequest : NSURLRequest

@property (nonatomic, copy) NSURL * URL;
@property (nonatomic, assign) NSURLRequestCachePolicy cachePolicy;
@property (nonatomic, assign) NSTimeInterval timeoutInterval;
@property (nonatomic, copy) NSURL * mainDocumentURL;
@property (nonatomic, assign) NSURLRequestNetworkServiceType networkServiceType;
@property BOOL allowsCellularAccess;
@property BOOL allowsExpensiveNetworkAccess;
@property BOOL allowsConstrainedNetworkAccess;

@end

@interface NSURLRequest (NSHTTPURLRequest)

@property (nonatomic, readonly, copy) NSString * HTTPMethod;
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *allHTTPHeaderFields;
- (NSString *)valueForHTTPHeaderField:(NSString *)field;
@property (nonatomic, readonly, copy) NSData * HTTPBody;
@property (nonatomic, readonly) NSInputStream * HTTPBodyStream;
@property (nonatomic, readonly) BOOL HTTPShouldHandleCookies;
@property (nonatomic, readonly) BOOL HTTPShouldUsePipelining;

@end

@interface NSMutableURLRequest (NSMutableHTTPURLRequest)

@property (nonatomic, copy) NSString * HTTPMethod;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *allHTTPHeaderFields;
- (void)setValue:(NSString *)value forHTTPHeaderField:(NSString *)field;
- (void)addValue:(NSString *)value forHTTPHeaderField:(NSString *)field;
@property (nonatomic, copy) NSData * HTTPBody;
@property (nonatomic, strong) NSInputStream * HTTPBodyStream;
@property (nonatomic, assign) BOOL HTTPShouldHandleCookies;
@property (nonatomic, assign) BOOL HTTPShouldUsePipelining;

@end
