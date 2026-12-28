"""AudioToolbox with Audio Components and Audio Units: the R517 source (stubs of the calls lb_audiounits.m has left out) plus that unit."""
from pathlib import Path
import hashlib, os, re, shutil, subprocess, sys, time
here = Path(__file__).resolve().parent; work = here.parents[1]; repo = work.parent / 'outputs/LogicBridge'
name = '/System/Library/Frameworks/AudioToolbox.framework/Versions/A/AudioToolbox'
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest().upper()
old = work / 'r517/audio-shared/v2/build/AudioToolbox.dylib'
unit = ''.join((here / f).read_text(encoding='utf-8') for f in ('lb_audiounits.m', 'lb_audiofile.c', 'lb_extaudiofile.c', 'lb_converter_all.c'))
mine = set(re.findall(r'^EXPORT [\w ]+?\**\s*(\w+)\(', unit, re.M))
base = (here / 'lb_audiotoolbox.base.c').read_text(encoding='utf-8'); kept = []
for line in base.split('\n'):
    m = re.match(r'EXPORT [\w ]+?\**\s*(\w+)\(', line)
    if m and m[1] in mine: continue
    kept.append(line)
(here / 'lb_audiotoolbox.gen.c').write_text('\n'.join(kept), encoding='utf-8')
out = here / 'build'
if out.exists(): out.rename(here / f'build.{int(time.time())}')
out.mkdir()
sdk = work / 'LBMacSDK'; zig = work / 'zig/ziglang/zig.exe'; prefix = work / 'r513/probe-prefixes/baseline'; fw = prefix / 'System/Library/Frameworks'
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(here / 'zig-global'), ZIG_LOCAL_CACHE_DIR=str(here / 'zig-local'), TEMP=str(here), TMP=str(here))
flags = ['-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks', '-O2', '-g0', '-U_FORTIFY_SOURCE', '-D_FORTIFY_SOURCE=0',
         '-fblocks', '-fvisibility=hidden', '-Wno-nullability-completeness', '-Wno-objc-method-access', '-I', here]
# (zig's cache took an old copy once when a file had been changed twice within seconds: the sources' hash belongs to the command)
flags += ['-DLB_SOURCES=' + hashlib.sha256(b''.join(f.read_bytes() for f in sorted(here.glob('*.[mhc]')))).hexdigest()[:16].join(['s', ''])]
def run(*a): subprocess.run([str(x) for x in a], cwd=out, env=env, check=True)
conv = (work / 'r517/audio-shared/lb_converter.h').read_text(encoding='utf-8'); (here / 'lb_converter.h').write_text(re.sub(r'EXPORT OSStatus AudioConverter(\w+)\(', r'__attribute__((visibility("hidden"))) OSStatus LBPcm\1(', conv).replace('AudioConverterGetPropertyInfo(', 'LBPcmGetPropertyInfo('), encoding='utf-8')
run(zig, 'cc', *flags, '-x', 'c', '-c', here / 'lb_audiotoolbox.gen.c', '-o', 'AudioToolbox.o')
run(zig, 'cc', *flags, '-x', 'objective-c', '-c', here / 'lb_audiounits.m', '-o', 'lb_audiounits.o')
FILES = ('lb_audiofile', 'lb_audiofile_read', 'lb_extaudiofile', 'lb_decoder', 'lb_flac', 'lb_samples', 'lb_converter_all', 'lb_m4a')
for f in FILES: run(zig, 'cc', *flags, '-Wno-multichar', '-Wno-four-char-constants', '-x', 'c', '-c', here / (f + '.c'), '-o', f + '.o')
for p, n in (('usr/lib/libobjc.A.dylib', 'libobjc.dylib'), ('usr/lib/libz.1.dylib', 'libz.dylib'), ('usr/lib/system/libdispatch.dylib', 'libdispatch.dylib')): shutil.copyfile(prefix / p, out / n)
shutil.copyfile(fw / 'CoreFoundation.framework/Versions/A/CoreFoundation', out / 'libCoreFoundation.dylib'); shutil.copyfile(fw / 'Foundation.framework/Versions/C/Foundation', out / 'libFoundation.dylib')
shutil.copyfile(fw / 'CoreGraphics.framework/Versions/A/CoreGraphics', out / 'libCoreGraphics.dylib')
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-O2', '-g0', '-dynamiclib', '-o', 'AudioToolbox.dylib', 'AudioToolbox.o', 'lb_audiounits.o', *(f + '.o' for f in FILES), 'libobjc.dylib', 'libz.dylib', 'libdispatch.dylib', 'libCoreFoundation.dylib',
    'libFoundation.dylib', 'libCoreGraphics.dylib', '-Wl,-undefined,dynamic_lookup', '-Wl,-install_name,' + name)
def names(p, k): return {l.split()[-1] for l in subprocess.check_output(['llvm-nm', k, '-j', str(p)]).decode().split('\n') if l.strip()}
new = out / 'AudioToolbox.dylib'; missing = names(old, '-gU') - names(new, '-gU')
print('missing exports', sorted(missing)); print('new exports', sorted(names(new, '-gU') - names(old, '-gU'))); print('new imports', sorted(names(new, '-gu') - names(old, '-gu')))
print(subprocess.check_output(['llvm-objdump', '--macho', '--dylibs-used', str(new)]).decode())
assert not missing - {'___dso_handle'}
print(sha(new), new.stat().st_size)

run(zig, 'cc', *flags, '-x', 'objective-c', '-c', here / 'au_probe.m', '-o', 'au_probe.o')
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, 'au_probe.o', 'AudioToolbox.dylib', 'libobjc.dylib', 'libCoreFoundation.dylib', 'libFoundation.dylib', '-Wl,-undefined,dynamic_lookup', '-o', 'au_probe.macho')
print('probe built')

run(zig, 'cc', *flags, '-Wno-multichar', '-x', 'c', '-c', here / 'file_probe.c', '-o', 'file_probe.o')
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, 'file_probe.o', 'AudioToolbox.dylib', 'libobjc.dylib', 'libCoreFoundation.dylib', 'libFoundation.dylib', '-Wl,-undefined,dynamic_lookup', '-o', 'file_probe.macho')
run(zig, 'cc', *flags, '-Wno-multichar', '-x', 'c', '-c', here / 'codec_probe.c', '-o', 'codec_probe.o')
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, 'codec_probe.o', 'AudioToolbox.dylib', 'libobjc.dylib', 'libCoreFoundation.dylib', 'libFoundation.dylib', '-Wl,-undefined,dynamic_lookup', '-o', 'codec_probe.macho')
run(zig, 'cc', *flags, '-Wno-multichar', '-x', 'c', '-c', here / 'encode_probe.c', '-o', 'encode_probe.o'); run(zig, 'cc', *flags, '-x', 'c', '-c', here / 'lb_samples.c', '-o', 'lb_samples2.o')
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, 'encode_probe.o', 'lb_samples2.o', 'AudioToolbox.dylib', 'libobjc.dylib', 'libCoreFoundation.dylib', 'libFoundation.dylib', '-Wl,-undefined,dynamic_lookup', '-o', 'encode_probe.macho')
