/*
 LogicBridge: guest AudioToolbox.framework. Float32 PCM conversion lives in
 lb_converter.h. Unavailable services (including third-party Audio Units)
 still report missing components or kAudio_UnimplementedError.
*/
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#define EXPORT __attribute__((visibility("default")))
typedef int32_t OSStatus;
#if defined(LB_DIAG_AUDIO_SERVICES)
#include <stdio.h>
// Diagnostic builds only. Record use of unsupported services, keeping
// all return codes and discovery results identical to the release build.
static int lb_audio_unavailable(const char *service) {
    static unsigned calls;
    if (__atomic_fetch_add(&calls,1,__ATOMIC_RELAXED)<4096)
        fprintf(stderr,"LB_AUDIO_UNAVAILABLE %s\n",service);
    return -4;
}
#define UNIMP lb_audio_unavailable(__func__)
#else
#define UNIMP (-4)
#endif
EXPORT const CFStringRef kAudioComponentInstanceInvalidationNotification = CFSTR("com.apple.coreaudio.audiocomponentinstanceinvalidation");
EXPORT const CFStringRef kAudioComponentRegistrationsChangedNotification = CFSTR("AudioComponentRegistrationsChangedNotification");
EXPORT void *AudioWorkIntervalCreate(const char *name, uint32_t clock, void *attr) { (void)UNIMP; return NULL; }
EXPORT void AudioServicesPlayAlertSound(uint32_t sound) {}
EXPORT void AudioServicesPlaySystemSound(uint32_t sound) {}
#include "lb_converter.h"
EXPORT OSStatus AudioFileStreamClose() { return UNIMP; }
EXPORT OSStatus AudioFileStreamGetProperty() { return UNIMP; }
EXPORT OSStatus AudioFileStreamGetPropertyInfo() { return UNIMP; }
EXPORT OSStatus AudioFileStreamOpen() { return UNIMP; }
EXPORT OSStatus AudioFileStreamParseBytes() { return UNIMP; }
EXPORT OSStatus AudioOutputUnitStart() { return UNIMP; }
EXPORT OSStatus AudioOutputUnitStop() { return UNIMP; }
EXPORT OSStatus AudioQueueAllocateBuffer() { return UNIMP; }
EXPORT OSStatus AudioQueueDispose() { return UNIMP; }
EXPORT OSStatus AudioQueueEnqueueBuffer() { return UNIMP; }
EXPORT OSStatus AudioQueueNewOutput() { return UNIMP; }
EXPORT OSStatus AudioQueueStart() { return UNIMP; }
EXPORT OSStatus AudioQueueStop() { return UNIMP; }
EXPORT OSStatus DisposeMusicEventIterator() { return UNIMP; }
EXPORT OSStatus DisposeMusicSequence() { return UNIMP; }
EXPORT OSStatus MusicEventIteratorGetEventInfo() { return UNIMP; }
EXPORT OSStatus MusicEventIteratorHasCurrentEvent() { return UNIMP; }
EXPORT OSStatus MusicEventIteratorNextEvent() { return UNIMP; }
EXPORT OSStatus MusicEventIteratorSeek() { return UNIMP; }
EXPORT OSStatus MusicSequenceFileLoad() { return UNIMP; }
EXPORT OSStatus MusicSequenceFileLoadData() { return UNIMP; }
EXPORT OSStatus MusicSequenceGetIndTrack() { return UNIMP; }
EXPORT OSStatus MusicSequenceGetTrackCount() { return UNIMP; }
EXPORT OSStatus MusicSequenceSetSequenceType() { return UNIMP; }
EXPORT OSStatus MusicTrackGetProperty() { return UNIMP; }
EXPORT OSStatus NewMusicEventIterator() { return UNIMP; }
EXPORT OSStatus NewMusicSequence() { return UNIMP; }
