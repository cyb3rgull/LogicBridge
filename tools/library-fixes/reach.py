"""reach.py: CFURLResourceIsReachable (and -[NSURL checkResourceIsReachableAndReturnError:]) finds files named by a relative URL.
It asked access() with CFURLCopyFileSystemPath, which leaves the base out: for a URL made from -[NSBundle resourceURL]
("Contents/Resources/" relative to the bundle) that was a path relative to the working directory, so nothing was ever reachable. Logic
therefore reported every Smart Control layout as missing. Now CFURLGetFileSystemRepresentation(url, resolveAgainstBase = true, ...) fills the same buffer."""
import hashlib, json
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]; sha = lambda b: hashlib.sha256(b).hexdigest().upper()
old = (work / 'r535/cf/CoreFoundation.v1').read_bytes(); assert sha(old).startswith('B02310DCF4B76A50')
at, end, buf, fill = 0x104a27, 0x104a5a, bytes.fromhex('e0fbffff'), 0xbb620   # rdi: the URL; [rbp-0x420]: 1024 bytes; r15b: found a path
assert old[0x104a00:0x104a0a] == bytes.fromhex('554889e541574156 5348'.replace(' ', '')) and old[at:at + 2] == b'\x31\xf6' and old[end:end + 3] == bytes.fromhex('4584ff') and old[0x104a5f:0x104a66] == b'\x48\x8d\xbd' + buf
code = b'\x48\x8d\x95' + buf + bytes.fromhex('be01000000 b900040000'.replace(' ', ''))   # lea rdx, buffer; mov esi, 1; mov ecx, 1024
code += b'\xe8' + (fill - (at + len(code) + 5)).to_bytes(4, 'little', signed=True) + bytes.fromhex('4189c7')   # call; mov r15d, eax
code += b'\xeb' + bytes([end - at - len(code) - 2]); code += b'\xcc' * (end - at - len(code))   # jmp to the test of r15b
new = bytearray(old); new[at:end] = code; assert len(new) == len(old)
(here / 'CoreFoundation.v2').write_bytes(new)
(here / 'manifest.v2.json').write_text(json.dumps({'baseline': 'C1CF286CC1C1EAC8AE55ED285A7AE8559688F2A06C80D2F66BE859954F0F58E0', 'from': sha(old), 'candidate': sha(bytes(new)), 'changed_bytes': {hex(at): old[at:end].hex() + ' -> ' + code.hex()}}, indent=1) + '\n')
print(sha(bytes(new)))
