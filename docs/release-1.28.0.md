## OS Studio 1.28.0 — Festplatten retten mit dem Rettungs-Stick

**[App herunterladen (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.28.0/OS-Studio-1.28.0-Universal.dmg)** · **[Kurzanleitung (PDF)](https://github.com/kislab/macos-studio/raw/main/docs/OS-Studio-Kurzanleitung.pdf)** · **[Website](https://osstudio.shop/)**

- **Rettungs-Stick mit OSStudio Revive:** OS Studio erstellt einen USB-Stick, der Intel-Macs und PCs (mit UEFI) direkt in ein einfaches Rettungsprogramm startet. Die kaputte Festplatte wird nur gelesen, unterbrochene Rettungen lassen sich fortsetzen.
- **Startet wie eine eigene App:** eigene Startanimation, ein Einrichtungsassistent (Auflösung, Schriftgröße, Tastatur, Internet) und danach nur das Rettungsprogramm, kein Desktop.
- **Tab „Datenrettung“ in der Werkstatt:** alle Rettungen des Standorts mit Fortschritt und Ergebnis. „Daten öffnen“ zeigt die geretteten Dateien.
- **Eigener Zugang je Stick:** Sticks können nur Berichte senden und lassen sich sperren.

Für die Berichte braucht der Werkstatt-Server einmal die Migration `server/pb_migrations/1766400000_rescue.js`. Grundlage des Sticks ist [SystemRescue](https://www.system-rescue.org/).

Universal für Intel und Apple Silicon, ab macOS 13. Build 112.
