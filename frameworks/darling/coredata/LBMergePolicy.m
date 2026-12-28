// The policies belong to Core Data. Cocoa-only programs must not need
// an Objective-C image callback to discover this optional framework.
#import <Foundation/Foundation.h>
#import <CoreData/NSMergePolicy.h>
#import <objc/runtime.h>

static char typeKey;
@implementation NSMergePolicy (LBMergePolicy)
- (id)initWithMergeType:(NSUInteger)type {
    self = [super init];
    if (self) objc_setAssociatedObject(self, &typeKey, [NSNumber numberWithUnsignedInteger:type],
                                      OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return self;
}
- (NSUInteger)mergeType {
    if (self == NSMergeByPropertyStoreTrumpMergePolicy) return 1;
    if (self == NSMergeByPropertyObjectTrumpMergePolicy) return 2;
    if (self == NSOverwriteMergePolicy) return 3;
    if (self == NSRollbackMergePolicy) return 4;
    return [objc_getAssociatedObject(self, &typeKey) unsignedIntegerValue];
}
+ (id)errorMergePolicy { return NSErrorMergePolicy; }
+ (id)mergeByPropertyStoreTrumpMergePolicy { return NSMergeByPropertyStoreTrumpMergePolicy; }
+ (id)mergeByPropertyObjectTrumpMergePolicy { return NSMergeByPropertyObjectTrumpMergePolicy; }
+ (id)overwriteMergePolicy { return NSOverwriteMergePolicy; }
+ (id)rollbackMergePolicy { return NSRollbackMergePolicy; }

// Keep existing behavior. Resolution for non-error policies is handled at commit.
- (BOOL)resolveConflicts:(NSArray *)conflicts error:(NSError **)error {
    if (![conflicts count] || [self mergeType] != 0) return YES;
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:133020 userInfo:nil];
    return NO;
}
- (BOOL)resolveOptimisticLockingVersionConflicts:(NSArray *)conflicts error:(NSError **)error {
    return [self resolveConflicts:conflicts error:error];
}
- (BOOL)resolveConstraintConflicts:(NSArray *)conflicts error:(NSError **)error {
    return [self resolveConflicts:conflicts error:error];
}
@end

// Cocotron creates its exported policy objects in +initialize.
__attribute__((constructor)) static void LBInitializeStandardPolicies(void) {
    (void)[NSMergePolicy class];
}
