#import "NSInMemoryPersistentStore.h"
#import "NSManagedObject-Private.h"
#import <CoreData/NSAtomicStoreCacheNode.h>
#import <CoreData/NSAttributeDescription.h>
#import <CoreData/NSEntityDescription.h>
#import <CoreData/NSManagedObject.h>
#import <CoreData/NSPersistentStoreCoordinator.h>
#import <CoreData/NSRelationshipDescription.h>

// The nodes are the store. (It inherits from the XML store, but nothing of it ever becomes XML: keeping that document up to date cost
// milliseconds for each object of each save. Logic saves its list of Audio Units after every one it looks at.)
@interface NSXMLPersistentStore (Nodes)
- (NSAtomicStoreCacheNode *) cacheNodeForEntity: (NSEntityDescription *) entity referenceObject: reference;
@end

@implementation NSInMemoryPersistentStore {
    long _lastReference;
}

+ (NSDictionary *) metadataForPersistentStoreWithURL: (NSURL *) url
                                               error: (NSError **) error
{
    return nil;
}

- (BOOL)_readStoreURLOnInitialization {
    return NO;
}

- (NSString *) type {
    return NSInMemoryStoreType;
}

- (BOOL) load: (NSError **) errorp {
    return YES;
}

- (BOOL) save: (NSError **) error {
    return YES;
}

- (long) _lastReference {
    return _lastReference;
}

- (void) _setLastReference: (long) value {
    _lastReference = value;
}

- newReferenceObjectForManagedObject: (NSManagedObject *) managedObject {
    @synchronized(self) {
        return [[NSString alloc] initWithFormat: @"r%ld", ++_lastReference];
    }
}

- (NSAtomicStoreCacheNode *) newCacheNodeForManagedObject:
        (NSManagedObject *) managedObject
{
    NSManagedObjectID *objectID = [managedObject objectID];
    NSAtomicStoreCacheNode *node = [_referenceToCacheNode objectForKey: [self referenceObjectForObjectID: objectID]];

    if (node != nil) // (a relationship was there first)
        return [node retain];
    node = [[NSAtomicStoreCacheNode alloc] initWithObjectID: objectID];
    [_referenceToCacheNode setObject: node forKey: [self referenceObjectForObjectID: objectID]];
    return node;
}

- (void) updateCacheNode: (NSAtomicStoreCacheNode *) node
        fromManagedObject: (NSManagedObject *) managedObject
{
    NSEntityDescription *entity = [managedObject entity];
    NSDictionary *attributes = [entity attributesByName];

    for (NSString *name in attributes)
        [node setValue: [managedObject _lbPrimitiveValueForKey: name] forKey: name];

    NSDictionary *relationships = [entity relationshipsByName];

    for (NSString *name in relationships) {
        NSRelationshipDescription *relationship = [relationships objectForKey: name];
        id value = [managedObject _lbPrimitiveValueForKey: name]; // (object IDs)

        if (![relationship isToMany]) {
            [node setValue: value != nil ? [self cacheNodeForEntity: [value entity] referenceObject: [self referenceObjectForObjectID: value]] : nil
                    forKey: name];
            continue;
        }
        if (value != nil && ![value isKindOfClass: [NSSet class]]) {
            NSLog(@"relationship isToMany, value is not a set");
            continue;
        }

        NSMutableSet *nodes = [NSMutableSet set];

        for (NSManagedObjectID *objectID in value)
            [nodes addObject: [self cacheNodeForEntity: [objectID entity] referenceObject: [self referenceObjectForObjectID: objectID]]];
        [node setValue: nodes forKey: name];
    }
}

- (void) willRemoveCacheNodes: (NSSet *) cacheNodes {
    for (NSAtomicStoreCacheNode *node in cacheNodes) {
        [_referenceToCacheNode removeObjectForKey: [self referenceObjectForObjectID: [node objectID]]];
        [_cacheNodes removeObject: node];
    }
}

@end
