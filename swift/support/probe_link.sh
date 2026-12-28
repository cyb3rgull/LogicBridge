#!/bin/sh
# LogicBridge: link a Swift guest probe (object swift/probe/<name>.o from scripts/swift_probe.ps1) into bin/<name>.macho
# against Foundation and every Swift library of the prefix. Usage: probe_link.sh <LogicBridge dir> <name>
set -e
LB=$1; N=$2; T=$(mktemp -d); R="$LB/prefix-objc4"
cp "$R/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation" "$T/Foundation.dylib"   # zig goes by the extension; the install name comes from LC_ID_DYLIB
cp "$R/usr/lib/libobjc.A.dylib" "$R"/usr/lib/swift/*.dylib "$T/"
python3 -m ziglang cc -target x86_64-macos.13.0 "$LB/swift/probe/$N.o" "$T"/*.dylib -o "$T/$N.macho"
cp "$T/$N.macho" "$LB/bin/$N.macho"
