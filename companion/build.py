"""R533 companion candidate: the R525 companion (r525/frame-clock, E5C445CE), relinked from its own objects, plus layer_kvc.o
(key-value coding of a layer's CF-typed properties, see layer_kvc.m). The unchanged relink (reference/) must reproduce
the R525 companion byte for byte. Only the new unit's exports/imports/dependencies may differ. Nothing in a prefix is written."""
from pathlib import Path
import hashlib, os, subprocess, json, shutil

here = Path(__file__).resolve().parent
work = here.parents[1]
root = work.parent
repo = root / 'outputs' / 'LogicBridge'
fc = work / 'r525' / 'frame-clock'
base = work / 'r289' / 'build'
sdk = work / 'LBMacSDK'
src = work / 'r122' / 'src' / 'darling-cocotron'
fw = repo / 'prefix-objc4' / 'System' / 'Library' / 'Frameworks'
pf = repo / 'prefix-objc4' / 'System' / 'Library' / 'PrivateFrameworks'
zig = work / 'zig/ziglang/zig.exe'
name = 'liblbappkitcompat.dylib'
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest().upper()
assert sha(fc / name) == 'E5C445CE8E57109835ADB84F3AA776A976C56EC7BC532CD93F0280E3DD2210D2'
env = dict(os.environ, ZIG_LOCAL_CACHE_DIR=str(here / 'zig-local'), ZIG_GLOBAL_CACHE_DIR=str(here / 'zig-global'), TEMP=str(here), TMP=str(here))
objects = [base / 'lb_appkit_compat.o', base / 'lb_menu_event.o'] + [fc / (u + '.o') for u in ('presentation', 'frame_clock', 'frame_stats', 'hi_display', 'frame_timeline')]
libs = [base / 'libobjc.dylib', base / 'libCoreGraphics.dylib', '-F', fw, '-F', pf, '-framework', 'Foundation',
        '-framework', 'CoreFoundation', '-framework', 'QuartzCore', '-Wl,-install_name,/usr/lib/' + name]

def link(where, extra, first=()):
    where.mkdir(exist_ok=True)
    subprocess.run([str(x) for x in [zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-O2', '-g0', '-dynamiclib',
                    '-o', name, *first, *objects, *extra, *libs]], cwd=where, env=env, check=True)
    return where / name

flags = ['-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks',
         '-O2', '-g0', '-U_FORTIFY_SOURCE', '-D_FORTIFY_SOURCE=0', '-fobjc-exceptions', '-fvisibility=hidden', '-Wno-nullability-completeness']
UNITS = ('file_wrapper', 'layer_hit', 'number_fields', 'font_panel', 'retain_watch', 'delayed_perform', 'kvo_dealloc', 'thread_detach', 'nib_unbind', 'source_separation', 'url_task', 'user_notes', 'pack_leftovers', 'mastering_swap', 'notifications', 'dictionary_values', 'reported_exceptions', 'named_filters', 'quick_open', 'ivar_values', 'layer_kvc', 'text_layer', 'layer_mask', 'layer_shape', 'dump_tree', 'layer_same', 'font_metrics', 'trace_requests', 'layer_layout', 'trace_methods', 'pointer', 'trace_stalls', 'display_pass', 'drag_steps', 'layer_image', 'fast_render', 'fast_fill', 'text_bounds', 'font_family', 'font_tracking', 'screen_fonts', 'pair_kerning', 'wheel_test', 'fast_cache', 'field_editor', 'animation_walk', 'animation_values', 'font_cache', 'popup_click', 'wheel_window', 'missing_methods', 'startup', 'pan_begin', 'font_crisp', 'cell_track', 'glyph_clip', 'method_look', 'image_names', 'clip_mask', 'image_space', 'text_units', 'missing_symbols', 'persistent_document', 'nib_formatter', 'item_provider', 'text_tabs', 'label_insets', 'nib_spacing', 'preferences', 'file_panels', 'text_compose', 'window_list', 'metal_layer', 'tint_layer', 'blend_simd', 'layer_tree', 'raster_pool', 'toolbar_select', 'scroller_wait', 'system_shell', 'filled_methods', 'windows_words', 'windows_menu', 'flow_layout', 'effect_view', 'big_data', 'slow_watch', 'chroma_glow', 'language', 'nib_texts', 'open_later', 'image_later', 'frame_heights', 'web_page', 'first_start', 'sound_language', 'header_width', 'bitmap_context', 'system_weights', 'archived_bytes', 'missing_drawing', 'drawing_state')
# fast_render.m uses the QuartzCore headers of the tree, with the flags presentation.m was compiled with (r525/frame-clock/build.py)
quartz = ['-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-iframework', sdk / 'System/Library/Frameworks', '-fblocks',
          '-fconstant-cfstrings', '-fexceptions', '-fobjc-exceptions', '-fvisibility=hidden', '-O2', '-g0', '-U_FORTIFY_SOURCE', '-D_FORTIFY_SOURCE=0', '-DLOGICBRIDGE=1', '-DDARLING=1',
          '-DOBJC_OLD_DISPATCH_PROTOTYPES=1', '-DDEPLOYMENT_TARGET_MACOSX=1', '-D__CONSTANT_CFSTRINGS__=1']
for path in [src / 'CoreGraphics/include', src / 'QuartzCore', src / 'QuartzCore/include', src / 'CoreText', work / 'appkit-build-3juw9mu_/include', src, src / 'Onyx2D/include', src / 'CoreText/include']:
    quartz.extend(['-I', path])
for header in ['math.h', 'stdlib.h', 'CoreFoundation/CoreFoundation.h', 'Foundation/Foundation.h']: quartz.extend(['-include', header])
quartz += ['-idirafter', work / 'r271/includes', '-idirafter', work / 'apple/shim', '-Wno-nullability-completeness', '-Wno-deprecated-objc-pointer-introspection', '-Wno-missing-selector-name']
for unit in UNITS:
    subprocess.run([str(x) for x in [zig, 'cc', *(quartz if unit in ('fast_render', 'metal_layer', 'animation_values') else flags), '-x', 'objective-c', '-c', here / (unit + '.m'), '-o', here / (unit + '.o')]], cwd=here, env=env, check=True)
reference = link(here / 'reference', [])
assert sha(reference) == sha(fc / name), ('reference relink differs', sha(reference))
# R563: the first unit of the companion with its scale for images of drawing handlers. (The same flags make the pinned object from the unchanged source.)
subprocess.run([str(x) for x in [zig, 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-O2', '-g0', '-c', here / 'lb_appkit_compat.c', '-o', here / 'lb_appkit_compat.o']], cwd=here, env=env, check=True)
objects[0] = here / 'lb_appkit_compat.o'
# R578: the companion's presentation layers of large trees (r525/frame-clock/presentation.m before)
subprocess.run([str(x) for x in [zig, 'cc', *quartz, '-I', fc, '-x', 'objective-c', '-c', here / 'presentation.m', '-o', here / 'presentation.o']], cwd=here, env=env, check=True)
objects[2] = here / 'presentation.o'
# The constructors of these two run first. presentation.o hooks what fast_render.o hooked and then calls it. lb_appkit_compat.o hooks -clipToState:
# as well (it leaves out a clip that is there already) and has to be outside of clip_mask.o: the other way round a clip came back wrong.
candidate = link(here / 'candidate', [here / (u + '.o') for u in UNITS if u not in ('fast_render', 'clip_mask')], [here / 'clip_mask.o', here / 'fast_render.o'])
shutil.copyfile(candidate, here / name)

def symbols(path, kind):
    return {l.split()[-1] for l in subprocess.check_output(['llvm-nm', kind, str(path)]).decode(errors='replace').splitlines() if l.strip()}
def deps(path):
    lines = subprocess.check_output(['llvm-objdump', '--macho', '--dylibs-used', str(path)]).decode(errors='replace').splitlines()
    return sorted(l.strip().split(' (compatibility')[0] for l in lines[1:] if l.strip())
report = {'reference': sha(reference), 'candidate': sha(here / name), **{u + '.m': sha(here / (u + '.m')) for u in UNITS}, **{u + '.o': sha(here / (u + '.o')) for u in UNITS},
          'exports_added': sorted(symbols(candidate, '-gU') - symbols(reference, '-gU')),
          'imports_added': sorted(symbols(candidate, '-gu') - symbols(reference, '-gu')),
          'deps_same': deps(candidate) == deps(reference)}
import re
supplied = (Path(__file__).parent / 'missing_symbols.m').read_text(encoding='utf-8')   # (what other frameworks' clients look for: the host's loader takes it from here)
supplied = ['_' + n for n in re.findall(r'(?:TEXT|SELF)\((\w+)[,)]', supplied) if n != 'name'] + ['_GetProcessInformation'] + re.findall(r'__asm__\("([^"]+)"\)', supplied) + ['_OBJC_%s_$_%s' % (k, c) for k in ('CLASS', 'METACLASS') for c in ('CAMetalLayer', 'MPSImageGaussianBlur')] + ['_MPSSupportsMTLDevice'] # metal_layer.m
assert sorted(report['exports_added']) == sorted(['_OBJC_CLASS_$_UNUserNotificationCenter', '_OBJC_METACLASS_$_UNUserNotificationCenter', '_LBClipsLargerContents', '_LBDragPassMade', '_LBInEventLoopDisplay', '_LBInEventLoopFrame', '_LBPictureGeneration', '_LBPlaceLayer', '_LBWindowPlainGiven', '_LBWindowPlainPart'] + supplied) and report['deps_same'], (set(report['exports_added']) ^ set(supplied), report)
(here / 'manifest.json').write_text(json.dumps(report, indent=1) + '\n')
print(json.dumps(report, indent=1))
