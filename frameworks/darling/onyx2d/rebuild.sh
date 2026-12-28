#!/bin/bash
# LogicBridge: recompile single darling-cocotron Onyx2D sources (paths relative to Onyx2D/) and relink Onyx2D (with the
# static FreeType, fontconfig, expat, png, tiff, jpeg and gif libraries, as before). The result is /tmp/bk/Onyx2D; it is
# installed only when its exported symbol count is not lower than the installed one.
set -e
R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; PF=$R/System/Library/PrivateFrameworks
I=$HOME/src/3p-install/lib
rm -f ~/src/coco-obj/Onyx2D/*.err
COCO_FILES="$*" bash ~/lbtools/cocobuild.sh Onyx2D Onyx2D_sources -include math.h -include stdlib.h \
  -include CoreFoundation/CoreFoundation.h -include Foundation/Foundation.h -Wno-nonportable-include-path \
  -include $HOME/src/3p/behdad_fontconfig/fontconfig/fontconfig.h
# O2Font_freetype.m uses the declarations of a newer fontconfig than the one linked (FC_VARIABLE, FC_COLOR,
# FcConfigParseAndLoadFromMemory): the newer header is included first, and lb_fontconfig_compat.c supplies the function.
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -c $(dirname $0)/lb_fontconfig_compat.c -o ~/src/coco-obj/Onyx2D/lb_fontconfig_compat.o
if ls ~/src/coco-obj/Onyx2D/*.err >/dev/null 2>&1; then
  for f in ~/src/coco-obj/Onyx2D/*.err; do echo "FAILED $f"; grep -m5 "error" $f; done; exit 1
fi
mkdir -p /tmp/bk
bash ~/lbtools/coclink.sh Onyx2D /System/Library/PrivateFrameworks/Onyx2D.framework/Versions/A/Onyx2D /tmp/bk/Onyx2D \
  $I/libfreetype.a $I/libfontconfig.a $I/libexpat.a $I/libpng.a $I/libtiff.a $I/libjpeg.a $I/libgif.a 2>&1 | grep -v warning | grep -i error || true
[ -s /tmp/bk/Onyx2D ] || { echo "link failed"; exit 1; }
cp $PF/Onyx2D.framework/Versions/A/Onyx2D /tmp/bk/Onyx2D.installed
python3 - <<'PY'
import lief,sys
lief.logging.disable()
n=[len(list(lief.MachO.parse(p).at(0).exported_symbols)) for p in ('/tmp/bk/Onyx2D.installed','/tmp/bk/Onyx2D')]
print('exports installed/new:',n)
sys.exit(0 if n[1]>=n[0] else 1)
PY
cp /tmp/bk/Onyx2D $PF/Onyx2D.framework/Versions/A/Onyx2D
echo "installed Onyx2D"
