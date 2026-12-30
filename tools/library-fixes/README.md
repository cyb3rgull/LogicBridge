# Corrections in finished libraries

Seven faults were corrected in libraries that were already built, by changing a few bytes. The scripts say what was wrong and what they change. They check the file they get by its hash, so they only fit the builds of LogicBridge.

| Script | Library | Also as source |
| --- | --- | --- |
| `sync.py`, `reach.py`, `array.py` | CoreFoundation | [`guest-build/patches/darling-corefoundation.patch`](../../guest-build/patches/darling-corefoundation.patch) |
| `divide.py`, `entities.py` | Foundation | [`guest-build/patches/darling-foundation.patch`](../../guest-build/patches/darling-foundation.patch) |
| `pool.py` | libobjc | [`guest-build/patches/objc4.patch`](../../guest-build/patches/objc4.patch) |
| `order.py` (`race.c` shows the fault) | libswiftCore | not yet |

The source versions compile. They have not been run yet.
