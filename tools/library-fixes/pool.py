"""pool.py: what is autoreleased stays until the pool is emptied. Our libobjc's _objc_autorelease and __objc_rootAutorelease hand the object to the caller's caller when
that one takes it with objc_retainAutoreleasedReturnValue: right for objc_autoreleaseReturnValue (compiled code that knows of it), but code without ARC whose last act is
-autorelease jumps there, so that the return address is the one of the code further out. Framework methods of macOS that check their stack at the end never do that, and Logic
counts on it: MAPlugInUserDataCpp_Dictionary::GetKeys returns a dictionary's -allKeys without holding them (Pedalboard; it used the freed list, and crashed when the memory
was used again). The two comparisons (jne, 2 bytes) become jumps to where the object goes into the pool."""
import hashlib, json
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]; sha = lambda b: hashlib.sha256(b).hexdigest().upper()
old = (work / 'r509-integration/prefix-objc4/usr/lib/libobjc.A.dylib').read_bytes(); new = bytearray(old)
assert sha(old).startswith('059A85E1B363FC3B')
for at in (0x1415, 0x3d87):
    assert old[at - 10:at + 2] == bytes.fromhex('488b4508' '81384889c7e8' '7537'), hex(at)   # mov rax,[rbp+8]; cmp dword [rax],0xe8c78948; jne
    new[at] = 0xeb
(here / 'libobjc.A.v1.dylib').write_bytes(new)
(here / 'manifest.v1.json').write_text(json.dumps({'baseline': sha(old), 'candidate': sha(bytes(new)), 'changed_bytes': {'0x1415': '75 -> eb', '0x3d87': '75 -> eb'}}, indent=1) + '\n')
print(sha(bytes(new)))
