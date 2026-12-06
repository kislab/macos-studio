<p align="center"><img src="assets/icons/macos_studio_icon.png" width="112" alt="OS Studio"></p>

# OS Studio

**macOS-Installer laden, lokale Installer verwalten und bootfähige USB-Sticks erstellen.** Eine native macOS-App mit SwiftUI, Gerätebildern und einer übersichtlichen Mac-Modellauswahl.

**[Website](https://kislab.github.io/)** · **[DMG herunterladen](https://github.com/kislab/macos-studio/releases/latest)** · **[Was ist neu](https://kislab.github.io/neu.html)** · **[Fehler melden](https://github.com/kislab/macos-studio/issues)**

## Installation

1. Die aktuelle **OS-Studio-…-Universal.dmg** unter [Releases](https://github.com/kislab/macos-studio/releases) herunterladen.
2. Die DMG öffnen und **OS Studio** auf **Programme** ziehen.
3. Die DMG auswerfen und die App aus Programme starten.

**Systemanforderungen:** macOS 13 Ventura oder neuer. Die App ist auf Deutsch und Englisch verfügbar (folgt der Systemsprache). Die DMG enthält Intel (`x86_64`) und Apple Silicon (`arm64`) in einer Universal-App. Python wird nicht benötigt.

**Signierung:** Diese Version ist lokal ad-hoc signiert, jedoch nicht mit einer Developer ID signiert oder Apple-notarisiert. macOS kann beim Öffnen des Downloads eine Sicherheitswarnung anzeigen. Eine notarisiert veröffentlichte Version steht noch aus.

## Updates direkt in der App

Ab **Version 1.2** prüft die App automatisch auf neue Versionen. Seit **1.2.2** sucht sie direkt bei jedem Start und danach alle sechs Stunden. Du bekommst einen Hinweis und kannst das Update direkt installieren lassen – ohne eine DMG zu öffnen. Sparkle lädt das Update, prüft dessen Signatur und startet die aktualisierte App neu. Manuell prüfen: **OS Studio → Nach Updates suchen …**.

**Nutzer von 1.1 müssen 1.2 einmal normal installieren**, da die alte Version noch keinen Updater enthält. Neue Updates erfordern ein veröffentlichtes, signiertes Release; ein GitHub-Commit allein genügt nicht. [Anleitung zum Veröffentlichen](docs/UPDATES.md).

## Funktionen

| Bereich | Funktionen |
| --- | --- |
| **Installer laden** | Live-Angebot von Apple plus Apples vollständiger Katalog (auch Versionen für andere Macs, ab macOS 10.13), Prüfsummen-Kontrolle, Versionssuche, Ziel-Mac-Filter, manuelle Versionsanforderung und passende Installer-Symbole. |
| **Installer lokal** | Vorhandene Installer mit Größe und Pfad anzeigen, im Finder öffnen, für USB auswählen oder nach Bestätigung in den Papierkorb verschieben. |
| **Mac prüfen** | Automatische Modellkennung, Gerätebilder, Modell- und Baujahrfilter, Kompatibilitätsübersicht und aufklappbare Details. Neue Macs, iPhones und iPads werden täglich aus Apples Listen erkannt (Namen von AppleDB, abschaltbar). |
| **USB erstellen** | Externe USB-Volumes erkennen und mit Apples `createinstallmedia` ein bootfähiges Installationsmedium erstellen. |

### Downloads

Die App verwendet Apples `softwareupdate` und zusätzlich Apples öffentlichen Softwarekatalog. Versionen, die Apple dem ausführenden Mac nicht anbietet, werden direkt von Apple geladen: ab macOS 11 als `InstallAssistant.pkg` (Installation mit Administratorpasswort), für macOS 10.13–10.15 als Einzeldateien und für OS X 10.10 bis macOS 10.12 als Apple-Abbild; daraus setzt die App ohne Administratorpasswort die Installer-App zusammen. Unterbrochene Downloads lassen sich fortsetzen. Jede Datei wird gegen Apples SHA-256-Prüfdaten geprüft, sofern Apple welche veröffentlicht (bei 10.13 nur Größe und Paketsignatur, bei 10.10–10.12 die Prüfsumme des Abbilds und die Paketsignatur). Installer bis macOS 10.15 enthalten nur ein Intel-`createinstallmedia`, das macOS auf Macs mit Apple-Chip nicht mehr startet (auch nicht mit Rosetta): Laden geht dort, den USB-Stick dann an einem Intel-Mac erstellen. Manuell eingegebene Versionen sind nicht vorab auf Verfügbarkeit geprüft.

Der Balken übernimmt Apples Prozentangaben. Die GB-Anzeige ist mit `≈` als Schätzung aus Paketgröße und Fortschritt gekennzeichnet: Die Vorbereitungsphase kann auch Entpacken enthalten. Die App zeigt keine Mbit/s an. Speicherprüfung, Zeitlimits, Downloadabbruch und Protokoll sind enthalten.

### Lokale Installer

Gesucht wird in `/Applications` sowie Programme, Downloads und Schreibtisch im Benutzerordner. Andere Speicherorte lassen sich manuell hinzufügen. Unvollständige Installer bleiben mit Warnhinweis sichtbar und können entfernt werden. Für USB werden zusätzlich lesbare, nicht leere Installationsdaten in `Contents/SharedSupport` vorausgesetzt; das ist keine vollständige Integritätsprüfung. Erkannt werden Installer-Apps mit ausführbarem `createinstallmedia`; die Suche ist keine vollständige Laufwerksdurchsuchung und erfasst keine beliebigen DMG-/PKG-Dateien.

**Löschen verschiebt die ausgewählte Installer-App in den Papierkorb.** Das installierte Betriebssystem bleibt erhalten. Der Installer wird vor dem Verschieben erneut geprüft; während laufender Vorgänge ist Löschen gesperrt. Speicher wird erst beim Leeren des Papierkorbs freigegeben.

### USB-Installationsmedium

Die Erstellung **löscht das ausgewählte Ziel-Volume**. Vorher prüft die App, ob der Stick groß genug ist (mindestens 16 GB bzw. Installergröße plus Reserve). Nach der Zielbestätigung öffnet sich Terminal; dort wird das Mac-Passwort für `sudo` eingegeben. Noch vor dem Löschen schreibt der Vorgang eine Testdatei auf den Stick: Verweigert macOS Terminal den Zugriff, bricht er ab, ohne den Stick zu verändern. „Abbrechen“ in der App stoppt den Vorgang auch im Terminal. Interne Laufwerke werden ausgeschlossen; Volume-UUID, Mountpoint und intern/extern werden vor dem Schreiben erneut geprüft.

Schritte, Prozentangaben und Protokoll von `createinstallmedia` erscheinen live im Terminal-Fenster und gleichzeitig in der App. Terminal benötigt einmalig Zugriff auf Wechselmedien oder Festplattenvollzugriff. Der Weg über Terminal ist nötig, weil macOS den Schreibzugriff bei AppleScript-Administratorrechten dem Systemdienst `authtrampoline` zuordnet und `createinstallmedia` dann mit Fehler 250 abbricht.

## Bekannte Grenzen und Teststand

- Die Kompatibilitätsdatenbank ist lokal gespeichert und keine aktuelle Live-Auskunft von Apple.
- Nicht jedes historische Modell und nicht jeder zukünftige macOS-Release ist enthalten.
- Ein Test auf echter Intel-Hardware steht aus; beide Architekturen sind im Build enthalten.
- Oberfläche, Apple-Katalogabfrage, USB-Erkennung und zwölf automatisierte Prüfgruppen wurden geprüft.
- Ein vollständiger Installer-Download und ein echter USB-Schreibvorgang wurden für dieses Release nicht durchgetestet.

## Selbst bauen

Voraussetzung: Apple-Entwicklungswerkzeuge mit Swift und Unterstützung für beide Architekturen.

```sh
git clone https://github.com/kislab/macos-studio.git
cd macos-studio
./native/build-app.sh
```

Die Universal-App liegt anschließend in `dist/`; dort landen auch DMG, ZIP und Prüfsummen. Es bleiben automatisch nur die drei neuesten Versionen erhalten. Zum Erstellen der DMG:

```sh
./native/build-dmg.sh
```

Eine bereits vorhandene DMG muss vorher umbenannt werden. Für die lokale Erstellung wird ad-hoc signiert; der Build führt keine Notarisierung durch.

### Prüfungen

```sh
swift run --package-path native StudioChecks
```

Neun Prüfgruppen decken Parser, Eingabevalidierung, Fortschrittsmetriken, USB-Laufwerksschutz, Escaping, Prozessausgabe, Zeitlimits, Abbruch sowie lokale Installer und Papierkorbverhalten ab. Kein XCTest erforderlich. Der Papierkorbtest verwendet ausschließlich eine selbst erstellte Test-App.

### Prüfsumme des Downloads

DMG und zugehörige `.sha256`-Datei in denselben Ordner laden und dort ausführen:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

## Projektstruktur

- `native/Sources/MacOSStudio`: SwiftUI-Oberfläche, Ressourcen und Anwendungslogik
- `native/Sources/StudioCore`: Prozessrunner, Modelle, Parser und Installer-Verwaltung
- `native/Tests/StudioCoreTests`: ausführbare Swift-Prüfungen
- `native/build-app.sh`: Universal-Build und App-Bundle
- `native/build-dmg.sh`: DMG und Prüfsumme
- `assets/icons/AppIcon.icns`: App-Icon für den Build

Unabhängiges Projekt, nicht von Apple entwickelt oder unterstützt. macOS und zugehörige Produktnamen sind Marken von Apple.
