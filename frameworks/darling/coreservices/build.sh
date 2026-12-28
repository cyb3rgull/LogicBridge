#!/bin/bash
# LogicBridge: CoreServices.framework for the guest from Darling's CoreServices sources (CarbonCore subset, AE,
# Metadata, constants) + LogicBridge shims (FSRef registry, ICU-C collator, FSEvents/UT extras). Re-exports
# liblbuicompat (LaunchServices/UTType). Install name /System/Library/Frameworks/CoreServices.framework/Versions/A/CoreServices.
set -e
D=$(cd $(dirname $0) && pwd); L=$(cd $D/../.. && pwd); S=$HOME/src/darling/src/frameworks/CoreServices
O=$HOME/src/coco-obj/CoreServices; T=$HOME/src/coco-obj/CoreServices-src; mkdir -p $O $T
FL="-I$D/include -iframework $HOME/src/LBMacSDK/System/Library/Frameworks $(sed "s#$HOME#$HOME#g" $L/darling/hitoolbox/hiflags.txt) -I$S/src/CarbonCore -I$S/include -I$S/src -I$S -Wno-implicit-function-declaration"
# Darling's MDQuery.c defines some MDQuery constants/functions itself since later commits; ours then step aside.
grep -q "MDQuerySetSortComparator" $S/src/Metadata/MDQuery.c && FL="$FL -DLB_DARLING_MDQUERY_EXTRAS=1"
# patched copies
sed '22,23d; 30,198d' $S/src/CarbonCore/UnicodeUtilities.cpp > $T/UnicodeUtilities.cpp
sed 's|#include <unicode/normalizer2.h>|#include <unicode/unorm2.h>|' $S/src/CarbonCore/TextEncodingConverter.cpp > $T/TextEncodingConverter.cpp
cc_one() { local src=$1 n=$(basename ${1%.*})
  case $src in *.cpp) python3 -m ziglang c++ -x objective-c++ -std=gnu++17 $FL -I$S/src/CarbonCore -c $src -o $O/$n.o;;
               *) python3 -m ziglang cc -x objective-c $FL -c $src -o $O/$n.o;; esac; }
cd $S/src
for f in CarbonCore/OSUtils.cpp CarbonCore/MacMemory.cpp CarbonCore/Multiprocessing.cpp CarbonCore/FileManager.cpp \
         CarbonCore/DateTimeUtils.cpp CarbonCore/Components.cpp CarbonCore/DriverSynchronization.cpp CarbonCore/TextCommon.cpp \
         CarbonCore/BackupCore.c CarbonCore/CFMLoaderHook.c CarbonCore/MacRecordHeap.c CarbonCore/MachineExceptions.c \
         CarbonCore/MixedModeCallable.c CarbonCore/CodeFragments.cpp CarbonCore/ComponentManager.cpp CarbonCore/CoreEndian.cpp \
         CarbonCore/CoreServicesPriv.cpp CarbonCore/DateTimeStrings.cpp CarbonCore/Debugging.cpp CarbonCore/DriverServices.cpp \
         CarbonCore/FileManagerHFS.cpp CarbonCore/FileManagerVolumes.cpp CarbonCore/Files.cpp CarbonCore/FixMath.cpp CarbonCore/Gestalt.cpp CarbonCore/MacErrors.cpp \
         CarbonCore/Math64.cpp CarbonCore/MathLib.cpp CarbonCore/Resources.cpp CarbonCore/ResourcesImpl.cpp CarbonCore/Script.cpp \
         CarbonCore/StringCompare.cpp CarbonCore/TextUtils.cpp CarbonCore/Threads.cpp CarbonCore/ToolUtils.cpp \
         CarbonCore/UnicodeConverter.cpp CarbonCore/UserBreak.cpp \
         CarbonCore/Aliases.cpp CarbonCore/Timer.cpp CarbonCore/LowMem.c AE/AEDescriptors.c AE/AEEvents.c AE/AEBuild.c \
         AE/AEStream.c Metadata/MDQuery.c Metadata/MDItem.c $T/UnicodeUtilities.cpp $T/TextEncodingConverter.cpp \
         $D/lb_fsref.c $D/lb_collator.c $D/lb_cs_extra.c $D/lb_cs_constants.c ${CS_EXTRA_SRC}; do
  cc_one $f || { echo "FAIL $f"; exit 1; }
done
R=$L/prefix-objc4; F=$R/System/Library/Frameworks; I=/System/Library/Frameworks/CoreServices.framework/Versions/A/CoreServices
mkdir -p $R/System/Library/Frameworks/CoreServices.framework/Versions/A
LB_LINK_DYLIBS="$R/usr/lib/libicucore.A.dylib $R/usr/lib/liblbuicompat.dylib" LB_REEXPORT="/usr/lib/liblbuicompat.dylib" \
  bash $L/scripts/coclink.sh CoreServices $I $O.new $R/usr/lib/libc++.1.dylib
# install only if no export of the installed framework went missing
python3 $L/scripts/exports.py $R$I > $O.old.txt; python3 $L/scripts/exports.py $O.new > $O.new.txt
# LB_ALLOW_MISSING_RX: exports that may disappear after checking that no image imports them (Runde 67: a Darling-internal
# C++ helper and a libc++ template instance with the older toolchain's ABI tag; imported by nothing in prefix, Logic 12/13).
miss=$(comm -23 $O.old.txt $O.new.txt | grep -Ev "${LB_ALLOW_MISSING_RX:-^$}" | wc -l); echo "exports old=$(wc -l < $O.old.txt) new=$(wc -l < $O.new.txt) missing=$miss"
[ "$miss" = "0" ] || { comm -23 $O.old.txt $O.new.txt | head; echo "NOT installed"; exit 1; }
[ -n "$LB_DRY" ] && { echo "dry run"; exit 0; }
cp $R$I $R$I.prev; cp $O.new $R$I
echo "built $I"
