#!/bin/bash
# LogicBridge: CoreAudio, CoreMIDI, AudioToolbox (+ AudioUnit re-exporting AudioToolbox) guest frameworks.
set -e
D=$(cd $(dirname $0) && pwd); R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; F=$R/System/Library/Frameworks
FL="$(cat ~/lbtools/cgbackend.flags) -Wno-error"
build() { # name source
  mkdir -p ~/src/coco-obj/LB$1 $F/$1.framework/Versions/A; rm -f ~/src/coco-obj/LB$1/*.o
  python3 -m ziglang cc $FL -x c -c $D/$2 -o ~/src/coco-obj/LB$1/$1.o
  bash ~/lbtools/coclink.sh LB$1 /System/Library/Frameworks/$1.framework/Versions/A/$1 $F/$1.framework/Versions/A/$1
}
build CoreAudio lb_coreaudio.c
build CoreMIDI lb_coremidi.c
build AudioToolbox lb_audiotoolbox.c
mkdir -p ~/src/coco-obj/LBAudioUnit $F/AudioUnit.framework/Versions/A
echo 'int lb_audiounit_umbrella = 1;' > /tmp/au.c && python3 -m ziglang cc -target x86_64-macos.13.0 -c /tmp/au.c -o ~/src/coco-obj/LBAudioUnit/au.o
LB_LINK_DYLIBS="$F/AudioToolbox.framework/Versions/A/AudioToolbox" LB_REEXPORT="/System/Library/Frameworks/AudioToolbox.framework/Versions/A/AudioToolbox" \
  bash ~/lbtools/coclink.sh LBAudioUnit /System/Library/Frameworks/AudioUnit.framework/Versions/A/AudioUnit $F/AudioUnit.framework/Versions/A/AudioUnit
echo built
