#!/bin/bash
# LogicBridge: recompile single darling-cocotron QuartzCore sources (paths relative to QuartzCore/) and relink QuartzCore.
set -e
B=$(cd $(dirname $0) && pwd)
rm -f ~/src/coco-obj/QuartzCore/*.err
COCO_FILES="$*" bash ~/lbtools/cocobuild.sh QuartzCore QuartzCore_sources -include math.h -include stdlib.h \
  -include CoreFoundation/CoreFoundation.h -include Foundation/Foundation.h -Wno-nonportable-include-path
if ls ~/src/coco-obj/QuartzCore/*.err >/dev/null 2>&1; then
  for f in ~/src/coco-obj/QuartzCore/*.err; do echo "FAILED $f"; grep -m5 "error" $f; done; exit 1
fi
bash $B/../backend/relink_qc.sh
