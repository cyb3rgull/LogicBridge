/*
 LogicBridge: CoreMIDI.framework for the guest. Stage 1: a MIDI system without devices. Clients, ports and the
 application's own virtual sources and destinations can be created (they are real objects of this process); no
 hardware endpoint exists yet, so the device, source and destination lists are empty. Stage 2 maps Windows MIDI.
*/
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define EXPORT __attribute__((visibility("default")))
typedef int32_t OSStatus;
typedef uint32_t MIDIObjectRef;
enum { kMIDIInvalidClient = -10830, kMIDIInvalidPort = -10831, kMIDIUnknownEndpoint = -10834,
       kMIDIUnknownProperty = -10835, kMIDIObjectNotFound = -10842, kMIDIWrongEndpointType = -10833 };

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

// The objects of this process: clients, ports and virtual endpoints, each with a unique ID and properties.
typedef struct { MIDIObjectRef ref; int kind; int32_t uniqueID; CFMutableDictionaryRef props; CFRunLoopSourceRef notify; } LBObject;
enum { kClient = 1, kInputPort, kOutputPort, kSource, kDestination };
static LBObject *g_objects; static size_t g_count, g_capacity;
static uint32_t g_nextRef = 0x4C420001;

static LBObject *newObject(int kind, CFStringRef name) {
    if (g_count == g_capacity) {
        g_capacity = g_capacity ? g_capacity * 2 : 16;
        g_objects = realloc(g_objects, g_capacity * sizeof *g_objects);
    }
    LBObject *o = &g_objects[g_count++];
    o->notify = NULL;
    o->ref = g_nextRef++; o->kind = kind; o->uniqueID = (int32_t) (o->ref ^ 0x2A5A0000);
    o->props = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (name) CFDictionarySetValue(o->props, kMIDIPropertyName, name);
    return o;
}
static LBObject *find(MIDIObjectRef ref) {
    for (size_t i = 0; i < g_count; i++) if (g_objects[i].ref == ref) return &g_objects[i];
    return NULL;
}

// A client's notifications (MIDI setup changes) are delivered on the run loop of the thread that created it, as by
// macOS: the client gets a source in that run loop's common modes. Without it a thread that only runs its run loop for
// those notifications (Logic's MIDI thread: -runUntilDate: in a loop) would find nothing to wait for and spin.
static void LBMIDINotifyPerform(void *info) {
    // No setup changes happen yet (stage 1 has no devices): nothing to deliver.
}
EXPORT OSStatus MIDIClientCreate(CFStringRef name, void *notifyProc, void *refCon, MIDIObjectRef *client) {
    if (!client) return -50;
    LBObject *o = newObject(kClient, name);
    CFRunLoopSourceContext context = {0};
    context.info = (void *) (uintptr_t) o->ref;
    context.perform = LBMIDINotifyPerform;
    o->notify = CFRunLoopSourceCreate(NULL, 0, &context);
    CFRunLoopRef loop = CFRunLoopGetCurrent();
    if (o->notify != NULL && loop != NULL) {
        CFRunLoopAddSource(loop, o->notify, kCFRunLoopCommonModes);
        CFRunLoopAddSource(loop, o->notify, kCFRunLoopDefaultMode);
    }
    *client = o->ref; return 0;
}
EXPORT OSStatus MIDIClientCreateWithBlock(CFStringRef name, MIDIObjectRef *client, void *block) { return MIDIClientCreate(name, NULL, NULL, client); }
EXPORT OSStatus MIDIClientDispose(MIDIObjectRef client) {
    LBObject *o = find(client);
    if (!o) return kMIDIInvalidClient;
    if (o->notify) { CFRunLoopSourceInvalidate(o->notify); CFRelease(o->notify); o->notify = NULL; }
    return 0;
}
EXPORT OSStatus MIDIInputPortCreate(MIDIObjectRef client, CFStringRef name, void *proc, void *refCon, MIDIObjectRef *port) {
    if (!find(client)) return kMIDIInvalidClient;
    if (port) *port = newObject(kInputPort, name)->ref; return 0;
}
EXPORT OSStatus MIDIInputPortCreateWithProtocol(MIDIObjectRef client, CFStringRef name, int32_t protocol, MIDIObjectRef *port, void *block) {
    return MIDIInputPortCreate(client, name, NULL, NULL, port);
}
EXPORT OSStatus MIDIOutputPortCreate(MIDIObjectRef client, CFStringRef name, MIDIObjectRef *port) {
    if (!find(client)) return kMIDIInvalidClient;
    if (port) *port = newObject(kOutputPort, name)->ref; return 0;
}
EXPORT OSStatus MIDIPortDispose(MIDIObjectRef port) { return find(port) ? 0 : kMIDIInvalidPort; }
EXPORT OSStatus MIDIPortConnectSource(MIDIObjectRef port, MIDIObjectRef source, void *refCon) {
    LBObject *s = find(source);
    if (!find(port)) return kMIDIInvalidPort;
    return s && s->kind == kSource ? 0 : kMIDIUnknownEndpoint;
}
EXPORT OSStatus MIDIPortDisconnectSource(MIDIObjectRef port, MIDIObjectRef source) { return MIDIPortConnectSource(port, source, NULL); }
EXPORT OSStatus MIDISourceCreate(MIDIObjectRef client, CFStringRef name, MIDIObjectRef *out) {
    if (!find(client)) return kMIDIInvalidClient;
    if (out) *out = newObject(kSource, name)->ref; return 0;
}
EXPORT OSStatus MIDISourceCreateWithProtocol(MIDIObjectRef client, CFStringRef name, int32_t protocol, MIDIObjectRef *out) { return MIDISourceCreate(client, name, out); }
EXPORT OSStatus MIDIDestinationCreate(MIDIObjectRef client, CFStringRef name, void *proc, void *refCon, MIDIObjectRef *out) {
    if (!find(client)) return kMIDIInvalidClient;
    if (out) *out = newObject(kDestination, name)->ref; return 0;
}
EXPORT OSStatus MIDIDestinationCreateWithProtocol(MIDIObjectRef client, CFStringRef name, int32_t protocol, MIDIObjectRef *out, void *block) {
    return MIDIDestinationCreate(client, name, NULL, NULL, out);
}
EXPORT OSStatus MIDIEndpointDispose(MIDIObjectRef e) { return find(e) ? 0 : kMIDIUnknownEndpoint; }
// Data the application's virtual source sends goes to the clients connected to it: there are none in this
// process' MIDI system yet besides the application itself, which does not read its own sources.
EXPORT OSStatus MIDIReceived(MIDIObjectRef source, const void *list) { LBObject *s = find(source); return s && s->kind == kSource ? 0 : kMIDIUnknownEndpoint; }
EXPORT OSStatus MIDIReceivedEventList(MIDIObjectRef source, const void *list) { return MIDIReceived(source, list); }
EXPORT OSStatus MIDISend(MIDIObjectRef port, MIDIObjectRef dest, const void *list) { return find(dest) ? 0 : kMIDIUnknownEndpoint; }
EXPORT OSStatus MIDISendEventList(MIDIObjectRef port, MIDIObjectRef dest, const void *list) { return MIDISend(port, dest, list); }
EXPORT OSStatus MIDIFlushOutput(MIDIObjectRef dest) { return 0; }
EXPORT OSStatus MIDIRestart(void) { return 0; }

// No hardware: no devices, and the system-wide sources and destinations are none.
EXPORT unsigned long MIDIGetNumberOfDevices(void) { return 0; }
EXPORT MIDIObjectRef MIDIGetDevice(unsigned long i) { return 0; }
EXPORT unsigned long MIDIGetNumberOfSources(void) { return 0; }
EXPORT MIDIObjectRef MIDIGetSource(unsigned long i) { return 0; }
EXPORT unsigned long MIDIGetNumberOfDestinations(void) { return 0; }
EXPORT MIDIObjectRef MIDIGetDestination(unsigned long i) { return 0; }
EXPORT unsigned long MIDIDeviceGetNumberOfEntities(MIDIObjectRef d) { return 0; }
EXPORT MIDIObjectRef MIDIDeviceGetEntity(MIDIObjectRef d, unsigned long i) { return 0; }
EXPORT unsigned long MIDIEntityGetNumberOfSources(MIDIObjectRef e) { return 0; }
EXPORT MIDIObjectRef MIDIEntityGetSource(MIDIObjectRef e, unsigned long i) { return 0; }
EXPORT unsigned long MIDIEntityGetNumberOfDestinations(MIDIObjectRef e) { return 0; }
EXPORT MIDIObjectRef MIDIEntityGetDestination(MIDIObjectRef e, unsigned long i) { return 0; }
EXPORT OSStatus MIDIEntityGetDevice(MIDIObjectRef e, MIDIObjectRef *d) { if (d) *d = 0; return kMIDIObjectNotFound; }
EXPORT OSStatus MIDIEndpointGetEntity(MIDIObjectRef e, MIDIObjectRef *entity) { if (entity) *entity = 0; return kMIDIObjectNotFound; }

EXPORT OSStatus MIDIObjectFindByUniqueID(int32_t id, MIDIObjectRef *object, int32_t *type) {
    for (size_t i = 0; i < g_count; i++)
        if (g_objects[i].uniqueID == id) {
            if (object) *object = g_objects[i].ref;
            if (type) *type = g_objects[i].kind == kSource ? 1 : g_objects[i].kind == kDestination ? 2 : -1;
            return 0;
        }
    if (object) *object = 0;
    return kMIDIObjectNotFound;
}
EXPORT OSStatus MIDIObjectGetIntegerProperty(MIDIObjectRef ref, CFStringRef key, int32_t *value) {
    LBObject *o = find(ref);
    if (!o) return kMIDIObjectNotFound;
    if (CFEqual(key, kMIDIPropertyUniqueID)) { *value = o->uniqueID; return 0; }
    CFNumberRef n = CFDictionaryGetValue(o->props, key);
    if (n && CFGetTypeID(n) == CFNumberGetTypeID()) { CFNumberGetValue(n, kCFNumberSInt32Type, value); return 0; }
    return kMIDIUnknownProperty;
}
EXPORT OSStatus MIDIObjectSetIntegerProperty(MIDIObjectRef ref, CFStringRef key, int32_t value) {
    LBObject *o = find(ref);
    if (!o) return kMIDIObjectNotFound;
    if (CFEqual(key, kMIDIPropertyUniqueID)) { o->uniqueID = value; return 0; }
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
    CFDictionarySetValue(o->props, key, n); CFRelease(n);
    return 0;
}
EXPORT OSStatus MIDIObjectGetStringProperty(MIDIObjectRef ref, CFStringRef key, CFStringRef *value) {
    LBObject *o = find(ref);
    if (!o) return kMIDIObjectNotFound;
    CFStringRef s = CFDictionaryGetValue(o->props, CFEqual(key, kMIDIPropertyDisplayName) ? kMIDIPropertyName : key);
    if (!s || CFGetTypeID(s) != CFStringGetTypeID()) return kMIDIUnknownProperty;
    *value = CFRetain(s); return 0;
}
EXPORT OSStatus MIDIObjectGetDataProperty(MIDIObjectRef ref, CFStringRef key, CFDataRef *value) {
    LBObject *o = find(ref);
    if (!o) return kMIDIObjectNotFound;
    CFDataRef d = CFDictionaryGetValue(o->props, key);
    if (!d || CFGetTypeID(d) != CFDataGetTypeID()) return kMIDIUnknownProperty;
    *value = CFRetain(d); return 0;
}

// MIDIPacketList: UInt32 numPackets, then packets { UInt64 timeStamp; UInt16 length; Byte data[length]; },
// 4-byte packed on x86_64.
#pragma pack(push, 4)
typedef struct { uint64_t timeStamp; uint16_t length; uint8_t data[256]; } MIDIPacket;
typedef struct { uint32_t numPackets; MIDIPacket packet[1]; } MIDIPacketList;
#pragma pack(pop)
EXPORT MIDIPacket *MIDIPacketListInit(MIDIPacketList *list) { list->numPackets = 0; return &list->packet[0]; }
EXPORT MIDIPacket *MIDIPacketListAdd(MIDIPacketList *list, size_t listSize, MIDIPacket *cur, uint64_t time, size_t n, const uint8_t *data) {
    uint8_t *end = (uint8_t *) list + listSize;
    MIDIPacket *p = cur;
    if (list->numPackets > 0) {
        // Data with the same time stamp and no system-exclusive start joins the current packet.
        int join = cur->timeStamp == time && cur->length > 0 && cur->data[0] != 0xF0 && n > 0 && data[0] != 0xF0;
        if (join) {
            if ((uint8_t *) cur->data + cur->length + n > end) return NULL;
            memcpy(cur->data + cur->length, data, n); cur->length += (uint16_t) n;
            return cur;
        }
        p = (MIDIPacket *) ((uint8_t *) cur->data + cur->length);
        p = (MIDIPacket *) (((uintptr_t) p + 3) & ~(uintptr_t) 3);
    }
    if ((uint8_t *) p->data + n > end || n > 0xFFFF) return NULL;
    p->timeStamp = time; p->length = (uint16_t) n; memcpy(p->data, data, n);
    list->numPackets++;
    return p;
}
