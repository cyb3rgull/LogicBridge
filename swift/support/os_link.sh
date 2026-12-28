#!/bin/sh
# LogicBridge: link /usr/lib/swift/libswiftos.dylib alone (os overlay object + swift/runtime-extra/lb_os_log.m), same
# command as the os step of lbtools/swiftlink.sh; refuses to install when an export would disappear.
# Usage: os_link.sh <LogicBridge dir> <work dir>
set -e
L=$1; W=$2; P=$L/prefix-objc4; T=$(mktemp -d); S=$P/usr/lib/swift
cp $S/libswiftCore.dylib $S/libswiftDarwin.dylib $S/libswiftObjectiveC.dylib $T/; cp $P/usr/lib/libobjc.A.dylib $T/libobjc.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -fobjc-runtime=macosx-13.0 -isysroot $W/LBMacSDK -c $L/swift/runtime-extra/lb_os_log.m -o $T/oslog.o
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $T/libswiftos.new $L/swift/overlays/os.o $T/oslog.o \
  $T/libswiftCore.dylib $T/libswiftDarwin.dylib $T/libswiftObjectiveC.dylib $T/libobjc.dylib \
  -Wl,-install_name,/usr/lib/swift/libswiftos.dylib -Wl,-undefined,dynamic_lookup 2>&1 | grep -v "^warning" || true
python3 $L/scripts/exports.py $S/libswiftos.dylib | sort > $T/old; python3 $L/scripts/exports.py $T/libswiftos.new | sort > $T/new
M=$(comm -23 $T/old $T/new | wc -l); echo "exports old=$(wc -l < $T/old) new=$(wc -l < $T/new) missing=$M"
[ "$M" = 0 ] || { comm -23 $T/old $T/new | head; exit 1; }
cp $T/libswiftos.new $S/libswiftos.dylib; echo installed
