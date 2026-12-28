// LogicBridge: AVAudioFile (on ExtAudioFile) and AVAudioConverter (on AudioConverter); both are empty classes in the AVFAudio at hand.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
typedef struct { double rate; uint32_t format, flags, bpp, fpp, bpf, channels, bits, reserved; } Stream; typedef struct { uint32_t channels, bytes; void *data; } Buffer; typedef struct { uint32_t count; Buffer b[]; } List; typedef struct XF XF; typedef struct AC AC; typedef struct AF AF;
extern OSStatus ExtAudioFileOpenURL(CFURLRef, XF **), ExtAudioFileDispose(XF *), ExtAudioFileRead(XF *, uint32_t *, List *), ExtAudioFileSeek(XF *, int64_t), ExtAudioFileWrite(XF *, uint32_t, const List *), ExtAudioFileCreateWithURL(CFURLRef, uint32_t, const Stream *, const void *, uint32_t, XF **), ExtAudioFileSetProperty(XF *, uint32_t, uint32_t, const void *), ExtAudioFileGetProperty(XF *, uint32_t, uint32_t *, void *);
extern OSStatus AudioConverterNew(const Stream *, const Stream *, AC **), AudioConverterDispose(AC *), AudioConverterReset(AC *), AudioConverterSetProperty(AC *, uint32_t, uint32_t, const void *), AudioConverterFillComplexBuffer(AC *, OSStatus (*)(AC *, uint32_t *, List *, void **, void *), void *, uint32_t *, List *, void *);
@interface AVAudioFormat : NSObject - (id) initWithStreamDescription: (const Stream *) s; - (id) initWithCommonFormat: (unsigned long) f sampleRate: (double) r channels: (uint32_t) c interleaved: (BOOL) i; - (const Stream *) streamDescription; - (double) sampleRate; - (uint32_t) channelCount; @end
@interface AVAudioFile : NSObject @end
@interface AVAudioConverter : NSObject @end
@interface AVAudioBuffer : NSObject - (List *) mutableAudioBufferList; - (const List *) audioBufferList; - (AVAudioFormat *) format; - (uint32_t) frameLength; - (uint32_t) frameCapacity; - (void) setFrameLength: (uint32_t) n; @end
static NSError *failure(OSStatus e) { return [NSError errorWithDomain: @"com.apple.coreaudio.avfaudio" code: e userInfo: nil]; }

@interface LBSoundFile : AVAudioFile { @public XF *file; NSURL *url; AVAudioFormat *fileFormat, *processing; int64_t length, at; BOOL writing; pthread_mutex_t lock; } @end
static uint32_t kindOf(NSURL *u, NSDictionary *s) {
    uint32_t t = [[s objectForKey: @"AVAudioFileTypeKey"] unsignedIntValue]; if (t) return t; NSString *x = [[u pathExtension] lowercaseString];
    return [x isEqual: @"aif"] || [x isEqual: @"aiff"] ? 'AIFF' : [x isEqual: @"aifc"] ? 'AIFC' : [x isEqual: @"wav"] || [x isEqual: @"wave"] ? 'WAVE' : [x isEqual: @"m4a"] ? 'm4af' : [x isEqual: @"mp4"] ? 'mp4f' : 'caff';
}
static Stream streamOf(NSDictionary *s, uint32_t kind) {
    #define V(k) [[s objectForKey: k] unsignedIntValue]
    Stream f = {[[s objectForKey: @"AVSampleRateKey"] doubleValue], V(@"AVFormatIDKey"), 0, 0, 0, 0, V(@"AVNumberOfChannelsKey"), 0, 0}; if (!f.format) f.format = 'lpcm'; if (!(f.rate > 0)) f.rate = 44100; if (!f.channels) f.channels = 2;
    if (f.format == 'lpcm') { uint32_t bits = V(@"AVLinearPCMBitDepthKey"), flt = V(@"AVLinearPCMIsFloatKey"), big = kind == 'AIFF' ? 1 : kind == 'WAVE' ? 0 : V(@"AVLinearPCMIsBigEndianKey"); if (!bits) bits = flt ? 32 : 16; f.bits = bits; f.fpp = 1; f.bpf = f.bpp = bits / 8 * f.channels; f.flags = (flt ? 1 : bits == 8 && kind == 'WAVE' ? 0 : 4) | (big ? 2 : 0) | 8; }
    else if (f.format == 'alac') { uint32_t d = V(@"AVEncoderBitDepthHintKey"); f.flags = d == 24 ? 3 : d == 20 ? 2 : d == 32 ? 4 : 1; }
    return f;
}
@implementation LBSoundFile
- (NSURL *) url { return url; } - (AVAudioFormat *) fileFormat { return fileFormat; } - (AVAudioFormat *) processingFormat { return processing; } - (int64_t) length { return length; } - (int64_t) framePosition { return at; } - (BOOL) isOpen { return file != NULL; }
- (void) setFramePosition: (int64_t) p { pthread_mutex_lock(&lock); if (file && !writing && p >= 0) { ExtAudioFileSeek(file, p); at = p; } pthread_mutex_unlock(&lock); }
- (void) close { pthread_mutex_lock(&lock); if (file) { ExtAudioFileDispose(file); file = NULL; } pthread_mutex_unlock(&lock); }
- (BOOL) readIntoBuffer: (AVAudioBuffer *) b frameCount: (uint32_t) n error: (NSError **) error {
    pthread_mutex_lock(&lock); uint32_t room = [b frameCapacity]; if (n > room) n = room; const Stream *f = [[b format] streamDescription]; OSStatus e = file && !writing && f ? 0 : -50; uint32_t done = 0; if (!e) [b setFrameLength: n]; List *l = [b mutableAudioBufferList];
    struct { uint32_t count; Buffer b[64]; } own; while (!e && done < n) { uint32_t k = n - done; own.count = l->count > 64 ? 64 : l->count; for (uint32_t i = 0; i < own.count; i++) own.b[i] = (Buffer) {l->b[i].channels, k * f->bpf, (char *) l->b[i].data + (size_t) done * f->bpf}; e = ExtAudioFileRead(file, &k, (List *) &own); if (!k) break; done += k; }
    if (!e) { at += done; [b setFrameLength: done]; if (!done && n) e = -39; } pthread_mutex_unlock(&lock); if (error) *error = e ? failure(e) : nil; return !e;
}
- (BOOL) readIntoBuffer: (AVAudioBuffer *) b error: (NSError **) error { return [self readIntoBuffer: b frameCount: [b frameCapacity] error: error]; }
- (BOOL) writeFromBuffer: (AVAudioBuffer *) b error: (NSError **) error { pthread_mutex_lock(&lock); uint32_t n = [b frameLength]; OSStatus e = file && writing ? ExtAudioFileWrite(file, n, [b audioBufferList]) : -50; if (!e) { at += n; length += n; } pthread_mutex_unlock(&lock); if (error) *error = e ? failure(e) : nil; return !e; }
- (void) dealloc { if (file) ExtAudioFileDispose(file); [url release]; [fileFormat release]; [processing release]; pthread_mutex_destroy(&lock); [super dealloc]; }
@end
static id openFile(NSURL *u, NSDictionary *s, unsigned long common, BOOL interleaved, BOOL writing, NSError **error) {
    XF *x = NULL; OSStatus e; Stream f; uint32_t n = sizeof f, kind = writing ? kindOf(u, s) : 0; if (writing) { f = streamOf(s, kind); e = ExtAudioFileCreateWithURL((CFURLRef) u, kind, &f, NULL, 1, &x); } else e = ExtAudioFileOpenURL((CFURLRef) u, &x); if (!e) e = ExtAudioFileGetProperty(x, 'ffmt', &n, &f);
    AVAudioFormat *p = e ? nil : [[AVAudioFormat alloc] initWithCommonFormat: common sampleRate: f.rate channels: f.channels interleaved: interleaved]; if (p) e = ExtAudioFileSetProperty(x, 'cfmt', sizeof(Stream), [p streamDescription]); else if (!e) e = -50;
    if (e) { if (x) ExtAudioFileDispose(x); [p release]; if (error) *error = failure(e); return nil; }
    LBSoundFile *o = class_createInstance([LBSoundFile class], 0); pthread_mutex_init(&o->lock, NULL); o->file = x; o->url = [u copy]; o->processing = p; o->writing = writing; o->fileFormat = [[AVAudioFormat alloc] initWithStreamDescription: &f]; if (!writing) { n = 8; ExtAudioFileGetProperty(x, '#frm', &n, &o->length); }
    uint32_t rate = [[s objectForKey: @"AVEncoderBitRateKey"] unsignedIntValue]; AC *c = NULL; n = 8; if (writing && rate && f.format == 'aac ' && !ExtAudioFileGetProperty(x, 'acnv', &n, &c) && c) AudioConverterSetProperty(c, 'brat', 4, &rate); if (error) *error = nil; return o;
}
static id reading(id self, SEL cmd, NSURL *u, NSError **e) { [self release]; return openFile(u, nil, 1, NO, NO, e); }
static id readingAs(id self, SEL cmd, NSURL *u, unsigned long f, BOOL i, NSError **e) { [self release]; return openFile(u, nil, f, i, NO, e); }
static id writing_(id self, SEL cmd, NSURL *u, NSDictionary *s, NSError **e) { [self release]; return openFile(u, s, 1, NO, YES, e); }
static id writingAs(id self, SEL cmd, NSURL *u, NSDictionary *s, unsigned long f, BOOL i, NSError **e) { [self release]; return openFile(u, s, f, i, YES, e); }

// ---- AVAudioConverter
@interface LBSoundConverter : AVAudioConverter { @public AC *converter; AVAudioFormat *in, *out; id held; id (^block)(uint32_t, long *); uint32_t used; long state; } @end // state: 0 there is input, 1 none now, 2 the end
static OSStatus feed(AC *c, uint32_t *n, List *l, void **d, void *user) {
    LBSoundConverter *s = user; const Stream *f = [s->in streamDescription];
    if (!s->held || s->used >= [s->held frameLength]) { [s->held release]; s->held = nil; s->used = 0; long state = 0; AVAudioBuffer *b = s->block ? s->block(*n, &state) : nil; s->state = state; if (state == 1) { *n = 0; return 'wait'; } if (state != 0 || !b || ![b frameLength]) { if (state == 0) s->state = 2; *n = 0; return 0; } s->held = [b retain]; }
    uint32_t k = [s->held frameLength] - s->used; if (k > *n) k = *n; const List *x = [s->held audioBufferList]; for (uint32_t i = 0; i < l->count && i < x->count; i++) l->b[i] = (Buffer) {x->b[i].channels, k * f->bpf, (char *) x->b[i].data + (size_t) s->used * f->bpf}; s->used += k; *n = k; return 0;
}
@implementation LBSoundConverter
- (AVAudioFormat *) inputFormat { return in; } - (AVAudioFormat *) outputFormat { return out; } - (void) reset { AudioConverterReset(converter); [held release]; held = nil; used = 0; state = 0; }
- (long) sampleRateConverterQuality { return 96; } - (void) setSampleRateConverterQuality: (long) q { uint32_t v = (uint32_t) q; AudioConverterSetProperty(converter, 'srcq', 4, &v); }
- (NSString *) sampleRateConverterAlgorithm { return @"AVSampleRateConverterAlgorithm_Normal"; } - (void) setSampleRateConverterAlgorithm: (NSString *) a { uint32_t v = [a hasSuffix: @"Mastering"] ? 'bats' : 'norm'; AudioConverterSetProperty(converter, 'srca', 4, &v); }
- (long) primeMethod { return 1; } - (void) setPrimeMethod: (long) m { uint32_t v = (uint32_t) m; AudioConverterSetProperty(converter, 'prmm', 4, &v); } - (BOOL) dither { return NO; } - (void) setDither: (BOOL) y { } - (BOOL) downmix { return NO; } - (void) setDownmix: (BOOL) y { }
- (long) convertToBuffer: (AVAudioBuffer *) b error: (NSError **) error withInputFromBlock: (id (^)(uint32_t, long *)) input { // 0 data, 1 no input now, 2 the end, 3 an error
    uint32_t n = [b frameCapacity]; const Stream *f = [out streamDescription]; [b setFrameLength: n]; List *l = [b mutableAudioBufferList]; for (uint32_t i = 0; i < l->count; i++) l->b[i].bytes = n * f->bpf; block = input; state = 0; OSStatus e = AudioConverterFillComplexBuffer(converter, feed, self, &n, l, NULL); block = nil;
    [b setFrameLength: e && e != 'wait' ? 0 : n]; if (error) *error = nil; if (e && e != 'wait') { if (error) *error = failure(e); return 3; } return n ? 0 : e == 'wait' ? 1 : 2;
}
- (BOOL) convertToBuffer: (AVAudioBuffer *) b fromBuffer: (AVAudioBuffer *) from error: (NSError **) error {
    if ([in sampleRate] != [out sampleRate] || [b frameCapacity] < [from frameLength]) { if (error) *error = failure(-50); return NO; } __block BOOL given = NO; long r = [self convertToBuffer: b error: error withInputFromBlock: ^id(uint32_t n, long *s) { if (given) { *s = 1; return nil; } given = YES; *s = 0; return from; }]; return r != 3;
}
- (void) dealloc { if (converter) AudioConverterDispose(converter); [in release]; [out release]; [held release]; [super dealloc]; }
@end
static id initConverter(id self, SEL cmd, AVAudioFormat *from, AVAudioFormat *to) {
    [self release]; AC *c = NULL; if (!from || !to || AudioConverterNew([from streamDescription], [to streamDescription], &c)) return nil; LBSoundConverter *o = class_createInstance([LBSoundConverter class], 0); o->converter = c; o->in = [from retain]; o->out = [to retain]; return o;
}
#include "lb_audioplayer.m"
__attribute__((constructor)) static void LBInstallSoundFiles(void) {
    installPlayer();
    Class f = [AVAudioFile class]; class_addMethod(f, @selector(initForReading:error:), (IMP) reading, "@32@0:8@16^@24"); class_addMethod(f, @selector(initForReading:commonFormat:interleaved:error:), (IMP) readingAs, "@44@0:8@16Q24c32^@36");
    class_addMethod(f, @selector(initForWriting:settings:error:), (IMP) writing_, "@40@0:8@16@24^@32"); class_addMethod(f, @selector(initForWriting:settings:commonFormat:interleaved:error:), (IMP) writingAs, "@52@0:8@16@24Q32c40^@44"); class_addMethod([AVAudioConverter class], @selector(initFromFormat:toFormat:), (IMP) initConverter, "@32@0:8@16@24");
}
