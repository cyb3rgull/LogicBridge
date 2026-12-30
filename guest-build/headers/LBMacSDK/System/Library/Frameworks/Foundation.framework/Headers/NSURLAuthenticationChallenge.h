#import <Foundation/NSObject.h>

@class NSURLAuthenticationChallenge, NSURLCredential, NSURLProtectionSpace, NSURLResponse, NSError;

@protocol NSURLAuthenticationChallengeSender <NSObject>
@required

- (void)useCredential:(NSURLCredential *)credential forAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge;
- (void)continueWithoutCredentialForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge;
- (void)cancelAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge;

@optional

- (void)performDefaultHandlingForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge;
- (void)rejectProtectionSpaceAndContinueWithChallenge:(NSURLAuthenticationChallenge *)challenge;

@end

@interface NSURLAuthenticationChallenge : NSObject <NSCoding>
{
    NSURLProtectionSpace *_protectionSpace;
    NSURLCredential *_proposedCredential;
    NSInteger _previousFailureCount;
    NSURLResponse *_failureResponse;
    NSError *_error;
    id<NSURLAuthenticationChallengeSender> _sender;
}

- (id)initWithProtectionSpace:(NSURLProtectionSpace *)space proposedCredential:(NSURLCredential *)credential previousFailureCount:(NSInteger)previousFailureCount failureResponse:(NSURLResponse *)response error:(NSError *)error sender:(id<NSURLAuthenticationChallengeSender>)sender;
- (id)initWithAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge sender:(id<NSURLAuthenticationChallengeSender>)sender;
@property (nonatomic, readonly) NSURLProtectionSpace * protectionSpace;
@property (nonatomic, readonly) NSURLCredential * proposedCredential;
@property (nonatomic, readonly) NSInteger previousFailureCount;
@property (nonatomic, readonly) NSURLResponse * failureResponse;
@property (nonatomic, readonly) NSError * error;
@property (nonatomic, readonly) id<NSURLAuthenticationChallengeSender> sender;

@end
