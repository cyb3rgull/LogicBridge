#!/bin/bash
# LogicBridge: build swift-corelibs-foundation's CoreFoundation (C) as x86_64 Mach-O guest.
S=$HOME/src/corelibs-foundation/Sources/CoreFoundation; O=$HOME/src/cf-obj; mkdir -p $O
CC="python3 -m ziglang cc -target x86_64-macos.12.0"
FLAGS="-O2 -g0 -fblocks -I$S/internalInclude -I$S/include -I$O/inc -I$HOME/src/corelibs-dispatch -I$HOME/src/foundation-icu/icuSources/include -DU_DISABLE_RENAMING=1 -DCF_BUILDING_CF -DHAVE_STRUCT_TIMESPEC -DLOGICBRIDGE=1 -DU_SHOW_CPLUSPLUS_API=0 -fconstant-cfstrings -fdollars-in-identifiers -fno-common -fcf-runtime-abi=objc -include $HOME/lbtools/cf_prefix.h -include $S/internalInclude/CoreFoundation_Prefix.h -Wno-shorten-64-to-32 -Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-function -Wno-int-conversion -Wno-switch -Wno-unused-command-line-argument -Wno-macro-redefined -Wno-undef-prefix"
ICU="CFBundle_Locale.c CFDateIntervalFormatter.c CFICUConverters.c CFLocale.c CFLocaleIdentifier.c CFRegularExpression.c CFString.c CFStringTransform.c CFStringUtilities.c CFTimeZone.c CFTimeZone_WindowsMapping.c"
if [ $# -gt 0 ]; then SRCS="$@"; else SRCS=$(cd $S && ls *.c); fi
fail=0; ok=0
for f in $SRCS; do b=$(basename $f .c)
  if ! $CC $FLAGS -c $S/$f -o $O/$b.o 2>$O/$b.err; then echo "FAIL $f $(grep -c 'error:' $O/$b.err)"; fail=$((fail+1)); else ok=$((ok+1)); fi
done
echo "ok=$ok failed=$fail"
