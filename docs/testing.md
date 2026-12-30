# Testing

[← Back to the overview](../README.md)

A compatibility layer fails in small ways: a number that is off by one, a lock that is taken twice, a picture that is one pixel too high. LogicBridge is therefore tested in several rings. All tests run without sound and on a desktop that nobody sees, so the PC stays usable.

| Ring | What it does |
| --- | --- |
| **Core suite** | 1,037 checks against the real Logic Pro 13 in a test installation: loading, memory, threads, layers, masks, re-entry, audio, files. Every release has to pass all of them. |
| **Installer, engine** | Installs from disk images, apps and folders that a script makes itself. Refuses damaged, incomplete, wrong and outdated ones. Cancels at different points and checks that the earlier installation is still the same. |
| **Installer, Windows** | Shortcuts, file type, icons, entry under *Installed apps*. After removal it compares registry and folders: nothing may be left but the projects. |
| **Installer, window** | Clicks through the installer and looks at its pictures. |
| **Shader translator** | Translates constructed shaders, compiles them and compares numbers. |
| **Fresh start** | Installs into an empty place and starts Logic as a new user would see it. This also imitates a computer without the C++ runtime and lists every file that is loaded: each has to come from LogicBridge or from Windows. |
| **Picture comparison** | Compares windows before and after a change. Logic's own look must not change. |
| **Endurance** | Builds whole songs one after the other for hours, without a restart: drags in audio and MIDI, records two minutes over a virtual cable, cuts, inserts ten effects, opens the editors, plays while everything is operated, saves, exports, opens the project again and exports once more. Both exports are compared sample by sample. Memory, handles and threads are noted every 30 seconds. |
| **Timing** | Measures the time from input to picture, with the median and the slowest five percent. |

## Rules

- Find the cause and fix it for everybody. No special case for one test.
- A function that is missing says so. It does not return invented success.
- Measured values are given as they are, also when a target is missed.
- Changes are small, and each one can be taken back.
- Only copies of projects are used.

## Last endurance run

30 December 2026, version 0.581: 26 whole songs in 3 hours and 20 minutes without a restart. No fault, no crash, no audio block that came too late, and every export was the same after the project was opened again. Memory grew by about 85 MB per song (1.9 GB in version 0.578) and open handles by about 45. Both are better but not solved completely. The test records over a virtual cable: hours of recording from a real interface have not been tested.

## What the tests cannot tell

They run on one PC with one graphics card, and the core suite uses the author's development copy of Logic Pro. They do not show that an unmodified App Store copy starts, or that other hardware works. Reports about that are the most valuable help this project can get.

The scripts of the installer tests are in [`installer/test`](../installer/test) and the test of the shader translator is in [`tools/test_air2hlsl.py`](../tools/test_air2hlsl.py). A driver without a device and the tests that go with it (`lbasiotest.cpp`, `asio_cycle.cpp`) are in [`plugins/audio-devices/test`](../plugins/audio-devices/test). Two small programs for threads and observer lists are in [`tools/guest-tests`](../tools/guest-tests). The core suite and the endurance test are not published, because their scripts depend on the author's workspace.
