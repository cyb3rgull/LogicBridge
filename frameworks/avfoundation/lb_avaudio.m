// LogicBridge: AVFoundation for files with sound, on AudioToolbox (r535/au) and Core Media: assets and compositions, AVAssetReader, AVAssetWriter.
//
// Logic brings compressed files into a project, and writes compressed bounces, through these classes. The AVFoundation at hand has them for a media engine
// that this system does not have, or as empty classes. Whatever holds a sound track that AudioToolbox can open becomes an asset here; everything else (pictures)
// goes the way it went. A subclass answers for its class: +alloc/-init of the public class hand it out.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
typedef struct { int64_t value; int32_t timescale; uint32_t flags; int64_t epoch; } CMTime; typedef struct { CMTime start, duration; } CMTimeRange;
typedef struct { CMTime duration, presentation, decode; } CMSampleTimingInfo; typedef struct { double a, b, c, d, tx, ty; } Affine; typedef struct { double width, height; } Size2;
typedef struct { double rate; uint32_t format, flags, bpp, fpp, bpf, channels, bits, reserved; } Stream; typedef struct { int64_t start; uint32_t frames, size; } PacketDesc;
typedef struct { uint32_t channels, bytes; void *data; } Buffer; typedef struct { uint32_t count; Buffer b[1]; } List1; typedef struct { uint32_t count; Buffer b[64]; } List64;
typedef struct OpaqueCM *CMBlockBufferRef, *CMSampleBufferRef; typedef const struct OpaqueFD *CMFormatDescriptionRef; typedef struct AF AF; typedef struct XF XF; typedef struct AC AC;
extern const CMTime kCMTimeZero, kCMTimeInvalid, kCMTimePositiveInfinity; extern const CMTimeRange kCMTimeRangeInvalid;
extern CMTime CMTimeMake(int64_t, int32_t), CMTimeAdd(CMTime, CMTime), CMTimeSubtract(CMTime, CMTime), CMTimeConvertScale(CMTime, int32_t, uint32_t); extern int32_t CMTimeCompare(CMTime, CMTime); extern double CMTimeGetSeconds(CMTime);
extern OSStatus CMBlockBufferCreateWithMemoryBlock(CFAllocatorRef, void *, size_t, CFAllocatorRef, const void *, size_t, size_t, uint32_t, CMBlockBufferRef *), CMBlockBufferCopyDataBytes(CMBlockBufferRef, size_t, size_t, void *), CMBlockBufferGetDataPointer(CMBlockBufferRef, size_t, size_t *, size_t *, char **); extern size_t CMBlockBufferGetDataLength(CMBlockBufferRef);
extern OSStatus CMAudioFormatDescriptionCreate(CFAllocatorRef, const Stream *, size_t, const void *, size_t, const void *, CFDictionaryRef, CMFormatDescriptionRef *); extern const Stream *CMAudioFormatDescriptionGetStreamBasicDescription(CMFormatDescriptionRef);
extern OSStatus CMSampleBufferCreate(CFAllocatorRef, CMBlockBufferRef, Boolean, void *, void *, CMFormatDescriptionRef, CFIndex, CFIndex, const CMSampleTimingInfo *, CFIndex, const size_t *, CMSampleBufferRef *);
extern const void *CMAudioFormatDescriptionGetMagicCookie(CMFormatDescriptionRef, size_t *); extern CMBlockBufferRef CMSampleBufferGetDataBuffer(CMSampleBufferRef); extern CMFormatDescriptionRef CMSampleBufferGetFormatDescription(CMSampleBufferRef); extern CFIndex CMSampleBufferGetNumSamples(CMSampleBufferRef); extern CMTime CMSampleBufferGetPresentationTimeStamp(CMSampleBufferRef);
extern OSStatus CMSampleBufferGetSampleSizeArray(CMSampleBufferRef, CFIndex, size_t *, CFIndex *);
extern OSStatus AudioFileOpenURL(CFURLRef, int8_t, uint32_t, AF **), AudioFileClose(AF *), AudioFileGetProperty(AF *, uint32_t, uint32_t *, void *), AudioFileGetPropertyInfo(AF *, uint32_t, uint32_t *, uint32_t *), AudioFileSetProperty(AF *, uint32_t, uint32_t, const void *), AudioFileCreateWithURL(CFURLRef, uint32_t, const Stream *, uint32_t, AF **);
extern OSStatus AudioFileReadPacketData(AF *, Boolean, uint32_t *, PacketDesc *, int64_t, uint32_t *, void *), AudioFileWritePackets(AF *, Boolean, uint32_t, const PacketDesc *, int64_t, uint32_t *, const void *);
extern OSStatus ExtAudioFileOpenURL(CFURLRef, XF **), ExtAudioFileDispose(XF *), ExtAudioFileRead(XF *, uint32_t *, void *), ExtAudioFileSeek(XF *, int64_t), ExtAudioFileWrite(XF *, uint32_t, const void *), ExtAudioFileCreateWithURL(CFURLRef, uint32_t, const Stream *, const void *, uint32_t, XF **), ExtAudioFileSetProperty(XF *, uint32_t, uint32_t, const void *), ExtAudioFileGetProperty(XF *, uint32_t, uint32_t *, void *), AudioConverterSetProperty(AC *, uint32_t, uint32_t, const void *);
extern NSString *const AVFormatIDKey, *const AVSampleRateKey, *const AVNumberOfChannelsKey, *const AVLinearPCMBitDepthKey, *const AVLinearPCMIsFloatKey, *const AVLinearPCMIsBigEndianKey, *const AVLinearPCMIsNonInterleaved, *const AVEncoderBitRateKey, *const AVChannelLayoutKey;

// The classes of AVFoundation as far as they are needed (their own variables are not touched).
@interface AVAsset : NSObject @end
@interface AVURLAsset : AVAsset - (id) initWithURL: (NSURL *) url options: (NSDictionary *) o; @end
@interface AVAssetTrack : NSObject @end
@interface AVMutableComposition : NSObject @end
@interface AVMutableCompositionTrack : NSObject @end
@interface AVAssetReader : NSObject - (id) initWithAsset: (id) a error: (NSError **) e; @end
@interface AVAssetReaderOutput : NSObject @end
@interface AVAssetReaderTrackOutput : AVAssetReaderOutput - (id) initWithTrack: (id) t outputSettings: (NSDictionary *) s; @end
@interface AVAssetReaderAudioMixOutput : NSObject @end
@interface AVAssetWriter : NSObject - (id) initWithURL: (NSURL *) u fileType: (NSString *) t error: (NSError **) e; @end
@interface AVAssetWriterInput : NSObject - (NSDictionary *) outputSettings; - (NSString *) mediaType; @end
@interface AVAssetWriterInputGroup : NSObject @end

static int traces(void) { static int t = -1; if (t < 0) t = getenv("LB_TRACE_AV") != NULL; return t; }
#define TRACE(...) do { if (traces()) { fprintf(stderr, "LB_AV "); fprintf(stderr, __VA_ARGS__); fprintf(stderr, "\n"); } } while (0)
static NSError *failure(OSStatus e, NSString *what) { return [NSError errorWithDomain: @"AVFoundationErrorDomain" code: -11800 userInfo: @{NSLocalizedDescriptionKey: what, NSUnderlyingErrorKey: [NSError errorWithDomain: NSOSStatusErrorDomain code: e userInfo: nil]}]; }
static CMTime frames(int64_t n, double rate) { return CMTimeMake(n, (int32_t) (rate + 0.5)); }
static int64_t inFrames(CMTime t, double rate) { return !(t.flags & 1) || t.timescale <= 0 ? 0 : t.flags & 4 ? INT64_MAX / 4 : (int64_t) floor((double) t.value * rate / t.timescale + 0.5); }
static Stream pcmStream(double rate, uint32_t channels, uint32_t bits, uint32_t flags) { uint32_t b = bits / 8 * (flags & 32 ? 1 : channels); return (Stream) {rate, 'lpcm', flags | (flags & 1 || bits == 8 ? 0 : 4) | 8, b, 1, b, channels, bits, 0}; }

// ---- a piece of sound in time: from a file, or silence
@interface LBPiece : NSObject { @public NSURL *url; double rate; int64_t from, at, length; } @end // from: in the file; at, length: in the track; all in frames of the file's rate
@implementation LBPiece
- (void) dealloc { [url release]; [super dealloc]; }
@end

// An object of ours goes as an NSObject does, and one that was only allocated without its -dealloc: the classes underneath free what only their own -init makes.
extern id object_dispose(id); static void deallocate(id o) { ((void (*)(id, SEL)) class_getMethodImplementation([NSObject class], @selector(dealloc)))(o, @selector(dealloc)); }
// What a track is. AVAssetTrack and AVMutableCompositionTrack have variables of their own, so theirs lie at different places: both point here.
@interface LBTrackState : NSObject { @public id asset; int32_t number; Stream stream; NSMutableArray *pieces; CMFormatDescriptionRef format; CMTimeRange range; NSString *language; int64_t bytes; } @end
@implementation LBTrackState
- (void) dealloc { [pieces release]; [language release]; if (format) CFRelease(format); [super dealloc]; }
@end
@interface NSObject (LBTrackState) - (LBTrackState *) lbTrackState; @end
static LBTrackState *stateOf(id track) { return [track lbTrackState]; }
@interface LBTrack : AVAssetTrack { @public LBTrackState *s; } @end
#define TRACK_METHODS \
- (LBTrackState *) lbTrackState { return s; } \
- (id) asset { return s->asset; } \
- (int32_t) trackID { return s->number; } \
- (NSString *) mediaType { return @"soun"; } \
- (NSArray *) formatDescriptions { return s->format ? [NSArray arrayWithObject: (id) s->format] : [NSArray array]; } \
- (CMTimeRange) timeRange { return s->range; } \
- (int32_t) naturalTimeScale { return (int32_t) (s->stream.rate + 0.5); } \
- (BOOL) isEnabled { return YES; } - (BOOL) isPlayable { return YES; } - (BOOL) isDecodable { return YES; } - (BOOL) isSelfContained { return YES; } \
- (BOOL) hasMediaCharacteristic: (NSString *) c { return [c isEqual: @"AVMediaCharacteristicAudible"] || [c isEqual: @"public.audible"]; } \
- (Size2) naturalSize { return (Size2) {0, 0}; } - (Affine) preferredTransform { return (Affine) {1, 0, 0, 1, 0, 0}; } - (float) preferredVolume { return 1; } - (float) nominalFrameRate { return 0; } - (CMTime) minFrameDuration { return kCMTimeInvalid; } \
- (float) estimatedDataRate { double t = CMTimeGetSeconds(s->range.duration); return t > 0 ? (float) ((double) s->bytes * 8 / t) : 0; } - (int64_t) totalSampleDataLength { return s->bytes; } \
- (NSString *) languageCode { return s->language; } - (NSString *) extendedLanguageTag { return nil; } - (NSArray *) metadata { return [NSArray array]; } - (NSArray *) commonMetadata { return [NSArray array]; } - (NSArray *) availableMetadataFormats { return [NSArray array]; } - (NSArray *) metadataForFormat: (id) f { return [NSArray array]; } \
- (NSArray *) segments { return [NSArray array]; } - (NSArray *) availableTrackAssociationTypes { return [NSArray array]; } - (NSArray *) associatedTracksOfType: (id) t { return [NSArray array]; } - (int32_t) alternateGroupID { return 0; } \
- (long) statusOfValueForKey: (NSString *) k error: (NSError **) e { if (e) *e = nil; return 2; } \
- (void) loadValuesAsynchronouslyForKeys: (NSArray *) k completionHandler: (void (^)(void)) done { if (done) dispatch_async(dispatch_get_global_queue(0, 0), done); }
@implementation LBTrack
TRACK_METHODS
- (void) dealloc { [s release]; deallocate(self); }
@end

// What a file says about its sound.
static LBTrack *trackOf(NSURL *url, id asset) {
    AF *a; OSStatus e = url && [url isFileURL] ? AudioFileOpenURL((CFURLRef) url, 1, 0, &a) : -43; if (e) return nil;
    LBTrack *track = class_createInstance([LBTrack class], 0); LBTrackState *t = track->s = [LBTrackState new]; t->asset = asset; t->number = 1; uint32_t n = sizeof(Stream); AudioFileGetProperty(a, 'dfmt', &n, &t->stream); int64_t packets = 0, length; n = 8; AudioFileGetProperty(a, 'pcnt', &n, &packets); n = 8; AudioFileGetProperty(a, 'bcnt', &n, &t->bytes);
    struct { int64_t valid; int32_t priming, rest; } p; n = 16; length = !AudioFileGetProperty(a, 'pnfo', &n, &p) ? p.valid : packets * (t->stream.fpp ? t->stream.fpp : 1); uint32_t c = 0, l = 0, w; void *cookie = NULL, *layout = NULL;
    if (!AudioFileGetPropertyInfo(a, 'mgic', &c, &w) && c) { cookie = malloc(c); if (AudioFileGetProperty(a, 'mgic', &c, cookie)) c = 0; } if (!AudioFileGetPropertyInfo(a, 'cmap', &l, &w) && l) { layout = calloc(1, l); if (AudioFileGetProperty(a, 'cmap', &l, layout) || *(uint32_t *) layout >> 16 == 0xffff) l = 0; }
    CMAudioFormatDescriptionCreate(NULL, &t->stream, l, l ? layout : NULL, c, c ? cookie : NULL, NULL, &t->format); free(cookie); free(layout); AudioFileClose(a);
    LBPiece *s = [LBPiece new]; s->url = [url retain]; s->rate = t->stream.rate; s->length = length; t->pieces = [[NSMutableArray alloc] initWithObjects: s, nil]; [s release]; t->range = (CMTimeRange) {frames(0, t->stream.rate), frames(length, t->stream.rate)};
    TRACE("asset %s: %.0f Hz %u ch, %lld frames, format %p", [[url path] fileSystemRepresentation], t->stream.rate, t->stream.channels, (long long) length, t->format); return track; // (retained)
}

#define ASSET_METHODS \
- (NSArray *) tracksWithMediaType: (NSString *) type { return [type isEqual: @"soun"] ? [self tracks] : [NSArray array]; } \
- (NSArray *) tracksWithMediaCharacteristic: (NSString *) c { return [c isEqual: @"AVMediaCharacteristicAudible"] || [c isEqual: @"public.audible"] ? [self tracks] : [NSArray array]; } \
- (id) trackWithTrackID: (int32_t) number { for (LBTrack *t in [self tracks]) if ([t trackID] == number) return t; return nil; } \
- (CMTime) duration { CMTime d = kCMTimeZero; for (LBTrack *t in [self tracks]) { CMTimeRange r = [t timeRange]; CMTime e = CMTimeAdd(r.start, r.duration); if (CMTimeCompare(e, d) > 0) d = e; } return d; } \
- (BOOL) isPlayable { return YES; } - (BOOL) isReadable { return YES; } - (BOOL) isExportable { return YES; } - (BOOL) isComposable { return YES; } - (BOOL) hasProtectedContent { return NO; } - (BOOL) providesPreciseDurationAndTiming { return YES; } \
- (float) preferredRate { return 1; } - (float) preferredVolume { return 1; } - (Affine) preferredTransform { return (Affine) {1, 0, 0, 1, 0, 0}; } - (Size2) naturalSize { return (Size2) {0, 0}; } \
- (NSArray *) metadata { return [NSArray array]; } - (NSArray *) commonMetadata { return [NSArray array]; } - (NSArray *) availableMetadataFormats { return [NSArray array]; } - (NSArray *) metadataForFormat: (id) f { return [NSArray array]; } - (NSArray *) trackGroups { return [NSArray array]; } - (NSArray *) availableChapterLocales { return [NSArray array]; } \
- (long) statusOfValueForKey: (NSString *) k error: (NSError **) e { if (e) *e = nil; return 2; } - (void) cancelLoading { } \
- (void) loadValuesAsynchronouslyForKeys: (NSArray *) k completionHandler: (void (^)(void)) done { if (done) dispatch_async(dispatch_get_global_queue(0, 0), done); } \
- (void) loadTracksWithMediaType: (NSString *) type completionHandler: (void (^)(NSArray *, NSError *)) done { NSArray *t = [[self tracksWithMediaType: type] retain]; done = [done copy]; dispatch_async(dispatch_get_global_queue(0, 0), ^{ done(t, nil); [t release]; [done release]; }); }
@interface LBAsset : AVURLAsset { @public NSURL *file; NSArray *list; } - (NSArray *) tracks; @end
@implementation LBAsset
ASSET_METHODS
- (NSArray *) tracks { return list; }
- (NSURL *) URL { return file; }
- (id) copyWithZone: (NSZone *) z { return [self retain]; }
- (NSString *) description { return [NSString stringWithFormat: @"<AVURLAsset: %p, URL = %@>", self, file]; }
- (void) dealloc { for (id t in list) stateOf(t)->asset = nil; [list release]; [file release]; deallocate(self); }
@end

// ---- compositions
@interface LBCompositionTrack : AVMutableCompositionTrack { @public LBTrackState *s; } @end
@implementation LBCompositionTrack
TRACK_METHODS
- (void) dealloc { [s release]; deallocate(self); }
- (void) setLanguageCode: (NSString *) c { [s->language autorelease]; s->language = [c copy]; }
- (void) setExtendedLanguageTag: (NSString *) c { } - (void) setNaturalTimeScale: (int32_t) s { } - (void) setPreferredTransform: (Affine) t { } - (void) setPreferredVolume: (float) v { } - (void) setEnabled: (BOOL) on { }
- (void) grow: (CMTime) end { if (CMTimeCompare(end, s->range.duration) > 0) s->range.duration = end; }
- (void) shift: (CMTime) at by: (CMTime) d { for (LBPiece *p in s->pieces) if (p->at >= inFrames(at, p->rate)) p->at += inFrames(d, p->rate); if (CMTimeCompare(at, s->range.duration) < 0) s->range.duration = CMTimeAdd(s->range.duration, d); }
- (void) insertEmptyTimeRange: (CMTimeRange) r { [self shift: r.start by: r.duration]; [self grow: CMTimeAdd(r.start, r.duration)]; }
- (BOOL) insertTimeRange: (CMTimeRange) r ofTrack: (LBTrack *) t atTime: (CMTime) at error: (NSError **) error {
    if (![t isKindOfClass: [LBTrack class]] && ![t isKindOfClass: [LBCompositionTrack class]]) { if (error) *error = failure(-50, @"The track cannot be inserted."); return NO; }
    LBTrackState *o = stateOf(t); if (!(at.flags & 1)) at = s->range.duration; if (!(r.start.flags & 1)) r = o->range; if (!s->format) { s->stream = o->stream; s->format = o->format ? (CMFormatDescriptionRef) CFRetain(o->format) : NULL; }
    [self shift: at by: r.duration];
    for (LBPiece *p in ([[o->pieces copy] autorelease])) {
        int64_t a = inFrames(r.start, p->rate), b = r.duration.flags & 4 ? INT64_MAX / 4 : a + inFrames(r.duration, p->rate), x = p->at > a ? p->at : a, y = p->at + p->length < b ? p->at + p->length : b; if (y <= x) continue;
        LBPiece *q = [LBPiece new]; q->url = [p->url retain]; q->rate = p->rate; q->from = p->from + x - p->at; q->length = y - x; q->at = inFrames(at, p->rate) + x - a; [s->pieces addObject: q]; [q release];
    }
    s->bytes += o->bytes; [self grow: CMTimeAdd(at, r.duration)]; if (error) *error = nil; return YES;
}
@end
@interface LBComposition : AVMutableComposition { @public NSMutableArray *list; } - (NSArray *) tracks; @end
@implementation LBComposition
ASSET_METHODS
- (NSArray *) tracks { return [[list copy] autorelease]; }
- (id) addMutableTrackWithMediaType: (NSString *) type preferredTrackID: (int32_t) number {
    if (![type isEqual: @"soun"]) return nil; LBCompositionTrack *t = class_createInstance([LBCompositionTrack class], 0); if (!number) { number = 1; while ([self trackWithTrackID: number]) number++; }
    LBTrackState *k = t->s = [LBTrackState new]; k->asset = self; k->number = number; k->pieces = [NSMutableArray new]; k->stream = pcmStream(44100, 2, 32, 1); k->range = (CMTimeRange) {kCMTimeZero, kCMTimeZero}; [list addObject: t]; [t release]; return t;
}
- (id) mutableTrackCompatibleWithTrack: (id) t { return [list lastObject]; } - (void) removeTrack: (id) t { [list removeObject: t]; } - (void) setNaturalSize: (Size2) s { }
- (id) copyWithZone: (NSZone *) z { return [self retain]; } - (id) mutableCopyWithZone: (NSZone *) z { return [self retain]; } // (whoever copies one here does not change it any more)
- (void) dealloc { for (id t in list) stateOf(t)->asset = nil; [list release]; deallocate(self); }
@end
static id makeComposition(id self, SEL cmd) { LBComposition *c = class_createInstance([LBComposition class], 0); c->list = [NSMutableArray new]; return [c autorelease]; }
static id initComposition(id self, SEL cmd) { if ([self isKindOfClass: [LBComposition class]]) return self; object_dispose(self); return [makeComposition(nil, cmd) retain]; }

// ---- reading
static Stream settingsStream(NSDictionary *s, Stream like) { // linear PCM as the settings say
    double rate = [[s objectForKey: AVSampleRateKey] doubleValue]; uint32_t ch = [[s objectForKey: AVNumberOfChannelsKey] unsignedIntValue], bits = [[s objectForKey: AVLinearPCMBitDepthKey] unsignedIntValue], flags = 0; NSData *l = [s objectForKey: AVChannelLayoutKey];
    if (!ch && [l length] >= 12) { const uint32_t *w = [l bytes]; ch = w[0] == 0 ? w[2] : w[0] == 1u << 16 ? (uint32_t) __builtin_popcount(w[1]) : w[0] & 0xffff; }
    if ([[s objectForKey: AVLinearPCMIsFloatKey] boolValue]) flags |= 1; if ([[s objectForKey: AVLinearPCMIsBigEndianKey] boolValue]) flags |= 2; if ([[s objectForKey: AVLinearPCMIsNonInterleaved] boolValue]) flags |= 32; if (!bits) bits = flags & 1 ? 32 : 16;
    return pcmStream(rate > 0 ? rate : like.rate, ch ? ch : like.channels, bits, flags);
}
@interface LBSound : NSObject { @public NSArray *pieces; double rate; uint32_t channels; XF *open; LBPiece *current; int64_t next; } @end // a track as float32 at one rate
@implementation LBSound
- (void) dealloc { if (open) ExtAudioFileDispose(open); [pieces release]; [super dealloc]; }
- (OSStatus) add: (float *) mix from: (int64_t) at count: (uint32_t) n buffer: (float *) own { // (a track that ends early is silent there; an error is told)
    OSStatus bad = 0;
    for (LBPiece *p in pieces) {
        double k = rate / p->rate; int64_t a = (int64_t) floor((double) p->at * k + 0.5), b = (int64_t) floor((double) (p->at + p->length) * k + 0.5), x = at > a ? at : a, y = at + n < b ? at + n : b; if (y <= x) continue;
        if (current != p) { if (open) ExtAudioFileDispose(open); open = NULL; current = p; next = -1; Stream f = pcmStream(rate, channels, 32, 1); OSStatus e = ExtAudioFileOpenURL((CFURLRef) p->url, &open); if (e) open = NULL; else if ((e = ExtAudioFileSetProperty(open, 'cfmt', sizeof f, &f))) { ExtAudioFileDispose(open); open = NULL; } if (e && !bad) bad = e; }
        if (!open) { if (!bad) bad = -43; continue; } if (next != x) { ExtAudioFileSeek(open, p->from + (int64_t) floor((double) (x - a) / k + 0.5)); next = x; }
        uint32_t want = (uint32_t) (y - x), done = 0; while (done < want) { uint32_t m = want - done; List1 l = {1, {{channels, m * channels * 4, own + (size_t) done * channels}}}; OSStatus e = ExtAudioFileRead(open, &m, &l); if (e && !bad) bad = e; if (e || !m) break; done += m; }
        float *to = mix + (size_t) (x - at) * channels; for (size_t i = 0; i < (size_t) done * channels; i++) to[i] += own[i]; next = x + want;
    }
    return bad;
}
@end
static CMSampleBufferRef sampleBuffer(const void *data, size_t bytes, CMFormatDescriptionRef f, uint32_t count, CMSampleTimingInfo t, const size_t *sizes, uint32_t nsizes) CF_RETURNS_RETAINED {
    CMBlockBufferRef b = NULL; CMSampleBufferRef s = NULL; char *p = NULL; if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, bytes, NULL, NULL, 0, bytes, 1, &b) || !b) return NULL;
    if (!CMBlockBufferGetDataPointer(b, 0, NULL, NULL, &p) && p) { memcpy(p, data, bytes); if (CMSampleBufferCreate(NULL, b, 1, NULL, NULL, f, count, 1, &t, nsizes, sizes, &s)) s = NULL; } CFRelease(b); return s;
}
enum { kChunk = 8192 };
@class LBReader;
// What an output is; the two classes point here (as with the tracks).
@interface LBOutputState : NSObject { @public NSArray *tracks; NSDictionary *settings; LBReader *reader; Stream stream; CMFormatDescriptionRef format; NSMutableArray *sounds; int64_t at, end; BOOL done, packets; AF *file; int64_t packet; } @end
@implementation LBOutputState
- (void) dealloc { [tracks release]; [settings release]; [sounds release]; if (format) CFRelease(format); if (file) AudioFileClose(file); [super dealloc]; }
@end
@interface NSObject (LBOutputState) - (LBOutputState *) lbOutputState; @end
static LBOutputState *outputOf(id output) { return [output lbOutputState]; }
static CMSampleBufferRef nextBuffer(LBOutputState *o) CF_RETURNS_RETAINED;
#define OUTPUT_METHODS \
- (LBOutputState *) lbOutputState { return s; } \
- (NSString *) mediaType { return @"soun"; } - (BOOL) alwaysCopiesSampleData { return YES; } - (void) setAlwaysCopiesSampleData: (BOOL) y { } - (BOOL) supportsRandomAccess { return NO; } - (void) setSupportsRandomAccess: (BOOL) y { } - (void) markConfigurationAsFinal { } \
- (NSDictionary *) outputSettings { return s->settings; } - (NSDictionary *) audioSettings { return s->settings; } - (NSArray *) audioTracks { return s->tracks; } - (id) track { return [s->tracks objectAtIndex: 0]; } - (id) audioMix { return nil; } - (void) setAudioMix: (id) m { } - (void) setAudioTimePitchAlgorithm: (id) a { } \
- (CMSampleBufferRef) copyNextSampleBuffer { return nextBuffer(s); } \
- (void) dealloc { [s release]; deallocate(self); }
@interface LBTrackOutput : AVAssetReaderTrackOutput { @public LBOutputState *s; } @end
@interface LBMixOutput : AVAssetReaderAudioMixOutput { @public LBOutputState *s; } @end
@interface LBReader : AVAssetReader { @public id asset; NSMutableArray *outputs; CMTimeRange range; long status; NSError *error; } @end
extern void CMSetAttachment(CFTypeRef, CFStringRef, CFTypeRef, uint32_t); extern CFTypeRef CMGetAttachment(CFTypeRef, CFStringRef, uint32_t *); extern CFDictionaryRef CMTimeCopyAsDictionary(CMTime, CFAllocatorRef); extern CMTime CMTimeMakeFromDictionary(CFDictionaryRef);
static void trim(CMSampleBufferRef s, NSString *key, CMTime t) { CFDictionaryRef d = CMTimeCopyAsDictionary(t, NULL); if (d) { CMSetAttachment(s, (CFStringRef) key, d, 1); CFRelease(d); } }
static int32_t trimmed(CMSampleBufferRef s, NSString *key, double rate) { CFTypeRef d = CMGetAttachment(s, (CFStringRef) key, NULL); if (!d || CFGetTypeID(d) != CFDictionaryGetTypeID()) return 0; double t = CMTimeGetSeconds(CMTimeMakeFromDictionary(d)) * rate; return t > 0 && t < 1e6 ? (int32_t) (t + 0.5) : 0; }
static CMSampleBufferRef broken(LBReader *r, OSStatus e) { if (r->status == 1) { r->status = 3; r->error = [failure(e, @"The sound could not be read.") retain]; } TRACE("reading failed: %d", e); return NULL; }
static CMSampleBufferRef nextBuffer(LBOutputState *o) {
    @synchronized (o) {
        LBReader *r = o->reader; if (!r || r->status != 1 || o->done) return NULL;
        if (o->packets) { // as they are in the file
            LBTrackState *t = stateOf([o->tracks objectAtIndex: 0]); uint32_t n = 64, size = 0, k = 4; AudioFileGetProperty(o->file, 'pkub', &k, &size); uint32_t bytes = size * n; void *b = malloc(bytes ? bytes : 1); PacketDesc d[64]; size_t sizes[64]; OSStatus e = AudioFileReadPacketData(o->file, 0, &bytes, d, o->packet, &n, b); CMSampleBufferRef s = NULL;
            if (!e && n) { for (uint32_t i = 0; i < n; i++) sizes[i] = d[i].size; CMSampleTimingInfo m = {frames(t->stream.fpp, t->stream.rate), frames(o->packet * t->stream.fpp, t->stream.rate), kCMTimeInvalid}; s = sampleBuffer(b, bytes, t->format, n, m, sizes, n);
                if (s) { // where the sound begins and ends in the first and the last packet
                    struct { int64_t valid; int32_t priming, remainder; } p = {0}; uint32_t z = sizeof p; if (!AudioFileGetProperty(o->file, 'pnfo', &z, &p)) { uint64_t all = 0; z = 8; AudioFileGetProperty(o->file, 'pcnt', &z, &all); if (!o->packet && p.priming > 0) trim(s, @"TrimDurationAtStart", frames(p.priming, t->stream.rate)); if ((uint64_t) o->packet + n >= all && p.remainder > 0) trim(s, @"TrimDurationAtEnd", frames(p.remainder, t->stream.rate)); }
                }
                o->packet += n; } free(b); if (s) return s; if (e && e != -39) return broken(r, e); if (n) return broken(r, -108); o->done = YES;
        } else if (o->at < o->end) {
            uint32_t n = o->end - o->at < kChunk ? (uint32_t) (o->end - o->at) : kChunk, ch = o->stream.channels; float *mix = calloc((size_t) n * ch, 4), *own = malloc((size_t) n * ch * 4); OSStatus e = mix && own ? 0 : -108; for (LBSound *s in o->sounds) if (!e) e = [s add: mix from: o->at count: n buffer: own]; if (e) { free(mix); free(own); return broken(r, e); }
            size_t bytes = (size_t) n * o->stream.bpf * (o->stream.flags & 32 ? ch : 1); uint8_t *out = malloc(bytes); uint32_t w = o->stream.bits / 8, big = o->stream.flags & 2; double k = ldexp(1, (int) o->stream.bits - 1);
            for (size_t i = 0; i < n; i++) for (uint32_t c = 0; c < ch; c++) {
                float v = mix[i * ch + c]; uint8_t q[8], *p = out + (o->stream.flags & 32 ? ((size_t) c * n + i) * w : (i * ch + c) * w);
                if (o->stream.flags & 1) { if (w == 8) { double x = v; memcpy(q, &x, 8); } else memcpy(q, &v, 4); } else { double x = floor(v * k + 0.5); int32_t y = x >= k ? (int32_t) (k - 1) : x < -k ? (int32_t) -k : x == x ? (int32_t) x : 0; if (w == 1 && !(o->stream.flags & 4)) y += 128; memcpy(q, &y, 4); }
                for (uint32_t j = 0; j < w; j++) p[big ? w - 1 - j : j] = q[j];
            }
            CMSampleTimingInfo m = {frames(1, o->stream.rate), frames(o->at, o->stream.rate), kCMTimeInvalid}; size_t one = (size_t) o->stream.bpf * (o->stream.flags & 32 ? ch : 1); CMSampleBufferRef s = sampleBuffer(out, bytes, o->format, n, m, &one, 1); free(mix); free(own); free(out); o->at += n; return s ? s : broken(r, -108);
        } else o->done = YES;
        BOOL all = YES; for (id x in r->outputs) if (!outputOf(x)->done) all = NO; if (all && r->status == 1) r->status = 2; return NULL;
    }
}
@implementation LBTrackOutput
OUTPUT_METHODS
@end
@implementation LBMixOutput
OUTPUT_METHODS
@end
static BOOL ours(id t) { return [t isKindOfClass: [LBTrack class]] || [t isKindOfClass: [LBCompositionTrack class]]; }
static id newOutput(Class c, NSArray *tracks, NSDictionary *settings) {
    id output = class_createInstance(c, 0); LBOutputState *o = [LBOutputState new]; if (c == [LBMixOutput class]) ((LBMixOutput *) output)->s = o; else ((LBTrackOutput *) output)->s = o; LBTrackState *t = stateOf([tracks objectAtIndex: 0]); o->tracks = [tracks copy]; o->settings = [settings copy]; o->stream = settingsStream(settings, t->stream); o->packets = settings == nil && c == [LBTrackOutput class] && [[tracks objectAtIndex: 0] isKindOfClass: [LBTrack class]];
    if (!o->packets) CMAudioFormatDescriptionCreate(NULL, &o->stream, 0, NULL, 0, NULL, NULL, &o->format); TRACE("output of %lu tracks: %s %.0f Hz %u ch %u bit %x", (unsigned long) [tracks count], o->packets ? "packets" : "pcm", o->stream.rate, o->stream.channels, o->stream.bits, o->stream.flags); return output;
}
@implementation LBReader
- (id) asset { return asset; } - (NSArray *) outputs { return [[outputs copy] autorelease]; } - (long) status { return status; } - (NSError *) error { return error; } - (CMTimeRange) timeRange { return range; } - (void) setTimeRange: (CMTimeRange) r { if (!status) range = r; }
- (BOOL) canAddOutput: (id) o { return !status && ([o isKindOfClass: [LBTrackOutput class]] || [o isKindOfClass: [LBMixOutput class]]); }
- (void) addOutput: (id) o { if ([self canAddOutput: o]) { outputOf(o)->reader = self; [outputs addObject: o]; } }
- (BOOL) startReading {
    if (status || ![outputs count]) return NO;
    for (id each in outputs) {
        LBOutputState *o = outputOf(each); if (o->packets) { LBPiece *p = [stateOf([o->tracks objectAtIndex: 0])->pieces objectAtIndex: 0]; if (AudioFileOpenURL((CFURLRef) p->url, 1, 0, &o->file)) { status = 3; error = [failure(-43, @"The file could not be opened.") retain]; return NO; } continue; }
        o->sounds = [NSMutableArray new]; int64_t end = 0; for (id track in o->tracks) { LBTrackState *t = stateOf(track); LBSound *s = [LBSound new]; s->pieces = [t->pieces copy]; s->rate = o->stream.rate; s->channels = o->stream.channels; [o->sounds addObject: s]; [s release]; CMTimeRange r = t->range; int64_t e = inFrames(CMTimeAdd(r.start, r.duration), o->stream.rate); if (e > end) end = e; }
        int64_t a = inFrames(range.start, o->stream.rate), b = range.duration.flags & 4 || !(range.duration.flags & 1) ? end : a + inFrames(range.duration, o->stream.rate); o->at = a; o->end = b < end ? b : end;
    }
    status = 1; TRACE("reading"); return YES;
}
- (void) cancelReading { if (status == 1) status = 4; }
- (void) dealloc { for (id o in outputs) outputOf(o)->reader = nil; [outputs release]; [asset release]; [error release]; deallocate(self); }
@end

// ---- writing
static char kInput;
@interface LBInput : NSObject { @public id writer; NSDictionary *settings; BOOL finished; int64_t packet; int32_t priming, remainder; Stream given; } @end // what a writer here keeps of an AVAssetWriterInput
@implementation LBInput
- (void) dealloc { [settings release]; [super dealloc]; }
@end
@interface LBWriter : AVAssetWriter { @public NSURL *url; NSString *type; uint32_t kind; NSMutableArray *inputs; long status; NSError *error; XF *file; AF *raw; BOOL made; } @end // made: the file at `url` is this writer's
static uint32_t kindOf(NSString *t) {
    static const struct { const char *name; uint32_t kind; } k[] = {{"com.microsoft.waveform-audio", 'WAVE'}, {"public.aiff-audio", 'AIFF'}, {"public.aifc-audio", 'AIFC'}, {"com.apple.coreaudio-format", 'caff'}, {"com.apple.m4a-audio", 'm4af'}, {"public.mpeg-4", 'mp4f'}, {"public.mpeg-4-audio", 'm4af'}};
    for (size_t i = 0; i < sizeof k / sizeof *k; i++) if ([t isEqual: [NSString stringWithUTF8String: k[i].name]]) return k[i].kind; return 0;
}
@implementation LBWriter
- (NSURL *) outputURL { return url; } - (NSString *) outputFileType { return type; } - (long) status { return status; } - (NSError *) error { return error; } - (NSArray *) inputs { return [[inputs copy] autorelease]; } - (NSArray *) availableMediaTypes { return [NSArray arrayWithObject: @"soun"]; }
- (NSArray *) metadata { return [NSArray array]; } - (void) setMetadata: (NSArray *) m { } - (BOOL) shouldOptimizeForNetworkUse { return NO; } - (void) setShouldOptimizeForNetworkUse: (BOOL) y { } - (CMTime) movieFragmentInterval { return kCMTimeInvalid; } - (void) setMovieFragmentInterval: (CMTime) t { } - (void) setMovieTimeScale: (int32_t) s { } - (NSURL *) directoryForTemporaryFiles { return nil; } - (void) setDirectoryForTemporaryFiles: (NSURL *) u { }
- (BOOL) canApplyOutputSettings: (NSDictionary *) s forMediaType: (NSString *) m { return [m isEqual: @"soun"]; } - (BOOL) canAddInputGroup: (id) g { return NO; } - (void) addInputGroup: (id) g { } - (NSArray *) inputGroups { return [NSArray array]; }
- (BOOL) canAddInput: (AVAssetWriterInput *) i { return !status && [[i mediaType] isEqual: @"soun"] && ![inputs count]; } // (one sound track in a file)
- (void) addInput: (AVAssetWriterInput *) i { if (![self canAddInput: i]) return; LBInput *s = [LBInput new]; s->writer = self; s->settings = [[i outputSettings] copy]; objc_setAssociatedObject(i, &kInput, s, OBJC_ASSOCIATION_RETAIN); [s release]; [inputs addObject: i]; }
- (void) fail: (OSStatus) e what: (NSString *) what { if (status == 3) return; status = 3; [error release]; error = [failure(e, what) retain]; TRACE("writer failed: %s %d", [what UTF8String], e); }
- (BOOL) startWriting { if (status || ![inputs count]) return NO; if ([[NSFileManager defaultManager] fileExistsAtPath: [url path]]) { [self fail: -48 what: @"Cannot Save"]; return NO; } status = 1; TRACE("writing %s", [[url path] fileSystemRepresentation]); return YES; }
- (void) startSessionAtSourceTime: (CMTime) t { } - (void) endSessionAtSourceTime: (CMTime) t { }
- (BOOL) append: (CMSampleBufferRef) b input: (LBInput *) s {
    @synchronized (self) {
        if (status != 1 || s->finished) return NO; CMFormatDescriptionRef f = CMSampleBufferGetFormatDescription(b); const Stream *g = f ? CMAudioFormatDescriptionGetStreamBasicDescription(f) : NULL; CMBlockBufferRef d = CMSampleBufferGetDataBuffer(b); CFIndex n = CMSampleBufferGetNumSamples(b); if (!g || !d || !n) return YES;
        size_t bytes = CMBlockBufferGetDataLength(d); uint8_t *p = malloc(bytes ? bytes : 1); OSStatus e = CMBlockBufferCopyDataBytes(d, 0, bytes, p); if (e) { free(p); [self fail: e what: @"The sound could not be read."]; return NO; }
        if (g->format != 'lpcm') { // packets as they are
            if (!raw && (e = AudioFileCreateWithURL((CFURLRef) url, kind, g, 1, &raw))) { raw = NULL; free(p); [self fail: e what: @"The file could not be made."]; return NO; }
            if (!made) { // the decoder's configuration goes with the packets
                made = YES; size_t c = 0; const void *cookie = CMAudioFormatDescriptionGetMagicCookie(f, &c); if (c && cookie) e = AudioFileSetProperty(raw, 'mgic', (uint32_t) c, cookie); else if (g->format == 'alac') e = -50; if (e) { free(p); [self fail: e what: @"The format cannot be written."]; return NO; }
            }
            PacketDesc *q = malloc(sizeof(PacketDesc) * (size_t) n); int64_t at = 0; size_t *z_ = malloc(sizeof(size_t) * (size_t) n); CFIndex have = 0; if (!q || !z_ || CMSampleBufferGetSampleSizeArray(b, n, z_, &have) || (have != 1 && have != n)) { free(q); free(z_); free(p); [self fail: -50 what: @"The sound could not be read."]; return NO; }
            for (CFIndex i = 0; i < n; i++) { size_t z = z_[have == 1 ? 0 : i]; q[i] = (PacketDesc) {at, 0, (uint32_t) z}; at += (int64_t) z; } free(z_); uint32_t k = (uint32_t) n; e = at <= (int64_t) bytes ? AudioFileWritePackets(raw, 0, (uint32_t) bytes, q, s->packet, &k, p) : -50; if (!s->packet) s->priming = trimmed(b, @"TrimDurationAtStart", g->rate); s->remainder = trimmed(b, @"TrimDurationAtEnd", g->rate); s->packet += k; free(q); free(p); s->given = *g; if (e) { [self fail: e what: @"The sound could not be written."]; return NO; } return YES;
        }
        if (!file) {
            NSDictionary *o = s->settings; uint32_t want = o ? [[o objectForKey: AVFormatIDKey] unsignedIntValue] : 'lpcm'; Stream w;
            if (want == 'lpcm' || !want) { w = o ? settingsStream(o, *g) : *g; w.flags &= ~32u; w.bpf = w.bpp = w.bits / 8 * w.channels; if (kind == 'WAVE') w.flags &= ~2u; if (kind == 'AIFF') w.flags |= 2; if (w.bits == 8) w.flags = kind == 'WAVE' ? w.flags & ~4u : w.flags | 4; }
            else { double rate = [[o objectForKey: AVSampleRateKey] doubleValue]; uint32_t ch = [[o objectForKey: AVNumberOfChannelsKey] unsignedIntValue], depth = [[o objectForKey: @"AVEncoderBitDepthHintKey"] unsignedIntValue]; if (!ch) ch = settingsStream(o, *g).channels; w = (Stream) {rate > 0 ? rate : g->rate, want, want == 'alac' ? (depth == 24 ? 3u : depth == 20 ? 2u : depth == 32 ? 4u : depth == 16 || g->bits <= 16 ? 1u : 3u) : 0, 0, 0, 0, ch, 0, 0}; }
            e = ExtAudioFileCreateWithURL((CFURLRef) url, kind, &w, NULL, 1, &file); if (e) file = NULL; else made = YES; if (!e) e = ExtAudioFileSetProperty(file, 'cfmt', sizeof(Stream), g); TRACE("file %x of %x: %.0f Hz %u ch %u bit: %d", kind, w.format, w.rate, w.channels, w.bits, e); if (e) { free(p); [self fail: e what: @"The file could not be made."]; return NO; } s->given = *g; made = YES;
            uint32_t bitrate = [[o objectForKey: AVEncoderBitRateKey] unsignedIntValue], k = 8; AC *c = NULL; if (want == 'aac ' && bitrate && !ExtAudioFileGetProperty(file, 'acnv', &k, &c) && c) AudioConverterSetProperty(c, 'brat', 4, &bitrate);
        }
        List64 l; l.count = g->flags & 32 ? g->channels : 1; if (l.count > 64) l.count = 64; for (uint32_t i = 0; i < l.count; i++) l.b[i] = (Buffer) {l.count == 1 ? g->channels : 1, (uint32_t) (bytes / l.count), p + bytes / l.count * i}; e = ExtAudioFileWrite(file, (uint32_t) n, &l); free(p); if (e) { [self fail: e what: @"The sound could not be written."]; return NO; } return YES;
    }
}
- (void) end { @synchronized (self) { OSStatus e = 0; if (file) { e = ExtAudioFileDispose(file); file = NULL; } if (raw) {
        for (id i in inputs) { LBInput *s = objc_getAssociatedObject(i, &kInput); if (s && (s->priming || s->remainder) && s->given.fpp) { struct { int64_t valid; int32_t priming, remainder; } p = {s->packet * s->given.fpp - s->priming - s->remainder, s->priming, s->remainder}; if (p.valid > 0) e = AudioFileSetProperty(raw, 'pnfo', sizeof p, &p); } }
        OSStatus f = AudioFileClose(raw); raw = NULL; if (f) e = f; } if (status == 1) { if (e) [self fail: e what: @"The file could not be finished."]; else if (!made) [self fail: -50 what: @"Nothing was written."]; else status = 2; } TRACE("written, status %ld", status); } }
- (BOOL) finishWriting { [self end]; return status == 2; }
- (void) finishWritingWithCompletionHandler: (void (^)(void)) done { done = [done copy]; [self retain]; dispatch_async(dispatch_get_global_queue(0, 0), ^{ [self end]; if (done) done(); [done release]; [self release]; }); }
- (void) cancelWriting { // only what this writer has begun and not finished goes
    @synchronized (self) {
        if (status > 1) return; status = 4; if (file) { ExtAudioFileDispose(file); file = NULL; } if (raw) { AudioFileClose(raw); raw = NULL; } if (made) [[NSFileManager defaultManager] removeItemAtURL: url error: NULL];
    }
}
- (void) dealloc { if (file) ExtAudioFileDispose(file); if (raw) AudioFileClose(raw); for (id i in inputs) objc_setAssociatedObject(i, &kInput, nil, OBJC_ASSOCIATION_RETAIN); [inputs release]; [url release]; [type release]; [error release]; deallocate(self); }
@end

// ---- the public classes hand these out
static id (*sInitAsset)(id, SEL, id, id), (*sInitReader)(id, SEL, id, NSError **), (*sInitOutput)(id, SEL, id, id), (*sInitWriter)(id, SEL, id, id, NSError **); static BOOL (*sAppend)(id, SEL, CMSampleBufferRef), (*sReady)(id, SEL); static void (*sFinish)(id, SEL), (*sRequest)(id, SEL, dispatch_queue_t, void (^)(void));
static id initAsset(id self, SEL cmd, NSURL *url, NSDictionary *options) {
    if (object_getClass(self) == [AVURLAsset class]) { LBTrack *t = trackOf(url, nil); if (t) { object_dispose(self); LBAsset *a = class_createInstance([LBAsset class], 0); a->file = [url copy]; stateOf(t)->asset = a; a->list = [[NSArray alloc] initWithObjects: &t count: 1]; [t release]; return a; } }
    return sInitAsset ? sInitAsset(self, cmd, url, options) : self;
}
static id assetWithURL(id self, SEL cmd, NSURL *url) { return [[[AVURLAsset alloc] initWithURL: url options: nil] autorelease]; }
static id assetWithOptions(id self, SEL cmd, NSURL *url, NSDictionary *o) { return [[[AVURLAsset alloc] initWithURL: url options: o] autorelease]; }
static id initReader(id self, SEL cmd, id asset, NSError **error) {
    if ([asset isKindOfClass: [LBAsset class]] || [asset isKindOfClass: [LBComposition class]]) { object_dispose(self); LBReader *r = class_createInstance([LBReader class], 0); r->asset = [asset retain]; r->outputs = [NSMutableArray new]; r->range = (CMTimeRange) {kCMTimeZero, kCMTimePositiveInfinity}; if (error) *error = nil; return r; }
    return sInitReader(self, cmd, asset, error);
}
static id readerWithAsset(id self, SEL cmd, id asset, NSError **error) { return [[[AVAssetReader alloc] initWithAsset: asset error: error] autorelease]; }
static id initOutput(id self, SEL cmd, id track, NSDictionary *settings) { if (ours(track)) { object_dispose(self); return newOutput([LBTrackOutput class], [NSArray arrayWithObject: track], settings); } return sInitOutput(self, cmd, track, settings); }
static id outputWithTrack(id self, SEL cmd, id track, NSDictionary *settings) { return [[[AVAssetReaderTrackOutput alloc] initWithTrack: track outputSettings: settings] autorelease]; }
static id initMix(id self, SEL cmd, NSArray *tracks, NSDictionary *settings) { object_dispose(self); if (![tracks count]) return nil; for (id t in tracks) if (!ours(t)) return nil; return newOutput([LBMixOutput class], tracks, settings); }
static id mixWithTracks(id self, SEL cmd, NSArray *tracks, NSDictionary *settings) { return [initMix(nil, cmd, tracks, settings) autorelease]; }
static id initWriter(id self, SEL cmd, NSURL *url, NSString *type, NSError **error) {
    uint32_t k = kindOf(type); if (k && [url isFileURL]) { object_dispose(self); LBWriter *w = class_createInstance([LBWriter class], 0); w->url = [url copy]; w->type = [type copy]; w->kind = k; w->inputs = [NSMutableArray new]; if (error) *error = nil; return w; } return sInitWriter(self, cmd, url, type, error);
}
static id writerWithURL(id self, SEL cmd, NSURL *url, NSString *type, NSError **error) { return [[[AVAssetWriter alloc] initWithURL: url fileType: type error: error] autorelease]; }
static BOOL append(id self, SEL cmd, CMSampleBufferRef b) { LBInput *s = objc_getAssociatedObject(self, &kInput); return s ? [(LBWriter *) s->writer append: b input: s] : sAppend(self, cmd, b); }
static BOOL ready(id self, SEL cmd) { LBInput *s = objc_getAssociatedObject(self, &kInput); return s ? ((LBWriter *) s->writer)->status == 1 && !s->finished : sReady(self, cmd); }
static void finish(id self, SEL cmd) { LBInput *s = objc_getAssociatedObject(self, &kInput); if (s) s->finished = YES; else sFinish(self, cmd); }
static void again(id input, dispatch_queue_t q, void (^block)(void)) { // as long as the input wants more
    dispatch_async(q, ^{ LBInput *s = objc_getAssociatedObject(input, &kInput); if (s && !s->finished && ((LBWriter *) s->writer)->status == 1) { block(); again(input, q, block); } });
}
static void request(id self, SEL cmd, dispatch_queue_t q, void (^block)(void)) { if (!objc_getAssociatedObject(self, &kInput)) { sRequest(self, cmd, q, block); return; } block = [block copy]; again(self, q, block); [block release]; }
static void *put(Class c, const char *sel, void *to, const char *types) { SEL s = sel_registerName(sel); Method m = class_getInstanceMethod(c, s); void *old = m ? (void *) method_getImplementation(m) : NULL; if (!class_addMethod(c, s, (IMP) to, m ? method_getTypeEncoding(m) : types)) method_setImplementation(m, (IMP) to); return old; }
#include "lb_player.m"
__attribute__((constructor)) static void LBInstallAudioAssets(void) {
    @autoreleasepool {
        installPlayers();
        #define META(c) object_getClass([c class])
        *(void **) &sInitAsset = put([AVURLAsset class], "initWithURL:options:", (void *) initAsset, "@32@0:8@16@24"); put(META(AVURLAsset), "URLAssetWithURL:options:", (void *) assetWithOptions, "@32@0:8@16@24"); put(META(AVAsset), "assetWithURL:", (void *) assetWithURL, "@24@0:8@16");
        put(META(AVMutableComposition), "composition", (void *) makeComposition, "@16@0:8"); put(META(AVMutableComposition), "compositionWithURLAssetInitializationOptions:", (void *) makeComposition, "@24@0:8@16"); put([AVMutableComposition class], "init", (void *) initComposition, "@16@0:8");
        *(void **) &sInitReader = put([AVAssetReader class], "initWithAsset:error:", (void *) initReader, "@32@0:8@16^@24"); put(META(AVAssetReader), "assetReaderWithAsset:error:", (void *) readerWithAsset, "@32@0:8@16^@24");
        *(void **) &sInitOutput = put([AVAssetReaderTrackOutput class], "initWithTrack:outputSettings:", (void *) initOutput, "@32@0:8@16@24"); put(META(AVAssetReaderTrackOutput), "assetReaderTrackOutputWithTrack:outputSettings:", (void *) outputWithTrack, "@32@0:8@16@24");
        put([AVAssetReaderAudioMixOutput class], "initWithAudioTracks:audioSettings:", (void *) initMix, "@32@0:8@16@24"); put(META(AVAssetReaderAudioMixOutput), "assetReaderAudioMixOutputWithAudioTracks:audioSettings:", (void *) mixWithTracks, "@32@0:8@16@24");
        *(void **) &sInitWriter = put([AVAssetWriter class], "initWithURL:fileType:error:", (void *) initWriter, "@40@0:8@16@24^@32"); put(META(AVAssetWriter), "assetWriterWithURL:fileType:error:", (void *) writerWithURL, "@40@0:8@16@24^@32");
        *(void **) &sAppend = put([AVAssetWriterInput class], "appendSampleBuffer:", (void *) append, "c24@0:8^v16"); *(void **) &sReady = put([AVAssetWriterInput class], "isReadyForMoreMediaData", (void *) ready, "c16@0:8"); *(void **) &sFinish = put([AVAssetWriterInput class], "markAsFinished", (void *) finish, "v16@0:8"); *(void **) &sRequest = put([AVAssetWriterInput class], "requestMediaDataWhenReadyOnQueue:usingBlock:", (void *) request, "v32@0:8@16@?24");
    }
}
