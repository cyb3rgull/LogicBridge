/* LogicBridge: minimal declarations libdispatch's object.m/data.m need.
 * NSString is resolved at run time (objc_lookUpClass); nothing links Foundation. */
#pragma once
#include <objc/NSObject.h>
#include <objc/runtime.h>
#include <stddef.h>
typedef unsigned long NSUInteger;
typedef long NSInteger;
typedef struct _NSZone NSZone;
typedef struct _NSRange { NSUInteger location, length; } NSRange;
typedef NSRange *NSRangePointer;
static inline NSRange NSMakeRange(NSUInteger loc, NSUInteger len) { NSRange r = {loc, len}; return r; }
typedef NSUInteger NSStringEncoding;
typedef NSUInteger NSStringEncodingConversionOptions;
enum { NSUTF8StringEncoding = 4 };
@interface NSString : NSObject
+ (instancetype)stringWithUTF8String:(const char *)s;
+ (instancetype)stringWithFormat:(NSString *)format, ...;
- (NSUInteger)length;
- (const char *)UTF8String;
- (BOOL)getBytes:(void *)buffer maxLength:(NSUInteger)maxBufferCount usedLength:(NSUInteger *)usedBufferCount
	encoding:(NSStringEncoding)encoding options:(NSStringEncodingConversionOptions)options
	range:(NSRange)range remainingRange:(NSRangePointer)leftover;
@end
#define NS_RETURNS_INNER_POINTER
