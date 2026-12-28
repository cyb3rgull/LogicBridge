#!/bin/bash
# LogicBridge: LaunchServices.framework inside CoreServices.framework, where macOS has it
# (CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices; CoreFoundation's NSURL dlopens that path
# for the type identifier of a file). An umbrella-style dylib that re-exports liblbuicompat (UTType/LS functions).
set -e
D=$(cd $(dirname $0) && pwd); L=$(cd $D/../.. && pwd); R=$L/prefix-objc4
CS=$R/System/Library/Frameworks/CoreServices.framework
I=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/LaunchServices
mkdir -p ~/tmp/ls; echo 'int LBLaunchServicesMarker = 1;' > ~/tmp/ls/ls.c
cp $R/usr/lib/liblbuicompat.dylib ~/tmp/ls/liblbuicompat.dylib
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o ~/tmp/ls/LaunchServices ~/tmp/ls/ls.c \
  -Wl,-install_name,$I ~/tmp/ls/liblbuicompat.dylib -Wl,-undefined,dynamic_lookup 2>&1 | grep -v warning | head
python3 - ~/tmp/ls/LaunchServices <<'PY'
import sys, lief
lief.logging.disable()
b = lief.MachO.parse(sys.argv[1]).at(0)
for lib in b.libraries:
    if lib.name.endswith('liblbuicompat.dylib'): lib.command = lief.MachO.LoadCommand.TYPE.REEXPORT_DYLIB
b.write(sys.argv[1])
PY
T=$CS/Versions/A/Frameworks/LaunchServices.framework/Versions/A; mkdir -p $T
cp ~/tmp/ls/LaunchServices $T/LaunchServices
# macOS reaches it through symlinks; here the same file is placed at each spelling
mkdir -p $CS/Versions/A/Frameworks/LaunchServices.framework $CS/Frameworks/LaunchServices.framework/Versions/A
for p in $CS/Versions/A/Frameworks/LaunchServices.framework/LaunchServices $CS/Frameworks/LaunchServices.framework/LaunchServices \
         $CS/Frameworks/LaunchServices.framework/Versions/A/LaunchServices; do cp $T/LaunchServices $p; done
echo "built $I"
