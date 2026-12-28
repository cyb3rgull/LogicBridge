#!/bin/bash
# LogicBridge: libswift_DarwinFoundation1.dylib for Logic 13 (SDK 27). Since the macOS 26 SDK the Darwin overlay's
# Foundation-level symbols (e.g. Darwin.errno) live in libswift_DarwinFoundation1; our libswiftDarwin still exports
# them, so this image re-exports libswiftDarwin under the new install name (LC_REEXPORT_DYLIB), like Apple's split.
set -e
P=$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4; T=$(mktemp -d); cd $T
cp $P/usr/lib/swift/libswiftDarwin.dylib .
echo 'void lb_swift_DarwinFoundation1_placeholder(void) {}' > s.c
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o libswift_DarwinFoundation1.dylib s.c ./libswiftDarwin.dylib \
  -Wl,-install_name,/usr/lib/swift/libswift_DarwinFoundation1.dylib -Wl,-undefined,dynamic_lookup
python3 - <<'PY'
import lief; lief.logging.disable()
b = lief.MachO.parse('libswift_DarwinFoundation1.dylib').at(0)
for lib in b.libraries:
    if lib.name.endswith('libswiftDarwin.dylib'): lib.command = lief.MachO.LoadCommand.TYPE.REEXPORT_DYLIB
b.write('libswift_DarwinFoundation1.dylib')
PY
cp libswift_DarwinFoundation1.dylib $P/usr/lib/swift/; rm -rf $T; echo installed
