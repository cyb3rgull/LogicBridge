#!/bin/bash
# LogicBridge: recompile single darling-cocotron CoreText sources (paths relative to CoreText/) and relink CoreText into
# the guest prefix (FreeType is linked statically, as before). A source that fails to compile stops the script.
# Usage: rebuild.sh KTFont.m ...
set -e
R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; F=$R/System/Library/Frameworks; PF=$R/System/Library/PrivateFrameworks
rm -f ~/src/coco-obj/CoreText/*.err
COCO_FILES="$*" bash ~/lbtools/cocobuild.sh CoreText CoreText_sources -include math.h -include stdlib.h \
  -include CoreFoundation/CoreFoundation.h -include Foundation/Foundation.h -Wno-nonportable-include-path
if ls ~/src/coco-obj/CoreText/*.err >/dev/null 2>&1; then
  for f in ~/src/coco-obj/CoreText/*.err; do echo "FAILED $f"; grep -m5 "error" $f; done; exit 1
fi
mkdir -p /tmp/bk
LB_LINK_DYLIBS="$F/CoreGraphics.framework/Versions/A/CoreGraphics $PF/Onyx2D.framework/Versions/A/Onyx2D" \
  bash ~/lbtools/coclink.sh CoreText /System/Library/Frameworks/CoreText.framework/Versions/A/CoreText /tmp/bk/CoreText $HOME/src/3p-install/lib/libfreetype.a 2>&1 | grep -v warning | grep -i error || true
[ -s /tmp/bk/CoreText ] || { echo "link failed"; exit 1; }
echo "built /tmp/bk/CoreText"
