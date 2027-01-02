<p align="center"><img src="docs/images/banner.webp" alt="LogicBridge: führt Logic Pro 13 als natives Windows-Programm aus" width="100%"></p>

<p align="center">
  <a href="README.md">English</a> · <b>Deutsch</b><br><br>
  <a href="../../releases/latest"><b>Download</b></a> ·
  <a href="docs/installation.md">Installation</a> ·
  <a href="docs/architecture.md">Aufbau</a> ·
  <a href="docs/graphics.md">Grafik</a> ·
  <a href="docs/audio.md">Audio und Plug-ins</a> ·
  <a href="docs/testing.md">Tests</a> ·
  <a href="docs/faq.md">Häufige Fragen</a> ·
  <a href="docs/roadmap.md">Fahrplan</a><br>
  <sub>Die verlinkten Seiten sind auf Englisch.</sub>
</p>

---

**LogicBridge ist eine Kompatibilitätsschicht, mit der Logic Pro 13 als natives Windows-Programm läuft.** Darunter steckt keine virtuelle Maschine, kein Prozessor-Emulator und kein macOS. Der Mach-O-Code des Programms läuft direkt auf deinem Prozessor. LogicBridge lädt ihn, beantwortet seine Systemaufrufe und stellt die Frameworks bereit, die er erwartet: Fenster, Text, Grafik, Ton, Datenbanken, neuronale Netze und mehr.

Das sind rund 320.000 Zeilen Quellcode in mehr als 1.000 Dateien, abgesichert durch 1.037 automatische Prüfungen.

<p align="center"><img src="docs/images/tracks.webp" alt="Spuren und Step Sequencer in einem Windows-Fenster" width="100%"></p>

> [!IMPORTANT]
> **LogicBridge stammt nicht von Apple und wird von Apple weder empfohlen noch unterstützt.** Es enthält keinen Teil von Logic Pro, keine Dateien aus macOS und keine Schriften von Apple. Du brauchst deine eigene Kopie von Logic Pro. „Logic Pro“, „macOS“, „AppKit“, „Metal“ und andere Namen gehören Apple Inc. und stehen hier nur, um zu sagen, womit diese Software zusammenarbeitet.

## Was funktioniert

Diese Funktionen wurden im Entwicklungsaufbau auf einem Windows-11-PC benutzt oder geprüft.

| Bereich | Das bekommst du |
| --- | --- |
| **Hauptfenster** | Spuren, Inspector, Mixer, Browser, Smart Controls, Live Loops, globale Spuren, Automation, Listen, Notizen. Scharf auf 4K-Bildschirmen mit Windows-Skalierung. |
| **Editoren** | Pianorolle, Step Sequencer, Notation, Session Player, Drum Machine Designer, Event-Liste, Environment. |
| **Logics eigene Plug-ins** | Instrumente und Effekte mit ihren Originalfenstern, zum Beispiel Alchemy, Channel EQ, Multipressor, Limiter, ChromaGlow und der Mastering-Assistent. |
| **Windows-Plug-ins** | VST-3-Instrumente und -Effekte (64 Bit). Logic listet und prüft sie selbst, als wären es Audio Units. |
| **macOS-Plug-ins** | Audio Units für macOS mit Intel-Teil: `.dmg` oder `.pkg` in den LogicBridge Manager ziehen. Er installiert sie und prüft jedes einzelne. |
| **MIDI** | Die MIDI-Geräte von Windows, auch wenn sie erst später angesteckt werden. |
| **Audio** | WASAPI gemeinsam, WASAPI exklusiv und ASIO, wählbar in Logics eigenen Einstellungen. Aufnahme mit Latenzausgleich. |
| **Maschinelles Lernen** | Stem Splitter auf der Grafikkarte über DirectML, ersatzweise auf dem Prozessor. Takterkennung von Smart Tempo. |
| **Einbindung in Windows** | Windows-Dateidialoge, Drag & Drop aus dem Explorer, `.logicx`-Projekte mit Symbol und Doppelklick, Startmenü, normaler Eintrag unter „Installierte Apps“. |
| **Sprachen** | Alle zehn Sprachen, die Logic mitbringt, umschaltbar unter *Einstellungen > Allgemein*. |
| **Sound Library** | Pakete lassen sich laden, installieren und spielen. |

## Bilder

<table>
  <tr>
    <td width="50%"><img src="docs/images/mixer.webp" alt="Mixer"><br><sub><b>Mixer</b></sub></td>
    <td width="50%"><img src="docs/images/session-player.webp" alt="Session Player"><br><sub><b>Session Player</b> mit Drummer-Region</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/alchemy.webp" alt="Alchemy"><br><sub><b>Alchemy</b></sub></td>
    <td><img src="docs/images/channel-eq.webp" alt="Channel EQ"><br><sub><b>Channel EQ</b></sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/new-track.webp" alt="Neue Spur erzeugen"><br><sub><b>Neue Spur erzeugen</b></sub></td>
    <td><img src="docs/images/settings-audio.webp" alt="Audio-Einstellungen"><br><sub><b>Audio-Einstellungen</b> mit einem Windows-Gerät</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/key-commands.webp" alt="Tastaturkurzbefehle"><br><sub><b>Tastaturkurzbefehle</b> mit den Tasten einer PC-Tastatur</sub></td>
    <td><img src="docs/images/settings-language.webp" alt="Sprachwahl"><br><sub><b>Sprachwahl</b> in den Einstellungen</sub></td>
  </tr>
</table>

Die Bilder stammen aus dem Entwicklungsaufbau, mit den freien Symbolen und Schriften des Installers. Was in den Fenstern zu sehen ist, ist die Oberfläche von Logic Pro und gehört Apple.

## Loslegen

<table>
  <tr>
    <td width="50%"><img src="docs/images/installer-de-drop.webp" alt="Installer: Logic Pro hierher ziehen"></td>
    <td width="50%"><img src="docs/images/installer-de-ready.webp" alt="Installer: Logic Pro gefunden"></td>
  </tr>
</table>

1. Lade **`LogicBridge.Setup.exe`** aus dem [neuesten Release](../../releases/latest).
2. Starte es und zieh **deine eigene Kopie von Logic Pro 13.0** ins Fenster: ein `.dmg`, die `.app` oder einen Ordner, in dem sie liegt.
3. Klick auf **Installieren**. Administratorrechte sind nicht nötig, und sonst muss nichts installiert werden.

Ein frisch installiertes Windows 11 genügt: Das Setup bringt alles Nötige mit und lädt nichts herunter. Es prüft Produkt, Version und Vollständigkeit, kopiert die App unverändert, übersetzt ihre Shader für Direct3D und richtet Verknüpfungen und den Dateityp `.logicx` ein. Die Deinstallation entfernt alles wieder und lässt deine Projekte in Ruhe.

Nötig sind Windows 11 (64 Bit), ein x86-64-Prozessor, eine Grafikkarte mit Direct3D 11 und rund 5 GB freier Platz, dazu Platz für Sound-Pakete.

### LogicBridge Manager

Das Setup installiert ein zweites Programm mit eigenem Symbol auf dem Desktop.

<table>
  <tr>
    <td width="50%"><img src="docs/images/manager-en-plugins.webp" alt="LogicBridge Manager: macOS-Plug-in hineinziehen"></td>
    <td width="50%"><img src="docs/images/manager-en-log.webp" alt="LogicBridge Manager: Fehler aufzeichnen"></td>
  </tr>
</table>

- **Plug-ins:** `.dmg`, `.pkg`, `.zip` oder `.component` in das Fenster ziehen. Der Manager installiert die Audio Units darin, prüft jede einzelne und sagt klar, ob sie funktioniert.
- **Protokoll:** Aufzeichnung starten, den Fehler nachstellen, den Moment mit *Strg+Alt+M* markieren. Heraus kommt eine ZIP-Datei für den Fehlerbericht. Namen, Pfade und Adressen werden vorher entfernt, und nichts wird von selbst verschickt.
- **Einstellungen:** Sprache, Verknüpfungen, Dateityp `.logicx` und Ordner.
- **Updates:** Der Manager sieht beim Öffnen auf GitHub nach einer neueren Version (abschaltbar). Ein Klick lädt sie, prüft ihre SHA-256 und installiert sie über deine Version.

Plug-ins nur für Apple-Prozessoren laufen nicht, und Kopierschutz wie iLok wird nicht umgangen.

## So funktioniert es

<p align="center"><img src="docs/images/layers.webp" alt="Schichten: Logic Pro, Companion, Frameworks, Systembibliotheken, Host, Windows" width="100%"></p>

Mac- und Windows-Programme bestehen beide aus x86-64-Maschinencode. Verschieden ist alles drumherum: Dateiformat, Systemaufrufe, Aufrufkonvention und Tausende Funktionen in den Frameworks des Systems. Genau dieses Drumherum liefert LogicBridge.

- **Host:** lädt die Mach-O-Dateien, setzt Systemaufrufe von macOS auf Windows um und verwaltet Fenster, Grafikkarte und Audiogeräte.
- **Frameworks:** Bibliotheken in Objective-C, Swift und C mit den Schnittstellen, gegen die das Programm gebaut ist. Manche sind aus freien Projekten portiert, andere nach öffentlicher Dokumentation neu geschrieben. Allein SwiftUI hat rund 19.000 Zeilen.
- **Companion:** korrigiert oder beschleunigt einzelne Methoden im Speicher. Die Dateien von Logic bleiben, wie sie sind.

Ausführlich auf Englisch: [Aufbau](docs/architecture.md), [Grafik](docs/graphics.md), [Audio und Plug-ins](docs/audio.md).

## Ehrlicher Stand

LogicBridge ist die laufende Arbeit einer einzelnen Person.

- Der Installer wurde geprüft und der gesamte Vorgang dauert nur rund eine Minute auf dem Testsystem. 
- Gelaufen ist es bisher auf zwei Computern, einer davon gehört einem Tester und hat Windows 10. Andere Grafikkarten, Audiogeräte und Windows-Versionen sind ungetestet, echte MIDI-Keyboards und Controller ebenso.
- Aus einem frischen Klon lässt es sich [noch nicht bauen](docs/building.md).

## Was es nicht tut

- Es enthält Logic Pro nicht, lädt es nicht und hilft nicht, es zu bekommen.
- Es entfernt oder umgeht keinen Kopierschutz. Prüft das Programm seine Signatur, rechnet [`host/lb_security.hpp`](host/lb_security.hpp) wirklich nach und meldet das echte Ergebnis.
- Es ändert die Dateien des Programms nicht.

Der Offenheit halber: Stem Splitter und ChromaGlow stecken im Programm, Logic bietet sie aber nur auf Apple-Prozessoren an. Der Companion macht sie verfügbar, wenn der PC sie ausführen kann.

Ob du deine Kopie auf einem Computer benutzen darfst, der nicht von Apple ist, hängt von Apples Lizenzbedingungen und dem Recht deines Landes ab. Das zu prüfen ist deine Sache.

## Lizenz

LogicBridge steht als Ganzes unter der [GNU General Public License, Version 3](LICENSE), weil es auf Darling aufbaut. Dateien aus anderen Projekten behalten ihre eigene Lizenz: siehe [NOTICE.md](NOTICE.md) und [`licences/`](licences).
