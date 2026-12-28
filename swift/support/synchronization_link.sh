#!/bin/sh
# LogicBridge: link /usr/lib/swift/libswiftSynchronization.dylib (Swift standard library module Synchronization,
# swift-6.4.3) from the object scripts/swift_module.ps1 builds (request: swift/sdk/gen_synchronization.sh).
# Usage: synchronization_link.sh <prefix>
set -e
PFX=$1; HERE=$(cd "$(dirname "$0")" && pwd); MOD=$HERE/../modules; T=$(mktemp -d)
cp "$PFX/usr/lib/swift/libswiftCore.dylib" "$T/"
python3 -m ziglang cc -target x86_64-macos.13.0 -shared -o "$T/libswiftSynchronization.dylib" "$MOD/Synchronization.o" "$T/libswiftCore.dylib" \
  -Wl,-install_name,/usr/lib/swift/libswiftSynchronization.dylib -Wl,-current_version,6.4.3 -Wl,-compatibility_version,1.0.0
cp "$T/libswiftSynchronization.dylib" "$PFX/usr/lib/swift/libswiftSynchronization.dylib"
echo "linked libswiftSynchronization"
