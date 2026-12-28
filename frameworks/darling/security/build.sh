#!/bin/bash
# LogicBridge: build and install the guest Security.framework (lb_security.c; the checks run in the host,
# runtime/lb_security.hpp). Run in the Linux VM (zig).
set -e
source ~/lbtools/dcfflags.sh
D=$(cd $(dirname $0) && pwd)
P=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4
BASE=$(echo "$CFLAGS" | sed 's/-DCF_BUILDING_CF//; s/ -include [^ ]*CoreFoundation_Prefix.h//; s/ -include [^ ]*macros.h//')
mkdir -p ~/src/coco-obj/Security; rm -f ~/src/coco-obj/Security/*.o
python3 -m ziglang cc $BASE -x c -c $D/lb_security.c -o ~/src/coco-obj/Security/lb_security.o
bash ~/lbtools/coclink.sh Security /System/Library/Frameworks/Security.framework/Versions/A/Security /tmp/Security.new
mkdir -p $P/System/Library/Frameworks/Security.framework/Versions/A
cp /tmp/Security.new $P/System/Library/Frameworks/Security.framework/Versions/A/Security
echo installed
