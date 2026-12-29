"""build.py <name>...: builds r558/<name>.cpp (lbaudioscan, test/audio_test, test/lbasiotest) into r558/out, with the host's audio sources as in r558/host"""
import os, shutil, subprocess, sys
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parent.parent; out = here / 'out'; inc = here / 'inc'; out.mkdir(exist_ok=True); inc.mkdir(exist_ok=True)
for p in (here / 'host').glob('lb_audio*'):
    if '.silent.' not in p.name: shutil.copyfile(p, inc / p.name.replace('.audible', ''))
vc = 'call "C:\\Program Files (x86)\\Microsoft Visual Studio\\2019\\BuildTools\\VC\\Auxiliary\\Build\\vcvars64.bat" >nul\r\n'
clang = f'call "{work}\\clang-cl.cmd" /nologo -TP -DNOMINMAX -DUNICODE -D_UNICODE /std:c++20 /O2 /EHsc -msse4.1 -Wno-deprecated-declarations -I "{inc}"'
b = '@echo off\r\n' + vc + f'cd /d "{out}"\r\n'
for a in sys.argv[1:]:
    n = a.split('/')[-1]; dll = n == 'lbasiotest'
    b += clang + f' /c "{here / (a + ".cpp")}" /Fo{n}.obj || exit /b 1\r\nlink /nologo {"/DLL /EXPORT:DllGetClassObject,PRIVATE " if dll else ""}{n}.obj /OUT:{n}{".dll" if dll else ".exe"} user32.lib gdi32.lib ole32.lib shell32.lib uuid.lib avrt.lib advapi32.lib winmm.lib || exit /b 1\r\n'
(out / 'build.cmd').write_text(b); z = work / 'r535/vst3/test'
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(z / 'zig-global'), ZIG_LOCAL_CACHE_DIR=str(z / 'zig-local'))
r = subprocess.run(['cmd', '/d', '/c', 'build.cmd'], cwd=out, env=env, capture_output=True, text=True, errors='replace'); print((r.stdout + r.stderr)[:6000], 'build', r.returncode); sys.exit(r.returncode)
