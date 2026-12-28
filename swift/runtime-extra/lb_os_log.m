// LogicBridge: the Objective-C class behind os_log_t for the Swift `os` overlay (libswiftos.dylib).
#import <objc/NSObject.h>
#include <stdlib.h>
#include <string.h>
@interface OS_os_log : NSObject { const char *_subsystem, *_category; uintptr_t _disabled; } // layout shared with the host OsLog
@end
@implementation OS_os_log
- (void)lb_configureSubsystem:(const char *)subsystem category:(const char *)category
{
    _subsystem = strdup(subsystem ? subsystem : ""); _category = strdup(category ? category : "");
}
- (void)lb_disable { _disabled = YES; }
- (BOOL)lb_enabled { return !_disabled; }
// os_log objects are immortal (as on macOS): the host's os_log_create hands out instances of this class too.
- (instancetype)retain { return self; }
- (oneway void)release { }
- (instancetype)autorelease { return self; }
- (NSUInteger)retainCount { return (NSUInteger)-1; }
@end
