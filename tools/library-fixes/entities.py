"""entities.py: NSXMLParser of the Foundation in use (v1) reads character references right.
After "&#x" and after the first digit of "&#" the parser went on to the state for the digits without taking the character itself, so that state read it once
more: "x" counted as the digit 0x21 (&#xFC; came out as U+21FC, an arrow instead of u with diaeresis; references of four digits were right, as the 0x21 fell
out of the 16 bits), and the first decimal digit counted twice (&#38; as 338). The two jumps to "state changed, same character again" (0x10c173) go to
"state changed, next character" (0x10c0ff) instead."""
import hashlib, json, struct
from pathlib import Path
here = Path(__file__).resolve().parent
old = (here / 'Foundation.v1').read_bytes(); sha = lambda b: hashlib.sha256(b).hexdigest().upper()
assert sha(old) == '629315F79FF21CAAA055D354C8725110EE915808278A5298884D2060DDFB04A2'
new = bytearray(old); changed = {}
for at, before in ((0x10bcdf, 'e98f040000'), (0x10c00e, 'e960010000')):
    assert old[at:at + 5].hex() == before
    after = b'\xe9' + struct.pack('<i', 0x10c0ff - (at + 5)); new[at:at + 5] = after; changed[hex(at)] = before + ' -> ' + after.hex()
assert old[0x10c0ff:0x10c103].hex() == '498b4658' # mov 0x58(%r14),%rax: past the characters read so far and this one
(here / 'Foundation.v2').write_bytes(new)
(here / 'manifest.v2.json').write_text(json.dumps({'baseline': sha(old), 'candidate': sha(bytes(new)), 'changed_bytes': changed}, indent=1) + '\n')
print(sha(bytes(new)))
