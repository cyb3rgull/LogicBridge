#import <Foundation/NSObject.h>

@interface NSGarbageCollector : NSObject
@property (class, nonatomic, readonly) NSGarbageCollector* defaultCollector;
-(void)disable;
-(void)enable;
@property (nonatomic, readonly) BOOL isEnabled;
@property (nonatomic, readonly) BOOL isCollecting;
- (void)collectExhaustively;
- (void)collectIfNeeded;
- (void)disableCollectorForPointer:(const void *)ptr;
- (void)enableCollectorForPointer:(const void *)ptr;
- (NSZone *)zone;
@end
