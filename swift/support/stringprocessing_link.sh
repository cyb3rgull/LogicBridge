#!/bin/sh
# LogicBridge: link libswift_RegexParser.dylib and libswift_StringProcessing.dylib (swift-experimental-string-processing,
# tag swift-6.4.3-RELEASE) from the objects scripts/swift_module.ps1 builds on Windows, plus the _CUnicode C sources.
# Usage: stringprocessing_link.sh <work/apple/swift-string-processing-6.4.3> <prefix>
set -e
SRC=$1; PFX=$2; HERE=$(cd "$(dirname "$0")" && pwd); MOD=$HERE/../modules
T=$(mktemp -d)
for f in libc++.1.dylib libobjc.A.dylib swift/libswiftCore.dylib libSystem.B.dylib; do cp "$PFX/usr/lib/$f" "$T/" 2>/dev/null || true; done
for c in "$SRC"/Sources/_CUnicode/*.c; do
  python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -I"$SRC/Sources/_CUnicode/include" -c "$c" -o "$T/$(basename "$c" .c).o"
done
python3 -m ziglang cc -target x86_64-macos.13.0 -shared -o "$PFX/usr/lib/swift/libswift_RegexParser.dylib" "$MOD/_RegexParser.o" \
  "$T/libswiftCore.dylib" "$T/libobjc.A.dylib" -Wl,-undefined,dynamic_lookup -Wl,-install_name,/usr/lib/swift/libswift_RegexParser.dylib -Wl,-current_version,6.4.3 -Wl,-compatibility_version,1.0.0
cp "$PFX/usr/lib/swift/libswift_RegexParser.dylib" "$T/"
python3 -m ziglang cc -target x86_64-macos.13.0 -shared -o "$PFX/usr/lib/swift/libswift_StringProcessing.dylib" "$MOD/_StringProcessing.o" "$T"/Unicode*.o \
  "$T/libswift_RegexParser.dylib" "$T/libswiftCore.dylib" "$T/libobjc.A.dylib" -Wl,-undefined,dynamic_lookup -Wl,-install_name,/usr/lib/swift/libswift_StringProcessing.dylib \
  -Wl,-current_version,6.4.3 -Wl,-compatibility_version,1.0.0
rm -rf "$T"
echo "linked libswift_RegexParser and libswift_StringProcessing"
