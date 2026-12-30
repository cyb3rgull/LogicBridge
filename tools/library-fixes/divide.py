"""divide.py: NSDivideRect of the Foundation in use (2CDC32C6) divides as CGRectDivide does.
A rectangle without height still has a width: dividing (0, 0, 2400, 0) gives a rest of 2400 x 0, not NSZeroRect. The source of this Foundation
(darling-foundation/src/NSGeometry.m) starts with `if (NSIsEmptyRect(aRect))`; the change is `if (aRect.size.width < 0 || aRect.size.height < 0)`:
the two `jbe` after the comparisons with 0 become `jb`. (A view made while its place had no height got no width either, and stayed without one:
the tracks of a project that is opened with the mixer in full height.) NSDivideRect.patch has the same change for the source."""
import hashlib, json
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]
old = (work / 'r525-manual/prefix-objc4/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation').read_bytes()
sha = lambda b: hashlib.sha256(b).hexdigest().upper()
assert sha(old) == '2CDC32C657E0F092ADFABF0E1BF1A6048559E983D5CBB560B406644E9E5C8E3E'
begin = bytes.fromhex('554889e54885ff'); at = 0x655a0
assert old[at:at + 7] == begin and old[0x655cd:0x655cf] == b'\x76\x68' and old[0x655d8:0x655da] == b'\x76\x5d'
new = bytearray(old); new[0x655cd] = new[0x655d8] = 0x72
(here / 'Foundation.v1').write_bytes(new)
(here / 'manifest.v1.json').write_text(json.dumps({'baseline': sha(old), 'candidate': sha(bytes(new)), 'changed_bytes': {'0x655cd': '76 -> 72', '0x655d8': '76 -> 72'}}, indent=1) + '\n')
print(sha(bytes(new)))
