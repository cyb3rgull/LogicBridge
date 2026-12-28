// LogicBridge: AVAudioPlayer on ExtAudioFile and the device (lb_play.h); included by lb_avfile.m. The one at hand needs AudioQueue.
#include <dispatch/dispatch.h>
#include <unistd.h>
#include <math.h>
#define LB_PLAY LBSoundPlayback
#include "lb_play.h"
extern OSStatus AudioFileOpenWithCallbacks(void *, OSStatus (*)(void *, int64_t, uint32_t, void *, uint32_t *), void *, int64_t (*)(void *), void *, uint32_t, AF **), AudioFileClose(AF *), ExtAudioFileWrapAudioFileID(AF *, Boolean, XF **);
@interface AVAudioPlayer : NSObject @end
@interface LBSoundPlayer : AVAudioPlayer { @public NSURL *url; NSData *data; AF *under; XF *file; Stream format; int64_t frames, next; double fileRate; LBSoundPlayback *play; float volume, pan, speed; long loops; id delegate; BOOL meters, speeds; double at; uint32_t fade, later; } - (double) deviceCurrentTime; - (BOOL) play; @end
static OSStatus readData(void *user, int64_t at, uint32_t n, void *to, uint32_t *got) { NSData *d = user; int64_t have = (int64_t) [d length] - at; *got = at < 0 || have <= 0 ? 0 : have < n ? (uint32_t) have : n; if (*got) memcpy(to, (const char *) [d bytes] + at, *got); return at < 0 ? -40 : have < n ? -39 : 0; }
static int64_t sizeOfData(void *user) { return (int64_t) [(NSData *) user length]; }
// Objects made with class_createInstance() never went through -init of the class at hand, so its -dealloc is left out too.
static void deallocate(id o) { ((void (*)(id, SEL)) class_getMethodImplementation([NSObject class], @selector(dealloc)))(o, @selector(dealloc)); }
@implementation LBSoundPlayer
- (void) drop { if (play) { at = (double) [play position] / play->rate; [play close]; [play release]; play = nil; } }
- (BOOL) ready {
    uint32_t device = 0; double r = playRate(&device), made = r / (speeds && speed > 0 ? speed : 1); if (r <= 0) return NO; if (play && play->device == device && play->rate == made) return YES; [self drop];
    uint32_t ch = format.channels > 8 ? 8 : format.channels; Stream c = {made, 'lpcm', 9, ch * 4, 1, ch * 4, ch, 32, 0}; if (ExtAudioFileSetProperty(file, 'cfmt', sizeof c, &c)) return NO; next = -1; double k = made / fileRate;
    play = [LBSoundPlayback new]; play->channels = ch; play->device = device; play->rate = made; play->length = (int64_t) floor((double) frames * k + 0.5); play->loops = play->left = loops; play->volume = volume; play->pan = pan; objc_storeWeak(&play->owner, self); XF *x = file; int64_t *follow = &next; // (closed before this object goes)
    play->source = [^(float *to, int64_t from, uint32_t n) {
        if (*follow != from) ExtAudioFileSeek(x, (int64_t) floor((double) from / k + 0.5)); uint32_t done = 0; struct { uint32_t count; Buffer b[1]; } l = {1}; while (done < n) { uint32_t m = n - done; l.b[0] = (Buffer) {ch, m * ch * 4, to + (size_t) done * ch}; if (ExtAudioFileRead(x, &m, (List *) &l) || !m) break; done += m; }
        if (done < n) memset(to + (size_t) done * ch, 0, (size_t) (n - done) * ch * 4); *follow = from + n; } copy];
    [play seek: (int64_t) floor(at * made + 0.5)]; return YES;
}
- (BOOL) prepareToPlay { return [self ready]; } - (BOOL) play { later++; return [self ready] && [play start]; } - (BOOL) playAtTime: (double) t { double wait = t - [self deviceCurrentTime]; if (!(wait > 0.001)) return [self play]; if (![self ready]) return NO; uint32_t mine = ++later; [self retain]; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (wait * 1e9)), dispatch_get_main_queue(), ^{ if (self->later == mine) [self play]; [self release]; }); return YES; } - (void) pause { later++; [play pause]; } - (void) stop { later++; [play pause]; } - (BOOL) isPlaying { return play && play->running; }
- (void) playbackLost { [self tell: NO]; } - (void) playbackEnded { at = 0; [play seek: 0]; [self tell: YES]; }
- (void) tell: (BOOL) whole { [self retain]; if ([delegate respondsToSelector: @selector(audioPlayerDidFinishPlaying:successfully:)]) ((void (*)(id, SEL, id, BOOL)) objc_msgSend)(delegate, @selector(audioPlayerDidFinishPlaying:successfully:), self, whole); [self release]; }
- (unsigned long) numberOfChannels { return format.channels; } - (double) duration { return fileRate > 0 ? (double) frames / fileRate : 0; } - (NSURL *) url { return url; } - (NSData *) data { return data; } - (id) format { return [[[AVAudioFormat alloc] initWithStreamDescription: &format] autorelease]; }
- (NSDictionary *) settings { return [NSDictionary dictionaryWithObjectsAndKeys: [NSNumber numberWithUnsignedInt: format.format], @"AVFormatIDKey", [NSNumber numberWithDouble: format.rate], @"AVSampleRateKey", [NSNumber numberWithUnsignedInt: format.channels], @"AVNumberOfChannelsKey", nil]; }
- (id) delegate { return delegate; } - (void) setDelegate: (id) d { delegate = d; }
- (float) volume { return volume; } - (void) setVolume: (float) v { fade++; volume = v < 0 ? 0 : v; if (play) play->volume = volume; }
- (void) setVolume: (float) v fadeDuration: (double) s { if (!(s > 0.02)) { [self setVolume: v]; return; } uint32_t mine = ++fade; float a = volume, b = v < 0 ? 0 : v; int steps = (int) (s / 0.02); for (int i = 1; i <= steps; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) i * 20000000), dispatch_get_main_queue(), ^{ if (self->fade == mine) { self->volume = a + (b - a) * i / steps; if (self->play) self->play->volume = self->volume; } }); }
- (float) pan { return pan; } - (void) setPan: (float) p { pan = p < -1 ? -1 : p > 1 ? 1 : p; if (play) play->pan = pan; }
- (BOOL) enableRate { return speeds; } - (void) again { BOOL was = [self isPlaying]; if (play) [self drop]; if (was) [self play]; } - (void) setEnableRate: (BOOL) y { if (speeds != y) { speeds = y; [self again]; } } - (float) rate { return speed; } - (void) setRate: (float) r { r = r < 0.5f ? 0.5f : r > 2 ? 2 : r; if (r != speed) { speed = r; if (speeds) [self again]; } }
- (double) currentTime { return play ? (double) [play position] / play->rate : at; } - (void) setCurrentTime: (double) t { at = t < 0 || t > [self duration] ? 0 : t; if (play) [play seek: (int64_t) floor(at * play->rate + 0.5)]; } - (double) deviceCurrentTime { return [[NSProcessInfo processInfo] systemUptime]; }
- (long) numberOfLoops { return loops; } - (void) setNumberOfLoops: (long) n { loops = n; [play repeat: n]; }
- (BOOL) isMeteringEnabled { return meters; } - (void) setMeteringEnabled: (BOOL) y { meters = y; } - (void) updateMeters { }
- (float) peakPowerForChannel: (unsigned long) c { float v = meters && play && play->running && c < kPlayMeters ? play->peak[c] : 0; return v > 1e-8f ? 20 * log10f(v) : -160; } - (float) averagePowerForChannel: (unsigned long) c { float v = meters && play && play->running && c < kPlayMeters ? play->power[c] : 0; return v > 1e-8f ? 20 * log10f(v) : -160; }
- (NSString *) currentDevice { return nil; } - (BOOL) setCurrentDevice: (NSString *) d { return d == nil; } - (NSArray *) channelAssignments { return nil; } - (void) setChannelAssignments: (NSArray *) a { }
- (void) dealloc { [play close]; [play release]; if (file) ExtAudioFileDispose(file); if (under) AudioFileClose(under); [url release]; [data release]; deallocate(self); }
@end
static id newSoundPlayer(NSURL *u, NSData *d, NSError **error) {
    XF *x = NULL; AF *under = NULL; OSStatus e = -50; if (u) e = ExtAudioFileOpenURL((CFURLRef) u, &x); else if (d) { d = [d copy]; e = AudioFileOpenWithCallbacks(d, readData, NULL, sizeOfData, NULL, 0, &under); if (!e) e = ExtAudioFileWrapAudioFileID(under, 0, &x); }
    Stream f = {0}; uint32_t n = sizeof f; int64_t frames = 0; if (!e) e = ExtAudioFileGetProperty(x, 'ffmt', &n, &f); n = 8; if (!e) e = ExtAudioFileGetProperty(x, '#frm', &n, &frames); if (!e && (!f.channels || !(f.rate > 0))) e = -50;
    if (e) { if (x) ExtAudioFileDispose(x); if (under) AudioFileClose(under); if (!u) [d release]; if (error) *error = [NSError errorWithDomain: NSOSStatusErrorDomain code: e userInfo: nil]; return nil; }
    LBSoundPlayer *p = class_createInstance([LBSoundPlayer class], 0); p->file = x; p->under = under; p->url = [u copy]; p->data = u ? nil : d; p->format = f; p->fileRate = f.rate; p->frames = frames; p->volume = p->speed = 1; if (error) *error = nil; return p;
}
extern id object_dispose(id); // (only allocated: goes without -dealloc)
static id playURL(id self, SEL cmd, NSURL *u, NSError **e) { object_dispose(self); return newSoundPlayer(u, nil, e); } static id playURLHint(id self, SEL cmd, NSURL *u, id hint, NSError **e) { object_dispose(self); return newSoundPlayer(u, nil, e); }
static id playData(id self, SEL cmd, NSData *d, NSError **e) { object_dispose(self); return newSoundPlayer(nil, d, e); } static id playDataHint(id self, SEL cmd, NSData *d, id hint, NSError **e) { object_dispose(self); return newSoundPlayer(nil, d, e); }
static void installPlayer(void) {
    Class c = [AVAudioPlayer class]; class_replaceMethod(c, @selector(initWithContentsOfURL:error:), (IMP) playURL, "@32@0:8@16^@24"); class_replaceMethod(c, @selector(initWithContentsOfURL:fileTypeHint:error:), (IMP) playURLHint, "@40@0:8@16@24^@32");
    class_replaceMethod(c, @selector(initWithData:error:), (IMP) playData, "@32@0:8@16^@24"); class_replaceMethod(c, @selector(initWithData:fileTypeHint:error:), (IMP) playDataHint, "@40@0:8@16@24^@32");
}
