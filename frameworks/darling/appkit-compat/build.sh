#!/bin/bash
# LogicBridge: build /usr/lib/liblbappkitcompat.dylib (lb_appkit_compat.c and lb_menu_event.m) and relink the Cocoa umbrella so that it
# loads it. Needs: python3 -m ziglang (pip install ziglang), the SDK headers in work/LBMacSDK. Writes into prefix-objc4.
set -e
B=$(cd $(dirname $0) && pwd); L=$(cd $B/../.. && pwd); R=$L/prefix-objc4; SDK=$(cd $L/../../work/LBMacSDK && pwd)
T=${TMPDIR:-/tmp}/lbappkitcompat; mkdir -p $T
F=$R/System/Library/Frameworks
cp $R/usr/lib/libobjc.A.dylib $T/libobjc.dylib
cp $F/CoreGraphics.framework/Versions/A/CoreGraphics $T/libCoreGraphics.dylib
Z="python3 -m ziglang cc -target x86_64-macos.13.0 -isysroot $SDK -O2 -g0"
$Z -c $B/lb_appkit_compat.c -o $T/lb_appkit_compat.o
$Z -fobjc-exceptions -c $B/lb_menu_event.m -o $T/lb_menu_event.o
$Z -dynamiclib -o $T/liblbappkitcompat.dylib $T/lb_appkit_compat.o $T/lb_menu_event.o $T/libobjc.dylib $T/libCoreGraphics.dylib \
  -Wl,-install_name,/usr/lib/liblbappkitcompat.dylib
# The Cocoa umbrella (re-exports AppKit and Foundation) also loads liblbappkitcompat. zig's linker has no
# -reexport_library, so the load command is added to the original umbrella, kept as Cocoa.orig next to it.
C=$F/Cocoa.framework/Versions/A
[ -f $C/Cocoa.orig ] || cp $C/Cocoa $C/Cocoa.orig
python3 $B/add_load_dylib.py $C/Cocoa.orig $T/Cocoa /usr/lib/liblbappkitcompat.dylib
cp $T/liblbappkitcompat.dylib $R/usr/lib/liblbappkitcompat.dylib
cp $T/Cocoa $F/Cocoa.framework/Versions/A/Cocoa
echo installed
