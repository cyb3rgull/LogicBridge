/* Copyright (c) 2006-2007 Christopher J. W. Lloyd

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. */

#import <AppKit/NSColorSpace.h>
#import <Foundation/NSRaise.h>
#import <dispatch/dispatch.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#import <objc/runtime.h>

// not sure where these belong
NSString *const _NSColorCoreUICatalogMainBundleID =
        @"_NSColorCoreUICatalogMainBundleID";
NSString *const _NSColorCoreUICatalogNamePrefix =
        @"_NSColorCoreUICatalogNamePrefix";

// Standard color spaces (R529). On macOS the class methods below return process-lifetime singletons, and the
// CGColorSpace each one carries stays valid for the whole process: applications keep the CGColorSpace of
// [NSColorSpace sRGBColorSpace] without retaining it, and some release it later as if they owned it (Logic Pro's
// piano-roll palette does both). Each standard space is therefore made once, kept by its singleton, and its
// CGColorSpace is made immortal: an object of a runtime subclass of its class whose retain, release and
// autorelease have no effect and whose -class reports the original class (the pattern KVO uses), so value equality
// and descriptions of the space are unchanged.
static id immortalRetain(id self, SEL _cmd) { (void) _cmd; return self; }
static void immortalRelease(id self, SEL _cmd) { (void) self; (void) _cmd; }
static id immortalAutorelease(id self, SEL _cmd) { (void) _cmd; return self; }
static NSUInteger immortalRetainCount(id self, SEL _cmd) { (void) self; (void) _cmd; return NSUIntegerMax; }
static Class immortalClass(id self, SEL _cmd) { (void) _cmd; return class_getSuperclass(object_getClass(self)); }
static const char immortalPrefix[] = "LBImmortal_";

// Called only for a CGColorSpace this file has just created and not yet handed out (CoreGraphics returns a new
// object for every create call), so no other thread can be messaging it while its class changes.
static void makeImmortal(CGColorSpaceRef space) {
    id object = (id) space;
    Class cls = object_getClass(object);
    if (strncmp(class_getName(cls), immortalPrefix, sizeof immortalPrefix - 1) == 0)
        return;
    char name[256];
    snprintf(name, sizeof name, "%s%s", immortalPrefix, class_getName(cls));
    Class immortal = objc_getClass(name);
    if (immortal == Nil) {
        immortal = objc_allocateClassPair(cls, name, 0);
        if (immortal == Nil) {
            // the singleton's own reference still keeps the space; an unbalanced release by a client can free it
            NSLog(@"LB_COLORSPACE could not make the standard color space %@ immortal", (id) space);
            return;
        }
        class_addMethod(immortal, @selector(retain), (IMP) immortalRetain, "@@:");
        class_addMethod(immortal, @selector(release), (IMP) immortalRelease, "v@:");
        class_addMethod(immortal, @selector(autorelease), (IMP) immortalAutorelease, "@@:");
        class_addMethod(immortal, @selector(retainCount), (IMP) immortalRetainCount, "Q@:");
        class_addMethod(immortal, @selector(class), (IMP) immortalClass, "#@:");
        objc_registerClassPair(immortal);
    }
    object_setClass(object, immortal);
}

enum { sharedDisplayP3, sharedSRGB, sharedExtendedSRGB, sharedGenericRGB, sharedGenericGray, sharedGamma22Gray,
       sharedDeviceRGB, sharedDeviceGray, sharedDeviceCMYK, sharedGenericCMYK, sharedAdobeRGB1998, sharedCount };
static NSColorSpace *sharedSpaces[sharedCount];
static BOOL sharedMade[sharedCount];
static pthread_mutex_t sharedLock = PTHREAD_MUTEX_INITIALIZER;

static CGColorSpaceRef createShared(int which) {
    switch (which) {
    case sharedDisplayP3: return CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    case sharedSRGB: return CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    case sharedExtendedSRGB: return CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    case sharedGenericRGB: return CGColorSpaceCreateWithName(kCGColorSpaceGenericRGB);
    case sharedGenericGray: {
        CGColorSpaceRef gray = CGColorSpaceCreateWithName(kCGColorSpaceGenericGray);
        return gray != NULL ? gray : CGColorSpaceCreateDeviceGray();
    }
    case sharedGamma22Gray: return CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    case sharedDeviceRGB: return CGColorSpaceCreateDeviceRGB();
    case sharedDeviceGray: return CGColorSpaceCreateDeviceGray();
    case sharedDeviceCMYK: return CGColorSpaceCreateDeviceCMYK();
    case sharedGenericCMYK: return CGColorSpaceCreateWithName(kCGColorSpaceGenericCMYK);
    case sharedAdobeRGB1998: return CGColorSpaceCreateWithName(kCGColorSpaceAdobeRGB1998);
    default: return NULL;
    }
}

// The shared space, made once; nil if CoreGraphics cannot make it. It is made outside the lock, because
// -initWithCGColorSpace: looks the shared spaces up (a freshly made CGColorSpace matches none of them).
static NSColorSpace *sharedSpace(int which) {
    pthread_mutex_lock(&sharedLock);
    BOOL made = sharedMade[which];
    NSColorSpace *result = sharedSpaces[which];
    pthread_mutex_unlock(&sharedLock);
    if (made)
        return result;
    CGColorSpaceRef space = createShared(which);
    NSColorSpace *candidate = space != NULL ? [[NSColorSpace alloc] initWithCGColorSpace: space] : nil;
    pthread_mutex_lock(&sharedLock);
    if (!sharedMade[which]) {
        sharedMade[which] = YES;
        sharedSpaces[which] = candidate;
        if (space != NULL)
            makeImmortal(space);
        candidate = nil;
    }
    result = sharedSpaces[which];
    pthread_mutex_unlock(&sharedLock);
    [candidate release];   // another thread made it first
    CGColorSpaceRelease(space);
    return result;
}

// The shared NSColorSpace whose CGColorSpace is this space or equal to it (same model, name and profile), nil for
// any other space. On macOS the named and device CGColorSpaces are themselves cached, so a space made by name is the
// standard space; here CoreGraphics makes a new object per call, and value equality stands in for that identity.
static NSColorSpace *sharedSpaceForCGColorSpace(CGColorSpaceRef space) {
    NSColorSpace *result = nil;
    pthread_mutex_lock(&sharedLock);
    for (int i = 0; i < sharedCount && result == nil; i++)
        if (sharedSpaces[i] != nil && [sharedSpaces[i] CGColorSpace] == space)
            result = sharedSpaces[i];
    for (int i = 0; i < sharedCount && result == nil; i++)
        if (sharedSpaces[i] != nil && CFEqual([sharedSpaces[i] CGColorSpace], space))
            result = sharedSpaces[i];
    pthread_mutex_unlock(&sharedLock);
    return result;
}

@implementation NSColorSpace

+ (NSColorSpace *) displayP3ColorSpace {
    return sharedSpace(sharedDisplayP3);
}

+ (NSColorSpace *) sRGBColorSpace {
    return sharedSpace(sharedSRGB);
}

+ (NSColorSpace *) extendedSRGBColorSpace {
    return sharedSpace(sharedExtendedSRGB);
}

// The generic spaces fall back to sRGB / device gray if the named space cannot be created.
+ (NSColorSpace *) genericRGBColorSpace {
    NSColorSpace *space = sharedSpace(sharedGenericRGB);
    return space != nil ? space : [self sRGBColorSpace];
}

+ (NSColorSpace *) genericGrayColorSpace {
    return sharedSpace(sharedGenericGray);
}

+ (NSColorSpace *) genericGamma22GrayColorSpace {
    NSColorSpace *space = sharedSpace(sharedGamma22Gray);
    return space != nil ? space : [self genericGrayColorSpace];
}

+ (NSColorSpace *) deviceRGBColorSpace {
    return sharedSpace(sharedDeviceRGB);
}

+ (NSColorSpace *) deviceGrayColorSpace {
    return sharedSpace(sharedDeviceGray);
}

+ (NSColorSpace *) deviceCMYKColorSpace {
    return sharedSpace(sharedDeviceCMYK);
}

+ (NSColorSpace *) _colorSpaceWithCGName: (CFStringRef) name {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(name);
    if (space == NULL)
        return nil;
    NSColorSpace *result =
            [[[self alloc] initWithCGColorSpace: space] autorelease];
    CGColorSpaceRelease(space);
    return result;
}

+ (NSColorSpace *) genericCMYKColorSpace {
    return sharedSpace(sharedGenericCMYK);
}

+ (NSColorSpace *) adobeRGB1998ColorSpace {
    return sharedSpace(sharedAdobeRGB1998);
}

// A standard space (its CGColorSpace or one equal to it) gives the shared instance, so that the colorSpace of a
// color, a bitmap or a screen in that space is the instance the class method returns, with a CGColorSpace that stays
// valid for the whole process, as on macOS.
- initWithCGColorSpace: (CGColorSpaceRef) cgColorSpace {
    if (cgColorSpace != NULL && [self class] == [NSColorSpace class]) {
        NSColorSpace *shared = sharedSpaceForCGColorSpace(cgColorSpace);
        if (shared != nil && shared != self) {
            [self release];
            return [shared retain];
        }
    }
    _cgColorSpace = CGColorSpaceRetain(cgColorSpace);
    return self;
}

- (void) dealloc {
    CGColorSpaceRelease(_cgColorSpace);
    [super dealloc];
}

- (CGColorSpaceRef) CGColorSpace {
    return _cgColorSpace;
}

- (NSColorSpaceModel) colorSpaceModel {
    switch (CGColorSpaceGetModel(_cgColorSpace)) {
    case kCGColorSpaceModelMonochrome:
        return NSColorSpaceModelGray;
    case kCGColorSpaceModelRGB:
        return NSColorSpaceModelRGB;
    case kCGColorSpaceModelCMYK:
        return NSColorSpaceModelCMYK;
    case kCGColorSpaceModelLab:
        return NSColorSpaceModelLAB;
    case kCGColorSpaceModelDeviceN:
        return NSColorSpaceModelDeviceN;
    case kCGColorSpaceModelIndexed:
        return NSColorSpaceModelIndexed;
    case kCGColorSpaceModelPattern:
        return NSColorSpaceModelPatterned;
    default:
        return NSColorSpaceModelUnknown;
    }
}

// An indexed space reports the components of its base space, as CGColorSpaceGetNumberOfComponents does.
- (NSInteger) numberOfColorComponents {
    return (NSInteger) CGColorSpaceGetNumberOfComponents(_cgColorSpace);
}

- (nullable instancetype) initWithICCProfileData: (NSData *) iccData {
    CGColorSpaceRef space = iccData != nil ? CGColorSpaceCreateWithICCProfile((CFDataRef) iccData) : NULL;
    if (space == NULL) {
        [self release];
        return nil;
    }
    self = [self initWithCGColorSpace: space];
    CGColorSpaceRelease(space);
    return self;
}

- (NSData *) ICCProfileData {
    return [(NSData *) CGColorSpaceCopyICCData(_cgColorSpace) autorelease];
}

// Equality and hash are those of the CoreGraphics space, so the same space reached through NSColorSpace or through
// a bitmap's CGImage compares equal.
- (BOOL) isEqual: (id) other {
    if (other == self)
        return YES;
    if (![other isKindOfClass: [NSColorSpace class]])
        return NO;
    CGColorSpaceRef otherSpace = [(NSColorSpace *) other CGColorSpace];
    if (otherSpace == _cgColorSpace)
        return YES;
    return otherSpace != NULL && _cgColorSpace != NULL && CFEqual(_cgColorSpace, otherSpace);
}

- (NSUInteger) hash {
    return _cgColorSpace != NULL ? (NSUInteger) CFHash(_cgColorSpace) : 0;
}

// The name macOS shows for the space (its profile description). Only the named spaces of this class
// are told apart; any other space gets the name of its model.
- (NSString *) localizedName {
    struct {
        CFStringRef creator;
        NSString *name;
    } named[] = {
        { kCGColorSpaceSRGB, @"sRGB IEC61966-2.1" },
        { kCGColorSpaceDisplayP3, @"Display P3" },
        { kCGColorSpaceGenericRGB, @"Generic RGB Profile" },
        { kCGColorSpaceGenericGray, @"Generic Gray Profile" },
        { kCGColorSpaceGenericGrayGamma2_2, @"Generic Gray Gamma 2.2 Profile" },
    };
    for (size_t i = 0; i < sizeof(named) / sizeof(named[0]); i++) {
        CGColorSpaceRef space = CGColorSpaceCreateWithName(named[i].creator);
        BOOL same = space != NULL && CFEqual(space, _cgColorSpace);
        CGColorSpaceRelease(space);
        if (same)
            return named[i].name;
    }
    switch (CGColorSpaceGetModel(_cgColorSpace)) {
    case kCGColorSpaceModelMonochrome:
        return @"Gray";
    case kCGColorSpaceModelRGB:
        return @"RGB";
    case kCGColorSpaceModelCMYK:
        return @"CMYK";
    default:
        return @"Color Space";
    }
}

@end

NSString* _NSColorSpaceNameFromNum(void) {
    NSUnimplementedFunction();
    return nil;
};
