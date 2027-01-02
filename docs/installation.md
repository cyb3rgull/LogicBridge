# Installation

[← Back to the overview](../README.md)

<p align="center"><img src="images/installer-en-drop.webp" alt="Drop your Logic Pro here" width="85%"></p>

## What you need

- Windows 11, 64-bit, on an x86-64 processor
- a graphics card with Direct3D 11 and its current driver
- about 5 GB of free space, plus room for sound packs
- **your own copy of Logic Pro 13.0** as a `.dmg`, as `Logic Pro.app` or in a folder

**Nothing else.** The setup brings everything that it needs along, including the parts that a freshly installed Windows does not have. There is no Python, .NET or Visual C++ package to install first, nothing is downloaded during the installation, and no administrator rights are needed.

> [!NOTE]
> The installer has been tested with purpose-made packages. Installing and starting an unmodified App Store copy has not been confirmed yet. See the [status](../README.md#honest-status).

## Step by step

1. Download `LogicBridge.Setup.exe` from the [latest release](../../../releases/latest).
2. The file is not signed with a certificate, so Windows SmartScreen may warn. Compare the SHA-256 value with the one in the release notes before you start it:

   ```powershell
   Get-FileHash .\LogicBridge.Setup.exe
   ```

3. Drop your Logic Pro into the window, or click to choose it. Folders are searched, and disk images are read directly without mounting them.
4. Check what was found and choose the language and the place.
5. Click **Install**.

<table>
  <tr>
    <td width="50%"><img src="images/installer-en-ready.webp" alt="Logic Pro found"></td>
    <td width="50%"><img src="images/installer-en-done.webp" alt="Finished"></td>
  </tr>
</table>

## What the setup checks

It checks that the app is Logic Pro, that the version is supported and that every file the app lists is there with the right content. A damaged or incomplete copy is refused before anything on your computer changes. If something fails halfway, or if you cancel, the earlier installation stays as it was.

It does not ask where your copy comes from and sends nothing to anybody.

## What it does

| Step | Detail |
| --- | --- |
| Copy | `Logic Pro.app` is copied without a change. |
| Runtime | The LogicBridge part is unpacked beside it. |
| Shaders | The Metal shaders in your copy are translated for Direct3D on your own computer. |
| Icons | Program and project icons are made from your copy. |
| Windows | Start menu and desktop shortcut, entry under *Installed apps*, `.logicx` projects with icon and double click. |

The setup starts in the language of Windows and knows ten: German, English, Spanish, French, Italian, Japanese, Korean, Portuguese, Simplified and Traditional Chinese.

## Where things are

| Place | Content |
| --- | --- |
| `%LOCALAPPDATA%\Programs\Logic Pro` | The program |
| `%LOCALAPPDATA%\Logic Pro` | Sounds, settings, logs of the last sessions |
| `Music\Logic` | Your projects |

## First start

The first start takes longer, because LogicBridge looks at your Windows plug-ins and Logic builds its index of sounds. After that, Logic offers its essential sounds.

## Fonts

LogicBridge contains no fonts of Apple. [Inter](https://github.com/rsms/inter), adjusted in its measures, stands in for the system font of macOS, and rebuilt [Framework7 Icons](https://github.com/framework7io/framework7-icons) stand in for the system symbols. The fonts that Logic Pro itself brings are used as they are.

## Updating

From 0.585 on, open the **LogicBridge Manager**. It looks for a newer version on GitHub and shows a dot at *Settings*. *Download and install* loads the setup, compares it with the SHA-256 that GitHub names and installs it over your version, with the Logic Pro that is already there. Close Logic first. Only the question for the newest version goes to GitHub; you can switch it off in the settings.

You can also run a newer setup by hand. It installs over the old version. Either way, sounds, settings and projects stay.

## Removing

Use *Settings > Apps > Installed apps > Logic Pro > Uninstall*. You can keep the sounds and settings or remove them too. **Your projects are never deleted.**

## Without a window

```powershell
& ".\LogicBridge.Setup.exe" --install "D:\Logic Pro.dmg" --language en --log setup.txt
```

`--target` chooses another place. `--identify` in place of `--install` only says what was found.
