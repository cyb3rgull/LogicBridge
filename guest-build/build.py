#!/usr/bin/env python3
"""Compiles the guest libraries (libc++ to AppKit) under Linux with zig 0.14.1.

The flags are those of the scripts the shipped libraries were built with, step by step, on Windows.
build.py <work folder> [part ...]     Result: <work folder>/obj/<part>/*.o and *.log
"""
import concurrent.futures, os, re, subprocess, sys
from pathlib import Path
import ziglang

H = Path(__file__).resolve().parent
W = Path(sys.argv[1]).resolve()
S = W / 'src'
C = S / 'darling-cocotron'
SDK = S / 'LBMacSDK'
CORE = ['libc++', 'objc4', 'libdispatch', 'icu', 'CoreFoundation', 'Foundation']
ALL = CORE + ['Onyx2D', 'CoreGraphics', 'CoreText', 'QuartzCore', 'CoreAutoLayout', 'CoreData', 'CollectionViewCore', 'AppKit', 'UIFoundation']
SKIP = {'NSDBusMenu.m', 'NSStatusItemNotifier.m', 'DarlingPortalFileChooser.m'}   # Cocotron's Linux backend

base = ['-target', 'x86_64-macos.13.0', '-isysroot', SDK, '-idirafter', SDK / 'usr/include', '-iframework',
        SDK / 'System/Library/Frameworks', '-O2', '-g0', '-fblocks', '-fconstant-cfstrings', '-fexceptions',
        '-fobjc-exceptions', '-fobjc-arc-exceptions', '-Wno-error=incompatible-function-pointer-types',
        '-Wno-error=incompatible-pointer-types', '-Wno-error=int-conversion', '-w', '-DLOGICBRIDGE=1', '-DDARLING=1',
        '-DOBJC_OLD_DISPATCH_PROTOTYPES=1', '-DDEPLOYMENT_TARGET_MACOSX=1', '-D__CONSTANT_CFSTRINGS__=1']
names = ['math.h', 'stdlib.h', 'CoreFoundation/CoreFoundation.h', 'Foundation/Foundation.h', 'CoreGraphics/CGPDFDocument.h']


def sources(part, d):
    text = re.sub(r'#[^\n]*', '', (d / 'CMakeLists.txt').read_text())
    var = part + '_sources'
    found = re.search(r'set\(\s*(?:%s)\b(.*?)\)' % var, text, re.S)
    out = [x for x in found.group(1).split() if x.endswith(('.m', '.mm', '.cpp', '.c')) and x not in SKIP]
    if part == 'AppKit':
        out += ['Win32.backend/Win32Display.m', *sorted(p.name for p in d.glob('lb_*.[mc]'))]
    if part == 'CoreGraphics':
        out += ['CGSWin32.m']
    return list(dict.fromkeys(x for x in out if (d / x).exists()))


def compile_one(job):
    part, d, f, dest, flags = job
    cxx = f.endswith(('.mm', '.cpp'))
    extra = ['-x', 'objective-c++', '-std=gnu++17'] if cxx else ['-x', 'objective-c']
    stem = Path(f).stem
    if stem == 'CATextLayer':
        extra += ['-include', 'CoreText/CoreText.h']
    if stem in ('NSPageLayout', 'NSPrintOperation', 'NSPrintInfo'):
        extra += ['-include', 'PrintCore/PrintCore.h']
    if stem in ('NSBitmapImageRep', 'NSImageRep'):
        extra += ['-include', 'CoreGraphics/CGBitmapContext.h', '-include', 'ImageIO/ImageIO.h']
    if stem == 'NSView':
        extra += ['-DDYLD_MACOSX_VERSION_10_15=0x000a0f00']
    if stem == 'Win32Display':
        extra += ['-Duint8=uint8_t']
    if stem == 'CGPathClipper':
        extra += ['-ffp-contract=off']
    if stem in ('CGIOSurfaceContext', 'CGDisplayStream'):
        extra += ['-include', 'lb_iosurface.h']
    if part == 'QuartzCore':
        extra += ['-Duint8=uint8_t']
    cmd = [sys.executable, '-m', 'ziglang', 'c++' if cxx else 'cc', *map(str, flags), *extra, '-c', f, '-o', str(dest)]
    p = subprocess.run(cmd, cwd=d, capture_output=True)
    dest.with_suffix('.log').write_bytes(p.stderr)
    ok = p.returncode == 0 and dest.exists() and dest.stat().st_size > 0
    if not ok:
        first = next((l for l in p.stderr.decode(errors='replace').splitlines() if 'error:' in l), 'failed')
        print(f'  {part}/{f}: {first[-170:]}', flush=True)
    return ok


def raw(job):          # (file, folder, output, driver, flags)
    f, d, dest, drv, flags = job
    p = subprocess.run([sys.executable, '-m', 'ziglang', drv, *map(str, flags), '-c', str(f), '-o', str(dest)], cwd=d, capture_output=True)
    dest.with_suffix('.log').write_bytes(p.stderr)
    ok = p.returncode == 0 and dest.exists() and dest.stat().st_size > 0
    if not ok:
        first = next((l for l in p.stderr.decode(errors='replace').splitlines() if 'error:' in l), 'failed')
        print(f'  {f}: {first[-170:]}', flush=True)
    return ok


def cf_flags():
    dcf, df, sh = S / 'darling-corefoundation', S / 'darling-foundation', S / 'dcf-shim'
    dsdk = S / 'darling/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk'
    fl = ['-target', 'x86_64-macos.13.0', '-isysroot', SDK, '-idirafter', SDK / 'usr/include', '-O2', '-g0', '-fblocks',
          '-fconstant-cfstrings', '-fexceptions', '-fobjc-exceptions', '-w', '-DDEPLOYMENT_TARGET_MACOSX=1', '-DU_SHOW_DRAFT_API=1',
          '-DU_SHOW_CPLUSPLUS_API=0', '-DINCLUDE_OBJC', '-DDISPATCH_SUPPORT=1', '-D__CONSTANT_CFSTRINGS__=1', '-D__CONSTANT_STRINGS__=1',
          '-DOBJC_OLD_DISPATCH_PROTOTYPES=1', '-Wno-error=int-conversion', '-Wno-error=incompatible-function-pointer-types',
          '-Wno-error=incompatible-pointer-types', '-DLOGICBRIDGE=1', '-DDARLING=1',
          '-D_dispatch_get_main_queue_port_4CF=_lb_dispatch_get_main_queue_mach_port_4CF']
    for i in [sh, dcf, dcf / 'include', df / 'include', df / 'include/Foundation', S / 'darling-cfnetwork/include',
              *(C / x / 'include' for x in ('CoreGraphics', 'QuartzCore', 'CoreText', 'AppKit', 'Onyx2D', 'CoreData', 'Cocoa')),
              df / 'src', S / 'foundation-icu/icuSources/include']:
        fl += ['-I', i]
    fl += ['-idirafter', S / 'darling/framework-include', '-idirafter', S / 'darling/framework-private-include',
           '-iframework', SDK / 'System/Library/Frameworks', '-iframework', dsdk / 'System/Library/Frameworks']
    return fl, dsdk


def cmake_list(d, *names):
    text = (d / 'CMakeLists.txt').read_text()
    out = []
    for n in names:
        out += [x for x in re.search(r'set\(%s(.*?)\)' % n, text, re.S).group(1).split() if x[0] not in '$#']
    return out


def core(part, out):
    """The jobs of the libraries that have flags of their own."""
    z = Path(ziglang.__file__).parent / 'lib'
    obj = lambda f: out / (str(f).replace('src/', '', 1).replace('/', '_').rsplit('.', 1)[0] + '.o')
    if part == 'libc++':
        fl = ['-target', 'x86_64-macos.12.0', '-O2', '-DNDEBUG', '-D_LIBCPP_PSTL_BACKEND_SERIAL', '-D_LIBUNWIND_IS_BAREMETAL',
              '-DLIBCXXABI_BAREMETAL', '-DLIBCXXABI_NON_DEMANGLING_TERMINATE', '-fno-stack-protector', '-fno-omit-frame-pointer',
              '-D_LIBUNWIND_IS_NATIVE_ONLY', '-D_LIBCPP_ABI_VERSION=1', '-D_LIBCPP_ABI_NAMESPACE=__1',
              '-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE', '-D_LIBCPP_DISABLE_AVAILABILITY', '-D_LIBCXXABI_BUILDING_LIBRARY',
              '-D_LIBCPP_BUILDING_LIBRARY', '-DLIBCXX_BUILDING_LIBCXXABI', '-I', z / 'libunwind/include']
        cx = ['-nostdinc++', '-std=c++23', '-D_LIBCPP_ENABLE_CXX17_REMOVED_UNEXPECTED_FUNCTIONS', '-I', z / 'libcxx/src',
              '-I', z / 'libcxxabi/include', '-I', z / 'libcxx/include']
        fs = [z / 'libunwind/src' / n for n in ('libunwind.cpp', 'UnwindLevel1.c', 'UnwindLevel1-gcc-ext.c', 'UnwindRegistersRestore.S', 'UnwindRegistersSave.S')]
        fs += [z / 'libcxxabi/src' / (n + '.cpp') for n in ('abort_message cxa_virtual cxa_exception cxa_exception_storage cxa_handlers '
               'cxa_default_handlers cxa_personality private_typeinfo stdlib_exception stdlib_stdexcept stdlib_typeinfo fallback_malloc '
               'cxa_guard cxa_aux_runtime cxa_demangle cxa_thread_atexit cxa_vector').split()]
        no = ('new.cpp', 'new_handler.cpp', 'exception.cpp', 'typeinfo.cpp')
        fs += [f for f in sorted((z / 'libcxx/src').rglob('*.cpp')) if f.name not in no and not {'pstl', 'support', 'experimental'} & set(f.parts)]
        return [(f, out, out / (str(f.relative_to(z)).replace('/', '_').rsplit('.', 1)[0] + '.o'), 'cc', fl + (cx if f.suffix == '.cpp' else [])) for f in fs]
    if part == 'objc4':
        r, sh = S / 'objc4/runtime', S / 'apple-shim'
        if not (sh / 'objc').exists():
            (sh / 'objc').symlink_to(r)
        base_ = ['-DLOGICBRIDGE=1', '-I', z / 'libunwind/include', '-target', 'x86_64-macos.12.0', '-O2', '-fPIC', '-fno-sanitize=all',
                 '-Wno-undef-prefix', '-Wno-everything', '-I', sh, '-I', '.', '-I', '..', '-include', sh / 'lb_objc_prefix.h',
                 '-DOBJC_IS_DEBUG_BUILD=0', '-fobjc-runtime=macosx-12.0', '-fno-objc-arc', '-fno-exceptions']
        cx = ['-std=gnu++20', '-x', 'objective-c++', '-fno-rtti']
        jobs = [(f.name, r, out / (f.stem + '.o'), 'c++' if f.suffix == '.mm' else 'cc', base_ + (cx if f.suffix == '.mm' else ['-x', 'objective-c']))
                for f in sorted(r.glob('*.m*')) if f.suffix in ('.m', '.mm')]
        jobs += [(f, r, out / (Path(f).stem + '.o'), 'cc', ['-target', 'x86_64-macos.12.0', '-x', 'assembler-with-cpp', '-DLOGICBRIDGE=1', '-I', '.', '-I', sh])
                 for f in ('Messengers.subproj/objc-msg-x86_64.s', 'objc-blocktramps-x86_64.s', 'objc-sel-table.s')]
        jobs += [(sh / 'lb_objc_support.cpp', r, out / 'lb_objc_support.o', 'c++', ['-target', 'x86_64-macos.12.0', '-O2', '-w'])]
        return jobs
    if part == 'libdispatch':
        d, k = S / 'corelibs-dispatch', H.parent / 'runtime/dispatch'
        fl = ['-target', 'x86_64-macos.12.0', '-O2', '-g0', '-fblocks', '-fno-exceptions', '-I', k, '-I', d, '-I', d / 'src', '-I', d / 'private',
              '-I', k / 'shim/sdk-extra', '-idirafter', k / 'shim/objc-headers', '-idirafter', S / 'objc4-headers', '-DHAVE_CONFIG_H', '-DLOGICBRIDGE=1',
              '-D__DISPATCH_BUILDING_DISPATCH__', '-DDISPATCH_USE_DTRACE=0', '-include', k / 'dispatch_prefix.h', '-Wno-unused-command-line-argument',
              '-Wno-deprecated-declarations']
        kh = S / 'objc4-headers/objc'
        kh.mkdir(parents=True, exist_ok=True)
        for h in ('objc.h', 'NSObject.h', 'runtime.h', 'message.h', 'objc-api.h', 'NSObjCRuntime.h'):
            (kh / h).write_bytes((S / 'objc4/runtime' / h).read_bytes())
        fs = ('allocator.c apply.c benchmark.c data.c init.c introspection.c io.c mach.c object.c once.c queue.c semaphore.c source.c time.c transform.c '
              'voucher.c shims.c event/event.c event/event_kevent.c shims/lock.c shims/yield.c event/workqueue.c data.m object.m').split()
        jobs = [(d / 'src' / f, d, out / (f.replace('/', '_') + '.o'), 'cc', fl + (['-fobjc-runtime=macosx-12.0'] if f.endswith('.m') else [])) for f in fs]
        return jobs + [(d / 'src/block.cpp', d, out / 'block.cpp.o', 'c++', [x for x in fl if x != '-fblocks'] + ['-fblocks', '-std=gnu++17', '-fno-rtti'])]
    if part == 'icu':
        s = S / 'foundation-icu/icuSources'
        fl = ['-target', 'x86_64-macos.12.0', '-O1', '-g0', '-std=gnu++17', *(x for i in ('include', 'common', 'i18n', 'io', 'include/_foundation_unicode') for x in ('-I', s / i)),
              '-DU_ATTRIBUTE_DEPRECATED=', '-DU_SHOW_CPLUSPLUS_API=1', '-DU_SHOW_INTERNAL_API=1', '-DU_STATIC_IMPLEMENTATION', '-DU_TIMEZONE=timezone',
              '-DU_TIMEZONE_PACKAGE="icutz44l"', '-DFORTIFY_SOURCE=2', '-DSTD_INSPIRED', '-DMAC_OS_X_VERSION_MIN_REQUIRED=101500', '-DU_HAVE_STRTOD_L=1',
              '-DU_HAVE_XLOCALE_H=1', '-DU_HAVE_STRING_VIEW=1', '-DU_DISABLE_RENAMING=1', '-DU_COMBINED_IMPLEMENTATION', '-DU_COMMON_IMPLEMENTATION',
              '-DU_I18N_IMPLEMENTATION', '-DU_IO_IMPLEMENTATION', '-DICU_DATA_DIR="/usr/share/icu/"', '-DUSE_PACKAGE_DATA=1', '-DAPPLE_ICU_CHANGES=1',
              '-DUCHAR_TYPE=char16_t', '-DU_PLATFORM_IS_DARWIN_BASED=0', '-Wno-deprecated-declarations', '-Wno-unused-command-line-argument']
        # The data (34 MB) is embedded instead of compiled: with little memory the compiler fails at it.
        data = bytearray()
        for i in range(4):
            data += bytes(int(x, 16) for x in re.findall(r'0x([0-9A-Fa-f]{1,2})\b', (s / f'common/icu_packaged_main_data.{i}.inc.h').read_text()))
        (out / 'icudt76.bin').write_bytes(data)
        (out / 'icudata.s').write_text('.section __TEXT,__const\n.globl _icudt76_dat\n.p2align 4\n_icudt76_dat:\n.incbin "%s"\n' % (out / 'icudt76.bin'))
        jobs = [(out / 'icudata.s', out, out / 'icudata.o', 'cc', ['-target', 'x86_64-macos.12.0'])]
        return jobs + [(f.relative_to(s), s, out / (str(f.relative_to(s)).replace('/', '_')[:-4] + '.o'), 'c++', fl) for u in ('common', 'i18n', 'io') for f in sorted((s / u).rglob('*.cpp')) if f.name != 'icu_packaged_data.cpp']
    fl, dsdk = cf_flags()
    if part == 'CoreFoundation':
        d = S / 'darling-corefoundation'
        pre = ['-include', S / 'dcf-shim/lb_dcf_prefix.h', '-include', d / 'CoreFoundation_Prefix.h', '-include', d / 'macros.h']
        fs = [f for f in cmake_list(d, 'cf_c_sources', 'cf_sources') if f != 'CFStubs.m']
        return [(f, d, out / (Path(f).stem + '.o'), 'cc', fl + ['-DCF_BUILDING_CF'] + ([] if f.endswith('.S') else pre + ['-x', 'objective-c'])) for f in fs]
    d = S / 'darling-foundation'
    dc = S / 'darling-corefoundation'
    pre = ['-include', S / 'dcf-shim/lb_dcf_prefix.h', '-include', dc / 'CoreFoundation_Prefix.h', '-include', dc / 'macros.h', '-include', d / 'src/lb_oslog_compat.h']
    fl += ['-idirafter', dsdk / 'usr/include', '-idirafter', dsdk / 'usr/include/libxml2', '-DNSBUILDINGFOUNDATION=1', '-I', d / 'include/Foundation', '-I', d / 'src']
    fs = [f for f in cmake_list(d, 'foundation_sources') if f.endswith(('.m', '.c', '.mm', '.S'))]
    fs += [] if 'src/lb_foundation_extra.m' in fs else ['src/lb_foundation_extra.m']
    return [(f, d, obj(f), 'cc', fl + ([] if f.endswith('.S') else pre) + (['-x', 'objective-c'] if f.endswith('.c') else [])) for f in fs]


bad = 0
for part in (sys.argv[2:] or ALL):
    if part in CORE:
        out = W / 'obj' / part
        out.mkdir(parents=True, exist_ok=True)
        jobs = core(part, out)
        with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count()) as pool:
            ok = sum(pool.map(raw, jobs))
        bad += len(jobs) - ok
        print(f'{part}: {ok} of {len(jobs)}', flush=True)
        continue
    d = root = S / 'UIFoundation' if part == 'UIFoundation' else C / part
    files = sources(part, root)
    inc = [d, root / 'include', root / 'private-include', S / 'extra', C / 'CoreGraphics/include', C / 'CoreAutoLayout',
           C / 'CoreText', C, C / 'Onyx2D/include', C / 'CoreAutoLayout/include', C / 'CoreText/include',
           C / 'QuartzCore/include', C / 'AppKit/include', C / 'AppKit/private-include', C / 'CoreData/include',
           S / 'darling-corefoundation/include', S / 'darling-foundation/include',
           S, W / '3p/include', W / '3p/include/freetype2', W / '3p/include/libpng18']
    flags = list(base)
    for i in inc:
        flags += ['-I', i]
    if part in ('CoreData', 'UIFoundation'):
        flags += ['-idirafter', S / 'sqlite-amal', '-idirafter', S / 'darling/src/include']
    if part == 'QuartzCore':     # Darling's whole IOSurface headers instead of the short ones in the SDK
        flags += ['-I', S / 'darling/src/frameworks/IOSurface/include', '-I', S / 'darling-metal/include',
                  '-I', S / 'darling-metal/private-include']
    use = [n for n in names if not (n.startswith('CoreGraphics') and part in ('Onyx2D', 'CoreGraphics', 'CoreData', 'CoreAutoLayout'))]
    if part == 'Onyx2D':
        use.append('fontconfig/fontconfig.h')
    for n in use:
        flags += ['-include', n]
    flags += ['-idirafter', S / 'r271-includes', '-idirafter', S / 'dcf-shim', '-idirafter', S / 'apple-shim',
              '-idirafter', S / 'foundation-icu/icuSources/include',
              '-idirafter', S / 'darling/src/startup/mldr/elfcalls']
    out = W / 'obj' / part
    out.mkdir(parents=True, exist_ok=True)
    jobs = [(part, d, f, out / (Path(f.replace('/', '_')).stem + '.o'), flags) for f in files]
    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count()) as pool:
        ok = sum(pool.map(compile_one, jobs))
    bad += len(jobs) - ok
    print(f'{part}: {ok} of {len(jobs)}', flush=True)
sys.exit(bool(bad))
