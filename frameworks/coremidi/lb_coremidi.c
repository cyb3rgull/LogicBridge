/* LogicBridge CoreMIDI: process-local virtual MIDI endpoints, and the MIDI devices of Windows (R578).
 *
 * The host lists the ports of Windows (runtime/lb_midi.hpp, lbmi_*). Here they are devices, entities and endpoints as CoreMIDI has them. An unplugged
 * device keeps its objects, its unique IDs and its connections; its endpoints are offline and not counted until it is back. What a port of Windows sends
 * and takes are bytes. A client can use them as packets or as Universal MIDI Packets of either protocol, as on a Mac: the endpoint is translated to the
 * format of the port. */
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>

#define EXPORT __attribute__((visibility("default")))
typedef int32_t OSStatus;
typedef uint32_t MIDIObjectRef;
enum { kParamErr = -50, kUnimplemented = -4, kMemoryFull = -108,
       kMIDIInvalidClient = -10830, kMIDIInvalidPort = -10831,
       kMIDIWrongEndpointType = -10832, kMIDINoConnection = -10833,
       kMIDIUnknownEndpoint = -10834, kMIDIUnknownProperty = -10835,
       kMIDIWrongPropertyType = -10836,
       kMIDIObjectNotFound = -10842, kMIDIIDNotUnique = -10843 };
EXPORT const CFStringRef kMIDIPropertyName = CFSTR("name");
EXPORT const CFStringRef kMIDIPropertyDisplayName = CFSTR("displayName");
EXPORT const CFStringRef kMIDIPropertyManufacturer = CFSTR("manufacturer");
EXPORT const CFStringRef kMIDIPropertyModel = CFSTR("model");
EXPORT const CFStringRef kMIDIPropertyUniqueID = CFSTR("uniqueID");
EXPORT const CFStringRef kMIDIPropertyConnectionUniqueID = CFSTR("connUniqueID");
EXPORT const CFStringRef kMIDIPropertyDriverOwner = CFSTR("driver");
EXPORT const CFStringRef kMIDIPropertyIsBroadcast = CFSTR("isBroadcast");
EXPORT const CFStringRef kMIDIPropertyOffline = CFSTR("offline");
EXPORT const CFStringRef kMIDIPropertyPrivate = CFSTR("private");
EXPORT const CFStringRef kMIDIPropertyProtocolID = CFSTR("protocol");
EXPORT const CFStringRef kMIDIPropertyReceiveChannels = CFSTR("receiveChannels");
EXPORT const CFStringRef kMIDIPropertyTransmitChannels = CFSTR("transmitChannels");
EXPORT const CFStringRef kMIDIPropertySupportsGeneralMIDI = CFSTR("supportsGeneralMIDI");

// x86_64 CoreMIDI packets advance by header plus data length, without padding.
#pragma pack(push, 4)
typedef struct { uint64_t timeStamp; uint16_t length; uint8_t data[256]; } MIDIPacket;
typedef struct { uint32_t numPackets; MIDIPacket packet[1]; } MIDIPacketList;
typedef struct { uint64_t timeStamp; uint32_t wordCount; uint32_t words[64]; } MIDIEventPacket;
typedef struct { int32_t protocol; uint32_t numPackets; MIDIEventPacket packet[1]; } MIDIEventList;
#pragma pack(pop)
typedef struct { int32_t messageID; uint32_t messageSize; } MIDINotification;
typedef void (*MIDIReadProc)(const MIDIPacketList *, void *, void *);
typedef void (^MIDIReceiveBlock)(const MIDIEventList *, void *);
typedef void (*MIDINotifyProc)(const MIDINotification *, void *);
typedef void (^MIDINotifyBlock)(const MIDINotification *);
extern void *_Block_copy(const void *);
extern void _Block_release(const void *);

enum { kClient = 1, kInputPort, kOutputPort, kSource, kDestination, kDevice, kEntity };
enum { kLegacy = 0, kProtocol1 = 1, kProtocol2 = 2, kHardware = 3, kMaxListSize = 65536 };

// The host (keep in sync with lb_midi.hpp).
typedef struct { uint32_t key, input, online, number, usb; int32_t id; char name[128], device[128], unit[160], serial[64]; } HostPort;
typedef struct { uint32_t key, size; uint64_t time; } HostArrival;
extern uint32_t lbmi_wait_change(uint32_t known, uint32_t ms);
extern int lbmi_port_at(uint32_t index, HostPort *out);
extern void lbmi_listen(uint32_t key, uint32_t on);
extern int lbmi_read(HostArrival *what, uint8_t *data, uint32_t room, uint32_t ms);
extern void lbmi_send(uint32_t key, const uint8_t *data, uint32_t size, uint64_t time);
extern void lbmi_flush(uint32_t key);
extern void lbmi_rescan(void);
typedef struct LBObject {
    struct LBObject *next;
    MIDIObjectRef ref, owner;
    int kind, format;
    int32_t uniqueID;
    CFMutableDictionaryRef props;
    CFRunLoopSourceRef notify;
    CFRunLoopRef notifyLoop;
    MIDINotifyProc notifyProc;
    MIDINotifyBlock notifyBlock;
    bool notifyPending;
    MIDIReadProc readProc;
    MIDIReceiveBlock readBlock;
    void *refCon;
    unsigned pins;
    bool removed;
    uint32_t port, number;   // a port of Windows: the host's key and its place in the device
    bool offline, sysex;     // sysex: in the middle of one that comes in parts
} LBObject;

typedef struct LBConnection {
    struct LBConnection *next;
    uint64_t serial;
    MIDIObjectRef port, source;
    void *refCon;
} LBConnection;

// A single callback owner serializes callback admission across threads. Nested calls
// on that thread are supported. The mutex is released for every client callback.
// A frame pins its receiver and lets external disconnect/dispose wait for only
// affected callbacks. Reentrant disposal cancels later delivery without self-wait.
typedef struct LBFrame {
    struct LBFrame *previous;
    LBObject *target;
    MIDIObjectRef source, sourceOwner, output, outputOwner;
    uint64_t connection;
} LBFrame;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_changed = PTHREAD_COND_INITIALIZER;
static pthread_t g_callbackOwner;
static LBFrame *g_frame;
static LBObject *g_objects;
static LBConnection *g_connections;
static uint32_t g_nextRef = 0x4C420001;
static uint64_t g_lastConnection;

// All registry traversals and frame operations require g_lock.
static LBObject *find(MIDIObjectRef ref) {
    for (LBObject *o = g_objects; o; o = o->next) if (o->ref == ref) return o;
    return NULL;
}
static LBObject *findKind(MIDIObjectRef ref, int kind) {
    LBObject *o = find(ref);
    return o && o->kind == kind ? o : NULL;
}
static bool isEndpoint(LBObject *o) { return o && (o->kind == kSource || o->kind == kDestination); }
static void startHardware(void);
static bool validProtocol(int32_t protocol) { return protocol == kProtocol1 || protocol == kProtocol2; }
static OSStatus endpointStatus(LBObject *o, int kind) {
    if (!isEndpoint(o)) return kMIDIUnknownEndpoint;
    return o->kind == kind ? 0 : kMIDIWrongEndpointType;
}
static bool validName(CFStringRef name) { return name && CFGetTypeID(name) == CFStringGetTypeID(); }
static LBObject *allocateObject(int kind, int format, CFStringRef name) {
    LBObject *o = calloc(1, sizeof *o);
    if (!o) return NULL;
    o->kind = kind;
    o->format = format;
    o->props = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!o->props) { free(o); return NULL; }
    CFDictionarySetValue(o->props, kMIDIPropertyName, name);
    return o;
}
static void freeObject(LBObject *o) {
    if (o->notify) { CFRunLoopSourceInvalidate(o->notify); CFRelease(o->notify); }
    if (o->notifyLoop) CFRelease(o->notifyLoop);
    if (o->notifyBlock) _Block_release(o->notifyBlock);
    if (o->readBlock) _Block_release(o->readBlock);
    CFRelease(o->props);
    free(o);
}
static bool idInUse(int32_t id, LBObject *except) {
    for (LBObject *o = g_objects; o; o = o->next) if (o != except && o->uniqueID == id) return true;
    return false;
}
static bool assignIdentity(LBObject *o) {
    // Never recycle a reference, even if an earlier object was disposed.
    if (!g_nextRef) return false;
    o->ref = g_nextRef++;
    o->uniqueID = (int32_t)(o->ref ^ 0x2A5A0000);
    while (!o->uniqueID || idInUse(o->uniqueID, NULL)) {
        if (o->uniqueID == INT32_MAX) o->uniqueID = INT32_MIN;
        else ++o->uniqueID;
    }
    return true;
}
static void publish(LBObject *o) {
    LBObject **last = &g_objects;
    while (*last) last = &(*last)->next;
    *last = o;
}
static bool ownsCallback(void) {
    return g_frame && pthread_equal(pthread_self(), g_callbackOwner);
}
static void awaitCallbackAdmission(void) {
    while (g_frame && !ownsCallback()) pthread_cond_wait(&g_changed, &g_lock);
}
static void pushFrame(LBFrame *frame) {
    if (!g_frame) g_callbackOwner = pthread_self();
    frame->previous = g_frame;
    g_frame = frame;
    ++frame->target->pins;
}
static void popFrame(LBFrame *frame) {
    LBObject *target = frame->target;
    g_frame = frame->previous;
    bool freeTarget = --target->pins == 0 && target->removed;
    pthread_cond_broadcast(&g_changed);
    if (freeTarget) {
        pthread_mutex_unlock(&g_lock);
        freeObject(target);
        pthread_mutex_lock(&g_lock);
    }
}
static bool frameReferences(LBFrame *f, MIDIObjectRef ref) {
    return f->target->ref == ref || f->target->owner == ref || f->source == ref ||
           f->sourceOwner == ref || f->output == ref || f->outputOwner == ref;
}
static bool activeObject(MIDIObjectRef ref) {
    for (LBFrame *f = g_frame; f; f = f->previous) if (frameReferences(f, ref)) return true;
    return false;
}
static bool activeConnection(uint64_t serial) {
    for (LBFrame *f = g_frame; f; f = f->previous) if (f->connection == serial) return true;
    return false;
}

// Coalesced setup-change notification on the client's creation run loop, preserving
// the existing run-loop source that also lets MIDI worker run loops wait normally.
static void setupChanged(void) {
    for (LBObject *o = g_objects; o; o = o->next) {
        if (o->kind != kClient || (!o->notifyProc && !o->notifyBlock) || !o->notify) continue;
        o->notifyPending = true;
        CFRunLoopSourceSignal(o->notify);
        if (o->notifyLoop) CFRunLoopWakeUp(o->notifyLoop);
    }
}
static void LBMIDINotifyPerform(void *info) {
    MIDIObjectRef ref = (MIDIObjectRef)(uintptr_t)info;
    pthread_mutex_lock(&g_lock);
    awaitCallbackAdmission();
    LBObject *o = findKind(ref, kClient);
    if (o && o->notifyPending) {
        o->notifyPending = false;
        LBFrame frame = { .target = o };
        pushFrame(&frame);
        pthread_mutex_unlock(&g_lock);
        const MIDINotification change = { 1, sizeof change }; // kMIDIMsgSetupChanged
        if (o->notifyProc) o->notifyProc(&change, o->refCon);
        else if (o->notifyBlock) o->notifyBlock(&change);
        pthread_mutex_lock(&g_lock);
        popFrame(&frame);
    }
    pthread_mutex_unlock(&g_lock);
}
static OSStatus createClient(CFStringRef name, MIDIObjectRef *out, MIDINotifyProc proc, void *refCon, MIDINotifyBlock block) {
    if (!out || !validName(name)) return kParamErr;
    *out = 0;
    startHardware();
    LBObject *o = allocateObject(kClient, kLegacy, name);
    if (!o) return kMemoryFull;
    o->notifyProc = proc;
    o->refCon = refCon;
    if (block) {
        o->notifyBlock = _Block_copy(block);
        if (!o->notifyBlock) { freeObject(o); return kMemoryFull; }
    }
    pthread_mutex_lock(&g_lock);
    if (!assignIdentity(o)) { pthread_mutex_unlock(&g_lock); freeObject(o); return kMemoryFull; }
    CFRunLoopSourceContext context = {0};
    context.info = (void *)(uintptr_t)o->ref;
    context.perform = LBMIDINotifyPerform;
    o->notify = CFRunLoopSourceCreate(NULL, 0, &context);
    CFRunLoopRef loop = CFRunLoopGetCurrent();
    if (!o->notify || !loop) { pthread_mutex_unlock(&g_lock); freeObject(o); return kMemoryFull; }
    o->notifyLoop = (CFRunLoopRef)CFRetain(loop);
    CFRunLoopAddSource(loop, o->notify, kCFRunLoopCommonModes);
    CFRunLoopAddSource(loop, o->notify, kCFRunLoopDefaultMode);
    publish(o);
    *out = o->ref;
    pthread_mutex_unlock(&g_lock);
    return 0;
}
EXPORT OSStatus MIDIClientCreate(CFStringRef name, MIDINotifyProc proc, void *refCon, MIDIObjectRef *out) {
    return createClient(name, out, proc, refCon, NULL);
}
EXPORT OSStatus MIDIClientCreateWithBlock(CFStringRef name, MIDIObjectRef *out, MIDINotifyBlock block) {
    return createClient(name, out, NULL, NULL, block);
}
static OSStatus createChild(MIDIObjectRef client, CFStringRef name, int kind, int format, MIDIReadProc proc,
                            void *refCon, MIDIReceiveBlock block, MIDIObjectRef *out) {
    if (!out || !validName(name)) return kParamErr;
    *out = 0;
    LBObject *o = allocateObject(kind, format, name);
    if (!o) return kMemoryFull;
    o->owner = client;
    o->readProc = proc;
    o->refCon = refCon;
    if (block) {
        o->readBlock = _Block_copy(block);
        if (!o->readBlock) { freeObject(o); return kMemoryFull; }
    }
    pthread_mutex_lock(&g_lock);
    OSStatus status = 0;
    if (!findKind(client, kClient)) status = kMIDIInvalidClient;
    else if (!assignIdentity(o)) status = kMemoryFull;
    else {
        publish(o);
        *out = o->ref;
        if (isEndpoint(o)) setupChanged();
    }
    pthread_mutex_unlock(&g_lock);
    if (status) freeObject(o);
    return status;
}
EXPORT OSStatus MIDIInputPortCreate(MIDIObjectRef client, CFStringRef name, MIDIReadProc proc, void *refCon, MIDIObjectRef *out) {
    if (!proc) return kParamErr;
    return createChild(client, name, kInputPort, kLegacy, proc, refCon, NULL, out);
}
EXPORT OSStatus MIDIInputPortCreateWithProtocol(MIDIObjectRef client, CFStringRef name, int32_t protocol, MIDIObjectRef *out, MIDIReceiveBlock block) {
    if (!validProtocol(protocol) || !block) return kParamErr;
    return createChild(client, name, kInputPort, protocol, NULL, NULL, block, out);
}
EXPORT OSStatus MIDIOutputPortCreate(MIDIObjectRef client, CFStringRef name, MIDIObjectRef *out) {
    return createChild(client, name, kOutputPort, kLegacy, NULL, NULL, NULL, out);
}
EXPORT OSStatus MIDISourceCreate(MIDIObjectRef client, CFStringRef name, MIDIObjectRef *out) {
    return createChild(client, name, kSource, kLegacy, NULL, NULL, NULL, out);
}
EXPORT OSStatus MIDISourceCreateWithProtocol(MIDIObjectRef client, CFStringRef name, int32_t protocol, MIDIObjectRef *out) {
    if (!validProtocol(protocol)) return kParamErr;
    return createChild(client, name, kSource, protocol, NULL, NULL, NULL, out);
}
EXPORT OSStatus MIDIDestinationCreate(MIDIObjectRef client, CFStringRef name, MIDIReadProc proc, void *refCon, MIDIObjectRef *out) {
    if (!proc) return kParamErr;
    return createChild(client, name, kDestination, kLegacy, proc, refCon, NULL, out);
}
EXPORT OSStatus MIDIDestinationCreateWithProtocol(MIDIObjectRef client, CFStringRef name, int32_t protocol, MIDIObjectRef *out, MIDIReceiveBlock block) {
    if (!validProtocol(protocol) || !block) return kParamErr;
    return createChild(client, name, kDestination, protocol, NULL, NULL, block, out);
}

// Windows gives an input to one program at a time: it is open only while a port here is connected to it.
static void listenIfConnected(MIDIObjectRef source) {
    LBObject *s = findKind(source, kSource);
    if (!s || !s->port) return;
    bool connected = false;
    for (LBConnection *c = g_connections; c; c = c->next) connected |= c->source == source;
    lbmi_listen(s->port, connected);
}
static void removeConnections(MIDIObjectRef ref) {
    LBConnection **slot = &g_connections;
    while (*slot) {
        LBConnection *c = *slot;
        if (c->source == ref || c->port == ref) { MIDIObjectRef source = c->source; *slot = c->next; free(c); listenIfConnected(source); }
        else slot = &c->next;
    }
}
static OSStatus dispose(MIDIObjectRef ref, int kind) {
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(ref);
    bool matches = kind == kClient ? o && o->kind == kClient :
                   kind == kInputPort ? o && (o->kind == kInputPort || o->kind == kOutputPort) : isEndpoint(o) && !o->port;
    if (!matches) {
        pthread_mutex_unlock(&g_lock);
        return kind == kClient ? kMIDIInvalidClient : kind == kInputPort ? kMIDIInvalidPort : kMIDIUnknownEndpoint;
    }
    LBObject *reclaim = NULL;
    bool endpointsRemoved = false;
    LBObject **slot = &g_objects;
    while (*slot) {
        LBObject *current = *slot;
        if (current->ref != ref && current->owner != ref) { slot = &current->next; continue; }
        *slot = current->next;
        current->removed = true;
        removeConnections(current->ref);
        if (isEndpoint(current)) endpointsRemoved = true;
        if (!current->pins) { current->next = reclaim; reclaim = current; }
    }
    if (endpointsRemoved) setupChanged();
    while (!ownsCallback() && activeObject(ref)) pthread_cond_wait(&g_changed, &g_lock);
    pthread_mutex_unlock(&g_lock);
    while (reclaim) {
        LBObject *next = reclaim->next;
        freeObject(reclaim);
        reclaim = next;
    }
    return 0;
}
EXPORT OSStatus MIDIClientDispose(MIDIObjectRef client) { return dispose(client, kClient); }
EXPORT OSStatus MIDIPortDispose(MIDIObjectRef port) { return dispose(port, kInputPort); }
EXPORT OSStatus MIDIEndpointDispose(MIDIObjectRef endpoint) { return dispose(endpoint, kSource); }
EXPORT OSStatus MIDIPortConnectSource(MIDIObjectRef port, MIDIObjectRef source, void *refCon) {
    pthread_mutex_lock(&g_lock);
    LBObject *p = findKind(port, kInputPort), *s = find(source);
    OSStatus status = p ? endpointStatus(s, kSource) : kMIDIInvalidPort;
    if (!status && p->format != s->format && s->format != kHardware) status = kUnimplemented;
    if (!status) {
        for (LBConnection *c = g_connections; c; c = c->next) {
            if (c->port == port && c->source == source) {
                // Repeating the same connection is harmless. A different context
                // requires explicit disconnect so its old lifetime can be retired.
                OSStatus duplicate = c->refCon == refCon ? 0 : kParamErr;
                pthread_mutex_unlock(&g_lock);
                return duplicate;
            }
        }
        LBConnection *c = g_lastConnection != UINT64_MAX ? malloc(sizeof *c) : NULL;
        if (!c) status = kMemoryFull;
        else {
            *c = (LBConnection){g_connections, ++g_lastConnection, port, source, refCon};
            g_connections = c;
            listenIfConnected(source);
        }
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
EXPORT OSStatus MIDIPortDisconnectSource(MIDIObjectRef port, MIDIObjectRef source) {
    pthread_mutex_lock(&g_lock);
    OSStatus status = findKind(port, kInputPort) ? endpointStatus(find(source), kSource) : kMIDIInvalidPort;
    if (!status) {
        LBConnection **slot = &g_connections;
        while (*slot && ((*slot)->port != port || (*slot)->source != source)) slot = &(*slot)->next;
        if (!*slot) status = kMIDINoConnection;
        else {
            LBConnection *c = *slot;
            uint64_t serial = c->serial;
            *slot = c->next;
            free(c);
            listenIfConnected(source);
            while (!ownsCallback() && activeConnection(serial)) pthread_cond_wait(&g_changed, &g_lock);
        }
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}

// A public send/receive call has no buffer-length parameter. As in CoreMIDI, the
// caller must provide readable space for the declared list. Check the maximum
// encoded size, nonzero packet lengths, and protocol before accessing payload.
static OSStatus validateList(const void *list, bool modern, bool send, uint64_t now, int *format, size_t *size) {
    if (!list) return kParamErr;
    const uint8_t *bytes = list;
    size_t off = modern ? 8 : 4;
    uint32_t count;
    *format = kLegacy;
    if (modern) {
        memcpy(format, bytes, 4);
        if (!validProtocol(*format)) return kParamErr;
    }
    memcpy(&count, bytes + off - 4, 4);
    size_t header = modern ? 12 : 10;
    if (count > (kMaxListSize - off) / (header + (modern ? 4 : 1))) return kParamErr;
    uint64_t previous = 0;
    bool future = false;
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t timestamp;
        uint32_t length = 0;
        if (off > kMaxListSize - header) return kParamErr;
        memcpy(&timestamp, bytes + off, 8);
        if (modern) memcpy(&length, bytes + off + 8, 4);
        else { uint16_t n; memcpy(&n, bytes + off + 8, 2); length = n; }
        size_t unit = modern ? 4 : 1;
        if (send && !timestamp) timestamp = now;
        if (!length || length > (kMaxListSize - off - header) / unit || (i && timestamp < previous)) return kParamErr;
        // Check the whole effective timeline before rejecting unsupported future
        // scheduling, including cases with a decreasing timestamp after a future one.
        if (send && timestamp > now) future = true;
        previous = timestamp;
        off += header + length * unit;
    }
    *size = off;
    return future ? kUnimplemented : 0;
}
static void updateZeroTimestamps(uint8_t *bytes, bool modern, uint64_t now) {
    size_t off = modern ? 8 : 4;
    uint32_t count;
    memcpy(&count, bytes + off - 4, 4);
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t stamp;
        uint32_t length;
        memcpy(&stamp, bytes + off, 8);
        if (!stamp) memcpy(bytes + off, &now, 8);
        if (modern) memcpy(&length, bytes + off + 8, 4);
        else { uint16_t n; memcpy(&n, bytes + off + 8, 2); length = n; }
        off += modern ? 12 + length * 4 : 10 + length;
    }
}
static void invoke(LBFrame *frame, const void *list, void *connectionRef) {
    LBObject *target = frame->target;
    pushFrame(frame);
    pthread_mutex_unlock(&g_lock);
    if (target->format == kLegacy) target->readProc(list, target->refCon, connectionRef);
    else target->readBlock(list, connectionRef);
    pthread_mutex_lock(&g_lock);
    popFrame(frame);
}
static OSStatus routeReceived(MIDIObjectRef source, const void *list, bool modern) {
    int format;
    size_t size;
    OSStatus status = validateList(list, modern, false, 0, &format, &size);
    if (status) return status;
    pthread_mutex_lock(&g_lock);
    awaitCallbackAdmission();
    LBObject *s = find(source);
    status = endpointStatus(s, kSource);
    if (!status && s->format != format) status = kUnimplemented;
    // Capture connection membership by serial at entry. Later additions are outside
    // this send, and removals (including inside callbacks) take effect immediately.
    uint64_t limit = g_lastConnection, last = 0;
    while (!status && (s = findKind(source, kSource))) {
        LBConnection *next = NULL;
        for (LBConnection *c = g_connections; c; c = c->next) {
            if (c->source == source && c->serial > last && c->serial <= limit && (!next || c->serial < next->serial)) next = c;
        }
        if (!next) break;
        last = next->serial;
        LBObject *p = findKind(next->port, kInputPort);
        if (!p) continue;
        LBFrame frame = { .target = p, .source = source, .sourceOwner = s->owner, .connection = last };
        invoke(&frame, list, next->refCon);
        awaitCallbackAdmission();
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
// ---- translation between bytes and Universal MIDI Packets ----
typedef struct { uint8_t bytes[kMaxListSize]; } List;
// One arrival of bytes (a whole short message, or a part of a SysEx) as a list of the given format. Returns NULL when there is nothing to tell.
static const void *listOf(LBObject *s, int format, bool begins, const uint8_t *b, uint32_t n, uint64_t time, uint8_t *room) {
    if (format == kLegacy) {
        const uint32_t one = 1; const uint16_t length = (uint16_t)n;
        memcpy(room, &one, 4); memcpy(room + 4, &time, 8); memcpy(room + 12, &length, 2); memcpy(room + 14, b, n);
        return room;
    }
    uint32_t words[2], packets = 0;
    size_t off = 8;
#define EVENT(count) do { const uint32_t c_ = (count); memcpy(room + off, &time, 8); memcpy(room + off + 8, &c_, 4); memcpy(room + off + 12, words, c_ * 4); off += 12 + c_ * 4; ++packets; } while (0)
    if (begins || s->sysex || b[0] < 0x80 || b[0] == 0xF7) { // SysEx: six bytes in each packet, which says whether it is the first, a middle or the last one
        const bool ends = b[n - 1] == 0xF7;
        uint32_t at = begins, end = n - ends;
        bool first = begins;
        do {
            const uint32_t take = end - at > 6 ? 6 : end - at;
            const bool last = ends && at + take == end;
            uint8_t v[6] = {0};
            memcpy(v, b + at, take); at += take;
            words[0] = 0x30000000u | (first ? last ? 0 : 1 : last ? 3 : 2) << 20 | take << 16 | v[0] << 8 | v[1];
            words[1] = (uint32_t)v[2] << 24 | v[3] << 16 | v[4] << 8 | v[5];
            if (off + 20 > kMaxListSize) break;
            EVENT(2);
            first = false;
        } while (at < end);
    } else if (b[0] >= 0xF0) {
        words[0] = 0x10000000u | b[0] << 16 | (n > 1 ? b[1] : 0) << 8 | (n > 2 ? b[2] : 0);
        EVENT(1);
    } else if (format == kProtocol1) {
        words[0] = 0x20000000u | b[0] << 16 | b[1] << 8 | (n > 2 ? b[2] : 0);
        EVENT(1);
    } else { // MIDI 2.0: larger numbers, the middle stays the middle (M2-115: scaling up by repeating the lower bits above the middle)
        const uint32_t kind = b[0] >> 4, one = b[1], two = n > 2 ? b[2] : 0;
#define UP(v, from, to) ({ uint32_t x_ = (v), u_ = x_ << ((to) - (from)); if (x_ > 1u << ((from) - 1)) { uint32_t r_ = x_ & ((1u << ((from) - 1)) - 1); int k_ = (int)(to) - (int)(from) - ((int)(from) - 1); \
                           while (k_ > -(int)(from)) { u_ |= k_ >= 0 ? r_ << k_ : r_ >> -k_; k_ -= (int)(from) - 1; } } u_; })
        words[0] = 0x40000000u | b[0] << 16 | (kind == 0xC || kind == 0xD || kind == 0xE ? 0 : one << 8);
        words[1] = 0;
        if (kind == 8 || (kind == 9 && two)) words[1] = UP(two, 7, 16) << 16;
        else if (kind == 9) { words[0] = 0x40000000u | (b[0] & 0x8F) << 16 | one << 8; words[1] = 0; }  // velocity 0 is a note off
        else if (kind == 0xA || kind == 0xB) words[1] = UP(two, 7, 32);
        else if (kind == 0xC) words[1] = one << 24;
        else if (kind == 0xD) words[1] = UP(one, 7, 32);
        else words[1] = UP(one | two << 7, 14, 32);
#undef UP
        EVENT(2);
    }
#undef EVENT
    const int32_t protocol = format;
    memcpy(room, &protocol, 4); memcpy(room + 4, &packets, 4);
    return packets ? room : NULL;
}
// What a port of Windows received, to every port connected to it. Only the thread below calls this.
static void routeHardware(uint32_t key, const uint8_t *b, uint32_t n, uint64_t time) {
    static List rooms[3];
    const void *lists[3] = {0};
    bool made[3] = {false};
    const bool begins = b[0] == 0xF0;
    pthread_mutex_lock(&g_lock);
    awaitCallbackAdmission();
    LBObject *s = g_objects;
    while (s && (s->kind != kSource || s->port != key)) s = s->next;
    const MIDIObjectRef source = s ? s->ref : 0;
    uint64_t limit = g_lastConnection, last = 0;
    while ((s = findKind(source, kSource))) {
        LBConnection *next = NULL;
        for (LBConnection *c = g_connections; c; c = c->next) {
            if (c->source == source && c->serial > last && c->serial <= limit && (!next || c->serial < next->serial)) next = c;
        }
        if (!next) break;
        last = next->serial;
        LBObject *p = findKind(next->port, kInputPort);
        if (!p) continue;
        const int f = p->format;
        if (!made[f]) { made[f] = true; lists[f] = listOf(s, f, begins, b, n, time, rooms[f].bytes); }
        if (!lists[f]) continue;
        LBFrame frame = { .target = p, .source = source, .sourceOwner = s->owner, .connection = last };
        invoke(&frame, lists[f], next->refCon);
        awaitCallbackAdmission();
    }
    if ((s = findKind(source, kSource)) && (begins || s->sysex || b[0] < 0x80)) {
        // (real-time messages come between the parts of a SysEx and do not end it)
        if (b[n - 1] == 0xF7) s->sysex = false; else if (begins) s->sysex = true; else if (b[0] >= 0x80 && b[0] < 0xF8) s->sysex = false;
    }
    pthread_mutex_unlock(&g_lock);
}
static void *hardwareReader(void *context) {
    static uint8_t data[8192];
    HostArrival a;
    for (;;) if (lbmi_read(&a, data, sizeof data, 1000) && a.size) routeHardware(a.key, data, a.size, a.time);
    return context;
}
// Universal MIDI Packets as bytes for a port of Windows.
static void sendWords(uint32_t key, const uint32_t *w, uint32_t count, uint64_t time) {
    static const uint8_t sizes[16] = {1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4};
    for (uint32_t i = 0; i < count; i += sizes[w[i] >> 28]) {
        const uint32_t kind = w[i] >> 28, a = w[i], b = i + 1 < count ? w[i + 1] : 0;
        uint8_t out[8]; uint32_t n = 0;
        const uint8_t status = a >> 16;
        if (i + sizes[kind] > count) return;
        if (kind == 1 || kind == 2) {
            out[n++] = status;
            const bool two = kind == 2 ? (status & 0xE0) != 0xC0 : status == 0xF2, one = kind == 2 || two || status == 0xF1 || status == 0xF3;
            if (one) out[n++] = a >> 8 & 0x7F;
            if (two) out[n++] = a & 0x7F;
        } else if (kind == 3) {
            const uint32_t part = a >> 20 & 15, size = a >> 16 & 15;
            const uint8_t v[6] = {a >> 8, a, b >> 24, b >> 16, b >> 8, b};
            if (part > 3 || size > 6) continue;
            if (part < 2) out[n++] = 0xF0;
            for (uint32_t k = 0; k < size; ++k) out[n++] = v[k] & 0x7F;
            if (part == 0 || part == 3) out[n++] = 0xF7;
        } else if (kind == 4) {
            const uint8_t index = a >> 8 & 0x7F, channel = status & 15;
            switch (status >> 4) {
                case 0x8: out[0] = status; out[1] = index; out[2] = b >> 25; n = 3; break;
                case 0x9: out[0] = status; out[1] = index; out[2] = b >> 25; if (!out[2]) out[2] = 1; n = 3; break;  // (0 would be a note off)
                case 0xA: case 0xB: out[0] = status; out[1] = index; out[2] = b >> 25; n = 3; break;
                case 0xC:
                    if (a & 1) { const uint8_t bank[6] = {0xB0 | channel, 0, b >> 8 & 0x7F, 0xB0 | channel, 32, b & 0x7F}; lbmi_send(key, bank, 6, time); }
                    out[0] = status; out[1] = b >> 24 & 0x7F; n = 2; break;
                case 0xD: out[0] = status; out[1] = b >> 25; n = 2; break;
                case 0xE: out[0] = status; out[1] = b >> 18 & 0x7F; out[2] = b >> 25; n = 3; break;
                case 0x2: case 0x3: { // a registered or assignable controller in one message
                    const uint8_t c = 0xB0 | channel, high = status >> 4 == 2 ? 101 : 99;
                    const uint8_t all[12] = {c, high, index, c, high - 1, a & 0x7F, c, 6, b >> 25, c, 38, b >> 18 & 0x7F};
                    lbmi_send(key, all, 12, time); break; }
                default: break;
            }
        }
        if (n) lbmi_send(key, out, n, time);
    }
}
static void sendHardware(uint32_t key, const uint8_t *bytes, bool modern) {
    size_t off = modern ? 8 : 4;
    uint32_t count;
    memcpy(&count, bytes + off - 4, 4);
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t time;
        memcpy(&time, bytes + off, 8);
        if (modern) {
            uint32_t length, words[64];
            memcpy(&length, bytes + off + 8, 4);
            for (uint32_t at = 0; at < length;) { // (a packet has up to 64 words, a message up to 4)
                const uint32_t take = length - at < 64 ? length - at : 64;
                memcpy(words, bytes + off + 12 + at * 4, take * 4); sendWords(key, words, take, time); at += take;
            }
            off += 12 + length * 4;
        } else {
            uint16_t length;
            memcpy(&length, bytes + off + 8, 2);
            lbmi_send(key, bytes + off + 10, length, time);
            off += 10 + length;
        }
    }
}
static OSStatus routeSend(MIDIObjectRef port, MIDIObjectRef dest, const void *list, bool modern) {
    int format;
    size_t size;
    // A single host-time sample gives both validation and copy normalization
    // exactly the same timestamp for every zero-time event in this send.
    uint64_t now = mach_absolute_time();
    OSStatus status = validateList(list, modern, true, now, &format, &size);
    pthread_mutex_lock(&g_lock);
    LBObject *h = find(dest);
    const uint32_t key = h && h->kind == kDestination ? h->port : 0;
    const bool there = findKind(port, kOutputPort) != NULL;
    pthread_mutex_unlock(&g_lock);
    if (key && (!status || status == kUnimplemented)) { // (a port of Windows sends each message at its time)
        if (!there) return kMIDIInvalidPort;
        sendHardware(key, list, modern);
        return 0;
    }
    if (status) return status;
    uint8_t *copy = malloc(size);
    if (!copy) return kMemoryFull;
    memcpy(copy, list, size);
    updateZeroTimestamps(copy, modern, now);
    pthread_mutex_lock(&g_lock);
    awaitCallbackAdmission();
    LBObject *p = findKind(port, kOutputPort), *d = find(dest);
    status = p ? endpointStatus(d, kDestination) : kMIDIInvalidPort;
    if (!status && d->format != format) status = kUnimplemented;
    if (!status) {
        LBFrame frame = { .target = d, .output = port, .outputOwner = p->owner };
        invoke(&frame, copy, NULL);
    }
    pthread_mutex_unlock(&g_lock);
    free(copy);
    return status;
}
EXPORT OSStatus MIDIReceived(MIDIObjectRef source, const MIDIPacketList *list) { return routeReceived(source, list, false); }
EXPORT OSStatus MIDIReceivedEventList(MIDIObjectRef source, const MIDIEventList *list) { return routeReceived(source, list, true); }
EXPORT OSStatus MIDISend(MIDIObjectRef port, MIDIObjectRef dest, const MIDIPacketList *list) { return routeSend(port, dest, list, false); }
EXPORT OSStatus MIDISendEventList(MIDIObjectRef port, MIDIObjectRef dest, const MIDIEventList *list) { return routeSend(port, dest, list, true); }
EXPORT OSStatus MIDIFlushOutput(MIDIObjectRef dest) {
    // Only ports of Windows have events that wait. Validate a specified destination; zero means all.
    pthread_mutex_lock(&g_lock);
    LBObject *d = find(dest);
    OSStatus status = dest ? endpointStatus(d, kDestination) : 0;
    const uint32_t key = !status && dest ? d->port : 0;
    pthread_mutex_unlock(&g_lock);
    if (!status && (!dest || key)) lbmi_flush(key);
    return status;
}
EXPORT OSStatus MIDIRestart(void) { startHardware(); lbmi_rescan(); return 0; }

// ---- the devices of Windows ----
static void setString(LBObject *o, CFStringRef key, const char *text) {
    CFStringRef s = CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8);
    if (s) { CFDictionarySetValue(o->props, key, s); CFRelease(s); }
}
static void setNumber(LBObject *o, CFStringRef key, int32_t value) {
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
    if (n) { CFDictionarySetValue(o->props, key, n); CFRelease(n); }
}
static LBObject *addHardware(int kind, MIDIObjectRef owner, const HostPort *p, const char *name, int32_t id) {
    CFStringRef s = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    LBObject *o = s ? allocateObject(kind, kHardware, s) : NULL;
    if (s) CFRelease(s);
    if (!o) return NULL;
    if (!assignIdentity(o)) { freeObject(o); return NULL; }
    o->owner = owner;
    while (idInUse(id, NULL)) id = (id + 1) & 0x7FFFFFFF ? (id + 1) & 0x7FFFFFFF : 1;
    o->uniqueID = id;
    setString(o, kMIDIPropertyManufacturer, "");
    setString(o, kMIDIPropertyModel, p->device);
    setString(o, kMIDIPropertyDriverOwner, "com.apple.AppleMIDIUSBDriver");
    if (p->usb) setNumber(o, CFSTR("USBVendorProduct"), (int32_t)p->usb);
    if (p->serial[0]) setString(o, CFSTR("SerialNumber"), p->serial);
    publish(o);
    return o;
}
static int32_t hashed(const char *text, uint32_t more) {
    uint32_t h = 2166136261u ^ more;
    for (; *text; ++text) h = (h ^ (uint8_t)*text) * 16777619u;
    h &= 0x7FFFFFFF;
    return h ? (int32_t)h : 1;
}
static void setOffline(LBObject *o, bool offline) { o->offline = offline; setNumber(o, kMIDIPropertyOffline, offline); if (offline) o->sysex = false; }
static void readHardware(void) {
    bool news = false;
    HostPort p;
    pthread_mutex_lock(&g_lock);
    for (uint32_t i = 0; lbmi_port_at(i, &p); ++i) {
        LBObject *o = g_objects;
        while (o && o->port != p.key) o = o->next;
        if (!o) {
            // The device, its entity with this number, and the endpoint in it.
            LBObject *device = NULL, *entity = NULL;
            CFStringRef unit = CFStringCreateWithCString(NULL, p.unit, kCFStringEncodingUTF8);
            for (LBObject *d = g_objects; d && unit; d = d->next) {
                CFTypeRef u = d->kind == kDevice ? CFDictionaryGetValue(d->props, CFSTR("LBUnit")) : NULL;
                if (u && CFEqual(u, unit)) { device = d; break; }
            }
            if (!device && unit && (device = addHardware(kDevice, 0, &p, p.device, hashed(p.unit, 'd')))) CFDictionarySetValue(device->props, CFSTR("LBUnit"), unit);
            if (unit) CFRelease(unit);
            if (!device) continue;
            for (LBObject *e = g_objects; e; e = e->next) if (e->kind == kEntity && e->owner == device->ref && e->number == p.number) { entity = e; break; }
            if (!entity && (entity = addHardware(kEntity, device->ref, &p, p.name, hashed(p.unit, 'e' + 256 * p.number)))) entity->number = p.number;
            if (!entity) continue;
            o = addHardware(p.input ? kSource : kDestination, entity->ref, &p, p.name, p.id);
            if (!o) continue;
            o->port = p.key;
            o->offline = true;
        }
        if (o->offline != !p.online) { setOffline(o, !p.online); news = true; }
    }
    // A device and an entity are there as long as one of their endpoints is.
    for (int level = kEntity; news && level >= kDevice; --level) {
        for (LBObject *o = g_objects; o; o = o->next) {
            if (o->kind != level) continue;
            bool there = false;
            for (LBObject *c = g_objects; c; c = c->next) there |= c->owner == o->ref && !c->offline;
            if (o->offline != !there || !CFDictionaryContainsKey(o->props, kMIDIPropertyOffline)) setOffline(o, !there);
        }
    }
    if (news) setupChanged();
    pthread_mutex_unlock(&g_lock);
}
static uint32_t g_hardwareList;
static void *hardwareWatcher(void *context) {
    for (;;) {
        const uint32_t now = lbmi_wait_change(g_hardwareList, 60000);
        if (now != g_hardwareList) { g_hardwareList = now; readHardware(); }
    }
    return context;
}
static void beginHardware(void) {
    pthread_t thread;
    g_hardwareList = lbmi_wait_change(0, 3000); // (a client that asks for the devices at once gets them)
    readHardware();
    if (pthread_create(&thread, NULL, hardwareWatcher, NULL) == 0) pthread_detach(thread);
    if (pthread_create(&thread, NULL, hardwareReader, NULL) == 0) pthread_detach(thread);
}
static void startHardware(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, beginHardware);
}
static MIDIObjectRef childOf(MIDIObjectRef owner, int kind, unsigned long index) {
    MIDIObjectRef ref = 0;
    pthread_mutex_lock(&g_lock);
    for (LBObject *o = g_objects; o; o = o->next) if (o->kind == kind && o->owner == owner && index-- == 0) { ref = o->ref; break; }
    pthread_mutex_unlock(&g_lock);
    return ref;
}
static unsigned long childrenOf(MIDIObjectRef owner, int kind) {
    unsigned long count = 0;
    pthread_mutex_lock(&g_lock);
    for (LBObject *o = g_objects; o; o = o->next) count += o->kind == kind && o->owner == owner;
    pthread_mutex_unlock(&g_lock);
    return count;
}
static OSStatus ownerOf(MIDIObjectRef ref, int kind, MIDIObjectRef *owner) {
    if (owner) *owner = 0;
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(ref), *up = o ? findKind(o->owner, kind) : NULL;
    if (up && owner) *owner = up->ref;
    pthread_mutex_unlock(&g_lock);
    return up ? 0 : kMIDIObjectNotFound;
}

static unsigned long countKind(int kind) {
    unsigned long count = 0;
    pthread_mutex_lock(&g_lock);
    for (LBObject *o = g_objects; o; o = o->next) if (o->kind == kind && (!o->offline || kind == kDevice)) ++count;
    pthread_mutex_unlock(&g_lock);
    return count;
}
static MIDIObjectRef nthKind(int kind, unsigned long index) {
    MIDIObjectRef ref = 0;
    pthread_mutex_lock(&g_lock);
    for (LBObject *o = g_objects; o; o = o->next) if (o->kind == kind && (!o->offline || kind == kDevice) && index-- == 0) { ref = o->ref; break; }
    pthread_mutex_unlock(&g_lock);
    return ref;
}
EXPORT unsigned long MIDIGetNumberOfDevices(void) { startHardware(); return countKind(kDevice); }
EXPORT MIDIObjectRef MIDIGetDevice(unsigned long i) { return nthKind(kDevice, i); }
EXPORT unsigned long MIDIGetNumberOfSources(void) { startHardware(); return countKind(kSource); }
EXPORT MIDIObjectRef MIDIGetSource(unsigned long i) { return nthKind(kSource, i); }
EXPORT unsigned long MIDIGetNumberOfDestinations(void) { startHardware(); return countKind(kDestination); }
EXPORT MIDIObjectRef MIDIGetDestination(unsigned long i) { return nthKind(kDestination, i); }
EXPORT unsigned long MIDIDeviceGetNumberOfEntities(MIDIObjectRef d) { return childrenOf(d, kEntity); }
EXPORT MIDIObjectRef MIDIDeviceGetEntity(MIDIObjectRef d, unsigned long i) { return childOf(d, kEntity, i); }
EXPORT unsigned long MIDIEntityGetNumberOfSources(MIDIObjectRef e) { return childrenOf(e, kSource); }
EXPORT MIDIObjectRef MIDIEntityGetSource(MIDIObjectRef e, unsigned long i) { return childOf(e, kSource, i); }
EXPORT unsigned long MIDIEntityGetNumberOfDestinations(MIDIObjectRef e) { return childrenOf(e, kDestination); }
EXPORT MIDIObjectRef MIDIEntityGetDestination(MIDIObjectRef e, unsigned long i) { return childOf(e, kDestination, i); }
EXPORT OSStatus MIDIEntityGetDevice(MIDIObjectRef e, MIDIObjectRef *d) { return ownerOf(e, kDevice, d); }
EXPORT OSStatus MIDIEndpointGetEntity(MIDIObjectRef e, MIDIObjectRef *entity) {
    if (entity) *entity = 0;
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(e);
    OSStatus status = isEndpoint(o) ? 0 : kMIDIUnknownEndpoint;
    if (!status && o->port && entity) *entity = o->owner;
    pthread_mutex_unlock(&g_lock);
    return status;
}
EXPORT OSStatus MIDIObjectFindByUniqueID(int32_t id, MIDIObjectRef *object, int32_t *type) {
    if (object) *object = 0;
    if (type) *type = -1;
    pthread_mutex_lock(&g_lock);
    OSStatus status = kMIDIObjectNotFound;
    for (LBObject *o = g_objects; o; o = o->next) {
        if (o->uniqueID == id) {
            if (object) *object = o->ref;
            if (type) *type = o->kind == kSource ? 2 : o->kind == kDestination ? 3 : o->kind == kDevice ? 0 : o->kind == kEntity ? 1 : -1;
            status = 0;
            break;
        }
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
// These exported public properties are string-valued. In particular, display
// name is resolved from the stored name in this process-local implementation.
static bool stringProperty(CFStringRef key) {
    return CFEqual(key, kMIDIPropertyName) || CFEqual(key, kMIDIPropertyDisplayName) ||
           CFEqual(key, kMIDIPropertyManufacturer) || CFEqual(key, kMIDIPropertyModel) ||
           CFEqual(key, kMIDIPropertyDriverOwner);
}
static bool computedInteger(LBObject *o, CFStringRef key, int32_t *value) {
    if (CFEqual(key, kMIDIPropertyUniqueID)) *value = o->uniqueID;
    else if (CFEqual(key, kMIDIPropertyProtocolID) && isEndpoint(o)) *value = o->format && o->format != kHardware ? o->format : kProtocol1;
    else return false;
    return true;
}
static CFTypeRef storedProperty(LBObject *o, CFStringRef key) {
    if (CFEqual(key, kMIDIPropertyDisplayName)) key = kMIDIPropertyName;
    return CFDictionaryGetValue(o->props, key);
}
EXPORT OSStatus MIDIObjectGetIntegerProperty(MIDIObjectRef ref, CFStringRef key, int32_t *value) {
    if (!key || !value) return kParamErr;
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(ref);
    OSStatus status = kMIDIObjectNotFound;
    if (o) {
        if (computedInteger(o, key, value)) status = 0;
        else {
            CFTypeRef stored = storedProperty(o, key);
            if (!stored) status = kMIDIUnknownProperty;
            else if (CFGetTypeID(stored) != CFNumberGetTypeID()) status = kMIDIWrongPropertyType;
            else status = CFNumberGetValue(stored, kCFNumberSInt32Type, value) ? 0 : kMIDIWrongPropertyType;
        }
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
EXPORT OSStatus MIDIObjectSetIntegerProperty(MIDIObjectRef ref, CFStringRef key, int32_t value) {
    if (!key) return kParamErr;
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(ref);
    OSStatus status = 0;
    if (!o) status = kMIDIObjectNotFound;
    else if (stringProperty(key)) status = kMIDIWrongPropertyType;
    else if (CFEqual(key, kMIDIPropertyUniqueID)) {
        if (!value) status = kParamErr;
        else if (idInUse(value, o)) status = kMIDIIDNotUnique;
        else { o->uniqueID = value; if (isEndpoint(o)) setupChanged(); }
    } else if (CFEqual(key, kMIDIPropertyProtocolID)) status = kUnimplemented;
    else {
        CFTypeRef stored = storedProperty(o, key);
        if (stored && CFGetTypeID(stored) != CFNumberGetTypeID()) status = kMIDIWrongPropertyType;
        else {
            CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
            if (!n) status = kMemoryFull;
            else { CFDictionarySetValue(o->props, key, n); CFRelease(n); }
        }
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
static OSStatus getProperty(MIDIObjectRef ref, CFStringRef key, CFTypeID type, CFTypeRef *value) {
    if (!key || !value) return kParamErr;
    *value = NULL;
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(ref);
    OSStatus status = kMIDIObjectNotFound;
    if (o) {
        int32_t integer;
        if (computedInteger(o, key, &integer)) status = kMIDIWrongPropertyType;
        else {
            CFTypeRef result = storedProperty(o, key);
            if (!result) status = kMIDIUnknownProperty;
            else if (CFGetTypeID(result) != type) status = kMIDIWrongPropertyType;
            else { *value = CFRetain(result); status = 0; }
        }
    }
    pthread_mutex_unlock(&g_lock);
    return status;
}
EXPORT OSStatus MIDIObjectGetStringProperty(MIDIObjectRef ref, CFStringRef key, CFStringRef *value) {
    return getProperty(ref, key, CFStringGetTypeID(), (CFTypeRef *)value);
}
EXPORT OSStatus MIDIObjectGetDataProperty(MIDIObjectRef ref, CFStringRef key, CFDataRef *value) {
    return getProperty(ref, key, CFDataGetTypeID(), (CFTypeRef *)value);
}

EXPORT MIDIPacket *MIDIPacketListInit(MIDIPacketList *list) {
    if (!list) return NULL;
    list->numPackets = 0;
    return &list->packet[0];
}
EXPORT MIDIPacket *MIDIPacketListAdd(MIDIPacketList *list, size_t listSize, MIDIPacket *cur, uint64_t time, size_t n, const uint8_t *data) {
    if (!list || !cur || !data || !n || listSize > kMaxListSize || listSize < 14 || n > UINT16_MAX) return NULL;
    uintptr_t base = (uintptr_t)list, addr = (uintptr_t)cur;
    if (addr < base || addr - base < 4 || addr - base > listSize - 10) return NULL;
    size_t offset = addr - base;
    if (!list->numPackets && offset != 4) return NULL;
    if (list->numPackets) {
        uint64_t timestamp;
        uint16_t length;
        uint8_t *bytes = (uint8_t *)list;
        memcpy(&timestamp, bytes + offset, 8);
        memcpy(&length, bytes + offset + 8, 2);
        if (time < timestamp || length > listSize - offset - 10) return NULL;
        // Keep the existing join rule, while checking the encoded length and size.
        if (timestamp == time && length && bytes[offset + 10] != 0xF0 && data[0] != 0xF0) {
            if (n > UINT16_MAX - length || n > listSize - offset - 10 - length) return NULL;
            memmove(bytes + offset + 10 + length, data, n);
            length += (uint16_t)n;
            memcpy(bytes + offset + 8, &length, 2);
            return cur;
        }
        offset += 10 + length;
    }
    if (offset > listSize - 10 || n > listSize - offset - 10) return NULL;
    uint8_t *packet = (uint8_t *)list + offset;
    uint16_t length = (uint16_t)n;
    memcpy(packet, &time, 8);
    memcpy(packet + 8, &length, 2);
    memmove(packet + 10, data, n);
    ++list->numPackets;
    return (MIDIPacket *)packet;
}

