// LogicBridge: the Audio Unit that stands for one Windows plug-in (part of lb_audiounits.m; the host's side is runtime/lb_vst3.hpp).
enum { kMostBusses = 32, kMostChannels = 256 };
typedef struct { V3Param v; Float32 max; UInt32 clump; double value; } Value;
typedef struct { int channels; Format format; Callback callback; Connection from; char name[128]; } Bus;
// The values of a plug-in. Threads look things up in it without a lock: a new list replaces the old one at once, has room for all that
// was in it, and the old one is freed later.
typedef struct Table { struct Table *older; double since; int count, *order; Value values[]; } Table;
@interface LBTurns : NSObject { @public pthread_mutex_t lock; struct Plug *plug, *over; BOOL busy; } @end // the timer holds it; `plug` is NULL when the unit is gone, `over` what a unit closed during a turn leaves for its end
typedef struct Plug {
    Interface calls; ComponentRef component; // (AudioComponentInstanceNew writes it: must follow `calls`)
    Unit self; void *v3; int entry;
    Bus in[kMostBusses], out[kMostBusses]; int ins, outs, midiIns; BOOL notes; // notes: a MIDI effect; its one output here is silent and not one of the plug-in's
    ChannelInfo channels[16]; int channelCount;
    UInt32 wideOuts; BOOL wide; float *wideIn, *wideOut; // mono by way of stereo: a bit for each number of outputs (1, 2) the plug-in takes with one input, but gives only silence for
    Table * volatile table; LBTurns *turns; NSMutableArray *clumps; int programs /* index of the program parameter or -1 */, bypass /* the same */;
    BOOL initialized, bypassed, offline; double restarted; UInt32 maxFrames; double latency; HostCallbacks host; Preset preset; OSStatus lastError; double lastSample;
    // render thread, and whoever sends notes
    pthread_mutex_t lock; V3Midi midi[1024]; int midiCount; V3Change changes[1024]; int changeCount;
    float *space; float *channelIn[kMostChannels], *channelOut[kMostChannels]; double doneSample; BOOL done; UInt32 doneFrames, given /* a bit for each output that was asked for in this turn */; int64_t steady;
    struct { UInt32 id; PropertyListener proc; void *ref; } listeners[64]; int listenerCount;
    Callback notify[16]; int notifyCount;
    Callback midiOut; CFRunLoopTimerRef timer; id view; // (not retained; the view tells when it goes)
} Plug;

static Format standard(double rate, int channels) { return (Format) {rate, 'lpcm', 1 | 8 | 32, 4, 1, 4, (UInt32) channels, 32, 0}; } // float, packed, a buffer for each channel
static void changed(Plug *p, UInt32 property, UInt32 scope, UInt32 element) {
    for (int i = 0; i < p->listenerCount; i++) if (p->listeners[i].id == property) p->listeners[i].proc(p->listeners[i].ref, p->self, property, scope, element);
    UnitEvent e = {kEventProperty}; e.at.property.unit = p->self; e.at.property.id = property; e.at.property.scope = scope; e.at.property.element = element;
    announce(NULL, NULL, &e, 0);
}
static int indexOf(Plug *p, UInt32 id) { Table *t = p->table; int a = 0, b = t->count; while (a < b) { int m = (a + b) / 2; if (t->values[t->order[m]].v.id < id) a = m + 1; else b = m; } return a < t->count && t->values[t->order[a]].v.id == id ? t->order[a] : -1; }
static double toNormal(const Value *v, Float32 x) { double n = v->v.steps > 0 ? x / v->v.steps : x; return n < 0 ? 0 : n > 1 ? 1 : n; }
static Float32 fromNormal(const Value *v, double n) { return v->v.steps > 0 ? (Float32) fmin(v->v.steps, floor(n * (v->v.steps + 1))) : (Float32) n; }
static void fetchValues(Plug *p) { for (int i = 0; i < p->table->count; i++) p->table->values[i].value = lbv3_param_get(p->v3, p->table->values[i].v.id); }
static Value *sSorting;
static int byId(const void *a, const void *b) { UInt32 x = sSorting[*(const int *) a].v.id, y = sSorting[*(const int *) b].v.id; return x < y ? -1 : x > y; }
static void freeTables(Table *t) { while (t) { Table *o = t->older; free(t->order); free(t); t = o; } }
static void readValues(Plug *p) {
    Table *old = p->table; const int n = lbv3_param_count(p->v3), room = (old && old->count > n ? old->count : n) + 1; const double now = CFAbsoluteTimeGetCurrent();
    Table *t = calloc(1, sizeof *t + (size_t) room * sizeof *t->values); t->order = calloc((size_t) room, sizeof *t->order);
    int programs = -1, bypass = -1;
    [p->clumps removeAllObjects];
    for (int i = 0; i < n; i++) {
        Value *v = &t->values[t->count];
        if (lbv3_param(p->v3, i, &v->v) != 0) continue;
        v->max = v->v.steps > 0 ? v->v.steps : 1;
        if (v->v.group[0]) { NSString *g = [NSString stringWithUTF8String: v->v.group]; if (g) { NSUInteger at = [p->clumps indexOfObject: g]; if (at == NSNotFound) { at = [p->clumps count]; [p->clumps addObject: g]; } v->clump = (UInt32) at + 1; } }
        if (v->v.flags & kV3Program && v->v.steps > 0 && programs < 0) programs = t->count;
        if (v->v.flags & kV3Bypass && bypass < 0) bypass = t->count;
        t->order[t->count] = t->count; t->count++;
    }
    pthread_mutex_lock(&sLock); sSorting = t->values; qsort(t->order, (size_t) t->count, sizeof *t->order, byId); pthread_mutex_unlock(&sLock);
    for (int i = 0; i < t->count; i++) t->values[i].value = lbv3_param_get(p->v3, t->values[i].v.id);
    t->older = old; if (old) old->since = now;
    for (Table *k = old; k; k = k->older) if (k->older && now - k->older->since > 10) { freeTables(k->older); k->older = NULL; }
    p->programs = programs; p->bypass = bypass; __sync_synchronize(); p->table = t;
}

// Off and on again, as the plug-in may ask (or a bus came or went).
static OSStatus again(Plug *p) {
    if (!p->initialized) return noErr;
    p->restarted = CFAbsoluteTimeGetCurrent();
    lbv3_activate(p->v3, 0, 0, 0, 0);
    for (int i = 1; i < p->ins; i++) lbv3_activate_bus(p->v3, 0, 0, i, p->in[i].callback.proc != NULL || p->in[i].from.source != NULL);
    return lbv3_activate(p->v3, 1, p->outs ? p->out[0].format.rate : 44100, (int32_t) p->maxFrames, p->offline) == 0 ? noErr : kFailedInit;
}
// ---- what the plug-in tells its host, looked at 30 times a second on the main thread
static void toView(id view, SEL selector, int w, int h);
static void tick(LBTurns *turns) {
    Plug *p = turns->plug; V3Note n;
    for (int i = 0; i < 4096 && turns->plug && lbv3_next_note(p->v3, &n) == 1; i++) { // (whoever listens may close the unit)
        UnitEvent e = {n.kind == kNoteBegin ? kEventBegin : n.kind == kNoteEnd ? kEventEnd : kEventValue}; e.at.parameter = (ParameterRef) {p->self, n.id, kGlobal, 0};
        int at = indexOf(p, n.id);
        switch (n.kind) {
        case kNoteValue: if (at < 0) break; p->table->values[at].value = n.value; announce(NULL, NULL, &e, fromNormal(&p->table->values[at], n.value)); break;
        case kNoteBegin: case kNoteEnd: if (at >= 0) announce(NULL, NULL, &e, fromNormal(&p->table->values[at], p->table->values[at].value)); break;
        case kNoteRestart:
            TRACE("restart %x\n", (unsigned) n.a);
            // (A plug-in may say the same again while it is switched on: only a latency that is new is a reason to.)
            // (Nor does one that asks for it each time get into a circle.)
            if ((n.a & 3 && CFAbsoluteTimeGetCurrent() - p->restarted > 0.5) || (n.a & 8 && lbv3_latency(p->v3) != p->latency)) again(p);
            if (n.a & 11) { const double l = lbv3_latency(p->v3); if (l != p->latency || n.a & 8) { p->latency = l; changed(p, kLatency, kGlobal, 0); } }
            if (turns->plug && n.a & 49) { lbv3_params_again(p->v3); readValues(p); changed(p, kParameterList, kGlobal, 0); changed(p, kParameterInfo, kGlobal, 0); }
            if (turns->plug && n.a & 4) { fetchValues(p); e.type = kEventValue; for (int k = 0; k < p->table->count; k++) { e.at.parameter.id = p->table->values[k].v.id; announce(NULL, NULL, &e, fromNormal(&p->table->values[k], p->table->values[k].value)); } }
            break;
        case kNoteResize: if (p->view) toView(p->view, sel_registerName("lbPlugInWants:height:"), n.a, n.b); break;
        case kNoteMidi: if (p->midiOut.proc) { // (a packet list with one packet)
            struct __attribute__((packed)) { UInt32 count; UInt64 time; UInt16 length; UInt8 data[256]; } list = {1, 0, 3, {(UInt8) n.id, (UInt8) (n.id >> 8), (UInt8) (n.id >> 16)}};
            Stamp now = {.sample = p->lastSample, .flags = 1}; ((MidiOutput) (void *) p->midiOut.proc)(p->midiOut.ref, &now, 0, &list); } break;
        }
    }
    if (turns->plug && p->view) toView(p->view, sel_registerName("lbPlugInFollow"), 0, 0);
}

// ---- processing
static OSStatus plugInitialize(Plug *p) {
    if (p->initialized) return noErr;
    int32_t in[kMostBusses], out[kMostBusses];
    for (int i = 0; i < p->ins; i++) in[i] = p->in[i].channels;
    for (int i = 0; i < p->outs; i++) out[i] = p->out[i].channels;
    const int asked = p->outs ? out[0] : 0;
    p->wide = p->ins && p->outs && in[0] == 1 && asked <= 2 && p->wideOuts >> asked & 1; if (p->wide) in[0] = out[0] = 2;
    { int a = 0, b = 0; for (int i = 0; i < p->ins; i++) a += in[i]; for (int i = 0; i < p->outs; i++) b += out[i]; if (a > kMostChannels || b > kMostChannels) return kFailedInit; }
    if (!p->notes && lbv3_arrange(p->v3, in, p->ins, out, p->outs) != 0) { TRACE("arrangement refused (in %d, out %d)\n", p->ins ? in[0] : 0, p->outs ? out[0] : 0); if ((p->ins && in[0] != p->in[0].channels) || (p->outs && out[0] != p->out[0].channels)) return kBadFormat; }
    if (p->wide) { if (in[0] != 2 || out[0] != 2) return kBadFormat; in[0] = 1; out[0] = asked; }
    int total = 0; for (int i = 0; i < p->ins; i++) { p->in[i].channels = in[i]; total += in[i]; } for (int i = 0; i < p->outs; i++) { p->out[i].channels = out[i]; total += out[i]; }
    if (total > 2 * kMostChannels) return kFailedInit;
    // A second input (side chain) is on when something is connected to it.
    for (int i = 1; i < p->ins; i++) lbv3_activate_bus(p->v3, 0, 0, i, p->in[i].callback.proc != NULL || p->in[i].from.source != NULL);
    for (int i = 1; i < p->outs; i++) lbv3_activate_bus(p->v3, 0, 1, i, 1);
    const double rate = p->outs ? p->out[0].format.rate : 44100;
    if (lbv3_activate(p->v3, 1, rate, (int32_t) p->maxFrames, p->offline) != 0) return kFailedInit;
    free(p->space); p->space = calloc((size_t) (total + 3) * (p->maxFrames + 16), sizeof(float));
    int a = 0, b = 0; float *at = p->space;
    for (int i = 0; i < p->ins; i++) for (int c = 0; c < p->in[i].channels && a < kMostChannels; c++, at += p->maxFrames + 16) p->channelIn[a++] = at;
    for (int i = 0; i < p->outs; i++) for (int c = 0; c < p->out[i].channels && b < kMostChannels; c++, at += p->maxFrames + 16) p->channelOut[b++] = at;
    p->wideIn = at; p->wideOut = at + p->maxFrames + 16;
    p->latency = lbv3_latency(p->v3);
    p->done = NO; p->initialized = YES;
    return noErr;
}
static OSStatus plugUninitialize(Plug *p) { if (p->initialized) { p->initialized = NO; lbv3_activate(p->v3, 0, 0, 0, 0); } return noErr; }
static OSStatus plugReset(Plug *p, UInt32 scope, UInt32 element) {
    if (!p->initialized) return noErr;
    pthread_mutex_lock(&p->lock); p->midiCount = 0; p->done = NO; pthread_mutex_unlock(&p->lock);
    lbv3_restart(p->v3); return noErr; // (at the next turn: what sounds on is forgotten; the plug-in is not switched off and on for it, which takes some of them most of a second)
}
static void transport(Plug *p, const Stamp *at, UInt32 frames, V3Transport *t) {
    *t = (V3Transport) {.rate = p->outs ? p->out[0].format.rate : 44100, .tempo = 120, .numerator = 4, .denominator = 4, .samples = (int64_t) at->sample, .continuous = p->steady};
    HostCallbacks *h = &p->host; Float64 beat = 0, tempo = 0;
    if (h->beat && h->beat(h->ref, &beat, &tempo) == noErr) { t->beat = beat; if (tempo > 0) t->tempo = tempo; t->valid = 1; }
    UInt32 delta = 0, under = 0; Float32 over = 0; Float64 down = 0;
    if (h->bar && h->bar(h->ref, &delta, &over, &under, &down) == noErr) { if (over > 0 && under > 0) { t->numerator = (int32_t) over; t->denominator = (int32_t) under; } t->barBeat = down; }
    Boolean playing = 0, recording = 0, moved = 0, cycling = 0; Float64 sample = 0, from = 0, to = 0;
    if ((h->transport2 && h->transport2(h->ref, &playing, &recording, &moved, &sample, &cycling, &from, &to) == noErr) || (h->transport && h->transport(h->ref, &playing, &moved, &sample, &cycling, &from, &to) == noErr)) {
        t->playing = playing; t->recording = recording; t->cycling = cycling; t->samples = (int64_t) sample; t->cycleStart = from; t->cycleEnd = to;
    }
}
static OSStatus pull(Plug *p, int bus, float **to, const Stamp *at, UInt32 frames) {
    Bus *b = &p->in[bus];
    char room[sizeof(UInt32) * 2 + sizeof(Buffer) * kMostChannels]; Buffers *l = (Buffers *) room;
    l->count = (UInt32) b->channels;
    for (int c = 0; c < b->channels; c++) l->at[c] = (Buffer) {1, frames * 4, to[c]};
    UInt32 flags = 0; OSStatus r = kNoConnection;
    if (b->from.source) r = AudioUnitRender(b->from.source, &flags, at, b->from.sourceBus, frames, l);
    else if (b->callback.proc) r = b->callback.proc(b->callback.ref, &flags, at, (UInt32) bus, frames, l);
    if (r != noErr || flags & kRenderSilence) { for (int c = 0; c < b->channels; c++) memset(to[c], 0, frames * 4); return r; }
    for (int c = 0; c < b->channels; c++) if (l->at[c].data != to[c] && l->at[c].data != NULL) memcpy(to[c], l->at[c].data, frames * 4);
    return noErr;
}
// A MIDI effect: what it plays goes to whoever set the callback, in packets whose times are frames of this turn. One that doesn't answer lets everything through.
static void playNotes(Plug *p, V3Process *x, const Stamp *at, const V3Midi *given) {
    enum { most = 1024 }; static __thread V3Midi made[most]; int32_t n = 0;
    if (lbv3_process_midi(p->v3, x, made, most, &n) != 0 || (p->bypassed && p->bypass < 0)) { n = x->midiCount; memcpy(made, given, (size_t) n * sizeof *made); for (int i = 0; i < x->changeCount; i++) lbv3_param_set(p->v3, x->changes[i].id, x->changes[i].value, 0); }
    if (n) TRACE("MIDI effect: %d in, %d out (first %02x %d %d at %d)%s\n", x->midiCount, n, made[0].status, made[0].data1, made[0].data2, made[0].offset, p->midiOut.proc ? "" : ", nobody listens");
    if (!n || !p->midiOut.proc) return;
    static __thread UInt8 room[8 + most * 16]; UInt32 count = 0; UInt8 *w = room + 4;
    for (int i = 0; i < n; i++, count++) { // MIDIPacketList: a time, a length and the bytes, one right after the other (as on every Mac with an Intel processor)
        const UInt64 when = (UInt64) made[i].offset; const int kind = made[i].status & 0xF0; const UInt16 length = kind == 0xC0 || kind == 0xD0 ? 2 : 3;
        memcpy(w, &when, 8); memcpy(w + 8, &length, 2); w[10] = made[i].status; w[11] = made[i].data1; w[12] = made[i].data2; w += 10 + length;
    }
    memcpy(room, &count, 4); ((MidiOutput) (void *) p->midiOut.proc)(p->midiOut.ref, at, 0, (void *) room);
}
static OSStatus work(Plug *p, const Stamp *at, UInt32 frames) {
    float **ch = p->channelIn; OSStatus r = noErr;
    for (int i = 0; i < p->ins; i++) { OSStatus one = p->in[i].from.source || p->in[i].callback.proc || i == 0 ? pull(p, i, ch, at, frames) : noErr; if (i == 0) r = one; ch += p->in[i].channels; }
    if (r != noErr) return r;
    V3Transport t; transport(p, at, frames, &t); p->steady += frames;
    int32_t in[kMostBusses], out[kMostBusses]; for (int i = 0; i < p->ins; i++) in[i] = p->in[i].channels; for (int i = 0; i < p->outs; i++) out[i] = p->out[i].channels;
    pthread_mutex_lock(&p->lock); // (held only to add an event)
    static __thread V3Midi midi[1024]; static __thread V3Change changes[1024];
    int notes = p->midiCount, sets = p->changeCount;
    memcpy(midi, p->midi, (size_t) notes * sizeof *midi); memcpy(changes, p->changes, (size_t) sets * sizeof *changes); p->midiCount = p->changeCount = 0;
    pthread_mutex_unlock(&p->lock);
    for (int i = 0; i < notes; i++) if (midi[i].offset >= (int) frames) midi[i].offset = (int) frames - 1;
    for (int i = 1; i < notes; i++) { V3Midi m = midi[i]; int k = i; while (k > 0 && midi[k - 1].offset > m.offset) { midi[k] = midi[k - 1]; k--; } midi[k] = m; }
    for (int i = 0; i < sets; i++) if (changes[i].offset >= (int) frames) changes[i].offset = (int) frames - 1;
    float **from = p->channelIn, **to = p->channelOut, *wideFrom[kMostChannels + 1], *wideTo[kMostChannels + 1]; const int inputs = in[0], outputs = out[0];
    if (p->wide) { // the plug-in works in stereo, with the same sound on both sides
        memcpy(p->wideIn, p->channelIn[0], frames * 4); wideFrom[0] = p->channelIn[0]; wideFrom[1] = p->wideIn; memcpy(wideFrom + 2, p->channelIn + 1, (kMostChannels - 1) * sizeof *wideFrom); in[0] = 2; from = wideFrom;
        if (outputs == 1) { wideTo[0] = p->channelOut[0]; wideTo[1] = p->wideOut; memcpy(wideTo + 2, p->channelOut + 1, (kMostChannels - 1) * sizeof *wideTo); out[0] = 2; to = wideTo; }
    }
    V3Process x = {(int32_t) frames, p->ins, p->notes ? 0 : p->outs, notes, sets, p->offline, in, out, from, to, midi, changes, &t, 0};
    if (p->notes) { playNotes(p, &x, at, midi); return noErr; }
    if (lbv3_process(p->v3, &x) != 0) {
        for (int i = 0; i < sets; i++) lbv3_param_set(p->v3, changes[i].id, changes[i].value, 0); // (it was being switched off and on: they are for the next turn)
        int n = 0; for (int i = 0; i < p->outs; i++) n += out[i]; for (int c = 0; c < n && c < kMostChannels; c++) memset(p->channelOut[c], 0, frames * 4); }
    if (p->wide) { in[0] = inputs; out[0] = outputs; }
    if (p->bypassed && p->bypass < 0 && p->ins && p->outs) for (int c = 0; c < out[0]; c++) if (in[0]) memcpy(p->channelOut[c], p->channelIn[c < in[0] ? c : in[0] - 1], frames * 4);
    return noErr;
}
static OSStatus plugRender(Plug *p, UInt32 *flags, const Stamp *at, UInt32 bus, UInt32 frames, Buffers *data) {
    if (!p->initialized) return kNotInitialized;
    if (bus >= (UInt32) p->outs) return kBadElement;
    if (frames > p->maxFrames) { p->lastError = kTooManyFrames; return kTooManyFrames; }
    for (int i = 0; i < p->notifyCount; i++) { UInt32 f = *flags | kRenderPre; p->notify[i].proc(p->notify[i].ref, &f, at, bus, frames, data); }
    OSStatus r = noErr;
    if (!p->done || at->sample != p->doneSample || frames != p->doneFrames || p->given >> bus & 1) { p->given = 0; r = work(p, at, frames); p->done = r == noErr; p->doneSample = at->sample; p->doneFrames = frames; p->lastSample = at->sample; } // (the other outputs come from the same turn)
    p->given |= 1u << bus;
    if (r == noErr) {
        int first = 0; for (UInt32 i = 0; i < bus; i++) first += p->out[i].channels;
        const int channels = p->out[bus].channels;
        for (UInt32 c = 0; c < data->count; c++) {
            float *from = (int) c < channels ? p->channelOut[first + c] : channels ? p->channelOut[first] : p->space;
            if (data->at[c].data == NULL) data->at[c].data = from; else memcpy(data->at[c].data, from, frames * 4);
            data->at[c].bytes = frames * 4;
        }
        *flags &= ~(UInt32) kRenderSilence;
    } else p->lastError = r;
    for (int i = 0; i < p->notifyCount; i++) { UInt32 f = *flags | kRenderPost | (r != noErr ? kRenderPostError : 0); p->notify[i].proc(p->notify[i].ref, &f, at, bus, frames, data); }
    return r;
}

// ---- values and notes
static OSStatus plugGetValue(Plug *p, UInt32 id, UInt32 scope, UInt32 element, Float32 *value) { int i = indexOf(p, id); if (scope != kGlobal) return kBadScope; if (i < 0 || !value) return kBadParameter; *value = fromNormal(&p->table->values[i], p->table->values[i].value); return noErr; }
static OSStatus plugSetValue(Plug *p, UInt32 id, UInt32 scope, UInt32 element, Float32 value, UInt32 offset) {
    int i = indexOf(p, id);
    if (scope != kGlobal) return kBadScope;
    if (i < 0) return kBadParameter;
    const double n = toNormal(&p->table->values[i], value);
    p->table->values[i].value = n;
    BOOL told = NO;
    if (p->initialized) { pthread_mutex_lock(&p->lock); if (p->changeCount < (int) COUNT(p->changes)) { p->changes[p->changeCount++] = (V3Change) {id, (int32_t) offset, n}; told = YES; } pthread_mutex_unlock(&p->lock); }
    lbv3_param_set(p->v3, id, n, told);
    return noErr;
}
static OSStatus plugSchedule(Plug *p, const void *events, UInt32 count) {
    const struct { UInt32 scope, element, id, type; union { struct { SInt32 start; UInt32 length; Float32 from, to; } ramp; struct { UInt32 offset; Float32 value; } now; } v; } *e = events;
    for (UInt32 i = 0; i < count; i++) {
        if (e[i].type == 1) plugSetValue(p, e[i].id, e[i].scope, e[i].element, e[i].v.now.value, e[i].v.now.offset);
        else { plugSetValue(p, e[i].id, e[i].scope, e[i].element, e[i].v.ramp.from, e[i].v.ramp.start > 0 ? (UInt32) e[i].v.ramp.start : 0); plugSetValue(p, e[i].id, e[i].scope, e[i].element, e[i].v.ramp.to, (UInt32) e[i].v.ramp.start + e[i].v.ramp.length); }
    }
    return noErr;
}
static OSStatus plugMidi(Plug *p, UInt32 status, UInt32 a, UInt32 b, UInt32 offset) {
    pthread_mutex_lock(&p->lock);
    if (p->midiCount < (int) COUNT(p->midi)) p->midi[p->midiCount++] = (V3Midi) {(int32_t) offset, (uint8_t) status, (uint8_t) (a & 127), (uint8_t) (b & 127), 0};
    pthread_mutex_unlock(&p->lock);
    return noErr;
}
static OSStatus plugSysEx(Plug *p, const UInt8 *data, UInt32 length) { return noErr; }
static OSStatus plugMidiList(Plug *p, UInt32 offset, const void *list) { // MIDIEventList: protocol, packets of a time, a word count and words
    const UInt8 *at = list; UInt32 packets; memcpy(&packets, at + 4, 4); at += 8;
    for (UInt32 i = 0; i < packets; i++) {
        UInt32 words, w[64]; memcpy(&words, at + 8, 4); if (words > 64) break;
        memcpy(w, at + 12, words * 4); at += 12 + words * 4;
        for (UInt32 k = 0; k < words;) {
            static const UInt8 length[16] = {1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4};
            const UInt32 type = w[k] >> 28, status = w[k] >> 16 & 0xFF;
            if (type == 2) plugMidi(p, status, w[k] >> 8 & 0x7F, w[k] & 0x7F, offset);
            else if (type == 4 && k + 1 < words) { // MIDI 2.0 channel voice, in the resolution the note events here have
                const UInt32 a = w[k] >> 8 & 0x7F, v = w[k + 1];
                switch (status & 0xF0) {
                case 0x80: plugMidi(p, status, a, v >> 25, offset); break;
                case 0x90: plugMidi(p, status, a, v >> 25 ? v >> 25 : 1, offset); break;
                case 0xA0: case 0xB0: plugMidi(p, status, a, v >> 25, offset); break;
                case 0xD0: plugMidi(p, status, v >> 25, 0, offset); break;
                case 0xE0: plugMidi(p, status, v >> 18 & 0x7F, v >> 25, offset); break;
                }
            }
            k += length[type];
        }
    }
    return noErr;
}

// ---- properties
static Bus *busAt(Plug *p, UInt32 scope, UInt32 element) { if (scope == kIn && element < (UInt32) p->ins) return &p->in[element]; if ((scope == kOut || scope == kGlobal) && element < (UInt32) p->outs) return &p->out[element]; return NULL; }
static NSString *stringFor(Plug *p, int i, double normal) { char s[256]; if (lbv3_param_text(p->v3, p->table->values[i].v.id, normal, s, sizeof s) != 0) return nil; return [NSString stringWithUTF8String: s]; }
static OSStatus plugInfo(Plug *p, UInt32 id, UInt32 scope, UInt32 element, UInt32 *size, Boolean *writable) {
    Boolean w = 0; UInt32 s = 0; int i;
    switch (id) {
    case kClassInfo: s = 8; w = 1; break;
    case kMakeConnection: if (scope != kIn && scope != kGlobal) return kBadScope; if (!busAt(p, kIn, element)) return kBadElement; s = sizeof(Connection); w = 1; break;
    case kRenderCallback: if (!busAt(p, kIn, element)) return kBadElement; s = sizeof(Callback); w = 1; break;
    case kSampleRate: if (!busAt(p, scope, element)) return kBadElement; s = 8; w = 1; break;
    case kStreamFormat: if (!busAt(p, scope, element)) return kBadElement; s = sizeof(Format); w = 1; break;
    case kParameterList: { int n = 0; for (i = 0; i < p->table->count; i++) n += !(p->table->values[i].v.flags & kV3Hidden); s = scope == kGlobal ? (UInt32) n * 4 : 0; break; }
    case kParameterInfo: if (scope != kGlobal) return kBadScope; if (indexOf(p, element) < 0) return kBadParameter; s = sizeof(ParameterInfo); break;
    case kValueStrings: if (scope != kGlobal) return kBadScope; if ((i = indexOf(p, element)) < 0) return kBadParameter; if (p->table->values[i].v.steps <= 0 || p->table->values[i].v.steps > 1024) return kBadProperty; s = 8; break;
    case kTextFromValue: s = sizeof(TextFromValue); break;
    case kValueFromText: s = sizeof(ValueFromText); break;
    case kIDName: case kClumpName: s = sizeof(NameInfo); break;
    case kElementCount: s = 4; break;
    case kLatency: case kTailTime: case kPresentationLatency: case kLastSampleTime: s = 8; w = id == kPresentationLatency; break;
    case kChannelInfos: s = (UInt32) (p->channelCount * (int) sizeof(ChannelInfo)); if (!s) return kBadProperty; break;
    case kMaxFrames: case kBypass: case kOffline: case kInPlace: case kRenderQuality: s = 4; w = 1; break;
    case kLastError: s = 4; break;
    case kAllocateBuffer: s = 4; w = 1; break;
    case kHostCallbacks: s = sizeof(HostCallbacks); w = 1; break;
    case kElementName: if (!busAt(p, scope, element)) return kBadElement; s = 8; break;
    case kFactoryPresets: if (p->programs < 0) return kBadProperty; s = 8; break;
    case kPresentPreset: s = sizeof(Preset); w = 1; break;
    case kCocoaUI: s = sizeof(CocoaView); break;
    case kMidiOutInfo: s = 8; break;
    case kMidiOutCallback: s = sizeof(Callback); w = 1; break;
    case kNickName: s = 8; w = 1; break;
    case kSupportsMPE: s = 4; break;
    default: return kBadProperty;
    }
    if (size) *size = s;
    if (writable) *writable = w;
    return noErr;
}
static CFDictionaryRef makeViewClasses(void);
static NSArray *programs(Plug *p) { // AUPresets in an array without retaining callbacks of its own
    static char key; NSMutableData *all = [NSMutableData data]; const int n = p->table->values[p->programs].v.steps + 1;
    NSMutableArray *names = [NSMutableArray array];
    for (int i = 0; i < n && i < 4096; i++) { NSString *s = stringFor(p, p->programs, (double) i / (n - 1)); [names addObject: [s length] ? s : [NSString stringWithFormat: @"%d", i + 1]]; Preset one = {i, (CFStringRef) [names lastObject]}; [all appendBytes: &one length: sizeof one]; }
    const void **items = malloc([names count] * sizeof *items); for (NSUInteger i = 0; i < [names count]; i++) items[i] = (const Preset *) [all bytes] + i;
    CFArrayRef a = CFArrayCreate(NULL, items, (CFIndex) [names count], NULL); free(items);
    objc_setAssociatedObject((id) a, &key, [NSArray arrayWithObjects: all, names, nil], OBJC_ASSOCIATION_RETAIN);
    return (NSArray *) a;
}
static OSStatus plugGet(Plug *p, UInt32 id, UInt32 scope, UInt32 element, void *data, UInt32 *size) {
    int i;
    switch (id) {
    case kClassInfo: {
        pthread_mutex_lock(&p->lock); int sets = p->changeCount; V3Change *c = malloc(sizeof p->changes); memcpy(c, p->changes, (size_t) sets * sizeof *c); p->changeCount = 0; pthread_mutex_unlock(&p->lock);
        for (int k = 0; k < sets; k++) lbv3_param_set(p->v3, c[k].id, c[k].value, 0);
        free(c);
        void *bytes = NULL; uint64_t n = 0; if (lbv3_state_get(p->v3, &bytes, &n) != 0) return -1;
        NSData *state = [NSData dataWithBytes: bytes length: (NSUInteger) n]; lbv3_free(bytes);
        const Description *d = &p->component->about;
        NSDictionary *all = @{@"version": @0, @"type": @((SInt32) d->type), @"subtype": @((SInt32) d->subtype), @"manufacturer": @((SInt32) d->maker), @"name": p->preset.name ? (NSString *) p->preset.name : @"Untitled", @"lbv3-state": state};
        *(CFPropertyListRef *) data = CFRetain((CFTypeRef) all); break; }
    case kSampleRate: *(Float64 *) data = busAt(p, scope, element)->format.rate; break;
    case kStreamFormat: *(Format *) data = busAt(p, scope, element)->format; break;
    case kParameterList: { UInt32 *l = data, n = 0; if (scope == kGlobal) for (i = 0; i < p->table->count; i++) if (!(p->table->values[i].v.flags & kV3Hidden)) l[n++] = p->table->values[i].v.id; *size = n * 4; break; }
    case kParameterInfo: {
        const Value *v = &p->table->values[indexOf(p, element)]; ParameterInfo *o = data; memset(o, 0, sizeof *o);
        strncpy(o->name, v->v.title, 51); while (o->name[0] && (o->name[strlen(o->name) - 1] & 0x80)) o->name[strlen(o->name) - 1] = 0; // (the short form is ASCII; the whole name follows)
        o->cfName = CFStringCreateWithCString(NULL, v->v.title, kCFStringEncodingUTF8); o->min = 0; o->max = v->max; o->normal = fromNormal(v, v->v.normal);
        o->unit = v->v.steps == 1 ? kUnitBoolean : v->v.steps > 1 ? kUnitIndexed : kUnitGeneric;
        if (v->v.steps <= 0 && v->v.units[0] && (o->unitName = CFStringCreateWithCString(NULL, v->v.units, kCFStringEncodingUTF8)) != NULL) o->unit = kUnitCustom;
        o->clump = v->clump;
        o->flags = kFlagReadable | kFlagStrings | kFlagCFName | kFlagRelease | (v->v.steps <= 0 ? kFlagHighRes : 0) | (v->clump ? kFlagClump : 0) | (v->v.flags & kV3ReadOnly ? kFlagMeter : kFlagWritable);
        if (!(v->v.flags & (kV3Automate | kV3ReadOnly))) o->flags |= kFlagExpert;
        break; }
    case kValueStrings: {
        i = indexOf(p, element); NSMutableArray *a = [[NSMutableArray alloc] init];
        for (int k = 0; k <= p->table->values[i].v.steps; k++) [a addObject: stringFor(p, i, (double) k / p->table->values[i].v.steps) ?: @""];
        *(CFArrayRef *) data = (CFArrayRef) a; break; }
    case kTextFromValue: {
        TextFromValue *t = data; i = indexOf(p, t->id); if (i < 0) return kBadParameter;
        NSString *s = stringFor(p, i, t->value ? toNormal(&p->table->values[i], *t->value) : p->table->values[i].value); if (s == nil) return kBadValue;
        // Without the unit: the program adds the unit of kParameterInfo itself. Some plug-ins have it in the text already.
        NSString *unit = p->table->values[i].v.steps <= 0 ? [NSString stringWithUTF8String: p->table->values[i].v.units] : nil;
        if ([unit length] && [s length] > [unit length] && [s hasSuffix: unit]) s = [[s substringToIndex: [s length] - [unit length]] stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceCharacterSet]];
        t->text = (CFStringRef) [s copy]; break; }
    case kValueFromText: {
        ValueFromText *t = data; i = indexOf(p, t->id); if (i < 0) return kBadParameter;
        double n; if (!t->text || lbv3_param_parse(p->v3, t->id, [(NSString *) t->text UTF8String], &n) != 0) return kBadValue;
        t->value = fromNormal(&p->table->values[i], n); break; }
    case kIDName: { NameInfo *n = data; i = indexOf(p, n->id); if (i < 0) return kBadParameter;
        const char *s = p->table->values[i].v.shortTitle[0] ? p->table->values[i].v.shortTitle : p->table->values[i].v.title; NSString *t = [NSString stringWithUTF8String: s] ?: @"";
        if (n->length > 0 && [t length] > (NSUInteger) n->length) t = [t substringToIndex: (NSUInteger) n->length]; n->name = (CFStringRef) [t copy]; break; }
    case kClumpName: { NameInfo *n = data; if (n->id == 0 || n->id > [p->clumps count]) return kBadValue; n->name = (CFStringRef) [[p->clumps objectAtIndex: n->id - 1] copy]; break; }
    case kElementCount: *(UInt32 *) data = scope == kIn ? (UInt32) p->ins : scope == kOut ? (UInt32) p->outs : scope == kGlobal ? 1 : 0; break;
    case kLatency: *(Float64 *) data = p->outs ? p->latency / p->out[0].format.rate : 0; break;
    case kTailTime: { uint32_t t = lbv3_tail(p->v3); *(Float64 *) data = t == 0xFFFFFFFFu ? 30 : p->outs ? t / p->out[0].format.rate : 0; break; }
    case kPresentationLatency: *(Float64 *) data = 0; break;
    case kLastSampleTime: *(Float64 *) data = p->lastSample; break;
    case kChannelInfos: memcpy(data, p->channels, (size_t) p->channelCount * sizeof(ChannelInfo)); break;
    case kMaxFrames: *(UInt32 *) data = p->maxFrames; break;
    case kBypass: *(UInt32 *) data = p->bypass >= 0 ? p->table->values[p->bypass].value > 0.5 : p->bypassed; break;
    case kOffline: *(UInt32 *) data = p->offline; break;
    case kInPlace: *(UInt32 *) data = 0; break;
    case kRenderQuality: *(UInt32 *) data = 127; break;
    case kAllocateBuffer: *(UInt32 *) data = 1; break;
    case kLastError: *(OSStatus *) data = p->lastError; p->lastError = noErr; break;
    case kHostCallbacks: *(HostCallbacks *) data = p->host; break;
    case kElementName: *(CFStringRef *) data = CFStringCreateWithCString(NULL, busAt(p, scope, element)->name, kCFStringEncodingUTF8); break;
    case kFactoryPresets: *(CFArrayRef *) data = (CFArrayRef) programs(p); break;
    case kPresentPreset: *(Preset *) data = p->preset; if (p->preset.name) CFRetain(p->preset.name); break;
    case kCocoaUI: { makeViewClasses(); CocoaView *v = data; v->bundle = (CFURLRef) [[NSURL fileURLWithPath: @"/System/Library/Frameworks/AudioToolbox.framework" isDirectory: YES] retain]; v->view[0] = CFSTR("LBWindowsPlugInViewFactory"); break; }
    case kMidiOutInfo: *(CFArrayRef *) data = (CFArrayRef) [@[@"MIDI Out"] retain]; break;
    case kNickName: *(CFStringRef *) data = NULL; break;
    case kSupportsMPE: *(UInt32 *) data = 0; break;
    default: return kBadProperty;
    }
    return noErr;
}
static void setPreset(Plug *p, SInt32 number, CFStringRef name) { CFStringRef old = p->preset.name; p->preset = (Preset) {number, name ? CFStringCreateCopy(NULL, name) : NULL}; if (old) CFRelease(old); }
static OSStatus plugSet(Plug *p, UInt32 id, UInt32 scope, UInt32 element, const void *data, UInt32 size) {
    Bus *b; UInt32 need = 0; Boolean writable = 0;
    OSStatus r = plugInfo(p, id, scope, element, &need, &writable);
    if (r != noErr) return r;
    if (!writable) return kReadOnly;
    if (data == NULL && id != kRenderCallback && id != kMakeConnection && id != kHostCallbacks && id != kMidiOutCallback) return kBadValue;
    switch (id) {
    case kClassInfo: {
        NSDictionary *all = *(NSDictionary **) data; NSData *state = [all isKindOfClass: [NSDictionary class]] ? [all objectForKey: @"lbv3-state"] : nil;
        if (![state isKindOfClass: [NSData class]]) return kBadValue;
        pthread_mutex_lock(&p->lock); p->changeCount = 0; pthread_mutex_unlock(&p->lock);
        if (lbv3_state_set(p->v3, [state bytes], [state length]) != 0) return kBadValue;
        fetchValues(p); setPreset(p, -1, (CFStringRef) [all objectForKey: @"name"]);
        ParameterRef any = {p->self, 0, kGlobal, 0}; UnitEvent e = {kEventValue}; e.at.parameter = any;
        for (int i = 0; i < p->table->count; i++) { e.at.parameter.id = p->table->values[i].v.id; announce(NULL, NULL, &e, fromNormal(&p->table->values[i], p->table->values[i].value)); }
        changed(p, kPresentPreset, kGlobal, 0); return noErr; }
    case kMakeConnection: b = busAt(p, kIn, element); { const BOOL was = b->from.source || b->callback.proc; b->from = data ? *(const Connection *) data : (Connection) {0}; b->callback.proc = NULL; if (element > 0 && was != (b->from.source != NULL)) return again(p); return noErr; }
    case kRenderCallback: b = busAt(p, kIn, element); { const BOOL was = b->from.source || b->callback.proc; b->callback = data && size >= sizeof(Callback) ? *(const Callback *) data : (Callback) {0}; b->from.source = NULL; if (element > 0 && was != (b->callback.proc != NULL)) return again(p); return noErr; }
    case kSampleRate: { b = busAt(p, scope, element); const Float64 rate = *(const Float64 *) data; if (rate == b->format.rate) return noErr; if (p->initialized) return kIsInitialized; b->format.rate = rate; changed(p, kStreamFormat, scope, element); return noErr; }
    case kStreamFormat: {
        if (size < sizeof(Format)) return kBadValue;
        const Format *f = data; b = busAt(p, scope, element);
        if (f->format != 'lpcm' || !(f->flags & 1) || !(f->flags & 32 || f->channels == 1) || f->bits != 32 || f->channels > 16 || f->channels == 0) return kBadFormat;
        if (f->rate == b->format.rate && (int) f->channels == b->channels) return noErr;
        if (p->initialized) return kIsInitialized;
        b->channels = (int) f->channels; b->format = standard(f->rate > 0 ? f->rate : b->format.rate, b->channels); changed(p, kStreamFormat, scope, element); return noErr; }
    case kMaxFrames: if (*(const UInt32 *) data == p->maxFrames) return noErr; if (p->initialized) return kIsInitialized; p->maxFrames = *(const UInt32 *) data; changed(p, kMaxFrames, kGlobal, 0); return noErr;
    case kBypass: { const BOOL on = *(const UInt32 *) data != 0; p->bypassed = on; if (p->bypass >= 0) plugSetValue(p, p->table->values[p->bypass].v.id, kGlobal, 0, on ? p->table->values[p->bypass].max : 0, 0); changed(p, kBypass, kGlobal, 0); return noErr; }
    case kOffline: { const BOOL on = *(const UInt32 *) data != 0; if (on != p->offline) { p->offline = on; return again(p); } return noErr; }
    case kHostCallbacks: memset(&p->host, 0, sizeof p->host); if (data) memcpy(&p->host, data, size < sizeof p->host ? size : sizeof p->host); return noErr;
    case kPresentPreset: { const Preset *s = data; if (s->number >= 0 && p->programs >= 0 && s->number <= p->table->values[p->programs].v.steps) { plugSetValue(p, p->table->values[p->programs].v.id, kGlobal, 0, s->number, 0); setPreset(p, s->number, s->name); } else if (s->number < 0) setPreset(p, s->number, s->name); else return kBadValue; changed(p, kPresentPreset, kGlobal, 0); return noErr; }
    case kMidiOutCallback: p->midiOut = data ? *(const Callback *) data : (Callback) {0}; return noErr;
    default: return noErr; // (accepted and without a meaning here: quality, in-place, buffers, nick name)
    }
}
static OSStatus plugListen(Plug *p, UInt32 id, PropertyListener proc, void *ref) { if (p->listenerCount == (int) COUNT(p->listeners)) return -1; p->listeners[p->listenerCount].id = id; p->listeners[p->listenerCount].proc = proc; p->listeners[p->listenerCount++].ref = ref; return noErr; }
static OSStatus plugUnlisten(Plug *p, UInt32 id, PropertyListener proc, void *ref) { for (int i = 0; i < p->listenerCount; i++) if (p->listeners[i].id == id && p->listeners[i].proc == proc && p->listeners[i].ref == ref) { p->listeners[i] = p->listeners[--p->listenerCount]; break; } return noErr; }
static OSStatus plugNotify(Plug *p, RenderCallback proc, void *ref) { if (p->notifyCount == (int) COUNT(p->notify)) return -1; p->notify[p->notifyCount++] = (Callback) {proc, ref}; return noErr; }
static OSStatus plugUnnotify(Plug *p, RenderCallback proc, void *ref) { for (int i = 0; i < p->notifyCount; i++) if (p->notify[i].proc == proc && p->notify[i].ref == ref) { p->notify[i] = p->notify[--p->notifyCount]; break; } return noErr; }

static void *plugLookup(SInt16 selector) {
    switch (selector) {
    case kSelInitialize: return plugInitialize; case kSelUninitialize: return plugUninitialize; case kSelPropertyInfo: return plugInfo; case kSelGetProperty: return plugGet; case kSelSetProperty: return plugSet;
    case kSelGetParameter: return plugGetValue; case kSelSetParameter: return plugSetValue; case kSelReset: return plugReset; case kSelAddListener: return plugListen; case kSelRemoveListenerRef: return plugUnlisten;
    case kSelRender: return plugRender; case kSelAddNotify: return plugNotify; case kSelRemoveNotify: return plugUnnotify; case kSelSchedule: return plugSchedule;
    case kSelMidi: return plugMidi; case kSelSysEx: return plugSysEx; case kSelMidiList: return plugMidiList;
    }
    return NULL;
}
@implementation LBTurns
- (id) init { if ((self = [super init]) != nil) { pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE); pthread_mutex_init(&lock, &a); pthread_mutexattr_destroy(&a); } return self; }
- (void) dealloc { pthread_mutex_destroy(&lock); [super dealloc]; }
@end
static void turn(LBTurns *turns) {
    [turns retain]; // (a unit that is closed meanwhile takes the timer with it)
    pthread_mutex_lock(&turns->lock);
    if (turns->plug && !turns->busy) { turns->busy = YES; tick(turns); turns->busy = NO; if (turns->over) { freeTables(turns->over->table); free(turns->over); turns->over = NULL; } }
    pthread_mutex_unlock(&turns->lock); [turns release];
}
static OSStatus plugOpen(void *self, Unit unit) {
    Plug *p = self; p->self = unit; p->entry = p->component->entry;
    p->table = calloc(1, sizeof *p->table); // (empty until readValues)
    p->v3 = lbv3_open(p->entry);
    if (p->v3 == NULL) return -1;
    p->clumps = [[NSMutableArray alloc] init]; p->maxFrames = 1156; p->preset = (Preset) {-1, CFSTR("Untitled")}; p->programs = p->bypass = -1;
    p->ins = lbv3_bus_count(p->v3, 0, 0); p->outs = lbv3_bus_count(p->v3, 0, 1); p->midiIns = lbv3_bus_count(p->v3, 1, 0);
    if (p->ins > kMostBusses) p->ins = kMostBusses; if (p->outs > kMostBusses) p->outs = kMostBusses;
    int32_t in[kMostBusses] = {0}, out[kMostBusses] = {0};
    for (int side = 0; side < 2; side++) for (int i = 0; i < (side ? p->outs : p->ins); i++) {
        Bus *b = side ? &p->out[i] : &p->in[i]; V3Bus v; if (lbv3_bus(p->v3, 0, side, i, &v) != 0) v = (V3Bus) {2};
        b->channels = v.channels; b->format = standard(44100, v.channels); strncpy(b->name, v.name, sizeof b->name - 1); (side ? out : in)[i] = v.channels;
    }
    // The layouts the plug-in takes on its main busses, as its check found them. (Asked here one by one, some build themselves anew each time, and one gives nothing but silence once it was
    // asked for mono: "1:1s" says so, see lb_vst3::Check.)
    char about[4096] = "";
    if (p->component->about.type == 'aumi') { // (macOS has one silent output there)
        p->notes = YES; p->ins = 0; p->outs = 1; p->out[0].channels = 2; p->out[0].format = standard(44100, 2);
        p->channels[p->channelCount++] = (ChannelInfo) {0, 2}; p->channels[p->channelCount++] = (ChannelInfo) {0, 1};
    } else if (p->outs && lbv3_about(p->entry, about, sizeof about) == 0) {
        for (char *at = about; *at && *at != '\t' && p->channelCount < (int) COUNT(p->channels);) {
            char *end = at; const long a = strtol(at, &end, 10); if (*end != ':') break; const long b = strtol(end + 1, &end, 10);
            if (*end == 's') { if (b == 1 || b == 2) p->wideOuts |= 1u << b; end++; }
            p->channels[p->channelCount++] = (ChannelInfo) {(SInt16) a, (SInt16) b};
            at = end; if (*at == ',') at++;
        }
    }
    if (p->channelCount == 0) { // not known: asked one by one, then the one it started with again
    static const ChannelInfo tries[] = {{1, 1}, {1, 2}, {2, 2}, {2, 1}, {6, 6}, {8, 8}};
    for (int i = 0; i < (int) COUNT(tries) && p->outs; i++) {
        int32_t a[kMostBusses], b[kMostBusses]; memcpy(a, in, sizeof a); memcpy(b, out, sizeof b);
        if (p->ins) a[0] = tries[i].in; else if (tries[i].in != tries[i].out) continue; // (an instrument: each output once)
        b[0] = tries[i].out;
        if (lbv3_arrange(p->v3, a, p->ins, b, p->outs) == 0) p->channels[p->channelCount++] = (ChannelInfo) {p->ins ? tries[i].in : 0, tries[i].out};
    }
    int32_t a[kMostBusses], b[kMostBusses]; memcpy(a, in, sizeof a); memcpy(b, out, sizeof b); lbv3_arrange(p->v3, a, p->ins, b, p->outs);
    }
    if (p->channelCount == 0 && p->outs) p->channels[p->channelCount++] = (ChannelInfo) {(SInt16) (p->ins ? in[0] : 0), (SInt16) out[0]};
    readValues(p);
    LBTurns *turns = p->turns = [[LBTurns alloc] init]; turns->plug = p;
    p->timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.03, 0.033, 0, 0, ^(CFRunLoopTimerRef t) { turn(turns); });
    CFRunLoopAddTimer(CFRunLoopGetMain(), p->timer, kCFRunLoopCommonModes);
    return noErr;
}
static OSStatus plugClose(void *self) {
    Plug *p = self;
    BOOL within = NO; // (closed by somebody the turn called)
    if (p->turns) { pthread_mutex_lock(&p->turns->lock); p->turns->plug = NULL; if ((within = p->turns->busy)) p->turns->over = p; pthread_mutex_unlock(&p->turns->lock); } // (a turn on the main thread ends first)
    if (p->timer) { CFRunLoopTimerInvalidate(p->timer); CFRelease(p->timer); } [p->turns release];
    if (p->view) toView(p->view, sel_registerName("lbPlugInGone"), 0, 0);
    if (p->v3) { plugUninitialize(p); lbv3_close(p->v3); p->v3 = NULL; }
    [p->clumps release]; if (p->preset.name) CFRelease(p->preset.name);
    free(p->space); pthread_mutex_destroy(&p->lock); p->listenerCount = 0; p->view = nil;
    if (!within) { freeTables(p->table); free(p); }
    return noErr;
}
static Interface *plugFactory(const Description *about) {
    Plug *p = calloc(1, sizeof *p);
    p->calls = (Interface) {plugOpen, plugClose, plugLookup, (void *) plugFactory};
    pthread_mutex_init(&p->lock, NULL);
    return &p->calls;
}
static Plug *plugOf(Unit u) { return u && u->magic == kMagic && u->calls->reserved == (void *) plugFactory ? (Plug *) (void *) u->calls : NULL; }
#include "lb_plugview.m"
