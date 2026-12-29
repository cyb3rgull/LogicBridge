"""CoreMIDI.framework (with the MIDI devices of Windows), from lb_coremidi.c"""
from pathlib import Path
import hashlib, os, shutil, subprocess, time
here = Path(__file__).resolve().parent; work = here.parents[1]
name = '/System/Library/Frameworks/CoreMIDI.framework/Versions/A/CoreMIDI'
prefix = work / 'r509-integration/prefix-objc4'; old = prefix / name[1:]; sdk = work / 'LBMacSDK'; zig = work / 'zig/ziglang/zig.exe'
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest().upper()
out = here / 'build'
if out.exists(): out.rename(here / f'build.{int(time.time())}')
out.mkdir()
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(here / 'zig-global'), ZIG_LOCAL_CACHE_DIR=str(here / 'zig-local'), TEMP=str(here), TMP=str(here))
flags = ['-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks', '-O2', '-g0', '-U_FORTIFY_SOURCE', '-D_FORTIFY_SOURCE=0', '-fvisibility=hidden',
         '-Wall', '-Wno-unknown-warning-option', '-DLB_SOURCES=s' + sha(here / 'lb_coremidi.c')[:16]]
def run(*a): subprocess.run([str(x) for x in a], cwd=out, env=env, check=True)
run(zig, 'cc', *flags, '-x', 'c', '-c', here / 'lb_coremidi.c', '-o', 'CoreMIDI.o')
shutil.copyfile(prefix / 'usr/lib/system/libdispatch.dylib', out / 'libdispatch.dylib'); shutil.copyfile(prefix / 'System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation', out / 'libCoreFoundation.dylib')
run(zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-O2', '-g0', '-dynamiclib', '-o', 'CoreMIDI.dylib', 'CoreMIDI.o', 'libdispatch.dylib', 'libCoreFoundation.dylib', '-Wl,-undefined,dynamic_lookup', '-Wl,-install_name,' + name)
def names(p, k): return {l.split()[-1] for l in subprocess.check_output(['llvm-nm', k, '-j', str(p)]).decode().split('\n') if l.strip()}
new = out / 'CoreMIDI.dylib'
print('missing exports', sorted(names(old, '-gU') - names(new, '-gU'))); print('new exports', sorted(names(new, '-gU') - names(old, '-gU')))
print('new imports', sorted(names(new, '-gu') - names(old, '-gu'))); print('imports gone', sorted(names(old, '-gu') - names(new, '-gu')))
for p in (old, new): print(subprocess.check_output(['llvm-objdump', '--macho', '--dylibs-used', str(p)]).decode())
print(sha(new), new.stat().st_size)
