#!/bin/bash
# LogicBridge: CoreData.framework = darling-cocotron CoreData (objects in ~/src/coco-obj/CoreData, built with
# cocobuild.sh CoreData CoreData_sources) + lb_coredata_extra.m + the Swift overlay object (swift/overlays/CoreData.o).
set -e
D=$(cd $(dirname $0) && pwd); L=$(cd $D/../.. && pwd); P=$L/prefix-objc4; S=$P/usr/lib/swift
python3 -m ziglang cc -x objective-c -iframework $HOME/src/LBMacSDK/System/Library/Frameworks $(sed "s#$HOME#$HOME#g" $L/darling/hitoolbox/hiflags.txt) -I$HOME/src/darling-cocotron/CoreData/include \
  -I$HOME/src/darling-cocotron/CoreData -c $D/lb_coredata_extra.m -o $HOME/src/coco-obj/CoreData/lb_coredata_extra.o
T=$(mktemp -d)
for n in Core Darwin ObjectiveC Dispatch CoreFoundation; do cp $S/libswift$n.dylib $T/; done
cp $P/System/Library/Frameworks/Combine.framework/Versions/A/Combine $T/libCombine.dylib
cp $P/usr/lib/libsqlite3.dylib $T/
bash $L/scripts/coclink.sh CoreData /System/Library/Frameworks/CoreData.framework/Versions/A/CoreData $T/CoreData $L/swift/overlays/CoreData.o $T/*.dylib
# install only if no export of the installed framework went missing
I=$P/System/Library/Frameworks/CoreData.framework/Versions/A/CoreData
python3 $L/scripts/exports.py $I > $T/old.txt; python3 $L/scripts/exports.py $T/CoreData > $T/new.txt
miss=$(comm -23 $T/old.txt $T/new.txt | wc -l); echo "exports old=$(wc -l < $T/old.txt) new=$(wc -l < $T/new.txt) missing=$miss"
[ "$miss" = "0" ] || { comm -23 $T/old.txt $T/new.txt | head; echo "NOT installed"; exit 1; }
[ -n "$LB_DRY" ] && { echo "dry run"; exit 0; }
cp $I $I.prev; cp $T/CoreData $I
rm -rf $T
echo "built CoreData"

# LogicBridge note: compile CoreData sources with: COCO_FILES="..." bash ~/lbtools/cocobuild.sh CoreData CoreData_sources -include Foundation/Foundation.h -I$HOME/src/sqlite -I$HOME/src/coco-shim
