#!/bin/sh
# LogicBridge: link the Swift guest tests (objects from scripts/swift_test.ps1) into bin/.
set -e
LB=$1; T=$(mktemp -d)
for f in libobjc.A.dylib swift/libswiftCore.dylib swift/libswift_Concurrency.dylib; do cp "$LB/prefix-objc4/usr/lib/$f" "$T/"; done
python3 -m ziglang cc -target x86_64-macos.13.0 "$LB/swift/probe/swift_guest.o" "$T/libswiftCore.dylib" "$T/libobjc.A.dylib" -o "$LB/bin/swift_guest.macho"
python3 -m ziglang cc -target x86_64-macos.13.0 "$LB/swift/probe/swift_async.o" "$T/libswift_Concurrency.dylib" "$T/libswiftCore.dylib" "$T/libobjc.A.dylib" -o "$LB/bin/swift_async.macho"
rm -rf "$T"
