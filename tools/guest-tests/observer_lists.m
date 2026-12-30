// Observer lists (key-value observing) of objects that go while they are still observed, of paths, of classes that keep the list or tell of changes themselves.
// Every case prints "PT ok" when no list is left and every observer was told exactly as often as expected. Compiled alone it shows the behaviour of the library as
// it is; compiled together with companion/kvo_dealloc.m it shows the corrected one.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdio.h>
static int infos, entries, told; static IMP oi, oe, ii;
static void di(id s, SEL c) { infos--; ((void (*)(id, SEL)) oi)(s, c); }
static void de(id s, SEL c) { entries--; ((void (*)(id, SEL)) oe)(s, c); }
static id mi(id s, SEL c) { infos++; return ((id (*)(id, SEL)) ii)(s, c); }
@interface T : NSObject { id a, b; T *next; } @property(retain) id a, b; @property(retain) T *next; @end
@implementation T @synthesize a, b, next;
+ (NSSet *) keyPathsForValuesAffectingBoth { return [NSSet setWithObjects:@"a", @"b", nil]; }
- (id) both { return a ? a : b; }
- (void) dealloc { [a release]; [b release]; [next release]; [super dealloc]; } @end
@interface S : T { void *info; } @end @implementation S - (void *) observationInfo { return info; } - (void) setObservationInfo:(void *) v { info = v; } @end
@interface H : T @end @implementation H + (BOOL) automaticallyNotifiesObserversForKey:(NSString *) k { return NO; } @end
@interface HS : S @end @implementation HS + (BOOL) automaticallyNotifiesObserversForKey:(NSString *) k { return NO; } @end
@interface Obs : NSObject @end @implementation Obs
- (void) observeValueForKeyPath:(NSString *) k ofObject:(id) o change:(NSDictionary *) c context:(void *) x { told++; } @end
static void say(const char *what, int want) { printf("PT %s %s: lists left %d, told %d (expected %d)\n", infos == 0 && told == want ? "ok" : "BAD", what, infos, told, want); fflush(stdout); infos = told = 0; }
int main(void) {
  NSAutoreleasePool *p = [NSAutoreleasePool new]; Class I = objc_getClass("NSKeyValueObservationInfo"), E = objc_getClass("NSKeyValueObservance");
  Method m = class_getInstanceMethod(I, @selector(dealloc)); oi = method_setImplementation(m, (IMP) di); m = class_getInstanceMethod(E, @selector(dealloc)); oe = method_setImplementation(m, (IMP) de); m = class_getInstanceMethod(I, @selector(init)); ii = method_setImplementation(m, (IMP) mi);
  Obs *x = [Obs new], *y = [Obs new];
  for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [T new]; [t addObserver:x forKeyPath:@"a" options:0 context:0]; [t addObserver:x forKeyPath:@"b" options:0 context:0]; [t addObserver:y forKeyPath:@"a" options:0 context:0]; t.a = @"1"; [t removeObserver:x forKeyPath:@"a"]; t.a = @"2"; [t removeObserver:x forKeyPath:@"b"]; [t removeObserver:y forKeyPath:@"a"]; t.a = @"3"; [t release]; [q drain]; }
  say("added and removed", 1500);
  for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [T new]; for (int k = 0; k < 4; k++) { [t addObserver:x forKeyPath:@"a" options:0 context:0]; [t removeObserver:x forKeyPath:@"a"]; } [t addObserver:x forKeyPath:@"b" options:0 context:0]; t.b = @"1"; [t removeObserver:x forKeyPath:@"b"]; [t release]; [q drain]; }
  say("in turns", 500);
  for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [T new]; [t addObserver:x forKeyPath:@"both" options:0 context:0]; [t addObserver:x forKeyPath:@"a" options:0 context:0]; t.b = @"1"; [t release]; [q drain]; }
  say("object goes while observed, keys behind keys", 500);
  for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [T new], *n = [T new]; t.next = n; [t addObserver:x forKeyPath:@"next.a" options:0 context:0]; [n addObserver:y forKeyPath:@"b" options:0 context:0]; n.a = @"1"; n.b = @"2"; [t removeObserver:x forKeyPath:@"next.a"]; n.a = @"3"; [n removeObserver:y forKeyPath:@"b"]; [t release]; [n release]; [q drain]; }
  say("path, removed", 1000);
  for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [S new]; [t addObserver:x forKeyPath:@"both" options:0 context:0]; [t addObserver:x forKeyPath:@"a" options:0 context:0]; t.b = @"1"; [t release]; [q drain]; }
  say("object with a list of its own goes while observed", 500);
  for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [S new]; [t addObserver:x forKeyPath:@"a" options:0 context:0]; [t addObserver:x forKeyPath:@"b" options:0 context:0]; [t addObserver:y forKeyPath:@"a" options:0 context:0]; t.a = @"1"; [t removeObserver:x forKeyPath:@"a"]; t.a = @"2"; [t removeObserver:x forKeyPath:@"b"]; [t removeObserver:y forKeyPath:@"a"]; t.a = @"3"; [t release]; [q drain]; }
  say("object with a list of its own, added and removed", 1500);
  for (int c = 0; c < 2; c++) { Class C = c ? [HS class] : [H class];
    for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [C new]; for (int k = 0; k < 3; k++) { [t addObserver:x forKeyPath:@"a" options:0 context:0]; [t addObserver:y forKeyPath:@"b" options:0 context:0]; if (k < 2) { [t removeObserver:x forKeyPath:@"a"]; if (k) [t removeObserver:y forKeyPath:@"b"]; else [t removeObserver:y forKeyPath:@"b"]; } } [t willChangeValueForKey:@"a"]; t.a = @"1"; [t didChangeValueForKey:@"a"]; t.b = @"1"; [t release]; [q drain]; }
    say(c ? "tells by itself, own list, goes while observed" : "tells by itself, goes while observed", 500);
    for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [C new]; [t addObserver:x forKeyPath:@"a" options:0 context:0]; [t addObserver:y forKeyPath:@"a" options:0 context:0]; [t willChangeValueForKey:@"a"]; t.a = @"1"; [t didChangeValueForKey:@"a"]; [t removeObserver:x forKeyPath:@"a"]; [t removeObserver:y forKeyPath:@"a"]; [t release]; [q drain]; }
    say(c ? "tells by itself, own list, removed" : "tells by itself, removed", 1000);
    for (int i = 0; i < 500; i++) { NSAutoreleasePool *q = [NSAutoreleasePool new]; T *t = [C new]; t.next = [[T new] autorelease]; [t addObserver:x forKeyPath:@"next.a" options:0 context:0]; t.next.a = @"1"; [t removeObserver:x forKeyPath:@"next.a"]; [t release]; [q drain]; }
    say(c ? "tells by itself, own list, path, removed" : "tells by itself, path, removed", 500); }
  printf("PT end\n"); [p drain]; return 0;
}
