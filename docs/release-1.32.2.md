## OS Studio 1.32.2 — Kunden-Befehl mit „https://“

**[App herunterladen (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.32.2/OS-Studio-1.32.2-Universal.dmg)** · **[Kurzanleitung (PDF)](https://github.com/kislab/macos-studio/raw/main/docs/OS-Studio-Kurzanleitung.pdf)** · **[Website](https://osstudio.shop/)**

- **Fehlerfreier Start:** Der kopierbare Befehl für den Kunden lautet jetzt `curl -fsSL https://osstudio.shop/p | bash`. Mit dem ausgeschriebenen `https://` entfällt die Umleitung http→https – so kann nicht mehr eine „301 Moved Permanently“-Fehlerseite im Terminal landen, selbst wenn das `-L` vergessen oder kleingeschrieben wird.

Reiner Fehlerbehebung-Release zu 1.32.1; sonst unverändert.

Universal für Intel und Apple Silicon, ab macOS 13. Build 122.
