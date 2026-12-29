## OS Studio 1.33.1 — Passwort vorab, Ladebalken, Standort-Anzeige

**[App herunterladen (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.33.1/OS-Studio-1.33.1-Universal.dmg)** · **[Website](https://osstudio.shop/)**

Kleine Verbesserungen am Vollbild-Fenster auf dem Kundenmac (aus 1.33.0):

- **Passwort zuerst:** Das Mac-Passwort des Kunden (nur für die tieferen, rein lesenden Prüfungen) wird jetzt direkt am Anfang abgefragt – noch bevor das Vollbild-Fenster aufgeht. Ohne Passwort werden nur die wenigen Tiefen-Prüfungen übersprungen.
- **Ladebalken:** Während der Prüfung zeigt das Fenster einen Fortschrittsbalken mit Prozentanzeige.
- **Standort-Anzeige:** Sobald die Werkstatt den Mac einem Standort zuweist, steht im Fenster *„Zugewiesen zu &lt;Standort&gt; – einen Moment bitte“*.

Für die Standort-Anzeige muss einmalig die Datenbank-Erweiterung `1767500000_software_assigned.js` eingespielt werden (fügt das Feld „assigned“ hinzu).

Universal für Intel und Apple Silicon, ab macOS 13. Build 124.
