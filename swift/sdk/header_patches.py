#!/usr/bin/env python3
"""LogicBridge: element types (lightweight generics) and nullability that Apple's SDK headers state and
darling-foundation's headers leave out, for the declarations the Swift overlays depend on.
Usage: header_patches.py <Foundation Headers dir> <objc include dir>"""
import os, re, sys
H, OBJC = sys.argv[1], sys.argv[2]

def patch(name, pairs, regex=False, base=H):
    p = os.path.join(base, name)
    s = open(p, errors='surrogateescape').read()
    for a, b in pairs:
        s = re.sub(a, b, s, flags=re.M) if regex else s.replace(a, b)
    open(p, 'w', errors='surrogateescape').write(s)

STR_ARRAY = r'NSArray<NSString *> *'
# NSCalendar: every ...Symbols is an array of strings.
patch('NSCalendar.h', [(r'NSArray\s*\*\s*(\w*Symbols)', STR_ARRAY + r'\1')], regex=True)
patch('NSLocale.h', [(r'NSArray\s*\*\s*(available\w*|ISO\w*|common\w*|preferred\w*)', STR_ARRAY + r'\1')], regex=True)
patch('NSTimeZone.h', [(r'NSArray\s*\*\s*(knownTimeZoneNames)', STR_ARRAY + r'\1'),
                       (r'NSDictionary\s*\*\s*(abbreviationDictionary)', r'NSDictionary<NSString *, NSString *> *\1')], regex=True)
patch('NSURLRequest.h', [(r'NSDictionary\s*\*\s*(allHTTPHeaderFields)', r'NSDictionary<NSString *, NSString *> *\1')], regex=True)
patch('NSKeyValueObserving.h', [(r'\+\s*\(NSSet\s*\*\)keyPathsForValuesAffectingValueForKey', r'+ (NSSet<NSString *> *)keyPathsForValuesAffectingValueForKey')], regex=True)
patch('NSString.h', [(r'NSArray\s*\*\s*(componentsSeparatedBy\w*)', STR_ARRAY + r'\1')], regex=True)
# NSObject protocol: description and debugDescription are never nil (Apple: NS_ASSUME_NONNULL around the protocol).
patch('NSObject.h', [('@property (readonly, copy) NSString *description;', '@property (readonly, copy) NSString * _Nonnull description;'),
                     ('@property (readonly, copy) NSString *debugDescription;', '@property (readonly, copy) NSString * _Nonnull debugDescription;')], base=OBJC)
patch('NSError.h', [(r'NSDictionary\s*\*\s*userInfo;', 'NSDictionary<NSString *, id> * userInfo;'),
                    (r'userInfo:\(NSDictionary \*\)dict', 'userInfo:(NSDictionary<NSString *, id> *)dict')], regex=True)

# NS_OPTIONS where darling uses a plain NSUInteger typedef (Swift then sees Int instead of an OptionSet).
patch('NSObjCRuntime.h', [(r'enum \{\n    NSEnumerationConcurrent = \(1UL << 0\),\n    NSEnumerationReverse = \(1UL << 1\),\n\};\ntypedef NSUInteger NSEnumerationOptions;',
    'typedef NS_OPTIONS(NSUInteger, NSEnumerationOptions) {\n    NSEnumerationConcurrent = (1UL << 0),\n    NSEnumerationReverse = (1UL << 1),\n};'),
    (r'enum \{\n    NSSortConcurrent = \(1UL << 0\),\n    NSSortStable = \(1UL << 4\),\n\};\ntypedef NSUInteger NSSortOptions;',
    'typedef NS_OPTIONS(NSUInteger, NSSortOptions) {\n    NSSortConcurrent = (1UL << 0),\n    NSSortStable = (1UL << 4),\n};')], regex=True)
patch('NSCalendar.h', [(r'components:\(NSUInteger\)unitFlags', 'components:(NSCalendarUnit)unitFlags'),
                       (r'options:\(NSUInteger\)opts', 'options:(NSCalendarOptions)opts'),
                       (r'@property \(nonatomic, readonly\) BOOL isLeapMonth;\n- \(void\)setLeapMonth:\(BOOL\)leapMonth;',
                        '@property (nonatomic, getter=isLeapMonth) BOOL leapMonth;')], regex=True)
# NSLocaleKey (Apple: typedef NSString * NSLocaleKey NS_TYPED_ENUM).
patch('NSLocale.h', [(r'(FOUNDATION_EXPORT) NSString \* const (NSLocale\w+);', r'\1 NSLocaleKey const \2;'),
                     (r'- \(id\)objectForKey:\(id\)key;', '- (id)objectForKey:(NSLocaleKey)key;'),
                     (r'- \(NSString \*\)displayNameForKey:\(id\)key value:\(id\)value;', '- (NSString *)displayNameForKey:(NSLocaleKey)key value:(id)value;'),
                     (r'\+ \(NSDictionary \*\)componentsFromLocaleIdentifier', '+ (NSDictionary<NSString *, NSString *> *)componentsFromLocaleIdentifier')], regex=True)
p_ = os.path.join(H, 'NSLocale.h'); s_ = open(p_).read()
if 'typedef NSString * NSLocaleKey' not in s_:
    i = s_.index('FOUNDATION_EXPORT NSLocaleKey'); s_ = s_[:i] + 'typedef NSString * NSLocaleKey NS_TYPED_ENUM;\n' + s_[i:]
    open(p_, 'w').write(s_)
# Block parameters Apple declares nonnull (inside NS_ASSUME_NONNULL): stop flags, byte pointers.
for h in os.listdir(H):
    if h.endswith('.h'):
        patch(h, [(r'BOOL \*stop\)', 'BOOL * _Nonnull stop)'), (r'BOOL \*stop,', 'BOOL * _Nonnull stop,'),
                  (r'\(const void \*bytes, NSRange', '(const void * _Nonnull bytes, NSRange')], regex=True)
# Collection initializers: Apple marks them nonnull (except the ...ContentsOf... ones).
for h in ['NSArray.h', 'NSSet.h', 'NSDictionary.h', 'NSIndexSet.h', 'NSOrderedSet.h', 'NSCharacterSet.h'] + [x for x in os.listdir(H) if x.startswith('NSMutable')]:
    if os.path.exists(os.path.join(H, h)):
        patch(h, [(r'^([-+] \()instancetype(\)(?!\w*[Cc]ontentsOf)(?!initWithCoder))', r'\1nonnull instancetype\2')], regex=True)
        patch(h, [(r'^([-+] \(nonnull instancetype\)(\w+With\w*ContentsOf|initWithCoder))', r'\1')], regex=True)
patch('NSDictionary.h', [(r'WithObjects:\(const id \[\]\)objects forKeys:\(const id <NSCopying> \[\]\)keys', 'WithObjects:(const id _Nonnull [_Nullable])objects forKeys:(const id <NSCopying> _Nonnull [_Nullable])keys'),
                         (r'WithObjects:\(const ObjectType \[\]\)objects forKeys:\(const KeyType <NSCopying> \[\]\)keys', 'WithObjects:(const ObjectType _Nonnull [_Nullable])objects forKeys:(const KeyType <NSCopying> _Nonnull [_Nullable])keys')], regex=True)
patch('NSSet.h', [(r'WithObjects:\(const ObjectType \[\]\)objects count', 'WithObjects:(const ObjectType _Nonnull [_Nullable])objects count')], regex=True)
patch('NSArray.h', [(r'WithObjects:\(const ObjectType \[\]\)objects count', 'WithObjects:(const ObjectType _Nonnull [_Nullable])objects count')], regex=True)
patch('NSObject.h', [(r'^- \(instancetype\)init$', '- (nonnull instancetype)init')], regex=True, base=OBJC)

patch('NSString.h', [(r'\(NSArray \*\)(componentsSeparatedBy)', r'(NSArray<NSString *> *)\1'),
                     (r'\(NSString \*line, BOOL', '(NSString * _Nonnull line, BOOL'),
                     (r'@property \(nonatomic, readonly\) id propertyList;', '- (id)propertyList;'),
                     (r'@property \(nonatomic, readonly, copy\) NSDictionary \* propertyListFromStringsFileFormat;', '- (NSDictionary *)propertyListFromStringsFileFormat;'),
                     (r'const NSStringEncoding \* availableStringEncodings', 'const NSStringEncoding * _Nonnull availableStringEncodings'),
                     (r'^([-+] \()instancetype(\)(initWithString|stringWithString):)', r'\1nonnull instancetype\2')], regex=True)
patch('NSURL.h', [(r'(- \(BOOL\)check(Resource|PromisedItem)IsReachableAndReturnError:\(NSError \*\*\)error);', r'\1 __attribute__((swift_error(none)));'),
                  (r'@property \(nonatomic, readonly\) BOOL isFileReferenceURL;', '- (BOOL)isFileReferenceURL;'),
                  (r'\(NSDictionary \*\)(resourceValuesForKeys|promisedItemResourceValuesForKeys):\(NSArray \*\)keys', r'(NSDictionary<NSURLResourceKey, id> *)\1:(NSArray<NSURLResourceKey> *)keys'),
                  (r'NSArray \* pathComponents;', 'NSArray<NSString *> * pathComponents;'),
                  (r'(\+ \(instancetype\)fileURLWithFileSystemRepresentation:\(const char \*\)path isDirectory:\(BOOL\)isDir relativeToURL:\(NSURL \*\)baseURL;)',
                   r'- (instancetype)initFileURLWithFileSystemRepresentation:(const char *)path isDirectory:(BOOL)isDir relativeToURL:(NSURL *)baseURL;\n\1')], regex=True)
patch('NSTimeZone.h', [(r'\+ \(id\)timeZoneForSecondsFromGMT:', '+ (nullable instancetype)timeZoneForSecondsFromGMT:'),
                       (r'\+ \(id\)timeZoneWithAbbreviation:', '+ (nullable instancetype)timeZoneWithAbbreviation:'),
                       (r'- \(NSDate \*\)nextDaylightSavingTimeTransition;', '@property (readonly, copy) NSDate *nextDaylightSavingTimeTransition;')], regex=True)
patch('NSIndexSet.h', [(r'^- \(NSIndexSet \*\)indexes', '- (NSIndexSet * _Nonnull)indexes')], regex=True)

# Synchronous enumeration/test/comparator blocks: Apple declares them NS_NOESCAPE.
for h in os.listdir(H):
    if h.endswith('.h'):
        patch(h, [(r'((?:usingBlock|passingTest|usingComparator|UsingBlock):\()(?!__attribute__)', r'\1__attribute__((noescape)) ')], regex=True)
# ... but not the blocks that are kept and called later (Apple declares these escaping): observers and activities.
patch('NSNotification.h', [(r'(addObserverForName:[^;]*usingBlock:\()__attribute__\(\(noescape\)\) ', r'\1')], regex=True)
patch('NSProcessInfo.h', [(r'((?:performActivityWithOptions|performExpiringActivityWithReason):[^;]*usingBlock:\()__attribute__\(\(noescape\)\) ', r'\1')], regex=True)

# NSError: Apple declares these nonnull. With `String!` Swift's overload ranking prefers the same-named member of the
# `Error` protocol extension inside the overlay itself -> Error.localizedDescription recursed without bound.
patch('NSError.h', [(r'NSString \* (domain|localizedDescription);', r'NSString * _Nonnull \1;')], regex=True)
print('patched')
