from pathlib import Path
here = Path(__file__).parent
old = (here / 'baseline.c').read_text(encoding='utf-8')
constants = old[old.index('EXPORT const CFStringRef'):old.index('// The objects of this process')]
head = '''/* LogicBridge CoreMIDI: process-local virtual MIDI endpoints. */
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
'''
(here / 'lb_coremidi.c').write_text(head + constants + (here / 'delivery.inc').read_text(encoding='utf-8'), encoding='utf-8')
