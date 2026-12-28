#!/bin/sh
# LogicBridge: link libswift_Concurrency.dylib from the Windows-built objects.
# Usage: concurrency_link.sh <swift-core-build> <swiftcore-objdir> <prefix> <out>
# swiftThreading is linked in statically, as Apple does.
set -e
BLD=$1; CORE=$2; PFX=$3; OUT=$4; HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -c "$HERE/lb_availability.c" -o "$T/lb_availability.o"
find "$BLD/Concurrency" -name "*.o" -exec cp {} "$T/" \;
for f in libc++.1.dylib libobjc.A.dylib system/libdispatch.dylib swift/libswiftCore.dylib; do cp "$PFX/usr/lib/$f" "$T/"; done
python3 -m ziglang cc -target x86_64-macos.13.0 -shared -o "$OUT" "$T"/*.o "$CORE"/Threading_*.o \
  "$T/libswiftCore.dylib" "$T/libobjc.A.dylib" "$T/libc++.1.dylib" "$T/libdispatch.dylib" \
  -Wl,-install_name,/usr/lib/swift/libswift_Concurrency.dylib -Wl,-current_version,6.4.3 -Wl,-compatibility_version,1.0.0
rm -rf "$T"
