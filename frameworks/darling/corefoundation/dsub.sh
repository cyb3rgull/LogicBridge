#!/bin/bash
# dsub.sh <submodule-path-under-src/external>... : shallow-clone Darling submodules so the
# symlinks of Darling's MacOSX.sdk resolve (~/src/darling/src/external/<name>).
cd ~/src/darling
for name in "$@"; do
  path=src/external/$name; [ -d "$path/.git" ] || [ -f "$path/.git" ] && continue
  url=$(git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | awk -v p="$path" '$2==p{print $1}' | sed 's/\.path$/.url/' | xargs -I{} git config -f .gitmodules --get {})
  [ -z "$url" ] && { echo "no submodule $path"; continue; }
  url=https://github.com/darlinghq/${url#../}
  mkdir -p $(dirname $path); timeout 120 git clone -q --depth 1 "$url" "$path" && echo "cloned $name"
done
