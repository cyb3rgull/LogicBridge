# Building

[← Back to the overview](../README.md)

**There is no one-step build yet.** The repository holds the complete source code that was written or changed for LogicBridge. The system libraries, from the C++ runtime to AppKit, can be built from an empty folder with [`guest-build/`](../guest-build). The result compiles and links but has not been run yet. Many other scripts still expect the author's folder layout. A clean build of everything from a fresh clone is on the [roadmap](roadmap.md).

## Tools

| Tool | For |
| --- | --- |
| Clang and `zig cc` | Host and Mach-O libraries |
| Visual Studio Build Tools, Windows SDK | Linker, resources, installer, starter |
| Swift | SwiftUI, Charts and overlays |
| Python 3 with `llvmlite` | Shader translator and build scripts |
| 7-Zip | Packing the Windows part of the setup |

## Sources from other projects

- [Wintosh](https://github.com/tarekwasfy01/Wintosh) at commit `eaeecf1`. `host/` replaces the files of the same name, `host/lb_sysv_varargs_x64.S` is assembled with them, `guest-build/patches/Wintosh.patch` has the changes to the other files, and `runtime/wintosh-patches/` shows single changes.
- [Darling](https://github.com/darlinghq): `darling-cocotron`, `darling-foundation`, `darling-corefoundation`, `darling-cfnetwork`
- [objc4](https://github.com/apple-oss-distributions/objc4) 951.7
- [swift-corelibs-libdispatch](https://github.com/swiftlang/swift-corelibs-libdispatch) and [swift-corelibs-foundation](https://github.com/swiftlang/swift-corelibs-foundation)
- ICU, libxml2, curl, zlib, bzip2, PCRE, LZFSE, QuickJS, 7-Zip
- The fonts Inter, Jost, Marcellus and Nunito Sans, and Framework7 Icons

Exact versions are in [`guest-build/upstream.txt`](../guest-build/upstream.txt) and the `UPSTREAM_COMMIT` files.

## Order

1. System libraries in [`runtime/`](../runtime): C++ runtime, objc4, libdispatch, CoreFoundation
2. Swift runtime and overlays in [`swift/`](../swift), with the C headers of the overlays in `swift/overlay-shims/`
3. Frameworks in [`frameworks/`](../frameworks)
4. Companion: [`companion/build.py`](../companion/build.py). `companion/base/` and `frameworks/darling/appkit-compat/` hold the units it starts from.
5. Host in [`host/`](../host)
6. Scanner programs in [`plugins/`](../plugins) and the [`starter/`](../starter)
7. Fonts: scripts in [`fonts/`](../fonts)
8. [`installer/payload.py`](../installer/payload.py) collects the Windows part, and [`installer/build.ps1`](../installer/build.ps1) makes the setup

Where a script says `LOGICBRIDGE`, it means the project folder. Paths such as `work/r533/...` come from the author's workspace.

## Contributing

- Never add files of Apple: no Logic Pro, no macOS libraries, no SDK headers with a restrictive licence, no fonts or symbols.
- Write from public documentation and observed behaviour. Do not copy decompiled code.
- Say in one sentence what was wrong and why the change fixes the cause.
- Say what you tested, and what you did not.
