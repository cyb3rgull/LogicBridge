#!/bin/bash
# Compile every objc4 runtime source; summarise errors per file.
cd ~/src/objc4/runtime; mkdir -p ~/src/objc4-obj; : > ~/src/objc4-errors.txt
FLAGS="-DLOGICBRIDGE=1 -I $HOME/.local/lib/python3.10/site-packages/ziglang/lib/libunwind/include -target x86_64-macos.12.0 -O2 -fPIC -fno-sanitize=all -Wno-undef-prefix -Wno-everything -I $HOME/src/shim -I . -I .. -include $HOME/src/shim/lb_objc_prefix.h -DOBJC_IS_DEBUG_BUILD=0 -fobjc-runtime=macosx-12.0 -fno-objc-arc -fno-exceptions"
ok=0; bad=0
for f in *.mm *.m; do
  case $f in *.mm) X="c++ -std=gnu++20 -x objective-c++ -fno-rtti -fno-exceptions";; *) X="cc -x objective-c";; esac
  if python3 -m ziglang $X $FLAGS -c $f -o ~/src/objc4-obj/${f%.*}.o 2> /tmp/e.txt; then ok=$((ok+1)); else bad=$((bad+1)); n=$(grep -c " error:" /tmp/e.txt); echo "== $f ($n)" >> ~/src/objc4-errors.txt; grep " error:" /tmp/e.txt | sed 's|.*/||' | sort | uniq | head -8 >> ~/src/objc4-errors.txt; fi
done
echo "ok=$ok bad=$bad"
