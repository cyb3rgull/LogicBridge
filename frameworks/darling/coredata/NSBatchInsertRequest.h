/*
 This file is part of Darling.

 Copyright (C) 2026 Lubos Dolezel

 Darling is free software: you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation, either version 3 of the License, or
 (at your option) any later version.
*/

#import <CoreData/NSPersistentStoreRequest.h>

@class NSArray, NSDictionary, NSEntityDescription, NSManagedObject, NSMutableDictionary, NSString;

typedef NS_ENUM(NSUInteger, NSBatchInsertRequestResultType) {
    NSBatchInsertRequestResultTypeStatusOnly = 0,
    NSBatchInsertRequestResultTypeObjectIDs = 1,
    NSBatchInsertRequestResultTypeCount = 2,
};

// Inserts many objects of one entity, given as dictionaries of attribute values (macOS 10.15) or filled
// in by a handler (macOS 11). Objects that match an existing one on the entity's uniqueness
// constraints update it instead.
@interface NSBatchInsertRequest : NSPersistentStoreRequest {
    NSString *_entityName;
    NSEntityDescription *_entity;
    NSArray *_objectsToInsert;
    id _dictionaryHandler;
    id _managedObjectHandler;
    NSBatchInsertRequestResultType _resultType;
}

+ (instancetype) batchInsertRequestWithEntityName: (NSString *) entityName objects: (NSArray *) dictionaries;
#if __BLOCKS__
+ (instancetype) batchInsertRequestWithEntityName: (NSString *) entityName dictionaryHandler: (BOOL (^)(NSMutableDictionary *dictionary)) handler;
+ (instancetype) batchInsertRequestWithEntityName: (NSString *) entityName managedObjectHandler: (BOOL (^)(NSManagedObject *object)) handler;
- (instancetype) initWithEntityName: (NSString *) entityName dictionaryHandler: (BOOL (^)(NSMutableDictionary *dictionary)) handler;
- (instancetype) initWithEntity: (NSEntityDescription *) entity dictionaryHandler: (BOOL (^)(NSMutableDictionary *dictionary)) handler;
- (instancetype) initWithEntityName: (NSString *) entityName managedObjectHandler: (BOOL (^)(NSManagedObject *object)) handler;
- (instancetype) initWithEntity: (NSEntityDescription *) entity managedObjectHandler: (BOOL (^)(NSManagedObject *object)) handler;
@property(copy) BOOL (^dictionaryHandler)(NSMutableDictionary *dictionary);
@property(copy) BOOL (^managedObjectHandler)(NSManagedObject *object);
#endif
- (instancetype) initWithEntityName: (NSString *) entityName objects: (NSArray *) dictionaries;
- (instancetype) initWithEntity: (NSEntityDescription *) entity objects: (NSArray *) dictionaries;

@property(readonly, copy) NSString *entityName;
@property(readonly, retain) NSEntityDescription *entity;
@property(copy) NSArray *objectsToInsert;
@property NSBatchInsertRequestResultType resultType;

@end

@interface NSBatchInsertResult : NSPersistentStoreResult {
    id _result;
    NSBatchInsertRequestResultType _resultType;
}

@property(readonly, retain) id result;
@property(readonly) NSBatchInsertRequestResultType resultType;

@end
