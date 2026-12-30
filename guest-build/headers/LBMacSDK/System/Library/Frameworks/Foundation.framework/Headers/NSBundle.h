#import <Foundation/NSDictionary.h>
#import <Foundation/NSObject.h>
#import <Foundation/NSArray.h>

enum {
    NSBundleExecutableArchitectureI386   = 0x00000007,
    NSBundleExecutableArchitecturePPC    = 0x00000012,
    NSBundleExecutableArchitectureX86_64 = 0x01000007,
    NSBundleExecutableArchitecturePPC64  = 0x01000012
};
typedef enum {
    NSBundleIsLoadedFlag = 0x01,
    NSBundleIsRegisteredFlag = 0x02,
} NSBundleFlags;

typedef struct __CFBundle *CFBundleRef;
@class NSArray, NSDictionary, NSString, NSURL, NSError;

@interface NSBundle : NSObject
{
    NSBundleFlags _flags;
    CFBundleRef _cfBundle;
    Class _principalClass;
}

@property (class, readonly, retain) NSBundle * _Nonnull mainBundle;
+ (NSBundle *)bundleWithPath:(NSString *)path;
+ (NSBundle *)bundleWithURL:(NSURL *)url;
+ (NSBundle *)bundleForClass:(Class)aClass;
+ (NSBundle *)bundleWithIdentifier:(NSString *)identifier;
@property (class, nonatomic, readonly, copy) NSArray * allBundles;
@property (class, nonatomic, readonly, copy) NSArray * allFrameworks;
- (id)initWithPath:(NSString *)path;
- (id)initWithURL:(NSURL *)url;
- (BOOL)load;
@property (nonatomic, readonly) BOOL isLoaded;
- (BOOL)unload;
- (BOOL)preflightAndReturnError:(NSError **)error;
- (BOOL)loadAndReturnError:(NSError **)error;
@property (readonly, retain) NSURL *bundleURL;
@property (nonatomic, readonly, copy) NSURL * resourceURL;
@property (nonatomic, readonly, copy) NSURL * executableURL;
- (NSURL *)URLForAuxiliaryExecutable:(NSString *)executableName;
@property (nonatomic, readonly, copy) NSURL * privateFrameworksURL;
@property (nonatomic, readonly, copy) NSURL * sharedFrameworksURL;
@property (nonatomic, readonly, copy) NSURL * sharedSupportURL;
@property (nonatomic, readonly, copy) NSURL * builtInPlugInsURL;
@property (nonatomic, readonly, copy) NSURL * appStoreReceiptURL;
@property (readonly, retain) NSString *bundlePath;
@property (nonatomic, readonly, copy) NSString * resourcePath;
@property (nonatomic, readonly, copy) NSString * executablePath;
- (NSString *)pathForAuxiliaryExecutable:(NSString *)executableName;
@property (nonatomic, readonly, copy) NSString * privateFrameworksPath;
@property (nonatomic, readonly, copy) NSString * sharedFrameworksPath;
@property (nonatomic, readonly, copy) NSString * sharedSupportPath;
@property (nonatomic, readonly, copy) NSString * builtInPlugInsPath;
+ (NSURL *)URLForResource:(NSString *)name withExtension:(NSString *)ext subdirectory:(NSString *)subpath inBundleWithURL:(NSURL *)bundleURL;
+ (NSArray *)URLsForResourcesWithExtension:(NSString *)ext subdirectory:(NSString *)subpath inBundleWithURL:(NSURL *)bundleURL;
- (NSURL *)URLForResource:(NSString *)name withExtension:(NSString *)ext;
- (NSURL *)URLForResource:(NSString *)name withExtension:(NSString *)ext subdirectory:(NSString *)subpath;
- (NSURL *)URLForResource:(NSString *)name withExtension:(NSString *)ext subdirectory:(NSString *)subpath localization:(NSString *)localizationName;
- (NSArray *)URLsForResourcesWithExtension:(NSString *)ext subdirectory:(NSString *)subpath;
- (NSArray *)URLsForResourcesWithExtension:(NSString *)ext subdirectory:(NSString *)subpath localization:(NSString *)localizationName;
+ (NSString *)pathForResource:(NSString *)name ofType:(NSString *)ext inDirectory:(NSString *)bundlePath;
+ (NSArray *)pathsForResourcesOfType:(NSString *)ext inDirectory:(NSString *)bundlePath;
- (NSString *)pathForResource:(NSString *)name ofType:(NSString *)ext;
- (NSString *)pathForResource:(NSString *)name ofType:(NSString *)ext inDirectory:(NSString *)subpath;
- (NSString *)pathForResource:(NSString *)name ofType:(NSString *)ext inDirectory:(NSString *)subpath forLocalization:(NSString *)localizationName;
- (NSArray *)pathsForResourcesOfType:(NSString *)ext inDirectory:(NSString *)subpath;
- (NSArray *)pathsForResourcesOfType:(NSString *)ext inDirectory:(NSString *)subpath forLocalization:(NSString *)localizationName;
- (nonnull NSString *)localizedStringForKey:(nonnull NSString *)key value:(nullable NSString *)value table:(nullable NSString *)tableName NS_FORMAT_ARGUMENT(1);
@property (readonly, retain) NSString *bundleIdentifier;
@property (nullable, readonly, copy) NSDictionary<NSString *, id> *infoDictionary;
@property (nullable, readonly, copy) NSDictionary<NSString *, id> *localizedInfoDictionary;
- (id)objectForInfoDictionaryKey:(NSString *)key;
- (Class)classNamed:(NSString *)className;
@property (nonatomic, readonly) Class principalClass;
@property (nonatomic, readonly, copy) NSArray * localizations;
@property (readonly, copy) NSArray<NSString *> *preferredLocalizations;
@property (nonatomic, readonly, copy) NSString * developmentLocalization;
+ (NSArray<NSString *> *)preferredLocalizationsFromArray:(NSArray<NSString *> *)localizationsArray;
+ (NSArray<NSString *> *)preferredLocalizationsFromArray:(NSArray<NSString *> *)localizationsArray forPreferences:(NSArray<NSString *> *)preferencesArray;
@property (nonatomic, readonly, copy) NSArray * executableArchitectures;

@end

#define NSLocalizedString(key, comment) \
        [[NSBundle mainBundle] localizedStringForKey:(key) value:@"" table:nil]
#define NSLocalizedStringFromTable(key, tbl, comment) \
        [[NSBundle mainBundle] localizedStringForKey:(key) value:@"" table:(tbl)]
#define NSLocalizedStringFromTableInBundle(key, tbl, bundle, comment) \
        [bundle localizedStringForKey:(key) value:@"" table:(tbl)]
#define NSLocalizedStringWithDefaultValue(key, tbl, bundle, val, comment) \
        [bundle localizedStringForKey:(key) value:(val) table:(tbl)]

FOUNDATION_EXPORT NSString * const NSBundleDidLoadNotification;
FOUNDATION_EXPORT NSString * const NSLoadedClasses;

@class NSAttributedString;
NS_ASSUME_NONNULL_BEGIN
@interface NSBundle (NSBundlePublicCompletions)
- (NSAttributedString *)localizedAttributedStringForKey:(NSString *)key value:(nullable NSString *)value table:(nullable NSString *)tableName NS_FORMAT_ARGUMENT(1) NS_REFINED_FOR_SWIFT;
- (NSString *)localizedStringForKey:(NSString *)key value:(nullable NSString *)value table:(nullable NSString *)tableName localizations:(NSArray<NSString *> *)localizations NS_FORMAT_ARGUMENT(1) NS_REFINED_FOR_SWIFT;
@end
NS_ASSUME_NONNULL_END
