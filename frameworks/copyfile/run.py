import os, shutil, subprocess, time, unicodedata
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]; prefix = work / 'r534/display-probe/prefix.partial'; sdk = work / 'LBMacSDK'
d = here / f't{int(time.time())}'; C = 'ü'; A = unicodedata.normalize('NFD', C)

env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(work / 'r535/au/zig-global'), ZIG_LOCAL_CACHE_DIR=str(work / 'r535/au/zig-local'))
subprocess.run([work / 'zig/ziglang/zig.exe', 'cc', '-target', 'x86_64-macos.13.0', '-isysroot', sdk, '-idirafter', sdk / 'usr/include', '-O1', '-Wno-format-security', 'copy_probe.c', '-o', 'copy_probe.macho'], cwd=here, env=env, check=True)
log = here / f'{d.name}.log'; env = {k: v for k, v in os.environ.items() if not k.upper().startswith(('LB_', 'LOGICBRIDGE_'))}; env.update(HOME='/Users/lbprobe', TMPDIR='/Users/lbprobe/tmp/', LOGICBRIDGE_GUEST_OBJC='1')
guest = '/Volumes/C' + str(d)[2:].replace('\\', '/')
subprocess.run([work / 'r509/background-runner/background-runner.exe', '--exe', work / 'r534/host/fixed/wintosh-silent.v61.exe', '--cwd', prefix, '--timeout-ms', '60000', '--log', log, '--', '--tolerate-missing', '--prefix', prefix, here / 'copy_probe.macho', guest], env=env, cwd=here, timeout=90, capture_output=True)
print(Path(str(log) + '.child.log').read_text(errors='replace')[-3000:]); print([l for l in log.read_text().splitlines() if 'exit' in l]);0 and print([str(x.relative_to(d)).encode('unicode_escape').decode() for x in sorted(d.rglob('*')) if x.is_file()])
