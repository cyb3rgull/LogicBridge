/*
 LogicBridge: CoreAudio.framework (the HAL) for the guest. Every audio device that the host names is an AudioDevice: an output device with one output
 stream, or an input device with one input stream, of interleaved Float32 (the default ones first). The IO thread of an output device is a guest
 pthread in MMCSS "Pro Audio"; every IO cycle it gets the buffer from the host (runtime/lb_audio.hpp), lets the client's IOProc write straight into
 it and hands it back.

 How a device is reached is the host's business (R558): shared WASAPI, exclusive WASAPI and ASIO are devices of their own in its list, with the same
 calls for all of them. So the mode is chosen where the client chooses its device. A device in exclusive mode or with ASIO runs only at the sample rates
 its driver has; one in shared mode at any (Windows converts, that costs latency and the device reports it).

 Recording (R550): an input device has no thread and no clock of its own. It is served by the IO thread of the output device that runs, in the same
 cycle, before the output's IOProcs. The host reads the input so that every frame was recorded a constant time before the cycle and follows the
 input's clock where it drifts (runtime/lb_audio_input.hpp). So all devices are in one clock domain, with one sample rate and one IO size.

 Not there (answered honestly, not faked): volume, mute and data source controls, hog mode, aggregate devices.
 Properties nobody has asked for are answered kAudioHardwareUnknownPropertyError and logged once (LB_HAL unknown).
*/
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))
typedef int32_t OSStatus;
typedef uint32_t AudioObjectID;
typedef struct { uint32_t mSelector, mScope, mElement; } AudioObjectPropertyAddress;
typedef struct { double mMinimum, mMaximum; } AudioValueRange;
typedef struct {
    double mSampleRate; uint32_t mFormatID, mFormatFlags, mBytesPerPacket, mFramesPerPacket, mBytesPerFrame, mChannelsPerFrame,
            mBitsPerChannel, mReserved;
} AudioStreamBasicDescription;
typedef struct { AudioStreamBasicDescription mFormat; AudioValueRange mSampleRateRange; } AudioStreamRangedDescription;
typedef struct { uint32_t mNumberChannels, mDataByteSize; void *mData; } AudioBuffer;
typedef struct { uint32_t mNumberBuffers; AudioBuffer mBuffers[1]; } AudioBufferList;
typedef struct {
    double mSampleTime; uint64_t mHostTime; double mRateScalar; uint64_t mWordClockTime; uint8_t mSMPTETime[24];
    uint32_t mFlags, mReserved;
} AudioTimeStamp;
typedef OSStatus (*AudioDeviceIOProc)(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                      const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime,
                                      void *clientData);
typedef OSStatus (*AudioObjectPropertyListenerProc)(AudioObjectID object, uint32_t count, const AudioObjectPropertyAddress *addresses,
                                                    void *clientData);

// The host's device layer (runtime/lb_audio.hpp); keep the structs in sync.
typedef struct {
    uint32_t available, channels; double rate; uint32_t default_period, min_period, fundamental_period, max_period;
    char name[128]; char uid[160];
} lbau_endpoint;
typedef struct {
    lbau_endpoint endpoint;       // uid: the kind and the id, "WASAPI:...", "WASAPI-EX:..." or "ASIO:..."
    uint32_t backend, rates;      // 0 shared, 1 exclusive, 2 ASIO; bits of kStandardRates, 0: every rate
    uint32_t reserved[2];
    char maker[64];
} lbau_device_t;
typedef struct {
    uint32_t buffer_frames, period_frames, latency_frames, low_latency, converted;
    uint32_t lead_frames;         // from the start of a cycle to its sound, where the host knows it; 0: to be measured
    uint64_t frames, cycles, waits, underruns, signal_cycles; float peak; uint32_t max_cycle_us;
} lbau_stream_info_t;
typedef struct {
    uint32_t channels, period_frames, latency_frames, low_latency, converted, ready; double delay_frames, pace; uint64_t cycles, underruns, resets;
} lbau_input_info_t;
extern int lbau_device_at(uint32_t direction, uint32_t index, lbau_device_t *out);
extern uint64_t lbau_stream_open_device(uint32_t direction, const char *uid, double rate, uint32_t channels, uint32_t frames, int32_t *status);
extern uint32_t lbau_wait_change(uint32_t timeout_ms);
extern uint64_t lbau_input_open(const char *uid, double rate, uint32_t frames, int32_t *status);
extern int32_t lbau_input_read(uint64_t input, double now_ns, float *out);
extern void lbau_input_info(uint64_t input, lbau_input_info_t *out);
extern void lbau_input_close(uint64_t input);
extern int32_t lbau_render_begin(uint64_t stream, uint32_t frames, uint32_t timeout_ms, float **buffer);
extern int32_t lbau_render_end(uint64_t stream, uint32_t frames, uint32_t silent);
extern void lbau_stream_info(uint64_t stream, lbau_stream_info_t *out);
extern void lbau_stream_close(uint64_t stream);
extern int32_t lbau_stream_clock(uint64_t stream, double *played, uint64_t *host_ns);
extern int lbau_thread_realtime(uint32_t on);

#define FOURCC(a, b, c, d) ((uint32_t)(a) << 24 | (uint32_t)(b) << 16 | (uint32_t)(c) << 8 | (uint32_t)(d))
enum {
    kSystemObject = 1, kFirstDevice = 100, // device n: 100 + 10 n, its stream: one more
    kNoError = 0,
    kErrNotRunning = FOURCC('s', 't', 'o', 'p'),
    kErrUnspecified = FOURCC('w', 'h', 'a', 't'),
    kErrUnknownProperty = FOURCC('w', 'h', 'o', '?'),
    kErrBadPropertySize = FOURCC('!', 's', 'i', 'z'),
    kErrIllegalOperation = FOURCC('n', 'o', 'p', 'e'),
    kErrBadObject = FOURCC('!', 'o', 'b', 'j'),
    kErrBadDevice = FOURCC('!', 'd', 'e', 'v'),
    kErrUnsupportedOperation = FOURCC('u', 'n', 'o', 'p'),
    kErrUnsupportedFormat = FOURCC('!', 'd', 'a', 't'),
    kScopeGlobal = FOURCC('g', 'l', 'o', 'b'), kScopeInput = FOURCC('i', 'n', 'p', 't'), kScopeOutput = FOURCC('o', 'u', 't', 'p'),
    kWildcard = FOURCC('*', '*', '*', '*'),
};
#define SEL(a, b, c, d) FOURCC(a, b, c, d)

// ---------------------------------------------------------------------------------------------------------------------
// state

typedef struct { AudioDeviceIOProc proc; void *data; volatile int started; } IOProcEntry;
#define MAX_IOPROCS 8
#define MAX_DEVICES 96
typedef struct Device {
    AudioObjectID id;
    int input;                   // records (else plays)
    volatile int alive;          // Windows has it now
    lbau_endpoint endpoint;
    uint32_t backend, rates;     // see lbau_device_t
    char maker[64];
    uint32_t channels;
    IOProcEntry procs[MAX_IOPROCS];
    int heldRunning;             // AudioDeviceStart(device, NULL) without its AudioDeviceStop(device, NULL): the device
                                 // runs although no IOProc is started (see AudioDeviceStart)
    // an output device
    pthread_t thread;
    volatile int running;        // the IO thread is (to be) running; of an input device: it is served
    volatile uint64_t cycle;     // IO cycles done
    volatile double sampleTime;  // sample time of the next cycle
    volatile double base;        // the sample time at which the open stream began (0; more once it had to be opened again)
    // The device clock: the host time (mach_absolute_time, ns) at which the stream's sample 0 played, filtered from the
    // stream positions Windows reports with their QPC instants. Sample n of the stream plays at zeroHost + n / rate.
    volatile double zeroHost;
    volatile int clockValid;
    uint64_t clockResets;
    double clockMaxError;        // largest deviation of a measurement from the model since the last trace line (ns)
    volatile uint64_t stream;
    lbau_stream_info_t info;     // of the open (or last) stream
    float *scratch;              // for a second and further IOProc (their output is mixed in)
    // Frames between the start of a cycle and the time its first frame is heard, as measured on the running stream (Windows'
    // engine lies behind its queue, and its stream latency does not say so): the time stamps and the device's latency.
    double lead, leadRate; uint32_t leadFrames;
    volatile int measured;       // the IO thread is past that measurement
    int servesInput;             // it runs (also) because an input device needs its clock
    // an input device
    struct Device *volatile engine; // the output device whose IO thread serves it
    volatile uint64_t capture;   // the host's input
    float *recorded;             // one cycle, of `served` channels
    uint32_t served;
    int failed;                  // it could not be opened (said once)
    uint32_t latency;            // frames from the recording of a frame to the time in its time stamp; valid with latencyKnown
    int latencyKnown;
} Device;
static Device g_devices[MAX_DEVICES];
static volatile int g_deviceCount;
static double g_rate = 48000;    // one clock domain: every device has the same sample rate and IO size
static uint32_t g_frames = 512;
static AudioObjectID g_defaultOutput, g_defaultInput;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER; // control paths only; the IO threads never take it
static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static int g_trace;
static uint32_t g_powerHint;

static const double kStandardRates[] = {44100, 48000, 88200, 96000, 176400, 192000};
enum { kRates = 6, kSharedRates = 0xF }; // (what a device in shared mode offers besides its own: up to 96 kHz, as before)

// The list of Windows as it is now. A device keeps its number as long as the program runs, also when it goes and comes back.
static void readDevices(void) {
    int seen[MAX_DEVICES] = {0};
    AudioObjectID first[2] = {0, 0};
    for (int input = 0; input < 2; input++) {
        lbau_device_t is;
        for (uint32_t i = 0; lbau_device_at((uint32_t) input, i, &is) == 0; i++) {
            const lbau_endpoint e = is.endpoint;
            if (!e.available || e.channels == 0) continue;
            int n = 0;
            while (n < g_deviceCount && (g_devices[n].input != input || strcmp(g_devices[n].endpoint.uid, e.uid) != 0)) n++;
            if (n == MAX_DEVICES) break;
            Device *d = &g_devices[n];
            const int fresh = n == g_deviceCount;
            if (fresh) { d->id = kFirstDevice + 10 * (AudioObjectID) n; d->input = input; }
            d->endpoint = e; d->channels = e.channels; d->backend = is.backend; d->rates = is.rates; memcpy(d->maker, is.maker, sizeof d->maker); d->maker[sizeof d->maker - 1] = 0;
            if (fresh || !d->alive)
                fprintf(stderr, "LB_HAL %s device %u \"%s\" (%s) %u ch %.0f Hz, periods default/min/fundamental/max %u/%u/%u/%u frames%s\n", input ? "input" : "output", d->id, e.name, d->maker,
                        e.channels, e.rate, e.default_period, e.min_period, e.fundamental_period, e.max_period, i == 0 && is.backend == 0 ? " (default)" : "");
            d->alive = 1; seen[n] = 1;
            if (fresh) g_deviceCount = n + 1;
            if (i == 0 && is.backend == 0) first[input] = d->id; // (Windows' own default; never one that takes a device for itself)
        }
    }
    for (int n = 0; n < g_deviceCount; n++) if (!seen[n] && g_devices[n].alive) { g_devices[n].alive = 0; fprintf(stderr, "LB_HAL device %u is gone\n", g_devices[n].id); }
    g_defaultOutput = first[0]; g_defaultInput = first[1];
}
static Device *deviceOf(AudioObjectID object);
static void *watchDevices(void *context);
static void setup(void) {
    g_trace = getenv("LB_TRACE_HAL") != NULL;
    readDevices();
    Device *d = deviceOf(g_defaultOutput);
    if (d != NULL) g_rate = d->endpoint.rate; else fprintf(stderr, "LB_HAL no Windows output endpoint\n");
    pthread_t watch;
    if (pthread_create(&watch, NULL, watchDevices, NULL) == 0) pthread_detach(watch);
}
static void ready(void) { pthread_once(&g_once, setup); }
// The device with this object, or whose stream it is.
static Device *deviceOf(AudioObjectID object) {
    const uint32_t n = (object - kFirstDevice) / 10, part = (object - kFirstDevice) % 10;
    return object >= kFirstDevice && n < (uint32_t) g_deviceCount && part < 2 ? &g_devices[n] : NULL;
}
static Device *device(AudioObjectID object) { ready(); Device *d = deviceOf(object); return d != NULL && object == d->id ? d : NULL; }

// The sample rates of a device: kStandardRates[i] where bit i is set, and in shared mode the rate of the Windows engine.
static uint32_t ratesOf(Device *d) { return d->rates != 0 ? d->rates : kSharedRates; }
static int listsRate(Device *d, double rate) { for (int i = 0; i < kRates; i++) if ((ratesOf(d) >> i & 1) && kStandardRates[i] == rate) return 1; return 0; }
static int rateSupported(Device *d, double rate) { return listsRate(d, rate) || (d->rates == 0 && rate == d->endpoint.rate); }
// All devices have one rate; a device that does not have it names the one it would run with, and cannot be started before it is set.
static double rateOf(Device *d) { return rateSupported(d, g_rate) ? g_rate : d->endpoint.rate; }

static const char *fourcc(uint32_t v, char *out) {
    for (int i = 0; i < 4; i++) { char c = (char) (v >> (24 - 8 * i)); out[i] = c >= 32 && c < 127 ? c : '?'; }
    out[4] = 0;
    return out;
}

// ---------------------------------------------------------------------------------------------------------------------
// listeners

typedef struct Listener {
    struct Listener *next;
    AudioObjectID object; AudioObjectPropertyAddress address;
    AudioObjectPropertyListenerProc proc; void *data;   // function listener
    void *block; dispatch_queue_t queue;                // block listener (block is retained)
} Listener;
static Listener *g_listeners;
static pthread_mutex_t g_listenerLock = PTHREAD_MUTEX_INITIALIZER;

typedef struct { AudioObjectID object; AudioObjectPropertyAddress address; AudioObjectPropertyListenerProc proc; void *data; void *block; } Notice;
struct BlockLayout { void *isa; int flags, reserved; void (*invoke)(void *, uint32_t, const AudioObjectPropertyAddress *); };
extern void *_Block_copy(const void *);
extern void _Block_release(const void *);

static void deliver(void *context) {
    Notice *n = context;
    if (g_trace) { char s1[5]; fprintf(stderr, "LB_HAL deliver '%s' to listener of object %u\n", fourcc(n->address.mSelector, s1), n->object); }
    if (n->block != NULL) { ((struct BlockLayout *) n->block)->invoke(n->block, 1, &n->address); _Block_release(n->block); }
    else n->proc(n->object, 1, &n->address, n->data);
    free(n);
}
static int matches(const AudioObjectPropertyAddress *want, const AudioObjectPropertyAddress *is) {
    return (want->mSelector == kWildcard || want->mSelector == is->mSelector) &&
           (want->mScope == kWildcard || want->mScope == is->mScope) &&
           (want->mElement == 0xFFFFFFFFu || want->mElement == is->mElement);
}
// A property of an object changed: its listeners are told, each on a queue of its own choosing (never on this thread).
static void notify(AudioObjectID object, uint32_t selector, uint32_t scope) {
    AudioObjectPropertyAddress address = {selector, scope, 0};
    pthread_mutex_lock(&g_listenerLock);
    for (Listener *l = g_listeners; l != NULL; l = l->next) {
        if (l->object != object || !matches(&l->address, &address)) continue;
        Notice *n = calloc(1, sizeof *n);
        n->object = object; n->address = address; n->proc = l->proc; n->data = l->data;
        n->block = l->block != NULL ? _Block_copy(l->block) : NULL;
        dispatch_async_f(l->block != NULL && l->queue != NULL ? l->queue : dispatch_get_global_queue(0, 0), n, deliver);
    }
    pthread_mutex_unlock(&g_listenerLock);
}
static int knownObject(AudioObjectID object) { ready(); return object == kSystemObject || deviceOf(object) != NULL; }
static OSStatus addListener(AudioObjectID object, const AudioObjectPropertyAddress *a, AudioObjectPropertyListenerProc proc, void *data,
                            void *block, dispatch_queue_t queue) {
    if (!knownObject(object)) return kErrBadObject;
    if (a == NULL || (proc == NULL && block == NULL)) return kErrIllegalOperation;
    if (g_trace) { char s1[5], s2[5]; fprintf(stderr, "LB_HAL add listener object %u '%s' scope '%s' %s\n", object, fourcc(a->mSelector, s1), fourcc(a->mScope, s2), block ? "block" : "proc"); }
    Listener *l = calloc(1, sizeof *l);
    l->object = object; l->address = *a; l->proc = proc; l->data = data; l->queue = queue;
    l->block = block != NULL ? _Block_copy(block) : NULL;
    pthread_mutex_lock(&g_listenerLock);
    l->next = g_listeners; g_listeners = l;
    pthread_mutex_unlock(&g_listenerLock);
    return kNoError;
}
static OSStatus removeListener(AudioObjectID object, const AudioObjectPropertyAddress *a, AudioObjectPropertyListenerProc proc, void *data,
                               void *block) {
    if (!knownObject(object)) return kErrBadObject;
    if (a == NULL) return kErrIllegalOperation;
    if (g_trace) { char s1[5], s2[5]; fprintf(stderr, "LB_HAL remove listener object %u '%s' scope '%s'\n", object, fourcc(a->mSelector, s1), fourcc(a->mScope, s2)); }
    pthread_mutex_lock(&g_listenerLock);
    for (Listener **p = &g_listeners; *p != NULL; p = &(*p)->next) {
        Listener *l = *p;
        if (l->object == object && memcmp(&l->address, a, sizeof *a) == 0 &&
            ((block == NULL && l->proc == proc && l->data == data) || (block != NULL && l->block != NULL))) {
            *p = l->next;
            if (l->block != NULL) _Block_release(l->block);
            free(l);
            break;
        }
    }
    pthread_mutex_unlock(&g_listenerLock);
    return kNoError;
}

// ---------------------------------------------------------------------------------------------------------------------
// IO

static double hostTicksPerSecond(void) {
    static double value;
    if (value == 0) { mach_timebase_info_data_t tb; mach_timebase_info(&tb); value = 1e9 * tb.denom / tb.numer; }
    return value;
}

// One measurement of the device clock per IO cycle: where the stream's sample 0 played, from the position Windows
// reports for an instant. Before the stream plays (or without a clock), the first sample of the cycle plays once what
// is queued in front of it has played. The model follows the measurements slowly, so that a late or early wake-up
// does not move the time stamps; a jump (the stream started, the device glitched) resets it.
static int leadKnown(Device *d) { return d->lead > 0 && d->leadRate == g_rate && d->leadFrames == g_frames; }
static double outputLead(Device *d) { return leadKnown(d) ? d->lead : d->info.period_frames + d->info.latency_frames; }
// The host knows it (exclusive mode and ASIO, where nothing but the device's own blocks lies in between), else it is measured.
static void takeLead(Device *d) { if (d->info.lead_frames != 0) { d->lead = d->info.lead_frames; d->leadRate = g_rate; d->leadFrames = g_frames; } }
// Cycles of silence at the first start of a device: how far ahead of its sound a cycle begins, at most. Answers the frames written.
static double measureLead(Device *d, uint32_t frames, double ticksPerFrame) {
    double written = 0, most = 0; int seen = 0; const int least = frames < 480 ? 4 + 4800 / (int) frames : 14, all = least + 60 * 480 / (frames < 480 ? (int) frames : 480); // (small cycles: over ten periods of the engine)
    for (int cycle = 0; d->running && seen < least && cycle < all; cycle++) {
        float *buffer = NULL;
        const int32_t status = lbau_render_begin(d->stream, frames, 200, &buffer);
        if (status != 0) break; // (the loop of the IO thread deals with it)
        double played = 0; uint64_t at = 0;
        const uint64_t now = mach_absolute_time();
        if (lbau_stream_clock(d->stream, &played, &at) == 0 && at != 0 && played > 0 && ++seen > 4) {
            const double lead = written - played * g_rate - ((double) now - (double) at) / ticksPerFrame;
            if (lead > most) most = lead;
        }
        memset(buffer, 0, (size_t) frames * d->channels * sizeof(float));
        if (lbau_render_end(d->stream, frames, 1) != 0) break;
        written += frames;
    }
    if (seen >= least && most > 0 && most < g_rate * 0.5) { d->lead = ceil(most); d->leadRate = g_rate; d->leadFrames = frames; }
    fprintf(stderr, "LB_HAL device %u: a cycle begins up to %.1f frames before its sound (%d measurements, queue and stream latency say %u)\n", d->id, most, seen > 4 ? seen - 4 : 0,
            d->info.period_frames + d->info.latency_frames);
    return written;
}
static void updateClock(Device *d, uint64_t now, double written, double queued, double ticksPerFrame) {
    double played = 0, measured;
    uint64_t at = 0;
    if (lbau_stream_clock(d->stream, &played, &at) == 0 && at != 0 && played > 0)
        measured = (double) at - played * 1e9;
    else
        measured = (double) now + queued * ticksPerFrame - written * ticksPerFrame;
    const double error = measured - d->zeroHost;
    if (!d->clockValid || fabs(error) > 4e6) {
        d->zeroHost = measured;
        d->clockValid = 1;
        d->clockResets++;
        return;
    }
    if (fabs(error) > d->clockMaxError) d->clockMaxError = fabs(error);
    d->zeroHost += error * 0.03;
}

static int servedProcs(Device *d) { int n = 0; for (int i = 0; i < MAX_IOPROCS; i++) n += d->procs[i].proc != NULL && d->procs[i].started; return n; }

// One cycle of an input device on the IO thread of `engine`. `cycleHost`: the host time of the cycle on the output's clock.
// A device that has been started is served in every cycle, with silence while Windows does not give its sound (it went away, another program has it for
// itself, it does not take the format). Clients count on that: Logic puts the input's frames against the output's, and an input that never comes makes
// a negative number of frames there, with which it clears memory that is not its own (the user's crash of 2026-12-26).
static void serveInput(Device *d, double cycleHost, const AudioTimeStamp *now, const AudioTimeStamp *inputTime, const AudioTimeStamp *outputTime, uint32_t frames) {
    const uint64_t capture = d->capture;
    if (d->recorded == NULL) return;
    const int32_t status = capture != 0 ? lbau_input_read(capture, cycleHost, d->recorded) : -1;
    if (status < 0) { // (watchDevices opens it again)
        if (capture != 0) {
            d->capture = 0; lbau_input_close(capture);
            fprintf(stderr, "LB_HAL recording stopped: the device answered %08x\n", (unsigned) status);
        }
        memset(d->recorded, 0, (size_t) frames * d->served * sizeof(float));
    }
    AudioBufferList in = {1, {{d->served, frames * d->served * (uint32_t) sizeof(float), d->recorded}}}, none = {0};
    for (int i = 0; i < MAX_IOPROCS; i++) {
        IOProcEntry *entry = &d->procs[i];
        AudioDeviceIOProc proc = entry->proc;
        if (proc != NULL && entry->started) proc(d->id, now, &in, inputTime, &none, outputTime, entry->data);
    }
}

// The Windows device answered with an error: it went away, or its format was changed in the Windows settings. Its stream is opened again, on the
// device itself or on the default one, until that works or the client stops. Answers 0 when the client has stopped.
static int reopen(Device *d, int32_t status, double *outputOffset) {
    fprintf(stderr, "LB_HAL the device behind %u answered %08x, opening it again\n", d->id, (unsigned) status);
    lbau_stream_close(d->stream); d->stream = 0;
    while (d->running) {
        int32_t hr = 0;
        const uint64_t stream = lbau_stream_open_device(0, d->endpoint.uid, g_rate, d->channels, g_frames, &hr);
        if (stream != 0) {
            lbau_stream_info(stream, &d->info); d->stream = stream; takeLead(d);
            *outputOffset = outputLead(d);
            d->base = d->sampleTime; d->clockValid = 0; // (the sample time goes on)
            return 1;
        }
        usleep(250000);
    }
    return 0;
}
static void *ioThread(void *context) {
    Device *d = context;
    pthread_setname_np("com.apple.audio.IOThread.client");
    int realtime = lbau_thread_realtime(1);
    const uint32_t frames = g_frames, channels = d->channels;
    const double ticksPerFrame = hostTicksPerSecond() / g_rate;
    if (!leadKnown(d)) d->base = d->sampleTime - measureLead(d, frames, ticksPerFrame);
    d->measured = 1;
    double outputOffset = outputLead(d); // from the start of a cycle to the sound of its first frame
    fprintf(stderr, "LB_HAL IO thread started: %u frames, %u ch, %.0f Hz, realtime=%d\n", frames, channels, g_rate, realtime);
    AudioBufferList empty = {0};
    while (d->running) {
        float *buffer = NULL;
        int32_t status = lbau_render_begin(d->stream, frames, 1000, &buffer);
        if (status == 1) continue;                      // nothing was consumed for a second: ask again (or stop)
        if (status != 0) { if (!reopen(d, status, &outputOffset)) break; continue; }
        const uint64_t now = mach_absolute_time();
        const double sampleTime = d->sampleTime;
        // The time stamps come from the device clock, not from when this thread woke up: the wake-ups jitter (and with a
        // converted stream, cycles of `frames` do not line up with the device periods), and clients such as Logic
        // extrapolate the play position from the last cycle's sample time and host time, as on macOS where the HAL's
        // time stamps are those of the device's filtered clock.
        updateClock(d, now, sampleTime - d->base, outputOffset, ticksPerFrame);
        // The device's sample time counts the IO cycles exactly (each cycle advances it by `frames`, as on macOS); a
        // device sample t is stream sample t - outputOffset, which plays at zeroHost + (t - outputOffset) / rate.
        const double zero = d->zeroHost - (d->base + outputOffset) * ticksPerFrame;
        AudioTimeStamp nowStamp = {sampleTime, (uint64_t) (zero + sampleTime * ticksPerFrame), 1.0, 0, {0}, 7, 0};
        AudioTimeStamp inputStamp = {sampleTime - frames, (uint64_t) (zero + (sampleTime - frames) * ticksPerFrame), 1.0, 0, {0}, 7, 0};
        // As on macOS a cycle's input is the IO buffer that ends now and its output the one that begins a buffer later; what
        // the devices take beyond that is their latency (deviceLatency). A client that records adds these four up.
        AudioTimeStamp outputStamp = {sampleTime + frames, (uint64_t) (zero + (sampleTime + frames) * ticksPerFrame), 1.0, 0, {0}, 7, 0};
        const double early = outputOffset < frames ? frames - outputOffset : 0; // (heard before the time above: the input makes up for it)
        for (int i = 0; i < g_deviceCount; i++) if (g_devices[i].input && g_devices[i].engine == d) serveInput(&g_devices[i], zero + (sampleTime - early) * ticksPerFrame, &nowStamp, &inputStamp, &outputStamp, frames);
        memset(buffer, 0, (size_t) frames * channels * sizeof(float));
        int served = 0;
        for (int i = 0; i < MAX_IOPROCS; i++) {
            IOProcEntry *entry = &d->procs[i];
            AudioDeviceIOProc proc = entry->proc;
            if (proc == NULL || !entry->started) continue;
            AudioBufferList out = {1, {{channels, frames * channels * (uint32_t) sizeof(float), buffer}}};
            if (served > 0) {
                // a further client gets a buffer of its own; its output is added to the device buffer
                memset(d->scratch, 0, (size_t) frames * channels * sizeof(float));
                out.mBuffers[0].mData = d->scratch;
            }
            proc(d->id, &nowStamp, &empty, &inputStamp, &out, &outputStamp, entry->data);
            if (served > 0)
                for (uint32_t s = 0; s < frames * channels; s++) buffer[s] += d->scratch[s];
            served++;
        }
        status = lbau_render_end(d->stream, frames, served == 0);
        if (status != 0) { if (!reopen(d, status, &outputOffset)) break; }
        d->sampleTime = sampleTime + frames;
        d->cycle++;
        if (g_trace && d->cycle % 500 == 0) {
            // about every 5 s at 480 frames: cycles, clients served this cycle, and the time each IOProc took
            fprintf(stderr, "LB_HAL io cycle %llu served %d sampleTime %.0f clock resets %llu max error %.3f ms\n", (unsigned long long) d->cycle,
                    served, d->sampleTime, (unsigned long long) d->clockResets, d->clockMaxError / 1e6);
            d->clockMaxError = 0;
        }
    }
    lbau_thread_realtime(0);
    return NULL;
}


// Opens the stream and starts the IO thread (lock held). The error is the HAL's, the Windows code is logged.
static OSStatus startIO(Device *d) {
    int32_t hr = 0;
    if (!rateSupported(d, g_rate)) { fprintf(stderr, "LB_HAL output device %u does not have %.0f Hz\n", d->id, g_rate); return kErrUnsupportedFormat; }
    d->stream = lbau_stream_open_device(0, d->endpoint.uid, g_rate, d->channels, g_frames, &hr);
    if (d->stream == 0) {
        fprintf(stderr, "LB_HAL cannot open output device %u at %.0f Hz, %u frames: %08x\n", d->id, g_rate, g_frames, (unsigned) hr);
        return kErrUnsupportedFormat;
    }
    lbau_stream_info(d->stream, &d->info); takeLead(d);
    free(d->scratch);
    d->scratch = calloc((size_t) g_frames * d->channels, sizeof(float));
    d->sampleTime = 0; d->base = 0; d->cycle = 0; d->measured = 0; d->running = 1;
    d->clockValid = 0; d->clockResets = 0; d->clockMaxError = 0;
    if (pthread_create(&d->thread, NULL, ioThread, d) != 0) {
        d->running = 0; lbau_stream_close(d->stream); d->stream = 0;
        return kErrUnspecified;
    }
    for (int i = 0; i < 500 && !d->measured; i++) usleep(1000); // (its latency is asked for right after the start)
    return kNoError;
}
static void stopIO(Device *d) {
    if (!d->running && d->stream == 0) return;
    d->running = 0;
    pthread_join(d->thread, NULL);
    if (d->stream != 0) { lbau_stream_info(d->stream, &d->info); lbau_stream_close(d->stream); }
    d->stream = 0;
}
static int wanted(Device *d) { return d->heldRunning || servedProcs(d) > 0; }
// Lets a cycle that may still be inside this device's IOProc end.
static void waitCycle(Device *engine) {
    if (engine == NULL || pthread_equal(pthread_self(), engine->thread)) return;
    const uint64_t cycle = engine->cycle;
    for (int i = 0; engine->running && engine->stream != 0 && engine->cycle < cycle + 2 && i < 200; i++) usleep(1000);
}
static OSStatus openInput(Device *d) { // (lock held; not served yet, or served with silence: then its buffer stays)
    int32_t hr = 0;
    d->latencyKnown = 0;
    if (d->engine == NULL) { free(d->recorded); d->served = d->channels; d->recorded = calloc((size_t) g_frames * d->served, sizeof(float)); d->failed = 0; }
    if (d->recorded == NULL) return kErrUnspecified;
    if (!rateSupported(d, g_rate)) { fprintf(stderr, "LB_HAL input device %u does not have %.0f Hz\n", d->id, g_rate); return kErrUnsupportedFormat; }
    lbau_input_info_t info = {0};
    uint64_t capture = lbau_input_open(d->endpoint.uid, g_rate, g_frames, &hr);
    if (capture != 0) {
        lbau_input_info(capture, &info);
        if (info.channels != d->served) { lbau_input_close(capture); capture = 0; hr = -1; } // (another format since it was started)
    }
    if (capture == 0 && !d->failed) fprintf(stderr, "LB_HAL cannot open input device %u at %.0f Hz: %08x, it records silence until that works\n", d->id, g_rate, (unsigned) hr);
    d->failed = capture == 0;
    d->capture = capture;
    return kNoError;
}
static void closeInput(Device *d) { // (lock held)
    Device *engine = d->engine;
    d->engine = NULL; waitCycle(engine);
    const uint64_t capture = d->capture; d->capture = 0;
    if (capture != 0) lbau_input_close(capture);
}
// Everything runs that is wanted, and nothing else (lock held). An input device needs an output device that runs, for its thread and its clock.
static OSStatus arrange(Device *asked) {
    OSStatus status = kNoError;
    Device *engine = NULL;
    int inputs = 0;
    for (int i = 0; i < g_deviceCount; i++) {
        Device *d = &g_devices[i];
        if (d->input) { inputs += wanted(d); continue; }
        if (wanted(d) && !d->running) { const OSStatus s = startIO(d); if (d == asked) status = s; }
        if (wanted(d) && d->running && engine == NULL) engine = d;
    }
    if (inputs > 0 && engine == NULL) { // (nothing plays: the default device is run in silence)
        engine = deviceOf(g_defaultOutput);
        if (engine != NULL && !engine->running && startIO(engine) != kNoError) engine = NULL;
    }
    for (int i = 0; i < g_deviceCount; i++) {
        Device *d = &g_devices[i];
        if (!d->input) continue;
        const int run = wanted(d) && engine != NULL;
        if (d->engine != NULL && (!run || d->engine != engine)) closeInput(d);
        if (run && d->engine == NULL) { const OSStatus s = d->capture != 0 ? kNoError : openInput(d); if (s == kNoError) d->engine = engine; if (d == asked) status = s; }
        else if (wanted(d) && engine == NULL && d == asked) status = kErrNotRunning;
        d->running = d->engine != NULL;
    }
    for (int i = 0; i < g_deviceCount; i++) if (!g_devices[i].input && g_devices[i].running && !wanted(&g_devices[i]) && !(inputs > 0 && &g_devices[i] == engine)) stopIO(&g_devices[i]);
    return status;
}
static int onIOThread(void) { for (int i = 0; i < g_deviceCount; i++) if (!g_devices[i].input && g_devices[i].running && pthread_equal(pthread_self(), g_devices[i].thread)) return 1; return 0; }
static void haltAll(void) { // (lock held)
    for (int i = 0; i < g_deviceCount; i++) if (g_devices[i].input && g_devices[i].engine != NULL) { closeInput(&g_devices[i]); g_devices[i].running = 0; }
    for (int i = 0; i < g_deviceCount; i++) if (!g_devices[i].input) stopIO(&g_devices[i]);
}
// A new sample rate or IO size: applied at once; what runs is restarted with it.
static OSStatus reconfigure(double rate, uint32_t frames) {
    if (onIOThread()) return kErrIllegalOperation; // not from inside an IOProc
    pthread_mutex_lock(&g_lock);
    const int rateChanged = rate != g_rate, framesChanged = frames != g_frames;
    OSStatus status = kNoError;
    if (rateChanged || framesChanged) { haltAll(); g_rate = rate; g_frames = frames; status = arrange(NULL); }
    pthread_mutex_unlock(&g_lock);
    for (int i = 0; i < g_deviceCount; i++) {
        const AudioObjectID id = g_devices[i].id;
        if (rateChanged) {
            notify(id, SEL('n', 's', 'r', 't'), kScopeGlobal);
            notify(id + 1, SEL('s', 'f', 'm', 't'), kScopeGlobal);
            notify(id + 1, SEL('p', 'f', 't', ' '), kScopeGlobal);
        }
        if (framesChanged) notify(id, SEL('f', 's', 'i', 'z'), kScopeGlobal);
    }
    return status;
}
// Devices come and go, and the default ones change.
static void *watchDevices(void *context) {
    pthread_setname_np("LogicBridge.audio.devices");
    uint32_t known = lbau_wait_change(0);
    for (;;) {
        const uint32_t count = lbau_wait_change(1000);
        pthread_mutex_lock(&g_lock); // an input whose device answered with an error is opened again
        for (int i = 0; i < g_deviceCount; i++) if (g_devices[i].input && g_devices[i].engine != NULL && g_devices[i].capture == 0 && g_devices[i].alive) openInput(&g_devices[i]);
        pthread_mutex_unlock(&g_lock);
        if (count == known) continue;
        usleep(300000); // (they come in groups)
        known = lbau_wait_change(0);
        pthread_mutex_lock(&g_lock);
        const AudioObjectID out = g_defaultOutput, in = g_defaultInput;
        int alive[MAX_DEVICES], before = g_deviceCount, list = 0;
        for (int i = 0; i < before; i++) alive[i] = g_devices[i].alive;
        readDevices();
        pthread_mutex_unlock(&g_lock);
        for (int i = 0; i < before; i++) if (alive[i] != g_devices[i].alive) { list = 1; notify(g_devices[i].id, SEL('l', 'i', 'v', 'n'), kScopeGlobal); }
        if (list || g_deviceCount != before) notify(kSystemObject, SEL('d', 'e', 'v', '#'), kScopeGlobal);
        if (out != g_defaultOutput) { notify(kSystemObject, SEL('d', 'O', 'u', 't'), kScopeGlobal); notify(kSystemObject, SEL('s', 'O', 'u', 't'), kScopeGlobal); }
        if (in != g_defaultInput) notify(kSystemObject, SEL('d', 'I', 'n', ' '), kScopeGlobal);
    }
    return context;
}

// ---------------------------------------------------------------------------------------------------------------------
// properties

typedef struct { uint8_t bytes[2048]; uint32_t size; CFTypeRef cf; } Value;
static void put(Value *v, const void *data, uint32_t size) { memcpy(v->bytes + v->size, data, size); v->size += size; }
static void put32(Value *v, uint32_t x) { put(v, &x, 4); }
static void put64f(Value *v, double x) { put(v, &x, 8); }
static void putString(Value *v, const char *utf8) {
    CFStringRef s = CFStringCreateWithCString(NULL, utf8, kCFStringEncodingUTF8);
    if (s == NULL) s = CFStringCreateWithCString(NULL, "", kCFStringEncodingUTF8);
    v->cf = s; put(v, &s, sizeof s);
}
static AudioStreamBasicDescription streamFormat(Device *d, double rate) {
    AudioStreamBasicDescription f = {rate, FOURCC('l', 'p', 'c', 'm'), 1 /*float*/ | 8 /*packed*/, 4 * d->channels, 1, 4 * d->channels,
                                     d->channels, 32, 0};
    return f;
}
static void deviceUID(Device *d, char *out, size_t size) { snprintf(out, size, "LogicBridge:%s", d->endpoint.uid); }
static void modelUID(Device *d, char *out, size_t size) { snprintf(out, size, "LogicBridge:%s", d->backend == 2 ? d->endpoint.uid : d->backend == 1 ? "WASAPI-EX" : "WASAPI"); }
// The smallest IO size, for every device: in shared mode the host spreads the cycles over the period of the Windows engine (lb_audio_shared.inc), so the size
// chosen by the client is the one it gets. There is one IO size for all devices.
enum { kLeastFrames = 32 };
static uint32_t deviceLatency(Device *d) {
    if (d->input) { // what the host's reading adds to one IO cycle: as measured when it has run, else what it will at least be
        lbau_input_info_t info = {0};
        if (d->capture != 0) lbau_input_info(d->capture, &info);
        if (info.ready || info.delay_frames > g_frames) { d->latency = info.delay_frames > g_frames ? (uint32_t) (info.delay_frames - g_frames + 0.5) : 0; d->latencyKnown = 1; }
        return d->latencyKnown ? d->latency : d->endpoint.default_period + (d->backend == 2 ? 0 : 16 + (uint32_t) (g_rate * (d->backend == 1 ? 0.001 : 0.0025)));
    }
    // The sound of a cycle's first frame comes `lead` frames after the cycle's start; the IO buffer (see ioThread) is not part
    // of the latency. Before the stream is opened the engine's default period is the best statement there is.
    if (!leadKnown(d)) return d->backend != 0 ? 0 : d->endpoint.default_period;
    return d->lead > g_frames ? (uint32_t) (d->lead - g_frames) : 0;
}

static OSStatus systemProperty(const AudioObjectPropertyAddress *a, uint32_t qualifierSize, const void *qualifier, Value *v) {
    ready();
    switch (a->mSelector) {
    case SEL('b', 'c', 'l', 's'): put32(v, FOURCC('a', 'o', 'b', 'j')); return kNoError;
    case SEL('c', 'l', 'a', 's'): put32(v, FOURCC('a', 's', 'y', 's')); return kNoError;
    case SEL('s', 't', 'd', 'v'): put32(v, 0); return kNoError;
    case SEL('d', 'e', 'v', '#'): case SEL('o', 'w', 'n', 'd'): for (int i = 0; i < g_deviceCount; i++) if (g_devices[i].alive) put32(v, g_devices[i].id); return kNoError;
    case SEL('d', 'O', 'u', 't'): case SEL('s', 'O', 'u', 't'): put32(v, g_defaultOutput); return kNoError;
    case SEL('d', 'I', 'n', ' '): put32(v, g_defaultInput); return kNoError;
    case SEL('u', 'i', 'd', 'd'): {
        uint32_t found = 0;
        for (int i = 0; qualifier != NULL && qualifierSize >= sizeof(CFStringRef) && *(CFStringRef *) qualifier != NULL && i < g_deviceCount && found == 0; i++) {
            char uid[256]; deviceUID(&g_devices[i], uid, sizeof uid);
            CFStringRef mine = g_devices[i].alive ? CFStringCreateWithCString(NULL, uid, kCFStringEncodingUTF8) : NULL;
            if (mine != NULL && CFEqual(mine, *(CFStringRef *) qualifier)) found = g_devices[i].id;
            if (mine != NULL) CFRelease(mine);
        }
        put32(v, found); return kNoError;
    }
    case SEL('p', 'l', 'g', '#'): case SEL('b', 'o', 'x', '#'): case SEL('c', 'l', 'k', '#'): return kNoError; // empty lists
    case SEL('s', 'l', 'e', 'p'): case SEL('u', 'n', 'l', 'd'): case SEL('i', 'n', 'o', 't'): case SEL('m', 'a', 's', 't'):
        put32(v, 0); return kNoError;
    case SEL('h', 'o', 'g', 'r'): case SEL('u', 's', 'e', 'r'): case SEL('p', 'm', 'u', 't'): put32(v, 1); return kNoError;
    // kAudioHardwarePropertyPowerHint: what the process asked for (0 = none, 1 = favour saving power); kept, not acted on -
    // this HAL never stops a device on its own to save power.
    case SEL('p', 'o', 'w', 'h'): put32(v, g_powerHint); return kNoError;
    default: return kErrUnknownProperty;
    }
}

static OSStatus deviceProperty(Device *d, const AudioObjectPropertyAddress *a, Value *v) {
    // other: the property is asked for the direction that this device does not have
    const int other = d->input ? a->mScope == kScopeOutput : a->mScope == kScopeInput;
    char text[256];
    switch (a->mSelector) {
    case SEL('b', 'c', 'l', 's'): put32(v, FOURCC('a', 'o', 'b', 'j')); return kNoError;
    case SEL('c', 'l', 'a', 's'): put32(v, FOURCC('a', 'd', 'e', 'v')); return kNoError;
    case SEL('s', 't', 'd', 'v'): put32(v, kSystemObject); return kNoError;
    case SEL('l', 'n', 'a', 'm'): case SEL('l', 'm', 'o', 'd'): putString(v, d->endpoint.name); return kNoError;
    case SEL('l', 'm', 'a', 'k'): putString(v, d->maker); return kNoError;
    case SEL('u', 'i', 'd', ' '): deviceUID(d, text, sizeof text); putString(v, text); return kNoError;
    case SEL('m', 'u', 'i', 'd'): modelUID(d, text, sizeof text); putString(v, text); return kNoError;
    case SEL('n', 'a', 'm', 'e'): put(v, d->endpoint.name, (uint32_t) strlen(d->endpoint.name) + 1); return kNoError;
    case SEL('m', 'a', 'k', 'r'): put(v, d->maker, (uint32_t) strlen(d->maker) + 1); return kNoError;
    case SEL('t', 'r', 'a', 'n'): put32(v, FOURCC('b', 'l', 't', 'n')); return kNoError;
    case SEL('r', 'e', 'l', '#'): put32(v, d->id); return kNoError;
    case SEL('c', 'l', 'k', 'd'): put32(v, 0); return kNoError;
    case SEL('l', 'i', 'v', 'n'): put32(v, d->alive ? 1 : 0); return kNoError;
    case SEL('g', 'o', 'i', 'n'): case SEL('g', 'o', 'n', 'e'): put32(v, d->running ? 1 : 0); return kNoError;
    case SEL('d', 'f', 'l', 't'): put32(v, other ? 0 : 1); return kNoError;
    case SEL('s', 'f', 'l', 't'): put32(v, other || d->input ? 0 : 1); return kNoError;
    case SEL('h', 'i', 'd', 'n'): put32(v, 0); return kNoError;
    case SEL('l', 't', 'n', 'c'): put32(v, other ? 0 : deviceLatency(d)); return kNoError;
    case SEL('s', 'a', 'f', 't'): put32(v, 0); return kNoError;
    case SEL('s', 't', 'm', '#'): if (!other) put32(v, d->id + 1); return kNoError;
    case SEL('o', 'w', 'n', 'd'): put32(v, d->id + 1); return kNoError;
    case SEL('c', 't', 'r', 'l'): return kNoError;                      // no controls
    case SEL('n', 's', 'r', 't'): case SEL('a', 'c', 't', ' '): put64f(v, rateOf(d)); return kNoError;
    case SEL('n', 's', 'r', '#'): {
        if (!listsRate(d, d->endpoint.rate)) { AudioValueRange r = {d->endpoint.rate, d->endpoint.rate}; put(v, &r, sizeof r); }
        for (int i = 0; i < kRates; i++) if (ratesOf(d) >> i & 1) {
            AudioValueRange r = {kStandardRates[i], kStandardRates[i]}; put(v, &r, sizeof r);
        }
        return kNoError;
    }
    case SEL('f', 's', 'i', 'z'): put32(v, g_frames); return kNoError;
    case SEL('f', 's', 'z', '#'): { AudioValueRange r = {kLeastFrames, 4096}; put(v, &r, sizeof r); return kNoError; }
    // The byte forms of the buffer size (deprecated, still asked): frames of the output's interleaved 32-bit float stream
    case SEL('b', 's', 'i', 'z'): put32(v, g_frames * d->channels * 4); return kNoError;
    case SEL('b', 's', 'z', '#'): { AudioValueRange r = {(double) kLeastFrames * d->channels * 4.0, 4096.0 * d->channels * 4}; put(v, &r, sizeof r); return kNoError; }
    case SEL('c', 'y', 'c', 'l'): { float one = 1.0f; put(v, &one, 4); return kNoError; }
    case SEL('o', 'i', 'n', 'k'): { int32_t nobody = -1; put(v, &nobody, 4); return kNoError; }
    case SEL('s', 'l', 'a', 'y'): {
        if (other) { put32(v, 0); return kNoError; }
        AudioBufferList list = {1, {{d->channels, g_frames * d->channels * 4, NULL}}};
        put(v, &list, sizeof list); return kNoError;
    }
    case SEL('d', 'c', 'h', '2'): if (other) return kErrUnknownProperty; put32(v, 1); put32(v, d->channels > 1 ? 2 : 1); return kNoError;
    case SEL('s', 'r', 'n', 'd'): {
        if (other || d->channels != 2) return kErrUnknownProperty;
        uint32_t layout[8] = {(101u << 16) | 2 /* kAudioChannelLayoutTag_Stereo */, 0, 0, 0, 0, 0, 0, 0};
        put(v, layout, 32); return kNoError;
    }
    // the pre-10.5 device forms of the stream format properties (Logic's CoreAudio driver still asks them of the device)
    case SEL('s', 'f', 'm', 't'): {
        if (other) return kErrUnknownProperty;
        AudioStreamBasicDescription f = streamFormat(d, rateOf(d)); put(v, &f, sizeof f); return kNoError;
    }
    case SEL('s', 'f', 'm', '#'): {
        if (other) return kNoError;
        if (!listsRate(d, d->endpoint.rate)) { AudioStreamBasicDescription f = streamFormat(d, d->endpoint.rate); put(v, &f, sizeof f); }
        for (int i = 0; i < kRates; i++) if (ratesOf(d) >> i & 1) {
            AudioStreamBasicDescription f = streamFormat(d, kStandardRates[i]); put(v, &f, sizeof f);
        }
        return kNoError;
    }
    default: return kErrUnknownProperty;
    }
}

static OSStatus streamProperty(Device *d, const AudioObjectPropertyAddress *a, Value *v) {
    switch (a->mSelector) {
    case SEL('b', 'c', 'l', 's'): put32(v, FOURCC('a', 'o', 'b', 'j')); return kNoError;
    case SEL('c', 'l', 'a', 's'): put32(v, FOURCC('a', 's', 't', 'r')); return kNoError;
    case SEL('s', 't', 'd', 'v'): put32(v, d->id); return kNoError;
    case SEL('l', 'n', 'a', 'm'): putString(v, d->endpoint.name); return kNoError;
    case SEL('s', 'a', 'c', 't'): put32(v, 1); return kNoError;
    case SEL('s', 'd', 'i', 'r'): put32(v, d->input ? 1 : 0); return kNoError; // 1: input
    case SEL('t', 'e', 'r', 'm'): put32(v, d->input ? FOURCC('m', 'i', 'c', 'r') : FOURCC('s', 'p', 'k', 'r')); return kNoError;
    case SEL('s', 'c', 'h', 'n'): put32(v, 1); return kNoError;
    case SEL('l', 't', 'n', 'c'): put32(v, 0); return kNoError;
    case SEL('s', 'f', 'm', 't'): case SEL('p', 'f', 't', ' '): { AudioStreamBasicDescription f = streamFormat(d, rateOf(d)); put(v, &f, sizeof f); return kNoError; }
    case SEL('s', 'f', 'm', 'a'): case SEL('p', 'f', 't', 'a'): {
        if (!listsRate(d, d->endpoint.rate)) {
            AudioStreamRangedDescription r = {streamFormat(d, d->endpoint.rate), {d->endpoint.rate, d->endpoint.rate}}; put(v, &r, sizeof r);
        }
        for (int i = 0; i < kRates; i++) if (ratesOf(d) >> i & 1) {
            AudioStreamRangedDescription r = {streamFormat(d, kStandardRates[i]), {kStandardRates[i], kStandardRates[i]}}; put(v, &r, sizeof r);
        }
        return kNoError;
    }
    default: return kErrUnknownProperty;
    }
}

static void logUnknown(AudioObjectID object, const AudioObjectPropertyAddress *a, const char *what) {
    static uint32_t seen[64][3]; static int count;
    for (int i = 0; i < count; i++) if (seen[i][0] == object && seen[i][1] == a->mSelector && seen[i][2] == a->mScope) return;
    if (count < 64) { seen[count][0] = object; seen[count][1] = a->mSelector; seen[count][2] = a->mScope; count++; }
    char s1[5], s2[5];
    fprintf(stderr, "LB_HAL unknown property (%s): object %u '%s' scope '%s' element %u\n", what, object, fourcc(a->mSelector, s1),
            fourcc(a->mScope, s2), a->mElement);
}

static OSStatus propertyValue(AudioObjectID object, const AudioObjectPropertyAddress *a, uint32_t qualifierSize, const void *qualifier,
                              Value *v, int quiet) {
    v->size = 0; v->cf = NULL;
    if (a == NULL) return kErrIllegalOperation;
    ready();
    Device *d = deviceOf(object);
    OSStatus status;
    if (object == kSystemObject) status = systemProperty(a, qualifierSize, qualifier, v);
    else if (d != NULL && object == d->id) status = deviceProperty(d, a, v);
    else if (d != NULL) status = streamProperty(d, a, v);
    else return kErrBadObject;
    if (status == kErrUnknownProperty && !quiet) logUnknown(object, a, "get");
    if (g_trace) {
        char s1[5], s2[5];
        fprintf(stderr, "LB_HAL get object %u '%s' scope '%s' element %u -> status %d size %u first %08x\n", object, fourcc(a->mSelector, s1),
                fourcc(a->mScope, s2), a->mElement, (int) status, v->size, v->size >= 4 ? *(uint32_t *) v->bytes : 0);
    }
    return status;
}
static void drop(Value *v) { if (v->cf != NULL) CFRelease(v->cf); v->cf = NULL; }

static CFRunLoopRef g_notificationRunLoop;

EXPORT Boolean AudioObjectHasProperty(AudioObjectID object, const AudioObjectPropertyAddress *address) {
    if (object == kSystemObject && address != NULL && address->mSelector == SEL('r', 'n', 'l', 'p')) return 1;
    Value v;
    OSStatus status = propertyValue(object, address, 0, NULL, &v, 1);
    drop(&v);
    return status == kNoError;
}

EXPORT OSStatus AudioObjectIsPropertySettable(AudioObjectID object, const AudioObjectPropertyAddress *address, Boolean *settable) {
    if (object == kSystemObject && address != NULL && address->mSelector == SEL('r', 'n', 'l', 'p')) { if (settable) *settable = 1; return kNoError; }
    Value v;
    OSStatus status = propertyValue(object, address, 0, NULL, &v, 0);
    drop(&v);
    if (status != kNoError) return status;
    uint32_t s = address->mSelector;
    if (settable)
        *settable = object == kSystemObject ? 0 : object % 10 == 0 ? (s == SEL('n', 's', 'r', 't') || s == SEL('f', 's', 'i', 'z') || s == SEL('b', 's', 'i', 'z') || s == SEL('s', 'f', 'm', 't')) :
                    (s == SEL('s', 'f', 'm', 't') || s == SEL('p', 'f', 't', ' '));
    return kNoError;
}

EXPORT OSStatus AudioObjectGetPropertyDataSize(AudioObjectID object, const AudioObjectPropertyAddress *address, uint32_t qualifierSize,
                                               const void *qualifier, uint32_t *dataSize) {
    if (object == kSystemObject && address != NULL && address->mSelector == SEL('r', 'n', 'l', 'p')) { if (dataSize) *dataSize = sizeof(CFRunLoopRef); return kNoError; }
    Value v;
    OSStatus status = propertyValue(object, address, qualifierSize, qualifier, &v, 0);
    drop(&v);
    if (status == kNoError && dataSize != NULL) *dataSize = v.size;
    return status;
}

EXPORT OSStatus AudioObjectGetPropertyData(AudioObjectID object, const AudioObjectPropertyAddress *address, uint32_t qualifierSize,
                                           const void *qualifier, uint32_t *ioDataSize, void *data) {
    if (ioDataSize == NULL) return kErrIllegalOperation;
    if (object == kSystemObject && address != NULL && address->mSelector == SEL('r', 'n', 'l', 'p')) {
        if (*ioDataSize < sizeof(CFRunLoopRef)) return kErrBadPropertySize;
        if (data != NULL) memcpy(data, &g_notificationRunLoop, sizeof g_notificationRunLoop);
        *ioDataSize = sizeof(CFRunLoopRef);
        return kNoError;
    }
    Value v;
    OSStatus status = propertyValue(object, address, qualifierSize, qualifier, &v, 0);
    if (status != kNoError) return status;
    // An array property is cut to what fits (a caller may ask for the first few items); a single value has to fit whole.
    uint32_t size = v.size;
    if (*ioDataSize < size) {
        uint32_t s = address->mSelector;
        const int isList = s == SEL('d', 'e', 'v', '#') || s == SEL('s', 't', 'm', '#') || s == SEL('n', 's', 'r', '#') || s == SEL('s', 'f', 'm', 'a') ||
                           s == SEL('p', 'f', 't', 'a') || s == SEL('o', 'w', 'n', 'd') || s == SEL('r', 'e', 'l', '#') || s == SEL('n', 'a', 'm', 'e') ||
                           s == SEL('m', 'a', 'k', 'r') || s == SEL('s', 'f', 'm', '#');
        if (!isList) { drop(&v); return kErrBadPropertySize; }
        size = *ioDataSize;
    }
    if (data != NULL) memcpy(data, v.bytes, size);
    else drop(&v);
    *ioDataSize = size;
    return kNoError;                                   // a CF object in the value now belongs to the caller
}

EXPORT OSStatus AudioObjectSetPropertyData(AudioObjectID object, const AudioObjectPropertyAddress *address, uint32_t qualifierSize,
                                           const void *qualifier, uint32_t dataSize, const void *data) {
    if (address == NULL || data == NULL) return kErrIllegalOperation;
    ready();
    Device *d = deviceOf(object);
    const uint32_t s = address->mSelector;
    if (g_trace) { char s1[5]; fprintf(stderr, "LB_HAL set object %u '%s' size %u\n", object, fourcc(s, s1), dataSize); }
    if (object == kSystemObject) {
        if (s == SEL('r', 'n', 'l', 'p') && dataSize >= sizeof(CFRunLoopRef)) { memcpy(&g_notificationRunLoop, data, sizeof g_notificationRunLoop); return kNoError; }
        if (s == SEL('p', 'o', 'w', 'h') && dataSize >= 4) { g_powerHint = *(const uint32_t *) data; return kNoError; }
        return kErrIllegalOperation;
    }
    if (d == NULL) return kErrBadObject;
    const int isDevice = object == d->id;
    if (isDevice && s == SEL('n', 's', 'r', 't')) {
        if (dataSize < 8) return kErrBadPropertySize;
        double rate = *(const double *) data;
        if (!rateSupported(d, rate)) return kErrUnsupportedFormat;
        return reconfigure(rate, g_frames);
    }
    if (isDevice && (s == SEL('f', 's', 'i', 'z') || s == SEL('b', 's', 'i', 'z'))) {
        if (dataSize < 4) return kErrBadPropertySize;
        uint32_t frames = *(const uint32_t *) data;
        if (s == SEL('b', 's', 'i', 'z')) frames /= d->channels * 4;
        if (frames != g_frames) fprintf(stderr, "LB_HAL the client wants %u frames for an IO cycle (now %u)\n", frames, g_frames);
        if (frames < kLeastFrames) frames = kLeastFrames;
        if (frames > 4096) frames = 4096;
        return reconfigure(g_rate, frames);
    }
    if ((!isDevice && (s == SEL('s', 'f', 'm', 't') || s == SEL('p', 'f', 't', ' '))) ||
        (isDevice && s == SEL('s', 'f', 'm', 't') && address->mScope != (d->input ? kScopeOutput : kScopeInput))) {
        if (dataSize < sizeof(AudioStreamBasicDescription)) return kErrBadPropertySize;
        const AudioStreamBasicDescription *f = data;
        if (f->mFormatID != FOURCC('l', 'p', 'c', 'm') || f->mChannelsPerFrame != d->channels || f->mBitsPerChannel != 32 ||
            !(f->mFormatFlags & 1) || !rateSupported(d, f->mSampleRate))
            return kErrUnsupportedFormat;
        return reconfigure(f->mSampleRate, g_frames);
    }
    logUnknown(object, address, "set");
    return kErrUnknownProperty;
}

EXPORT OSStatus AudioObjectAddPropertyListener(AudioObjectID object, const AudioObjectPropertyAddress *a, AudioObjectPropertyListenerProc proc, void *data) {
    return addListener(object, a, proc, data, NULL, NULL);
}
EXPORT OSStatus AudioObjectRemovePropertyListener(AudioObjectID object, const AudioObjectPropertyAddress *a, AudioObjectPropertyListenerProc proc, void *data) {
    return removeListener(object, a, proc, data, NULL);
}
EXPORT OSStatus AudioObjectAddPropertyListenerBlock(AudioObjectID object, const AudioObjectPropertyAddress *a, dispatch_queue_t queue, void *block) {
    return addListener(object, a, NULL, NULL, block, queue);
}
EXPORT OSStatus AudioObjectRemovePropertyListenerBlock(AudioObjectID object, const AudioObjectPropertyAddress *a, dispatch_queue_t queue, void *block) {
    return removeListener(object, a, NULL, NULL, block);
}

// ---------------------------------------------------------------------------------------------------------------------
// IOProcs

static IOProcEntry *findProc(Device *d, void *id) {
    for (int i = 0; i < MAX_IOPROCS; i++) if (d->procs[i].proc != NULL && (id == (void *) &d->procs[i] || id == (void *) d->procs[i].proc)) return &d->procs[i];
    return NULL;
}

EXPORT OSStatus AudioDeviceCreateIOProcID(AudioObjectID object, AudioDeviceIOProc proc, void *data, void **outID) {
    Device *d = device(object);
    if (outID) *outID = NULL;
    if (d == NULL) return kErrBadDevice;
    if (proc == NULL || outID == NULL) return kErrIllegalOperation;
    OSStatus status = kErrIllegalOperation;
    pthread_mutex_lock(&g_lock);
    for (int i = 0; i < MAX_IOPROCS; i++) {
        if (d->procs[i].proc != NULL) continue;
        d->procs[i].data = data; d->procs[i].started = 0; d->procs[i].proc = proc;
        *outID = &d->procs[i]; status = kNoError;
        break;
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
// The pre-10.5 form: the IOProc itself is its ID.
EXPORT OSStatus AudioDeviceAddIOProc(AudioObjectID object, AudioDeviceIOProc proc, void *data) {
    void *id; return AudioDeviceCreateIOProcID(object, proc, data, &id);
}

EXPORT OSStatus AudioDeviceStop(AudioObjectID object, void *procID);

EXPORT OSStatus AudioDeviceDestroyIOProcID(AudioObjectID object, void *procID) {
    Device *d = device(object);
    if (d == NULL) return kErrBadDevice;
    IOProcEntry *entry = findProc(d, procID);
    if (entry == NULL) return kErrIllegalOperation;
    if (entry->started) AudioDeviceStop(object, procID);
    pthread_mutex_lock(&g_lock);
    entry->started = 0;
    waitCycle(d->input ? d->engine : d->running ? d : NULL); // a cycle may still be inside the IOProc
    entry->proc = NULL; entry->data = NULL;
    pthread_mutex_unlock(&g_lock);
    return kNoError;
}
EXPORT OSStatus AudioDeviceRemoveIOProc(AudioObjectID object, AudioDeviceIOProc proc) { return AudioDeviceDestroyIOProcID(object, (void *) proc); }

static void tellRunning(AudioObjectID id) { notify(id, SEL('g', 'o', 'i', 'n'), kScopeGlobal); notify(id, SEL('g', 'o', 'n', 'e'), kScopeGlobal); }
EXPORT OSStatus AudioDeviceStart(AudioObjectID object, void *procID) {
    Device *d = device(object);
    if (d == NULL) return kErrBadDevice;
    OSStatus status = kNoError;
    int began = 0;
    pthread_mutex_lock(&g_lock);
    IOProcEntry *entry = procID != NULL ? findProc(d, procID) : NULL;
    if (procID != NULL && entry == NULL) status = kErrIllegalOperation;
    else {
        const int ran = d->running;
        // A start without an IOProc keeps the device running until the matching stop without an IOProc, whatever
        // IOProcs are started and stopped in between (the HAL's documented use of a NULL IOProc; Logic's driver starts
        // the device this way once and then starts and stops its IOProc). The first version ended the device with the
        // last IOProc, so every IOProc stop sent "device is running" = 0 - which Logic takes for a device that stopped
        // by itself, counts as an overload and answers with a restart: the "Audio engine overloaded" loop.
        if (entry != NULL) entry->started = 1; else d->heldRunning = 1;
        status = arrange(d);
        if (status != kNoError) { if (entry != NULL) entry->started = 0; else d->heldRunning = 0; arrange(NULL); }
        began = !ran && d->running;
    }
    pthread_mutex_unlock(&g_lock);
    if (g_trace) fprintf(stderr, "LB_HAL AudioDeviceStart device %u proc=%p -> %d began=%d\n", object, procID, (int) status, began);
    if (began) tellRunning(object);
    return status;
}

EXPORT OSStatus AudioDeviceStop(AudioObjectID object, void *procID) {
    Device *d = device(object);
    if (d == NULL) return kErrBadDevice;
    if (onIOThread()) {
        // from inside an IOProc: the client stops being called; the device is closed by a later stop from outside
        IOProcEntry *self = findProc(d, procID);
        if (self != NULL) self->started = 0;
        return kNoError;
    }
    pthread_mutex_lock(&g_lock);
    const int ran = d->running;
    IOProcEntry *entry = procID != NULL ? findProc(d, procID) : NULL;
    if (entry != NULL) entry->started = 0;
    if (procID == NULL) d->heldRunning = 0;
    arrange(NULL);
    const int ended = ran && !d->running;
    pthread_mutex_unlock(&g_lock);
    if (g_trace) fprintf(stderr, "LB_HAL AudioDeviceStop device %u proc=%p ended=%d\n", object, procID, ended);
    if (ended) tellRunning(object);
    return kNoError;
}

EXPORT OSStatus AudioDeviceGetCurrentTime(AudioObjectID object, AudioTimeStamp *outTime) {
    Device *d = device(object);
    if (d == NULL) return kErrBadDevice;
    if (outTime == NULL) return kErrIllegalOperation;
    if (d->input) d = d->engine;
    if (d == NULL || !d->running) return kErrNotRunning;
    memset(outTime, 0, sizeof *outTime);
    // the sample the device plays now, from the device clock
    const uint64_t now = mach_absolute_time();
    double sample = d->sampleTime;
    if (d->clockValid) {
        // the device sample time (stream sample + the queue in front of a cycle, see ioThread) of the sample playing now
        const double offset = outputLead(d);
        const double playing = ((double) now - d->zeroHost) * g_rate / 1e9 + offset + d->base;
        if (playing < sample) sample = playing;
    }
    outTime->mSampleTime = sample; outTime->mHostTime = now; outTime->mRateScalar = 1.0; outTime->mFlags = 7;
    return kNoError;
}

// Aggregate devices are not implemented.
EXPORT OSStatus AudioHardwareCreateAggregateDevice(CFDictionaryRef description, AudioObjectID *outDevice) {
    if (outDevice) *outDevice = 0;
    return kErrUnsupportedOperation;
}
EXPORT OSStatus AudioHardwareDestroyAggregateDevice(AudioObjectID device) { return kErrUnsupportedOperation; }
EXPORT OSStatus AudioHardwareUnload(void) { return kNoError; }

// The pre-10.5 API.
EXPORT OSStatus AudioHardwareGetPropertyInfo(uint32_t selector, uint32_t *size, Boolean *writable) {
    AudioObjectPropertyAddress a = {selector, kScopeGlobal, 0};
    if (writable) *writable = selector == SEL('r', 'n', 'l', 'p');
    return AudioObjectGetPropertyDataSize(kSystemObject, &a, 0, NULL, size);
}
EXPORT OSStatus AudioHardwareGetProperty(uint32_t selector, uint32_t *size, void *data) {
    AudioObjectPropertyAddress a = {selector, kScopeGlobal, 0};
    return AudioObjectGetPropertyData(kSystemObject, &a, 0, NULL, size, data);
}
EXPORT OSStatus AudioDeviceGetPropertyInfo(AudioObjectID device, uint32_t channel, Boolean isInput, uint32_t selector, uint32_t *size, Boolean *writable) {
    AudioObjectPropertyAddress a = {selector, isInput ? kScopeInput : kScopeOutput, channel};
    if (writable) AudioObjectIsPropertySettable(device, &a, writable);
    return AudioObjectGetPropertyDataSize(device, &a, 0, NULL, size);
}
EXPORT OSStatus AudioDeviceGetProperty(AudioObjectID device, uint32_t channel, Boolean isInput, uint32_t selector, uint32_t *size, void *data) {
    AudioObjectPropertyAddress a = {selector, isInput ? kScopeInput : kScopeOutput, channel};
    return AudioObjectGetPropertyData(device, &a, 0, NULL, size, data);
}
EXPORT OSStatus AudioDeviceSetProperty(AudioObjectID device, const AudioTimeStamp *when, uint32_t channel, Boolean isInput, uint32_t selector,
                                       uint32_t size, const void *data) {
    AudioObjectPropertyAddress a = {selector, isInput ? kScopeInput : kScopeOutput, channel};
    return AudioObjectSetPropertyData(device, &a, 0, NULL, size, data);
}
// The old listener form has another callback signature; nothing here has needed it.
EXPORT OSStatus AudioDeviceAddPropertyListener() { return kErrUnsupportedOperation; }
EXPORT OSStatus AudioDeviceRemovePropertyListener() { return kErrUnsupportedOperation; }

// Host time is mach_absolute_time, as on macOS.
EXPORT uint64_t AudioGetCurrentHostTime(void) { return mach_absolute_time(); }
EXPORT double AudioGetHostClockFrequency(void) { return hostTicksPerSecond(); }
EXPORT uint64_t AudioConvertHostTimeToNanos(uint64_t t) {
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    return (uint64_t) ((__uint128_t) t * tb.numer / tb.denom);
}
EXPORT uint64_t AudioConvertNanosToHostTime(uint64_t n) {
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    return (uint64_t) ((__uint128_t) n * tb.denom / tb.numer);
}
