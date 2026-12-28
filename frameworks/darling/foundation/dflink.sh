#!/bin/bash
# LogicBridge: link darling-foundation (objects from dfbuild.sh) into the guest Foundation.
set -e
PFX=$1; DST=$2; FOUT=$HOME/src/df-obj; T=$(mktemp -d)
cp $PFX/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation $T/libCoreFoundation.dylib
for f in libobjc.A.dylib libicucore.A.dylib system/libdispatch.dylib; do cp $PFX/usr/lib/$f $T/; done
cp $T/libobjc.A.dylib $T/libobjc.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $DST $FOUT/*.o \
  $T/libCoreFoundation.dylib $T/libobjc.A.dylib $T/libicucore.A.dylib $T/libdispatch.dylib \
  -Wl,-install_name,/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation \
  -Wl,-compatibility_version,300.0.0 -Wl,-current_version,1349.0.0 -Wl,-undefined,dynamic_lookup
# Apple's Foundation re-exports CoreFoundation and libobjc (zig cannot emit re-exports).
python3 - "$DST" <<'PY'
import sys, lief
lief.logging.disable()
fat = lief.MachO.parse(sys.argv[1]); b = fat.at(0)
for lib in b.libraries:
    if lib.name in ('/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation', '/usr/lib/libobjc.A.dylib'):
        lib.command = lief.MachO.LoadCommand.TYPE.REEXPORT_DYLIB
b.write(sys.argv[1])
PY
rm -rf $T
