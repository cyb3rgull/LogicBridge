#!/bin/bash
# Fetches the upstream sources at the commits in upstream.txt, applies the patches of LogicBridge and puts the header folders together.
# fetch-sources.sh <work folder>     Then: third-party.sh, build.py, link.py
set -e
H=$(cd "$(dirname "$0")" && pwd); mkdir -p "$1"; W=$(cd "$1" && pwd); S=$W/src; mkdir -p $S $W/clean
fetch() {
  [ -f "$W/clean/$1/.commit" ] && return 0
  rm -rf "$W/clean/$1"; mkdir -p "$W/clean/$1"; cd "$W/clean/$1"; git init -q; git config core.autocrlf false
  git fetch -q --depth 1 "$2" "$3" && git checkout -q FETCH_HEAD && git rev-parse HEAD > .commit && echo "fetched $1  $(cat .commit)"
}
export -f fetch; export W
grep -v '^#' $H/upstream.txt | tr -s ' ' | xargs -P 6 -L 1 bash -c 'fetch "$0" "$1" "$2" || { echo "FAILED $0"; exit 255; }'
patched() {   # patched <source> <target> <patch> [subfolder]
  rm -rf "$S/$2"; mkdir -p "$S/$2"; cp -a "$W/clean/$1/${4:-}/." "$S/$2/"; rm -rf "$S/$2/.git" "$S/$2/.commit"
  [ -s "$H/patches/$3.patch" ] || return 0
  # (some sources have Windows line ends)
  (cd "$S/$2" && git init -q && git config core.autocrlf false && git apply --whitespace=nowarn "$H/patches/$3.patch" && rm -rf .git) && echo "patched  $2"
}
# submodules, which a shallow fetch does not bring
sub() { rm -rf "$1/$3"; mkdir -p "$1/$3"; cp -a "$W/clean/$2/." "$1/$3/"; rm -rf "$1/$3/.git" "$1/$3/.commit"; }
sub $W/clean/darling-corefoundation darling-swift-corelibs-foundation submodules/swift-corelibs-foundation
sub $W/clean/darling-iokituser darling-IOHIDFamily darling/submodules/IOHIDFamily
sub $W/clean/darling-iokituser darling-IOGraphics darling/submodules/IOGraphics
for t in darling-cocotron darling-foundation darling-corefoundation darling-cfnetwork objc4 Wintosh; do patched $t $t $t; done
patched swift-corelibs-libdispatch corelibs-dispatch swift-corelibs-libdispatch
patched swift-corelibs-foundation corelibs-foundation swift-corelibs-foundation
patched darling UIFoundation UIFoundation src/private-frameworks/UIFoundation
patched darling-metal darling-metal none; patched lzfse lzfse none; patched sqlite-amalgamation sqlite-amal none; patched swift-foundation-icu foundation-icu none
rm -rf $S/darling; cp -a $W/clean/darling $S/darling; rm -rf $S/darling/.git
for p in iokituser:IOKitUser xnu:xnu Libinfo:Libinfo libxml2:libxml2 libxpc:libxpc libtrace:libtrace; do
  rm -rf $S/darling/src/external/${p#*:}; mkdir -p $S/darling/src/external; cp -a $W/clean/darling-${p%%:*} $S/darling/src/external/${p#*:}; done
python3 -I $H/headers.py "$W" "$H"
