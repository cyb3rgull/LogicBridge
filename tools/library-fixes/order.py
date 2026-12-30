"""order.py: R556. libswiftCore wrote an `any P` in the wrong order for a reader on another thread: first the type and the witness table, then the
object. An optional one is nil as long as its type is 0, so a reader in between saw a type without an object, and calling it read address 0.
Logic's content browser makes its helpers in lazy variables and asks for them from several tasks at once at the
start: a crash once in some hundred starts. Now the object is written before the type (x86 keeps the order of
writes and of reads); a reader sees nothing or all of it. Same length, nothing else moves. Makes libswiftCore.v1.dylib and manifest.v1.json."""
import hashlib, json
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]
src = work / 'r509-integration/prefix-objc4/usr/lib/swift/libswiftCore.dylib'; data = bytearray(src.read_bytes())
sha = lambda b: hashlib.sha256(bytes(b)).hexdigest().upper(); base = sha(data); changed = {}
def put(at, old, new):
    old, new = bytes.fromhex(old), bytes.fromhex(new); assert len(old) == len(new) and data[at:at + len(old)] == old, hex(at)
    data[at:at + len(old)] = new; changed[hex(at)] = old.hex() + ' -> ' + new.hex()
def call(at, to): return 'e8' + ((to - at - 5) & 0xFFFFFFFF).to_bytes(4, 'little').hex()
RETAIN = 0x3BDA10
# initializeWithTake, no and one witness table: the two halves change places
put(0x3E422E, '0f114f10' '0f1107', '0f1107' '0f114f10')
put(0x3EFF36, '0f114f10' '0f1107', '0f1107' '0f114f10')
# initializeWithCopy: type and tables after the object
#   push rbp; mov rbp,rsp; push rbx; push r14; mov rbx,rdi; mov r14,rsi; mov rdx,[rsi+18]; mov rax,[rdx-8]; test byte [rax+52],2; jne own;
#   call [rax+10]; jmp type; own: mov rdi,[rsi]; mov [rbx],rdi; call swift_retain; type: …; mov rax,rbx; pop r14; pop rbx; pop rbp; ret
def copy(at, old, tail):
    head = '554889e5' '53' '4156' '4889fb' '4989f6' '488b5618' '488b42f8' 'f6405202' '7505' 'ff5010' 'eb0b' '488b3e' '48893b'
    n = len(bytes.fromhex(head)); new = head + call(at + n, RETAIN) + tail + '4889d8' '415e' '5b' '5d' 'c3'
    new += '90' * (64 - len(bytes.fromhex(new))); put(at, old + '0f1f4000', new)
copy(0x3EFEE0, '554889e553504889fb0f1046180f114718488b5618488b42f8f64052027508' '4889dfff5010eb0b488b3e48893be8fedafcff4889d84883c4085b5dc3', '410f104618' '0f114318')
copy(0x3E41E0, '554889e553504889fb488b461848894718488b5618488b42f8f64052027508' '4889dfff5010eb0b488b3e48893be8fe97fdff4889d84883c4085b5dc3', '498b4618' '48894318')
out = here / 'libswiftCore.v1.dylib'; assert not out.exists(); out.write_bytes(data); out.chmod(0o555)
(here / 'manifest.v1.json').write_text(json.dumps({'baseline': base, 'candidate': sha(data), 'changed_bytes': changed}, indent=1) + '\n'); print(base[:8], '->', sha(data)[:8])
