"""Builds the test plug-ins (MSVC), the scanner and the host test (clang-cl as the host), then runs the test on the background desktop."""
import os, shutil, subprocess, sys, time
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[2]; out = here / 'out'; old = out.with_name('out.%d' % time.time())
if out.exists(): out.rename(old)
(out / 'VST3/Vendor').mkdir(parents=True)
vc = 'call "C:\\Program Files (x86)\\Microsoft Visual Studio\\2019\\BuildTools\\VC\\Auxiliary\\Build\\vcvars64.bat" >nul\r\n'
clang = f'call "{work}\\clang-cl.cmd" /nologo -TP -DNOMINMAX -DUNICODE -D_UNICODE /std:c++20 /O2 /EHsc -msse4.1 -Wno-deprecated-declarations'
b = '@echo off\r\n' + vc + f'cd /d "{out}"\r\n'
b += 'cl /nologo /LD /DUNICODE /std:c++latest /O2 /EHsc /W3 ..\\testplugin.cpp /Fe:VST3\\Vendor\\LBTest.vst3 user32.lib gdi32.lib || exit /b 1\r\n'
b += 'cl /nologo /LD ..\\badplugin.cpp /Fe:VST3\\crash.vst3 || exit /b 1\r\n'
if '--hang' in sys.argv: b += 'cl /nologo /LD /DHANG ..\\badplugin.cpp /Fe:VST3\\hang.vst3 || exit /b 1\r\n'
for src, exe in (('..\\..\\lbvst3scan.cpp', 'lbvst3scan'), ('..\\test_host.cpp', 'test_host'), ('..\\try.cpp', 'try')):
    b += clang + f' /c {src} /Fo{exe}.obj || exit /b 1\r\nlink /nologo {exe}.obj /OUT:{exe}.exe user32.lib gdi32.lib ole32.lib shell32.lib uuid.lib comctl32.lib || exit /b 1\r\n'
(out / 'build.cmd').write_text(b)
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(here / 'zig-global'), ZIG_LOCAL_CACHE_DIR=str(here / 'zig-local'))
r = subprocess.run(['cmd', '/d', '/c', 'build.cmd'], cwd=out, env=env, capture_output=True, text=True, errors='replace')
print(r.stdout[-3500:], r.stderr[-5000:], 'build', r.returncode)
if r.returncode: sys.exit(1)
env = dict(os.environ, LB_VST3_PATH=str(out / 'VST3'), LB_VST3_CACHE=str(out / 'cache.txt'), LB_VST3_SCANNER=str(out / 'lbvst3scan.exe'))
for turn in (1, 2):
    print(subprocess.run([out / 'lbvst3scan.exe', '--refresh'], env=env, cwd=out, capture_output=True, text=True, errors='replace', timeout=120))
    log = out / f'test{turn}.log'
    subprocess.run([work / 'r509/background-runner/background-runner.exe', '--exe', out / 'test_host.exe', '--cwd', out, '--timeout-ms', '60000', '--log', log, '--', 'x'], env=env, cwd=out, timeout=90, capture_output=True)
    print(Path(str(log) + '.child.log').read_text(errors='replace')[-4000:], [l for l in log.read_text(errors='replace').splitlines() if 'exit_code' in l])
print((out / 'cache.txt').read_text(errors='replace'))
