#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
/* Copyright(c)2008 Dan Knapp

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files(the "Software"), to deal in the
Software without restriction, including without limitation the rights to use,
copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the
Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. */
#import "NSEntityDescription-Private.h"
#import "NSSQLitePersistentStore.h"
#import <CoreData/NSMergePolicy.h>
#import <Foundation/NSComparisonPredicate.h>
#import <Foundation/NSCompoundPredicate.h>
#import <Foundation/NSExpression.h>
#import "NSManagedObject-Private.h"
#import "NSManagedObjectID-Private.h"
#import "NSPersistentStoreCoordinator-Private.h"
#import <CoreData/CoreDataErrors.h>
#import <CoreData/NSAtomicStore.h>
#import <CoreData/NSAttributeDescription.h>
#import <CoreData/NSRelationshipDescription.h>
#import <CoreData/NSEntityDescription.h>
#import <CoreData/NSBatchDeleteRequest.h>
#import <CoreData/NSBatchUpdateRequest.h>
#import <CoreData/NSFetchRequest.h>
#import <CoreData/NSPersistentStoreRequest.h>
#import "NSBatchRequests-Private.h"
#import <CoreData/NSManagedObject.h>
#import <CoreData/NSManagedObjectContext.h>
#import <CoreData/NSManagedObjectModel.h>
#import <CoreData/NSPersistentStore.h>
#import <Foundation/NSRaise.h>
#import <Foundation/NSUndoManager.h>

// QUIRK: several of these notification names and keys have string values that are not spelled
// like the symbol (for example the "inserted" key and the NSManagingContext...Notification
// names). Not documented: the headers declare only the symbols. Evidence: black-box observation
// of the exported constants on macOS 26.7.3 (tier 2); macOS 10.14.4 agrees for the notification
// names, the inserted and updated keys and the object-ID keys.
// Test: tests/coredata-context-notification-names.m
NSString *const NSManagedObjectContextWillSaveNotification =
        @"NSManagingContextWillSaveChangesNotification";
NSString *const NSManagedObjectContextDidSaveNotification =
        @"NSManagingContextDidSaveChangesNotification";
NSString *const NSManagedObjectContextObjectsDidChangeNotification =
        @"NSObjectsChangedInManagingContextNotification";
NSString *const NSManagedObjectContextDidSaveObjectIDsNotification =
        @"NSManagedObjectContextDidSaveObjectIDsNotification";
NSString *const NSManagedObjectContextDidMergeChangesObjectIDsNotification =
        @"NSManagedObjectContextDidMergeChangesObjectIDsNotification";

NSString *const NSInsertedObjectsKey = @"inserted";
NSString *const NSUpdatedObjectsKey = @"updated";
NSString *const NSDeletedObjectsKey = @"deleted";
NSString *const NSRefreshedObjectsKey = @"refreshed";
NSString *const NSInvalidatedObjectsKey = @"invalidated";
NSString *const NSInvalidatedAllObjectsKey = @"invalidatedAll";

NSString *const NSInsertedObjectIDsKey = @"inserted_objectIDs";
NSString *const NSUpdatedObjectIDsKey = @"updated_objectIDs";
NSString *const NSDeletedObjectIDsKey = @"deleted_objectIDs";
NSString *const NSRefreshedObjectIDsKey = @"refreshed_objectIDs";
NSString *const NSInvalidatedObjectIDsKey = @"invalidated_objectIDs";

@interface NSFetchRequest (DarlingEntityLookup)
- (NSEntityDescription *) _entityIfKnown;
@end

@interface NSAtomicStore (private)
- (void) _uniqueObjectID: (NSManagedObjectID *) objectID;
@end

// The queues of the queue-based contexts (NSPrivateQueueConcurrencyType and NSMainQueueConcurrencyType) are
// dispatch queues, and their API takes Blocks. Without Blocks there are none: such a context works on the
// caller's thread like a confinement one.
#if __BLOCKS__
static char ContextQueueKey;
#endif /* __BLOCKS__ */


// The userInfo of the change and save notifications: only the kinds of change that occurred have a
// key.
//
// QUIRK: the keys of kinds without any object are absent rather than mapped to empty sets. macOS
// 10.14 differs for the save notification only (its inserted and updated keys are always present,
// possibly empty); the form of the change notification and of the later systems is followed.
// Not documented. Evidence: black-box observation on macOS 10.14.4 and 26.7.3 (tier 2).
// Test: tests/coredata-child-context.m (the change notification's keys)
static NSDictionary *_DarlingChangeNotificationInfo(NSSet *inserted, NSSet *updated, NSSet *deleted, NSSet *refreshed) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];

    if ([inserted count])
        [info setObject: [NSSet setWithSet: inserted] forKey: NSInsertedObjectsKey];
    if ([updated count])
        [info setObject: [NSSet setWithSet: updated] forKey: NSUpdatedObjectsKey];
    if ([deleted count])
        [info setObject: [NSSet setWithSet: deleted] forKey: NSDeletedObjectsKey];
    if ([refreshed count])
        [info setObject: [NSSet setWithSet: refreshed] forKey: NSRefreshedObjectsKey];
    return info;
}

// Evaluates fetch predicates in memory against the managed objects. Stores that run fetches as
// SQL treat a comparison with a missing (nil) value as unknown, so a row whose value is nil
// matches neither the predicate nor its negation; that is reproduced here for SQLite stores.
//
// QUIRK: for SQLite stores a nil value compared with a non-nil value by ==, !=, <, <=, >, >=, IN
// or BETWEEN is neither true nor false (negations do not match either), while the string
// operators (BEGINSWITH, CONTAINS, LIKE, ...) simply do not match, so their negations do.
// Not documented. Evidence: black-box observation on macOS 10.14.4 and 26.7.3 (tier 2).
// Test: tests/coredata-fetch-predicates.m (the nil-title and nil-writer cases)
typedef enum { DarlingPredicateFalse = 0, DarlingPredicateTrue = 1, DarlingPredicateUnknown = 2 } DarlingPredicateResult;

static DarlingPredicateResult _DarlingPredicateMatches(NSPredicate *predicate, NSManagedObject *object, BOOL sqlNulls) {
    if (!sqlNulls)
        return [predicate evaluateWithObject: object] ? DarlingPredicateTrue : DarlingPredicateFalse;

    if ([predicate isKindOfClass: [NSCompoundPredicate class]]) {
        NSCompoundPredicate *compound = (NSCompoundPredicate *) predicate;
        NSCompoundPredicateType type = [compound compoundPredicateType];
        BOOL sawUnknown = NO;

        for (NSPredicate *sub in [compound subpredicates]) {
            DarlingPredicateResult result = _DarlingPredicateMatches(sub, object, sqlNulls);

            if (type == NSNotPredicateType) {
                if (result == DarlingPredicateUnknown)
                    return DarlingPredicateUnknown;
                return result == DarlingPredicateTrue ? DarlingPredicateFalse : DarlingPredicateTrue;
            }
            if (result == DarlingPredicateUnknown)
                sawUnknown = YES;
            else if (type == NSAndPredicateType && result == DarlingPredicateFalse)
                return DarlingPredicateFalse;
            else if (type == NSOrPredicateType && result == DarlingPredicateTrue)
                return DarlingPredicateTrue;
        }
        if (type == NSNotPredicateType)
            return DarlingPredicateTrue;
        if (sawUnknown)
            return DarlingPredicateUnknown;
        return type == NSAndPredicateType ? DarlingPredicateTrue : DarlingPredicateFalse;
    }

    if ([predicate isKindOfClass: [NSComparisonPredicate class]]) {
        NSComparisonPredicate *comparison = (NSComparisonPredicate *) predicate;

        switch ([comparison predicateOperatorType]) {
        case NSEqualToPredicateOperatorType:
        case NSNotEqualToPredicateOperatorType:
        case NSLessThanPredicateOperatorType:
        case NSLessThanOrEqualToPredicateOperatorType:
        case NSGreaterThanPredicateOperatorType:
        case NSGreaterThanOrEqualToPredicateOperatorType:
        case NSInPredicateOperatorType:
        case NSBetweenPredicateOperatorType:
            if ([comparison comparisonPredicateModifier] == NSDirectPredicateModifier) {
                id left = [[comparison leftExpression] expressionValueWithObject: object context: nil];
                id right = [[comparison rightExpression] expressionValueWithObject: object context: nil];

                if ((left == nil || left == [NSNull null]) && right != nil && right != [NSNull null])
                    return DarlingPredicateUnknown;
            }
            break;
        default:
            break;
        }
    }
    return [predicate evaluateWithObject: object] ? DarlingPredicateTrue : DarlingPredicateFalse;
}

// The target of the undo actions the context records. It is not the context: an undo manager that
// retains its targets (the tree's Foundation does today) would own a context that owns the
// manager, and one that keeps an unowned reference (the documented contract) would need the
// context to outlive its actions. This object carries no reference to the context, is owned by it,
// and is what the context removes its actions by, so no action can outlive it. The objects it
// acts on lead back to their context.
@interface DarlingContextUndoTarget : NSObject
- (void) undoChange: (NSDictionary *) change;
- (void) undoInsert: (NSManagedObject *) object;
- (void) redoInsert: (NSManagedObject *) object;
- (void) undoDelete: (NSManagedObject *) object;
- (void) redoDelete: (NSManagedObject *) object;
@end

// Works through the items. The rows that takes from a store in Apple's format are read in groups, each in one transaction:
// others who want to write wait no longer than for a group.
enum { LBRowsTogether = 256 };
static void inGroups(NSArray *items, id store, void (^work)(id item)) {
    const NSUInteger count = [items count];
    const BOOL together = count > 1 && [store isKindOfClass: [NSSQLitePersistentStore class]] && [store _isAppleFormat];
    for (NSUInteger from = 0; from < count; from += LBRowsTogether) {
        void (^group)(void) = ^{
            @autoreleasepool {
                for (NSUInteger index = from; index < MIN(from + LBRowsTogether, count); index++) work([items objectAtIndex: index]);
            }
        };
        if (together) [(NSSQLitePersistentStore *)store _appleTogether: group];
        else group();
    }
}

@interface NSManagedObjectContext (DarlingUndo)
- (void) _undoInsertOfObject: (NSManagedObject *) object;
- (void) _lbInsertObject: (NSManagedObject *) object;
- (void) _redoInsertOfObject: (NSManagedObject *) object;
- (void) _undoDeleteOfObject: (NSManagedObject *) object;
- (void) _redoDeleteOfObject: (NSManagedObject *) object;
- (void) _objectDidChangeThroughUndo: (NSManagedObject *) object;
@end

@implementation DarlingContextUndoTarget

- (void) undoChange: (NSDictionary *) change {
    id object = [change objectForKey: @"object"];
    id value = [change objectForKey: @"value"];

    [object setValue: (value == [NSNull null] ? nil : value) forKey: [change objectForKey: @"key"]];
    [[object managedObjectContext] _objectDidChangeThroughUndo: object];
}

- (void) undoInsert: (NSManagedObject *) object { [[object managedObjectContext] _undoInsertOfObject: object]; }
- (void) redoInsert: (NSManagedObject *) object { [[object managedObjectContext] _redoInsertOfObject: object]; }
- (void) undoDelete: (NSManagedObject *) object { [[object managedObjectContext] _undoDeleteOfObject: object]; }
- (void) redoDelete: (NSManagedObject *) object { [[object managedObjectContext] _redoDeleteOfObject: object]; }

@end

// What a child context asks of its parent, on the parent's queue.
struct ParentFetch {
    NSManagedObjectContext *parent;
    NSFetchRequest *request;
    NSArray *ids; // retained; nil when the fetch failed
    NSError *error; // retained
};

static void fetchInParent(void *argument) {
    struct ParentFetch *fetch = argument;
    NSError *error = nil;
    NSArray *found = [fetch->parent executeFetchRequest: fetch->request error: &error];
    NSMutableArray *ids = [NSMutableArray array];

    for (NSManagedObject *object in found)
        [ids addObject: [object objectID]];
    fetch->ids = found != nil ? [ids retain] : nil;
    fetch->error = [error retain];
}

struct ChildSave {
    NSManagedObjectContext *parent;
    NSSet *inserted;
    NSSet *updated;
    NSSet *deleted;
};

static void adoptChildSave(void *argument) {
    struct ChildSave *save = argument;
    [save->parent _adoptChangesInserted: save->inserted updated: save->updated deleted: save->deleted];
}

// NSArray hashes by count. An array of [names, values] puts every row in
// one collision chain. Keep full equality, but mix the components so the
// dictionary can narrow candidates before it compares both arrays.
@interface LBBatchConstraintKey : NSObject <NSCopying> {
    NSArray *_names;
    NSArray *_values;
    NSUInteger _componentHash;
}
- (id)initWithNames:(NSArray *)names values:(NSArray *)values;
@end

@implementation LBBatchConstraintKey
- (id)initWithNames:(NSArray *)names values:(NSArray *)values {
    if ((self = [super init])) {
        _names = [names copy];
        _values = [[NSArray alloc] initWithArray:values copyItems:YES];
        NSUInteger h = 17;
        for (id part in _names) h = h * 31 + [part hash];
        for (id part in _values) h = h * 31 + [part hash];
        _componentHash = h;
    }
    return self;
}
- (NSUInteger)hash { return _componentHash; }
- (BOOL)isEqual:(id)other {
    if (self == other) return YES;
    if (![other isKindOfClass:[LBBatchConstraintKey class]]) return NO;
    LBBatchConstraintKey *key = other;
    return _componentHash == key->_componentHash &&
        [_names isEqualToArray:key->_names] && [_values isEqualToArray:key->_values];
}
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (void)dealloc {
    [_names release];
    [_values release];
    [super dealloc];
}
@end

// LogicBridge: an index for fetches by equality. A fetch looked at every object of the entity; an application that looks up each of
// its objects before it adds it (Logic does so with every Audio Unit when it starts) compared all with all. An index holds the objects
// of an entity by their values of the attributes such a fetch compares. It only narrows down what is looked at: every hit is checked
// for being a live object of the entity and then evaluated with the predicate as before. What it must not do is miss an object, so
// each object that is registered or whose values change is noted and filed anew before the next look, and an index is dropped when
// objects leave the context or when a store got nodes from elsewhere.
extern unsigned long _LBAtomicStoreAdditions;

@interface LBFetchIndex : NSObject {
  @public
    NSEntityDescription *entity;
    NSArray *keys, *stores;
    CFMutableDictionaryRef filed; // key text -> set of objects (by pointer)
    NSMutableArray *noted;
    unsigned long additions;
}
@end
@implementation LBFetchIndex
- (void) dealloc {
    [entity release]; [keys release]; [stores release]; [noted release];
    if (filed) CFRelease(filed);
    [super dealloc];
}
@end

// The text of a value in an index key; nil for a value no constant of the fetch can be equal to. Equal values have equal texts.
static NSString *LBIndexText(id value) {
    if ([value isKindOfClass: [NSString class]]) return [NSString stringWithFormat: @"s%lu %@", (unsigned long) [value length], value];
    if ([value isKindOfClass: [NSNumber class]]) return [NSString stringWithFormat: @"n%lld", [value longLongValue]];
    return nil;
}

static NSString *LBIndexKey(NSArray *values) {
    NSMutableString *key = [NSMutableString string];
    for (id value in values) {
        NSString *text = LBIndexText(value);
        if (!text) return nil;
        [key appendString: text]; [key appendString: @"|"];
    }
    return key;
}

// attribute == constant, or several of them joined by AND: the attributes in the order of their names and their constants.
static BOOL LBEqualities(NSPredicate *predicate, NSEntityDescription *entity, NSMutableDictionary *found) {
    if ([predicate isKindOfClass: [NSCompoundPredicate class]]) {
        if ([(NSCompoundPredicate *) predicate compoundPredicateType] != NSAndPredicateType) return NO;
        for (NSPredicate *sub in [(NSCompoundPredicate *) predicate subpredicates])
            if (!LBEqualities(sub, entity, found)) return NO;
        return YES;
    }
    if (![predicate isKindOfClass: [NSComparisonPredicate class]]) return NO;
    NSComparisonPredicate *comparison = (NSComparisonPredicate *) predicate;
    if ([comparison predicateOperatorType] != NSEqualToPredicateOperatorType || [comparison options] != 0 ||
        [comparison comparisonPredicateModifier] != NSDirectPredicateModifier) return NO;
    NSExpression *left = [comparison leftExpression], *right = [comparison rightExpression];
    if ([left expressionType] == NSConstantValueExpressionType) { NSExpression *other = left; left = right; right = other; }
    if ([left expressionType] != NSKeyPathExpressionType || [right expressionType] != NSConstantValueExpressionType) return NO;
    NSString *name = [left keyPath]; id value = [right constantValue];
    NSAttributeDescription *attribute = name ? [[entity attributesByName] objectForKey: name] : nil;
    if (!attribute || [found objectForKey: name]) return NO;
    switch ([attribute attributeType]) {
    case NSInteger16AttributeType: case NSInteger32AttributeType: case NSInteger64AttributeType: case NSBooleanAttributeType:
        if (![value isKindOfClass: [NSNumber class]] || !strchr("cCsSiIlLqQB", [value objCType][0])) return NO;
        break;
    case NSStringAttributeType:
        if (![value isKindOfClass: [NSString class]]) return NO;
        break;
    default: return NO;
    }
    [found setObject: value forKey: name];
    return YES;
}

#import <objc/runtime.h>
static char kLBHeldBeforeDeletion;

@interface NSManagedObject (LBStored)
- (void) _lbTakeStoredValue: (id) value forKey: (NSString *) key;
- _lbModelledValueForKey: (NSString *) key;
- (void) _lbSetModelledValue: value forKey: (NSString *) key;
@end

@implementation NSManagedObjectContext

- init {
    return [self initWithConcurrencyType:NSConfinementConcurrencyType];
}

- (instancetype)initWithConcurrencyType:(NSManagedObjectContextConcurrencyType)type {
    self = [super init];
    if (!self)
        return nil;
    if (type > NSMainQueueConcurrencyType) {
        [self release];
        [NSException raise:NSInvalidArgumentException format:@"Invalid context concurrency type"];
        return nil;
    }
    _concurrencyType = type;
#if __BLOCKS__
    if (type == NSPrivateQueueConcurrencyType) {
        _contextQueue = dispatch_queue_create("org.darling.CoreData.context", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_contextQueue, &ContextQueueKey, self, NULL);
    } else if (type == NSMainQueueConcurrencyType) {
        _contextQueue = dispatch_get_main_queue();
        dispatch_retain(_contextQueue);
    }
#endif /* __BLOCKS__ */
    [NSMergePolicy class];
    _mergePolicy = [NSErrorMergePolicy retain];
    _pendingInserted = [NSMutableSet new];
    _pendingUpdated = [NSMutableSet new];
    _pendingDeleted = [NSMutableSet new];
    _pendingRefreshed = [NSMutableSet new];
    _lock = [[NSLock alloc] init];
    _storeCoordinator = nil;
    // QUIRK: a new context has an undo manager. Evidence: black-box observation on macOS 10.14.4
    // (tier 2): undoManager is not nil and groups by event; macOS 26.7.3 answers nil. The older
    // behaviour is kept (widest). Test: tests/coredata-context-undo.m, "default undo manager".
    _undoManager = [[NSUndoManager alloc] init];
    _undoTarget = [[DarlingContextUndoTarget alloc] init];
    _registeredObjects = [[NSMutableSet alloc] init];
    _insertedObjects = [[NSMutableSet alloc] init];
    _updatedObjects = [[NSMutableSet alloc] init];
    _deletedObjects = [[NSMutableSet alloc] init];

    _objectIdToObject = NSCreateMapTable(NSObjectMapKeyCallBacks,
                                         NSObjectMapValueCallBacks, 0);
    _requestedProcessPendingChanges = NO;
    return self;
}

- (NSManagedObjectContextConcurrencyType)concurrencyType {
    return _concurrencyType;
}

// LogicBridge: the contexts whose blocks run on this thread right now, innermost last. A context whose
// queue is already held further up this thread's stack (A's block waits for B, whose block waits for A
// again) runs nested blocks inline, as Core Data does; dispatch_get_specific only sees the innermost queue.
static pthread_key_t ExecutingContextsKey;
static void executingContextsInit(void) { pthread_key_create(&ExecutingContextsKey, NULL); }
static CFMutableArrayRef executingContexts(BOOL create) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, executingContextsInit);
    CFMutableArrayRef contexts = pthread_getspecific(ExecutingContextsKey);
    if (!contexts && create) {
        contexts = CFArrayCreateMutable(NULL, 0, NULL); // contexts are not retained: entries live while their block runs
        pthread_setspecific(ExecutingContextsKey, contexts);
    }
    return contexts;
}
static void pushExecutingContext(NSManagedObjectContext *context) { CFArrayAppendValue(executingContexts(YES), context); }
static void popExecutingContext(void) {
    CFMutableArrayRef contexts = executingContexts(NO);
    if (contexts && CFArrayGetCount(contexts)) CFArrayRemoveValueAtIndex(contexts, CFArrayGetCount(contexts) - 1);
}

- (BOOL)_isOnContextQueue {
#if __BLOCKS__
    CFMutableArrayRef contexts = executingContexts(NO);
    if (contexts && CFArrayContainsValue(contexts, CFRangeMake(0, CFArrayGetCount(contexts)), self)) return YES;
    return (_concurrencyType == NSMainQueueConcurrencyType && [NSThread isMainThread]) ||
           dispatch_get_specific(&ContextQueueKey) == self;
#else
    return _concurrencyType == NSMainQueueConcurrencyType && [NSThread isMainThread];
#endif /* __BLOCKS__ */
}

#if __BLOCKS__
- (void)performBlock:(void (^)(void))block {
    if (!_contextQueue)
        [NSException raise:NSInvalidArgumentException format:@"A queue-based context is required"];
    dispatch_async(_contextQueue, ^{
        @autoreleasepool {
            pushExecutingContext(self);
            block();
            [self processPendingChanges];
            popExecutingContext();
        }
    });
}

- (void)performBlockAndWait:(void (^)(void))block {
    if (!_contextQueue)
        [NSException raise:NSInvalidArgumentException format:@"A queue-based context is required"];
    void (^work)(void) = ^{
        @autoreleasepool {
            pushExecutingContext(self);
            @try {
                block();
                [self processPendingChanges];
            } @finally {
                popExecutingContext();
            }
        }
    };
    if ([self _isOnContextQueue])
        work();
    else
        dispatch_sync(_contextQueue, work);
}
#endif /* __BLOCKS__ */

- (void) dealloc {
#if __BLOCKS__
    if (_contextQueue)
        dispatch_release(_contextQueue);
#endif /* __BLOCKS__ */
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_storeCoordinator release];
    [_parentContext release];
    [_name release];
    [_pendingRefreshed release];
    [_undoManager removeAllActionsWithTarget: _undoTarget];
    [_undoManager release];
    [_undoTarget release];
    [_registeredObjects release];
    [_insertedObjects release];
    [_updatedObjects release];
    [_deletedObjects release];
    [_pendingInserted release];
    [_pendingUpdated release];
    [_pendingDeleted release];
    [_mergePolicy release];
    [_lock release];
    [_lbFetchIndexes release];
    NSFreeMapTable(_objectIdToObject);
    [super dealloc];
}

- (NSPersistentStoreCoordinator *) persistentStoreCoordinator {
    return [self _coordinator];
}

- (NSUndoManager *) undoManager {
    return _undoManager;
}

- (BOOL) retainsRegisteredObjects {
    return _retainsRegisteredObjects;
}

- (BOOL) propagatesDeletesAtEndOfEvent {
    return _propagatesDeletesAtEndOfEvent;
}

- (NSTimeInterval) stalenessInterval {
    return _stalenessInterval;
}

- mergePolicy {
    return _mergePolicy;
}

- (BOOL)automaticallyMergesChangesFromParent { return _automaticallyMergesChangesFromParent; }
- (void)setAutomaticallyMergesChangesFromParent:(BOOL)value { _automaticallyMergesChangesFromParent = value; }

- (void)_siblingDidSave:(NSNotification *)notification {
    NSManagedObjectContext *source = [notification object];
    if (source == self || !_automaticallyMergesChangesFromParent) return;
    // A child context follows its parent's saves only; contexts with a coordinator follow the
    // saves of other contexts of that coordinator that reach the store (not those of child contexts).
    if (_parentContext != nil) {
        if (source != _parentContext) return;
    } else if ([source parentContext] != nil || [source persistentStoreCoordinator] != _storeCoordinator) return;
#if __BLOCKS__
    if (_contextQueue) {
        // The object IDs are read here, on the posting thread, as before; the queue gets IDs only.
        NSMutableDictionary *info = [NSMutableDictionary dictionary];

        for (NSString *key in [NSArray arrayWithObjects: NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey, nil]) {
            NSMutableSet *ids = [NSMutableSet set];

            for (NSManagedObject *object in [[notification userInfo] objectForKey: key])
                [ids addObject: [object objectID]];
            [info setObject: ids forKey: key];
        }

        NSNotification *snapshot = [NSNotification notificationWithName: [notification name] object: source userInfo: info];

        [self performBlock: ^{ [self mergeChangesFromContextDidSaveNotification: snapshot]; }];
        return;
    }
#endif /* __BLOCKS__ */
    [self mergeChangesFromContextDidSaveNotification: notification];
}

// Documented: objects updated in the other context are refreshed and newly inserted ones are
// faulted in; deleted ones are deleted. The header makes the caller responsible for the thread
// safety of the receiver, so this runs on the calling thread. The notification is posted before the
// call returns. The sets of the notification hold the managed objects of the saving context; this
// also takes their object IDs, as the automatic merge passes them on (macOS refuses them).
// Observed on macOS 10.14.4 and 26.7.3 (probe mrg1.m of batch11b): an object the saving context
// deleted becomes a pending delete of the receiver (in deletedObjects, still registered, removed
// by the next save) also when the receiver has changed it; an object the receiver deleted stays
// deleted and takes the values of an update; the receiver's own changes to an updated object stay
// on top of the refreshed values; a notification without user info changes nothing.
// LogicBridge: +mergeChangesFromRemoteContextSave:intoContexts: (macOS 10.11). The changes are object IDs or
// their URIs under the keys of a save notification (inserted/updated/deleted, or their *_objectIDs forms);
// each context merges them as it merges a save notification, on its own queue.
+ (void) mergeChangesFromRemoteContextSave: (NSDictionary *) changes intoContexts: (NSArray *) contexts {
    for (NSManagedObjectContext *context in contexts) {
        NSPersistentStoreCoordinator *coordinator = [context persistentStoreCoordinator];
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        NSArray *pairs = [NSArray arrayWithObjects: NSInsertedObjectsKey, NSInsertedObjectIDsKey, NSUpdatedObjectsKey, NSUpdatedObjectIDsKey,
                                                    NSDeletedObjectsKey, NSDeletedObjectIDsKey, nil];
        for (NSUInteger index = 0; index < [pairs count]; index += 2) {
            NSMutableArray *ids = [NSMutableArray array];
            for (NSString *key in [NSArray arrayWithObjects: [pairs objectAtIndex: index], [pairs objectAtIndex: index + 1], nil]) {
                for (id item in [changes objectForKey: key]) {
                    NSManagedObjectID *objectID = nil;
                    if ([item isKindOfClass: [NSManagedObjectID class]]) objectID = item;
                    else if ([item isKindOfClass: [NSURL class]]) objectID = [coordinator managedObjectIDForURIRepresentation: item];
                    else if ([item isKindOfClass: [NSManagedObject class]]) objectID = [item objectID];
                    if (objectID) [ids addObject: objectID];
                }
            }
            [info setObject: ids forKey: [pairs objectAtIndex: index]];
        }
        NSNotification *notification = [NSNotification notificationWithName: NSManagedObjectContextDidSaveNotification object: nil userInfo: info];
#if __BLOCKS__
        if ([context concurrencyType] == NSConfinementConcurrencyType)
            [context mergeChangesFromContextDidSaveNotification: notification];
        else
            [context performBlockAndWait: ^{ [context mergeChangesFromContextDidSaveNotification: notification]; }];
#else
        [context mergeChangesFromContextDidSaveNotification: notification];
#endif
    }
}

- (void) mergeChangesFromContextDidSaveNotification: (NSNotification *) notification {
    NSMutableDictionary *identifiers = [NSMutableDictionary dictionary];
    for (NSString *key in [NSArray arrayWithObjects: NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey, nil]) {
        NSMutableArray *ids = [NSMutableArray array];
        for (id object in [[notification userInfo] objectForKey:key]) [ids addObject:[object isKindOfClass:[NSManagedObjectID class]] ? object : [object objectID]];
        [identifiers setObject:ids forKey:key];
    }
    _mergingChanges = YES;
    @try {
        NSArray *updatedIDs = [identifiers objectForKey:NSUpdatedObjectsKey], *insertedIDs = [identifiers objectForKey:NSInsertedObjectsKey];
        // (a child context takes its values from its parent)
        inGroups(updatedIDs, _parentContext ? nil : [[updatedIDs lastObject] persistentStore], ^(NSManagedObjectID *objectID) {
            NSManagedObject *object = [self objectRegisteredForID:objectID];
            if (object) {
                [object _mergeCommittedValues];
                [_pendingRefreshed addObject:object];
            }
        });
        inGroups(insertedIDs, _parentContext ? nil : [[insertedIDs lastObject] persistentStore], ^(NSManagedObjectID *objectID) {
            [_pendingInserted addObject:[self objectWithID:objectID]];
        });
        for (NSManagedObjectID *objectID in [identifiers objectForKey:NSDeletedObjectsKey]) {
            NSManagedObject *object = [self objectRegisteredForID:objectID];
            if (object && ![_deletedObjects containsObject:object])
                [self _markDeleted:object];
        }
    } @finally { _mergingChanges = NO; }
    [self processPendingChanges];
}

// The coordinator the context works on: its own, or the one of the root of its parent chain.
- (NSPersistentStoreCoordinator *) _coordinator {
    return _parentContext != nil ? [_parentContext _coordinator] : _storeCoordinator;
}

struct ContextCall {
    void (*function)(void *context);
    void *context;
};

#if __BLOCKS__
// A call on the context's queue, in an autorelease pool of its own.
static void callInPool(void *argument) {
    struct ContextCall *call = argument;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    call->function(call->context);
    [pool drain];
}
#endif /* __BLOCKS__ */

// Runs the function on the context's own queue and waits for it.
- (void) _performSync: (void (*)(void *context)) function context: (void *) context {
#if __BLOCKS__
    if (_contextQueue != NULL && ![self _isOnContextQueue]) {
        struct ContextCall call = { function, context };
        dispatch_sync_f(_contextQueue, &call, callInPool);
        return;
    }
#endif /* __BLOCKS__ */
    function(context);
}

- (NSManagedObjectContext *) parentContext {
    return _parentContext;
}

- (void) setParentContext: (NSManagedObjectContext *) parent {
    if (parent == nil)
        [NSException raise: NSInvalidArgumentException
                    format: @"Parent NSManagedObjectContext must not be nil."];
    if (_storeCoordinator != nil || _parentContext != nil)
        [NSException raise: NSInternalInconsistencyException
                    format: @"Context already has a coordinator;  cannot replace."];
    _parentContext = [parent retain];
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(_siblingDidSave:)
                                                 name: NSManagedObjectContextDidSaveNotification
                                               object: nil];
}

- (NSString *) name {
    return _name;
}

- (void) setName: (NSString *) value {
    value = [value copy];
    [_name release];
    _name = value;
}

// The values (committed ones with the pending changes laid over them) a child context starts
// from for an object of this context; nil if this context does not know the object.
struct SnapshotRequest {
    NSManagedObjectContext *context;
    NSManagedObjectID *objectID;
    NSDictionary *result; // retained
};

static void takeSnapshot(void *argument) {
    struct SnapshotRequest *request = argument;
    NSManagedObjectContext *context = request->context;
    NSManagedObjectID *objectID = request->objectID;
    {
        NSManagedObject *object = [context objectRegisteredForID: objectID];

        if (object == nil && ![objectID isTemporaryID])
            object = [context objectWithID: objectID];
        if (object != nil) {
            NSMutableDictionary *values = [NSMutableDictionary dictionaryWithDictionary: [object _committedValues]];
            NSDictionary *changed = [object changedValues];

            for (NSString *key in changed) {
                id value = [changed objectForKey: key];

                if (value == [NSNull null])
                    [values removeObjectForKey: key];
                else
                    [values setObject: value forKey: key];
            }
            request->result = [values retain];
        }
    }
}

- (NSDictionary *) _snapshotForObjectID: (NSManagedObjectID *) objectID {
    struct SnapshotRequest request = { self, objectID, nil };

    [self _performSync: takeSnapshot context: &request];
    return [request.result autorelease];
}

- (void) persistentStoresDidChange: (NSNotification *) note {
    NSArray *stores =
            [[note userInfo] objectForKey: NSRemovedPersistentStoresKey];

    [self _lbDropFetchIndexes];
    for (NSPersistentStore *store in stores) {
        NSArray *allObjects = NSAllMapTableValues(_objectIdToObject);

        for (NSManagedObject *check in allObjects) {
            NSManagedObjectID *objectID = [check objectID];

            if ([objectID persistentStore] == store) {

                NSEntityDescription *entity = [check entity];
                NSArray *properties = [[entity propertiesByName] allKeys];

                for (NSString *key in properties)
                    [check removeObserver: self forKeyPath: key];

                [_registeredObjects removeObject: check];
                [_insertedObjects removeObject: check];
                [_updatedObjects removeObject: check];
                [_deletedObjects removeObject: check];
                NSMapRemove(_objectIdToObject, objectID);
            }
        }
    }
}

- (void) setPersistentStoreCoordinator: (NSPersistentStoreCoordinator *) value {
    [self _lbDropFetchIndexes];
    if (_parentContext != nil)
        [NSException raise: NSInternalInconsistencyException
                    format: @"Context already has a coordinator;  cannot replace."];
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait:^{ [self setPersistentStoreCoordinator:value]; }];
        return;
    }
#endif /* __BLOCKS__ */
    if (_storeCoordinator != nil) {
        [[NSNotificationCenter defaultCenter]
                removeObserver: self
                          name: NSPersistentStoreCoordinatorStoresDidChangeNotification
                        object: _storeCoordinator];
    }

    value = [value retain];
    [_storeCoordinator release];
    _storeCoordinator = value;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSManagedObjectContextDidSaveNotification object:nil];
    if (value) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_siblingDidSave:) name:NSManagedObjectContextDidSaveNotification object:nil];

    if (_storeCoordinator != nil) {
        [[NSNotificationCenter defaultCenter]
                addObserver: self
                   selector: @selector(persistentStoresDidChange:)
                       name: NSPersistentStoreCoordinatorStoresDidChangeNotification
                     object: _storeCoordinator];
    }
}

- (void) setUndoManager: (NSUndoManager *) value {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait:^{ [self setUndoManager:value]; }];
        return;
    }
#endif /* __BLOCKS__ */
    if (value == _undoManager)
        return;
    value = [value retain];
    [_undoManager removeAllActionsWithTarget: _undoTarget];
    [_undoManager release];
    _undoManager = value;
}

- (void) setRetainsRegisteredObjects: (BOOL) value {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait:^{ [self setRetainsRegisteredObjects:value]; }];
        return;
    }
#endif /* __BLOCKS__ */
    _retainsRegisteredObjects = value;
    // (this context keeps its registered objects in either case, which is what YES asks for)
}

- (void) setPropagatesDeletesAtEndOfEvent: (BOOL) value {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait:^{ [self setPropagatesDeletesAtEndOfEvent:value]; }];
        return;
    }
#endif /* __BLOCKS__ */
    _propagatesDeletesAtEndOfEvent = value;
}

- (void) setStalenessInterval: (NSTimeInterval) value {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait:^{ [self setStalenessInterval:value]; }];
        return;
    }
#endif /* __BLOCKS__ */
    _stalenessInterval = value;
}

- (void) setMergePolicy: value {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait:^{ [self setMergePolicy:value]; }];
        return;
    }
#endif /* __BLOCKS__ */
    value = [value retain];
    [_mergePolicy release];
    _mergePolicy = value;
}

- (NSSet *) registeredObjects {
    return _registeredObjects;
}

- (NSSet *) insertedObjects {
    return _insertedObjects;
}

- (NSSet *) updatedObjects {
    return _updatedObjects;
}

- (NSSet *) deletedObjects {
    return _deletedObjects;
}

- (void) _setHasChanges: (BOOL) value {
    _hasChanges = value;
}

- (BOOL) hasChanges {
    return _hasChanges;
}

- (void) lock {
    [_lock lock];
}

- (void) unlock {
    [_lock unlock];
}

- (BOOL) tryLock {
    return [_lock tryLock];
}

// Documented: sends undo to the context's undo manager. The context records there the changes of
// attribute values (see observeValueForKeyPath:ofObject:change:context:), insertions and deletions
// of objects; an undo sets the previous value again, drops an insertion or restores a deleted
// object, and records the inverse, which redo applies. Observed on macOS 10.14.4 and 26.7.3 (probe
// und1.m of batch11b): a save does not end the history, a rollback does; undoing every change of
// an object leaves it not updated (and the context without changes); the history is the manager's
// to keep, so a manager shared with other targets keeps their actions.
- (void) undo {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait: ^{ [self undo]; }];
        return;
    }
#endif /* __BLOCKS__ */
    [_undoManager undo];
}

- (void) redo {
#if __BLOCKS__
    if (_contextQueue && ![self _isOnContextQueue]) {
        [self performBlockAndWait: ^{ [self redo]; }];
        return;
    }
#endif /* __BLOCKS__ */
    [_undoManager redo];
}

// The documentation says every managed object of the context is forgotten and the context
// returns to its base state. Observed on macOS 10.14.4 and 26.7.3 (black-box, tier 2): the pending
// changes and the undo stack are dropped, and reset posts one
// NSManagedObjectContextObjectsDidChangeNotification at once (also for a context with no objects)
// whose user info holds NSInvalidatedAllObjectsKey: an array of the object ids the context had
// registered. Not touched: the objects themselves, which the documentation tells the caller to
// discard. Test: coredata-context-reset.
- (void) reset {
    [self _lbDropFetchIndexes];
    NSMutableArray *invalidated = [NSMutableArray array];
    for (NSManagedObject *object in [_registeredObjects allObjects]) {
        [invalidated addObject: [object objectID]];
        for (NSString *key in [[[object entity] propertiesByName] allKeys])
            [object removeObserver: self forKeyPath: key];
    }
    [_registeredObjects removeAllObjects];
    NSResetMapTable(_objectIdToObject);
    [_insertedObjects removeAllObjects];
    [_updatedObjects removeAllObjects];
    [_deletedObjects removeAllObjects];
    [_pendingInserted removeAllObjects];
    [_pendingUpdated removeAllObjects];
    [_pendingDeleted removeAllObjects];
    [_pendingRefreshed removeAllObjects];
    _hasChanges = NO;
    [_undoManager removeAllActions];

    [[NSNotificationCenter defaultCenter]
            postNotificationName: NSManagedObjectContextObjectsDidChangeNotification
                          object: self
                        userInfo: [NSDictionary dictionaryWithObject: invalidated
                                                              forKey: NSInvalidatedAllObjectsKey]];
}

- (void)rollback {
    [self _lbDropFetchIndexes];
    for (NSManagedObject *object in _registeredObjects) [object _discardPendingValues];
    for (NSManagedObject *object in _insertedObjects) {
        for (NSString *key in [[[object entity] propertiesByName] allKeys]) [object removeObserver:self forKeyPath:key];
        [_registeredObjects removeObject:object];
        NSMapRemove(_objectIdToObject, [object objectID]);
    }
    [_insertedObjects removeAllObjects]; [_updatedObjects removeAllObjects]; [_deletedObjects removeAllObjects];
    [_pendingInserted removeAllObjects]; [_pendingUpdated removeAllObjects]; [_pendingDeleted removeAllObjects];
    _hasChanges = NO;
    [_undoManager removeAllActionsWithTarget: _undoTarget];
}

- (NSAtomicStoreCacheNode *) _cacheNodeForObjectID:
        (NSManagedObjectID *) objectID
{
    NSAtomicStore *store = (NSAtomicStore *) [[self _coordinator]
            _persistentStoreForObjectID: objectID];

    return [store cacheNodeForObjectID: objectID];
}

- (NSManagedObject *) objectRegisteredForID: (NSManagedObjectID *) objectID {
    return NSMapGet(_objectIdToObject, objectID);
}

- (void) _registerObject: (NSManagedObject *) object {
    [self _lbNoteObject: object];
    [_registeredObjects addObject: object];
    NSMapInsert(_objectIdToObject, [object objectID], object);

    NSEntityDescription *entity = [object entity];
    NSDictionary *propsByName = [entity propertiesByName];
    NSArray *properties = [propsByName allKeys];

    for (NSString *key in properties) {
        [object addObserver: self
                 forKeyPath: key
                    options: NSKeyValueObservingOptionNew |
                             NSKeyValueObservingOptionOld
                    context: nil];
    }
}

- (NSManagedObject *) objectWithID: (NSManagedObjectID *) objectID {
    NSManagedObject *result = NSMapGet(_objectIdToObject, objectID);

    if (result == nil) {
        result = [[[NSManagedObject alloc] initWithObjectID: objectID
                                       managedObjectContext: self] autorelease];
        NSMapInsert(_objectIdToObject, objectID, result);
        [self _registerObject: result];
    }

    return result;
}

// Predicates may compare against object IDs (a relationship or SELF with an NSManagedObjectID, or
// a collection of them); evaluation works on objects, so those constants become the objects.
- (id) _valueByResolvingObjectIDs: (id) value {
    if ([value isKindOfClass: [NSManagedObjectID class]])
        return [self objectWithID: value];
    if ([value isKindOfClass: [NSArray class]] || [value isKindOfClass: [NSSet class]]) {
        NSMutableArray *resolved = [NSMutableArray array];
        BOOL changed = NO;

        for (id item in value) {
            id replacement = [self _valueByResolvingObjectIDs: item];
            changed = changed || replacement != item;
            [resolved addObject: replacement];
        }
        if (!changed)
            return value;
        return [value isKindOfClass: [NSSet class]] ? (id) [NSSet setWithArray: resolved] : (id) resolved;
    }
    return value;
}

- (NSPredicate *) _predicateByResolvingObjectIDs: (NSPredicate *) predicate {
    if ([predicate isKindOfClass: [NSCompoundPredicate class]]) {
        NSCompoundPredicate *compound = (NSCompoundPredicate *) predicate;
        NSMutableArray *subpredicates = [NSMutableArray array];

        for (NSPredicate *sub in [compound subpredicates])
            [subpredicates addObject: [self _predicateByResolvingObjectIDs: sub]];
        return [[[NSCompoundPredicate alloc] initWithType: [compound compoundPredicateType]
                                            subpredicates: subpredicates] autorelease];
    }
    if ([predicate isKindOfClass: [NSComparisonPredicate class]]) {
        NSComparisonPredicate *comparison = (NSComparisonPredicate *) predicate;
        NSExpression *sides[2] = { [comparison leftExpression], [comparison rightExpression] };
        BOOL changed = NO;

        for (int i = 0; i < 2; i++) {
            if ([sides[i] expressionType] == NSConstantValueExpressionType) {
                id value = [sides[i] constantValue];
                id resolved = [self _valueByResolvingObjectIDs: value];

                if (resolved != value) {
                    sides[i] = [NSExpression expressionForConstantValue: resolved];
                    changed = YES;
                }
            }
        }
        if (changed) {
            return [[[NSComparisonPredicate alloc]
                    initWithLeftExpression: sides[0]
                           rightExpression: sides[1]
                                  modifier: [comparison comparisonPredicateModifier]
                                      type: [comparison predicateOperatorType]
                                   options: [comparison options]] autorelease];
        }
    }
    return predicate;
}

// LogicBridge: the results of a fetch in the form the request asks for (objects, object IDs, a count or
// dictionaries of property values).
- (NSArray *) _lbResults: (NSArray *) objects forRequest: (NSFetchRequest *) request error: (NSError **) error {
    switch ([request resultType]) {
    case NSManagedObjectResultType:
        return objects;
    case NSManagedObjectIDResultType:
        return [objects valueForKey: @"objectID"];
    case 4: // NSCountResultType
        return [NSArray arrayWithObject: [NSNumber numberWithUnsignedInteger: [objects count]]];
    case NSDictionaryResultType: {
        NSEntityDescription *entity = [[objects lastObject] entity];
        NSArray *properties = [request propertiesToFetch];
        NSMutableArray *names = [NSMutableArray array];
        for (id property in properties) {
            if ([property isKindOfClass: [NSString class]]) [names addObject: property];
            else if ([property isKindOfClass: [NSPropertyDescription class]] && ![property isKindOfClass: NSClassFromString(@"NSExpressionDescription")]) [names addObject: [property name]];
            else {
                if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSPersistentStoreOperationError userInfo: nil];
                return nil;
            }
        }
        if (![properties count] && entity) names = [[[[entity attributesByName] allKeys] mutableCopy] autorelease];
        NSMutableArray *result = [NSMutableArray array];
        for (NSManagedObject *object in objects) {
            NSMutableDictionary *values = [NSMutableDictionary dictionary];
            for (NSString *name in names) {
                id value = [object valueForKeyPath: name];
                if ([value isKindOfClass: [NSManagedObject class]]) value = [value objectID];
                if (value) [values setObject: value forKey: name];
            }
            if (![request returnsDistinctResults] || ![result containsObject: values]) [result addObject: values];
        }
        return result;
    }
    default:
        if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSPersistentStoreOperationError userInfo: nil];
        return nil;
    }
}

// LogicBridge: a fetch from stores in macOS Core Data's own SQLite format runs as SQL in the store
// (NSSQLitePersistentStore+Apple.m); this context's unsaved changes are applied on top of it.
- (NSArray *) _lbAppleFetch: (NSFetchRequest *) request entity: (NSEntityDescription *) entity stores: (NSArray *) stores error: (NSError **) error {
    CFAbsoluteTime lbStart = CFAbsoluteTimeGetCurrent();
    BOOL pending = [request includesPendingChanges];
    NSMutableSet *changed = [NSMutableSet set];
    if (pending) {
        for (NSManagedObject *object in _insertedObjects) if ([[object entity] _isKindOfEntity: entity]) [changed addObject: object];
        for (NSManagedObject *object in _updatedObjects) if ([[object entity] _isKindOfEntity: entity]) [changed addObject: object];
    }
    NSUInteger offset = [request fetchOffset], limit = [request fetchLimit];
    BOOL pushLimit = ![changed count] && [stores count] == 1;
    BOOL predicateDone = YES, sortDone = YES;
    NSMutableArray *objects = [NSMutableArray array];
    for (NSSQLitePersistentStore *store in stores) {
        BOOL storePredicateDone = NO, storeSortDone = NO;
        NSArray *ids = [store _appleObjectIDsForEntity: entity predicate: [request predicate] sortDescriptors: [request sortDescriptors]
                                                offset: pushLimit ? offset : 0 limit: pushLimit ? limit : 0
                                         predicateDone: &storePredicateDone sortDone: &storeSortDone];
        if (!ids) {
            if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSPersistentStoreOperationError userInfo: nil];
            return nil;
        }
        predicateDone = predicateDone && storePredicateDone;
        sortDone = sortDone && storeSortDone;
        inGroups(ids, store, ^(NSManagedObjectID *objectID) {
            NSManagedObject *object = [self objectWithID: objectID];
            if ([_deletedObjects containsObject: object] || [changed containsObject: object]) return;
            [objects addObject: object];
        });
    }
    BOOL pushed = pushLimit && sortDone;
    NSPredicate *predicate = [request predicate] ? [self _predicateByResolvingObjectIDs: [request predicate]] : nil;
    if (predicate && !predicateDone) {
        NSMutableArray *matching = [NSMutableArray array];
        for (NSManagedObject *object in objects) {
            BOOL matches = NO;
            @try { matches = _DarlingPredicateMatches(predicate, object, YES) == DarlingPredicateTrue; }
            @catch (NSException *exception) { matches = NO; }
            if (matches) [matching addObject: object];
        }
        objects = matching;
    }
    for (NSManagedObject *object in changed) {
        if ([_deletedObjects containsObject: object]) continue;
        NSPersistentStore *store = [[object objectID] persistentStore];
        if (store && ![stores containsObject: store]) continue;
        if (!predicate || _DarlingPredicateMatches(predicate, object, YES) == DarlingPredicateTrue) [objects addObject: object];
    }
    if (!pushed) {
        if ([[request sortDescriptors] count] && (!sortDone || [changed count] || [stores count] > 1)) [objects sortUsingDescriptors: [request sortDescriptors]];
        if (offset > 0) [objects removeObjectsInRange: NSMakeRange(0, MIN(offset, [objects count]))];
        if (limit > 0 && [objects count] > limit) [objects removeObjectsInRange: NSMakeRange(limit, [objects count] - limit)];
    }
    if (getenv("LB_TRACE_COREDATA")) fprintf(stderr, "LB_COREDATA apple fetch %s: %lu objects (sql predicate %d, sql order %d) %.1f ms %s\n", [[entity name] UTF8String], (unsigned long)[objects count], predicateDone, sortDone,
                                             (CFAbsoluteTimeGetCurrent() - lbStart) * 1000.0, [NSThread isMainThread] ? "main" : "other thread");
    return [self _lbResults: objects forRequest: request error: error];
}

- (void) _lbNoteObject: (NSManagedObject *) object {
    LBFetchIndex *full = nil;
    for (LBFetchIndex *index in _lbFetchIndexes) {
        if ([index->noted lastObject] != object) [index->noted addObject: object];
        if ([index->noted count] > 8192) full = index; // (nobody asked for a long time: made anew when somebody does)
    }
    if (full) [_lbFetchIndexes removeObjectIdenticalTo: full];
}

- (BOOL) _lbEndsWithSave {
    return _lbEndsWithSave;
}

- (void) _lbDropFetchIndexes {
    [_lbFetchIndexes release];
    _lbFetchIndexes = nil;
}

- (void) _lbFileObject: (NSManagedObject *) object inIndex: (LBFetchIndex *) index {
    if (![[object entity] _isKindOfEntity: index->entity]) return;
    NSMutableArray *values = [NSMutableArray array];
    for (NSString *name in index->keys) {
        id value = [object _lbPrimitiveValueForKey: name];
        if (!value) return;
        [values addObject: value];
    }
    NSString *key = LBIndexKey(values);
    if (!key) return;
    CFMutableSetRef set = (CFMutableSetRef) CFDictionaryGetValue(index->filed, key);
    if (!set) {
        CFSetCallBacks byPointer = {0, kCFTypeSetCallBacks.retain, kCFTypeSetCallBacks.release, NULL, NULL, NULL};
        set = CFSetCreateMutable(NULL, 0, &byPointer);
        CFDictionarySetValue(index->filed, key, set);
        CFRelease(set);
    }
    CFSetAddValue(set, object);
}

// The objects a fetch with this predicate has to look at, or nil when no index applies (the caller then looks at all of them, and
// gives them to -_lbIndexObjects:... if *wanted comes back set).
- (NSMutableArray *) _lbIndexedObjectsOfEntity: (NSEntityDescription *) entity predicate: (NSPredicate *) predicate stores: (NSArray *) stores wanted: (LBFetchIndex **) wanted {
    *wanted = nil;
    if (_parentContext != nil || predicate == nil) return nil;
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    if (!LBEqualities(predicate, entity, found) || [found count] == 0) return nil;
    Class class = NSClassFromString([entity managedObjectClassName]) ?: [NSManagedObject class];
    if ([class instanceMethodForSelector: @selector(valueForKey:)] != [NSManagedObject instanceMethodForSelector: @selector(valueForKey:)]) return nil;
    for (id store in stores) if ([store isKindOfClass: [NSSQLitePersistentStore class]]) return nil;
    NSArray *keys = [[found allKeys] sortedArrayUsingSelector: @selector(compare:)];
    unsigned long additions = __atomic_load_n(&_LBAtomicStoreAdditions, __ATOMIC_SEQ_CST);
    LBFetchIndex *index = nil;
    for (LBFetchIndex *each in _lbFetchIndexes)
        if (each->entity == entity && [each->keys isEqual: keys] && [each->stores isEqual: stores]) { index = each; break; }
    if (index && index->additions != additions) { [_lbFetchIndexes removeObject: index]; index = nil; }
    if (!index) {
        if ([_lbFetchIndexes count] >= 8) return nil;
        index = [[[LBFetchIndex alloc] init] autorelease];
        index->entity = [entity retain]; index->keys = [keys retain]; index->stores = [stores copy]; index->additions = additions;
        index->filed = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        index->noted = [[NSMutableArray alloc] init];
        *wanted = index;
        return nil;
    }
    if ([index->noted count]) {
        NSArray *noted = [[index->noted copy] autorelease];
        [index->noted removeAllObjects];
        for (NSManagedObject *object in noted) [self _lbFileObject: object inIndex: index];
        [index->noted removeAllObjects]; // (reading a value may have loaded it, which is no change)
    }
    NSMutableArray *values = [NSMutableArray array];
    for (NSString *name in keys) [values addObject: [found objectForKey: name]];
    CFSetRef set = (CFSetRef) CFDictionaryGetValue(index->filed, LBIndexKey(values));
    NSMutableArray *result = [NSMutableArray array];
    for (NSManagedObject *object in (NSSet *) set) {
        NSPersistentStore *store = [[object objectID] persistentStore];
        if (NSMapGet(_objectIdToObject, [object objectID]) == object && ![_deletedObjects containsObject: object] &&
            ([stores count] == 0 || store == nil || [stores containsObject: store]))
            [result addObject: object];
    }
    return result;
}

- (void) _lbKeepIndex: (LBFetchIndex *) index ofObjects: (NSArray *) objects {
    for (NSManagedObject *object in objects) [self _lbFileObject: object inIndex: index];
    // (looking at the objects of the stores registers them, and nodes added meanwhile by others are not among them)
    if (!_lbFetchIndexes) _lbFetchIndexes = [[NSMutableArray alloc] init];
    [_lbFetchIndexes addObject: index];
}

- (NSArray *) executeFetchRequest: (NSFetchRequest *) fetchRequest
                            error: (NSError **) error
{
    NSEntityDescription *requestedEntity = [fetchRequest _entityIfKnown];
    if (!requestedEntity) requestedEntity = [[[[self _coordinator] managedObjectModel] entitiesByName] objectForKey:[fetchRequest entityName]];
    {
        NSArray *stores = [fetchRequest affectedStores] ?: [[self _coordinator] persistentStores];
        BOOL apple = _parentContext == nil && [stores count] > 0 && requestedEntity != nil;
        for (id store in stores)
            if (![store isKindOfClass: [NSSQLitePersistentStore class]] || ![store _isAppleFormat]) apple = NO;
        if (apple) {
            if (getenv("LB_TRACE_COREDATA"))
                fprintf(stderr, "LB_COREDATA fetch apple entity=%s pred=%s result=%lu sort=%s limit=%lu\n", [[requestedEntity name] UTF8String],
                        [[[fetchRequest predicate] predicateFormat] UTF8String] ?: "-", (unsigned long)[fetchRequest resultType],
                        [[[[fetchRequest sortDescriptors] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "] UTF8String] ?: "-",
                        (unsigned long)[fetchRequest fetchLimit]);
            return [self _lbAppleFetch: fetchRequest entity: requestedEntity stores: stores error: error];
        }
    }
    BOOL supported = requestedEntity && [[[[self _coordinator] managedObjectModel] entities] containsObject:requestedEntity] &&
        ([fetchRequest resultType] == NSManagedObjectResultType ||
         [fetchRequest resultType] == NSDictionaryResultType) &&
        [fetchRequest includesPendingChanges] && ![fetchRequest returnsDistinctResults];
    // Managed objects preserve identity when Core Data is asked to fetch a
    // subset of properties. The atomic store already has full cache nodes.
    for (id property in [fetchRequest propertiesToFetch]) {
        NSString *name = [property isKindOfClass:[NSString class]] ? property :
            ([property isKindOfClass:[NSPropertyDescription class]] ? [property name] : nil);
        if (!name) { supported = NO; break; }
        NSRelationshipDescription *toOne = [[requestedEntity relationshipsByName] objectForKey:name];
        if (![[requestedEntity attributesByName] objectForKey:name] && (!toOne || [toOne isToMany])) {
            supported = NO;
            break;
        }
    }
    for (id path in [fetchRequest relationshipKeyPathsForPrefetching]) {
        if (![path isKindOfClass:[NSString class]] || ![path length]) { supported = NO; break; }
        NSEntityDescription *target = requestedEntity;
        for (NSString *part in [path componentsSeparatedByString:@"."]) {
            target = [[[target relationshipsByName] objectForKey:part] destinationEntity];
            if (!target) { supported = NO; break; }
        }
    }
    for (NSSortDescriptor *descriptor in [fetchRequest sortDescriptors]) {
        NSAttributeDescription *attribute = [[requestedEntity attributesByName] objectForKey:[descriptor key]];
        NSAttributeType type = [attribute attributeType];
        BOOL comparable = type == NSStringAttributeType || type == NSDateAttributeType ||
            type == NSInteger16AttributeType || type == NSInteger32AttributeType || type == NSInteger64AttributeType ||
            type == NSFloatAttributeType || type == NSDoubleAttributeType || type == NSBooleanAttributeType;
        supported = supported && attribute && comparable && [descriptor selector] == @selector(compare:);
    }
    if (!supported && getenv("LB_TRACE_COREDATA")) {
        fprintf(stderr, "LB_COREDATA rejected request pending=%d fields=%s prefetch=%s\n",
            [fetchRequest includesPendingChanges], [[[fetchRequest propertiesToFetch] description] UTF8String] ?: "-",
            [[[fetchRequest relationshipKeyPathsForPrefetching] description] UTF8String] ?: "-");
    }
    // LogicBridge diagnostic (LB_TRACE_COREDATA): every fetch, and the ones refused as unsupported.
    if (getenv("LB_TRACE_COREDATA"))
        fprintf(stderr, "LB_COREDATA fetch %s entity=%s pred=%s result=%lu props=%lu distinct=%d sort=%s limit=%lu prefetch=%lu\n", supported ? "ok" : "UNSUPPORTED",
                [[requestedEntity name] ?: [fetchRequest entityName] UTF8String], [[[fetchRequest predicate] predicateFormat] UTF8String] ?: "-",
                (unsigned long)[fetchRequest resultType], (unsigned long)[[fetchRequest propertiesToFetch] count], [fetchRequest returnsDistinctResults],
                [[[[fetchRequest sortDescriptors] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "] UTF8String] ?: "-",
                (unsigned long)[fetchRequest fetchLimit], (unsigned long)[[fetchRequest relationshipKeyPathsForPrefetching] count]);
    if (!supported) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSPersistentStoreOperationError userInfo:nil];
        return nil;
    }
    NSArray *affectedStores = [fetchRequest affectedStores];

    if (affectedStores == nil)
        affectedStores = [[self _coordinator] persistentStores];

    LBFetchIndex *wantedIndex = nil;
    NSMutableArray *narrowed = [self _lbIndexedObjectsOfEntity: requestedEntity predicate: [fetchRequest predicate] stores: affectedStores wanted: &wantedIndex];
    NSMutableSet *resultSet = [NSMutableSet set];

    if (narrowed == nil) {
    for (NSManagedObject *check in _registeredObjects) {
        NSEntityDescription *entity = [check entity];

        if ([entity _isKindOfEntity: requestedEntity]) {
            if (![_deletedObjects containsObject: check]) {
                if ([affectedStores count] == 0 ||
                    [[check objectID] persistentStore] == nil ||
                    [affectedStores containsObject: [[check objectID]
                                                            persistentStore]]) {
                    [resultSet addObject: check];
                }
            }
        }
    }

    for (NSManagedObject *check in _insertedObjects) {
        NSEntityDescription *entity = [check entity];

        if ([entity _isKindOfEntity: requestedEntity]) {
            if (![_deletedObjects containsObject: check]) {
                if ([affectedStores count] == 0 ||
                    [[check objectID] persistentStore] == nil ||
                    [affectedStores containsObject: [[check objectID]
                                                            persistentStore]]) {
                    [resultSet addObject: check];
                }
            }
        }
    }

    if (_parentContext != nil) {
        // The parent's objects (with its unsaved changes) are what this context sees besides
        // its own changes.
        NSFetchRequest *parentFetch = [[[NSFetchRequest alloc] init] autorelease];
        struct ParentFetch fetch = { _parentContext, parentFetch, nil, nil };

        [parentFetch setEntity: requestedEntity];
        [parentFetch setAffectedStores: [fetchRequest affectedStores]];
        [_parentContext _performSync: fetchInParent context: &fetch];
        NSArray *parentIDs = [fetch.ids autorelease];
        NSError *parentError = [fetch.error autorelease];
        if (parentIDs == nil) {
            if (error) *error = parentError;
            return nil;
        }
        for (NSManagedObjectID *checkID in parentIDs) {
            NSManagedObject *check = [self objectWithID: checkID];

            if (![_deletedObjects containsObject: check])
                [resultSet addObject: check];
        }
    }

    for (NSAtomicStore *store in (_parentContext != nil ? [NSArray array] : affectedStores)) {
        NSSet *nodes = [store cacheNodes];

        for (NSAtomicStoreCacheNode *node in nodes) {
            NSManagedObjectID *checkID = [node objectID];
            NSEntityDescription *entity = [checkID entity];

            if ([entity _isKindOfEntity: requestedEntity]) {
                NSManagedObject *check = [self objectWithID: checkID];

                if (![_deletedObjects containsObject: check]) {
                    [resultSet addObject: check];
                }
            }
        }
    }

    }

    NSMutableArray *result = narrowed ?:
            [NSMutableArray arrayWithArray: [resultSet allObjects]];
    if (wantedIndex != nil) [self _lbKeepIndex: wantedIndex ofObjects: result];

    NSPredicate *p = [fetchRequest predicate];

    if (p != nil) {
        BOOL sqlNulls = [affectedStores count] > 0;

        for (NSPersistentStore *store in affectedStores) {
            if (![store isKindOfClass: [NSSQLitePersistentStore class]])
                sqlNulls = NO;
        }
        p = [self _predicateByResolvingObjectIDs: p];

        NSMutableArray *matching = [NSMutableArray array];

        for (NSManagedObject *object in result) {
            if (_DarlingPredicateMatches(p, object, sqlNulls) == DarlingPredicateTrue)
                [matching addObject: object];
        }
        result = matching;
    }

    [result sortUsingDescriptors: [fetchRequest sortDescriptors]];

    NSUInteger fetchOffset = [fetchRequest fetchOffset];
    if (fetchOffset > 0)
        [result removeObjectsInRange: NSMakeRange(0, MIN(fetchOffset, [result count]))];

    NSUInteger fetchLimit = [fetchRequest fetchLimit];
    if (fetchLimit > 0 && [result count] > fetchLimit) {
        [result removeObjectsInRange: NSMakeRange(fetchLimit, [result count] - fetchLimit)];
    }

    for (NSString *path in [fetchRequest relationshipKeyPathsForPrefetching]) {
        for (NSManagedObject *object in result) {
            (void)[object valueForKeyPath:path];
        }
    }
    return [self _lbResults: result forRequest: fetchRequest error: error];
}

- (NSUInteger) countForFetchRequest: (NSFetchRequest *) request
                              error: (NSError **) error
{
    // LogicBridge: counted as SQL in a store of macOS's own format when nothing unsaved could change the count.
    {
        NSEntityDescription *entity = [request _entityIfKnown] ?: [[[[self _coordinator] managedObjectModel] entitiesByName] objectForKey:[request entityName]];
        NSArray *stores = [request affectedStores] ?: [[self _coordinator] persistentStores];
        BOOL unchanged = YES;
        for (NSManagedObject *object in _insertedObjects) if ([[object entity] _isKindOfEntity: entity]) unchanged = NO;
        for (NSManagedObject *object in _updatedObjects) if ([[object entity] _isKindOfEntity: entity]) unchanged = NO;
        for (NSManagedObject *object in _deletedObjects) if ([[object entity] _isKindOfEntity: entity]) unchanged = NO;
        if (entity && _parentContext == nil && [stores count] == 1 && unchanged && [request resultType] != NSDictionaryResultType &&
            [[stores lastObject] isKindOfClass: [NSSQLitePersistentStore class]] && [[stores lastObject] _isAppleFormat]) {
            NSUInteger count = [[stores lastObject] _appleCountForEntity: entity predicate: [request predicate]];
            if (count != NSNotFound) {
                NSUInteger offset = [request fetchOffset], limit = [request fetchLimit];
                count = count > offset ? count - offset : 0;
                if (limit && count > limit) count = limit;
                return count;
            }
        }
    }
    NSArray *result = [self executeFetchRequest:request error:error];
    return result ? [result count] : NSNotFound;
}

// The documented contract: the changes of a batch request go to the stores directly, so the
// calling context's pending changes are neither saved nor affected. They run through a context
// of their own that is saved before the result is returned.
// LogicBridge: NSBatchInsertRequest. The objects are inserted through a context of their own that is saved
// before the result is returned (as the other batch requests here). An object that matches an existing one
// on a uniqueness constraint of the entity updates it instead, as Core Data's batch insert does.
- (id) _lbBatchInsert: (NSBatchInsertRequest *) request error: (NSError **) error {
    NSEntityDescription *entity = [request _entityIfKnown] ?: [[[[self _coordinator] managedObjectModel] entitiesByName] objectForKey: [request entityName]];
    if (entity == nil) {
        if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSPersistentStoreOperationError userInfo: nil];
        return nil;
    }
    NSManagedObjectContext *context = [[[NSManagedObjectContext alloc] init] autorelease];
    [context setPersistentStoreCoordinator: [self _coordinator]];
    context->_lbEndsWithSave = YES;
    NSMutableArray *constraints = [NSMutableArray array];
    if ([entity respondsToSelector: @selector(uniquenessConstraints)]) {
        for (NSArray *constraint in [(id)entity uniquenessConstraints]) {
            NSMutableArray *keys = [NSMutableArray array];
            for (id key in constraint) [keys addObject: [key isKindOfClass: [NSString class]] ? key : [key name]];
            if ([keys count]) [constraints addObject: keys];
        }
    }
    if (![constraints count]) {
        for (id store in [request affectedStores] ?: [[self _coordinator] persistentStores])
            if ([store isKindOfClass: [NSSQLitePersistentStore class]] && [store _isAppleFormat])
                [constraints addObjectsFromArray: [store _appleUniquenessConstraintsForEntity: entity]];
    }
    // Objects of this batch by their constraint values, so a later dictionary with the same values updates them.
    NSMutableDictionary *batchByKey = [NSMutableDictionary dictionary];
    NSMutableSet *seen = [NSMutableSet set];
    // The atomic store does not implement fetches excluding pending changes.
    // Use a clean context for those lookups and transfer only the matched ID.
    NSManagedObjectContext *lookup = context;
    NSArray *stores = [request affectedStores] ?: [[self _coordinator] persistentStores];
    if ([constraints count]) {
        for (id store in stores) {
            if (![store isKindOfClass:[NSSQLitePersistentStore class]] || ![store _isAppleFormat]) {
                lookup = [[[NSManagedObjectContext alloc] init] autorelease];
                [lookup setPersistentStoreCoordinator:[self _coordinator]];
                break;
            }
        }
    }
    __block NSError *lookupError = nil;
    NSMutableArray *objects = [NSMutableArray array];
    NSDictionary *attributes = [entity attributesByName];
    const BOOL trace = getenv("LB_TRACE_COREDATA") != NULL;
    const CFAbsoluteTime begun = CFAbsoluteTimeGetCurrent();
    NSMutableSet *told = [NSMutableSet set];
    void (^insert)(NSDictionary *) = ^(NSDictionary *values) {
        NSManagedObject *object = nil;
        NSMutableArray *batchKeys = [NSMutableArray array];
        for (NSArray *keys in constraints) {
            NSMutableArray *parts = [NSMutableArray array], *constants = [NSMutableArray array];
            for (NSString *key in keys) {
                id value = [values objectForKey: key];
                if (value == nil || value == [NSNull null]) { parts = nil; break; }
                [constants addObject: value];
            }
            if (parts == nil) continue;
            LBBatchConstraintKey *batchKey = [[[LBBatchConstraintKey alloc]
                initWithNames:keys values:constants] autorelease];
            [batchKeys addObject: batchKey];
            if (object == nil) object = [batchByKey objectForKey: batchKey];
            BOOL known = NO; // (one store of Apple's format is asked directly)
            if (object == nil && [stores count] == 1 && lookup == context) {
                NSManagedObjectID *there = [(NSSQLitePersistentStore *)[stores lastObject] _appleObjectIDForEntity: entity keys: keys values: constants known: &known];
                if (there) object = [context objectWithID: there];
            }
            if (object == nil && !known) {
                for (NSUInteger i = 0; i < [keys count]; i++) [parts addObject: [NSPredicate predicateWithFormat: @"%K == %@", [keys objectAtIndex: i], [constants objectAtIndex: i]]];
                NSFetchRequest *fetch = [[[NSFetchRequest alloc] init] autorelease];
                [fetch setEntity: entity];
                [fetch setPredicate: [NSCompoundPredicate andPredicateWithSubpredicates: parts]];
                [fetch setFetchLimit: 1];
                [fetch setIncludesPendingChanges:lookup != context];
                if ([request affectedStores]) [fetch setAffectedStores:stores];
                NSError *failure = nil;
                NSArray *matches = [lookup executeFetchRequest:fetch error:&failure];
                if (!matches) {
                    lookupError = [(failure ?: [NSError errorWithDomain:NSCocoaErrorDomain
                        code:NSPersistentStoreOperationError userInfo:nil]) retain];
                    return;
                }
                object = [matches lastObject];
                if (object && lookup != context) object = [context objectWithID:[object objectID]];
            }
        }
        const BOOL fresh = object == nil;
        if (fresh)
            object = [NSEntityDescription insertNewObjectForEntityForName: [entity name] inManagedObjectContext: context];
        for (NSString *key in values) {
            if ([attributes objectForKey: key] == nil) {
                if (trace && ![told containsObject: key]) { [told addObject: key]; fprintf(stderr, "LB_COREDATA batch insert %s: \"%s\" (%s) is no attribute and is left out\n", [[entity name] UTF8String], [key UTF8String], class_getName(object_getClass([values objectForKey: key]))); }
                continue;
            }
            id value = [values objectForKey: key];
            // (what the request says goes to the store as it is: a batch insert runs none of the class's own accessors. Logic's Tagging works out
            // its identifier anew in one of them, from the tag that is not there yet, so that two rows got the same one)
            if (value == [NSNull null]) value = nil;
            if (!fresh) { // (a row that says the same already is not written again)
                id old = [object _lbPrimitiveValueForKey: key];
                if (old == value || [old isEqual: value]) continue;
            }
            [object _lbSetModelledValue: value forKey: key];
        }
        for (LBBatchConstraintKey *batchKey in batchKeys) [batchByKey setObject:object forKey:batchKey];
        if (![seen containsObject:object]) {
            [seen addObject:object];
            [objects addObject:object];
        }
    };
    if ([request objectsToInsert] != nil) {
        inGroups([request objectsToInsert], [stores count] == 1 && lookup == context ? [stores lastObject] : nil, ^(id values) {
            if (!lookupError) insert(values);
        });
    } else if ([request _dictionaryHandlerBlock] != nil) {
        BOOL (^handler)(NSMutableDictionary *) = [request _dictionaryHandlerBlock];
        for (BOOL stop = NO; !stop && !lookupError;) {
            @autoreleasepool { // (the handler is asked outside of the transaction)
                NSMutableArray *rows = [NSMutableArray array];
                while ([rows count] < LBRowsTogether) {
                    @autoreleasepool {
                        NSMutableDictionary *values = [NSMutableDictionary dictionary];
                        if ((stop = handler(values))) break;
                        [rows addObject: values];
                    }
                }
                inGroups(rows, [stores count] == 1 && lookup == context ? [stores lastObject] : nil, ^(id values) {
                    if (!lookupError) insert(values);
                });
            }
        }
    } else if ([request _managedObjectHandlerBlock] != nil) {
        BOOL (^handler)(NSManagedObject *) = [request _managedObjectHandlerBlock];
        for (;;) {
            NSManagedObject *object = [NSEntityDescription insertNewObjectForEntityForName: [entity name] inManagedObjectContext: context];
            if (handler(object)) { [context deleteObject: object]; break; }
            if (![constraints count]) { [objects addObject: object]; continue; }
            // (the uniqueness constraints hold here as well: what the caller filled in is looked up like a dictionary)
            NSMutableDictionary *values = [NSMutableDictionary dictionary];
            for (NSString *key in attributes) {
                id value = [object _lbPrimitiveValueForKey: key];
                if (value) [values setObject: value forKey: key];
            }
            [context deleteObject: object];
            insert(values);
            if (lookupError) break;
        }
    }
    if (lookupError) {
        if (error) *error = lookupError;
        [lookupError autorelease];
        return nil;
    }
    [seen removeAllObjects]; // temporary object IDs change on save
    const CFAbsoluteTime prepared = CFAbsoluteTimeGetCurrent();
    const unsigned long inserted = [[context insertedObjects] count], updated = [[context updatedObjects] count];
    if (![context save: error]) return nil;
    if (trace || getenv("LB_TRACE_COREDATA_BATCH")) fprintf(stderr, "LB_COREDATA batch insert %s: %lu objects (%lu uniqueness constraints), %lu new, %lu changed; %.0f ms, saved in %.0f ms\n", [[entity name] UTF8String],
        (unsigned long)[objects count], (unsigned long)[constraints count], inserted, updated, (prepared - begun) * 1000, (CFAbsoluteTimeGetCurrent() - prepared) * 1000);
    id value;
    switch ([request resultType]) {
    case NSBatchInsertRequestResultTypeObjectIDs: value = [objects valueForKey: @"objectID"]; break;
    case NSBatchInsertRequestResultTypeCount: value = [NSNumber numberWithUnsignedInteger: [objects count]]; break;
    default: value = [NSNumber numberWithBool: YES]; break;
    }
    return [[[NSBatchInsertResult alloc] _initWithResult: value type: [request resultType]] autorelease];
}

- (id) executeRequest: (NSPersistentStoreRequest *) request
                error: (NSError **) error
{
    NSBatchUpdateRequest *update = nil;
    NSBatchDeleteRequest *delete = nil;

    if ([request isKindOfClass: [NSBatchInsertRequest class]] && [self _coordinator] != nil)
        return [self _lbBatchInsert: (NSBatchInsertRequest *) request error: error];

    if ([request isKindOfClass: [NSBatchUpdateRequest class]])
        update = (NSBatchUpdateRequest *) request;
    else if ([request isKindOfClass: [NSBatchDeleteRequest class]])
        delete = (NSBatchDeleteRequest *) request;

    if ([self _coordinator] == nil || (update == nil && delete == nil)) {
        if (error != NULL)
            *error = [NSError errorWithDomain: NSCocoaErrorDomain
                                         code: NSPersistentStoreOperationError
                                     userInfo: nil];
        return nil;
    }

    NSManagedObjectContext *context =
            [[[NSManagedObjectContext alloc] init] autorelease];
    [context setPersistentStoreCoordinator: [self _coordinator]];

    NSArray *objects;
    NSFetchRequest *fetch;

    if (update != nil) {
        fetch = [NSFetchRequest fetchRequestWithEntityName: [update entityName]];
        [fetch setEntity: [update _entityIfKnown]];
        [fetch setPredicate: [update predicate]];
        [fetch setIncludesSubentities: [update includesSubentities]];
    } else if ([delete _objectIDs] != nil) {
        NSMutableArray *found = [NSMutableArray array];

        for (NSManagedObjectID *objectID in [delete _objectIDs])
            [found addObject: [context objectWithID: objectID]];
        objects = found;
        fetch = nil;
    } else {
        // The fetch request only selects the rows: whatever it says about the result type, the
        // pending changes or batching does not change which objects are deleted.
        fetch = [delete fetchRequest];
        [fetch setResultType: NSManagedObjectResultType];
        [fetch setIncludesPendingChanges: YES];
        [fetch setFetchBatchSize: 0];
    }

    if (fetch != nil) {
        if ([request affectedStores] != nil)
            [fetch setAffectedStores: [request affectedStores]];
        objects = [context executeFetchRequest: fetch error: error];
        if (objects == nil)
            return nil;
    }

    NSMutableArray *objectIDs = [NSMutableArray array];

    if (update != nil) {
        NSDictionary *changes = [update propertiesToUpdate];

        for (NSManagedObject *object in objects) {
            for (NSString *key in changes)
                [object setValue: [changes objectForKey: key] forKey: key];
            [objectIDs addObject: [object objectID]];
        }
    } else {
        for (NSManagedObject *object in objects) {
            [objectIDs addObject: [object objectID]];
            [context deleteObject: object];
        }
    }

    if (![context save: error])
        return nil;

    if (update != nil) {
        id value;

        switch ([update resultType]) {
        case NSUpdatedObjectIDsResultType:
            value = objectIDs;
            break;
        case NSUpdatedObjectsCountResultType:
            value = [NSNumber numberWithUnsignedInteger: [objectIDs count]];
            break;
        default:
            value = [NSNumber numberWithBool: YES];
            break;
        }
        return [[[NSBatchUpdateResult alloc] _initWithResult: value
                                                        type: [update resultType]] autorelease];
    }

    id value;

    switch ([delete resultType]) {
    case NSBatchDeleteResultTypeObjectIDs:
        value = objectIDs;
        break;
    case NSBatchDeleteResultTypeCount:
        value = [NSNumber numberWithUnsignedInteger: [objectIDs count]];
        break;
    default:
        value = [NSNumber numberWithBool: YES];
        break;
    }
    return [[[NSBatchDeleteResult alloc] _initWithResult: value
                                                    type: [delete resultType]] autorelease];
}

- (void) insertObject: (NSManagedObject *) object {
    [self _lbInsertObject: object];
    if (!_lbEndsWithSave) [object awakeFromInsert]; // (a batch insert wakes nothing)
}

// An object that was only known by its place in the store has its values now. What it derives from them is no change.
- (void) _lbAwakeFromFetch: (NSManagedObject *) object {
    BOOL merging = _mergingChanges;

    _mergingChanges = YES;
    @try {
        [object awakeFromFetch];
    } @finally {
        _mergingChanges = merging;
    }
}

- (void) _lbInsertObject: (NSManagedObject *) object {
    NSPersistentStore *store =
            [[self _coordinator] _persistentStoreForObject: object];

    [[object objectID] setStoreIdentifier: [store identifier]];
    [[object objectID] setPersistentStore: store];

    [_insertedObjects addObject: object];
    [object _setInserted:YES updated:NO deleted:NO];
    _hasChanges = YES;
    [_pendingInserted addObject:object];
    [self _registerObject:object];
    [self _registerUndoWithSelector: @selector(undoInsert:) object: object];
    [self _requestProcessPendingChanges];
}

- (void) deleteObject: (NSManagedObject *) object {
    if ([_deletedObjects containsObject: object])
        return;

    NSMutableArray *owned = [NSMutableArray array];
    NSMutableDictionary *held = [NSMutableDictionary dictionary];

    if ([object managedObjectContext] != self)
        [NSException raise:NSInvalidArgumentException format:@"The object belongs to another context."];
    for (NSRelationshipDescription *relationship in [[[object entity] relationshipsByName] allValues]) {
        // "Deny" is for the save to find (-validateForDelete:), "no action" leaves the other side as it is; "cascade" takes what the relationship holds along.
        if ([relationship deleteRule] == NSNoActionDeleteRule || [relationship deleteRule] == NSDenyDeleteRule)
            continue;
        id value = [object _lbModelledValueForKey: [relationship name]];
        NSArray *others = value == nil ? [NSArray array] : [relationship isToMany] ? [value allObjects] : [NSArray arrayWithObject: value];

        if ([others count] > 0)
            [held setObject: [others valueForKey: @"objectID"] forKey: [relationship name]]; // (their IDs: two deleted objects would hold each other)
        if ([relationship deleteRule] == NSCascadeDeleteRule)
            [owned addObjectsFromArray: others];
        [object _lbSetModelledValue:([relationship isToMany] ? (id)[NSSet set] : nil) forKey:[relationship name]];
    }
    [self _markDeleted:object];
    if (_undoManager != nil && [held count] > 0)
        objc_setAssociatedObject(object, &kLBHeldBeforeDeletion, held, OBJC_ASSOCIATION_RETAIN);
    [self _registerUndoWithSelector: @selector(undoDelete:) object: object];
    for (NSManagedObject *other in owned)
        [self deleteObject: other];
}

// The undo and redo of insertions and deletions (see -undo). Undoing an insertion forgets the
// object as a rollback does for it, redoing it inserts the object again; undoing a deletion makes
// the object a registered object again, redoing it deletes it. Each records the inverse with the
// undo manager, which files it as the redo or the undo according to the manager's state. An
// object that the context has meanwhile saved or lost is left alone.
// Records an action with the undo manager. A manager that does not group by event and has no open group
// would raise: the context then records each action in a group of its own, as macOS does (observed on
// macOS 10.14.4 and 26.7.3, probe und2.m of batch11b: an undo step per change, no group left open).
- (void) _registerUndoWithSelector: (SEL) selector object: (id) object {
    BOOL ownGroup = [_undoManager groupingLevel] == 0 && ![_undoManager groupsByEvent];

    if (ownGroup)
        [_undoManager beginUndoGrouping];
    [_undoManager registerUndoWithTarget: _undoTarget selector: selector object: object];
    if (ownGroup)
        [_undoManager endUndoGrouping];
}

- (void) _undoInsertOfObject: (NSManagedObject *) object {
    [self _lbDropFetchIndexes];
    if (![_insertedObjects containsObject: object])
        return;
    for (NSString *key in [[[object entity] propertiesByName] allKeys])
        [object removeObserver: self forKeyPath: key];
    [_registeredObjects removeObject: object];
    NSMapRemove(_objectIdToObject, [object objectID]);
    [_insertedObjects removeObject: object];
    [_updatedObjects removeObject: object];
    [_pendingInserted removeObject: object];
    [_pendingUpdated removeObject: object];
    [object _setInserted: NO updated: NO deleted: NO];
    [self _recomputeHasChanges];
    [self _registerUndoWithSelector: @selector(redoInsert:) object: object];
    [self _requestProcessPendingChanges];
}

- (void) _redoInsertOfObject: (NSManagedObject *) object {
    if ([_registeredObjects containsObject: object])
        return;
    [self _lbInsertObject: object];
}

- (void) _undoDeleteOfObject: (NSManagedObject *) object {
    if (![_deletedObjects containsObject: object])
        return;
    [_deletedObjects removeObject: object];
    [_pendingDeleted removeObject: object];
    [object _setInserted: [_insertedObjects containsObject: object] updated: NO deleted: NO];
    // What it was related to, as far as that is here (again): of two objects that were deleted the one that comes back last finds the other.
    NSDictionary *held = [[objc_getAssociatedObject(object, &kLBHeldBeforeDeletion) retain] autorelease];

    objc_setAssociatedObject(object, &kLBHeldBeforeDeletion, nil, OBJC_ASSOCIATION_RETAIN);
    for (NSString *name in held) {
        NSRelationshipDescription *relationship = [[[object entity] relationshipsByName] objectForKey: name];
        NSMutableSet *others = [NSMutableSet set];

        for (NSManagedObjectID *known in [held objectForKey: name]) {
            NSManagedObject *other = [self objectRegisteredForID: known];

            if (other != nil && [other managedObjectContext] == self && ![_deletedObjects containsObject: other] && [_registeredObjects containsObject: other])
                [others addObject: other];
        }
        if ([others count] == 0)
            continue;
        if ([relationship isToMany]) {
            for (NSManagedObject *other in [object _lbModelledValueForKey: name])
                [others addObject: other];
            [object _lbSetModelledValue: others forKey: name];
        } else
            [object _lbSetModelledValue: [others anyObject] forKey: name];
    }
    [self _recomputeHasChanges];
    [self _registerUndoWithSelector: @selector(redoDelete:) object: object];
    [self _requestProcessPendingChanges];
}

- (void) _redoDeleteOfObject: (NSManagedObject *) object {
    if ([_registeredObjects containsObject: object] && ![_deletedObjects containsObject: object])
        [self deleteObject: object];
}

// An object whose values were all set back to the committed ones by an undo is not updated any more.
- (void) _objectDidChangeThroughUndo: (NSManagedObject *) object {
    [object _dropChangedValuesEqualToCommitted];
    if ([_insertedObjects containsObject: object] || [_deletedObjects containsObject: object] || [[object changedValues] count] > 0)
        return;
    [_updatedObjects removeObject: object];
    [_pendingUpdated removeObject: object];
    [object _setInserted: NO updated: NO deleted: NO];
    [self _recomputeHasChanges];
}

- (void) _recomputeHasChanges {
    _hasChanges = [_insertedObjects count] > 0 || [_updatedObjects count] > 0 || [_deletedObjects count] > 0;
}

- (void) _markDeleted: (NSManagedObject *) object {
    [_deletedObjects addObject:object];
    [_pendingDeleted addObject:object];
    [_pendingUpdated removeObject:object];
    [object _setInserted:[_insertedObjects containsObject:object] updated:NO deleted:YES];
    _hasChanges = YES;
    [self _requestProcessPendingChanges];
}

- (void) assignObject: object toPersistentStore: (NSPersistentStore *) store {
    [self _lbDropFetchIndexes];
    [object retain];

    NSMapRemove(_objectIdToObject, [object objectID]);

    [[object objectID] setStoreIdentifier: [store identifier]];

    [[object objectID] setPersistentStore: store];

    NSMapInsert(_objectIdToObject, [object objectID], object);
    [object release];
}

- (void) detectConflictsForObject: (NSManagedObject *) object {
    // NOT NEEDED
    NSUnimplementedMethod();
}

// Documented: the object's values are reloaded from the store (here the atomic store's cache, the
// only place such a store keeps its values, so the staleness interval has nothing to decide).
// With flag NO the object's own changes, including those to transient properties, are discarded;
// with YES they are kept on top of the reloaded values and transient properties are untouched.
// Observed on macOS 10.14.4 and 26.7.3 (probes ref1.m and ref2.m of batch11b): the object is
// reported as refreshed in the change notification in both cases; NO also drops a pending delete;
// an object that is inserted and not yet saved is left alone with YES and with NO loses its values
// and its insertion (it stays registered and is not stored by the next save); hasChanges is not
// recomputed by a refresh (it stays YES until a save or rollback); an object that is not
// registered with this context, or nil, is ignored (macOS 26.7.3 raises for another context's
// object, 10.14.4 does not: the widest behaviour is kept). Not done: the object does not become a
// fault again (the tree does not track that state reliably).
- (void) refreshObject: (NSManagedObject *) object mergeChanges: (BOOL) flag {
    if (object == nil || [self objectRegisteredForID: [object objectID]] != object)
        return;

    BOOL inserted = [_insertedObjects containsObject: object];

    if (inserted && flag)
        return;

    BOOL wasMerging = _mergingChanges;

    _mergingChanges = YES;
    @try {
        if (inserted) {
            // QUIRK: refreshing an unsaved inserted object without merging discards its values and
            // its insertion. Evidence: macOS 10.14.4 and 26.7.3 (tier 2), probe ref2.m. Test:
            // tests/coredata-context-refresh-object.m, "inserted object (QUIRK)".
            [object _discardInsertedValues];
            [_insertedObjects removeObject: object];
            [_pendingInserted removeObject: object];
            [self _lbDropFetchIndexes];
        } else {
            [object _reloadCommittedValuesDiscardingChanges: !flag];
        }
    } @finally {
        _mergingChanges = wasMerging;
    }
    if (!flag) {
        [_updatedObjects removeObject: object];
        [_deletedObjects removeObject: object];
        [_pendingUpdated removeObject: object];
        [_pendingDeleted removeObject: object];
    }
    [_pendingRefreshed addObject: object];
    [self _requestProcessPendingChanges];
}

- (void) _requestProcessPendingChanges {
    if (!_requestedProcessPendingChanges) {
        if (_contextQueue) {
            _requestedProcessPendingChanges = YES;
#if __BLOCKS__
            dispatch_async(_contextQueue, ^{ [self _processPendingChangesForRequest]; });
#endif /* __BLOCKS__ */
            return;
        }
        NSRunLoop *runLoop = [NSRunLoop mainRunLoop];
        [runLoop performSelector: @selector(_processPendingChangesForRequest)
                          target: self
                        argument: nil
                           order: 0
                           modes: [NSArray arrayWithObject:
                                                   NSRunLoopCommonModes]];
        _requestedProcessPendingChanges = YES;
    }
}

- (void) _processPendingChanges {
    _requestedProcessPendingChanges = NO;
    if ([_pendingInserted count] || [_pendingUpdated count] || [_pendingDeleted count] || [_pendingRefreshed count]) {
        NSDictionary *changes = _DarlingChangeNotificationInfo(_pendingInserted, _pendingUpdated, _pendingDeleted, _pendingRefreshed);
        [_pendingInserted removeAllObjects]; [_pendingUpdated removeAllObjects]; [_pendingDeleted removeAllObjects]; [_pendingRefreshed removeAllObjects];
        [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextObjectsDidChangeNotification object:self userInfo:changes];
    }
}

- (void) processPendingChanges {
    if (_requestedProcessPendingChanges && !_contextQueue) {
        [[NSRunLoop mainRunLoop] cancelPerformSelector: @selector
                                 (_processPendingChangesForRequest)
                                                target: self
                                              argument: nil];
    }

    [self _processPendingChanges];
}

- (void) _processPendingChangesForRequest {
    if (_requestedProcessPendingChanges)
        [self _processPendingChanges];
}

- (void) observeValueForKeyPath: (NSString *) keyPath
                       ofObject: (id) object
                         change: (NSDictionary *) change
                        context: (void *) context
{
    if (!_mergingChanges && NSMapGet(_objectIdToObject, [object objectID]) == object && ![_deletedObjects containsObject:object]) {
        if (![_insertedObjects containsObject:object]) {
            [_updatedObjects addObject:object];
            [object _setInserted:NO updated:YES deleted:NO];
        }
        if (![_pendingInserted containsObject:object])
            [_pendingUpdated addObject:object];
        if (_undoManager != nil && [[[object entity] attributesByName] objectForKey: keyPath] != nil) {
            id old = [change objectForKey: NSKeyValueChangeOldKey];

            [self _registerUndoWithSelector: @selector(undoChange:)
                                     object: [NSDictionary dictionaryWithObjectsAndKeys:
                                                                   object, @"object", keyPath, @"key",
                                                                   old ?: [NSNull null], @"value", nil]];
        }
        _hasChanges = YES;
        [self _requestProcessPendingChanges];
    }
}

- (BOOL) obtainPermanentIDsForObjects: (NSArray *) objects
                                error: (NSError **) error
{

    for (NSManagedObject *check in objects) {
        NSManagedObjectID *checkID = [check objectID];

        if ([checkID isTemporaryID]) {
            NSAtomicStore *store = (NSAtomicStore *) [checkID persistentStore];

            if (!store) {   // put in before there was a store
                store = (NSAtomicStore *) [[self _coordinator] _persistentStoreForObject: check];
                if (store) {
                    NSMapRemove(_objectIdToObject, checkID);
                    [checkID setStoreIdentifier: [store identifier]];
                    [checkID setPersistentStore: store];
                    NSMapInsert(_objectIdToObject, checkID, check);
                }
            }
            NSMapRemove(_objectIdToObject, checkID);

            if (!store) {
                NSMapInsert(_objectIdToObject, checkID, check);
                if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSPersistentStoreIncompleteSaveError userInfo:nil];
                return NO;
            }

            id referenceObject =
                    [store newReferenceObjectForManagedObject: check];

            [checkID setReferenceObject:referenceObject];
            [referenceObject release];

            [store _uniqueObjectID: checkID];

            NSMapInsert(_objectIdToObject, checkID, check);
        }
    }

    return YES;
}

// Takes over the changes of a child context that is saving: objects inserted there appear here
// as inserted (with the same temporary IDs), updated ones receive the changed values, deleted
// ones are deleted. Nothing reaches the stores until this context is saved.
- (void) _adoptChangesInserted: (NSSet *) inserted updated: (NSSet *) updated deleted: (NSSet *) deleted {
    for (NSManagedObject *child in inserted) {
        NSManagedObject *object = [self objectRegisteredForID: [child objectID]];

        if (object == nil)
            object = [[[NSManagedObject alloc] initWithObjectID: [child objectID]
                                           managedObjectContext: self] autorelease];

        NSDictionary *values = [child changedValues];

        for (NSString *key in values)
            [object _lbTakeStoredValue: [values objectForKey: key] forKey: key];
        [_insertedObjects addObject: object];
        [object _setInserted: YES updated: NO deleted: NO];
        _hasChanges = YES;
        [_pendingInserted addObject: object];
        if (NSMapGet(_objectIdToObject, [object objectID]) != object)
            [self _registerObject: object];
        [self _requestProcessPendingChanges];
    }
    for (NSManagedObject *child in updated) {
        NSManagedObject *object = [self objectWithID: [child objectID]];
        NSDictionary *values = [[[child changedValues] copy] autorelease];

        for (NSString *key in values) {
            [object willChangeValueForKey: key];
            [object _lbTakeStoredValue: [values objectForKey: key] forKey: key];
            [object didChangeValueForKey: key];
        }
    }
    for (NSManagedObject *child in deleted) {
        NSManagedObject *object = [self objectWithID: [child objectID]];

        if (![_deletedObjects containsObject: object])
            [self _markDeleted: object];
    }
    [self processPendingChanges];
}

// The save of a child context: the changes move into the parent context.
- (BOOL) _saveToParent: (NSError **) error {
    [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextWillSaveNotification object:self];
    [self processPendingChanges];

    NSMutableSet *inserted = [NSMutableSet setWithSet: _insertedObjects];
    NSMutableSet *updated = [NSMutableSet setWithSet: _updatedObjects];
    NSMutableSet *deleted = [NSMutableSet setWithSet: _deletedObjects];

    [inserted minusSet: _deletedObjects];
    [updated minusSet: _deletedObjects];
    [updated minusSet: _insertedObjects];

    // Objects that were inserted and deleted again never existed for the parent.
    NSMutableSet *pushedDeletes = [NSMutableSet setWithSet: deleted];

    [pushedDeletes minusSet: _insertedObjects];
    if ([inserted count] || [updated count] || [pushedDeletes count]) {
        struct ChildSave save = { _parentContext, inserted, updated, pushedDeletes };
        [_parentContext _performSync: adoptChildSave context: &save];
    }

    for (NSManagedObject *object in _registeredObjects) {
        if ([_deletedObjects containsObject: object])
            continue;
        if ([inserted containsObject: object] || [updated containsObject: object])
            [object _didCommit];
    }
    for (NSManagedObject *object in _deletedObjects) {
        for (NSString *key in [[[object entity] propertiesByName] allKeys])
            [object removeObserver: self forKeyPath: key];
        NSMapRemove(_objectIdToObject, [object objectID]);
        [_registeredObjects removeObject: object];
    }
    [_insertedObjects removeAllObjects];
    [_updatedObjects removeAllObjects];
    [_deletedObjects removeAllObjects];
    _hasChanges = NO;
    [[NSNotificationCenter defaultCenter] postNotificationName: NSManagedObjectContextDidSaveNotification
                                                        object: self
                                                      userInfo: _DarlingChangeNotificationInfo(inserted, updated, deleted, nil)];
    return YES;
}

// An object that may not be deleted while its relationship holds others ("deny") keeps the changes from being saved, unless those go too.
- (BOOL) _lbDeletionsAreAllowed: (NSError **) error {
    for (NSManagedObject *object in _deletedObjects)
        for (NSRelationshipDescription *relationship in [[[object entity] relationshipsByName] allValues]) {
            if ([relationship deleteRule] != NSDenyDeleteRule)
                continue;

            id held = [object _lbModelledValueForKey: [relationship name]];

            if (held != nil && ![relationship isToMany])
                held = [NSSet setWithObject: held];
            for (NSManagedObject *other in held)
                if (![_deletedObjects containsObject: other])
                    return [object validateForDelete: error];
        }
    return YES;
}

- (BOOL)save:(NSError **)error {
    if ([_deletedObjects count] > 0 && ![self _lbDeletionsAreAllowed: error])
        return NO;
    if (_parentContext != nil)
        return [self _saveToParent: error];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextWillSaveNotification object:self];
    [self processPendingChanges];
    NSMutableSet *inserted = [NSMutableSet setWithSet:_insertedObjects];
    [inserted minusSet:_deletedObjects];
    if (![self obtainPermanentIDsForObjects:[inserted allObjects] error:error]) return NO;
    NSDictionary *changes = _DarlingChangeNotificationInfo(inserted, _updatedObjects, _deletedObjects, nil);
    BOOL success = YES;
    if ([_deletedObjects count] > 0) [self _lbDropFetchIndexes];
    unsigned long lbAdded = 0;
    [_storeCoordinator lock];
    const unsigned long lbBefore = __atomic_load_n(&_LBAtomicStoreAdditions, __ATOMIC_SEQ_CST);
    @try {
        for (NSAtomicStore *store in [_storeCoordinator persistentStores]) {
            NSMutableSet *storeInserted = [NSMutableSet set], *storeUpdated = [NSMutableSet set], *storeDeleted = [NSMutableSet set];
            for (NSManagedObject *object in inserted) if ([[object objectID] persistentStore] == store) [storeInserted addObject:object];
            for (NSManagedObject *object in _updatedObjects) if ([[object objectID] persistentStore] == store) [storeUpdated addObject:object];
            for (NSManagedObject *object in _deletedObjects)
                if ([[object objectID] persistentStore] == store && ![_insertedObjects containsObject:object])
                    [storeDeleted addObject:object];
            if (![storeInserted count] && ![storeUpdated count] && ![storeDeleted count]) continue;
            if ([store isKindOfClass:[NSSQLitePersistentStore class]]) {
                success = [(NSSQLitePersistentStore *)store _commitInserted:storeInserted updated:storeUpdated deleted:storeDeleted error:error];
            } else {
                for (NSManagedObject *object in storeDeleted) {
                    NSAtomicStoreCacheNode *node = [store cacheNodeForObjectID:[object objectID]];
                    if (node) [store willRemoveCacheNodes:[NSSet setWithObject:node]];
                }
                for (NSManagedObject *object in storeInserted) {
                    NSAtomicStoreCacheNode *node = [store newCacheNodeForManagedObject:object];
                    [store addCacheNodes:[NSSet setWithObject:node]];
                    lbAdded++;
                    [node release];
                }
                // Objects saved together may refer to each other, so the properties are set once
                // all their nodes exist.
                for (NSManagedObject *object in storeInserted)
                    [store updateCacheNode:[store cacheNodeForObjectID:[object objectID]] fromManagedObject:object];
                for (NSManagedObject *object in storeUpdated) if (![storeDeleted containsObject:object]) [store updateCacheNode:[store cacheNodeForObjectID:[object objectID]] fromManagedObject:object];
                success = [store save:error];
            }
            if (!success) break;
        }
        if (success) {
            for (NSManagedObject *object in _registeredObjects) {
                if ([_deletedObjects containsObject:object]) continue;
                if ([inserted containsObject:object] || [_updatedObjects containsObject:object]) [object _didCommit];
            }
            for (NSManagedObject *object in _deletedObjects) {
                NSMapRemove(_objectIdToObject, [object objectID]);
                [_registeredObjects removeObject:object];
            }
            [_insertedObjects removeAllObjects]; [_updatedObjects removeAllObjects]; [_deletedObjects removeAllObjects];
            _hasChanges = NO;
        }
        if (!success) [self _lbDropFetchIndexes];
        else if (__atomic_load_n(&_LBAtomicStoreAdditions, __ATOMIC_SEQ_CST) == lbBefore + lbAdded)
            for (LBFetchIndex *index in _lbFetchIndexes) if (index->additions == lbBefore) index->additions = lbBefore + lbAdded;
    } @finally { [_storeCoordinator unlock]; }
    if (!success) return NO;
    [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextDidSaveNotification object:self userInfo:changes];
    return YES;
}

- (BOOL) commitEditing {
    NSUnimplementedMethod();
    return NO;
}

- (void) commitEditingWithDelegate: (id) delegate
                 didCommitSelector: (SEL) didCommitSelector
                       contextInfo: (void *) contextInfo
{
    NSUnimplementedMethod();
}

- (void) discardEditing {
    NSUnimplementedMethod();
}

- (void) objectDidBeginEditing: (id) editor {
    NSUnimplementedMethod();
}

- (void) objectDidEndEditing: (id) editor {
    NSUnimplementedMethod();
}

@end
