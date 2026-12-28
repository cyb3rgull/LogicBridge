"""R543: AVFoundation supplement (r528's: constants) with assets, readers and writers for sound (lb_avaudio.m); re-exports the original, which lies beside it as AVFoundation.lbbase. build.py <version> [AVFAudio]"""
import hashlib, json, os, struct, subprocess, sys
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]; prefix = work / 'r525/core-regression/g'; zig = work / 'zig/ziglang/zig.exe'; sdk = work / 'LBMacSDK'
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest().upper(); n = sys.argv[1]; NAME = sys.argv[2] if len(sys.argv) > 2 else 'AVFoundation'; SRC, CONST = {'AVFAudio': ('lb_avfile', 'constants_audio.c'), 'AVFoundation': ('lb_avaudio', 'constants.c'), 'DiscRecording': ('lb_disc', 'constants_disc.c'), 'CoreMedia': ('lb_sample', 'constants_media.c')}[NAME]; EXT = 'c' if NAME == 'CoreMedia' else 'm'
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(here / 'zg'), ZIG_LOCAL_CACHE_DIR=str(here / 'zl'), TEMP=str(here), TMP=str(here)); out = here / f'build-{NAME}'; out.mkdir(exist_ok=True)
fw = f'System/Library/Frameworks/{NAME}.framework/Versions/A/{NAME}'; base = prefix / fw; install = '/' + fw
if (prefix / (fw + '.lbbase')).exists(): base = prefix / (fw + '.lbbase')
data = base.read_bytes(); off = 32
for _ in range(struct.unpack_from('<I', data, 16)[0]):
    cmd, size = struct.unpack_from('<II', data, off)
    if cmd == 0xD: name_off, ts, cur, compat = struct.unpack_from('<IIII', data, off + 8)
    off += size
ver = lambda v: f'{v >> 16}.{(v >> 8) & 255}.{v & 255}'
classes = [l.split()[1] for f in [f'{SRC}.{EXT}'] + {'AVFAudio': ['lb_audioplayer.m'], 'AVFoundation': ['lb_player.m']}.get(NAME, []) for l in (here / f).read_text(encoding='utf-8').splitlines() if l.startswith('@interface AV')]
keys = [] if NAME == 'AVFAudio' else ['DRAudioTrackCreate'] if NAME == 'DiscRecording' else ['CMSampleBufferCreate', 'CMBlockBufferCreateWithMemoryBlock', 'CMBlockBufferCopyDataBytes', 'CMBlockBufferGetDataPointer', 'CMBlockBufferGetDataLength', 'CMAudioFormatDescriptionGetStreamBasicDescription', 'CMTimeMultiply', 'CMTimeAdd', 'CMTimeMake', 'kCMTimeInvalid', 'CMSetAttachment', 'CMGetAttachment', 'CMPropagateAttachments'] if NAME == 'CoreMedia' else ['AVFormatIDKey', 'AVSampleRateKey', 'AVNumberOfChannelsKey', 'AVLinearPCMBitDepthKey', 'AVLinearPCMIsFloatKey', 'AVLinearPCMIsBigEndianKey', 'AVLinearPCMIsNonInterleaved', 'AVChannelLayoutKey']
missing = [k for k in keys if ('_' + k).encode() + b'\0' not in data and k.encode() not in data]; print('keys not in the original:', missing)
(out / 'base.tbd').write_text(f"--- !tapi-tbd\ntbd-version: 4\ntargets: [ x86_64-macos ]\ninstall-name: '{install}.lbbase'\ncurrent-version: {ver(cur)}\ncompatibility-version: {ver(compat)}\nexports:\n  - targets: [ x86_64-macos ]\n    {'symbols: [ ' + ', '.join('_' + k for k in keys) + ' ]' if keys else ''}\n    objc-classes: [ {', '.join(classes)} ]\n...\n")
def run(*a): subprocess.run([str(x) for x in a], cwd=out, env=env, check=True)
flags = ['-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks', '-O2', '-g0', '-U_FORTIFY_SOURCE', '-D_FORTIFY_SOURCE=0', '-fblocks', '-fvisibility=hidden', '-Wno-nullability-completeness', '-Wno-objc-method-access', '-Wno-multichar', '-Wno-four-char-constants', '-Wno-incomplete-implementation', '-Wno-objc-root-class']
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-iframework', sdk / 'System/Library/Frameworks', '-O2', '-g0', '-fconstant-cfstrings', '-c', here / CONST, '-o', 'constants.o')
run(zig, 'cc', *flags, '-c', here / f'{SRC}.{EXT}', '-o', f'{SRC}.o')
import shutil
F = prefix / 'System/Library/Frameworks'
for p, k in ((prefix / 'usr/lib/libobjc.A.dylib', 'libobjc.dylib'), (prefix / 'usr/lib/system/libdispatch.dylib', 'libdispatch.dylib'), (F / 'CoreFoundation.framework/Versions/A/CoreFoundation', 'libCoreFoundation.dylib'), (F / 'Foundation.framework/Versions/C/Foundation', 'libFoundation.dylib'), (F / 'CoreMedia.framework/Versions/A/CoreMedia', 'libCoreMedia.dylib'), (work / 'r535/au/build/AudioToolbox.dylib', 'libAudioToolbox.dylib'), (F / 'CoreAudio.framework/Versions/A/CoreAudio', 'libCoreAudio.dylib'), (F / 'CoreVideo.framework/Versions/A/CoreVideo', 'libCoreVideo.dylib')): shutil.copyfile(p, out / k)
needs = {'AVFoundation': ['libCoreMedia.dylib', 'libAudioToolbox.dylib', 'libCoreAudio.dylib'], 'AVFAudio': ['libAudioToolbox.dylib', 'libCoreAudio.dylib'], 'CoreMedia': ['libCoreVideo.dylib']}.get(NAME, [])   # (what the originals link too: nobody else may have loaded them)
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-O2', '-dynamiclib', '-o', NAME, 'constants.o', f'{SRC}.o', 'base.tbd', 'libobjc.dylib', 'libdispatch.dylib', 'libCoreFoundation.dylib', 'libFoundation.dylib', *needs, f'-Wl,-install_name,{install}', f'-Wl,-current_version,{ver(cur)}', f'-Wl,-compatibility_version,{ver(compat)}', '-Wl,-undefined,dynamic_lookup')
d = bytearray((out / NAME).read_bytes()); off = 32; patched = 0
for _ in range(struct.unpack_from('<I', d, 16)[0]):
    cmd, size = struct.unpack_from('<II', d, off)
    if cmd == 0xC and bytes(d[off + struct.unpack_from('<I', d, off + 8)[0]:off + size]).split(b'\0')[0].decode() == install + '.lbbase': struct.pack_into('<I', d, off, 0x8000001F); patched += 1
    off += size
assert patched == 1; new = here / f'{NAME}.v{n}'; new.write_bytes(bytes(d)); original = sha(base)
(here / f'{NAME}.v{n}.json').write_text(json.dumps({'baseline': original, 'candidate': sha(new), 'sources': {f: sha(here / f) for f in (f'{SRC}.{EXT}', CONST, 'lb_play.h', 'lb_player.m', 'lb_audioplayer.m', 'build.py')}}, indent=1))
shutil.copyfile(here / f'{SRC}.{EXT}', here / f'{SRC}.v{n}.{EXT}')
print(subprocess.run(['llvm-nm', '-gu', str(new)], capture_output=True, text=True).stdout.split()); print('built', original[:12], sha(new)[:12], len(d))
