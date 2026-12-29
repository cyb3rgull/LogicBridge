# Audio, MIDI and plug-ins

[← Back to the overview](../README.md)

<p align="center"><img src="images/settings-audio.webp" alt="Audio settings" width="85%"></p>

## Sound devices

Every way to reach a device appears as a device of its own in *Logic Pro > Settings > Audio > Devices*. You choose it there as on a Mac.

| Entry | What it is | Use it for |
| --- | --- | --- |
| The name of the device | WASAPI shared | Everyday use. Other programs can play at the same time. |
| `Exclusive: ...` | WASAPI exclusive | Low latency without a special driver. Logic has the device for itself. |
| The name of an ASIO driver | ASIO | Audio interfaces with their own driver. |

The CoreAudio side of Logic Pro sees ordinary devices with sample rates, buffer sizes, channels and latencies. The host does the work with WASAPI and ASIO. The buffer size set in Logic counts in shared mode too, as far as the Windows driver allows.

Key to sound on the author's PC (built-in sound chip, shared mode): 27 ms at 32 samples and 33 ms at 128 samples. Exclusive mode was the fastest there.

### Recording

Recording works with latency compensation. With *Exclusive* on both input and output, monitoring through Logic was nearly without delay on the author's PC.

## Plug-ins of Logic

They are part of Logic Pro and run as they are, with their original windows. LogicBridge provides the Audio Unit interface, the signal processing library (vDSP, BNNS and others) and Metal for the pictures.

<p align="center"><img src="images/channel-eq.webp" alt="Channel EQ" width="85%"></p>

## Windows VST 3 plug-ins

64-bit VST 3 plug-ins from the usual Windows folder show up in Logic's menus as if they were Audio Units.

1. A scanner loads each new plug-in in a process of its own, up to eight at once, on a desktop that nobody sees. A plug-in that crashes takes only its own process along.
2. Good plug-ins are registered as Audio Units, with name, maker and channel layouts.
3. Logic loads them in its own way. Sound, parameters, automation, presets and state go through a bridge.
4. The window of the plug-in is a real Windows window inside Logic's plug-in window.

The binary interfaces of VST 3 and ASIO are described in this project's own header files. No code from Steinberg's SDKs is included.

Not supported: VST 2 and 32-bit plug-ins.

## Audio Units for macOS

Audio Units (version 2) that contain code for Intel processors run as they are.

1. Drop the `.dmg`, `.pkg`, `.zip` or `.component` into the LogicBridge Manager. It reads the package itself; scripts inside a package are not run.
2. Each Audio Unit is tested in a process of its own: load, open, process sound, save its state, open its window. Only those that pass are offered to Logic.
3. Logic lists them like on a Mac, with their own windows. Projects keep their settings.

So far this has been tried with one plug-in from another maker, the free Dexed. Not supported: Audio Units only for Apple processors, and plug-ins with copy protection such as iLok.

## Machine learning

| Function | How it runs |
| --- | --- |
| Stem Splitter | On the graphics card through DirectML. Without a suitable card, on the processor with AVX2: a song of 4:09 minutes took about 1:45 minutes. |
| ChromaGlow | Through an own implementation of the neural network interface that Logic uses. |
| Smart Tempo | The model of Logic runs through LogicBridge's CoreML. |

The models come from your copy of Logic Pro. None are part of LogicBridge.

## MIDI

CoreMIDI is mapped to the MIDI devices of Windows. Devices may be plugged in and out while Logic runs. **It has not been tested with a real keyboard or controller yet**, only with simulated ones, because the author has none. Musical Typing with the computer keyboard works, with the layout of a German or English keyboard.
