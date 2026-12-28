#!/bin/bash
# LogicBridge: LLVM libunwind (Apache-2.0 WITH LLVM-exception, LICENSE-libunwind.txt) as the guest's
# /usr/lib/system/libunwind.dylib, built from the sources shipped with the zig toolchain. It finds unwind info
# through _dyld_find_unwind_sections (runtime/lb_libsystem_libc.hpp); the loader serves libSystem's _Unwind_*
# imports from it (GuestLibSystemReexports in Wintosh's darling_windows_dyld.cpp), as macOS's libSystem reexports
# libunwind. C++ and Objective-C exceptions then unwind through guest frames; at a host frame the unwind ends.
set -e
Z=$(python3 -c "import ziglang,os;print(os.path.dirname(ziglang.__file__))"); UW=$Z/lib/libunwind
O=$HOME/tmp/uw; mkdir -p $O; cd $O
FL="-target x86_64-macos.13.0 -O2 -DNDEBUG -D_LIBUNWIND_IS_NATIVE_ONLY -fno-stack-protector -fno-omit-frame-pointer -funwind-tables -I$UW/include -I$UW/src"
for f in libunwind.cpp UnwindLevel1.c UnwindLevel1-gcc-ext.c UnwindRegistersRestore.S UnwindRegistersSave.S; do
  x=""; case $f in *.cpp) x="-std=c++17 -fno-exceptions -fno-rtti";; *.c) x="-std=c99";; esac
  python3 -m ziglang cc $FL $x -c $UW/src/$f -o ${f%.*}.o
done
python3 -m ziglang cc -target x86_64-macos.13.0 -shared -Wl,-install_name,/usr/lib/system/libunwind.dylib *.o -o libunwind.dylib
P=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4/usr/lib/system
mkdir -p $P && cp libunwind.dylib $P/libunwind.dylib && echo "installed $P/libunwind.dylib"
