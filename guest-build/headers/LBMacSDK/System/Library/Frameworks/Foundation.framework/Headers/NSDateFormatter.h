#import <Foundation/NSFormatter.h>
#import <CoreFoundation/CFDateFormatter.h>

typedef NS_ENUM(NSUInteger, NSDateFormatterStyle) {
    NSDateFormatterNoStyle     = kCFDateFormatterNoStyle,
    NSDateFormatterShortStyle  = kCFDateFormatterShortStyle,
    NSDateFormatterMediumStyle = kCFDateFormatterMediumStyle,
    NSDateFormatterLongStyle   = kCFDateFormatterLongStyle,
    NSDateFormatterFullStyle   = kCFDateFormatterFullStyle
};

typedef NS_ENUM(NSUInteger, NSDateFormatterBehavior) {
    NSDateFormatterBehaviorDefault = 0,
    NSDateFormatterBehavior10_0    = 1000,
    NSDateFormatterBehavior10_4    = 1040,
};

@class NSLocale, NSDate, NSCalendar, NSTimeZone, NSError, NSArray, NSMutableDictionary;

@interface NSDateFormatter : NSFormatter
{
    NSMutableDictionary *_attributes;
    struct __CFDateFormatter *_formatter;
}

+ (NSString *)localizedStringFromDate:(NSDate *)date dateStyle:(NSDateFormatterStyle)dstyle timeStyle:(NSDateFormatterStyle)tstyle;
+ (NSString *)dateFormatFromTemplate:(NSString *)tmplate options:(NSUInteger)opts locale:(NSLocale *)locale;
@property (class, nonatomic, readonly) NSDateFormatterBehavior defaultFormatterBehavior;
+ (void)setDefaultFormatterBehavior:(NSDateFormatterBehavior)behavior;

- (id _Nonnull)init;
- (BOOL)getObjectValue:(out id *)obj forString:(NSString *)string range:(inout NSRange *)rangep error:(out NSError **)error;
- (NSString *)stringFromDate:(NSDate *)date;
- (NSDate *)dateFromString:(NSString *)string;
@property NSDateFormatterStyle dateStyle;
@property NSDateFormatterStyle timeStyle;
@property (retain) NSLocale *locale;
@property NSFormattingContext formattingContext;
@property BOOL generatesCalendarDates;
@property NSDateFormatterBehavior formatterBehavior;

// Set and get all CFDate formatter property keys except kCFDateFormatterCalendarName
@property (null_resettable, copy) NSString *dateFormat;
- (void)setLocalizedDateFormatFromTemplate:(NSString *)dateFormatTemplate;
@property (retain) NSTimeZone *timeZone;
@property (retain) NSCalendar *calendar;
@property (getter=isLenient) BOOL lenient;
@property (copy) NSDate *twoDigitStartDate;
@property (copy) NSDate *defaultDate;
@property (nonatomic, copy) NSArray * eraSymbols;
@property (nonatomic, copy) NSArray * monthSymbols;
@property (nonatomic, copy) NSArray * shortMonthSymbols;
@property (nonatomic, copy) NSArray * weekdaySymbols;
@property (nonatomic, copy) NSArray * shortWeekdaySymbols;
@property (nonatomic, copy) NSString * AMSymbol;
@property (nonatomic, copy) NSString * PMSymbol;
@property (nonatomic, copy) NSArray * longEraSymbols;
@property (nonatomic, copy) NSArray * veryShortMonthSymbols;
@property (nonatomic, copy) NSArray * standaloneMonthSymbols;
@property (nonatomic, copy) NSArray * shortStandaloneMonthSymbols;
@property (nonatomic, copy) NSArray * veryShortStandaloneMonthSymbols;
@property (nonatomic, copy) NSArray * veryShortWeekdaySymbols;
@property (nonatomic, copy) NSArray * standaloneWeekdaySymbols;
@property (nonatomic, copy) NSArray * shortStandaloneWeekdaySymbols;
@property (nonatomic, copy) NSArray * veryShortStandaloneWeekdaySymbols;
@property (nonatomic, copy) NSArray * quarterSymbols;
@property (nonatomic, copy) NSArray * shortQuarterSymbols;
@property (nonatomic, copy) NSArray * standaloneQuarterSymbols;
@property (nonatomic, copy) NSArray * shortStandaloneQuarterSymbols;
@property (copy) NSDate *gregorianStartDate;
@property BOOL doesRelativeDateFormatting;

@end

@interface NSDateFormatter (NSDateFormatterDeprecated)
- (instancetype)initWithDateFormat:(NSString *)format allowNaturalLanguage:(BOOL)flag;
@property (nonatomic, readonly) BOOL allowsNaturalLanguage;
@end
