// LogicBridge additions to Darling's UniformTypeIdentifiers framework.
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface UTType (LBPrivate)
@end
@implementation UTType (LBPrivate)
// Private: the type of the machine the app runs on (on a Mac a model-specific type such as com.apple.macbookpro-…).
// A Windows PC has no Apple model type; the generic computer type is the truthful answer.
+ (UTType *)_typeOfCurrentDevice
{
    return [UTType typeWithIdentifier:@"public.computer"];
}
@end
