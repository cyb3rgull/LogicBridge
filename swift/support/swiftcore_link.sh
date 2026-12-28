#!/bin/sh
# LogicBridge: link libswiftCore.dylib (objects compiled on Windows by scripts/swift_core.ps1)
# in the Linux helper with zig. Usage: swiftcore_link.sh <objdir> <prefix> <out>
set -e
OBJ=$1; PFX=$2; OUT=$3; HERE=$(cd "$(dirname "$0")" && pwd)
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -c "$HERE/lb_availability.c" -o /tmp/lb_availability.o
cp "$PFX/usr/lib/libc++.1.dylib" "$PFX/usr/lib/libobjc.A.dylib" /tmp/
python3 -m ziglang cc -target x86_64-macos.13.0 -shared -o "$OUT" "$OBJ"/*.o /tmp/lb_availability.o \
  /tmp/libobjc.A.dylib /tmp/libc++.1.dylib -Wl,-install_name,/usr/lib/swift/libswiftCore.dylib \
  -Wl,-current_version,6.4.3 -Wl,-compatibility_version,1.0.0
