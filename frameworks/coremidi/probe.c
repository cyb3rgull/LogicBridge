#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stdatomic.h>

typedef int32_t OSStatus;
typedef uint32_t Ref;
#pragma pack(push,4)
typedef struct { uint64_t stamp; uint16_t length; uint8_t bytes[256]; } Packet;
typedef struct { uint32_t count; Packet packet[1]; } PacketList;
typedef struct { uint64_t stamp; uint32_t wordCount; uint32_t words[64]; } EventPacket;
typedef struct { int32_t protocol; uint32_t count; EventPacket packet[1]; } EventList;
#pragma pack(pop)
typedef struct { int32_t msg; uint32_t bytes; } Notify;
typedef void (*ReadProc)(const PacketList *, void *, void *);
typedef void (^ReceiveBlock)(const EventList *, void *);
typedef void (*NotifyProc)(const Notify *, void *);
extern OSStatus MIDIClientCreate(CFStringRef, NotifyProc, void *, Ref *);
extern OSStatus MIDIClientDispose(Ref);
extern OSStatus MIDIInputPortCreate(Ref, CFStringRef, ReadProc, void *, Ref *);
extern OSStatus MIDIInputPortCreateWithProtocol(Ref, CFStringRef, int32_t, Ref *, ReceiveBlock);
extern OSStatus MIDIOutputPortCreate(Ref, CFStringRef, Ref *);
extern OSStatus MIDIPortConnectSource(Ref, Ref, void *);
extern OSStatus MIDIPortDisconnectSource(Ref, Ref);
extern OSStatus MIDIPortDispose(Ref);
extern OSStatus MIDISourceCreate(Ref, CFStringRef, Ref *);
extern OSStatus MIDISourceCreateWithProtocol(Ref, CFStringRef, int32_t, Ref *);
extern OSStatus MIDIDestinationCreate(Ref, CFStringRef, ReadProc, void *, Ref *);
extern OSStatus MIDIDestinationCreateWithProtocol(Ref, CFStringRef, int32_t, Ref *, ReceiveBlock);
extern OSStatus MIDIEndpointDispose(Ref);
extern OSStatus MIDIEndpointGetEntity(Ref, Ref *);
extern OSStatus MIDIReceived(Ref, const PacketList *);
extern OSStatus MIDISend(Ref, Ref, const PacketList *);
extern OSStatus MIDIReceivedEventList(Ref, const EventList *);
extern OSStatus MIDISendEventList(Ref, Ref, const EventList *);
extern unsigned long MIDIGetNumberOfDevices(void), MIDIGetNumberOfSources(void), MIDIGetNumberOfDestinations(void);
extern Ref MIDIGetSource(unsigned long), MIDIGetDestination(unsigned long);
extern Packet *MIDIPacketListInit(PacketList *);
extern Packet *MIDIPacketListAdd(PacketList *, size_t, Packet *, uint64_t, size_t, const uint8_t *);
extern OSStatus MIDIObjectGetIntegerProperty(Ref, CFStringRef, int32_t *);
extern OSStatus MIDIObjectSetIntegerProperty(Ref, CFStringRef, int32_t);
extern OSStatus MIDIObjectFindByUniqueID(int32_t, Ref *, int32_t *);
extern OSStatus MIDIObjectGetStringProperty(Ref, CFStringRef, CFStringRef *);
extern OSStatus MIDIObjectGetDataProperty(Ref, CFStringRef, CFDataRef *);
extern const CFStringRef kMIDIPropertyUniqueID, kMIDIPropertyProtocolID, kMIDIPropertyName, kMIDIPropertyDisplayName;
extern const CFStringRef kMIDIPropertyManufacturer, kMIDIPropertyModel, kMIDIPropertyDriverOwner;
extern const CFStringRef kMIDIPropertyConnectionUniqueID, kMIDIPropertyOffline;

static _Atomic int failures, assertions;
static void check(int ok, const char *description, int line) {
    atomic_fetch_add(&assertions, 1);
    if (!ok) { atomic_fetch_add(&failures, 1); printf("FAIL %d %s\n", line, description); }
}
#define CHECK(x) check(!!(x), #x, __LINE__)
#define CREATE(x) do { OSStatus status = (x); CHECK(status == 0); if(status) { printf("SETUP FAILED %d\n", status); return 102; } } while(0)

static Ref client1, client2, output, sourceA, sourceB, lazyPort, lazyOther, selfDest;
static int connA, connB, connOther, connModern, notes, notified;
static PacketList packets;
static PacketList sendPackets;
static void setPackets(PacketList *l, uint64_t first, uint64_t second) {
    memset(l, 0, sizeof *l);
    l->count = 2;
    uint8_t *p = (uint8_t *)l + 4;
    uint16_t length = 3;
    memcpy(p, &first, 8); memcpy(p+8, &length, 2); memcpy(p+10, (uint8_t[]){0x90, 60, 75}, 3);
    p += 13;
    memcpy(p, &second, 8); memcpy(p+8, &length, 2); memcpy(p+10, (uint8_t[]){0x80, 60, 0}, 3);
}
typedef struct { int calls, last, destination; void *expect; uint64_t firstStamp, lastStamp; } Counter;
static void readPackets(const PacketList *list, void *readRef, void *sourceRef) {
    Counter *c = readRef;
    CHECK(c != NULL);
    ++c->calls;
    if (sourceRef == &connA) c->last = 1;
    else if (sourceRef == &connB) c->last = 2;
    else if (sourceRef == &connOther) c->last = 3;
    else if (!sourceRef) c->last = 0;
    else CHECK(0);
    CHECK(!c->expect || sourceRef == c->expect);
    CHECK(list && list->count == 2);
    if (!list || list->count != 2) return;
    const uint8_t *p = (const uint8_t *)list + 4;
    uint64_t t;
    uint16_t n;
    memcpy(&t, p, 8); memcpy(&n, p+8, 2);
    c->firstStamp = t;
    CHECK(c->destination ? (t > 0) : (t == 11));
    CHECK(n == 3 && !memcmp(p+10, (uint8_t[]){0x90,60,75},3));
    p += 13;
    memcpy(&t, p, 8); memcpy(&n, p+8, 2);
    c->lastStamp = t;
    CHECK(c->destination ? (t > 0) : (t == 12));
    CHECK(n == 3 && !memcmp(p+10, (uint8_t[]){0x80,60,0},3));
}
static void checkLegacyTiming(Ref dest, Counter *counter, uint64_t first, uint64_t second, OSStatus expected) {
    PacketList input, original;
    setPackets(&input,first,second);
    memcpy(&original,&input,sizeof input);
    int calls = counter->calls;
    uint64_t before = mach_absolute_time();
    CHECK(MIDISend(output,dest,&input) == expected);
    uint64_t after = mach_absolute_time();
    CHECK(!memcmp(&input,&original,sizeof input));
    CHECK(counter->calls == calls + (expected == 0));
    if (!expected && counter->calls == calls + 1) {
        CHECK(counter->firstStamp <= counter->lastStamp);
        if (first) CHECK(counter->firstStamp == first);
        else CHECK(counter->firstStamp >= before && counter->firstStamp <= after);
        if (second) CHECK(counter->lastStamp == second);
        else CHECK(counter->lastStamp >= before && counter->lastStamp <= after);
        if (!first && !second) CHECK(counter->firstStamp == counter->lastStamp);
    }
}
static void checkName(Ref endpoint, CFStringRef key, CFStringRef expected) {
    CFStringRef value = NULL;
    OSStatus status = MIDIObjectGetStringProperty(endpoint,key,&value);
    CHECK(status == 0);
    CHECK(value && CFEqual(value,expected));
    if (value) CFRelease(value);
}
static void checkTypedProperties(Ref endpoint, Ref client) {
    int32_t number = 0;
    CFStringRef string = NULL;
    CFDataRef data = NULL;
    checkName(endpoint,kMIDIPropertyName,CFSTR("source A"));
    checkName(endpoint,kMIDIPropertyDisplayName,CFSTR("source A"));
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyName,&number) == -10836);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyDisplayName,&number) == -10836);
    CHECK(MIDIObjectGetDataProperty(endpoint,kMIDIPropertyName,&data) == -10836 && data == NULL);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyManufacturer,&number) == -10835);
    CHECK(MIDIObjectGetDataProperty(endpoint,kMIDIPropertyManufacturer,&data) == -10835 && data == NULL);
    CHECK(MIDIObjectGetStringProperty(endpoint,kMIDIPropertyManufacturer,&string) == -10835 && string == NULL);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyName,17) == -10836);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyDisplayName,18) == -10836);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyManufacturer,19) == -10836);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyModel,20) == -10836);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyDriverOwner,21) == -10836);
    checkName(endpoint,kMIDIPropertyName,CFSTR("source A"));
    checkName(endpoint,kMIDIPropertyDisplayName,CFSTR("source A"));
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyManufacturer,&number) == -10835);
    CHECK(MIDIObjectGetStringProperty(endpoint,kMIDIPropertyUniqueID,&string) == -10836 && string == NULL);
    CHECK(MIDIObjectGetDataProperty(endpoint,kMIDIPropertyUniqueID,&data) == -10836 && data == NULL);
    CHECK(MIDIObjectGetStringProperty(endpoint,kMIDIPropertyProtocolID,&string) == -10836 && string == NULL);
    CHECK(MIDIObjectGetDataProperty(endpoint,kMIDIPropertyProtocolID,&data) == -10836 && data == NULL);
    CHECK(MIDIObjectGetStringProperty(client,kMIDIPropertyProtocolID,&string) == -10835 && string == NULL);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyProtocolID,&number) == 0 && number == 1);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyProtocolID,2) == -4);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyProtocolID,&number) == 0 && number == 1);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyConnectionUniqueID,0) == 0);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyConnectionUniqueID,&number) == 0 && number == 0);
    CHECK(MIDIObjectGetDataProperty(endpoint,kMIDIPropertyConnectionUniqueID,&data) == -10836 && data == NULL);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,kMIDIPropertyOffline,0) == 0);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyOffline,&number) == 0 && number == 0);
    CHECK(MIDIObjectGetStringProperty(endpoint,kMIDIPropertyOffline,&string) == -10836 && string == NULL);
    CHECK(MIDIObjectSetIntegerProperty(endpoint,CFSTR("customInteger"),42) == 0);
    CHECK(MIDIObjectGetIntegerProperty(endpoint,CFSTR("customInteger"),&number) == 0 && number == 42);
    CHECK(MIDIObjectGetStringProperty(endpoint,CFSTR("customInteger"),&string) == -10836 && string == NULL);
    CHECK(MIDIObjectGetStringProperty(endpoint,CFSTR("missing"),&string) == -10835 && string == NULL);
}
static void notify(const Notify *note, void *ref) {
    CHECK(ref == &notified);
    CHECK(note && note->msg == 1 && note->bytes == sizeof *note);
    ++notified;
}
static void selfDispose(const PacketList *list, void *ref, void *source) {
    (void)list; (void)ref;
    CHECK(source == NULL);
    ++notes;
    CHECK(MIDIEndpointDispose(selfDest) == 0);
    CHECK(MIDIGetNumberOfDestinations() == 1);
}
static void removeLater(const PacketList *list, void *ref, void *source) {
    (void)list; (void)ref;
    CHECK(source == &connA);
    ++notes;
    CHECK(MIDIPortDisconnectSource(lazyOther, sourceA) == 0);
    CHECK(MIDIPortDispose(lazyPort) == 0);
    CHECK(MIDISend(output, selfDest, &sendPackets) == 0);
    CHECK(MIDIReceived(sourceB, &packets) == 0);
}
static void checkEvents(const EventList *list) {
    CHECK(list && list->protocol == 1 && list->count == 2);
    if (!list || list->count != 2) return;
    const uint8_t *p = (const uint8_t *)list + 8;
    uint32_t n, w;
    memcpy(&n,p+8,4); memcpy(&w,p+12,4);
    CHECK(n == 1 && w == 0x20903c64);
    p += 16;
    memcpy(&n,p+8,4); memcpy(&w,p+12,4);
    CHECK(n == 1 && w == 0x20803c00);
}
static OSStatus modernInput(Ref client, Ref *out, int *counter, void *context) {
    return MIDIInputPortCreateWithProtocol(client, CFSTR("modern input"), 1, out, ^(const EventList *l, void *s) {
        CHECK(s == context);
        ++*counter;
        checkEvents(l);
    });
}
typedef struct { int calls; uint64_t firstStamp, lastStamp; } ModernCounter;
static OSStatus modernDestination(Ref client, Ref *out, ModernCounter *counter) {
    return MIDIDestinationCreateWithProtocol(client, CFSTR("modern destination"), 1, out, ^(const EventList *l, void *s) {
        CHECK(s == NULL);
        ++counter->calls;
        checkEvents(l);
        if (l && l->count == 2) {
            const uint8_t *p = (const uint8_t *)l + 8;
            memcpy(&counter->firstStamp,p,8);
            memcpy(&counter->lastStamp,p+16,8);
        }
    });
}
static void setEvents(EventList *list, uint64_t first, uint64_t second) {
    memset(list,0,sizeof *list);
    list->protocol=1;
    list->count=2;
    uint8_t *ep=(uint8_t *)list+8;
    uint32_t one=1,word=0x20903c64;
    memcpy(ep,&first,8); memcpy(ep+8,&one,4); memcpy(ep+12,&word,4); ep+=16;
    word=0x20803c00;
    memcpy(ep,&second,8); memcpy(ep+8,&one,4); memcpy(ep+12,&word,4);
}
static void checkModernTiming(Ref dest, ModernCounter *counter, uint64_t first, uint64_t second, OSStatus expected) {
    EventList input, original;
    setEvents(&input,first,second);
    memcpy(&original,&input,sizeof input);
    int calls = counter->calls;
    uint64_t before = mach_absolute_time();
    CHECK(MIDISendEventList(output,dest,&input) == expected);
    uint64_t after = mach_absolute_time();
    CHECK(!memcmp(&input,&original,sizeof input));
    CHECK(counter->calls == calls + (expected == 0));
    if (!expected && counter->calls == calls + 1) {
        CHECK(counter->firstStamp <= counter->lastStamp);
        if (first) CHECK(counter->firstStamp == first);
        else CHECK(counter->firstStamp >= before && counter->firstStamp <= after);
        if (second) CHECK(counter->lastStamp == second);
        else CHECK(counter->lastStamp >= before && counter->lastStamp <= after);
        if (!first && !second) CHECK(counter->firstStamp == counter->lastStamp);
    }
}
static _Atomic int threadEntered, releaseCallback, threadReturned, disconnectStarted, disconnectReturned, disconnectRemoved;
static _Atomic int primaryCalls, diagnosticCalls;
static Ref slowPort;
static PacketList disconnectProbePackets;
static void slowCallback(const PacketList *list, void *ref, void *source) {
    (void)ref;
    CHECK(source == &connOther);
    if (list && list->packet[0].stamp == 31) {
        atomic_fetch_add(&diagnosticCalls,1);
        return;
    }
    atomic_fetch_add(&primaryCalls,1);
    CHECK(list && list->packet[0].stamp == 11);
    atomic_store(&threadEntered, 1);
    // While this original callback is parked on its owning thread, reentrant
    // receives admit any still-present subscription. A receive without a nested
    // callback proves removal by the disconnector, without relying on a delay.
    for (int i=0; i<2000 && !atomic_load(&releaseCallback); ++i) {
        if (atomic_load(&disconnectStarted)) {
            int previous = atomic_load(&diagnosticCalls);
            OSStatus status = MIDIReceived(sourceA,&disconnectProbePackets);
            if (status) { CHECK(status == 0); break; }
            int delta = atomic_load(&diagnosticCalls)-previous;
            if (delta == 0) {
                CHECK(!atomic_load(&disconnectReturned));
                atomic_store(&disconnectRemoved,1);
                break;
            }
            if (delta != 1) { CHECK(delta == 1); break; }
        }
        usleep(1000);
    }
    for (int i=0; i<2000 && !atomic_load(&releaseCallback); ++i) usleep(1000);
    CHECK(atomic_load(&releaseCallback));
    CHECK(MIDIGetNumberOfSources() >= 1);
}
static void *sendThread(void *unused) {
    (void)unused;
    CHECK(MIDIReceived(sourceA, &packets) == 0);
    atomic_store(&threadReturned, 1);
    return NULL;
}
static void *disconnectThread(void *unused) {
    (void)unused;
    atomic_store(&disconnectStarted, 1);
    CHECK(MIDIPortDisconnectSource(slowPort, sourceA) == 0);
    atomic_store(&disconnectReturned, 1);
    return NULL;
}
int main(void) {
    setvbuf(stdout,NULL,_IONBF,0);
    CHECK(MIDIGetNumberOfDevices() == 0 && MIDIGetNumberOfSources() == 0 && MIDIGetNumberOfDestinations() == 0);
    CREATE(MIDIClientCreate(CFSTR("sender"), notify, &notified, &client1));
    CREATE(MIDIClientCreate(CFSTR("receiver"), NULL, NULL, &client2));
    CREATE(MIDIOutputPortCreate(client1, CFSTR("output"), &output));
    CREATE(MIDISourceCreate(client1, CFSTR("source A"), &sourceA));
    CREATE(MIDISourceCreate(client2, CFSTR("source B"), &sourceB));
    Counter p1 = {0}, p2 = {.expect = &connOther}, d1 = {.destination = 1}, d2 = {.destination = 1};
    Ref in1,in2,dest1,dest2;
    CREATE(MIDIInputPortCreate(client2, CFSTR("input 1"), readPackets, &p1, &in1));
    CREATE(MIDIInputPortCreate(client2, CFSTR("input 2"), readPackets, &p2, &in2));
    CREATE(MIDIDestinationCreate(client2, CFSTR("destination 1"), readPackets, &d1, &dest1));
    CREATE(MIDIDestinationCreate(client1, CFSTR("destination 2"), readPackets, &d2, &dest2));
    CHECK(MIDIGetNumberOfSources() == 2 && MIDIGetSource(0) == sourceA && MIDIGetSource(1) == sourceB && !MIDIGetSource(2));
    CHECK(MIDIGetNumberOfDestinations() == 2 && MIDIGetDestination(0) == dest1 && MIDIGetDestination(1) == dest2 && !MIDIGetDestination(2));
    CHECK(MIDIGetNumberOfDevices() == 0);
    Ref entity = 1;
    CHECK(MIDIEndpointGetEntity(sourceA, &entity) == 0 && entity == 0);
    int32_t idA=0, idB=0, type=0;
    Ref object=0;
    CHECK(MIDIObjectGetIntegerProperty(sourceA,kMIDIPropertyUniqueID,&idA) == 0 && idA);
    CHECK(MIDIObjectGetIntegerProperty(sourceB,kMIDIPropertyUniqueID,&idB) == 0 && idB && idB != idA);
    CHECK(MIDIObjectFindByUniqueID(idA,&object,&type) == 0 && object == sourceA && type == 2);
    CHECK(MIDIObjectSetIntegerProperty(sourceB,kMIDIPropertyUniqueID,idA) == -10843);
    CHECK(MIDIObjectGetIntegerProperty(sourceB,kMIDIPropertyUniqueID,&idB) == 0 && idB != idA);
    checkTypedProperties(sourceA,client1);
    CHECK(MIDIPortConnectSource(in1,sourceA,&connA) == 0);
    CHECK(MIDIPortConnectSource(in1,sourceB,&connB) == 0);
    CHECK(MIDIPortConnectSource(in2,sourceA,&connOther) == 0);
    CHECK(MIDIPortConnectSource(in1,sourceA,&connA) == 0);
    CHECK(MIDIPortConnectSource(in1,sourceA,&connB) == -50);
    setPackets(&packets,11,12);
    setPackets(&sendPackets,0,0);
    CHECK(MIDIReceived(sourceA,&packets) == 0);
    CHECK(p1.calls == 1 && p1.last == 1 && p2.calls == 1 && p2.last == 3);
    CHECK(MIDIReceived(sourceB,&packets) == 0);
    CHECK(p1.calls == 2 && p1.last == 2 && p2.calls == 1);
    CHECK(MIDISend(output,dest1,&sendPackets) == 0);
    CHECK(d1.calls == 1 && d1.last == 0 && d2.calls == 0);
    CHECK(MIDISend(output,dest2,&sendPackets) == 0);
    CHECK(d1.calls == 1 && d2.calls == 1 && d2.last == 0);
    CHECK(sendPackets.packet[0].stamp == 0);
    CHECK(MIDIPortDisconnectSource(in2,sourceA) == 0);
    CHECK(MIDIPortDisconnectSource(in2,sourceA) == -10833);
    CHECK(MIDIReceived(sourceA,&packets) == 0 && p1.calls == 3 && p2.calls == 1);
    CHECK(MIDIPortDispose(in2) == 0);
    CHECK(MIDIPortConnectSource(in2,sourceA,NULL) == -10831);
    CHECK(MIDIEndpointDispose(dest2) == 0);
    CHECK(MIDISend(output,dest2,&sendPackets) == -10834 && d2.calls == 1);
    CHECK(MIDISend(in1,dest1,&sendPackets) == -10831);
    CHECK(MIDISend(output,sourceA,&sendPackets) == -10832);
    CHECK(MIDIReceived(dest1,&packets) == -10832);
    CHECK(MIDIPortConnectSource(in1,dest1,NULL) == -10832);
    CHECK(MIDIReceived(sourceA,NULL) == -50);
    CHECK(MIDISend(output,dest1,NULL) == -50);
    PacketList malformed = { .count = UINT32_MAX };
    CHECK(MIDIReceived(sourceA,&malformed) == -50);
    malformed.count = 1;
    malformed.packet[0].length = UINT16_MAX;
    CHECK(MIDIReceived(sourceA,&malformed) == -50);
    setPackets(&malformed,UINT64_MAX,UINT64_MAX);
    CHECK(MIDISend(output,dest1,&malformed) == -4);
    CHECK(d1.calls == 1);
    // Zero is sampled once per send; a mixed list is ordered by effective times.
    checkLegacyTiming(dest1,&d1,0,0,0);
    checkLegacyTiming(dest1,&d1,1,0,0);
    checkLegacyTiming(dest1,&d1,0,1,-50);
    checkLegacyTiming(dest1,&d1,1,2,0);
    checkLegacyTiming(dest1,&d1,0,UINT64_MAX,-4);
    checkLegacyTiming(dest1,&d1,UINT64_MAX,0,-50);
    // Native x86_64 traversal and constructor bounds.
    PacketList built;
    Packet *first = MIDIPacketListInit(&built);
    first = MIDIPacketListAdd(&built,sizeof built,first,11,3,(uint8_t[]){0x90,60,75});
    CHECK(first && built.count == 1);
    if (first) {
        Packet *second = MIDIPacketListAdd(&built,sizeof built,first,12,3,(uint8_t[]){0x80,60,0});
        CHECK(second && (uint8_t *)second - (uint8_t *)first == 13 && built.count == 2);
        if (second) CHECK(MIDIPacketListAdd(&built,sizeof built,second,12,UINT16_MAX,(uint8_t[]){0x90}) == NULL);
    }
    Counter later = {0};
    CREATE(MIDIInputPortCreate(client2,CFSTR("reentrant"),removeLater,NULL,&lazyPort));
    CREATE(MIDIInputPortCreate(client2,CFSTR("later"),readPackets,&later,&lazyOther));
    CREATE(MIDIDestinationCreate(client2,CFSTR("self disposal"),selfDispose,NULL,&selfDest));
    CHECK(MIDIPortConnectSource(lazyPort,sourceA,&connA) == 0);
    CHECK(MIDIPortConnectSource(lazyOther,sourceA,&connOther) == 0);
    CHECK(MIDIReceived(sourceA,&packets) == 0);
    CHECK(notes == 2 && later.calls == 0 && p1.calls == 5 && p1.last == 2);
    CHECK(MIDISend(output,selfDest,&sendPackets) == -10834);
    CHECK(MIDIPortConnectSource(lazyPort,sourceA,NULL) == -10831);
    CHECK(MIDIPortDisconnectSource(in1,sourceA) == 0);
    // Explicit disconnect after a conflicting duplicate allows genuine rebinding.
    Ref reboundPort;
    Counter rebound = {.expect = &connA};
    CREATE(MIDIInputPortCreate(client2,CFSTR("rebound"),readPackets,&rebound,&reboundPort));
    CHECK(MIDIPortConnectSource(reboundPort,sourceA,&connA) == 0);
    CHECK(MIDIPortConnectSource(reboundPort,sourceA,&connA) == 0);
    CHECK(MIDIPortConnectSource(reboundPort,sourceA,&connB) == -50);
    CHECK(MIDIReceived(sourceA,&packets) == 0 && rebound.calls == 1 && rebound.last == 1);
    CHECK(MIDIPortDisconnectSource(reboundPort,sourceA) == 0);
    rebound.expect = &connB;
    CHECK(MIDIPortConnectSource(reboundPort,sourceA,&connB) == 0);
    CHECK(MIDIReceived(sourceA,&packets) == 0 && rebound.calls == 2 && rebound.last == 2);
    CHECK(MIDIPortDispose(reboundPort) == 0);
    setPackets(&disconnectProbePackets,31,32);
    CREATE(MIDIInputPortCreate(client2,CFSTR("slow"),slowCallback,NULL,&slowPort));
    CHECK(MIDIPortConnectSource(slowPort,sourceA,&connOther) == 0);
    pthread_t sender, disconnector;
    if (!pthread_create(&sender,NULL,sendThread,NULL)) {
        for (int i=0; i<1000 && !atomic_load(&threadEntered) && !atomic_load(&threadReturned); ++i) usleep(1000);
        CHECK(atomic_load(&threadEntered));
        if (atomic_load(&threadEntered)) {
            int error = pthread_create(&disconnector,NULL,disconnectThread,NULL);
            CHECK(!error);
            if (!error) {
                for (int i=0;i<2000 && !atomic_load(&disconnectRemoved);++i) usleep(1000);
                CHECK(atomic_load(&disconnectStarted));
                CHECK(atomic_load(&disconnectRemoved));
                CHECK(atomic_load(&primaryCalls) == 1);
                CHECK(!atomic_load(&disconnectReturned));
                atomic_store(&releaseCallback,1);
                pthread_join(disconnector,NULL);
                CHECK(atomic_load(&disconnectReturned));
            }
        }
        atomic_store(&releaseCallback,1);
        pthread_join(sender,NULL);
        CHECK(atomic_load(&threadReturned));
    } else CHECK(0);
    CHECK(atomic_load(&primaryCalls) == 1);
    int diagnosticBefore = atomic_load(&diagnosticCalls);
    int totalBefore = atomic_load(&primaryCalls) + diagnosticBefore;
    CHECK(MIDIReceived(sourceA,&packets) == 0);
    CHECK(atomic_load(&primaryCalls) == 1);
    CHECK(atomic_load(&diagnosticCalls) == diagnosticBefore);
    CHECK(atomic_load(&primaryCalls) + atomic_load(&diagnosticCalls) == totalBefore);
    printf("DISCONNECT removal=%d primary=%d diagnostic=%d total=%d returned=%d\n",
           atomic_load(&disconnectRemoved),atomic_load(&primaryCalls),atomic_load(&diagnosticCalls),
           atomic_load(&primaryCalls)+atomic_load(&diagnosticCalls),atomic_load(&disconnectReturned));
    CHECK(MIDIPortDispose(slowPort) == 0);
    Ref modernSrc,modernIn,modernDest;
    int modernInCount=0;
    ModernCounter modernDestCount = {0};
    CREATE(MIDISourceCreateWithProtocol(client1,CFSTR("modern source"),1,&modernSrc));
    CREATE(modernInput(client2,&modernIn,&modernInCount,&connModern));
    CREATE(modernDestination(client2,&modernDest,&modernDestCount));
    CHECK(MIDIPortConnectSource(modernIn,modernSrc,&connModern) == 0);
    CHECK(MIDIPortConnectSource(modernIn,modernSrc,&connModern) == 0);
    CHECK(MIDIPortConnectSource(modernIn,modernSrc,&connB) == -50);
    CHECK(MIDIPortConnectSource(in1,modernSrc,NULL) == -4);
    CHECK(MIDIPortConnectSource(modernIn,sourceA,NULL) == -4);
    CHECK(MIDIObjectGetIntegerProperty(modernSrc,kMIDIPropertyProtocolID,&type) == 0 && type == 1);
    EventList events;
    setEvents(&events,0,0);
    CHECK(MIDIReceivedEventList(modernSrc,&events) == 0 && modernInCount == 1);
    CHECK(MIDISendEventList(output,modernDest,&events) == 0 && modernDestCount.calls == 1);
    checkModernTiming(modernDest,&modernDestCount,0,0,0);
    checkModernTiming(modernDest,&modernDestCount,1,0,0);
    checkModernTiming(modernDest,&modernDestCount,0,1,-50);
    checkModernTiming(modernDest,&modernDestCount,1,2,0);
    checkModernTiming(modernDest,&modernDestCount,0,UINT64_MAX,-4);
    checkModernTiming(modernDest,&modernDestCount,UINT64_MAX,0,-50);
    CHECK(MIDISendEventList(output,dest1,&events) == -4);
    CHECK(MIDIReceived(modernSrc,&packets) == -4);
    events.protocol=9;
    CHECK(MIDIReceivedEventList(modernSrc,&events) == -50);
    events.protocol=1;
    events.packet[0].wordCount=UINT32_MAX;
    CHECK(MIDIReceivedEventList(modernSrc,&events) == -50);
    events.packet[0].wordCount=1;
    CHECK(MIDIPortDisconnectSource(modernIn,modernSrc) == 0);
    CHECK(MIDIReceivedEventList(modernSrc,&events) == 0 && modernInCount == 1);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.1,true);
    CHECK(notified >= 1);
    CHECK(MIDIClientDispose(client2) == 0);
    CHECK(MIDIGetNumberOfSources() == 2 && MIDIGetNumberOfDestinations() == 0);
    CHECK(MIDIReceived(sourceB,&packets) == -10834);
    CHECK(MIDISend(output,dest1,&sendPackets) == -10834);
    CHECK(MIDISendEventList(output,modernDest,&events) == -10834);
    CHECK(MIDIObjectFindByUniqueID(idB,&object,&type) == -10842);
    CHECK(MIDIEndpointDispose(sourceA) == 0);
    CHECK(MIDIReceived(sourceA,&packets) == -10834);
    CHECK(MIDIObjectFindByUniqueID(idA,&object,&type) == -10842);
    CHECK(MIDIClientDispose(client1) == 0);
    CHECK(MIDIGetNumberOfSources() == 0 && MIDIGetNumberOfDestinations() == 0);
    CHECK(MIDIClientDispose(client1) == -10830);
    CHECK(MIDIOutputPortCreate(client1,CFSTR("disposed"),&object) == -10830);
    CHECK(MIDISend(output,dest1,&sendPackets) == -10831);
    printf("COREMIDI_PROBE checks=%d failures=%d\n",atomic_load(&assertions),atomic_load(&failures));
    return atomic_load(&failures) ? 101 : 100;
}
