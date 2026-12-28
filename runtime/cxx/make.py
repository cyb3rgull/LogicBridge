import os,subprocess as sp,concurrent.futures as cf
from pathlib import Path
src=Path(__file__).resolve().parent
base=src.parent
work=base.parents[1]/'work'
zig=work/'zig/ziglang/zig.exe'
lib=zig.parent/'lib'
os.environ.update(ZIG_GLOBAL_CACHE_DIR=str(work/'cache'),ZIG_LOCAL_CACHE_DIR=str(work/'local'))
build=work/'cxx'
build.mkdir(exist_ok=True)
os.chdir(build)
provider=base/'prefix/usr/lib/libc++.1.dylib'
provider.parent.mkdir(parents=True,exist_ok=True)
uw=lib/'libunwind'
abi=lib/'libcxxabi'
cpp=lib/'libcxx'
flags=['-target','x86_64-macos','-O2','-DNDEBUG','-D_LIBCPP_PSTL_BACKEND_SERIAL','-D_LIBUNWIND_IS_BAREMETAL','-DLIBCXXABI_BAREMETAL','-DLIBCXXABI_NON_DEMANGLING_TERMINATE','-fno-stack-protector','-fno-omit-frame-pointer','-D_LIBUNWIND_IS_NATIVE_ONLY','-D_LIBCPP_ABI_VERSION=1','-D_LIBCPP_ABI_NAMESPACE=__1','-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE','-D_LIBCPP_DISABLE_AVAILABILITY','-D_LIBCXXABI_BUILDING_LIBRARY','-D_LIBCPP_BUILDING_LIBRARY','-DLIBCXX_BUILDING_LIBCXXABI','-I'+str(uw/'include')]
files=[uw/'src'/n for n in 'libunwind.cpp UnwindLevel1.c UnwindLevel1-gcc-ext.c UnwindRegistersRestore.S UnwindRegistersSave.S'.split()]
files += [abi/'src'/(n+'.cpp') for n in 'abort_message cxa_virtual cxa_exception cxa_exception_storage cxa_handlers cxa_default_handlers cxa_personality private_typeinfo stdlib_exception stdlib_stdexcept stdlib_typeinfo fallback_malloc stdlib_new_delete cxa_guard'.split()]
files += [cpp/'src/stdexcept.cpp']
def compile_one(f):
    obj=f.stem+'.o'
    extra=['-nostdinc++','-std=c++20','-D_LIBCPP_ENABLE_CXX17_REMOVED_UNEXPECTED_FUNCTIONS','-I'+str(cpp/'src'),'-I'+str(abi/'include'),'-I'+str(cpp/'include')] if f.suffix=='.cpp' else []
    r=sp.run([zig,'cc',*flags,*extra,'-c',f,'-o',obj],capture_output=True)
    Path(obj+'.log').write_bytes(r.stderr)
    if r.returncode:print(obj,r.stderr.decode(errors='replace')[-450:])
    return r.returncode
with cf.ThreadPoolExecutor(6) as pool:
    if sum(pool.map(compile_one,files)):raise SystemExit(1)
sp.run([zig,'cc','-target','x86_64-macos','-shared','-Wl,-install_name,/usr/lib/libc++.1.dylib',*[f.stem+'.o' for f in files],'-o',provider],check=True)
exec((src/'link.py').read_text())
import shutil
for filename in ('exception.macho','libraise.dylib'):
    shutil.copy2(build/filename,base/'bin'/filename)
