# Ladebildschirm von OSStudio Revive

`splash.c` ist das erste Programm auf dem Rettungs-Stick. Es zeichnet den Ladebildschirm wie beim Start von OS Studio und übergibt an SystemRescue.
Bis der Kernel läuft, zeigt der Bootloader nur Symbol und Namen (`start.png`), denn er kann nichts bewegen. Danach blenden Ring, Schritte und Balken ein.
Die Schritte haken sich ab, sobald `autorun` und `start.sh` ihre Marken unter `/dev` setzen.

    brew install llvm lld
    iconutil -c iconset ../../assets/icons/AppIcon.icns -o icon.iconset
    swiftc -O art.swift -o art && ./art . AdwaitaSans.ttf icon.iconset/icon_512x512@2x.png   # Schrift: AdwaitaSans-Regular.ttf aus SystemRescue
    bash build.sh                                                                            # osstudio.img
    clang -O2 host.c -o host && ./host 1350 800 0 -1 start.ppm && sips -s format png start.ppm --out start.png   # Bild für die Ladezeit

`osstudio.img`, `start.png` und `logo.png` gehören nach `Sources/MacOSStudio/Resources/Rescue`.
