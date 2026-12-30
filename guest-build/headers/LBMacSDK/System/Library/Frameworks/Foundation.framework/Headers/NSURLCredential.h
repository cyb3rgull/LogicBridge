#import <Foundation/NSObject.h>
#import <Security/Security.h>

@class NSString, NSArray;

typedef NS_ENUM(NSUInteger, NSURLCredentialPersistence) {
    NSURLCredentialPersistenceNone,
    NSURLCredentialPersistenceForSession,
    NSURLCredentialPersistencePermanent,
    NSURLCredentialPersistenceSynchronizable
};

@interface NSURLCredential : NSObject <NSCoding, NSCopying>

@property (nonatomic, readonly) NSURLCredentialPersistence persistence;

@end

@interface NSURLCredential (NSInternetPassword)

+ (NSURLCredential *)credentialWithUser:(NSString *)user password:(NSString *)password persistence:(NSURLCredentialPersistence)persistence;
- (id)initWithUser:(NSString *)user password:(NSString *)password persistence:(NSURLCredentialPersistence)persistence;
@property (nonatomic, readonly, copy) NSString * user;
@property (nonatomic, readonly, copy) NSString * password;
@property (nonatomic, readonly) BOOL hasPassword;

@end

@interface NSURLCredential (NSClientCertificate)

+ (NSURLCredential *)credentialWithIdentity:(SecIdentityRef)identity certificates:(NSArray *)certArray persistence:(NSURLCredentialPersistence)persistence NS_AVAILABLE(10_6, 3_0);
- (id)initWithIdentity:(SecIdentityRef)identity certificates:(NSArray *)certArray persistence:(NSURLCredentialPersistence) persistence NS_AVAILABLE(10_6, 3_0);
@property (nonatomic, readonly) SecIdentityRef identity;
@property (nonatomic, readonly, copy) NSArray * certificates;

@end

@interface NSURLCredential(NSServerTrust)

+ (NSURLCredential *)credentialForTrust:(SecTrustRef)trust;
- (id)initWithTrust:(SecTrustRef)trust;

@end
