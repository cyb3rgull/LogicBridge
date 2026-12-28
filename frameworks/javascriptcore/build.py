"""build.py <n>: JavaScriptCore.framework's binary v<n> (lb_jsc.c, lb_jsc_objc.m on QuickJS-ng) and its test program jsctest, into fixed/ with their hashes"""
from pathlib import Path
import hashlib, json, os, shutil, subprocess, sys
here = Path(__file__).resolve().parent; work = here.parents[1]; sdk = work / 'LBMacSDK'; zig = work / 'zig/ziglang/zig.exe'
stage = work / 'r509-integration/prefix-objc4'; fw = stage / 'System/Library/Frameworks'; base = work / 'r289/build'; q = here / 'quickjs'
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest().upper()
env = dict(os.environ, ZIG_LOCAL_CACHE_DIR=str(work / 'r554/metal/zig-local'), ZIG_GLOBAL_CACHE_DIR=str(work / 'r554/metal/zig-global'), TEMP=str(here), TMP=str(here))
flags = ['-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks', '-O2', '-g0', '-U_FORTIFY_SOURCE',
         '-D_FORTIFY_SOURCE=0', '-DNDEBUG', '-fno-sanitize=undefined', '-I', q]
objc = ['-x', 'objective-c', '-fobjc-exceptions', '-fblocks', '-Wno-nullability-completeness', '-Wno-objc-method-access', '-Wno-incomplete-implementation']
def run(*a): subprocess.run([str(x) for x in (zig, 'cc', *a)], cwd=here, env=env, check=True)
obj = []
for name, src, extra in (('lb_quickjs', here / 'lb_quickjs.c', ['-w']), ('dtoa', q / 'dtoa.c', ['-w']), ('libregexp', q / 'libregexp.c', ['-w']), ('libunicode', q / 'libunicode.c', ['-w']), ('lb_jsc', here / 'lb_jsc.c', []), ('lb_jsc_objc', here / 'lb_jsc_objc.m', objc)):
    o = here / (name + '.o'); obj.append(o)
    if not o.exists() or o.stat().st_mtime < max(src.stat().st_mtime, (here / 'lb_jsc.h').stat().st_mtime): run(*flags, *extra, '-c', src, '-o', o)
libs = [base / 'libobjc.dylib', stage / 'usr/lib/system/libdispatch.dylib', '-F', fw, '-framework', 'Foundation', '-framework', 'CoreFoundation']
(here / 'exports.txt').write_text(''.join(f'_{s}\n' for s in sorted(set(__import__('re').findall(r'\b(k?JS[A-Z]\w+)\s*\(', (here / 'lb_jsc.h').read_text())))) + '_kJSClassDefinitionEmpty\n' + ''.join(f'_JSPropertyDescriptor{k}Key\n' for k in ('Writable', 'Enumerable', 'Configurable', 'Value', 'Get', 'Set')) +
    ''.join(f'_OBJC_{m}_$_{c}\n' for m in ('CLASS', 'METACLASS') for c in ('JSContext', 'JSValue', 'JSVirtualMachine', 'JSManagedValue')))
n = sys.argv[1]; out = here / 'fixed'; out.mkdir(exist_ok=True); name = f'JavaScriptCore.v{n}'
run('-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-dynamiclib', '-o', here / 'JavaScriptCore', *obj, *libs, '-Wl,-install_name,/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/JavaScriptCore', '-Wl,-undefined,dynamic_lookup')
shutil.copyfile(here / 'JavaScriptCore', out / name)
def lines(*a): return subprocess.check_output([str(x) for x in a]).decode(errors='replace').splitlines()
have = {l.split()[-1] for l in lines('llvm-nm', '-gU', out / name) if l.strip()}; want = set((here / 'exports.txt').read_text().split())
print('exports', len(have), 'missing:', sorted(want - have))
print('from outside:', ' '.join(sorted(l.split()[-1] for l in lines('llvm-nm', '-gu', out / name) if l.strip())))
(out / (name + '.json')).write_text(json.dumps({'candidate': sha(out / name), 'sources': {p.name: sha(p) for p in (here / 'lb_quickjs.c', here / 'lb_jsc.c', here / 'lb_jsc_objc.m', q / 'quickjs.c')}}, indent=1) + '\n')
print(name, (out / name).stat().st_size, sha(out / name))
