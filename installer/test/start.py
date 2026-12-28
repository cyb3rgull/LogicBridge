"""Starts what the setup installed, on a Windows desktop nobody sees: start.py <setup.exe> <packages> <empty folder>
The package holds program.m under the name of Logic Pro. Folders and registry are apart (LB_TEST_SHELL, see shell.py)."""
import ctypes, glob, os, shutil, subprocess, sys, tempfile, time
from ctypes import wintypes as w
exe, pk, out = [os.path.abspath(a) for a in sys.argv[1:4]]; bad = 0; os.makedirs(out); top = tempfile.mkdtemp(prefix='lbstart-') # (about as short as the real place: Windows ends most paths at 260 characters)
box = top + r'\Windows'; k = ctypes.WinDLL('kernel32', use_last_error=True); u = ctypes.WinDLL('user32', use_last_error=True)
env = {**os.environ, 'LB_TEST_SHELL': box, 'LB_TEST_SAVE': '1'}
class SI(ctypes.Structure): _fields_ = [('cb', w.DWORD), ('r', w.LPWSTR), ('desktop', w.LPWSTR), ('title', w.LPWSTR), *[(n, w.DWORD) for n in 'x y xs ys xc yc fill flags'.split()], ('show', w.WORD), ('r2', w.WORD), ('r3', ctypes.c_void_p), ('i', w.HANDLE), ('o', w.HANDLE), ('e', w.HANDLE)]
class PI(ctypes.Structure): _fields_ = [('p', w.HANDLE), ('t', w.HANDLE), ('pid', w.DWORD), ('tid', w.DWORD)]
u.CreateDesktopW.restype = w.HANDLE; desktop = u.CreateDesktopW('SetupTest', None, None, 0, 0x10000000, None)
def check(title, good, text=''):
	global bad; bad += not good; print('ok  ' if good else 'BAD ', title, '' if good else '| ' + str(text), flush=True)
def start(line, cwd):
	s, p = SI(), PI(); s.cb = ctypes.sizeof(s); s.desktop = 'SetupTest'; block = ''.join(f'{a}={b}\0' for a, b in sorted(env.items(), key=lambda x: x[0].upper())) + '\0'
	if not k.CreateProcessW(None, ctypes.create_unicode_buffer(line), None, None, False, 0x400, ctypes.create_unicode_buffer(block, len(block) + 1), cwd, ctypes.byref(s), ctypes.byref(p)): raise ctypes.WinError(ctypes.get_last_error())
	return p
def end(p, seconds):
	k.WaitForSingleObject(p.p, int(seconds * 1000)); c = w.DWORD(); k.GetExitCodeProcess(p.p, ctypes.byref(c))
	if c.value == 259: subprocess.run(['taskkill', '/f', '/t', '/pid', str(p.pid)], capture_output=True)
	return c.value
def text(p):
	try: return open(p, encoding='utf-8', errors='replace').read()
	except OSError as e: return str(e)
r = subprocess.run([exe, '--install', pk + r'\good.dmg', '--log', top + r'\log.txt', '--language', 'fr'], env=env).returncode; check('installs', r == 0, text(top + r'\log.txt'))
to, data = box + r'\Local\Programs\Logic Pro', box + r'\Local\Logic Pro'; user = os.listdir(data + r'\Users')[0]; inside = f'{data}\\Users\\{user}'
seen = os.environ['LOCALAPPDATA'] + r'\LogicBridge\vst3-v1.txt' # (checking every plug-in of this computer is a matter of minutes and tested elsewhere)
if os.path.isfile(seen): shutil.copyfile(seen, data + r'\vst3-v1.txt')
for title, args, songs in (('first start: without a project', '', 1), ('second start: opens a project', f' "{box}\\Desktop\\Mine.logicx"', 0)):
	if args: shutil.copytree(to + r'\Logic Pro.app\Contents\Resources\Library.bundle\Projects\Templates\Quickstart.logicx', box + r'\Desktop\Mine.logicx')
	for f in ('facts.txt', 'look.png'):
		if os.path.exists(inside + '\\Library\\' + f): os.remove(inside + '\\Library\\' + f)
	t = time.time(); code = end(start(f'"{to}\\Logic Pro.exe"{args}', to), 60); logs = sorted(glob.glob(data + r'\Logs\*\session.err')); facts = text(inside + r'\Library\facts.txt')
	check(title, code == 0 and 'IR' not in facts and 'arguments' in facts, (code, facts[-300:], text(logs[-1])[-1500:] if logs else os.listdir(data + r'\Logs'))); print(f'    {time.time() - t:.1f} s\n' + '\n'.join('    ' + l for l in facts.splitlines()))
	if os.path.exists(inside + r'\Library\look.png'): shutil.copyfile(inside + r'\Library\look.png', f'{out}\\look{songs}.png')
music = os.listdir(box + r'\Music\Logic'); print('   ', music, os.listdir(data), os.listdir(inside + r'\Library'))
check('the saved projects lie in Music and have their icon', os.path.isfile(box + r'\Music\Logic\Written.logicx\desktop.ini'), music); check('settings are kept apart from the program', os.path.isfile(inside + r'\Library\Preferences\com.apple.logic10.plist'))
check('the program folder holds nothing new of the user', not [f for f in glob.glob(to + r'\Runtime\**', recursive=True) if os.path.isfile(f) and os.path.getmtime(f) > os.path.getmtime(to + r'\Runtime\installed.txt') + 1 and '\\Users\\' not in f][:9], [f for f in glob.glob(to + r'\Runtime\**', recursive=True) if os.path.isfile(f) and os.path.getmtime(f) > os.path.getmtime(to + r'\Runtime\installed.txt') + 1 and '\\Users\\' not in f][:9])
shutil.copytree(data + r'\Logs', out + r'\Logs'); r = subprocess.run([to + r'\Runtime\Uninstall.exe', '--quiet'], env=env).returncode
for i in range(150):
	if not os.path.exists(data) and not os.path.exists(to): break
	time.sleep(.2)
left = [os.path.join(d, f) for d, _, fs in os.walk(box + r'\Local') for f in fs]; check('uninstalls after use, projects stay', not left and sorted(os.listdir(box + r'\Music\Logic')) == sorted(music) and not any(f == 'desktop.ini' for d, _, fs in os.walk(box) for f in fs), left[:9]); shutil.rmtree(top, ignore_errors=True)
print('ALL GREEN' if not bad else f'{bad} BAD')
