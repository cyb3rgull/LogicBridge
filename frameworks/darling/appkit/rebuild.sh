#!/bin/bash
# LogicBridge: recompile single darling-cocotron AppKit sources (paths relative to AppKit/) with the prefix includes
# AppKit's CMakeLists sets, then relink CoreGraphics/AppKit. A source that fails to compile stops the script: cocobuild
# removes the object of a failed file, and a link without it would silently drop its symbols.
# Usage: rebuild.sh NSApplication.m nib.subproj/Foo.m ...
set -e
B=$(cd $(dirname $0) && pwd)
rm -f ~/src/coco-obj/AppKit/*.err
COCO_FILES="$*" bash ~/lbtools/cocobuild.sh AppKit AppKit_sources -include math.h -include stdlib.h \
  -include CoreFoundation/CoreFoundation.h -include Foundation/Foundation.h -Wno-nonportable-include-path -Wno-deprecated-objc-isa-usage
if ls ~/src/coco-obj/AppKit/*.err >/dev/null 2>&1; then
  for f in ~/src/coco-obj/AppKit/*.err; do echo "FAILED $f"; grep -m5 "error" $f; done; exit 1
fi
bash $B/../backend/relink_ui.sh 2>&1 | grep -v warning | grep -i "error\|relinked"
