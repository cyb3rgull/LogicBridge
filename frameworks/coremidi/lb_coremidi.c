/* LogicBridge CoreMIDI: process-local virtual MIDI endpoints. */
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

enum { kClient = 1, kInputPort, kOutputPort, kSource, kDestination };
enum { kLegacy = 0, kProtocol1 = 1, kProtocol2 = 2, kMaxListSize = 65536 };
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

static void removeConnections(MIDIObjectRef ref) {
    LBConnection **slot = &g_connections;
    while (*slot) {
        LBConnection *c = *slot;
        if (c->source == ref || c->port == ref) { *slot = c->next; free(c); }
        else slot = &c->next;
    }
}
static OSStatus dispose(MIDIObjectRef ref, int kind) {
    pthread_mutex_lock(&g_lock);
    LBObject *o = find(ref);
    bool matches = kind == kClient ? o && o->kind == kClient :
                   kind == kInputPort ? o && (o->kind == kInputPort || o->kind == kOutputPort) : isEndpoint(o);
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
    if (!status && p->format != s->format) status = kUnimplemented;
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
static OSStatus routeSend(MIDIObjectRef port, MIDIObjectRef dest, const void *list, bool modern) {
    int format;
    size_t size;
    // A single host-time sample gives both validation and copy normalization
    // exactly the same timestamp for every zero-time event in this send.
    uint64_t now = mach_absolute_time();
    OSStatus status = validateList(list, modern, true, now, &format, &size);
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
    // No scheduled events exist. Validate a specified destination; zero means all.
    pthread_mutex_lock(&g_lock);
    OSStatus status = dest ? endpointStatus(find(dest), kDestination) : 0;
    pthread_mutex_unlock(&g_lock);
    return status;
}
EXPORT OSStatus MIDIRestart(void) { return kUnimplemented; }

static unsigned long countKind(int kind) {
    unsigned long count = 0;
    pthread_mutex_lock(&g_lock);
    for (LBObject *o = g_objects; o; o = o->next) if (o->kind == kind) ++count;
    pthread_mutex_unlock(&g_lock);
    return count;
}
static MIDIObjectRef nthKind(int kind, unsigned long index) {
    MIDIObjectRef ref = 0;
    pthread_mutex_lock(&g_lock);
    for (LBObject *o = g_objects; o; o = o->next) if (o->kind == kind && index-- == 0) { ref = o->ref; break; }
    pthread_mutex_unlock(&g_lock);
    return ref;
}
EXPORT unsigned long MIDIGetNumberOfDevices(void) { return 0; }
EXPORT MIDIObjectRef MIDIGetDevice(unsigned long i) { return 0; }
EXPORT unsigned long MIDIGetNumberOfSources(void) { return countKind(kSource); }
EXPORT MIDIObjectRef MIDIGetSource(unsigned long i) { return nthKind(kSource, i); }
EXPORT unsigned long MIDIGetNumberOfDestinations(void) { return countKind(kDestination); }
EXPORT MIDIObjectRef MIDIGetDestination(unsigned long i) { return nthKind(kDestination, i); }
EXPORT unsigned long MIDIDeviceGetNumberOfEntities(MIDIObjectRef d) { return 0; }
EXPORT MIDIObjectRef MIDIDeviceGetEntity(MIDIObjectRef d, unsigned long i) { return 0; }
EXPORT unsigned long MIDIEntityGetNumberOfSources(MIDIObjectRef e) { return 0; }
EXPORT MIDIObjectRef MIDIEntityGetSource(MIDIObjectRef e, unsigned long i) { return 0; }
EXPORT unsigned long MIDIEntityGetNumberOfDestinations(MIDIObjectRef e) { return 0; }
EXPORT MIDIObjectRef MIDIEntityGetDestination(MIDIObjectRef e, unsigned long i) { return 0; }
EXPORT OSStatus MIDIEntityGetDevice(MIDIObjectRef e, MIDIObjectRef *d) { if (d) *d = 0; return kMIDIObjectNotFound; }
EXPORT OSStatus MIDIEndpointGetEntity(MIDIObjectRef e, MIDIObjectRef *entity) {
    if (entity) *entity = 0;
    pthread_mutex_lock(&g_lock);
    OSStatus status = isEndpoint(find(e)) ? 0 : kMIDIUnknownEndpoint;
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
            if (type) *type = o->kind == kSource ? 2 : o->kind == kDestination ? 3 : -1;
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
    else if (CFEqual(key, kMIDIPropertyProtocolID) && isEndpoint(o)) *value = o->format ? o->format : kProtocol1;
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

