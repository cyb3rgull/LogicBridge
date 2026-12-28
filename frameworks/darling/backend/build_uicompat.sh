#!/bin/bash
# LogicBridge: build /usr/lib/liblbuicompat.dylib from lb_uicompat.m (ImageIO over Onyx2D, UTIs, and the services that
# report failure honestly). CoreGraphics symbols it uses are flat lookups (CoreGraphics itself links against this library).
set -e
B=$(cd $(dirname $0) && pwd); R=$(cd $B/../.. && pwd)/prefix-objc4; T=~/tmp/uic; mkdir -p $T ~/src/coco-obj/UICompat
F=$R/System/Library/Frameworks
python3 -m ziglang cc $(cat ~/lbtools/akbackend.flags) -I$HOME/src/darling-cocotron/Onyx2D/include -I$HOME/src/3p-install/include \
  -c $B/lb_uicompat.m -o ~/src/coco-obj/UICompat/lb_uicompat.o
cp $F/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
cp $F/Foundation.framework/Versions/C/Foundation $T/libFoundation.dylib
cp $R/System/Library/PrivateFrameworks/Onyx2D.framework/Versions/A/Onyx2D $T/libOnyx2D.dylib
cp $R/usr/lib/libobjc.A.dylib $T/libobjc.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/liblbuicompat.dylib ~/src/coco-obj/UICompat/lb_uicompat.o \
  $T/libCoreFoundation.dylib $T/libFoundation.dylib $T/libOnyx2D.dylib $R/usr/lib/system/libdispatch.dylib $T/libobjc.dylib $R/usr/lib/libz.1.dylib \
  -Wl,-install_name,/usr/lib/liblbuicompat.dylib -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -5
# export lists of the new and the installed library (from the symbol tables); nothing may get lost
python3 ~/lbtools/exports.py $T/liblbuicompat.dylib > $T/uic.exports
python3 ~/lbtools/exports.py $R/usr/lib/liblbuicompat.dylib > $T/lib.exports
lost=$(comm -13 $T/uic.exports $T/lib.exports | head -8 | tr '\n' ' ')
echo "liblbuicompat exports $(wc -l < $T/lib.exports) -> $(wc -l < $T/uic.exports) lost: $lost"
[ -z "$lost" ] || exit 1
cp $T/liblbuicompat.dylib $R/usr/lib/liblbuicompat.dylib
echo installed
