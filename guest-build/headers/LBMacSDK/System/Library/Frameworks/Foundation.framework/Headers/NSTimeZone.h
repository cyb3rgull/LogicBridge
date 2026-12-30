#import <Foundation/NSObject.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSNotification.h>

@class NSString, NSArray, NSDictionary, NSDate, NSData, NSLocale;

typedef NS_ENUM(NSInteger, NSTimeZoneNameStyle) {
    NSTimeZoneNameStyleStandard,
    NSTimeZoneNameStyleShortStandard,
    NSTimeZoneNameStyleDaylightSaving,
    NSTimeZoneNameStyleShortDaylightSaving,
    NSTimeZoneNameStyleGeneric,
    NSTimeZoneNameStyleShortGeneric
};

FOUNDATION_EXPORT NSNotificationName const NSSystemTimeZoneDidChangeNotification;

@interface NSTimeZone : NSObject <NSCopying, NSSecureCoding>

@property (nonatomic, readonly, copy) NSString * name;
@property (nonatomic, readonly, copy) NSData * data;
- (NSInteger)secondsFromGMTForDate:(NSDate *)aDate;
- (NSString *)abbreviationForDate:(NSDate *)aDate;
- (BOOL)isDaylightSavingTimeForDate:(NSDate *)aDate;
- (NSTimeInterval)daylightSavingTimeOffsetForDate:(NSDate *)aDate;
- (NSDate *)nextDaylightSavingTimeTransitionAfterDate:(NSDate *)aDate;

@end

@interface NSTimeZone (NSExtendedTimeZone)

@property (class, nonatomic, readonly) NSTimeZone * systemTimeZone;
+ (void)resetSystemTimeZone;
@property (class, nonatomic, readonly) NSTimeZone * defaultTimeZone;
+ (void)setDefaultTimeZone:(NSTimeZone *)aTimeZone;
@property (class, nonatomic, readonly) NSTimeZone * localTimeZone;
@property (class, nonatomic, readonly, copy) NSArray<NSString *> *knownTimeZoneNames;
@property (class, nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *abbreviationDictionary;
+ (void)setAbbreviationDictionary:(NSDictionary *)dict;
@property (class, nonatomic, readonly, copy) NSString * timeZoneDataVersion;
@property (nonatomic, readonly) NSInteger secondsFromGMT;
@property (nonatomic, readonly, copy) NSString * abbreviation;
@property (nonatomic, readonly) BOOL isDaylightSavingTime;
@property (nonatomic, readonly) NSTimeInterval daylightSavingTimeOffset;
@property (readonly, copy) NSDate *nextDaylightSavingTimeTransition;
@property (nonatomic, readonly, copy) NSString * description;
- (BOOL)isEqualToTimeZone:(NSTimeZone *)aTimeZone;
- (NSString *)localizedName:(NSTimeZoneNameStyle)style locale:(NSLocale *)locale;

@end

@interface NSTimeZone (NSTimeZoneCreation)

+ (id)timeZoneWithName:(NSString *)tzName;
+ (id)timeZoneWithName:(NSString *)tzName data:(NSData *)aData;
+ (nullable instancetype)timeZoneForSecondsFromGMT:(NSInteger)seconds;
+ (nullable instancetype)timeZoneWithAbbreviation:(NSString *)abbreviation;
- (id)initWithName:(NSString *)tzName;
- (id)initWithName:(NSString *)tzName data:(NSData *)aData;

@end
