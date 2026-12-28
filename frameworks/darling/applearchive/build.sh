#!/bin/bash
# LogicBridge: /usr/lib/libAppleArchive.dylib for the guest (see lb_applearchive.c for what it does).
# LZFSE/LZVN decoding: Apple's open-source lzfse (work/apple/lzfse, BSD-3-Clause); zlib from the guest prefix.
set -e
D=$(cd $(dirname $0) && pwd); P=$D/../../prefix-objc4; Z=$D/../../../../work/apple/lzfse; O=${1:-$HOME/src/coco-obj/LBaa}
out=${2:-$P/usr/lib/libAppleArchive.dylib}
mkdir -p $O
for f in lzfse_decode lzfse_decode_base lzfse_fse lzvn_decode_base; do
  python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -fvisibility=hidden -I$Z -c $Z/$f.c -o $O/$f.o
done
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -fvisibility=hidden -I$Z -c $D/lb_applearchive.c -o $O/lb_applearchive.o
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o "$out" $O/lb_applearchive.o \
  $O/lzfse_decode.o $O/lzfse_decode_base.o $O/lzfse_fse.o $O/lzvn_decode_base.o $P/usr/lib/libz.1.dylib \
  -Wl,-install_name,/usr/lib/libAppleArchive.dylib -Wl,-undefined,dynamic_lookup
echo built
