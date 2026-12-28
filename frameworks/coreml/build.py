"""R536: CoreML that runs models (and, later, Accelerate's BNNSGraph). As in R528: the new binary has the same install name and versions, holds only what is added
and re-exports the unchanged original beside it (X.lbbase). Writes only this directory."""
from pathlib import Path
import hashlib, json, os, struct, subprocess, sys
here = Path(__file__).resolve().parent; work = here.parents[1]
prefix = work / 'r525-manual/prefix-objc4/System/Library/Frameworks'; zig = work / 'zig/ziglang/zig.exe'; sdk = work / 'LBMacSDK'; base289 = work / 'r289/build'
tc = Path(os.environ['LOCALAPPDATA']) / 'Programs/Swift/Toolchains/6.4.3+Asserts/usr/bin'
fw = work.parent / 'outputs/LogicBridge/prefix-objc4/System/Library/Frameworks'; pf = fw.parent / 'PrivateFrameworks'
SPECS = {'CoreML': ('A', '_MLModelErrorDomain', '04AD6B7FBEF52E673018FDAC3C0363AE45E43DDBA79577B3EC4BBDF85852ED11', ['CoreML.m', 'lb_nn.c', 'lb_mil.c']),
         'Accelerate': ('A', '_APL_dgemm', 'E57A3FC432925313D54706911C54D775C17A838B4EFA3E54D8282B76F4733664', ['vImage.c', 'lb_graph.c', 'lb_nn.c', 'lb_mil.c'])}   # (vImage.c: R528's supplement)
SPECS = {n: v for n, v in SPECS.items() if n in (sys.argv[1:] or ['CoreML'])}
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest().upper()
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(here / 'zg'), ZIG_LOCAL_CACHE_DIR=str(here / 'zl'), TEMP=str(here), TMP=str(here))
def id_dylib(data):
    ncmds, = struct.unpack_from('<I', data, 16); off = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', data, off)
        if cmd == 0xD:
            n, ts, cur, compat = struct.unpack_from('<IIII', data, off + 8); return data[off + n:off + size].split(b'\0')[0].decode(), cur, compat
        off += size
def ver(v): return f'{v >> 16}.{(v >> 8) & 255}.{v & 255}'
def symbols(path, flag): return {l.split()[-1] for l in subprocess.check_output([tc / 'llvm-nm.exe', flag, path], env=env).decode(errors='replace').splitlines() if l.strip()}
report = json.loads((here / 'build-report.json').read_text()) if (here / 'build-report.json').exists() else {}
for name, (version, anchor, pinned, sources) in SPECS.items():
    out = here / 'build' / name; out.mkdir(parents=True, exist_ok=True); base = prefix / f'{name}.framework/Versions/{version}/{name}'
    if (base.parent / (name + '.lbbase')).exists(): base = base.parent / (name + '.lbbase')
    assert sha(base) == pinned, sha(base)
    install, cur, compat = id_dylib(base.read_bytes()); base_name = install + '.lbbase'; assert anchor in symbols(base, '-gU')
    (out / 'base.tbd').write_text("--- !tapi-tbd\ntbd-version: 4\ntargets: [ x86_64-macos ]\n" f"install-name: '{base_name}'\ncurrent-version: {ver(cur)}\ncompatibility-version: {ver(compat)}\n" f"exports:\n  - targets: [ x86_64-macos ]\n    symbols: [ {anchor}, {', '.join(sorted(s for s in symbols(base, '-gU') if s.startswith('_OBJC_')))} ]\n...\n")
    (out / 'anchor.c').write_text(f'extern char lb_anchor_target __asm("{anchor}");\n__attribute__((used, visibility("hidden"))) void *const lb_supplement_base_anchor = &lb_anchor_target;\n')
    objs = []
    for src in [here / s for s in sources] + [out / 'anchor.c']:
        obj = out / (src.stem + '.o'); objs.append(obj)
        subprocess.run([str(x) for x in [zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks', '-O2', '-g0', *os.environ.get('NNFLAGS', '').split(), '-ffp-contract=fast', '-fno-sanitize=all', '-U_FORTIFY_SOURCE', '-D_FORTIFY_SOURCE=0',
                        '-fvisibility=hidden', '-fblocks', '-Wno-nullability-completeness', '-Wno-incomplete-implementation', *(['-x', 'objective-c', '-fobjc-exceptions'] if src.suffix == '.m' else []), '-c', src, '-o', obj]], cwd=out, env=env, check=True)
    dylib = out / name
    subprocess.run([str(x) for x in [zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-dynamiclib', '-o', dylib, *objs, out / 'base.tbd', *([base289 / 'libobjc.dylib', '-F', fw, '-F', pf, '-framework', 'Foundation', '-framework', 'CoreFoundation'] if any(x.endswith('.m') for x in sources) else []),
                    f'-Wl,-install_name,{install}', f'-Wl,-current_version,{ver(cur)}', f'-Wl,-compatibility_version,{ver(compat)}']], cwd=out, env=env, check=True)
    d = bytearray(dylib.read_bytes()); ncmds, = struct.unpack_from('<I', d, 16); off = 32; patched = 0
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', d, off)
        if cmd == 0xC:
            n, = struct.unpack_from('<I', d, off + 8)
            if bytes(d[off + n:off + size]).split(b'\0')[0].decode() == base_name: struct.pack_into('<I', d, off, 0x8000001F); patched += 1
        off += size
    assert patched == 1; dylib.write_bytes(bytes(d))
    own = symbols(dylib, '-gU') - {'___dso_handle', '__mh_dylib_header'}; assert not own & symbols(base, '-gU'), own
    deps = subprocess.check_output([tc / 'llvm-objdump.exe', '--macho', '--dylibs-used', dylib], env=env).decode(errors='replace')
    report[name] = {'install_name': install, 'base': str(base), 'base_sha256': sha(base), 'sha256': sha(dylib), 'exports': sorted(own), 'dylibs': [l.strip() for l in deps.splitlines()[1:] if l.strip()], 'imports': sorted(symbols(dylib, '-gu')), 'sources': {s: sha(here / s) for s in sources}}
(here / 'build-report.json').write_text(json.dumps(report, indent=1) + '\n'); print(json.dumps(report, indent=1))
