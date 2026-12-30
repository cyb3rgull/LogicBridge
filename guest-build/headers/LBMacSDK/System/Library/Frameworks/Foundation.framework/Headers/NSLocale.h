#import <Foundation/NSObject.h>
#import <CoreFoundation/CFLocale.h>

typedef NS_ENUM(NSUInteger, NSLocaleLanguageDirection) {
    NSLocaleLanguageDirectionUnknown     = kCFLocaleLanguageDirectionUnknown,
    NSLocaleLanguageDirectionLeftToRight = kCFLocaleLanguageDirectionLeftToRight,
    NSLocaleLanguageDirectionRightToLeft = kCFLocaleLanguageDirectionRightToLeft,
    NSLocaleLanguageDirectionTopToBottom = kCFLocaleLanguageDirectionTopToBottom,
    NSLocaleLanguageDirectionBottomToTop = kCFLocaleLanguageDirectionBottomToTop
};

@class NSArray, NSDictionary, NSString;

FOUNDATION_EXPORT NSString * const NSCurrentLocaleDidChangeNotification;
typedef NSString * NSLocaleKey NS_TYPED_ENUM;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleIdentifier;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleLanguageCode;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleCountryCode;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleScriptCode;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleVariantCode;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleExemplarCharacterSet;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleCalendar;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleCollationIdentifier;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleUsesMetricSystem;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleLanguageConfidenceHigh;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleLanguageConfidenceMedium;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleMeasurementSystem;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleDecimalSeparator;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleGroupingSeparator;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleCurrencySymbol;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleCurrencyCode;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleCollatorIdentifier;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleQuotationBeginDelimiterKey;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleQuotationEndDelimiterKey;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleAlternateQuotationBeginDelimiterKey;
FOUNDATION_EXPORT NSLocaleKey const NSLocaleAlternateQuotationEndDelimiterKey;
FOUNDATION_EXPORT NSString * const NSGregorianCalendar;
FOUNDATION_EXPORT NSString * const NSBuddhistCalendar;
FOUNDATION_EXPORT NSString * const NSChineseCalendar;
FOUNDATION_EXPORT NSString * const NSHebrewCalendar;
FOUNDATION_EXPORT NSString * const NSIslamicCalendar;
FOUNDATION_EXPORT NSString * const NSIslamicCivilCalendar;
FOUNDATION_EXPORT NSString * const NSJapaneseCalendar;
FOUNDATION_EXPORT NSString * const NSRepublicOfChinaCalendar;
FOUNDATION_EXPORT NSString * const NSPersianCalendar;
FOUNDATION_EXPORT NSString * const NSIndianCalendar;
FOUNDATION_EXPORT NSString * const NSISO8601Calendar;

@interface NSLocale : NSObject <NSCopying, NSSecureCoding>

- (id)objectForKey:(NSLocaleKey)key;
- (NSString *)displayNameForKey:(NSLocaleKey)key value:(id)value;

@end

@interface NSLocale (NSExtendedLocale)

@property (readonly, copy) NSString *localeIdentifier;
@property (readonly, copy) NSString *languageCode;
@property (readonly, copy) NSString *languageIdentifier;
// Documented as optional (nil without a region); not marked nullable because this header has no nullability annotations at all.
@property (readonly, copy) NSString *countryCode API_AVAILABLE(macos(10.12), ios(10.0), watchos(3.0), tvos(10.0));
@property (readonly, copy) NSString *regionCode;
@property (readonly, copy) NSString *scriptCode;
@property (readonly, copy) NSString *variantCode;
@property (readonly, copy) NSCharacterSet *exemplarCharacterSet;
@property (readonly, copy) NSString *calendarIdentifier;
@property (readonly, copy) NSString *collationIdentifier;
@property (readonly) BOOL usesMetricSystem;
@property (readonly, copy) NSString *decimalSeparator;
@property (readonly, copy) NSString *groupingSeparator;
@property (readonly, copy) NSString *currencySymbol;
@property (readonly, copy) NSString *currencyCode;
@property (readonly, copy) NSString *collatorIdentifier;
@property (readonly, copy) NSString *quotationBeginDelimiter;
@property (readonly, copy) NSString *quotationEndDelimiter;
@property (readonly, copy) NSString *alternateQuotationBeginDelimiter;
@property (readonly, copy) NSString *alternateQuotationEndDelimiter;

@end

@interface NSLocale (NSLocaleCreation)

+ (id)systemLocale;
+ (id)currentLocale;
+ (instancetype)autoupdatingCurrentLocale;
+ (instancetype)localeWithLocaleIdentifier:(NSString *)identifier;
- (instancetype)initWithLocaleIdentifier:(NSString *)string;
- (id)init;

@end

@interface NSLocale (NSLocaleDisplayNames)

- (NSString *)localizedStringForLocaleIdentifier:(NSString *)localeIdentifier;
- (NSString *)localizedStringForLanguageCode:(NSString *)languageCode;
- (NSString *)localizedStringForCountryCode:(NSString *)countryCode;
- (NSString *)localizedStringForScriptCode:(NSString *)scriptCode;
- (NSString *)localizedStringForVariantCode:(NSString *)variantCode;
- (NSString *)localizedStringForCollationIdentifier:(NSString *)collationIdentifier;
- (NSString *)localizedStringForCalendarIdentifier:(NSString *)calendarIdentifier;
- (NSString *)localizedStringForCurrencyCode:(NSString *)currencyCode;
- (NSString *)localizedStringForCollatorIdentifier:(NSString *)collatorIdentifier;

@end

@interface NSLocale (NSLocaleGeneralInfo)

@property (class, nonatomic, readonly, copy) NSArray<NSString *> *availableLocaleIdentifiers;
@property (class, nonatomic, readonly, copy) NSArray<NSString *> *ISOLanguageCodes;
@property (class, nonatomic, readonly, copy) NSArray<NSString *> *ISOCountryCodes;
@property (class, nonatomic, readonly, copy) NSArray<NSString *> *ISOCurrencyCodes;
@property (class, nonatomic, readonly, copy) NSArray<NSString *> *commonISOCurrencyCodes;
@property (class, nonatomic, readonly, copy) NSArray<NSString *> *preferredLanguages;
+ (NSDictionary<NSString *, NSString *> *)componentsFromLocaleIdentifier:(NSString *)string;
+ (NSString *)localeIdentifierFromComponents:(NSDictionary *)dict;
+ (NSString *)canonicalLocaleIdentifierFromString:(NSString *)string;
+ (NSString *)canonicalLanguageIdentifierFromString:(NSString *)string;
+ (NSString *)localeIdentifierFromWindowsLocaleCode:(uint32_t)lcid;
+ (uint32_t)windowsLocaleCodeFromLocaleIdentifier:(NSString *)localeIdentifier;
+ (NSLocaleLanguageDirection)characterDirectionForLanguage:(NSString *)isoLangCode;
+ (NSLocaleLanguageDirection)lineDirectionForLanguage:(NSString *)isoLangCode;

@end
