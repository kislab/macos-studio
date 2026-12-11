#!/bin/sh
# Publishes a built release to GitHub: tools/publish-release.sh 1.23.2
#
# Expects dist/OS-Studio-<v>-Universal.{dmg,zip}, dist/SHA256SUMS.txt (from build-dmg.sh +
# prepare-update.sh) and docs/release-<v>.md. Run it BEFORE pushing appcast.xml.
#
# Why not just `gh release create`: its uploads hung for 15+ minutes more than once.
# Here every file goes up with curl, which gives up on a stalled connection and retries,
# files already on the release are skipped, and an unfinished release stays a draft.
# At the end every file is downloaded again and compared byte for byte, and the ZIP's
# update signature is checked against appcast.xml.
set -eu
cd "$(dirname "$0")/.."
V=${1:?Version angeben, z. B. tools/publish-release.sh 1.23.2}
REPO=kislab/macos-studio
TAG="v$V"
DMG="dist/OS-Studio-$V-Universal.dmg"
ZIP="dist/OS-Studio-$V-Universal.zip"
SUMS="dist/SHA256SUMS.txt"
NOTES="docs/release-$V.md"
SIGN=native/.build/artifacts/sparkle/Sparkle/bin/sign_update
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

for f in "$DMG" "$ZIP" "$SUMS" "$NOTES"; do [ -f "$f" ] || { echo "Fehlt: $f" >&2; exit 1; }; done
grep -q "$(basename "$ZIP")" "$SUMS" || { echo "$SUMS passt nicht zu $V" >&2; exit 1; }
(cd dist && shasum -a 256 -c SHA256SUMS.txt >/dev/null) || { echo "Prüfsummen stimmen nicht" >&2; exit 1; }
grep -q "OS-Studio-$V-Universal.zip" appcast.xml || { echo "appcast.xml kennt $V nicht – erst prepare-update.sh" >&2; exit 1; }

# Keep the Mac awake while uploading (a sleeping Mac stalled earlier uploads).
caffeinate -i -w $$ &

TOKEN=$(gh auth token)
api() { # <method> <url> [curl args...] – token goes via stdin, not the process list
    m=$1; u=$2; shift 2
    printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" | curl -sS -K - -X "$m" \
        -H "Accept: application/vnd.github+json" --connect-timeout 15 "$@" "$u"
}
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

# 1. Find the release or create a draft. An unfinished draft is found by its name,
#    because GitHub lists drafts under a placeholder tag ("untagged-…").
ID=$(api GET "https://api.github.com/repos/$REPO/releases?per_page=30" -m 60 \
    | json "next((str(r['id']) for r in d if r['tag_name']=='$TAG' or (r['draft'] and r['name']=='OS Studio $V')), '')")
if [ -z "$ID" ]; then
    python3 -c 'import json,sys; print(json.dumps({"tag_name":sys.argv[1],"target_commitish":"main","name":"OS Studio "+sys.argv[2],"body":open(sys.argv[3]).read(),"draft":True}))' "$TAG" "$V" "$NOTES" > "$WORK/new.json"
    ID=$(api POST "https://api.github.com/repos/$REPO/releases" -m 60 --data-binary @"$WORK/new.json" | json "d['id']")
    echo "Entwurf angelegt: $TAG"
else
    echo "Release $TAG gibt es schon – fehlende Dateien werden ergänzt"
fi

# 2. Upload each file unless it is already there with the right size.
upload() { # <file> <content type>
    f=$1; type=$2; name=$(basename "$f"); size=$(stat -f %z "$f")
    have=$(api GET "https://api.github.com/repos/$REPO/releases/$ID/assets?per_page=100" -m 60 \
        | json "next((f\"{a['id']} {a['size']} {a['state']}\" for a in d if a['name']=='$name'), '')")
    if [ -n "$have" ]; then
        read -r aid asize astate <<EOT
$have
EOT
        if [ "$asize" = "$size" ] && [ "$astate" = "uploaded" ]; then echo "Schon oben: $name"; return 0; fi
        api DELETE "https://api.github.com/repos/$REPO/releases/assets/$aid" -m 60 -o /dev/null
    fi
    for try in 1 2 3 4 5; do
        # --speed-limit/--speed-time: give up when less than 20 kB/s flow for 30 s (stall)
        code=$(api POST "https://uploads.github.com/repos/$REPO/releases/$ID/assets?name=$name" \
            -H "Content-Type: $type" --data-binary @"$f" -m 600 --speed-limit 20000 --speed-time 30 \
            -o "$WORK/up.json" -w '%{http_code}' || true)
        if [ "$code" = "201" ]; then echo "Hochgeladen: $name"; return 0; fi
        echo "Upload $name fehlgeschlagen (HTTP $code), Versuch $try – neuer Anlauf …" >&2
        # a half-finished asset blocks the name: remove it before retrying
        stale=$(api GET "https://api.github.com/repos/$REPO/releases/$ID/assets?per_page=100" -m 60 \
            | json "next((str(a['id']) for a in d if a['name']=='$name'), '')")
        [ -n "$stale" ] && api DELETE "https://api.github.com/repos/$REPO/releases/assets/$stale" -m 60 -o /dev/null
        sleep $((try * 5))
    done
    echo "Upload von $name ist 5-mal gescheitert – Release bleibt Entwurf" >&2; exit 1
}
upload "$ZIP" application/zip
upload "$DMG" application/x-apple-diskimage
upload "$SUMS" text/plain

# 3. Publish and mark as latest.
api PATCH "https://api.github.com/repos/$REPO/releases/$ID" -m 60 -o /dev/null \
    --data-binary '{"draft":false,"make_latest":"true","tag_name":"'"$TAG"'"}'
echo "Veröffentlicht: https://github.com/$REPO/releases/tag/$TAG"

# 4. Download again and compare; check the update signature.
for f in "$ZIP" "$DMG" "$SUMS"; do
    ok=
    for try in 1 2 3 4 5; do
        if curl -sSL --connect-timeout 15 -m 300 --speed-limit 20000 --speed-time 30 -o "$WORK/dl" \
            "https://github.com/$REPO/releases/download/$TAG/$(basename "$f")" && cmp -s "$WORK/dl" "$f"; then ok=1; break; fi
        sleep $((try * 5))
    done
    [ -n "$ok" ] || { echo "Download von $(basename "$f") stimmt nicht mit dem Original überein!" >&2; exit 1; }
    echo "Geprüft: $(basename "$f")"
done
SIG=$(grep -A8 "OS-Studio-$V-Universal.zip" appcast.xml | grep -o 'sparkle:edSignature="[^"]*"' | head -1 | cut -d'"' -f2)
"$SIGN" --account macos-studio-kislab --verify "$ZIP" "$SIG"
echo "Update-Signatur passt. Jetzt appcast.xml committen und pushen."
