// LogicBridge: plays a source of sound on the default output device, for AVPlayer (lb_player.m) and AVAudioPlayer (lb_audioplayer.m); LB_PLAY names the class here.
// A serial queue decodes ahead into a ring, the device's IOProc only copies out of it (with the volume, and short ramps where the sound begins or stops).
// With <Foundation/Foundation.h>, <objc/runtime.h>, <dispatch/dispatch.h>, <math.h> and the types Buffer (channels, bytes, data).
typedef struct { uint32_t selector, scope, element; } PropertyAddress; typedef struct { uint32_t count; Buffer b[]; } PlayList;
typedef OSStatus (*PlayProc)(uint32_t, const void *, const PlayList *, const void *, PlayList *, const void *, void *);
extern OSStatus AudioObjectGetPropertyData(uint32_t, const PropertyAddress *, uint32_t, const void *, uint32_t *, void *), AudioDeviceCreateIOProcID(uint32_t, PlayProc, void *, void **), AudioDeviceDestroyIOProcID(uint32_t, void *), AudioDeviceStart(uint32_t, void *), AudioDeviceStop(uint32_t, void *);
extern id objc_storeWeak(id *, id), objc_loadWeakRetained(id *);
enum { kRing = 1 << 15, kPlayMeters = 8 };

@interface LB_PLAY : NSObject { @public
    void (^source)(float *to, int64_t at, uint32_t n); // `n` frames of `channels` samples from frame `at`, at `rate`
    id owner;                                          // (weak) -playbackEnded is sent to it on the main queue
    uint32_t channels, device; double rate; int64_t length; long loops; float volume, pan, peak[kPlayMeters], power[kPlayMeters];
    float *ring, gain; int64_t wrote, read, last, from, next; long left; int on, faded, inside, quiet; int64_t before; void *proc; dispatch_queue_t queue; dispatch_source_t timer; BOOL running;
} - (void) finish; - (void) lose; @end // wrote, read: frames since the last seek; from: where that was; next: what is decoded next; last: how many there are until the end (-1: not known yet)
static double playRate(uint32_t *device) {
    PropertyAddress a = {'dOut', 'glob', 0}; uint32_t n = 4, d = 0; double r = 0; if (AudioObjectGetPropertyData(1, &a, 0, NULL, &n, &d) || !d) return 0; a.selector = 'nsrt'; n = 8; if (AudioObjectGetPropertyData(d, &a, 0, NULL, &n, &r)) r = 0; if (device) *device = d; return r;
}
static OSStatus playOut(uint32_t device, const void *now, const PlayList *in, const void *inTime, PlayList *out, const void *outTime, void *user) {
    LB_PLAY *p = user; __atomic_store_n(&p->inside, 1, __ATOMIC_SEQ_CST); int on = __atomic_load_n(&p->on, __ATOMIC_SEQ_CST); if (on < 0) { __atomic_store_n(&p->inside, 0, __ATOMIC_SEQ_CST); return 0; } int64_t read = p->read, have = __atomic_load_n(&p->wrote, __ATOMIC_ACQUIRE) - read;
    uint32_t frames = out->count && out->b[0].channels ? out->b[0].bytes / (4 * out->b[0].channels) : 0, n = have > 0 ? have < frames ? (uint32_t) have : frames : 0, ch = p->channels, room = 0; for (uint32_t b = 0; b < out->count; b++) room += out->b[b].channels;
    float want = on > 0 ? p->volume : 0, g = p->gain, step = frames ? (want - g) / frames : 0, left = p->pan > 0 ? 1 - p->pan : 1, right = p->pan < 0 ? 1 + p->pan : 1, top[kPlayMeters] = {0}, sum[kPlayMeters] = {0};
    if (on == 0 && g == 0) n = 0;
    for (uint32_t i = 0; i < n; i++, g += step) {
        const float *s = p->ring + (size_t) ((read + i) & (kRing - 1)) * ch; uint32_t c = 0;
        for (uint32_t b = 0; b < out->count; b++) for (uint32_t k = 0; k < out->b[b].channels; k++, c++) { // one channel goes to the first two; what the device has no channel for is left out
            float v = ch == 1 ? c < 2 ? s[0] : 0 : c < ch ? s[c] : 0; if (c == 0) v *= left; else if (c == 1) v *= right; ((float *) out->b[b].data)[i * out->b[b].channels + k] += v * g;
        }
        for (uint32_t c2 = 0; c2 < ch && c2 < kPlayMeters; c2++) { float v = fabsf(s[c2] * g); if (v > top[c2]) top[c2] = v; sum[c2] += v * v; }
    }
    (void) room; p->gain = want; for (uint32_t c = 0; c < kPlayMeters; c++) { p->peak[c] = top[c]; p->power[c] = n ? sqrtf(sum[c] / n) : 0; }
    __atomic_store_n(&p->read, read + n, __ATOMIC_RELEASE); if (on <= 0) __atomic_store_n(&p->faded, 1, __ATOMIC_SEQ_CST); __atomic_store_n(&p->inside, 0, __ATOMIC_SEQ_CST); return 0;
}
@implementation LB_PLAY
- (id) init { if ((self = [super init])) { volume = 1; last = -1; queue = dispatch_queue_create("LogicBridge playback", NULL); } return self; }
- (void) fill { // on the queue
    while (last < 0 && kRing - (wrote - __atomic_load_n(&read, __ATOMIC_ACQUIRE)) >= 2048) {
        if (next >= length) { if (left != 0 && length > 0) { if (left > 0) left--; next = 0; } else { __atomic_store_n(&last, wrote, __ATOMIC_RELEASE); break; } }
        uint32_t at = (uint32_t) (wrote & (kRing - 1)), n = kRing - at < 2048 ? kRing - at : 2048; if (length - next < n) n = (uint32_t) (length - next); if (!n) { last = wrote; break; }
        @autoreleasepool { source(ring + (size_t) at * channels, next, n); } next += n; __atomic_store_n(&wrote, wrote + n, __ATOMIC_RELEASE);
    }
}
- (void) halt { if (timer) { dispatch_source_cancel(timer); dispatch_release(timer); timer = NULL; } if (proc) { AudioDeviceDestroyIOProcID(device, proc); proc = NULL; } gain = 0; faded = 1; } // on the queue
- (void) tick { // on the queue, every 20 ms while the device plays this
    if (!proc) return; if (on > 0) [self fill];
    if (on > 0) { // a device that asks for nothing for a second is opened again; one that cannot be is the end
        int64_t now = __atomic_load_n(&read, __ATOMIC_ACQUIRE); if (now != before) { before = now; quiet = 0; } else if (++quiet % 50 == 0 && (last < 0 || now < last)) {
            AudioDeviceDestroyIOProcID(device, proc); proc = NULL; if (quiet >= 150 || playRate(&device) <= 0 || AudioDeviceCreateIOProcID(device, playOut, self, &proc) || AudioDeviceStart(device, proc)) { quiet = 0; [self lose]; return; } gain = 0;
        }
    } if (on <= 0 && faded) { [self halt]; return; }
    if (on > 0 && last >= 0 && __atomic_load_n(&read, __ATOMIC_ACQUIRE) >= last) [self finish];
}
- (void) lose { // on the queue: the device is gone. It stands where it was
    int64_t at = from + __atomic_load_n(&read, __ATOMIC_ACQUIRE); if (length > 0) at %= length; on = 0; running = NO; [self halt]; [self place: at]; [self retain]; dispatch_async(dispatch_get_main_queue(), ^{ id o = objc_loadWeakRetained(&self->owner); [o performSelector: @selector(playbackLost)]; [o release]; [self release]; });
}
- (void) finish { // on the queue
    on = 0; running = NO; [self halt]; from = length; read = wrote = 0; next = length; last = 0; [self retain]; dispatch_async(dispatch_get_main_queue(), ^{ id o = objc_loadWeakRetained(&self->owner); [o performSelector: @selector(playbackEnded)]; [o release]; [self release]; });
}
- (void) place: (int64_t) f { // on the queue, nothing reads
    if (f < 0) f = 0; if (f > length) f = length; from = next = f; read = wrote = 0; last = -1; left = loops;
}
- (void) fade { if (on <= 0 || !proc) return; faded = 0; __atomic_store_n(&on, 0, __ATOMIC_SEQ_CST); for (int i = 0; i < 80 && !__atomic_load_n(&faded, __ATOMIC_SEQ_CST); i++) usleep(500); } // on the queue: out within one cycle of the device
- (BOOL) start { // NO: there is no device
    __block BOOL ok = YES; dispatch_sync(queue, ^{
        if (running) return; if (!ring) ring = calloc((size_t) kRing * channels, 4); if (!ring || !length) { ok = NO; return; } if (from >= length && !read) [self place: 0]; [self fill]; faded = 0; __atomic_store_n(&on, 1, __ATOMIC_SEQ_CST); running = YES;
        if (!proc && (AudioDeviceCreateIOProcID(device, playOut, self, &proc) || AudioDeviceStart(device, proc))) { on = 0; running = ok = NO; [self halt]; return; }
        if (!timer) { timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue); __block LB_PLAY *me = self; dispatch_source_set_event_handler(timer, ^{ [me tick]; }); dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 20000000), 20000000, 2000000); dispatch_resume(timer); }
    }); return ok;
}
- (void) repeat: (long) n { dispatch_sync(queue, ^{ 
    loops = left = n; if (!running) return; if (n) { if (last >= 0) { __atomic_store_n(&last, -1, __ATOMIC_RELEASE); [self fill]; } return; }
    int64_t at = from + __atomic_load_n(&read, __ATOMIC_ACQUIRE), end = (at / length + 1) * length - from; if (end <= wrote) { __atomic_store_n(&wrote, end, __ATOMIC_RELEASE); last = end; next = length; } }); } // (also while the last frames are on their way)
- (void) pause { dispatch_sync(queue, ^{ if (running) { running = NO; faded = 0; __atomic_store_n(&on, 0, __ATOMIC_SEQ_CST); } }); }
- (int64_t) position { __block int64_t at; dispatch_sync(queue, ^{ at = from + __atomic_load_n(&read, __ATOMIC_ACQUIRE); if (length > 0 && at > length) at = (at - 1) % length + 1; }); return at > length ? length : at; }
- (void) seek: (int64_t) f { dispatch_sync(queue, ^{
    int was = on; [self fade]; __atomic_store_n(&on, -1, __ATOMIC_SEQ_CST); for (int i = 0; proc && i < 400 && __atomic_load_n(&inside, __ATOMIC_SEQ_CST); i++) usleep(500); // (the IOProc leaves the ring alone now)
    [self place: f]; if (was > 0) { [self fill]; gain = 0; } else faded = 1; __atomic_store_n(&on, was, __ATOMIC_SEQ_CST); }); }
- (void) close { objc_storeWeak(&owner, nil); dispatch_sync(queue, ^{ [self fade]; on = -1; running = NO; [self halt]; }); }
- (void) dealloc { objc_storeWeak(&owner, nil); [self halt]; [source release]; free(ring); dispatch_release(queue); [super dealloc]; }
@end
