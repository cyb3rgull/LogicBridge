# Third-party software

LogicBridge builds on the work of others. This list names what is in this repository or is needed to build it. A licence note at the head of a file always comes first.

## In this repository, changed or as patches

| Project | Where | Licence |
| --- | --- | --- |
| [Wintosh](https://github.com/tarekwasfy01/Wintosh), Tarek Wasfy; "Darling Windows port contributors" | `host/`, `runtime/wintosh-patches/` | MIT for its original code ([text](licences/wintosh-MIT.txt)), GPL-3.0 where the file says so |
| [Darling](https://github.com/darlinghq/darling), Lubos Dolezel and the Darling developers | `frameworks/darling/`, `frameworks/coredata/`, `guest-build/` | [GPL-3.0](LICENSE) |
| [Cocotron](https://github.com/darlinghq/darling-cocotron), Christopher J. W. Lloyd and others | `frameworks/appkit/`, `frameworks/coredata/`, `frameworks/darling/` | [MIT](licences/cocotron.txt) |
| [objc4](https://github.com/apple-oss-distributions/objc4), CoreFoundation, libplatform and other open source of Apple Inc. | `runtime/objc4/`, `runtime/corefoundation/`, `frameworks/shim/` | [APSL-2.0](licences/APSL-2.0.txt), Apache-2.0 or the licence at the head of the file |
| [libdispatch](https://github.com/swiftlang/swift-corelibs-libdispatch), [swift-corelibs-foundation](https://github.com/swiftlang/swift-corelibs-foundation) | `runtime/dispatch/`, `runtime/corefoundation/`, `frameworks/shim/` | [Apache-2.0 with Runtime Library Exception](licences/swift-Apache-2.0.txt) |
| [OpenCombine](https://github.com/OpenCombine/OpenCombine), Sergej Jaskiewicz and contributors | `swift/overlays/Combine/` | [MIT](licences/OpenCombine-MIT.txt) |
| [Swift](https://github.com/swiftlang/swift): overlay sources (5.2.5, 5.3.3), [swift-foundation](https://github.com/swiftlang/swift-foundation) (`swift/overlays/FoundationAS/`) and `Foundation-apple-swift4.0.apinotes` (4.0, unchanged) | `swift/` | [Apache-2.0 with Runtime Library Exception](licences/swift-Apache-2.0.txt) |
| mDNSResponder (`dns_sd.h`), Apple Inc. | `frameworks/darling/cfnetwork/` | BSD-3-Clause, in the file |
| [curl](https://curl.se) (headers), Daniel Stenberg and others | `frameworks/darling/cfnetwork/` | [curl licence](licences/curl.txt) |
| [QuickJS](https://github.com/quickjs-ng/quickjs), Fabrice Bellard, Charlie Gordon and others | `frameworks/javascriptcore/` | [MIT](licences/QuickJS.md) |
| Changed header files of Darling, GNUstep (LGPL), FreeType, libc++, ICU and open source of Apple Inc. | `guest-build/headers/` | named at the head of each file, texts in [`licences/`](licences/) |
| libc++, libc++abi, libunwind | `runtime/cxx/` | [LLVM licences](licences/) |
| [car-unpacker-py](https://github.com/xiongnemo/car-unpacker-py) (decoding steps, ported) | `frameworks/appkit/NSAssetCatalog.m` | [MIT](licences/car-unpacker-py.txt) |

## Needed for the build or shipped with an installation, not in this repository

| Project | Licence |
| --- | --- |
| [ICU](https://github.com/unicode-org/icu) | [Unicode licence](licences/icu.txt) |
| [7-Zip](https://www.7-zip.org) (`7z.dll`, reads disk images in the installer) | [LGPL-2.1 and others](licences/7zip.txt) |
| Microsoft Visual C++ runtime (`msvcp140.dll`, `vcruntime140.dll` and others), unchanged, in the setup only | Microsoft's terms for distributable code of Visual Studio |
| [Python](https://www.python.org) and [llvmlite](https://github.com/numba/llvmlite), the parts needed to translate shaders, in the setup only | PSF licence, BSD-2-Clause |
| [LZFSE](https://github.com/lzfse/lzfse) | BSD-3-Clause |
| [PCRE](https://www.pcre.org) | [BSD](licences/pcre.txt) |
| zlib, bzip2, libxml2 | their own free licences ([zlib](licences/zlib.txt), [bzip2](licences/bzip2.txt)) |
| Fonts [Inter](https://github.com/rsms/inter), Jost, Marcellus, Nunito Sans | [SIL Open Font License 1.1](licences/) |
| Symbols: [Framework7 Icons](https://github.com/framework7io/framework7-icons) 5.0.5, rebuilt as a font (`fonts/mksymbols.py`) | [MIT](licences/MIT-Framework7.md) |

## Interfaces written from public documentation

- **VST 3** and **ASIO**: `host/lb_vst3_abi.hpp` and `host/lb_audio_asio_abi.hpp` describe the binary interface. No code from Steinberg's SDKs is included. VST and ASIO are trademarks of Steinberg Media Technologies GmbH.
- **SwiftUI**: written anew, public names and layouts cross-checked with [OpenSwiftUI](https://github.com/OpenSwiftUIProject/OpenSwiftUI) (MIT).

Apple, Logic Pro, macOS, Metal and other names are trademarks of Apple Inc. Windows and DirectX are trademarks of Microsoft. LogicBridge is connected with none of these companies.
