"""/usr/lib/libcurl.4.dylib for the guest, from lb_curl.c (on the host's transport, runtime/lb_net.hpp)"""
import os, subprocess, hashlib, shutil
from pathlib import Path
here=Path(__file__).resolve().parent; work=here.parents[1]; sdk=work/'LBMacSDK'; zig=work/'zig/ziglang/zig.exe'
env=dict(os.environ,ZIG_GLOBAL_CACHE_DIR=str(work/'r578/midi/zig-global'),ZIG_LOCAL_CACHE_DIR=str(work/'r578/midi/zig-local'),TEMP=str(here),TMP=str(here))
f=['-target','x86_64-macos.13.0','-isysroot',str(sdk),'-idirafter',str(sdk/'usr/include'),'-O2','-g0','-U_FORTIFY_SOURCE','-D_FORTIFY_SOURCE=0','-fvisibility=hidden','-w','-I'+str(work.parent/'outputs/LogicBridge/darling/cfnetwork/include')]
subprocess.run([str(zig),'cc',*f,'-c','lb_curl.c','-o','lb_curl.o'],cwd=here,env=env,check=True)
subprocess.run([str(zig),'cc','-target','x86_64-macos.13.0','-isysroot',str(sdk),'-O2','-g0','-dynamiclib','-o','libcurl.4.dylib','lb_curl.o','-Wl,-install_name,/usr/lib/libcurl.4.dylib','-Wl,-compatibility_version,7.0.0','-Wl,-current_version,13.0.0','-Wl,-undefined,dynamic_lookup'],cwd=here,env=env,check=True)
old=work/'r509-integration/prefix-objc4/usr/lib/libcurl.4.dylib'; new=here/'libcurl.4.dylib'
def names(p,k): return {l.split()[-1] for l in subprocess.check_output(['llvm-nm',k,'-j',str(p)]).decode().split('\n') if l.strip()}
for k in('-gU','-gu'): print(k,'gone',sorted(names(old,k)-names(new,k)),'new',sorted(names(new,k)-names(old,k)))
t=work/'r573/new/Runtime/prefix-objc4/usr/lib/libcurl.4.dylib'; shutil.copyfile(new,t); print(hashlib.sha256(new.read_bytes()).hexdigest().upper(),new.stat().st_size)
