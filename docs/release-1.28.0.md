## OS Studio 1.28.0 — Festplatten retten mit dem Rettungs-Stick

**[App herunterladen (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.28.0/OS-Studio-1.28.0-Universal.dmg)** · **[Kurzanleitung (PDF)](https://github.com/kislab/macos-studio/raw/main/docs/OS-Studio-Kurzanleitung.pdf)** · **[Website](https://osstudio.shop/)**

- **Rettungs-Stick mit OSStudio Revive:** OS Studio erstellt einen USB-Stick, der Intel-Macs und PCs (mit UEFI) direkt in ein einfaches Rettungsprogramm startet. Die kaputte Festplatte wird nur gelesen, unterbrochene Rettungen lassen sich fortsetzen.
- **Startet wie eine eigene App:** eigene Startanimation, ein Einrichtungsassistent (Auflösung, Schriftgröße, Tastatur, Internet) und danach nur das Rettungsprogramm, kein Desktop.
- **Fern retten:** Bei defektem Bildschirm oder defekter Tastatur steuerst du die Rettung komplett von OS Studio aus. Ein WLAN dafür lässt sich beim Erstellen auf den Stick legen. Der Rechner erscheint in allen Standorten, bis ihn einer sich zuordnet.
- **Sechs Rettungswege und alle gängigen Formate:** liest APFS, HFS+, FAT32, ExFAT, NTFS, ext, XFS, Btrfs und weitere. Ziel ist eine ExFAT-Festplatte.
- **Tab „Datenrettung“ in der Werkstatt:** alle Rettungen des Standorts mit Fortschritt und Ergebnis. „Daten öffnen“ zeigt die geretteten Dateien.
- **Eigener Zugang je Stick:** Sticks sehen nur ihre eigenen Berichte und Aufträge und lassen sich sperren.

Der Werkstatt-Server braucht einmal die Migrationen `1766400000_rescue.js` (Berichte), `1766500000_rescue_remote.js` (Fern retten), `1766600000_rescue_assign.js` (Zuordnung zum Standort), `1766700000_rescue_delete.js` (Löschen aus der Ferne) und `1766800000_rescue_central.js` (Berichte ohne Standort, Entsperren aus der Ferne) und `1766900000_rescue_checks.js` (Prüfberichte) aus `server/pb_migrations`. Grundlage des Sticks ist [SystemRescue](https://www.system-rescue.org/).

Universal für Intel und Apple Silicon, ab macOS 13. Build 112.
