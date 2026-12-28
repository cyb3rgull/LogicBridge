#!/bin/bash
# LogicBridge: full LLVM libc++ (+ libc++abi + libunwind) from the zig distribution as one
# x86_64 Mach-O dylib /usr/lib/libc++.1.dylib. Flags as outputs/LogicBridge/cxx/make.py.
Z=$HOME/.local/lib/python3.10/site-packages/ziglang/lib; O=$HOME/src/cxx-obj; mkdir -p $O
export Z O
export FLAGS="-target x86_64-macos.12.0 -O2 -DNDEBUG -D_LIBCPP_PSTL_BACKEND_SERIAL -D_LIBUNWIND_IS_BAREMETAL -DLIBCXXABI_BAREMETAL -DLIBCXXABI_NON_DEMANGLING_TERMINATE -fno-stack-protector -fno-omit-frame-pointer -D_LIBUNWIND_IS_NATIVE_ONLY -D_LIBCPP_ABI_VERSION=1 -D_LIBCPP_ABI_NAMESPACE=__1 -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE -D_LIBCPP_DISABLE_AVAILABILITY -D_LIBCXXABI_BUILDING_LIBRARY -D_LIBCPP_BUILDING_LIBRARY -DLIBCXX_BUILDING_LIBCXXABI -I$Z/libunwind/include"
export CXXF="-nostdinc++ -std=c++23 -D_LIBCPP_ENABLE_CXX17_REMOVED_UNEXPECTED_FUNCTIONS -I$Z/libcxx/src -I$Z/libcxxabi/include -I$Z/libcxx/include"
one() { f=$1; b=$(echo ${f#$Z/} | tr / _); b=${b%.*}; [ -f $O/$b.o ] && exit 0
  extra=""; case $f in *.cpp) extra="$CXXF";; esac
  python3 -m ziglang cc $FLAGS $extra -c $f -o $O/$b.o 2>$O/$b.err || echo "FAIL ${f#$Z/}"; }
export -f one
{
 for n in libunwind.cpp UnwindLevel1.c UnwindLevel1-gcc-ext.c UnwindRegistersRestore.S UnwindRegistersSave.S; do echo $Z/libunwind/src/$n; done
 for n in abort_message cxa_virtual cxa_exception cxa_exception_storage cxa_handlers cxa_default_handlers cxa_personality private_typeinfo stdlib_exception stdlib_stdexcept stdlib_typeinfo fallback_malloc cxa_guard cxa_aux_runtime cxa_demangle cxa_thread_atexit cxa_vector; do echo $Z/libcxxabi/src/$n.cpp; done
 find $Z/libcxx/src -name "*.cpp" -not -path "*/pstl/*" -not -path "*/support/*" -not -path "*/experimental/*" -not -name "new.cpp" -not -name "new_handler.cpp" -not -name "exception.cpp" -not -name "typeinfo.cpp" | sort
} > $O/list.txt
N=${N:-500}; head -n $N $O/list.txt | xargs -P 2 -I{} bash -c 'one {}'
echo "objs=$(ls $O/*.o 2>/dev/null | wc -l) of $(wc -l < $O/list.txt)"
