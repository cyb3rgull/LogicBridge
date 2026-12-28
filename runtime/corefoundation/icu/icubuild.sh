#!/bin/bash
# LogicBridge: build swift-foundation-icu (ICU with _foundation_unicode headers) as x86_64 Mach-O objects.
S=$HOME/src/foundation-icu/icuSources; O=$HOME/src/icu-obj; mkdir -p $O
export FLAGS="-O1 -g0 -std=gnu++17 -I$S/include -I$S/common -I$S/i18n -I$S/io -I$S/include/_foundation_unicode \
 -DU_ATTRIBUTE_DEPRECATED= -DU_SHOW_CPLUSPLUS_API=1 -DU_SHOW_INTERNAL_API=1 -DU_STATIC_IMPLEMENTATION -DU_TIMEZONE=timezone \
 -DU_TIMEZONE_PACKAGE=\"icutz44l\" -DFORTIFY_SOURCE=2 -DSTD_INSPIRED -DMAC_OS_X_VERSION_MIN_REQUIRED=101500 \
 -DU_HAVE_STRTOD_L=1 -DU_HAVE_XLOCALE_H=1 -DU_HAVE_STRING_VIEW=1 -DU_DISABLE_RENAMING=1 -DU_COMBINED_IMPLEMENTATION \
 -DU_COMMON_IMPLEMENTATION -DU_I18N_IMPLEMENTATION -DU_IO_IMPLEMENTATION -DICU_DATA_DIR=\"/usr/share/icu/\" -DUSE_PACKAGE_DATA=1 \
 -DAPPLE_ICU_CHANGES=1 -DUCHAR_TYPE=char16_t -DU_PLATFORM_IS_DARWIN_BASED=0 -Wno-deprecated-declarations -Wno-unused-command-line-argument"
export S O
one() { f=$1; b=$(echo $f | tr / _); b=${b%.cpp}; [ -f $O/$b.o ] && exit 0
  python3 -m ziglang c++ -target x86_64-macos.12.0 $FLAGS -c $S/$f -o $O/$b.o 2>$O/$b.err || echo "FAIL $f"; }
export -f one
cd $S; find common i18n io -name "*.cpp" | sort > $O/list.txt
N=${N:-200}; head -n $N $O/list.txt | xargs -P $(nproc) -I{} bash -c 'one {}'
echo "objs=$(ls $O/*.o 2>/dev/null | wc -l) of $(wc -l < $O/list.txt)"
