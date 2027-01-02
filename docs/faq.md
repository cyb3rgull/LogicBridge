# Frequently asked questions

[← Back to the overview](../README.md)

### Is this an emulator or a virtual machine?
No. The x86-64 code of Logic Pro runs directly on your processor. LogicBridge takes the place of macOS and its frameworks.

### Does it contain Logic Pro?
No. You need your own copy. LogicBridge does not contain, download or help to find one.

### Which version of Logic Pro?
13.0 for Mac. Other versions are refused by the installer, because they need functions that have not been checked.

### Does the App Store version start?
**That is not confirmed yet.** Development used a copy that is not in App Store condition. The test with an original is the next big step. If the program asks for a receipt that only a Mac can provide, LogicBridge will not get around it.

### Do I need Python, .NET or Visual C++ packages?
No. The setup brings everything along and downloads nothing.

### Windows warns about the setup. Why?
It has no paid signing certificate, so SmartScreen does not know it. Compare the SHA-256 value with the one in the release notes.

### Does it need administrator rights?
No. Everything lies in your user folder.

### Does it work on Windows 10, on ARM or on a processor without AVX2?
Untested. Windows 11 on x86-64 is the target. The Stem Splitter needs AVX2 on the processor.

### Do my Windows plug-ins work?
64-bit VST 3 plug-ins, yes, with the usual exceptions of single plug-ins. VST 2 and 32-bit plug-ins do not. See [Audio and plug-ins](audio.md).

### Can I exchange projects with a Mac?
The projects are written by Logic Pro itself, so the format is the same. Audio Units with an Intel part can be installed with the LogicBridge Manager. The others are missing on Windows, and VST 3 plug-ins are not found on the Mac.

### Can I use an audio interface with ASIO?
Yes. ASIO drivers appear in Logic's own list of devices. Only a few have been tried.

### Does it work with Logic Remote, iCloud or the App Store?
Not tested or not supported. Updates from the App Store do not exist on Windows.

### Why does the text look slightly different from a Mac?
The system font of macOS may not be passed on, so Inter stands in for it. Logic's own fonts are the original ones from your copy.

### What does the uninstaller leave behind?
Only your projects, and sounds and settings if you choose to keep them.

### Is it legal?
This is not legal advice. LogicBridge contains no code of Logic Pro or macOS and skips no copy protection. Apple's licence terms limit on which computers its software may be used, and laws differ between countries. Please check that for yourself.

### Does it collect data?
No. LogicBridge itself sends nothing about you. Since 0.585 the LogicBridge Manager asks GitHub for the newest version when it is opened; this can be switched off in its settings. Logic Pro contacts Apple's servers when you download sounds.

### How can I report a problem?
Open an issue with your Windows version, graphics card and sound device. The logs of the last sessions are in `%LOCALAPPDATA%\Logic Pro\Logs`. Look through them before you attach one, because they contain names of folders and projects. Never attach parts of Logic Pro.
