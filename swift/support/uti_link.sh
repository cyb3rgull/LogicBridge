#!/bin/sh
# LogicBridge: link /usr/lib/swift/libswiftUniformTypeIdentifiers.dylib (overlay object swift/overlays/UniformTypeIdentifiers.o,
# source work/swift-overlay-gen/UniformTypeIdentifiers, request "UniformTypeIdentifiers" for scripts/swift_overlay.ps1).
# Usage: uti_link.sh <LogicBridge dir>
set -e
L=$1; P=$L/prefix-objc4; S=$P/usr/lib/swift; T=$(mktemp -d); F=$P/System/Library/Frameworks
cp $F/Foundation.framework/Versions/C/Foundation $T/libFoundation.dylib
cp $F/UniformTypeIdentifiers.framework/Versions/A/UniformTypeIdentifiers $T/libUTI.dylib
cp $F/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
cp $P/usr/lib/libobjc.A.dylib $T/libobjc.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/out.dylib $L/swift/overlays/UniformTypeIdentifiers.o \
  $S/libswiftCore.dylib $S/libswiftObjectiveC.dylib $S/libswiftDarwin.dylib $S/libswiftCoreFoundation.dylib $S/libswiftDispatch.dylib \
  $T/libFoundation.dylib $T/libUTI.dylib $T/libCoreFoundation.dylib $T/libobjc.dylib \
  -Wl,-install_name,/usr/lib/swift/libswiftUniformTypeIdentifiers.dylib -Wl,-current_version,1.0.0 -Wl,-compatibility_version,1.0.0
cp $T/out.dylib $S/libswiftUniformTypeIdentifiers.dylib; echo "linked libswiftUniformTypeIdentifiers"
