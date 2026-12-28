#import <CoreData/NSAtomicStore.h>
#include <sqlite3.h>

@interface NSSQLitePersistentStore : NSAtomicStore {
    sqlite3 *_database;
    NSData *_modelDescription;
    NSArray *_selectedEntities;
    long long _revision;
    NSMutableDictionary *_lastNumbers; // entity name -> highest object number handed out
    // LogicBridge: a store file in Core Data's own (macOS) format; see NSSQLitePersistentStore+Apple.m.
    BOOL _apple;
    NSMutableDictionary *_apEntityNumbers, *_apEntities, *_apMax, *_apColumns, *_apNodes, *_apOpts, *_apJoins;
    NSDictionary *_apStoredMetadata;
    int _apTogether; // depth of -_appleTogether:
    NSMutableDictionary *_apKept, *_apPlans; // statements by their text; what is read and written of an entity
}
- (BOOL)_commitInserted:(NSSet *)inserted updated:(NSSet *)updated deleted:(NSSet *)deleted error:(NSError **)error;
- (long long)_versionForObjectID:(NSManagedObjectID *)objectID;
- (BOOL)_execute:(const char *)sql;
- (sqlite3_stmt *)_prepare:(const char *)sql;
@end

@interface NSSQLitePersistentStore (AppleFormat)
+ (BOOL)_isAppleFormatAtPath:(NSString *)path;
+ (NSDictionary *)_appleMetadataAtPath:(NSString *)path;
+ (BOOL)_setAppleMetadata:(NSDictionary *)metadata atPath:(NSString *)path;
- (BOOL)_isAppleFormat;
- (BOOL)_appleLoad:(NSError **)error;
- (NSArray *)_appleObjectIDsForEntity:(NSEntityDescription *)entity predicate:(NSPredicate *)predicate
                      sortDescriptors:(NSArray *)sortDescriptors offset:(NSUInteger)offset limit:(NSUInteger)limit
                       predicateDone:(BOOL *)predicateDone sortDone:(BOOL *)sortDone;
- (NSUInteger)_appleCountForEntity:(NSEntityDescription *)entity predicate:(NSPredicate *)predicate;
- (NSAtomicStoreCacheNode *)_appleNodeForObjectID:(NSManagedObjectID *)objectID;
- (long long)_appleVersionForObjectID:(NSManagedObjectID *)objectID;
- (id)_appleNewReferenceObject:(NSManagedObject *)object;
- (BOOL)_appleCommitInserted:(NSSet *)inserted updated:(NSSet *)updated deleted:(NSSet *)deleted error:(NSError **)error;
- (NSArray *)_appleUniquenessConstraintsForEntity:(NSEntityDescription *)entity;
- (NSManagedObjectID *)_appleObjectIDForEntity:(NSEntityDescription *)entity keys:(NSArray *)keys values:(NSArray *)values known:(BOOL *)known;
- (void)_appleTogether:(void (^)(void))work; // one transaction for the rows the block reads, and statements are kept
- (void)_appleReleaseState;
@end
