#!/usr/bin/env python3
"""Links what build.py compiled to guest libraries (Mach-O x86_64).

link.py <work folder>     Result: <work folder>/prefix/... in the folder layout of macOS
What zig's Mach-O linker does not offer (-alias_list, -sectcreate, -reexport) is done by hand here.
"""
import glob, os, re, shutil, struct, subprocess, sys, tempfile
from pathlib import Path
import lief
lief.logging.disable()

H = Path(__file__).resolve().parent
W = Path(sys.argv[1]).resolve()
S, O, P, I3 = W / 'src', W / 'obj', W / 'prefix', W / '3p/lib'
F, PF = '/System/Library/Frameworks/', '/System/Library/PrivateFrameworks/'
NAME = {'libc++': '/usr/lib/libc++.1.dylib', 'objc4': '/usr/lib/libobjc.A.dylib', 'libdispatch': '/usr/lib/system/libdispatch.dylib',
        'icu': '/usr/lib/libicucore.A.dylib', 'CoreFoundation': F + 'CoreFoundation.framework/Versions/A/CoreFoundation',
        'Foundation': F + 'Foundation.framework/Versions/C/Foundation', 'AppKit': F + 'AppKit.framework/Versions/C/AppKit'}
for n in ('CoreGraphics', 'CoreText', 'QuartzCore', 'CoreData'):
    NAME[n] = f'{F}{n}.framework/Versions/A/{n}'
for n in ('Onyx2D', 'CoreAutoLayout', 'CollectionViewCore', 'UIFoundation'):
    NAME[n] = f'{PF}{n}.framework/Versions/A/{n}'


def zig(*a, **k):
    p = subprocess.run([sys.executable, '-m', 'ziglang', *map(str, a)], capture_output=True, **k)
    if p.returncode:
        sys.exit(p.stderr.decode(errors='replace')[-3000:])
    return p


def link(part, deps, extra=(), reexport=(), ver=('1.0.0', '1.0.0'), flags=(), drv='cc'):
    out = P / NAME[part][1:]
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as t:
        libs = []
        for d in deps:
            q = Path(t) / ('lib' + Path(NAME[d]).name.removeprefix('lib').removesuffix('.dylib') + '.dylib')
            shutil.copyfile(P / NAME[d][1:], q)
            libs.append(q)
        zig(drv, '-target', 'x86_64-macos.13.0', '-dynamiclib', '-o', out, *sorted((O / part).glob('*.o')), *extra, *libs, *flags,
            f'-Wl,-install_name,{NAME[part]}', f'-Wl,-compatibility_version,{ver[0]}', f'-Wl,-current_version,{ver[1]}',
            '-Wl,-undefined,dynamic_lookup')
    if reexport:         # LC_LOAD_DYLIB becomes LC_REEXPORT_DYLIB in place, the size stays
        d, off, want = bytearray(out.read_bytes()), 32, {NAME[r].encode() for r in reexport}
        for _ in range(struct.unpack_from('<I', d, 16)[0]):
            cmd, size = struct.unpack_from('<II', d, off)
            if cmd == 0xc and bytes(d[off + struct.unpack_from('<I', d, off + 8)[0]:off + size]).split(b'\0')[0] in want:
                struct.pack_into('<I', d, off, 0x8000001f)
            off += size
        out.write_bytes(d)
    b = lief.MachO.parse(str(out)).at(0)
    print(f'{part}: {out.stat().st_size // 1024} KB, {len(list(b.exported_symbols))} exports, {len(list(b.imported_symbols))} imports', flush=True)


def corefoundation():
    """Aliases, Unicode tables and the class of constant strings (for three switches of Apple's linker)."""
    sys.argv = ['build.py', str(W), '-']        # only the flags are taken from build.py
    src = (H / 'build.py').read_text().split('\nbad = 0\n')[0]
    ns = {'__file__': str(H / 'build.py'), '__name__': 'flags'}
    exec(compile(src, 'build.py', 'exec'), ns)
    fl, _ = ns['cf_flags']()
    d, o = S / 'darling-corefoundation', O / 'CoreFoundation'
    t = W / 'obj/CoreFoundation-extra'
    t.mkdir(parents=True, exist_ok=True)
    pre = ['-DCF_BUILDING_CF', '-include', S / 'dcf-shim/lb_dcf_prefix.h', '-include', d / 'CoreFoundation_Prefix.h', '-include', d / 'macros.h']
    zig('cc', *fl, *pre, '-x', 'objective-c', '-S', 'NSConstantString.m', '-o', t / 'NSConstantString.s', cwd=d)
    with open(t / 'NSConstantString.s', 'a') as f:
        f.write('\n.globl ___CFConstantStringClassReference\n.set ___CFConstantStringClassReference, _OBJC_CLASS_$___NSCFConstantString\n')
    zig('cc', '-target', 'x86_64-macos.13.0', '-c', t / 'NSConstantString.s', '-o', o / 'NSConstantString.o')
    defined = set()
    for f in o.glob('*.o'):
        b = lief.MachO.parse(str(f))
        if b:
            defined |= {x.name for x in b.at(0).symbols if x.value}
    pairs = [l.split() for l in (d / 'SymbolAliases').read_text().splitlines() if l.strip() and l[0] != '#']
    pairs = [(alias, orig) for orig, alias in pairs if alias not in defined]
    c = ['extern const void *const o_%s __asm__("%s");' % (o_[1:], o_) for _, o_ in pairs]
    c += ['__attribute__((visibility("default"))) const void *a_%s __asm__("%s");' % (a[1:], a) for a, _ in pairs]
    c += ['__attribute__((constructor(101))) static void lb_cf_aliases(void) {'] + ['  a_%s = o_%s;' % (a[1:], o_[1:]) for a, o_ in pairs] + ['}']
    (t / 'aliases.c').write_text('\n'.join(dict.fromkeys(c)) + '\n')
    (t / 'unicode.s').write_text(''.join('.section __UNICODE,%s\n.incbin "%s"\n' % (n, d / f) for n, f in (
        ('__csbitmaps', 'CFCharacterSetBitmaps.bitmap'), ('__properties', 'CFUniCharPropertyDatabase.data'), ('__data', 'CFUnicodeData-L.mapping'))))
    out = []
    for n, f in (('aliases', t / 'aliases.c'), ('unicode', t / 'unicode.s'), ('lb_tsd', S / 'dcf-shim/lb_tsd.c')):
        zig('cc', '-target', 'x86_64-macos.13.0', '-O1', '-c', f, '-o', t / (n + '.o'))
        out.append(t / (n + '.o'))
    return out


link('libc++', [], flags=['-nostdlib++'])
link('objc4', ['libc++'], flags=['-nostdlib++'], drv='c++')
link('libdispatch', ['objc4'])
link('icu', ['libc++'], flags=['-nostdlib++'], drv='c++')
core = ['objc4', 'libdispatch', 'icu']
link('CoreFoundation', core, extra=corefoundation(), ver=('150.0.0', '1153.18.0'))
link('Foundation', core + ['CoreFoundation'], ver=('300.0.0', '1349.0.0'), reexport=['CoreFoundation', 'objc4'])
core = ['objc4', 'libdispatch', 'CoreFoundation', 'Foundation']
arch = [I3 / f'lib{n}.a' for n in ('freetype', 'expat', 'png18', 'tiff', 'jpeg', 'gif', 'z')]
link('Onyx2D', core, extra=[a for a in arch if a.exists()])
link('CoreGraphics', core + ['Onyx2D'])
link('CoreText', core + ['CoreGraphics', 'Onyx2D'], extra=[a for a in arch[:1] + arch[2:3] + arch[-1:] if a.exists()])
link('QuartzCore', core + ['CoreGraphics', 'CoreText'], extra=[])
link('CoreAutoLayout', core)
link('CoreData', core, extra=[])
link('CollectionViewCore', core)
link('UIFoundation', core + ['CoreGraphics', 'CoreText'])
link('AppKit', core + ['libc++', 'CollectionViewCore', 'CoreAutoLayout', 'CoreGraphics', 'CoreText', 'Onyx2D', 'QuartzCore', 'UIFoundation'],
     flags=['-nostdlib++'], drv='c++', reexport=['CollectionViewCore', 'UIFoundation'])
