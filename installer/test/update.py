"""The update from the click in the manager to the new program, on a desktop nobody sees: update.py <setup.exe> <packages> <manager of "build.ps1 test">
Looks at the real newest release on GitHub and loads it; then the given setup goes on, because it knows --update. Folders and registry are apart (LB_TEST_SHELL)."""
import ctypes, hashlib, json, os, shutil, subprocess, sys, tempfile, time
from ctypes import wintypes as w
here = os.path.dirname(os.path.abspath(__file__)); src = open(here + r'\start.py', encoding='utf-8').read(); exe, pk, man = [os.path.abspath(a) for a in sys.argv[1:4]]; bad = 0
top = tempfile.mkdtemp(prefix='lbupd-'); box = top + r'\Windows'; os.makedirs(box); k = ctypes.WinDLL('kernel32', use_last_error=True); u = ctypes.WinDLL('user32', use_last_error=True)
u.SetProcessDpiAwarenessContext.argtypes = [ctypes.c_void_p]; u.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4)); exec(src[src.index('env = {'):src.index('r = subprocess.run([exe')]) # (its helpers: check, start, end, text)
u.SetThreadDesktop.argtypes = [w.HANDLE]; u.SetThreadDesktop(desktop); u.FindWindowW.restype = w.HWND; u.FindWindowW.argtypes = [w.LPCWSTR, w.LPCWSTR]; u.PostMessageW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM]; u.GetDpiForWindow.argtypes = [w.HWND]; u.GetClientRect.argtypes = [w.HWND, ctypes.POINTER(w.RECT)]
to, data = box + r'\Local\Programs\Logic Pro', box + r'\Local\Logic Pro'; own = to + r'\LogicBridge Manager.exe'; loaded = os.environ['TEMP'] + r'\LogicBridge-Update'; want = json.load(open(pk + r'\expected.json', encoding='utf-8'))
md = lambda p: hashlib.sha256(open(p, 'rb').read()).hexdigest() if os.path.isfile(p) else ''
def window(name, seconds=20):
	for _ in range(int(seconds * 10)):
		if h := u.FindWindowW(name, None): return h
		time.sleep(.1)
def gone(name, seconds=20):
	for _ in range(int(seconds * 10)):
		if not u.FindWindowW(name, None): return True
		time.sleep(.1)
def click(h, x, y):
	r = w.RECT(); u.GetClientRect(h, ctypes.byref(r)); s = u.GetDpiForWindow(h) / 96; rim = (r.right - 1080 * s) / 2; at = int(x * s + rim) | int(y * s + rim) << 16
	for m, b in ((0x200, 0), (0x201, 1), (0x202, 0)): u.PostMessageW(h, m, b, at)
	time.sleep(.4)
def state(h): # page, busy, news, newest, told (the manager for tests writes it)
	u.SendMessageW(h, 0x8009, 0, 0); return dict((l + ' ').split(' ', 1) for l in text(data + r'\state.txt').splitlines())
def until(h, seconds=40, **want): # waits for this state
	for _ in range(int(seconds * 5)):
		have = {a: b.strip() for a, b in state(h).items()}
		if all(have.get(a) == b for a, b in want.items()): break
		time.sleep(.2)
	return have
def manager(**more): # opens it at its settings, once it has looked
	for n in ('LB_MANAGER_ASK', 'LB_MANAGER_SUM'): env.pop(n, None)
	env.update(LB_MANAGER_VERSION='0.583', LB_MANAGER_SETUP=exe, **more); p = start(f'"{own}"', to); h = window('LogicBridgeManager'); until(h, 60, busy='0', news=more and 'LB_MANAGER_ASK' in more and '0' or '3'); click(h, 640, 27); return p, h
def close(p, h): u.PostMessageW(h, 0x10, 0, 0); return end(p, 15)
u.SendMessageW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM]; seen = os.environ['LOCALAPPDATA'] + r'\LogicBridge\vst3-v1.txt' # (checking every plug-in of this computer is a matter of minutes and tested elsewhere)
GET = (150, 332); WAS = os.path.isdir(loaded)
r = subprocess.run([exe, '--install', pk + r'\good.dmg', '--log', top + r'\log.txt', '--language', 'fr'], env=env).returncode; check('installs', r == 0, text(top + r'\log.txt'))
shutil.copyfile(man, own); [os.path.isfile(seen) and shutil.copyfile(seen, data + r'\vst3-v1.txt')]; first = os.stat(to + r'\Runtime\installed.txt').st_ctime_ns; os.remove(box + r'\Desktop\Logic Pro.lnk')

p, h = manager(LB_MANAGER_ASK='https://127.0.0.1:9/latest'); first_look = state(h); click(h, 150, 232); st = until(h, 30, news='4'); check('without an answer: silent at the start, said after a click', first_look['news'].strip() == '0' and st['news'] == '4' and st['page'] == '2', (first_look, st)); check('closes', close(p, h) == 0)
p, h = manager(LB_MANAGER_SUM='1'); st = state(h); check('sees the newest release', st['news'].strip() == '3' and st['page'].strip() == '2', st); click(h, *GET); st = until(h, 60, busy='0', page='0'); check('a wrong checksum is said, nothing stays, no setup', st['told'] and not os.path.isdir(loaded) and not u.FindWindowW('LogicBridgeSetup', None), st); print('   ', st['told']); close(p, h)
k.CreateFileW.restype = w.HANDLE; busy = k.CreateFileW(to + r'\Runtime\bin\LogicPro.exe', 0x80000000, 1, None, 3, 0, None) # (a program that is open: nobody else may write its file)
p, h = manager(); click(h, *GET); st = until(h, 60, busy='0', page='0'); kept = md(loaded + r'\LogicBridge.Setup.exe'); check('while Logic Pro is open: loaded, not installed, and said', st['told'] and kept and not u.FindWindowW('LogicBridgeSetup', None), (st, kept)); print('   ', st['told']); k.CloseHandle(w.HANDLE(busy)); close(p, h)
p, h = manager(); check('what was loaded is taken away at the next start', not os.path.isdir(loaded)); close(p, h)
p, h = manager(); click(h, *GET); s = window('LogicBridgeSetup', 40); check('the setup opens by itself', bool(s)); check('the manager closes', gone('LogicBridgeManager') and end(p, 10) == 0)
for _ in range(900):
	if os.path.isfile(to + r'\Runtime\installed.txt') and os.stat(to + r'\Runtime\installed.txt').st_ctime_ns != first and not os.path.isdir(to + '.alt') and not os.path.isdir(to + '.neu'): break
	time.sleep(.1)
time.sleep(3); check('installed anew without a further click', os.stat(to + r'\Runtime\installed.txt').st_ctime_ns != first and os.listdir(box + r'\Local\Programs') == ['Logic Pro'], os.listdir(box + r'\Local\Programs'))
check('with the manager of the new setup', md(own) and md(own) != md(man)); check('the language stays', 'language=fr' in text(to + r'\Runtime\installed.txt'), text(to + r'\Runtime\installed.txt'))
L = lambda p: '\\\\?\\' + p
def name(p): return '\\'.join(''.join(chr(0xF000 + ord(c)) if c in ':*?"<>|\\' else c for c in x) for x in p.split('/'))
miss = [n for n, d in want['files'].items() if md(L(to + '\\Logic Pro.app\\' + name(n))) != d]; check('every file of Logic Pro is the same', not miss, miss[:5]); check('an icon that was not wanted does not come back', not os.path.exists(box + r'\Desktop\Logic Pro.lnk') and os.path.exists(box + r'\Desktop\LogicBridge Manager.lnk'), os.listdir(box + r'\Desktop'))
if s: u.PostMessageW(s, 0x10, 0, 0); check('the setup closes', gone('LogicBridgeSetup'))
time.sleep(1); env.pop('LB_MANAGER_VERSION'); p = start(f'"{own}"', to); h = window('LogicBridgeManager'); time.sleep(3); check('the new manager starts and clears the loaded file', h and not os.path.isdir(loaded)); close(p, h)
subprocess.run([to + r'\Runtime\Uninstall.exe', '--quiet'], env=env)
for _ in range(150):
	if not os.path.exists(to): break
	time.sleep(.2)
check('uninstalls afterwards', not os.path.exists(to)); time.sleep(1); shutil.rmtree(top, ignore_errors=True); print('ALL GREEN' if not bad else f'{bad} BAD')
