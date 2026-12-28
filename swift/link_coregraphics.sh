#!/bin/bash
# LogicBridge: link the Swift CoreGraphics overlay (swift/overlays/CoreGraphics.o, source
# work/swift-overlay-gen/CoreGraphics/CoreGraphicsOverlay.swift) into /usr/lib/swift/libswiftCoreGraphics.dylib.
# Every Swift dependency is a real dylib on the link line (zig linker rule, see ~/lbtools/swiftlink.sh).
set -e
L=$LOGICBRIDGE/outputs/LogicBridge; P=$L/prefix-objc4; T=~/tmp/swcg; rm -rf $T; mkdir -p $T
for f in Core Darwin ObjectiveC CoreFoundation; do cp $P/usr/lib/swift/libswift$f.dylib $T/; done
cp $P/System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics $T/libCoreGraphics.dylib
cp $P/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
cp $P/usr/lib/libobjc.A.dylib $T/libobjc.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/libswiftCoreGraphics.dylib $L/swift/overlays/CoreGraphics.o \
  $T/libswiftCore.dylib $T/libswiftDarwin.dylib $T/libswiftObjectiveC.dylib $T/libswiftCoreFoundation.dylib $T/libCoreGraphics.dylib \
  $T/libCoreFoundation.dylib $T/libobjc.dylib -L$T -Wl,-install_name,/usr/lib/swift/libswiftCoreGraphics.dylib \
  -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -10
cp $T/libswiftCoreGraphics.dylib $P/usr/lib/swift/libswiftCoreGraphics.dylib
echo "linked libswiftCoreGraphics.dylib $(stat -c %s $T/libswiftCoreGraphics.dylib)"
