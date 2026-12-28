#!/bin/bash
# LogicBridge: build one of Darling's framework implementations (darling/src/frameworks/<Name>) as a guest framework.
# Usage: build_fw.sh <Name> [Version=A] [extra link dylibs...]   Objects: ~/src/coco-obj/fw-<Name>; failures listed, not fatal.
N=$1; V=${2:-A}; shift; shift 2>/dev/null
D=$(cd $(dirname $0) && pwd); L=$(cd $D/../.. && pwd); S=$HOME/src/darling/src/frameworks/$N; O=$HOME/src/coco-obj/fw-$N; mkdir -p $O
INC=""; for d in $(find $S -type d \( -name include -o -name Headers -o -name src -o -name private_include \) 2>/dev/null); do INC="$INC -I$d"; done
# -fobjc-weak: __weak ivars/properties in manually reference-counted sources (objc4 supports them).
export FL="$(cat $L/darling/hitoolbox/hiflags.txt) -I$S $INC -fobjc-weak -Wno-implicit-function-declaration -Wno-objc-property-no-attribute $LB_FW_CFLAGS"
export O S
one() { f=$1; n=$(echo ${f#$S/} | sed 's#/#_#g'); n=${n%.*}
  case $f in *.cpp|*.mm) python3 -m ziglang c++ -x objective-c++ -std=gnu++17 $FL -c $f -o $O/$n.o 2> $O/$n.err;;
             *) python3 -m ziglang cc -x objective-c $FL -c $f -o $O/$n.o 2> $O/$n.err;; esac && rm -f $O/$n.err || rm -f $O/$n.o; }
export -f one
rm -f $O/*.err
find $S \( -name "*.m" -o -name "*.c" -o -name "*.cpp" -o -name "*.mm" \) ! -path "*/tests/*" ! -path "*/test/*" ! -name "*test*" | xargs -P 8 -I{} bash -c 'one {}'
# LB_FW_EXTRA: additional LogicBridge sources (absolute paths) compiled into the framework.
for x in $LB_FW_EXTRA; do n=lbextra_$(basename ${x%.*}); python3 -m ziglang cc -x objective-c $FL -c $x -o $O/$n.o 2> $O/$n.err && rm -f $O/$n.err || rm -f $O/$n.o; done
echo "$N: built=$(ls $O/*.o 2>/dev/null | wc -l) failed=$(ls $O/*.err 2>/dev/null | wc -l)"
[ "$(ls $O/*.o 2>/dev/null | wc -l)" = 0 ] && exit 1
R=$L/prefix-objc4; I=/System/Library/Frameworks/$N.framework/Versions/$V/$N; mkdir -p "$(dirname $R$I)"
F=$R/System/Library/Frameworks
LB_LINK_DYLIBS="$F/CoreGraphics.framework/Versions/A/CoreGraphics $F/AppKit.framework/Versions/C/AppKit $F/QuartzCore.framework/Versions/A/QuartzCore $R/usr/lib/libc++.1.dylib $*" \
  bash ~/lbtools/coclink.sh fw-$N $I $R$I 2>&1 | grep -v warning | grep -i "error\|duplicate" | head -5
ls -la $R$I | awk '{print "linked", $5, $NF}'
