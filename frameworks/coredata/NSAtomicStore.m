#import "NSManagedObject-Private.h"
#import "NSManagedObjectID-Private.h"
#import <CoreData/NSAtomicStore.h>
#import <CoreData/NSAtomicStoreCacheNode.h>
#import <CoreData/NSManagedObject.h>
#import <Foundation/NSMutableDictionary.h>
#import <Foundation/NSMutableSet.h>
#import <Foundation/NSRaise.h>

// LogicBridge: how many times cache nodes were added to any atomic store (a fetch index of a context notices nodes it has not seen).
unsigned long _LBAtomicStoreAdditions;

@implementation NSAtomicStore

- initWithPersistentStoreCoordinator:
          (NSPersistentStoreCoordinator *) coordinator
                   configurationName: (NSString *) configurationName
                                 URL: (NSURL *) url
                             options: (NSDictionary *) options
{
    if ([super initWithPersistentStoreCoordinator: coordinator
                                configurationName: configurationName
                                              URL: url
                                          options: options] == nil)
        return nil;

    _metadata = [[NSDictionary alloc] init];
    _cacheNodes = [[NSMutableSet alloc] init];
    _objectIDToCacheNode = [[NSMutableDictionary alloc] init];
    _objectIDTable = [[NSMutableDictionary alloc] init];
    return self;
}

- (void) dealloc {
    [_metadata release];
    [_cacheNodes release];
    [_objectIDToCacheNode release];
    [_objectIDTable release];
    [super dealloc];
}

- (NSSet *) cacheNodes {
    return _cacheNodes;
}

- (NSDictionary *) metadata {
    return _metadata;
}

- (void) setMetadata: (NSDictionary *) value {
    value = [value copy];
    [_metadata release];
    _metadata = value;
}

- (void) addCacheNodes: (NSSet *) values {
    for (NSAtomicStoreCacheNode *node in values) {

        [_objectIDToCacheNode setObject: node forKey: [node objectID]];
    }
    [_cacheNodes unionSet: values];
    __atomic_add_fetch(&_LBAtomicStoreAdditions, 1, __ATOMIC_SEQ_CST);
}

- (NSAtomicStoreCacheNode *) cacheNodeForObjectID:
        (NSManagedObjectID *) objectID
{
    NSAtomicStoreCacheNode *result =
            [_objectIDToCacheNode objectForKey: objectID];

    return result;
}

- (NSAtomicStoreCacheNode *) newCacheNodeForManagedObject:
        (NSManagedObject *) managedObject
{
    return [[NSAtomicStoreCacheNode alloc]
            initWithObjectID: [managedObject objectID]];
}

- (NSManagedObjectID *) objectIDForEntity: (NSEntityDescription *) entity
                          referenceObject: referenceObject
{
    // Independent context queues can request the same ID concurrently.
    // Lookup and publication must use the same lock as explicit registration.
    @synchronized(_objectIDTable) {
        NSMutableDictionary *refTable = [_objectIDTable objectForKey: [entity name]];
        NSManagedObjectID *result = [refTable objectForKey: referenceObject];
        if (!result) {
            result = [[[NSManagedObjectID alloc] _initWithEntity: entity
                                                referenceObject: referenceObject] autorelease];
            [result setStoreIdentifier: [self identifier]];
            [result setPersistentStore: self];
            [self _uniqueObjectID: result];
        }
        return result;
    }
}

- (void) _uniqueObjectID: (NSManagedObjectID *) objectID {
    @synchronized(_objectIDTable) {
        NSString *name = [[objectID entity] name];
        NSMutableDictionary *refTable = [_objectIDTable objectForKey: name];
        if (!refTable) {
            refTable = [NSMutableDictionary dictionary];
            [_objectIDTable setObject: refTable forKey: name];
        }
        [refTable setObject: objectID forKey: [objectID referenceObject]];
    }
}

- referenceObjectForObjectID: (NSManagedObjectID *) objectID {
    return [objectID referenceObject];
}

- (void) willRemoveCacheNodes: (NSSet *) cacheNodes {
}

// The path component an object ID of this store has in its URI representation, and the way back.
// Stores that number their objects with integers show them as p<N>.
- (NSString *) _URIComponentForReferenceObject: (id) reference {
    if ([reference isKindOfClass: [NSNumber class]])
        return [NSString stringWithFormat: @"p%@", reference];
    return [reference description];
}

- (id) _referenceObjectForURIComponent: (NSString *) component {
    long long number;

    if ([component length] > 1 && [component characterAtIndex: 0] == 'p') {
        NSScanner *scanner = [NSScanner scannerWithString: [component substringFromIndex: 1]];

        if ([scanner scanLongLong: &number] && [scanner isAtEnd] && number > 0)
            return [NSNumber numberWithLongLong: number];
    }
    return nil;
}

- newReferenceObjectForManagedObject: (NSManagedObject *) managedObject {
    NSInvalidAbstractInvocation();
    return 0;
}

- (void) updateCacheNode: (NSAtomicStoreCacheNode *) node
        fromManagedObject: (NSManagedObject *) managedObject
{
    NSInvalidAbstractInvocation();
}

- (BOOL) load: (NSError **) error {
    NSInvalidAbstractInvocation();
    return 0;
}

- (BOOL) save: (NSError **) error {
    NSInvalidAbstractInvocation();
    return 0;
}

@end
