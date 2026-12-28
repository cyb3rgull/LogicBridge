#!/bin/bash
# LogicBridge: link swift/overlays/SwiftUI.o (work/swift-overlay-gen/SwiftUI, compiled with ~/lbtools/overlay.sh SwiftUI)
# as the guest SwiftUI.framework. Swift dependencies are real dylibs on the link line (zig GOT rule, see swiftlink.sh).
set -e
L=$(cd $(dirname $0)/.. && pwd); T=${TMPDIR:-/tmp}/swui-$USER; P=$L/../../../r69/stage/prefix-objc4; S=$P/usr/lib/swift
D=$L/prefix-objc4/System/Library/Frameworks/SwiftUI.framework/Versions/A; mkdir -p $D $T
# zig only accepts libraries with a .dylib extension: frameworks are passed as copies.
cp $P/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation $T/libFoundation.dylib
cp $P/System/Library/Frameworks/Combine.framework/Versions/A/Combine $T/libCombine.dylib
cp $P/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit $T/libAppKit.dylib
cp $P/System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics $T/libCoreGraphics.dylib
cp $P/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
cp $P/usr/lib/libobjc.A.dylib $T/libobjc.dylib
cp $P/System/Library/Frameworks/DeveloperToolsSupport.framework/Versions/A/DeveloperToolsSupport $T/libDeveloperToolsSupport.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -c "$L/swift/LBMaterial.c" -o "$T/LBMaterial.o"
python3 -m ziglang cc -target x86_64-macos.13.0 -isysroot "${LB_MAC_SDK:-$L/../../../LBMacSDK}" -O2 -c "$L/swift/mask_bridge.c" -o "$T/mask_bridge.o"
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/SwiftUI $L/swift/overlays/SwiftUI.o $T/LBMaterial.o $T/mask_bridge.o \
  $S/libswiftCore.dylib $S/libswiftDarwin.dylib $S/libswiftCoreFoundation.dylib $S/libswiftObjectiveC.dylib $S/libswift_Concurrency.dylib $S/libswiftDispatch.dylib $S/libswiftObservation.dylib $S/libswiftos.dylib $S/libswiftUniformTypeIdentifiers.dylib \
  $T/libDeveloperToolsSupport.dylib $T/libFoundation.dylib $T/libCombine.dylib $T/libAppKit.dylib $T/libCoreGraphics.dylib $T/libCoreFoundation.dylib $T/libobjc.dylib $P/usr/lib/system/libdispatch.dylib \
  -Wl,-install_name,/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI \
  -Wl,-compatibility_version,1.0.0 -Wl,-current_version,6.0.0 -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -10
cp $T/SwiftUI $D/SwiftUI
cp $T/SwiftUI $D/../../SwiftUI   # the top-level entry CFBundle looks for (a hard link made by framework_links.ps1 would go stale)
echo "linked SwiftUI $(stat -c %s $D/SwiftUI)"
# Symbols Apple's SwiftUI exports under a second mangled name (extension context); same function.
python3 $L/scripts/add_symbol_alias.py $D/SwiftUI $T/SwiftUI.alias '_$s7SwiftUI7ForEachVAAE6create_2id7contentACyxq_q0_Gx_s7KeyPathCy7ElementQzq_Gq0_AKctFZ=_$s7SwiftUI7ForEachV6create_2id7contentACyxq_q0_Gx_s7KeyPathCy7ElementQzq_Gq0_AKctFZ'
cp $T/SwiftUI.alias $D/SwiftUI; cp $T/SwiftUI.alias $D/../../SwiftUI
