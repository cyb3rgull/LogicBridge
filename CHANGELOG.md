# Changelog

Internal revisions carry the letter R. Only the last ones are listed.

## 0.585 (R587) · 2 January 2027

Everything that Logic Pro wanted drawn and LogicBridge left out, Remix FX, and an updater.

**Updates from inside the LogicBridge Manager**
- The manager looks for a newer version on GitHub when it is opened. One click on *Download and install* loads the setup, compares it with the SHA-256 that GitHub names and installs it over your version. It uses the Logic Pro that is already installed, so there is nothing to drop in again. Sounds, settings, language and projects stay.
- Nothing is downloaded without your click, and looking for updates can be switched off in the settings.

**Remix FX (issue #4)**
- With *Lock* off, a pad or slider works while you hold it, and the sound is dry again when you let go.
- The glowing trail under the pointer is drawn.

**Logic no longer stops**
- Logic could crash while something with a soft edge was being dragged, for example a Remix FX slider. The version before had this fault too.

**Drawn for the first time**
- Shadows of controls, pictures and text, gradients without a named colour space, tiled pictures, pattern fills, outlined text, pictures with a masked colour, single round corners, pictures with a fixed edge.
- The numbers in the circles of the Session Player editor.
- The pictures of all 17 tools in the tool menus, with the check mark beside them.
- Several symbols that were empty squares or missing.

## 0.584 (R584) · 1 January 2027

The result of a long test run: every menu, every editor, every settings tab and almost every effect and instrument of Logic was opened and used, the editors were also clicked at random, and whole songs were built for hours.

**Logic no longer stops**
- Crash at every start, or when *Install* was opened in *Control Surface Setup*, once Logic saw a MIDI device it could not place (0xC00000FD, `exit=139`). This is issue #3, and most likely the Live Loops crash of issue #2 as well.
- *Rotate* in a row of the Step Sequencer crashed Logic.
- Functions that use random numbers could crash Logic, or always got the same value.
- *Show Staff Styles* in the Score Editor froze Logic.
- Alt+F4 in some dialogs, for example *Stem Splitter*, closed the window while Logic went on waiting for the answer.
- *MIDI Transform* took longer every time it was opened (1.2 s at the 70th time, now always 0.2 to 0.3 s).

**Mouse**
- The mouse wheel in long menus: three rows for each step, a quick turn goes further, and the keyboard keeps working afterwards. Before, Esc, Enter and the arrow keys were dead once the wheel had been used.
- Notes in the Piano Roll can be clicked everywhere.
- Buttons with several parts act only when the mouse is let go over the part that was pressed.

**Privacy**
- Licence and serial numbers, and the names of licensees, that a plug-in shows in an error message no longer get into logs and reports.

**Windows and dialogs**
- The settings no longer shrink to a strip without tabs after the *Sound Library* tab.
- A new window for choosing fonts. A choice applies at once.
- The place of the Sound Library can be chosen.
- Titles and hints show Windows paths and Windows keys.

**Picture**
- Mixer window: the names at the left (EQ, MIDI FX, Audio FX) were missing when one scrolled up.
- The scroll bar in the list of staff styles was a dot and could not be dragged.
- At uneven scales such as 135 %, thin lines of the previous picture could stay.
- Automation in the track header shows its parameter, and long texts show their last line.
- The Step Sequencer shows its patterned backgrounds.

## 0.583 (R583) · 31 December 2026

**Session Players play**
- Bass Player and Keyboard Player regions were empty, and the Drummer left out whole bars. Logic stores the styles of its players in a form that LogicBridge read as empty. All three now play in every bar. For regions made with an older version, press **Regenerate** once.

**Memory**
- The small neural networks of some effects no longer leave their memory behind. A song with Session Players kept about 260 MB until Logic was closed.

**Windows and dialogs**
- A project that was saved on another screen no longer opens windows where nobody can reach their title bar.
- Alt+F4 in a dialog without a close button now cancels it. Before, Logic went on as after OK.
- The Piano Roll opens at the notes, not at the lowest octave.

**Menus**
- Menus that are higher than the screen scroll with the mouse wheel.
- Typing chooses an entry, and searches in Logic's plug-in menus.
- Pop-up menus in tables work, and submenus open.

**Control surfaces**
- The MIDI ports can be chosen in *Control Surface Setup*, and the choice is there again after a restart. Before, the menu in the list did nothing. Choose the port of your device: Logic itself turns an input that is set to *Any* into *Invalid Port* at the next start.
- A list whose entries change while it is open can no longer hang Logic.
- The modules for the different devices are no longer mistaken for one another.

**Picture**
- Small animations are shown: waiting Live Loops cells pulse, check marks grow, wheels turn.
- Chord names on the pads of the play surface, letters like "g" and "q" in low fields, the insertion point in empty fields.
- Dates and numbers follow the region that is set in Windows.

**Setup**
- A drive that cannot hold Logic (memory stick with FAT or exFAT, network drive) is recognised before anything is copied.

**For reports**
- When a crash comes from calls that repeat without end, the log now names them. This is for the crash with Live Loops demo projects ([#2](https://github.com/cyb3rgull/LogicBridge/issues/2)), which could not be reproduced yet.

## 0.582 (R582) · 30 December 2026

**Fixed**
- A rare crash at the start on PCs whose sound chip brings an ASIO driver. LogicBridge released the driver as soon as it said that it had stopped, but the driver's own thread was still running and went on with memory that was gone. LogicBridge now waits until that thread has ended. The fault was there since ASIO was added.

## 0.581 (R581) · 30 December 2026

Whole songs, for hours, without a restart. An automatic test now records, cuts, mixes, saves and exports one song after the other. What it found is fixed here. In the last run it finished 26 songs in 3 hours and 20 minutes without a fault, a crash or a dropout.

**Fixed**
- **Memory:** working on one song after the other left about 1.9 GB behind per song, now about 85 MB. Views, windows, tracking areas and save dialogs that were closed stayed in memory, delayed calls held on to their objects, and every drawn view kept its own work space.
- Sound no longer breaks off once about 20 seconds after the start. The search for audio devices asked the ASIO driver while it was already playing.
- A rare hang at the start is gone (about 3 of 100 starts before, none in 9,500 afterwards).
- Work that one thread hands to another arrives. Before, some of it was never done, or the caller waited forever.
- New objects no longer inherit the observers of old ones that were at the same address.
- Windows menus and the handles of ended threads are given back.
- A second project opens in a maximised window, as the first one does.
- The box *Do not show this message again* appears in Logic's language.

**Known**
- Memory still grows a little with every song. Hours of recording from a real audio interface have not been tested.

## 0.578 (R578) · 29 December 2026

Thanks to the first tester for a careful report.

**New**
- **LogicBridge Manager:** a second program with its own icon. It installs macOS Audio Units from `.dmg`, `.pkg`, `.zip` and `.component` and tests each one, records a log for bug reports (without names and paths), and holds the settings.
- **macOS plug-ins:** Audio Units with an Intel part run in Logic, with their windows and saved settings.
- **MIDI:** the MIDI devices of Windows appear in Logic, also when they are plugged in later.
- Logic's notifications appear as notifications of Windows.

**Fixed**
- Live Loops no longer stall or crash after a while.
- The Mastering Assistant no longer falls silent with *Excite* and the character *Clean*, and no longer ends the program when the character changes.
- Sound packs go on where a download broke off. A cancelled download no longer ends Logic, and packs that were interrupted can be loaded again.
- The display in the control bar grows with its content and is no longer cut off.
- Fewer Windows plug-ins are turned away: what counts is whether a plug-in works. The reason for a refusal is shown.
- Pop-up menus open at the right height, and the mixer no longer slides sideways at scales such as 135 % after a new instrument.

## 0.577 (R577) · 29 December 2026

Every part of the interface was looked at again, this time at scales between 100 % and 250 % and not only at the round ones.

**Fixed**
- Active plug-ins are blue and buttons have their background at every scale. At some of them, such as 135 %, both were missing.
- Track headers no longer stay empty after the Smart Controls were opened.
- The playhead has its full size at every scale, the step sequencer keeps its division menu at 175 %, and the *M*, *S*, *R* and *I* buttons have no fine lines.
- Multipressor, Match EQ, BPM Counter, Retro Synth and Studio Piano show all their texts, in the right weight and place.
- Without a microphone, sound output no longer restarts when the only input is the ASIO driver of the same sound chip.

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
