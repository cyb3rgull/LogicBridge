import os, subprocess as sp
from pathlib import Path
here = Path(__file__).resolve().parent
work = here.parents[2] / "work"
scratch = work / "au"
scratch.mkdir(parents=True, exist_ok=True)
os.environ.update(ZIG_GLOBAL_CACHE_DIR=str(scratch / "cache"), ZIG_LOCAL_CACHE_DIR=str(scratch / "local"))
cc = [work / "zig/ziglang/zig.exe", "cc", "-target", "x86_64-macos", "-O2"]
sp.run(cc+["-shared", "gain.c", "-Wl,-install_name,@loader_path/LBGain.dylib", "-o","LBGain.dylib"],cwd=here,check=True)
sp.run(cc+["host.c","LBGain.dylib","-o","host.macho"],cwd=here,check=True)
runtime = here.parent / "bin/LogicPro.exe"
rc = sp.run([runtime,here / "host.macho"], cwd=runtime.parent,timeout=10).returncode
print(f"Mach-O gain effect expected=73 actual={rc}")
if rc!=73:
    raise SystemExit(1)
print("8 x 128 stereo frames, 2048 exact Float32 sample comparisons passed")
sp.run(cc+["live.c","LBGain.dylib","-L../coreaudio","-lAudioUnit","-o","live.macho"],cwd=here,check=True)
if "--live" in __import__("sys").argv:
    rc=sp.run([runtime,here / "live.macho"],cwd=runtime.parent,timeout=10).returncode
    print(f"AUv2 gain to WASAPI expected=74 actual={rc}")
    if rc!=74:raise SystemExit(1)
