#import <Foundation/NSCoder.h>

@class NSConnection;
@class NSPort;

@interface NSPortCoder : NSCoder

- (instancetype) initWithReceivePort: (NSPort *) recvPort
                            sendPort: (NSPort *) sendPort
                          components: (NSArray *) components;

+ (instancetype) portCoderWithReceivePort: (NSPort *) recvPort
                                 sendPort: (NSPort *) sendPort
                               components: (NSArray *) components;

@property (nonatomic, readonly) BOOL isBycopy;
@property (nonatomic, readonly) BOOL isByref;

- (void) encodePortObject: (NSPort *) port;
- (NSPort *) decodePortObject;

@property (nonatomic, readonly) NSConnection * connection;
- (void) dispatch;

@end


@interface NSObject (NSDistributedObjects)

@property (nonatomic, readonly) Class classForPortCoder;
- (id) replacementObjectForPortCoder: (NSPortCoder *) coder;

@end
