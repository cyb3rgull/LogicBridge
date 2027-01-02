<p align="center"><img src="docs/images/banner.webp" alt="LogicBridge: runs Logic Pro 13 as a native Windows program" width="100%"></p>

<p align="center">
  <b>English</b> · <a href="README.de.md">Deutsch</a><br><br>
  <a href="../../releases/latest"><b>Download</b></a> ·
  <a href="docs/installation.md">Installation</a> ·
  <a href="docs/architecture.md">How it works</a> ·
  <a href="docs/graphics.md">Graphics</a> ·
  <a href="docs/audio.md">Audio and plug-ins</a> ·
  <a href="docs/testing.md">Testing</a> ·
  <a href="docs/faq.md">FAQ</a> ·
  <a href="docs/roadmap.md">Roadmap</a>
</p>

---

**LogicBridge is a compatibility layer that lets Logic Pro 13 run as a native Windows program.** There is no virtual machine, no processor emulator and no macOS installation underneath. The Mach-O code of the program runs directly on your processor. LogicBridge loads it, answers its system calls and supplies the frameworks it expects: windows, text, graphics, sound, databases, neural networks and more.

It is about 320,000 lines of source code in more than 1,000 files, held together by 1,037 automatic checks.

<p align="center"><img src="docs/images/tracks.webp" alt="Tracks area and Step Sequencer running in a Windows window" width="100%"></p>

> [!IMPORTANT]
> **LogicBridge is not made, endorsed or supported by Apple.** It contains no part of Logic Pro, no macOS files and no Apple fonts. You need your own copy of Logic Pro. "Logic Pro", "macOS", "AppKit", "Metal" and other names belong to Apple Inc. and are used here only to say what this software works with.

## Contents

- [What works](#what-works)
- [Pictures](#pictures)
- [Get started](#get-started)
- [How it works in one minute](#how-it-works-in-one-minute)
- [Numbers](#numbers)
- [Honest status](#honest-status)
- [What it does not do](#what-it-does-not-do)
- [Repository map](#repository-map)
- [Building](#building)
- [Licence and thanks](#licence-and-thanks)

## What works

These functions have been used or tested in the author's development setup on one Windows 11 PC.

| Area | What you get |
| --- | --- |
| **Main window** | Tracks, inspector, mixer, browser, Smart Controls, Live Loops, global tracks, automation, lists, notes. Sharp on 4K screens with Windows scaling. |
| **Editors** | Piano Roll, Step Sequencer, Score, Session Player, Drum Machine Designer, Event List, Environment. |
| **Logic's own plug-ins** | Instruments and effects with their original windows, for example Alchemy, Channel EQ, Multipressor, Limiter, ChromaGlow and the Mastering Assistant. |
| **Windows plug-ins** | 64-bit VST 3 instruments and effects, listed and checked by Logic itself as if they were Audio Units. |
| **macOS plug-ins** | Audio Units for macOS with an Intel part: drop their `.dmg` or `.pkg` into the LogicBridge Manager. It installs them and tests each one. |
| **MIDI** | The MIDI devices of Windows, also when they are plugged in later. |
| **Audio** | WASAPI shared, WASAPI exclusive and ASIO, selectable in Logic's own settings. Recording with latency compensation. |
| **Machine learning** | Stem Splitter on the graphics card through DirectML, with the processor as fallback. Smart Tempo beat detection. |
| **Windows integration** | Native file dialogs, drag and drop from Explorer, `.logicx` projects with icon and double click, Start menu entry, a normal entry under *Installed apps*. |
| **Languages** | All ten languages that Logic brings, switchable in *Settings > General*. |
| **Sound Library** | Packs download, install and play. |

## Pictures

<table>
  <tr>
    <td width="50%"><img src="docs/images/mixer.webp" alt="Mixer"><br><sub><b>Mixer</b></sub></td>
    <td width="50%"><img src="docs/images/session-player.webp" alt="Session Player"><br><sub><b>Session Player</b> with a drummer region</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/alchemy.webp" alt="Alchemy"><br><sub><b>Alchemy</b></sub></td>
    <td><img src="docs/images/channel-eq.webp" alt="Channel EQ"><br><sub><b>Channel EQ</b></sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/new-track.webp" alt="New track dialog"><br><sub><b>New track</b></sub></td>
    <td><img src="docs/images/settings-audio.webp" alt="Audio settings"><br><sub><b>Audio settings</b> with a Windows sound device</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/key-commands.webp" alt="Key commands"><br><sub><b>Key commands</b> with the keys of a PC keyboard</sub></td>
    <td><img src="docs/images/live-loops.webp" alt="Live Loops"><br><sub><b>Live Loops</b> beside the tracks</sub></td>
  </tr>
</table>

The pictures come from the development setup, with the free symbols and fonts that the installer brings. What you see inside the windows is Logic Pro's own interface and belongs to Apple.

## Get started

<table>
  <tr>
    <td width="50%"><img src="docs/images/installer-en-drop.webp" alt="Installer: drop your Logic Pro here"></td>
    <td width="50%"><img src="docs/images/installer-en-ready.webp" alt="Installer: Logic Pro found"></td>
  </tr>
  <tr>
    <td><img src="docs/images/installer-en-run.webp" alt="Installer: installing"></td>
    <td><img src="docs/images/installer-en-done.webp" alt="Installer: finished"></td>
  </tr>
</table>

1. Download **`LogicBridge.Setup.exe`** from the [latest release](../../releases/latest).
2. Start it and drop **your own copy of Logic Pro 13.0** into the window: a `.dmg`, the `.app` or a folder that contains it.
3. Click **Install**. No administrator rights are needed, and nothing else has to be installed.

A freshly installed Windows 11 is enough: the setup contains every part it needs and downloads nothing. It checks product, version and completeness, copies the app without changing it, translates its shaders for Direct3D and sets up shortcuts and the `.logicx` file type. An uninstaller removes everything again and leaves your projects alone. Details: **[Installation](docs/installation.md)**.

| | Needed |
| --- | --- |
| System | Windows 11, 64-bit |
| Processor | x86-64. AVX2 for the Stem Splitter |
| Graphics | Direct3D 11. Direct3D 12 for neural networks on the graphics card |
| Free space | About 5 GB, plus room for sound packs |
| Logic Pro | Your own copy of version 13.0 |

### LogicBridge Manager

The setup installs a second program with its own icon on the desktop.

<table>
  <tr>
    <td width="50%"><img src="docs/images/manager-en-plugins.webp" alt="LogicBridge Manager: drop your macOS plug-in here"></td>
    <td width="50%"><img src="docs/images/manager-en-log.webp" alt="LogicBridge Manager: recording a fault"></td>
  </tr>
</table>

- **Plug-ins:** drop a `.dmg`, `.pkg`, `.zip` or `.component` into the window. The manager installs the Audio Units in it, tests each one and says plainly whether it works.
- **Log:** record while you reproduce a fault, mark the moment with *Ctrl+Alt+M* and get one zip file for a bug report. Names, paths and addresses are removed first, and nothing is sent by itself.
- **Settings:** language, shortcuts, the `.logicx` file type and folders.
- **Updates:** the manager looks on GitHub for a newer version when it is opened (this can be switched off). One click downloads it, checks its SHA-256 and installs it over your version.

Plug-ins made only for Apple processors do not run, and copy protection such as iLok is not bypassed.

## How it works in one minute

<p align="center"><img src="docs/images/layers.webp" alt="Layers: Logic Pro, companion, frameworks, system libraries, host, Windows" width="100%"></p>

A Mac program and a Windows program both consist of x86-64 machine code. What differs is everything around it: the file format, the system calls, the calling convention and thousands of functions in the system's frameworks. LogicBridge supplies that surrounding.

```mermaid
flowchart LR
  A[Logic Pro.exe<br>starter] --> B[LogicPro.exe<br>host]
  B --> C[Load Mach-O files<br>and link symbols]
  C --> D[Start Objective-C<br>and Swift runtimes]
  D --> E[Logic's own main]
  E --> F[AppKit, SwiftUI,<br>CoreAudio, Metal ...]
  F --> G[Win32, Direct3D,<br>WASAPI, ASIO]
```

- **Host:** loads the Mach-O files, maps macOS system calls to Windows and owns windows, graphics card and sound devices.
- **Frameworks:** Objective-C, Swift and C libraries with the interfaces the program links against. Some are ported from open source, others are written from scratch against public documentation. SwiftUI alone is about 19,000 lines.
- **Companion:** a library that corrects or speeds up single methods in memory. The files of Logic stay as they are.

The long version: **[How it works](docs/architecture.md)**, **[Graphics](docs/graphics.md)**, **[Audio and plug-ins](docs/audio.md)**.

## Numbers

Measured in December 2026 on the author's PC with a 4K screen. Your computer will give other values.

| What | Result |
| --- | --- |
| Splash screen to main window | 4.9 s |
| Dragging the divider above an editor | 10 to 12 ms per picture (median) |
| Playhead while dragging | a new position every 8 ms |
| Instrument windows | open in 0.35 to 0.6 s |
| Key to sound, shared mode, 32 samples | 27 ms |
| Stem Splitter, song of 4:09 min, processor only | about 1:45 min |
| Automatic core checks | 1,037 of 1,037 passed |

## Honest status

This is a work in progress by one person.

- The installer has been tested and finishes in about 1 minute.
- It has run on two computers, one of them a tester's with Windows 10. Other graphics cards, sound devices and Windows versions are untested.
- MIDI keyboards and controllers have not been tested with real devices.
- [It does not build from a fresh clone yet.](docs/building.md)

Known gaps and plans are in the **[Roadmap](docs/roadmap.md)**.

## What it does not do

- It does not contain, download or help to get Logic Pro.
- It does not remove or skip copy protection. When the program checks its own signature, [`host/lb_security.hpp`](host/lb_security.hpp) really verifies hashes, signature and certificate chain and reports the real result.
- It does not change the files of the program.

For openness: the Stem Splitter and ChromaGlow are part of the program, but Logic offers them only on Apple processors. The companion makes them available when the PC is able to run them.

Whether you may run your copy on a computer that is not made by Apple depends on Apple's licence terms and the law where you live. Reading and following them is up to you.

## Repository map

| Folder | What is in it |
| --- | --- |
| [`host/`](host) | The Windows program: Mach-O loader, system library, windows, input, graphics, sound, plug-ins, network, security. Based on Wintosh. |
| [`runtime/`](runtime) | Patches and build scripts for the open source system libraries: Objective-C runtime, libdispatch, CoreFoundation, C++ runtime. |
| [`guest-build/`](guest-build) | Fetches the upstream sources and builds the system libraries, from the C++ runtime to AppKit, from an empty folder. |
| [`frameworks/`](frameworks) | AppKit (based on Darling's Cocotron), SwiftUI, Charts, CoreData, AudioToolbox, AVFoundation, CoreMIDI, CoreML, JavaScriptCore, Metal and others. |
| [`swift/`](swift) | What the Swift runtime and its overlays need. |
| [`companion/`](companion) | Corrections and faster paths that are loaded beside the program. |
| [`plugins/`](plugins) | VST 3 host and plug-in checker, audio device scanner, Audio Unit tests. |
| [`starter/`](starter) | The small program that starts everything. |
| [`installer/`](installer) | The installer with its tests. |
| [`manager/`](manager) | The LogicBridge Manager: macOS plug-ins, log for bug reports, settings. |
| [`fonts/`](fonts) | Scripts that prepare free fonts and symbols. |
| [`tools/`](tools) | Translator from Metal shaders to HLSL and other helpers. |
| [`docs/`](docs) | The pages linked above. |

## Building

There is no one-step build yet. What exists, what is missing and which upstream sources are needed is described in **[Building](docs/building.md)**.

## Licence and thanks

LogicBridge as a whole is under the [GNU General Public License, version 3](LICENSE), because it builds on Darling. Files that come from other projects keep their own licence: see [NOTICE.md](NOTICE.md) and [`licences/`](licences). See also the [changelog](CHANGELOG.md).

It would not exist without [Darling](https://github.com/darlinghq/darling), [Cocotron](https://github.com/darlinghq/darling-cocotron), [Wintosh](https://github.com/tarekwasfy01/Wintosh), [Swift](https://github.com/swiftlang/swift), [QuickJS](https://github.com/quickjs-ng/quickjs), [Inter](https://github.com/rsms/inter), [Framework7 Icons](https://github.com/framework7io/framework7-icons), [7-Zip](https://www.7-zip.org) and many others listed in the notice.

If you hold rights to something in here and see a problem, please open an issue. It will be looked at and, where needed, removed.
