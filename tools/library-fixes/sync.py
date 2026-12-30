"""sync.py: CFPreferencesSynchronize of the CoreFoundation in use (C1CF286C) no longer throws away what applications have read.
It called _CFApplicationPreferencesDomainHasChanged in any case, so that the next CFPreferencesCopyAppValue of every application copied all
its domains again (milliseconds with Logic's preferences; Logic synchronises before it reads one switch, for every Audio Unit it looks at).
On macOS the call only asks the preferences daemon whether something is new. Changes made in this process announce themselves
(CFPreferencesSetValue, CFPreferencesSetMultiple, CFPreferencesSetAppValue); what another program wrote into the files is seen after
CFPreferencesAppSynchronize or -[NSUserDefaults synchronize]. The call (5 bytes at 0x680c6) becomes a no-op."""
import hashlib, json
from pathlib import Path
here = Path(__file__).resolve().parent; work = here.parents[1]
old = (work / 'r525-manual/prefix-objc4/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation').read_bytes()
sha = lambda b: hashlib.sha256(b).hexdigest().upper()
assert sha(old).startswith('C1CF286CC1C1EAC8')
at = 0x680c6; call = b'\xe8' + (0x1880 - (at + 5)).to_bytes(4, 'little', signed=True)
assert old[at:at + 5] == call and old[0x680b0:0x680b4] == bytes.fromhex('554889e5')
new = bytearray(old); new[at:at + 5] = bytes.fromhex('0f1f440000')
(here / 'CoreFoundation.v1').write_bytes(new)
(here / 'manifest.v1.json').write_text(json.dumps({'baseline': sha(old), 'candidate': sha(bytes(new)), 'changed_bytes': {hex(at): call.hex() + ' -> 0f1f440000'}}, indent=1) + '\n')
print(sha(bytes(new)))
