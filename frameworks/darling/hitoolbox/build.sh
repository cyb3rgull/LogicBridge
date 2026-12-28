#!/bin/bash
# LogicBridge: the event-loop/text-input subset of Darling's HIToolbox (darling/src/frameworks/Carbon/HIToolbox)
# plus lb_hit_stubs.c, linked as Carbon.framework/.../HIToolbox; Carbon.framework/Versions/A/Carbon re-exports it.
set -e
D=$(cd $(dirname $0) && pwd); S=$HOME/src/darling/src/frameworks/Carbon/HIToolbox; O=$HOME/src/coco-obj/HIToolbox; mkdir -p $O
FL="$(cat $D/hiflags.txt) -I$S/src -I$S/include -Wno-implicit-function-declaration"
cd $S/src
for f in CarbonEvents.c CarbonEventsCore.c CarbonEventLoop.c CarbonEventQueue.c CarbonEventStream.c CarbonEventTargets.c \
         TextInputSources.c LowMemToolbox.c MouseTracking.c CarbonApplicationEvents.c ClassicEvents.c constants.c; do
  python3 -m ziglang cc $FL -x objective-c -c $f -o $O/${f%.*}.o
done
python3 -m ziglang c++ $FL -x objective-c++ -std=gnu++17 -c Events.cpp -o $O/Events.o
python3 -m ziglang cc $FL -x objective-c -c $D/lb_hit_stubs.c -o $O/lb_hit_stubs.o
R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; F=$R/System/Library/Frameworks
H=/System/Library/Frameworks/Carbon.framework/Versions/A/Frameworks/HIToolbox.framework/Versions/A/HIToolbox
LB_LINK_DYLIBS="$F/CoreGraphics.framework/Versions/A/CoreGraphics" bash ~/lbtools/coclink.sh HIToolbox $H $R$H $R/usr/lib/libc++.1.dylib
