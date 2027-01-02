"""Runs the setup silently on the test packages, in a folder of its own: run.py <setup.exe> <packages>. Nothing outside that folder is touched (--no-shell)."""
import hashlib, json, os, shutil, subprocess, sys, tempfile, time
exe, pk = [os.path.abspath(a) for a in sys.argv[1:3]]; top = tempfile.mkdtemp(prefix='lbrun-'); want = json.load(open(pk + r'\expected.json', encoding='utf-8')); bad = 0
L = lambda p: p if p.startswith("\\\\?\\") else "\\\\?\\" + p
def name(p): return '\\'.join(''.join(chr(0xF000 + ord(c)) if c in ':*?"<>|\\' else c for c in x) for x in p.split('/'))
def tree(): return sorted(d for d in os.listdir(top))
def call(*a): log = top + r'\log.txt'; t = time.time(); r = subprocess.run([exe, *a, '--no-shell', '--log', log]).returncode; return r, open(log, encoding='utf-8').read().strip(), time.time() - t
def check(title, good, text=''):
	global bad; bad += not good; print('ok  ' if good else 'BAD ', title, '|', text.replace('\n', ' / ')[:330])
def install(src, *more): return call('--install', src, '--target', top + r'\Programs\Logic Pro', '--data', top + r'\Data', '--music', top + r'\Music\Logic', *more)
def whole():
	app = top + r'\Programs\Logic Pro\Logic Pro.app'; miss = [n for n, h in want['files'].items() if not os.path.isfile(L(app + '\\' + name(n))) or hashlib.sha256(open(L(app + '\\' + name(n)), 'rb').read()).hexdigest() != h]
	links = [n for n, t in want['links'].items() if not os.path.samefile(L(app + '\\' + name(n)), L(os.path.normpath(app + '\\' + name(n.rpartition('/')[0]) + '\\' + t.replace('/', '\\')))) ]; return not miss and not links, str((miss + links)[:4])
def stamp(p): return sorted((os.path.join(a, f), os.stat(L(os.path.join(a, f))).st_mtime_ns, os.stat(L(os.path.join(a, f))).st_size) for a, _, fs in os.walk(L(p)) for f in fs) if os.path.isdir(p) else os.stat(p).st_mtime_ns
os.makedirs(top, exist_ok=True)
for src in ['good.dmg', 'raw.img', 'with image', 'folder', r'folder\Downloads\some folder\Logic Pro.app', 'stick']:
	before = stamp(pk + '\\' + src); r, t, s = install(pk + '\\' + src); ok, why = whole() if r == 0 else (False, ''); check('installs ' + src, r == 0 and ok and not [d for d in os.listdir(top + r'\Programs') if d != 'Logic Pro'], f'{s:.1f} s {t} {why}'); check('  source untouched', before == stamp(pk + '\\' + src))
own = top + r'\Programs\Logic Pro\Logic Pro.app'
made = t
for again in (1, 2): r, t, s = install(own); ok, why = whole() if r == 0 else (False, ''); check(f'an update takes the Logic Pro that is installed ({again})', r == 0 and ok and os.listdir(top + r'\Programs') == ['Logic Pro'], f'{s:.1f} s {t} {why}')
r, t, s = install(own, '--stop-at', '60'); check('a cancelled update changes nothing', r == 15 and whole()[0] and os.listdir(top + r'\Programs') == ['Logic Pro'], t); t = made
root = top + r'\Programs\Logic Pro\Runtime'; P = root + r'\prefix-objc4'; lines = [l.split('\t') for l in open(root + r'\links.txt', encoding='utf-8').read().split('\n') if l]
check('links of the runtime', len(lines) >= 50 and all(os.path.samefile(L(root + '\\' + a), L(root + '\\' + b)) for a, b in lines), str(len(lines))); check('shaders and icons made on this computer', 'shaders 1 icons 1' in t and any(f.endswith('.hlsl') for _, _, fs in os.walk(root + r'\metal') for f in fs) and os.path.isfile(root + r'\icons\app.ico') and open(root + r'\icons\project.ico', 'rb').read(4) == b'\0\0\1\0', t)
check('the helper is gone again', not os.path.exists(root + r'\tools')); user = [l for l in open(root + r'\installed.txt').read().split('\n') if l.startswith('user=')][0][5:]
song = top + r'\Music\Logic\My song.logicx'; os.makedirs(song, exist_ok=True); open(song + r'\a', 'w').write('mine'); check('projects seen from inside', os.path.isfile(root + rf'\prefix-objc4\Users\{user}\Music\Logic\My song.logicx\a'))
mark = stamp(top + r'\Programs')
for src, code in [('incomplete', 12), ('incomplete.img', 12), ('altered', 12), ('other app', 11), ('old version', 13), ('no app', 11), ('broken.dmg', 11), ('cut.dmg', (11, 12, 18)), ('nothing here', 18)]: r, t, s = install(pk + '\\' + src); check('refuses ' + src, r == code or isinstance(code, tuple) and r in code, f'{r} {t}'); 
for at in ('0', '40', '99'):
	for src in ('good.dmg', 'folder'): r, t, s = install(pk + '\\' + src, '--stop-at', at); check(f'cancel at {at} {src}', r == 15 and os.listdir(top + r'\Programs') == ['Logic Pro'], f'{r} {t}')
check('the old installation is still the same', mark == stamp(top + r'\Programs') and whole()[0])
h = open(top + r'\Programs\Logic Pro\Logic Pro.exe', 'rb'); r, t, s = install(pk + r'\good.dmg'); h.close(); check('while open for reading', r in (0, 16), f'{r} {t}')
deep = top + '\\' + 'a' * 30 + '\\' + 'b' * 30 + r'\Logic Pro'; r, t, s = call('--install', pk + r'\good.dmg', '--target', deep, '--data', top + r'\Data', '--music', top + r'\Music\Logic'); check('refuses a place that is too deep', r == 19 and not os.path.exists(deep), t)
r, t, s = call('--install', pk + r'\good.dmg', '--target', r'\\localhost\nowhere\Logic Pro', '--data', top + r'\Data', '--music', top + r'\Music\Logic'); check('refuses a drive without links of folders, before it copies', r == 20 and s < 20, t)
alien = top + r'\alien'; os.makedirs(alien, exist_ok=True); open(alien + r'\letter.txt', 'w').write('x'); r, t, s = call('--install', pk + r'\good.dmg', '--target', alien, '--data', top + r'\Data', '--music', top + r'\Music\Logic'); check("does not replace somebody's folder", r == 17 and os.listdir(alien) == ['letter.txt'], t); r, t, s = call('--uninstall', alien); check('does not remove it', r != 0 and os.listdir(alien) == ['letter.txt'], t)
data = top + r'\Data'; inner = data + rf'\Users\{user}\Library\lost\Found.logicx'; os.makedirs(inner); open(inner + r'\a', 'w').write('found'); open(data + rf'\Users\{user}\Library\Preferences\x.plist', 'w').write('x'); target = top + r'\Programs\Logic Pro'
def leave(*a): log = top + r'\log.txt'; r = subprocess.run([remover, '--from', target, '--uninstall', target, '--no-shell', '--log', log, *a]).returncode; return r, open(log, encoding='utf-8').read().strip()
remover = top + r'\Uninstall copy.exe'; shutil.copyfile(target + r'\Runtime\Uninstall.exe', remover)
r, t = leave('--keep'); check('removes the program, keeps sounds and settings', r == 0 and os.listdir(top + r'\Programs') == [] and os.path.isfile(data + rf'\Users\{user}\Library\Preferences\x.plist'), t)
r, t, s = install(pk + r'\good.dmg'); check('installs again beside them', r == 0 and os.path.isfile(data + rf'\Users\{user}\Library\Preferences\x.plist'), t)
r, t = leave(); check('removes everything', r == 0 and os.listdir(top + r'\Programs') == [] and not os.path.exists(data), t); check('projects stay, a lost one is brought to them', open(song + r'\a').read() == 'mine' and open(top + r'\Music\Logic\Found.logicx\a').read() == 'found')
shutil.rmtree(top, ignore_errors=True); print('ALL GREEN' if not bad else f'{bad} BAD')
