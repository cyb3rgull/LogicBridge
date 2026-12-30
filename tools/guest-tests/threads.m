// Threads of the guest: identity, join, detach, results, destructors, run loops of other threads and work handed to them. Every case prints "PT ok" or "PT BAD".
#import <Foundation/Foundation.h>
#include <pthread.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdatomic.h>
#include <unistd.h>
#include <sched.h>
static atomic_int same, ran, ends; static pthread_key_t key; static pthread_t seen;
static void bye(void *x) { ends++; }
static void *who(void *x) { pthread_setspecific(key, (void *) 1); seen = pthread_self(); ran++; return (void *) 42; }
static void *cmp(void *x) { while (!*(pthread_t volatile *) x) sched_yield(); if (pthread_equal(*(pthread_t *) x, pthread_self())) same++; ran++; return 0; }
static void *selfoff(void *x) { if (pthread_detach(pthread_self()) == 0) same++; pthread_setname_np("off"); ran++; return 0; }
static void *leaves(void *x) { ran++; pthread_exit((void *) 7); }
static void *held(void *x) { usleep(300000); ran++; return 0; }
static void ok(const char *what, int good) { printf("PT %s %s\n", good ? "ok" : "BAD", what); fflush(stdout); }
extern CFRunLoopRef _CFRunLoopGet0(pthread_t); static CFRunLoopRef inner; static pthread_t selfin; static int turns, ticks; static volatile int done;
@interface W : NSObject { @public atomic_int n; NSThread *t; int right; } @end
@implementation W
- (void) hit:(id) x { if ([NSThread currentThread] == t) right++; n++; }
- (void) loop { inner = CFRunLoopGetCurrent(); selfin = pthread_self(); NSAutoreleasePool *p = [NSAutoreleasePool new]; [NSTimer scheduledTimerWithTimeInterval:.01 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
  for (int k = 0; !done && k < 3000 && n < 100000; k++) turns++, [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.05]]; [p release]; }
- (void) tick:(id) x { ticks++; }
- (void) brief { ran++; }
@end
int main(int argc_, char **argv_) {
  NSAutoreleasePool *p = [NSAutoreleasePool new]; pthread_key_create(&key, bye);
  int good = 0; for (int i = 0; i < 2000; i++) { pthread_t t; void *r = 0; pthread_create(&t, 0, who, 0); pthread_join(t, &r); good += r == (void *) 42 && seen == t; } ok("join, result, identity", good == 2000);
  ok("destructors", ends == 2000);
  ran = 0; for (int i = 0; i < 2000; i++) { pthread_t t = 0; pthread_create(&t, 0, cmp, &t); pthread_join(t, 0); } ok("self inside", same == 2000 && ran == 2000);
  same = ran = 0; for (int i = 0; i < 2000; i++) { pthread_t t; pthread_create(&t, 0, selfoff, 0); while (ran <= i) sched_yield(); } ok("detach self", same == 2000);
  pthread_attr_t a; pthread_attr_init(&a); pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  ran = 0; for (int i = 0; i < 2000; i++) { pthread_t t; pthread_create(&t, &a, leaves, 0); } for (int i = 0; i < 500 && ran < 2000; i++) usleep(10000); ok("made detached", ran == 2000);
  ran = 0; int d = 0; for (int i = 0; i < 2000; i++) { pthread_t t; pthread_create(&t, 0, leaves, 0); if (i & 1) sched_yield(); d += pthread_detach(t) == 0; } for (int i = 0; i < 500 && ran < 2000; i++) usleep(10000); ok("detach against the end", d == 2000 && ran == 2000);
  { pthread_t t; void *r = 0; pthread_create(&t, 0, leaves, 0); pthread_join(t, &r); ok("exit value", r == (void *) 7); ok("join twice refused", pthread_join(t, 0) != 0); }
  { pthread_t t; uint64_t id = 0, own = 0; pthread_create(&t, 0, held, 0); ok("threadid of another", pthread_threadid_np(t, &id) == 0 && id); ok("own threadid", pthread_threadid_np(pthread_self(), &own) == 0 && own && own != id); ok("own mach port", pthread_mach_thread_np(pthread_self()) != 0); pthread_join(t, 0); }
  if (argc_ > 1) _exit(0);
  W *w = [W new]; ok("W", w != nil); [NSNotificationCenter defaultCenter]; ok("center", 1); id q = [NSThread currentThread]; ok("current", q != nil); w->t = [[NSThread alloc] initWithTarget:w selector:@selector(loop) object:nil]; ok("made", w->t != nil); [w->t start]; ok("started", 1); usleep(100000);
  { pthread_t th = *(pthread_t *)((char *) w->t + ivar_getOffset(class_getInstanceVariable([NSThread class], "_thread"))); printf("PT loops %p %p threads %p %p\n", inner, _CFRunLoopGet0(th), selfin, th); }
  for (int i = 0; i < 100; i++) [w performSelector:@selector(hit:) onThread:w->t withObject:nil waitUntilDone:NO]; usleep(1500000); printf("PT without waiting %d turns %d ticks %d\n", w->n, turns, ticks); fflush(stdout); w->n = w->right = 0;
  for (int i = 0; i < 100; i++) [w performSelector:@selector(hit:) onThread:w->t withObject:nil waitUntilDone:i % 10 == 9];
  for (int i = 0; i < 300 && w->n < 100; i++) usleep(10000); printf("PT hits %d right %d\n", w->n, w->right); ok("performSelector:onThread:", w->n == 100 && w->right == 100);
  done = 1; ran = 0; for (int i = 0; i < 300; i++) [NSThread detachNewThreadSelector:@selector(brief) toTarget:w withObject:nil]; for (int i = 0; i < 300 && ran < 300; i++) usleep(10000); ok("NSThread", ran == 300);
  usleep(500000); printf("PT end\n"); fflush(stdout); [p release]; _exit(0);
}
