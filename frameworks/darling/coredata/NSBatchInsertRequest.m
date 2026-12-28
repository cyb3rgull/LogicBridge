/*
 This file is part of Darling.

 Copyright (C) 2026 Lubos Dolezel

 Darling is free software: you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation, either version 3 of the License, or
 (at your option) any later version.
*/

// LogicBridge: NSBatchInsertRequest (Logic's content database imports its incremental updates with it).

#import <CoreData/NSBatchInsertRequest.h>
#import <CoreData/NSEntityDescription.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSString.h>
#import "NSBatchRequests-Private.h"

@implementation NSBatchInsertRequest

@synthesize entityName = _entityName;
@synthesize objectsToInsert = _objectsToInsert;
@synthesize resultType = _resultType;

+ (instancetype) batchInsertRequestWithEntityName: (NSString *) entityName objects: (NSArray *) dictionaries {
    return [[[self alloc] initWithEntityName: entityName objects: dictionaries] autorelease];
}

- (instancetype) initWithEntityName: (NSString *) entityName objects: (NSArray *) dictionaries {
    if ((self = [super init]) != nil) {
        _entityName = [entityName copy];
        _objectsToInsert = [dictionaries copy];
    }
    return self;
}

- (instancetype) initWithEntity: (NSEntityDescription *) entity objects: (NSArray *) dictionaries {
    if ((self = [self initWithEntityName: [entity name] objects: dictionaries]) != nil)
        _entity = [entity retain];
    return self;
}

#if __BLOCKS__
+ (instancetype) batchInsertRequestWithEntityName: (NSString *) entityName dictionaryHandler: (BOOL (^)(NSMutableDictionary *)) handler {
    return [[[self alloc] initWithEntityName: entityName dictionaryHandler: handler] autorelease];
}

+ (instancetype) batchInsertRequestWithEntityName: (NSString *) entityName managedObjectHandler: (BOOL (^)(NSManagedObject *)) handler {
    return [[[self alloc] initWithEntityName: entityName managedObjectHandler: handler] autorelease];
}

- (instancetype) initWithEntityName: (NSString *) entityName dictionaryHandler: (BOOL (^)(NSMutableDictionary *)) handler {
    if ((self = [self initWithEntityName: entityName objects: nil]) != nil)
        _dictionaryHandler = [handler copy];
    return self;
}

- (instancetype) initWithEntity: (NSEntityDescription *) entity dictionaryHandler: (BOOL (^)(NSMutableDictionary *)) handler {
    if ((self = [self initWithEntity: entity objects: nil]) != nil)
        _dictionaryHandler = [handler copy];
    return self;
}

- (instancetype) initWithEntityName: (NSString *) entityName managedObjectHandler: (BOOL (^)(NSManagedObject *)) handler {
    if ((self = [self initWithEntityName: entityName objects: nil]) != nil)
        _managedObjectHandler = [handler copy];
    return self;
}

- (instancetype) initWithEntity: (NSEntityDescription *) entity managedObjectHandler: (BOOL (^)(NSManagedObject *)) handler {
    if ((self = [self initWithEntity: entity objects: nil]) != nil)
        _managedObjectHandler = [handler copy];
    return self;
}

- (BOOL (^)(NSMutableDictionary *)) dictionaryHandler { return _dictionaryHandler; }
- (void) setDictionaryHandler: (BOOL (^)(NSMutableDictionary *)) handler { id old = _dictionaryHandler; _dictionaryHandler = [handler copy]; [old release]; }
- (BOOL (^)(NSManagedObject *)) managedObjectHandler { return _managedObjectHandler; }
- (void) setManagedObjectHandler: (BOOL (^)(NSManagedObject *)) handler { id old = _managedObjectHandler; _managedObjectHandler = [handler copy]; [old release]; }
#endif

- (NSEntityDescription *) entity {
    return _entity;
}

- (NSEntityDescription *) _entityIfKnown {
    return _entity;
}

- (NSPersistentStoreRequestType) requestType {
    return NSBatchInsertRequestType;
}

- (id) copyWithZone: (NSZone *) zone {
    NSBatchInsertRequest *copy = [super copyWithZone: zone];
    copy->_entityName = [_entityName copy];
    copy->_entity = [_entity retain];
    copy->_objectsToInsert = [_objectsToInsert copy];
    copy->_dictionaryHandler = [_dictionaryHandler copy];
    copy->_managedObjectHandler = [_managedObjectHandler copy];
    copy->_resultType = _resultType;
    return copy;
}

- (void) dealloc {
    [_entityName release];
    [_entity release];
    [_objectsToInsert release];
    [_dictionaryHandler release];
    [_managedObjectHandler release];
    [super dealloc];
}

- (id) _dictionaryHandlerBlock { return _dictionaryHandler; }
- (id) _managedObjectHandlerBlock { return _managedObjectHandler; }

@end

@implementation NSBatchInsertResult

@synthesize result = _result;
@synthesize resultType = _resultType;

- (instancetype) _initWithResult: (id) result type: (NSBatchInsertRequestResultType) type {
    if ((self = [super init]) != nil) {
        _result = [result retain];
        _resultType = type;
    }
    return self;
}

- (void) dealloc {
    [_result release];
    [super dealloc];
}

@end
