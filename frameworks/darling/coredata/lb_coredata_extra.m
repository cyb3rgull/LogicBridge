// LogicBridge: CoreData API Logic imports that cocotron's CoreData lacks.
#import <CoreData/CoreData.h>
#import "NSXMLPersistentStore.h"
NSString * const NSBinaryStoreSecureDecodingClasses = @"NSBinaryStoreSecureDecodingClasses";
NSString * const NSPersistentStoreFileProtectionKey = @"NSPersistentStoreFileProtectionKey";

// NSBatchInsertRequest: implemented in CoreData/NSBatchInsertRequest.m (executed by the context).

// LogicBridge: NSBinaryStoreType. Apple's binary store is an atomic store in a private archive format. This one is an
// atomic store too and keeps the same objects, but its file has the layout of this framework's XML store: files
// written here are read back here; a binary store file written by macOS is not understood (loading it reports an error).
@interface LBBinaryPersistentStore : NSXMLPersistentStore
@end
@implementation LBBinaryPersistentStore
+ (void)load
{
    [NSPersistentStoreCoordinator registerStoreClass:self forStoreType:NSBinaryStoreType];
}
- (NSString *)type { return NSBinaryStoreType; }
@end

// -[NSManagedObjectContext existingObjectWithID:error:] (Logic 13). Returns the object only if it exists: registered
// and initialized (or inserted) in this context, known to the parent context, or present in the persistent store;
// otherwise nil with NSManagedObjectReferentialIntegrityError, as Core Data documents.
#import "NSManagedObjectContext-Private.h"
@implementation NSManagedObjectContext (LBExistingObject)
- (NSManagedObject *)existingObjectWithID:(NSManagedObjectID *)objectID error:(NSError **)error
{
    NSManagedObject *object = [self objectRegisteredForID:objectID];
    if (object != nil && (![object isFault] || [object isInserted])) return object;
    BOOL exists;
    if ([objectID isTemporaryID]) exists = object != nil;
    else if ([self parentContext] != nil) exists = [[self parentContext] existingObjectWithID:objectID error:NULL] != nil;
    else exists = [self _cacheNodeForObjectID:objectID] != nil;
    if (!exists) {
        if (error != NULL)
            *error = [NSError errorWithDomain:NSCocoaErrorDomain code:133000 /* NSManagedObjectReferentialIntegrityError */
                                     userInfo:@{NSAffectedObjectsErrorKey: @[objectID]}];
        return nil;
    }
    return [self objectWithID:objectID];
}
@end
