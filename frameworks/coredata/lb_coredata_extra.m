// LogicBridge: CoreData API Logic imports that cocotron's CoreData lacks.
#import <CoreData/CoreData.h>
#import "NSXMLPersistentStore.h"
NSString * const NSBinaryStoreSecureDecodingClasses = @"NSBinaryStoreSecureDecodingClasses";
NSString * const NSPersistentStoreFileProtectionKey = @"NSPersistentStoreFileProtectionKey";

// NSBatchInsertRequest: implemented in CoreData/NSBatchInsertRequest.m (executed by the context).

// LogicBridge: NSBinaryStoreType. Apple's binary store is an atomic store in a private archive format. This one is an atomic store too
// and keeps the same objects in a format of its own: a head and one binary property list for each object. A save writes the whole file,
// but only objects that changed are encoded again (Logic saves its list of Audio Units after every one it looks at). Files in the layout
// of this framework's XML store, which this class wrote before, are read. When saves follow each other closely the file is written once a
// second (and when the store goes or the program ends). A file written by macOS is not understood (loading it
// reports an error).
#import "NSInMemoryPersistentStore.h"
@interface NSInMemoryPersistentStore (Nodes)
- (NSAtomicStoreCacheNode *)cacheNodeForEntity:(NSEntityDescription *)entity referenceObject:(id)reference;
- (long)_lastReference;
- (void)_setLastReference:(long)value;
@end
@interface LBBinaryPersistentStore : NSInMemoryPersistentStore
@end
static const char kMagic[] = "LBCoreData 1\n";
enum { kMagicLength = sizeof kMagic - 1 };
static id plainValue(id v) // as a property list holds it; anything else is an archive in an array
{
    if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSData class]] || [v isKindOfClass:[NSDate class]]) return v;
    @try { NSData *d = [NSKeyedArchiver archivedDataWithRootObject:v]; return d ? @[d] : nil; } @catch (id e) { NSLog(@"CoreData: a value of class %@ cannot be stored (%@)", [v class], e); return nil; }
}
static id storedValue(id v)
{
    if (![v isKindOfClass:[NSArray class]]) return v;
    @try { return [NSKeyedUnarchiver unarchiveObjectWithData:[v lastObject]]; } @catch (id e) { NSLog(@"CoreData: a stored value cannot be read (%@)", e); return nil; }
}
@interface LBBinaryPersistentStore (Files)
- (BOOL)flush:(NSError **)error;
+ (void)forget:(id)store;
- (void)encode:(NSAtomicStoreCacheNode *)node;
@end
static NSData *encoded(NSDictionary *d) { return [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]; }
static NSDictionary *nextPart(NSData *file, NSUInteger *at)
{
    uint32_t n; if (*at + 4 > [file length]) return nil;
    memcpy(&n, (const char *)[file bytes] + *at, 4); if (n > [file length] - *at - 4) return nil;
    id d = [NSPropertyListSerialization propertyListWithData:[file subdataWithRange:NSMakeRange(*at + 4, n)] options:0 format:NULL error:NULL];
    *at += 4 + n; return [d isKindOfClass:[NSDictionary class]] ? d : nil;
}
static BOOL isOurs(NSData *file) { return [file length] > kMagicLength && memcmp([file bytes], kMagic, kMagicLength) == 0; }
static BOOL isXML(NSData *file) { return [file length] > 0 && *(const char *)[file bytes] == '<'; }
@implementation LBBinaryPersistentStore {
    NSMutableDictionary *_records; // the encoded objects by reference
    NSArray *_parts; // the head and the objects, still to be written
    BOOL _changed, _waiting, _gone; int _failures; NSTimeInterval _written; NSURL *_place;
}
+ (void)load
{
    [NSPersistentStoreCoordinator registerStoreClass:self forStoreType:NSBinaryStoreType];
}
+ (NSDictionary *)metadataForPersistentStoreWithURL:(NSURL *)url error:(NSError **)error
{
    NSData *file = [NSData dataWithContentsOfURL:url options:0 error:error]; NSUInteger at = kMagicLength;
    return isOurs(file) ? [nextPart(file, &at) objectForKey:@"metadata"] : nil;
}
- (NSString *)type { return NSBinaryStoreType; }
- (BOOL)_readStoreURLOnInitialization { return isXML([NSData dataWithContentsOfURL:[self URL]]); }
- (void)dealloc { _gone = YES; [[self class] forget:self]; [self flush:NULL]; [_parts release]; [_place release]; [_records release]; [super dealloc]; }
// The stores there are, to write what waits when the program ends.
static CFMutableArrayRef sStores;
static void flushAll(void) { @synchronized([LBBinaryPersistentStore class]) { for (CFIndex i = 0; sStores && i < CFArrayGetCount(sStores); i++) [(id)CFArrayGetValueAtIndex(sStores, i) flush:NULL]; } }
+ (void)forget:(id)store { @synchronized([LBBinaryPersistentStore class]) { CFIndex i = sStores ? CFArrayGetFirstIndexOfValue(sStores, CFRangeMake(0, CFArrayGetCount(sStores)), store) : -1; if (i >= 0) CFArrayRemoveValueAtIndex(sStores, i); } }
- (BOOL)load:(NSError **)error
{
    @synchronized([LBBinaryPersistentStore class]) { if (!sStores) { sStores = CFArrayCreateMutable(NULL, 0, NULL); atexit(flushAll); } CFArrayAppendValue(sStores, self); }
    _records = [[NSMutableDictionary alloc] init];
    @synchronized([LBBinaryPersistentStore class]) { // what another store has not written yet belongs to the file
        for (CFIndex i = 0; i < CFArrayGetCount(sStores); i++) { LBBinaryPersistentStore *s = (id)CFArrayGetValueAtIndex(sStores, i); if (s != self && [[[s URL] path] isEqual:[[self URL] path]]) [s flush:NULL]; }
    }
    NSData *file = [NSData dataWithContentsOfURL:[self URL]];
    if ([file length] == 0) return YES;
    if (isXML(file)) {
        IMP load = [NSXMLPersistentStore instanceMethodForSelector:@selector(load:)];
        if (!((BOOL (*)(id, SEL, NSError **))load)(self, _cmd, error)) return NO;
        long last = 0;
        for (NSAtomicStoreCacheNode *node in [self cacheNodes]) last = MAX(last, [[[self referenceObjectForObjectID:[node objectID]] substringFromIndex:1] integerValue]);
        [self _setLastReference:last];
        for (NSAtomicStoreCacheNode *node in [self cacheNodes]) [self encode:node];
        return YES;
    }
    NSUInteger at = kMagicLength; NSDictionary *head = isOurs(file) ? nextPart(file, &at) : nil;
    if (head == nil) {
        if (error != NULL) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:134020 /* NSPersistentStoreIncompatibleSchemaError */ userInfo:nil];
        return NO;
    }
    if ([head objectForKey:@"uuid"]) [self setIdentifier:[head objectForKey:@"uuid"]];
    if ([head objectForKey:@"metadata"]) [super setMetadata:[head objectForKey:@"metadata"]];
    [self _setLastReference:[[head objectForKey:@"last"] longValue]];
    NSDictionary *entities = [[[self persistentStoreCoordinator] managedObjectModel] entitiesByName]; NSMutableSet *nodes = [NSMutableSet set];
    for (;;) {
        const NSUInteger from = at + 4; NSDictionary *d = nextPart(file, &at); if (d == nil) break;
        NSEntityDescription *entity = [entities objectForKey:[d objectForKey:@"entity"]]; NSString *reference = [d objectForKey:@"id"];
        if (entity == nil || reference == nil) { NSLog(@"Unable to find entity %@ in model", [d objectForKey:@"entity"]); continue; }
        NSAtomicStoreCacheNode *node = [self cacheNodeForEntity:entity referenceObject:reference];
        NSDictionary *values = [d objectForKey:@"values"], *links = [d objectForKey:@"links"], *attributes = [entity attributesByName], *relationships = [entity relationshipsByName];
        for (NSString *name in values) if ([attributes objectForKey:name]) [node setValue:storedValue([values objectForKey:name]) forKey:name];
        for (NSString *name in links) {
            NSRelationshipDescription *r = [relationships objectForKey:name]; if (r == nil) continue;
            NSMutableSet *to = [NSMutableSet set];
            for (NSArray *one in [links objectForKey:name]) { // (entity, reference)
                NSEntityDescription *e = [entities objectForKey:[one objectAtIndex:0]]; if (e) [to addObject:[self cacheNodeForEntity:e referenceObject:[one objectAtIndex:1]]];
            }
            [node setValue:[r isToMany] ? (id)to : [to anyObject] forKey:name];
        }
        [nodes addObject:node];
        [_records setObject:[file subdataWithRange:NSMakeRange(from, at - from)] forKey:reference];
    }
    [self addCacheNodes:nodes];
    return YES;
}
- (void)encode:(NSAtomicStoreCacheNode *)node
{
    NSEntityDescription *entity = [[node objectID] entity]; NSDictionary *have = [node propertyCache], *attributes = [entity attributesByName], *relationships = [entity relationshipsByName];
    NSMutableDictionary *values = [NSMutableDictionary dictionary], *links = [NSMutableDictionary dictionary];
    for (NSString *name in have) {
        id v = [have objectForKey:name];
        NSAttributeDescription *a = [attributes objectForKey:name];
        if (a != nil) { if (![a isTransient] && (v = plainValue(v)) != nil) [values setObject:v forKey:name]; continue; }
        if ([relationships objectForKey:name] == nil) continue;
        NSMutableArray *to = [NSMutableArray array];
        for (NSAtomicStoreCacheNode *n in [v isKindOfClass:[NSSet class]] ? v : [NSSet setWithObject:v]) [to addObject:@[[[[n objectID] entity] name], [self referenceObjectForObjectID:[n objectID]]]];
        [links setObject:to forKey:name];
    }
    NSString *reference = [self referenceObjectForObjectID:[node objectID]];
    NSData *d = encoded(@{@"entity": [entity name], @"id": reference, @"values": values, @"links": links});
    if (d == nil) { NSLog(@"CoreData: an object of %@ cannot be stored", [entity name]); return; }
    [_records setObject:d forKey:reference]; _changed = YES;
}
- (void)updateCacheNode:(NSAtomicStoreCacheNode *)node fromManagedObject:(NSManagedObject *)object
{
    NSDictionary *before = [[[node propertyCache] copy] autorelease];
    [super updateCacheNode:node fromManagedObject:object];
    if ([_records objectForKey:[self referenceObjectForObjectID:[node objectID]]] == nil || ![before isEqualToDictionary:[node propertyCache]]) [self encode:node];
}
- (void)willRemoveCacheNodes:(NSSet *)nodes
{
    for (NSAtomicStoreCacheNode *node in nodes) [_records removeObjectForKey:[self referenceObjectForObjectID:[node objectID]]];
    _changed = YES; [super willRemoveCacheNodes:nodes];
}
- (void)setMetadata:(NSDictionary *)metadata { [super setMetadata:metadata]; _changed = YES; }
- (BOOL)save:(NSError **)error
{
    if (!_changed && [[NSFileManager defaultManager] fileExistsAtPath:[[self URL] path]]) return YES;
    NSMutableDictionary *metadata = [NSMutableDictionary dictionaryWithDictionary:[self metadata]];
    [metadata setObject:[self identifier] forKey:NSStoreUUIDKey]; [metadata setObject:NSBinaryStoreType forKey:NSStoreTypeKey];
    NSMutableDictionary *about = [NSMutableDictionary dictionaryWithObjectsAndKeys:[self identifier], @"uuid", [NSNumber numberWithLong:[self _lastReference]], @"last", metadata, @"metadata", nil];
    NSData *head = encoded(about); if (head == nil) { [about removeObjectForKey:@"metadata"]; head = encoded(about); }
    NSArray *parts = [@[head] arrayByAddingObjectsFromArray:[_records allValues]];
    _changed = NO;
    BOOL now;
    @synchronized(self) {
        [_parts release]; _parts = [parts retain]; [_place release]; _place = [[self URL] retain];
        if (_waiting) return YES;
        now = [NSDate timeIntervalSinceReferenceDate] - _written > 5; if (!now) _waiting = YES;
    }
    if (now) { if ([self flush:error]) return YES; _changed = YES; return NO; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ [self flush:NULL]; }); // (the block keeps the store)
    return YES;
}
- (BOOL)flush:(NSError **)error
{
    @synchronized(_records) { // (one writes at a time; a save meanwhile does not wait for the disk)
        NSArray *parts; NSURL *place;
        @synchronized(self) { _waiting = NO; parts = _parts; _parts = nil; place = [[_place retain] autorelease]; }
        if (parts == nil) return YES;
        NSUInteger size = kMagicLength; for (NSData *d in parts) size += 4 + [d length];
        NSMutableData *file = [[NSMutableData alloc] initWithLength:size]; char *to = [file mutableBytes]; memcpy(to, kMagic, kMagicLength); to += kMagicLength; // (in one piece: it grows slowly)
        for (NSData *d in parts) { const uint32_t n = (uint32_t)[d length]; memcpy(to, &n, 4); memcpy(to + 4, [d bytes], n); to += 4 + n; }
        const BOOL good = [file writeToURL:place options:NSDataWritingAtomic error:error];
        if (!good) NSLog(@"CoreData: %@ cannot be written", [place path]);
        [file release];
        BOOL later = NO;
        @synchronized(self) { // (a virus scanner may have it open: tried again, unless something newer waits already)
            if (good) _failures = 0; else if (_parts == nil && ++_failures <= 5) { _parts = [parts retain]; if (!_gone) later = _waiting = YES; }
        }
        [parts release];
        if (later) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ [self flush:NULL]; });
        @synchronized(self) { _written = [NSDate timeIntervalSinceReferenceDate]; }
        return good;
    }
}
- (void)willRemoveFromPersistentStoreCoordinator:(NSPersistentStoreCoordinator *)coordinator { [self flush:NULL]; [super willRemoveFromPersistentStoreCoordinator:coordinator]; }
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
