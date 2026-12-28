// LogicBridge R540: symbols that Logic's frameworks import from a framework of the prefix which does not define them. The host's loader takes
// them from here (perf.py, darling_windows_dyld.cpp). Before, such a constant was the address of code that reports a missing symbol: used as
// the string it should be, it ended the program. The list comes from LB_DEFERRED_ALL=1.
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#define TEXT(name, value) __attribute__((visibility("default"))) CFStringRef const name = CFSTR(value)
#define SELF(name) TEXT(name, #name)
// file types and media (AVFoundation)
TEXT(AVFileTypeAIFC, "public.aifc-audio"); TEXT(AVFileTypeAIFF, "public.aiff-audio"); TEXT(AVFileTypeAppleM4V, "com.apple.m4v-video");
TEXT(AVFileTypeCoreAudioFormat, "com.apple.coreaudio-format"); TEXT(AVFileTypeMPEGLayer3, "public.mp3"); TEXT(AVFileTypeWAVE, "com.microsoft.waveform-audio");
TEXT(AVMediaTypeSubtitle, "sbtl"); TEXT(AVMediaTypeText, "text"); SELF(AVMediaCharacteristicLegible);
SELF(AVAssetExportPreset1920x1080); SELF(AVAssetExportPresetAppleM4V1080pHD); SELF(AVAssetExportPresetAppleM4V480pSD); SELF(AVAssetExportPresetAppleM4VAppleTV);
SELF(AVAssetExportPresetAppleM4VCellular); SELF(AVAssetExportPresetAppleM4VWiFi); SELF(AVAssetExportPresetAppleM4ViPod);
SELF(AVAudioBitRateStrategy_Variable); SELF(AVSampleRateConverterAlgorithm_Mastering);
TEXT(kCMFormatDescriptionExtension_VerbatimISOSampleEntry, "VerbatimISOSampleEntry"); TEXT(kCMSampleBufferAttachmentKey_GradualDecoderRefresh, "GradualDecoderRefresh");
TEXT(kCMSampleBufferAttachmentKey_TrimDurationAtEnd, "TrimDurationAtEnd"); TEXT(kCIInputTransformKey, "inputTransform"); TEXT(WebDatabaseDirectoryDefaultsKey, "WebDatabaseDirectory");

// There is no process manager: no process has this number.
__attribute__((visibility("default"))) short GetProcessInformation(const void *number, void *info) { (void) number; (void) info; return -600; /* procNotFound */ }

// Where NSBox keeps its flags: Logic's boxes write their own kind into them (-[MAKitBox setKitBoxType:]). Four bytes that this NSBox leaves unused behind
// _isTransparent; without the name they wrote to an address of code.
#include <objc/runtime.h>
__attribute__((visibility("default"))) long LBBoxFlags __asm__("_OBJC_IVAR_$_NSBox._bFlags") = 860;
__attribute__((constructor)) static void LBPlaceBoxFlags(void) {
    Class box = objc_getClass("NSBox"); Ivar after = box ? class_getInstanceVariable(box, "_customData") : NULL, before = box ? class_getInstanceVariable(box, "_isTransparent") : NULL;
    if (after && before && ivar_getOffset(after) - ivar_getOffset(before) == 8) LBBoxFlags = ivar_getOffset(after) - 4;
}

// CMTime as Swift sees it (CoreMedia's overlay)
typedef struct { long long value; int timescale; unsigned flags; long long epoch; } LBTime;
#define SWIFT __attribute__((swiftcall, visibility("default")))
enum { kValid = 1, kPositive = 4, kNegative = 8, kIndefinite = 16 };
static double seconds(LBTime t) {
    if (!(t.flags & kValid) || (t.flags & kIndefinite)) return __builtin_nan("");
    if (t.flags & kPositive) return __builtin_inf();
    if (t.flags & kNegative) return -__builtin_inf();
    return t.timescale ? (double) t.value / t.timescale : __builtin_nan("");
}
SWIFT double LBTimeSeconds(LBTime t) __asm__("_$sSo6CMTimea9CoreMediaE7secondsSdvg");
double LBTimeSeconds(LBTime t) { return seconds(t); }
SWIFT _Bool LBTimeIsNumeric(LBTime t) __asm__("_$sSo6CMTimea9CoreMediaE9isNumericSbvg");
_Bool LBTimeIsNumeric(LBTime t) { return (t.flags & (kValid | kPositive | kNegative | kIndefinite)) == kValid; }

// Foundation's and UniformTypeIdentifiers' Swift additions to NSItemProvider. They are generic, so they are written in Swift (SwiftUI/DragDrop.swift);
// these pass every register on and look for them once.
__attribute__((used, visibility("hidden"))) void *LBItemTargets[2];
__attribute__((used, visibility("hidden"))) void LBFindItemTargets(void) {
    LBItemTargets[1] = dlsym(RTLD_DEFAULT, "LBSwiftLoadFileRepresentation");
    LBItemTargets[0] = dlsym(RTLD_DEFAULT, "LBSwiftLoadObject");
}
#define PASS_ON(slot) "movq _LBItemTargets+" slot "(%rip), %rax; testq %rax, %rax; jne 1f;" \
    "pushq %rdi; pushq %rsi; pushq %rdx; pushq %rcx; pushq %r8; pushq %r9; pushq %r13; callq _LBFindItemTargets;" \
    "popq %r13; popq %r9; popq %r8; popq %rcx; popq %rdx; popq %rsi; popq %rdi; movq _LBItemTargets+" slot "(%rip), %rax; 1: jmpq *%rax"
__attribute__((visibility("default"))) void LBItemLoadObject(void) __asm__("_$sSo14NSItemProviderC10FoundationE10loadObject7ofClass17completionHandlerSo10NSProgressCxm_yxSg_s5Error_pSgtcts21_ObjectiveCBridgeableRzSo0aB7Reading01_L5CTypeRpzlF");
__attribute__((naked)) void LBItemLoadObject(void) { __asm__ volatile(PASS_ON("0")); }
__attribute__((visibility("default"))) void LBItemLoadFile(void) __asm__("_$sSo14NSItemProviderC22UniformTypeIdentifiersE22loadFileRepresentation3for11openInPlace17completionHandlerSo10NSProgressCAC6UTTypeV_Sby10Foundation3URLVSg_Sbs5Error_pSgtYbctF");
__attribute__((naked)) void LBItemLoadFile(void) { __asm__ volatile(PASS_ON("8")); }
