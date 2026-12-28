#!/bin/bash
# LogicBridge: /usr/lib/libcurl.4.dylib for the guest (lb_curl.c on the host's WinHTTP transport, runtime/lb_net.hpp).
set -e
D=$(cd $(dirname $0) && pwd); P=$D/../../prefix-objc4; SDK=$HOME/src/darling/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
mkdir -p ~/src/coco-obj/LBcurl; rm -f ~/src/coco-obj/LBcurl/*.o
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -fvisibility=hidden -I$HOME/src/curl-inc -c $D/lb_curl.c -o ~/src/coco-obj/LBcurl/lb_curl.o
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $P/usr/lib/libcurl.4.dylib ~/src/coco-obj/LBcurl/lb_curl.o \
  -Wl,-install_name,/usr/lib/libcurl.4.dylib -Wl,-compatibility_version,7.0.0 -Wl,-current_version,13.0.0 -Wl,-undefined,dynamic_lookup
echo built
