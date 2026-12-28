// LogicBridge: keyed archiving of Core Animation animations (CATransition, CABasicAnimation, ...), which nibs contain
// when a view has animations set in Interface Builder (Logic's New Track sheet archives a CATransition for the key
// "subviews"). The layout is the one seen in compiled nibs and matches the layer archives of CAKeyedCoding.m: one key
// per property that was set and an array "__CACodingContents" naming those keys. Object values are read as they are;
// the numeric properties are read with the type of the property.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

static BOOL LBIsNamed(NSString *key, const char *const *names)
{
    for (; *names != NULL; names++)
        if (strcmp([key UTF8String], *names) == 0) return YES;
    return NO;
}

@interface CAAnimation (LBAnimationCoding)
@end

@implementation CAAnimation (LBAnimationCoding)

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [self init];
    if (self == nil) return nil;
    static const char *const doubles[] = { "duration", "beginTime", "timeOffset", "repeatDuration", NULL };
    static const char *const floats[] = { "repeatCount", "speed", "startProgress", "endProgress", NULL };
    static const char *const bools[] = { "autoreverses", "removedOnCompletion", "additive", "cumulative", NULL };
    NSArray *keys = [coder decodeObjectForKey:@"__CACodingContents"];
    if (![keys isKindOfClass:[NSArray class]]) return self;
    for (NSString *key in keys) {
        if (![key isKindOfClass:[NSString class]] || ![coder containsValueForKey:key]) continue;
        @try {
            if (LBIsNamed(key, doubles))
                [self setValue:[NSNumber numberWithDouble:[coder decodeDoubleForKey:key]] forKey:key];
            else if (LBIsNamed(key, floats))
                [self setValue:[NSNumber numberWithFloat:[coder decodeFloatForKey:key]] forKey:key];
            else if (LBIsNamed(key, bools))
                [self setValue:[NSNumber numberWithBool:[coder decodeBoolForKey:key]] forKey:key];
            else {
                id value = [coder decodeObjectForKey:key];
                if (value != nil) [self setValue:value forKey:key];
            }
        } @catch (NSException *exception) {
            NSLog(@"LB_ANIMATION_CODING %@: key \"%@\" of the archive was not applied (%@)", [self class], key, [exception reason]);
        }
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    // Writing animation archives is not implemented; an empty key list decodes as an animation with default values.
    NSLog(@"LB_ANIMATION_CODING encoding %@ writes no properties (not implemented)", [self class]);
    [coder encodeObject:[NSArray array] forKey:@"__CACodingContents"];
}

@end
