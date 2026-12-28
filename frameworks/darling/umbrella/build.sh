#!/bin/bash
# LogicBridge: umbrella frameworks that re-export existing guest images (zig cannot emit re-exports; LIEF rewrites
# LC_LOAD_DYLIB to LC_REEXPORT_DYLIB, which the Wintosh loader follows).
set -e
D=$(cd $(dirname $0) && pwd); R=$(cd $D/../.. && pwd)/prefix-objc4; F=/System/Library/Frameworks; T=$(mktemp -d)
umbrella() { # install-name source-or-none reexported-install-names...
  local name=$1 src=$2; shift 2; local libs=() i=0
  # ONLY=<part of the name> builds just that umbrella (a rebuilt file loses the top-level hard link of its framework)
  [ -z "$ONLY" ] || [[ "$name" == *"$ONLY"* ]] || return 0
  for n in "$@"; do cp "$R$n" $T/lib$i.dylib; libs+=($T/lib$i.dylib); i=$((i+1)); done
  local objs=""; if [ "$src" != none ]; then python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -c $src -o $T/x.o \
      -isysroot $HOME/src/LBMacSDK -I$HOME/src/darling-corefoundation/include -w -Wno-error -Wno-undef-prefix; objs=$T/x.o; fi
  [ -n "$objs" ] || { echo 'static int lb_umbrella;' > $T/e.c; python3 -m ziglang cc -target x86_64-macos.13.0 -c $T/e.c -o $T/e.o; objs=$T/e.o; }
  mkdir -p "$(dirname "$R$name")"
  python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o "$R$name" $objs "${libs[@]}" -Wl,-install_name,$name -Wl,-undefined,dynamic_lookup
  python3 - "$R$name" "$@" <<'PY'
import sys, lief
lief.logging.disable()
b = lief.MachO.parse(sys.argv[1]).at(0)
for lib in b.libraries:
    if lib.name in sys.argv[2:] and 'CoreFoundation' not in lib.name: lib.command = lief.MachO.LoadCommand.TYPE.REEXPORT_DYLIB
b.write(sys.argv[1])
print(sys.argv[1].split('/')[-1], 'reexports', sum(1 for l in b.libraries if l.command == lief.MachO.LoadCommand.TYPE.REEXPORT_DYLIB))
PY
}
umbrella $F/ApplicationServices.framework/Versions/A/ApplicationServices $D/lb_appservices.c \
  $F/CoreGraphics.framework/Versions/A/CoreGraphics $F/CoreText.framework/Versions/A/CoreText \
  $F/CoreServices.framework/Versions/A/CoreServices $F/Carbon.framework/Versions/A/Frameworks/HIToolbox.framework/Versions/A/HIToolbox \
  /usr/lib/liblbuicompat.dylib
umbrella $F/Cocoa.framework/Versions/A/Cocoa none \
  $F/AppKit.framework/Versions/C/AppKit $F/Foundation.framework/Versions/C/Foundation
umbrella $F/IOKit.framework/Versions/A/IOKit $D/lb_iokit.c \
  $F/CoreFoundation.framework/Versions/A/CoreFoundation /usr/lib/liblbuicompat.dylib
# ImageIO: Logic's frameworks import the image sources from ImageIO.framework by two-level name. Without this framework the
# loader fell back to the Wintosh host stand-in, whose objects are not the guest's (no image file could be read).
umbrella $F/ImageIO.framework/Versions/A/ImageIO none /usr/lib/liblbuicompat.dylib
[ -n "$ONLY" ] && [[ "ImageIO" != *"$ONLY"* ]] || cp "$R$F/ImageIO.framework/Versions/A/ImageIO" "$R$F/ImageIO.framework/ImageIO"
rm -rf $T
