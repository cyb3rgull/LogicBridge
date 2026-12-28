#!/bin/bash
# LogicBridge: compile darling-foundation for x86_64 macOS with zig. Usage: dfbuild.sh [file...]
source $(dirname $0)/dcfflags.sh
FSRC=$HOME/src/darling-foundation; FOUT=$HOME/src/df-obj
FFLAGS=$(echo "$CFLAGS" | sed 's/-DCF_BUILDING_CF//')
FFLAGS="$FFLAGS -include $(cd $(dirname $0) && pwd)/lb_oslog_compat.h -idirafter $HOME/src/darling/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/usr/include -idirafter $HOME/src/darling/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/usr/include/libxml2 -DNSBUILDINGFOUNDATION=1 -I$FSRC/include/Foundation -I$FSRC/src"
cd $FSRC
files="$@"
[ -z "$files" ] && files=$(python3 -c "
import re
s=open('CMakeLists.txt').read()
print(' '.join(x for x in re.search(r'set\(foundation_sources(.*?)\)',s,re.S).group(1).split() if x.endswith(('.m','.c','.mm','.S'))))")
build() {
  f=$1; n=$(echo $f | sed 's#^src/##; s#/#_#g'); n=${n%.*}
  extra=""; case $f in *.c) extra="-x objective-c";; esac
  python3 -m ziglang cc $FFLAGS $extra -c $f -o $FOUT/$n.o 2> $FOUT/$n.err && rm -f $FOUT/$n.err || rm -f $FOUT/$n.o
}
export -f build; export FFLAGS FOUT
printf '%s\n' $files | xargs -P 8 -I{} bash -c 'build {}'
echo "built=$(ls $FOUT/*.o 2>/dev/null | wc -l) failed=$(ls $FOUT/*.err 2>/dev/null | wc -l)"
# LB_FAIL_GUARD: a source that failed to compile has no object any more, and a link without it silently drops its
# symbols (this removed _NSFileErrors.o from Foundation once). Stop here so nothing links against the incomplete set.
if ls $FOUT/*.err >/dev/null 2>&1; then for e in $FOUT/*.err; do echo "FAILED $e"; grep -m3 "error" $e; done; exit 1; fi
