#import <Foundation/NSObject.h>

@class NSMethodSignature, NSMutableArray;

@interface NSInvocation : NSObject
{
    void *_frame;
    void *_retdata;
    NSMethodSignature *_signature;
    NSMutableArray *_container;
    uint8_t _retainedArgs;
    uint8_t _reserved[15];
}

+ (NSInvocation *)invocationWithMethodSignature:(NSMethodSignature *)sig;
@property (nonatomic, readonly) NSMethodSignature * methodSignature;
- (void)retainArguments;
@property (nonatomic, readonly) BOOL argumentsRetained;
@property (nonatomic, strong) id target;
@property (nonatomic, assign) SEL selector;
- (void)getReturnValue:(void *)retLoc;
- (void)setReturnValue:(void *)retLoc;
- (void)getArgument:(void *)argumentLocation atIndex:(NSInteger)idx;
- (void)setArgument:(void *)argumentLocation atIndex:(NSInteger)idx;
- (void)invoke;
- (void)invokeWithTarget:(id)target;

@end
