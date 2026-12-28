// Resolve the length-delimited representation kept by Core Data clients.
// The existing coordinator owns store matching and object ID uniquing.
#import <Foundation/Foundation.h>
#import <CoreData/CoreData.h>
#include <string.h>

@implementation NSPersistentStoreCoordinator (LBObjectIDBytes)
- (NSManagedObjectID *)managedObjectIDFromUTF8String:(const char *)bytes
                                              length:(NSUInteger)length {
    if (!bytes || !length) return nil;
    if (bytes[length - 1] == 0) --length;
    if (!length || memchr(bytes, 0, length)) return nil;
    NSString *text = [[NSString alloc] initWithBytes:bytes length:length
                                           encoding:NSUTF8StringEncoding];
    if (!text) return nil;
    NSURL *url = [NSURL URLWithString:text];
    [text release];
    if (![[url scheme] isEqualToString:@"x-coredata"] || ![[url host] length]) return nil;
    NSString *name = [[[url path] stringByDeletingLastPathComponent] lastPathComponent];
    if (![[[self managedObjectModel] entitiesByName] objectForKey:name]) return nil;
    return [self managedObjectIDForURIRepresentation:url];
}
@end
