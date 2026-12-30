"""array.py: two methods of NSMutableArray in CoreFoundation (v2 -> v3).
-removeObjectIdenticalTo:inRange: searched the whole old range again after each removal: the range then ends behind the array, and the call
raised NSRangeException each time something was found at the array's end (Logic's Live Loops crash: ClipEventDispatcher removes a listener).
Now the range shrinks with each removal. -removeObject:inRange: removed one occurrence only; Apple's removes all of them in the range."""
import hashlib, json
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]
old = (work / 'r553/cf/CoreFoundation.v2').read_bytes(); new = bytearray(old); sha = lambda b: hashlib.sha256(b).hexdigest().upper(); done = {}
def put(at, was, now):
    was, now = bytes.fromhex(was), bytes.fromhex(now); assert len(was) == len(now) and old[at:at + len(was)] == was, (hex(at), old[at:at + len(was)].hex())
    new[at:at + len(now)] = now; done[hex(at)] = was.hex() + ' -> ' + now.hex()
rel = lambda to, nxt: ((to - nxt) & 0xffffffff).to_bytes(4, 'little').hex(); r8 = lambda to, nxt: bytes([(to - nxt) & 0xff]).hex()
# identical: the loop starts with "dec r14" (length), put where 7 bytes of nop were
put(0xd9c29, '0f1f8000000000', '0f1f4000' + '49ffce')
put(0xd9c5a, '75d4', '75' + r8(0xd9c2d, 0xd9c5c))
# equal: after a removal the length shrinks and the search runs again; three instructions move into the 12 bytes of padding behind
put(0xd9aa3, '4889c2', '4c89e2')   # (the object, also the second time)
put(0xd9ac8, '4c89ff' + '4889c2' + 'ff15' + rel(0x127068, 0xd9ad4),
    'eb' + r8(0xd9b34, 0xd9aca) + 'ff15' + rel(0x127068, 0xd9ad0) + 'eb' + r8(0xd9a99, 0xd9ad2) + '6690')
put(0xd9b34, '662e0f1f8400000000006690', '4c89ff' + '4889c2' + '48ffcb' + 'eb' + r8(0xd9aca, 0xd9b3f) + '90')
(here / 'CoreFoundation.v3').write_bytes(new)
(here / 'manifest.v3.json').write_text(json.dumps({'baseline': sha(old), 'candidate': sha(bytes(new)), 'changed_bytes': done}, indent=1) + '\n'); print(sha(bytes(new)))
