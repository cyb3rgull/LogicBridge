# How it works

[← Back to the overview](../README.md)

<p align="center"><img src="images/layers.webp" alt="Layers of LogicBridge" width="100%"></p>

Logic Pro 13 for Mac contains x86-64 machine code. A Windows PC can execute these instructions as they are, so nothing has to be emulated. What is missing on Windows is everything the code *talks to*. LogicBridge supplies it in five layers.

## 1. The host: a Windows program that loads Mach-O files

[`host/`](../host) is a normal Windows program, based on [Wintosh](https://github.com/tarekwasfy01/Wintosh). It

- maps the segments of a Mach-O file into memory, applies relocations and chained fixups and links the symbols of all libraries,
- provides the lowest system library: files, memory, threads, mutexes, time, signals, Mach ports and messages,
- translates between the two calling conventions. macOS passes arguments in other registers than Windows (System V and Microsoft x64). Small bridges written in assembly switch between them, also for functions with a variable number of arguments,
- keeps thread-local storage and exception unwinding working across the border,
- owns what only Windows can give: windows, input, clipboard, file dialogs, graphics card, sound devices, network.

Paths are translated as well. The program sees `/Users/...` and `/Library/...`, and the files lie in ordinary Windows folders.

## 2. System libraries

[`runtime/`](../runtime) holds patches and build scripts for open source libraries that are compiled as Mach-O files: the Objective-C runtime (objc4), libdispatch, CoreFoundation, the C++ runtime and others. The Swift runtime and its overlays are in [`swift/`](../swift).

These are real implementations with real locks, queues and reference counts. Logic's own threads run on Windows threads.

## 3. Frameworks

[`frameworks/`](../frameworks) is the largest part, with about 200,000 lines.

| Framework | Origin |
| --- | --- |
| AppKit, Foundation, CoreGraphics, CoreText | Darling and its Cocotron, extended heavily for a modern program |
| SwiftUI | Written anew: 43 files, about 19,000 lines, with state, layout, controls, menus, gestures and animation |
| Charts, CoreML, CoreMIDI, AudioToolbox, AVFoundation | Written anew against the public interfaces |
| JavaScriptCore | A bridge to QuickJS |
| CoreData | Based on Darling, extended |
| Metal, QuartzCore | See [Graphics](graphics.md) |

"Written anew" means: from public documentation, header names and observed behaviour, not from Apple's source code.

## 4. The companion

[`companion/`](../companion) is a library that is loaded beside the program. It replaces single Objective-C methods in memory. Each file has one subject, for example:

- `drag_steps.m`, `raster_pool.m`, `fast_render.m`: speed while dragging, zooming and drawing
- `file_panels.m`, `windows_menu.m`, `windows_words.m`: Windows dialogs, menus and words in place of those of macOS
- `chroma_glow.m`, `source_separation.m`: ChromaGlow and the Stem Splitter on a PC
- `language.m`: choice of the language in Logic's settings

**The files of Logic Pro on the disk are never changed.** Logic's own look stays untouched too. Only what belongs to macOS, such as standard dialogs, follows Windows.

## 5. The starter

[`starter/`](../starter) is what you double-click. It shows a splash picture at once, checks for new plug-ins, prepares the environment and starts the host. A second double click brings the running Logic to the front, and a project is handed over to it.

## The way of a mouse click

```mermaid
sequenceDiagram
  participant W as Windows
  participant H as Host
  participant A as AppKit
  participant L as Logic Pro
  participant G as Direct3D
  W->>H: mouse message
  H->>A: event in the queue of the program
  A->>L: mouseDown: on the view
  L->>A: changes its model, marks views as dirty
  A->>H: draws only the damaged parts
  H->>G: uploads changed rows and composes the layers
  G->>W: one complete picture
```

## Security checks

macOS programs can check their own signature. [`host/lb_security.hpp`](../host/lb_security.hpp) does the real calculation: page hashes, the CMS signature through the Windows crypto library, the certificate chain up to Apple's root and the sealed resources. The program gets the true result, good or bad. Nothing here pretends that a copy is something it is not.

## Project files

A `.logicx` project is a folder. LogicBridge registers it with Windows so that it looks like one file with an icon and opens with a double click. The content is exactly what Logic writes.
