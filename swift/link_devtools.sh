#!/bin/bash
# LogicBridge: link swift/overlays/DeveloperToolsSupport.o (work/swift-overlay-gen/DeveloperToolsSupport, compiled with
# ~/lbtools/overlay.sh DeveloperToolsSupport) as the guest DeveloperToolsSupport.framework.
set -e
L=$LOGICBRIDGE/outputs/LogicBridge; P=$L/prefix-objc4; S=$P/usr/lib/swift
F=$P/System/Library/Frameworks/DeveloperToolsSupport.framework; D=$F/Versions/A; mkdir -p $D /tmp/swdt
cp $P/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation /tmp/swdt/libFoundation.dylib
cp $P/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation /tmp/swdt/libCoreFoundation.dylib
cp $P/usr/lib/libobjc.A.dylib /tmp/swdt/libobjc.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o /tmp/swdt/DeveloperToolsSupport $L/swift/overlays/DeveloperToolsSupport.o \
  $S/libswiftCore.dylib $S/libswiftDarwin.dylib $S/libswiftCoreFoundation.dylib $S/libswiftObjectiveC.dylib $S/libswift_Concurrency.dylib $S/libswiftDispatch.dylib \
  /tmp/swdt/libFoundation.dylib /tmp/swdt/libCoreFoundation.dylib /tmp/swdt/libobjc.dylib \
  -Wl,-install_name,/System/Library/Frameworks/DeveloperToolsSupport.framework/Versions/A/DeveloperToolsSupport \
  -Wl,-compatibility_version,1.0.0 -Wl,-current_version,1.0.0 -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -10
cp /tmp/swdt/DeveloperToolsSupport $D/DeveloperToolsSupport
echo "linked DeveloperToolsSupport $(stat -c %s $D/DeveloperToolsSupport)"
cp $D/DeveloperToolsSupport $F/DeveloperToolsSupport
