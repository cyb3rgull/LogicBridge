from pathlib import Path
import os, shutil, subprocess
here=Path(__file__).resolve().parent; work=here.parents[2]; au=work/'r535/au'; sdk=work/'LBMacSDK'; zig=work/'zig/ziglang/zig.exe'; prefix=work/'r513/probe-prefixes/baseline'; fw=prefix/'System/Library/Frameworks'; out=here/'build'; out.mkdir(exist_ok=True)
env=dict(os.environ,ZIG_GLOBAL_CACHE_DIR=str(au/'zig-global'),ZIG_LOCAL_CACHE_DIR=str(au/'zig-local'),TEMP=str(here),TMP=str(here))
flags=['-target','x86_64-macos.13.0','-isysroot',sdk,'-idirafter',sdk/'usr/include','-iframework',sdk/'System/Library/Frameworks','-O2','-g0','-U_FORTIFY_SOURCE','-D_FORTIFY_SOURCE=0','-fblocks','-Wno-nullability-completeness','-Wno-objc-method-access','-Wno-deprecated-declarations','-Wno-multichar','-Wno-four-char-constants','-I',au]
for p,n in ((prefix/'usr/lib/libobjc.A.dylib','libobjc.dylib'),(fw/'CoreFoundation.framework/Versions/A/CoreFoundation','libCoreFoundation.dylib'),(fw/'Foundation.framework/Versions/C/Foundation','libFoundation.dylib'),(fw/'AppKit.framework/Versions/C/AppKit','libAppKit.dylib'),(au/'build/AudioToolbox.dylib','AudioToolbox.dylib')): shutil.copyfile(p,out/n)
def run(*a): subprocess.run([str(x) for x in a],cwd=out,env=env,check=True)
run(zig,'cc',*flags,'-x','objective-c','-c',here/'aucheck.m','-o','aucheck.o')
run(zig,'cc','-target','x86_64-macos.13.0','-isysroot',sdk,'aucheck.o','AudioToolbox.dylib','libobjc.dylib','libCoreFoundation.dylib','libFoundation.dylib','libAppKit.dylib','-Wl,-undefined,dynamic_lookup','-o','aucheck')
print((out/'aucheck').stat().st_size)
