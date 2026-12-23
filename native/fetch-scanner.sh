#!/bin/bash
# Puts the virus scanner for OSStudio Revive into Resources/Rescue/scanner (not in git, about 145 MB):
# ClamAV as built by Arch Linux, exactly the snapshot SystemRescue 13.04 uses, and the current virus list
# through ClamAV's own mirror tool. Newer than 14 days: nothing to do. --fresh loads the list in any case.
set -euo pipefail
cd "$(dirname "$0")/Sources/MacOSStudio/Resources/Rescue"
REPO=https://archive.archlinux.org/repos/2026/12/18/extra/os/x86_64
# "file in the archive|name on the stick (FAT32 allows no colon)|SHA-256, taken after pacman had checked the signature"
PACKAGES="clamav-1.5.5-1-x86_64.pkg.tar.zst|clamav.pkg.tar.zst|4f3917f307af71b3d4b776d4add2f327e4d624ebb07c7b0f08a411d5d255dc7e
libmilter-8.18.2-1-x86_64.pkg.tar.zst|libmilter.pkg.tar.zst|89a0c0fddb5700888b18cb35b84bd4aa15e58b1134163cc9fbc6c9a7c6e09011
libmspack-1:1.12-1-x86_64.pkg.tar.zst|libmspack.pkg.tar.zst|c4f41e5e010210e047f7bd5f83ed849cc44fbd1b444bbfe63f50841e629a67c0"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; mkdir -p scanner/pakete scanner/liste
while IFS='|' read -r file name sum; do
    if [ "$(shasum -a 256 "scanner/pakete/$name" 2>/dev/null | cut -d' ' -f1)" = "$sum" ] && [ -s "scanner/pakete/$name.sig" ]; then continue; fi
    curl -sSfL -o "$W/$name" "$REPO/$file"; curl -sSfL -o "$W/$name.sig" "$REPO/$file.sig"
    [ "$(shasum -a 256 "$W/$name" | cut -d' ' -f1)" = "$sum" ] || { echo "Prüfsumme stimmt nicht: $file" >&2; exit 1; }
    mv "$W/$name" "$W/$name.sig" scanner/pakete/
done <<< "$PACKAGES"
if [ "${1:-}" != --fresh ] && [ -s scanner/liste/main.cvd ] && [ -n "$(find scanner/liste/daily.cvd -mtime -14 2>/dev/null)" ]; then echo "Virenscanner: vorhanden"; exit 0; fi
list() {
    python3 -m venv "$W/venv" && "$W/venv/bin/pip" -q --disable-pip-version-check install cvdupdate==1.2.0 && mkdir -p "$W/home" "$W/liste" || return 1
    HOME="$W/home" "$W/venv/bin/cvd" config set --dbdir "$W/liste" >/dev/null 2>&1 && HOME="$W/home" "$W/venv/bin/cvd" update >"$W/log" 2>&1 && [ -s "$W/liste/main.cvd" ] && [ -s "$W/liste/daily.cvd" ] && [ -s "$W/liste/bytecode.cvd" ]
}
if list; then rm -f scanner/liste/*; mv "$W"/liste/*.cvd "$W"/liste/*.cvd.sign scanner/liste/; echo "Virenscanner: Liste neu geladen"
elif [ -s scanner/liste/daily.cvd ]; then echo "Hinweis: neue Virenliste nicht erreichbar, die vorhandene bleibt." >&2
else tail -5 "$W/log" >&2 || true; echo "Die Virenliste ließ sich nicht laden." >&2; exit 1; fi
