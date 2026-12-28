#!/bin/bash
# LogicBridge: relink UIFoundation (objects of ~/src/coco-obj/UIFoundation, built with cocobuild.sh UIFoundation
# UIFoundation_sources -include Foundation/Foundation.h) into the guest prefix.
set -e
R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; F=$R/System/Library/Frameworks; PF=$R/System/Library/PrivateFrameworks
mkdir -p /tmp/bk
LB_LINK_DYLIBS="$PF/CoreAutoLayout.framework/Versions/A/CoreAutoLayout $F/CoreGraphics.framework/Versions/A/CoreGraphics $F/CoreText.framework/Versions/A/CoreText $PF/Onyx2D.framework/Versions/A/Onyx2D $F/QuartzCore.framework/Versions/A/QuartzCore" \
  bash ~/lbtools/coclink.sh UIFoundation /System/Library/PrivateFrameworks/UIFoundation.framework/Versions/A/UIFoundation /tmp/bk/UIFoundation
cp /tmp/bk/UIFoundation $PF/UIFoundation.framework/Versions/A/UIFoundation
echo relinked UIFoundation
