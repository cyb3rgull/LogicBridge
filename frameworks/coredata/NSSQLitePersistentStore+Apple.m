// LogicBridge: Core Data's own SQLite format ("Apple format"), as macOS writes it.
//
// A store file made by macOS Core Data keeps one table per root entity (Z<ENTITY>, rows numbered by
// Z_PK, the concrete entity in Z_ENT, the optimistic-locking counter in Z_OPT), one column per
// attribute and to-one relationship (Z<NAME>), a join table per many-to-many relationship
// (Z_<entity number><NAME> with columns Z_<entity number><NAME>), the entity numbers and the highest
// row numbers in Z_PRIMARYKEY, and the store metadata as a property list in Z_METADATA.
// Logic's content database (ContentDatabaseV01.db/index.db, 111 000 items) and other databases
// that ship with applications are such files.
//
// Such a store is not read into memory as a whole. Rows are read when an object's values are needed,
// and fetches run as SQL: the predicate, the sort order and the limits are translated where
// possible, and evaluated in memory where not (the result is the same, only slower).
// Saves write the rows back in the same format, so macOS can open the file again.
//
// Not documented as a format; the layout is that of the files themselves (Z_PRIMARYKEY, Z_METADATA
// and the column names can be read with any SQLite browser).

#import "NSSQLitePersistentStore.h"
#import "NSManagedObjectID-Private.h"
#import "NSManagedObject-Private.h"
#import <CoreData/CoreData.h>
#import <CoreData/CoreDataErrors.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <sys/stat.h>

#define LBUUIDAttributeType ((NSAttributeType)1100)

static BOOL apError(NSError **error, NSInteger code, int line) {
    if (getenv("LB_TRACE_COREDATA")) fprintf(stderr, "LB_COREDATA Apple SQLite store error %ld at line %d\n", (long)code, line);
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:nil];
    return NO;
}
#define AP_ERROR(error, code) apError((error), (code), __LINE__)

static NSEntityDescription *rootOf(NSEntityDescription *entity) {
    while ([entity superentity]) entity = [entity superentity];
    return entity;
}

static NSString *textColumn(sqlite3_stmt *statement, int column) {
    if (sqlite3_column_type(statement, column) == SQLITE_NULL) return nil;
    const unsigned char *text = sqlite3_column_text(statement, column);
    int length = sqlite3_column_bytes(statement, column);
    return [[[NSString alloc] initWithBytes:(text ?: (const unsigned char *)"") length:length encoding:NSUTF8StringEncoding] autorelease];
}

static NSData *blobColumn(sqlite3_stmt *statement, int column) {
    if (sqlite3_column_type(statement, column) == SQLITE_NULL) return nil;
    const void *bytes = sqlite3_column_blob(statement, column);
    return [NSData dataWithBytes:bytes length:sqlite3_column_bytes(statement, column)];
}

static NSValueTransformer *transformerFor(NSAttributeDescription *attribute) {
    NSString *name = [attribute valueTransformerName];
    if ([name length] == 0 || [name isEqual:@"NSKeyedUnarchiveFromData"] || [name isEqual:@"NSSecureUnarchiveFromData"]) return nil;
    return [NSValueTransformer valueTransformerForName:name];
}

// The value of an attribute column as Core Data hands it out.
static id attributeValue(sqlite3_stmt *statement, int column, NSAttributeDescription *attribute) {
    if (sqlite3_column_type(statement, column) == SQLITE_NULL) return nil;
    switch ([attribute attributeType]) {
        case NSInteger16AttributeType: case NSInteger32AttributeType: case NSInteger64AttributeType:
            return [NSNumber numberWithLongLong:sqlite3_column_int64(statement, column)];
        case NSBooleanAttributeType: return [NSNumber numberWithBool:sqlite3_column_int64(statement, column) != 0];
        case NSFloatAttributeType: return [NSNumber numberWithFloat:(float)sqlite3_column_double(statement, column)];
        case NSDoubleAttributeType: return [NSNumber numberWithDouble:sqlite3_column_double(statement, column)];
        case NSDateAttributeType: return [NSDate dateWithTimeIntervalSinceReferenceDate:sqlite3_column_double(statement, column)];
        case NSStringAttributeType: return textColumn(statement, column);
        case NSDecimalAttributeType: {
            NSString *text = sqlite3_column_type(statement, column) == SQLITE_TEXT ? textColumn(statement, column)
                : [NSString stringWithFormat:@"%.17g", sqlite3_column_double(statement, column)];
            return [NSDecimalNumber decimalNumberWithString:text];
        }
        case NSURIAttributeType: {
            NSString *text = textColumn(statement, column);
            return text ? [NSURL URLWithString:text] : nil;
        }
        case LBUUIDAttributeType: {
            NSData *data = blobColumn(statement, column);
            if ([data length] == 16) return [[[NSUUID alloc] initWithUUIDBytes:[data bytes]] autorelease];
            NSString *text = textColumn(statement, column);
            return text ? [[[NSUUID alloc] initWithUUIDString:text] autorelease] : nil;
        }
        case NSBinaryDataAttributeType: {
            NSData *data = blobColumn(statement, column);
            // Attributes allowed to keep large values outside the store mark the inline form with a leading 1.
            if ([attribute respondsToSelector:@selector(allowsExternalBinaryDataStorage)] &&
                [(id)attribute allowsExternalBinaryDataStorage] && [data length] && ((const unsigned char *)[data bytes])[0] == 1)
                data = [data subdataWithRange:NSMakeRange(1, [data length] - 1)];
            return data;
        }
        case NSTransformableAttributeType: {
            NSData *data = blobColumn(statement, column);
            NSValueTransformer *transformer = transformerFor(attribute);
            if (transformer) return [transformer reverseTransformedValue:data];
            @try { return [NSKeyedUnarchiver unarchiveObjectWithData:data]; } @catch (NSException *e) { return nil; }
        }
        default: return nil;
    }
}

// Binds an attribute value the way Core Data stores it; nil is NULL.
static BOOL bindAttribute(sqlite3_stmt *statement, int index, id value, NSAttributeDescription *attribute) {
    if (!value || value == [NSNull null]) return sqlite3_bind_null(statement, index) == SQLITE_OK;
    NSData *bytes = nil;
    switch ([attribute attributeType]) {
        case NSInteger16AttributeType: case NSInteger32AttributeType: case NSInteger64AttributeType: case NSBooleanAttributeType:
            if (![value respondsToSelector:@selector(longLongValue)]) return NO;
            return sqlite3_bind_int64(statement, index, [value longLongValue]) == SQLITE_OK;
        case NSFloatAttributeType: case NSDoubleAttributeType:
            if (![value respondsToSelector:@selector(doubleValue)]) return NO;
            return sqlite3_bind_double(statement, index, [value doubleValue]) == SQLITE_OK;
        case NSDateAttributeType:
            if (![value isKindOfClass:[NSDate class]]) return NO;
            return sqlite3_bind_double(statement, index, [value timeIntervalSinceReferenceDate]) == SQLITE_OK;
        case NSStringAttributeType: {
            if (![value isKindOfClass:[NSString class]]) return NO;
            NSData *text = [value dataUsingEncoding:NSUTF8StringEncoding];
            return sqlite3_bind_text(statement, index, [text length] ? [text bytes] : "", (int)[text length], SQLITE_TRANSIENT) == SQLITE_OK;
        }
        case NSDecimalAttributeType: {
            NSData *text = [[value description] dataUsingEncoding:NSUTF8StringEncoding];
            return sqlite3_bind_text(statement, index, [text bytes], (int)[text length], SQLITE_TRANSIENT) == SQLITE_OK;
        }
        case NSURIAttributeType: {
            if (![value isKindOfClass:[NSURL class]]) return NO;
            NSData *text = [[value absoluteString] dataUsingEncoding:NSUTF8StringEncoding];
            return sqlite3_bind_text(statement, index, [text bytes], (int)[text length], SQLITE_TRANSIENT) == SQLITE_OK;
        }
        case LBUUIDAttributeType: {
            if (![value isKindOfClass:[NSUUID class]]) return NO;
            uuid_t uuid; [value getUUIDBytes:uuid];
            return sqlite3_bind_blob(statement, index, uuid, 16, SQLITE_TRANSIENT) == SQLITE_OK;
        }
        case NSBinaryDataAttributeType:
            if (![value isKindOfClass:[NSData class]]) return NO;
            bytes = value;
            if ([attribute respondsToSelector:@selector(allowsExternalBinaryDataStorage)] && [(id)attribute allowsExternalBinaryDataStorage]) {
                NSMutableData *marked = [NSMutableData dataWithBytes:"\1" length:1];
                [marked appendData:value];
                bytes = marked;
            }
            break;
        case NSTransformableAttributeType: {
            NSValueTransformer *transformer = transformerFor(attribute);
            @try { bytes = transformer ? [transformer transformedValue:value] : [NSKeyedArchiver archivedDataWithRootObject:value]; }
            @catch (NSException *e) { return NO; }
            if (!bytes) return sqlite3_bind_null(statement, index) == SQLITE_OK;
            break;
        }
        default: return NO;
    }
    return sqlite3_bind_blob(statement, index, [bytes length] ? [bytes bytes] : "", (int)[bytes length], SQLITE_TRANSIENT) == SQLITE_OK;
}

// LBSTRING(operator, value, constant, options): string comparisons with NSPredicate's own semantics
// (case- and diacritic-insensitive forms, LIKE wildcards, MATCHES regular expressions), so a fetch run as
// SQL gives the same objects as one evaluated in memory. A missing value does not match.
static NSMutableDictionary *stringPredicates;
static void lbStringFunction(sqlite3_context *context, int count, sqlite3_value **values) {
    if (count != 4 || sqlite3_value_type(values[1]) == SQLITE_NULL || sqlite3_value_type(values[2]) == SQLITE_NULL) {
        sqlite3_result_int(context, 0);
        return;
    }
    @autoreleasepool {
        int operator = sqlite3_value_int(values[0]), options = sqlite3_value_int(values[3]);
        NSString *value = [[[NSString alloc] initWithBytes:sqlite3_value_text(values[1]) length:sqlite3_value_bytes(values[1]) encoding:NSUTF8StringEncoding] autorelease];
        NSString *constant = [[[NSString alloc] initWithBytes:sqlite3_value_text(values[2]) length:sqlite3_value_bytes(values[2]) encoding:NSUTF8StringEncoding] autorelease];
        NSString *key = [NSString stringWithFormat:@"%d/%d/%@", operator, options, constant];
        NSPredicate *predicate;
        @synchronized([NSSQLitePersistentStore class]) {
            if (!stringPredicates) stringPredicates = [[NSMutableDictionary alloc] init];
            predicate = [[[stringPredicates objectForKey:key] retain] autorelease];
            if (!predicate) {
                predicate = [NSComparisonPredicate predicateWithLeftExpression:[NSExpression expressionForEvaluatedObject]
                    rightExpression:[NSExpression expressionForConstantValue:constant] modifier:NSDirectPredicateModifier
                    type:(NSPredicateOperatorType)operator options:(NSUInteger)options];
                if ([stringPredicates count] > 4096) [stringPredicates removeAllObjects];
                [stringPredicates setObject:predicate forKey:key];
            }
        }
        BOOL matches = NO;
        @try { matches = [predicate evaluateWithObject:value]; } @catch (NSException *e) { matches = NO; }
        sqlite3_result_int(context, matches ? 1 : 0);
    }
}

#pragma mark - Predicate translation

typedef struct {
    NSSQLitePersistentStore *store;
    NSMutableArray *binds;
    int nextAlias;
    NSMutableDictionary *variables; // variable name -> [alias, entity]
} APQuery;

@interface NSSQLitePersistentStore (AppleFormatPrivate)
- (NSNumber *)_apNumberOf:(NSEntityDescription *)entity;
- (NSString *)_apTable:(NSEntityDescription *)entity;
- (NSString *)_apColumn:(NSPropertyDescription *)property;
- (NSString *)_apKinds:(NSEntityDescription *)entity alias:(int)alias;
- (NSString *)_apLink:(NSRelationshipDescription *)relationship from:(NSString *)source to:(int)alias;
- (NSString *)_apPredicate:(NSPredicate *)predicate query:(APQuery *)query alias:(int)alias entity:(NSEntityDescription *)entity;
@end

static NSString *bindValue(APQuery *query, id value) {
    if ([value isKindOfClass:[NSManagedObject class]]) value = [value objectID];
    if ([value isKindOfClass:[NSManagedObjectID class]]) {
        if ([value isTemporaryID] || [value persistentStore] != query->store) return @"NULL";
        value = [value referenceObject];
    }
    if ([value isKindOfClass:[NSDate class]]) value = [NSNumber numberWithDouble:[value timeIntervalSinceReferenceDate]];
    if ([value isKindOfClass:[NSUUID class]]) { uuid_t uuid; [value getUUIDBytes:uuid]; value = [NSData dataWithBytes:uuid length:16]; }
    if ([value isKindOfClass:[NSURL class]]) value = [value absoluteString];
    if (![value isKindOfClass:[NSNumber class]] && ![value isKindOfClass:[NSString class]] && ![value isKindOfClass:[NSData class]]) return nil;
    [query->binds addObject:value];
    return @"?";
}

static BOOL isNil(id value) { return value == nil || value == [NSNull null]; }

// The key path of a key path expression. Foundation here raises for -keyPath when the operand is not
// SELF (for $variable.key), so the path is read from the path expression.
static NSString *keyPathOf(NSExpression *expression) {
    @try {
        if ([expression respondsToSelector:@selector(pathExpression)]) {
            id path = [(id)expression pathExpression];
            if ([path respondsToSelector:@selector(keyPath)]) return [path keyPath];
        }
        return [expression keyPath];
    } @catch (NSException *exception) {
        return nil;
    }
}

// The evaluated object (SELF). Foundation here reports it with its private type 24 instead of
// NSEvaluatedObjectExpressionType, so both are accepted.
static BOOL isSelfExpression(NSExpression *expression) {
    if (!expression) return YES;
    NSExpressionType type = [expression expressionType];
    return type == NSEvaluatedObjectExpressionType || type == (NSExpressionType)24;
}

// The SQL of a key path on a row of the entity under alias, and what it ends in (an attribute or a
// to-one relationship). A path through a to-many relationship is not a single value: nil, and
// *toMany is set to the index of that relationship.
static NSString *pathSQL(APQuery *query, NSArray *keys, NSUInteger index, int alias, NSEntityDescription *entity,
                         NSPropertyDescription **last, NSUInteger *toMany) {
    NSString *key = [keys objectAtIndex:index];
    NSPropertyDescription *property = [[entity propertiesByName] objectForKey:key];
    BOOL isLast = index + 1 == [keys count];
    if ([key isEqual:@"self"] && isLast) { if (last) *last = nil; return [NSString stringWithFormat:@"t%d.Z_PK", alias]; }
    if (!property || [property isTransient]) return nil;
    if ([property isKindOfClass:[NSAttributeDescription class]]) {
        NSString *column = [query->store _apColumn:property];
        if (!isLast || !column) return nil;
        if (last) *last = property;
        return [NSString stringWithFormat:@"t%d.%@", alias, column];
    }
    if (![property isKindOfClass:[NSRelationshipDescription class]]) return nil;
    NSRelationshipDescription *relationship = (NSRelationshipDescription *)property;
    if ([relationship isToMany]) {
        if (index + 2 == [keys count] && [[keys objectAtIndex:index + 1] isEqual:@"@count"]) {
            int inner = query->nextAlias++;
            NSString *link = [query->store _apLink:relationship from:[NSString stringWithFormat:@"t%d.Z_PK", alias] to:inner];
            if (!link) return nil;
            if (last) *last = nil;
            return [NSString stringWithFormat:@"(SELECT COUNT(*) %@)", link];
        }
        if (toMany) *toMany = index;
        return nil;
    }
    NSString *column = [query->store _apColumn:relationship];
    if (!column) return nil;
    if (isLast) { if (last) *last = relationship; return [NSString stringWithFormat:@"t%d.%@", alias, column]; }
    int inner = query->nextAlias++;
    NSEntityDescription *destination = [relationship destinationEntity];
    NSString *rest = pathSQL(query, keys, index + 1, inner, destination, last, NULL);
    if (!rest) return nil;
    return [NSString stringWithFormat:@"(SELECT %@ FROM %@ t%d WHERE t%d.Z_PK = t%d.%@)", rest, [query->store _apTable:destination], inner, inner, alias, column];
}

// The SQL of an expression that gives one value per row, or nil.
static NSString *scalarSQL(APQuery *query, NSExpression *expression, int alias, NSEntityDescription *entity,
                           NSPropertyDescription **last, NSUInteger *toMany, BOOL *constant, id *constantValue) {
    if (constant) *constant = NO;
    if (isSelfExpression(expression)) {
        if (last) *last = nil;
        return [NSString stringWithFormat:@"t%d.Z_PK", alias];
    }
    switch ([expression expressionType]) {
        case NSConstantValueExpressionType:
            if (constant) *constant = YES;
            if (constantValue) *constantValue = [expression constantValue];
            return @"";
        case NSAggregateExpressionType: {
            // {1, 2, 3}: a constant collection when all its elements are constants.
            NSMutableArray *values = [NSMutableArray array];
            id elements = [expression collection];
            if (![elements isKindOfClass:[NSArray class]]) return nil;
            for (NSExpression *element in elements) {
                if (![element isKindOfClass:[NSExpression class]] || [element expressionType] != NSConstantValueExpressionType) return nil;
                id value = [element constantValue];
                [values addObject:value ?: [NSNull null]];
            }
            if (constant) *constant = YES;
            if (constantValue) *constantValue = values;
            return @"";
        }
        case NSEvaluatedObjectExpressionType:
            if (last) *last = nil;
            return [NSString stringWithFormat:@"t%d.Z_PK", alias];
        case NSVariableExpressionType: {
            NSArray *binding = [query->variables objectForKey:[expression variable]];
            if (!binding) return nil;
            if (last) *last = nil;
            return [NSString stringWithFormat:@"t%d.Z_PK", [[binding objectAtIndex:0] intValue]];
        }
        case NSKeyPathExpressionType: {
            NSExpression *operand = [expression operand];
            NSString *path = keyPathOf(expression);
            if ([path length] == 0) return nil;
            NSArray *keys = [path componentsSeparatedByString:@"."];
            if (isSelfExpression(operand))
                return pathSQL(query, keys, 0, alias, entity, last, toMany);
            if ([operand expressionType] == NSVariableExpressionType) {
                NSArray *binding = [query->variables objectForKey:[operand variable]];
                if (!binding) return nil;
                return pathSQL(query, keys, 0, [[binding objectAtIndex:0] intValue], [binding objectAtIndex:1], last, toMany);
            }
            if ([operand expressionType] == NSSubqueryExpressionType && [path isEqual:@"@count"]) {
                // SUBQUERY(toMany, $x, predicate).@count
                NSExpression *collection = [(id)operand collection];
                if (![collection isKindOfClass:[NSExpression class]] || [collection expressionType] != NSKeyPathExpressionType) return nil;
                NSExpression *collectionOperand = [collection operand];
                if (!isSelfExpression(collectionOperand)) return nil;
                NSRelationshipDescription *relationship = [[entity relationshipsByName] objectForKey:keyPathOf(collection)];
                if (![relationship isToMany]) return nil;
                int inner = query->nextAlias++;
                NSString *link = [query->store _apLink:relationship from:[NSString stringWithFormat:@"t%d.Z_PK", alias] to:inner];
                if (!link) return nil;
                NSString *variable = [(id)operand variable];
                [query->variables setObject:[NSArray arrayWithObjects:[NSNumber numberWithInt:inner], [relationship destinationEntity], nil] forKey:variable];
                NSString *condition = [query->store _apPredicate:[(id)operand predicate] query:query alias:inner entity:[relationship destinationEntity]];
                [query->variables removeObjectForKey:variable];
                if (!condition) return nil;
                if (last) *last = nil;
                return [NSString stringWithFormat:@"(SELECT COUNT(*) %@ AND (%@))", link, condition];
            }
            return nil;
        }
        default:
            return nil;
    }
}

static NSString *sqlOperator(NSPredicateOperatorType type) {
    switch (type) {
        case NSEqualToPredicateOperatorType: return @"=";
        case NSNotEqualToPredicateOperatorType: return @"<>";
        case NSLessThanPredicateOperatorType: return @"<";
        case NSLessThanOrEqualToPredicateOperatorType: return @"<=";
        case NSGreaterThanPredicateOperatorType: return @">";
        case NSGreaterThanOrEqualToPredicateOperatorType: return @">=";
        default: return nil;
    }
}

static NSPredicateOperatorType mirrored(NSPredicateOperatorType type) {
    switch (type) {
        case NSLessThanPredicateOperatorType: return NSGreaterThanPredicateOperatorType;
        case NSLessThanOrEqualToPredicateOperatorType: return NSGreaterThanOrEqualToPredicateOperatorType;
        case NSGreaterThanPredicateOperatorType: return NSLessThanPredicateOperatorType;
        case NSGreaterThanOrEqualToPredicateOperatorType: return NSLessThanOrEqualToPredicateOperatorType;
        default: return type;
    }
}

// value (SQL) compared with a constant.
static NSString *compareSQL(APQuery *query, NSString *value, NSPropertyDescription *property, NSPredicateOperatorType type,
                            NSUInteger options, id constant) {
    BOOL stringValued = [property isKindOfClass:[NSAttributeDescription class]] &&
        [(NSAttributeDescription *)property attributeType] == NSStringAttributeType;
    switch (type) {
        case NSEqualToPredicateOperatorType: case NSNotEqualToPredicateOperatorType:
            if (isNil(constant)) return [NSString stringWithFormat:@"%@ IS %@NULL", value, type == NSEqualToPredicateOperatorType ? @"" : @"NOT "];
            // fall through
        case NSLessThanPredicateOperatorType: case NSLessThanOrEqualToPredicateOperatorType:
        case NSGreaterThanPredicateOperatorType: case NSGreaterThanOrEqualToPredicateOperatorType: {
            if (isNil(constant)) return nil;
            if (stringValued && (options & (NSCaseInsensitivePredicateOption | NSDiacriticInsensitivePredicateOption))) {
                if (![constant isKindOfClass:[NSString class]]) return nil;
                NSString *placeholder = bindValue(query, constant);
                // A missing value is unknown here (not false), as for the plain comparisons.
                return [NSString stringWithFormat:@"(CASE WHEN %@ IS NULL THEN NULL ELSE LBSTRING(%lu, %@, %@, %lu) END)", value,
                        (unsigned long)type, value, placeholder, (unsigned long)options];
            }
            if ([constant isKindOfClass:[NSArray class]] || [constant isKindOfClass:[NSSet class]] || [constant isKindOfClass:[NSDictionary class]]) return nil;
            NSString *placeholder = bindValue(query, constant);
            if (!placeholder) return nil;
            return [NSString stringWithFormat:@"%@ %@ %@", value, sqlOperator(type), placeholder];
        }
        case NSBeginsWithPredicateOperatorType: case NSEndsWithPredicateOperatorType: case NSContainsPredicateOperatorType:
        case NSLikePredicateOperatorType: case NSMatchesPredicateOperatorType: {
            if (!stringValued || ![constant isKindOfClass:[NSString class]]) return isNil(constant) ? @"0" : nil;
            NSString *placeholder = bindValue(query, constant);
            if (type == NSBeginsWithPredicateOperatorType && options == 0) {
                // Plain prefix test without a call into Objective-C; a missing value does not match.
                NSString *again = bindValue(query, constant);
                return [NSString stringWithFormat:@"COALESCE(substr(%@, 1, length(%@)) = %@, 0)", value, placeholder, again];
            }
            return [NSString stringWithFormat:@"LBSTRING(%lu, %@, %@, %lu)", (unsigned long)type, value, placeholder, (unsigned long)options];
        }
        case NSInPredicateOperatorType: {
            id collection = constant;
            if ([collection isKindOfClass:[NSDictionary class]]) collection = [collection allValues];
            if ([collection isKindOfClass:[NSOrderedSet class]]) collection = [collection array];
            if (![collection isKindOfClass:[NSArray class]] && ![collection isKindOfClass:[NSSet class]]) return nil;
            if (![collection count]) return @"0";
            NSMutableArray *parts = [NSMutableArray array];
            if (stringValued && (options & (NSCaseInsensitivePredicateOption | NSDiacriticInsensitivePredicateOption))) {
                for (id element in collection) {
                    NSString *part = compareSQL(query, value, property, NSEqualToPredicateOperatorType, options, element);
                    if (!part) return nil;
                    [parts addObject:part];
                }
                return [NSString stringWithFormat:@"(%@)", [parts componentsJoinedByString:@" OR "]];
            }
            for (id element in collection) {
                if (isNil(element)) continue;
                NSString *placeholder = bindValue(query, element);
                if (!placeholder) return nil;
                [parts addObject:placeholder];
            }
            if (![parts count]) return @"0";
            return [NSString stringWithFormat:@"%@ IN (%@)", value, [parts componentsJoinedByString:@","]];
        }
        case NSBetweenPredicateOperatorType: {
            if (![constant isKindOfClass:[NSArray class]] || [constant count] != 2) return nil;
            NSString *low = bindValue(query, [constant objectAtIndex:0]), *high = bindValue(query, [constant objectAtIndex:1]);
            if (!low || !high) return nil;
            return [NSString stringWithFormat:@"%@ BETWEEN %@ AND %@", value, low, high];
        }
        default:
            return nil;
    }
}

@implementation NSSQLitePersistentStore (AppleFormat)

// Every connection waits for another connection's write transaction to end (an import that runs in another context
// or coordinator) instead of failing at once with SQLITE_BUSY, as Core Data's own SQLite connections do.
static const int kAPBusyTimeoutMS = 30000;
static int apOpen(NSString *path, int flags, sqlite3 **database) {
    int rc = sqlite3_open_v2([path fileSystemRepresentation], database, flags, NULL);
    if (rc == SQLITE_OK) sqlite3_busy_timeout(*database, kAPBusyTimeoutMS);
    return rc;
}

+ (BOOL)_isAppleFormatAtPath:(NSString *)path {
    sqlite3 *database = NULL;
    sqlite3_stmt *statement = NULL;
    BOOL result = NO;
    // Diagnostic (LB_COREDATA_NO_APPLE=1): treat such files as foreign, as before this format was supported.
    if (getenv("LB_COREDATA_NO_APPLE")) return NO;
    // A read-only connection cannot roll back an interrupted save (a hot journal), so a writable one is tried too.
    for (int attempt = 0; attempt < 2 && !result; attempt++) {
        int flags = (attempt ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_FULLMUTEX;
        if (apOpen(path, flags, &database) == SQLITE_OK &&
            sqlite3_prepare_v2(database, "SELECT Z_UUID FROM Z_METADATA", -1, &statement, NULL) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW)
            result = YES;
        if (!result && getenv("LB_TRACE_COREDATA"))
            fprintf(stderr, "LB_COREDATA format check attempt %d of %s: %s\n", attempt, [path fileSystemRepresentation],
                    database ? sqlite3_errmsg(database) : "no connection");
        sqlite3_finalize(statement);
        statement = NULL;
        sqlite3_close(database);
        database = NULL;
    }
    return result;
}

+ (NSDictionary *)_appleMetadataAtPath:(NSString *)path {
    sqlite3 *database = NULL;
    sqlite3_stmt *statement = NULL;
    NSMutableDictionary *metadata = nil;
    if (apOpen(path, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, &database) == SQLITE_OK &&
        sqlite3_prepare_v2(database, "SELECT Z_UUID, Z_PLIST FROM Z_METADATA", -1, &statement, NULL) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW) {
        NSData *plist = blobColumn(statement, 1);
        id stored = plist ? [NSPropertyListSerialization propertyListWithData:plist options:NSPropertyListMutableContainers format:NULL error:NULL] : nil;
        metadata = [stored isKindOfClass:[NSDictionary class]] ? [NSMutableDictionary dictionaryWithDictionary:stored] : [NSMutableDictionary dictionary];
        NSString *uuid = textColumn(statement, 0);
        if (uuid) [metadata setObject:uuid forKey:NSStoreUUIDKey];
        [metadata setObject:NSSQLiteStoreType forKey:NSStoreTypeKey];
    }
    sqlite3_finalize(statement);
    sqlite3_close(database);
    return metadata;
}

+ (BOOL)_setAppleMetadata:(NSDictionary *)metadata atPath:(NSString *)path {
    sqlite3 *database = NULL;
    sqlite3_stmt *statement = NULL;
    NSMutableDictionary *stored = [NSMutableDictionary dictionaryWithDictionary:metadata];
    [stored removeObjectForKey:NSStoreUUIDKey];
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:stored format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    BOOL result = plist && apOpen(path, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, &database) == SQLITE_OK &&
        sqlite3_prepare_v2(database, "UPDATE Z_METADATA SET Z_PLIST=?", -1, &statement, NULL) == SQLITE_OK &&
        sqlite3_bind_blob(statement, 1, [plist bytes], (int)[plist length], SQLITE_TRANSIENT) == SQLITE_OK && sqlite3_step(statement) == SQLITE_DONE;
    sqlite3_finalize(statement);
    sqlite3_close(database);
    return result;
}

- (BOOL)_isAppleFormat { return _apple; }

- (BOOL)_appleLoad:(NSError **)error {
    NSString *path = [[self URL] path];
    int flags = (_isReadOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2([path fileSystemRepresentation], &_database, flags, NULL) != SQLITE_OK) return AP_ERROR(error, NSPersistentStoreOpenError);
    sqlite3_busy_timeout(_database, kAPBusyTimeoutMS);
    [self _execute:"PRAGMA cache_size=-16000"]; // 16 MB: the pages of a large save stay in memory until its end
    NSDictionary *pragmas = [[self options] objectForKey:NSSQLitePragmasOption];
    if (!_isReadOnly && [pragmas isKindOfClass:[NSDictionary class]]) {
        for (NSString *name in pragmas) {
            id value = [pragmas objectForKey:name];
            if (![name isKindOfClass:[NSString class]] || [name rangeOfCharacterFromSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]].location != NSNotFound &&
                [name rangeOfString:@"_"].location == NSNotFound) continue;
            NSString *text = [value isKindOfClass:[NSNumber class]] ? [value stringValue] : [value description];
            if ([text rangeOfCharacterFromSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]].location != NSNotFound) continue;
            sqlite3_exec(_database, [[NSString stringWithFormat:@"PRAGMA %@=%@", name, text] UTF8String], NULL, NULL, NULL);
        }
    }
    sqlite3_create_function(_database, "LBSTRING", 4, SQLITE_UTF8, NULL, lbStringFunction, NULL, NULL);

    NSManagedObjectModel *model = [[self persistentStoreCoordinator] managedObjectModel];
    NSArray *entities = [model entitiesForConfiguration:[self configurationName]];
    if (![entities count]) return AP_ERROR(error, NSPersistentStoreIncompatibleSchemaError);
    [_selectedEntities release];
    _selectedEntities = [entities copy];

    _apEntityNumbers = [[NSMutableDictionary alloc] init];
    _apEntities = [[NSMutableDictionary alloc] init];
    _apMax = [[NSMutableDictionary alloc] init];
    _apColumns = [[NSMutableDictionary alloc] init];
    _apNodes = [[NSMutableDictionary alloc] init];
    _apOpts = [[NSMutableDictionary alloc] init];
    _apJoins = [[NSMutableDictionary alloc] init];

    sqlite3_stmt *statement = [self _prepare:"SELECT Z_ENT, Z_NAME, Z_MAX FROM Z_PRIMARYKEY"];
    if (!statement) return AP_ERROR(error, NSPersistentStoreIncompatibleSchemaError);
    while (sqlite3_step(statement) == SQLITE_ROW) {
        NSString *name = textColumn(statement, 1);
        if (!name) continue;
        NSNumber *number = [NSNumber numberWithInt:sqlite3_column_int(statement, 0)];
        [_apEntityNumbers setObject:number forKey:name];
        [_apMax setObject:[NSNumber numberWithLongLong:sqlite3_column_int64(statement, 2)] forKey:name];
        NSEntityDescription *entity = [[model entitiesByName] objectForKey:name];
        if (entity) [_apEntities setObject:entity forKey:number];
    }
    sqlite3_finalize(statement);
    for (NSEntityDescription *entity in entities) {
        if (![_apEntityNumbers objectForKey:[entity name]]) {
            if (getenv("LB_TRACE_COREDATA")) fprintf(stderr, "LB_COREDATA Apple store has no entity %s\n", [[entity name] UTF8String]);
            return AP_ERROR(error, NSPersistentStoreIncompatibleSchemaError);
        }
        NSString *table = [self _apTable:entity];
        if ([_apColumns objectForKey:table]) continue;
        NSMutableSet *columns = [NSMutableSet set];
        statement = [self _prepare:[[NSString stringWithFormat:@"PRAGMA table_info(%@)", table] UTF8String]];
        while (statement && sqlite3_step(statement) == SQLITE_ROW) {
            NSString *column = textColumn(statement, 1);
            if (column) [columns addObject:column];
        }
        sqlite3_finalize(statement);
        if (![columns containsObject:@"Z_PK"]) return AP_ERROR(error, NSPersistentStoreIncompatibleSchemaError);
        [_apColumns setObject:columns forKey:table];
    }

    NSDictionary *metadata = [[self class] _appleMetadataAtPath:path];
    if (!metadata) return AP_ERROR(error, NSPersistentStoreIncompatibleSchemaError);
    [self setIdentifier:[metadata objectForKey:NSStoreUUIDKey]];
    [self setMetadata:metadata];
    _apStoredMetadata = [metadata copy];
    _apple = YES;
    if (getenv("LB_TRACE_COREDATA")) fprintf(stderr, "LB_COREDATA Apple SQLite store %s: %lu entities\n", [path UTF8String], (unsigned long)[_apEntityNumbers count]);
    return YES;
}

- (NSNumber *)_apNumberOf:(NSEntityDescription *)entity { return [_apEntityNumbers objectForKey:[entity name]]; }

- (NSString *)_apTable:(NSEntityDescription *)entity { return [@"Z" stringByAppendingString:[[rootOf(entity) name] uppercaseString]]; }

- (NSString *)_apColumn:(NSPropertyDescription *)property {
    NSString *table = [self _apTable:[property entity]];
    NSSet *columns = [_apColumns objectForKey:table];
    NSString *column = [@"Z" stringByAppendingString:[[property name] uppercaseString]];
    if ([columns containsObject:column]) return column;
    // Properties of the same name in different entities of one table get numbered columns.
    for (int suffix = 1; suffix < 10; suffix++) {
        NSString *numbered = [column stringByAppendingFormat:@"%d", suffix];
        if ([columns containsObject:numbered]) return numbered;
    }
    return nil;
}

// The numbers of the entity and its subentities.
- (NSArray *)_apKindNumbers:(NSEntityDescription *)entity {
    NSMutableArray *numbers = [NSMutableArray array];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:entity];
    while ([pending count]) {
        NSEntityDescription *next = [pending lastObject];
        [pending removeLastObject];
        NSNumber *number = [self _apNumberOf:next];
        if (number) [numbers addObject:number];
        [pending addObjectsFromArray:[next subentities]];
    }
    return numbers;
}

- (NSString *)_apKinds:(NSEntityDescription *)entity alias:(int)alias {
    if (![entity superentity]) return @""; // a root entity and its subentities fill the table
    return [NSString stringWithFormat:@" AND t%d.Z_ENT IN (%@)", alias, [[self _apKindNumbers:entity] componentsJoinedByString:@","]];
}

// The join table of a many-to-many relationship: [table, column of this side's objects, column of the destinations].
- (NSArray *)_apJoin:(NSRelationshipDescription *)relationship {
    NSString *key = [NSString stringWithFormat:@"%@.%@", [[relationship entity] name], [relationship name]];
    NSArray *join = [_apJoins objectForKey:key];
    if (join) return [join count] ? join : nil;
    NSRelationshipDescription *inverse = [relationship inverseRelationship];
    NSMutableArray *candidates = [NSMutableArray array];
    [candidates addObject:[NSString stringWithFormat:@"Z_%@%@", [self _apNumberOf:[relationship entity]], [[relationship name] uppercaseString]]];
    if (inverse) [candidates addObject:[NSString stringWithFormat:@"Z_%@%@", [self _apNumberOf:[inverse entity]], [[inverse name] uppercaseString]]];
    join = [NSArray array];
    for (NSString *table in candidates) {
        NSMutableArray *columns = [NSMutableArray array];
        sqlite3_stmt *statement = [self _prepare:[[NSString stringWithFormat:@"PRAGMA table_info(%@)", table] UTF8String]];
        while (statement && sqlite3_step(statement) == SQLITE_ROW) {
            NSString *column = textColumn(statement, 1);
            if (column) [columns addObject:column];
        }
        sqlite3_finalize(statement);
        if ([columns count] != 2) continue;
        // Z_<entity number><NAME>[digits]: the column of the objects a relationship called NAME leads to.
        NSString *(^find)(NSString *) = ^NSString *(NSString *name) {
            for (NSString *column in columns) {
                if (![column hasPrefix:@"Z_"]) continue;
                NSScanner *scanner = [NSScanner scannerWithString:[column substringFromIndex:2]];
                int number;
                if (![scanner scanInt:&number]) continue;
                NSString *rest = [[column substringFromIndex:2] substringFromIndex:[scanner scanLocation]];
                NSString *trimmed = [rest stringByTrimmingCharactersInSet:[NSCharacterSet decimalDigitCharacterSet]];
                if ([trimmed isEqual:name] && [rest hasPrefix:name]) return column;
            }
            return nil;
        };
        NSString *destinationColumn = find([[relationship name] uppercaseString]);
        NSString *sourceColumn = inverse ? find([[inverse name] uppercaseString]) : nil;
        if (destinationColumn && !sourceColumn) sourceColumn = [[columns objectAtIndex:0] isEqual:destinationColumn] ? [columns objectAtIndex:1] : [columns objectAtIndex:0];
        if (sourceColumn && !destinationColumn) destinationColumn = [[columns objectAtIndex:0] isEqual:sourceColumn] ? [columns objectAtIndex:1] : [columns objectAtIndex:0];
        if (!sourceColumn || [sourceColumn isEqual:destinationColumn]) continue;
        join = [NSArray arrayWithObjects:table, sourceColumn, destinationColumn, nil];
        break;
    }
    [_apJoins setObject:join forKey:key];
    return [join count] ? join : nil;
}

// "FROM ... WHERE ..." of the rows (alias t<alias>) a to-many relationship leads to from the row whose Z_PK is source.
- (NSString *)_apLink:(NSRelationshipDescription *)relationship from:(NSString *)source to:(int)alias {
    NSEntityDescription *destination = [relationship destinationEntity];
    NSString *table = [self _apTable:destination];
    NSRelationshipDescription *inverse = [relationship inverseRelationship];
    NSString *kinds = [self _apKinds:destination alias:alias];
    if (inverse && ![inverse isToMany]) {
        NSString *column = [self _apColumn:inverse];
        if (!column) return nil;
        return [NSString stringWithFormat:@"FROM %@ t%d WHERE t%d.%@ = %@%@", table, alias, alias, column, source, kinds];
    }
    NSArray *join = [self _apJoin:relationship];
    if (!join) return nil;
    return [NSString stringWithFormat:@"FROM %@ t%d, %@ j%d WHERE j%d.%@ = %@ AND t%d.Z_PK = j%d.%@%@", table, alias,
            [join objectAtIndex:0], alias, alias, [join objectAtIndex:1], source, alias, alias, [join objectAtIndex:2], kinds];
}

- (NSString *)_apPredicate:(NSPredicate *)predicate query:(APQuery *)query alias:(int)alias entity:(NSEntityDescription *)entity {
    if (!predicate) return @"1";
    NSString *format = [predicate predicateFormat];
    if ([format isEqual:@"TRUEPREDICATE"]) return @"1";
    if ([format isEqual:@"FALSEPREDICATE"]) return @"0";
    if ([predicate isKindOfClass:[NSCompoundPredicate class]]) {
        NSCompoundPredicate *compound = (NSCompoundPredicate *)predicate;
        NSMutableArray *parts = [NSMutableArray array];
        for (NSPredicate *sub in [compound subpredicates]) {
            NSString *part = [self _apPredicate:sub query:query alias:alias entity:entity];
            if (!part) return nil;
            [parts addObject:[NSString stringWithFormat:@"(%@)", part]];
        }
        switch ([compound compoundPredicateType]) {
            case NSNotPredicateType: return [parts count] == 1 ? [NSString stringWithFormat:@"NOT %@", [parts objectAtIndex:0]] : nil;
            case NSAndPredicateType: return [parts count] ? [parts componentsJoinedByString:@" AND "] : @"1";
            case NSOrPredicateType: return [parts count] ? [parts componentsJoinedByString:@" OR "] : @"0";
            default: return nil;
        }
    }
    if (![predicate isKindOfClass:[NSComparisonPredicate class]]) return nil;
    NSComparisonPredicate *comparison = (NSComparisonPredicate *)predicate;
    if ([comparison predicateOperatorType] == NSCustomSelectorPredicateOperatorType) return nil;
    NSPredicateOperatorType type = [comparison predicateOperatorType];
    NSUInteger options = [comparison options];
    NSExpression *left = [comparison leftExpression], *right = [comparison rightExpression];

    // "constant IN toMany" and "constant IN attribute" (for strings: substring) read the other way round.
    if (type == NSInPredicateOperatorType && [left expressionType] == NSConstantValueExpressionType && [right expressionType] != NSConstantValueExpressionType) {
        NSPropertyDescription *last = nil;
        NSUInteger toMany = NSNotFound;
        NSString *value = scalarSQL(query, right, alias, entity, &last, &toMany, NULL, NULL);
        if (value && [last isKindOfClass:[NSAttributeDescription class]])
            return compareSQL(query, value, last, NSContainsPredicateOperatorType, options, [left constantValue]);
        if (value || toMany == NSNotFound) return nil;
        NSExpression *path = [NSExpression expressionForKeyPath:[keyPathOf(right) stringByAppendingString:@".self"]];
        NSComparisonPredicate *any = (NSComparisonPredicate *)[NSComparisonPredicate predicateWithLeftExpression:path rightExpression:left
            modifier:NSAnyPredicateModifier type:NSEqualToPredicateOperatorType options:options];
        return [self _apPredicate:any query:query alias:alias entity:entity];
    }

    BOOL leftConstant = NO, rightConstant = NO;
    id leftValue = nil, rightValue = nil;
    NSPropertyDescription *leftLast = nil, *rightLast = nil;
    NSUInteger leftToMany = NSNotFound, rightToMany = NSNotFound;
    NSString *leftSQL = scalarSQL(query, left, alias, entity, &leftLast, &leftToMany, &leftConstant, &leftValue);
    NSString *rightSQL = scalarSQL(query, right, alias, entity, &rightLast, &rightToMany, &rightConstant, &rightValue);

    // A key path through a to-many relationship: ANY (and the implicit form) is EXISTS, ALL and NONE its negations.
    if (!leftSQL && leftToMany != NSNotFound && rightConstant && [left expressionType] == NSKeyPathExpressionType &&
        isSelfExpression([left operand])) {
        NSArray *keys = [keyPathOf(left) componentsSeparatedByString:@"."];
        NSString *head = [[keys subarrayWithRange:NSMakeRange(0, leftToMany + 1)] componentsJoinedByString:@"."];
        NSString *tail = [[keys subarrayWithRange:NSMakeRange(leftToMany + 1, [keys count] - leftToMany - 1)] componentsJoinedByString:@"."];
        NSPropertyDescription *headLast = nil;
        NSEntityDescription *current = entity;
        int currentAlias = alias;
        NSString *source = nil;
        NSArray *headKeys = [head componentsSeparatedByString:@"."];
        // To-one steps before the to-many relationship.
        NSMutableString *prefixJoins = [NSMutableString string];
        for (NSUInteger index = 0; index + 1 < [headKeys count]; index++) {
            NSRelationshipDescription *step = [[current relationshipsByName] objectForKey:[headKeys objectAtIndex:index]];
            NSString *column = step && ![step isToMany] ? [self _apColumn:step] : nil;
            if (!column) return nil;
            int next = query->nextAlias++;
            [prefixJoins appendFormat:@" AND t%d.Z_PK = t%d.%@", next, currentAlias, column];
            (void)headLast;
            current = [step destinationEntity];
            currentAlias = next;
            // these aliases need their tables
            [prefixJoins insertString:[NSString stringWithFormat:@"|%@ t%d", [self _apTable:current], next] atIndex:0];
        }
        NSRelationshipDescription *relationship = [[current relationshipsByName] objectForKey:[headKeys lastObject]];
        if (![relationship isToMany]) return nil;
        if ([prefixJoins length]) return nil; // kept simple: to-one steps before a to-many one are evaluated in memory
        source = [NSString stringWithFormat:@"t%d.Z_PK", currentAlias];
        int inner = query->nextAlias++;
        NSString *link = [self _apLink:relationship from:source to:inner];
        if (!link) return nil;
        NSPredicate *innerPredicate;
        NSExpression *innerLeft = [tail length] ? [NSExpression expressionForKeyPath:tail] : [NSExpression expressionForEvaluatedObject];
        if ([tail isEqual:@"self"]) innerLeft = [NSExpression expressionForEvaluatedObject];
        innerPredicate = [NSComparisonPredicate predicateWithLeftExpression:innerLeft rightExpression:right modifier:NSDirectPredicateModifier type:type options:options];
        NSString *condition = [self _apPredicate:innerPredicate query:query alias:inner entity:[relationship destinationEntity]];
        if (!condition) return nil;
        switch ([comparison comparisonPredicateModifier]) {
            case NSAllPredicateModifier:
                return [NSString stringWithFormat:@"NOT EXISTS (SELECT 1 %@ AND NOT (%@))", link, condition];
            default:
                return [NSString stringWithFormat:@"EXISTS (SELECT 1 %@ AND (%@))", link, condition];
        }
    }
    if ([comparison comparisonPredicateModifier] != NSDirectPredicateModifier) return nil;
    if (!leftSQL || !rightSQL) return nil;
    if (leftConstant && rightConstant) {
        BOOL result = NO;
        @try { result = [comparison evaluateWithObject:nil]; } @catch (NSException *e) { return nil; }
        return result ? @"1" : @"0";
    }
    if (leftConstant) {
        // constant op value: mirror it.
        if (type == NSInPredicateOperatorType || type >= NSBeginsWithPredicateOperatorType) return nil;
        return compareSQL(query, rightSQL, rightLast, mirrored(type), options, leftValue);
    }
    if (rightConstant) return compareSQL(query, leftSQL, leftLast, type, options, rightValue);
    // Two values of the same row.
    NSString *operator = sqlOperator(type);
    if (!operator || (options & (NSCaseInsensitivePredicateOption | NSDiacriticInsensitivePredicateOption))) return nil;
    return [NSString stringWithFormat:@"%@ %@ %@", leftSQL, operator, rightSQL];
}

static int bindAll(sqlite3_stmt *statement, NSArray *binds, int first) {
    int index = first;
    for (id value in binds) {
        int status;
        if ([value isKindOfClass:[NSString class]]) {
            NSData *text = [value dataUsingEncoding:NSUTF8StringEncoding];
            status = sqlite3_bind_text(statement, index, [text length] ? [text bytes] : "", (int)[text length], SQLITE_TRANSIENT);
        } else if ([value isKindOfClass:[NSData class]]) {
            status = sqlite3_bind_blob(statement, index, [value length] ? [value bytes] : "", (int)[value length], SQLITE_TRANSIENT);
        } else {
            const char *kind = [value objCType];
            if (kind && (kind[0] == 'f' || kind[0] == 'd')) status = sqlite3_bind_double(statement, index, [value doubleValue]);
            else status = sqlite3_bind_int64(statement, index, [value longLongValue]);
        }
        if (status != SQLITE_OK) return status;
        index++;
    }
    return SQLITE_OK;
}

- (NSManagedObjectID *)_apObjectIDForNumber:(NSNumber *)entityNumber key:(long long)key fallback:(NSEntityDescription *)fallback {
    NSEntityDescription *entity = [_apEntities objectForKey:entityNumber] ?: fallback;
    if (!entity) return nil;
    return [self objectIDForEntity:entity referenceObject:[NSNumber numberWithLongLong:key]];
}

// The IDs of the objects of the entity (and its subentities) the predicate selects, in the order of the sort
// descriptors. *complete tells whether the predicate and sort order were applied (else the caller filters/sorts).
- (NSArray *)_appleObjectIDsForEntity:(NSEntityDescription *)entity predicate:(NSPredicate *)predicate
                      sortDescriptors:(NSArray *)sortDescriptors offset:(NSUInteger)offset limit:(NSUInteger)limit
                       predicateDone:(BOOL *)predicateDone sortDone:(BOOL *)sortDone {
    @synchronized(self) {
        APQuery query = { self, [NSMutableArray array], 1, [NSMutableDictionary dictionary] };
        NSString *condition = [self _apPredicate:predicate query:&query alias:0 entity:entity];
        *predicateDone = condition != nil;
        if (!condition) { [query.binds removeAllObjects]; condition = @"1"; }
        NSMutableArray *orders = [NSMutableArray array];
        BOOL sorted = YES;
        for (NSSortDescriptor *descriptor in sortDescriptors) {
            NSPropertyDescription *last = nil;
            NSUInteger toMany = NSNotFound;
            NSMutableArray *saved = [[query.binds mutableCopy] autorelease];
            NSString *key = [descriptor key];
            NSString *expression = key ? pathSQL(&query, [key componentsSeparatedByString:@"."], 0, 0, entity, &last, &toMany) : nil;
            SEL selector = [descriptor selector];
            NSString *collate = @"";
            if (selector == @selector(caseInsensitiveCompare:)) collate = @" COLLATE NOCASE";
            else if (selector != @selector(compare:)) expression = nil;
            if (![last isKindOfClass:[NSAttributeDescription class]] || [query.binds count] != [saved count]) expression = nil;
            if (!expression) { sorted = NO; break; }
            [orders addObject:[NSString stringWithFormat:@"%@%@ %@", expression, collate, [descriptor ascending] ? @"ASC" : @"DESC"]];
        }
        *sortDone = sorted && *predicateDone;
        NSMutableString *sql = [NSMutableString stringWithFormat:@"SELECT t0.Z_PK, t0.Z_ENT FROM %@ t0 WHERE (%@)%@",
                                [self _apTable:entity], condition, [self _apKinds:entity alias:0]];
        if (*sortDone && [orders count]) [sql appendFormat:@" ORDER BY %@", [orders componentsJoinedByString:@", "]];
        if (*sortDone && (limit || offset)) [sql appendFormat:@" LIMIT %lld OFFSET %llu", limit ? (long long)limit : -1LL, (unsigned long long)offset];
        sqlite3_stmt *statement = [self _prepare:[sql UTF8String]];
        if (getenv("LB_TRACE_COREDATA_SQL")) fprintf(stderr, "LB_COREDATA_SQL %s%s\n", [sql UTF8String], statement ? "" : " (prepare failed)");
        if (!statement) {
            if (getenv("LB_TRACE_COREDATA")) fprintf(stderr, "LB_COREDATA SQL failed: %s: %s\n", [sql UTF8String], sqlite3_errmsg(_database));
            if (!predicate && ![sortDescriptors count] && !limit && !offset) return nil;
            // The whole entity, filtered and sorted in memory instead.
            BOOL ignored;
            NSArray *all = [self _appleObjectIDsForEntity:entity predicate:nil sortDescriptors:nil offset:0 limit:0 predicateDone:&ignored sortDone:&ignored];
            *predicateDone = predicate == nil;
            *sortDone = NO;
            return all;
        }
        NSMutableArray *result = [NSMutableArray array];
        if (bindAll(statement, query.binds, 1) == SQLITE_OK) {
            while (sqlite3_step(statement) == SQLITE_ROW) {
                NSManagedObjectID *objectID = [self _apObjectIDForNumber:[NSNumber numberWithInt:sqlite3_column_int(statement, 1)]
                                                                    key:sqlite3_column_int64(statement, 0) fallback:entity];
                if (objectID) [result addObject:objectID];
            }
        }
        sqlite3_finalize(statement);
        return result;
    }
}

// The object of the entity whose attributes have these values (none of them nil); what a batch insert asks for each of its rows. *known is NO when
// that cannot be told from the columns alone.
- (NSManagedObjectID *)_appleObjectIDForEntity:(NSEntityDescription *)entity keys:(NSArray *)keys values:(NSArray *)values known:(BOOL *)known {
    @synchronized(self) {
        NSMutableArray *parts = [NSMutableArray array];
        NSDictionary *attributes = [entity attributesByName];
        *known = NO;
        for (NSString *key in keys) {
            NSString *column = [attributes objectForKey:key] ? [self _apColumn:[attributes objectForKey:key]] : nil;
            if (!column) return nil;
            [parts addObject:[NSString stringWithFormat:@"t0.%@=?", column]];
        }
        NSString *sql = [NSString stringWithFormat:@"SELECT t0.Z_PK, t0.Z_ENT FROM %@ t0 WHERE %@%@ LIMIT 1", [self _apTable:entity], [parts componentsJoinedByString:@" AND "], [self _apKinds:entity alias:0]];
        sqlite3_stmt *statement = [self _apStatement:sql];
        if (!statement) return nil;
        BOOL bound = YES;
        NSManagedObjectID *found = nil;
        for (NSUInteger i = 0; i < [keys count] && bound; i++) bound = bindAttribute(statement, (int)i + 1, [values objectAtIndex:i], [attributes objectForKey:[keys objectAtIndex:i]]);
        if (bound) {
            const int state = sqlite3_step(statement);
            *known = state == SQLITE_ROW || state == SQLITE_DONE;
            if (state == SQLITE_ROW)
                found = [self _apObjectIDForNumber:[NSNumber numberWithInt:sqlite3_column_int(statement, 1)] key:sqlite3_column_int64(statement, 0) fallback:entity];
        }
        [self _apDone:statement of:sql];
        return found;
    }
}

- (NSUInteger)_appleCountForEntity:(NSEntityDescription *)entity predicate:(NSPredicate *)predicate {
    @synchronized(self) {
        APQuery query = { self, [NSMutableArray array], 1, [NSMutableDictionary dictionary] };
        NSString *condition = [self _apPredicate:predicate query:&query alias:0 entity:entity];
        if (!condition) return NSNotFound;
        NSString *sql = [NSString stringWithFormat:@"SELECT COUNT(*) FROM %@ t0 WHERE (%@)%@", [self _apTable:entity], condition, [self _apKinds:entity alias:0]];
        sqlite3_stmt *statement = [self _prepare:[sql UTF8String]];
        NSUInteger count = NSNotFound;
        if (statement && bindAll(statement, query.binds, 1) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW) count = (NSUInteger)sqlite3_column_int64(statement, 0);
        sqlite3_finalize(statement);
        return count;
    }
}

// A statement for the text: a kept one inside -_appleTogether:, else a new one. -_apDone: takes it back.
- (sqlite3_stmt *)_apStatement:(NSString *)sql {
    NSValue *kept = _apTogether ? [_apKept objectForKey:sql] : nil;
    if (!kept) return [self _prepare:[sql UTF8String]];
    sqlite3_stmt *statement = [kept pointerValue];
    [_apKept removeObjectForKey:sql];
    return statement;
}

- (void)_apDone:(sqlite3_stmt *)statement of:(NSString *)sql {
    if (!statement) return;
    if (!_apTogether || [_apKept objectForKey:sql]) { sqlite3_finalize(statement); return; }
    sqlite3_reset(statement);
    sqlite3_clear_bindings(statement);
    if (!_apKept) _apKept = [[NSMutableDictionary alloc] init];
    [_apKept setObject:[NSValue valueWithPointer:statement] forKey:sql];
}

- (void)_apFinalizeKept {
    for (NSValue *kept in [_apKept allValues]) sqlite3_finalize([kept pointerValue]);
    [_apKept removeAllObjects];
}

- (void)_appleTogether:(void (^)(void))work {
    @synchronized(self) {
        const BOOL own = !_apTogether && sqlite3_get_autocommit(_database) && [self _execute:"BEGIN"];
        _apTogether++;
        @try { work(); }
        @finally {
            if (--_apTogether == 0) [self _apFinalizeKept];
            if (own) [self _execute:"COMMIT"];
        }
    }
}

// What is read and written of an entity's own row: the properties that have a column, the text of the statements, and the
// to-many relationships with the text that selects their members.
- (NSDictionary *)_apPlan:(NSEntityDescription *)entity {
    NSDictionary *plan = [_apPlans objectForKey:[entity name]];
    if (plan) return plan;
    NSMutableArray *properties = [NSMutableArray array], *columns = [NSMutableArray array], *marks = [NSMutableArray arrayWithObjects:@"?", @"?", @"?", nil], *sets = [NSMutableArray array], *members = [NSMutableArray array];
    for (NSPropertyDescription *property in [entity properties]) {
        if ([property isTransient]) continue;
        if ([property isKindOfClass:[NSRelationshipDescription class]] && [(NSRelationshipDescription *)property isToMany]) continue;
        if (![property isKindOfClass:[NSAttributeDescription class]] && ![property isKindOfClass:[NSRelationshipDescription class]]) continue;
        NSString *column = [self _apColumn:property];
        if (!column) continue;
        [properties addObject:property];
        [columns addObject:column];
        [marks addObject:@"?"];
        [sets addObject:[column stringByAppendingString:@"=?"]];
    }
    [sets addObject:@"Z_OPT=Z_OPT+1"];
    for (NSRelationshipDescription *relationship in [[entity relationshipsByName] allValues]) {
        if (![relationship isToMany] || [relationship isTransient]) continue;
        NSString *link = [self _apLink:relationship from:@"?" to:1];
        if (link) [members addObject:[NSArray arrayWithObjects:relationship, [NSString stringWithFormat:@"SELECT t1.Z_PK, t1.Z_ENT %@", link], nil]];
    }
    NSString *table = [self _apTable:entity], *list = [columns componentsJoinedByString:@","], *comma = [columns count] ? @"," : @"";
    NSString *update = [NSString stringWithFormat:@"UPDATE %@ SET %@ WHERE Z_PK=?", table, [sets componentsJoinedByString:@","]];
    plan = [NSDictionary dictionaryWithObjectsAndKeys:properties, @"properties", members, @"members",
            [NSString stringWithFormat:@"SELECT Z_ENT,Z_OPT%@%@ FROM %@ WHERE Z_PK=?", comma, list, table], @"select",
            [NSString stringWithFormat:@"INSERT INTO %@ (Z_PK,Z_ENT,Z_OPT%@%@) VALUES (%@)", table, comma, list, [marks componentsJoinedByString:@","]], @"insert",
            update, @"update", [update stringByAppendingString:@" AND Z_OPT=?"], @"updateChecked", nil];
    if (!_apPlans) _apPlans = [[NSMutableDictionary alloc] init];
    [_apPlans setObject:plan forKey:[entity name]];
    return plan;
}

// Reads one row into a cache node: attribute values, to-one destinations and to-many sets as nodes
// that only carry an object ID (their own rows are read when needed).
- (NSAtomicStoreCacheNode *)_appleNodeForObjectID:(NSManagedObjectID *)objectID {
    @synchronized(self) {
        NSAtomicStoreCacheNode *node = [_apNodes objectForKey:objectID];
        if (node) return node;
        if ([objectID persistentStore] != self || [objectID isTemporaryID]) return nil;
        NSEntityDescription *entity = [objectID entity];
        long long key = [[objectID referenceObject] longLongValue];
        NSDictionary *plan = [self _apPlan:entity];
        NSArray *properties = [plan objectForKey:@"properties"];
        NSString *sql = [plan objectForKey:@"select"];
        sqlite3_stmt *statement = [self _apStatement:sql];
        if (!statement) return nil;
        sqlite3_bind_int64(statement, 1, key);
        if (sqlite3_step(statement) != SQLITE_ROW) { [self _apDone:statement of:sql]; return nil; }
        NSMutableDictionary *cache = [NSMutableDictionary dictionary];
        long long opt = sqlite3_column_int64(statement, 1);
        NSMutableArray *toOnes = [NSMutableArray array];
        for (NSUInteger index = 0; index < [properties count]; index++) {
            NSPropertyDescription *property = [properties objectAtIndex:index];
            int column = (int)index + 2;
            if ([property isKindOfClass:[NSAttributeDescription class]]) {
                id value = attributeValue(statement, column, (NSAttributeDescription *)property);
                if (value) [cache setObject:value forKey:[property name]];
            } else if (sqlite3_column_type(statement, column) != SQLITE_NULL) {
                [toOnes addObject:[NSArray arrayWithObjects:property, [NSNumber numberWithLongLong:sqlite3_column_int64(statement, column)], nil]];
            }
        }
        [self _apDone:statement of:sql];
        for (NSArray *toOne in toOnes) {
            NSRelationshipDescription *relationship = [toOne objectAtIndex:0];
            NSEntityDescription *destination = [relationship destinationEntity];
            long long target = [[toOne objectAtIndex:1] longLongValue];
            NSEntityDescription *targetEntity = destination;
            if ([[destination subentities] count]) {
                NSString *kindText = [NSString stringWithFormat:@"SELECT Z_ENT FROM %@ WHERE Z_PK=?", [self _apTable:destination]];
                sqlite3_stmt *kind = [self _apStatement:kindText];
                if (kind) {
                    sqlite3_bind_int64(kind, 1, target);
                    if (sqlite3_step(kind) == SQLITE_ROW) targetEntity = [_apEntities objectForKey:[NSNumber numberWithInt:sqlite3_column_int(kind, 0)]] ?: destination;
                    [self _apDone:kind of:kindText];
                }
            }
            NSManagedObjectID *targetID = [self objectIDForEntity:targetEntity referenceObject:[NSNumber numberWithLongLong:target]];
            [cache setObject:[[[NSAtomicStoreCacheNode alloc] initWithObjectID:targetID] autorelease] forKey:[relationship name]];
        }
        for (NSArray *toMany in [plan objectForKey:@"members"]) {
            NSRelationshipDescription *relationship = [toMany objectAtIndex:0];
            NSString *text = [toMany objectAtIndex:1];
            sqlite3_stmt *members = [self _apStatement:text];
            if (!members) continue;
            sqlite3_bind_int64(members, 1, key);
            NSMutableSet *set = [NSMutableSet set];
            while (sqlite3_step(members) == SQLITE_ROW) {
                NSManagedObjectID *memberID = [self _apObjectIDForNumber:[NSNumber numberWithInt:sqlite3_column_int(members, 1)]
                                                                    key:sqlite3_column_int64(members, 0) fallback:[relationship destinationEntity]];
                if (memberID) [set addObject:[[[NSAtomicStoreCacheNode alloc] initWithObjectID:memberID] autorelease]];
            }
            [self _apDone:members of:text];
            [cache setObject:set forKey:[relationship name]];
        }
        node = [[[NSAtomicStoreCacheNode alloc] initWithObjectID:objectID] autorelease];
        [node setPropertyCache:cache];
        [_apNodes setObject:node forKey:objectID];
        [_apOpts setObject:[NSNumber numberWithLongLong:opt] forKey:objectID];
        return node;
    }
}

- (long long)_appleVersionForObjectID:(NSManagedObjectID *)objectID {
    @synchronized(self) {
        NSNumber *opt = [_apOpts objectForKey:objectID];
        if (opt) return [opt longLongValue];
        sqlite3_stmt *statement = [self _prepare:[[NSString stringWithFormat:@"SELECT Z_OPT FROM %@ WHERE Z_PK=?", [self _apTable:[objectID entity]]] UTF8String]];
        long long version = -1;
        if (statement) {
            sqlite3_bind_int64(statement, 1, [[objectID referenceObject] longLongValue]);
            if (sqlite3_step(statement) == SQLITE_ROW) version = sqlite3_column_int64(statement, 0);
        }
        sqlite3_finalize(statement);
        return version;
    }
}

- (id)_appleNewReferenceObject:(NSManagedObject *)object {
    @synchronized(self) {
        NSString *root = [rootOf([object entity]) name];
        long long next = [[_apMax objectForKey:root] longLongValue] + 1;
        [_apMax setObject:[NSNumber numberWithLongLong:next] forKey:root];
        return [[NSNumber numberWithLongLong:next] retain];
    }
}

- (BOOL)_apWriteObject:(NSManagedObject *)object inserted:(BOOL)inserted checkVersion:(BOOL)checkVersion {
    NSEntityDescription *entity = [object entity];
    NSDictionary *plan = [self _apPlan:entity];
    NSArray *properties = [plan objectForKey:@"properties"];
    long long key = [[[object objectID] referenceObject] longLongValue];
    NSString *sql = [plan objectForKey:inserted ? @"insert" : checkVersion ? @"updateChecked" : @"update"];
    sqlite3_stmt *statement = [self _apStatement:sql];
    if (!statement) return NO;
    int index = 1;
    if (inserted) {
        sqlite3_bind_int64(statement, index++, key);
        sqlite3_bind_int(statement, index++, [[self _apNumberOf:entity] intValue]);
        sqlite3_bind_int(statement, index++, 1);
    }
    BOOL success = YES;
    for (NSPropertyDescription *property in properties) {
        id value = [object _lbPrimitiveValueForKey:[property name]];
        if ([property isKindOfClass:[NSAttributeDescription class]]) {
            success = bindAttribute(statement, index++, value, (NSAttributeDescription *)property);
        } else {
            if ([value isKindOfClass:[NSManagedObject class]]) value = [value objectID];
            if ([value isKindOfClass:[NSManagedObjectID class]] && ![value isTemporaryID] && [value persistentStore] == self)
                success = sqlite3_bind_int64(statement, index++, [[value referenceObject] longLongValue]) == SQLITE_OK;
            else if (!value) success = sqlite3_bind_null(statement, index++) == SQLITE_OK;
            else success = NO;
        }
        if (!success) break;
    }
    if (success && !inserted) {
        sqlite3_bind_int64(statement, index++, key);
        if (checkVersion) sqlite3_bind_int64(statement, index++, [object _storeVersion]);
    }
    success = success && sqlite3_step(statement) == SQLITE_DONE && sqlite3_changes(_database) == 1;
    [self _apDone:statement of:sql];
    if (!success) {
        if (getenv("LB_TRACE_COREDATA")) {
            fprintf(stderr, "LB_COREDATA Apple store write failed: %s: %s\n", [sql UTF8String], sqlite3_errmsg(_database));
            for (NSPropertyDescription *property in properties) fprintf(stderr, "LB_COREDATA   %s = %s\n", [[property name] UTF8String], [[[object _lbPrimitiveValueForKey:[property name]] description] UTF8String]);
        }
        return NO;
    }
    // Many-to-many relationships: the rows of this object's side are rewritten.
    for (NSRelationshipDescription *relationship in [[entity relationshipsByName] allValues]) {
        if (![relationship isToMany] || [relationship isTransient]) continue;
        NSRelationshipDescription *inverse = [relationship inverseRelationship];
        if (inverse && ![inverse isToMany]) continue;
        if (!inserted && ![[object changedValues] objectForKey:[relationship name]]) continue;
        NSArray *join = [self _apJoin:relationship];
        if (!join) return NO;
        sqlite3_stmt *clear = [self _prepare:[[NSString stringWithFormat:@"DELETE FROM %@ WHERE %@=?", [join objectAtIndex:0], [join objectAtIndex:1]] UTF8String]];
        success = clear && sqlite3_bind_int64(clear, 1, key) == SQLITE_OK && sqlite3_step(clear) == SQLITE_DONE;
        sqlite3_finalize(clear);
        if (!success) return NO;
        for (id member in [object _lbPrimitiveValueForKey:[relationship name]]) {
            NSManagedObjectID *memberID = [member isKindOfClass:[NSManagedObject class]] ? [member objectID] : member;
            if (![memberID isKindOfClass:[NSManagedObjectID class]] || [memberID isTemporaryID] || [memberID persistentStore] != self) return NO;
            sqlite3_stmt *add = [self _prepare:[[NSString stringWithFormat:@"INSERT OR IGNORE INTO %@ (%@,%@) VALUES (?,?)", [join objectAtIndex:0],
                                                 [join objectAtIndex:1], [join objectAtIndex:2]] UTF8String]];
            success = add && sqlite3_bind_int64(add, 1, key) == SQLITE_OK && sqlite3_bind_int64(add, 2, [[memberID referenceObject] longLongValue]) == SQLITE_OK &&
                sqlite3_step(add) == SQLITE_DONE;
            sqlite3_finalize(add);
            if (!success) return NO;
        }
    }
    return YES;
}

- (BOOL)_appleCommitInserted:(NSSet *)inserted updated:(NSSet *)updated deleted:(NSSet *)deleted error:(NSError **)error {
    @synchronized(self) {
        if (_isReadOnly || ![self _execute:"BEGIN IMMEDIATE"]) return AP_ERROR(error, NSPersistentStoreSaveError);
        BOOL success = YES;
        _apTogether++;
        for (NSManagedObject *object in inserted) {
            if ([deleted containsObject:object]) continue;
            if (success) success = [self _apWriteObject:object inserted:YES checkVersion:NO];
        }
        for (NSManagedObject *object in updated) {
            if ([inserted containsObject:object] || [deleted containsObject:object]) continue;
            BOOL check = [[object managedObjectContext] mergePolicy] == NSErrorMergePolicy;
            if (success) success = [self _apWriteObject:object inserted:NO checkVersion:check];
        }
        for (NSManagedObject *object in deleted) {
            if ([inserted containsObject:object] || !success) continue;
            NSEntityDescription *entity = [object entity];
            long long key = [[[object objectID] referenceObject] longLongValue];
            sqlite3_stmt *statement = [self _prepare:[[NSString stringWithFormat:@"DELETE FROM %@ WHERE Z_PK=?", [self _apTable:entity]] UTF8String]];
            success = statement && sqlite3_bind_int64(statement, 1, key) == SQLITE_OK && sqlite3_step(statement) == SQLITE_DONE;
            sqlite3_finalize(statement);
            for (NSRelationshipDescription *relationship in [[entity relationshipsByName] allValues]) {
                if (!success) break;
                NSRelationshipDescription *inverse = [relationship inverseRelationship];
                if (![relationship isToMany] || (inverse && ![inverse isToMany])) continue;
                NSArray *join = [self _apJoin:relationship];
                if (!join) continue;
                statement = [self _prepare:[[NSString stringWithFormat:@"DELETE FROM %@ WHERE %@=?", [join objectAtIndex:0], [join objectAtIndex:1]] UTF8String]];
                success = statement && sqlite3_bind_int64(statement, 1, key) == SQLITE_OK && sqlite3_step(statement) == SQLITE_DONE;
                sqlite3_finalize(statement);
            }
        }
        for (NSString *name in _apMax) {
            if (!success) break;
            sqlite3_stmt *statement = [self _prepare:"UPDATE Z_PRIMARYKEY SET Z_MAX=? WHERE Z_NAME=? AND Z_MAX<?"];
            NSData *text = [name dataUsingEncoding:NSUTF8StringEncoding];
            long long max = [[_apMax objectForKey:name] longLongValue];
            success = statement && sqlite3_bind_int64(statement, 1, max) == SQLITE_OK &&
                sqlite3_bind_text(statement, 2, [text bytes], (int)[text length], SQLITE_TRANSIENT) == SQLITE_OK &&
                sqlite3_bind_int64(statement, 3, max) == SQLITE_OK && sqlite3_step(statement) == SQLITE_DONE;
            sqlite3_finalize(statement);
        }
        NSDictionary *metadata = [self metadata];
        if (success && metadata && ![metadata isEqual:_apStoredMetadata]) {
            NSMutableDictionary *stored = [NSMutableDictionary dictionaryWithDictionary:metadata];
            [stored removeObjectForKey:NSStoreUUIDKey];
            NSData *plist = [NSPropertyListSerialization dataWithPropertyList:stored format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
            sqlite3_stmt *statement = plist ? [self _prepare:"UPDATE Z_METADATA SET Z_PLIST=?"] : NULL;
            success = statement && sqlite3_bind_blob(statement, 1, [plist bytes], (int)[plist length], SQLITE_TRANSIENT) == SQLITE_OK && sqlite3_step(statement) == SQLITE_DONE;
            sqlite3_finalize(statement);
            if (success) { [_apStoredMetadata release]; _apStoredMetadata = [metadata copy]; }
        }
        if (--_apTogether == 0) [self _apFinalizeKept];
        if (!success || ![self _execute:"COMMIT"]) {
            [self _execute:"ROLLBACK"];
            return AP_ERROR(error, NSPersistentStoreSaveError);
        }
        // Rows and the members of to-many relationships may have changed: read them again when needed.
        [_apNodes removeAllObjects];
        [_apOpts removeAllObjects];
        return YES;
    }
}

// The uniqueness constraints of an entity as the store keeps them: its unique indexes "Z_<Entity>_UNIQUE_..."
// (one array of attribute names per index).
- (NSArray *)_appleUniquenessConstraintsForEntity:(NSEntityDescription *)entity {
    @synchronized(self) {
        NSMutableArray *constraints = [NSMutableArray array];
        NSString *prefix = [NSString stringWithFormat:@"Z_%@_UNIQUE_", [entity name]];
        NSString *table = [self _apTable:entity];
        sqlite3_stmt *indexes = [self _prepare:"SELECT name FROM sqlite_master WHERE type='index' AND tbl_name=?"];
        NSData *tableText = [table dataUsingEncoding:NSUTF8StringEncoding];
        if (indexes) sqlite3_bind_text(indexes, 1, [tableText bytes], (int)[tableText length], SQLITE_TRANSIENT);
        NSMutableArray *names = [NSMutableArray array];
        while (indexes && sqlite3_step(indexes) == SQLITE_ROW) {
            NSString *name = textColumn(indexes, 0);
            if ([name hasPrefix:prefix]) [names addObject:name];
        }
        sqlite3_finalize(indexes);
        NSMutableDictionary *byColumn = [NSMutableDictionary dictionary];
        for (NSAttributeDescription *attribute in [[entity attributesByName] allValues]) {
            NSString *column = [self _apColumn:attribute];
            if (column) [byColumn setObject:[attribute name] forKey:column];
        }
        for (NSString *name in names) {
            NSMutableArray *keys = [NSMutableArray array];
            sqlite3_stmt *info = [self _prepare:[[NSString stringWithFormat:@"PRAGMA index_info(%@)", name] UTF8String]];
            while (info && sqlite3_step(info) == SQLITE_ROW) {
                NSString *key = [byColumn objectForKey:textColumn(info, 2)];
                if (key) [keys addObject:key]; else { [keys removeAllObjects]; break; }
            }
            sqlite3_finalize(info);
            if ([keys count]) [constraints addObject:keys];
        }
        return constraints;
    }
}

- (void)_appleReleaseState {
    [_apEntityNumbers release]; [_apEntities release]; [_apMax release]; [_apColumns release];
    [_apNodes release]; [_apOpts release]; [_apJoins release]; [_apStoredMetadata release]; [_apPlans release]; [_apKept release];
}

@end
