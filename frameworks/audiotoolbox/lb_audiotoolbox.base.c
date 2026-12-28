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
EXPORT void *AudioComponentFindNext(void *after, const void *description) { (void)UNIMP; return NULL; }
EXPORT uint32_t AudioComponentCount(const void *description) { (void)UNIMP; return 0; }
EXPORT void *AudioComponentRegister(const void *desc, CFStringRef name, uint32_t version, void *factory) { (void)UNIMP; return NULL; }
EXPORT void *AudioWorkIntervalCreate(const char *name, uint32_t clock, void *attr) { (void)UNIMP; return NULL; }
EXPORT void AudioServicesPlayAlertSound(uint32_t sound) {}
EXPORT void AudioServicesPlaySystemSound(uint32_t sound) {}
EXPORT OSStatus AUEventListenerAddEventType() { return UNIMP; }
EXPORT OSStatus AUEventListenerCreate() { return UNIMP; }
EXPORT OSStatus AUEventListenerCreateWithDispatchQueue() { return UNIMP; }
EXPORT OSStatus AUEventListenerNotify() { return UNIMP; }
EXPORT OSStatus AUEventListenerRemoveEventType() { return UNIMP; }
EXPORT OSStatus AUListenerDispose() { return UNIMP; }
EXPORT OSStatus AUParameterListenerNotify() { return UNIMP; }
EXPORT OSStatus AUParameterSet() { return UNIMP; }
EXPORT OSStatus AudioComponentCopyComponentURL() { return UNIMP; }
EXPORT OSStatus AudioComponentCopyConfigurationInfo() { return UNIMP; }
EXPORT OSStatus AudioComponentCopyName() { return UNIMP; }
EXPORT OSStatus AudioComponentGetDescription() { return UNIMP; }
EXPORT OSStatus AudioComponentGetVersion() { return UNIMP; }
EXPORT OSStatus AudioComponentInstanceDispose() { return UNIMP; }
EXPORT OSStatus AudioComponentInstanceNew() { return UNIMP; }
EXPORT OSStatus AudioComponentInstantiate() { return UNIMP; }
#include "lb_converter.h"
EXPORT OSStatus AudioFileClose() { return UNIMP; }
EXPORT OSStatus AudioFileCountUserData() { return UNIMP; }
EXPORT OSStatus AudioFileCreateWithURL() { return UNIMP; }
EXPORT OSStatus AudioFileGetProperty() { return UNIMP; }
EXPORT OSStatus AudioFileGetPropertyInfo() { return UNIMP; }
EXPORT OSStatus AudioFileGetUserData() { return UNIMP; }
EXPORT OSStatus AudioFileGetUserDataSize() { return UNIMP; }
EXPORT OSStatus AudioFileOpen() { return UNIMP; }
EXPORT OSStatus AudioFileOpenURL() { return UNIMP; }
EXPORT OSStatus AudioFileOptimize() { return UNIMP; }
EXPORT OSStatus AudioFileReadPacketData() { return UNIMP; }
EXPORT OSStatus AudioFileRemoveUserData() { return UNIMP; }
EXPORT OSStatus AudioFileSetProperty() { return UNIMP; }
EXPORT OSStatus AudioFileSetUserData() { return UNIMP; }
EXPORT OSStatus AudioFileStreamClose() { return UNIMP; }
EXPORT OSStatus AudioFileStreamGetProperty() { return UNIMP; }
EXPORT OSStatus AudioFileStreamGetPropertyInfo() { return UNIMP; }
EXPORT OSStatus AudioFileStreamOpen() { return UNIMP; }
EXPORT OSStatus AudioFileStreamParseBytes() { return UNIMP; }
EXPORT OSStatus AudioFileWriteBytes() { return UNIMP; }
EXPORT OSStatus AudioFileWritePackets() { return UNIMP; }
EXPORT OSStatus AudioFormatGetProperty() { return UNIMP; }
EXPORT OSStatus AudioFormatGetPropertyInfo() { return UNIMP; }
EXPORT OSStatus AudioOutputUnitStart() { return UNIMP; }
EXPORT OSStatus AudioOutputUnitStop() { return UNIMP; }
EXPORT OSStatus AudioQueueAllocateBuffer() { return UNIMP; }
EXPORT OSStatus AudioQueueDispose() { return UNIMP; }
EXPORT OSStatus AudioQueueEnqueueBuffer() { return UNIMP; }
EXPORT OSStatus AudioQueueNewOutput() { return UNIMP; }
EXPORT OSStatus AudioQueueStart() { return UNIMP; }
EXPORT OSStatus AudioQueueStop() { return UNIMP; }
EXPORT OSStatus AudioUnitGetParameter() { return UNIMP; }
EXPORT OSStatus AudioUnitGetProperty() { return UNIMP; }
EXPORT OSStatus AudioUnitGetPropertyInfo() { return UNIMP; }
EXPORT OSStatus AudioUnitInitialize() { return UNIMP; }
EXPORT OSStatus AudioUnitRender() { return UNIMP; }
EXPORT OSStatus AudioUnitReset() { return UNIMP; }
EXPORT OSStatus AudioUnitSetParameter() { return UNIMP; }
EXPORT OSStatus AudioUnitSetProperty() { return UNIMP; }
EXPORT OSStatus AudioUnitUninitialize() { return UNIMP; }
EXPORT OSStatus DisposeMusicEventIterator() { return UNIMP; }
EXPORT OSStatus DisposeMusicSequence() { return UNIMP; }
EXPORT OSStatus ExtAudioFileCreateWithURL() { return UNIMP; }
EXPORT OSStatus ExtAudioFileDispose() { return UNIMP; }
EXPORT OSStatus ExtAudioFileGetProperty() { return UNIMP; }
EXPORT OSStatus ExtAudioFileOpenURL() { return UNIMP; }
EXPORT OSStatus ExtAudioFileRead() { return UNIMP; }
EXPORT OSStatus ExtAudioFileSeek() { return UNIMP; }
EXPORT OSStatus ExtAudioFileSetProperty() { return UNIMP; }
EXPORT OSStatus ExtAudioFileTell() { return UNIMP; }
EXPORT OSStatus ExtAudioFileWrapAudioFileID() { return UNIMP; }
EXPORT OSStatus ExtAudioFileWrite() { return UNIMP; }
EXPORT OSStatus ExtAudioFileWriteAsync() { return UNIMP; }
EXPORT OSStatus MusicDeviceMIDIEvent() { return UNIMP; }
EXPORT OSStatus MusicDeviceMIDIEventList() { return UNIMP; }
EXPORT OSStatus MusicDeviceSysEx() { return UNIMP; }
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
