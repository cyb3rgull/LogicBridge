// LogicBridge: AVPlayer and AVPlayerItem for assets with sound only (LBAsset, LBComposition); included by lb_avaudio.m. Others go to the player at hand.
#include <unistd.h>
#include <math.h>
#define LB_PLAY LBPlayback
#include "lb_play.h"
@interface AVPlayer : NSObject - (id) initWithURL: (NSURL *) u; - (id) initWithPlayerItem: (id) i; @end
@interface AVPlayerItem : NSObject - (id) initWithAsset: (id) a; - (id) initWithAsset: (id) a automaticallyLoadedAssetKeys: (NSArray *) k; @end
@class LBPlayer;
@interface LBItem : AVPlayerItem { @public id asset; LBPlayer *player; CMTime at, end; } @end // at: the place while no player has the item; player: not retained
@interface LBPlayer : AVPlayer { @public LBItem *item; LBPlayback *play; float rate, volume, before; BOOL muted; long action; NSString *deviceID; NSMutableArray *observers; } - (void) place: (CMTime) t; - (CMTime) currentTime; @end
@interface LBTimeObserver : NSObject { @public id player; /* weak */ dispatch_source_t timer; dispatch_queue_t queue; } @end
@implementation LBTimeObserver
- (void) stop { if (timer) { dispatch_source_cancel(timer); dispatch_release(timer); timer = NULL; } }
- (void) dealloc { [self stop]; objc_storeWeak(&player, nil); if (queue) dispatch_release(queue); [super dealloc]; }
@end
static void onMain(void (^b)(void)) { dispatch_async(dispatch_get_main_queue(), b); }

@implementation LBItem
- (id) asset { return asset; } - (long) status { return 1; } - (NSError *) error { return nil; } - (NSArray *) tracks { return [NSArray array]; }
- (CMTime) duration { return [(LBAsset *) asset duration]; }
- (CMTime) currentTime { return player ? [player currentTime] : at; }
- (void) seekToTime: (CMTime) t { if (player) [player place: t]; else at = t; }
- (void) seekToTime: (CMTime) t completionHandler: (void (^)(BOOL)) done { [self seekToTime: t]; if (done) onMain(^{ done(YES); }); }
- (void) seekToTime: (CMTime) t toleranceBefore: (CMTime) a toleranceAfter: (CMTime) b { [self seekToTime: t]; }
- (void) seekToTime: (CMTime) t toleranceBefore: (CMTime) a toleranceAfter: (CMTime) b completionHandler: (void (^)(BOOL)) done { [self seekToTime: t completionHandler: done]; }
- (void) cancelPendingSeeks { }
- (CMTime) forwardPlaybackEndTime { return end; } - (void) setForwardPlaybackEndTime: (CMTime) t { end = t; }
- (NSArray *) loadedTimeRanges { return [NSArray array]; } - (NSArray *) seekableTimeRanges { return [NSArray array]; }
- (BOOL) isPlaybackLikelyToKeepUp { return YES; } - (BOOL) isPlaybackBufferFull { return YES; } - (BOOL) isPlaybackBufferEmpty { return NO; } - (BOOL) canPlayFastForward { return NO; } - (BOOL) canPlayReverse { return NO; } - (BOOL) canPlaySlowForward { return NO; }
- (Size2) presentationSize { return (Size2) {0, 0}; } - (id) audioMix { return nil; } - (void) setAudioMix: (id) m { } - (NSString *) audioTimePitchAlgorithm { return @"Varispeed"; } - (void) setAudioTimePitchAlgorithm: (NSString *) a { }
- (NSArray *) outputs { return [NSArray array]; } - (void) addOutput: (id) o { } - (void) removeOutput: (id) o { }
- (id) copyWithZone: (NSZone *) z { LBItem *i = class_createInstance([LBItem class], 0); i->asset = [asset retain]; i->at = kCMTimeZero; i->end = end; return i; }
- (void) dealloc { [asset release]; deallocate(self); }
@end

#pragma clang diagnostic ignored "-Wobjc-missing-super-calls"
@implementation LBPlayer
- (void) drop { if (play) { if (item) item->at = [self currentTime]; [play close]; [play release]; play = nil; } }
- (BOOL) ready { // the playback for the item at the rate that is wanted
    if (!item) return NO; uint32_t device = 0; double r = playRate(&device); if (r <= 0) return NO; double made = r / (before > 0 ? before : 1); if (play && play->rate == made && play->device == device) return YES;
    CMTime t = [self currentTime]; [self drop]; NSArray *tracks = [(LBAsset *) item->asset tracks]; uint32_t ch = 1; for (id k in tracks) if (stateOf(k)->stream.channels > ch) ch = stateOf(k)->stream.channels; if (![tracks count]) return NO;
    NSMutableArray *sounds = [NSMutableArray array]; for (id k in tracks) { LBSound *s = [LBSound new]; s->pieces = [stateOf(k)->pieces copy]; s->rate = made; s->channels = ch; [sounds addObject: s]; [s release]; }
    play = [LBPlayback new]; play->channels = ch; play->device = device; play->rate = made; play->length = inFrames([(LBAsset *) item->asset duration], made); if ((item->end.flags & 5) == 1) { int64_t e = inFrames(item->end, made); if (e < play->length) play->length = e; } play->volume = muted ? 0 : volume; objc_storeWeak(&play->owner, self);
    play->source = [^(float *to, int64_t at, uint32_t n) { memset(to, 0, (size_t) n * ch * 4); float *own = malloc((size_t) n * ch * 4); for (LBSound *s in sounds) [s add: to from: at count: n buffer: own]; free(own); } copy];
    [play seek: inFrames(t, made)]; TRACE("player: %.0f Hz %u ch, %lld frames", made, ch, (long long) play->length); return YES;
}
- (float) rate { return rate; }
- (void) change: (float) r { [self willChangeValueForKey: @"timeControlStatus"]; [self willChangeValueForKey: @"rate"]; rate = r; [self didChangeValueForKey: @"rate"]; [self didChangeValueForKey: @"timeControlStatus"]; onMain(^{ [[NSNotificationCenter defaultCenter] postNotificationName: @"AVPlayerRateDidChangeNotification" object: self]; }); }
- (void) setRate: (float) r {
    if (!(r > 0)) { if (play) [play pause]; if (rate != 0) [self change: 0]; return; } // (sound runs forwards only)
    before = r; if (![self ready]) return; if ([play position] >= play->length) { if (action == 2) return; [play seek: 0]; } if (![play start]) { TRACE("player: no device"); return; } TRACE("player plays at %g", r); if (rate != r) [self change: r];
}
- (void) play { [self setRate: 1]; } - (void) pause { [self setRate: 0]; } - (void) playImmediatelyAtRate: (float) r { [self setRate: r]; } - (void) setRate: (float) r time: (CMTime) t atHostTime: (CMTime) h { if (t.flags & 1) [self place: t]; [self setRate: r]; } - (float) defaultRate { return 1; } - (void) setDefaultRate: (float) r { }
- (void) playbackLost { TRACE("player: the device is gone"); [self change: 0]; }
- (void) playbackEnded { // (from the playback, on the main queue)
    if (!item) return; LBItem *i = [item retain]; if (action != 2) [self change: 0]; TRACE("player: the end"); [[NSNotificationCenter defaultCenter] postNotificationName: @"AVPlayerItemDidPlayToEndTimeNotification" object: i]; [i release];
}
- (long) status { return 1; } - (NSError *) error { return nil; } - (long) timeControlStatus { return rate > 0 ? 2 : 0; } - (NSString *) reasonForWaitingToPlay { return nil; }
- (id) currentItem { return item; }
- (void) setCurrentItem: (LBItem *) i { [self drop]; [self willChangeValueForKey: @"currentItem"]; if (item) item->player = nil; [i retain]; [item release]; item = i; if (i) i->player = nil; [self didChangeValueForKey: @"currentItem"]; }
- (void) replaceCurrentItemWithPlayerItem: (id) i {
    if (i == item) return; if (i && ![i isKindOfClass: [LBItem class]]) { TRACE("player: not a sound"); return; } float r = rate; [self setCurrentItem: i]; if (i) { CMTime t = ((LBItem *) i)->at; item->player = self; if (play == nil && [self ready]) [play seek: inFrames(t, play->rate)]; } if (r > 0) { if (i) { [self setRate: r]; } else [self change: 0]; }
}
- (CMTime) currentTime { return !item ? kCMTimeZero : play ? CMTimeMake((int64_t) floor((double) [play position] * (1000000000.0 / play->rate) + 0.5), 1000000000) : item->at; }
- (void) place: (CMTime) t { if (!item) return; if ([self ready]) [play seek: inFrames(t, play->rate)]; else item->at = t; }
- (void) seekToTime: (CMTime) t { [self place: t]; } - (void) seekToTime: (CMTime) t completionHandler: (void (^)(BOOL)) done { [self place: t]; if (done) onMain(^{ done(YES); }); }
- (void) seekToTime: (CMTime) t toleranceBefore: (CMTime) a toleranceAfter: (CMTime) b { [self place: t]; } - (void) seekToTime: (CMTime) t toleranceBefore: (CMTime) a toleranceAfter: (CMTime) b completionHandler: (void (^)(BOOL)) done { [self seekToTime: t completionHandler: done]; }
- (float) volume { return volume; } - (void) setVolume: (float) v { volume = v < 0 ? 0 : v > 1 ? 1 : v; if (play) play->volume = muted ? 0 : volume; } - (BOOL) isMuted { return muted; } - (void) setMuted: (BOOL) y { muted = y; [self setVolume: volume]; }
- (long) actionAtItemEnd { return action; } - (void) setActionAtItemEnd: (long) a { action = a; } - (BOOL) automaticallyWaitsToMinimizeStalling { return YES; } - (void) setAutomaticallyWaitsToMinimizeStalling: (BOOL) y { }
- (NSString *) audioOutputDeviceUniqueID { return deviceID; } - (void) setAudioOutputDeviceUniqueID: (NSString *) u { [deviceID autorelease]; deviceID = [u copy]; } // (there is one output device: the default one)
- (BOOL) allowsExternalPlayback { return NO; } - (void) setAllowsExternalPlayback: (BOOL) y { } - (BOOL) preventsDisplaySleepDuringVideoPlayback { return NO; } - (void) setPreventsDisplaySleepDuringVideoPlayback: (BOOL) y { }
- (id) observe: (double) every queue: (dispatch_queue_t) q with: (void (^)(CMTime, CMTime)) tell { // tell: the time then and the last one
    LBTimeObserver *o = [[LBTimeObserver new] autorelease]; o->queue = q ? q : dispatch_get_main_queue(); dispatch_retain(o->queue); o->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, o->queue); objc_storeWeak(&o->player, self); __block CMTime was = [self currentTime]; uint64_t ns = (uint64_t) (every * 1e9);
    dispatch_source_set_event_handler(o->timer, ^{ LBPlayer *me = objc_loadWeakRetained(&o->player); if (me && me->rate > 0) { CMTime now = [me currentTime]; tell(now, was); was = now; } [me release]; }); /* (it runs on the caller's queue, perhaps while the player goes) */
    dispatch_source_set_timer(o->timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t) ns), ns, ns / 10); dispatch_resume(o->timer); @synchronized (self) { if (!observers) observers = [NSMutableArray new]; [observers addObject: o]; } return o;
}
- (id) addPeriodicTimeObserverForInterval: (CMTime) i queue: (dispatch_queue_t) q usingBlock: (void (^)(CMTime)) b { double s = CMTimeGetSeconds(i); if (!(s >= 0.005)) s = 0.005; b = [[b copy] autorelease]; return [self observe: s queue: q with: ^(CMTime now, CMTime was) { b(now); }]; }
- (id) addBoundaryTimeObserverForTimes: (NSArray *) times queue: (dispatch_queue_t) q usingBlock: (void (^)(void)) b {
    b = [[b copy] autorelease]; NSMutableData *d = [NSMutableData data]; for (NSValue *v in times) { CMTime t; [v getValue: &t]; [d appendBytes: &t length: sizeof t]; }
    return [self observe: 0.01 queue: q with: ^(CMTime now, CMTime was) { const CMTime *t = [d bytes]; for (NSUInteger i = 0; i < [d length] / sizeof *t; i++) if (CMTimeCompare(t[i], was) > 0 && CMTimeCompare(t[i], now) <= 0) { b(); break; } }];
}
- (void) removeTimeObserver: (id) o { @synchronized (self) { if ([o isKindOfClass: [LBTimeObserver class]]) { [o stop]; [observers removeObject: o]; } } }
- (void) dealloc { for (LBTimeObserver *o in observers) [o stop]; [observers release]; [play close]; [play release]; if (item) item->player = nil; [item release]; [deviceID release]; deallocate(self); }
@end

// What was only allocated goes without -dealloc (the one of the classes at hand expects an object that was initialised).
static void discard(id o) { object_dispose(o); }
static id (*sInitPlayer)(id, SEL, id), (*sInitPlayerURL)(id, SEL, id), (*sInitItem)(id, SEL, id), (*sInitItemKeys)(id, SEL, id, id);
static id newPlayer(LBItem *i) { LBPlayer *p = class_createInstance([LBPlayer class], 0); p->volume = 1; p->before = 1; p->action = 1; p->item = [i retain]; if (i) i->player = p; return p; }
static id newItem(id asset) { LBItem *i = class_createInstance([LBItem class], 0); i->asset = [asset retain]; i->at = kCMTimeZero; i->end = kCMTimeInvalid; return i; }
static BOOL sound(id a) { return [a isKindOfClass: [LBAsset class]] || [a isKindOfClass: [LBComposition class]]; }
static id initPlayer(id self, SEL cmd, id i) { if (object_getClass(self) == [AVPlayer class] && [i isKindOfClass: [LBItem class]]) { discard(self); return newPlayer(i); } return sInitPlayer(self, cmd, i); }
static id initPlayerURL(id self, SEL cmd, NSURL *u) {
    if (object_getClass(self) == [AVPlayer class] && u) { id a = [[AVURLAsset alloc] initWithURL: u options: nil]; if (sound(a)) { discard(self); id i = newItem(a), p = newPlayer(i); [i release]; [a release]; return p; } [a release]; } return sInitPlayerURL(self, cmd, u);
}
static id initItem(id self, SEL cmd, id a) { if (object_getClass(self) == [AVPlayerItem class] && sound(a)) { discard(self); return newItem(a); } return sInitItem(self, cmd, a); }
static id initItemKeys(id self, SEL cmd, id a, id k) { if (object_getClass(self) == [AVPlayerItem class] && sound(a)) { discard(self); return newItem(a); } return sInitItemKeys(self, cmd, a, k); }
static id initItemURL(id self, SEL cmd, NSURL *u) { id a = [[[AVURLAsset alloc] initWithURL: u options: nil] autorelease]; return [self initWithAsset: a]; }
static id playerWithURL(id self, SEL cmd, NSURL *u) { return [[[self alloc] initWithURL: u] autorelease]; } static id playerWithItem(id self, SEL cmd, id i) { return [[[self alloc] initWithPlayerItem: i] autorelease]; }
static id itemWithURL(id self, SEL cmd, NSURL *u) { return [[[self alloc] initWithAsset: [[[AVURLAsset alloc] initWithURL: u options: nil] autorelease]] autorelease]; } static id itemWithAsset(id self, SEL cmd, id a) { return [[[self alloc] initWithAsset: a] autorelease]; }
static void installPlayers(void) {
    #define KLASS(c) object_getClass([c class])
    *(void **) &sInitPlayer = put([AVPlayer class], "initWithPlayerItem:", (void *) initPlayer, "@24@0:8@16"); *(void **) &sInitPlayerURL = put([AVPlayer class], "initWithURL:", (void *) initPlayerURL, "@24@0:8@16"); put(KLASS(AVPlayer), "playerWithURL:", (void *) playerWithURL, "@24@0:8@16"); put(KLASS(AVPlayer), "playerWithPlayerItem:", (void *) playerWithItem, "@24@0:8@16");
    *(void **) &sInitItem = put([AVPlayerItem class], "initWithAsset:", (void *) initItem, "@24@0:8@16"); *(void **) &sInitItemKeys = put([AVPlayerItem class], "initWithAsset:automaticallyLoadedAssetKeys:", (void *) initItemKeys, "@32@0:8@16@24"); put([AVPlayerItem class], "initWithURL:", (void *) initItemURL, "@24@0:8@16");
    put(KLASS(AVPlayerItem), "playerItemWithURL:", (void *) itemWithURL, "@24@0:8@16"); put(KLASS(AVPlayerItem), "playerItemWithAsset:", (void *) itemWithAsset, "@24@0:8@16");
}
