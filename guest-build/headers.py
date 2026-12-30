#!/usr/bin/env python3
"""Puts the header folders together (LBMacSDK, r271-includes, dcf-shim, apple-shim, coco-shim, extra), from headers.tsv.

Each line: target <TAB> origin. zig:... = from the package ziglang 0.14.1, clean:... = from a fetched source,
own = a file that was written or changed for LogicBridge, in headers/. No header of Apple's SDK is among them.
Called by fetch-sources.sh: headers.py <work folder> <this folder>
"""
import shutil, sys
from pathlib import Path

sys.path = [p for p in sys.path if p]
import ziglang
W, H = Path(sys.argv[1]), Path(sys.argv[2])
Z = Path(ziglang.__file__).parent
done, missing = 0, []
for line in (H / 'headers.tsv').read_text().splitlines():
    target, origin = line.split('\t')
    kind, _, rest = origin.partition(':')
    src = {'zig': Z / rest, 'clean': W / 'clean' / rest, 'own': H / 'headers' / target}[kind]
    if not src.is_file():
        missing.append(target)
        continue
    out = W / 'src' / target
    out.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, out)
    done += 1
print(f'headers  {done} files, {len(missing)} missing')
for m in missing[:20]:
    print('  missing', m)
sys.exit(bool(missing))
