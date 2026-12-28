#!/bin/sh
# LogicBridge: prepare the Swift standard library's Synchronization module (swift-6.4.3, stdlib/public/Synchronization,
# Darwin source set of its CMakeLists.txt) for scripts/swift_module.ps1, and write swift/modules/request.txt.
#  - the two .gyb templates are expanded with the tree's own utils/gyb.py;
#  - every "SwiftStdlib x.y" is replaced by its definition from utils/availability-macros.def (the build passes these
#    with -define-availability; the request's flag line cannot carry an argument with spaces).
# Usage: gen_synchronization.sh <work dir>      then: job scripts\swift_module.ps1, swift/support/synchronization_link.sh
set -e
W=$1; SW=$W/apple/swift-6.4.3; S=$SW/stdlib/public/Synchronization; O=$W/apple/swift-6.4.3-gen/Synchronization
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$O"
LIST="Atomics/Atomic.swift Atomics/AtomicBool.swift Atomics/AtomicFloats.swift Atomics/AtomicLazyReference.swift Atomics/AtomicMemoryOrderings.swift Atomics/AtomicOptional.swift Atomics/AtomicPointers.swift Atomics/AtomicRepresentable.swift Atomics/WordPair.swift Cell.swift Mutex/DarwinImpl.swift Mutex/Mutex.swift"
for g in AtomicIntegers AtomicStorage; do
  python3 "$SW/utils/gyb.py" --line-directive '' -D CMAKE_SIZEOF_VOID_P=8 -o "$O/$g.gyb-out.txt" "$S/Atomics/$g.swift.gyb"
done
python3 - "$SW/utils/availability-macros.def" "$S" "$O" $LIST <<'PY'
import sys, re, os
defs, S, O, files = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
table = dict(m.groups() for m in (re.match(r'(SwiftStdlib [0-9.]+):(.*)$', l.strip()) for l in open(defs)) if m)
def expand(text): return re.sub(r'SwiftStdlib [0-9]+\.[0-9]+', lambda m: table[m.group(0)], text)
for f in files: open(os.path.join(O, os.path.basename(f)), 'w').write(expand(open(os.path.join(S, f)).read()))
for g in ('AtomicIntegers', 'AtomicStorage'): open(os.path.join(O, g + '.swift'), 'w').write(expand(open(os.path.join(O, g + '.gyb-out.txt')).read()))
PY
R=$HERE/../modules/request.txt
{ echo Synchronization
  echo "-enable-library-evolution -enable-builtin-module -enable-experimental-feature RawLayout -enable-experimental-feature StaticExclusiveOnly -enable-experimental-feature Extern"
  for f in $LIST AtomicIntegers.swift AtomicStorage.swift; do echo "swift-6.4.3-gen\\Synchronization\\$(basename $f)"; done; } > "$R"
echo "request: $(($(wc -l < "$R") - 2)) files; unexpanded: $(cat "$O"/*.swift | grep -c SwiftStdlib || true)"
