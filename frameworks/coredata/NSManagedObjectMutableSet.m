#import "NSManagedObjectMutableSet.h"
#import <CoreData/NSManagedObject.h>
#import <CoreData/NSManagedObjectContext.h>
#import <Foundation/NSRaise.h>

@interface NSManagedObject (LBModelled)
- _lbModelledValueForKey: (NSString *) key;
- (void) _lbSetModelledValue: value forKey: (NSString *) key;
@end

@implementation NSManagedObjectMutableSet

- initWithManagedObject: (NSManagedObject *) object key: (NSString *) key {
    _object = [object retain];
    _key = [key copy];
    return self;
}

- (void) dealloc {
    [_object release];
    [_key release];
    [super dealloc];
}

- (NSUInteger) count {
    return [[_object _lbModelledValueForKey: _key] count];
}

- member: object {
    return [[_object _lbModelledValueForKey: _key] member:object];
}

- (NSEnumerator *) objectEnumerator {
    return [[_object _lbModelledValueForKey: _key] objectEnumerator];
}

- (void) addObject: object {
    NSMutableSet *set = [NSMutableSet setWithSet: [_object _lbModelledValueForKey: _key]];

    [set addObject: object];

    [_object _lbSetModelledValue: set forKey: _key];
}

- (void) removeObject: object {
    NSMutableSet *set = [NSMutableSet setWithSet: [_object _lbModelledValueForKey: _key]];

    [set removeObject: object];

    [_object _lbSetModelledValue: set forKey: _key];
}

@end
