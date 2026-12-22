# Startanimation von OSStudio Revive

`splash.c` ist das erste Programm auf dem Rettungs-Stick. Es zeichnet die Animation und übergibt an SystemRescue.

    brew install llvm lld
    swiftc -O art.swift -o art && ./art . AdwaitaSans.ttf   # Logo und Schriftzug (Schrift: AdwaitaSans-Regular.ttf aus SystemRescue)
    bash build.sh                                           # osstudio.img
    swift start.swift start.png logo.png                    # Bild für die Ladezeit

`osstudio.img`, `start.png` und `logo.png` (256 Pixel) gehören nach `Sources/MacOSStudio/Resources/Rescue`.
