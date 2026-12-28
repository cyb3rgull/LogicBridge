#!/bin/bash
# LogicBridge: relink QuartzCore (objects of ~/src/coco-obj/QuartzCore, built with cocobuild.sh QuartzCore QuartzCore_sources)
# into the guest prefix. liblbuicompat is on the link line because QuartzCore's CGL imports are flat lookups.
set -e
R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; F=$R/System/Library/Frameworks; PF=$R/System/Library/PrivateFrameworks
mkdir -p /tmp/bk
# LogicBridge additions to QuartzCore (darling/quartzcore/lb_*.m)
B=$(cd $(dirname $0) && pwd); C=$HOME/src/darling-cocotron
for x in $B/../quartzcore/lb_*.m; do (cd $C/QuartzCore && python3 -m ziglang cc $(cat ~/lbtools/akbackend.flags) -I$C/QuartzCore/include -c $x -o ~/src/coco-obj/QuartzCore/$(basename ${x%.m}).o); done
LB_LINK_DYLIBS="$F/CoreGraphics.framework/Versions/A/CoreGraphics $F/CoreText.framework/Versions/A/CoreText $PF/Onyx2D.framework/Versions/A/Onyx2D $R/usr/lib/liblbuicompat.dylib" \
  bash ~/lbtools/coclink.sh QuartzCore /System/Library/Frameworks/QuartzCore.framework/Versions/A/QuartzCore /tmp/bk/QuartzCore
cp /tmp/bk/QuartzCore $F/QuartzCore.framework/Versions/A/QuartzCore
echo relinked QuartzCore
