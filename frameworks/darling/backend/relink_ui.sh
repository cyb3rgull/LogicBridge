#!/bin/bash
# LogicBridge: rebuild the Win32 backends into CoreGraphics and AppKit and relink both into the guest prefix.
# Needs the darling-cocotron objects of ~/src/coco-obj (cocobuild.sh) and ~/lbtools (VM tools).
set -e
B=$(cd $(dirname $0) && pwd); C=$HOME/src/darling-cocotron
R=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; F=$R/System/Library/Frameworks; PF=$R/System/Library/PrivateFrameworks
cd $C/CoreGraphics && python3 -m ziglang cc $(cat ~/lbtools/cgbackend.flags) -c $B/CGSWin32.m -o ~/src/coco-obj/CoreGraphics/CGSWin32.o
mkdir -p $C/AppKit/Win32.backend && cp $B/Win32Display.m $C/AppKit/Win32.backend/
cd $C/AppKit/Win32.backend && python3 -m ziglang cc $(cat ~/lbtools/akbackend.flags) -c Win32Display.m -o ~/src/coco-obj/AppKit/Win32Display.o
# LogicBridge additions to AppKit that are not backend code (darling/appkit/lb_*.m)
for x in $B/../appkit/lb_*.m; do python3 -m ziglang cc $(cat ~/lbtools/akbackend.flags) -c $x -o ~/src/coco-obj/AppKit/$(basename ${x%.m}).o; done
for x in $B/../appkit/lb_*.c; do python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -Wno-everything -c $x -o ~/src/coco-obj/AppKit/$(basename ${x%.c}).o; done
mkdir -p /tmp/bk
# The Swift overlay of CoreGraphics is part of the framework binary itself, as on macOS 13 and later (Logic's frameworks
# bind CGContext.move(to:) etc. to CoreGraphics.framework, not to a libswiftCoreGraphics.dylib). Object: swift/overlays/
# CoreGraphics.o (work/swift-overlay-gen/CoreGraphics/CoreGraphicsOverlay.swift, built with ~/lbtools/overlay.sh).
SW=$R/usr/lib/swift; SWOBJ=$B/../../swift/overlays/CoreGraphics.o; SWLIBS=""
if [ -f $SWOBJ ]; then SWLIBS="$SWOBJ $SW/libswiftCore.dylib $SW/libswiftDarwin.dylib $SW/libswiftObjectiveC.dylib $SW/libswiftCoreFoundation.dylib"; fi
LB_LINK_DYLIBS="$PF/Onyx2D.framework/Versions/A/Onyx2D" bash ~/lbtools/coclink.sh CoreGraphics /System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics /tmp/bk/CoreGraphics $SWLIBS
cp /tmp/bk/CoreGraphics $F/CoreGraphics.framework/Versions/A/CoreGraphics
LB_LINK_DYLIBS="$PF/CollectionViewCore.framework/Versions/A/CollectionViewCore $PF/CoreAutoLayout.framework/Versions/A/CoreAutoLayout $F/CoreGraphics.framework/Versions/A/CoreGraphics $F/CoreText.framework/Versions/A/CoreText $PF/Onyx2D.framework/Versions/A/Onyx2D $F/QuartzCore.framework/Versions/A/QuartzCore $PF/UIFoundation.framework/Versions/A/UIFoundation $F/Carbon.framework/Versions/A/Frameworks/HIToolbox.framework/Versions/A/HIToolbox" \
LB_REEXPORT="/System/Library/PrivateFrameworks/CollectionViewCore.framework/Versions/A/CollectionViewCore /System/Library/PrivateFrameworks/UIFoundation.framework/Versions/A/UIFoundation" \
  bash ~/lbtools/coclink.sh AppKit /System/Library/Frameworks/AppKit.framework/Versions/C/AppKit /tmp/bk/AppKit $R/usr/lib/libc++.1.dylib $R/usr/lib/liblbuicompat.dylib
cp /tmp/bk/AppKit $F/AppKit.framework/Versions/C/AppKit
echo relinked
