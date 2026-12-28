#!/bin/sh
# LogicBridge: link the AttributedString function test (object from scripts/as_probe.ps1) into bin/as_probe.macho.
set -e
LB=$1; T=$(mktemp -d); R="$LB/prefix-objc4"
cp "$R/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation" "$T/Foundation.dylib"   # zig goes by the extension; the install name comes from LC_ID_DYLIB
for f in libobjc.A.dylib swift/libswiftCore.dylib swift/libswift_Concurrency.dylib swift/libswiftObjectiveC.dylib swift/libswiftCoreFoundation.dylib swift/libswiftDarwin.dylib swift/libswiftDispatch.dylib; do cp "$R/usr/lib/$f" "$T/"; done
python3 -m ziglang cc -target x86_64-macos.13.0 "$LB/swift/probe/as_probe.o" "$T"/*.dylib -o "$T/as_probe.macho"
cp "$T/as_probe.macho" "$LB/bin/as_probe.macho"
