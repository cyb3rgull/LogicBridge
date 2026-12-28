#!/bin/bash
# LogicBridge: AppKit's Swift overlay. swift/overlays/AppKit.o (scripts/swift_overlay.ps1, sources
# work/swift-overlay-gen/AppKit: Apple's swift-5.2.5 overlay parts + LBModernAppKit.swift) is linked into
# /usr/lib/swift/libswiftAppKit.dylib, and the guest AppKit re-exports it (LC_REEXPORT_DYLIB), because binaries built
# against current SDKs bind the overlay's symbols to AppKit.framework itself. The load command is added to the
# installed AppKit without relinking it (darling/appkit-compat/add_load_dylib.py; original kept as AppKit.pre-swiftoverlay).
# Once AppKit is relinked from objects (darling/backend/relink_ui.sh), give the overlay object to that link instead.
set -e
L=$(cd $(dirname $0)/../.. && pwd); P=$L/prefix-objc4; F=$P/System/Library/Frameworks; S=$P/usr/lib/swift
T=$(mktemp -d "${TMPDIR:-/tmp}/swak.XXXXXXXX")
for n in Core _Concurrency Darwin ObjectiveC Dispatch CoreFoundation; do cp $S/libswift$n.dylib $T/; done
cp $P/usr/lib/libobjc.A.dylib $T/libobjc.dylib
cp $F/Foundation.framework/Versions/C/Foundation $T/libFoundation.dylib
cp $F/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
cp $F/CoreGraphics.framework/Versions/A/CoreGraphics $T/libCoreGraphics.dylib
A=$F/AppKit.framework/Versions/C/AppKit
[ -f $A.pre-swiftoverlay ] || cp $A $A.pre-swiftoverlay
cp $A.pre-swiftoverlay $T/libAppKit.dylib
# NSPathControlItem must be present at bind time. Registration in a
# constructor is too late for Swift's typed arrays of Objective-C objects.
SDK="$L/../../work/LBMacSDK"
python3 -m ziglang cc -target x86_64-macos.13.0 -isysroot "$SDK" \
  -idirafter "$SDK/usr/include" -iframework "$SDK/System/Library/Frameworks" \
  -fconstant-cfstrings -fblocks -Wno-nullability-completeness -O2 -g0 \
  -c "$L/darling/appkit/LBPathControlItem.m" -o "$T/path.o"
# every Swift dependency as a real dylib on the link line (zig Mach-O rule, see swiftlink.sh)
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/libswiftAppKit.dylib $L/swift/overlays/AppKit.o "$T/path.o" $T/libswift*.dylib \
  $T/libFoundation.dylib $T/libCoreFoundation.dylib $T/libCoreGraphics.dylib $T/libAppKit.dylib $T/libobjc.dylib \
  -Wl,-install_name,/usr/lib/swift/libswiftAppKit.dylib -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" | head -8
python3 $L/scripts/exports.py $T/libswiftAppKit.dylib > $T/exports.txt; echo "libswiftAppKit exports $(wc -l < $T/exports.txt)"
LB_DROP_FUNCTION_STARTS=1 python3 $L/darling/appkit-compat/add_load_dylib.py $A.pre-swiftoverlay $T/AppKit /usr/lib/swift/libswiftAppKit.dylib reexport
python3 $L/scripts/exports.py $A.pre-swiftoverlay > $T/a.txt; python3 $L/scripts/exports.py $T/AppKit > $T/b.txt
cmp -s $T/a.txt $T/b.txt || { echo "AppKit exports changed - NOT installed"; exit 1; }
[ -n "$LB_DRY" ] && { echo "dry run"; exit 0; }
cp $T/libswiftAppKit.dylib $S/libswiftAppKit.dylib; cp $T/AppKit $A; echo installed
