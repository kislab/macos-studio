#!/bin/sh
# Publishes website/ to the gh-pages branch (GitHub Pages). "Was ist neu" needs no step:
# it reads native/Sources/MacOSStudio/Resources/CHANGELOG.md from main on every visit.
set -eu
cd "$(dirname "$0")/.."
REMOTE=$(git remote get-url origin)
NAME=$(git log -1 --format=%an); MAIL=$(git log -1 --format=%ae)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git clone -q --depth 1 --branch gh-pages "$REMOTE" "$TMP"
rsync -a --delete --exclude .git --exclude .nojekyll website/ "$TMP"/
touch "$TMP/.nojekyll"
cd "$TMP"
git add -A
if git diff --cached --quiet; then echo "Website unverändert."; exit 0; fi
git -c user.name="$NAME" -c user.email="$MAIL" commit -q -m "Website $(date +%Y-%m-%d)"
git push -q origin gh-pages
echo "Website veröffentlicht: https://kislab.github.io/macos-studio/"
