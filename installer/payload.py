"""payload.py <installed version> <starter.exe> <Uninstall.exe> <out> [bin=<other LogicPro.exe>] [companion=<other liblbappkitcompat.dylib>] [coredata=<other CoreData>] [scan=<other lbvst3scan.exe>] [appkit=<other AppKit>] [swiftui=<other SwiftUI>] [accelerate=<other Accelerate>] [corefoundation=<other CoreFoundation>]: the Windows part of the setup as a folder and as windows.7z, from a version that runs here.
Left out: everything of Apple's (fonts, symbols), the user's folders, tests, older copies beside the libraries. The list of what was taken is contents.txt."""
import collections, glob, hashlib, os, re, shutil, subprocess, sys
base, starter, remover, out = [os.path.abspath(a) for a in sys.argv[1:5]]; other = dict(a.split('=', 1) for a in sys.argv[5:]); here = os.path.dirname(os.path.abspath(__file__)); quellen = os.path.dirname(here); runtime = os.path.dirname(quellen); work = os.path.dirname(base)
L = lambda p: p if p.startswith('\\\\?\\') else '\\\\?\\' + p
tree = out + r'\tree'; assert not os.path.exists(tree), 'the folder must be new: ' + tree; R = tree + r'\Runtime'; P = R + r'\prefix-objc4'
def put(source, target): os.makedirs(L(os.path.dirname(target)), exist_ok=True); shutil.copyfile(L(source), L(target))
prefix = base + r'\prefix-objc4'; drop = re.compile(r'(\.prev|\.pre-swiftoverlay|\.exports\.txt|\.tmp|\.orig|\.bak|\.3sratm|\.h4q4m7|\.3fbjkw|\.g7wrad)$|^\.gitignore|^font-probe\.png$|^\.DS_Store$', re.I)
links, files, bases = [], [], []; left = collections.Counter()
for a, ds, fs in os.walk(prefix):
	rel = os.path.relpath(a, prefix)
	for d in list(ds):
		p = a + '\\' + d
		if os.path.isjunction(p) or os.path.islink(p): t = os.readlink(p).replace('\\\\?\\', ''); assert t.lower().startswith(prefix.lower() + '\\'), t; links.append((os.path.relpath(p, base), os.path.relpath(t, base))); ds.remove(d)
	if rel == '.': ds.remove('Users')
	if rel == r'private\var\cache' : ds[:] = [d for d in ds if d != 'fontconfig']
	os.makedirs(L(os.path.normpath(P + '\\' + rel)), exist_ok=True)
	if rel.lower().startswith('library\\') and rel.lower() != r'library\fonts': left['put there by plug-ins'] += sum(len(x) for _, _, x in os.walk(a)); ds.clear(); continue # (the only things of ours in it are fonts)
	for f in fs:
		p = os.path.normpath(rel + '\\' + f)
		if drop.search(f): left['old or temporary'] += 1; continue
		if rel.lower() == r'library\fonts' and not f.startswith('LB'): left['fonts of Apple'] += 1; continue
		(bases if f.endswith('.lbbase') else files).append(p)
os.makedirs(P + r'\Users', exist_ok=True); os.rmdir(P + r'\Users') # (the setup links it to the user's own)
heads = {}
# (compilers write the folder of the sources into libraries: the builder's name in it gives way to another word of the same length)
who = os.environ['USERNAME'].encode(); word = (b'build' * 9)[:len(who)]; clean = lambda b: re.sub(rb'(?i)(C:[\\/]+Users[\\/]+)' + re.escape(who) + rb'(?=[\\/])', lambda m: m[1] + word, b)
for p in files:
	b = open(L(prefix + '\\' + p), 'rb').read(); c = clean(b); assert len(c) == len(b); os.makedirs(L(os.path.dirname(P + '\\' + p)), exist_ok=True); open(L(P + '\\' + p), 'wb').write(c)
	if b[:4] == b'\xcf\xfa\xed\xfe': heads[p] = b
for p in bases: # the first version of a library that a newer one still loads by name
	if any(os.path.basename(p).encode() in b for b in heads.values()): put(prefix + '\\' + p, P + '\\' + p)
	else: left['unused base'] += 1
# fonts: own stand-ins that answer to the names of the system font
fonts = sorted(f for f in os.listdir(work + r'\setup\fonts2') if f.endswith('.ttf')); rules = ''
for f in fonts:
	put(work + r'\setup\fonts2' + '\\' + f, P + r'\Library\Fonts' + '\\' + f); n = f[:-4]; o = n.replace('LBSystemText', 'SFProText').replace('LBSystemDisplay', 'SFProDisplay')
	rules += f'  <match target="scan"><test name="postscriptname"><string>{n}</string></test><edit name="postscriptname" mode="append"><string>{o}</string></edit></match>\n'
for own, names in (('LB System Text', ('SF Pro Text', 'SF Pro')), ('LB System Display', ('SF Pro Display',))): rules += f'  <match target="scan"><test name="family"><string>{own}</string></test><edit name="family" mode="append">' + ''.join(f'<string>{x}</string>' for x in names) + '</edit></match>\n'
put(work + r'\setup\fonts2\LBSymbols.otf', P + r'\Library\Fonts\LBSymbols.otf') # free drawings at the places of the system symbols (schriften/mksymbols.py)
conf = P + r'\private\etc\fonts\fonts.conf'; s = open(conf, encoding='utf-8').read(); assert s.count('  <alias><family>Times</family>') == 1
open(conf, 'w', encoding='utf-8', newline='\n').write(s.replace('  <alias><family>Times</family>', '  <!-- The system font of macOS is not part of this program: Inter in its measures (schriften/mksystem.py) stands in for it. -->\n' + rules + '  <alias><family>Times</family>', 1))
# programs
put(starter, tree + r'\Logic Pro.exe'); put(remover, R + r'\Uninstall.exe'); put(work + r'\r579\manager\out\LogicBridge Manager.exe', tree + r'\LogicBridge Manager.exe'); put(work + r'\r579\manager\probe\build\aucheck', R + r'\bin\aucheck'); put(other.get('bin', base + r'\bin\LogicPro.exe'), R + r'\bin\LogicPro.exe')
if 'companion' in other: put(other['companion'], P + r'\usr\lib\liblbappkitcompat.dylib')
if 'coredata' in other: open(L(P + r'\System\Library\Frameworks\CoreData.framework\Versions\A\CoreData'), 'wb').write(clean(open(other['coredata'], 'rb').read()))
for key, places in (('appkit', ('AppKit', r'Versions\C\AppKit')), ('swiftui', ('SwiftUI', r'Versions\A\SwiftUI')), ('accelerate', ('Accelerate', r'Versions\A\Accelerate')), ('corefoundation', ('CoreFoundation', r'Versions\A\CoreFoundation'))):
	for place in places if key in other else ():
		at = P + '\\System\\Library\\Frameworks\\' + {'appkit': 'AppKit', 'swiftui': 'SwiftUI', 'accelerate': 'Accelerate', 'corefoundation': 'CoreFoundation'}[key] + '.framework\\' + place; assert os.path.isfile(L(at)), at; open(L(at), 'wb').write(clean(open(other[key], 'rb').read()))
put(other.get('scan', base + r'\bin\lbvst3scan.exe'), R + r'\bin\lbvst3scan.exe'); put(base + r'\bin\lbaudioscan.exe', R + r'\bin\lbaudioscan.exe')
# Microsoft's C++ runtime, which a freshly set up Windows does not have (starter/logic_start.cpp, cppRuntime, puts it in its place when it is needed)
vc = sorted(glob.glob(r'C:\Program Files\Microsoft Visual Studio\*\*\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT'), key=lambda p: [int(n) for n in re.search(r'MSVC\\([\d.]+)', p)[1].split('.')])[-1]
for f in ('concrt140', 'msvcp140', 'msvcp140_1', 'msvcp140_2', 'msvcp140_atomic_wait', 'msvcp140_codecvt_ids', 'vcruntime140', 'vcruntime140_1'): put(vc + '\\' + f + '.dll', R + '\\vc\\' + f + '.dll')
# the helper that makes the shaders and the icons from the user's Logic, with the few parts of Python it needs
T = R + r'\tools'; os.makedirs(T); pyllvm = work + r'\tools\py-llvm'
for f in (here + r'\prepare.py', runtime + r'\tools\air2hlsl.py'): put(f, T + '\\' + os.path.basename(f))
probe = "import sys; sys.path.insert(0, r'%s'); import argparse, copy, hashlib, json, os, pathlib, plistlib, re, runpy, shutil, site, struct, subprocess, traceback, uuid, encodings.utf_8, encodings.cp1252, encodings.cp437, encodings.cp850, encodings.latin_1, encodings.ascii, encodings.mbcs, encodings.utf_16, encodings.utf_16_be, encodings.utf_16_le, encodings.utf_32, encodings.utf_32_be, encodings.utf_32_le, encodings.utf_8_sig, encodings.mac_roman, encodings.unicode_escape, encodings.raw_unicode_escape, xml.parsers.expat, importlib.resources, importlib.metadata, concurrent.futures, ctypes.util, platform, inspect; import llvmlite.binding as l; l.parse_assembly('define void @f() { ret void }').as_bitcode(); plistlib.loads(plistlib.dumps({'a': 1})); print('\\n'.join(sorted({m.__file__ for m in list(sys.modules.values()) if getattr(m, '__file__', None)})))" % pyllvm
home = sys.base_prefix; mods = subprocess.run([sys.executable, '-I', '-B', '-c', probe], capture_output=True, text=True, check=True).stdout.split('\n')
for m in filter(None, mods):
	m = os.path.abspath(m); m = m[:-1] if m.endswith('.pyc') else m
	if m.lower().startswith(pyllvm.lower()): continue
	put(m, T + '\\' + os.path.relpath(m, home))
for f in os.listdir(home): 
	if f.lower() in ('python.exe', 'python3.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') or re.fullmatch(r'python3\d+\.dll', f.lower()): put(home + '\\' + f, T + '\\' + f)
for f in os.listdir(home + r'\DLLs'):
	if f.lower() in ('_ctypes.pyd', 'pyexpat.pyd', '_uuid.pyd') or f.lower().startswith('libffi'): put(home + '\\DLLs\\' + f, T + '\\DLLs\\' + f)
for a, ds, fs in os.walk(pyllvm):
	ds[:] = [d for d in ds if d not in ('__pycache__', 'tests')]
	for f in fs: put(a + '\\' + f, T + r'\Lib\site-packages' + '\\' + os.path.relpath(a + '\\' + f, pyllvm))
# licences
lic = R + r'\licences'
for s_, n in ((runtime + r'\LICENSE-darling-GPL-3.0.txt', 'Darling-GPL-3.0.txt'), (runtime + r'\LICENCE-pcre.txt', 'PCRE.txt'), (r'C:\Program Files\7-Zip\License.txt', '7-Zip.txt'), (home + r'\LICENSE.txt', 'Python.txt'), (pyllvm + r'\llvmlite-0.50.0.dist-info\licenses\LICENSE', 'llvmlite.txt'), (pyllvm + r'\llvmlite-0.50.0.dist-info\licenses\LICENSE.thirdparty', 'llvmlite-thirdparty.txt'), *((quellen + '\\schriften\\' + f, f[:-3] + '.txt') for f in os.listdir(quellen + r'\schriften') if f.startswith(('OFL-', 'MIT-')))): put(s_, lic + '\\' + n)
open(R + r'\links.txt', 'w', encoding='utf-8', newline='\n').write(''.join(f'{a}\t{b}\n' for a, b in sorted(links)))
# where the parts were built is nobody's business: the folders of the sources give way to others of the same length
place = re.compile(rb'(?i)/sessions/rcw-\w+|[A-Z]:[\\/]+Users[\\/]+\w+[\\/]+Documents[\\/]+Codex[\\/]+[\d-]+[\\/]+project-[\w-]+|(?<=/)mnt/project-logicbridge[\w-]*|project-logicbridge-native[\w-]*')
def elsewhere(m): b = m[0]; head = b[:3] + b'src' if b[1:2] == b':' else b'/src' if b[:1] == b'/' else b'src'; return head + b'_' * (len(b) - len(head))
for a, _, fs in os.walk(L(tree)):
	for f in fs:
		b = open(a + '\\' + f, 'rb').read(); c = place.sub(elsewhere, b)
		if c != b: assert len(c) == len(b); open(a + '\\' + f, 'wb').write(c)
# a last look: nothing of Apple's, no trace of the builder
user = os.environ['USERNAME'].lower().encode(); bad, traces, total, lines = [], [], 0, []
for a, _, fs in os.walk(L(tree)):
	for f in fs:
		b = open(a + '\\' + f, 'rb').read(); r = os.path.relpath(a + '\\' + f, L(tree)); total += len(b); lines.append(f'{hashlib.sha256(b).hexdigest()} {len(b)} {r}\n')
		if b'Apple Inc. All rights reserved' in b or 'Apple Inc.'.encode('utf-16-be') in b or b'Developer ID Application' in b or b'Apple Mac OS Application Signing' in b: bad.append(r)
		if re.search(rb'(?i)rcw-0|[\\/]codex[\\/]|project-logicbridge', b) or re.search(rb'(?i)users[\\/]+' + re.escape(user), b) or re.search('users\\\\'.encode('utf-16-le') + re.escape(user.decode().encode('utf-16-le')), b.lower()): traces.append(r)
open(out + r'\contents.txt', 'w', encoding='utf-8').writelines(sorted(lines)); print(len(lines), 'files', total >> 20, 'MB,', len(links), 'links; left out', dict(left)); print("Apple's:", bad); print('traces of the builder:', len(traces), traces[:40])
target = out + r'\windows.7z'; subprocess.run([r'C:\Program Files\7-Zip\7z.exe', 'a', '-t7z', '-mx=7', '-m0=lzma2', '-mmt=8', '-bso0', '-bsp0', target, '*'], cwd=tree, check=True); print('windows.7z', os.path.getsize(target) >> 20, 'MB')
