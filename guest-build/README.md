# Building the guest libraries from an empty folder

These scripts fetch the upstream sources, apply the changes of LogicBridge and build 15 Mach-O libraries, from libc++ to AppKit. They run under Linux with **zig 0.14.1**. No Mac and no SDK of Apple is needed.

```bash
python3 -m pip install ziglang==0.14.1 lief     # also: git, cmake, ninja
bash fetch-sources.sh ~/lb
bash third-party.sh   ~/lb        # zlib, png, jpeg, tiff, freetype, expat, gif
python3 build.py      ~/lb        # all parts, or: build.py ~/lb AppKit QuartzCore
python3 link.py       ~/lb        # result in ~/lb/prefix
```

| File | What it is |
| --- | --- |
| `upstream.txt` | Name, address and commit of each upstream source |
| `patches/` | The changes of LogicBridge, one patch for each source |
| `headers.tsv`, `headers/` | Where each of the 4280 header files comes from. Only files written or changed for LogicBridge are stored here. |
| `report/host-imports.tsv` | The 1173 symbols that none of the 15 libraries has. The host has to provide them. |

**Limits**

- The result compiles and links. **It has never been run.** The libraries in the releases were built step by step on Windows.
- Symbols that are missing show up only when a library is loaded, because of `-undefined dynamic_lookup`.
- Swift, SwiftUI, the companion, sound, Metal and the host have recipes of their own, see [Building](../docs/building.md).
- `patches/Wintosh.patch` has the changes to all files of Wintosh. The files in [`host/`](../host) are newer where both have the same one.
