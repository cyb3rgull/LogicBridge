#!/bin/bash
# LogicBridge: Metal.framework and MetalKit.framework (Direct3D 11 through the host, runtime/lb_metal_host.hpp).
# Installs into prefix-objc4/System/Library/Frameworks under the install names Logic links against.
set -e
D=$(cd $(dirname $0) && pwd); L=$(cd $D/../.. && pwd); R=$L/prefix-objc4; T=~/tmp/metal; mkdir -p $T
F=$R/System/Library/Frameworks
cp $F/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
cp $F/Foundation.framework/Versions/C/Foundation $T/libFoundation.dylib
cp $R/usr/lib/libobjc.A.dylib $T/libobjc.dylib
FLAGS="$(cat ~/lbtools/akbackend.flags)"
python3 -m ziglang cc $FLAGS -I$D -c $D/lb_metal.m -o $T/lb_metal.o
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/Metal $T/lb_metal.o $T/libCoreFoundation.dylib $T/libFoundation.dylib \
  $R/usr/lib/system/libdispatch.dylib $T/libobjc.dylib -Wl,-install_name,/System/Library/Frameworks/Metal.framework/Versions/A/Metal \
  -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -5
mkdir -p $F/Metal.framework/Versions/A
cp $T/Metal $F/Metal.framework/Versions/A/Metal; cp $T/Metal $F/Metal.framework/Metal; cp $T/Metal $T/libMetal.dylib
cp $F/AppKit.framework/Versions/C/AppKit $T/libAppKit.dylib
cp $F/QuartzCore.framework/Versions/A/QuartzCore $T/libQuartzCore.dylib
python3 -m ziglang cc $FLAGS -I$D -c $D/lb_metalkit.m -o $T/lb_metalkit.o
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/MetalKit $T/lb_metalkit.o $T/libAppKit.dylib $T/libQuartzCore.dylib \
  $T/libCoreFoundation.dylib $T/libFoundation.dylib $T/libobjc.dylib $T/libMetal.dylib $R/usr/lib/system/libdispatch.dylib \
  -Wl,-install_name,/System/Library/Frameworks/MetalKit.framework/Versions/A/MetalKit -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -5
mkdir -p $F/MetalKit.framework/Versions/A
cp $T/MetalKit $F/MetalKit.framework/Versions/A/MetalKit; cp $T/MetalKit $F/MetalKit.framework/MetalKit
echo "installed Metal.framework and MetalKit.framework"
