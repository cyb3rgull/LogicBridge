#!/bin/bash
# LogicBridge: compile darling-corefoundation for x86_64 macOS (objc4 + LBMacSDK) with zig.
# Usage: dcfbuild.sh [file...]   (default: all sources). Errors per file in $OUT/<name>.err
source $(dirname $0)/dcfflags.sh
cd $SRC
files="$@"
if [ -z "$files" ]; then
  files=$(python3 - <<'PY'
import re
s=open('CMakeLists.txt').read()
m=re.search(r'set\(cf_c_sources(.*?)\)',s,re.S).group(1).split()
m2=re.search(r'set\(cf_sources(.*?)\)',s,re.S).group(1).split()
print(' '.join(x for x in m+m2 if not x.startswith('$') and not x.startswith('#') and x not in ('CFStubs.m',)))
PY
)
fi
build() {
  f=$1; n=$(basename $f); n=${n%.*}
  case $f in *.c) lang="-x objective-c";; *.m) lang="-x objective-c";; *.S) lang="";; esac
  flags="$CFLAGS"
  case $f in *.S) flags=$(echo "$CFLAGS" | sed 's/ -include [^ ]*//g');; esac
  python3 -m ziglang cc $flags $lang -c $f -o $OUT/$n.o 2> $OUT/$n.err && rm -f $OUT/$n.err || rm -f $OUT/$n.o
}
export -f build; export CFLAGS OUT
printf '%s\n' $files | xargs -P 8 -I{} bash -c 'build {}'
echo "built=$(ls $OUT/*.o 2>/dev/null | wc -l) failed=$(ls $OUT/*.err 2>/dev/null | wc -l)"
