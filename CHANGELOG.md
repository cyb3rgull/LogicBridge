# Changelog

Internal revisions carry the letter R. Only the last ones are listed.

## 0.576 (R576) · 28 December 2026

**Fixed**
- Knobs, sliders and buttons have smooth edges at scales such as 125 % and 150 %. Before, pixels were left out when a picture was made smaller.
- The knob of the master volume sits in the middle, and the dark line at the right end of its groove is gone.
- Texts, symbols and controls no longer sit up to one pixel too low.

## 0.575 (R575) · 28 December 2026

**Fixed**
- Menus inside a popover open in front of it. Before, *Type* in the style list of the Session Players opened behind it and could not be used.
- A popover opens at its full size at the first click and follows its content while it is open.
- A popover without room on its side opens on the other one and stays on the screen.

## 0.574.1 (R574.1) · 28 December 2026 · first release with a setup

**New**
- The setup brings Microsoft's C++ runtime along and uses it when Windows has none or only an older one. A freshly installed Windows needs nothing else, and nothing is downloaded.
- Free symbols (Framework7 Icons) take the place of the system symbols of macOS.
- Extensive documentation with pictures.

**Fixed in installed versions**
- Empty buttons, a grey control bar, a grey strip in the mixer and a missing master slider

## R573 · First start
- The first start opens *New Track* instead of a prepared project.
- "What's New" and the window for the essential sounds are drawn correctly and show their sizes.
- Program and project icons are made from the user's own copy.

## R572 · Installer
- Setup for `.dmg`, `.app` and folders by drag and drop, in ten languages, without administrator rights
- `.logicx` projects with icon and double click
- Uninstaller that leaves only the projects

## R571 · Playhead
- The playhead follows the mouse every 8 instead of 32 ms.

## R570 · Plug-ins and latency
- The buffer size set in Logic counts in Windows' shared mode too.
- Musical Typing with the places of the keys on the PC keyboard
- Fixes for several VST 3 plug-ins

## R569 and R568 · Windows
- Instrument windows open in 0.35 to 0.6 s and stay where they open.

## R567 · Languages
- Choice of the language in Logic's settings

## R566 · Machine learning
- Stem Splitter on the graphics card, ChromaGlow

## R558 to R565 · Speed and sound
- WASAPI exclusive and ASIO as devices of their own
- Complete pictures without flicker while dragging
- Settings and dialogs in the style of Windows 11
