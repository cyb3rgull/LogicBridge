#import <Foundation/NSObject.h>
#import <Foundation/NSDate.h>
#import <pthread.h>

@class NSArray, NSMutableDictionary, NSDate, NSMutableArray;

#ifdef DARLING
@class NSLock;
#endif

FOUNDATION_EXPORT NSString * const NSWillBecomeMultiThreadedNotification;
FOUNDATION_EXPORT NSString * const NSDidBecomeSingleThreadedNotification;
FOUNDATION_EXPORT NSString * const NSThreadWillExitNotification;

typedef enum {
    NSThreadCreated,
    NSThreadStarted,
    NSThreadRunning,
    NSThreadCancelling,
    NSThreadEnding,
    NSThreadFinished
} NSThreadState;

@interface NSThread : NSObject
{
@package
    pthread_t _thread;
    pthread_attr_t _attr;
    NSString *_name;
    NSMutableDictionary *_threadDictionary;
    NSThreadState _state;
    NSMutableArray *_performers;
    id _target;
    SEL _selector;
    id _argument;
#if __BLOCKS__
    void (^_block)(void);
#endif /* __BLOCKS__ */
#ifdef DARLING
    // for Cocotron additions (see below)
    NSMutableDictionary *_sharedObjects;
    NSLock *_sharedObjectLock;
#endif
    NSQualityOfService _qualityOfService;
}

@property NSQualityOfService qualityOfService;

@property (class, readonly, retain) NSThread *currentThread;
+ (void)detachNewThreadSelector:(SEL)selector toTarget:(id)target withObject:(id)argument;
#if __BLOCKS__
+ (void)detachNewThreadWithBlock:(void (^)(void))block API_AVAILABLE(macos(10.12), ios(10.0));
#endif /* __BLOCKS__ */
@property (class, nonatomic, readonly) BOOL isMultiThreaded;
+ (void)sleepUntilDate:(NSDate *)date;
+ (void)sleepForTimeInterval:(NSTimeInterval)ti;
+ (void)exit;
@property (class, nonatomic, readonly) double threadPriority;
+ (BOOL)setThreadPriority:(double)p;
@property (class, nonatomic, readonly, copy) NSArray * callStackReturnAddresses;
@property (class, nonatomic, readonly, copy) NSArray * callStackSymbols;
@property (class, readonly) BOOL isMainThread;
@property (class, readonly, retain) NSThread *mainThread;
- (id)init;
- (id)initWithTarget:(id)target selector:(SEL)selector object:(id)argument;
#if __BLOCKS__
- (instancetype)initWithBlock:(void (^)(void))block API_AVAILABLE(macos(10.12), ios(10.0));
#endif /* __BLOCKS__ */
@property (readonly, retain) NSMutableDictionary *threadDictionary;
@property (nonatomic, assign) double threadPriority;
@property (nonatomic, copy) NSString * name;
@property (nonatomic, assign) NSUInteger stackSize;
@property (readonly) BOOL isMainThread;
@property (nonatomic, readonly) BOOL isExecuting;
@property (nonatomic, readonly) BOOL isFinished;
@property (nonatomic, readonly) BOOL isCancelled;
- (void)cancel;
- (void)start;
- (void)main;

@end

@interface NSObject (NSThreadPerformAdditions)

- (void)performSelectorOnMainThread:(SEL)aSelector withObject:(id)arg waitUntilDone:(BOOL)wait modes:(NSArray *)array;
- (void)performSelectorOnMainThread:(SEL)aSelector withObject:(id)arg waitUntilDone:(BOOL)wait;
- (void)performSelector:(SEL)aSelector onThread:(NSThread *)thr withObject:(id)arg waitUntilDone:(BOOL)wait modes:(NSArray *)array;
- (void)performSelector:(SEL)aSelector onThread:(NSThread *)thr withObject:(id)arg waitUntilDone:(BOOL)wait;
- (void)performSelectorInBackground:(SEL)aSelector withObject:(id)arg;

@end

#ifdef DARLING

@interface NSThread (CocotronAdditions)
@property (nonatomic, readonly) NSMutableDictionary * sharedDictionary;
- (id) sharedObjectForClassName:(NSString *)className;
- (void)setSharedObject:object forClassName:(NSString *)className;
@end

FOUNDATION_EXPORT NSThread *NSCurrentThread(void);
FOUNDATION_EXPORT id NSThreadSharedInstance(NSString *className);
FOUNDATION_EXPORT id NSThreadSharedInstanceDoNotCreate(NSString *className);

#endif
