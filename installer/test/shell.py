"""Windows integration of the setup, apart from the real one: shell.py <setup.exe> <packages>
LB_TEST_SHELL gives the programs other folders for Desktop, Documents, Start menu and so on, and HKCU\\Software\\LogicBridge-Test as their registry.
Installs, looks at everything Windows would see, uninstalls through the command that stands in the registry and looks for what stayed."""
import ctypes, glob, json, os, shutil, subprocess, sys, tempfile, time, winreg
exe, pk = [os.path.abspath(a) for a in sys.argv[1:3]]; bad = 0; top = tempfile.mkdtemp(prefix='lbshell-'); box = top + r'\Windows'; TEST = r'Software\LogicBridge-Test'
env = {**os.environ, 'LB_TEST_SHELL': box}; attributes = ctypes.windll.kernel32.GetFileAttributesW
def check(title, good, text=''):
	global bad; bad += not good; print('ok  ' if good else 'BAD ', title, '' if good else '| ' + str(text), flush=True)
def write(p, b=b'x'): os.makedirs(os.path.dirname(p), exist_ok=True); open(p, 'wb').write(b)
def values(k):
	try:
		with winreg.OpenKey(winreg.HKEY_CURRENT_USER, k) as h: return {winreg.EnumValue(h, i)[0]: winreg.EnumValue(h, i)[1] for i in range(winreg.QueryInfoKey(h)[1])}
	except FileNotFoundError: return None
def keys(k):
	try:
		with winreg.OpenKey(winreg.HKEY_CURRENT_USER, k) as h: return [winreg.EnumKey(h, i) for i in range(winreg.QueryInfoKey(h)[0])]
	except FileNotFoundError: return []
def forget(k):
	for s in keys(k): forget(k + '\\' + s)
	try: winreg.DeleteKey(winreg.HKEY_CURRENT_USER, k)
	except FileNotFoundError: pass
def every(k): return {k: values(k), **{a: b for s in keys(k) for a, b in every(k + '\\' + s).items()}}
def look(): return {os.path.relpath(os.path.join(d, n), box): (attributes(os.path.join(d, n)), os.path.isfile(os.path.join(d, n)) and open(os.path.join(d, n), 'rb').read()) for d, ds, fs in os.walk(box) for n in ds + fs}
def shell(s): return subprocess.run(['powershell', '-NoProfile', '-Command', "[Console]::OutputEncoding=[Text.Encoding]::UTF8; $w=New-Object -ComObject WScript.Shell; " + s], capture_output=True, text=True, encoding='utf-8').stdout.strip()
def pictured(lnk): return shell(f"$w.CreateShortcut('{lnk}').IconLocation")
def target(lnk): return shell(f"$w.CreateShortcut('{lnk}').TargetPath")
real = lambda: (values(r'Software\Classes\Directory\shell\Logic Pro'), values(r'Software\Microsoft\Windows\CurrentVersion\Uninstall\Logic Pro'), sorted(keys(r'Software\Classes\Directory\shell')), values(r'Software\Classes\Directory\shell'), sorted((f, os.stat(f).st_mtime, open(f, 'rb').read()) for f in glob.glob(os.environ['LOCALAPPDATA'] + r'\LogicBridge\*') if os.path.isfile(f)), os.path.exists(os.environ['LOCALAPPDATA'] + r'\Logic Pro'))
forget(TEST); before = real()

# what is there already: projects in several places, one of them marked by another Logic Pro, and somebody else's shortcut
for p in (r'Music\Logic\Song A', r'Desktop\Song B', r'Documents\deep\er\Song C'): write(box + '\\' + p + r'.logicx\Alternatives\000\ProjectData')
other = '\ufeff; LogicBridge\r\n[.ShellClassInfo]\r\nIconResource=' + exe + ',0\r\n'; write(box + r'\Desktop\Song D.logicx\Alternatives\000\ProjectData'); write(box + r'\Desktop\Song D.logicx\desktop.ini', other.encode('utf-16le'))
write(box + r'\Documents\Logic things\note.txt'); [os.makedirs(box + '\\' + n, exist_ok=True) for n in ('Local', 'Programs', 'Downloads', 'Pictures', 'Videos')]
far = top + r'\another disk\Song E.logicx'; write(far + r'\Alternatives\000\ProjectData')
shell(f"$l=$w.CreateShortcut('{box}\\Desktop\\Logic Pro.lnk'); $l.TargetPath=\"$env:WINDIR\\notepad.exe\"; $l.Save()"); start = look()

r = subprocess.run([exe, '--install', pk + r'\good.dmg', '--log', top + r'\log.txt', '--language', 'de'], env=env).returncode; text = open(top + r'\log.txt', encoding='utf-8').read(); check('installs into the standard places', r == 0, text)
to, data = box + r'\Local\Programs\Logic Pro', box + r'\Local\Logic Pro'; program = to + r'\Logic Pro.exe'; ico = data + r'\LogicProjekt.ico'
v, c = values(TEST + r'\Software\Classes\Directory\shell\Logic Pro'), values(TEST + r'\Software\Classes\Directory\shell\Logic Pro\command')
check('a double click opens projects, and only them', v and v['AppliesTo'] == v['DefaultAppliesTo'] == 'System.FileName:~>".logicx"' and v['Icon'] == program + ',0' and 'Logic Pro' in v[''] and c == {'': f'"{program}" "%1"'}, (v, c))
check("the default of all folders is not touched", values(TEST + r'\Software\Classes\Directory\shell') == {}, values(TEST + r'\Software\Classes\Directory\shell'))
ini = lambda p: open(box + '\\' + p + r'.logicx\desktop.ini', encoding='utf-16').read()
check('projects have their icon', all(ico + ',0' in ini(p) and attributes(box + '\\' + p + '.logicx') & 4 and attributes(box + '\\' + p + r'.logicx\desktop.ini') & 6 == 6 for p in (r'Music\Logic\Song A', r'Desktop\Song B', r'Documents\deep\er\Song C')) and open(ico, 'rb').read(4) == b'\0\0\1\0', [(p, attributes(box + '\\' + p + '.logicx'), os.listdir(box + '\\' + p + '.logicx')) for p in (r'Music\Logic\Song A', r'Desktop\Song B', r'Documents\deep\er\Song C')])
check('the mark of another Logic Pro stays', look()[r'Desktop\Song D.logicx\desktop.ini'] == start[r'Desktop\Song D.logicx\desktop.ini'])
check('Start menu and desktop', target(box + r'\Programs\Logic Pro.lnk').lower() == program.lower() and target(box + r'\Desktop\Logic Pro 13.lnk').lower() == program.lower() and target(box + r'\Desktop\Logic Pro.lnk').lower().endswith('notepad.exe'), os.listdir(box + r'\Desktop'))
check('both show the icon of the user\'s own Logic', all(pictured(box + p).lower() == (to + r'\Runtime\icons\app.ico,0').lower() for p in (r'\Programs\Logic Pro.lnk', r'\Desktop\Logic Pro 13.lnk')) and os.path.isfile(to + r'\Runtime\icons\app.ico'), pictured(box + r'\Programs\Logic Pro.lnk'))
u = values(TEST + r'\Software\Microsoft\Windows\CurrentVersion\Uninstall\Logic Pro'); check('listed in Windows as Logic Pro', u and u['DisplayName'] == 'Logic Pro' and u['DisplayVersion'] == '13.0.1' and u['UninstallString'] == f'"{to}\\Runtime\\Uninstall.exe"' and u['DisplayIcon'] == to + r'\Runtime\icons\app.ico,0' and u['EstimatedSize'] > 1000, u)
inside = data + '\\Users\\' + os.listdir(data + r'\Users')[0]; check('Logic sees the folders of Windows', all(os.path.samefile(inside + '\\' + a, box + '\\' + b) for a, b in (('Desktop', 'Desktop'), ('Documents', 'Documents'), ('Downloads', 'Downloads'), ('Pictures', 'Pictures'), ('Movies', 'Videos'), (r'Music\Logic', r'Music\Logic'))))
check('the manager has its own links', all(target(box + p).lower() == (to + r'\LogicBridge Manager.exe').lower() and pictured(box + p).lower() == (to + r'\LogicBridge Manager.exe,0').lower() for p in (r'\Programs\LogicBridge Manager.lnk', r'\Desktop\LogicBridge Manager.lnk')) and os.path.isfile(to + r'\Runtime\bin\aucheck'), os.listdir(box + r'\Desktop'))
words = [n for n in list(look()) if 'logicbridge' in n.lower().replace('logicbridge manager.', '').replace(box.lower(), '')]; seen = [n for n in words if not n.startswith(r'Local\Programs\Logic Pro\Runtime')]; check('no "LogicBridge" in names, registry or marks', not seen and 'logicbridge' not in str({k[len(TEST):]: v for k, v in every(TEST).items()}).lower().replace('project-logicbridge', '').replace('logicbridge-test', '') and '; LogicBridge' not in ini(r'Desktop\Song B'), seen)
r = subprocess.run([exe, '--install', pk + r'\good.dmg', '--log', top + r'\log.txt'], env=env).returncode; check('again over itself: no second shortcut', r == 0 and sorted(n for n in os.listdir(box + r'\Desktop') if n.endswith('.lnk')) == ['Logic Pro 13.lnk', 'Logic Pro.lnk', 'LogicBridge Manager.lnk'], os.listdir(box + r'\Desktop'))
print('    (names with LogicBridge deep in the runtime:', len(words), words[:5], ')')

# a project elsewhere, marked while Logic saved it
write(far + r'\desktop.ini', ini(r'Desktop\Song B').join(['\ufeff', '']).encode('utf-16le')); subprocess.run(['attrib', '+h', '+s', far + r'\desktop.ini']); subprocess.run(['attrib', '+s', far]); open(data + r'\projects.txt', 'ab').write((far + '\n').encode('utf-16le'))
write(box + r'\Music\Logic\New song.logicx\Alternatives\000\ProjectData', b'mine')
t = time.time(); r = subprocess.run(u['QuietUninstallString'], env=env).returncode
while time.time() - t < 60 and (os.path.exists(data) or os.path.exists(to) or os.path.exists(to + '.alt')): time.sleep(.2)
print(f'    (removed after {time.time() - t:.1f} s)'); after = look(); new = {k for k in after if k not in start}; check('nothing stays but the projects', new == {r'Music\Logic\New song.logicx', r'Music\Logic\New song.logicx\Alternatives', r'Music\Logic\New song.logicx\Alternatives\000', r'Music\Logic\New song.logicx\Alternatives\000\ProjectData'} | ({r'Local\Programs'} & new), sorted(new)[:20])
check('everything else is as before', all(after.get(k) == b for k, b in start.items()), [k for k, b in start.items() if after.get(k) != b][:10]); check('also the project elsewhere', os.listdir(far) == ['Alternatives'] and not attributes(far) & 4, os.listdir(far))
left = {k: v for k, v in every(TEST).items() if v and 'Logic' in str((k[len(TEST):], v))}; check('nothing stays in the registry', not left, left)
for i in range(100):
	temp = glob.glob(tempfile.gettempdir() + r'\lpremove-*') + glob.glob(tempfile.gettempdir() + r'\lbsetup-*')
	if not temp: break
	time.sleep(.2)
check('nothing stays among the temporary files', not temp, temp); check('the real Windows was not touched', real() == before, [a for a, b in zip(real(), before) if a != b]); forget(TEST); shutil.rmtree(top, ignore_errors=True); print('ALL GREEN' if not bad else f'{bad} BAD')
