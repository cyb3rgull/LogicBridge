#import <Foundation/NSObject.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSNotification.h>

enum {
    NSWindowsNTOperatingSystem = 1,
    NSWindows95OperatingSystem,
    NSSolarisOperatingSystem,
    NSHPUXOperatingSystem,
    NSMACHOperatingSystem,
    NSSunOSOperatingSystem,
    NSOSF1OperatingSystem,
    NSAndroidOperatingSystem,
};

typedef struct
{
	NSInteger majorVersion;
	NSInteger minorVersion;
	NSInteger patchVersion;
}
NSOperatingSystemVersion;

typedef NS_ENUM(NSInteger, NSProcessInfoThermalState) {
    NSProcessInfoThermalStateNominal = 0,
    NSProcessInfoThermalStateFair = 1,
    NSProcessInfoThermalStateSerious = 2,
    NSProcessInfoThermalStateCritical = 3,
};

@class NSArray, NSString, NSDictionary;

@interface NSProcessInfo : NSObject
{
    NSDictionary *environment; // not used it seems
    NSArray *arguments; // is really mutable
    NSString *hostName; // singly created
    NSString *name; // singly created, but replaceable
    NSInteger automaticTerminationOptOutCounter;
}

@property (class, readonly, retain) NSProcessInfo *processInfo;

@property (readonly, copy) NSDictionary<NSString *, NSString *> *environment;
@property (nonatomic, readonly, copy) NSArray * arguments;
@property (nonatomic, readonly, copy) NSString * hostName;
@property (copy) NSString *processName;
- (int)processIdentifier;
@property (nonatomic, readonly, copy) NSString * globallyUniqueString;
@property (nonatomic, readonly) NSUInteger operatingSystem;
@property (nonatomic, readonly, copy) NSString * operatingSystemName;
@property (nonatomic, readonly, copy) NSString * operatingSystemVersionString;
@property (nonatomic, readonly) NSUInteger processorCount;
@property (nonatomic, readonly) NSUInteger activeProcessorCount;
@property (nonatomic, readonly) unsigned long long physicalMemory;
@property (nonatomic, readonly) NSTimeInterval systemUptime;
@property (nonatomic, readonly) NSOperatingSystemVersion operatingSystemVersion;
- (BOOL)isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion)version;
@property (readonly) NSProcessInfoThermalState thermalState;
@property (readonly, getter=isLowPowerModeEnabled) BOOL lowPowerModeEnabled;

@end

@interface NSProcessInfo (NSSuddenTermination)
- (void)enableSuddenTermination;
- (void)disableSuddenTermination;
@end

@interface NSProcessInfo (NSProcessInfoAutomaticTermination)
- (void)disableAutomaticTermination: (NSString *) reason;
- (void)enableAutomaticTermination: (NSString *) reason;
@property BOOL automaticTerminationSupportEnabled;
@end

@interface NSProcessInfo (NSProcessInfoPlatform)
@property (nonatomic, readonly) BOOL isMacCatalystApp;
@property (nonatomic, readonly) BOOL isiOSAppOnMac;
@property(readonly, getter=isMacCatalystApp) BOOL macCatalystApp;
@property(readonly, getter=isiOSAppOnMac) BOOL iOSAppOnMac;
@end

typedef uint64_t NSActivityOptions;
enum {
    NSActivityIdleDisplaySleepDisabled = (1ULL << 40),
    NSActivityIdleSystemSleepDisabled = (1ULL << 20),
    NSActivitySuddenTerminationDisabled = (1ULL << 14),
    NSActivityAutomaticTerminationDisabled = (1ULL << 15),
    NSActivityUserInitiated = (0x00FFFFFFULL | NSActivityIdleSystemSleepDisabled),
    NSActivityUserInitiatedAllowingIdleSystemSleep = (NSActivityUserInitiated & ~NSActivityIdleSystemSleepDisabled),
    NSActivityBackground = 0x000000FFULL,
    NSActivityLatencyCritical = 0xFF00000000ULL,
};

@interface NSProcessInfo (NSProcessInfoActivityGeneration)
- (id<NSObject>)beginActivityWithOptions:(NSActivityOptions)options reason:(NSString *)reason;
- (void)endActivity:(id<NSObject>)activity;
#if __BLOCKS__
- (void)performActivityWithOptions:(NSActivityOptions)options reason:(NSString *)reason usingBlock:(void (^)(void))block;
#endif /* __BLOCKS__ */
#if __BLOCKS__
- (void)performExpiringActivityWithReason:(NSString *)reason usingBlock:(void (^)(BOOL expired))block;
#endif /* __BLOCKS__ */
@end

#ifdef DARLING
FOUNDATION_EXPORT void __NSInitializeProcess(int argc,const char *argv[]);
#endif

FOUNDATION_EXPORT NSNotificationName const NSProcessInfoThermalStateDidChangeNotification;
FOUNDATION_EXPORT NSString *const NSProcessInfoPowerStateDidChangeNotification;

@interface NSProcessInfo (NSProcessInfoUserInformation)
@property (nonatomic, readonly, copy) NSString * userName;
@property (nonatomic, readonly, copy) NSString * fullUserName;
@property (nonatomic, readonly) BOOL isiOSAppOnVision;
@end
