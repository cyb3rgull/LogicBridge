// LogicBridge R528 supplement for AVFoundation: public string constants Logic 13 imports that this AVFoundation build
// lacks (Apple values: the UTIs of the file types, the four-character media types, the preset names).
#include <CoreFoundation/CoreFoundation.h>
#define S(name, value) const CFStringRef name = CFSTR(value);
S(AVFileTypeAIFC, "public.aifc-audio") S(AVFileTypeAIFF, "public.aiff-audio") S(AVFileTypeAppleM4V, "com.apple.m4v-video")
S(AVFileTypeCoreAudioFormat, "com.apple.coreaudio-format") S(AVFileTypeMPEGLayer3, "public.mp3")
S(AVFileTypeWAVE, "com.microsoft.waveform-audio")
S(AVMediaTypeSubtitle, "sbtl") S(AVMediaTypeText, "text") S(AVMediaCharacteristicLegible, "public.legible")
S(AVAssetExportPreset1920x1080, "AVAssetExportPreset1920x1080")
S(AVAssetExportPresetAppleM4V1080pHD, "AVAssetExportPresetAppleM4V1080pHD")
S(AVAssetExportPresetAppleM4V480pSD, "AVAssetExportPresetAppleM4V480pSD")
S(AVAssetExportPresetAppleM4VAppleTV, "AVAssetExportPresetAppleM4VAppleTV")
S(AVAssetExportPresetAppleM4VCellular, "AVAssetExportPresetAppleM4VCellular")
S(AVAssetExportPresetAppleM4VWiFi, "AVAssetExportPresetAppleM4VWiFi")
S(AVAssetExportPresetAppleM4ViPod, "AVAssetExportPresetAppleM4ViPod")
S(AVEncoderBitRateKey, "AVEncoderBitRateKey")
