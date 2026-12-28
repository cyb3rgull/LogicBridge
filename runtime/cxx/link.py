cc=[zig,'cc','-target','x86_64-macos','-O1','-std=c++20','-D_LIBCPP_PSTL_BACKEND_SERIAL','-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE','-D_LIBCPP_ABI_VERSION=1','-D_LIBCPP_ABI_NAMESPACE=__1','-D_LIBCPP_DISABLE_AVAILABILITY','-nostdinc++','-I'+str(cpp/'include'),'-fexceptions','-fno-omit-frame-pointer','-fno-stack-protector']
sp.run([*cc,'-shared',src/'throw.cpp','-L'+str(src),'-lDarwinUnwind',provider,'-Wl,-install_name,@loader_path/libraise.dylib','-o','libraise.dylib'],check=True)
sp.run([*cc,src/'catch.cpp','libraise.dylib',provider,'-o','exception.macho'],check=True)
