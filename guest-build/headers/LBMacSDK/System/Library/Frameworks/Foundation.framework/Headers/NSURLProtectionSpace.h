#import <Foundation/NSObject.h>
#import <Security/Security.h>

@class NSString, NSArray;

FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceHTTP;
FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceHTTPS;
FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceFTP;
FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceHTTPProxy;
FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceHTTPSProxy;
FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceFTPProxy;
FOUNDATION_EXPORT NSString * const NSURLProtectionSpaceSOCKSProxy;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodDefault;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodHTTPBasic;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodHTTPDigest;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodHTMLForm;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodNTLM;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodNegotiate;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodClientCertificate;
FOUNDATION_EXPORT NSString * const NSURLAuthenticationMethodServerTrust;
// NSURLAuthenticationMethodOAuth
// NSURLAuthenticationMethodXMobileMeAuthToken

@class NSURLProtectionSpaceInternal;

@interface NSURLProtectionSpace : NSObject <NSCoding, NSCopying>
{
    NSURLProtectionSpaceInternal *_internal;
}
- (id)initWithHost:(NSString *)host port:(NSInteger)port protocol:(NSString *)protocol realm:(NSString *)realm authenticationMethod:(NSString *)authenticationMethod;
- (id)initWithProxyHost:(NSString *)host port:(NSInteger)port type:(NSString *)type realm:(NSString *)realm  authenticationMethod:(NSString *)authenticationMethod;
@property (nonatomic, readonly, copy) NSString * realm;
@property (nonatomic, readonly) BOOL receivesCredentialSecurely;
- (BOOL)isProxy;
@property (nonatomic, readonly, copy) NSString * host;
@property (nonatomic, readonly) NSInteger port;
@property (nonatomic, readonly, copy) NSString * proxyType;
@property (nonatomic, readonly, copy) NSString * protocol;
@property (nonatomic, readonly, copy) NSString * authenticationMethod;

@end

@interface NSURLProtectionSpace (NSClientCertificateSpace)

@property (nonatomic, readonly, copy) NSArray * distinguishedNames;

@end

@interface NSURLProtectionSpace(NSServerTrustValidationSpace)

@property (nonatomic, readonly) SecTrustRef serverTrust;

@end
