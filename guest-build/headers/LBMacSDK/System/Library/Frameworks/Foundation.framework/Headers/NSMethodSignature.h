#import <Foundation/NSObject.h>
#import <CoreFoundation/CFString.h>

typedef struct {
    NSUInteger size;
    NSUInteger alignment;
    size_t offset;
    char *type;
} NSMethodType;

@interface NSMethodSignature : NSObject {
    NSMethodType *_types;
    CFMutableStringRef _typeString;
    NSUInteger _count;
    NSUInteger _frameLength;
    BOOL _isOneway;
    BOOL _stret;
}

+ (NSMethodSignature *)signatureWithObjCTypes:(const char *)types;
@property (nonatomic, readonly) NSUInteger numberOfArguments;
- (const char *)getArgumentTypeAtIndex:(NSUInteger)idx NS_RETURNS_INNER_POINTER;
@property (nonatomic, readonly) NSUInteger frameLength;
@property (nonatomic, readonly) BOOL isOneway;
@property (nonatomic, readonly) const char * methodReturnType NS_RETURNS_INNER_POINTER;
@property (nonatomic, readonly) NSUInteger methodReturnLength;

@end

@interface NSMethodSignature (Internal)
- (NSMethodType *) _argInfo: (NSUInteger) index;
- (NSString *) _typeString;
- (BOOL) _stret;
- (NSMethodSignature*)_signatureForBlockAtArgumentIndex: (NSUInteger)index;
- (Class)_classForObjectAtArgumentIndex: (NSUInteger)index;
@end
